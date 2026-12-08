/**
 * Uji Batch R-6 — (h) R-1..R-3 + (i) R-1..R-4 (Rendah).
 * Perilaku helper terpusat diuji langsung; perubahan UI/a11y diuji lewat
 * asersi sumber (pola test batch repo ini).
 */
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it, vi } from "vitest";
import { dbErrorMessage, isMissingTable, isMissingTableMessage } from "@/lib/db-errors";

vi.mock("@/lib/supabase/server", () => ({
  getSupabaseServerClient: vi.fn(),
}));

import { requireUser } from "@/lib/action-helpers";
import { getSupabaseServerClient } from "@/lib/supabase/server";

const ROOT = join(fileURLToPath(import.meta.url), "..", "..");

function src(rel: string): string {
  return readFileSync(join(ROOT, rel), "utf8");
}

function exists(rel: string): boolean {
  return existsSync(join(ROOT, rel));
}

describe("(i) R-1 — isMissingTable terpusat (lib/db-errors.ts)", () => {
  it("42P01 / PGRST205 / pesan tabel hilang → true", () => {
    expect(isMissingTable({ code: "42P01" })).toBe(true);
    expect(isMissingTable({ code: "PGRST205" })).toBe(true);
    expect(
      isMissingTable({ message: "Could not find the table 'public.x' in the schema cache" }),
    ).toBe(true);
    expect(isMissingTable({ message: 'relation "public.x" does not exist' })).toBe(true);
  });

  it("kolom hilang (42703 / 'column ...') BUKAN tabel hilang → false", () => {
    expect(isMissingTable({ code: "42703" })).toBe(false);
    expect(isMissingTable({ message: "column x.y does not exist" })).toBe(false);
    expect(isMissingTable({ code: "42703", message: "column x does not exist" })).toBe(false);
  });

  it("null / galat lain → false", () => {
    expect(isMissingTable(null)).toBe(false);
    expect(isMissingTable({ code: "42501", message: "permission denied" })).toBe(false);
    expect(isMissingTable({ message: "fetch failed" })).toBe(false);
  });
});

describe("(i) R-1 — isMissingTableMessage + dbErrorMessage terpusat", () => {
  it("pesan tabel/fungsi hilang → true; kolom hilang → false", () => {
    expect(isMissingTableMessage("Could not find the table 'x'")).toBe(true);
    expect(isMissingTableMessage("Could not find the function 'f'")).toBe(true);
    expect(isMissingTableMessage("ERROR 42P01")).toBe(true);
    expect(isMissingTableMessage("column x.y does not exist")).toBe(false);
    expect(isMissingTableMessage("permission denied")).toBe(false);
  });

  it("dbErrorMessage: tabel hilang → unavailableId; galat lain → fallback", () => {
    const spy = vi.spyOn(console, "error").mockImplementation(() => {});
    expect(
      dbErrorMessage(
        { message: "Could not find the table 'x'" },
        "Gagal memuat.",
        "TABEL_BELUM_ADA",
      ),
    ).toBe("TABEL_BELUM_ADA");
    expect(spy).not.toHaveBeenCalled();
    expect(
      dbErrorMessage({ message: "permission denied" }, "Gagal memuat.", "TABEL_BELUM_ADA"),
    ).toBe("Gagal memuat.");
    expect(spy).toHaveBeenCalledWith("[db]", "Gagal memuat.", "permission denied");
    expect(dbErrorMessage(null, "Gagal memuat.", "TABEL_BELUM_ADA")).toBe("Gagal memuat.");
    spy.mockRestore();
  });
});

describe("(i) R-1 — requireUser terpusat (lib/action-helpers.ts)", () => {
  it("klien null → { supabase: null, user: null }", async () => {
    vi.mocked(getSupabaseServerClient).mockResolvedValue(null);
    await expect(requireUser()).resolves.toEqual({ supabase: null, user: null });
  });

  it("klien ada → klien + user dari auth.getUser()", async () => {
    const fake = {
      auth: { getUser: vi.fn().mockResolvedValue({ data: { user: { id: "u-1" } } }) },
    };
    vi.mocked(getSupabaseServerClient).mockResolvedValue(fake as never);
    await expect(requireUser()).resolves.toEqual({ supabase: fake, user: { id: "u-1" } });
  });
});

describe("(i) R-1 — duplikasi sudah dihapus dari fitur", () => {
  it("lib/db-errors.ts + lib/action-helpers.ts ada", () => {
    expect(exists("lib/db-errors.ts")).toBe(true);
    expect(exists("lib/action-helpers.ts")).toBe(true);
  });

  it("3 file queries memakai isMissingTable terpusat, tanpa salinan lokal", () => {
    for (const f of [
      "features/planning/queries.ts",
      "features/production/queries.ts",
      "features/approval/queries.ts",
    ]) {
      const s = src(f);
      expect(s).toContain('from "@/lib/db-errors"');
      expect(s).not.toContain("function isMissingTable(");
      expect(s).not.toContain("/does not exist|Could not find/i.test(message)");
    }
  });

  it("7 file actions memakai dbErrorMessage terpusat, tanpa salinan lokal", () => {
    for (const f of [
      "features/ai/actions.ts",
      "features/analytics/actions.ts",
      "features/approval/actions.ts",
      "features/campaign/actions.ts",
      "features/planning/actions.ts",
      "features/production/actions.ts",
      "features/publishing/actions.ts",
    ]) {
      const s = src(f);
      expect(s).toContain('from "@/lib/db-errors"');
      expect(s).not.toContain("function isMissingTableMessage(");
      expect(s).not.toContain("function dbErrorMessage(");
    }
  });

  it("5 file actions memakai requireUser terpusat; tenancy sengaja dikecualikan", () => {
    for (const f of [
      "features/approval/actions.ts",
      "features/campaign/actions.ts",
      "features/planning/actions.ts",
      "features/production/actions.ts",
      "features/publishing/actions.ts",
    ]) {
      const s = src(f);
      expect(s).toContain('from "@/lib/action-helpers"');
      expect(s).not.toContain("async function requireUser()");
    }
    // Tenancy memakai getCurrentUser() ter-memoisasi (S-11/S-2) — sengaja.
    expect(src("features/tenancy/actions.ts")).toContain("async function requireUser()");
    expect(src("features/tenancy/actions.ts")).toContain("getCurrentUser()");
  });

  it("lib/query.ts tetap mengekspor isMissingTable (re-export, API stabil)", () => {
    expect(src("lib/query.ts")).toContain("export { isMissingTable }");
    expect(src("lib/query.ts")).not.toContain("export function isMissingTable(");
  });
});

describe("(h) R-1 — skip link + prefers-reduced-motion + tanpa dark:", () => {
  it("AppShell punya skip link ke <main id='konten-utama'>", () => {
    const shell = src("components/layout/AppShell.tsx");
    expect(shell).toContain('href="#konten-utama"');
    expect(shell).toContain("Lewati ke konten");
    expect(shell).toContain('id="konten-utama"');
    expect(shell).toContain("tabIndex={-1}");
  });

  it("globals.css menghormati prefers-reduced-motion", () => {
    const css = src("app/globals.css");
    expect(css).toContain("@media (prefers-reduced-motion: reduce)");
    expect(css).toContain("scroll-behavior: auto");
    expect(css).toContain("animation-duration: 0.01ms");
  });

  it("StatusBadge tanpa varian dark:", () => {
    expect(src("features/publishing/components/StatusBadge.tsx")).not.toContain("dark:");
  });
});

describe("(h) R-2 — warna hanya lewat token --mt-*", () => {
  it("StatusBadge memetakan semua status ke token", () => {
    const s = src("features/publishing/components/StatusBadge.tsx");
    expect(s).not.toMatch(/bg-(sky|amber|red|emerald|violet)-/);
    expect(s).toContain("bg-[var(--mt-blue-100)]");
    expect(s).toContain("bg-[var(--mt-amber-100)]");
    expect(s).toContain("bg-[var(--mt-indigo-100)]");
    expect(s).toContain("bg-[var(--mt-mint-100)]");
    expect(s).toContain("bg-[var(--mt-rose-100)]");
  });

  it("VisualPlannerClient tanpa hardcode slate/blue/amber/red", () => {
    const s = src("features/visual-planner/components/VisualPlannerClient.tsx");
    // \b agar var(--mt-amber-500) tidak tertuduh "amber-50".
    expect(s).not.toMatch(
      /\b(slate-\d+|blue-400|blue-50|red-700|amber-200|amber-50|amber-900|amber-700)\b/,
    );
    expect(s).toContain("var(--mt-border)");
    expect(s).toContain("var(--mt-text-muted)");
    expect(s).toContain("var(--mt-navy-950)");
  });

  it("global-error memakai nilai token --mt-teal-700 (#087f76)", () => {
    const s = src("app/global-error.tsx");
    expect(s).toContain('"#087f76"');
    expect(s).not.toContain('"#0f766e"');
  });
});

describe("(h) R-3 — detail aksesibilitas", () => {
  it("Dialog merujuk deskripsi lewat aria-describedby", () => {
    const s = src("components/ui/Dialog.tsx");
    expect(s).toContain("aria-describedby={description ? descriptionId : undefined}");
    expect(s).toContain("useId()");
    expect(s).toContain("<p id={descriptionId}");
  });

  it("th kalender memakai scope='col'", () => {
    expect(src("features/planning/components/CalendarClient.tsx")).toContain('scope="col"');
  });

  it("error boundary (app) fokus judul + tombol min. 44px", () => {
    const s = src("app/(app)/error.tsx");
    expect(s).toContain("headingRef");
    expect(s).toContain("tabIndex={-1}");
    expect(s).toContain("min-h-11");
  });

  it("sapaan dashboard memakai nama tampilan, email hanya fallback", () => {
    const s = src("app/(app)/dashboard/page.tsx");
    expect(s).toContain('from("profiles")');
    expect(s).toContain("displayName ?? user.email");
    expect(s).not.toContain("`Halo, ${user.email}`");
  });
});

describe("(i) R-3 — saveBriefDraft memberi tahu bila gagal", () => {
  it("saveBriefDraft mengembalikan boolean + ada state + UI peringatan", () => {
    const s = src("features/production/components/BriefEditor.tsx");
    expect(s).toContain(
      "function saveBriefDraft(draftKey: string, values: Record<string, string>): boolean",
    );
    expect(s).toContain("draftSaveFailed");
    expect(s).toContain("Draf lokal tidak tersimpan — periksa ruang penyimpanan");
    expect(s).toContain('role="status"');
    expect(s).not.toContain("// abaikan (kuota penuh / privat)");
  });
});

describe("(i) R-2 + (i) R-4 — coverage + dependensi", () => {
  it("vitest.config.ts punya coverage v8 + ambang awal", () => {
    const s = src("vitest.config.ts");
    expect(s).toContain('provider: "v8"');
    expect(s).toContain("statements: 60");
    expect(s).toContain("branches: 50");
    expect(s).toContain("functions: 50");
    expect(s).toContain("lines: 60");
  });

  it("@vitest/coverage-v8 terpasang; TypeScript TIDAK naik ke major 7", () => {
    const pkg = JSON.parse(src("package.json")) as {
      dependencies: Record<string, string>;
      devDependencies: Record<string, string>;
    };
    expect(pkg.devDependencies["@vitest/coverage-v8"]).toBe("5.1.1");
    expect(pkg.dependencies["@supabase/supabase-js"]).toBe("2.119.2");
    expect(pkg.devDependencies.typescript).toBe("5.9.3");
  });
});
