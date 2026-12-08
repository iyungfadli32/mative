"use client";

import { useActionState, useState } from "react";
import { Button } from "@/components/ui/Button";
import { updateApprovalSettingsAction } from "@/features/approval/actions";
import { DEFAULT_CRITICAL_FIELDS } from "@/features/approval/constants";

/**
 * Form pengaturan approval workspace (P4-10). Hanya owner/admin/manager
 * (dirender kondisional oleh halaman). Gerbang client_review default MATI;
 * komentar klien default TIDAK BOLEH (Keputusan #12).
 * Form tetap mounted setelah aksi (pelajaran e2e Phase 3).
 */
export function ApprovalSettingsForm({
  workspaceId,
  clientReviewEnabled,
  activeClientRequests,
  clientCanComment,
  allowSelfApproval,
  criticalFields,
}: {
  workspaceId: string;
  clientReviewEnabled: boolean;
  activeClientRequests: number;
  clientCanComment: boolean;
  allowSelfApproval: boolean;
  criticalFields: string[];
}) {
  const [state, formAction, pending] = useActionState(updateApprovalSettingsAction, {
    ok: false,
    message: "",
  });
  const [selectedFields, setSelectedFields] = useState<string[]>(criticalFields);
  const criticalFieldsChanged =
    [...selectedFields].sort().join(",") !== [...criticalFields].sort().join(",");
  const unknownFields = criticalFields.filter(
    (field) => !(DEFAULT_CRITICAL_FIELDS as readonly string[]).includes(field),
  );
  const clientReviewLocked = clientReviewEnabled && activeClientRequests > 0;
  return (
    <form
      action={formAction}
      className="flex flex-col gap-3 rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-4"
    >
      <input type="hidden" name="workspaceId" value={workspaceId} />
      <h2 className="font-semibold">Pengaturan approval workspace</h2>
      <label className="flex flex-col gap-1 text-sm font-medium">
        Gerbang client_review
        <span className="text-xs font-normal text-[var(--mt-text-muted)]">
          Klien meninjau SETELAH review internal disetujui. Default: mati.
        </span>
        <select
          name="clientReviewEnabled"
          defaultValue={clientReviewEnabled ? "true" : "false"}
          disabled={clientReviewLocked}
          className="h-9 rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 text-sm font-normal"
        >
          <option value="true">Aktif</option>
          <option value="false">Mati</option>
        </select>
        {clientReviewLocked ? (
          <span className="text-xs font-normal text-[var(--mt-text-muted)]">
            Tidak bisa dimatikan: ada {activeClientRequests} request klien yang masih aktif.
            Selesaikan atau batalkan dulu — pembatalan akan memberi tahu pengaju.
          </span>
        ) : null}
      </label>
      <label className="flex flex-col gap-1 text-sm font-medium">
        Komentar klien di portal
        <span className="text-xs font-normal text-[var(--mt-text-muted)]">
          Default: tidak boleh (Keputusan #12).
        </span>
        <select
          name="clientCanComment"
          defaultValue={clientCanComment ? "true" : "false"}
          className="h-9 rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 text-sm font-normal"
        >
          <option value="true">Diizinkan</option>
          <option value="false">Tidak diizinkan</option>
        </select>
      </label>
      <label className="flex flex-col gap-1 text-sm font-medium">
        Self-approval (pengaju memutuskan request sendiri)
        <span className="text-xs font-normal text-[var(--mt-text-muted)]">
          Default: mati (pemisahan tugas). Aktifkan hanya untuk workspace satu orang supaya pengaju
          bisa menyetujui request-nya sendiri.
        </span>
        <select
          name="allowSelfApproval"
          defaultValue={allowSelfApproval ? "true" : "false"}
          className="h-9 rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 text-sm font-normal"
        >
          <option value="true">Diizinkan</option>
          <option value="false">Tidak diizinkan</option>
        </select>
      </label>
      <fieldset className="flex flex-col gap-1 text-sm font-medium">
        <legend>Field kritis (perubahan sesudah approval memicu persetujuan ulang)</legend>
        <span className="text-xs font-normal text-[var(--mt-text-muted)]">
          Hanya field di daftar ini yang memicu persetujuan ulang bila diubah sesudah approval.
          Pilih minimal satu.
        </span>
        <div className="flex flex-wrap gap-2">
          {DEFAULT_CRITICAL_FIELDS.map((field) => (
            <label
              key={field}
              className="flex items-center gap-1 rounded-full border border-[var(--mt-border)] px-3 py-1 text-sm font-normal"
            >
              <input
                type="checkbox"
                name="criticalFields"
                value={field}
                checked={selectedFields.includes(field)}
                onChange={(event) => {
                  setSelectedFields((prev) =>
                    event.target.checked ? [...prev, field] : prev.filter((item) => item !== field),
                  );
                }}
              />
              {field}
            </label>
          ))}
        </div>
        {unknownFields.length > 0 ? (
          <p role="alert" className="text-xs font-normal text-[var(--mt-text-muted)]">
            Nilai tersimpan di luar allowlist ({unknownFields.join(", ")}) akan dihapus saat
            pengaturan disimpan.
          </p>
        ) : null}
        {criticalFieldsChanged ? (
          <p role="alert" className="text-xs font-normal">
            Perhatian: mengubah daftar field kritis memengaruhi reapproval. Perubahan pada field
            yang dihapus dari daftar tidak lagi memicu persetujuan ulang, dan perubahan pada field
            yang baru ditambahkan akan memicu persetujuan ulang.
          </p>
        ) : null}
      </fieldset>
      <div className="flex items-center gap-2">
        <Button type="submit" size="sm" loading={pending}>
          Simpan pengaturan
        </Button>
        {state.message ? (
          <span
            role={state.ok ? "status" : "alert"}
            className={state.ok ? "text-xs text-teal-800" : "text-xs text-[var(--mt-rose-700)]"}
          >
            {state.message}
          </span>
        ) : null}
      </div>
    </form>
  );
}
