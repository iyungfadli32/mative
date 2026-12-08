"use client";

import { useEffect, useRef } from "react";
import Link from "next/link";

/**
 * Error boundary untuk grup (app) — menggantikan isi <main> bila sebuah
 * halaman aplikasi gagal render, tanpa menjatuhkan sidebar/topbar.
 * Ditambahkan di Phase 9 (9.1 gap a: sebelumnya tidak ada error boundary).
 * (h) R-3: judul difokuskan saat boundary muncul (manajemen fokus) dan
 * tombol setinggi min. 44px (min-h-11).
 */
export default function AppError({
  error,
  reset,
}: {
  error: Error & { digest?: string };
  reset: () => void;
}) {
  const headingRef = useRef<HTMLHeadingElement>(null);
  useEffect(() => {
    headingRef.current?.focus();
  }, []);
  return (
    <div className="rounded-2xl border border-[var(--mt-border)] bg-[var(--mt-surface)] p-6">
      <h1 ref={headingRef} tabIndex={-1} className="text-xl font-bold text-[var(--mt-text)]">
        Terjadi kesalahan
      </h1>
      <p className="mt-2 text-sm text-[var(--mt-text-muted)]">
        Halaman ini gagal dimuat. Coba muat ulang — bila terus gagal, kembali ke Pusat Komando dan
        laporkan masalahnya.
      </p>
      {error.digest ? (
        <p className="mt-2 text-xs text-[var(--mt-text-muted)]">Kode galat: {error.digest}</p>
      ) : null}
      <div className="mt-4 flex gap-2">
        <button
          type="button"
          onClick={() => reset()}
          className="min-h-11 rounded-[10px] bg-[var(--mt-teal-700)] px-4 py-2 text-sm font-medium text-white hover:bg-[var(--mt-teal-600)]"
        >
          Muat ulang halaman
        </button>
        <Link
          href="/dashboard"
          className="inline-flex min-h-11 items-center rounded-[10px] border border-[var(--mt-border)] px-4 py-2 text-sm font-medium text-[var(--mt-text)]"
        >
          Ke Pusat Komando
        </Link>
      </div>
    </div>
  );
}
