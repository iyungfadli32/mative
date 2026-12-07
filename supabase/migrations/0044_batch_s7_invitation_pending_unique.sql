-- 0044_batch_s7_invitation_pending_unique.sql
-- Batch S-7 (bawaan S-6): pencabutan undangan kedua untuk email yang sama
-- selalu gagal karena constraint unik (workspace_id, email, status): dua
-- baris berstatus 'revoked' melanggar
-- workspace_invitations_workspace_id_email_status_key, sehingga undangan
-- pending tidak bisa dicabut dan undangan baru tidak bisa dibuat untuk
-- email itu.
--
-- Perbaikan: hanya SATU undangan 'pending' per (workspace_id, email)
-- (indeks unik parsial); baris berstatus lain (revoked / accepted /
-- expired) boleh ada banyak untuk email yang sama.
--
-- Tidak ada tabel, fungsi, policy, atau grant baru dalam migrasi ini
-- (indeks parsial tidak memerlukan revoke grant), sehingga file ini
-- masuk daftar pengecualian tes revoke-grant di tests/migrations.test.ts.

alter table public.workspace_invitations
  drop constraint if exists workspace_invitations_workspace_id_email_status_key;

create unique index if not exists workspace_invitations_pending_unique
  on public.workspace_invitations (workspace_id, email)
  where status = 'pending';

comment on index public.workspace_invitations_pending_unique is
  'S-7: satu undangan pending per (workspace_id, email); revoked/accepted/expired boleh banyak.';
