"use client";

import { useActionState, useEffect, useRef, useState } from "react";
import { Input } from "@/components/ui/Input";
import { Button } from "@/components/ui/Button";
import { updateTaskAction, type ProductionActionResult } from "../actions";
import type { Task, TaskPriority } from "../types";
import { DEFAULT_TIMEZONE, utcIsoToDatetimeLocalValue } from "@/lib/time";
import { TASK_PRIORITIES } from "@/lib/validation/schemas";

const PRIORITY_LABELS: Record<TaskPriority, string> = {
  low: "Rendah",
  medium: "Sedang",
  high: "Tinggi",
  urgent: "Mendesak",
};

export type TaskEditMember = {
  userId: string;
  role: string;
  displayName: string;
};

/**
 * Ubah task (Batch S-4, S-4): judul, deskripsi, tenggat, penanggung jawab,
 * dan prioritas. Memakai updateTaskAction; menutup form sesudah simpan
 * berhasil (pola yang sama seperti CommentThread / TaskChecklist).
 */
export function TaskEditForm({
  task,
  workspaceId,
  members,
  timezone = DEFAULT_TIMEZONE,
  canEdit,
}: {
  task: Task;
  workspaceId: string;
  members: TaskEditMember[];
  timezone?: string;
  canEdit: boolean;
}) {
  const [state, formAction, pending] = useActionState(updateTaskAction, {
    ok: false,
    message: "",
  } satisfies ProductionActionResult);
  const [open, setOpen] = useState(false);
  const prevOkRef = useRef(false);
  useEffect(() => {
    if (state.ok && !prevOkRef.current) setOpen(false);
    prevOkRef.current = state.ok;
  }, [state.ok]);
  if (!canEdit) return null;
  return (
    <div className="flex flex-col gap-2">
      <Button type="button" size="sm" variant="ghost" onClick={() => setOpen((v) => !v)}>
        {open ? "Tutup ubah task" : "Ubah task"}
      </Button>
      {open ? (
        <form
          action={formAction}
          className="flex flex-col gap-3 rounded-md border border-[var(--mt-border)] p-3"
        >
          <input type="hidden" name="taskId" value={task.id} />
          <input type="hidden" name="workspaceId" value={workspaceId} />
          <Input
            id={`task-edit-title-${task.id}`}
            name="title"
            label="Judul task"
            defaultValue={task.title}
            required
            maxLength={200}
          />
          <div className="flex flex-col gap-1 text-sm">
            <label htmlFor={`task-edit-description-${task.id}`}>Deskripsi</label>
            <textarea
              id={`task-edit-description-${task.id}`}
              name="description"
              defaultValue={task.description ?? ""}
              maxLength={2000}
              rows={3}
              className="w-full rounded-md border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm"
            />
          </div>
          <Input
            id={`task-edit-due-${task.id}`}
            name="dueAt"
            label="Tenggat"
            type="datetime-local"
            defaultValue={task.due_at ? utcIsoToDatetimeLocalValue(task.due_at, timezone) : ""}
          />
          <div className="flex flex-col gap-1 text-sm">
            <label htmlFor={`task-edit-assignee-${task.id}`}>Penanggung jawab</label>
            <select
              id={`task-edit-assignee-${task.id}`}
              name="assigneeUserId"
              defaultValue={task.assignee_user_id ?? ""}
              className="w-full rounded-md border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm"
            >
              <option value="">Tidak ditugaskan</option>
              {members.map((m) => (
                <option key={m.userId} value={m.userId}>
                  {m.displayName}
                </option>
              ))}
            </select>
          </div>
          <div className="flex flex-col gap-1 text-sm">
            <label htmlFor={`task-edit-priority-${task.id}`}>Prioritas</label>
            <select
              id={`task-edit-priority-${task.id}`}
              name="priority"
              defaultValue={task.priority}
              className="w-full rounded-md border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm"
            >
              {TASK_PRIORITIES.map((p) => (
                <option key={p} value={p}>
                  {PRIORITY_LABELS[p]}
                </option>
              ))}
            </select>
          </div>
          {state.message ? (
            <p role={state.ok ? "status" : "alert"} className="text-sm">
              {state.message}
            </p>
          ) : null}
          <div className="flex gap-2">
            <Button type="submit" size="sm" loading={pending}>
              Simpan perubahan
            </Button>
            <Button type="button" size="sm" variant="secondary" onClick={() => setOpen(false)}>
              Batal
            </Button>
          </div>
        </form>
      ) : null}
    </div>
  );
}
