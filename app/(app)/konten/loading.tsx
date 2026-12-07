import { LoadingSkeleton } from "@/components/ui/States";

/**
 * Loading boundary rute konten — T-2.
 * Tampil saat halaman dimuat; kerangka AppShell (layout) tetap tampil.
 */
export default function KontenLoading() {
  return (
    <div className="flex flex-col gap-4">
      {/* Satu pengumuman loading; skeleton dekoratif disembunyikan dari AT (S-9/S-4). */}
      <p role="status" className="sr-only">
        Memuat filter…
      </p>
      <div aria-hidden="true" className="flex flex-col gap-4">
        <LoadingSkeleton lines={2} label="Memuat filter…" />
        <LoadingSkeleton lines={6} label="Memuat daftar konten…" />
      </div>
    </div>
  );
}
