"use client";

import { useActionState, useState } from "react";
import { Button } from "@/components/ui/Button";
import { assignWorkflowStepAction } from "@/features/approval/actions";
import { APPROVAL_ROLES } from "@/lib/validation/schemas";

/**
 * Form penugasan satu step workflow (P4-08).
 * Workflow default menugaskan role 'approver'; workspace baru belum punya
 * member approver, sehingga request default tidak pernah bisa diputuskan
 * sebelum step ini ditugaskan ke role lain atau pengguna eksplisit.
 * Minimal satu terisi (role ATAU pengguna); bila keduanya terisi, salah
 * satu yang cocok sudah cukup (ADR-0010 §6).
 * Form tetap mounted setelah aksi (pelajaran e2e Phase 3).
 */
export function StepAssignmentForm({
  workspaceId,
  stepId,
  stepOrder,
  stepType,
  assigneeRole,
  assigneeUserId,
  members,
}: {
  workspaceId: string;
  stepId: string;
  stepOrder: number;
  stepType: string;
  assigneeRole: string | null;
  assigneeUserId: string | null;
  members: { userId: string; displayName: string; role: string }[];
}) {
  const [state, formAction, pending] = useActionState(assignWorkflowStepAction, {
    ok: false,
    message: "",
  });
  // P1-13: select TERKONTROL + selaras dengan prop server (pola
  // "adjusting state during render" yang dipakai ScriptEditor/BriefEditor).
  // defaultValue (uncontrolled) membuat select tetap menampilkan nilai lama
  // sesudah revalidasi — basi. Bila simpan GAGAL, kembalikan ke nilai server
  // (perilaku revert yang benar di BT-6b(a)); bila berhasil, revalidasi
  // mengubah prop dan select mengikuti nilai server yang baru.
  const [roleValue, setRoleValue] = useState(assigneeRole ?? "");
  const [userValue, setUserValue] = useState(assigneeUserId ?? "");
  const [prevRole, setPrevRole] = useState(assigneeRole);
  const [prevUser, setPrevUser] = useState(assigneeUserId);
  const [prevActionState, setPrevActionState] = useState(state);
  if (prevRole !== assigneeRole) {
    setPrevRole(assigneeRole);
    setRoleValue(assigneeRole ?? "");
  }
  if (prevUser !== assigneeUserId) {
    setPrevUser(assigneeUserId);
    setUserValue(assigneeUserId ?? "");
  }
  if (prevActionState !== state) {
    setPrevActionState(state);
    if (!state.ok && state.message) {
      setRoleValue(assigneeRole ?? "");
      setUserValue(assigneeUserId ?? "");
    }
  }
  return (
    <form
      action={formAction}
      className="flex flex-col gap-2 rounded-xl border border-[var(--mt-border)] bg-[var(--mt-canvas)] p-3"
    >
      <input type="hidden" name="workspaceId" value={workspaceId} />
      <input type="hidden" name="stepId" value={stepId} />
      <p className="text-sm font-medium">
        Step {stepOrder} ({stepType === "parallel" ? "paralel" : "sekuensial"})
      </p>
      <label className="flex flex-col gap-1 text-sm">
        Tugaskan ke role
        <select
          name="assigneeRole"
          value={roleValue}
          onChange={(e) => setRoleValue(e.target.value)}
          className="h-9 rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 text-sm"
        >
          <option value="">— Tidak ditugaskan ke role —</option>
          {APPROVAL_ROLES.map((r) => (
            <option key={r} value={r}>
              {r}
            </option>
          ))}
        </select>
      </label>
      <label className="flex flex-col gap-1 text-sm">
        atau ke pengguna eksplisit
        <select
          name="assigneeUserId"
          value={userValue}
          onChange={(e) => setUserValue(e.target.value)}
          className="h-9 rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 text-sm"
        >
          <option value="">— Tidak ditugaskan ke pengguna —</option>
          {members.map((m) => (
            <option key={m.userId} value={m.userId}>
              {m.displayName} ({m.role})
            </option>
          ))}
        </select>
      </label>
      <div className="flex items-center gap-2">
        <Button type="submit" size="sm" loading={pending}>
          Simpan penugasan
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
