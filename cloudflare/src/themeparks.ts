/**
 * Minimal wrapper around the ThemeParks.wiki live endpoint, scoped to
 * the fields we need to push to a Live Activity. The full schema is
 * larger; we ignore the rest.
 *
 * One park's worth of live data per call. Callers should batch by park
 * (fan out concurrently) — never one request per attraction.
 */

export interface LiveAttraction {
  externalId: string; // ThemeParks.wiki entity id; stable across renames and overlays
  externalName: string; // matched against the activity's stored attractionName
  waitMinutes: number | null;
  status: string; // "OPERATING" / "DOWN" / "CLOSED" / "REFURBISHMENT"
}

interface TPWLiveResponse {
  liveData: TPWEntity[];
}
interface TPWEntity {
  id: string;
  name: string;
  entityType: string;
  status?: string;
  queue?: { STANDBY?: { waitTime?: number | null } };
}

const BASE = "https://api.themeparks.wiki/v1";
const FETCH_TIMEOUT_MS = 8_000;
const RETRY_DELAY_MS = 250;

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

export async function fetchPark(parkUUID: string): Promise<LiveAttraction[]> {
  const res = await fetchWithRetry(`${BASE}/entity/${parkUUID}/live`, {
    headers: { Accept: "application/json", "User-Agent": "QueueBuddy-Push-Worker/1.0" },
  });
  if (!res.ok) {
    throw new Error(`themeparks.wiki ${parkUUID}: HTTP ${res.status}`);
  }
  const body = (await res.json()) as TPWLiveResponse;
  return body.liveData
    .filter((e) => e.entityType === "ATTRACTION")
    .map((e) => ({
      externalId: e.id,
      externalName: e.name,
      waitMinutes: e.queue?.STANDBY?.waitTime ?? null,
      status: normalizeStatus(e.status),
    }));
}

export function normalizeStatus(status: string | undefined): string {
  return (status ?? "UNKNOWN").trim().toUpperCase() || "UNKNOWN";
}

async function fetchWithRetry(input: RequestInfo | URL, init: RequestInit, attempts = 2): Promise<Response> {
  let lastError: unknown;
  for (let attempt = 1; attempt <= attempts; attempt++) {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort("themeparks timeout"), FETCH_TIMEOUT_MS);
    try {
      const res = await fetch(input, { ...init, signal: controller.signal });
      if (res.status < 500 || attempt === attempts) return res;
      lastError = new Error(`themeparks 5xx: HTTP ${res.status}`);
    } catch (err) {
      lastError = err;
      if (attempt === attempts) break;
    } finally {
      clearTimeout(timeout);
    }
    await sleep(RETRY_DELAY_MS * attempt);
  }
  throw lastError instanceof Error ? lastError : new Error(String(lastError));
}
