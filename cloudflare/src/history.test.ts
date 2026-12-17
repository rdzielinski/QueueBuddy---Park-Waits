import { describe, expect, it } from "vitest";
import { alignTo, mergeRecentHours, shouldRecord, utcDay } from "./history";

const ride = (status: string, waitMinutes: number | null, externalId = "e1") => ({
  externalId, externalName: "Ride", status, waitMinutes,
});

describe("shouldRecord", () => {
  it("keeps running rides with a posted wait, including zero", () => {
    expect(shouldRecord(ride("OPERATING", 45))).toBe(true);
    expect(shouldRecord(ride("OPERATING", 0))).toBe(true);
  });

  it("keeps rides that are down", () => {
    expect(shouldRecord(ride("DOWN", null))).toBe(true);
  });

  it("skips closed rides, shows with no posted wait, and rides with no id", () => {
    expect(shouldRecord(ride("CLOSED", null))).toBe(false);
    expect(shouldRecord(ride("REFURBISHMENT", null))).toBe(false);
    expect(shouldRecord(ride("OPERATING", null))).toBe(false);
    expect(shouldRecord(ride("OPERATING", 30, ""))).toBe(false);
  });
});

describe("time helpers", () => {
  it("aligns to the start of the bucket", () => {
    expect(alignTo(1_781_794_859, 600)).toBe(1_781_794_800);
    expect(alignTo(1_781_794_800, 600)).toBe(1_781_794_800);
    expect(alignTo(1_781_794_859, 3600)).toBe(1_781_794_800);
  });

  it("names the UTC day", () => {
    expect(utcDay(1_781_794_800)).toBe("2026-06-18");
  });
});

describe("mergeRecentHours", () => {
  const H = 3600;
  const hourly = [
    { at: 10 * H, wait: 30, lo: 25, hi: 35, status: "OPERATING" as const },
    { at: 11 * H, wait: 40, lo: 35, hi: 45, status: "OPERATING" as const },
  ];

  it("adds hours the rollup has not produced yet", () => {
    const merged = mergeRecentHours(hourly, [
      { at: 11 * H + 600, wait: 99 },          // already rolled up: ignored
      { at: 12 * H, wait: 50 },
      { at: 12 * H + 600, wait: 60 },
      { at: 13 * H, wait: 20 },
    ]);
    expect(merged.map((p) => p.at)).toEqual([10 * H, 11 * H, 12 * H, 13 * H]);
    expect(merged[1].wait).toBe(40);
    expect(merged[2]).toEqual({ at: 12 * H, wait: 55, lo: 50, hi: 60, status: "OPERATING" });
    expect(merged[3]).toEqual({ at: 13 * H, wait: 20, lo: 20, hi: 20, status: "OPERATING" });
  });

  it("marks an hour with only down samples as down", () => {
    const merged = mergeRecentHours([], [{ at: 5 * H, wait: null }, { at: 5 * H + 600, wait: null }]);
    expect(merged).toEqual([{ at: 5 * H, wait: null, status: "DOWN" }]);
  });

  it("averages only the posted waits in a mixed hour", () => {
    const merged = mergeRecentHours([], [{ at: 5 * H, wait: null }, { at: 5 * H + 600, wait: 40 }]);
    expect(merged).toEqual([{ at: 5 * H, wait: 40, lo: 40, hi: 40, status: "OPERATING" }]);
  });
});
