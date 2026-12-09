/**
 * Server actions Production Operations — features/production/actions.ts (P3-04 s.d. P3-11)
 * Aturan (pola Phase 2, features/planning/actions.ts):
 *  - Zod dulu (boundary), lalu sesi + peran dari DB (BUKAN dari body),
 *    lalu Supabase client sesi (RLS penegak terakhir).
 *  - Operasi multi-tulis (task + checklist, komentar + mention, restore
 *    versi, ganti template default) lewat RPC 0010 — SATU transaksi Postgres.
 *  - Brief/script disimpan lewat RPC 0008 (update_content_item_with_version)
 *    — SETIAP simpan membuat versi baru (P3-05/P3-10).
 *  - Upload aset: file TIDAK PERNAH lewat Server Action (batas body
 *    Next.js 1 MB — temuan (c) K-1). Alur signed URL: prepare (baris
 *    'uploading' + signed upload URL via service-role) → browser PUT
 *    langsung ke Storage → confirm (unduh via service-role, validasi
 *    ulang magic bytes + ukuran, lalu 'ready' + asset_versions v1;
 *    gagal → 'failed' + objek dihapus). Maks 10 MB tetap berlaku
 *    (ADR-0009 §4). MIME dicek dari ISI file, bukan ekstensi.
 *  - TIDAK ADA approval, publishing, integrasi provider, analytics, AI,
 *    billing di sini. TIDAK ADA klaim "terhubung".
 */
"use server";

import { randomUUID } from "node:crypto";
import { logoInUseMessage } from "./asset-messages";
import { dbErrorMessage } from "@/lib/db-errors";
import { requireUser } from "@/lib/action-helpers";
import { revalidatePath } from "next/cache";
import { getSupabaseAdminClient, getSupabaseServerClient } from "@/lib/supabase/server";
import { SUPABASE_NOT_CONFIGURED_ID } from "@/lib/env";
import { can, isLimited } from "@/lib/permissions";
import type { WorkspaceRole } from "@/lib/permissions";
import {
  assetAttachSchema,
  assetConfirmUploadSchema,
  assetDeleteSchema,
  assetUploadCancelSchema,
  assetDetachSchema,
  assetPrepareUploadSchema,
  assetConfirmVersionUploadSchema,
  assetPrepareVersionUploadSchema,
  assetRestoreVersionSchema,
  assetRetryUploadSchema,
  assetSignedUrlRefreshSchema,
  contentAssetMoveSchema,
  sweepStaleAssetUploadsSchema,
  briefTemplateSchema,
  briefTemplateUpdateSchema,
  briefTemplateSchemaJson,
  clientCommentsSettingSchema,
  commentDeleteSchema,
  commentEditSchema,
  commentSchema,
  markNotificationReadSchema,
  restoreVersionSchema,
  setDefaultBriefTemplateSchema,
  taskChecklistDeleteSchema,
  taskChecklistSchema,
  taskChecklistToggleSchema,
  taskChecklistUpdateSchema,
  taskSchema,
  taskStatusSchema,
  taskUpdateSchema,
  updateBriefSchema,
} from "@/lib/validation/schemas";
import { DEFAULT_TIMEZONE } from "@/lib/time";
import { zonedWallClockToUtcIso } from "@/features/publishing/utils";
import { getCallerRole, PLANNING_TABLES_UNAVAILABLE_ID } from "@/features/planning/context";
import { canEditSpecificContent } from "@/features/planning/transitions";
import { isValidTaskTransition } from "./transitions";
import { ASSET_BUCKET, DEFAULT_BRIEF_TEMPLATE_FIELDS } from "./constants";
import { getAssetSignedUrl } from "./queries";
import { alignFilenameExtension, sanitizeFileName, validateAssetFile } from "./mime";
import { countUnreadNotifications, listMyNotifications } from "./queries";
import type { AppNotification, BriefTemplate } from "./types";

export type ProductionActionResult = {
  ok: boolean;
  message: string;
  taskId?: string;
  commentId?: string;
  assetId?: string;
  templateId?: string;
  versionNumber?: number;
  duplicateOf?: { id: string; name: string };
  signedUrl?: string;
  contentItemId?: string;
};

/**
 * Hasil prepare upload: signed URL TIDAK PERNAH dibuat di client —
 * dibuat di server (service-role) dan hanya berlaku untuk SATU path
 * objek ini; tokennya sekali pakai (dihapus Storage sesudah PUT).
 */
export type PrepareAssetUploadResult = {
  ok: boolean;
  message: string;
  assetId?: string;
  objectKey?: string;
  signedUrl?: string;
  versionNumber?: number;
};

export type SweepStaleAssetUploadsResult = ProductionActionResult & {
  sweptCount?: number;
  storageRemoved?: number;
  storageFailed?: number;
};

export type NotificationBellResult = ProductionActionResult & {
  unreadCount: number;
  notifications: AppNotification[];
};

const ok = (message: string, extra?: Partial<ProductionActionResult>): ProductionActionResult => ({
  ok: true,
  message,
  ...extra,
});
const fail = (
  message: string,
  extra?: Partial<ProductionActionResult>,
): ProductionActionResult => ({
  ok: false,
  message,
  ...extra,
});

async function requireRole(workspaceId: string, userId: string): Promise<WorkspaceRole | null> {
  const role = await getCallerRole(workspaceId, userId);
  return (role as WorkspaceRole | null) ?? null;
}

function revalidateProduction() {
  for (const p of [
    "/tugas",
    "/pustaka",
    "/template-brief",
    "/ide",
    "/konten",
    "/kalender",
    "/board",
    "/pengaturan",
    "/dashboard",
  ]) {
    revalidatePath(p);
  }
}

/** Role yang boleh menulis template brief (cermin RLS 0009: owner/admin/manager/strategist). */
function canManageTemplates(role: WorkspaceRole): boolean {
  return ["owner", "admin", "manager", "strategist"].includes(role);
}

/** Role yang boleh menghapus template / aset (cermin RLS 0009: owner/admin/manager). */
function canDeleteProduction(role: WorkspaceRole): boolean {
  return ["owner", "admin", "manager"].includes(role);
}

/** R-2 R-6: gerbang ubah/hapus komentar — samakan dengan createCommentAction. */
async function assertCanModifyComment(
  supabase: NonNullable<Awaited<ReturnType<typeof getSupabaseServerClient>>>,
  role: WorkspaceRole,
  comment: { workspace_id: string; target_type: string; target_id: string },
): Promise<string | null> {
  if (role !== "viewer_client") {
    return can(role, "comment") ? null : "Peran Anda tidak boleh berkomentar.";
  }
  const [shared, allowed] = await Promise.all([
    supabase.rpc("is_comment_target_shared", {
      p_target_type: comment.target_type,
      p_target_id: comment.target_id,
    }),
    supabase.rpc("is_client_comment_allowed", { p_ws_id: comment.workspace_id }),
  ]);
  if (shared.error || allowed.error) return "Tidak dapat memeriksa akses komentar klien.";
  if (!shared.data || !allowed.data) {
    return "Komentar klien tidak lagi diizinkan di sini — tautan dibagikan dicabut atau pengaturan komentar klien dimatikan.";
  }
  return null;
}

/** R-2 R-9: cari aset lain di workspace yang sama dengan checksum yang sama. */
async function findDuplicateAsset(
  supabase: NonNullable<Awaited<ReturnType<typeof getSupabaseServerClient>>>,
  workspaceId: string,
  checksum: string,
  excludeAssetId: string,
): Promise<{ id: string; name: string } | null> {
  const { data, error } = await supabase
    .from("assets")
    .select("id, original_filename")
    .eq("workspace_id", workspaceId)
    .eq("checksum", checksum)
    .neq("id", excludeAssetId)
    .eq("processing_status", "ready")
    .limit(1)
    .maybeSingle();
  if (error || !data) return null;
  return { id: data.id, name: data.original_filename };
}

// ============================================================================
// P3-06 — Tasks
// ============================================================================

export async function createTaskAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const checklistRaw = formData.get("checklist");
  const checklist =
    typeof checklistRaw === "string" && checklistRaw.trim() !== ""
      ? checklistRaw
          .split("\n")
          .map((s) => s.trim())
          .filter(Boolean)
      : [];
  const parsed = taskSchema.safeParse({
    workspaceId: formData.get("workspaceId"),
    parentType: formData.get("parentType"),
    parentId: formData.get("parentId"),
    title: formData.get("title"),
    description: formData.get("description") ?? "",
    assigneeUserId: formData.get("assigneeUserId") ?? "",
    dueAt: formData.get("dueAt") ?? "",
    priority: formData.get("priority") ?? "medium",
    estimateMinutes: formData.get("estimateMinutes") ?? "",
    checklist,
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !can(role, "manage_tasks")) return fail("Peran Anda tidak boleh membuat task.");
  if (
    isLimited(role, "manage_tasks") &&
    parsed.data.assigneeUserId &&
    parsed.data.assigneeUserId !== user.id
  ) {
    return fail("Anda hanya boleh menugaskan task kepada diri sendiri.");
  }
  const { data, error } = await supabase.rpc("create_task_with_checklist", {
    p_workspace_id: parsed.data.workspaceId,
    p_parent_type: parsed.data.parentType,
    p_parent_id: parsed.data.parentId,
    p_title: parsed.data.title,
    p_description: parsed.data.description || null,
    p_assignee_user_id: parsed.data.assigneeUserId,
    p_due_at: parsed.data.dueAt,
    p_priority: parsed.data.priority,
    p_estimate_minutes: parsed.data.estimateMinutes,
    p_checklist: parsed.data.checklist.map((title, i) => ({ title, sort_order: i })),
  });
  if (error)
    return fail(dbErrorMessage(error, "Gagal membuat task", PLANNING_TABLES_UNAVAILABLE_ID));
  const result = data as { ok: boolean; message?: string; task_id?: string } | null;
  if (!result?.ok) return fail(result?.message ?? "Gagal membuat task.");
  revalidateProduction();
  return ok("Task dibuat.", { taskId: result.task_id });
}

export async function transitionTaskAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = taskStatusSchema.safeParse({
    taskId: formData.get("taskId"),
    workspaceId: formData.get("workspaceId"),
    toStatus: formData.get("toStatus"),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !can(role, "manage_tasks"))
    return fail("Peran Anda tidak boleh mengubah status task.");
  const { data: task } = await supabase
    .from("tasks")
    .select("status")
    .eq("id", parsed.data.taskId)
    .single();
  if (task && !isValidTaskTransition(task.status as never, parsed.data.toStatus as never)) {
    return fail(
      `Transisi status dari "${task.status}" ke "${parsed.data.toStatus}" tidak diizinkan.`,
    );
  }
  const { data, error } = await supabase.rpc("transition_task_status", {
    p_task_id: parsed.data.taskId,
    p_new_status: parsed.data.toStatus,
  });
  if (error)
    return fail(
      dbErrorMessage(error, "Gagal mengubah status task", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  const result = data as { ok: boolean; message?: string } | null;
  if (!result?.ok) return fail(result?.message ?? "Gagal mengubah status task.");
  revalidateProduction();
  return ok("Status task diubah.", { taskId: parsed.data.taskId });
}

export async function addChecklistItemAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = taskChecklistSchema.safeParse({
    taskId: formData.get("taskId"),
    workspaceId: formData.get("workspaceId"),
    title: formData.get("title"),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !can(role, "manage_tasks"))
    return fail("Peran Anda tidak boleh mengubah checklist task.");
  // R-2: sort_order dihitung per percobaan dan dilindungi kunci unik
  // (task_id, sort_order) — dua tambah bersamaan tidak lagi bisa
  // menghasilkan sort_order yang sama; tabrakan diulang (maks. 5x).
  let insertError: { code?: string; message: string } | null = null;
  for (let attempt = 0; attempt < 5; attempt += 1) {
    const { data: maxRow } = await supabase
      .from("task_checklist_items")
      .select("sort_order")
      .eq("task_id", parsed.data.taskId)
      .order("sort_order", { ascending: false })
      .limit(1)
      .single();
    const { error: insertedError } = await supabase.from("task_checklist_items").insert({
      task_id: parsed.data.taskId,
      title: parsed.data.title,
      sort_order: (maxRow?.sort_order ?? -1) + 1,
    });
    insertError = insertedError;
    if (!insertError || insertError.code !== "23505") break;
  }
  if (insertError)
    return fail(
      dbErrorMessage(insertError, "Gagal menambah item checklist", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  revalidateProduction();
  return ok("Item checklist ditambahkan.", { taskId: parsed.data.taskId });
}

export async function toggleChecklistItemAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = taskChecklistToggleSchema.safeParse({
    checklistItemId: formData.get("checklistItemId"),
    taskId: formData.get("taskId"),
    workspaceId: formData.get("workspaceId"),
    isDone: formData.get("isDone"),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !can(role, "manage_tasks"))
    return fail("Peran Anda tidak boleh mengubah checklist task.");
  const done = parsed.data.isDone === "true";
  const { data, error } = await supabase
    .from("task_checklist_items")
    .update({
      is_done: done,
      completed_by: done ? user.id : null,
      completed_at: done ? new Date().toISOString() : null,
      updated_at: new Date().toISOString(),
    })
    .eq("id", parsed.data.checklistItemId)
    .eq("task_id", parsed.data.taskId)
    .select("id");
  if (error)
    return fail(dbErrorMessage(error, "Gagal mengubah checklist", PLANNING_TABLES_UNAVAILABLE_ID));
  if (!data || data.length === 0)
    return fail("Tidak ada perubahan — Anda tidak berhak atau item tidak ditemukan.");
  revalidateProduction();
  return ok(done ? "Item ditandai selesai." : "Item dibuka lagi.", { taskId: parsed.data.taskId });
}

/** Ubah task (judul, deskripsi, penanggung jawab, tenggat, prioritas) — Batch S-4 (S-4). */
export async function updateTaskAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = taskUpdateSchema.safeParse({
    taskId: formData.get("taskId"),
    workspaceId: formData.get("workspaceId"),
    title: formData.get("title"),
    description: formData.get("description") ?? "",
    assigneeUserId: formData.get("assigneeUserId") ?? "",
    dueAt: formData.get("dueAt") ?? "",
    priority: formData.get("priority") ?? "medium",
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !can(role, "manage_tasks")) return fail("Peran Anda tidak boleh mengubah task.");
  // Muat task saat ini (untuk jejak audit + memastikan task ada di workspace ini).
  const { data: current, error: currentError } = await supabase
    .from("tasks")
    .select("id, title, description, assignee_user_id, due_at, priority")
    .eq("id", parsed.data.taskId)
    .eq("workspace_id", parsed.data.workspaceId)
    .single();
  if (currentError || !current) return fail("Task tidak ditemukan.");
  // Peran limited hanya boleh menugaskan kepada diri sendiri; pengalihan ke orang
  // lain diblokir, tetapi menyimpan task yang penanggung jawabnya orang lain tetap
  // diizinkan (penanggung jawab tidak berubah).
  if (
    isLimited(role, "manage_tasks") &&
    parsed.data.assigneeUserId &&
    parsed.data.assigneeUserId !== user.id &&
    parsed.data.assigneeUserId !== current.assignee_user_id
  ) {
    return fail("Anda hanya boleh menugaskan task kepada diri sendiri.");
  }
  // Konversi tenggat (wall-clock) ke UTC memakai zona workspace — JANGAN new Date()
  // (zona server UTC menggeser 7 jam), mengikuti pola publishing.
  let dueAtUtc: string | null = null;
  if (parsed.data.dueAt) {
    const { data: workspace } = await supabase
      .from("workspaces")
      .select("timezone")
      .eq("id", parsed.data.workspaceId)
      .single();
    const timezone = workspace?.timezone ?? DEFAULT_TIMEZONE;
    dueAtUtc = zonedWallClockToUtcIso(parsed.data.dueAt, timezone);
    if (!dueAtUtc) return fail("Tanggal/waktu tidak valid.");
  }
  const after = {
    title: parsed.data.title,
    description: parsed.data.description ?? "",
    assignee_user_id: parsed.data.assigneeUserId ?? null,
    due_at: dueAtUtc,
    priority: parsed.data.priority,
  };
  const { data, error } = await supabase
    .from("tasks")
    .update(after)
    .eq("id", parsed.data.taskId)
    .eq("workspace_id", parsed.data.workspaceId)
    .select("id");
  if (error)
    return fail(dbErrorMessage(error, "Gagal mengubah task", PLANNING_TABLES_UNAVAILABLE_ID));
  if (!data || data.length === 0)
    return fail("Tidak ada perubahan — Anda tidak berhak atau item tidak ditemukan.");
  // Jejak audit best-effort: gagal log tidak boleh menggagalkan aksi utama.
  await supabase.from("activity_logs").insert({
    workspace_id: parsed.data.workspaceId,
    actor_user_id: user.id,
    entity_type: "task",
    entity_id: parsed.data.taskId,
    action: "task_updated",
    before_snapshot: {
      title: current.title,
      description: current.description,
      assignee_user_id: current.assignee_user_id,
      due_at: current.due_at,
      priority: current.priority,
    },
    after_snapshot: after,
    metadata: {},
  });
  revalidateProduction();
  return ok("Task diubah.", { taskId: parsed.data.taskId });
}

/** Ubah judul item checklist — Batch S-4 (S-4). */
export async function updateChecklistItemAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = taskChecklistUpdateSchema.safeParse({
    checklistItemId: formData.get("checklistItemId"),
    taskId: formData.get("taskId"),
    workspaceId: formData.get("workspaceId"),
    title: formData.get("title"),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !can(role, "manage_tasks"))
    return fail("Peran Anda tidak boleh mengubah item checklist.");
  const { data, error } = await supabase
    .from("task_checklist_items")
    .update({ title: parsed.data.title })
    .eq("id", parsed.data.checklistItemId)
    .eq("task_id", parsed.data.taskId)
    .select("id");
  if (error)
    return fail(
      dbErrorMessage(error, "Gagal mengubah item checklist", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  if (!data || data.length === 0)
    return fail("Tidak ada perubahan — Anda tidak berhak atau item tidak ditemukan.");
  revalidateProduction();
  return ok("Item checklist diubah.", { taskId: parsed.data.taskId });
}

/** Hapus item checklist — Batch S-4 (S-4). */
export async function deleteChecklistItemAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = taskChecklistDeleteSchema.safeParse({
    checklistItemId: formData.get("checklistItemId"),
    taskId: formData.get("taskId"),
    workspaceId: formData.get("workspaceId"),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !can(role, "manage_tasks"))
    return fail("Peran Anda tidak boleh menghapus item checklist.");
  const { data, error } = await supabase
    .from("task_checklist_items")
    .delete()
    .eq("id", parsed.data.checklistItemId)
    .eq("task_id", parsed.data.taskId)
    .select("id");
  if (error)
    return fail(
      dbErrorMessage(error, "Gagal menghapus item checklist", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  if (!data || data.length === 0)
    return fail("Tidak ada perubahan — Anda tidak berhak atau item tidak ditemukan.");
  revalidateProduction();
  return ok("Item checklist dihapus.", { taskId: parsed.data.taskId });
}

// ============================================================================
// P3-05 — Brief templates + brief
// ============================================================================

const BRIEF_TEMPLATE_COLUMNS =
  "id, workspace_id, name, is_default, schema_json, created_at, updated_at";

/**
 * Buat template default bila workspace belum punya (lazy, idempotent).
 * MENGEMBALIKAN baris template-nya: pemanggil JANGAN membaca ulang
 * dengan getDefaultBriefTemplate/listBriefTemplates sesudah memanggil
 * ini — Next.js me-memoize fetch GET yang sama dalam SATU render,
 * sehingga baca ulang mengembalikan daftar kosong dari sebelum insert
 * (cacat e2e 2026-11-19, repro deterministik: template tercatat di DB
 * live, tapi halaman tetap menampilkan "Belum ada template"). Baris
 * dari insert (.select() sesudah insert = POST, tidak kena memoize)
 * atau dari pemeriksaan awal adalah data segar yang bisa dipakai
 * langsung.
 */
export async function ensureDefaultBriefTemplate(
  workspaceId: string,
): Promise<{ ok: boolean; message: string; template?: BriefTemplate | null }> {
  const { supabase, user } = await requireUser();
  if (!supabase || !user) return { ok: false, message: "Anda harus masuk dulu." };
  const role = await requireRole(workspaceId, user.id);
  if (!role || !canManageTemplates(role)) return { ok: false, message: "Tidak berhak." };
  const { data: existing } = await supabase
    .from("brief_templates")
    .select(BRIEF_TEMPLATE_COLUMNS)
    .eq("workspace_id", workspaceId)
    .eq("is_default", true)
    .single();
  if (existing) {
    return {
      ok: true,
      message: "Template default sudah ada.",
      template: existing as BriefTemplate,
    };
  }
  const { data: inserted, error } = await supabase
    .from("brief_templates")
    .insert({
      workspace_id: workspaceId,
      name: "Template Brief Standar",
      schema_json: { fields: DEFAULT_BRIEF_TEMPLATE_FIELDS },
      is_default: true,
    })
    .select(BRIEF_TEMPLATE_COLUMNS)
    .single();
  if (error) {
    if (error.code === "23505") {
      // Balapan: template dibuat pemuatan lain di saat bersamaan —
      // baca dengan bentuk query berbeda (kolom penuh + order +
      // limit, bukan .single()) agar tidak kena memoize GET render ini.
      const { data: raced } = await supabase
        .from("brief_templates")
        .select(BRIEF_TEMPLATE_COLUMNS)
        .eq("workspace_id", workspaceId)
        .eq("is_default", true)
        .order("created_at", { ascending: true })
        .limit(1);
      return {
        ok: true,
        message: "Template default sudah ada.",
        template: (raced?.[0] as BriefTemplate | undefined) ?? null,
      };
    }
    return {
      ok: false,
      message: dbErrorMessage(
        error,
        "Gagal membuat template default",
        PLANNING_TABLES_UNAVAILABLE_ID,
      ),
    };
  }
  return {
    ok: true,
    message: "Template default dibuat.",
    template: inserted as BriefTemplate,
  };
}

export async function createBriefTemplateAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  let schemaJson: unknown = null;
  try {
    schemaJson = JSON.parse(String(formData.get("schemaJson") ?? ""));
  } catch {
    return fail("Skema template (JSON) tidak valid.");
  }
  const schemaParsed = briefTemplateSchemaJson.safeParse(schemaJson);
  if (!schemaParsed.success)
    return fail(schemaParsed.error.issues[0]?.message ?? "Skema template tidak valid.");
  const parsed = briefTemplateSchema.safeParse({
    workspaceId: formData.get("workspaceId"),
    name: formData.get("name"),
    schemaJson: schemaParsed.data,
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !canManageTemplates(role))
    return fail("Hanya owner/admin/manager/strategist yang boleh membuat template brief.");
  const { data, error } = await supabase
    .from("brief_templates")
    .insert({
      workspace_id: parsed.data.workspaceId,
      name: parsed.data.name,
      schema_json: parsed.data.schemaJson,
      is_default: false,
    })
    .select("id")
    .single();
  if (error)
    return fail(dbErrorMessage(error, "Gagal membuat template", PLANNING_TABLES_UNAVAILABLE_ID));
  revalidateProduction();
  return ok("Template brief dibuat.", { templateId: (data as { id: string } | null)?.id });
}

export async function updateBriefTemplateAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  let schemaJson: unknown = null;
  try {
    schemaJson = JSON.parse(String(formData.get("schemaJson") ?? ""));
  } catch {
    return fail("Skema template (JSON) tidak valid.");
  }
  const schemaParsed = briefTemplateSchemaJson.safeParse(schemaJson);
  if (!schemaParsed.success)
    return fail(schemaParsed.error.issues[0]?.message ?? "Skema template tidak valid.");
  const parsed = briefTemplateUpdateSchema.safeParse({
    templateId: formData.get("templateId"),
    workspaceId: formData.get("workspaceId"),
    name: formData.get("name"),
    schemaJson: schemaParsed.data,
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !canManageTemplates(role))
    return fail("Hanya owner/admin/manager/strategist yang boleh mengubah template brief.");
  const { error } = await supabase
    .from("brief_templates")
    .update({
      name: parsed.data.name,
      schema_json: parsed.data.schemaJson,
      updated_at: new Date().toISOString(),
    })
    .eq("id", parsed.data.templateId)
    .eq("workspace_id", parsed.data.workspaceId);
  if (error)
    return fail(dbErrorMessage(error, "Gagal mengubah template", PLANNING_TABLES_UNAVAILABLE_ID));
  revalidateProduction();
  return ok("Template brief diubah.", { templateId: parsed.data.templateId });
}

/** Hapus template (form biasa — tanpa pesan hasil; halaman dimuat ulang). */
export async function deleteBriefTemplateAction(formData: FormData): Promise<void> {
  const templateId = String(formData.get("templateId") ?? "");
  const workspaceId = String(formData.get("workspaceId") ?? "");
  if (!templateId || !workspaceId) return;
  const { supabase, user } = await requireUser();
  if (!supabase || !user) return;
  const role = await requireRole(workspaceId, user.id);
  if (!role || !canDeleteProduction(role)) return;
  await supabase
    .from("brief_templates")
    .delete()
    .eq("id", templateId)
    .eq("workspace_id", workspaceId);
  revalidateProduction();
}

export async function setDefaultBriefTemplateAction(formData: FormData): Promise<void> {
  const parsed = setDefaultBriefTemplateSchema.safeParse({
    workspaceId: formData.get("workspaceId"),
    templateId: formData.get("templateId"),
  });
  if (!parsed.success) return;
  const { supabase, user } = await requireUser();
  if (!supabase || !user) return;
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !canManageTemplates(role)) return;
  await supabase.rpc("set_default_brief_template", {
    p_workspace_id: parsed.data.workspaceId,
    p_template_id: parsed.data.templateId,
  });
  revalidateProduction();
}

async function loadItemForVersionUpdate(
  supabase: NonNullable<Awaited<ReturnType<typeof requireUser>>["supabase"]>,
  contentItemId: string,
) {
  const { data: item } = await supabase
    .from("content_items")
    .select(
      "id, workspace_id, title, internal_description, objective, funnel_stage, priority, due_at, campaign_id, pillar_id, audience_id, owner_user_id",
    )
    .eq("id", contentItemId)
    .single();
  const { data: latest } = await supabase
    .from("content_versions")
    .select("brief_snapshot, script, caption, cta, creative_notes")
    .eq("content_item_id", contentItemId)
    .order("version_number", { ascending: false })
    .limit(1)
    .single();
  return { item, latest };
}

/** Simpan brief (P3-05): brief_snapshot baru + versi baru via RPC 0008. */
export async function updateBriefAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  let briefSnapshot: unknown = null;
  try {
    briefSnapshot = JSON.parse(String(formData.get("briefSnapshot") ?? ""));
  } catch {
    return fail("Isi brief (JSON) tidak valid.");
  }
  const parsed = updateBriefSchema.safeParse({
    contentItemId: formData.get("contentItemId"),
    workspaceId: formData.get("workspaceId"),
    briefSnapshot,
    changeSummary: formData.get("changeSummary"),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  const { item, latest } = await loadItemForVersionUpdate(supabase, parsed.data.contentItemId);
  if (!item) return fail("Content item tidak ditemukan.");
  if (!role || !canEditSpecificContent(role, item.owner_user_id === user.id))
    return fail("Peran Anda tidak boleh mengedit konten ini.");
  const baseVersionRaw = formData.get("baseVersion");
  const baseVersion =
    baseVersionRaw === null || baseVersionRaw === "" ? null : Number(baseVersionRaw);
  const { data, error } = await supabase.rpc("update_content_item_with_version", {
    p_content_item_id: parsed.data.contentItemId,
    p_title: item.title,
    p_internal_description: item.internal_description,
    p_objective: item.objective,
    p_funnel_stage: item.funnel_stage,
    p_priority: item.priority,
    p_due_at: item.due_at,
    p_campaign_id: item.campaign_id,
    p_pillar_id: item.pillar_id,
    p_audience_id: item.audience_id,
    p_script: latest?.script ?? null,
    p_caption: latest?.caption ?? null,
    p_cta: latest?.cta ?? null,
    p_creative_notes: latest?.creative_notes ?? null,
    p_brief_snapshot: parsed.data.briefSnapshot,
    p_change_summary: parsed.data.changeSummary,
    p_base_version: baseVersion,
  });
  if (error)
    return fail(dbErrorMessage(error, "Gagal menyimpan brief", PLANNING_TABLES_UNAVAILABLE_ID));
  const result = data as { ok: boolean; message?: string; version_number?: number } | null;
  if (!result?.ok) return fail(result?.message ?? "Gagal menyimpan brief.");
  revalidateProduction();
  return ok(`Brief disimpan sebagai versi v${result.version_number}.`, {
    versionNumber: result.version_number,
    contentItemId: parsed.data.contentItemId,
  });
}

/** Simpan script/caption/CTA (tab Script, P3-11): versi baru via RPC 0008. */
export async function updateScriptAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const contentItemId = String(formData.get("contentItemId") ?? "");
  const workspaceId = String(formData.get("workspaceId") ?? "");
  const changeSummary = String(formData.get("changeSummary") ?? "").trim();
  if (!contentItemId || !workspaceId) return fail("Data tidak valid.");
  if (changeSummary.length < 2) return fail("Ringkasan perubahan wajib diisi.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(workspaceId, user.id);
  const { item, latest } = await loadItemForVersionUpdate(supabase, contentItemId);
  if (!item) return fail("Content item tidak ditemukan.");
  if (!role || !canEditSpecificContent(role, item.owner_user_id === user.id))
    return fail("Peran Anda tidak boleh mengedit konten ini.");
  const baseVersionRaw = formData.get("baseVersion");
  const baseVersion =
    baseVersionRaw === null || baseVersionRaw === "" ? null : Number(baseVersionRaw);
  const { data, error } = await supabase.rpc("update_content_item_with_version", {
    p_content_item_id: contentItemId,
    p_title: item.title,
    p_internal_description: item.internal_description,
    p_objective: item.objective,
    p_funnel_stage: item.funnel_stage,
    p_priority: item.priority,
    p_due_at: item.due_at,
    p_campaign_id: item.campaign_id,
    p_pillar_id: item.pillar_id,
    p_audience_id: item.audience_id,
    p_script: String(formData.get("script") ?? ""),
    p_caption: String(formData.get("caption") ?? ""),
    p_cta: String(formData.get("cta") ?? ""),
    p_creative_notes: String(formData.get("creativeNotes") ?? ""),
    p_brief_snapshot: latest?.brief_snapshot ?? {},
    p_change_summary: changeSummary,
    p_base_version: baseVersion,
  });
  if (error)
    return fail(dbErrorMessage(error, "Gagal menyimpan script", PLANNING_TABLES_UNAVAILABLE_ID));
  const result = data as { ok: boolean; message?: string; version_number?: number } | null;
  if (!result?.ok) return fail(result?.message ?? "Gagal menyimpan script.");
  revalidateProduction();
  return ok(`Script disimpan sebagai versi v${result.version_number}.`, {
    versionNumber: result.version_number,
    contentItemId,
  });
}

// ============================================================================
// P3-07 / P3-08 — Assets
// ============================================================================

/**
 * P3-07 — Siapkan unggahan aset (langkah 1 dari 3, perbaikan (c) K-1).
 * File TIDAK lewat sini: action ini hanya memvalidasi metadata yang
 * dideklarasikan klien (nama/ukuran/MIME), membuat baris aset
 * 'uploading', lalu mengembalikan signed upload URL (service-role)
 * agar browser PUT langsung ke Storage. Validasi yang menentukan
 * (magic bytes + ukuran sebenarnya) terjadi di confirmAssetUploadAction,
 * dari ISI file yang sudah sampai di Storage.
 *
 * Aset TIDAK di-scope per brand (keputusan desain — lihat audit (a) S-6):
 * yang ditegakkan di sini adalah keanggotaan workspace + peran upload,
 * sama seperti jalur upload lama.
 */
export async function prepareAssetUploadAction(input: {
  workspaceId: string;
  fileName: string;
  byteSize: number;
  mimeType: string;
}): Promise<PrepareAssetUploadResult> {
  const parsed = assetPrepareUploadSchema.safeParse(input);
  if (!parsed.success)
    return { ok: false, message: parsed.error.issues[0]?.message ?? "Data tidak valid." };
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return {
      ok: false,
      message: supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID,
    };
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !can(role, "upload_assets"))
    return { ok: false, message: "Peran Anda tidak boleh mengunggah aset." };
  const admin = getSupabaseAdminClient();
  if (!admin) {
    // Tanpa service-role key, signed upload URL tidak bisa dibuat —
    // JANGAN diam-diam kembali ke jalur File lewat Server Action
    // (batas 1 MB). Pesan ini jujur: konfigurasi server yang kurang.
    return {
      ok: false,
      message: "Unggah aset belum bisa dipakai: kunci service-role belum dikonfigurasi di server.",
    };
  }
  const assetId = randomUUID();
  const objectKey = `${parsed.data.workspaceId}/${assetId}/${sanitizeFileName(parsed.data.fileName)}`;
  // Baris dibuat 'uploading' dulu (ADR-0009 §4). MIME/ukuran di sini
  // masih DEKLARASI klien (untuk memenuhi NOT NULL + CHECK 0009);
  // nilai yang dipercaya ditulis ulang oleh confirm dari isi file.
  const { error: rowError } = await supabase.from("assets").insert({
    id: assetId,
    workspace_id: parsed.data.workspaceId,
    storage_bucket: ASSET_BUCKET,
    object_key: objectKey,
    original_filename: parsed.data.fileName.slice(0, 200),
    mime_type: parsed.data.mimeType,
    byte_size: parsed.data.byteSize,
    width: null,
    height: null,
    duration_ms: null,
    checksum: null,
    uploaded_by: user.id,
    processing_status: "uploading",
  });
  if (rowError)
    return {
      ok: false,
      message: dbErrorMessage(rowError, "Gagal mencatat aset", PLANNING_TABLES_UNAVAILABLE_ID),
    };
  const { data: signed, error: signError } = await admin.storage
    .from(ASSET_BUCKET)
    .createSignedUploadUrl(objectKey);
  if (signError || !signed?.signedUrl) {
    // Baris sudah tercatat tapi tidak ada URL — tandai gagal supaya
    // tidak menggantung sebagai 'uploading' selamanya.
    await supabase
      .from("assets")
      .update({ processing_status: "failed", updated_at: new Date().toISOString() })
      .eq("id", assetId);
    return {
      ok: false,
      message: `Gagal menyiapkan unggahan: ${signError?.message ?? "tidak ada URL"}`,
    };
  }
  return { ok: true, message: "Siap mengunggah.", assetId, objectKey, signedUrl: signed.signedUrl };
}

/**
 * P3-07 — Konfirmasi unggahan aset (langkah 3 dari 3, perbaikan (c) K-1).
 * Dipanggil sesudah browser PUT file ke signed upload URL. Mengunduh
 * objek dari Storage (service-role), memvalidasi ULANG dari isinya
 * (magic bytes + ukuran ≤ 10 MB via validateAssetFile), lalu menandai
 * 'ready' + insert asset_versions v1. Bila validasi gagal: tandai
 * 'failed' + hapus objek Storage (jangan tinggalkan file yatim).
 *
 * Idempotent: confirm yang diulang untuk aset yang sudah 'ready'
 * mengembalikan sukses tanpa menulis versi ganda (insert v1 memakai
 * ON CONFLICT abaikan duplikat dari percobaan sebelumnya).
 */
// R-2 R-7: minta signed URL baru untuk pratinjau aset yang kedaluwarsa
// (signed URL hanya berlaku 1 jam). AssetCard memakai ini untuk memulihkan
// pratinjau tanpa refresh halaman penuh, dan membedakan "tautan kedaluwarsa"
// dari "file gagal diunggah".
export async function refreshAssetSignedUrlAction(input: unknown): Promise<ProductionActionResult> {
  const parsed = assetSignedUrlRefreshSchema.safeParse(input);
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user) {
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  }
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role) return fail("Anda bukan anggota workspace ini.");
  const { data: asset } = await supabase
    .from("assets")
    .select("object_key, processing_status")
    .eq("id", parsed.data.assetId)
    .eq("workspace_id", parsed.data.workspaceId)
    .single();
  if (!asset) return fail("Aset tidak ditemukan.");
  if (asset.processing_status !== "ready") {
    return fail("Pratinjau belum tersedia — file masih diproses atau gagal diunggah.");
  }
  const signedUrl = await getAssetSignedUrl(supabase, asset.object_key as string);
  if (!signedUrl) return fail("Tautan pratinjau kedaluwarsa — muat ulang halaman.");
  return ok("Tautan pratinjau diperbarui.", {
    assetId: parsed.data.assetId,
    signedUrl,
  });
}

// R-2 R-3: pindahkan lampiran satu langkah ke atas/bawah. Urutan ditukar
// lewat RPC swap_content_asset_order (migrasi 0052) agar dua baris tidak
// pernah berbagi sort_order yang sama.
export async function moveAttachmentAction(input: unknown): Promise<ProductionActionResult> {
  const parsed = contentAssetMoveSchema.safeParse(input);
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user) {
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  }
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role) return fail("Anda bukan anggota workspace ini.");
  const { data: item } = await supabase
    .from("content_items")
    .select("owner_user_id")
    .eq("id", parsed.data.contentItemId)
    .single();
  if (!item) return fail("Konten tidak ditemukan.");
  if (!canEditSpecificContent(role, item.owner_user_id === user.id)) {
    return fail("Anda tidak berhak mengubah urutan lampiran konten ini.");
  }
  const { data: links, error: linksError } = await supabase
    .from("content_assets")
    .select("id, sort_order")
    .eq("content_item_id", parsed.data.contentItemId)
    .order("sort_order", { ascending: true })
    .order("created_at", { ascending: true });
  if (linksError)
    return fail(
      dbErrorMessage(linksError, "Gagal memuat lampiran", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  const index = (links ?? []).findIndex((link) => link.id === parsed.data.linkId);
  if (index < 0) return fail("Lampiran tidak ditemukan.");
  const neighborIndex = parsed.data.direction === "up" ? index - 1 : index + 1;
  const neighbor = links?.[neighborIndex];
  if (!neighbor) {
    return fail(
      parsed.data.direction === "up"
        ? "Lampiran sudah di paling atas."
        : "Lampiran sudah di paling bawah.",
    );
  }
  const { error: swapError } = await supabase.rpc("swap_content_asset_order", {
    p_link_a: parsed.data.linkId,
    p_link_b: neighbor.id,
  });
  if (swapError)
    return fail(
      dbErrorMessage(swapError, "Gagal memindahkan lampiran", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  revalidateProduction();
  return ok("Lampiran dipindahkan.", { contentItemId: parsed.data.contentItemId });
}

export async function confirmAssetUploadAction(input: {
  assetId: string;
  workspaceId: string;
  allowDuplicate?: boolean;
}): Promise<ProductionActionResult> {
  const parsed = assetConfirmUploadSchema.safeParse(input);
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !can(role, "upload_assets")) return fail("Peran Anda tidak boleh mengunggah aset.");
  const { data: asset } = await supabase
    .from("assets")
    .select("id, workspace_id, object_key, uploaded_by, processing_status, original_filename")
    .eq("id", parsed.data.assetId)
    .eq("workspace_id", parsed.data.workspaceId)
    .single();
  if (!asset) return fail("Aset tidak ditemukan.");
  if (asset.processing_status === "ready")
    return ok("Aset diunggah.", { assetId: parsed.data.assetId });
  if (asset.processing_status !== "uploading")
    return fail("Unggahan ini sudah ditandai gagal — unggah ulang filenya.");
  if (asset.uploaded_by !== user.id)
    return fail("Hanya pengunggah aset ini yang boleh mengonfirmasi unggahannya.");
  const admin = getSupabaseAdminClient();
  if (!admin) {
    return fail(
      "Konfirmasi unggahan belum bisa dipakai: kunci service-role belum dikonfigurasi di server.",
    );
  }
  const objectKey = asset.object_key as string;
  const failUpload = async (message: string): Promise<ProductionActionResult> => {
    // Tandai gagal + hapus objek yang sempat terunggah (best-effort).
    await supabase
      .from("assets")
      .update({ processing_status: "failed", updated_at: new Date().toISOString() })
      .eq("id", parsed.data.assetId);
    await admin.storage.from(ASSET_BUCKET).remove([objectKey]);
    return fail(message);
  };
  const { data: blob, error: downloadError } = await admin.storage
    .from(ASSET_BUCKET)
    .download(objectKey);
  if (downloadError || !blob) {
    return failUpload(
      "File belum sampai ke penyimpanan — periksa koneksi lalu unggah ulang filenya.",
    );
  }
  const buffer = Buffer.from(await blob.arrayBuffer());
  const validated = validateAssetFile(buffer);
  if (!validated.ok) return failUpload(validated.error);
  // R-2 R-4: selaraskan ekstensi nama file dengan MIME terdeteksi (mis.
  // PNG bernama .mp4, MOV bernama .mp4).
  const alignedName = alignFilenameExtension(asset.original_filename, validated.detected.mimeType);
  // R-2 R-9: peringatkan bila file identik sudah ada di pustaka workspace
  // yang sama. JANGAN tandai gagal (failUpload) — pengguna boleh
  // mengonfirmasi ulang dengan allowDuplicate.
  if (!parsed.data.allowDuplicate) {
    const duplicate = await findDuplicateAsset(
      supabase,
      parsed.data.workspaceId,
      validated.detected.sha256,
      parsed.data.assetId,
    );
    if (duplicate) {
      return fail(`File ini sudah ada di pustaka sebagai "${duplicate.name}".`, {
        duplicateOf: { id: duplicate.id, name: duplicate.name },
      });
    }
  }
  // v1 dulu, baru 'ready': bila insert versi gagal, baris tetap
  // 'uploading' dan confirm bisa diulang dengan aman (duplikat v1
  // dari percobaan sebelumnya diabaikan, bukan error).
  const { error: versionError } = await supabase.from("asset_versions").insert({
    asset_id: parsed.data.assetId,
    version_number: 1,
    storage_object_key: objectKey,
    mime_type: validated.detected.mimeType,
    byte_size: buffer.byteLength,
    uploaded_by: user.id,
  });
  if (versionError && versionError.code !== "23505") {
    return fail(
      dbErrorMessage(versionError, "Gagal mencatat versi aset", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  }
  const { error: readyError } = await supabase
    .from("assets")
    .update({
      mime_type: validated.detected.mimeType,
      byte_size: buffer.length,
      width: validated.detected.width,
      height: validated.detected.height,
      checksum: validated.detected.sha256,
      duration_ms: validated.detected.durationMs,
      original_filename: alignedName,
      processing_status: "ready",
      updated_at: new Date().toISOString(),
    })
    .eq("id", parsed.data.assetId);
  if (readyError)
    return fail(
      dbErrorMessage(readyError, "Gagal menandai aset siap", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  revalidateProduction();
  return ok("Aset diunggah.", { assetId: parsed.data.assetId });
}

// P1-15 (perbaikan Rendah, BT-5f): batalkan unggahan aset yang masih
// 'uploading'. Sebelum perbaikan ini, tombol "Batal" pada dialog duplikat
// hanya menutup dialog di klien — baris 'uploading' tetap di pustaka tanpa
// jalan keluar sampai sweeper 60 menit menandainya 'failed'. Aksi ini
// menghapus objek Storage (bila ada) lalu baris DB, supaya pengguna bisa
// membatalkan bersih dan mengunggah ulang dari awal. Aset yang sudah
// 'ready' TIDAK boleh dibatalkan lewat jalur ini — pakai hapus aset.
// Hanya pengunggah sendiri (dan peran yang boleh mengunggah) yang boleh
// membatalkan, supaya pengguna lain tidak menghapus unggahan orang lain.
export async function cancelAssetUploadAction(input: {
  assetId: string;
  workspaceId: string;
}): Promise<ProductionActionResult> {
  const parsed = assetUploadCancelSchema.safeParse(input);
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !can(role, "upload_assets")) return fail("Peran Anda tidak boleh mengunggah aset.");
  const { data: asset } = await supabase
    .from("assets")
    .select("id, workspace_id, object_key, uploaded_by, processing_status")
    .eq("id", parsed.data.assetId)
    .eq("workspace_id", parsed.data.workspaceId)
    .single();
  if (!asset) return fail("Aset tidak ditemukan.");
  if (asset.processing_status === "ready")
    return fail("Aset ini sudah terunggah — pakai hapus aset bila ingin membuangnya.");
  if (asset.processing_status !== "uploading")
    return fail("Unggahan ini sudah tidak aktif — tidak ada yang perlu dibatalkan.");
  if (asset.uploaded_by !== user.id)
    return fail("Hanya pengunggah aset ini yang boleh membatalkan unggahannya.");
  // Hapus objek Storage dulu (pola yang sama dengan deleteAssetAction):
  // bila gagal, baris DB TIDAK dihapus supaya tidak lahir file yatim.
  // Objek yang memang sudah tidak ada dianggap sudah bersih.
  if (asset.object_key) {
    const admin = getSupabaseAdminClient();
    if (admin) {
      const { error: removeError } = await admin.storage
        .from(ASSET_BUCKET)
        .remove([asset.object_key as string]);
      if (removeError && !/not found/i.test(removeError.message)) {
        return fail(
          `Gagal menghapus file aset dari penyimpanan: ${removeError.message}. Unggahan belum dibatalkan; coba lagi.`,
        );
      }
    }
  }
  const { error } = await supabase.from("assets").delete().eq("id", parsed.data.assetId);
  if (error)
    return fail(
      dbErrorMessage(error, "Gagal membatalkan unggahan", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  revalidateProduction();
  return ok("Unggahan dibatalkan — file yang sudah ada tetap tersimpan.");
}

// Perbaikan (c) T-1: unggah ulang aset yang gagal -- baris DB dipakai ulang
// (bukan baris baru), lalu confirmAssetUploadAction yang sama memvalidasi
// dan mengembalikan status 'ready'. Bila pembuatan signed URL gagal, baris
// dikembalikan ke 'failed' supaya tetap bisa dicoba lagi.
export async function prepareAssetRetryUploadAction(
  input: unknown,
): Promise<PrepareAssetUploadResult> {
  const parsed = assetRetryUploadSchema.safeParse(input);
  if (!parsed.success) return fail("Data unggah ulang aset tidak valid.");
  const { assetId, workspaceId } = parsed.data;
  const { supabase, user } = await requireUser();
  if (!supabase || !user) {
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  }
  const role = await requireRole(workspaceId, user.id);
  if (!role || !can(role, "upload_assets")) {
    return fail("Anda tidak berhak mengunggah aset di workspace ini.");
  }
  const { data: asset, error: assetError } = await supabase
    .from("assets")
    .select("id, workspace_id, object_key, processing_status")
    .eq("id", assetId)
    .eq("workspace_id", workspaceId)
    .single();
  if (assetError || !asset) return fail("Aset tidak ditemukan.");
  if (asset.processing_status !== "failed") {
    return fail("Hanya aset yang gagal diunggah yang bisa diunggah ulang.");
  }
  const { error: resetError } = await supabase
    .from("assets")
    .update({ processing_status: "uploading", updated_at: new Date().toISOString() })
    .eq("id", assetId)
    .eq("workspace_id", workspaceId);
  if (resetError) {
    return fail(
      dbErrorMessage(
        resetError,
        "Gagal menyiapkan unggah ulang aset.",
        PLANNING_TABLES_UNAVAILABLE_ID,
      ),
    );
  }
  const admin = getSupabaseAdminClient();
  if (!admin) {
    await supabase
      .from("assets")
      .update({ processing_status: "failed", updated_at: new Date().toISOString() })
      .eq("id", assetId)
      .eq("workspace_id", workspaceId);
    return fail("Unggahan belum bisa dipakai: kunci service-role belum dikonfigurasi di server.");
  }
  const { data: signed, error: signedError } = await admin.storage
    .from(ASSET_BUCKET)
    .createSignedUploadUrl(asset.object_key);
  if (signedError || !signed?.signedUrl) {
    await supabase
      .from("assets")
      .update({ processing_status: "failed", updated_at: new Date().toISOString() })
      .eq("id", assetId)
      .eq("workspace_id", workspaceId);
    return fail("Gagal menyiapkan unggah ulang aset. Coba lagi.");
  }
  revalidateProduction();
  return {
    ok: true,
    message: "Siap mengunggah ulang",
    assetId: asset.id,
    objectKey: asset.object_key,
    signedUrl: signed.signedUrl,
  };
}

// Perbaikan (c) T-3: siapkan unggahan versi baru aset. Nomor versi dihitung
// dari riwayat; baris versi baru dibuat saat confirm (bukan di sini) supaya
// unggahan yang ditinggalkan tidak meninggalkan baris versi setengah jadi.
export async function prepareAssetVersionUploadAction(
  input: unknown,
): Promise<PrepareAssetUploadResult> {
  const parsed = assetPrepareVersionUploadSchema.safeParse(input);
  if (!parsed.success) return fail("Data unggah versi aset tidak valid.");
  const { assetId, workspaceId, fileName } = parsed.data;
  const { supabase, user } = await requireUser();
  if (!supabase || !user) {
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  }
  const role = await requireRole(workspaceId, user.id);
  if (!role || !can(role, "upload_assets")) {
    return fail("Anda tidak berhak mengunggah aset di workspace ini.");
  }
  const { data: asset, error: assetError } = await supabase
    .from("assets")
    .select("id, workspace_id, processing_status")
    .eq("id", assetId)
    .eq("workspace_id", workspaceId)
    .single();
  if (assetError || !asset) return fail("Aset tidak ditemukan.");
  if (asset.processing_status !== "ready") {
    return fail(
      "Versi baru hanya bisa diunggah untuk aset yang sudah siap. Bila gagal, unggah ulang asetnya.",
    );
  }
  const { data: latest, error: latestError } = await supabase
    .from("asset_versions")
    .select("version_number")
    .eq("asset_id", assetId)
    .order("version_number", { ascending: false })
    .limit(1);
  if (latestError) {
    return fail(
      dbErrorMessage(
        latestError,
        "Gagal memuat riwayat versi aset.",
        PLANNING_TABLES_UNAVAILABLE_ID,
      ),
    );
  }
  const versionNumber = (latest?.[0]?.version_number ?? 0) + 1;
  const objectKey =
    workspaceId + "/" + assetId + "/v" + String(versionNumber) + "-" + sanitizeFileName(fileName);
  const admin = getSupabaseAdminClient();
  if (!admin) {
    return fail("Unggahan belum bisa dipakai: kunci service-role belum dikonfigurasi di server.");
  }
  const { data: signed, error: signedError } = await admin.storage
    .from(ASSET_BUCKET)
    .createSignedUploadUrl(objectKey);
  if (signedError || !signed?.signedUrl) {
    return fail("Gagal menyiapkan unggah versi aset. Coba lagi.");
  }
  return {
    ok: true,
    message: "Siap mengunggah versi " + String(versionNumber),
    assetId: asset.id,
    versionNumber,
    objectKey,
    signedUrl: signed.signedUrl,
  };
}

// Perbaikan (c) T-3: konfirmasi unggahan versi baru -- validasi file sama
// seperti confirmAssetUploadAction, lalu simpan baris versi dan arahkan aset
// ke object_key versi baru. Bila validasi gagal, objek versi dihapus dan
// aset tetap menunjuk versi lama (tidak ditandai gagal).
export async function confirmAssetVersionUploadAction(
  input: unknown,
): Promise<ProductionActionResult> {
  const parsed = assetConfirmVersionUploadSchema.safeParse(input);
  if (!parsed.success) return fail("Data konfirmasi versi aset tidak valid.");
  const { assetId, workspaceId, versionNumber, fileName } = parsed.data;
  const { supabase, user } = await requireUser();
  if (!supabase || !user) {
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  }
  const role = await requireRole(workspaceId, user.id);
  if (!role || !can(role, "upload_assets")) {
    return fail("Anda tidak berhak mengunggah aset di workspace ini.");
  }
  const { data: asset, error: assetError } = await supabase
    .from("assets")
    .select("id, workspace_id, object_key, processing_status")
    .eq("id", assetId)
    .eq("workspace_id", workspaceId)
    .single();
  if (assetError || !asset) return fail("Aset tidak ditemukan.");
  const objectKey =
    workspaceId + "/" + assetId + "/v" + String(versionNumber) + "-" + sanitizeFileName(fileName);
  const admin = getSupabaseAdminClient();
  if (!admin) {
    return fail(
      "Konfirmasi unggahan belum bisa dipakai: kunci service-role belum dikonfigurasi di server.",
    );
  }
  const { data: downloaded, error: downloadError } = await admin.storage
    .from(ASSET_BUCKET)
    .download(objectKey);
  if (downloadError || !downloaded) {
    return fail("File versi belum terunggah ke penyimpanan. Unggah dulu, lalu konfirmasi.");
  }
  const buffer = Buffer.from(await downloaded.arrayBuffer());
  const validated = validateAssetFile(buffer);
  if (!validated.ok) {
    await admin.storage.from(ASSET_BUCKET).remove([objectKey]);
    return fail(validated.error);
  }
  // R-2 R-4: selaraskan ekstensi nama file versi dengan MIME terdeteksi.
  const alignedName = alignFilenameExtension(fileName, validated.detected.mimeType);
  // R-2 R-9: peringatkan bila file identik sudah ada sebagai aset lain di
  // workspace yang sama (aset ini sendiri dikecualikan). Jangan hapus objek
  // — pengguna boleh mengonfirmasi ulang dengan allowDuplicate.
  if (!parsed.data.allowDuplicate) {
    const duplicate = await findDuplicateAsset(
      supabase,
      workspaceId,
      validated.detected.sha256,
      assetId,
    );
    if (duplicate) {
      return fail("File ini sudah ada di pustaka sebagai " + duplicate.name + ".", {
        duplicateOf: { id: duplicate.id, name: duplicate.name },
      });
    }
  }
  const { error: versionError } = await supabase.from("asset_versions").insert({
    asset_id: assetId,
    version_number: versionNumber,
    storage_object_key: objectKey,
    mime_type: validated.detected.mimeType,
    byte_size: buffer.byteLength,
    uploaded_by: user.id,
  });
  if (versionError) {
    if (versionError.code === "23505") {
      return fail("Versi ini sudah dikonfirmasi. Siapkan unggahan versi baru.");
    }
    return fail(
      dbErrorMessage(versionError, "Gagal menyimpan versi aset.", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  }
  const { error: updateError } = await supabase
    .from("assets")
    .update({
      object_key: objectKey,
      mime_type: validated.detected.mimeType,
      byte_size: buffer.byteLength,
      width: validated.detected.width ?? null,
      height: validated.detected.height ?? null,
      checksum: validated.detected.sha256,
      duration_ms: validated.detected.durationMs,
      original_filename: alignedName,
      processing_status: "ready",
      updated_at: new Date().toISOString(),
    })
    .eq("id", assetId)
    .eq("workspace_id", workspaceId);
  if (updateError)
    return fail(
      dbErrorMessage(updateError, "Gagal mengaktifkan versi aset.", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  revalidateProduction();
  return {
    ok: true,
    message: "Versi " + String(versionNumber) + " aset berhasil diunggah.",
    assetId,
    versionNumber,
  };
}

// Perbaikan (c) T-3: pulihkan versi aset lama -- mengikuti restoreVersionAction
// (konten). RPC restore_asset_version mencatat pulihan sebagai versi BARU.
export async function restoreAssetVersionAction(
  _prevState: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = assetRestoreVersionSchema.safeParse({
    assetId: formData.get("assetId"),
    workspaceId: formData.get("workspaceId"),
    versionId: formData.get("versionId"),
  });
  if (!parsed.success) return fail("Data pemulihan versi aset tidak valid.");
  const { assetId, workspaceId, versionId } = parsed.data;
  const { supabase, user } = await requireUser();
  if (!supabase || !user) {
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  }
  const role = await requireRole(workspaceId, user.id);
  if (!role || !can(role, "upload_assets")) {
    return fail("Anda tidak berhak memulihkan versi aset di workspace ini.");
  }
  const { data, error } = await supabase.rpc("restore_asset_version", {
    p_workspace_id: workspaceId,
    p_asset_id: assetId,
    p_version_id: versionId,
  });
  if (error)
    return fail(
      dbErrorMessage(error, "Gagal memulihkan versi aset.", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  const restored = data as { ok: boolean; version_number?: number; message?: string } | null;
  if (!restored?.ok) return fail(restored?.message ?? "Gagal memulihkan versi aset.");
  revalidateProduction();
  return ok(
    restored.version_number
      ? "Versi " + String(restored.version_number) + " aset berhasil dipulihkan."
      : "Versi aset berhasil dipulihkan.",
  );
}

// Perbaikan (c) T-1: penyapu unggahan 'uploading' yang terjebak. Dipanggil
// berkala dari halaman Pustaka; object_key hasil RPC ikut dihapus dari
// Storage supaya tidak tertinggal file yatim.
export async function sweepStaleAssetUploadsAction(
  input: unknown,
): Promise<SweepStaleAssetUploadsResult> {
  const parsed = sweepStaleAssetUploadsSchema.safeParse(input);
  if (!parsed.success) return fail("Data penyapu unggahan tidak valid.");
  const { workspaceId, olderThanMinutes } = parsed.data;
  const { supabase, user } = await requireUser();
  if (!supabase || !user) {
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  }
  const role = await requireRole(workspaceId, user.id);
  if (!role || !can(role, "upload_assets")) {
    return fail("Anda tidak berhak membersihkan unggahan di workspace ini.");
  }
  const { data, error } = await supabase.rpc("sweep_stale_asset_uploads", {
    p_workspace_id: workspaceId,
    p_older_than_minutes: olderThanMinutes,
  });
  if (error)
    return fail(
      dbErrorMessage(error, "Gagal membersihkan unggahan lama.", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  const swept = data as {
    ok: boolean;
    swept_count?: number;
    object_keys?: string[];
    message?: string;
  } | null;
  if (!swept?.ok) return fail(swept?.message ?? "Gagal membersihkan unggahan lama.");
  const objectKeys = swept.object_keys ?? [];
  let storageRemoved = 0;
  if (objectKeys.length > 0) {
    const admin = getSupabaseAdminClient();
    if (admin) {
      const { data: removed } = await admin.storage.from(ASSET_BUCKET).remove(objectKeys);
      storageRemoved = removed?.length ?? 0;
    }
  }
  const storageFailed = objectKeys.length - storageRemoved;
  const sweptCount = swept.swept_count ?? 0;
  revalidateProduction();
  return {
    ok: true,
    message:
      sweptCount === 0
        ? "Tidak ada unggahan lama yang perlu dibersihkan."
        : "Berhasil membersihkan " +
          String(sweptCount) +
          " unggahan lama" +
          (storageFailed > 0
            ? " (" + String(storageFailed) + " file belum terhapus dari penyimpanan)."
            : "."),
    sweptCount,
    storageRemoved,
    storageFailed,
  };
}

// Perbaikan (c) T-4: data lonceng notifikasi di Topbar (10 terbaru + jumlah
// belum dibaca). Gagal memuat daftar tidak melempar -- lonceng menampilkan
// kondisi kosong.
export async function getNotificationBellAction(): Promise<NotificationBellResult> {
  const { supabase, user } = await requireUser();
  if (!supabase || !user) {
    return {
      ok: false,
      message: supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID,
      unreadCount: 0,
      notifications: [],
    };
  }
  const [list, unreadCount] = await Promise.all([
    listMyNotifications(supabase, user.id, { limit: 10 }),
    countUnreadNotifications(supabase, user.id),
  ]);
  if (list.unavailable) {
    return { ok: true, message: "Notifikasi belum tersedia.", unreadCount: 0, notifications: [] };
  }
  return { ok: true, message: "Notifikasi dimuat.", unreadCount, notifications: list.data };
}

export async function attachAssetAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = assetAttachSchema.safeParse({
    contentItemId: formData.get("contentItemId"),
    workspaceId: formData.get("workspaceId"),
    assetId: formData.get("assetId"),
    usageRole: formData.get("usageRole") ?? "attachment",
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  const { data: item } = await supabase
    .from("content_items")
    .select("owner_user_id")
    .eq("id", parsed.data.contentItemId)
    .single();
  if (!item) return fail("Content item tidak ditemukan.");
  if (!role || !canEditSpecificContent(role, item.owner_user_id === user.id))
    return fail("Peran Anda tidak boleh melampirkan aset ke konten ini.");
  const { data: asset } = await supabase
    .from("assets")
    .select("processing_status")
    .eq("id", parsed.data.assetId)
    .single();
  if (!asset) return fail("Aset tidak ditemukan.");
  if (asset.processing_status !== "ready")
    return fail("Aset belum siap dilampirkan (status: " + asset.processing_status + ").");
  // R-2 R-3: isi sort_order = max+1; kunci unik (content_item_id,
  // sort_order) mencegah dua lampiran bersamaan mendapat urutan sama.
  // Tabrakan urutan diulang (maks. 5x); tabrakan pasangan (item, aset)
  // tetap berarti sudah dilampirkan.
  let attachError: { code?: string; message: string } | null = null;
  for (let attempt = 0; attempt < 5; attempt += 1) {
    const { data: maxRow } = await supabase
      .from("content_assets")
      .select("sort_order")
      .eq("content_item_id", parsed.data.contentItemId)
      .order("sort_order", { ascending: false })
      .limit(1)
      .single();
    const { error: insertedError } = await supabase.from("content_assets").insert({
      content_item_id: parsed.data.contentItemId,
      asset_id: parsed.data.assetId,
      usage_role: parsed.data.usageRole,
      sort_order: (maxRow?.sort_order ?? -1) + 1,
    });
    attachError = insertedError;
    if (!attachError) break;
    if (attachError.code !== "23505") break;
    if (!attachError.message.includes("content_assets_item_sort_unique")) break;
  }
  if (attachError) {
    if (attachError.code === "23505") return fail("Aset ini sudah dilampirkan ke konten ini.");
    return fail(
      dbErrorMessage(attachError, "Gagal melampirkan aset", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  }
  revalidateProduction();
  return ok("Aset dilampirkan ke konten.", { assetId: parsed.data.assetId });
}

export async function detachAssetAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = assetDetachSchema.safeParse({
    contentAssetId: formData.get("contentAssetId"),
    workspaceId: formData.get("workspaceId"),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !can(role, "create_edit_content"))
    return fail("Peran Anda tidak boleh melepas lampiran aset.");
  // Melepas lampiran TIDAK menghapus file aset (ADR-0009 §4).
  const { error } = await supabase
    .from("content_assets")
    .delete()
    .eq("id", parsed.data.contentAssetId);
  if (error)
    return fail(dbErrorMessage(error, "Gagal melepas lampiran", PLANNING_TABLES_UNAVAILABLE_ID));
  revalidateProduction();
  return ok("Lampiran dilepas (file aset tetap tersimpan di pustaka).");
}

export async function deleteAssetAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = assetDeleteSchema.safeParse({
    assetId: formData.get("assetId"),
    workspaceId: formData.get("workspaceId"),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !canDeleteProduction(role))
    return fail("Hanya owner/admin/manager yang boleh menghapus aset.");
  const { data: links, error: linkError } = await supabase
    .from("content_assets")
    .select("id")
    .eq("asset_id", parsed.data.assetId)
    .limit(1);
  if (linkError)
    return fail(
      dbErrorMessage(linkError, "Gagal memeriksa lampiran aset", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  if ((links ?? []).length > 0) {
    return fail("Aset masih dilampirkan ke konten — lepas dulu lampirannya sebelum menghapus.");
  }
  // R-2 R-1: aset yang dipakai sebagai logo brand tidak boleh dihapus —
  // FK brands.logo_asset_id ON DELETE SET NULL akan mengosongkan logo diam-diam.
  const logoUse = await supabase
    .from("brands")
    .select("id, name")
    .eq("workspace_id", parsed.data.workspaceId)
    .eq("logo_asset_id", parsed.data.assetId)
    .limit(1)
    .maybeSingle();
  if (logoUse.error)
    return fail(
      dbErrorMessage(
        logoUse.error,
        "Gagal memeriksa pemakaian logo",
        PLANNING_TABLES_UNAVAILABLE_ID,
      ),
    );
  if (logoUse.data) {
    return fail(logoInUseMessage(logoUse.data.name));
  }
  const { data: asset } = await supabase
    .from("assets")
    .select("object_key")
    .eq("id", parsed.data.assetId)
    .single();
  // Perbaikan (c) T-2: hapus objek Storage DULU dan periksa hasilnya. Bila
  // gagal, baris DB TIDAK dihapus supaya tidak lahir file yatim yang tak
  // terlacak. Objek yang memang sudah tidak ada dianggap sudah bersih.
  if (asset?.object_key) {
    const { error: removeError } = await supabase.storage
      .from(ASSET_BUCKET)
      .remove([asset.object_key as string]);
    if (removeError && !/not found/i.test(removeError.message)) {
      return fail(
        `Gagal menghapus file aset dari penyimpanan: ${removeError.message}. Aset belum dihapus; coba lagi.`,
      );
    }
  }
  const { error } = await supabase.from("assets").delete().eq("id", parsed.data.assetId);
  if (error)
    return fail(dbErrorMessage(error, "Gagal menghapus aset", PLANNING_TABLES_UNAVAILABLE_ID));
  revalidateProduction();
  return ok("Aset dihapus.");
}

// ============================================================================
// P3-09 — Comments + mentions
// ============================================================================

export async function createCommentAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const mentionedRaw = formData.getAll("mentionedUserIds");
  const parsed = commentSchema.safeParse({
    workspaceId: formData.get("workspaceId"),
    targetType: formData.get("targetType"),
    targetId: formData.get("targetId"),
    parentCommentId: formData.get("parentCommentId") ?? "",
    body: formData.get("body"),
    mentionedUserIds: mentionedRaw.map(String).filter(Boolean),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role) return fail("Anda bukan anggota workspace ini.");
  // viewer_client TIDAK dicek di sini — gerbang ganda (share + setting)
  // ditegakkan RPC 0010 (ADR-0009 §5). Peran lain wajib punya capability comment.
  if (role !== "viewer_client" && !can(role, "comment")) {
    return fail("Peran Anda tidak boleh berkomentar.");
  }
  // R-2 R-10: batasi kedalaman balasan (maks. 3 level) — samakan dengan
  // batas tampilan di CommentThread.
  if (parsed.data.parentCommentId) {
    let ancestorId: string | null = parsed.data.parentCommentId;
    let ancestors = 0;
    for (let hop = 0; hop < 3 && ancestorId; hop += 1) {
      const { data: parentRow }: { data: { parent_comment_id: string | null } | null } =
        await supabase
          .from("comments")
          .select("parent_comment_id")
          .eq("id", ancestorId)
          .maybeSingle();
      if (!parentRow?.parent_comment_id) break;
      ancestors += 1;
      ancestorId = parentRow.parent_comment_id;
    }
    if (ancestors >= 3) return fail("Kedalaman balasan maksimal 3 level.");
  }
  const { data, error } = await supabase.rpc("create_comment_with_mentions", {
    p_workspace_id: parsed.data.workspaceId,
    p_target_type: parsed.data.targetType,
    p_target_id: parsed.data.targetId,
    p_parent_comment_id: parsed.data.parentCommentId,
    p_body: parsed.data.body,
    p_mentioned_user_ids: parsed.data.mentionedUserIds,
  });
  if (error)
    return fail(dbErrorMessage(error, "Gagal mengirim komentar", PLANNING_TABLES_UNAVAILABLE_ID));
  const result = data as { ok: boolean; message?: string; comment_id?: string } | null;
  if (!result?.ok) return fail(result?.message ?? "Gagal mengirim komentar.");
  revalidateProduction();
  return ok("Komentar dikirim.", { commentId: result.comment_id });
}

export async function updateCommentAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = commentEditSchema.safeParse({
    commentId: formData.get("commentId"),
    workspaceId: formData.get("workspaceId"),
    body: formData.get("body"),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role) return fail("Anda bukan anggota workspace ini.");
  // R-2 R-6: samakan gerbang dengan create — hanya penulis yang boleh
  // mengubah, dan hanya bila perannya punya capability comment (atau,
  // untuk viewer_client, bila target dibagikan dan setting klien mengizinkan).
  const { data: existing, error: loadError } = await supabase
    .from("comments")
    .select("id, author_user_id, target_type, target_id, deleted_at")
    .eq("id", parsed.data.commentId)
    .eq("workspace_id", parsed.data.workspaceId)
    .maybeSingle();
  if (loadError)
    return fail(
      dbErrorMessage(loadError, "Gagal memeriksa komentar", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  if (!existing || existing.deleted_at) return fail("Komentar tidak ditemukan.");
  if (existing.author_user_id !== user.id) {
    return fail("Hanya penulis yang boleh mengubah komentar ini.");
  }
  const gateError = await assertCanModifyComment(supabase, role, {
    workspace_id: parsed.data.workspaceId,
    target_type: existing.target_type,
    target_id: existing.target_id,
  });
  if (gateError) return fail(gateError);
  const { data, error } = await supabase
    .from("comments")
    .update({
      body: parsed.data.body,
      edited_at: new Date().toISOString(),
      updated_at: new Date().toISOString(),
    })
    .eq("id", parsed.data.commentId)
    .eq("workspace_id", parsed.data.workspaceId)
    .select("id");
  if (error)
    return fail(dbErrorMessage(error, "Gagal mengubah komentar", PLANNING_TABLES_UNAVAILABLE_ID));
  if (!data || data.length === 0)
    return fail("Tidak ada perubahan — Anda tidak berhak atau item tidak ditemukan.");
  revalidateProduction();
  return ok("Komentar diubah.", { commentId: parsed.data.commentId });
}

export async function deleteCommentAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = commentDeleteSchema.safeParse({
    commentId: formData.get("commentId"),
    workspaceId: formData.get("workspaceId"),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role) return fail("Anda bukan anggota workspace ini.");
  // R-2 R-6: samakan gerbang dengan create — hanya penulis yang boleh
  // menghapus, dan hanya bila perannya punya capability comment (atau,
  // untuk viewer_client, bila target dibagikan dan setting klien mengizinkan).
  const { data: existing, error: loadError } = await supabase
    .from("comments")
    .select("id, author_user_id, target_type, target_id, deleted_at")
    .eq("id", parsed.data.commentId)
    .eq("workspace_id", parsed.data.workspaceId)
    .maybeSingle();
  if (loadError)
    return fail(
      dbErrorMessage(loadError, "Gagal memeriksa komentar", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  if (!existing || existing.deleted_at) return fail("Komentar tidak ditemukan.");
  if (existing.author_user_id !== user.id) {
    return fail("Hanya penulis yang boleh menghapus komentar ini.");
  }
  const gateError = await assertCanModifyComment(supabase, role, {
    workspace_id: parsed.data.workspaceId,
    target_type: existing.target_type,
    target_id: existing.target_id,
  });
  if (gateError) return fail(gateError);
  // Soft-delete (ADR-0009 §5): isi tampil sebagai "Komentar ini dihapus".
  const { data, error } = await supabase
    .from("comments")
    .update({
      deleted_at: new Date().toISOString(),
      deleted_by: user.id,
      updated_at: new Date().toISOString(),
    })
    .eq("id", parsed.data.commentId)
    .eq("workspace_id", parsed.data.workspaceId)
    .select("id");
  if (error)
    return fail(dbErrorMessage(error, "Gagal menghapus komentar", PLANNING_TABLES_UNAVAILABLE_ID));
  if (!data || data.length === 0)
    return fail("Tidak ada perubahan — Anda tidak berhak atau item tidak ditemukan.");
  revalidateProduction();
  return ok("Komentar dihapus.", { commentId: parsed.data.commentId });
}

// ============================================================================
// P3-10 — Restore versi
// ============================================================================

export async function restoreVersionAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = restoreVersionSchema.safeParse({
    contentItemId: formData.get("contentItemId"),
    workspaceId: formData.get("workspaceId"),
    versionNumber: formData.get("versionNumber"),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  const { data: item } = await supabase
    .from("content_items")
    .select("owner_user_id")
    .eq("id", parsed.data.contentItemId)
    .single();
  if (!item) return fail("Content item tidak ditemukan.");
  if (!role || !canEditSpecificContent(role, item.owner_user_id === user.id))
    return fail("Peran Anda tidak boleh memulihkan versi konten ini.");
  const { data, error } = await supabase.rpc("restore_content_version", {
    p_content_item_id: parsed.data.contentItemId,
    p_version_number: parsed.data.versionNumber,
  });
  if (error)
    return fail(dbErrorMessage(error, "Gagal memulihkan versi", PLANNING_TABLES_UNAVAILABLE_ID));
  const result = data as {
    ok: boolean;
    message?: string;
    version_number?: number;
    restored_from_version?: number;
  } | null;
  if (!result?.ok) return fail(result?.message ?? "Gagal memulihkan versi.");
  revalidateProduction();
  return ok(
    `Versi v${result.restored_from_version} dipulihkan sebagai versi v${result.version_number}.`,
    { versionNumber: result.version_number, contentItemId: parsed.data.contentItemId },
  );
}

// ============================================================================
// P3-09 — Setting komentar klien + notifikasi
// ============================================================================

/** Toggle approval.client_can_comment (P3-09, disatukan F-13/0050): hanya owner/admin (cermin RLS 0003). */
export async function toggleClientCommentsAction(
  _prev: ProductionActionResult,
  formData: FormData,
): Promise<ProductionActionResult> {
  const parsed = clientCommentsSettingSchema.safeParse({
    workspaceId: formData.get("workspaceId"),
    allowed: formData.get("allowed"),
  });
  if (!parsed.success) return fail(parsed.error.issues[0]?.message ?? "Data tidak valid.");
  const { supabase, user } = await requireUser();
  if (!supabase || !user)
    return fail(supabase ? "Anda harus masuk dulu." : SUPABASE_NOT_CONFIGURED_ID);
  const role = await requireRole(parsed.data.workspaceId, user.id);
  if (!role || !["owner", "admin"].includes(role))
    return fail("Hanya owner/admin yang boleh mengatur komentar klien.");
  const allowed = parsed.data.allowed === "true";
  const { error } = await supabase.from("workspace_settings").upsert(
    {
      workspace_id: parsed.data.workspaceId,
      key: "approval.client_can_comment",
      value_json: { allowed },
      updated_at: new Date().toISOString(),
    },
    { onConflict: "workspace_id,key" },
  );
  if (error)
    return fail(
      dbErrorMessage(error, "Gagal menyimpan pengaturan", PLANNING_TABLES_UNAVAILABLE_ID),
    );
  revalidateProduction();
  return ok(
    allowed
      ? "Komentar klien diizinkan (portal persetujuan dan konten yang dibagikan eksplisit)."
      : "Komentar klien dimatikan.",
  );
}

/** Tandai satu notifikasi sudah dibaca (form biasa — tanpa pesan hasil). */
export async function markNotificationReadAction(formData: FormData): Promise<void> {
  const parsed = markNotificationReadSchema.safeParse({
    notificationId: formData.get("notificationId"),
  });
  if (!parsed.success) return;
  const { supabase, user } = await requireUser();
  if (!supabase || !user) return;
  await supabase
    .from("notifications")
    .update({ read_at: new Date().toISOString(), updated_at: new Date().toISOString() })
    .eq("id", parsed.data.notificationId)
    .eq("recipient_user_id", user.id);
  revalidateProduction();
}
