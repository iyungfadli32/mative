/**
 * Badge status publishing — features/publishing/components/StatusBadge.tsx (P6-04).
 * Label HARFIAH 9 status Dok 08 §6 (tidak ada sinonim: "Scheduled locally"
 * tidak pernah tampil sebagai "Scheduled (provider)").
 * Warna HANYA lewat token --mt-* ((h) R-2); varian dark dihapus ((h) R-1)
 * karena mode gelap tidak didukung — badge tidak boleh berubah gelap
 * sementara seluruh halaman tetap terang.
 */
import { publishingStatusLabel } from "../utils";

const BADGE_STYLES: Record<string, string> = {
  draft: "bg-[var(--mt-surface-muted)] text-[var(--mt-text-muted)]",
  ready: "bg-[var(--mt-blue-100)] text-[var(--mt-blue-800)]",
  scheduled_locally: "bg-[var(--mt-blue-100)] text-[var(--mt-blue-800)]",
  sending: "bg-[var(--mt-amber-100)] text-[var(--mt-amber-800)]",
  uploaded_or_draft_created: "bg-[var(--mt-indigo-100)] text-[var(--mt-indigo-800)]",
  published: "bg-[var(--mt-mint-100)] text-[var(--mt-teal-800)]",
  failed: "bg-[var(--mt-rose-100)] text-[var(--mt-rose-700)]",
  needs_manual_action: "bg-[var(--mt-amber-100)] text-[var(--mt-amber-800)]",
  cancelled: "bg-[var(--mt-surface-muted)] text-[var(--mt-text-muted)]",
};

export function PublishingStatusBadge({ status }: { status: string }) {
  return (
    <span
      className={`inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-medium ${BADGE_STYLES[status] ?? BADGE_STYLES.draft}`}
    >
      {publishingStatusLabel(status)}
    </span>
  );
}
