import { describe, expect, it } from "vitest";
import {
  DEFAULT_TIMEZONE,
  formatAge,
  formatDateOnly,
  formatInTimezone,
  isValidTimezone,
  localDateRangeToUtc,
  localDayStartUtc,
  nowUtcIso,
  utcIsoToDatetimeLocalValue,
} from "@/lib/time";

describe("Waktu — UTC disimpan, Asia/Jakarta dirender (Keputusan #13)", () => {
  it("timezone default adalah Asia/Jakarta", () => {
    expect(DEFAULT_TIMEZONE).toBe("Asia/Jakarta");
  });

  it("formatInTimezone menggeser UTC +7 jam ke WIB", () => {
    // 2026-11-19T00:00:00Z = 19 Nov 2026 07:00 WIB.
    const out = formatInTimezone("2026-11-19T00:00:00.000Z", "Asia/Jakarta", "id-ID");
    expect(out).toContain("19 Nov 2026");
    expect(out).toContain("07.00");
  });

  it("formatDateOnly memakai nama hari/bulan Indonesia", () => {
    const out = formatDateOnly("2026-11-19T00:00:00.000Z", "Asia/Jakarta", "id-ID");
    expect(out).toContain("Kamis");
    expect(out).toContain("19 November 2026");
  });

  it("tanggal tidak valid tidak melempar, memberi pesan", () => {
    expect(formatInTimezone("bukan-tanggal")).toBe("tanggal tidak valid");
  });

  it("isValidTimezone menolak zona waktu karangan", () => {
    expect(isValidTimezone("Asia/Jakarta")).toBe(true);
    expect(isValidTimezone("Mars/Olympus")).toBe(false);
  });

  it("nowUtcIso berakhiran Z (UTC)", () => {
    expect(nowUtcIso()).toMatch(/Z$/);
  });

  it("formatAge memakai Bahasa Indonesia relatif (panel Antrean persetujuan)", () => {
    const now = new Date("2026-11-20T10:00:00.000Z");
    expect(formatAge("2026-11-20T09:59:30.000Z", now)).toBe("baru saja");
    expect(formatAge("2026-11-20T09:45:00.000Z", now)).toBe("15 menit lalu");
    expect(formatAge("2026-11-20T07:00:00.000Z", now)).toBe("3 jam lalu");
    expect(formatAge("2026-11-18T10:00:00.000Z", now)).toBe("2 hari lalu");
    // Di atas 30 hari tampil tanggal saja (bukan "45 hari lalu").
    expect(formatAge("2026-10-01T10:00:00.000Z", now)).toContain("Oktober 2026");
    expect(formatAge("bukan-tanggal", now)).toBe("tanggal tidak valid");
  });
});

describe("Batch S-3 - utcIsoToDatetimeLocalValue (S-11)", () => {
  it("memakai zona workspace, bukan zona browser", () => {
    expect(utcIsoToDatetimeLocalValue("2026-11-20T02:00:00.000Z", "Asia/Jakarta")).toBe(
      "2026-11-20T09:00",
    );
    expect(utcIsoToDatetimeLocalValue("2026-11-20T02:00:00.000Z", "UTC")).toBe("2026-11-20T02:00");
    expect(utcIsoToDatetimeLocalValue(null, "Asia/Jakarta")).toBe("");
    expect(utcIsoToDatetimeLocalValue("bukan-tanggal", "Asia/Jakarta")).toBe("");
  });

  it("zona tak dikenal tidak melempar, memakai jam lokal browser", () => {
    expect(utcIsoToDatetimeLocalValue("2026-11-20T02:00:00.000Z", "Zona/Ngawur")).toHaveLength(16);
  });
});

describe("localDayStartUtc / localDateRangeToUtc (Batch S-7: F-14)", () => {
  it("awal hari WIB (UTC+7) = 17:00 UTC hari sebelumnya", () => {
    expect(localDayStartUtc("2026-11-21", "Asia/Jakarta")).toBe("2026-11-20T17:00:00.000Z");
  });

  it("awal hari UTC = 00:00 UTC hari itu", () => {
    expect(localDayStartUtc("2026-11-21", "UTC")).toBe("2026-11-21T00:00:00.000Z");
  });

  it("zona ber-DST: awal hari New York 21 Nov 2026 (EST, UTC-5)", () => {
    expect(localDayStartUtc("2026-11-21", "America/New_York")).toBe("2026-11-21T05:00:00.000Z");
  });

  it("rentang satu hari WIB 21 Nov = [20 Nov 17:00Z, 21 Nov 17:00Z)", () => {
    expect(localDateRangeToUtc("2026-11-21", "2026-11-21", "Asia/Jakarta")).toEqual({
      fromUtc: "2026-11-20T17:00:00.000Z",
      toUtc: "2026-11-21T17:00:00.000Z",
    });
  });

  it("rentang memakai zona default Asia/Jakarta bila zona tidak diisi", () => {
    expect(localDateRangeToUtc("2026-11-21", "2026-11-21")).toEqual({
      fromUtc: "2026-11-20T17:00:00.000Z",
      toUtc: "2026-11-21T17:00:00.000Z",
    });
  });

  it("job 21 Nov 00:30 WIB (20 Nov 17:30 UTC) masuk dalam rentang 21 Nov WIB", () => {
    const { fromUtc, toUtc } = localDateRangeToUtc("2026-11-21", "2026-11-21", "Asia/Jakarta");
    const job = new Date("2026-11-20T17:30:00.000Z").getTime();
    expect(job).toBeGreaterThanOrEqual(new Date(fromUtc).getTime());
    expect(job).toBeLessThan(new Date(toUtc).getTime());
  });
});
