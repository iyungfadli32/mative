import { AI_FEATURE_LABELS, AI_RETENTION_DAYS } from "../constants";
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

export function AiGenerationsLog({
  generations,
  workspaceId,
  canCleanup,
}: {
  generations: AiGenerationRow[];
  workspaceId: string;
  canCleanup: boolean;
}) {
  return (
    <section aria-label="Log AI" className="flex flex-col gap-3">
      <h2 className="text-lg font-semibold">Log AI</h2>
      <p className="text-sm text-[var(--mt-text-muted)]">
        Append-only, retensi {AI_RETENTION_DAYS} hari (pembersihan manual oleh operator — belum ada
        jadwal otomatis). Log hanya menyimpan referensi, status, dan kategori galat — input mentah
        tidak disimpan.
      </p>
      {canCleanup ? <AiLogCleanupForm workspaceId={workspaceId} /> : null}
      {generations.length === 0 ? (
        <p className="text-sm text-[var(--mt-text-muted)]">
          Belum ada aksi AI yang tercatat di workspace ini.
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
                  <td className="px-4 py-2">{tokenLabel(g)}</td>
                  <td className="px-4 py-2 font-mono text-xs">{g.input_reference}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}
