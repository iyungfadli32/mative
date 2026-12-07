import { NextResponse } from "next/server";
import { envStatus, getSupabasePublicKey } from "@/lib/env";
import pkg from "@/package.json";

/** Batas waktu pemeriksaan database (S-11/S-1). */
const HEALTH_DB_TIMEOUT_MS = 3000;

/** Endpoint ini harus selalu dievaluasi langsung (bukan dari cache). */
export const dynamic = "force-dynamic";

type DatabaseStatus = "ok" | "unauthorized" | "unconfigured" | "error";

/**
 * Pemeriksaan database (S-11/S-1).
 *
 * Memakai head request ringan ke PostgREST (sesuai saran audit: "head
 * request ke URL Supabase") dan menilai dari KODE STATUS HTTP-nya, karena
 * peran anon tidak mempunyai akses baca ke tabel mana pun (tidak ada GRANT
 * untuk anon di migrasi) sehingga query tabel selalu ditolak — penolakan
 * itu sendiri membuktikan database menjawab:
 * - 2xx: query lolos, database sehat.
 * - 401: Supabase menjawab tetapi kunci tidak valid. Ini masalah konfigurasi
 *   (mis. variabel CI berisi kunci yang salah), BUKAN outage database.
 * - 403/404: Postgres menjawab — anon memang tidak boleh membaca tabel
 *   (403) atau tabel tidak ada (404) — database tetap hidup.
 * - 5xx / galat jaringan / timeout: database tidak terjangkau.
 *
 * Hanya header `apikey` yang dikirim (tanpa `Authorization: Bearer`):
 * kunci publishable bukan JWT sehingga ditolak gateway bila dikirim
 * sebagai Bearer (401 palsu padahal kunci valid — live membuktikannya:
 * login + tulis PostgREST berhasil). Tanpa Bearer, kunci valid dijawab
 * 403 dan kunci salah dijawab 401.
 */
async function checkDatabase(): Promise<DatabaseStatus> {
  const baseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL ?? "";
  const publicKey = getSupabasePublicKey();
  if (!envStatus.supabaseConfigured || !baseUrl || !publicKey) {
    return "unconfigured";
  }
  try {
    const res = await fetch(`${baseUrl.replace(/\/$/, "")}/rest/v1/workspaces?select=id&limit=0`, {
      headers: { apikey: publicKey },
      signal: AbortSignal.timeout(HEALTH_DB_TIMEOUT_MS),
    });
    if (res.ok) return "ok";
    if (res.status === 401) return "unauthorized";
    if (res.status === 403 || res.status === 404) return "ok";
    return "error";
  } catch {
    return "error";
  }
}

/**
 * Health check — dipakai CI/smoke test. Tidak pernah membocorkan secret.
 * Bentuk respons mengikuti kontrak lama (product, phase, version, supabaseConfigured,
 * defaultTimezone) yang ditegaskan e2e/smoke.spec.ts, ditambah database + latencyMs
 * dari S-1. `status` "ok" berarti server siap; `database` membawa detail DB —
 * "unauthorized" (kunci salah) tetap "ok"/200 agar penanda server siap
 * (Playwright webServer + smoke test) jalan, sementara masalah kunci dilaporkan
 * eksplisit lewat `database`. Hanya "error"/"unconfigured" yang 503.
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
