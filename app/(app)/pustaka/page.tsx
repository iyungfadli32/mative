import Link from "next/link";
import { getSupabaseServerClient } from "@/lib/supabase/server";
import { PlanningShell } from "@/features/planning/components/PlanningShell";
import { EmptyState } from "@/components/ui/States";
import { PRODUCTION_TABLES_UNAVAILABLE_ID } from "@/features/production/constants";
import { sweepStaleAssetUploadsAction } from "@/features/production/actions";
import {
  getAssetSignedUrl,
  listAssetVersionsByAssetIds,
  listAssets,
  parseAssetSort,
} from "@/features/production/queries";
import type { AssetSort } from "@/features/production/queries";
import { AssetCard } from "@/features/production/components/AssetCard";
import { AssetUploadForm } from "@/features/production/components/AssetUploadForm";
import { can } from "@/lib/permissions";
import type { WorkspaceRole } from "@/lib/permissions";
import { listWorkspaceMembers } from "@/features/planning/queries";

/**
 * Pustaka Aset (P3-07): aset privat per workspace — unggah, pratinjau
 * lewat signed URL 1 jam, hapus (hanya bila tidak ada lampiran).
 * Tanpa pemindaian virus di MVP.
 */
export default async function PustakaPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const sp = await searchParams;
  const workspaceParam = typeof sp.workspace === "string" ? sp.workspace : undefined;
  // Batch S-4 (S-5): filter/paginasi server — q (cari nama), jenis, status, halaman; sort server — urut (R-1 b R-3).
  const q = typeof sp.q === "string" ? sp.q : undefined;
  const jenis = typeof sp.jenis === "string" ? sp.jenis : undefined;
  const status = typeof sp.status === "string" ? sp.status : undefined;
  const urut = parseAssetSort(sp.urut);
  const halamanRaw = typeof sp.halaman === "string" ? Number.parseInt(sp.halaman, 10) : NaN;
  const halaman = Number.isFinite(halamanRaw) && halamanRaw > 0 ? halamanRaw : 1;
  return (
    <PlanningShell
      requestedWorkspaceId={workspaceParam}
      title="Pustaka"
      description="Aset privat workspace: gambar, video, dan PDF untuk dipakai di konten."
    >
      {(ctx) => (
        <PustakaContent
          workspaceId={ctx.workspace.workspaceId}
          role={ctx.role as WorkspaceRole}
          workspaceParam={workspaceParam}
          q={q}
          jenis={jenis}
          status={status}
          halaman={halaman}
          urut={urut}
        />
      )}
    </PlanningShell>
  );
}

async function PustakaContent({
  workspaceId,
  role,
  workspaceParam,
  q,
  jenis,
  status,
  halaman,
  urut,
}: {
  workspaceId: string;
  role: WorkspaceRole;
  workspaceParam?: string;
  q?: string;
  jenis?: string;
  status?: string;
  halaman?: number;
  urut?: AssetSort;
}) {
  const supabase = await getSupabaseServerClient();
  if (!supabase) return <p className="text-sm">Supabase belum dikonfigurasi.</p>;
  // Perbaikan (c) T-1: penyapu berkala -- setiap kali Pustaka dibuka,
  // unggahan uploading yang lebih tua dari 60 menit ditandai gagal dan
  // objek Storage yatimnya ikut dihapus. Gagal menyapu tidak menghalangi
  // halaman (daftar aset tetap ditampilkan apa adanya).
  try {
    await sweepStaleAssetUploadsAction({ workspaceId, olderThanMinutes: 60 });
  } catch {
    // Abaikan: penyapu tidak boleh merusak halaman Pustaka.
  }
  const canUpload = can(role, "upload_assets");
  const canDelete = ["owner", "admin", "manager"].includes(role);
  // Batch S-4 (S-5): paginasi server (50 per halaman) + filter pencarian/jenis/status.
  const page = Math.max(1, halaman ?? 1);
  const limit = 50;
  const offset = (page - 1) * limit;
  const assets = await listAssets(supabase, workspaceId, {
    limit,
    offset,
    search: q,
    kind: jenis,
    status,
    sort: urut,
  });
  const total = assets.total ?? assets.data.length;
  const totalPages = Math.max(1, Math.ceil(total / limit));
  const from = total === 0 ? 0 : offset + 1;
  const to = Math.min(offset + assets.data.length, total);
  const pageHref = (targetPage: number) => {
    const params = new URLSearchParams();
    if (workspaceParam) params.set("workspace", workspaceParam);
    if (q) params.set("q", q);
    if (jenis) params.set("jenis", jenis);
    if (status) params.set("status", status);
    if (urut && urut !== "terbaru") params.set("urut", urut);
    params.set("halaman", String(targetPage));
    return `/pustaka?${params.toString()}`;
  };
  const versionsByAsset = await listAssetVersionsByAssetIds(
    supabase,
    assets.data.map((asset) => asset.id),
  );
  const members = await listWorkspaceMembers(supabase, workspaceId);
  const names = new Map(members.map((m) => [m.userId, m.displayName]));
  // R-1 (b R-3): signed URL diambil paralel — loop berurutan membuat halaman
  // lambat sebanding jumlah aset siap (satu round-trip Storage per aset).
  const signedUrls = new Map<string, string | null>(
    await Promise.all(
      assets.data.map(async (asset): Promise<[string, string | null]> => [
        asset.id,
        asset.processing_status === "ready"
          ? await getAssetSignedUrl(supabase, asset.object_key)
          : null,
      ]),
    ),
  );
  return (
    <div className="flex flex-col gap-6">
      {assets.unavailable ? (
        <div
          role="alert"
          className="rounded-2xl border border-[var(--mt-amber-500)] bg-[var(--mt-surface)] p-4 text-sm"
        >
          ⚠️ {PRODUCTION_TABLES_UNAVAILABLE_ID}
        </div>
      ) : null}

      {canUpload ? (
        <section className="rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-4">
          <h2 className="font-semibold">Unggah aset baru</h2>
          <div className="mt-3 max-w-xl">
            <AssetUploadForm workspaceId={workspaceId} />
          </div>
        </section>
      ) : (
        <p className="text-sm text-[var(--mt-text-muted)]">
          Peran Anda tidak boleh mengunggah aset.
        </p>
      )}

      <section>
        <h2 className="font-semibold">Aset ({total})</h2>
        <form
          method="get"
          className="mt-3 flex flex-wrap items-end gap-3 rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-4"
        >
          {workspaceParam ? <input type="hidden" name="workspace" value={workspaceParam} /> : null}
          <label className="flex flex-col gap-1 text-sm">
            Cari nama aset
            <input
              type="search"
              name="q"
              defaultValue={q ?? ""}
              placeholder="Cari nama file…"
              className="rounded-md border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm"
            />
          </label>
          <label className="flex flex-col gap-1 text-sm">
            Jenis
            <select
              name="jenis"
              defaultValue={jenis ?? ""}
              className="rounded-md border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm"
            >
              <option value="">Semua jenis</option>
              <option value="image">Gambar</option>
              <option value="video">Video</option>
              <option value="pdf">PDF</option>
            </select>
          </label>
          <label className="flex flex-col gap-1 text-sm">
            Status
            <select
              name="status"
              defaultValue={status ?? ""}
              className="rounded-md border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm"
            >
              <option value="">Semua status</option>
              <option value="uploading">Mengunggah</option>
              <option value="ready">Siap</option>
              <option value="failed">Gagal</option>
            </select>
          </label>
          <label className="flex flex-col gap-1 text-sm">
            Urutkan
            <select
              name="urut"
              defaultValue={urut}
              className="rounded-md border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm"
            >
              <option value="terbaru">Terbaru</option>
              <option value="terlama">Terlama</option>
              <option value="nama-az">Nama (A-Z)</option>
              <option value="nama-za">Nama (Z-A)</option>
            </select>
          </label>
          <button
            type="submit"
            className="rounded-md border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 text-sm font-semibold"
          >
            Terapkan filter
          </button>
        </form>
        <p role="status" className="mt-3 text-sm text-[var(--mt-text-muted)]">
          Menampilkan {from}–{to} dari {total} aset
        </p>
        {assets.data.length === 0 && !assets.unavailable ? (
          <div className="mt-3">
            <EmptyState
              title="Belum ada aset"
              description="Unggah gambar, video, atau PDF — aset bisa dilampirkan ke konten dari tab Media di editor konten."
              icon="🖼️"
            />
          </div>
        ) : (
          <ul className="mt-3 grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
            {assets.data.map((asset) => (
              <AssetCard
                key={asset.id}
                asset={asset}
                signedUrl={signedUrls.get(asset.id) ?? null}
                uploaderName={asset.uploaded_by ? (names.get(asset.uploaded_by) ?? null) : null}
                canDelete={canDelete}
                workspaceId={workspaceId}
                versions={versionsByAsset.get(asset.id) ?? []}
                canUpload={canUpload}
              />
            ))}
          </ul>
        )}
        <div className="mt-4 flex items-center gap-2 text-sm">
          {page > 1 ? (
            <Link
              href={pageHref(page - 1)}
              className="rounded-md border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 font-semibold"
            >
              ← Sebelumnya
            </Link>
          ) : null}
          {page < totalPages ? (
            <Link
              href={pageHref(page + 1)}
              className="rounded-md border border-[var(--mt-border)] bg-[var(--mt-surface)] px-3 py-2 font-semibold"
            >
              Berikutnya →
            </Link>
          ) : null}
          <span className="text-[var(--mt-text-muted)]">
            Halaman {page} dari {totalPages}
          </span>
        </div>
      </section>
    </div>
  );
}
