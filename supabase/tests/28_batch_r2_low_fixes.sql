-- 28: Batch R-2 — perbaikan Rendah (c) R-1–R-10 (migrasi 0052).
-- Dijalankan:
--   psql "$DATABASE_URL" -f supabase/tests/28_batch_r2_low_fixes.sql
-- user_a = owner; user_b = creator; user_c = analyst; user_d = viewer_client.
-- Menguji: kunci unik sort_order checklist & lampiran, MIME video/quicktime,
-- gerbang UPDATE komentar (analyst & viewer_client tanpa share+setting ditolak),
-- dan RPC swap_content_asset_order.

\set user_a 'a1111111-1111-1111-1111-111111111111'
\set user_b 'a2222222-2222-2222-2222-222222222222'
\set user_c 'a3333333-3333-3333-3333-333333333333'
\set user_d 'a4444444-4444-4444-4444-444444444444'
begin;
select plan(13);

create or replace function _set_user(p_user uuid, p_email text default 'test@example.com')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email)::text, true);
$$;

-- Helper: coba tambah item checklist; false bila ditolak (duplikat sort_order).
create or replace function try_insert_checklist(p_task uuid, p_sort integer)
returns boolean language plpgsql as $$
begin
  insert into public.task_checklist_items (id, task_id, title, sort_order)
  values (gen_random_uuid(), p_task, 'duplikat', p_sort);
  return true;
exception
  when insufficient_privilege or unique_violation then return false;
end
$$;

-- Helper: coba lampirkan aset; false bila ditolak (duplikat sort_order).
create or replace function try_insert_content_asset(p_item uuid, p_asset uuid, p_sort integer)
returns boolean language plpgsql as $$
begin
  insert into public.content_assets (id, content_item_id, asset_id, sort_order)
  values (gen_random_uuid(), p_item, p_asset, p_sort);
  return true;
exception
  when insufficient_privilege or unique_violation then return false;
end
$$;

-- Helper: coba tambah aset MOV; true bila CHECK mime mengizinkan video/quicktime.
create or replace function try_insert_mov_asset(p_ws uuid)
returns boolean language plpgsql as $$
begin
  insert into public.assets (id, workspace_id, object_key, original_filename, mime_type, byte_size, uploaded_by, processing_status, created_at)
  values (gen_random_uuid(), p_ws, 'r2/mov-' || gen_random_uuid()::text || '.mov', 'klip.mov', 'video/quicktime', 10, auth.uid(), 'ready', now());
  return true;
exception
  when insufficient_privilege or check_violation then return false;
end
$$;

-- Helper: coba ubah komentar sebagai pemanggil saat ini; true hanya bila satu
-- baris benar-benar berubah (RLS USING yang gagal = 0 baris, bukan error).
create or replace function try_update_comment(p_comment uuid, p_body text)
returns boolean language plpgsql as $$
declare
  v_count integer;
begin
  update public.comments set body = p_body where id = p_comment;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  return v_count > 0;
exception
  when insufficient_privilege then return false;
end
$$;

-- Helper: coba tukar urutan lampiran lewat RPC; false bila RPC menolak.
create or replace function try_swap(p_a uuid, p_b uuid)
returns boolean language plpgsql as $$
begin
  perform public.swap_content_asset_order(p_a, p_b);
  return true;
exception
  when others then return false;
end
$$;

-- Helper: coba ubah komentar sebagai pemanggil saat ini; true hanya bila satu
-- baris benar-benar berubah (RLS USING yang gagal = 0 baris, bukan error).
create or replace function try_update_comment(p_comment uuid, p_body text)
returns boolean language plpgsql as $$
declare
  v_count integer;
begin
  update public.comments set body = p_body where id = p_comment;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  return v_count > 0;
exception
  when insufficient_privilege then return false;
end
$$;

-- Helper: coba tukar urutan lampiran lewat RPC; false bila RPC menolak.
create or replace function try_swap(p_a uuid, p_b uuid)
returns boolean language plpgsql as $$
begin
  perform public.swap_content_asset_order(p_a, p_b);
  return true;
exception
  when others then return false;
end
$$;

-- Fixtures (postgres, bypass RLS).
-- Fixture: empat pengguna auth (di dalam transaksi; rollback membersihkan).
insert into auth.users (id, email, encrypted_password, email_confirmed_at) values
  (:'user_a', 'pgtap-28-a@example.com', 'x', now()),
  (:'user_b', 'pgtap-28-b@example.com', 'x', now()),
  (:'user_c', 'pgtap-28-c@example.com', 'x', now()),
  (:'user_d', 'pgtap-28-d@example.com', 'x', now())
on conflict (id) do nothing;

insert into public.organizations (id, name, slug, owner_user_id) values
  ('a8000000-0000-0000-0000-000000000001', 'Org Batch R2', 'org-batch-r2-test', :'user_a')
on conflict (id) do nothing;

insert into public.organization_members (organization_id, user_id, organization_role, membership_status, joined_at) values
  ('a8000000-0000-0000-0000-000000000001', :'user_a', 'owner', 'active', now());

insert into public.workspaces (id, organization_id, name, slug, timezone) values
  ('b8000000-0000-0000-0000-000000000001', 'a8000000-0000-0000-0000-000000000001', 'WS Batch R2', 'ws-batch-r2-test', 'Asia/Jakarta')
on conflict (id) do nothing;

insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, brand_scope, joined_at) values
  ('b8000000-0000-0000-0000-000000000001', :'user_a', 'owner', 'active', null, now()),
  ('b8000000-0000-0000-0000-000000000001', :'user_b', 'creator', 'active', null, now()),
  ('b8000000-0000-0000-0000-000000000001', :'user_c', 'analyst', 'active', null, now()),
  ('b8000000-0000-0000-0000-000000000001', :'user_d', 'viewer_client', 'active', null, now());

insert into public.brands (id, workspace_id, name, slug, status) values
  ('c8000000-0000-0000-0000-000000000001', 'b8000000-0000-0000-0000-000000000001', 'Brand R2', 'brand-r2-test', 'active')
on conflict (id) do nothing;

insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id, timezone) values
  ('d8000000-0000-0000-0000-000000000001', 'b8000000-0000-0000-0000-000000000001', 'c8000000-0000-0000-0000-000000000001', 'Konten R2 A', 'idea', :'user_a', 'Asia/Jakarta'),
  ('d8000000-0000-0000-0000-000000000002', 'b8000000-0000-0000-0000-000000000001', 'c8000000-0000-0000-0000-000000000001', 'Konten R2 B', 'idea', :'user_a', 'Asia/Jakarta')
on conflict (id) do nothing;

insert into public.tasks (id, workspace_id, title, parent_type, parent_id, created_by) values
  ('e8000000-0000-0000-0000-000000000001', 'b8000000-0000-0000-0000-000000000001', 'Tugas R2', 'content_item', 'd8000000-0000-0000-0000-000000000001', :'user_a')
on conflict (id) do nothing;

insert into public.task_checklist_items (id, task_id, title, sort_order) values
  ('f8000000-0000-0000-0000-000000000001', 'e8000000-0000-0000-0000-000000000001', 'Item R2', 0)
on conflict (id) do nothing;

insert into public.assets (id, workspace_id, object_key, original_filename, mime_type, byte_size, uploaded_by, processing_status, created_at) values
  ('f8000000-0000-0000-0000-000000000002', 'b8000000-0000-0000-0000-000000000001', 'r2/aset-1.mp4', 'aset-1.mp4', 'video/mp4', 10, :'user_a', 'ready', now()),
  ('f8000000-0000-0000-0000-000000000003', 'b8000000-0000-0000-0000-000000000001', 'r2/aset-2.mp4', 'aset-2.mp4', 'video/mp4', 10, :'user_a', 'ready', now()),
  ('f8000000-0000-0000-0000-000000000004', 'b8000000-0000-0000-0000-000000000001', 'r2/aset-3.mp4', 'aset-3.mp4', 'video/mp4', 10, :'user_a', 'ready', now()),
  ('f8000000-0000-0000-0000-000000000005', 'b8000000-0000-0000-0000-000000000001', 'r2/aset-4.mp4', 'aset-4.mp4', 'video/mp4', 10, :'user_a', 'ready', now())
on conflict (id) do nothing;

insert into public.content_assets (id, content_item_id, asset_id, sort_order) values
  ('f8000000-0000-0000-0000-000000000006', 'd8000000-0000-0000-0000-000000000001', 'f8000000-0000-0000-0000-000000000002', 0),
  ('f8000000-0000-0000-0000-000000000007', 'd8000000-0000-0000-0000-000000000001', 'f8000000-0000-0000-0000-000000000003', 1),
  ('f8000000-0000-0000-0000-000000000008', 'd8000000-0000-0000-0000-000000000002', 'f8000000-0000-0000-0000-000000000004', 0)
on conflict (id) do nothing;

insert into public.comments (id, workspace_id, target_type, target_id, body, author_user_id) values
  ('f8000000-0000-0000-0000-000000000009', 'b8000000-0000-0000-0000-000000000001', 'content_item', 'd8000000-0000-0000-0000-000000000001', 'komentar analyst', :'user_c'),
  ('f8000000-0000-0000-0000-000000000010', 'b8000000-0000-0000-0000-000000000001', 'content_item', 'd8000000-0000-0000-0000-000000000001', 'komentar klien', :'user_d'),
  ('f8000000-0000-0000-0000-000000000011', 'b8000000-0000-0000-0000-000000000001', 'content_item', 'd8000000-0000-0000-0000-000000000001', 'komentar creator', :'user_b')
on conflict (id) do nothing;

-- 1-2: kunci unik sort_order ada (migrasi 0052).
select ok(exists (select 1 from pg_indexes where indexname = 'task_checklist_items_task_sort_unique'), 'unique index checklist (task_id, sort_order) ada');
select ok(exists (select 1 from pg_indexes where indexname = 'content_assets_item_sort_unique'), 'unique index lampiran (content_item_id, sort_order) ada');

-- RLS berlaku mulai sini (authenticated + JWT per pengguna).
set local role authenticated;

-- 3-5: sebagai owner — RLS mengizinkan insert, jadi hanya constraint yang menolak.
select _set_user(:'user_a');
select ok(not try_insert_checklist('e8000000-0000-0000-0000-000000000001'::uuid, 0), 'duplikat sort_order checklist ditolak');
select ok(not try_insert_content_asset('d8000000-0000-0000-0000-000000000001'::uuid, 'f8000000-0000-0000-0000-000000000005'::uuid, 0), 'duplikat sort_order lampiran ditolak');
select ok(try_insert_mov_asset('b8000000-0000-0000-0000-000000000001'::uuid), 'aset video/quicktime (MOV) diterima');

-- 6: analyst (tanpa capability comment) tidak bisa ubah komentar sendiri.
select _set_user(:'user_c');
select ok(not try_update_comment('f8000000-0000-0000-0000-000000000009'::uuid, 'diubah analyst'), 'analyst tidak bisa ubah komentar sendiri');

-- 7: viewer_client tanpa share + setting tidak bisa ubah komentar sendiri.
select _set_user(:'user_d');
select ok(not try_update_comment('f8000000-0000-0000-0000-000000000010'::uuid, 'diubah klien'), 'viewer_client tanpa share+setting tidak bisa ubah komentar sendiri');

-- 8: creator (punya capability comment) bisa ubah komentar sendiri.
select _set_user(:'user_b');
select ok(try_update_comment('f8000000-0000-0000-0000-000000000011'::uuid, 'diubah creator'), 'creator bisa ubah komentar sendiri');

-- 9: viewer_client DENGAN share + setting bisa ubah komentar sendiri.
reset role;
insert into public.resource_shares (id, workspace_id, resource_type, resource_id, shared_with_user_id, shared_by) values
  ('f8000000-0000-0000-0000-000000000012', 'b8000000-0000-0000-0000-000000000001', 'content_item', 'd8000000-0000-0000-0000-000000000001', :'user_d', :'user_a')
on conflict (resource_type, resource_id, shared_with_user_id) do nothing;
insert into public.workspace_settings (workspace_id, key, value_json) values
  ('b8000000-0000-0000-0000-000000000001', 'approval.client_can_comment', '{"allowed": true}'::jsonb)
on conflict (workspace_id, key) do update set value_json = excluded.value_json;
set local role authenticated;
select _set_user(:'user_d');
select ok(try_update_comment('f8000000-0000-0000-0000-000000000010'::uuid, 'diubah klien berbagi'), 'viewer_client dengan share+setting bisa ubah komentar sendiri');

-- 10: owner bisa tukar urutan lampiran lewat RPC.
select _set_user(:'user_a');
select ok(try_swap('f8000000-0000-0000-0000-000000000006'::uuid, 'f8000000-0000-0000-0000-000000000007'::uuid), 'owner bisa tukar urutan lampiran');

-- 11: sort_order kedua lampiran bertukar (cek sebagai postgres).
reset role;
select ok(
  (select sort_order from public.content_assets where id = 'f8000000-0000-0000-0000-000000000006') = 1
  and (select sort_order from public.content_assets where id = 'f8000000-0000-0000-0000-000000000007') = 0,
  'sort_order lampiran bertukar setelah swap'
);

-- 12: analyst tidak bisa tukar urutan lampiran.
set local role authenticated;
select _set_user(:'user_c');
select ok(not try_swap('f8000000-0000-0000-0000-000000000006'::uuid, 'f8000000-0000-0000-0000-000000000007'::uuid), 'analyst tidak bisa tukar urutan lampiran');

-- 13: tukar lampiran beda konten ditolak (walau oleh owner).
select _set_user(:'user_a');
select ok(not try_swap('f8000000-0000-0000-0000-000000000006'::uuid, 'f8000000-0000-0000-0000-000000000008'::uuid), 'tukar lampiran beda konten ditolak');

reset role;
select * from finish();
rollback;
