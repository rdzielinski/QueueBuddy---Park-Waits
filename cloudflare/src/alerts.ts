import { fetchPark, type LiveAttraction } from "./themeparks";
import { sendAlert, type ApnsEnv } from "./apns";
import { KNOWN_PARKS } from "./parks";

/**
 * Wait alerts, sent from the worker.
 *
 * The app can only check waits while iOS lets it run, which with the
 * phone locked is "now and then". The worker is always running, so the
 * app hands it the list of alerts (ride + threshold) with the device's
 * push token, and the worker sends the notification itself.
 *
 * Storage is D1, two small tables (see schema.sql):
 *   alert_devices  one row per phone: token, APNs environment, quiet hours
 *   alert_subs     one row per alert: ride, threshold, edge state
 *
 * A check reads every alert row (a few per user) and writes only the
 * rows whose state changed, so the cost against D1's free allowance is
 * a rounding error next to the history sampler.
 *
 * Alerts are edge-triggered, like the app's own: one push when the wait
 * crosses to at-or-below the threshold, re-armed once it climbs back
 * above; one when the ride goes down; one when it comes back.
 */

export const MAX_ALERTS_PER_DEVICE = 50;
/** A wait alert that is not delivered within this long is dropped. */
const ALERT_EXPIRY_S = 15 * 60;

export type ApnsEnvironment = "production" | "sandbox";

export interface AlertRequest {
  entityId: string;
  parkUUID: string;
  name: string;
  threshold: number;
}

export interface SyncRequest {
  deviceToken: string;
  environment: ApnsEnvironment;
  /** IANA zone, used only for quiet hours. */
  timeZone: string;
  /** Minutes from local midnight; both absent when quiet hours are off. */
  quietStart?: number;
  quietEnd?: number;
  alerts: AlertRequest[];
}

const ENTITY_RE = /^[A-Za-z0-9-]{1,64}$/;
const TOKEN_RE = /^[0-9a-f]{64,200}$/;

export function validateSync(body: unknown): { ok: true; value: SyncRequest } | { ok: false; error: string } {
  if (typeof body !== "object" || body === null) return { ok: false, error: "invalid JSON" };
  const b = body as Record<string, unknown>;

  const deviceToken = typeof b.deviceToken === "string" ? b.deviceToken.toLowerCase() : "";
  if (!TOKEN_RE.test(deviceToken)) return { ok: false, error: "bad deviceToken" };

  const environment = b.environment;
  if (environment !== "production" && environment !== "sandbox") return { ok: false, error: "bad environment" };

  const timeZone = typeof b.timeZone === "string" && isTimeZone(b.timeZone) ? b.timeZone : "America/New_York";

  let quietStart: number | undefined;
  let quietEnd: number | undefined;
  if (b.quietStart !== undefined || b.quietEnd !== undefined) {
    if (!isMinuteOfDay(b.quietStart) || !isMinuteOfDay(b.quietEnd)) return { ok: false, error: "bad quiet hours" };
    quietStart = b.quietStart;
    quietEnd = b.quietEnd;
  }

  if (!Array.isArray(b.alerts)) return { ok: false, error: "missing alerts" };
  if (b.alerts.length > MAX_ALERTS_PER_DEVICE) return { ok: false, error: "too many alerts" };

  const parks = new Set(KNOWN_PARKS.map((p) => p.uuid));
  const seen = new Map<string, AlertRequest>();
  for (const raw of b.alerts) {
    if (typeof raw !== "object" || raw === null) return { ok: false, error: "bad alert" };
    const a = raw as Record<string, unknown>;
    if (typeof a.entityId !== "string" || !ENTITY_RE.test(a.entityId)) return { ok: false, error: "bad entityId" };
    if (typeof a.parkUUID !== "string" || !parks.has(a.parkUUID)) return { ok: false, error: "unknown park" };
    if (typeof a.name !== "string" || a.name.length < 1 || a.name.length > 120) return { ok: false, error: "bad name" };
    if (typeof a.threshold !== "number" || !Number.isInteger(a.threshold) || a.threshold < 0 || a.threshold > 600) {
      return { ok: false, error: "bad threshold" };
    }
    seen.set(a.entityId, { entityId: a.entityId, parkUUID: a.parkUUID, name: a.name, threshold: a.threshold });
  }

  return { ok: true, value: { deviceToken, environment, timeZone, quietStart, quietEnd, alerts: [...seen.values()] } };
}

function isMinuteOfDay(v: unknown): v is number {
  return typeof v === "number" && Number.isInteger(v) && v >= 0 && v < 1440;
}

function isTimeZone(tz: string): boolean {
  if (tz.length > 64) return false;
  try {
    new Intl.DateTimeFormat("en-US", { timeZone: tz });
    return true;
  } catch {
    return false;
  }
}

// --------------- Edge logic (pure) ---------------

/** What the worker remembers about one alert between checks. */
export interface AlertState {
  /** Wait was at or below the threshold at the last check. */
  below: boolean;
  /** Ride was down at the last check. */
  down: boolean;
}

export type AlertKind = "wait" | "down" | "back";

export interface Evaluation {
  state: AlertState;
  fire: AlertKind[];
}

/**
 * Compare one ride's live reading against the remembered state.
 *
 * `previous` is null for an alert that has never been checked. A new
 * alert on a ride that is already under the threshold fires straight
 * away, which is what the app does too.
 */
export function evaluate(
  live: Pick<LiveAttraction, "status" | "waitMinutes">,
  threshold: number,
  previous: AlertState | null,
): Evaluation {
  const prev = previous ?? { below: false, down: false };
  const fire: AlertKind[] = [];
  const operating = live.status === "OPERATING";
  const isDown = live.status === "DOWN" || live.status === "REFURBISHMENT";

  // A closed ride, or one with no posted wait, re-arms the wait alert.
  const below = operating && live.waitMinutes !== null && live.waitMinutes <= threshold;
  if (below && !prev.below) fire.push("wait");

  let down = prev.down;
  if (isDown) {
    if (!prev.down) fire.push("down");
    down = true;
  } else if (operating) {
    if (prev.down) fire.push("back");
    down = false;
  } else {
    // Closed for the night while down: forget it quietly, so the
    // morning opening is not announced as a recovery.
    down = false;
  }

  // "Back open at 10 min" says it all; don't also send the wait alert.
  if (fire.includes("back") && fire.includes("wait")) fire.splice(fire.indexOf("wait"), 1);

  return { state: { below, down }, fire };
}

export function alertText(kind: AlertKind, name: string, live: Pick<LiveAttraction, "status" | "waitMinutes">, threshold: number): { title: string; body: string } {
  switch (kind) {
    case "wait":
      return {
        title: "QueueBuddy Alert",
        body: live.waitMinutes === 0
          ? `${name} is a walk-on right now.`
          : `${name} is down to ${live.waitMinutes} min (your alert: ${threshold} or less).`,
      };
    case "down":
      return {
        title: "Ride status",
        body: live.status === "REFURBISHMENT" ? `${name} is under refurbishment.` : `${name} just went down.`,
      };
    case "back":
      return {
        title: "Ride status",
        body: live.waitMinutes === null
          ? `${name} is back open.`
          : `${name} is back open with a ${live.waitMinutes} min wait.`,
      };
  }
}

/** Minutes from midnight in `timeZone` at `now` (unix seconds). */
export function localMinuteOfDay(now: number, timeZone: string): number {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone, hour: "2-digit", minute: "2-digit", hourCycle: "h23",
  }).formatToParts(new Date(now * 1000));
  const get = (type: string) => Number(parts.find((p) => p.type === type)?.value ?? 0);
  return get("hour") * 60 + get("minute");
}

/** Same rule as the app: the window wraps midnight when end <= start. */
export function inQuietHours(minute: number, start: number | null, end: number | null): boolean {
  if (start === null || end === null || start === end) return false;
  return start < end ? minute >= start && minute < end : minute >= start || minute < end;
}

// --------------- Storage ---------------

interface SubRow {
  device_token: string;
  entity_id: string;
  park_uuid: string;
  name: string;
  threshold: number;
  below: number | null;
  down: number | null;
}

/**
 * Replace a device's alerts with `req.alerts`. Alerts that did not change
 * keep their edge state, so re-syncing on every app launch never causes a
 * repeat notification. An empty list removes the device.
 */
export async function syncDevice(db: D1Database, req: SyncRequest, now = Math.floor(Date.now() / 1000)): Promise<{ alerts: number }> {
  if (req.alerts.length === 0) {
    await removeDevice(db, req.deviceToken);
    return { alerts: 0 };
  }

  const existing = await db
    .prepare("SELECT entity_id, threshold, name, park_uuid FROM alert_subs WHERE device_token = ?")
    .bind(req.deviceToken)
    .all<Pick<SubRow, "entity_id" | "threshold" | "name" | "park_uuid">>();
  const old = new Map((existing.results ?? []).map((r) => [r.entity_id, r]));
  const wanted = new Map(req.alerts.map((a) => [a.entityId, a]));

  const statements: D1PreparedStatement[] = [
    db
      .prepare(
        "INSERT INTO alert_devices (device_token, environment, time_zone, quiet_start, quiet_end, updated_at) " +
        "VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(device_token) DO UPDATE SET " +
        "environment = excluded.environment, time_zone = excluded.time_zone, " +
        "quiet_start = excluded.quiet_start, quiet_end = excluded.quiet_end, updated_at = excluded.updated_at",
      )
      .bind(req.deviceToken, req.environment, req.timeZone, req.quietStart ?? null, req.quietEnd ?? null, now),
  ];

  for (const [entityId] of old) {
    if (!wanted.has(entityId)) {
      statements.push(
        db.prepare("DELETE FROM alert_subs WHERE device_token = ? AND entity_id = ?").bind(req.deviceToken, entityId),
      );
    }
  }
  for (const a of req.alerts) {
    const prev = old.get(a.entityId);
    if (prev && prev.threshold === a.threshold && prev.name === a.name && prev.park_uuid === a.parkUUID) continue;
    // New alert, or a changed threshold: start from "never checked".
    const keepState = prev !== undefined && prev.threshold === a.threshold;
    statements.push(
      db
        .prepare(
          "INSERT INTO alert_subs (device_token, entity_id, park_uuid, name, threshold, below, down) " +
          "VALUES (?, ?, ?, ?, ?, NULL, NULL) ON CONFLICT(device_token, entity_id) DO UPDATE SET " +
          "park_uuid = excluded.park_uuid, name = excluded.name, threshold = excluded.threshold" +
          (keepState ? "" : ", below = NULL, down = NULL"),
        )
        .bind(req.deviceToken, a.entityId, a.parkUUID, a.name, a.threshold),
    );
  }
  await db.batch(statements);
  return { alerts: req.alerts.length };
}

export async function removeDevice(db: D1Database, deviceToken: string): Promise<void> {
  await db.batch([
    db.prepare("DELETE FROM alert_subs WHERE device_token = ?").bind(deviceToken),
    db.prepare("DELETE FROM alert_devices WHERE device_token = ?").bind(deviceToken),
  ]);
}

export async function alertCounts(db: D1Database): Promise<{ devices: number; alerts: number }> {
  const row = await db
    .prepare("SELECT (SELECT COUNT(*) FROM alert_devices) AS devices, (SELECT COUNT(*) FROM alert_subs) AS alerts")
    .first<{ devices: number; alerts: number }>();
  return { devices: row?.devices ?? 0, alerts: row?.alerts ?? 0 };
}

// --------------- The check ---------------

export interface CheckResult {
  alerts: number;
  parks: number;
  sent: number;
  failed: number;
  removedDevices: number;
}

type Fetcher = (parkUUID: string) => Promise<LiveAttraction[]>;
type Sender = typeof sendAlert;

/**
 * One pass over every alert. Fetches each park that has an alert once,
 * sends what crossed an edge, and saves the new state.
 *
 * If a push fails for a reason that might pass (APNs hiccup), the state
 * is left alone so the next pass tries again.
 */
export async function checkAlerts(
  db: D1Database,
  env: ApnsEnv,
  opts: { now?: number; fetcher?: Fetcher; sender?: Sender } = {},
): Promise<CheckResult> {
  const now = opts.now ?? Math.floor(Date.now() / 1000);
  const fetcher = opts.fetcher ?? fetchPark;
  const sender = opts.sender ?? sendAlert;
  const result: CheckResult = { alerts: 0, parks: 0, sent: 0, failed: 0, removedDevices: 0 };

  const rows = await db
    .prepare(
      "SELECT s.device_token, s.entity_id, s.park_uuid, s.name, s.threshold, s.below, s.down, " +
      "d.environment, d.time_zone, d.quiet_start, d.quiet_end " +
      "FROM alert_subs s JOIN alert_devices d ON d.device_token = s.device_token",
    )
    .all<SubRow & { environment: ApnsEnvironment; time_zone: string; quiet_start: number | null; quiet_end: number | null }>();
  const subs = rows.results ?? [];
  result.alerts = subs.length;
  if (subs.length === 0) return result;

  const parkIds = [...new Set(subs.map((s) => s.park_uuid))];
  const fetched = await Promise.allSettled(parkIds.map(async (uuid) => ({ uuid, live: await fetcher(uuid) })));
  const liveById = new Map<string, LiveAttraction>();
  for (const f of fetched) {
    if (f.status === "rejected") {
      console.error("alerts: park fetch failed:", f.reason);
      continue;
    }
    result.parks++;
    for (const a of f.value.live) liveById.set(a.externalId, a);
  }

  const statements: D1PreparedStatement[] = [];
  const deadDevices = new Set<string>();

  for (const sub of subs) {
    if (deadDevices.has(sub.device_token)) continue;
    const live = liveById.get(sub.entity_id);
    if (!live) continue; // park fetch failed, or the ride is not in the feed today

    const previous = sub.below === null || sub.down === null
      ? null
      : { below: sub.below === 1, down: sub.down === 1 };
    const { state, fire } = evaluate(live, sub.threshold, previous);

    let delivered = true;
    const quiet = inQuietHours(localMinuteOfDay(now, sub.time_zone), sub.quiet_start, sub.quiet_end);
    if (!quiet) {
      for (const kind of fire) {
        const text = alertText(kind, sub.name, live, sub.threshold);
        const push = await sender({
          env,
          environment: sub.environment,
          deviceToken: sub.device_token,
          title: text.title,
          body: text.body,
          collapseId: `${kind}-${sub.entity_id}`,
          threadId: sub.entity_id,
          expiresAt: now + ALERT_EXPIRY_S,
          data: { entityId: sub.entity_id, kind },
        });
        if (push.ok) {
          result.sent++;
          continue;
        }
        result.failed++;
        if (push.status === 410 || push.reason === "BadDeviceToken" || push.reason === "Unregistered") {
          console.log(`alerts: token retired (${push.reason ?? push.status}), removing device`);
          deadDevices.add(sub.device_token);
        } else {
          console.error(`alerts: APNs error ${push.status} (${push.reason ?? "?"}) for ${kind} ${sub.name}`);
        }
        delivered = false;
        break;
      }
    }
    if (!delivered) continue;

    const changed = previous === null || previous.below !== state.below || previous.down !== state.down;
    if (changed) {
      statements.push(
        db
          .prepare("UPDATE alert_subs SET below = ?, down = ? WHERE device_token = ? AND entity_id = ?")
          .bind(state.below ? 1 : 0, state.down ? 1 : 0, sub.device_token, sub.entity_id),
      );
    }
  }

  for (const token of deadDevices) {
    statements.push(db.prepare("DELETE FROM alert_subs WHERE device_token = ?").bind(token));
    statements.push(db.prepare("DELETE FROM alert_devices WHERE device_token = ?").bind(token));
  }
  result.removedDevices = deadDevices.size;
  if (statements.length) await db.batch(statements);
  return result;
}
