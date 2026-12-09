"use client";

import { useActionState, useEffect } from "react";
import { useToast } from "@/components/ui/Toast";
import { Button } from "@/components/ui/Button";
import { submitForApprovalAction } from "@/features/approval/actions";
import { formatApprovalError } from "@/lib/format-approval-error";

/**
 * Form submit konten untuk review internal (P4-04).
 * Mengajukan versi TERBARU konten (bukan versi lama).
 *
 * ATURAN POLA (pelajaran e2e Phase 3): form ini SENGAJA tetap dirender
 * setelah submit berhasil — pesannya hidup di useActionState. Halaman
 * boleh menampilkan status request aktif di samping form, tapi jangan
 * meng-unmount form ini berdasarkan hasil aksinya sendiri.
 */
export function SubmitForApprovalForm({
  workspaceId,
  contentItemId,
  contentVersionId,
  versionNumber,
}: {
  workspaceId: string;
  contentItemId: string;
  contentVersionId: string;
  versionNumber: number;
}) {
  const [state, formAction, pending] = useActionState(submitForApprovalAction, {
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
    <form action={formAction} className="flex flex-col gap-2">
      <input type="hidden" name="workspaceId" value={workspaceId} />
      <input type="hidden" name="contentItemId" value={contentItemId} />
      <input type="hidden" name="contentVersionId" value={contentVersionId} />
      <Button type="submit" size="sm" loading={pending}>
        Ajukan v{versionNumber} untuk approval
      </Button>
      {/* P0-5: galat TIDAK BOLEH hanya toast (hilang 6 detik) — tampilkan
          juga inline permanen dengan pesan yang sudah dipetakan ke Bahasa
          Indonesia, supaya alasan penolakan tetap terbaca. */}
      {!state.ok && state.message ? (
        <p role="alert" className="text-sm text-red-600">
          {formatApprovalError(state.message)}
        </p>
      ) : null}
    </form>
  );
}
