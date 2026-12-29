# QueueBuddy Push Worker

Cloudflare Worker that updates QueueBuddy's in-line Live Activities via
APNs every minute. Free-tier friendly: one cron tick per minute, a single
KV namespace, and no external dependencies (APNs JWTs are signed via
Web Crypto).

## Setup (one-time)

### 1. Apple Developer Portal

Generate an APNs Authentication Key (.p8 file):

1. <https://developer.apple.com/account/resources/authkeys/list>
2. **Create a Key** → check **Apple Push Notifications service (APNs)** → Continue
3. Download the `.p8` file (you can only download it once — keep it safe)
4. Note the **Key ID** (10 chars, shown on the key's detail page)
5. Note your **Team ID** (top-right of the developer portal)
6. Note the app's **Bundle ID** (matches `PRODUCT_BUNDLE_IDENTIFIER`
   in Xcode — for this app, `Dzielinski.QueueBuddy---Park-Waits`)

### 2. Install Wrangler and log in

```bash
cd cloudflare
npm install
npx wrangler login
```

### 3. Push secrets to the Worker

```bash
# .p8 contents — paste the entire file including the BEGIN/END lines
npx wrangler secret put APNS_KEY

# Short identifiers — just the literal strings from above
npx wrangler secret put APNS_KEY_ID
npx wrangler secret put APNS_TEAM_ID
npx wrangler secret put APNS_BUNDLE_ID
```

### 4. Deploy

```bash
npx wrangler deploy
```

Wrangler prints the deployed URL, something like
`https://queuebuddy-push.<subdomain>.workers.dev`. Copy that.

### 5. Tell the iOS app where the Worker lives

In `QueueBuddy - Park Waits/LiveActivityBackend.swift`, set
`LiveActivityBackend.baseURL` to the URL Wrangler printed.

### 6. (Dev only) Use the APNs sandbox

If you're building from Xcode to a device, push tokens are *sandbox*
tokens — Apple's production APNs server (`api.push.apple.com`) will
reject them. Override the host for dev:

```bash
npx wrangler deploy --var APNS_HOST:api.sandbox.push.apple.com
```

Or temporarily edit `wrangler.toml` and switch back before shipping.

## How it works

```
iOS app                Worker (cron, every 1m)             APNs
─────────              ────────────────────────             ─────
Live Activity          1. List active tokens in KV          Update push delivered;
starts with     ───►   2. Group by parkUUID                 ActivityKit refreshes
pushType: .token       3. Fetch waits from                  the lock-screen pin
Captures token         api.themeparks.wiki                  (no app code runs)
Sends to /register     4. Diff vs last sample
                       5. POST to APNs
                       6. Drop tokens on 410 Gone
Live Activity end ───► /unregister
```

## KV layout

| Key                          | Value                                   | Notes |
|------------------------------|-----------------------------------------|-------|
| `activity:<pushToken>`       | `RegisteredActivity` JSON              | One per active Live Activity |
| `lastwait:<attractionId>`    | `LastWaitSample` JSON                  | 24h TTL, used for push dedup |

## Cron cadence

`* * * * *` — every minute. Apple recommends ≤1 Live Activity push per
minute, so this is the floor; tighter wouldn't help. Pushes within a tick
are skipped when neither `wait` nor `status` changed since the previous
sample (heartbeat every 10 min to stop the activity going stale).

## Troubleshooting

- **APNs returns 403 `InvalidProviderToken`** — your `.p8` doesn't match
  the configured `APNS_KEY_ID` + `APNS_TEAM_ID`. Re-check the IDs.
- **APNs returns 400 `BadTopic`** — `APNS_BUNDLE_ID` is wrong, or the
  worker is appending the wrong topic suffix (must be
  `<bundle>.push-type.liveactivity`).
- **APNs returns 410 `Unregistered`** — token retired by Apple. The
  worker handles this and deletes the entry.
- **Cron isn't firing** — check `npx wrangler tail` to see live logs.
  Cron triggers don't fire when there are deploy-time errors.
- **Nothing pushes** — make sure the iOS app called `/register`. Hit
  `https://<your-worker>/health` to confirm the Worker is reachable.

## Wait history

The same Worker samples every running ride every 10 minutes into D1 and
serves it to the app's history chart:

```
GET /history?id=<themeparks.wiki entity id>&range=day|week|month|quarter
```

`day` returns 10-minute samples, `week`, `month` and `quarter` (90 days) return hourly points
(average, low, high). Gaps mean the ride was closed. Older app builds
that send `name=` and `since=` still work.

First-time setup, and after any change to `schema.sql`:

```sh
npx wrangler d1 execute queuebuddy_history --remote --file schema.sql
npx wrangler deploy
```

### Staying inside the free tier

D1's free plan allows 100,000 rows written and 5 million rows read a day
across the account, and fails queries once a cap is hit. The sampler is
built around that (details in `src/history.ts`):

- only running rides are written, so a full day is at most roughly 35,000 rows
  written, and nights cost almost nothing
- raw samples are kept 26 hours, hourly rollups 90 days, so storage stays
  at a few tens of megabytes
- `HISTORY_DAILY_WRITE_BUDGET` (default 60,000) stops the sampler for the
  rest of the UTC day if writes ever reach it
- `HISTORY_SAMPLING = "off"` pauses sampling entirely
- `/history` answers are cached at the edge (5 minutes for `day`, up to
  an hour for `month`), and rate limiting uses the Workers Rate Limiting
  binding rather than KV

`GET /health` reports today's usage:

```json
"history": { "sampling": "on", "day": "2026-12-16", "rowsWritten": 307,
             "ticks": 1, "lastTickAt": 1797445086, "dailyWriteBudget": 60000 }
```

If `lastTickAt` is more than about 20 minutes old during park hours, the
sampler is not running: check `npx wrangler tail`.

## Wait alerts

The app can only check waits while iOS lets it run. So the app hands its
alert list to the worker, and the worker sends the notification.

- `POST /alerts/sync` replaces one phone's alerts:
  `{ deviceToken, environment: "production" | "sandbox", timeZone,
  quietStart?, quietEnd?, alerts: [{ entityId, parkUUID, name, threshold }] }`.
  An empty `alerts` list removes the phone. `POST /alerts/remove
  { deviceToken }` does the same.
- Every other minute the per-minute cron reads every alert, fetches each
  park that has one, and pushes on an edge: the wait crossing to at or
  below the threshold, the ride going down, the ride coming back.
- `environment` picks the APNs host per phone, so a build run from Xcode
  (sandbox token) and a TestFlight build (production token) both work
  against the same deployment. `APNS_HOST` only affects Live Activities.
- A phone whose token APNs rejects is removed. Quiet hours are applied in
  the phone's own time zone.
- `GET /health` reports `alerts: { pushes, devices, alerts }`. Set
  `ALERT_PUSHES = "off"` in `wrangler.toml` to stop sending.

The tables are `alert_devices` and `alert_subs` in the history database
(`schema.sql`). A check writes only the rows whose state changed.
