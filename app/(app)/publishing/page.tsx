import { getSupabaseServerClient } from "@/lib/supabase/server";
import { PlanningShell } from "@/features/planning/components/PlanningShell";
import { can } from "@/lib/permissions";
import type { WorkspaceRole } from "@/lib/permissions";
import { countPublishingJobs, listPublishingJobs } from "@/features/publishing/queries";
import { PublishingQueue } from "@/features/publishing/components/PublishingQueue";
import {
  PUBLISHING_PROCESS_BATCH_LIMIT,
  PUBLISHING_PROCESS_MAX_ROUNDS,
  PUBLISHING_PROCESS_TIMEOUT_MINUTES,
  PUBLISHING_TABLES_UNAVAILABLE_ID,
} from "@/features/publishing/constants";

export const metadata = { title: "Publishing" };

/**
 * Antrean publishing — app/(app)/publishing/page.tsx (P6-05).
 * Worker lokal (P6-06): job jatuh tempo diproses saat halaman dimuat
 * (idempotent; hanya yang berhak schedule_publish yang memicu pemrosesan).
 * Reminder MVP = seksi "Perlu perhatian" di PublishingQueue (tampilan
 * terhitung, bukan record yang dikirim).
 */
export default async function PublishingPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const sp = await searchParams;
  const workspaceParam = typeof sp.workspace === "string" ? sp.workspace : undefined;
  return (
    <PlanningShell
      requestedWorkspaceId={workspaceParam}
      title="Publishing"
      description="Antrean publikasi — jadwalkan secara lokal, terbitkan manual di platform, lalu konfirmasi di sini dengan URL dan waktu terbit. Tidak ada penerbitan otomatis di Phase 6."
    >
      {(ctx) => (
        <PublishingContent
          workspaceId={ctx.workspace.workspaceId}
          role={ctx.role as WorkspaceRole}
        />
      )}
    </PlanningShell>
  );
}

async function PublishingContent({
  workspaceId,
  role,
}: {
  workspaceId: string;
  role: WorkspaceRole;
}) {
  const supabase = await getSupabaseServerClient();
  if (!supabase) return <p className="text-sm">Supabase belum dikonfigurasi.</p>;
  const canManage = can(role, "schedule_publish");
  // S-1 (batch S-6): proses job jatuh tempo (worker lokal). Hasil RPC kini
  // diperiksa — bila gagal, tampilkan peringatan di atas antrean agar status
  // basi tidak tampil tanpa penjelasan. Daftar di bawah tetap sumber kebenaran.
  // Tidak ada cron/worker terjadwal; pemrosesan hanya jalan saat halaman ini
  // dibuka (KEPUTUSAN TERCATAT, lihat ADR-0012).
  // R-3: RPC dibatasi 2 menit (AbortSignal) + diulang sampai 5 ronde supaya
  // antrean >20 job jatuh tempo tetap maju dalam satu kunjungan halaman.
  let processError: string | null = null;
  let remainingDue = 0;
  if (canManage) {
    const timeout = AbortSignal.timeout(PUBLISHING_PROCESS_TIMEOUT_MINUTES * 60 * 1000);
    try {
      for (let round = 1; round <= PUBLISHING_PROCESS_MAX_ROUNDS; round += 1) {
        const { data, error } = await supabase
          .rpc("process_publishing_jobs", {
            p_workspace_id: workspaceId,
            p_job_id: null,
          })
          .abortSignal(timeout);
        if (error) {
          processError = error.message;
          break;
        }
        const result = data as {
          ok: boolean;
          processed?: number;
          remaining_due?: number;
          message?: string;
        } | null;
        remainingDue = result?.remaining_due ?? 0;
        if (!result?.ok) {
          processError = result?.message ?? "Pemrosesan antrean gagal.";
          break;
        }
        if ((result.processed ?? 0) < PUBLISHING_PROCESS_BATCH_LIMIT || remainingDue === 0) break;
      }
    } catch (caught) {
      processError =
        caught instanceof Error && caught.name === "AbortError"
          ? `Pemrosesan antrean dibatalkan karena melebihi batas ${PUBLISHING_PROCESS_TIMEOUT_MINUTES} menit — coba muat ulang halaman untuk melanjutkan.`
          : caught instanceof Error
            ? caught.message
            : "Pemrosesan antrean gagal.";
    }
  }
  const res = await listPublishingJobs(supabase, workspaceId);
  const countRes = await countPublishingJobs(supabase, workspaceId);
  if (!res.ok) {
    return (
      <div
        role="alert"
        className="rounded-2xl border border-[var(--mt-amber-500)] bg-[var(--mt-surface)] p-4 text-sm"
      >
        ⚠️ {PUBLISHING_TABLES_UNAVAILABLE_ID}
      </div>
    );
  }
  return (
    <>
      {processError ? (
        <div
          role="alert"
          className="mb-4 rounded-2xl border border-[var(--mt-amber-500)] bg-[var(--mt-surface)] p-4 text-sm"
        >
          ⚠️ Pemrosesan antrean gagal ({processError}). Status job di bawah mungkin basi — coba muat
          ulang halaman.
        </div>
      ) : null}
      {remainingDue > 0 ? (
        <div
          role="status"
          className="mb-4 rounded-2xl border border-[var(--mt-amber-500)] bg-[var(--mt-surface)] p-4 text-sm"
        >
          ⚠️Masih ada {remainingDue} job jatuh tempo — proses antrean lagi untuk melanjutkan.
        </div>
      ) : null}
      <PublishingQueue
        workspaceId={workspaceId}
        jobs={res.data}
        canManage={canManage}
        totalCount={countRes.ok ? countRes.data : undefined}
      />
    </>
  );
}
