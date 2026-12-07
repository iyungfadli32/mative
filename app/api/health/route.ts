import { envStatus, getSupabasePublicKey } from "@/lib/env";

/** Versi API health (diubah hanya bila kontrak respons berubah). */
const VERSION = "1.0.0";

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
 *   Endpoint ini juga dipakai sebagai penanda server siap (Playwright
 *   webServer), jadi kondisi ini tetap HTTP 200 dengan status "degraded"
 *   dan database "unauthorized" agar terlihat jelas di badan respons.
 * - 403/404: Postgres menjawab — anon memang tidak boleh membaca tabel
 *   (403) atau tabel tidak ada (404) — database tetap hidup.
 * - 5xx / galat jaringan / timeout: database tidak terjangkau.
 */
async function checkDatabase(): Promise<DatabaseStatus> {
  const baseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL ?? "";
  const publicKey = getSupabasePublicKey();
  if (!envStatus.supabaseConfigured || !baseUrl || !publicKey) {
    return "unconfigured";
  }
  try {
    const res = await fetch(`${baseUrl.replace(/\/$/, "")}/rest/v1/workspaces?select=id&limit=0`, {
      headers: {
        apikey: publicKey,
        Authorization: `Bearer ${publicKey}`,
      },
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

export async function GET() {
  const startedAt = Date.now();
  const database = await checkDatabase();
  // "unauthorized" tetap HTTP 200 (server siap; masalah ada di kunci,
  // dilaporkan eksplisit lewat database). "error"/"unconfigured" 503.
  const httpStatus = database === "error" || database === "unconfigured" ? 503 : 200;
  return Response.json(
    {
      status: database === "ok" ? "ok" : "degraded",
      version: VERSION,
      supabaseConfigured: envStatus.supabaseConfigured,
      database,
      latencyMs: Date.now() - startedAt,
      timestampUtc: new Date().toISOString(),
    },
    { status: httpStatus },
  );
}
