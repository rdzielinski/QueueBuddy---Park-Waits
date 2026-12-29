-- QueueBuddy wait-history schema (v2). Safe to run more than once.
--
--   npx wrangler d1 execute queuebuddy_history --remote --file schema.sql
--
-- See src/history.ts for why the tables look like this: every table is
-- WITHOUT ROWID with no secondary index on the hot path, so one sample
-- is one row written against D1's 100,000-rows-written-a-day free cap.

-- One row per running ride per 10-minute tick. Kept 26 hours.
-- wait_minutes is NULL when the ride was DOWN.
CREATE TABLE IF NOT EXISTS samples_raw (
  entity_id TEXT NOT NULL,
  sampled_at INTEGER NOT NULL,
  wait_minutes INTEGER,
  PRIMARY KEY (entity_id, sampled_at)
) WITHOUT ROWID;

-- One row per ride per hour it was running. Kept 90 days.
-- avg/min/max are NULL when every sample in the hour was DOWN.
CREATE TABLE IF NOT EXISTS samples_hourly (
  entity_id TEXT NOT NULL,
  hour_start INTEGER NOT NULL,
  avg_wait INTEGER,
  min_wait INTEGER,
  max_wait INTEGER,
  samples INTEGER NOT NULL,
  down_samples INTEGER NOT NULL,
  PRIMARY KEY (entity_id, hour_start)
) WITHOUT ROWID;

-- ThemeParks.wiki entity id → current name. A few hundred rows, written
-- only when a ride first appears or is renamed. The name index serves
-- older app versions that look history up by name.
CREATE TABLE IF NOT EXISTS attractions (
  entity_id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  park_uuid TEXT NOT NULL
) WITHOUT ROWID;

CREATE INDEX IF NOT EXISTS attractions_name_idx ON attractions (name);

-- Rows the sampler wrote each UTC day, for the daily write budget.
CREATE TABLE IF NOT EXISTS usage_daily (
  day TEXT PRIMARY KEY,
  rows_written INTEGER NOT NULL,
  ticks INTEGER NOT NULL,
  last_tick_at INTEGER NOT NULL
) WITHOUT ROWID;

-- Wait alerts pushed by the worker (src/alerts.ts). One row per phone.
-- quiet_start/quiet_end are minutes from local midnight, NULL when off.
CREATE TABLE IF NOT EXISTS alert_devices (
  device_token TEXT PRIMARY KEY,
  environment TEXT NOT NULL,
  time_zone TEXT NOT NULL,
  quiet_start INTEGER,
  quiet_end INTEGER,
  updated_at INTEGER NOT NULL
) WITHOUT ROWID;

-- One row per alert. below/down are the edge state from the last check
-- (NULL until the first one), so each crossing notifies once.
CREATE TABLE IF NOT EXISTS alert_subs (
  device_token TEXT NOT NULL,
  entity_id TEXT NOT NULL,
  park_uuid TEXT NOT NULL,
  name TEXT NOT NULL,
  threshold INTEGER NOT NULL,
  below INTEGER,
  down INTEGER,
  PRIMARY KEY (device_token, entity_id)
) WITHOUT ROWID;

-- The v1 table: one row per ride every 5 minutes, never pruned, keyed by
-- name, with a duplicate index. Nothing reads it any more.
DROP TABLE IF EXISTS wait_samples;
