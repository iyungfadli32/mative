/**
 * Uji batch S-10 - tests/batch-s10-fixes.test.ts (S-9, S-11, S-12, S-13, S-14).
 * Berjalan TANPA database live: asersi sumber atas token, kalender/board,
 * footer sidebar, dan glosarium Indonesia. S-8 sudah teratasi di HEAD
 * (pesan daftar generik) dan dikunci regresinya di sini.
 */
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

const ROOT = fileURLToPath(new URL("..", import.meta.url));

function src(rel: string): string {
  return readFileSync(join(ROOT, rel), "utf8");
}

describe("batch S-10: token permukaan muted terdefinisi (S-9)", () => {
  it("mendefinisikan --mt-surface-muted di :root dan @theme", () => {
    const css = src("app/globals.css");
    expect(css).toContain("--mt-surface-muted: #e8eef2;");
    expect(css).toContain("--color-mt-surface-muted: var(--mt-surface-muted);");
  });

  it("pemakai token (badge, analitik, integrasi) mendapat latar", () => {
    expect(src("features/publishing/components/StatusBadge.tsx")).toContain(
      "var(--mt-surface-muted)",
    );
    expect(src("features/analytics/components/AnalyticsDashboard.tsx")).toContain(
      "var(--mt-surface-muted)",
    );
    expect(src("features/integrations/components/IntegrationsList.tsx")).toContain(
      "var(--mt-surface-muted)",
    );
  });
});

describe("batch S-10: kalender bulan tanpa drag (S-11)", () => {
  const cal = () => src("features/planning/components/CalendarClient.tsx");

  it("region scroll bulan bisa difokuskan keyboard dan berlabel", () => {
    expect(cal()).toContain("tabIndex={0}");
    expect(cal()).toContain('role="region"');
    expect(cal()).toContain("Kalender bulan");
    expect(cal()).toContain("geser horizontal");
  });

  it("tombol tambah per tanggal minimal 44px", () => {
    expect(cal()).toContain("inline-flex h-11 w-11 items-center justify-center");
  });

  it("tiap tile punya alternatif pindah tanggal (bukan drag-only)", () => {
    expect(cal()).toContain("Pindah tanggal");
    expect(cal()).toContain('type="date"');
    expect(cal()).toContain('name="tanggal"');
    expect(cal()).toContain("handleTileMove");
  });
});

describe("batch S-10: board tanpa drag (S-12)", () => {
  it("region scroll board berlabel dan bisa difokuskan", () => {
    const board = src("features/planning/components/BoardClient.tsx");
    expect(board).toContain("tabIndex={0}");
    expect(board).toContain('role="region"');
    expect(board).toContain("Papan produksi");
    expect(board).toContain("geser horizontal");
  });

  it("kontrol pindah setinggi 44px (select h-11; tombol sm sudah h-11)", () => {
    expect(src("features/planning/components/BoardClient.tsx")).toContain(
      'className="h-11 min-w-0 flex-1',
    );
    expect(src("components/ui/Button.tsx")).toContain('sm: "h-11 px-3');
  });
});

describe("batch S-10: footer sidebar kontras + status live (S-13)", () => {
  it("footer memakai white/60 dan tidak lagi menyebut (DRAF)", () => {
    const sidebar = src("components/layout/AppSidebar.tsx");
    expect(sidebar).toContain('className="px-4 py-3 text-[11px] text-white/60"');
    expect(sidebar).not.toContain("(DRAF)");
    expect(sidebar).toContain("MaTive v0.9.0");
  });
});

describe("batch S-10: glosarium Indonesia (S-14)", () => {
  it("navigasi memakai Beranda / Persetujuan / Pusat Komando / Papan Produksi", () => {
    const nav = src("components/layout/MobileBottomNav.tsx");
    expect(nav).toContain('label: "Beranda"');
    expect(nav).toContain('label: "Persetujuan"');
    expect(nav).not.toContain('label: "Home"');
    expect(nav).not.toContain('label: "Approval"');
    const sidebar = src("components/layout/AppSidebar.tsx");
    expect(sidebar).toContain('label: "Pusat Komando"');
    expect(sidebar).toContain('label: "Papan Produksi"');
    expect(sidebar).toContain('label: "Persetujuan"');
    expect(src("app/(app)/dashboard/page.tsx")).toContain("Pusat Komando");
    expect(src("app/(app)/lainnya/page.tsx")).toContain("Dasbor performa");
  });

  it("tidak ada lagi label Inggris lama di kode aplikasi", () => {
    const files = [
      "components/layout/AppSidebar.tsx",
      "components/layout/MobileBottomNav.tsx",
      "app/(app)/dashboard/page.tsx",
      "app/(app)/persetujuan/page.tsx",
      "app/(app)/board/page.tsx",
      "app/(app)/lainnya/page.tsx",
      "app/(app)/error.tsx",
      "app/undangan/[token]/page-client.tsx",
      "features/approval/constants.ts",
      "features/approval/queries.ts",
      "features/approval/components/ApprovalCenterClient.tsx",
      "features/analytics/components/DashboardAnalyticsSummary.tsx",
    ];
    for (const rel of files) {
      const text = src(rel);
      expect(text).not.toContain("Command Center");
      expect(text).not.toContain("Approval Center");
      expect(text).not.toContain("Board Produksi");
    }
  });

  it("opsi peran hanya menampilkan label Indonesia tanpa slug", () => {
    const anggota = src("app/(app)/pengaturan/anggota/AnggotaClient.tsx");
    expect(anggota).not.toContain("({r})");
    expect(anggota).toContain("{ROLE_LABELS[r]}");
    expect(anggota).toContain("Peran");
    const permissions = src("lib/permissions.ts");
    expect(permissions).toContain('creator: "Kreator"');
    expect(permissions).toContain('strategist: "Strategis"');
    expect(permissions).toContain('approver: "Penyetuju"');
    expect(permissions).toContain('viewer_client: "Klien"');
    expect(permissions).not.toContain("Klien (Viewer)");
  });
});

describe("batch S-10: regresi S-8: pesan daftar tetap generik", () => {
  it("signUpAction mengembalikan pesan generik, bukan pesan mentah Supabase", () => {
    const auth = src("features/identity/auth.ts");
    expect(auth).toContain("GENERIC_SIGNUP_MESSAGE");
    expect(auth).toContain("return { ok: false, message: GENERIC_SIGNUP_MESSAGE };");
    expect(src("app/(auth)/daftar/page.tsx")).toContain("StatusMessage");
  });
});
