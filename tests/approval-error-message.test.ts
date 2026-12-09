/**
 * Unit test pemetaan pesan galat submit approval — tests/approval-error-message.test.ts (P0-5).
 * Murni (tanpa DB): pesan RPC/action yang sudah Bahasa Indonesia diteruskan,
 * pesan teknis/Inggris dipetakan, pesan mentah tidak pernah lolos ke UI.
 */
import { describe, expect, it } from "vitest";
import { formatApprovalError } from "@/lib/format-approval-error";

describe("formatApprovalError (P0-5)", () => {
  it("meneruskan pesan RPC yang sudah Bahasa Indonesia apa adanya", () => {
    expect(formatApprovalError("Sudah ada request approval aktif untuk versi ini.")).toBe(
      "Sudah ada request approval aktif untuk versi ini.",
    );
    expect(formatApprovalError("Konten harus berstatus Disetujui (internal).")).toBe(
      "Konten harus berstatus Disetujui (internal).",
    );
  });

  it("memetakan duplikat/konflik ke pesan Indonesia", () => {
    expect(formatApprovalError("duplicate key value violates unique constraint")).toBe(
      "Sudah ada request approval aktif untuk versi ini.",
    );
  });

  it("memetakan PGRST116/tidak ditemukan ke pesan Indonesia", () => {
    expect(formatApprovalError("PGRST116: The result contains 0 rows")).toBe(
      "Konten atau versi yang diajukan tidak ditemukan.",
    );
  });

  it("memetakan pesan izin ke pesan Indonesia", () => {
    expect(formatApprovalError("permission denied for table approval_requests")).toBe(
      "Peran Anda tidak boleh mengajukan konten untuk approval.",
    );
  });

  it("menyamarkan pesan database mentah ke pesan umum", () => {
    expect(formatApprovalError('column "foo" does not exist')).toBe("Gagal mengajukan approval.");
    expect(formatApprovalError('ERROR: syntax error at or near "SELECT"')).toBe(
      "Gagal mengajukan approval.",
    );
  });

  it("pesan kosong/null kembali ke pesan umum", () => {
    expect(formatApprovalError("")).toBe("Gagal mengajukan approval.");
    expect(formatApprovalError(null)).toBe("Gagal mengajukan approval.");
    expect(formatApprovalError(undefined)).toBe("Gagal mengajukan approval.");
  });
});
