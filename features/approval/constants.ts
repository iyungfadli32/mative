/**
 * Konstanta approval — features/approval/constants.ts (P4-04).
 * Label + tab Approval Center (M4.1) + default ADR-0010.
 */
import type { ApprovalDecisionKind, ApprovalQueueTab, ApprovalRequestStatus } from "./types";

export const APPROVAL_QUEUE_TABS: readonly ApprovalQueueTab[] = [
  "menunggu_saya",
  "semua_tertunda",
  "disetujui",
  "minta_revisi",
  "ditolak",
  "dibatalkan",
] as const;

export const APPROVAL_QUEUE_TAB_LABELS: Record<ApprovalQueueTab, string> = {
  menunggu_saya: "Menunggu saya",
  semua_tertunda: "Semua tertunda",
  disetujui: "Disetujui",
  minta_revisi: "Minta revisi",
  ditolak: "Ditolak",
  dibatalkan: "Dibatalkan",
};

export const APPROVAL_STATUS_LABELS: Record<ApprovalRequestStatus, string> = {
  submitted: "Diajukan",
  in_review: "Sedang ditinjau",
  approved: "Disetujui",
  changes_requested: "Minta revisi",
  rejected: "Ditolak",
  reapproval_required: "Butuh persetujuan ulang",
  cancelled: "Dibatalkan",
};

export const APPROVAL_DECISION_LABELS: Record<ApprovalDecisionKind, string> = {
  approved: "Setujui",
  changes_requested: "Minta revisi",
  rejected: "Tolak",
};

/** Daftar field kritis default (ASUMSI-4.6, ADR-0010 §3). */
export const DEFAULT_CRITICAL_FIELDS = [
  "script",
  "caption",
  "cta",
  "asset",
  "channel",
  "format",
  "scheduled_time",
] as const;

/** Kuorum default per step (ASUMSI-4.7, ADR-0010 §4): 1 persetujuan. */
export const DEFAULT_REQUIRED_COUNT = 1;

/** Pesan pemulihan saat approve versi basi / stale (R4.1). */
export const STALE_APPROVAL_MESSAGE =
  "Versi ini sudah bukan versi terbaru. Buka versi terbaru konten lalu ajukan ulang.";

// Batch S-5 (F-06) - SLA approval dan umur request.
//
// KEPUTUSAN TERCATAT: aplikasi TIDAK menjalankan cron/worker/penjadwal apa pun
// (tidak ada vercel.json, tidak ada job terjadwal). Tenggat di bawah ini hanya
// dipakai untuk menandai request basi di UI dan mengurutkan antrean; pengingat
// dan eskalasi dilakukan manual lewat aksi "Ingatkan approver", dan request
// basi dapat dibatalkan manual oleh pengaju/owner/manager. Pengingat otomatis,
// eskalasi ke manager, dan auto-batal bila versi baru diajukan MASIH BUTUH
// worker terjadwal di luar batch ini.
export const APPROVAL_SLA_DAYS = 3;

/** Umur request approval untuk ditampilkan di antrean ("menunggu 4 hari"). */
export function approvalRequestAge(request: { submitted_at: string; due_at?: string | null }): {
  label: string;
  isOverdue: boolean;
} {
  const submittedMs = new Date(request.submitted_at).getTime();
  const days = Math.max(0, Math.floor((Date.now() - submittedMs) / 86_400_000));
  const label = days <= 0 ? "kurang dari 1 hari" : days === 1 ? "1 hari" : days + " hari";
  const isOverdue = request.due_at
    ? Date.now() > new Date(request.due_at).getTime()
    : days >= APPROVAL_SLA_DAYS;
  return { label, isOverdue };
}
