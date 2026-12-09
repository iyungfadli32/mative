/**
 * Logika draf script (pure — tanpa I/O/DOM, diuji Vitest).
 * Dipisah dari ScriptEditor.tsx supaya bisa diuji tanpa memuat komponen
 * (yang menarik actions server + graph Supabase ke cakupan vitest).
 */

/**
 * P0-6b: lewati penyimpanan draf mount bila banner draf menunggu keputusan
 * dan pengguna belum mengetik apa pun — kalau tidak, draf tertimpa versi
 * tersimpan dan hilang diam-diam saat reload berikutnya. Begitu pengguna
 * mengetik (values ≠ initial), penyimpanan jalan normal.
 */
export function shouldSkipScriptDraftSave(
  draftNotice: boolean,
  valuesJson: string,
  initialValuesJson: string,
): boolean {
  return draftNotice && valuesJson === initialValuesJson;
}
