import { NextResponse } from "next/server";
import { envStatus, getSupabasePublicKey } from "@/lib/env";
import pkg from "@/package.json";

/** Batas waktu pemeriksaan database (S-11/S-1). */
const HEALTH_DB_TIMEOUT_MS = 3000;

/** Endpoint ini harus selalu dievaluasi langsung (bukan dari cache). */
export const dynamic = "force-dynamic";

type DatabaseStatus = "ok" | "unconfigured" | "degraded" | "error";

/**
 * Pemeriksaan database (S-11/S-1, P0-7).
 *
 * Dua probe, bukan satu:
 * 1. GoTrue `/auth/v1/health` (hanya header `apikey`): 2xx = GoTrue +
 *    database sehat; 4xx = kunci ditolak gateway → `degraded` (kunci
 *    salah terdeteksi — sebelum P0-7 semua 4xx dipetakan ke "ok");
 *    5xx / galat jaringan / timeout = `error`.
 * 2. PostgREST — BUKAN root `/rest/v1/` dan BUKAN dengan header
 *    `Authorization: Bearer`: kunci publishable (`sb_publishable_…`)
 *    DITOLAK PostgREST dalam kedua bentuk itu (401 bahkan bila kunci
 *    valid — dibuktikan langsung 2026-12-09; itu yang membuat live
 *    /api/health 503 + CI timeout pada percobaan pertama P0-7).
 *    Probe memakai satu baris tabel inti (`workspaces?select=id&limit=1`,
 *    hanya header `apikey`): 200 = ok; 401 dengan body PostgREST
 *    (`code` 42501 "permission denied") = ok — PostgREST menjawab dan
 *    kunci diterima, anon memang tidak punya grant baca tabel (by design);
 *    401 tanpa code PostgREST (`Invalid API key`) = kunci salah →
 *    `degraded`; 404/tabel hilang = `degraded`; 5xx / galat jaringan /
 *    timeout = `error`.
 */
async function checkDatabase(): Promise<DatabaseStatus> {
  const baseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL ?? "";
  const publicKey = getSupabasePublicKey();
  if (!envStatus.supabaseConfigured || !baseUrl || !publicKey) {
    return "unconfigured";
  }
  try {
    const res = await fetch(`${baseUrl.replace(/\/$/, "")}/auth/v1/health`, {
      headers: { apikey: publicKey },
      signal: AbortSignal.timeout(HEALTH_DB_TIMEOUT_MS),
    });
    if (res.status >= 500) return "error";
    if (res.status >= 400) return "degraded";
    const rest = await fetch(`${baseUrl.replace(/\/$/, "")}/rest/v1/workspaces?select=id&limit=1`, {
      headers: { apikey: publicKey },
      signal: AbortSignal.timeout(HEALTH_DB_TIMEOUT_MS),
    });
    if (rest.status === 200) return "ok";
    if (rest.status >= 500) return "error";
    if (rest.status === 401) {
      // Bedakan 401 PostgREST (kunci valid, grant anon tidak ada) dari
      // 401 gateway (kunci salah): yang pertama membawa `code` PostgREST.
      const text = await rest.text().catch(() => "");
      try {
        const body = JSON.parse(text) as { code?: unknown };
        if (typeof body.code === "string" && /^(42|PGRST)/.test(body.code)) return "ok";
      } catch {
        // bukan JSON PostgREST → kunci salah
      }
      return "degraded";
    }
    if (rest.status === 404) return "degraded";
    if (rest.status >= 400) return "degraded";
    return "ok";
  } catch {
    return "error";
  }
}

/**
 * Health check — dipakai CI/smoke test. Tidak pernah membocorkan secret.
 * Bentuk respons mengikuti kontrak lama (product, phase, version, supabaseConfigured,
 * defaultTimezone) yang ditegaskan e2e/smoke.spec.ts, ditambah database + latencyMs
 * dari S-1. `status` "ok" berarti server siap; `database` membawa detail DB.
 * Hanya "ok" yang 200 — "degraded"/"error"/"unconfigured" 503.
 */
export async function GET() {
  const startedAt = Date.now();
  const database = await checkDatabase();
  const degraded = database !== "ok";
  return NextResponse.json(
    {
      status: degraded ? "degraded" : "ok",
      product: "mative",
      phase: "9-hardening-launch",
      version: pkg.version,
      supabaseConfigured: envStatus.supabaseConfigured,
      defaultTimezone: envStatus.defaultTimezone,
      database,
      latencyMs: Date.now() - startedAt,
      timestampUtc: new Date().toISOString(),
    },
    { status: degraded ? 503 : 200 },
  );
}
