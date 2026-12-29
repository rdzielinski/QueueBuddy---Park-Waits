import { Storage } from "./storage";
import { fetchPark, type LiveAttraction } from "./themeparks";
import { sendLiveActivityUpdate, type ApnsEnv } from "./apns";
import {
  sampleAllParks, queryHistory, resolveEntityId, readUsage,
  DEFAULT_DAILY_WRITE_BUDGET, RANGE_SECONDS, type HistoryRange,
} from "./history";
import { alertCounts, checkAlerts, removeDevice, syncDevice, validateSync } from "./alerts";
import type { ContentState, RegisteredActivity } from "./types";

/**
 * QueueBuddy Live Activity push worker.
 *
 * Two surfaces:
 *
 *   HTTP (called by the iOS app):
 *     POST /register   { attractionId, parkUUID, pushToken, activityId,
 *                        attractionName, parkAccentHex, startedAt }
 *     POST /unregister { pushToken }
 *     POST /alerts/sync   { deviceToken, environment, timeZone,
 *                           quietStart?, quietEnd?, alerts: [...] }
 *                         replaces that phone's wait alerts (see alerts.ts)
 *     POST /alerts/remove { deviceToken }
 *     GET  /history?id=<entity>&range=day|week|month|quarter
 *     GET  /health
 *
 *   Cron (every 10 minutes): sample running rides into D1 history.
 *
 *   Cron (every minute):
 *     1. List active push tokens from KV
 *     2. Group by parkUUID, fetch live waits once per park
 *     3. For each active activity, send a Live Activity push if the
 *        wait or status changed since the last push
 *     4. Drop tokens that APNs reports as expired (410 Gone)
 *   and, every other minute, check the wait alerts and push the ones
 *   that crossed their threshold.
 */

/** Workers Rate Limiting binding. Counts live at the edge, not in KV. */
interface RateLimiter {
  limit(options: { key: string }): Promise<{ success: boolean }>;
}

export interface Env extends ApnsEnv {
  PUSH_KV: KVNamespace;
  HISTORY_DB: D1Database;
  DEBUG_TOKEN?: string;
  /** Optional so local dev and tests run without the bindings. */
  REGISTER_LIMITER?: RateLimiter;
  HISTORY_LIMITER?: RateLimiter;
  /** "off" pauses the history sampler without a code change. */
  HISTORY_SAMPLING?: string;
  /** Rows the sampler may write per UTC day before it stops itself. */
  HISTORY_DAILY_WRITE_BUDGET?: string;
  /** "off" stops alert pushes without a code change. */
  ALERT_PUSHES?: string;
}

/** Alerts are checked on minutes divisible by this. */
const ALERT_CHECK_EVERY_MINUTES = 2;

/** The every-10-minutes history cron, as written in wrangler.toml. */
const HISTORY_CRON = "*/10 * * * *";

/**
 * How long a /history answer may be reused. Workers Cache honours this,
 * so a repeat request for the same ride and range is answered at the
 * edge without running the Worker or touching D1. The app also sends a
 * stable URL (no timestamps) so those hits actually land.
 */
const HISTORY_CACHE_SECONDS: Record<HistoryRange, number> = {
  day: 300,
  week: 1800,
  month: 3600,
  quarter: 3600,
};

/**
 * Workers Cache stores any 200 for hours unless told otherwise, so every
 * GET response states its own cache policy.
 */
function json(body: unknown, init: { status?: number; cacheSeconds?: number } = {}): Response {
  const cache = init.cacheSeconds && init.cacheSeconds > 0
    ? `public, max-age=${init.cacheSeconds}`
    : "no-store";
  return Response.json(body, {
    status: init.status ?? 200,
    headers: { "Cache-Control": cache },
  });
}

export default {
  // ----- HTTP -----
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const storage = new Storage(env.PUSH_KV);

    if (request.method === "GET" && url.pathname === "/health") {
      return handleHealth(env);
    }
    if (request.method === "GET" && url.pathname === "/debug") {
      if (!authorizedDebug(request, env)) {
        return new Response("Unauthorized", { status: 401, headers: { "Cache-Control": "no-store" } });
      }
      const activities = await storage.listActivities();
      return json({ count: activities.length, activities });
    }
    if (request.method === "POST" && url.pathname === "/register") {
      const limited = await rateLimit(request, env.REGISTER_LIMITER);
      if (limited) return limited;
      return handleRegister(request, storage);
    }
    if (request.method === "POST" && url.pathname === "/unregister") {
      return handleUnregister(request, storage);
    }
    if (request.method === "POST" && url.pathname === "/alerts/sync") {
      const limited = await rateLimit(request, env.REGISTER_LIMITER);
      if (limited) return limited;
      return handleAlertSync(request, env);
    }
    if (request.method === "POST" && url.pathname === "/alerts/remove") {
      const limited = await rateLimit(request, env.REGISTER_LIMITER);
      if (limited) return limited;
      const body = await safeJson<{ deviceToken?: string }>(request);
      const token = body?.deviceToken?.toLowerCase() ?? "";
      if (!/^[0-9a-f]{64,200}$/.test(token)) return badRequest("bad deviceToken");
      await removeDevice(env.HISTORY_DB, token);
      return json({ ok: true });
    }
    if (request.method === "GET" && url.pathname === "/history") {
      const limited = await rateLimit(request, env.HISTORY_LIMITER);
      if (limited) return limited;
      return handleHistory(url, env);
    }
    return new Response("Not found", { status: 404, headers: { "Cache-Control": "no-store" } });
  },

  // ----- Cron -----
  async scheduled(event: ScheduledEvent, env: Env, ctx: ExecutionContext): Promise<void> {
    // Two crons share this handler; dispatch on the schedule string.
    //   "* * * * *"    — push fan-out, every minute
    //   "*/10 * * * *" — sample running rides into D1 history
    // Both fire on the same minute every 10 minutes; that's fine, the
    // jobs are independent and run concurrently inside waitUntil.
    if (event.cron === HISTORY_CRON) {
      ctx.waitUntil(runHistoryTick(env));
    } else {
      ctx.waitUntil(runCronTick(env));
      const minute = new Date(event.scheduledTime).getUTCMinutes();
      if (minute % ALERT_CHECK_EVERY_MINUTES === 0) ctx.waitUntil(runAlertTick(env));
    }
  },
};

// --------------- HTTP handlers ---------------

async function handleRegister(request: Request, storage: Storage): Promise<Response> {
  const body = await safeJson<Partial<RegisteredActivity>>(request);
  if (!body) {
    console.warn("register: invalid JSON");
    return badRequest("invalid JSON");
  }

  const missing = [
    "attractionId",
    "parkUUID",
    "pushToken",
    "activityId",
    "attractionName",
    "parkAccentHex",
    "startedAt",
  ].filter((k) => body[k as keyof RegisteredActivity] === undefined);
  if (missing.length) {
    console.warn(`register: missing fields ${missing.join(", ")}`);
    return badRequest(`missing fields: ${missing.join(", ")}`);
  }
  // Push tokens can technically be empty strings if ActivityKit hadn't
  // emitted one yet — fail loudly rather than silently storing junk.
  if (!body.pushToken || body.pushToken.length < 32) {
    console.warn(`register: suspicious pushToken length ${body.pushToken?.length}`);
    return badRequest("pushToken too short");
  }

  await storage.putActivity(body as RegisteredActivity);
  console.log(
    `register ok: attractionId=${body.attractionId} park=${body.parkUUID} ` +
    `name="${body.attractionName}" tokenLen=${body.pushToken.length} activityId=${body.activityId}`,
  );
  return Response.json({ ok: true });
}

async function handleAlertSync(request: Request, env: Env): Promise<Response> {
  const parsed = validateSync(await safeJson<unknown>(request));
  if (!parsed.ok) {
    console.warn(`alerts sync rejected: ${parsed.error}`);
    return badRequest(parsed.error);
  }
  try {
    const result = await syncDevice(env.HISTORY_DB, parsed.value);
    console.log(`alerts sync ok: ${result.alerts} alert(s), ${parsed.value.environment}`);
    return json({ ok: true, alerts: result.alerts, checkEveryMinutes: ALERT_CHECK_EVERY_MINUTES });
  } catch (err) {
    console.error("alerts sync failed:", err);
    return json({ ok: false, error: "storage error" }, { status: 500 });
  }
}

async function handleUnregister(request: Request, storage: Storage): Promise<Response> {
  const body = await safeJson<{ pushToken?: string }>(request);
  if (!body?.pushToken) return badRequest("missing pushToken");
  await storage.deleteActivity(body.pushToken);
  return Response.json({ ok: true });
}

/**
 * GET /history?id=<entity>&range=day|week|month|quarter
 *
 * `day` answers with 10-minute samples, `week` and `month` with hourly
 * points (average plus low/high). Gaps mean the ride was closed.
 *
 * Older app builds send `name=` and `since=` instead; those still work
 * and get the same data, with the range inferred from `since`.
 */
async function handleHistory(url: URL, env: Env): Promise<Response> {
  const params = validateHistoryParams(url.searchParams);
  if (!params.ok) return badRequest(params.error);
  const { id, name, range, since, limit } = params.value;
  const cacheSeconds = HISTORY_CACHE_SECONDS[range];

  const entityId = id ?? (name ? await resolveEntityId(env.HISTORY_DB, name) : null);
  if (!entityId) return json({ ok: true, range, bucket: 0, samples: [] }, { cacheSeconds });

  const result = await queryHistory(env.HISTORY_DB, { entityId, range });
  let samples = result.samples;
  if (since !== undefined) samples = samples.filter((s) => s.at >= since);
  if (limit !== undefined && samples.length > limit) samples = samples.slice(-limit);
  return json({ ok: true, id: entityId, range, bucket: result.bucket, samples }, { cacheSeconds });
}

function badRequest(msg: string): Response {
  return json({ ok: false, error: msg }, { status: 400 });
}

function dailyWriteBudget(env: Env): number {
  const parsed = Number(env.HISTORY_DAILY_WRITE_BUDGET);
  return Number.isInteger(parsed) && parsed > 0 ? parsed : DEFAULT_DAILY_WRITE_BUDGET;
}

async function handleHealth(env: Env): Promise<Response> {
  const configured = {
    apnsHost: Boolean(env.APNS_HOST),
    apnsKey: Boolean(env.APNS_KEY),
    apnsKeyId: Boolean(env.APNS_KEY_ID),
    apnsTeamId: Boolean(env.APNS_TEAM_ID),
    apnsBundleId: Boolean(env.APNS_BUNDLE_ID),
    pushKv: Boolean(env.PUSH_KV),
    historyDb: Boolean(env.HISTORY_DB),
  };
  const ok = Object.values(configured).every(Boolean);
  // Sampler usage, so "is history still being collected, and how close
  // is it to the daily cap" is one curl away. One row read; the answer
  // is cached for a minute.
  let history: unknown = null;
  if (env.HISTORY_DB) {
    try {
      const usage = await readUsage(env.HISTORY_DB);
      history = {
        sampling: env.HISTORY_SAMPLING === "off" ? "off" : "on",
        ...usage,
        dailyWriteBudget: dailyWriteBudget(env),
      };
    } catch (err) {
      history = { error: err instanceof Error ? err.message : String(err) };
    }
  }
  let alerts: unknown = null;
  if (env.HISTORY_DB) {
    try {
      alerts = { pushes: env.ALERT_PUSHES === "off" ? "off" : "on", ...(await alertCounts(env.HISTORY_DB)) };
    } catch (err) {
      alerts = { error: err instanceof Error ? err.message : String(err) };
    }
  }
  return json({ ok, configured, history, alerts }, { status: ok ? 200 : 503, cacheSeconds: ok ? 60 : 0 });
}

function authorizedDebug(request: Request, env: Env): boolean {
  if (!env.DEBUG_TOKEN) return false;
  const auth = request.headers.get("authorization") ?? "";
  return auth === `Bearer ${env.DEBUG_TOKEN}`;
}

export interface HistoryParams {
  id?: string;
  name?: string;
  range: HistoryRange;
  /** Legacy only: drop samples older than this. */
  since?: number;
  /** Legacy only: keep at most this many (newest) samples. */
  limit?: number;
}

export function validateHistoryParams(searchParams: URLSearchParams):
  | { ok: true; value: HistoryParams }
  | { ok: false; error: string } {
  const id = searchParams.get("id")?.trim() || undefined;
  const name = searchParams.get("name")?.trim() || undefined;
  if (!id && !name) return { ok: false, error: "missing id or name" };
  if (id && !/^[A-Za-z0-9-]{1,64}$/.test(id)) return { ok: false, error: "bad id" };
  if (name && name.length > 120) return { ok: false, error: "name too long" };

  const rangeRaw = searchParams.get("range");
  if (rangeRaw !== null) {
    if (rangeRaw !== "day" && rangeRaw !== "week" && rangeRaw !== "month" && rangeRaw !== "quarter") {
      return { ok: false, error: "bad range" };
    }
    // The modern form: a fixed window, so the URL is stable and cacheable.
    return { ok: true, value: { id, name, range: rangeRaw } };
  }

  // Legacy form: ?name=…&since=<unix>&limit=<n>
  const now = Math.floor(Date.now() / 1000);
  const sinceRaw = searchParams.get("since");
  const since = sinceRaw === null ? now - RANGE_SECONDS.week : Number(sinceRaw);
  if (!Number.isInteger(since)) return { ok: false, error: "bad since" };
  if (since < now - 31 * 86400 || since > now + 300) return { ok: false, error: "since out of range" };
  const age = now - since;
  const range: HistoryRange = age <= 26 * 3600 ? "day" : age <= 8 * 86400 ? "week" : "month";

  const limitRaw = searchParams.get("limit");
  if (limitRaw === null) return { ok: true, value: { id, name, range, since } };
  const limit = Number(limitRaw);
  if (!Number.isInteger(limit) || limit < 1 || limit > 5000) {
    return { ok: false, error: "limit out of range" };
  }
  return { ok: true, value: { id, name, range, since, limit } };
}

/**
 * Per-IP limit through the Workers Rate Limiting binding. This used to
 * count in KV, which spent a KV write on every request against a free
 * allowance of 1,000 writes a day shared with Live Activity storage.
 */
async function rateLimit(request: Request, limiter: RateLimiter | undefined): Promise<Response | null> {
  if (!limiter) return null;
  const ip = request.headers.get("cf-connecting-ip") ?? "unknown";
  try {
    const { success } = await limiter.limit({ key: ip });
    if (success) return null;
  } catch {
    return null; // a limiter hiccup should not take the endpoint down
  }
  return json({ ok: false, error: "rate limit exceeded" }, { status: 429 });
}

async function safeJson<T>(request: Request): Promise<T | null> {
  try { return (await request.json()) as T; } catch { return null; }
}

// --------------- Cron logic ---------------

/**
 * Every-10-minutes cron job: sample running rides into D1 so the app can
 * chart wait history. See history.ts for how usage is kept bounded.
 */
async function runHistoryTick(env: Env): Promise<void> {
  if (env.HISTORY_SAMPLING === "off") {
    console.log("history tick: sampling is switched off (HISTORY_SAMPLING)");
    return;
  }
  try {
    const result = await sampleAllParks(env.HISTORY_DB, { dailyWriteBudget: dailyWriteBudget(env) });
    if (result.skipped === "budget") {
      console.warn("history tick: skipped, daily write budget reached");
      return;
    }
    console.log(
      `history tick: ${result.samples} samples across ${result.parks} parks, ` +
      `${result.rowsWritten} rows written` +
      (result.failures.length ? ` (failures: ${result.failures.join("; ")})` : ""),
    );
  } catch (err) {
    console.error("history tick failed:", err);
  }
}

/** Every other minute: send the wait alerts that crossed an edge. */
async function runAlertTick(env: Env): Promise<void> {
  if (env.ALERT_PUSHES === "off") return;
  try {
    const r = await checkAlerts(env.HISTORY_DB, env);
    if (r.alerts > 0) {
      console.log(
        `alert tick: ${r.alerts} alert(s) across ${r.parks} park(s), sent ${r.sent}` +
        (r.failed ? `, failed ${r.failed}` : "") +
        (r.removedDevices ? `, removed ${r.removedDevices} device(s)` : ""),
      );
    }
  } catch (err) {
    console.error("alert tick failed:", err);
  }
}

async function runCronTick(env: Env): Promise<void> {
  const storage = new Storage(env.PUSH_KV);
  const activities = await storage.listActivities();
  console.log(`cron tick: ${activities.length} active activit${activities.length === 1 ? "y" : "ies"}`);
  if (activities.length === 0) return;

  // Group by parkUUID so each park is fetched once, no matter how many
  // active activities point at rides in that park.
  const byPark = new Map<string, RegisteredActivity[]>();
  for (const a of activities) {
    const list = byPark.get(a.parkUUID) ?? [];
    list.push(a);
    byPark.set(a.parkUUID, list);
  }

  // Fan out park fetches; one failed park shouldn't block the others.
  const parkResults = await Promise.allSettled(
    [...byPark.keys()].map(async (uuid) => ({ uuid, live: await fetchPark(uuid) })),
  );
  const liveByPark = new Map<string, LiveAttraction[]>();
  for (const r of parkResults) {
    if (r.status === "fulfilled") liveByPark.set(r.value.uuid, r.value.live);
    else console.error("park fetch failed:", r.reason);
  }

  // Push per activity. We dedupe pushes against the last sample for
  // the attraction — if nothing changed, no push (Apple recommends
  // ≤1 push/min anyway, but skipping no-ops saves battery and APNs quota).
  for (const [uuid, group] of byPark) {
    const live = liveByPark.get(uuid);
    if (!live) continue;
    for (const activity of group) {
      const match = live.find((l) => l.externalName === activity.attractionName);
      if (!match) {
        console.warn(`no live entry for "${activity.attractionName}" in park ${uuid}`);
        continue;
      }
      await pushIfChanged(env, storage, activity, match);
    }
  }
}

async function pushIfChanged(
  env: Env,
  storage: Storage,
  activity: RegisteredActivity,
  live: LiveAttraction,
): Promise<void> {
  const last = await storage.getLastWait(activity.attractionId);
  const noChange = last && last.wait === live.waitMinutes && last.status === live.status;
  // Heartbeat every 10 minutes even when nothing changed — keeps the
  // Live Activity from going stale (its staleDate is 30 min ahead).
  const heartbeatDue = !last || (Date.now() / 1000 - last.fetchedAt) > 10 * 60;
  if (noChange && !heartbeatDue) return;

  const state: ContentState = {
    attractionName: activity.attractionName,
    parkAccentHex: activity.parkAccentHex,
    currentWait: live.waitMinutes,
    startedAt: activity.startedAt,
    lastUpdatedAt: Math.floor(Date.now() / 1000),
  };

  const result = await sendLiveActivityUpdate({
    env,
    pushToken: activity.pushToken,
    contentState: state,
    event: "update",
    staleAfterSeconds: 30 * 60,
  });
  console.log(
    `push ${result.ok ? "ok" : "FAIL"} ${result.status}` +
    `${result.reason ? ` (${result.reason})` : ""} ` +
    `attractionId=${activity.attractionId} wait=${live.waitMinutes ?? "—"} status=${live.status}`,
  );

  if (!result.ok) {
    // 410 Gone = token retired (user ended the activity or it expired).
    // Drop the entry; we'll be re-registered if the user starts another.
    if (result.status === 410 || result.reason === "BadDeviceToken" || result.reason === "Unregistered") {
      console.log(`token retired (${result.reason ?? result.status}), dropping`, activity.activityId);
      await storage.deleteActivity(activity.pushToken);
      return;
    }
    console.error(`APNs error ${result.status} (${result.reason ?? "?"}) for`, activity.activityId);
    return;
  }

  await storage.putLastWait(activity.attractionId, {
    wait: live.waitMinutes,
    status: live.status,
    fetchedAt: Math.floor(Date.now() / 1000),
  });
}
