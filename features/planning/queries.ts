/**
 * Query baca Planning Core — features/planning/queries.ts
 * Semua query lewat Supabase client sesi (RLS menegakkan tenant + role).
 * Bila tabel belum ada (0007 belum diterapkan), kembalikan
 * { unavailable: true } — halaman menampilkan pesan jujur, BUKAN crash.
 * TIDAK ADA query yang menulis; TIDAK ADA service-role di sini.
 */
import { cache } from "react";
import type { SupabaseClient } from "@supabase/supabase-js";
import { isMissingTable } from "@/lib/db-errors"; // (i) R-1: klasifikasi galat terpusat
import type { PlanningFilters } from "./search";
import { applyContentFilters, matchesContentSearch } from "./search";
import type {
  Audience,
  Brand,
  Campaign,
  ContentItemWithRelations,
  ContentStatusEvent,
  ContentVersion,
  Idea,
  ContentPillar,
  QueryResult,
  SocialChannel,
  Tag,
} from "./types";
import { buildKpis } from "@/features/dashboard/kpis";
import type { DashboardKpis } from "@/features/dashboard/kpis";

/**
 * Daftar kolom eksplisit per tabel (S-11/S-3) — mengikuti pola JOB_COLUMNS
 * di features/publishing/queries.ts. Mengganti select bintang agar PostgREST
 * tidak mengirim kolom yang tidak dibaca (mis. capability_checked_at di
 * social_channels, ai_assisted/ai_content_hash di content_versions).
 * Daftar ini = kolom tipe TS yang ada di DB; kolom yang hanya ada di tipe
 * (mis. placement_id di ContentStatusEvent, authorName/mentions di
 * Comment) TIDAK dipilih karena bukan kolom DB — nilainya tetap seperti
 * sebelum (undefined / diisi kode setelah query).
 */
const BRAND_COLUMNS =
  "id, workspace_id, name, slug, description, logo_asset_id, status, brand_settings, created_at, updated_at";
const SOCIAL_CHANNEL_COLUMNS =
  "id, brand_id, platform, account_name, handle, provider_account_id, connection_status, capability_snapshot, timezone, created_at, updated_at";
const CONTENT_PILLAR_COLUMNS =
  "id, workspace_id, brand_id, name, description, color_token, active, created_at, updated_at";
const AUDIENCE_COLUMNS = "id, workspace_id, name, description, attributes, created_at, updated_at";
const CAMPAIGN_COLUMNS =
  "id, workspace_id, name, objective, audience_id, start_at, end_at, status, owner_user_id, target_metrics, created_at, updated_at";
const IDEA_COLUMNS =
  "id, workspace_id, brand_id, title, source_type, notes, tags, status, owner_user_id, converted_content_item_id, created_at, updated_at";
const CONTENT_VERSION_COLUMNS =
  "id, content_item_id, version_number, brief_snapshot, script, caption, cta, creative_notes, change_summary, created_by, created_at";
const CONTENT_STATUS_EVENT_COLUMNS =
  "id, content_item_id, from_status, to_status, kind, actor_user_id, reason, occurred_at, created_at";
const TAG_COLUMNS = "id, workspace_id, name, slug, color_token, created_at, updated_at";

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
      // (i) R-1: klasifikasi terpusat — kolom hilang bukan tabel hilang.
      unavailable: isMissingTable(e),
    };
  }
}

export async function listBrands(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<QueryResult<Brand[]>> {
  return runQuery<Brand[]>(
    supabase
      .from("brands")
      .select(BRAND_COLUMNS)
      .eq("workspace_id", workspaceId)
      .order("name", { ascending: true }),
    [],
  );
}

export async function listChannels(
  supabase: SupabaseClient,
  brandIds: string[],
): Promise<QueryResult<SocialChannel[]>> {
  if (brandIds.length === 0) return { data: [], error: null, unavailable: false };
  return runQuery<SocialChannel[]>(
    supabase
      .from("social_channels")
      .select(SOCIAL_CHANNEL_COLUMNS)
      .in("brand_id", brandIds)
      .order("platform", { ascending: true }),
    [],
  );
}

export async function listPillars(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<QueryResult<ContentPillar[]>> {
  return runQuery<ContentPillar[]>(
    supabase
      .from("content_pillars")
      .select(CONTENT_PILLAR_COLUMNS)
      .eq("workspace_id", workspaceId)
      .order("name", { ascending: true }),
    [],
  );
}

export async function listAudiences(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<QueryResult<Audience[]>> {
  return runQuery<Audience[]>(
    supabase
      .from("audiences")
      .select(AUDIENCE_COLUMNS)
      .eq("workspace_id", workspaceId)
      .order("name", { ascending: true }),
    [],
  );
}

export async function listCampaigns(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<QueryResult<Campaign[]>> {
  return runQuery<Campaign[]>(
    supabase
      .from("campaigns")
      .select(CAMPAIGN_COLUMNS)
      .eq("workspace_id", workspaceId)
      .order("created_at", { ascending: false }),
    [],
  );
}

export async function listCampaignBrands(
  supabase: SupabaseClient,
  campaignId: string,
): Promise<QueryResult<Array<{ campaign_id: string; brand_id: string }>>> {
  return runQuery(
    supabase.from("campaign_brands").select("campaign_id, brand_id").eq("campaign_id", campaignId),
    [],
  );
}

export async function listIdeas(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<QueryResult<Idea[]>> {
  return runQuery<Idea[]>(
    supabase
      .from("ideas")
      .select(IDEA_COLUMNS)
      .eq("workspace_id", workspaceId)
      .order("created_at", { ascending: false }),
    [],
  );
}

const CONTENT_SELECT =
  "*, brand:brands(id, name), campaign:campaigns(id, name), pillar:content_pillars(id, name), placements:content_placements(*, channel:social_channels(id, platform, account_name))";

export async function listContentItems(
  supabase: SupabaseClient,
  filters: PlanningFilters,
): Promise<QueryResult<ContentItemWithRelations[]>> {
  // Batch 4 (T-5): total baris workspace (di luar filter memori) agar halaman
  // bisa memperingatkan bila pengambilan 200 baris terpotong; (T-6) abaikan
  // konten yang sudah di-soft-delete.
  let total = 0;
  try {
    // Batch S-3 (S-8): arsip disembunyikan secara default; total ikut
    // menyaring arsip agar peringatan terpotong tidak salah hitung.
    let countQuery = supabase
      .from("content_items")
      .select("id", { count: "exact", head: true })
      .eq("workspace_id", filters.workspaceId)
      .is("deleted_at", null)
      .is("deleted_at", null);
    if (!filters.includeArchived) countQuery = countQuery.is("archived_at", null);
    const { count } = await countQuery;
    total = count ?? 0;
  } catch {
    total = 0;
  }
  // Batch S-3 (S-8): arsip disembunyikan secara default (lihat
  // includeArchived di PlanningFilters); kalender/board memakai query ini.
  let itemsQuery = supabase
    .from("content_items")
    .select(CONTENT_SELECT)
    .eq("workspace_id", filters.workspaceId);
  if (!filters.includeArchived) itemsQuery = itemsQuery.is("archived_at", null);
  const result = await runQuery<ContentItemWithRelations[]>(
    itemsQuery.order("created_at", { ascending: false }).limit(200),
    [],
  );
  const truncated = result.data.length >= 200 && total > result.data.length;
  if (result.error || result.data.length === 0) return { ...result, total, truncated: false };
  const channelPlatforms: Record<string, string> = {};
  for (const item of result.data) {
    for (const p of item.placements ?? []) {
      if (p.channel) channelPlatforms[p.social_channel_id] = p.channel.platform;
    }
  }
  const filtered = applyContentFilters(
    result.data.map((item) => ({
      ...item,
      placements: (item.placements ?? []).map((p) => ({
        social_channel_id: p.social_channel_id,
        platform_format: p.platform_format,
        distribution_status: p.distribution_status,
      })),
      channelPlatforms,
    })),
    filters,
  ).map((item) => result.data.find((r) => r.id === item.id) as ContentItemWithRelations);
  const searched = filters.q
    ? filtered.filter((item) =>
        matchesContentSearch(
          {
            ...item,
            brandName: item.brand?.name ?? null,
            campaignName: item.campaign?.name ?? null,
          },
          filters.q,
        ),
      )
    : filtered;
  return { data: searched, error: null, unavailable: false, total, truncated };
}

export async function getContentItemDetail(
  supabase: SupabaseClient,
  contentItemId: string,
): Promise<{
  item: QueryResult<ContentItemWithRelations | null>;
  versions: QueryResult<ContentVersion[]>;
  events: QueryResult<ContentStatusEvent[]>;
  tags: QueryResult<Tag[]>;
}> {
  // P1-12: maybeSingle, bukan single — single mengembalikan PGRST116
  // ("0 rows") sebagai galat sehingga konten yang memang tidak ada tampil
  // sebagai "Gagal memuat konten: Query gagal." (BT-6c), bukan 404.
  // maybeSingle mengembalikan data null tanpa galat; halaman memetakan
  // null → notFound() (404 kontekstual).
  const item = await runQuery<ContentItemWithRelations | null>(
    supabase
      .from("content_items")
      .select(CONTENT_SELECT)
      .eq("id", contentItemId)
      .is("deleted_at", null)
      .maybeSingle(),
    null,
  );
  const versions = await runQuery<ContentVersion[]>(
    supabase
      .from("content_versions")
      .select(CONTENT_VERSION_COLUMNS)
      .eq("content_item_id", contentItemId)
      .order("version_number", { ascending: false }),
    [],
  );
  const events = await runQuery<ContentStatusEvent[]>(
    supabase
      .from("content_status_events")
      .select(CONTENT_STATUS_EVENT_COLUMNS)
      .eq("content_item_id", contentItemId)
      .order("occurred_at", { ascending: false })
      .limit(100),
    [],
  );
  const tags = await runQuery<Tag[]>(
    supabase
      .from("content_tags")
      .select(`tag:tags(${TAG_COLUMNS})`)
      .eq("content_item_id", contentItemId)
      .then((res) => ({
        data: ((res.data ?? []) as unknown as Array<{ tag: Tag }>)
          .map((row) => row.tag)
          .filter(Boolean),
        error: res.error,
      })),
    [],
  );
  return { item, versions, events, tags };
}

export type SearchHit = {
  kind: "content" | "campaign" | "idea" | "brand";
  id: string;
  title: string;
  detail: string;
  href: string;
};

/** Pencarian global ter-scope tenant (P2-13): 4 sumber, semua dibatasi workspace. */
export async function searchPlanning(
  supabase: SupabaseClient,
  workspaceId: string,
  query: string,
): Promise<QueryResult<SearchHit[]>> {
  const q = query.trim();
  if (!q) return { data: [], error: null, unavailable: false };
  const pattern = `%${q.replace(/[%_]/g, "")}%`;
  const hits: SearchHit[] = [];
  const [contents, campaigns, ideas, brands] = await Promise.all([
    runQuery<Array<{ id: string; title: string; production_status: string }>>(
      supabase
        .from("content_items")
        .select("id, title, production_status")
        .eq("workspace_id", workspaceId)
        .is("deleted_at", null)
        .ilike("title", pattern)
        .limit(10),
      [],
    ),
    runQuery<Array<{ id: string; name: string; status: string }>>(
      supabase
        .from("campaigns")
        .select("id, name, status")
        .eq("workspace_id", workspaceId)
        .ilike("name", pattern)
        .limit(10),
      [],
    ),
    runQuery<Array<{ id: string; title: string; status: string | null }>>(
      supabase
        .from("ideas")
        .select("id, title, status")
        .eq("workspace_id", workspaceId)
        .ilike("title", pattern)
        .limit(10),
      [],
    ),
    runQuery<Array<{ id: string; name: string; status: string }>>(
      supabase
        .from("brands")
        .select("id, name, status")
        .eq("workspace_id", workspaceId)
        .ilike("name", pattern)
        .limit(10),
      [],
    ),
  ]);
  if (contents.unavailable || campaigns.unavailable || ideas.unavailable || brands.unavailable) {
    return { data: [], error: null, unavailable: true };
  }
  for (const c of contents.data)
    hits.push({
      kind: "content",
      id: c.id,
      title: c.title,
      detail: `Konten · ${c.production_status}`,
      href: `/konten/${c.id}?workspace=${workspaceId}`,
    });
  // Batch S-3 (S-9): konten yang cocok lewat naskah/caption/tag/nama
  // brand/nama campaign tidak muncul di query judul di atas -- cari
  // juga di content_versions, content_tags, brands, dan campaigns,
  // lalu gabungkan (tanpa duplikat) ke hits konten.
  const seenContentIds = new Set(hits.map((h) => h.id));
  const extraContentIds = new Set<string>();
  const versionMatches = await runQuery<{ content_item_id: string }[]>(
    supabase
      .from("content_versions")
      .select("content_item_id")
      .or("script.ilike." + pattern + ",caption.ilike." + pattern)
      .limit(40),
    [],
  );
  for (const v of versionMatches.data) {
    if (v.content_item_id) extraContentIds.add(v.content_item_id);
  }
  const tagMatches = await runQuery<{ id: string }[]>(
    supabase
      .from("tags")
      .select("id")
      .eq("workspace_id", workspaceId)
      .ilike("name", pattern)
      .limit(10),
    [],
  );
  const tagIds = tagMatches.data.map((t) => t.id);
  if (tagIds.length > 0) {
    const tagLinks = await runQuery<{ content_item_id: string }[]>(
      supabase.from("content_tags").select("content_item_id").in("tag_id", tagIds).limit(40),
      [],
    );
    for (const l of tagLinks.data) {
      if (l.content_item_id) extraContentIds.add(l.content_item_id);
    }
  }
  if (brands.data.length > 0) {
    const brandContent = await runQuery<{ id: string }[]>(
      supabase
        .from("content_items")
        .select("id")
        .eq("workspace_id", workspaceId)
        .in(
          "brand_id",
          brands.data.map((b) => b.id),
        )
        .limit(20),
      [],
    );
    for (const bc of brandContent.data) extraContentIds.add(bc.id);
  }
  if (campaigns.data.length > 0) {
    const campaignContent = await runQuery<{ id: string }[]>(
      supabase
        .from("content_items")
        .select("id")
        .eq("workspace_id", workspaceId)
        .in(
          "campaign_id",
          campaigns.data.map((c) => c.id),
        )
        .limit(20),
      [],
    );
    for (const cc of campaignContent.data) extraContentIds.add(cc.id);
  }
  const extraIds = [...extraContentIds].filter((id) => !seenContentIds.has(id));
  if (extraIds.length > 0) {
    const extraContents = await runQuery<
      {
        id: string;
        title: string;
        production_status: string;
      }[]
    >(
      supabase
        .from("content_items")
        .select("id, title, production_status")
        .eq("workspace_id", workspaceId)
        .is("deleted_at", null)
        .in("id", extraIds)
        .limit(10),
      [],
    );
    for (const c of extraContents.data) {
      hits.push({
        kind: "content",
        id: c.id,
        title: c.title,
        detail: "Konten · " + c.production_status,
        href: "/konten/" + c.id + "?workspace=" + workspaceId,
      });
    }
  }

  for (const c of campaigns.data)
    hits.push({
      kind: "campaign",
      id: c.id,
      title: c.name,
      detail: `Campaign · ${c.status}`,
      href: "/kampanye/" + c.id + "?workspace=" + workspaceId,
    });
  for (const i of ideas.data)
    hits.push({
      kind: "idea",
      id: i.id,
      title: i.title,
      detail: `Ide · ${i.status ?? "-"}`,
      href: "/ide?workspace=" + workspaceId + "&idea=" + i.id,
    });
  for (const b of brands.data)
    hits.push({
      kind: "brand",
      id: b.id,
      title: b.name,
      detail: `Brand · ${b.status}`,
      href: "/merek?workspace=" + workspaceId + "#merek-" + b.id,
    });
  return { data: hits, error: null, unavailable: false };
}

/** Anggota workspace + nama tampilan (untuk filter owner/assignee). */
async function fetchWorkspaceMembers(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<Array<{ userId: string; role: string; displayName: string }>> {
  try {
    const { data, error } = await supabase
      .from("workspace_members")
      .select("user_id, workspace_role")
      .eq("workspace_id", workspaceId)
      .eq("membership_status", "active");
    if (error || !data) return [];
    const ids = (data as Array<{ user_id: string }>).map((r) => r.user_id);
    const { data: profiles } = await supabase
      .from("profiles")
      .select("id, display_name")
      .in("id", ids);
    // Nama tampilan: pakai display_name bila ada; bila profil tidak ada atau
    // namanya kosong, pakai "Pengguna <8 karakter pertama id>" agar opsi
    // filter (mis. filter Aktor di log AI, filter Pemilik di /ide) tetap bisa
    // dibedakan — "—" untuk semua anggota membuat filter aktor tidak berguna
    // (follow-up R-5: akun uji A/B tanpa profil tampil "—" semua).
    const names = new Map(
      ((profiles ?? []) as Array<{ id: string; display_name: string | null }>).map((p) => [
        p.id,
        p.display_name != null && p.display_name.trim() !== ""
          ? p.display_name
          : `Pengguna ${p.id.slice(0, 8)}`,
      ]),
    );
    return (data as Array<{ user_id: string; workspace_role: string }>).map((r) => ({
      userId: r.user_id,
      role: r.workspace_role,
      displayName: names.get(r.user_id) ?? `Pengguna ${r.user_id.slice(0, 8)}`,
    }));
  } catch {
    return [];
  }
}

/**
 * Memoisasi per request (S-11/S-2): halaman detail konten memanggil
 * listWorkspaceMembers() dari beberapa tab server component; cache()
 * membuat query keanggotaan yang identik hanya berjalan sekali per
 * request. Kunci memo adalah (klien, workspaceId); klien adalah
 * singleton per request berkat getSupabaseServerClient() yang ter-cache.
 */
export const listWorkspaceMembers = cache(fetchWorkspaceMembers);

/** KPI dashboard dari record nyata (Phase 2: content + placement nyata). */
export async function getDashboardKpis(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<DashboardKpis> {
  try {
    const [items, placements] = await Promise.all([
      supabase.from("content_items").select("production_status").eq("workspace_id", workspaceId),
      supabase
        .from("content_placements")
        .select("distribution_status, content_items!inner(workspace_id)")
        .eq("content_items.workspace_id", workspaceId),
    ]);
    if (items.error || placements.error) return buildKpis({});
    const rows = (items.data ?? []) as Array<{ production_status: string }>;
    const prows = (placements.data ?? []) as Array<{ distribution_status: string }>;
    return buildKpis({
      planned: rows.filter((r) => ["idea", "brief", "scripting"].includes(r.production_status))
        .length,
      inProduction: rows.filter((r) =>
        ["ready_for_production", "in_production", "editing", "internal_review"].includes(
          r.production_status,
        ),
      ).length,
      awaitingApproval: rows.filter((r) => r.production_status === "internal_review").length,
      scheduled: prows.filter((r) => r.distribution_status === "scheduled_locally").length,
      published: prows.filter((r) => r.distribution_status === "published").length,
    });
  } catch {
    return buildKpis({});
  }
}
