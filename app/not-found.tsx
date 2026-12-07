import Link from "next/link";

/** Halaman 404 (S-11/S-5): tautan kontekstual agar pengguna bisa kembali. */
export default function NotFound() {
  return (
    <div className="mx-auto max-w-xl p-6">
      <h1 className="text-xl font-bold">Halaman tidak ditemukan</h1>
      <p className="mt-2 text-sm text-[var(--mt-text-muted)]">
        Halaman yang Anda cari tidak ada atau sudah dipindahkan. Periksa kembali alamatnya, atau
        lanjutkan dari tautan berikut.
      </p>
      <div className="mt-4 flex gap-2">
        <Link
          href="/"
          className="rounded-[10px] bg-[var(--mt-teal-700)] px-4 py-2 text-sm font-medium text-white hover:bg-[var(--mt-teal-600)]"
        >
          Ke beranda
        </Link>
        <Link
          href="/masuk"
          className="rounded-[10px] border border-[var(--mt-border)] px-4 py-2 text-sm font-medium"
        >
          Masuk
        </Link>
        <Link
          href="/dashboard"
          className="rounded-[10px] border border-[var(--mt-border)] px-4 py-2 text-sm font-medium"
        >
          Ke Pusat Komando
        </Link>
      </div>
    </div>
  );
}
