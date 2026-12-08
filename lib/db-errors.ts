/**
 * Klasifikasi galat database — lib/db-errors.ts ((i) R-1).
 * SATU-SATUNYA sumber kebenaran untuk "tabel belum tersedia" vs galat lain.
 * Sebelumnya `isMissingTable` / `isMissingTableMessage` / `dbErrorMessage`
 * diduplikasi identik di 3 file queries + 7 file actions (dan ketiganya
 * sudah divergen: versi lib/query.ts menolak 42703/kolom-hilang, salinan
 * lokal tidak). Perilaku kanonik di sini = versi lib/query.ts yang sudah
 * dipakai 5 fitur lain: kolom hilang (42703 / "column x does not exist")
 * BUKAN tabel hilang — ia tampil sebagai banner galat, bukan banner
 * "tabel belum tersedia" (arah (i) T-1).
 */

/**
 * Apakah error ini berarti tabel/fungsi belum ada (migrasi belum diterapkan)?
 * Dipakai jalur baca (queries): `unavailable: true` → banner migrasi.
 */
export function isMissingTable(error: unknown): boolean {
  if (!error || typeof error !== "object") return false;
  const { code, message } = error as { code?: unknown; message?: unknown };
  if (code === "42P01" || code === "PGRST205") return true;
  // Kolom hilang (PostgREST 42703, mis. "column x.y does not exist") bukan
  // tabel hilang: jangan samarkan menjadi banner migrasi 0021.
  if (code === "42703") return false;
  if (typeof message === "string" && /^column\s/i.test(message)) return false;
  return (
    typeof message === "string" &&
    /Could not find the table|does not exist|relation .* does not exist/i.test(message)
  );
}

/** Apakah pesan galat ini menandakan tabel/fungsi belum ada? (jalur actions.) */
export function isMissingTableMessage(message: string): boolean {
  // Kolom hilang bukan tabel hilang (lihat isMissingTable di atas).
  if (/^column\s/i.test(message)) return false;
  return /Could not find the table|Could not find the function|does not exist|42P01|PGRST205/i.test(
    message,
  );
}

/**
 * Pesan galat aman-UI untuk server action: tabel hilang → ID "tabel belum
 * tersedia" milik fitur (`unavailableId`, mis. PLANNING_TABLES_UNAVAILABLE_ID);
 * galat lain → `fallback` (pesan mentah TIDAK dibocorkan ke UI, detail hanya
 * ke log server).
 */
export function dbErrorMessage(
  error: { message?: string } | null,
  fallback: string,
  unavailableId: string,
): string {
  const message = error?.message ?? fallback;
  if (isMissingTableMessage(message)) return unavailableId;
  // S-4: jangan bocorkan pesan database mentah ke UI; detail hanya ke log server.
  if (error?.message) console.error("[db]", fallback, error.message);
  return fallback;
}
