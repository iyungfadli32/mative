/**
 * Tipe domain Analytics Foundation — features/analytics/types.ts (P7-03).
 * Kolom mengikuti migrasi 0021 (ADR-0013).
 */
import type { AnalyticsDataStatus, AnalyticsReportId, MetricKey } from "./constants";

export type { AnalyticsDataStatus, AnalyticsReportId, MetricKey };

export type MetricDefinition = {
  id: string;
  workspace_id: string | null;
  source_platform: string;
  metric_key: string;
  label: string;
  unit: string;
  formula: string | null;
  notes: string | null;
  compatibility_group: string | null;
  is_derived: boolean;
  created_at: string;
};

export type AnalyticsSnapshot = {
  id: string;
  workspace_id: string;
  brand_id: string | null;
  source: string;
  period_start: string;
  period_end: string;
  retrieved_at: string;
  raw_payload_reference: string | null;
  created_by: string | null;
  created_at: string;
};

export type ContentMetric = {
  id: string;
  snapshot_id: string;
  workspace_id: string;
  brand_id: string;
  subject_type: "placement" | "content_item" | "published_post";
  subject_id: string;
  metric_key: string;
  value: number;
  unit: string;
  period_start: string;
  period_end: string;
  source_notes: string | null;
  created_at: string;
};

export type CampaignMetric = {
  id: string;
  workspace_id: string;
  campaign_id: string;
  brand_id: string | null;
  metric_key: string;
  value: number;
  unit: string;
  aggregation_rule: string;
  period_start: string;
  period_end: string;
  snapshot_id: string | null;
  created_at: string;
};

export type IntegrationEvent = {
  id: string;
  workspace_id: string;
  event_type: string;
  actor_user_id: string | null;
  detail: Record<string, unknown> | null;
  created_at: string;
};

export type ChannelCapability = {
  id: string;
  brand_id: string;
  brand_name: string | null;
  platform: string;
  account_name: string | null;
  connection_status: "not_connected" | "manual" | "disabled";
  capability_snapshot: Record<string, unknown> | null;
  capability_checked_at: string | null;
};

/** Satu baris metrik sesudah agregasi latest-wins (untuk dashboard/laporan). */
export type AggregatedMetricRow = {
  metric_key: string;
  unit: string;
  value: number;
  /** Jumlah baris sumber yang dijumlahkan (0 = turunan yang dihitung). */
  sources: number;
};

/** Ringkasan dashboard /analitik. */
export type DashboardSummary = {
  status: AnalyticsDataStatus;
  periodStart: string;
  periodEnd: string;
  snapshotCount: number;
  lastRetrievedAt: string | null;
  lastSourceReference: string | null;
  totals: AggregatedMetricRow[];
  engagementRate: number | null;
  publishingAdherence: {
    publishedOnSchedule: number;
    plannedEligible: number;
    rate: number | null;
  };
  byBrand: Array<{
    brandId: string;
    brandName: string;
    reach: number;
    engagements: number;
    engagementRate: number | null;
    /** F-17 (Batch R-4): referensi snapshot mentah penyumbang metrik brand ini. */
    sources: string[];
  }>;
  /** Jumlah subject (konten/placement/post) di workspace vs yang punya metrik di periode ini (F-16, Batch R-4). */
  subjectCoverage: { withMetrics: number; total: number };
  /** Jumlah baris metrik (latest-wins) yang periodenya hanya sebagian masuk rentang sehingga TIDAK dihitung di KPI (F-1, Batch 6). */
  partialPeriodRows: number;
  /** Sumber per metrik (F-10): referensi snapshot mentah penyumbang total tiap metric_key. */
  sourcesByMetricKey: Record<string, string[]>;
  /** Engagement rate per sumber (F-11): rate dihitung per sumber, bukan dicampur lintas sumber. */
  engagementRateBySource: Array<{
    source: string;
    reach: number;
    engagements: number;
    rate: number | null;
  }>;
};

/** Satu baris laporan performa konten. */
export type ContentPerformanceRow = {
  subjectType: "placement" | "content_item" | "published_post";
  subjectId: string;
  subjectLabel: string;
  brandName: string | null;
  channelPlatform: string | null;
  channelAccount: string | null;
  reach: number;
  impressions: number;
  engagements: number;
  engagementRate: number | null;
  sourceReference: string | null;
};

/** Hasil getContentPerformance: 50 konten teratas + jumlah total subject bermetrik (F-7/F-8). */
export type ContentPerformanceResult = {
  rows: ContentPerformanceRow[];
  totalSubjects: number;
};

/** Satu baris agregat per channel dari SEMUA subject bermetrik (F-8). */
export type ChannelAggregateRow = {
  channelPlatform: string | null;
  channelAccount: string | null;
  reach: number;
  engagements: number;
  engagementRate: number | null;
  subjectCount: number;
  /** F-17 (Batch R-4): referensi snapshot mentah penyumbang agregat ini ("; "-joined) atau null. */
  sourceReference: string | null;
};

/** Hasil aksi impor (server action + API). */
export type AnalyticsActionResult = {
  ok: boolean;
  message: string;
  snapshotId?: string;
  inserted?: number;
  campaigns?: number;
  /** Peringatan non-blokir saat impor (F-12), mis. engagements tidak sama dengan jumlah komponennya. */
  warnings?: string[];
  /** Kode RPC 0021 (FORBIDDEN, INVALID_METRIC, …) — dipakai pemetaan status HTTP API. */
  code?: string;
};

/** Hasil RPC import_analytics_snapshot (jsonb). */
export type ImportRpcResult = {
  ok: boolean;
  code: string;
  message: string;
  snapshot_id?: string | null;
  inserted?: number;
  campaigns?: number;
};
