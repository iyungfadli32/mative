import { formatInTimezone } from "@/lib/time";
import { DISTRIBUTION_STATUS_LABELS, PRODUCTION_STATUS_LABELS } from "../constants";
import type { ContentStatusEvent } from "../types";

/** Riwayat status content item (P2-14) -- siapa, dari-ke, kapan, alasan. */
export function StatusHistory({
  events,
  members = [],
}: {
  events: ContentStatusEvent[];
  members?: Array<{ userId: string; displayName: string }>;
}) {
  if (events.length === 0) {
    return (
      <p className="text-sm text-[var(--mt-text-muted)]">
        Belum ada perubahan status yang tercatat.
      </p>
    );
  }
  const actorName = (actorId: string | null) => {
    if (!actorId) return "—";
    return members.find((m) => m.userId === actorId)?.displayName ?? actorId;
  };
  return (
    <ol className="flex flex-col gap-3">
      {events.map((e) => {
        // Batch S-3 (S-12): event distribusi (kind = "distribution", ditulis
        // RPC change_placement_distribution) memakai label status distribusi
        // dan ditandai "Distribusi"; event produksi ditandai "Produksi".
        const isDistribution = e.kind === "distribution";
        const labelFor = (status: string | null) => {
          if (!status) return "—";
          if (isDistribution) {
            return (
              DISTRIBUTION_STATUS_LABELS[status as keyof typeof DISTRIBUTION_STATUS_LABELS]
                ?.label ?? status
            );
          }
          return (
            PRODUCTION_STATUS_LABELS[status as keyof typeof PRODUCTION_STATUS_LABELS]?.label ??
            status
          );
        };
        return (
          <li
            key={e.id}
            className="rounded-xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-3 text-sm"
          >
            <p>
              <span className="mr-2 rounded-full border border-[var(--mt-border)] px-2 py-0.5 text-xs">
                {isDistribution ? "Distribusi" : "Produksi"}
              </span>
              <strong>
                {e.from_status ? labelFor(e.from_status) + " → " : ""}
                {labelFor(e.to_status)}
              </strong>{" "}
              <span className="text-[var(--mt-text-muted)]">{formatInTimezone(e.occurred_at)}</span>
            </p>
            {e.reason ? (
              <p className="mt-1 text-[var(--mt-text-muted)]">Alasan: {e.reason}</p>
            ) : null}
            <p className="mt-1 text-xs text-[var(--mt-text-muted)]">
              Oleh: {actorName(e.actor_user_id)}
            </p>
          </li>
        );
      })}
    </ol>
  );
}
