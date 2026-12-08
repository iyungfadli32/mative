/**
 * Helper bersama server action — lib/action-helpers.ts ((i) R-1).
 * `requireUser()` sebelumnya diduplikasi identik di 5 file actions
 * (approval, campaign, planning, production, publishing).
 *
 * PENGECUALIAN yang disengaja: `features/tenancy/actions.ts` TIDAK memakai
 * helper ini — ia memakai `getCurrentUser()` yang ter-memoisasi per request
 * (S-11/S-2); menggantinya dengan `auth.getUser()` mentah akan menambah
 * satu round-trip auth per aksi tenancy.
 */
import type { SupabaseClient, User } from "@supabase/supabase-js";
import { getSupabaseServerClient } from "@/lib/supabase/server";

/** Klien Supabase sesi + pengguna yang masuk (null bila keduanya tidak ada). */
export async function requireUser(): Promise<{
  supabase: SupabaseClient | null;
  user: User | null;
}> {
  const supabase = await getSupabaseServerClient();
  if (!supabase) return { supabase: null, user: null };
  const {
    data: { user },
  } = await supabase.auth.getUser();
  return { supabase, user };
}
