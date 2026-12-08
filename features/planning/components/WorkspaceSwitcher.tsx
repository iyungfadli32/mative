"use client";

import { useRouter, useSearchParams } from "next/navigation";
import type { WorkspaceMembership } from "../types";

/** Pindah workspace: filter terikat workspace direset, filter umum dipertahankan (P2-13). */
export function WorkspaceSwitcher({
  workspaces,
  currentWorkspaceId,
}: {
  workspaces: WorkspaceMembership[];
  currentWorkspaceId: string;
}) {
  const router = useRouter();
  const searchParams = useSearchParams();
  if (workspaces.length <= 1) return null;
  return (
    <label className="flex items-center gap-2 text-sm">
      <span className="text-[var(--mt-text-muted)]">Workspace</span>
      <select
        aria-label="Pindah workspace"
        value={currentWorkspaceId}
        onChange={(e) => {
          const params = new URLSearchParams(searchParams.toString());
          params.set("workspace", e.target.value);
          // Reset filter yang terikat workspace lama (brand, channel, pilar, campaign, owner, detail).
          for (const key of [
            "brandId",
            "channelId",
            "pillarId",
            "campaignId",
            "ownerId",
            "idea",
            "tab",
          ]) {
            params.delete(key);
          }
          router.push(`?${params.toString()}`);
        }}
        className="h-9 rounded-[10px] border border-[var(--mt-border)] bg-[var(--mt-surface)] px-2 text-sm"
      >
        {workspaces.map((w) => (
          <option key={w.workspaceId} value={w.workspaceId}>
            {w.workspaceName} ({w.role})
          </option>
        ))}
      </select>
    </label>
  );
}
