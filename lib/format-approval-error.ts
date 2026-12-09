/**
 * Pemetaan pesan galat submit approval ke Bahasa Indonesia — lib/format-approval-error.ts (P0-5).
 * Pesan dari RPC/action umumnya sudah Bahasa Indonesia dan diteruskan apa
 * adanya; pemeta ini hanya menangani sisa pesan teknis/Inggris yang masih
 * bisa lolos (mis. dari PostgREST/validasi) supaya UI tidak pernah
 * menampilkan pesan database mentah. Pesan yang tidak dikenal kembali ke
 * pesan umum yang aman, bukan pesan mentah.
 */
const KNOWN_MESSAGES: Array<{ pattern: RegExp; message: string }> = [
  {
    pattern: /duplicate|already exists|23505/i,
    message: "Sudah ada request approval aktif untuk versi ini.",
  },
  {
    pattern: /not found|tidak ditemukan|PGRST116/i,
    message: "Konten atau versi yang diajukan tidak ditemukan.",
  },
  {
    pattern: /permission|forbidden|not allowed|tidak boleh/i,
    message: "Peran Anda tidak boleh mengajukan konten untuk approval.",
  },
  {
    pattern: /invalid.*state|state.*transition|status.*tidak/i,
    message: "Konten tidak dalam status yang bisa diajukan untuk approval.",
  },
  {
    pattern: /version.*stale|versi.*basi|not.*latest|bukan.*terbaru/i,
    message: "Versi yang diajukan sudah basi — ajukan versi terbaru.",
  },
  {
    pattern: /unauthorized|harus masuk|not authenticated|JWT/i,
    message: "Anda harus masuk dulu.",
  },
  {
    pattern: /tabel belum tersedia|tables? unavailable|42P01|PGRST205/i,
    message: "Tabel approval belum tersedia — migrasi database belum diterapkan.",
  },
];

export function formatApprovalError(message: string | null | undefined): string {
  const raw = (message ?? "").trim();
  if (!raw) return "Gagal mengajukan approval.";
  for (const { pattern, message: mapped } of KNOWN_MESSAGES) {
    if (pattern.test(raw)) return mapped;
  }
  // Pesan sudah Bahasa Indonesia (dari RPC/action) diteruskan apa adanya;
  // pesan teknis lain disamarkan ke pesan umum (S-4: jangan bocorkan
  // pesan database mentah ke UI).
  if (/^[A-Za-zÀ-ÿ0-9 ,.'":;()\-–—%]+$/.test(raw) && /[a-zA-Z]/.test(raw)) {
    const looksTechnical =
      /column|relation|function|constraint|violates|query|operator|syntax|ERROR|DETAIL|HINT/i.test(
        raw,
      );
    if (looksTechnical) return "Gagal mengajukan approval.";
  }
  return raw;
}
