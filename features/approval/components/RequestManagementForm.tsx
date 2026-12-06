"use client";

import { useActionState, useState } from "react";
import { cancelApprovalRequestAction, remindApprovalRequestAction } from "../actions";

// Batch S-5 (F-06/F-10): aksi manual atas request yang menunggu — ingatkan
// approver step aktif, atau batalkan/tarik request. Tidak ada cron/worker:
// kedua aksi ini hanya berjalan saat diklik di UI.
export function RequestManagementForm({
  requestId,
  workspaceId,
  canCancel,
  canRemind,
}: {
  requestId: string;
  workspaceId: string;
  canCancel: boolean;
  canRemind: boolean;
}) {
  const [cancelState, cancelAction, cancelPending] = useActionState(cancelApprovalRequestAction, {
    ok: false,
    message: "",
  });
  const [remindState, remindAction, remindPending] = useActionState(remindApprovalRequestAction, {
    ok: false,
    message: "",
  });
  const [confirmingCancel, setConfirmingCancel] = useState(false);
  if (!canCancel && !canRemind) return null;
  return (
    <div className="mt-3 flex flex-wrap items-center gap-2">
      {canRemind ? (
        <form action={remindAction}>
          <input type="hidden" name="workspaceId" value={workspaceId} />
          <input type="hidden" name="requestId" value={requestId} />
          <button
            type="submit"
            disabled={remindPending}
            className="rounded-full border border-[var(--mt-border)] px-3 py-1 text-sm font-medium"
          >
            {remindPending ? "Mengirim..." : "Ingatkan approver"}
          </button>
        </form>
      ) : null}
      {canCancel ? (
        confirmingCancel ? (
          <div className="rounded-xl border border-amber-500/40 bg-amber-500/10 p-3">
            <p className="text-sm">Batalkan request approval ini?</p>
            <form action={cancelAction} className="mt-2 flex flex-wrap gap-2">
              <input type="hidden" name="workspaceId" value={workspaceId} />
              <input type="hidden" name="requestId" value={requestId} />
              <button
                type="submit"
                disabled={cancelPending}
                className="rounded-full border border-[var(--mt-border)] px-3 py-1 text-sm font-medium"
              >
                {cancelPending ? "Membatalkan..." : "Ya, batalkan request"}
              </button>
              <button
                type="button"
                onClick={() => setConfirmingCancel(false)}
                className="rounded-full border border-[var(--mt-border)] px-3 py-1 text-sm font-medium"
              >
                Batal
              </button>
            </form>
          </div>
        ) : (
          <button
            type="button"
            onClick={() => setConfirmingCancel(true)}
            className="rounded-full border border-[var(--mt-border)] px-3 py-1 text-sm font-medium"
          >
            Batalkan request
          </button>
        )
      ) : null}
      {remindState.message ? (
        <p role="status" className="text-sm">
          {remindState.message}
        </p>
      ) : null}
      {cancelState.message ? (
        <p role="status" className="text-sm">
          {cancelState.message}
        </p>
      ) : null}
    </div>
  );
}
