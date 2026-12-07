/**
 * Uji batch S-9 - tests/batch-s9-fixes.test.ts (S-1, S-2, S-3, S-4, S-5, S-7).
 * Berjalan TANPA database live: menguji fungsi murni (nada toast/status,
 * deteksi klik-di-luar) dan asersi sumber (loading, metadata, favicon,
 * copy beranda, dialog konfirmasi).
 */
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

import { isOutsideClick } from "../components/ui/Dialog";
import { statusTone, toastTone } from "../components/ui/Toast";

const ROOT = fileURLToPath(new URL("..", import.meta.url));

function src(rel: string): string {
  return readFileSync(join(ROOT, rel), "utf8");
}

describe("batch S-9: nada toast/status (S-2)", () => {
  it("sukses memakai role status + teal-gelap", () => {
    const tone = toastTone("success");
    expect(tone.role).toBe("status");
    expect(tone.icon).toBe("✓");
    expect(tone.iconLabel).toBe("Berhasil");
    expect(tone.className).toContain("bg-teal-700");
    expect(tone.className).not.toContain("rose");
  });

  it("galat memakai role alert + rose-gelap", () => {
    const tone = toastTone("error");
    expect(tone.role).toBe("alert");
    expect(tone.icon).toBe("!");
    expect(tone.iconLabel).toBe("Gagal");
    expect(tone.className).toContain("bg-rose-700");
    expect(tone.className).not.toContain("teal");
  });

  it("status inline membedakan sukses (teal) dan galat (rose)", () => {
    const ok = statusTone(true);
    const err = statusTone(false);
    expect(ok.role).toBe("status");
    expect(ok.className).toContain("text-teal-800");
    expect(err.role).toBe("alert");
    expect(err.className).toContain("text-[var(--mt-rose-700)]");
    expect(ok.className).not.toBe(err.className);
  });
});

describe("batch S-9: klik-di-luar Popover (S-1)", () => {
  it("klik di dalam wadah bukan klik-di-luar", () => {
    const inside = {} as unknown as Node;
    const container = { contains: (node: Node | null) => node === inside };
    expect(isOutsideClick(inside, container)).toBe(false);
  });

  it("klik di luar wadah adalah klik-di-luar", () => {
    const inside = {} as unknown as Node;
    const outside = {} as unknown as Node;
    const container = { contains: (node: Node | null) => node === inside };
    expect(isOutsideClick(outside, container)).toBe(true);
  });

  it("target atau wadah null bukan klik-di-luar", () => {
    const inside = {} as unknown as Node;
    const container = { contains: (node: Node | null) => node === inside };
    expect(isOutsideClick(null, container)).toBe(false);
    expect(isOutsideClick(inside, null)).toBe(false);
    expect(isOutsideClick(null, null)).toBe(false);
  });
});

describe("batch S-9: loading mengumumkan untuk screen reader (S-4)", () => {
  const loadingFiles = [
    "app/(app)/loading.tsx",
    "app/(app)/dashboard/loading.tsx",
    "app/(app)/board/loading.tsx",
    "app/(app)/konten/loading.tsx",
    "app/(app)/konten/[id]/loading.tsx",
  ];
  it.each(loadingFiles)(
    "%s memuat role=status sebelum pembungkus aria-hidden",
    (rel) => {
      const text = src(rel);
      const statusIdx = text.indexOf("role=\"status\"");
      const hiddenIdx = text.indexOf("aria-hidden");
      expect(statusIdx).toBeGreaterThanOrEqual(0);
      expect(hiddenIdx === -1 || statusIdx < hiddenIdx).toBe(true);
    },
  );
});

describe("batch S-9: judul tab + favicon (S-3)", () => {
  it("layout memakai template judul dan ToastProvider", () => {
    const text = src("app/layout.tsx");
    expect(text).toContain("%s — MaTive");
    expect(text).toContain("ToastProvider");
  });

  it("halaman Dashboard dan Kalender punya metadata sendiri", () => {
    const dash = src("app/(app)/dashboard/page.tsx");
    expect(dash).toContain("export const metadata");
    expect(dash).toContain("Dashboard");
    const kal = src("app/(app)/kalender/page.tsx");
    expect(kal).toContain("export const metadata");
    expect(kal).toContain("Kalender");
  });

  it("favicon dan ikon aplikasi tersedia", () => {
    expect(existsSync(join(ROOT, "app/favicon.ico"))).toBe(true);
    expect(existsSync(join(ROOT, "app/icon.png"))).toBe(true);
  });
});

describe("batch S-9: copy beranda publik sudah live (S-7)", () => {
  it("tidak lagi menyebut Phase 1 (DRAF) atau modul menyusul", () => {
    const text = src("app/page.tsx");
    expect(text).not.toContain("Phase 1 (DRAF)");
    expect(text).not.toContain("menyusul");
    expect(text).toContain("sudah live");
  });
});

describe("batch S-9: konfirmasi hapus anggota / cabut undangan (S-5)", () => {
  it("Hapus anggota dan Cabut undangan memakai Dialog konfirmasi", () => {
    const text = src("app/(app)/pengaturan/anggota/AnggotaClient.tsx");
    expect(text).toContain("Hapus anggota?");
    expect(text).toContain("Cabut undangan?");
    expect(text).toContain("initialFocusRef");
    expect(text).toContain("RevokeInvitationForm");
    expect(text).toContain("useToast");
    expect(text).not.toContain("<form action={revokeFormAction}>");
  });
});

describe("batch S-9: Popover menutup saat klik-di-luar (S-1)", () => {
  it("Dialog Popover memakai listener pointerdown + pengembalian fokus", () => {
    const text = src("components/ui/Dialog.tsx");
    expect(text).toContain("pointerdown");
    expect(text).toContain("isOutsideClick");
    expect(text).toContain("triggerRef");
  });
});
