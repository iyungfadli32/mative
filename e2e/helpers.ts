import { expect, type Page } from "@playwright/test";

/**
 * Helper bersama e2e — e2e/helpers.ts (P0-8).
 * - signInAsTestUser: masuk sebagai akun uji (E2E_TEST_EMAIL/PASSWORD).
 * - expectAnonRedirect: anon yang membuka halaman app HARUS diarahkan ke
 *   /masuk (guard proxy.ts) — BUKAN melihat "Anda belum masuk" inline.
 * - ensureSharedOrg / createWorkspaceInSharedOrg: SATU organisasi bersama
 *   per run (slug tetap `org-e2e-shared`, create-or-reuse) + workspace
 *   baru per tes yang butuh sterilitas. Sebelum perbaikan ini tiap setup
 *   membuat organisasi baru (29x per proyek vs kuota 10 per pengguna,
 *   features/tenancy/actions.ts) sehingga suite tidak bisa jalan sampai
 *   habis. Organisasi bersama dipakai ulang antar run; workspace menumpuk
 *   di dalamnya (tanpa kuota) sampai ada fitur hapus workspace / cleanup
 *   SQL oleh koordinator.
 */

/** Akun uji tersedia bila env E2E_TEST_EMAIL/PASSWORD diisi (pola auth.spec.ts). */
export const hasTestAccount = Boolean(process.env.E2E_TEST_EMAIL && process.env.E2E_TEST_PASSWORD);

/** Masuk sebagai akun uji + tunggu dashboard (timeout 15 dtk: login = round-trip Auth). */
export async function signInAsTestUser(page: Page): Promise<void> {
  await page.goto("/masuk");
  await page.getByLabel("Email").fill(process.env.E2E_TEST_EMAIL as string);
  await page.getByLabel("Kata sandi").fill(process.env.E2E_TEST_PASSWORD as string);
  await page.getByRole("button", { name: "Masuk" }).click();
  await expect(page.getByRole("heading", { name: "Pusat Komando" })).toBeVisible({
    timeout: 15000,
  });
}

/**
 * Anon yang membuka halaman app diarahkan ke /masuk dengan form login
 * (guard proxy.ts:101-103). Pola kanonik = e2e/smoke.spec.ts "route guard".
 */
export async function expectAnonRedirect(page: Page, path: string): Promise<void> {
  await page.goto(path);
  await expect(page).toHaveURL(/\/masuk/);
  await expect(page.getByLabel("Email")).toBeVisible();
  await expect(page.getByLabel("Kata sandi")).toBeVisible();
  await expect(page.getByRole("button", { name: "Masuk" })).toBeVisible();
}

/** Satu organisasi bersama untuk seluruh suite e2e. */
export const SHARED_ORG_NAME = "Organisasi E2E Shared";
export const SHARED_ORG_SLUG = "org-e2e-shared";

/**
 * Pastikan organisasi bersama ada (create-or-reuse). Bila sudah ada dari
 * run sebelumnya (atau dibuat worker paralel lain), pakai — jangan buat
 * lagi. Balapan antar worker: satu menang ("Organisasi dibuat."), yang
 * lain gagal slug-duplikat; keduanya berakhir dengan org yang sama.
 * GAGAL KERAS bila org tidak ada dan pembuatan gagal (mis. kuota 10
 * organisasi sudah penuh karena org e2e lama menumpuk — bersihkan dulu
 * lewat SQL cascade oleh koordinator).
 */
export async function ensureSharedOrg(page: Page): Promise<void> {
  await page.goto("/pengaturan/organisasi");
  const marker = page.getByText(`(${SHARED_ORG_SLUG})`).first();
  if ((await marker.count()) > 0) return;
  await page.getByLabel("Nama organisasi").fill(SHARED_ORG_NAME);
  await page.getByLabel(/Slug \(huruf kecil/).fill(SHARED_ORG_SLUG);
  await page.getByRole("button", { name: "Buat organisasi" }).click();
  await expect(
    page.getByText("Organisasi dibuat.").or(page.getByText(/Gagal membuat organisasi/)),
  ).toBeVisible({ timeout: 30000 });
  await page.goto("/pengaturan/organisasi");
  await expect(marker).toBeVisible({ timeout: 30000 });
}

/** Buat workspace baru di organisasi bersama (pilih org dulu — jangan andalkan urutan daftar). */
export async function createWorkspaceInSharedOrg(
  page: Page,
  workspaceSlug: string,
  workspaceName: string,
): Promise<void> {
  await page.goto("/pengaturan/organisasi");
  await page.locator("#ws-org").selectOption({ label: SHARED_ORG_NAME });
  await page.getByLabel("Nama workspace").fill(workspaceName);
  await page.getByLabel("Slug", { exact: true }).fill(workspaceSlug);
  await page.getByRole("button", { name: "Buat workspace" }).click();
  await expect(page.getByText("Workspace dibuat.")).toBeVisible({ timeout: 30000 });
}

/** Pola setup standar: org bersama (reuse) + workspace baru per tes. */
export async function setupSharedOrgWorkspace(
  page: Page,
  workspaceSlug: string,
  workspaceName: string,
): Promise<void> {
  await ensureSharedOrg(page);
  await createWorkspaceInSharedOrg(page, workspaceSlug, workspaceName);
}
