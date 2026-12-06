-- 22_batch_s5_fixes.sql
-- PgTAP batch S-5: F-06 due_at/SLA + pengingat manual, F-07 notifikasi step lanjutan,
-- F-10 batalkan request, F-11 RLS keputusan klien, F-12 trigger hapus placement.
-- Jalankan: psql "$DATABASE_URL" -f supabase/tests/22_batch_s5_fixes.sql
-- user_a = owner workspace (pengaju R-int/R-cli); user_b = creator (pengaju R-3/R-pl);
-- user_c = approver (pemutus step 2); user_d = klien (viewer_client, dibagikan konten).
-- Semua fixture dibuat sebagai postgres (bypass RLS) lalu dibatalkan (rollback) di akhir.
-- Asumsi: migrasi 0040 sudah diterapkan (due_at, cancel_approval_request,
-- remind_approval_request, policy keputusan klien, trigger placement).
-- Pola RLS mengikuti 01_rls_phase1.sql: setup sebagai postgres, lalu
-- 'set local role authenticated' untuk asersi SELECT, lalu 'reset role'.

begin;
select plan(37);

-- Helper: ganti identitas pemanggil (klaim JWT palsu, mengikuti 21_batch_s4_fixes.sql).
create or replace function _set_user(p_user uuid, p_email text default 'test@example.com')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email)::text, true);
$$;

-- Log hasil pemanggilan RPC (mengikuti 21_batch_s4_fixes.sql).
create table rpc_log (
  case_name text primary key,
  ok boolean,
  message text,
  version_number integer
);
grant all on rpc_log to authenticated;

-- Helper: panggil create_approval_request sebagai p_user; ok = RPC berhasil
-- DAN due_at terisi dalam jendela SLA (now() + 3 hari, toleransi 1 jam).
-- message menyimpan request_id agar bisa dipakai asersi berikutnya.
create or replace function try_create(
  p_case text, p_user uuid, p_item uuid, p_version uuid,
  p_placement_version uuid default null, p_req_type text default 'internal'
) returns void language plpgsql security definer as $$
declare
  v_res jsonb;
  v_req_id uuid;
  v_ok boolean;
begin
  perform _set_user(p_user);
  v_res := public.create_approval_request(p_item, p_version, p_placement_version, p_req_type);
  v_req_id := (v_res ->> 'request_id')::uuid;
  select (r.due_at is not null
    and r.due_at >= now() + interval '2 days 23 hours'
    and r.due_at <= now() + interval '3 days 1 hour')
    into v_ok
    from public.approval_requests r where r.id = v_req_id;
  insert into rpc_log values (p_case, coalesce(v_ok, false), v_req_id::text, null);
exception when others then
  insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

-- Helper: panggil decide_approval_request sebagai p_user.
create or replace function try_decide(p_case text, p_user uuid, p_request uuid, p_decision text)
returns void language plpgsql security definer as $$
declare
  v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.decide_approval_request(p_request, p_decision);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'decision', null);
exception when others then
  insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

-- Helper: panggil cancel_approval_request sebagai p_user.
create or replace function try_cancel(p_case text, p_user uuid, p_request uuid)
returns void language plpgsql security definer as $$
declare
  v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.cancel_approval_request(p_request);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'status', null);
exception when others then
  insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

-- Helper: panggil remind_approval_request sebagai p_user.
create or replace function try_remind(p_case text, p_user uuid, p_request uuid)
returns void language plpgsql security definer as $$
declare
  v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.remind_approval_request(p_request);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), (v_res ->> 'reminded_count'), null);
exception when others then
  insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

-- Helper: hapus placement sebagai postgres; ok = hapus berhasil.
create or replace function try_delete_placement(p_case text, p_placement uuid)
returns void language plpgsql security definer as $$
begin
  delete from public.content_placements where id = p_placement;
  insert into rpc_log values (p_case, true, 'deleted', null);
exception when others then
  insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

-- ===== Fixture: org + workspace utama =====
-- Pengguna fixture dibuat di dalam transaksi (akun uji di auth.users live
-- berubah-ubah karena proses lain; fixture mandiri dan dibatalkan di akhir).
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, created_at, updated_at)
values
  ('c9300000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's5-owner@test.local', 'x', now(), now(), now()),
  ('c9300000-0000-0000-0000-0000000000a2', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's5-pengaju@test.local', 'x', now(), now(), now()),
  ('c9300000-0000-0000-0000-0000000000a3', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's5-approver@test.local', 'x', now(), now(), now()),
  ('c9300000-0000-0000-0000-0000000000a4', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's5-klien@test.local', 'x', now(), now(), now());
-- user_a = c9300000-0000-0000-0000-0000000000a1 (owner)
-- user_b = c9300000-0000-0000-0000-0000000000a2 (creator, pengaju)
-- user_c = c9300000-0000-0000-0000-0000000000a3 (approver)
-- user_d = c9300000-0000-0000-0000-0000000000a4 (viewer_client, klien)
insert into public.organizations (id, name, slug, owner_user_id)
values ('c9300000-0000-0000-0000-000000000001', 'org batch s-5', 'org-batch-s5', 'c9300000-0000-0000-0000-0000000000a1');

insert into public.workspaces (id, organization_id, name, slug, timezone)
values ('c9300000-0000-0000-0000-000000000002', 'c9300000-0000-0000-0000-000000000001', 'Workspace Batch S5', 'ws-batch-s5', 'Asia/Jakarta');

insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status)
values
  ('c9300000-0000-0000-0000-000000000002', 'c9300000-0000-0000-0000-0000000000a1', 'owner', 'active'),
  ('c9300000-0000-0000-0000-000000000002', 'c9300000-0000-0000-0000-0000000000a2', 'creator', 'active'),
  ('c9300000-0000-0000-0000-000000000002', 'c9300000-0000-0000-0000-0000000000a3', 'approver', 'active'),
  ('c9300000-0000-0000-0000-000000000002', 'c9300000-0000-0000-0000-0000000000a4', 'viewer_client', 'active');

insert into public.brands (id, workspace_id, name, slug)
values ('c9300000-0000-0000-0000-000000000003', 'c9300000-0000-0000-0000-000000000002', 'Brand S5', 'brand-s5');

insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id)
values ('c9300000-0000-0000-0000-000000000005', 'c9300000-0000-0000-0000-000000000002', 'c9300000-0000-0000-0000-000000000003', 'Konten S5', 'internal_review', 'c9300000-0000-0000-0000-0000000000a1');

insert into public.content_versions (id, content_item_id, version_number, created_by)
values ('c9300000-0000-0000-0000-000000000006', 'c9300000-0000-0000-0000-000000000005', 1, 'c9300000-0000-0000-0000-0000000000a1');

-- Satu item + satu versi per request (create hanya menerima versi TERBARU).
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id)
values
  ('c9300000-0000-0000-0000-000000000107', 'c9300000-0000-0000-0000-000000000002', 'c9300000-0000-0000-0000-000000000003', 'Konten S5 R-3', 'internal_review', 'c9300000-0000-0000-0000-0000000000a2'),
  ('c9300000-0000-0000-0000-000000000108', 'c9300000-0000-0000-0000-000000000002', 'c9300000-0000-0000-0000-000000000003', 'Konten S5 Placement', 'internal_review', 'c9300000-0000-0000-0000-0000000000a2');

insert into public.content_versions (id, content_item_id, version_number, created_by)
values
  ('c9300000-0000-0000-0000-000000000117', 'c9300000-0000-0000-0000-000000000107', 1, 'c9300000-0000-0000-0000-0000000000a1'),
  ('c9300000-0000-0000-0000-000000000118', 'c9300000-0000-0000-0000-000000000108', 1, 'c9300000-0000-0000-0000-0000000000a1');

insert into public.approval_workflows (id, workspace_id, name, is_default, created_by)
values ('c9300000-0000-0000-0000-000000000010', 'c9300000-0000-0000-0000-000000000002', 'Workflow S5', true, 'c9300000-0000-0000-0000-0000000000a1');

insert into public.approval_steps (id, workflow_id, step_order, step_type, assignee_user_id, required_count)
values
  ('c9300000-0000-0000-0000-000000000020', 'c9300000-0000-0000-0000-000000000010', 1, 'sequential', 'c9300000-0000-0000-0000-0000000000a1', 1),
  ('c9300000-0000-0000-0000-000000000021', 'c9300000-0000-0000-0000-000000000010', 2, 'sequential', 'c9300000-0000-0000-0000-0000000000a3', 1);

-- Klien (user_c) dibagikan konten A (F-11).
-- Aktifkan review klien di workspace utama (syarat create request client).
insert into public.workspace_settings (workspace_id, key, value_json)
values ('c9300000-0000-0000-0000-000000000002', 'approval.client_review_enabled', '{"enabled": true}'::jsonb);

insert into public.resource_shares (workspace_id, resource_type, resource_id, shared_with_user_id, shared_by)
values ('c9300000-0000-0000-0000-000000000002', 'content_item', 'c9300000-0000-0000-0000-000000000005', 'c9300000-0000-0000-0000-0000000000a4', 'c9300000-0000-0000-0000-0000000000a1');

-- ===== Fixture: workspace kuorum (ws2, dua approver) =====
insert into public.workspaces (id, organization_id, name, slug, timezone)
values ('c9300000-0000-0000-0000-000000000012', 'c9300000-0000-0000-0000-000000000001', 'Workspace Batch S5 Kuorum', 'ws-batch-s5-kuorum', 'Asia/Jakarta');

insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status)
values
  ('c9300000-0000-0000-0000-000000000012', 'c9300000-0000-0000-0000-0000000000a1', 'manager', 'active'),
  ('c9300000-0000-0000-0000-000000000012', 'c9300000-0000-0000-0000-0000000000a2', 'approver', 'active'),
  ('c9300000-0000-0000-0000-000000000012', 'c9300000-0000-0000-0000-0000000000a3', 'approver', 'active');

insert into public.brands (id, workspace_id, name, slug)
values ('c9300000-0000-0000-0000-000000000013', 'c9300000-0000-0000-0000-000000000012', 'Brand S5 Kuorum', 'brand-s5-kuorum');

insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id)
values ('c9300000-0000-0000-0000-000000000015', 'c9300000-0000-0000-0000-000000000012', 'c9300000-0000-0000-0000-000000000013', 'Konten S5 Kuorum', 'internal_review', 'c9300000-0000-0000-0000-0000000000a1');

insert into public.content_versions (id, content_item_id, version_number, created_by)
values ('c9300000-0000-0000-0000-000000000016', 'c9300000-0000-0000-0000-000000000015', 1, 'c9300000-0000-0000-0000-0000000000a1');

insert into public.approval_workflows (id, workspace_id, name, is_default, created_by)
values ('c9300000-0000-0000-0000-000000000011', 'c9300000-0000-0000-0000-000000000012', 'Workflow S5 Kuorum', true, 'c9300000-0000-0000-0000-0000000000a1');

insert into public.approval_steps (id, workflow_id, step_order, step_type, assignee_role, required_count)
values ('c9300000-0000-0000-0000-000000000022', 'c9300000-0000-0000-0000-000000000011', 1, 'sequential', 'approver', 2);

-- ===== Fixture: placement (F-12) =====
insert into public.social_channels (id, brand_id, platform, account_name)
values ('c9300000-0000-0000-0000-000000000030', 'c9300000-0000-0000-0000-000000000003', 'instagram', 'Akun S5');

insert into public.content_placements (id, content_item_id, social_channel_id, platform_format, distribution_status)
values
  ('c9300000-0000-0000-0000-000000000031', 'c9300000-0000-0000-0000-000000000108', 'c9300000-0000-0000-0000-000000000030', 'feed', 'draft'),
  ('c9300000-0000-0000-0000-000000000033', 'c9300000-0000-0000-0000-000000000108', 'c9300000-0000-0000-0000-000000000030', 'feed', 'draft');

insert into public.placement_versions (id, placement_id, version_number, payload_snapshot)
values ('c9300000-0000-0000-0000-000000000032', 'c9300000-0000-0000-0000-000000000031', 1, '{}'::jsonb);

-- ===== F-06 + F-07: request internal v1, dua step =====
select try_create('create-int', 'c9300000-0000-0000-0000-0000000000a1', 'c9300000-0000-0000-0000-000000000005', 'c9300000-0000-0000-0000-000000000006');
select ok((select ok from rpc_log where case_name = 'create-int'), 'F-06: create mengisi due_at = submitted_at + 3 hari (SLA)');

select try_decide('decide-s1', 'c9300000-0000-0000-0000-0000000000a1', (select message from rpc_log where case_name = 'create-int')::uuid, 'approved');
select ok((select ok from rpc_log where case_name = 'decide-s1'), 'F-07: decide step 1 berhasil');

select is((select status from public.approval_requests where id = (select message from rpc_log where case_name = 'create-int')::uuid), 'in_review', 'F-07: request masih in_review sesudah step 1');
select is((select current_step_order from public.approval_requests where id = (select message from rpc_log where case_name = 'create-int')::uuid), 2, 'F-07: current_step_order naik ke step 2');

-- Pengaju = pemutus step 1 (self-approve): notifikasi perantara tetap dikirim (F-07).
select is((select count(*) from public.notifications where recipient_user_id = 'c9300000-0000-0000-0000-0000000000a1' and type = 'approval_decided' and title = 'Disetujui di step 1 — menunggu step 2' and target_id = 'c9300000-0000-0000-0000-000000000005')::int, 1, 'F-07: pengaju diberitahu dengan judul perantara (self-approve tetap tercatat)');

select is((select count(*) from public.notifications where recipient_user_id = 'c9300000-0000-0000-0000-0000000000a3' and type = 'approval_requested' and title = 'Approval menunggu Anda — step 2' and target_id = 'c9300000-0000-0000-0000-000000000005')::int, 1, 'F-07: assignee step 2 diberitahu saat request maju');

select try_decide('decide-s2', 'c9300000-0000-0000-0000-0000000000a3', (select message from rpc_log where case_name = 'create-int')::uuid, 'approved');
select ok((select ok from rpc_log where case_name = 'decide-s2'), 'F-07: decide step 2 berhasil');

select is((select status from public.approval_requests where id = (select message from rpc_log where case_name = 'create-int')::uuid), 'approved', 'F-07: request approved sesudah step terakhir');

select is((select count(*) from public.notifications where recipient_user_id = 'c9300000-0000-0000-0000-0000000000a1' and type = 'approval_decided' and title = 'Approval disetujui' and target_id = 'c9300000-0000-0000-0000-000000000005')::int, 1, 'F-07: judul Approval disetujui hanya saat request benar-benar approved');

-- ===== F-07 kuorum: satu step, required_count 2, dua approver =====
select try_create('create-quorum', 'c9300000-0000-0000-0000-0000000000a1', 'c9300000-0000-0000-0000-000000000015', 'c9300000-0000-0000-0000-000000000016');
select ok((select ok from rpc_log where case_name = 'create-quorum'), 'F-07 kuorum: create request berhasil');

select try_decide('decide-quorum', 'c9300000-0000-0000-0000-0000000000a2', (select message from rpc_log where case_name = 'create-quorum')::uuid, 'approved');
select ok((select ok from rpc_log where case_name = 'decide-quorum'), 'F-07 kuorum: decide pertama berhasil');

select is((select status from public.approval_requests where id = (select message from rpc_log where case_name = 'create-quorum')::uuid), 'in_review', 'F-07 kuorum: request tetap in_review saat kuorum belum penuh');

select is((select count(*) from public.notifications where recipient_user_id = 'c9300000-0000-0000-0000-0000000000a1' and type = 'approval_decided' and title = 'Disetujui di step 1 — menunggu approver lain' and target_id = 'c9300000-0000-0000-0000-000000000015')::int, 1, 'F-07 kuorum: pengaju diberitahu kuorum belum penuh');

select is((select count(*) from public.notifications where recipient_user_id = 'c9300000-0000-0000-0000-0000000000a3' and type = 'approval_requested' and title = 'Disetujui di step 1 — menunggu keputusan Anda' and target_id = 'c9300000-0000-0000-0000-000000000015')::int, 1, 'F-07 kuorum: approver tersisa diingatkan');

-- ===== F-06 pengingat manual + F-10 batal =====
select try_create('create-r3', 'c9300000-0000-0000-0000-0000000000a2', 'c9300000-0000-0000-0000-000000000107', 'c9300000-0000-0000-0000-000000000117');
select ok((select ok from rpc_log where case_name = 'create-r3'), 'F-06: create request R-3 berhasil');

select try_remind('remind-r3', 'c9300000-0000-0000-0000-0000000000a2', (select message from rpc_log where case_name = 'create-r3')::uuid);
select ok((select ok from rpc_log where case_name = 'remind-r3'), 'F-06: pengingat manual berhasil');
select is((select message from rpc_log where case_name = 'remind-r3'), '1', 'F-06: pengingat menjangkau 1 approver');

select is((select count(*) from public.notifications where recipient_user_id = 'c9300000-0000-0000-0000-0000000000a1' and type = 'approval_reminder' and title = 'Pengingat: approval menunggu Anda' and target_id = 'c9300000-0000-0000-0000-000000000107')::int, 1, 'F-06: notifikasi pengingat sampai ke approver');

select is((select count(*) from public.activity_logs where entity_id = (select message from rpc_log where case_name = 'create-r3')::uuid and action = 'approval_reminder_sent')::int, 1, 'F-06: pengingat tercatat di activity log');

select try_cancel('cancel-r3-oleh-klien', 'c9300000-0000-0000-0000-0000000000a4', (select message from rpc_log where case_name = 'create-r3')::uuid);
select ok(not (select ok from rpc_log where case_name = 'cancel-r3-oleh-klien'), 'F-10: klien viewer_client tidak bisa membatalkan request');

select try_cancel('cancel-r3', 'c9300000-0000-0000-0000-0000000000a2', (select message from rpc_log where case_name = 'create-r3')::uuid);
select ok((select ok from rpc_log where case_name = 'cancel-r3'), 'F-10: pengaju bisa membatalkan request in_review');

select is((select status from public.approval_requests where id = (select message from rpc_log where case_name = 'create-r3')::uuid), 'cancelled', 'F-10: status request menjadi cancelled');

select is((select count(*) from public.activity_logs where entity_id = (select message from rpc_log where case_name = 'create-r3')::uuid and action = 'cancelled')::int, 1, 'F-10: pembatalan tercatat di activity log');

select try_cancel('cancel-r3-lagi', 'c9300000-0000-0000-0000-0000000000a2', (select message from rpc_log where case_name = 'create-r3')::uuid);
select ok(not (select ok from rpc_log where case_name = 'cancel-r3-lagi'), 'F-10: request yang sudah cancelled tidak bisa dibatalkan lagi');

select try_cancel('cancel-approved', 'c9300000-0000-0000-0000-0000000000a1', (select message from rpc_log where case_name = 'create-int')::uuid);
select ok(not (select ok from rpc_log where case_name = 'cancel-approved'), 'F-10: request approved tidak bisa dibatalkan');

-- ===== F-10: request client dibatalkan pengaju (sekaligus menyiapkan F-11) =====
select try_create('create-cli', 'c9300000-0000-0000-0000-0000000000a1', 'c9300000-0000-0000-0000-000000000005', 'c9300000-0000-0000-0000-000000000006', null, 'client');
select ok((select ok from rpc_log where case_name = 'create-cli'), 'F-11: create request client berhasil');

select try_decide('decide-cli-s1', 'c9300000-0000-0000-0000-0000000000a1', (select message from rpc_log where case_name = 'create-cli')::uuid, 'approved');
select ok((select ok from rpc_log where case_name = 'decide-cli-s1'), 'F-11: decide step 1 request client berhasil');

select try_cancel('cancel-cli', 'c9300000-0000-0000-0000-0000000000a1', (select message from rpc_log where case_name = 'create-cli')::uuid);
select ok((select ok from rpc_log where case_name = 'cancel-cli'), 'F-10: pengaju bisa membatalkan request client');

select is((select status from public.approval_requests where id = (select message from rpc_log where case_name = 'create-cli')::uuid), 'cancelled', 'F-10: status request client menjadi cancelled');

select is((select count(*) from public.notifications where recipient_user_id = 'c9300000-0000-0000-0000-0000000000a3' and type = 'approval_cancelled' and title = 'Approval dibatalkan' and target_id = 'c9300000-0000-0000-0000-000000000005')::int, 1, 'F-10: assignee step aktif diberitahu saat request dibatalkan');

-- ===== F-11: RLS keputusan - klien hanya melihat request client =====
-- Pola 01_rls_phase1.sql: 'set local role authenticated' + klaim JWT palsu.
set local role authenticated;
select _set_user('c9300000-0000-0000-0000-0000000000a4');
select is((select count(*) from public.approval_decisions where approval_request_id = (select message from rpc_log where case_name = 'create-int')::uuid)::int, 0, 'F-11: klien tidak melihat keputusan request internal');
select is((select count(*) from public.approval_decisions where approval_request_id = (select message from rpc_log where case_name = 'create-cli')::uuid)::int, 1, 'F-11: klien melihat keputusan request client');

select _set_user('c9300000-0000-0000-0000-0000000000a1');
select is((select count(*) from public.approval_decisions where approval_request_id = (select message from rpc_log where case_name = 'create-int')::uuid)::int, 2, 'F-11: anggota workspace tetap melihat keputusan internal');
reset role;

-- ===== F-12: trigger hapus placement =====
select try_create('create-pl', 'c9300000-0000-0000-0000-0000000000a2', 'c9300000-0000-0000-0000-000000000108', 'c9300000-0000-0000-0000-000000000118', 'c9300000-0000-0000-0000-000000000032', 'internal');
select ok((select ok from rpc_log where case_name = 'create-pl'), 'F-12: create request placement berhasil');

select try_delete_placement('delete-p1', 'c9300000-0000-0000-0000-000000000031');
select ok(not (select ok from rpc_log where case_name = 'delete-p1'), 'F-12: hapus placement dengan request aktif ditolak trigger');

select is((select count(*) from public.content_placements where id = 'c9300000-0000-0000-0000-000000000031')::int, 1, 'F-12: placement dengan request aktif tetap ada');

select try_delete_placement('delete-p2', 'c9300000-0000-0000-0000-000000000033');
select ok((select ok from rpc_log where case_name = 'delete-p2'), 'F-12: hapus placement tanpa request aktif tetap bisa');

select * from finish();
rollback;
