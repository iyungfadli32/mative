import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

const ROOT = join(fileURLToPath(import.meta.url), "..", "..");

function src(rel: string): string {
  return readFileSync(join(ROOT, rel), "utf8");
}

function exists(rel: string): boolean {
  return existsSync(join(ROOT, rel));
}

describe("batch S-11: S-1 health check memeriksa database", () => {
  const health = src("app/api/health/route.ts");

  it("memeriksa endpoint health GoTrue dengan timeout singkat", () => {
    expect(health).toContain("/auth/v1/health");
    expect(health).toContain("AbortSignal.timeout");
    expect(health).toContain('export const dynamic = "force-dynamic"');
  });

  it("mengembalikan 503 + status degraded bila DB tidak terjangkau", () => {
    expect(health).toContain('"degraded"');
    expect(health).toContain("503");
    expect(health).toContain('"unconfigured"');
  });

  it("menilai 4xx GoTrue sebagai kunci ditolak → degraded (P0-7)", () => {
    // 4xx GoTrue berarti gateway menolak kunci — sebelum P0-7 ini dipetakan
    // ke "ok" sehingga kunci salah tidak pernah terdeteksi. Keputusan akhir
    // ada di probe PostgREST: 401 dengan body PostgREST (42501) = ok.
    expect(health).toContain("res.status >= 500");
    expect(health).not.toContain("unauthorized");
    expect(health).toContain('if (res.status >= 400) return "degraded";');
  });

  it("probe PostgREST tanpa Bearer, bedakan 401 grant dari 401 kunci salah (P0-7)", () => {
    // Kunci publishable (sb_publishable_…) DITOLAK PostgREST root dalam
    // kedua bentuk header (401 bahkan bila kunci valid — dibuktikan
    // langsung 2026-12-09; percobaan pertama P0-7 dengan Bearer membuat
    // live /api/health 503 + CI timeout). Probe memakai satu baris tabel
    // inti (hanya apikey) dan membaca `code` PostgREST: 42501 = kunci
    // diterima + PostgREST hidup (anon memang tanpa grant); tanpa code =
    // kunci salah → degraded.
    expect(health).toContain("/rest/v1/workspaces?select=id&limit=1");
    expect(health).toContain("headers: { apikey: publicKey }");
    expect(health).not.toContain("Bearer ${publicKey}");
    expect(health).toContain("/^(42|PGRST)/");
  });

  it("tidak memakai service key dan tidak menyebut URL Supabase", () => {
    expect(health).not.toContain("service_role");
    expect(health).not.toContain("supabaseUrl");
  });

  it("mengembalikan bentuk respons sesuai kontrak smoke test", () => {
    // Kontrak e2e/smoke.spec.ts ("health endpoint mengembalikan status ok"):
    // status === "ok", product === "mative", supabaseConfigured === true.
    // Kunci publik dihitung dari envStatus (publishable key sudah cukup),
    // bukan dari pengecekan ANON_KEY inline.
    expect(health).toContain('product: "mative"');
    expect(health).toContain('phase: "9-hardening-launch"');
    expect(health).toContain("version: pkg.version");
    expect(health).toContain("supabaseConfigured: envStatus.supabaseConfigured");
    expect(health).toContain("defaultTimezone: envStatus.defaultTimezone");
    // P0-7: "degraded" juga untuk kunci salah (PostgREST 401) — hanya
    // "ok" yang 200; "degraded"/"error"/"unconfigured" 503. Sebelum P0-7,
    // 401 dipetakan ke "ok" sehingga kunci salah tidak pernah terdeteksi.
    expect(health).toContain('const degraded = database !== "ok";');
    expect(health).toContain('status: degraded ? "degraded" : "ok"');
    expect(health).toContain("status: degraded ? 503 : 200");
  });
});

describe("batch S-11: S-2 memoization per request", () => {
  it("klien Supabase dan pengguna saat ini di-cache per request", () => {
    const server = src("lib/supabase/server.ts");
    expect(server).toContain('import { cache } from "react"');
    expect(server).toContain(
      "export const getSupabaseServerClient = cache(createSupabaseServerClient)",
    );
    expect(server).toContain("export const getCurrentUser = cache(fetchCurrentUser)");
  });

  it("listMyWorkspaces mendelegasikan ke helper ter-cache", () => {
    const tenancy = src("features/tenancy/actions.ts");
    expect(tenancy).toContain("const fetchMyWorkspaces = cache(");
    expect(tenancy).toContain("requireUser");
  });

  it("listWorkspaceMembers di-cache per request", () => {
    const queries = src("features/planning/queries.ts");
    expect(queries).toContain("export const listWorkspaceMembers = cache(fetchWorkspaceMembers)");
  });

  it("getPlanningContext memakai getCurrentUser yang ter-cache", () => {
    const context = src("features/planning/context.ts");
    expect(context).toContain("await getCurrentUser()");
  });

  it("dashboard memuat pengguna dan workspace secara paralel", () => {
    const dashboard = src("app/(app)/dashboard/page.tsx");
    expect(dashboard).toContain("Promise.all([");
    expect(dashboard).toContain("getCurrentUser()");
    expect(dashboard).toContain("listMyWorkspaces()");
    expect(dashboard).not.toContain("const workspaces = await listMyWorkspaces();");
  });
});

describe("batch S-11: S-3 tanpa select bintang", () => {
  it("planning memakai daftar kolom eksplisit, bukan select bintang", () => {
    const queries = src("features/planning/queries.ts");
    expect(queries).not.toContain('.select("*")');
    for (const name of [
      "BRAND_COLUMNS",
      "SOCIAL_CHANNEL_COLUMNS",
      "CONTENT_PILLAR_COLUMNS",
      "AUDIENCE_COLUMNS",
      "CAMPAIGN_COLUMNS",
      "IDEA_COLUMNS",
      "CONTENT_VERSION_COLUMNS",
      "CONTENT_STATUS_EVENT_COLUMNS",
      "TAG_COLUMNS",
    ]) {
      expect(queries).toContain(name);
    }
    expect(queries).toContain(".select(BRAND_COLUMNS)");
  });

  it("production memakai daftar kolom eksplisit, bukan select bintang", () => {
    const queries = src("features/production/queries.ts");
    expect(queries).not.toContain('.select("*")');
    for (const name of [
      "TASK_COLUMNS",
      "TASK_CHECKLIST_ITEM_COLUMNS",
      "BRIEF_TEMPLATE_COLUMNS",
      "ASSET_COLUMNS",
      "COMMENT_COLUMNS",
      "NOTIFICATION_COLUMNS",
    ]) {
      expect(queries).toContain(name);
    }
    expect(queries).toContain(".select(TASK_COLUMNS)");
  });
});

describe("batch S-11: S-4 timeout dan batas waktu", () => {
  it("fetch Supabase memakai timeout", () => {
    const server = src("lib/supabase/server.ts");
    expect(server).toContain("SUPABASE_FETCH_TIMEOUT_MS");
    expect(server).toContain("AbortSignal.timeout");
  });

  it("middleware memvalidasi sesi dengan timeout dan fail-closed", () => {
    const proxy = src("proxy.ts");
    expect(proxy).toContain("PROXY_AUTH_TIMEOUT_MS");
    expect(proxy).toContain("AbortSignal.timeout");
    expect(proxy).toContain("fail-closed");
  });

  it("middleware tetap memakai getUser (bukan validasi JWT lokal)", () => {
    const proxy = src("proxy.ts");
    expect(proxy).toContain("auth.getUser()");
    expect(proxy).not.toContain("getClaims(");
  });

  it("rute process dan export punya maxDuration", () => {
    expect(src("app/api/v1/publishing/process/route.ts")).toContain(
      "export const maxDuration = 60;",
    );
    expect(src("app/api/v1/analytics/export/route.ts")).toContain("export const maxDuration = 60;");
  });
});

describe("batch S-11: S-5 halaman 404 dan error boundary per segmen", () => {
  it("halaman 404 root ada dengan tautan kontekstual", () => {
    expect(exists("app/not-found.tsx")).toBe(true);
    const page = src("app/not-found.tsx");
    expect(page).toContain("Halaman tidak ditemukan");
    expect(page).toContain('href="/masuk"');
    expect(page).toContain('href="/dashboard"');
  });

  it("halaman 404 segmen app ada dengan tautan ke daftar konten", () => {
    expect(exists("app/(app)/not-found.tsx")).toBe(true);
    const page = src("app/(app)/not-found.tsx");
    expect(page).toContain("Halaman tidak ditemukan");
    expect(page).toContain('href="/dashboard"');
    expect(page).toContain('href="/konten"');
  });

  it("error boundary auth mengarah kembali ke halaman masuk", () => {
    expect(exists("app/(auth)/error.tsx")).toBe(true);
    const page = src("app/(auth)/error.tsx");
    expect(page).toContain('"use client"');
    expect(page).toContain("Kembali masuk");
    expect(page).toContain('href="/masuk"');
    expect(page).toContain("Kode galat");
  });

  it("error boundary portal dan undangan mengarah ke beranda", () => {
    for (const rel of ["app/portal/error.tsx", "app/undangan/error.tsx"]) {
      expect(exists(rel)).toBe(true);
      const page = src(rel);
      expect(page).toContain('"use client"');
      expect(page).toContain("Ke beranda");
      expect(page).toContain('href="/"');
    }
  });
});

describe("batch S-11: S-6 header keamanan dan optimasi impor", () => {
  const config = src("next.config.ts");

  it("mengirim header keamanan", () => {
    expect(config).toContain("X-Content-Type-Options");
    expect(config).toContain("Referrer-Policy");
    expect(config).toContain("X-Frame-Options");
    expect(config).toContain("Permissions-Policy");
  });

  it("tidak menduplikasi HSTS (sudah dikirim Vercel) dan tidak memakai CSP", () => {
    expect(config).not.toContain("Strict-Transport-Security");
    expect(config).not.toContain("Content-Security-Policy");
  });

  it("mengoptimasi impor paket @dnd-kit", () => {
    expect(config).toContain("optimizePackageImports");
    expect(config).toContain('"@dnd-kit/core"');
    expect(config).toContain('"@dnd-kit/sortable"');
    expect(config).toContain('"@dnd-kit/utilities"');
  });
});
