/**
 * Status setup AI — features/ai/components/AiSetupState.tsx (P8-02/8.7).
 * Jujur: AI NONAKTIF (tidak ada provider) — tampilkan setup state,
 * BUKAN hasil palsu. Menampilkan status aktif/nonaktif workspace,
 * provider, dan pemakaian hari ini vs batas.
 */
import { AI_DEFAULT_DAILY_LIMIT, AI_RETENTION_DAYS } from "../constants";
import { NULL_PROVIDER_ID } from "../adapter";
import type { AiSettings } from "../types";

export function AiSetupState({
  settings,
  usage,
  providerId,
}: {
  settings: AiSettings;
  usage: { used: number; limit: number } | null;
  /** Id provider dari getAiAdapter() — SUMBER KEBENARAN TUNGGAL (R-5/R6).
   * Teks di sini diturunkan dari nilai ini, bukan hardcode, supaya saat
   * provider ditambahkan nanti komponen ini tidak perlu diubah manual. */
  providerId: string;
}) {
  const limit = usage?.limit ?? settings.dailyLimit ?? AI_DEFAULT_DAILY_LIMIT;
  const used = usage?.used ?? 0;
  const configured = providerId !== NULL_PROVIDER_ID;
  return (
    <div
      role="status"
      className="rounded-2xl border border-[var(--mt-amber-500)] bg-[var(--mt-surface)] p-4 text-sm"
    >
      <p className="font-medium">
        {configured
          ? `🤖 AI memakai provider ${providerId}.`
          : "🤖 AI belum dikonfigurasi — pilih provider dulu."}
      </p>
      <p className="mt-1 text-[var(--mt-text-muted)]">
        {configured
          ? "Asisten AI di workspace ini memakai provider di atas. Draft tetap melewati review manusia — tanpa auto-publish/auto-approve."
          : "Asisten AI di workspace ini memakai adapter netral tanpa provider. Semua aksi akan berakhir dengan pesan “AI belum dikonfigurasi” dan tercatat di log — tidak ada hasil palsu, tidak ada pemanggilan model, tidak ada biaya."}
      </p>
      <dl className="mt-3 grid gap-2 sm:grid-cols-3">
        <div>
          <dt className="text-xs text-[var(--mt-text-muted)]">Status workspace</dt>
          <dd className="font-medium">
            {settings.enabled ? "Aktif (opt-in)" : "Nonaktif (default)"}
          </dd>
        </div>
        <div>
          <dt className="text-xs text-[var(--mt-text-muted)]">Provider</dt>
          <dd className="font-medium">{configured ? providerId : "Tidak ada (none)"}</dd>
        </div>
        <div>
          <dt className="text-xs text-[var(--mt-text-muted)]">Pemakaian hari ini</dt>
          <dd className="font-medium">
            {used} / {limit} generasi
          </dd>
        </div>
      </dl>
      <p className="mt-2 text-xs text-[var(--mt-text-muted)]">
        Retensi log {AI_RETENTION_DAYS} hari. Input mentah tidak disimpan — log hanya menyimpan
        referensi, status, dan kategori galat.
      </p>
    </div>
  );
}
