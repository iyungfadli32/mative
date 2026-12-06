"use client";

import { useEffect, useState } from "react";
import { countAttentionJobs } from "@/features/publishing/utils";

// Batch S-6 (S-1): badge jumlah job publishing yang perlu perhatian di
// sidebar. Mengambil antrean lewat API (RLS) lalu menghitung dengan helper
// yang sama dengan halaman publishing. Tidak ada cron/worker: badge ini
// hanya terhitung saat sidebar dirender.
export function PublishingAttentionBadge({
  workspaceId,
}: {
  workspaceId: string | null | undefined;
}) {
  const [count, setCount] = useState<number | null>(null);
  useEffect(() => {
    if (!workspaceId) return;
    let cancelled = false;
    fetch(`/api/v1/publishing/jobs?workspace=${workspaceId}`)
      .then((r) => (r.ok ? r.json() : null))
      .then((json) => {
        if (cancelled || !json || !Array.isArray(json.data)) return;
        setCount(countAttentionJobs(json.data));
      })
      .catch(() => undefined);
    return () => {
      cancelled = true;
    };
  }, [workspaceId]);
  if (!count) return null;
  return (
    <span className="ml-auto rounded-full bg-amber-500 px-2 py-0.5 text-[11px] font-semibold text-white">
      {count}
    </span>
  );
}
