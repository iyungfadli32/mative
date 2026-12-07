/**
 * Form pembersihan log AI manual - features/ai/components/AiLogCleanupForm.tsx (S4).
 * Owner/admin saja (halaman hanya me-render untuk canCleanup). Retensi 90 hari
 * TIDAK berjalan otomatis (belum ada scheduled worker - RECORDED DECISION,
 * ADR-0014); operator menjalankan aksi ini secara berkala.
 */
"use client";

import { useActionState } from "react";
import { Button } from "@/components/ui/Button";
import { cleanupAiGenerationsAction } from "../actions";
import type { AiActionResult } from "../types";
import { AI_RETENTION_DAYS } from "../constants";

function ResultMessage({ state }: { state: AiActionResult }) {
  if (!state.message) return null;
  return (
    <p role={state.ok ? "status" : "alert"} className="text-sm">
      {state.message}
    </p>
  );
}

const initialState: AiActionResult = { ok: true, message: "" };

export function AiLogCleanupForm({ workspaceId }: { workspaceId: string }) {
  const [state, formAction] = useActionState(cleanupAiGenerationsAction, initialState);
  return (
    <form action={formAction} className="flex flex-wrap items-center gap-3">
      <input type="hidden" name="workspaceId" value={workspaceId} />
      <Button type="submit">Bersihkan log lama</Button>
      <span className="text-sm text-[var(--mt-text-muted)]">
        Menghapus baris log yang lebih tua dari {AI_RETENTION_DAYS} hari.
      </span>
      <ResultMessage state={state} />
    </form>
  );
}
