/**
 * Tab Approval di Content Editor (P4-04 s.d. P4-11).
 * Server component: menampilkan status approval konten, request aktif +
 * riwayat keputusan, form submit, form keputusan (bila pemanggil ditugaskan
 * di step saat ini), gerbang client review, dan penugasan workflow default.
 * TIDAK ADA perubahan status approval langsung — semua lewat RPC 0014.
 */
import { getSupabaseServerClient } from "@/lib/supabase/server";
import { listWorkspaceMembers } from "@/features/planning/queries";
import { APPROVAL_STATUS_LABELS } from "@/features/approval/constants";
import {
  approvalMemberNames,
  getDefaultWorkflow,
  isClientReviewEnabled,
  listApprovalDecisions,
  listContentApprovalRequests,
  listWorkflowSteps,
} from "@/features/approval/queries";
import { isActiveRequestStatus } from "@/features/approval/transitions";
import type { ApprovalWorkflow } from "@/features/approval/types";
import { DecisionForm } from "./DecisionForm";
import { ReapprovalRecoveryForm } from "./ReapprovalRecoveryForm";
import { StepAssignmentForm } from "./StepAssignmentForm";
import { SubmitClientReviewForm } from "./SubmitClientReviewForm";
import { SubmitForApprovalForm } from "./SubmitForApprovalForm";

export async function ApprovalTab({
  contentItemId,
  contentTitle,
  workspaceId,
  role,
  userId,
  canEdit,
  latestVersionId,
  latestVersionNumber,
  productionStatus,
}: {
  contentItemId: string;
  contentTitle: string;
  workspaceId: string;
  role: string;
  userId: string;
  canEdit: boolean;
  latestVersionId: string;
  latestVersionNumber: number;
  productionStatus: string;
}) {
  const supabase = await getSupabaseServerClient();
  if (!supabase) {
    return (
      <section className="rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-4">
        <h2 className="font-semibold">Approval</h2>
        <p className="mt-1 text-sm text-[var(--mt-text-muted)]">
          Supabase belum dikonfigurasi — approval tidak bisa dimuat.
        </p>
      </section>
    );
  }
  const [requestsRes, workflowRes, clientReviewEnabled, names] = await Promise.all([
    listContentApprovalRequests(supabase, contentItemId),
    getDefaultWorkflow(supabase, workspaceId),
    isClientReviewEnabled(supabase, workspaceId),
    approvalMemberNames(supabase, workspaceId),
  ]);
  if (requestsRes.unavailable) {
    return (
      <section className="rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-4">
        <h2 className="font-semibold">Approval</h2>
        <p className="mt-1 text-sm text-[var(--mt-text-muted)]">
          Tabel approval belum tersedia — terapkan migrasi 0013 dan 0014 dulu.
        </p>
      </section>
    );
  }
  const requests = requestsRes.data;
  const activeRequest = requests.find((r) => isActiveRequestStatus(r.status));
  // Request yang ditampilkan form keputusannya: aktif bila ada, kalau tidak
  // yang terbaru (list terurut created_at DESC) — supaya form tidak ikut
  // hilang saat request selesai diputuskan.
  const decisionRequest = activeRequest ?? requests[0] ?? null;
  const internalApproved = requests.some(
    (r) => r.request_type === "internal" && r.status === "approved",
  );
  const clientRequest = requests.find((r) => r.request_type === "client");
  const latestApprovedRequest = requests.find(
    (r) => r.request_type === "internal" && r.status === "approved",
  );

  // Keputusan + penugasan. Keputusan dimuat untuk request yang formnya
  // ditampilkan (aktif atau terbaru) supaya konfirmasi inline persisten
  // tetap tampil sesudah reload (P1-18), bukan hanya untuk request aktif.
  let decisions: Awaited<ReturnType<typeof listApprovalDecisions>>["data"] = [];
  let canDecide = false;
  if (decisionRequest) {
    const decRes = await listApprovalDecisions(supabase, decisionRequest.id);
    decisions = decRes.data;
  }
  if (activeRequest) {
    const stepsRes = await listWorkflowSteps(supabase, activeRequest.workflow_id);
    const atOrder = stepsRes.data.filter((s) => s.step_order === activeRequest.current_step_order);
    canDecide =
      activeRequest.status === "in_review" &&
      atOrder.some(
        (s) =>
          s.assignee_user_id === userId || (s.assignee_role !== null && s.assignee_role === role),
      );
  }
  const lastDecisionRow = decisions[decisions.length - 1];
  const lastDecision = lastDecisionRow
    ? {
        decision: lastDecisionRow.decision,
        approverName:
          names.get(lastDecisionRow.approver_user_id) ?? lastDecisionRow.approver_user_id,
        createdAt: lastDecisionRow.created_at,
        comment: lastDecisionRow.comment,
      }
    : null;
  const isStale =
    activeRequest !== undefined && activeRequest.content_version_id !== latestVersionId;

  // Penugasan workflow default (owner/admin/manager saja).
  // Workflow default dibuat LAZY oleh RPC 0014 (baru ada saat submit
  // pertama) — tanpa langkah ini, form penugasan TIDAK PERNAH muncul
  // sebelum submit pertama, padahal penugasan harus bisa dilakukan
  // SEBELUM submit agar request bisa diputuskan (R4.3; cacat e2e
  // 2026-11-19: tab Approval workspace baru tanpa form penugasan).
  // Pastikan workflow ada dulu (RPC idempotent); abaikan galat RPC
  // (mis. balapan dengan pembuat lain — indeks unik satu-default
  // menjaga hanya satu baris) lalu baca ulang apa pun hasilnya.
  // BACA ULANG BERDASARKAN ID, BUKAN getDefaultWorkflow: Next.js
  // me-memoize fetch GET yang sama dalam SATU render — memanggil
  // getDefaultWorkflow lagi mengembalikan daftar kosong dari baca
  // pertama (sebelum RPC), walau baris sudah dibuat dan ter-commit
  // (cacat e2e 2026-11-19, repro deterministik: RPC membuat workflow
  // + step di DB live, tapi form tetap tidak muncul). Baca berdasarkan
  // id memakai URL berbeda sehingga tidak kena memoize render ini.
  let workflow = workflowRes.data;
  const canManage = ["owner", "admin", "manager"].includes(role);
  if (!workflow && canManage) {
    let createdWorkflowId: string | null = null;
    try {
      const { data } = await supabase.rpc("get_or_create_default_workflow", {
        p_workspace_id: workspaceId,
      });
      const rpcData = data as { workflow_id?: unknown } | null;
      createdWorkflowId = typeof rpcData?.workflow_id === "string" ? rpcData.workflow_id : null;
    } catch {
      // Abaikan — baca ulang di bawah menentukan ada/tidaknya workflow.
    }
    if (createdWorkflowId) {
      const byId = await supabase
        .from("approval_workflows")
        .select("id, workspace_id, name, is_default, created_by, created_at")
        .eq("id", createdWorkflowId)
        .single();
      workflow =
        (byId.data as ApprovalWorkflow | null) ??
        (await getDefaultWorkflow(supabase, workspaceId)).data;
    } else {
      workflow = (await getDefaultWorkflow(supabase, workspaceId)).data;
    }
  }
  let workflowSteps: Awaited<ReturnType<typeof listWorkflowSteps>>["data"] = [];
  let members: Awaited<ReturnType<typeof listWorkspaceMembers>> = [];
  if (workflow && canManage) {
    const [stepsRes, memRes] = await Promise.all([
      listWorkflowSteps(supabase, workflow.id),
      listWorkspaceMembers(supabase, workspaceId),
    ]);
    workflowSteps = stepsRes.data;
    members = memRes;
  }

  return (
    <section className="flex flex-col gap-4 rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-4">
      <div>
        <h2 className="font-semibold">Approval — {contentTitle}</h2>
        <p className="mt-1 text-sm text-[var(--mt-text-muted)]">
          Status produksi: {productionStatus}. Versi terbaru: v{latestVersionNumber}. Keputusan
          tercatat permanen dan tidak bisa diubah (append-only).
        </p>
      </div>

      {isStale ? (
        <p
          role="alert"
          className="rounded-xl border border-[var(--mt-amber-500)] bg-[var(--mt-canvas)] p-3 text-sm"
        >
          ⚠️ Request aktif ini menunjuk versi lama (bukan v{latestVersionNumber}). Keputusan atas
          versi basi akan ditolak server — ajukan ulang versi terbaru bila perlu.
        </p>
      ) : null}

      {activeRequest?.status === "reapproval_required" ? (
        <div
          role="alert"
          className="rounded border border-amber-300 bg-amber-50 p-3 text-sm text-amber-900"
        >
          <p className="font-medium">
            Konten ini berubah sesudah disetujui - perlu approval ulang.
          </p>
          <p>
            Approval sebelumnya tidak lagi berlaku karena ada perubahan pada field kritis sesudah
            konten disetujui. Untuk memulihkan: pindahkan status ke Editing, perbaiki konten, lalu
            ajukan ulang approval — request lama dibuka ulang otomatis, jadi tidak perlu
            membatalkannya dulu.
          </p>
          {productionStatus === "approved" ? (
            <ReapprovalRecoveryForm contentItemId={contentItemId} workspaceId={workspaceId} />
          ) : (
            <p>
              Konten sudah berada di status {productionStatus} - lanjutkan perbaikan lalu ajukan
              ulang approval di bawah; request lama dibuka ulang otomatis.
            </p>
          )}
        </div>
      ) : null}

      {activeRequest ? (
        <div className="rounded-xl border border-[var(--mt-border)] bg-[var(--mt-canvas)] p-3">
          <p className="text-sm font-medium">
            Request aktif: {APPROVAL_STATUS_LABELS[activeRequest.status]} (
            {activeRequest.request_type === "client" ? "client review" : "review internal"})
          </p>
          <p className="mt-1 text-sm text-[var(--mt-text-muted)]">
            Diajukan oleh {names.get(activeRequest.submitted_by) ?? "—"} •{" "}
            {new Date(activeRequest.submitted_at).toLocaleString("id-ID")}
          </p>
          {decisions.length > 0 ? (
            <ul className="mt-2 flex flex-col gap-1 text-sm">
              {decisions.map((d) => (
                <li key={d.id}>
                  {names.get(d.approver_user_id) ?? d.approver_user_id} — {d.decision}
                  {d.comment ? ` — “${d.comment}”` : ""}
                </li>
              ))}
            </ul>
          ) : null}
        </div>
      ) : (
        <p className="text-sm text-[var(--mt-text-muted)]">
          Belum ada request approval aktif untuk konten ini.
        </p>
      )}

      {/* Form keputusan — SENGAJA di luar panel request aktif. Request
          yang sudah diputuskan bukan lagi "aktif", jadi form di dalam
          panel ikut hilang bersama pesannya (cacat e2e 2026-11-19:
          pesan "Keputusan tercatat: ..." lenyap walau keputusan
          berhasil). Di sini form mengikuti request TERBARU (aktif atau
          yang baru diputuskan): aktif + ditugaskan → bisa memutuskan;
          aktif tapi tidak ditugaskan → keterangan; sudah diputuskan →
          form disabled supaya pesannya tetap terbaca. key per request
          supaya pesan tidak terbawa ke request berikutnya. */}
      {decisionRequest && canDecide ? (
        <DecisionForm
          key={decisionRequest.id}
          requestId={decisionRequest.id}
          workspaceId={workspaceId}
          lastDecision={lastDecision}
        />
      ) : decisionRequest && decisionRequest.status === "in_review" ? (
        <p className="text-sm text-[var(--mt-text-muted)]">
          Anda tidak ditugaskan di step saat ini, jadi tidak bisa memutuskan request ini.
        </p>
      ) : decisionRequest ? (
        <DecisionForm
          key={decisionRequest.id}
          requestId={decisionRequest.id}
          workspaceId={workspaceId}
          disabled
          lastDecision={lastDecision}
        />
      ) : null}

      {/* Form submit SENGAJA tetap dirender walau ada request aktif — bila
          di-unmount saat request tercipta, pesan sukses "Konten diajukan
          untuk approval" hilang sebelum dibaca (pola Phase 3; cacat e2e
          2026-11-19). Dobel-submit dicegah RPC ("Sudah ada request
          approval aktif untuk versi ini."). key per versi supaya pesan
          tidak terbawa ke versi berikutnya. */}
      {canEdit ? (
        <div>
          <SubmitForApprovalForm
            key={latestVersionId}
            workspaceId={workspaceId}
            contentItemId={contentItemId}
            contentVersionId={latestVersionId}
            versionNumber={latestVersionNumber}
          />
        </div>
      ) : null}

      {internalApproved && clientReviewEnabled ? (
        <div className="rounded-xl border border-[var(--mt-border)] bg-[var(--mt-canvas)] p-3">
          <p className="text-sm font-medium">Client review</p>
          <p className="mt-1 text-sm text-[var(--mt-text-muted)]">
            Review internal sudah disetujui dan gerbang client_review aktif di workspace ini. Klien
            akan melihat konten ini di portal; keputusan tetap dibuat approver internal.
          </p>
          <div className="mt-2">
            <SubmitClientReviewForm
              key={latestApprovedRequest?.content_version_id ?? latestVersionId}
              workspaceId={workspaceId}
              contentItemId={contentItemId}
              contentVersionId={latestApprovedRequest?.content_version_id ?? latestVersionId}
            />
          </div>
        </div>
      ) : null}
      {clientRequest ? (
        <p className="text-sm text-[var(--mt-text-muted)]">
          Client review: {APPROVAL_STATUS_LABELS[clientRequest.status]}.
        </p>
      ) : null}
      {internalApproved && !clientReviewEnabled ? (
        <p className="text-sm text-[var(--mt-text-muted)]">
          Gerbang client_review mati di workspace ini (default) — konten tidak diajukan ke klien.
        </p>
      ) : null}

      {requests.length > 0 ? (
        <div>
          <h3 className="text-sm font-semibold">Riwayat request</h3>
          <ul className="mt-2 flex flex-col gap-1 text-sm">
            {requests.map((r) => (
              <li key={r.id}>
                {APPROVAL_STATUS_LABELS[r.status]} •{" "}
                {r.request_type === "client" ? "client review" : "review internal"} • diajukan{" "}
                {new Date(r.submitted_at).toLocaleDateString("id-ID")}
              </li>
            ))}
          </ul>
        </div>
      ) : null}

      {workflow && canManage ? (
        <div>
          <h3 className="text-sm font-semibold">Penugasan workflow default ({workflow.name})</h3>
          <p className="mt-1 text-sm text-[var(--mt-text-muted)]">
            Step default menugaskan role “approver”. Bila workspace belum punya member approver,
            tugaskan step ke role lain atau pengguna eksplisit di sini — tanpa penugasan, request
            tidak pernah bisa diputuskan.
          </p>
          <div className="mt-2 flex flex-col gap-2">
            {workflowSteps.map((s) => (
              <StepAssignmentForm
                key={s.id}
                workspaceId={workspaceId}
                stepId={s.id}
                stepOrder={s.step_order}
                stepType={s.step_type}
                assigneeRole={s.assignee_role}
                assigneeUserId={s.assignee_user_id}
                members={members.map((m) => ({
                  userId: m.userId,
                  displayName: m.displayName,
                  role: m.role,
                }))}
              />
            ))}
          </div>
        </div>
      ) : null}
    </section>
  );
}
