/**
 * Supabase server client — lib/supabase/server.ts
 * Cookie-based SSR (pola resmi Supabase + Next.js).
 * LAZY/OPSIONAL: mengembalikan null bila env belum dikonfigurasi.
 * Service-role client HANYA dibuat di server, HANYA bila
 * SUPABASE_SERVICE_ROLE_KEY tersedia, dan HANYA untuk operasi admin
 * eksplisit (mis. undangan). Jangan pernah mengimpor file ini dari
 * komponen client.
 */
import { cache } from "react";
import { createServerClient } from "@supabase/ssr";
import { createClient as createAdminClient } from "@supabase/supabase-js";
import { cookies } from "next/headers";
import type { SupabaseClient } from "@supabase/supabase-js";
import { envStatus, getSupabasePublicKey } from "@/lib/env";

/**
 * Batas waktu tiap permintaan jaringan Supabase (S-11/S-4).
 * Tanpa batas, request menggantung sampai batas platform bila Supabase
 * lambat. Sinyal pemanggil (mis. health check) tetap dihormati bila ada.
 */
export const SUPABASE_FETCH_TIMEOUT_MS = 15_000;

async function createSupabaseServerClient(): Promise<SupabaseClient | null> {
  if (!envStatus.supabaseConfigured) return null;
  const cookieStore = await cookies();
  return createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL as string,
    getSupabasePublicKey(),
    {
      cookies: {
        getAll() {
          return cookieStore.getAll();
        },
        setAll(cookiesToSet) {
          try {
            cookiesToSet.forEach(({ name, value, options }) =>
              cookieStore.set(name, value, options),
            );
          } catch {
            // Dipanggil dari Server Component: set cookie tidak didukung di sini;
            // middleware yang me-refresh sesi (lihat middleware.ts).
          }
        },
      },
      // Data SELALU segar: fetch Next.js tidak boleh men-cache respons
      // PostgREST. no-store di sini membuat setiap baca server mengenai
      // database live; biaya tambahannya kecil untuk aplikasi operasi
      // realtime ini. CATATAN (2026-11-19): no-store BUKAN perbaikan
      // untuk "daftar brand basi" — penyebabnya ternyata wait spek e2e
      // yang false-positive (getByText("Brand dibuat.") cocok dengan
      // hint statis "…setelah brand dibuat."), bukan cache. no-store
      // dipertahankan sebagai hardening: bila ada mutasi yang lupa
      // revalidatePath, baca server tetap segar.
      global: {
        fetch: (input: RequestInfo | URL, init?: RequestInit) =>
          fetch(input, {
            ...init,
            cache: "no-store",
            signal: init?.signal ?? AbortSignal.timeout(SUPABASE_FETCH_TIMEOUT_MS),
          }),
      },
    },
  );
}

/**
 * Memoisasi per request (S-11/S-2): satu render boleh memanggil
 * getSupabaseServerClient() berkali-kali (halaman detail konten
 * memanggilnya 7x); cache() dari React membuat semuanya memakai satu
 * klien yang sama dalam satu request.
 */
export const getSupabaseServerClient = cache(createSupabaseServerClient);

/** Client admin (service role). null bila key tidak tersedia. Server-only. */
function createSupabaseAdminClient(): SupabaseClient | null {
  if (!envStatus.supabaseConfigured || !envStatus.serviceRoleConfigured) {
    return null;
  }
  return createAdminClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL as string,
    process.env.SUPABASE_SERVICE_ROLE_KEY as string,
    { auth: { autoRefreshToken: false, persistSession: false } },
  );
}

/** Memoisasi per request (S-11/S-2): klien admin tidak membawa cookie. */
export const getSupabaseAdminClient = cache(createSupabaseAdminClient);

/** Pengguna dari sesi saat ini, atau null bila belum login / belum dikonfigurasi. */
async function fetchCurrentUser() {
  const supabase = await getSupabaseServerClient();
  if (!supabase) return null;
  const {
    data: { user },
  } = await supabase.auth.getUser();
  return user;
}

/**
 * Memoisasi per request (S-11/S-2): auth.getUser() adalah round-trip
 * ke Supabase; tanpa memo, tiap pemanggil (halaman, konteks, aksi
 * tenancy) membayarnya berulang dalam satu render.
 */
export const getCurrentUser = cache(fetchCurrentUser);
