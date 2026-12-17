import { describe, expect, it } from "vitest";
import { normalizeStatus } from "./themeparks";

describe("normalizeStatus", () => {
  it("normalizes upstream status values", () => {
    expect(normalizeStatus(" operating ")).toBe("OPERATING");
    expect(normalizeStatus("")).toBe("UNKNOWN");
    expect(normalizeStatus(undefined)).toBe("UNKNOWN");
  });
});
