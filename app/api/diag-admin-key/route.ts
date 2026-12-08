import { NextResponse } from "next/server";
import { getSupabaseAdminClient } from "@/lib/supabase/server";

/**
 * Temporary diagnostic (R-1): what role the runtime admin key has.
 * Never leaks the secret: only returns the JWT role claim
 * ("service_role" / "anon") and whether the admin client is null.
 * DELETE after diagnosis.
 */
function adminKeyRole(): "service_role" | "anon" | "other" | "not-jwt" | "missing" {
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY ?? "";
  if (!key) return "missing";
  const parts = key.split(".");
  if (parts.length !== 3) return "not-jwt";
  try {
    const payload = JSON.parse(Buffer.from(parts[1], "base64url").toString("utf8")) as {
      role?: unknown;
    };
    if (payload.role === "service_role") return "service_role";
    if (payload.role === "anon") return "anon";
    return "other";
  } catch {
    return "not-jwt";
  }
}

export async function GET() {
  let adminClientNull: boolean | null = null;
  let adminClientError: string | null = null;
  try {
    adminClientNull = getSupabaseAdminClient() === null;
  } catch (error) {
    adminClientError = error instanceof Error ? error.message : String(error);
  }
  return NextResponse.json({
    keyPresent: Boolean(process.env.SUPABASE_SERVICE_ROLE_KEY),
    keyRole: adminKeyRole(),
    adminClientNull,
    adminClientError,
  });
}
