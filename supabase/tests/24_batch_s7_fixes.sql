-- pgTAP Batch S-7 (migrasi 0044): indeks unik parsial undangan pending.
--
-- Latar (bawaan S-6): constraint unik (workspace_id, email, status) membuat
-- pencabutan undangan KEDUA untuk email yang sama selalu gagal (dua baris
-- berstatus 'revoked' melanggar constraint), sehingga undangan pending
-- tidak bisa dicabut dan undangan baru tidak bisa dibuat untuk email itu.
-- Setelah 0044 hanya SATU undangan 'pending' per (workspace_id, email)
-- (indeks unik parsial); baris revoked / accepted / expired boleh banyak.
--
-- Dijalankan:
--   psql "$DATABASE_URL" -v user_a='094e8752-eef4-4f0e-b6ae-2d5813445018' -v user_b='aabb1dab-77c1-4659-af0e-c703c9de279c' -f supabase/tests/24_batch_s7_fixes.sql
-- (user_a = owner; pola yang sama seperti tes 13/18).
-- Semua fixture dibuat di dalam transaksi dan di-rollback di akhir.

begin;
select plan(10);

create or replace function _set_user(p_user uuid, p_email text default 'test@example.com')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email)::text, true);
$$;

-- Helper: mencoba INSERT undangan; hasilnya dicatat di inv_log tanpa
-- menggagalkan transaksi bila ditolak indeks unik. (Variabel psql TIDAK
-- dipakai di dalam $$...$$; invited_by dilewatkan sebagai parameter.)
create table inv_log (seq int primary key, outcome text not null);
create or replace function try_invite(p_seq int, p_ws uuid, p_email text, p_status text, p_token text, p_invited_by uuid)
returns void language plpgsql as $$
begin
  insert into public.workspace_invitations (workspace_id, email, role, token_hash, invited_by, status, expires_at)
  values (p_ws, p_email, 'viewer_client', p_token, p_invited_by, p_status, now() + interval '7 days');
  insert into inv_log values (p_seq, 'ok');
exception when unique_violation then
  insert into inv_log values (p_seq, 'unique_violation');
end;
$$;

-- Fixture: satu org + dua workspace, user_a sebagai owner.
insert into public.organizations (id, slug, name, owner_user_id)
values ('a7000000-0000-0000-0000-000000000024', 'org-batch-s7-inv', 'Org Batch S7 Inv', :'user_a');
insert into public.workspaces (id, organization_id, slug, name, timezone)
values ('b7000000-0000-0000-0000-000000000024', 'a7000000-0000-0000-0000-000000000024', 'ws-s7-inv', 'WS S7 Inv', 'Asia/Jakarta'),
       ('b7000000-0000-0000-0000-000000000025', 'a7000000-0000-0000-0000-000000000024', 'ws-s7-inv-2', 'WS S7 Inv 2', 'Asia/Jakarta');
insert into public.workspace_members (workspace_id, user_id, workspace_role)
values ('b7000000-0000-0000-0000-000000000024', :'user_a', 'owner'),
       ('b7000000-0000-0000-0000-000000000025', :'user_a', 'owner');

-- 1-3. Bentuk objek DB hasil migrasi 0044.
select ok(
  not exists(select 1 from pg_constraint
             where conname = 'workspace_invitations_workspace_id_email_status_key'
               and conrelid = 'public.workspace_invitations'::regclass),
  'constraint unik lama (workspace_id, email, status) sudah dihapus');
select ok(
  exists(select 1 from pg_indexes
         where schemaname = 'public'
           and tablename = 'workspace_invitations'
           and indexname = 'workspace_invitations_pending_unique'),
  'indeks unik parsial workspace_invitations_pending_unique ada');
select ok(
  (select indexdef from pg_indexes
    where schemaname = 'public' and indexname = 'workspace_invitations_pending_unique')
    ilike '%status = ''pending''%',
  'indeks parsial hanya berlaku untuk status pending');

-- 4-5. Dua baris 'revoked' untuk (workspace, email) yang sama diizinkan
-- (inilah yang dulu selalu gagal: duplicate key ... status=revoked).
select try_invite(1, 'b7000000-0000-0000-0000-000000000024', 's7-revoked@example.com', 'revoked', 'tok-s7-r1', :'user_a');
select try_invite(2, 'b7000000-0000-0000-0000-000000000024', 's7-revoked@example.com', 'revoked', 'tok-s7-r2', :'user_a');
select is((select outcome from inv_log where seq = 1), 'ok', 'undangan revoked pertama untuk email yang sama tersimpan');
select is((select outcome from inv_log where seq = 2), 'ok', 'undangan revoked kedua untuk email yang sama tersimpan (cacat S-6)');

-- 6. Dua undangan 'pending' untuk (workspace, email) yang sama tetap ditolak.
select try_invite(3, 'b7000000-0000-0000-0000-000000000024', 's7-pending@example.com', 'pending', 'tok-s7-p1', :'user_a');
select try_invite(4, 'b7000000-0000-0000-0000-000000000024', 's7-pending@example.com', 'pending', 'tok-s7-p2', :'user_a');
select is((select outcome from inv_log where seq = 4), 'unique_violation', 'undangan pending kedua untuk email yang sama ditolak');

-- 7. Kombinasi pending + revoked untuk email yang sama diizinkan.
select try_invite(5, 'b7000000-0000-0000-0000-000000000024', 's7-mixed@example.com', 'pending', 'tok-s7-p3', :'user_a');
select try_invite(6, 'b7000000-0000-0000-0000-000000000024', 's7-mixed@example.com', 'revoked', 'tok-s7-r3', :'user_a');
select is((select outcome from inv_log where seq = 6), 'ok', 'undangan revoked boleh berdampingan dengan pending untuk email yang sama');

-- 8. Alur ujung-ke-ujung cacat S-6: undang -> cabut -> undang lagi -> cabut lagi.
select try_invite(7, 'b7000000-0000-0000-0000-000000000024', 's7-flow@example.com', 'pending', 'tok-s7-d1', :'user_a');
update public.workspace_invitations set status = 'revoked', revoked_at = now() where token_hash = 'tok-s7-d1';
select try_invite(8, 'b7000000-0000-0000-0000-000000000024', 's7-flow@example.com', 'pending', 'tok-s7-d2', :'user_a');
update public.workspace_invitations set status = 'revoked', revoked_at = now() where token_hash = 'tok-s7-d2';
select is((select count(*)::int from public.workspace_invitations
            where workspace_id = 'b7000000-0000-0000-0000-000000000024'
              and email = 's7-flow@example.com' and status = 'revoked'),
          2, 'alur undang-cabut-undang-cabut menghasilkan dua baris revoked');

-- 9. Dua baris 'accepted' untuk email yang sama diizinkan.
select try_invite(9, 'b7000000-0000-0000-0000-000000000024', 's7-accepted@example.com', 'accepted', 'tok-s7-a1', :'user_a');
select try_invite(10, 'b7000000-0000-0000-0000-000000000024', 's7-accepted@example.com', 'accepted', 'tok-s7-a2', :'user_a');
select is((select outcome from inv_log where seq = 10), 'ok', 'undangan accepted kedua untuk email yang sama tersimpan');

-- 10. Undangan pending di workspace lain untuk email yang sama tidak terpengaruh.
select try_invite(11, 'b7000000-0000-0000-0000-000000000025', 's7-pending@example.com', 'pending', 'tok-s7-p4', :'user_a');
select is((select outcome from inv_log where seq = 11), 'ok', 'undangan pending untuk email yang sama di workspace lain tersimpan');

select * from finish();
rollback;
