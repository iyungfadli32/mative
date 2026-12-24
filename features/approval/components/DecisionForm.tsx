"use client";

import { useActionState, useEffect } from "react";
import { useToast } from "@/components/ui/Toast";
import { Button } from "@/components/ui/Button";
import { decideApprovalAction } from "@/features/approval/actions";
import { APPROVAL_DECISION_LABELS, APPROVAL_STATUS_LABELS } from "@/features/approval/constants";
import type { ApprovalDecisionKind } from "@/features/approval/types";

/** Keputusan terakhir yang sudah tercatat di server (untuk konfirmasi persisten). */
export interface RecordedDecision {
  decision: ApprovalDecisionKind;
  approverName: string;
  createdAt: string;
  comment: string | null;
}

/**
 * Form keputusan approval (P4-04): setujui / minta revisi / tolak.
 * Minta revisi dan tolak WAJIB komentar (ditegakkan server via Zod + RPC).
 *
 * ATURAN POLA (pelajaran e2e Phase 3): form ini SENGAJA tetap dirender
 * setelah keputusan tercatat — pesannya hidup di useActionState, dan
 * unmount akan menghapus pesan sukses sebelum sempat dibaca. Jangan
 * sembunyikan form ini berdasarkan hasil aksinya sendiri.
 */
export function DecisionForm({
  requestId,
  workspaceId,
  disabled,
  lastDecision,
}: {
  requestId: string;
  workspaceId: string;
  disabled?: boolean;
  lastDecision?: RecordedDecision | null;
}) {
  const [state, formAction, pending] = useActionState(decideApprovalAction, {
    ok: false,
    message: "",
  });
  const toast = useToast();
  useEffect(() => {
    if (!state.message) return;
    if (state.ok) {
      toast.success(state.message);
    } else {
      toast.error(state.message);
    }
  }, [state, toast]);

  return (
    <form
      action={formAction}
      className="mt-3 flex flex-col gap-2 rounded-xl border border-[var(--mt-border)] bg-[var(--mt-canvas)] p-3"
    >
      <input type="hidden" name="requestId" value={requestId} />
      <input type="hidden" name="workspaceId" value={workspaceId} />
      <fieldset className="flex flex-wrap gap-2" disabled={disabled || pending}>
        <legend className="text-sm font-medium">Keputusan Anda</legend>
        {(["approved", "changes_requested", "rejected"] as const).map((d: ApprovalDecisionKind) => (
          <label
            key={d}
            className="inline-flex cursor-pointer items-center gap-1 rounded-full border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-1 text-sm"
          >
            <input
              type="radio"
              name="decision"
              value={d}
              required
              defaultChecked={d === "approved"}
            />
            {APPROVAL_DECISION_LABELS[d]}
          </label>
        ))}
      </fieldset>
      <label className="flex flex-col gap-1 text-sm font-medium">
        Komentar (wajib bila minta revisi / tolak)
        <textarea
          name="comment"
          rows={2}
          placeholder="Tulis alasan revisi atau penolakan di sini…"
          className="rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm font-normal"
        />
      </label>
      <div className="flex items-center gap-2">
        <Button type="submit" size="sm" loading={pending} disabled={disabled}>
          Kirim keputusan
        </Button>
      </div>
      {/* P1-18: hasil keputusan TIDAK BOLEH hanya toast (toast terbukti
          hanya muncul 1 dari 5 kali — balapan render/remount sesudah
          revalidasi). Pesan inline persisten di bawah tombol: hasil aksi
          barusan (useActionState) didahulukan; sesudah reload, keputusan
          terakhir dari server (lastDecision) yang tampil, jadi konfirmasi
          tetap terbaca kapan pun halaman dibuka lagi. */}
      {state.message ? (
        <p
          role={state.ok ? "status" : "alert"}
          className={state.ok ? "text-sm text-teal-800" : "text-sm text-red-600"}
        >
          {state.message}
        </p>
      ) : lastDecision ? (
        <p role="status" className="text-sm text-teal-800">
          Keputusan tercatat: {APPROVAL_STATUS_LABELS[lastDecision.decision]} oleh{" "}
          {lastDecision.approverName} • {new Date(lastDecision.createdAt).toLocaleString("id-ID")}
          {lastDecision.comment ? ` — “${lastDecision.comment}”` : ""}
        </p>
      ) : null}
      <p className="text-xs text-[var(--mt-text-muted)]">
        Keputusan tercatat permanen (append-only) dan tidak bisa diubah atau dihapus.
      </p>
    </form>
  );
}
