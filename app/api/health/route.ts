import { NextResponse } from "next/server";
import { envStatus, getSupabasePublicKey } from "@/lib/env";
import pkg from "@/package.json";

/** Batas waktu pemeriksaan database (S-11/S-1). */
const HEALTH_DB_TIMEOUT_MS = 3000;

/** Endpoint ini harus selalu dievaluasi langsung (bukan dari cache). */
export const dynamic = "force-dynamic";

type DatabaseStatus = "ok" | "unconfigured" | "error";

/**
 * Pemeriksaan database (S-11/S-1).
 *
 * Memakai endpoint health GoTrue (`/auth/v1/health`, sesuai saran audit:
 * "head request ke URL Supabase") dengan hanya header `apikey`:
 * - 2xx: GoTrue + database sehat.
 * - 4xx (mis. 401): gateway Supabase menjawab tetapi kunci tidak diterima
 *   untuk pemeriksaan anon — BUKAN outage. Peran anon memang tidak
 *   mempunyai akses baca ke tabel mana pun dan kunci publishable (bukan
 *   JWT) ditolak untuk akses anon PostgREST, padahal kunci yang sama valid
 *   untuk login + tulis PostgREST terautentikasi di live. Jadi 4xx berarti
 *   layanan Supabase tetap hidup.
 * - 5xx / galat jaringan / timeout: database tidak terjangkau.
 * Hanya header `apikey` yang dikirim (tanpa `Authorization: Bearer`)
 * karena kunci publishable bukan JWT.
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
 * Hanya "error"/"unconfigured" yang 503.
 */
export async function GET() {
  const startedAt = Date.now();
  const database = await checkDatabase();
  const degraded = database === "error" || database === "unconfigured";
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
