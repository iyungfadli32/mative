"use client";

import Link from "next/link";

/** Error boundary segmen (S-11/S-5): mengikuti pola app/error.tsx. */
export default function Error({
  error,
  reset,
}: {
  error: Error & { digest?: string };
  reset: () => void;
}) {
  return (
    <div className="mx-auto max-w-xl p-6">
      <h1 className="text-xl font-bold">Terjadi kesalahan</h1>
      <p className="mt-2 text-sm text-[var(--mt-text-muted)]">
        Halaman ini gagal dimuat. Coba muat ulang — bila terus gagal, kembali ke halaman masuk.
      </p>
      {error.digest ? (
        <p className="mt-2 text-xs text-[var(--mt-text-muted)]">Kode galat: {error.digest}</p>
      ) : null}
      <div className="mt-4 flex gap-2">
        <button
          type="button"
          onClick={() => reset()}
          className="rounded-[10px] bg-[var(--mt-teal-700)] px-4 py-2 text-sm font-medium text-white hover:bg-[var(--mt-teal-600)]"
        >
          Muat ulang halaman
        </button>
        <Link
          href="/masuk"
          className="rounded-[10px] border border-[var(--mt-border)] px-4 py-2 text-sm font-medium"
        >
          Kembali masuk
        </Link>
      </div>
    </div>
  );
}
