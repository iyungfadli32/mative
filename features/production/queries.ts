/**
 * Query baca Production Operations — features/production/queries.ts (Phase 3)
 * Semua query lewat Supabase client sesi (RLS menegakkan tenant + role).
 * Bila tabel belum ada (0009 belum diterapkan), kembalikan
 * { unavailable: true } — halaman menampilkan pesan jujur, BUKAN crash.
 * TIDAK ADA query yang menulis; TIDAK ADA service-role di sini.
 * Signed URL aset dibuat di sini (server-side, 1 jam) — TIDAK ADA URL
 * publik untuk aset (bucket privat).
 */
import type { SupabaseClient } from "@supabase/supabase-js";
import type { QueryResult } from "@/features/planning/types";
import { listWorkspaceMembers } from "@/features/planning/queries";
import { ASSET_BUCKET, ASSET_SIGNED_URL_SECONDS } from "./constants";
import type {
  AppNotification,
  Asset,
  AssetVersion,
  BriefTemplate,
  Comment,
  ContentAsset,
  Task,
  TaskChecklistItem,
  TaskStatus,
  TaskWithRelations,
} from "./types";

/**
 * Daftar kolom eksplisit per tabel (S-11/S-3) — mengikuti pola JOB_COLUMNS
 * di features/publishing/queries.ts. Lihat catatan di
 * features/planning/queries.ts untuk aturan pemilihannya.
 */
const TASK_COLUMNS =
  "id, workspace_id, parent_type, parent_id, title, description, assignee_user_id, created_by, due_at, priority, status, estimate_minutes, created_at, updated_at";
const TASK_CHECKLIST_ITEM_COLUMNS =
  "id, task_id, title, sort_order, is_done, completed_by, completed_at, created_at, updated_at";
const BRIEF_TEMPLATE_COLUMNS =
  "id, workspace_id, name, schema_json, is_default, created_at, updated_at";
const ASSET_COLUMNS =
  "id, workspace_id, storage_bucket, object_key, original_filename, mime_type, byte_size, width, height, duration_ms, checksum, rights_notes, license_expiry_at, uploaded_by, processing_status, created_at, updated_at";
const COMMENT_COLUMNS =
  "id, workspace_id, target_type, target_id, parent_comment_id, body, author_user_id, edited_at, deleted_at, deleted_by, created_at, updated_at";
const NOTIFICATION_COLUMNS =
  "id, workspace_id, recipient_user_id, type, title, body, target_type, target_id, read_at, created_at, updated_at";

function isMissingTable(error: { code?: string; message?: string } | null): boolean {
  if (!error) return false;
  return (
    error.code === "42P01" ||
    error.code === "PGRST205" ||
    /Could not find the table|does not exist|relation .* does not exist/i.test(error.message ?? "")
  );
}

async function runQuery<T>(
  query: PromiseLike<{ data: T | null; error: { code?: string; message?: string } | null }>,
  empty: T,
): Promise<QueryResult<T>> {
  try {
    const { data, error } = await query;
    if (error) {
      return {
        data: empty,
        error: "Query gagal.",
        unavailable: isMissingTable(error),
      };
    }
    return { data: data ?? empty, error: null, unavailable: false };
  } catch (e) {
    const message = e instanceof Error ? e.message : "Query gagal.";
    return {
      data: empty,
      error: message,
      unavailable: /does not exist|Could not find/i.test(message),
    };
  }
}

/** Nama tampilan anggota workspace (untuk assignee/penulis/uploader). */
export async function memberNames(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<Map<string, string>> {
  const members = await listWorkspaceMembers(supabase, workspaceId);
  return new Map(members.map((m) => [m.userId, m.displayName]));
}

// ============================================================================
// Tasks (P3-06)
// ============================================================================

export async function listTasks(
  supabase: SupabaseClient,
  workspaceId: string,
  opts?: {
    limit?: number;
    offset?: number;
    status?: TaskStatus;
    search?: string;
    assigneeUserId?: string;
  },
): Promise<QueryResult<TaskWithRelations[]>> {
  // Batch S-4 (S-5): daftar task bisa dipaginasi + difilter status/pencarian;
  // batas kaku 200 diganti limit/offset (default tetap 200 supaya pemanggil
  // lama tidak berubah perilakunya).
  const limit = opts?.limit ?? 200;
  const offset = opts?.offset ?? 0;
  const search = opts?.search?.trim() ? opts.search.trim() : undefined;
  let total = 0;
  try {
    let countQuery = supabase
      .from("tasks")
      .select("id", { count: "exact", head: true })
      .eq("workspace_id", workspaceId);
    if (opts?.status) countQuery = countQuery.eq("status", opts.status);
    if (opts?.assigneeUserId) countQuery = countQuery.eq("assignee_user_id", opts.assigneeUserId);
    if (search) countQuery = countQuery.ilike("title", `%${search}%`);
    const { count } = await countQuery;
    total = count ?? 0;
  } catch {
    total = 0;
  }
  let taskQuery = supabase.from("tasks").select(TASK_COLUMNS).eq("workspace_id", workspaceId);
  if (opts?.status) taskQuery = taskQuery.eq("status", opts.status);
  if (opts?.assigneeUserId) taskQuery = taskQuery.eq("assignee_user_id", opts.assigneeUserId);
  if (search) taskQuery = taskQuery.ilike("title", `%${search}%`);
  const result = await runQuery<Task[]>(
    taskQuery
      .order("due_at", { ascending: true, nullsFirst: false })
      .order("created_at", { ascending: false })
      .range(offset, offset + limit - 1),
    [],
  );
  const names = await memberNames(supabase, workspaceId);
  const [checklists, parents] = await Promise.all([
    runQuery<TaskChecklistItem[]>(
      supabase
        .from("task_checklist_items")
        .select(TASK_CHECKLIST_ITEM_COLUMNS)
        .in(
          "task_id",
          result.data.map((t) => t.id),
        )
        .order("sort_order", { ascending: true }),
      [],
    ),
    Promise.all([
      runQuery<Array<{ id: string; title: string }>>(
        supabase
          .from("content_items")
          .select("id, title")
          .in(
            "id",
            result.data.filter((t) => t.parent_type === "content_item").map((t) => t.parent_id),
          ),
        [],
      ),
      runQuery<Array<{ id: string; name: string }>>(
        supabase
          .from("campaigns")
          .select("id, name")
          .in(
            "id",
            result.data.filter((t) => t.parent_type === "campaign").map((t) => t.parent_id),
          ),
        [],
      ),
    ]),
  ]);
  const byTask = new Map<string, TaskChecklistItem[]>();
  for (const c of checklists.data) {
    const list = byTask.get(c.task_id) ?? [];
    list.push(c);
    byTask.set(c.task_id, list);
  }
  const parentTitles = new Map<string, string>();
  for (const row of parents[0].data) parentTitles.set(row.id, row.title);
  for (const row of parents[1].data) parentTitles.set(row.id, row.name);
  return {
    data: result.data.map((t) => ({
      ...t,
      checklist: byTask.get(t.id) ?? [],
      parentTitle: parentTitles.get(t.parent_id) ?? null,
      assigneeName: t.assignee_user_id ? (names.get(t.assignee_user_id) ?? null) : null,
      creatorName: t.created_by ? (names.get(t.created_by) ?? null) : null,
    })),
    error: null,
    unavailable: false,
    total,
    truncated: offset + result.data.length < total,
  };
}

/** Task milik saya (assignee = pemanggil) — tab "Tugas Saya". */
// Batch S-4 (S-5): pembungkus tipis atas listTasks — filter penanggung jawab
// diterapkan di server (bukan di klien) agar paginasi tab "my" konsisten
// dengan tab "team" dan total/truncated ikut diteruskan.
export async function listMyTasks(
  supabase: SupabaseClient,
  workspaceId: string,
  userId: string,
  opts?: {
    limit?: number;
    offset?: number;
    status?: TaskStatus;
    search?: string;
  },
): Promise<QueryResult<TaskWithRelations[]>> {
  return listTasks(supabase, workspaceId, { ...opts, assigneeUserId: userId });
}

export async function getTaskDetail(
  supabase: SupabaseClient,
  taskId: string,
): Promise<QueryResult<TaskWithRelations | null>> {
  const result = await runQuery<Task | null>(
    supabase.from("tasks").select(TASK_COLUMNS).eq("id", taskId).single(),
    null,
  );
  if (result.error || !result.data) return result;
  const [checklist, names] = await Promise.all([
    runQuery<TaskChecklistItem[]>(
      supabase
        .from("task_checklist_items")
        .select(TASK_CHECKLIST_ITEM_COLUMNS)
        .eq("task_id", taskId)
        .order("sort_order", { ascending: true }),
      [],
    ),
    memberNames(supabase, result.data.workspace_id),
  ]);
  const t = result.data;
  return {
    data: {
      ...t,
      checklist: checklist.data,
      assigneeName: t.assignee_user_id ? (names.get(t.assignee_user_id) ?? null) : null,
      creatorName: t.created_by ? (names.get(t.created_by) ?? null) : null,
    },
    error: null,
    unavailable: false,
  };
}

// ============================================================================
// Brief templates (P3-05)
// ============================================================================

export async function listBriefTemplates(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<QueryResult<BriefTemplate[]>> {
  return runQuery<BriefTemplate[]>(
    supabase
      .from("brief_templates")
      .select(BRIEF_TEMPLATE_COLUMNS)
      .eq("workspace_id", workspaceId)
      .order("is_default", { ascending: false })
      .order("name", { ascending: true }),
    [],
  );
}

/** Template default workspace; dibuat malas (lazy) oleh server action bila belum ada. */
export async function getDefaultBriefTemplate(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<QueryResult<BriefTemplate | null>> {
  return runQuery<BriefTemplate | null>(
    supabase
      .from("brief_templates")
      .select(BRIEF_TEMPLATE_COLUMNS)
      .eq("workspace_id", workspaceId)
      .eq("is_default", true)
      .single(),
    null,
  );
}

// ============================================================================
// Assets (P3-07, P3-08)
// ============================================================================

/** Urutan aset Pustaka (R-1 b R-3): whitelist — nilai mentah URL tidak pernah masuk .order(). */
export const ASSET_SORTS = ["terbaru", "terlama", "nama-az", "nama-za"] as const;
export type AssetSort = (typeof ASSET_SORTS)[number];

const ASSET_SORT_ORDERS: Record<AssetSort, { column: string; ascending: boolean }> = {
  terbaru: { column: "created_at", ascending: false },
  terlama: { column: "created_at", ascending: true },
  "nama-az": { column: "original_filename", ascending: true },
  "nama-za": { column: "original_filename", ascending: false },
};

/** Normalisasi param urut Pustaka — nilai tak dikenal jatuh ke "terbaru". */
export function parseAssetSort(value: unknown): AssetSort {
  return typeof value === "string" && (ASSET_SORTS as readonly string[]).includes(value)
    ? (value as AssetSort)
    : "terbaru";
}

export async function listAssets(
  supabase: SupabaseClient,
  workspaceId: string,
  opts?: {
    limit?: number;
    offset?: number;
    search?: string;
    kind?: string;
    sort?: AssetSort;
    status?: string;
  },
): Promise<QueryResult<Asset[]>> {
  // Batch 4 (T-5): hitung total agar halaman bisa memperingatkan bila
  // pengambilan 200 aset terpotong.
  // Batch S-4 (S-5): aset bisa dipaginasi + difilter pencarian/jenis/status;
  // batas kaku 200 diganti limit/offset (default tetap 200 supaya pemanggil
  // lama tidak berubah perilakunya). Tabel assets tidak punya kolom `kind`
  // maupun `name`: jenis dipetakan dari `mime_type` (image/% / video/% /
  // application/pdf) dan pencarian memakai `original_filename`.
  const limit = opts?.limit ?? 200;
  const offset = opts?.offset ?? 0;
  const search = opts?.search?.trim() ? opts.search.trim() : undefined;
  // Urutan (R-1 b R-3): whitelist — nilai mentah URL tidak pernah masuk .order().
  const sortOrder = ASSET_SORT_ORDERS[opts?.sort ?? "terbaru"] ?? ASSET_SORT_ORDERS.terbaru;
  // Jenis aset ("image" | "video" | "pdf") dipetakan ke pola mime_type.
  const kindMimePattern =
    opts?.kind === "image"
      ? "image/%"
      : opts?.kind === "video"
        ? "video/%"
        : opts?.kind === "pdf"
          ? "application/pdf"
          : undefined;
  let total = 0;
  try {
    let countQuery = supabase
      .from("assets")
      .select("id", { count: "exact", head: true })
      .eq("workspace_id", workspaceId);
    if (kindMimePattern) countQuery = countQuery.ilike("mime_type", kindMimePattern);
    if (opts?.status) countQuery = countQuery.eq("processing_status", opts.status);
    if (search) countQuery = countQuery.ilike("original_filename", `%${search}%`);
    const { count } = await countQuery;
    total = count ?? 0;
  } catch {
    total = 0;
  }
  let assetQuery = supabase.from("assets").select(ASSET_COLUMNS).eq("workspace_id", workspaceId);
  if (kindMimePattern) assetQuery = assetQuery.ilike("mime_type", kindMimePattern);
  if (opts?.status) assetQuery = assetQuery.eq("processing_status", opts.status);
  if (search) assetQuery = assetQuery.ilike("original_filename", `%${search}%`);
  const result = await runQuery<Asset[]>(
    assetQuery
      .order(sortOrder.column, { ascending: sortOrder.ascending })
      .range(offset, offset + limit - 1),
    [],
  );
  return { ...result, total, truncated: offset + result.data.length < total };
}

export async function listContentAssets(
  supabase: SupabaseClient,
  contentItemId: string,
): Promise<QueryResult<ContentAsset[]>> {
  const result = await runQuery<ContentAsset[]>(
    supabase
      .from("content_assets")
      .select(`*, asset:assets(${ASSET_COLUMNS})`)
      .eq("content_item_id", contentItemId)
      .order("sort_order", { ascending: true }),
    [],
  );
  return result;
}

/** Signed URL 1 jam untuk satu aset (bucket privat — TIDAK ADA URL publik). */
export async function getAssetSignedUrl(
  supabase: SupabaseClient,
  objectKey: string,
): Promise<string | null> {
  try {
    const { data, error } = await supabase.storage
      .from(ASSET_BUCKET)
      .createSignedUrl(objectKey, ASSET_SIGNED_URL_SECONDS);
    if (error || !data?.signedUrl) return null;
    return data.signedUrl;
  } catch {
    return null;
  }
}

// ============================================================================
// Comments + mentions (P3-09)
// ============================================================================

export async function listComments(
  supabase: SupabaseClient,
  targetType: string,
  targetId: string,
  opts?: { limit?: number; offset?: number },
): Promise<QueryResult<Comment[]>> {
  // Batch S-4 (S-5): komentar bisa dipaginasi -- batas kaku 200 diganti
  // limit/offset (default tetap 200 supaya pemanggil lama tidak berubah).
  const limit = opts?.limit ?? 200;
  const offset = opts?.offset ?? 0;
  let total = 0;
  try {
    const { count } = await supabase
      .from("comments")
      .select("id", { count: "exact", head: true })
      .eq("target_type", targetType)
      .eq("target_id", targetId);
    total = count ?? 0;
  } catch {
    total = 0;
  }
  const result = await runQuery<Comment[]>(
    supabase
      .from("comments")
      .select(COMMENT_COLUMNS)
      .eq("target_type", targetType)
      .eq("target_id", targetId)
      .order("created_at", { ascending: true })
      .range(offset, offset + limit - 1),
    [],
  );
  const truncated = offset + result.data.length < total;
  if (result.error || result.data.length === 0) return { ...result, total, truncated };
  const workspaceId = result.data[0]?.workspace_id;
  if (!workspaceId) return { ...result, total, truncated };
  const names = await memberNames(supabase, workspaceId);
  const mentions = await runQuery<
    Array<{ id: string; comment_id: string; mentioned_user_id: string }>
  >(
    supabase
      .from("mentions")
      .select("id, comment_id, mentioned_user_id")
      .in(
        "comment_id",
        result.data.map((c) => c.id),
      ),
    [],
  );
  const byComment = new Map<string, Comment["mentions"]>();
  for (const m of mentions.data) {
    const list = byComment.get(m.comment_id) ?? [];
    list.push({
      id: m.id,
      mentioned_user_id: m.mentioned_user_id,
      mentionedName: names.get(m.mentioned_user_id) ?? null,
    });
    byComment.set(m.comment_id, list);
  }
  return {
    data: result.data.map((c) => ({
      ...c,
      authorName: c.author_user_id ? (names.get(c.author_user_id) ?? null) : null,
      mentions: byComment.get(c.id) ?? [],
    })),
    error: null,
    unavailable: false,
    total,
    truncated,
  };
}

// ============================================================================
// Notifications (P3-A6) + setting komentar klien (P3-09)
// ============================================================================

export async function listMyNotifications(
  supabase: SupabaseClient,
  userId: string,
  opts?: { limit?: number; offset?: number },
): Promise<QueryResult<AppNotification[]>> {
  // Perbaikan (c) T-4: daftar notifikasi bisa dipaginasi -- batas kaku 50
  // diganti limit/offset (default tetap 50 dari awal supaya pemanggil lama
  // tidak berubah perilakunya).
  // Batch S-4 (S-5): kembalikan total agar halaman bisa memaginasi.
  const limit = opts?.limit ?? 50;
  const offset = opts?.offset ?? 0;
  let total = 0;
  try {
    const { count } = await supabase
      .from("notifications")
      .select("id", { count: "exact", head: true })
      .eq("recipient_user_id", userId);
    total = count ?? 0;
  } catch {
    total = 0;
  }
  const result = await runQuery<AppNotification[]>(
    supabase
      .from("notifications")
      .select(NOTIFICATION_COLUMNS)
      .eq("recipient_user_id", userId)
      .order("created_at", { ascending: false })
      .range(offset, offset + limit - 1),
    [],
  );
  return {
    ...result,
    total,
    truncated: offset + result.data.length < total,
  };
}

export async function countUnreadNotifications(
  supabase: SupabaseClient,
  userId: string,
): Promise<number> {
  // Lonceng Topbar: gagal menghitung tidak boleh merusak halaman.
  const { count, error } = await supabase
    .from("notifications")
    .select("id", { count: "exact", head: true })
    .eq("recipient_user_id", userId)
    .is("read_at", null);
  if (error) return 0;
  return count ?? 0;
}

// Perbaikan (c) T-3: riwayat versi aset (terbaru dulu).
export async function listAssetVersions(
  supabase: SupabaseClient,
  assetId: string,
): Promise<QueryResult<AssetVersion[]>> {
  return runQuery<AssetVersion[]>(
    supabase
      .from("asset_versions")
      .select(
        "id, asset_id, version_number, storage_object_key, mime_type, byte_size, uploaded_by, created_at",
      )
      .eq("asset_id", assetId)
      .order("version_number", { ascending: false }),
    [],
  );
}

export async function listAssetVersionsByAssetIds(
  supabase: SupabaseClient,
  assetIds: string[],
): Promise<Map<string, AssetVersion[]>> {
  const versionsByAsset = new Map<string, AssetVersion[]>();
  if (assetIds.length === 0) return versionsByAsset;
  const result = await runQuery<AssetVersion[]>(
    supabase
      .from("asset_versions")
      .select(
        "id, asset_id, version_number, storage_object_key, mime_type, byte_size, uploaded_by, created_at",
      )
      .in("asset_id", assetIds)
      .order("version_number", { ascending: false }),
    [],
  );
  for (const version of result.data) {
    const list = versionsByAsset.get(version.asset_id) ?? [];
    list.push(version);
    versionsByAsset.set(version.asset_id, list);
  }
  return versionsByAsset;
}

/** Apakah workspace mengizinkan klien berkomentar (default: tidak). Kunci disatukan (F-13, 0050): approval.client_can_comment {"allowed": bool}.*/
export async function getClientCommentsAllowed(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<boolean> {
  try {
    const { data, error } = await supabase
      .from("workspace_settings")
      .select("value_json")
      .eq("workspace_id", workspaceId)
      .eq("key", "approval.client_can_comment")
      .single();
    if (error || !data) return false;
    return (data as { value_json?: { allowed?: unknown } }).value_json?.allowed === true;
  } catch {
    return false;
  }
}
