/**
 * Pesan aksi aset (pure — tanpa I/O, diuji Vitest).
 * Dipisah dari actions.ts supaya bisa diuji tanpa memuat modul server
 * (next/cache, Supabase).
 */

/**
 * Pesan penolakan hapus aset yang dipakai sebagai logo brand (P1-17).
 * Template literal — bentuk lama memakai string kutip-tunggal sehingga UI
 * menampilkan kode mentah `" + logoUse.data.name + "` alih-alih nama brand
 * sebenarnya (BT-5a).
 */
export function logoInUseMessage(brandName: string): string {
  return `Aset dipakai sebagai logo brand "${brandName}" — ganti logo dulu sebelum menghapus.`;
}
