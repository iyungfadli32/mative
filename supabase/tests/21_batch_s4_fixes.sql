-- 21_batch_s4_fixes.sql
-- psql "$DATABASE_URL" -f supabase/tests/21_batch_s4_fixes.sql
-- user_a = owner workspace, user_b = creator workspace yang sama.
-- Batch S-4, temuan S-6 + S-8: kunci FOR UPDATE pada penomoran versi dan
-- deteksi konflik edit lewat p_base_version di update_content_item_with_version.
-- Menguji: simpan normal membuat versi berikutnya (S-6), p_base_version yang
-- cocok berhasil, p_base_version tertinggal ditolak tanpa membuat versi baru
-- (S-8), pemanggil lama tanpa p_base_version tetap berhasil, dan pengguna
-- tanpa akses tetap ditolak.
begin;
select plan(12);

create or replace function _set_user(p_user uuid, p_email text default 'test@example.com')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email)::text, true);
$$;

-- Log hasil RPC per kasus; hasilnya dicek dari log.
create table rpc_log(case_name text primary key, ok boolean, message text, version_number integer);
grant all on rpc_log to authenticated;

create or replace function try_update(p_case text, p_user uuid, p_item uuid, p_judul text, p_base integer default null, p_ringkas text default 'uji S-4')
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_res jsonb;
begin
  perform _set_user(p_user);
  select public.update_content_item_with_version(
    p_content_item_id := p_item,
    p_title := p_judul,
    p_change_summary := p_ringkas,
    p_base_version := p_base
  ) into v_res;
  insert into rpc_log values (p_case, (v_res->>'ok')::boolean, v_res->>'message', (v_res->>'version_number')::integer);
  exception when others then
    insert into rpc_log values (p_case, false, 'ERROR: ' || sqlerrm, null);
end
$$;

-- Fixture (dibuat sebagai postgres, lolos RLS).
insert into public.organizations (id, name, slug, owner_user_id) values
('c9200000-0000-0000-0000-000000000001', 'org batch s-4', 'org-batch-s4', '094e8752-eef4-4f0e-b6ae-2d5813445018')
on conflict (id) do nothing;
insert into public.workspaces (id, organization_id, name, slug, timezone) values
('c9200000-0000-0000-0000-000000000002', 'c9200000-0000-0000-0000-000000000001', 'Workspace Batch S4', 'ws-batch-s4', 'Asia/Jakarta');
insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, joined_at) values
('c9200000-0000-0000-0000-000000000002', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'owner', 'active', now());
insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, joined_at) values
('c9200000-0000-0000-0000-000000000002', 'aabb1dab-77c1-4659-af0e-c703c9de279c', 'creator', 'active', now());
insert into public.brands (id, workspace_id, name, slug, status) values
('c9200000-0000-0000-0000-000000000003', 'c9200000-0000-0000-0000-000000000002', 'Brand S4', 'brand-s4', 'active');
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id) values
('c9200000-0000-0000-0000-000000000005', 'c9200000-0000-0000-0000-000000000002', 'c9200000-0000-0000-0000-000000000003', 'Konten S4', 'idea', '094e8752-eef4-4f0e-b6ae-2d5813445018');

-- S-6: simpan normal (tanpa base_version) membuat versi v1.
select try_update('s6-awal-tanpa-base', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'c9200000-0000-0000-0000-000000000005'::uuid, 'Konten S4 v1');
select is((select ok from rpc_log where case_name = 's6-awal-tanpa-base'), true, 'S-6: simpan normal pertama berhasil.');
select is((select version_number from rpc_log where case_name = 's6-awal-tanpa-base'), 1, 'S-6: simpan pertama membuat versi v1.');
select is((select count(*) from public.content_versions where content_item_id = 'c9200000-0000-0000-0000-000000000005'::uuid), 1::bigint, 'S-6: satu baris content_versions dibuat untuk v1.');

-- S-8: p_base_version yang cocok dengan versi terbaru berhasil dan membuat v2.
select try_update('s8-base-cocok', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'c9200000-0000-0000-0000-000000000005'::uuid, 'Konten S4 v2', 1);
select is((select ok from rpc_log where case_name = 's8-base-cocok'), true, 'S-8: simpan dengan base_version yang cocok berhasil.');
select is((select version_number from rpc_log where case_name = 's8-base-cocok'), 2, 'S-8: simpan dengan base_version cocok membuat versi v2.');

-- S-8: p_base_version tertinggal ditolak dan TIDAK membuat versi baru.
select try_update('s8-base-tertinggal', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'c9200000-0000-0000-0000-000000000005'::uuid, 'Konten S4 v3', 1);
select is((select ok from rpc_log where case_name = 's8-base-tertinggal'), false, 'S-8: simpan dengan base_version tertinggal ditolak.');
select is((select version_number from rpc_log where case_name = 's8-base-tertinggal'), 2, 'S-8: penolakan konflik melaporkan versi terbaru v2.');
select is((select count(*) from public.content_versions where content_item_id = 'c9200000-0000-0000-0000-000000000005'::uuid), 2::bigint, 'S-8: penolakan konflik tidak membuat versi baru.');

-- S-6: pemanggil lama tanpa p_base_version tetap berhasil dan membuat v3.
select try_update('s6-pemanggil-lama', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'c9200000-0000-0000-0000-000000000005'::uuid, 'Konten S4 v3');
select is((select ok from rpc_log where case_name = 's6-pemanggil-lama'), true, 'S-6: pemanggil lama tanpa base_version tetap berhasil.');
select is((select version_number from rpc_log where case_name = 's6-pemanggil-lama'), 3, 'S-6: pemanggil lama membuat versi v3.');

-- S-8: pengguna tanpa akses tetap ditolak.
select try_update('s8-tanpa-akses', 'c9200000-0000-0000-0000-00000000000c'::uuid, 'c9200000-0000-0000-0000-000000000005'::uuid, 'Konten S4 x', 3);
select is((select ok from rpc_log where case_name = 's8-tanpa-akses'), false, 'S-8: RPC ditolak untuk pengguna tanpa akses ke konten.');
select is((select count(*) from public.content_versions where content_item_id = 'c9200000-0000-0000-0000-000000000005'::uuid), 3::bigint, 'S-8: penolakan tanpa akses tidak membuat versi baru.');

select * from finish();
rollback;
