/**
 * Server actions AI Assistant — features/ai/actions.ts (P8-02/8.4/8.7).
 * Pola analytics/actions.ts: Zod dulu (boundary), lalu sesi + peran dari
 * DB (BUKAN dari body), lalu Supabase client sesi (RLS penegak terakhir).
 * - D-010 (permanen): AI draft-only — TIDAK ADA jalur dari AI ke
 *   simpan/setuju/terbit tanpa aksi manusia eksplisit. Insert versi baru
 *   HANYA lewat RPC 0022 insert_ai_draft_version (append-only; snapshot
 *   yang disetujui tidak pernah dimutasi).
 * - Input mentah TIDAK disimpan (ASUMSI-8D): log hanya referensi.
 * - AI NONAKTIF: adapter = NullAdapter — aksi berakhir not_configured
 *   yang jujur + baris log tercatat (status not_configured).
 */
"use server";

import { revalidatePath } from "next/cache";
import type { SupabaseClient } from "@supabase/supabase-js";
import { getSupabaseAdminClient, getSupabaseServerClient } from "@/lib/supabase/server";
import { SUPABASE_NOT_CONFIGURED_ID } from "@/lib/env";
import { brandInScope, campaignInBrandScope, can } from "@/lib/permissions";
import type { WorkspaceRole } from "@/lib/permissions";
import {
  aiActionInputSchema,
  aiSettingsSchema,
  insertAiDraftVersionSchema,
} from "@/lib/validation/schemas";
import { getCallerBrandScope, getCallerRole } from "@/features/planning/context";
import {
  AiTimeoutError,
  getAiAdapter,
  NULL_PROVIDER_ID,
  withAdapterTimeout,
  type AiAdapterResult,
} from "./adapter";
import { hashContent, hashDraftContent, type AiDraftForProvenance } from "./provenance";
import {
  AI_ACCESS_DENIED_ID,
  AI_DISABLED_ID,
  AI_INJECTION_BLOCKED_ID,
  AI_NOT_CONFIGURED_ID,
  AI_RETENTION_DAYS,
  AI_TABLES_UNAVAILABLE_ID,
  AI_USAGE_LIMIT_ID,
} from "./constants";
import { buildMetricPayload, extractMetricClaims, verifyGroundingNumbers } from "./grounding";
import { buildAdapterScanText, scanUntrustedContent } from "./safety";
import { AI_SETTINGS_KEY, getAiSettings } from "./settings";
import { AI_OUTPUT_SCHEMAS } from "./schemas";
import { getCampaignMetricsForGrounding, listAiContextComments } from "./queries";
import type { AiActionResult, AiMetricPayload, InsertAiDraftVersionRpcResult } from "./types";

const ok = (message: string, extra?: Partial<AiActionResult>): AiActionResult => ({
  ok: true,
  message,
  ...extra,
});
const fail = (message: string, extra?: Partial<AiActionResult>): AiActionResult => ({
  ok: false,
  message,
  ...extra,
});

function isMissingTableMessage(message: string): boolean {
  return /Could not find the table|Could not find the function|does not exist|42P01|PGRST205/i.test(
    message,
  );
}

function dbErrorMessage(error: { message?: string } | null, fallback: string): string {
  const message = error?.message ?? fallback;
  if (isMissingTableMessage(message)) return AI_TABLES_UNAVAILABLE_ID;
  // S-4: jangan bocorkan pesan database mentah ke UI; detail hanya ke log server.
  if (error?.message) console.error("[db]", fallback, error.message);
  return fallback;
}

function asRpcResult(data: unknown): InsertAiDraftVersionRpcResult | null {
  if (!data || typeof data !== "object") return null;
  return data as InsertAiDraftVersionRpcResult;
}

/**
 * S3 - Satu-satunya jalur tulis log AI: RPC SECURITY DEFINER
 * `log_ai_generation` (0045). INSERT langsung ke ai_generations sudah
 * ditutup (policy + grant dicabut). Status `completed` hanya boleh
 * dicatat server (service_role) - karena itu RPC dipanggil lewat admin
 * client bila tersedia; bila tidak, lewat klien pengguna (anggota hanya
 * boleh mencatat status non-completed). Kuota atomik ditegakkan RPC.
 * Melempar Error("AI_USAGE_LIMIT") bila kuota harian penuh saat mencatat
 * `completed` (pemanggil memetakan ke `usage_limit`).
 */
async function logGeneration(
  supabase: SupabaseClient,
  row: {
    workspaceId: string;
    userId: string;
    feature: string;
    inputReference: string;
    outputReference?: string | null;
    status: string;
    errorCategory: string;
    provider?: string | null;
    model?: string | null;
    errorMessage?: string | null;
    outputHash?: string | null;
    usageInputTokens?: number | null;
    usageOutputTokens?: number | null;
    /** Label pola injeksi yang cocok (R-5/R4) — hanya untuk status blocked. */
    matchedPatterns?: string[] | null;
  },
): Promise<string | undefined> {
  const client = getSupabaseAdminClient() ?? supabase;
  const { data, error } = await client.rpc("log_ai_generation", {
    p_workspace_id: row.workspaceId,
    p_actor_user_id: row.userId,
    p_feature: row.feature,
    p_status: row.status,
    p_input_reference: row.inputReference,
    p_output_reference: row.outputReference ?? null,
    p_provider: row.provider ?? "none",
    p_model: row.model ?? null,
    p_error_category: row.errorCategory,
    p_error_message: row.errorMessage ?? null,
    p_output_hash: row.outputHash ?? null,
    p_usage_input_tokens: row.usageInputTokens ?? null,
    p_usage_output_tokens: row.usageOutputTokens ?? null,
    p_matched_patterns: row.matchedPatterns ?? [],
  });
  if (error) {
    if (error.message.includes("AI_USAGE_LIMIT")) {
      throw new Error("AI_USAGE_LIMIT");
    }
    return undefined;
  }
  return typeof data === "string" ? data : undefined;
}

/** Jalankan satu aksi AI (8.3): konteks → validasi → adapter → log. */
export async function runAiAction(
  _prev: AiActionResult,
  formData: FormData,
): Promise<AiActionResult> {
  const parsed = aiActionInputSchema.safeParse({
    workspaceId: formData.get("workspaceId"),
    feature: formData.get("feature"),
    locale: formData.get("locale") ?? "id",
    contextType: formData.get("contextType"),
    contextId:
      String(formData.get("contextId") ?? "") === "" ? null : String(formData.get("contextId")),
    audience: String(formData.get("audience") ?? ""),
    objective: String(formData.get("objective") ?? ""),
    pillar: String(formData.get("pillar") ?? ""),
    channel: String(formData.get("channel") ?? ""),
    targetChannel: String(formData.get("targetChannel") ?? ""),
    targetFormat: String(formData.get("targetFormat") ?? ""),
    sourceText: String(formData.get("sourceText") ?? ""),
    periodStart:
      String(formData.get("periodStart") ?? "") === "" ? null : String(formData.get("periodStart")),
    periodEnd:
      String(formData.get("periodEnd") ?? "") === "" ? null : String(formData.get("periodEnd")),
  });
  if (!parsed.success) {
    return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  }
  const input = parsed.data;
  const inputReference =
    input.contextType === "manual"
      ? `manual:${input.feature}`
      : `${input.contextType}:${input.contextId ?? "none"}`;
  const supabase = await getSupabaseServerClient();
  if (!supabase) return fail(SUPABASE_NOT_CONFIGURED_ID);
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) return fail("Anda harus masuk dulu.");
  // S7 - Penolakan pra-adapter dicatat sebagai `rejected` (jejak audit).
  const logRejected = async (
    errorCategory: string,
    message: string,
    code: string,
    extra?: Partial<AiActionResult>,
  ): Promise<AiActionResult> => {
    const generationId = await logGeneration(supabase, {
      workspaceId: input.workspaceId,
      userId: user.id,
      feature: input.feature,
      inputReference,
      status: "rejected",
      errorCategory,
      errorMessage: message,
    });
    return fail(message, { code, generationId, ...extra });
  };
  const role = (await getCallerRole(input.workspaceId, user.id)) as WorkspaceRole | null;
  if (!role || !can(role, "use_ai")) {
    return logRejected("forbidden", AI_ACCESS_DENIED_ID, "FORBIDDEN");
  }
  const settings = await getAiSettings(supabase, input.workspaceId);
  if (!settings.enabled) {
    return logRejected("ai_disabled", AI_DISABLED_ID, "AI_DISABLED");
  }
  // Kuota harian (ASUMSI-8E): hanya completed yang dihitung; -1 = bukan
  // member yang boleh memakai AI (RPC 0022).
  const { data: usageData, error: usageError } = await supabase.rpc("ai_daily_usage_count", {
    p_workspace_id: input.workspaceId,
  });
  if (usageError) {
    return fail(dbErrorMessage(usageError, "Gagal memeriksa kuota AI."));
  }
  const used = usageData as number;
  if (used < 0) return logRejected("forbidden", AI_ACCESS_DENIED_ID, "FORBIDDEN");
  if (used >= settings.dailyLimit) {
    return logRejected("usage_limit", AI_USAGE_LIMIT_ID, "usage_limit", {
      usage: { used, limit: settings.dailyLimit },
    });
  }
  // Safety (8.6): pindai TIDAK dilakukan di sini. Seluruh input adapter
  // (instruksi + konteks DB + konten tidak tepercaya) dipindai dalam SATU
  // panggilan setelah konteks ter-resolusi, sebelum adapter dipanggil (T3).
  // Resolusi context (tenant + brand scope; RLS penegak terakhir).
  let metricPayload: AiMetricPayload | null = null;
  let contentBrief = "";
  let commentBodies: string[] = [];
  let sourceContext = "";
  if (input.contextType === "content_item" && input.contextId) {
    const { data, error } = await supabase
      .from("content_items")
      .select("id, title, brand_id, internal_description, objective_text")
      .eq("id", input.contextId)
      .eq("workspace_id", input.workspaceId)
      .single();
    if (error || !data) return fail("Konten context tidak ditemukan di workspace ini.");
    const scope = await getCallerBrandScope(input.workspaceId, user.id);
    if (!brandInScope(scope, (data as { brand_id: string }).brand_id)) {
      return logRejected("forbidden", "Konten ini di luar scope brand Anda.", "FORBIDDEN");
    }
    sourceContext = `Konten: ${(data as { title: string | null }).title ?? "(tanpa judul)"}`;
    // Snapshot brief konten (T2): deskripsi internal + objektif konten
    // diteruskan sebagai konten TIDAK TEPERCAYA (bukan instruksi).
    contentBrief = [
      (data as { internal_description?: string | null }).internal_description ?? "",
      (data as { objective_text?: string | null }).objective_text ?? "",
    ]
      .filter((part) => part !== "")
      .join("\n");
    const itemComments = await listAiContextComments(supabase, "content_item", input.contextId);
    if (itemComments.ok) {
      commentBodies = itemComments.data.map((comment) => comment.body);
    }
  } else if (input.contextType === "campaign" && input.contextId) {
    const { data, error } = await supabase
      .from("campaigns")
      .select("id, name")
      .eq("id", input.contextId)
      .eq("workspace_id", input.workspaceId)
      .single();
    if (error || !data) return fail("Campaign context tidak ditemukan di workspace ini.");
    sourceContext = `Campaign: ${(data as { name: string }).name}`;
    // S8 - Brand scope campaign (fail-closed): campaign hanya boleh dipakai
    // bila SEMUA brand-nya dalam scope pemanggil; campaign tanpa brand
    // terlihat semua anggota (aturan yang sama dengan brandInScope).
    const campaignScope = await getCallerBrandScope(input.workspaceId, user.id);
    const { data: campaignBrandLinks, error: campaignBrandLinksError } = await supabase
      .from("campaign_brands")
      .select("brand_id")
      .eq("campaign_id", input.contextId);
    if (campaignBrandLinksError) {
      return fail(dbErrorMessage(campaignBrandLinksError, "Gagal memeriksa brand campaign."));
    }
    const campaignBrandIds = (campaignBrandLinks ?? []).map(
      (link) => (link as { brand_id: string }).brand_id,
    );
    if (!campaignInBrandScope(campaignScope, campaignBrandIds)) {
      return logRejected("forbidden", "Campaign ini di luar scope brand Anda.", "FORBIDDEN");
    }
    if (input.feature === "campaign_summary" && input.periodStart && input.periodEnd) {
      const metricsRes = await getCampaignMetricsForGrounding(
        supabase,
        input.workspaceId,
        input.contextId,
        input.periodStart,
        input.periodEnd,
      );
      if (!metricsRes.ok) return fail(AI_TABLES_UNAVAILABLE_ID);
      const payload = buildMetricPayload({
        campaignId: input.contextId,
        campaignName: (data as { name: string }).name,
        periodStart: input.periodStart,
        periodEnd: input.periodEnd,
        rows: metricsRes.data,
      });
      sourceContext =
        payload.metrics.length === 0
          ? `${sourceContext} — data tidak tersedia (periode ${input.periodStart} s.d. ${input.periodEnd})`
          : `${sourceContext} — ${payload.metrics.length} metrik (periode ${input.periodStart} s.d. ${input.periodEnd})`;
      metricPayload = payload;
    }
    const campaignComments = await listAiContextComments(supabase, "campaign", input.contextId);
    if (campaignComments.ok) {
      commentBodies = campaignComments.data.map((comment) => comment.body);
    }
  } else if (input.contextType === "comment_thread" && input.contextId) {
    const commentsRes = await listAiContextComments(supabase, "content_item", input.contextId);
    if (!commentsRes.ok) return fail(AI_TABLES_UNAVAILABLE_ID);
    sourceContext =
      commentsRes.data.length === 0
        ? "Thread komentar: belum ada komentar"
        : `Thread komentar: ${commentsRes.data.length} komentar`;
    commentBodies = commentsRes.data.map((comment) => comment.body);
  } else {
    sourceContext = "Teks yang diberikan user";
  }
  // Rakitan input adapter (T2/T3): metrik grounding lengkap + isi komentar
  // + snapshot brief diteruskan sebagai konten TIDAK TEPERCAYA - bukan
  // sebagai instruksi. Seluruh input ini dipindai dalam SATU panggilan
  // (buildAdapterScanText) sebelum adapter dipanggil.
  const untrustedParts: string[] = [];
  if (input.sourceText !== "") untrustedParts.push(`Teks sumber: ${input.sourceText}`);
  if (contentBrief !== "") untrustedParts.push(`Brief konten: ${contentBrief}`);
  if (commentBodies.length > 0)
    untrustedParts.push(`Komentar konteks:\n${commentBodies.join("\n")}`);
  const adapterInput = {
    workspaceId: input.workspaceId,
    feature: input.feature,
    locale: input.locale,
    contextSummary: sourceContext,
    userInstruction: [
      input.objective ? `Tujuan: ${input.objective}` : "",
      input.audience ? `Audiens: ${input.audience}` : "",
      input.pillar ? `Pilar: ${input.pillar}` : "",
      input.channel ? `Channel: ${input.channel}` : "",
      input.targetChannel ? `Target channel: ${input.targetChannel}` : "",
      input.targetFormat ? `Target format: ${input.targetFormat}` : "",
    ]
      .filter(Boolean)
      .join("\n"),
    untrustedContent: untrustedParts.length > 0 ? untrustedParts.join("\n") : undefined,
    metrics: metricPayload ?? undefined,
  };
  // Safety (8.6): SATU pindai atas SELURUH input adapter - instruksi user
  // (termasuk targetChannel/targetFormat) + ringkasan konteks DB (judul
  // konten/nama campaign/komentar) + konten tidak tepercaya.
  const scan = scanUntrustedContent(buildAdapterScanText(adapterInput));
  if (scan.blocked) {
    const generationId = await logGeneration(supabase, {
      workspaceId: input.workspaceId,
      userId: user.id,
      feature: input.feature,
      inputReference,
      status: "blocked",
      errorCategory: "prompt_injection",
      matchedPatterns: scan.matches,
    });
    revalidatePath("/ai");
    return fail(AI_INJECTION_BLOCKED_ID, {
      code: "prompt_injection",
      generationId,
      usage: { used, limit: settings.dailyLimit },
    });
  }
  // Gerbang provider (T1): tanpa provider, gagal jujur di sini - sebelum
  // adapter dipanggil. Pesan + kategori sama dengan kegagalan adapter
  // "not_configured" agar alur gagal yang sudah terbukti live tidak berubah.
  const adapter = getAiAdapter();
  if (adapter.providerId === NULL_PROVIDER_ID) {
    const generationId = await logGeneration(supabase, {
      workspaceId: input.workspaceId,
      userId: user.id,
      feature: input.feature,
      inputReference,
      status: "not_configured",
      errorCategory: "provider_not_configured",
    });
    revalidatePath("/ai");
    return fail(AI_NOT_CONFIGURED_ID, {
      code: "provider_not_configured",
      generationId,
      sourceContext,
      usage: { used, limit: settings.dailyLimit },
    });
  }
  // S5 - Pemanggilan adapter dibatasi AI_ACTION_TIMEOUT_MS (30 dtk) lewat
  // AbortSignal.timeout + race; timeout dicatat failed/provider_error.
  let result: AiAdapterResult<unknown>;
  try {
    result = await withAdapterTimeout((signal) =>
      adapter.generateStructuredDraft(
        { ...adapterInput, signal },
        AI_OUTPUT_SCHEMAS[input.feature],
      ),
    );
  } catch (error) {
    if (error instanceof AiTimeoutError) {
      const generationId = await logGeneration(supabase, {
        workspaceId: input.workspaceId,
        userId: user.id,
        feature: input.feature,
        inputReference,
        status: "failed",
        errorCategory: "provider_error",
        errorMessage: error.message,
      });
      revalidatePath("/ai");
      return fail("Permintaan AI melewati batas waktu 30 detik. Coba lagi.", {
        code: "provider_error",
        generationId,
        sourceContext,
        usage: { used, limit: settings.dailyLimit },
      });
    }
    throw error;
  }
  if (!result.ok) {
    const generationId = await logGeneration(supabase, {
      workspaceId: input.workspaceId,
      userId: user.id,
      feature: input.feature,
      inputReference,
      status: "not_configured",
      errorCategory: result.code,
    });
    revalidatePath("/ai");
    return fail(result.code === "provider_not_configured" ? AI_NOT_CONFIGURED_ID : result.message, {
      code: result.code,
      generationId,
      sourceContext,
      usage: { used, limit: settings.dailyLimit },
    });
  }
  // Jalur sukses (hanya tercapai bila provider sudah dipilih nanti):
  // validasi output terstruktur 100% — gagal = gagal aksi.
  const validated = AI_OUTPUT_SCHEMAS[input.feature].safeParse(result.data);
  if (!validated.success) {
    const generationId = await logGeneration(supabase, {
      workspaceId: input.workspaceId,
      userId: user.id,
      feature: input.feature,
      inputReference,
      status: "failed",
      errorCategory: "invalid_output",
    });
    revalidatePath("/ai");
    return fail("Output AI tidak lolos validasi struktur — aksi gagal, tidak ada yang disimpan.", {
      code: "invalid_output",
      generationId,
      sourceContext,
      usage: { used, limit: settings.dailyLimit },
    });
  }
  // Verifikasi grounding (T2): angka metrik yang dikutip output HARUS cocok
  // dengan payload metrik - diperiksa SEBELUM status "completed" dicatat.
  // Hanya bila ada metrik grounding dan output mengutip angka metrik
  // (campaign_summary); tanpa metrik tidak ada yang bisa diverifikasi.
  if (metricPayload !== null && metricPayload.metrics.length > 0) {
    const claims = extractMetricClaims(validated.data);
    if (claims.length > 0) {
      const groundingCheck = verifyGroundingNumbers(metricPayload, claims);
      if (!groundingCheck.ok) {
        const generationId = await logGeneration(supabase, {
          workspaceId: input.workspaceId,
          userId: user.id,
          feature: input.feature,
          inputReference,
          status: "failed",
          errorCategory: "grounding_mismatch",
        });
        revalidatePath("/ai");
        return fail(
          "Hasil AI tidak lolos verifikasi grounding — angka yang dikutip tidak cocok dengan data metrik.",
          {
            code: "grounding_mismatch",
            generationId,
            sourceContext,
            usage: { used, limit: settings.dailyLimit },
          },
        );
      }
    }
  }

  // S2/S9 - Hash konten kanonis + token dari respons adapter dicatat
  // bersama status completed (kuota atomik ditegakkan RPC).
  const isDraftFeature =
    input.feature === "brief" || input.feature === "content_draft" || input.feature === "repurpose";
  const outputHash = isDraftFeature
    ? hashDraftContent(input.feature, validated.data as unknown as AiDraftForProvenance)
    : hashContent(input.feature, JSON.stringify(validated.data), "", "");
  let generationId: string | undefined;
  try {
    generationId = await logGeneration(supabase, {
      workspaceId: input.workspaceId,
      userId: user.id,
      feature: input.feature,
      inputReference,
      outputReference: `ai-draft:${input.feature}:${Date.now()}`,
      status: "completed",
      errorCategory: "none",
      outputHash,
      usageInputTokens: result.usage.inputTokens ?? null,
      usageOutputTokens: result.usage.outputTokens ?? null,
    });
  } catch (error) {
    if (error instanceof Error && error.message === "AI_USAGE_LIMIT") {
      revalidatePath("/ai");
      return fail(AI_USAGE_LIMIT_ID, {
        code: "usage_limit",
        usage: { used: settings.dailyLimit, limit: settings.dailyLimit },
      });
    }
    throw error;
  }
  revalidatePath("/ai");
  // R-5/R3: bila penulisan log gagal, generationId undefined — draft TETAP
  // ditampilkan (bukan pesan sukses tanpa hasil), dengan catatan jujur
  // bahwa log gagal dicatat. Kuota TIDAK bertambah karena tidak ada baris
  // completed yang tercatat; insert tetap bisa tanpa referensi generasi
  // (RPC menerima aiGenerationId null — provenance "tanpa generasi").
  if (!generationId) {
    return ok(
      "Draft AI siap — tinjau, edit, lalu masukkan sebagai versi baru bila cocok. (Catatan: log generasi gagal dicatat, jadi draft ini tidak punya referensi generasi.)",
      {
        draft: validated.data,
        sourceContext,
        usage: { used, limit: settings.dailyLimit },
      },
    );
  }
  return ok("Draft AI siap — tinjau, edit, lalu masukkan sebagai versi baru bila cocok.", {
    draft: validated.data,
    generationId,
    sourceContext,
    usage: { used: used + 1, limit: settings.dailyLimit },
  });
}

/** Insert draft AI sebagai versi baru konten (RPC 0022, D-010). */
export async function insertAiDraftVersionAction(
  _prev: AiActionResult,
  formData: FormData,
): Promise<AiActionResult> {
  const parsed = insertAiDraftVersionSchema.safeParse({
    workspaceId: formData.get("workspaceId"),
    contentItemId: formData.get("contentItemId"),
    script: formData.get("script"),
    caption: formData.get("caption"),
    cta: String(formData.get("cta") ?? ""),
    briefSnapshot: String(formData.get("briefSnapshot") ?? "{}"),
    changeSummary: formData.get("changeSummary"),
    aiGenerationId: formData.get("aiGenerationId"),
  });
  if (!parsed.success) {
    return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  }
  const input = parsed.data;
  let briefSnapshot: unknown;
  try {
    briefSnapshot = JSON.parse(input.briefSnapshot);
  } catch {
    return fail("Brief snapshot bukan JSON yang valid.");
  }
  const supabase = await getSupabaseServerClient();
  if (!supabase) return fail(SUPABASE_NOT_CONFIGURED_ID);
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) return fail("Anda harus masuk dulu.");
  const role = (await getCallerRole(input.workspaceId, user.id)) as WorkspaceRole | null;
  if (!role || !can(role, "use_ai") || !can(role, "create_edit_content")) {
    return fail("Peran Anda tidak boleh menyimpan versi konten.", { code: "FORBIDDEN" });
  }
  const { data: item, error: itemError } = await supabase
    .from("content_items")
    .select("id, brand_id")
    .eq("id", input.contentItemId)
    .eq("workspace_id", input.workspaceId)
    .single();
  if (itemError || !item) {
    return fail("Konten tidak ditemukan di workspace ini.", { code: "INVALID_ITEM" });
  }
  const scope = await getCallerBrandScope(input.workspaceId, user.id);
  if (!brandInScope(scope, (item as { brand_id: string }).brand_id)) {
    return fail("Konten ini di luar scope brand Anda.", { code: "FORBIDDEN" });
  }
  // S2 - Hitung hash konten kanonis untuk provenance. Feature diambil dari
  // baris generasi (sumber kebenaran); bila tanpa generasi, tebak dari
  // briefSnapshot (ada title -> brief, sisanya content_draft).
  let generationFeature: string | null = null;
  if (input.aiGenerationId) {
    const { data: generationRow } = await supabase
      .from("ai_generations")
      .select("feature")
      .eq("id", input.aiGenerationId)
      .eq("workspace_id", input.workspaceId)
      .maybeSingle();
    generationFeature = (generationRow as { feature?: string } | null)?.feature ?? null;
  }
  const briefTitle = (briefSnapshot as { title?: unknown } | null)?.title;
  const featureForHash =
    generationFeature ??
    (typeof briefTitle === "string" && briefTitle.length > 0 ? "brief" : "content_draft");
  const draftForHash: AiDraftForProvenance =
    featureForHash === "brief"
      ? (briefSnapshot as AiDraftForProvenance)
      : { script: input.script, caption: input.caption, cta: input.cta ?? "" };
  const contentHash = hashDraftContent(featureForHash, draftForHash);
  const { data, error } = await supabase.rpc("insert_ai_draft_version", {
    p_content_item_id: input.contentItemId,
    p_script: input.script,
    p_caption: input.caption,
    p_cta: input.cta === "" ? null : input.cta,
    p_brief_snapshot: briefSnapshot,
    p_change_summary: input.changeSummary,
    p_ai_generation_id: input.aiGenerationId,
    p_content_hash: contentHash,
  });
  if (error) return fail(dbErrorMessage(error, "Gagal menyimpan versi AI."));
  const result = asRpcResult(data);
  if (!result?.ok) {
    return fail(result?.message ?? "Gagal menyimpan versi AI.", { code: result?.code });
  }
  revalidatePath("/ai");
  revalidatePath("/konten");
  const provenanceNote =
    result.content_matches_generation === true
      ? " (sesuai draft AI)"
      : result.content_matches_generation === false
        ? " (diedit dari draft AI)"
        : "";
  return ok(
    `Versi ${result.version_number ?? "?"} tersimpan sebagai draft AI-assisted${provenanceNote} — snapshot yang sudah disetujui tidak berubah.`,
    { code: result.code },
  );
}

/** Simpan pengaturan AI workspace (owner/admin saja — RLS 0003 menegakkan). */
export async function saveAiSettingsAction(
  _prev: AiActionResult,
  formData: FormData,
): Promise<AiActionResult> {
  const parsed = aiSettingsSchema.safeParse({
    workspaceId: formData.get("workspaceId"),
    enabled: String(formData.get("enabled") ?? "false"),
    dailyLimit: String(formData.get("dailyLimit") ?? "10"),
    dailyTokenBudget: String(formData.get("dailyTokenBudget") ?? ""),
  });
  if (!parsed.success) {
    return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  }
  const input = parsed.data;
  const supabase = await getSupabaseServerClient();
  if (!supabase) return fail(SUPABASE_NOT_CONFIGURED_ID);
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) return fail("Anda harus masuk dulu.");
  const role = (await getCallerRole(input.workspaceId, user.id)) as WorkspaceRole | null;
  if (!role || !["owner", "admin"].includes(role)) {
    return fail("Hanya owner/admin yang boleh mengatur AI.", { code: "FORBIDDEN" });
  }
  const { error } = await supabase.from("workspace_settings").upsert(
    {
      workspace_id: input.workspaceId,
      key: AI_SETTINGS_KEY,
      value_json: {
        enabled: input.enabled,
        dailyLimit: input.dailyLimit,
        dailyTokenBudget: input.dailyTokenBudget,
      },
    },
    { onConflict: "workspace_id,key" },
  );
  if (error) return fail(dbErrorMessage(error, "Gagal menyimpan pengaturan AI."));
  revalidatePath("/ai");
  return ok("Pengaturan AI disimpan.");
}

/**
 * S4 - Pembersihan log AI manual oleh operator (owner/admin).
 * Retensi 90 hari TIDAK berjalan otomatis (belum ada scheduled worker -
 * RECORDED DECISION, ADR-0014). Operator menjalankan aksi ini secara
 * berkala; RPC `cleanup_ai_generations` menghapus baris yang lebih tua
 * dari AI_RETENTION_DAYS.
 */
export async function cleanupAiGenerationsAction(
  _prev: AiActionResult,
  formData: FormData,
): Promise<AiActionResult> {
  const workspaceId = String(formData.get("workspaceId") ?? "");
  if (!workspaceId) return fail("workspace_id tidak valid.");
  const supabase = await getSupabaseServerClient();
  if (!supabase) return fail(SUPABASE_NOT_CONFIGURED_ID);
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) return fail("Anda harus masuk dulu.");
  const role = (await getCallerRole(workspaceId, user.id)) as WorkspaceRole | null;
  if (!role || !["owner", "admin"].includes(role)) {
    return fail("Hanya owner/admin yang boleh membersihkan log AI.", { code: "FORBIDDEN" });
  }
  const { data, error } = await supabase.rpc("cleanup_ai_generations", {
    p_workspace_id: workspaceId,
  });
  if (error) return fail(dbErrorMessage(error, "Gagal membersihkan log AI."));
  const deleted = typeof data === "number" ? data : 0;
  revalidatePath("/ai");
  return ok(
    deleted > 0
      ? `${deleted} baris log AI yang lebih tua dari ${AI_RETENTION_DAYS} hari dihapus.`
      : `Tidak ada baris log AI yang lebih tua dari ${AI_RETENTION_DAYS} hari.`,
  );
}
