/**
 * GET /api/health — penanda kesiapan server (dipakai playwright webServer)
 * + pemeriksaan database ringan (S-11/S-1).
 *
 * Sebelumnya endpoint ini hanya mengembalikan status "ok" statis tanpa
 * menyentuh database — server bisa lolos health padahal semua query
 * gagal. Sekarang endpoint melakukan head request murah ke tabel
 * `workspaces` (count exact, head, limit 1) dengan timeout 3 detik:
 * - DB terjangkau -> 200 { status: "ok", database: "ok", ... }
 * - DB tidak terjangkau / tidak dikonfigurasi -> 503
 *   { status: "degraded", database: "error" | "unconfigured", ... }
 *
 * Respons TIDAK pernah memuat detail galat, URL, atau secret apa pun —
 * hanya status dan latensi — agar endpoint publik ini aman.
 */
export const dynamic = "force-dynamic";

import { getSupabaseServerClient } from "@/lib/supabase/server";

const VERSION = "1.0.0";

/** Batas waktu pemeriksaan DB: health check harus cepat, bukan menggantung. */
const HEALTH_DB_TIMEOUT_MS = 3_000;

export async function GET() {
  const startedAt = Date.now();
  const supabaseConfigured = Boolean(
    process.env.NEXT_PUBLIC_SUPABASE_URL && process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY,
  );
  let database: "ok" | "error" | "unconfigured" = "unconfigured";
  try {
    const supabase = await getSupabaseServerClient();
    if (supabase) {
      const { error } = await supabase
        .from("workspaces")
        .select("id", { count: "exact", head: true })
        .limit(1)
        .abortSignal(AbortSignal.timeout(HEALTH_DB_TIMEOUT_MS));
      database = error ? "error" : "ok";
    }
  } catch {
    database = "error";
  }
  const degraded = database !== "ok";
  return Response.json(
    {
      status: degraded ? "degraded" : "ok",
      version: VERSION,
      supabaseConfigured,
      database,
      latencyMs: Date.now() - startedAt,
      timestampUtc: new Date().toISOString(),
    },
    { status: degraded ? 503 : 200 },
  );
}
