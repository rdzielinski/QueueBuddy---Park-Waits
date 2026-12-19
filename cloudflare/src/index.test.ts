import { afterEach, describe, expect, it, vi } from "vitest";
import { validateHistoryParams } from "./index";

describe("validateHistoryParams", () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it("accepts the id + range form without any timestamp", () => {
    const result = validateHistoryParams(new URLSearchParams("id=abc-123&range=week"));
    expect(result).toEqual({ ok: true, value: { id: "abc-123", name: undefined, range: "week" } });
  });

  it("keeps the legacy name form working, defaulting to seven days", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-06-18T15:00:00Z"));
    const result = validateHistoryParams(new URLSearchParams("name=Space%20Mountain"));
    expect(result).toEqual({
      ok: true,
      value: { id: undefined, name: "Space Mountain", range: "week", since: 1_781_190_000 },
    });
  });

  it("infers the range from a legacy since value", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-06-18T15:00:00Z"));
    const now = 1_781_794_800;
    const range = (since: number) => {
      const r = validateHistoryParams(new URLSearchParams(`name=Ride&since=${since}`));
      return r.ok ? r.value.range : r.error;
    };
    expect(range(now - 24 * 3600)).toBe("day");
    expect(range(now - 7 * 86400)).toBe("week");
    expect(range(now - 30 * 86400)).toBe("month");
  });

  it("rejects invalid or excessive inputs", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-06-18T15:00:00Z"));
    const bad = (q: string) => validateHistoryParams(new URLSearchParams(q)).ok;
    expect(bad("")).toBe(false);
    expect(bad(`name=${"x".repeat(121)}`)).toBe(false);
    expect(bad("id=not%20an%20id&range=day")).toBe(false);
    expect(bad("id=abc&range=year")).toBe(false);
    expect(bad("id=abc&range=quarter")).toBe(true);
    expect(bad("name=Ride&since=tomorrow")).toBe(false);
    expect(bad("name=Ride&limit=5001")).toBe(false);
  });
});
