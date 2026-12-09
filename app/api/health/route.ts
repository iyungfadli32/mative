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
 *    database sehat; 5xx / galat jaringan / timeout = tidak terjangkau.
 *    4xx di sini TIDAK disimpulkan sendiri — keputusan diambil probe ke-2.
 * 2. PostgREST `/rest/v1/` (root OpenAPI, header `apikey` + `Authorization:
 *    Bearer <publishable>` — persis seperti yang dikirim supabase-js):
 *    200 = kunci diterima + jalur data produk hidup; 401 = kunci salah /
 *    ditolak untuk akses data → `degraded` (produk tidak bisa baca data,
 *    jadi "ok" adalah klaim yang salah); 4xx lain = `degraded`; 5xx /
 *    galat jaringan / timeout = `error`.
 * Sebelum P0-7 probe ini tidak ada: semua 4xx dipetakan ke "ok" dan
 * kunci yang salah tidak pernah terdeteksi.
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
    const rest = await fetch(`${baseUrl.replace(/\/$/, "")}/rest/v1/`, {
      headers: { apikey: publicKey, Authorization: `Bearer ${publicKey}` },
      signal: AbortSignal.timeout(HEALTH_DB_TIMEOUT_MS),
    });
    if (rest.status === 401) return "degraded";
    if (rest.status >= 500) return "error";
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
