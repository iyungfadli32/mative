"use client";

import { useActionState } from "react";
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
        <form
          action={cancelAction}
          onSubmit={(event) => {
            if (!window.confirm("Batalkan request approval ini?")) {
              event.preventDefault();
            }
          }}
        >
          <input type="hidden" name="workspaceId" value={workspaceId} />
          <input type="hidden" name="requestId" value={requestId} />
          <button
            type="submit"
            disabled={cancelPending}
            className="rounded-full border border-[var(--mt-border)] px-3 py-1 text-sm font-medium"
          >
            {cancelPending ? "Membatalkan..." : "Batalkan request"}
          </button>
        </form>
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
