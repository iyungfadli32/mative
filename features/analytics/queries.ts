/**
 * Query Analytics Foundation — features/analytics/queries.ts (P7-03).
 * Pola publishing/queries.ts: `runQuery` membedakan tabel hilang dari galat lain; hanya tabel hilang yang menjadi
 * `unavailable` (Phase 9: tampilkan galat query, bukan daftar kosong).
 * BUKAN `null`. RLS adalah penegak baca (member + brand scope +
 * viewer_client TIDAK melihat) — query di sini tidak pernah mem-bypass
 * RLS (tidak ada service-role client).
 *
 * Agregasi dashboard memakai latest-wins (metrics.ts) — impor ulang
 * slice yang sama menimpa nilai lama; baris snapshot lama tetap
 * tersimpan tapi tidak ikut total.
 */
import type { SupabaseClient } from "@supabase/supabase-js";
import { ANALYTICS_TABLES_UNAVAILABLE_ID } from "./constants";
import {
  aggregateLatestWins,
  analyticsDataStatus,
  computeEngagementRate,
  computePublishingAdherence,
  isPeriodFullyContained,
} from "./metrics";
import type {
  AnalyticsSnapshot,
  CampaignMetric,
  ChannelAggregateRow,
  ContentMetric,
  ContentPerformanceResult,
  ContentPerformanceRow,
  DashboardSummary,
  IntegrationEvent,
  MetricDefinition,
} from "./types";

export { ANALYTICS_TABLES_UNAVAILABLE_ID };

import { wrapQueryOutcome as wrap, type QueryOutcome } from "@/lib/query";
import { DEFAULT_TIMEZONE, localDateRangeToUtc } from "@/lib/time";
/**
 * F-7: halaman ambil data analitik. Dulu tiap daftar memakai `.limit(1000)`
 * (snapshot `.limit(100)`, job `.limit(500)`) sehingga workspace dengan data
 * lebih banyak mendapat KPI yang terpotong DIAM-DIAM. Sekarang daftar diambil
 * lewat paginasi `.range()` sampai habis — tanpa cap diam-diam. Urutan
 * query HARUS stabil (tambahkan `id` sebagai kunci sekunder) agar baris
 * tidak terlewat atau duplikat antar-halaman.
 */
const ANALYTICS_PAGE_SIZE = 1000;

async function fetchAllPages<T>(
  buildPage: (
    from: number,
    to: number,
  ) => Promise<{ data: T[] | null; error: { message: string } | null }>,
): Promise<T[]> {
  const rows: T[] = [];
  let from = 0;
  for (;;) {
    const { data, error } = await buildPage(from, from + ANALYTICS_PAGE_SIZE - 1);
    if (error) throw new Error(error.message);
    const page = data ?? [];
    rows.push(...page);
    if (page.length < ANALYTICS_PAGE_SIZE) return rows;
    from += ANALYTICS_PAGE_SIZE;
  }
}

/**
 * F-7/F-8: ambil baris `.in("id", ids)` dalam potongan 200 agar URL
 * PostgREST tidak melebihi batas saat daftar id berjumlah ribuan.
 */
async function fetchInBatches<T>(
  ids: string[],
  fetchChunk: (chunk: string[]) => Promise<T[]>,
): Promise<T[]> {
  const out: T[] = [];
  for (let i = 0; i < ids.length; i += 200) {
    out.push(...(await fetchChunk(ids.slice(i, i + 200))));
  }
  return out;
}

const SNAPSHOT_COLUMNS =
  // Kolom WAJIB sama dengan migrasi 0021: analytics_snapshots punya
  // `source` (bukan `source_type`) dan TIDAK punya updated_by/updated_at
  // (PostgREST 400 bila salah — e2e Phase 7 Run 1: A7.1/A7.3 gagal).
  "id, workspace_id, brand_id, source, period_start, period_end, retrieved_at, raw_payload_reference, created_by, created_at";

const CONTENT_METRIC_COLUMNS =
  "id, snapshot_id, workspace_id, brand_id, subject_type, subject_id, metric_key, value, unit, period_start, period_end, source_notes, created_at";

const CAMPAIGN_METRIC_COLUMNS =
  // Kolom WAJIB sama dengan migrasi 0021: campaign_metrics punya
  // `snapshot_id` (bukan `source_snapshot_id`) dan TIDAK punya updated_at
  // (PostgREST 400 bila salah — e2e Phase 7 Run 1: A7.3 gagal).
  "id, workspace_id, campaign_id, brand_id, metric_key, value, unit, aggregation_rule, period_start, period_end, snapshot_id, created_at";

const DEFINITION_COLUMNS =
  "id, workspace_id, source_platform, metric_key, label, unit, formula, notes, compatibility_group, is_derived, created_at";

/** Katalog 14 definisi metrik (global, sumber manual) — urutan kunci. */
export async function listMetricDefinitions(
  supabase: SupabaseClient,
): Promise<QueryOutcome<MetricDefinition[]>> {
  return wrap(async () => {
    const { data, error } = await supabase
      .from("metric_definitions")
      .select(DEFINITION_COLUMNS)
      .is("workspace_id", null)
      .order("metric_key", { ascending: true });
    if (error) throw error;
    return (data ?? []) as MetricDefinition[];
  });
}

/** Snapshot workspace yang periodenya bersinggungan dengan [from, to]. */
export async function listSnapshots(
  supabase: SupabaseClient,
  workspaceId: string,
  range: { from: string; to: string; brandId?: string | null },
): Promise<QueryOutcome<AnalyticsSnapshot[]>> {
  return wrap(async () => {
    // F-7: tanpa cap 100 — semua snapshot dalam rentang dipakai.
    return fetchAllPages<AnalyticsSnapshot>(async (from, to) => {
      let q = supabase
        .from("analytics_snapshots")
        .select(SNAPSHOT_COLUMNS)
        .eq("workspace_id", workspaceId)
        .lte("period_start", range.to)
        .gte("period_end", range.from)
        .order("retrieved_at", { ascending: false })
        .order("id", { ascending: false })
        .range(from, to);
      if (range.brandId) q = q.eq("brand_id", range.brandId);
      const { data, error } = await q;
      return {
        data: (data ?? []) as AnalyticsSnapshot[],
        error: error ? { message: error.message } : null,
      };
    });
  });
}

/** Semua snapshot workspace (untuk status "belum terhubung" + terakhir diperbarui). */
export async function listAllSnapshots(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<QueryOutcome<AnalyticsSnapshot[]>> {
  return wrap(async () => {
    // F-7: tanpa cap 100 — jumlah snapshot & "terakhir diperbarui" memakai semua snapshot.
    return fetchAllPages<AnalyticsSnapshot>(async (from, to) => {
      const { data, error } = await supabase
        .from("analytics_snapshots")
        .select(SNAPSHOT_COLUMNS)
        .eq("workspace_id", workspaceId)
        .order("retrieved_at", { ascending: false })
        .order("id", { ascending: false })
        .range(from, to);
      return {
        data: (data ?? []) as AnalyticsSnapshot[],
        error: error ? { message: error.message } : null,
      };
    });
  });
}

/** Metrik konten workspace yang periodenya bersinggungan dengan [from, to]. */
export async function listContentMetrics(
  supabase: SupabaseClient,
  workspaceId: string,
  range: { from: string; to: string; brandId?: string | null },
): Promise<QueryOutcome<ContentMetric[]>> {
  return wrap(async () => {
    // F-7: tanpa cap 1000 — total KPI dihitung dari SEMUA baris metrik.
    return fetchAllPages<ContentMetric>(async (from, to) => {
      let q = supabase
        .from("content_metrics")
        .select(CONTENT_METRIC_COLUMNS)
        .eq("workspace_id", workspaceId)
        .lte("period_start", range.to)
        .gte("period_end", range.from)
        .order("created_at", { ascending: false })
        .order("id", { ascending: false })
        .range(from, to);
      if (range.brandId) q = q.eq("brand_id", range.brandId);
      const { data, error } = await q;
      return {
        data: (data ?? []) as ContentMetric[],
        error: error ? { message: error.message } : null,
      };
    });
  });
}

/** Agregat campaign workspace yang periodenya bersinggungan dengan [from, to]. */
export async function listCampaignMetrics(
  supabase: SupabaseClient,
  workspaceId: string,
  range: { from: string; to: string; brandId?: string | null },
): Promise<QueryOutcome<CampaignMetric[]>> {
  return wrap(async () => {
    // F-7: tanpa cap 1000 — total campaign dihitung dari SEMUA baris metrik.
    return fetchAllPages<CampaignMetric>(async (from, to) => {
      let q = supabase
        .from("campaign_metrics")
        .select(CAMPAIGN_METRIC_COLUMNS)
        .eq("workspace_id", workspaceId)
        .lte("period_start", range.to)
        .gte("period_end", range.from)
        .order("campaign_id", { ascending: true })
        .order("metric_key", { ascending: true })
        .order("period_start", { ascending: true })
        .order("id", { ascending: true })
        .range(from, to);
      if (range.brandId) q = q.eq("brand_id", range.brandId);
      const { data, error } = await q;
      return {
        data: (data ?? []) as CampaignMetric[],
        error: error ? { message: error.message } : null,
      };
    });
  });
}

/** Brand workspace (id + nama) — label laporan. */
export async function listBrandsForWorkspace(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<QueryOutcome<Array<{ id: string; name: string }>>> {
  return wrap(async () => {
    const { data, error } = await supabase
      .from("brands")
      .select("id, name")
      .eq("workspace_id", workspaceId)
      .order("name", { ascending: true });
    if (error) throw error;
    return (data ?? []) as unknown as Array<{ id: string; name: string }>;
  });
}

/** Event integrasi terbaru (jejak audit impor + capability). */
export async function listIntegrationEvents(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<QueryOutcome<IntegrationEvent[]>> {
  return wrap(async () => {
    const { data, error } = await supabase
      .from("integration_events")
      .select("id, workspace_id, event_type, actor_user_id, detail, created_at")
      .eq("workspace_id", workspaceId)
      .order("created_at", { ascending: false })
      .limit(50);
    if (error) throw error;
    return (data ?? []) as IntegrationEvent[];
  });
}

export type ImportSubjectRef = {
  subjectType: "placement" | "content_item" | "published_post";
  subjectId: string;
  label: string;
  brandId: string;
  brandName: string | null;
};

/**
 * Tabel referensi halaman impor: subject yang bisa diimpor + UUID-nya
 * (subject_ref CSV wajib UUID — tanpa tabel ini pengguna harus menebak
 * ID). Dibatasi 100 per jenis; RLS menyaring sesuai scope pemanggil.
 */
export async function listImportSubjects(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<QueryOutcome<ImportSubjectRef[]>> {
  return wrap(async () => {
    const [placementsRes, itemsRes, postsRes, brandsRes] = await Promise.all([
      supabase
        .from("content_placements")
        .select(
          "id, platform_format, content_items!inner(id, workspace_id, brand_id, title, brands(name))",
        )
        .eq("content_items.workspace_id", workspaceId)
        .order("created_at", { ascending: false })
        .limit(100),
      supabase
        .from("content_items")
        .select("id, title, brand_id, brands(name)")
        .eq("workspace_id", workspaceId)
        .order("created_at", { ascending: false })
        .limit(100),
      supabase
        .from("published_posts")
        .select(
          "id, canonical_url, placement_id, content_placements!inner(content_items!inner(workspace_id, brand_id, title, brands(name)))",
        )
        .eq("content_placements.content_items.workspace_id", workspaceId)
        .order("published_at", { ascending: false })
        .limit(100),
      supabase.from("brands").select("id, name").eq("workspace_id", workspaceId),
    ]);
    if (placementsRes.error) throw placementsRes.error;
    if (itemsRes.error) throw itemsRes.error;
    if (postsRes.error) throw postsRes.error;
    if (brandsRes.error) throw brandsRes.error;
    const brandName = new Map<string, string>(
      ((brandsRes.data ?? []) as Array<{ id: string; name: string }>).map((b) => [b.id, b.name]),
    );
    const out: ImportSubjectRef[] = [];
    for (const p of (placementsRes.data ?? []) as unknown as Array<{
      id: string;
      platform_format: string | null;
      content_items: {
        brand_id: string;
        title: string | null;
        brands: { name: string | null } | null;
      };
    }>) {
      out.push({
        subjectType: "placement",
        subjectId: p.id,
        label: `${p.content_items?.title ?? "(tanpa judul)"} — ${p.platform_format ?? "placement"}`,
        brandId: p.content_items.brand_id,
        brandName: brandName.get(p.content_items.brand_id) ?? null,
      });
    }
    for (const it of (itemsRes.data ?? []) as unknown as Array<{
      id: string;
      title: string | null;
      brand_id: string;
    }>) {
      out.push({
        subjectType: "content_item",
        subjectId: it.id,
        label: it.title ?? "(tanpa judul)",
        brandId: it.brand_id,
        brandName: brandName.get(it.brand_id) ?? null,
      });
    }
    for (const pp of (postsRes.data ?? []) as unknown as Array<{
      id: string;
      canonical_url: string;
      content_placements: { content_items: { brand_id: string; title: string | null } };
    }>) {
      out.push({
        subjectType: "published_post",
        subjectId: pp.id,
        label: `${pp.content_placements?.content_items?.title ?? "(tanpa judul)"} — ${pp.canonical_url}`,
        brandId: pp.content_placements.content_items.brand_id,
        brandName: brandName.get(pp.content_placements.content_items.brand_id) ?? null,
      });
    }
    return out;
  });
}

/** Ringkasan dashboard /analitik untuk satu workspace + periode. */
export async function getDashboardSummary(
  supabase: SupabaseClient,
  workspaceId: string,
  range: { from: string; to: string; brandId?: string | null; timezone?: string },
): Promise<QueryOutcome<DashboardSummary>> {
  return wrap(async () => {
    // F-5 (Batch 6): adherence mengikuti filter brand lewat placement brand tersebut.
    const adherencePlacementIds = range.brandId
      ? await listPlacementIdsForBrand(supabase, workspaceId, range.brandId)
      : null;
    // F-14: batas rentang dihitung dalam zona workspace (bukan UTC).
    const timezone = range.timezone ?? DEFAULT_TIMEZONE;
    const { fromUtc, toUtc } = localDateRangeToUtc(range.from, range.to, timezone);
    // F-7: semua job dalam rentang diambil lewat paginasi (dulu .limit(500)
    // tanpa urutan — kepatuhan dihitung dari 500 job pertama yang arbitrer).
    // Filter brand diterapkan di memori agar tidak ada daftar .in() raksasa.
    const jobsPromise: Promise<{
      data: Array<{ id: string; placement_id: string; scheduled_at: string; status: string }>;
      error: { message: string } | null;
    }> = (async () => {
      const rows = await fetchAllPages<{
        id: string;
        placement_id: string;
        scheduled_at: string;
        status: string;
      }>(async (from, to) => {
        const { data, error } = await supabase
          .from("publishing_jobs")
          .select("id, placement_id, scheduled_at, status")
          .eq("workspace_id", workspaceId)
          .gte("scheduled_at", fromUtc)
          .lt("scheduled_at", toUtc)
          .order("scheduled_at", { ascending: true })
          .order("id", { ascending: true })
          .range(from, to);
        return {
          data: (data ?? []) as Array<{
            id: string;
            placement_id: string;
            scheduled_at: string;
            status: string;
          }>,
          error: error ? { message: error.message } : null,
        };
      });
      const filtered =
        adherencePlacementIds !== null && adherencePlacementIds.length > 0
          ? rows.filter((j) => adherencePlacementIds.includes(j.placement_id))
          : rows;
      return { data: filtered, error: null };
    })();
    // F-16 (Batch R-4): penyebut cakupan = SEMUA subject yang bisa diukur
    // (konten + placement + postingan) di workspace; item yang di-soft-delete
    // (beserta placement/postingannya) tidak dihitung; filter brand berlaku
    // untuk penyebut dan pembilang.
    const itemsCountQ = supabase
      .from("content_items")
      .select("id", { count: "exact", head: true })
      .eq("workspace_id", workspaceId)
      .is("deleted_at", null);
    const placementsCountQ = supabase
      .from("content_placements")
      .select("id, content_items!inner(workspace_id, brand_id, deleted_at)", {
        count: "exact",
        head: true,
      })
      .eq("content_items.workspace_id", workspaceId)
      .is("content_items.deleted_at", null);
    const postsCountQ = supabase
      .from("published_posts")
      .select(
        "id, content_placements!inner(content_items!inner(workspace_id, brand_id, deleted_at))",
        { count: "exact", head: true },
      )
      .eq("content_placements.content_items.workspace_id", workspaceId)
      .is("content_placements.content_items.deleted_at", null);
    const itemsCountQuery = range.brandId ? itemsCountQ.eq("brand_id", range.brandId) : itemsCountQ;
    const placementsCountQuery = range.brandId
      ? placementsCountQ.eq("content_items.brand_id", range.brandId)
      : placementsCountQ;
    const postsCountQuery = range.brandId
      ? postsCountQ.eq("content_placements.content_items.brand_id", range.brandId)
      : postsCountQ;
    const [
      allSnapshotsRes,
      metricsRes,
      brandsRes,
      itemsCountRes,
      placementsCountRes,
      postsCountRes,
      jobsRes,
    ] = await Promise.all([
      listAllSnapshots(supabase, workspaceId),
      listContentMetrics(supabase, workspaceId, range),
      listBrandsForWorkspace(supabase, workspaceId),
      itemsCountQuery,
      placementsCountQuery,
      postsCountQuery,
      jobsPromise,
    ]);
    if (!allSnapshotsRes.ok) throw new Error("snapshots unavailable");
    if (!metricsRes.ok) throw new Error("metrics unavailable");
    if (!brandsRes.ok) throw new Error("brands unavailable");
    if (itemsCountRes.error) throw itemsCountRes.error;
    if (placementsCountRes.error) throw placementsCountRes.error;
    if (postsCountRes.error) throw postsCountRes.error;
    if (jobsRes.error) throw jobsRes.error;

    const allSnapshots = allSnapshotsRes.data;
    const metrics = metricsRes.data;
    // F-1 (Batch 6): KPI hanya menjumlah periode impor yang sepenuhnya berada
    // dalam rentang yang dipilih. Baris latest-wins yang periodenya hanya
    // sebagian masuk rentang tidak dihitung (jumlahnya di partialPeriodRows).
    // retrieved_at tidak ada di content_metrics - latest-wins memakai
    // created_at baris (satu snapshot = satu waktu impor; urutan antar
    // snapshot dipertahankan karena created_at naik seiring impor).
    const latestBySubjectKey = new Map<string, ContentMetric>();
    for (const m of metrics) {
      const k = `${m.subject_type}|${m.subject_id}|${m.metric_key}|${m.period_start}|${m.period_end}`;
      const prev = latestBySubjectKey.get(k);
      if (!prev || m.created_at >= prev.created_at) latestBySubjectKey.set(k, m);
    }
    const latestRows = [...latestBySubjectKey.values()];
    const containedRows = latestRows.filter((m) =>
      isPeriodFullyContained(m.period_start, m.period_end, range.from, range.to),
    );
    const partialPeriodRows = latestRows.length - containedRows.length;
    // F-10: sumber per metrik — referensi snapshot mentah penyumbang total tiap metric_key.
    const snapshotRefs = new Map(
      allSnapshots.map((snap) => [snap.id, snap.raw_payload_reference ?? ""]),
    );
    const sourcesByMetricKey: Record<string, string[]> = {};
    for (const m of containedRows) {
      const ref = snapshotRefs.get(m.snapshot_id) ?? "";
      if (!ref) continue;
      const list = sourcesByMetricKey[m.metric_key] ?? [];
      if (!list.includes(ref)) list.push(ref);
      sourcesByMetricKey[m.metric_key] = list;
    }
    for (const list of Object.values(sourcesByMetricKey)) list.sort();
    // F-11: engagement rate per sumber — rate TIDAK dicampur lintas sumber.
    const bySource = new Map<string, { reach: number; engagements: number }>();
    for (const m of containedRows) {
      const key = snapshotRefs.get(m.snapshot_id) || "(tanpa sumber)";
      const cur = bySource.get(key) ?? { reach: 0, engagements: 0 };
      if (m.metric_key === "reach") cur.reach += Number(m.value);
      if (m.metric_key === "engagements") cur.engagements += Number(m.value);
      bySource.set(key, cur);
    }
    const engagementRateBySource = [...bySource.entries()]
      .map(([source, v]) => ({
        source,
        reach: v.reach,
        engagements: v.engagements,
        rate: computeEngagementRate(v.engagements, v.reach),
      }))
      .sort((a, b) => b.reach - a.reach);
    const totals = aggregateLatestWins(
      containedRows.map((m) => ({
        subject_type: m.subject_type,
        subject_id: m.subject_id,
        metric_key: m.metric_key,
        value: Number(m.value),
        period_start: m.period_start,
        period_end: m.period_end,
        retrieved_at: m.created_at,
      })),
    );
    const reach = totals.find((t) => t.metric_key === "reach")?.value ?? null;
    const engagements = totals.find((t) => t.metric_key === "engagements")?.value ?? null;
    const engagementRate =
      reach != null && engagements != null ? computeEngagementRate(engagements, reach) : null;

    const brandName = new Map<string, string>(brandsRes.data.map((b) => [b.id, b.name]));
    const byBrandMap = new Map<string, { reach: number; engagements: number; sources: string[] }>();
    for (const m of containedRows) {
      const cur = byBrandMap.get(m.brand_id) ?? { reach: 0, engagements: 0, sources: [] };
      if (m.metric_key === "reach") cur.reach += Number(m.value);
      if (m.metric_key === "engagements") cur.engagements += Number(m.value);
      // F-17 (Batch R-4): sumber per brand — referensi snapshot penyumbang metrik brand ini.
      const ref = snapshotRefs.get(m.snapshot_id) ?? "";
      if (ref && !cur.sources.includes(ref)) cur.sources.push(ref);
      byBrandMap.set(m.brand_id, cur);
    }
    const byBrand = [...byBrandMap.entries()]
      .map(([brandId, v]) => ({
        brandId,
        brandName: brandName.get(brandId) ?? "(brand tidak dikenal)",
        reach: v.reach,
        engagements: v.engagements,
        engagementRate: computeEngagementRate(v.engagements, v.reach),
        sources: [...v.sources].sort(),
      }))
      .sort((a, b) => b.reach - a.reach);

    const jobs =
      adherencePlacementIds !== null && adherencePlacementIds.length === 0
        ? []
        : ((jobsRes.data ?? []) as Array<{
            placement_id: string;
            scheduled_at: string | null;
            status: string;
          }>);
    let posts: Array<{ placement_id: string; published_at: string }> = [];
    const placementIds = [...new Set(jobs.map((j) => j.placement_id))];
    if (placementIds.length > 0) {
      posts = await fetchInBatches<{ placement_id: string; published_at: string }>(
        placementIds,
        async (chunk) => {
          const postsRes = await supabase
            .from("published_posts")
            .select("placement_id, published_at")
            .in("placement_id", chunk);
          if (postsRes.error) throw postsRes.error;
          return (postsRes.data ?? []) as Array<{ placement_id: string; published_at: string }>;
        },
      );
    }
    const publishingAdherence = computePublishingAdherence(jobs, posts);

    // F-16 (Batch R-4): cakupan dari SEMUA jenis subject dalam periode ini,
    // bukan placement saja.
    const subjectsWithMetrics = new Set(
      containedRows.map((m) => `${m.subject_type}|${m.subject_id}`),
    ).size;
    const totalSubjects =
      (itemsCountRes.count ?? 0) + (placementsCountRes.count ?? 0) + (postsCountRes.count ?? 0);
    const lastSnapshot = allSnapshots[0] ?? null;

    return {
      status: analyticsDataStatus(allSnapshots.length, subjectsWithMetrics, totalSubjects),
      periodStart: range.from,
      periodEnd: range.to,
      snapshotCount: allSnapshots.length,
      lastRetrievedAt: lastSnapshot?.retrieved_at ?? null,
      lastSourceReference: lastSnapshot?.raw_payload_reference ?? null,
      sourcesByMetricKey,
      engagementRateBySource,
      totals,
      engagementRate,
      publishingAdherence,
      byBrand,
      subjectCoverage: { withMetrics: subjectsWithMetrics, total: totalSubjects },
      partialPeriodRows,
    };
  });
}

/** Nama campaign workspace (id + nama) — label laporan campaign. */
export async function listCampaignNames(
  supabase: SupabaseClient,
  workspaceId: string,
): Promise<QueryOutcome<Array<{ id: string; name: string }>>> {
  return wrap(async () => {
    const { data, error } = await supabase
      .from("campaigns")
      .select("id, name")
      .eq("workspace_id", workspaceId)
      .order("name", { ascending: true });
    if (error) throw error;
    return (data ?? []) as unknown as Array<{ id: string; name: string }>;
  });
}

/** Volume publishing: jumlah job per status dalam periode (laporan 5). */
/**
 * Placement milik sebuah brand (placement -> content_item -> brand).
 * Dipakai filter brand untuk volume publishing dan adherence (F-5, Batch 6):
 * publishing_jobs hanya menyimpan placement_id.
 */
async function listPlacementIdsForBrand(
  supabase: SupabaseClient,
  workspaceId: string,
  brandId: string,
): Promise<string[]> {
  // F-7: tanpa cap 1000 — semua item brand dipakai.
  const itemIds = await fetchAllPages<string>(async (from, to) => {
    const { data, error } = await supabase
      .from("content_items")
      .select("id")
      .eq("workspace_id", workspaceId)
      .eq("brand_id", brandId)
      .order("id", { ascending: true })
      .range(from, to);
    return {
      data: (data ?? []).map((row) => row.id),
      error: error ? { message: error.message } : null,
    };
  });
  if (itemIds.length === 0) return [];
  // content_placements tidak punya workspace_id; lingkup workspace sudah
  // dijamin lewat itemIds (content_items difilter workspace_id + brand_id).
  // F-7: daftar .in() dipotong per 200 agar URL PostgREST tidak melebihi batas.
  return fetchInBatches<string>(itemIds, async (chunk) => {
    const { data, error } = await supabase
      .from("content_placements")
      .select("id")
      .in("content_item_id", chunk);
    if (error) throw new Error(error.message);
    return (data ?? []).map((row) => row.id);
  });
}

export async function getPublishingVolume(
  supabase: SupabaseClient,
  workspaceId: string,
  range: { from: string; to: string; brandId?: string | null; timezone?: string },
): Promise<QueryOutcome<{ total: number; byStatus: Record<string, number> }>> {
  return wrap(async () => {
    // F-5 (Batch 6): volume mengikuti filter brand lewat placement brand tersebut.
    const placementIds = range.brandId
      ? await listPlacementIdsForBrand(supabase, workspaceId, range.brandId)
      : null;
    if (placementIds !== null && placementIds.length === 0) {
      return { total: 0, byStatus: {} };
    }
    // F-14: batas rentang dihitung dalam zona workspace (bukan UTC).
    // F-7: semua job dalam rentang diambil lewat paginasi (dulu .limit(1000)).
    // Filter brand diterapkan di memori agar tidak ada daftar .in() raksasa.
    const timezone = range.timezone ?? DEFAULT_TIMEZONE;
    const { fromUtc, toUtc } = localDateRangeToUtc(range.from, range.to, timezone);
    const allJobs = await fetchAllPages<{ placement_id: string; status: string }>(
      async (from, to) => {
        const { data, error } = await supabase
          .from("publishing_jobs")
          .select("placement_id, status")
          .eq("workspace_id", workspaceId)
          .gte("scheduled_at", fromUtc)
          .lt("scheduled_at", toUtc)
          .order("scheduled_at", { ascending: true })
          .order("id", { ascending: true })
          .range(from, to);
        return {
          data: (data ?? []) as Array<{ placement_id: string; status: string }>,
          error: error ? { message: error.message } : null,
        };
      },
    );
    const data =
      placementIds !== null
        ? allJobs.filter((j) => placementIds.includes(j.placement_id))
        : allJobs;
    const byStatus: Record<string, number> = {};
    for (const j of (data ?? []) as Array<{ status: string }>) {
      byStatus[j.status] = (byStatus[j.status] ?? 0) + 1;
    }
    return { total: (data ?? []).length, byStatus };
  });
}

type SubjectSummary = {
  subjectType: ContentPerformanceRow["subjectType"];
  subjectId: string;
  brandId: string;
  reach: number;
  impressions: number;
  engagements: number;
  sourceReference: string | null;
};

/**
 * Latest-wins per (subject, metric, periode) lalu akumulasi per subject,
 * urutan reach tertinggi. Dipakai getContentPerformance & getChannelAggregates.
 * F-17 (Batch R-4): sourceReference diisi dari snapshot tiap metrik
 * (raw_payload_reference, digabung "; " bila dari beberapa snapshot).
 */
export function summarizeMetricsBySubject(
  metrics: ContentMetric[],
  snapshotRefById: Map<string, string> = new Map(),
): SubjectSummary[] {
  const latest = new Map<string, ContentMetric>();
  for (const m of metrics) {
    const k = `${m.subject_type}|${m.subject_id}|${m.metric_key}|${m.period_start}|${m.period_end}`;
    const prev = latest.get(k);
    if (!prev || m.created_at >= prev.created_at) latest.set(k, m);
  }
  const bySubject = new Map<string, SubjectSummary>();
  for (const m of latest.values()) {
    const k = `${m.subject_type}|${m.subject_id}`;
    const cur = bySubject.get(k) ?? {
      subjectType: m.subject_type,
      subjectId: m.subject_id,
      brandId: m.brand_id,
      reach: 0,
      impressions: 0,
      engagements: 0,
      sourceReference: null,
    };
    if (m.metric_key === "reach") cur.reach += Number(m.value);
    if (m.metric_key === "impressions") cur.impressions += Number(m.value);
    if (m.metric_key === "engagements") cur.engagements += Number(m.value);
    const ref = snapshotRefById.get(m.snapshot_id);
    if (ref) {
      const refs = cur.sourceReference ? cur.sourceReference.split("; ") : [];
      if (!refs.includes(ref)) refs.push(ref);
      cur.sourceReference = refs.join("; ");
    }
    bySubject.set(k, cur);
  }
  return [...bySubject.values()].sort((a, b) => b.reach - a.reach);
}

/** Performa konten: per subject (latest-wins), urutan reach tertinggi: 50 teratas + total subject (F-7/F-8). */
export async function getContentPerformance(
  supabase: SupabaseClient,
  workspaceId: string,
  range: { from: string; to: string; brandId?: string | null },
): Promise<QueryOutcome<ContentPerformanceResult>> {
  return wrap(async () => {
    const [metricsRes, brandsRes, snapshotsRes] = await Promise.all([
      listContentMetrics(supabase, workspaceId, range),
      listBrandsForWorkspace(supabase, workspaceId),
      listSnapshots(supabase, workspaceId, range),
    ]);
    if (!metricsRes.ok) throw new Error("metrics unavailable");
    if (!brandsRes.ok) throw new Error("brands unavailable");
    if (!snapshotsRes.ok) throw new Error("snapshots unavailable");
    const metrics = metricsRes.data;
    const brandName = new Map<string, string>(brandsRes.data.map((b) => [b.id, b.name]));
    // F-17 (Batch R-4): peta snapshot_id -> referensi mentah untuk sumber per baris.
    const snapshotRefById = new Map(
      snapshotsRes.data.map((s) => [s.id, s.raw_payload_reference ?? ""]),
    );

    const allSubjects = summarizeMetricsBySubject(metrics, snapshotRefById);
    const subjects = allSubjects.slice(0, 50);
    const placementIds = subjects
      .filter((s) => s.subjectType === "placement")
      .map((s) => s.subjectId);
    const itemIds = subjects
      .filter((s) => s.subjectType === "content_item")
      .map((s) => s.subjectId);
    const postIds = subjects
      .filter((s) => s.subjectType === "published_post")
      .map((s) => s.subjectId);
    const labels = new Map<
      string,
      { label: string; channelPlatform: string | null; channelAccount: string | null }
    >();
    if (placementIds.length > 0) {
      const { data, error } = await supabase
        .from("content_placements")
        .select(
          "id, platform_format, content_items(title), social_channels(platform, account_name)",
        )
        .in("id", placementIds);
      if (error) throw error;
      for (const p of (data ?? []) as unknown as Array<{
        id: string;
        platform_format: string | null;
        content_items: { title: string | null } | null;
        social_channels: { platform: string | null; account_name: string | null } | null;
      }>) {
        labels.set(p.id, {
          label: `${p.content_items?.title ?? "(tanpa judul)"} — ${p.platform_format ?? "placement"}`,
          channelPlatform: p.social_channels?.platform ?? null,
          channelAccount: p.social_channels?.account_name ?? null,
        });
      }
    }
    if (itemIds.length > 0) {
      const { data, error } = await supabase
        .from("content_items")
        .select("id, title")
        .in("id", itemIds);
      if (error) throw error;
      for (const it of (data ?? []) as Array<{ id: string; title: string | null }>) {
        labels.set(it.id, {
          label: it.title ?? "(tanpa judul)",
          channelPlatform: null,
          channelAccount: null,
        });
      }
    }
    if (postIds.length > 0) {
      const { data, error } = await supabase
        .from("published_posts")
        .select(
          "id, canonical_url, content_placements(content_items(title), social_channels(platform, account_name))",
        )
        .in("id", postIds);
      if (error) throw error;
      for (const pp of (data ?? []) as unknown as Array<{
        id: string;
        canonical_url: string;
        content_placements: {
          content_items: { title: string | null } | null;
          social_channels: { platform: string | null; account_name: string | null } | null;
        } | null;
      }>) {
        labels.set(pp.id, {
          label: `${pp.content_placements?.content_items?.title ?? "(tanpa judul)"} — ${pp.canonical_url}`,
          channelPlatform: pp.content_placements?.social_channels?.platform ?? null,
          channelAccount: pp.content_placements?.social_channels?.account_name ?? null,
        });
      }
    }
    return {
      rows: subjects.map((s) => {
        const lab = labels.get(s.subjectId);
        return {
          subjectType: s.subjectType,
          subjectId: s.subjectId,
          subjectLabel: lab?.label ?? s.subjectId,
          brandName: brandName.get(s.brandId) ?? null,
          channelPlatform: lab?.channelPlatform ?? null,
          channelAccount: lab?.channelAccount ?? null,
          reach: s.reach,
          impressions: s.impressions,
          engagements: s.engagements,
          engagementRate: computeEngagementRate(s.engagements, s.reach),
          sourceReference: s.sourceReference,
        };
      }),
      totalSubjects: allSubjects.length,
    };
  });
}

/** Agregat per channel dari SEMUA subject bermetrik (F-8) — bukan top-50. */
export async function getChannelAggregates(
  supabase: SupabaseClient,
  workspaceId: string,
  range: { from: string; to: string; brandId?: string | null },
): Promise<QueryOutcome<ChannelAggregateRow[]>> {
  return wrap(async () => {
    const [metricsRes, snapshotsRes] = await Promise.all([
      listContentMetrics(supabase, workspaceId, range),
      listSnapshots(supabase, workspaceId, range),
    ]);
    if (!metricsRes.ok) throw new Error("metrics unavailable");
    if (!snapshotsRes.ok) throw new Error("snapshots unavailable");
    // F-17 (Batch R-4): peta snapshot_id -> referensi mentah untuk sumber per channel.
    const snapshotRefById = new Map(
      snapshotsRes.data.map((s) => [s.id, s.raw_payload_reference ?? ""]),
    );
    const subjects = summarizeMetricsBySubject(metricsRes.data, snapshotRefById);
    // Channel per subject: placement & published_post lewat content_placements;
    // content_item tidak punya channel.
    const channelBySubject = new Map<string, { platform: string | null; account: string | null }>();
    const placementIds = subjects
      .filter((s) => s.subjectType === "placement")
      .map((s) => s.subjectId);
    const postIds = subjects
      .filter((s) => s.subjectType === "published_post")
      .map((s) => s.subjectId);
    if (placementIds.length > 0) {
      const rows = await fetchInBatches<{
        id: string;
        social_channels: { platform: string | null; account_name: string | null } | null;
      }>(placementIds, async (chunk) => {
        const { data, error } = await supabase
          .from("content_placements")
          .select("id, social_channels(platform, account_name)")
          .in("id", chunk);
        if (error) throw error;
        return (data ?? []) as unknown as Array<{
          id: string;
          social_channels: { platform: string | null; account_name: string | null } | null;
        }>;
      });
      for (const r of rows) {
        channelBySubject.set(r.id, {
          platform: r.social_channels?.platform ?? null,
          account: r.social_channels?.account_name ?? null,
        });
      }
    }
    if (postIds.length > 0) {
      const rows = await fetchInBatches<{
        id: string;
        content_placements: {
          social_channels: { platform: string | null; account_name: string | null } | null;
        } | null;
      }>(postIds, async (chunk) => {
        const { data, error } = await supabase
          .from("published_posts")
          .select("id, content_placements(social_channels(platform, account_name))")
          .in("id", chunk);
        if (error) throw error;
        return (data ?? []) as unknown as Array<{
          id: string;
          content_placements: {
            social_channels: { platform: string | null; account_name: string | null } | null;
          } | null;
        }>;
      });
      for (const pp of rows) {
        channelBySubject.set(pp.id, {
          platform: pp.content_placements?.social_channels?.platform ?? null,
          account: pp.content_placements?.social_channels?.account_name ?? null,
        });
      }
    }
    const byChannel = new Map<string, ChannelAggregateRow>();
    // F-17 (Batch R-4): sumber per channel = gabungan sumber subject-nya.
    const sourcesByChannel = new Map<string, Set<string>>();
    for (const subj of subjects) {
      const ch = channelBySubject.get(subj.subjectId);
      const key = `${ch?.platform ?? "tanpa channel"}|${ch?.account ?? "-"}`;
      const cur = byChannel.get(key) ?? {
        channelPlatform: ch?.platform ?? null,
        channelAccount: ch?.account ?? null,
        reach: 0,
        engagements: 0,
        engagementRate: null,
        subjectCount: 0,
        sourceReference: null,
      };
      cur.reach += subj.reach;
      cur.engagements += subj.engagements;
      cur.subjectCount += 1;
      if (subj.sourceReference) {
        const set = sourcesByChannel.get(key) ?? new Set<string>();
        for (const ref of subj.sourceReference.split("; ")) set.add(ref);
        sourcesByChannel.set(key, set);
      }
      byChannel.set(key, cur);
    }
    return [...byChannel.values()]
      .map((r) => {
        const key = `${r.channelPlatform ?? "tanpa channel"}|${r.channelAccount ?? "-"}`;
        const refs = [...(sourcesByChannel.get(key) ?? [])].sort();
        return {
          ...r,
          engagementRate: computeEngagementRate(r.engagements, r.reach),
          sourceReference: refs.length > 0 ? refs.join("; ") : null,
        };
      })
      .sort((a, b) => b.reach - a.reach);
  });
}
