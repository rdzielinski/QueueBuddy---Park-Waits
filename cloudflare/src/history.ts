import { fetchPark, type LiveAttraction } from "./themeparks";
import { KNOWN_PARKS } from "./parks";

/**
 * Wait-time history: sampler, hourly rollup, pruning and queries.
 *
 * Everything here is sized to sit well inside D1's free tier, which
 * (since September 2026) hard-fails queries once a daily cap is hit:
 *
 *   100,000 rows written / day   — inserts, updates AND deletes all count,
 *                                  and every secondary index doubles it
 *   5,000,000 rows read / day    — rows scanned, not rows returned
 *   500 MB per database
 *
 * How the design keeps usage low:
 *
 *   - Sample every 10 minutes, and only rides that are actually running
 *     (a posted wait, or DOWN). Closed rides and shows with no posted
 *     wait are never written, so overnight ticks cost almost nothing. A
 *     gap in the series therefore means "closed / no data".
 *   - Tables are WITHOUT ROWID with no secondary index, so one sample is
 *     exactly one row written.
 *   - Raw samples live 26 hours (enough for the 24H chart). Once an hour
 *     they are rolled up into one row per ride per hour, kept 90 days,
 *     which is what the 7D and 30D charts read. Storage stays bounded at
 *     a few tens of megabytes instead of growing forever.
 *   - Rollup and prune reach rows through the primary key (ride first,
 *     then time) by driving from the small `attractions` table, so they
 *     read roughly the rows they touch rather than scanning the table.
 *   - A per-day write budget is tracked in `usage_daily`. If a day's
 *     writes reach the budget the sampler stops until midnight UTC, so a
 *     surprise (upstream suddenly listing far more rides, a bug) can
 *     never burn the whole account allowance.
 *
 * Rides are keyed by their ThemeParks.wiki entity id rather than their
 * name, so a seasonal overlay that renames a ride keeps one history.
 */

export const SAMPLE_INTERVAL_S = 600;
export const RAW_RETENTION_S = 26 * 3600;
export const HOURLY_RETENTION_S = 90 * 86400;
export const DEFAULT_DAILY_WRITE_BUDGET = 60_000;

/** Rows per multi-row INSERT. D1 allows 100 bound parameters a query. */
const RAW_INSERT_CHUNK = 30; // 3 params per row

export type HistoryRange = "day" | "week" | "month" | "quarter";

export const RANGE_SECONDS: Record<HistoryRange, number> = {
  day: 24 * 3600,
  week: 7 * 86400,
  month: 30 * 86400,
  // Matches HOURLY_RETENTION_S: the oldest hourly rows still kept.
  quarter: 90 * 86400,
};

export interface HistoryPoint {
  /** Start of the sample's bucket, unix seconds. */
  at: number;
  /** Posted wait (10-minute samples) or hourly average. Null when down. */
  wait: number | null;
  /** Hourly buckets only: lowest and highest posted wait in the hour. */
  lo?: number;
  hi?: number;
  status: "OPERATING" | "DOWN";
}

export interface HistoryResult {
  /** Seconds between points when the ride is running: 600 or 3600. */
  bucket: number;
  samples: HistoryPoint[];
}

export interface TickResult {
  parks: number;
  samples: number;
  rowsWritten: number;
  skipped?: "budget";
  failures: string[];
}

// ----- Pure helpers (unit tested) -----

/** Only running rides are worth a row: a posted wait, or DOWN. */
export function shouldRecord(a: LiveAttraction): boolean {
  if (!a.externalId) return false;
  if (a.status === "DOWN") return true;
  return a.status === "OPERATING" && a.waitMinutes !== null;
}

export function alignTo(unixSeconds: number, interval: number): number {
  return Math.floor(unixSeconds / interval) * interval;
}

export function utcDay(unixSeconds: number): string {
  return new Date(unixSeconds * 1000).toISOString().slice(0, 10);
}

/**
 * The hourly table only gains an hour once that hour has finished, so
 * the newest hour or two would be missing from a 7D/30D chart. This
 * folds the most recent raw samples into hourly points for any hour the
 * rollup has not produced yet.
 */
export function mergeRecentHours(
  hourly: HistoryPoint[],
  recentRaw: Array<{ at: number; wait: number | null }>,
): HistoryPoint[] {
  const lastHourly = hourly.length ? hourly[hourly.length - 1].at : -Infinity;
  const byHour = new Map<number, Array<number | null>>();
  for (const r of recentRaw) {
    const hour = alignTo(r.at, 3600);
    if (hour <= lastHourly) continue;
    const list = byHour.get(hour) ?? [];
    list.push(r.wait);
    byHour.set(hour, list);
  }
  const extra: HistoryPoint[] = [...byHour.entries()]
    .sort((a, b) => a[0] - b[0])
    .map(([hour, waits]) => summariseHour(hour, waits));
  return [...hourly, ...extra];
}

function summariseHour(hour: number, waits: Array<number | null>): HistoryPoint {
  const posted = waits.filter((w): w is number => w !== null);
  if (posted.length === 0) return { at: hour, wait: null, status: "DOWN" };
  const sum = posted.reduce((a, b) => a + b, 0);
  return {
    at: hour,
    wait: Math.round(sum / posted.length),
    lo: Math.min(...posted),
    hi: Math.max(...posted),
    status: "OPERATING",
  };
}

// ----- Sampler -----

/**
 * Names we have already stored, by entity id. Lives for the life of the
 * isolate; on a cold start it is refilled with one small read. Lets the
 * sampler write to `attractions` only when a ride is new or renamed.
 */
let knownAttractions: Map<string, string> | null = null;

/** Test hook: forget the in-memory attraction cache. */
export function resetHistoryCacheForTests(): void {
  knownAttractions = null;
}

export async function sampleAllParks(
  db: D1Database,
  opts: { now?: number; dailyWriteBudget?: number } = {},
): Promise<TickResult> {
  const now = opts.now ?? Math.floor(Date.now() / 1000);
  const budget = opts.dailyWriteBudget ?? DEFAULT_DAILY_WRITE_BUDGET;
  const sampledAt = alignTo(now, SAMPLE_INTERVAL_S);
  const day = utcDay(now);
  const failures: string[] = [];

  // Budget gate. One row read.
  const usage = await db
    .prepare("SELECT rows_written FROM usage_daily WHERE day = ?")
    .bind(day)
    .first<{ rows_written: number }>();
  if ((usage?.rows_written ?? 0) >= budget) {
    return { parks: 0, samples: 0, rowsWritten: 0, skipped: "budget", failures };
  }

  // Fetch all parks in parallel. One failed park shouldn't block the rest.
  const results = await Promise.allSettled(
    KNOWN_PARKS.map(async (park) => ({ park, live: await fetchPark(park.uuid) })),
  );

  // entity id → row. A Map also drops any duplicate ids within a tick.
  const rows = new Map<string, { wait: number | null; name: string; parkUuid: string }>();
  let okParks = 0;
  for (const r of results) {
    if (r.status === "rejected") {
      failures.push(String(r.reason));
      continue;
    }
    okParks++;
    for (const a of r.value.live) {
      if (!shouldRecord(a)) continue;
      rows.set(a.externalId, {
        wait: a.status === "DOWN" ? null : a.waitMinutes,
        name: a.externalName,
        parkUuid: r.value.park.uuid,
      });
    }
  }

  let rowsWritten = 0;
  const statements: D1PreparedStatement[] = [];

  // Raw samples, as a handful of multi-row inserts.
  const entries = [...rows.entries()];
  for (let i = 0; i < entries.length; i += RAW_INSERT_CHUNK) {
    const chunk = entries.slice(i, i + RAW_INSERT_CHUNK);
    const placeholders = chunk.map(() => "(?, ?, ?)").join(", ");
    const params: Array<string | number | null> = [];
    for (const [entityId, row] of chunk) params.push(entityId, sampledAt, row.wait);
    statements.push(
      db
        .prepare(
          `INSERT OR IGNORE INTO samples_raw (entity_id, sampled_at, wait_minutes) VALUES ${placeholders}`,
        )
        .bind(...params),
    );
  }

  // New or renamed rides only.
  if (knownAttractions === null) {
    const existing = await db
      .prepare("SELECT entity_id, name FROM attractions")
      .all<{ entity_id: string; name: string }>();
    knownAttractions = new Map((existing.results ?? []).map((r) => [r.entity_id, r.name]));
  }
  const changed = entries.filter(([id, row]) => knownAttractions!.get(id) !== row.name);
  for (const [entityId, row] of changed) {
    statements.push(
      db
        .prepare(
          "INSERT INTO attractions (entity_id, name, park_uuid) VALUES (?, ?, ?) " +
          "ON CONFLICT(entity_id) DO UPDATE SET name = excluded.name, park_uuid = excluded.park_uuid",
        )
        .bind(entityId, row.name, row.parkUuid),
    );
  }

  if (statements.length > 0) {
    try {
      rowsWritten += countWritten(await db.batch(statements));
      for (const [entityId, row] of changed) knownAttractions.set(entityId, row.name);
    } catch (err) {
      failures.push(`D1 sample batch failed: ${errorText(err)}`);
      knownAttractions = null;
    }
  }

  // Hourly housekeeping, on the tick that opens a new hour.
  if (sampledAt % 3600 === 0) {
    try {
      rowsWritten += await rollupAndPrune(db, sampledAt);
    } catch (err) {
      failures.push(`D1 rollup failed: ${errorText(err)}`);
    }
  }

  // Record usage (itself one row written).
  try {
    await db
      .prepare(
        "INSERT INTO usage_daily (day, rows_written, ticks, last_tick_at) VALUES (?1, ?2, 1, ?3) " +
        "ON CONFLICT(day) DO UPDATE SET rows_written = rows_written + ?2, " +
        "ticks = ticks + 1, last_tick_at = ?3",
      )
      .bind(day, rowsWritten + 1, now)
      .run();
    rowsWritten += 1;
  } catch (err) {
    failures.push(`D1 usage update failed: ${errorText(err)}`);
  }

  return { parks: okParks, samples: rows.size, rowsWritten, failures };
}

/**
 * Roll the two hours before `hourStart` into `samples_hourly`, then
 * drop expired rows. Two hours rather than one so a missed tick heals
 * itself; an hour that is already rolled up and unchanged writes nothing.
 * Returns rows written.
 */
export async function rollupAndPrune(db: D1Database, hourStart: number): Promise<number> {
  const statements = [
    // CROSS JOIN pins the join order: walk the small attractions table,
    // then seek each ride's samples by primary key.
    db
      .prepare(
        "INSERT INTO samples_hourly " +
        "(entity_id, hour_start, avg_wait, min_wait, max_wait, samples, down_samples) " +
        "SELECT r.entity_id, (r.sampled_at / 3600) * 3600 AS h, " +
        "CAST(ROUND(AVG(r.wait_minutes)) AS INTEGER), MIN(r.wait_minutes), MAX(r.wait_minutes), " +
        "COUNT(*), SUM(r.wait_minutes IS NULL) " +
        "FROM attractions a CROSS JOIN samples_raw r " +
        "ON r.entity_id = a.entity_id AND r.sampled_at >= ?1 AND r.sampled_at < ?2 " +
        "WHERE true GROUP BY r.entity_id, h " +
        "ON CONFLICT(entity_id, hour_start) DO UPDATE SET " +
        "avg_wait = excluded.avg_wait, min_wait = excluded.min_wait, max_wait = excluded.max_wait, " +
        "samples = excluded.samples, down_samples = excluded.down_samples " +
        "WHERE samples_hourly.samples IS NOT excluded.samples " +
        "OR samples_hourly.avg_wait IS NOT excluded.avg_wait",
      )
      .bind(hourStart - 2 * 3600, hourStart),
    db
      .prepare(
        "DELETE FROM samples_raw WHERE entity_id IN (SELECT entity_id FROM attractions) " +
        "AND sampled_at < ?",
      )
      .bind(hourStart - RAW_RETENTION_S),
    db
      .prepare(
        "DELETE FROM samples_hourly WHERE entity_id IN (SELECT entity_id FROM attractions) " +
        "AND hour_start < ?",
      )
      .bind(hourStart - HOURLY_RETENTION_S),
  ];
  // Once a day, trim the usage log itself.
  if (hourStart % 86400 === 0) {
    statements.push(
      db.prepare("DELETE FROM usage_daily WHERE day < ?").bind(utcDay(hourStart - 30 * 86400)),
    );
  }
  return countWritten(await db.batch(statements));
}

function countWritten(results: D1Result[]): number {
  let total = 0;
  for (const r of results) {
    const meta = r.meta as { rows_written?: number; changes?: number } | undefined;
    total += meta?.rows_written ?? meta?.changes ?? 0;
  }
  return total;
}

function errorText(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

// ----- Queries -----

/** Legacy lookup for app versions that only know a ride's name. */
export async function resolveEntityId(db: D1Database, name: string): Promise<string | null> {
  const row = await db
    .prepare("SELECT entity_id FROM attractions WHERE name = ? LIMIT 1")
    .bind(name)
    .first<{ entity_id: string }>();
  return row?.entity_id ?? null;
}

/**
 * History for one ride. `day` returns 10-minute samples (at most 144
 * rows read); `week` and `month` return hourly points (at most 168 and
 * 720 rows read, plus a few recent raw rows).
 */
export async function queryHistory(
  db: D1Database,
  opts: { entityId: string; range: HistoryRange; now?: number },
): Promise<HistoryResult> {
  const now = opts.now ?? Math.floor(Date.now() / 1000);
  const since = now - RANGE_SECONDS[opts.range];

  if (opts.range === "day") {
    const rows = await db
      .prepare(
        "SELECT sampled_at, wait_minutes FROM samples_raw " +
        "WHERE entity_id = ? AND sampled_at >= ? ORDER BY sampled_at ASC",
      )
      .bind(opts.entityId, since)
      .all<{ sampled_at: number; wait_minutes: number | null }>();
    return {
      bucket: SAMPLE_INTERVAL_S,
      samples: (rows.results ?? []).map((r) => ({
        at: r.sampled_at,
        wait: r.wait_minutes,
        status: r.wait_minutes === null ? "DOWN" : "OPERATING",
      })),
    };
  }

  const [hourlyRows, recentRows] = await db.batch<Record<string, number | null>>([
    db
      .prepare(
        "SELECT hour_start, avg_wait, min_wait, max_wait, samples, down_samples " +
        "FROM samples_hourly WHERE entity_id = ? AND hour_start >= ? ORDER BY hour_start ASC",
      )
      .bind(opts.entityId, alignTo(since, 3600)),
    db
      .prepare(
        "SELECT sampled_at, wait_minutes FROM samples_raw " +
        "WHERE entity_id = ? AND sampled_at >= ? ORDER BY sampled_at ASC",
      )
      .bind(opts.entityId, alignTo(now, 3600) - 2 * 3600),
  ]);

  const hourly: HistoryPoint[] = (hourlyRows.results ?? []).map((r) => {
    const allDown = r.avg_wait === null;
    const point: HistoryPoint = {
      at: r.hour_start as number,
      wait: r.avg_wait,
      status: allDown ? "DOWN" : "OPERATING",
    };
    if (r.min_wait !== null) point.lo = r.min_wait;
    if (r.max_wait !== null) point.hi = r.max_wait;
    return point;
  });
  const recent = (recentRows.results ?? []).map((r) => ({
    at: r.sampled_at as number,
    wait: r.wait_minutes,
  }));
  return { bucket: 3600, samples: mergeRecentHours(hourly, recent) };
}

/** Today's sampler usage, for /health. One row read. */
export async function readUsage(db: D1Database, now = Math.floor(Date.now() / 1000)): Promise<{
  day: string; rowsWritten: number; ticks: number; lastTickAt: number | null;
}> {
  const day = utcDay(now);
  const row = await db
    .prepare("SELECT rows_written, ticks, last_tick_at FROM usage_daily WHERE day = ?")
    .bind(day)
    .first<{ rows_written: number; ticks: number; last_tick_at: number }>();
  return {
    day,
    rowsWritten: row?.rows_written ?? 0,
    ticks: row?.ticks ?? 0,
    lastTickAt: row?.last_tick_at ?? null,
  };
}

// Re-export so callers can introspect what we sampled if they want.
export type { LiveAttraction };
