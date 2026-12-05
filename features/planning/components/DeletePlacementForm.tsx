"use client";

import { useActionState, useState } from "react";
import { Button } from "@/components/ui/Button";
import { deletePlacementAction } from "../actions";

// Batch S-3 (S-7): hapus placement kini dua langkah -- tombol "Lepas
// placement ini" membuka konfirmasi di halaman (bukan submit langsung),
// dan hasil aksi (sukses/gagal) ditampilkan sebagai pesan di bawah tombol.
export function DeletePlacementForm({
  placementId,
  workspaceId,
}: {
  placementId: string;
  workspaceId: string;
}) {
  const [state, formAction] = useActionState(deletePlacementAction, {
    ok: false,
    message: "",
  });
  const [confirming, setConfirming] = useState(false);
  return (
    <div>
      {!confirming ? (
        <Button type="button" size="sm" variant="ghost" onClick={() => setConfirming(true)}>
          Lepas placement ini
        </Button>
      ) : (
        <div className="rounded-xl border border-amber-500/40 bg-amber-500/10 p-3">
          <p className="text-sm">Lepas placement ini? Tindakan ini tidak bisa dibatalkan.</p>
          <form action={formAction} className="mt-2 flex flex-wrap gap-2">
            <input type="hidden" name="placementId" value={placementId} />
            <input type="hidden" name="workspaceId" value={workspaceId} />
            <Button type="submit" size="sm" variant="ghost">
              Ya, lepas placement
            </Button>
            <Button
              type="button"
              size="sm"
              variant="secondary"
              onClick={() => setConfirming(false)}
            >
              Batal
            </Button>
          </form>
        </div>
      )}
      {state.message ? (
        <p role={state.ok ? "status" : "alert"} className="text-sm">
          {state.message}
        </p>
      ) : null}
    </div>
  );
}
