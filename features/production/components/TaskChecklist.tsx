"use client";

import { useActionState, useEffect, useRef, useState } from "react";
import { Input } from "@/components/ui/Input";
import { Button } from "@/components/ui/Button";
import {
  addChecklistItemAction,
  deleteChecklistItemAction,
  toggleChecklistItemAction,
  updateChecklistItemAction,
  type ProductionActionResult,
} from "../actions";
import type { TaskChecklistItem } from "../types";

/**
 * Checklist task (P3-06). Menandai selesai mengisi completed_by/at;
 * membuka lagi mengosongkannya (RPC tidak dipakai — update langsung
 * dengan RLS; hanya assignee / peran penuh yang lolos).
 * Batch S-4 (S-4): judul item bisa diubah (input inline) dan item bisa
 * dihapus (konfirmasi inline).
 */
export function TaskChecklist({
  taskId,
  workspaceId,
  items,
  canEdit,
}: {
  taskId: string;
  workspaceId: string;
  items: TaskChecklistItem[];
  canEdit: boolean;
}) {
  const [addState, addAction, addPending] = useActionState(addChecklistItemAction, {
    ok: false,
    message: "",
  } satisfies ProductionActionResult);
  const [, toggleAction, togglePending] = useActionState(toggleChecklistItemAction, {
    ok: false,
    message: "",
  } satisfies ProductionActionResult);
  const [updateState, updateAction, updatePending] = useActionState(updateChecklistItemAction, {
    ok: false,
    message: "",
  } satisfies ProductionActionResult);
  const [deleteState, deleteAction, deletePending] = useActionState(deleteChecklistItemAction, {
    ok: false,
    message: "",
  } satisfies ProductionActionResult);
  // Item yang sedang diedit judulnya (input inline) / dikonfirmasi hapusnya.
  const [editingId, setEditingId] = useState<string | null>(null);
  const [confirmingDeleteId, setConfirmingDeleteId] = useState<string | null>(null);
  // Tutup form ubah / konfirmasi hapus sesudah aksi berhasil. State dari
  // useActionState bersifat stale di closure handler form, jadi pakai efek
  // (pola yang sama seperti CommentThread).
  const prevUpdateOkRef = useRef(false);
  useEffect(() => {
    if (updateState.ok && !prevUpdateOkRef.current) setEditingId(null);
    prevUpdateOkRef.current = updateState.ok;
  }, [updateState.ok]);
  const prevDeleteOkRef = useRef(false);
  useEffect(() => {
    if (deleteState.ok && !prevDeleteOkRef.current) setConfirmingDeleteId(null);
    prevDeleteOkRef.current = deleteState.ok;
  }, [deleteState.ok]);
  const done = items.filter((i) => i.is_done).length;
  return (
    <div className="flex flex-col gap-3">
      <p className="text-sm text-[var(--mt-text-muted)]">
        Checklist: {done}/{items.length} selesai
      </p>
      {items.length === 0 ? (
        <p className="text-sm text-[var(--mt-text-muted)]">Belum ada item checklist.</p>
      ) : (
        <ul className="flex flex-col gap-2">
          {items.map((item) => (
            <li key={item.id} className="flex flex-col gap-2 text-sm">
              <div className="flex items-center gap-2">
                {canEdit ? (
                  <form action={toggleAction}>
                    <input type="hidden" name="checklistItemId" value={item.id} />
                    <input type="hidden" name="taskId" value={taskId} />
                    <input type="hidden" name="workspaceId" value={workspaceId} />
                    <input type="hidden" name="isDone" value={String(!item.is_done)} />
                    <button
                      type="submit"
                      disabled={togglePending}
                      aria-label={
                        item.is_done ? `Buka lagi: ${item.title}` : `Tandai selesai: ${item.title}`
                      }
                      className="flex h-6 w-6 items-center justify-center rounded-md border border-[var(--mt-border)] text-base leading-none"
                    >
                      {item.is_done ? "✓" : ""}
                    </button>
                  </form>
                ) : (
                  <span
                    aria-hidden="true"
                    className="flex h-6 w-6 items-center justify-center rounded-md border border-[var(--mt-border)] text-base leading-none"
                  >
                    {item.is_done ? "✓" : ""}
                  </span>
                )}
                {editingId === item.id ? (
                  <form action={updateAction} className="flex flex-1 items-end gap-2">
                    <input type="hidden" name="checklistItemId" value={item.id} />
                    <input type="hidden" name="taskId" value={taskId} />
                    <input type="hidden" name="workspaceId" value={workspaceId} />
                    <div className="min-w-0 flex-1">
                      <Input
                        id={`checklist-edit-${item.id}`}
                        name="title"
                        label="Judul item"
                        defaultValue={item.title}
                        required
                        maxLength={200}
                      />
                    </div>
                    <Button type="submit" size="sm" loading={updatePending}>
                      Simpan
                    </Button>
                    <Button
                      type="button"
                      size="sm"
                      variant="secondary"
                      onClick={() => setEditingId(null)}
                    >
                      Batal
                    </Button>
                  </form>
                ) : (
                  <span className={item.is_done ? "text-[var(--mt-text-muted)] line-through" : ""}>
                    {item.title}
                  </span>
                )}
                {canEdit && editingId !== item.id ? (
                  <span className="ml-auto flex shrink-0 gap-1">
                    <Button
                      type="button"
                      size="sm"
                      variant="ghost"
                      onClick={() => {
                        setEditingId(item.id);
                        setConfirmingDeleteId(null);
                      }}
                    >
                      Ubah
                    </Button>
                    <Button
                      type="button"
                      size="sm"
                      variant="ghost"
                      onClick={() => {
                        setConfirmingDeleteId(item.id);
                        setEditingId(null);
                      }}
                    >
                      Hapus
                    </Button>
                  </span>
                ) : null}
              </div>
              {confirmingDeleteId === item.id ? (
                <div className="rounded-md border border-[var(--mt-border)] p-2">
                  <p>Hapus item &ldquo;{item.title}&rdquo;?</p>
                  <div className="mt-2 flex gap-2">
                    <form action={deleteAction}>
                      <input type="hidden" name="checklistItemId" value={item.id} />
                      <input type="hidden" name="taskId" value={taskId} />
                      <input type="hidden" name="workspaceId" value={workspaceId} />
                      <Button type="submit" size="sm" loading={deletePending}>
                        Ya, hapus
                      </Button>
                    </form>
                    <Button
                      type="button"
                      size="sm"
                      variant="secondary"
                      onClick={() => setConfirmingDeleteId(null)}
                    >
                      Batal
                    </Button>
                  </div>
                </div>
              ) : null}
            </li>
          ))}
        </ul>
      )}
      {updateState.message ? (
        <p role={updateState.ok ? "status" : "alert"} className="text-sm">
          {updateState.message}
        </p>
      ) : null}
      {deleteState.message ? (
        <p role={deleteState.ok ? "status" : "alert"} className="text-sm">
          {deleteState.message}
        </p>
      ) : null}
      {addState.message ? (
        <p role={addState.ok ? "status" : "alert"} className="text-sm">
          {addState.message}
        </p>
      ) : null}
      {canEdit ? (
        <form action={addAction} className="flex items-end gap-2">
          <input type="hidden" name="taskId" value={taskId} />
          <input type="hidden" name="workspaceId" value={workspaceId} />
          <Input
            id={`checklist-add-${taskId}`}
            name="title"
            label="Tambah item checklist"
            required
            maxLength={200}
          />
          <Button type="submit" size="sm" loading={addPending}>
            Tambah item
          </Button>
        </form>
      ) : null}
    </div>
  );
}
