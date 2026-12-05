"use client";

import { useActionState } from "react";
import { Button } from "@/components/ui/Button";
import { updateIdeaStatusAction } from "../actions";

// Batch S-3 (S-7): tombol status ide memakai useActionState agar hasil
// (sukses/gagal) terlihat pengguna, bukan hilang diam-diam.
export function IdeaStatusForm({
  ideaId,
  workspaceId,
  status,
  label,
  variant = "ghost",
  size = "sm",
}: {
  ideaId: string;
  workspaceId: string;
  status: string;
  label: string;
  variant?: "ghost" | "secondary";
  size?: "sm" | "md";
}) {
  const [state, formAction] = useActionState(updateIdeaStatusAction, {
    ok: false,
    message: "",
  });
  return (
    <form action={formAction}>
      <input type="hidden" name="ideaId" value={ideaId} />
      <input type="hidden" name="workspaceId" value={workspaceId} />
      <input type="hidden" name="status" value={status} />
      <Button type="submit" variant={variant} size={size}>
        {label}
      </Button>
      {state.message ? (
        <p role={state.ok ? "status" : "alert"} className="text-sm">
          {state.message}
        </p>
      ) : null}
    </form>
  );
}
