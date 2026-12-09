/**
 * Global teardown e2e — e2e/global-teardown.ts (P0-8).
 *
 * Yang DIBERSIHKAN di sini: TIDAK ADA yang dihapus otomatis — aplikasi
 * belum punya fitur hapus organisasi/workspace (tidak ada aksi hapus di
 * features/tenancy/actions.ts), jadi teardown UI/API tidak mungkin tanpa
 * service-role key (dilarang masuk CI). Yang dilakukan teardown:
 * - Mencatat residu run ini (org bersama + prefix workspace) supaya
 *   koordinator bisa membersihkannya lewat SQL cascade.
 * - Organisasi bersama (`org-e2e-shared`) SENGAJA dipakai ulang antar run
 *   (bukan dihapus): menghapusnya tiap run berarti membuat 1 org baru
 *   tiap run; memakainya ulang berarti 0 org baru sesudah run pertama.
 * Workspace e2e menumpuk di dalam org bersama (tanpa kuota) sampai ada
 * fitur hapus workspace; bersihkan berkala lewat SQL:
 *   delete from workspaces where slug like 'ws-%' and ... (koordinator).
 */
async function globalTeardown(): Promise<void> {
  console.log(
    "[e2e-teardown] Residu run: org org-e2e-shared (dipakai ulang, jangan hapus tiap run); " +
      "workspace e2e di dalamnya menumpuk sampai ada fitur hapus workspace / cleanup SQL.",
  );
}

export default globalTeardown;
