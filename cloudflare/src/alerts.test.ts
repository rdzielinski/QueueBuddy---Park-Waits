import { describe, expect, it } from "vitest";
import { alertText, evaluate, inQuietHours, localMinuteOfDay, validateSync } from "./alerts";

const live = (status: string, waitMinutes: number | null) => ({ status, waitMinutes });
const MK = "75ea578a-adc8-4116-a54d-dccb60765ef9";
const token = "a".repeat(64);

describe("evaluate", () => {
  it("fires once when the wait crosses to the threshold, then re-arms above it", () => {
    let r = evaluate(live("OPERATING", 45), 30, null);
    expect(r.fire).toEqual([]);
    r = evaluate(live("OPERATING", 30), 30, r.state);
    expect(r.fire).toEqual(["wait"]);
    r = evaluate(live("OPERATING", 20), 30, r.state);
    expect(r.fire).toEqual([]);
    r = evaluate(live("OPERATING", 35), 30, r.state);
    expect(r.fire).toEqual([]);
    r = evaluate(live("OPERATING", 25), 30, r.state);
    expect(r.fire).toEqual(["wait"]);
  });

  it("fires straight away for a new alert on a ride already under the threshold", () => {
    expect(evaluate(live("OPERATING", 5), 30, null).fire).toEqual(["wait"]);
  });

  it("re-arms when the ride closes or stops posting a wait", () => {
    const below = { below: true, down: false };
    expect(evaluate(live("CLOSED", null), 30, below).state.below).toBe(false);
    expect(evaluate(live("OPERATING", null), 30, below).state.below).toBe(false);
  });

  it("announces a breakdown once and the recovery once, without a second wait alert", () => {
    let r = evaluate(live("DOWN", null), 30, { below: false, down: false });
    expect(r.fire).toEqual(["down"]);
    r = evaluate(live("DOWN", null), 30, r.state);
    expect(r.fire).toEqual([]);
    r = evaluate(live("OPERATING", 10), 30, r.state);
    expect(r.fire).toEqual(["back"]);
    expect(r.state).toEqual({ below: true, down: false });
  });

  it("does not call the morning opening a recovery", () => {
    let r = evaluate(live("DOWN", null), 30, { below: false, down: false });
    r = evaluate(live("CLOSED", null), 30, r.state);
    r = evaluate(live("OPERATING", 60), 30, r.state);
    expect(r.fire).toEqual([]);
  });
});

describe("alertText", () => {
  it("names the wait and the threshold", () => {
    expect(alertText("wait", "Space Mountain", live("OPERATING", 25), 30).body)
      .toBe("Space Mountain is down to 25 min (your alert: 30 or less).");
    expect(alertText("wait", "PeopleMover", live("OPERATING", 0), 30).body).toBe("PeopleMover is a walk-on right now.");
    expect(alertText("back", "Test Track", live("OPERATING", 40), 30).body).toBe("Test Track is back open with a 40 min wait.");
  });
});

describe("quiet hours", () => {
  it("reads the local minute in the device's zone", () => {
    // 2026-06-18 15:00:00 UTC is 11:00 in New York (EDT).
    expect(localMinuteOfDay(1_781_794_800, "America/New_York")).toBe(11 * 60);
    expect(localMinuteOfDay(1_781_794_800, "America/Chicago")).toBe(10 * 60);
  });

  it("handles windows that wrap midnight", () => {
    expect(inQuietHours(23 * 60, 22 * 60, 8 * 60)).toBe(true);
    expect(inQuietHours(7 * 60, 22 * 60, 8 * 60)).toBe(true);
    expect(inQuietHours(12 * 60, 22 * 60, 8 * 60)).toBe(false);
    expect(inQuietHours(12 * 60, null, null)).toBe(false);
  });
});

describe("validateSync", () => {
  const alert = { entityId: "b2260923-9315-40fd-9c6b-44dd811dbe64", parkUUID: MK, name: "Space Mountain", threshold: 30 };
  const base = { deviceToken: token.toUpperCase(), environment: "sandbox", timeZone: "America/Chicago", alerts: [alert] };

  it("accepts a normal request and lower-cases the token", () => {
    const r = validateSync(base);
    expect(r.ok && r.value.deviceToken).toBe(token);
    expect(r.ok && r.value.alerts).toEqual([alert]);
  });

  it("allows an empty list, which removes the device", () => {
    expect(validateSync({ ...base, alerts: [] }).ok).toBe(true);
  });

  it("rejects junk", () => {
    expect(validateSync({ ...base, deviceToken: "short" }).ok).toBe(false);
    expect(validateSync({ ...base, environment: "prod" }).ok).toBe(false);
    expect(validateSync({ ...base, alerts: [{ ...alert, parkUUID: "not-a-park" }] }).ok).toBe(false);
    expect(validateSync({ ...base, alerts: [{ ...alert, threshold: 2.5 }] }).ok).toBe(false);
    expect(validateSync({ ...base, quietStart: 1320 }).ok).toBe(false);
    expect(validateSync({ ...base, alerts: Array(51).fill(alert) }).ok).toBe(false);
  });

  it("falls back to park time for an unknown zone", () => {
    const r = validateSync({ ...base, timeZone: "Mars/Olympus" });
    expect(r.ok && r.value.timeZone).toBe("America/New_York");
  });
});
