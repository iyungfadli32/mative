import { getCurrentUser, getSupabaseServerClient } from "@/lib/supabase/server";
import { listMyWorkspaces } from "@/features/tenancy/actions";
import { signOutAction } from "@/features/identity/auth";
import { AppShell } from "@/components/layout/AppShell";
import { withWorkspace } from "@/features/planning/workspace-url";
import { KPIStatCard } from "@/components/ui/KPIStatCard";
import { EmptyState } from "@/components/ui/States";
import { EMPTY_KPIS } from "@/features/dashboard/kpis";
import { countAttentionJobs } from "@/features/publishing/utils";
import { listPublishingJobs } from "@/features/publishing/queries";
import { getDashboardKpis } from "@/features/planning/queries";
import { approvalMemberNames, listPendingApprovalRequests } from "@/features/approval/queries";
import { DashboardAnalyticsSummary } from "@/features/analytics/components/DashboardAnalyticsSummary";
import { can } from "@/lib/permissions";
import type { WorkspaceRole } from "@/lib/permissions";
import { formatAge, formatDateOnly, timezoneLabel } from "@/lib/time";
import { envStatus, SUPABASE_NOT_CONFIGURED_ID } from "@/lib/env";
import Link from "next/link";
import { Button } from "@/components/ui/Button";
import { QueryErrorBanner } from "@/components/ui/QueryErrorBanner";

export const metadata = { title: "Pusat Komando" };

/**
 * Dasbor / Pusat Komando shell — P1-13 (Dok 02 §3).
 * KPI dari record nyata SAJA; Phase 2: dihitung dari content_items +
 * placements nyata (0 + empty state bila belum ada data).
 * Panel tugas/antrean persetujuan/milestone campaign: empty state dengan aksi berikutnya.
 */
export default async function DashboardPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  // Paralel (S-11/S-2): keduanya independen; getCurrentUser() dan
  // listMyWorkspaces() masing-masing ter-memoisasi per request.
  const [user, workspaces] = await Promise.all([getCurrentUser(), listMyWorkspaces()]);
  const sp = await searchParams;
  const workspaceParam = typeof sp.workspace === "string" ? sp.workspace : undefined;
  // Workspace aktif mengikuti ?workspace= bila pemanggil memang member di
  // sana (pola getPlanningContext); bila tidak, workspace pertama.
  // Sebelum perbaikan ini (Phase 9) dashboard selalu memakai workspaces[0]
  // sehingga KPI + nama workspace salah sesudah pindah workspace.
  const active =
    (workspaceParam ? workspaces.find((w) => w.workspace.id === workspaceParam) : undefined) ??
    workspaces[0];
  const workspaceName = active?.workspace.name ?? "Belum ada workspace";
  // Batch 4 (T-1): workspace yang diminta bukan milik pengguna -> AppShell menampilkan peringatan.
  const requestedWorkspaceNotMember = Boolean(
    workspaceParam && !workspaces.some((w) => w.workspace.id === workspaceParam),
  );
  let kpis = EMPTY_KPIS;
  let queryError: string | null = null;
  const supabase = await getSupabaseServerClient();
  // (h) R-3: sapaan memakai nama tampilan bila ada; email hanya fallback
  // bila profil tidak ada / namanya kosong (jangan tampilkan "—").
  let displayName: string | null = null;
  if (supabase && user) {
    const { data } = await supabase
      .from("profiles")
      .select("display_name")
      .eq("id", user.id)
      .maybeSingle();
    if (data?.display_name) displayName = data.display_name;
  }
  if (supabase && active) {
    kpis = await getDashboardKpis(supabase, active.workspace.id);
  }
  // Batch S-6 (S-1): job publishing yang perlu perhatian (gagal / butuh
  // tindakan manual / jatuh tempo / segera jatuh tempo). Tidak ada
  // cron/worker: kartu ini hanya terlihat saat dashboard dibuka.
  let attentionCount = 0;
  if (supabase && active) {
    const jobsOutcome = await listPublishingJobs(supabase, active.workspace.id);
    if (jobsOutcome.ok) attentionCount = countAttentionJobs(jobsOutcome.data);
  }

  // Antrean persetujuan (Phase 9): request in_review NYATA untuk workspace
  // aktif — bukan lagi EmptyState hardcode. Sebelum perbaikan ini panel ini
  // selalu menampilkan "Belum ada yang menunggu persetujuan" walau ada
  // request in_review. Judul + pemohon + umur request + tautan ke
  // /persetujuan; empty state hanya bila benar-benar tidak ada.
  type PendingRow = { title: string; submittedBy: string; age: string };
  let pendingApprovals: PendingRow[] = [];
  if (supabase && active) {
    const pendingRes = await listPendingApprovalRequests(supabase, active.workspace.id);
    const requests = pendingRes.error || pendingRes.unavailable ? [] : pendingRes.data;
    queryError = pendingRes.error ?? queryError;
    if (requests.length > 0) {
      const itemIds = [...new Set(requests.map((r) => r.target_id))];
      const [{ data: items }, names] = await Promise.all([
        supabase
          .from("content_items")
          .select("id, title")
          .in("id", itemIds.length > 0 ? itemIds : ["00000000-0000-0000-0000-000000000000"]),
        approvalMemberNames(supabase, active.workspace.id),
      ]);
      const titleById = new Map(
        ((items ?? []) as { id: string; title: string }[]).map((i) => [i.id, i.title]),
      );
      pendingApprovals = requests.map((r) => ({
        title: titleById.get(r.target_id) ?? r.target_id,
        submittedBy: names.get(r.submitted_by) ?? "—",
        age: formatAge(r.submitted_at),
      }));
    }
  }

  return (
    <AppShell
      workspaceId={active?.workspace.id ?? null}
      requestedWorkspaceNotMember={requestedWorkspaceNotMember}
      workspaceName={workspaceName}
      userEmail={user?.email ?? null}
      onSignOut={signOutAction}
    >
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 className="text-2xl font-bold text-[var(--mt-text)] md:text-3xl">Pusat Komando</h1>
          <p className="mt-1 text-sm text-[var(--mt-text-muted)]">
            {formatDateOnly(new Date().toISOString())} · {timezoneLabel()} ·{" "}
            {user
              ? `Halo, ${displayName ?? user.email}`
              : "Anda belum masuk — masuk untuk melihat workspace Anda."}
          </p>
        </div>
        <div className="flex flex-wrap gap-2">
          {workspaces.length === 0 ? (
            <>
              <Button href={withWorkspace("/pengaturan/organisasi", active?.workspace.id)}>
                ＋ Buat organisasi &amp; workspace
              </Button>
              <Button
                href={withWorkspace("/konten/baru", active?.workspace.id)}
                variant="secondary"
              >
                ＋ Buat konten
              </Button>
            </>
          ) : (
            <>
              <Button
                href={withWorkspace("/konten/baru", active?.workspace.id)}
                variant="secondary"
              >
                ＋ Buat konten
              </Button>
              <Button
                href={withWorkspace("/pengaturan/organisasi", active?.workspace.id)}
                variant="secondary"
              >
                ＋ Buat workspace
              </Button>
            </>
          )}
          <Button href={withWorkspace("/kalender", active?.workspace.id)} variant="secondary">
            📅 Kalender
          </Button>
          <Button
            href={withWorkspace("/pengaturan/anggota", active?.workspace.id)}
            variant="secondary"
          >
            Undang anggota
          </Button>
        </div>
      </div>

      {!envStatus.supabaseConfigured && (
        <div
          role="status"
          className="mt-4 rounded-2xl border border-[var(--mt-amber-500)] bg-[var(--mt-surface)] p-4 text-sm"
        >
          ⚠️ {SUPABASE_NOT_CONFIGURED_ID} Data di halaman ini adalah shell kosong, bukan data nyata.
        </div>
      )}

      {!user && (
        <div className="mt-4">
          <EmptyState
            title="Anda belum masuk"
            description="Masuk atau daftar untuk membuat organisasi dan workspace pertama Anda."
            icon="🔐"
          />
          <p className="mt-2 text-center text-sm">
            <Link href="/masuk" className="font-medium text-[var(--mt-teal-700)] underline">
              Ke halaman masuk →
            </Link>
          </p>
        </div>
      )}

      {queryError ? <QueryErrorBanner /> : null}

      {attentionCount > 0 && active ? (
        <section aria-label="Perlu perhatian" className="mt-6">
          <Link
            href={withWorkspace("/publishing", active.workspace.id)}
            className="block rounded-xl border border-amber-500/40 bg-amber-500/10 p-4"
          >
            <p className="text-sm font-semibold">
              Perlu perhatian: {attentionCount} job publishing
            </p>
            <p className="text-sm text-[var(--mt-text-muted)]">
              Ada job yang gagal, butuh tindakan manual, jatuh tempo, atau segera jatuh tempo. Buka
              antrean publishing untuk menindaklanjuti.
            </p>
          </Link>
        </section>
      ) : null}
      <section aria-label="KPI operasional" className="mt-6 grid grid-cols-2 gap-3 lg:grid-cols-5">
        <KPIStatCard label="Direncanakan" value={kpis.planned} icon="📝" empty={!kpis.hasData} />
        <KPIStatCard
          label="Dalam produksi"
          value={kpis.inProduction}
          icon="🎬"
          empty={!kpis.hasData}
        />
        <KPIStatCard
          label="Menunggu persetujuan"
          value={kpis.awaitingApproval}
          icon="👀"
          empty={!kpis.hasData}
        />
        <KPIStatCard label="Terjadwal" value={kpis.scheduled} icon="📅" empty={!kpis.hasData} />
        <KPIStatCard label="Terbit" value={kpis.published} icon="✅" empty={!kpis.hasData} />
      </section>

      {user && active && can(active.role as WorkspaceRole, "view_analytics") ? (
        <section className="mt-6" aria-label="Ringkasan analitik">
          <DashboardAnalyticsSummary
            workspaceId={active.workspace.id}
            timezone={active.workspace.timezone}
          />
        </section>
      ) : null}

      <section className="mt-6 grid gap-4 lg:grid-cols-3">
        <div className="rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-4">
          <h2 className="font-semibold">Tugas yang jatuh tempo</h2>
          <div className="mt-3">
            <EmptyState
              title="Belum ada tugas"
              description="Task Center hadir di Phase 3. Setelah ada tugas, yang jatuh tempo tampil di sini."
              icon="✅"
            />
          </div>
        </div>
        <div className="rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-4">
          <h2 className="font-semibold">Antrean persetujuan</h2>
          <div className="mt-3">
            {pendingApprovals.length === 0 ? (
              <EmptyState
                title="Belum ada yang menunggu persetujuan"
                description="Konten yang diajukan untuk approval dan masih ditinjau tampil di sini."
                icon="✔️"
              />
            ) : (
              <ul className="space-y-3">
                {pendingApprovals.map((row) => (
                  <li key={`${row.title}-${row.submittedBy}-${row.age}`} className="text-sm">
                    <Link
                      href={`/persetujuan?workspace=${active?.workspace.id}`}
                      className="font-medium text-[var(--mt-teal-700)] underline"
                    >
                      {row.title}
                    </Link>
                    <p className="mt-0.5 text-[13px] text-[var(--mt-text-muted)]">
                      Diajukan oleh {row.submittedBy} · {row.age}
                    </p>
                  </li>
                ))}
              </ul>
            )}
            {pendingApprovals.length > 0 ? (
              <p className="mt-3 text-center text-sm">
                <Link
                  href={`/persetujuan?workspace=${active?.workspace.id}`}
                  className="font-medium text-[var(--mt-teal-700)] underline"
                >
                  Lihat semua di Persetujuan →
                </Link>
              </p>
            ) : null}
          </div>
        </div>
        <div className="rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-4">
          <h2 className="font-semibold">Milestone campaign</h2>
          <div className="mt-3">
            <EmptyState
              title="Belum ada campaign"
              description="Campaign dasar hadir di Phase 2. Buat campaign pertama, lalu milestone-nya tampil di sini."
              icon="🎯"
            />
            <p className="mt-2 text-center text-sm">
              <Link
                href={withWorkspace("/kampanye", active?.workspace.id)}
                className="font-medium text-[var(--mt-teal-700)] underline"
              >
                Ke halaman campaign →
              </Link>
            </p>
          </div>
        </div>
      </section>

      <section className="mt-6 rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-4">
        <h2 className="font-semibold">Workspace Anda</h2>
        {workspaces.length === 0 ? (
          <p className="mt-2 text-sm text-[var(--mt-text-muted)]">
            Belum ada workspace yang bisa Anda akses.{" "}
            <Link
              href={withWorkspace("/pengaturan/organisasi", active?.workspace.id)}
              className="font-medium text-[var(--mt-teal-700)] underline"
            >
              Buat organisasi + workspace pertama →
            </Link>
          </p>
        ) : (
          <ul className="mt-2 space-y-1 text-sm">
            {workspaces.map((w) => (
              <li key={w.workspace.id}>
                <span className="font-medium">{w.workspace.name}</span>{" "}
                <span className="text-[var(--mt-text-muted)]">
                  ({w.workspace.slug} · peran: {w.role} · {w.workspace.timezone})
                </span>
              </li>
            ))}
          </ul>
        )}
      </section>
    </AppShell>
  );
}
