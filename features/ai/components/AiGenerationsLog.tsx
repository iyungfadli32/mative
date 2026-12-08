import { AI_FEATURES, AI_FEATURE_LABELS, AI_RETENTION_DAYS } from "../constants";
import type { AiGenerationRow } from "../types";
import { AiLogCleanupForm } from "./AiLogCleanupForm";

/** Label Bahasa Indonesia untuk status log (termasuk `rejected` baru, S7). */
const AI_STATUS_LABELS: Record<string, string> = {
  completed: "Selesai",
  failed: "Gagal",
  blocked: "Diblokir",
  not_configured: "Belum dikonfigurasi",
  rejected: "Ditolak",
};

/** S9 - Total token dari respons adapter; — bila provider belum melaporkan. */
function tokenLabel(g: AiGenerationRow): string {
  if (g.usage_input_tokens === null && g.usage_output_tokens === null) return "—";
  const total = (g.usage_input_tokens ?? 0) + (g.usage_output_tokens ?? 0);
  return `${total} token`;
}

const LOG_PAGE_SIZE = 20;

function logHref(
  workspaceId: string,
  params: { feature: string; actor: string; page: number },
): string {
  const q = new URLSearchParams({ workspace: workspaceId });
  if (params.feature !== "") q.set("aiFeature", params.feature);
  if (params.actor !== "all") q.set("aiActor", params.actor);
  if (params.page > 1) q.set("aiPage", String(params.page));
  return `/ai?${q.toString()}`;
}

export function AiGenerationsLog({
  generations,
  total,
  page,
  feature,
  actor,
  members,
  workspaceId,
  canCleanup,
}: {
  generations: AiGenerationRow[];
  total: number;
  page: number;
  /** Fitur terpilih ("" = semua). */
  feature: string;
  /** Aktor terpilih ("all" = semua anggota, atau userId anggota). */
  actor: string;
  members: Array<{ userId: string; displayName: string }>;
  workspaceId: string;
  canCleanup: boolean;
}) {
  const pageSize = LOG_PAGE_SIZE;
  const totalPages = Math.max(1, Math.ceil(total / pageSize));
  const from = total === 0 ? 0 : (page - 1) * pageSize + 1;
  const to = Math.min(total, page * pageSize);
  return (
    <section aria-label="Log AI" className="flex flex-col gap-3">
      <h2 className="text-lg font-semibold">Log AI</h2>
      <p className="text-sm text-[var(--mt-text-muted)]">
        Append-only, retensi {AI_RETENTION_DAYS} hari (pembersihan manual oleh operator — belum ada
        jadwal otomatis). Log hanya menyimpan referensi, status, dan kategori galat — input mentah
        tidak disimpan.
      </p>
      {canCleanup ? <AiLogCleanupForm workspaceId={workspaceId} /> : null}
      {/* R-5/R4: filter per fitur/aktor + paginasi (sebelumnya limit 50 tanpa filter). */}
      <form method="get" className="flex flex-wrap items-end gap-3">
        <input type="hidden" name="workspace" value={workspaceId} />
        <label className="flex flex-col gap-1.5 text-sm font-medium">
          Fitur
          <select
            name="aiFeature"
            defaultValue={feature}
            className="h-10 rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 text-sm font-normal"
          >
            <option value="">Semua fitur</option>
            {AI_FEATURES.map((f) => (
              <option key={f} value={f}>
                {AI_FEATURE_LABELS[f]}
              </option>
            ))}
          </select>
        </label>
        <label className="flex flex-col gap-1.5 text-sm font-medium">
          Aktor
          <select
            name="aiActor"
            defaultValue={actor}
            className="h-10 rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 text-sm font-normal"
          >
            <option value="all">Semua anggota</option>
            {members.map((m) => (
              <option key={m.userId} value={m.userId}>
                {m.displayName}
              </option>
            ))}
          </select>
        </label>
        <button
          type="submit"
          className="inline-flex h-10 items-center justify-center gap-2 rounded-[10px] bg-[var(--mt-surface)] px-4 text-sm font-medium text-[var(--mt-text)] transition-colors hover:bg-[var(--mt-canvas)] focus-visible:outline-2 focus-visible:outline-offset-2 disabled:cursor-not-allowed disabled:opacity-60"
        >
          Terapkan filter
        </button>
      </form>
      <p className="text-sm text-[var(--mt-text-muted)]">
        Menampilkan {from}–{to} dari {total} baris (halaman {page} dari {totalPages}).
      </p>
      {generations.length === 0 ? (
        <p className="text-sm text-[var(--mt-text-muted)]">
          Belum ada aksi AI yang tercatat untuk filter ini.
        </p>
      ) : (
        <div className="overflow-x-auto rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)]">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b border-[var(--mt-border)] text-left">
                <th className="px-4 py-2 font-medium">Waktu</th>
                <th className="px-4 py-2 font-medium">Fitur</th>
                <th className="px-4 py-2 font-medium">Status</th>
                <th className="px-4 py-2 font-medium">Kategori galat</th>
                <th className="px-4 py-2 font-medium">Pola injeksi</th>
                <th className="px-4 py-2 font-medium">Token</th>
                <th className="px-4 py-2 font-medium">Referensi input</th>
              </tr>
            </thead>
            <tbody>
              {generations.map((g) => (
                <tr key={g.id} className="border-b border-[var(--mt-border)] last:border-0">
                  <td className="px-4 py-2 whitespace-nowrap">
                    {new Date(g.created_at).toLocaleString("id-ID", { timeZone: "Asia/Jakarta" })}
                  </td>
                  <td className="px-4 py-2">{AI_FEATURE_LABELS[g.feature] ?? g.feature}</td>
                  <td className="px-4 py-2">{AI_STATUS_LABELS[g.status] ?? g.status}</td>
                  <td className="px-4 py-2">{g.error_category}</td>
                  <td className="px-4 py-2">
                    {g.matched_patterns && g.matched_patterns.length > 0
                      ? g.matched_patterns.join(", ")
                      : "—"}
                  </td>
                  <td className="px-4 py-2">{tokenLabel(g)}</td>
                  <td className="px-4 py-2 font-mono text-xs">{g.input_reference}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <div className="flex flex-wrap items-center gap-3">
        {page > 1 ? (
          <a
            href={logHref(workspaceId, { feature, actor, page: page - 1 })}
            className="inline-flex h-10 items-center justify-center gap-2 rounded-[10px] bg-[var(--mt-surface)] px-4 text-sm font-medium text-[var(--mt-text)] transition-colors hover:bg-[var(--mt-canvas)] focus-visible:outline-2 focus-visible:outline-offset-2"
          >
            ← Sebelumnya
          </a>
        ) : null}
        {page < totalPages ? (
          <a
            href={logHref(workspaceId, { feature, actor, page: page + 1 })}
            className="inline-flex h-10 items-center justify-center gap-2 rounded-[10px] bg-[var(--mt-surface)] px-4 text-sm font-medium text-[var(--mt-text)] transition-colors hover:bg-[var(--mt-canvas)] focus-visible:outline-2 focus-visible:outline-offset-2"
          >
            Berikutnya →
          </a>
        ) : null}
      </div>
    </section>
  );
}
