/**
 * Uji unit batch S-5 - tests/approval-s5-fixes.test.ts (F-06, F-09).
 * Berjalan TANPA database live: menguji cermin aplikasi dari aturan
 * migrasi 0040 (SLA 3 hari, allowlist field kritis).
 */
import { describe, expect, it } from "vitest";

import {
  APPROVAL_SLA_DAYS,
  DEFAULT_CRITICAL_FIELDS,
  approvalRequestAge,
} from "../features/approval/constants";
import { APPROVAL_CRITICAL_FIELDS, updateApprovalSettingsSchema } from "../lib/validation/schemas";

const WORKSPACE_ID = "11111111-1111-4111-8111-111111111111";

function isoDaysAgo(days: number): string {
  return new Date(Date.now() - days * 86_400_000).toISOString();
}

describe("batch S-5: umur request approval (F-06)", () => {
  it("SLA default adalah 3 hari", () => {
    expect(APPROVAL_SLA_DAYS).toBe(3);
  });

  it("menampilkan umur 4 hari dan menandai basi saat SLA terlampaui", () => {
    const result = approvalRequestAge({
      submitted_at: isoDaysAgo(4),
      due_at: null,
    });
    expect(result.label).toBe("4 hari");
    expect(result.isOverdue).toBe(true);
  });

  it("menampilkan 1 hari dan belum basi untuk request berumur 1 hari", () => {
    const result = approvalRequestAge({
      submitted_at: isoDaysAgo(1),
      due_at: null,
    });
    expect(result.label).toBe("1 hari");
    expect(result.isOverdue).toBe(false);
  });

  it("menampilkan kurang dari 1 hari untuk request baru", () => {
    const result = approvalRequestAge({
      submitted_at: new Date().toISOString(),
      due_at: null,
    });
    expect(result.label).toBe("kurang dari 1 hari");
    expect(result.isOverdue).toBe(false);
  });

  it("menandai basi saat due_at sudah lewat meski umur di bawah SLA", () => {
    const result = approvalRequestAge({
      submitted_at: isoDaysAgo(1),
      due_at: isoDaysAgo(0.5),
    });
    expect(result.isOverdue).toBe(true);
  });

  it("tidak menandai basi saat due_at masih di masa depan", () => {
    const result = approvalRequestAge({
      submitted_at: isoDaysAgo(1),
      due_at: new Date(Date.now() + 86_400_000).toISOString(),
    });
    expect(result.isOverdue).toBe(false);
  });
});

describe("batch S-5: allowlist field kritis (F-09)", () => {
  it("allowlist Zod sama dengan DEFAULT_CRITICAL_FIELDS", () => {
    expect([...APPROVAL_CRITICAL_FIELDS].sort()).toEqual([...DEFAULT_CRITICAL_FIELDS].sort());
  });

  it("menerima daftar field kritis yang valid", () => {
    const parsed = updateApprovalSettingsSchema.parse({
      workspaceId: WORKSPACE_ID,
      criticalFields: "script, caption",
    });
    expect(parsed.criticalFields).toBe("script, caption");
  });

  it("menolak field di luar allowlist", () => {
    const result = updateApprovalSettingsSchema.safeParse({
      workspaceId: WORKSPACE_ID,
      criticalFields: "script, foo",
    });
    expect(result.success).toBe(false);
  });

  it("menolak daftar kosong", () => {
    expect(
      updateApprovalSettingsSchema.safeParse({
        workspaceId: WORKSPACE_ID,
        criticalFields: "",
      }).success,
    ).toBe(false);
    expect(
      updateApprovalSettingsSchema.safeParse({
        workspaceId: WORKSPACE_ID,
        criticalFields: " ",
      }).success,
    ).toBe(false);
  });
});
