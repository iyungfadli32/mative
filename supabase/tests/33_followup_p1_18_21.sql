-- 33_followup_p1_18_21.sql
-- PgTAP putaran tindak lanjut P1-19/20/21 (migrasi 0057):
--   P1-20: batalkan job satu-satunya mempertahankan scheduled_at +
--     distribution placement; job baru di jadwal sama lolos tanpa
--     approval ulang.
--   P1-19: ajukan ulang saat request 'reapproval_required' (versi sama
--     maupun versi lain) membatalkan request lama sebagai tergantikan
--     lalu membuat request BARU yang bersih (0058; buka-ulang request
--     yang sama di 0057 gagal di decide karena keputusan lama).
--   P1-21: batalkan request 'reapproval_required' dari konten 'approved'
--     mengembalikan produksi ke 'editing' (tidak ada jalan buntu).
-- Jalankan: psql "$DATABASE_URL" -f supabase/tests/33_followup_p1_18_21.sql
-- UA=owner, UC=approver. Fixture sebagai postgres, rollback di akhir.
-- Semua asersi terlihat (select ok/is) — tanpa perform ok di DO block.
begin;
select plan(22);

create or replace function _set_user(p_user uuid, p_email text default 'test@example.com')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email)::text, true);
$$;

create table rpc_log (
  case_name text primary key,
  ok boolean,
  code text,
  job_id uuid
);
grant all on rpc_log to authenticated;

create or replace function try_create_job(p_case text, p_user uuid, p_placement uuid, p_sched timestamptz, p_tz text)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.create_publishing_job(p_placement, p_sched, p_tz);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', (v_res ->> 'job_id')::uuid);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

create or replace function try_cancel_job(p_case text, p_user uuid, p_job uuid, p_reason text default 'uji')
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.cancel_publishing_job(p_job, p_reason);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', (v_res ->> 'job_id')::uuid);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

create or replace function try_create_req(p_case text, p_user uuid, p_item uuid, p_version uuid)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.create_approval_request(p_item, p_version, null, 'internal');
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false),
    coalesce(v_res ->> 'code',
      case when coalesce((v_res ->> 'superseded_reapproval')::boolean, false) then 'SUPERSEDED' end),
    (v_res ->> 'request_id')::uuid);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

create or replace function try_decide(p_case text, p_user uuid, p_request uuid, p_decision text)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.decide_approval_request(p_request, p_decision);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', null);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

create or replace function try_cancel_req(p_case text, p_user uuid, p_request uuid)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.cancel_approval_request(p_request);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', null);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

-- ===== Fixture =====
-- UA = e9400000-0000-4000-8000-0000000000a1 (owner)
-- UC = e9400000-0000-4000-8000-0000000000a4 (approver)
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, created_at, updated_at)
values
('e9400000-0000-4000-8000-0000000000a1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'p121-owner@test.local', 'x', now(), now(), now()),
('e9400000-0000-4000-8000-0000000000a4', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'p121-approver@test.local', 'x', now(), now(), now());
insert into public.organizations (id, name, slug, owner_user_id)
values ('e9400000-0000-4000-8000-000000000001', 'Org P121 Test', 'org-p121-test', 'e9400000-0000-4000-8000-0000000000a1');
insert into public.workspaces (id, organization_id, name, slug, timezone)
values ('e9400000-0000-4000-8000-000000000002', 'e9400000-0000-4000-8000-000000000001', 'WS P121 Test', 'ws-p121-test', 'Asia/Jakarta');
insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, brand_scope)
values
  ('e9400000-0000-4000-8000-000000000002', 'e9400000-0000-4000-8000-0000000000a1', 'owner', 'active', null),
  ('e9400000-0000-4000-8000-000000000002', 'e9400000-0000-4000-8000-0000000000a4', 'approver', 'active', null);
insert into public.brands (id, workspace_id, name, slug)
values ('e9400000-0000-4000-8000-000000000010', 'e9400000-0000-4000-8000-000000000002', 'Brand P121', 'brand-p121');
insert into public.social_channels (id, brand_id, platform, account_name)
values ('e9400000-0000-4000-8000-000000000020', 'e9400000-0000-4000-8000-000000000010', 'instagram', 'Akun P121');
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id)
values
  ('e9400000-0000-4000-8000-000000000030', 'e9400000-0000-4000-8000-000000000002', 'e9400000-0000-4000-8000-000000000010', 'Konten P121 Satu', 'internal_review', 'e9400000-0000-4000-8000-0000000000a1'),
  ('e9400000-0000-4000-8000-000000000031', 'e9400000-0000-4000-8000-000000000002', 'e9400000-0000-4000-8000-000000000010', 'Konten P121 Dua', 'internal_review', 'e9400000-0000-4000-8000-0000000000a1'),
  ('e9400000-0000-4000-8000-000000000032', 'e9400000-0000-4000-8000-000000000002', 'e9400000-0000-4000-8000-000000000010', 'Konten P121 Tiga', 'editing', 'e9400000-0000-4000-8000-0000000000a1');
insert into public.content_versions (id, content_item_id, version_number, created_by)
values
  ('e9400000-0000-4000-8000-000000000040', 'e9400000-0000-4000-8000-000000000030', 1, 'e9400000-0000-4000-8000-0000000000a1'),
  ('e9400000-0000-4000-8000-000000000041', 'e9400000-0000-4000-8000-000000000031', 1, 'e9400000-0000-4000-8000-0000000000a1'),
  ('e9400000-0000-4000-8000-000000000042', 'e9400000-0000-4000-8000-000000000032', 1, 'e9400000-0000-4000-8000-0000000000a1'),
  ('e9400000-0000-4000-8000-000000000043', 'e9400000-0000-4000-8000-000000000032', 2, 'e9400000-0000-4000-8000-0000000000a1');
insert into public.approval_workflows (id, workspace_id, name, is_default, created_by)
values ('e9400000-0000-4000-8000-000000000050', 'e9400000-0000-4000-8000-000000000002', 'Workflow P121', true, 'e9400000-0000-4000-8000-0000000000a1');
insert into public.approval_steps (id, workflow_id, step_order, step_type, assignee_role, required_count)
values ('e9400000-0000-4000-8000-000000000051', 'e9400000-0000-4000-8000-000000000050', 1, 'sequential', 'approver', 1);
insert into public.content_placements (id, content_item_id, social_channel_id, platform_format, distribution_status, scheduled_at, timezone)
values ('e9400000-0000-4000-8000-000000000060', 'e9400000-0000-4000-8000-000000000030', 'e9400000-0000-4000-8000-000000000020', 'reel', 'draft', '2027-01-10T10:00:00Z', 'Asia/Jakarta');
insert into public.placement_versions (id, placement_id, version_number, payload_snapshot)
values ('e9400000-0000-4000-8000-000000000080', 'e9400000-0000-4000-8000-000000000060', 1, '{}'::jsonb);
-- Item3: request reapproval_required basi untuk v1 (versi terbaru v2).
insert into public.approval_requests (id, workspace_id, target_type, target_id, content_version_id, workflow_id, request_type, status, submitted_by, current_step_order)
values ('e9400000-0000-4000-8000-000000000090', 'e9400000-0000-4000-8000-000000000002', 'content_item', 'e9400000-0000-4000-8000-000000000032', 'e9400000-0000-4000-8000-000000000042', 'e9400000-0000-4000-8000-000000000050', 'internal', 'reapproval_required', 'e9400000-0000-4000-8000-0000000000a1', 1);

-- ===== Setup: setujui item1 + item2 =====
do $$
declare v_res jsonb; v_req uuid;
begin
  perform _set_user('e9400000-0000-4000-8000-0000000000a1');
  v_res := public.create_approval_request('e9400000-0000-4000-8000-000000000030', 'e9400000-0000-4000-8000-000000000040', null, 'internal');
  v_req := (v_res ->> 'request_id')::uuid;
  if v_req is null then raise exception 'setup item1: request tidak dibuat: %', v_res; end if;
  insert into rpc_log values ('setup-req-item1', true, null, v_req);
  perform _set_user('e9400000-0000-4000-8000-0000000000a4');
  v_res := public.decide_approval_request(v_req, 'approved');
  if not coalesce((v_res ->> 'ok')::boolean, false) then raise exception 'setup item1: decide gagal: %', v_res; end if;

  perform _set_user('e9400000-0000-4000-8000-0000000000a1');
  v_res := public.create_approval_request('e9400000-0000-4000-8000-000000000031', 'e9400000-0000-4000-8000-000000000041', null, 'internal');
  v_req := (v_res ->> 'request_id')::uuid;
  if v_req is null then raise exception 'setup item2: request tidak dibuat: %', v_res; end if;
  insert into rpc_log values ('setup-req-item2', true, null, v_req);
  perform _set_user('e9400000-0000-4000-8000-0000000000a4');
  v_res := public.decide_approval_request(v_req, 'approved');
  if not coalesce((v_res ->> 'ok')::boolean, false) then raise exception 'setup item2: decide gagal: %', v_res; end if;
end $$;

-- ===== P1-20: batal job -> jadwal dipertahankan -> job baru jadwal sama =====
select try_create_job('p120-job1', 'e9400000-0000-4000-8000-0000000000a1', 'e9400000-0000-4000-8000-000000000060', '2027-01-10T10:00:00Z', 'Asia/Jakarta');
select ok((select ok from rpc_log where case_name = 'p120-job1'),
  'P1-20: job pertama di jadwal placement berhasil dibuat (kontrol)');
select try_cancel_job('p120-cancel1', 'e9400000-0000-4000-8000-0000000000a1', (select job_id from rpc_log where case_name = 'p120-job1'), 'uji P1-20');
select ok((select ok from rpc_log where case_name = 'p120-cancel1'),
  'P1-20: batalkan job satu-satunya berhasil');
select ok(
  (select scheduled_at = '2027-01-10T10:00:00Z'::timestamptz and distribution_status <> 'cancelled'
   from public.content_placements where id = 'e9400000-0000-4000-8000-000000000060'),
  'P1-20: scheduled_at placement DIPERTAHANKAN dan distribution tidak cancelled sesudah cancel');
select try_create_job('p120-job2', 'e9400000-0000-4000-8000-0000000000a1', 'e9400000-0000-4000-8000-000000000060', '2027-01-10T10:00:00Z', 'Asia/Jakarta');
select ok((select ok from rpc_log where case_name = 'p120-job2'),
  'P1-20: job baru di jadwal yang sama berhasil TANPA approval ulang');
select ok(
  exists(select 1 from public.approval_requests where target_id = 'e9400000-0000-4000-8000-000000000030' and request_type = 'internal' and status = 'approved')
  and not exists(select 1 from public.approval_requests where target_id = 'e9400000-0000-4000-8000-000000000030' and request_type = 'internal' and status = 'reapproval_required'),
  'P1-20: approval tetap approved, tidak dibalik jadi reapproval_required');
select try_cancel_job('p120-cancel2', 'e9400000-0000-4000-8000-0000000000a1', (select job_id from rpc_log where case_name = 'p120-job2'), 'uji P1-19 persiapan');
select ok((select ok from rpc_log where case_name = 'p120-cancel2'),
  'P1-19 persiapan: batalkan job kedua berhasil');

-- ===== P1-19: ubah jadwal -> reapproval -> Editing -> ajukan ulang (tergantikan) =====
-- Reset GUC skip-critical (cancel menandainya dalam transaksi yang sama).
reset role;
select set_config('app.skip_placement_critical_check', 'off', true);
update public.content_placements set scheduled_at = '2027-01-11T10:00:00Z' where id = 'e9400000-0000-4000-8000-000000000060';
select ok(
  exists(select 1 from public.approval_requests where id = (select job_id from rpc_log where case_name = 'setup-req-item1') and status = 'reapproval_required'),
  'P1-19: ubah jadwal placement membalik request jadi reapproval_required (kontrol)');
select _set_user('e9400000-0000-4000-8000-0000000000a1');
select ok((public.transition_content_item_status('e9400000-0000-4000-8000-000000000030', 'editing', null) ->> 'ok') = 'true',
  'P1-19: konten approved + reapproval_required bisa pindah ke Editing (jalur spanduk)');
select try_create_req('p119-resubmit', 'e9400000-0000-4000-8000-0000000000a1', 'e9400000-0000-4000-8000-000000000030', 'e9400000-0000-4000-8000-000000000040');
select ok((select ok and code = 'SUPERSEDED' from rpc_log where case_name = 'p119-resubmit'),
  'P1-19: ajukan ulang BERHASIL tanpa membatalkan request lama dulu (bukan ditolak)');
select isnt(
  (select job_id from rpc_log where case_name = 'p119-resubmit'),
  (select job_id from rpc_log where case_name = 'setup-req-item1'),
  'P1-19: request hasil ajukan ulang adalah request BARU (id berbeda dari request lama)');
select ok(
  exists(select 1 from public.approval_requests where id = (select job_id from rpc_log where case_name = 'setup-req-item1') and status = 'cancelled'),
  'P1-19: request lama dibatalkan sebagai tergantikan (riwayat keputusan tetap append-only di sana)');
select ok(
  exists(select 1 from public.approval_requests where id = (select job_id from rpc_log where case_name = 'p119-resubmit') and status = 'in_review' and current_step_order = 1),
  'P1-19: request baru berstatus in_review di step 1');
select ok(
  (select production_status = 'internal_review' from public.content_items where id = 'e9400000-0000-4000-8000-000000000030'),
  'P1-19: produksi kembali internal_review sesudah ajukan ulang');
select try_decide('p119-redecide', 'e9400000-0000-4000-8000-0000000000a4', (select job_id from rpc_log where case_name = 'p119-resubmit'), 'approved');
select ok((select ok from rpc_log where case_name = 'p119-redecide'),
  'P1-19: approver menyetujui request baru hasil ajukan ulang');
select ok(
  (select production_status = 'approved' from public.content_items where id = 'e9400000-0000-4000-8000-000000000030'),
  'P1-19: pemulihan tuntas — produksi approved lagi');

-- ===== P1-21: batalkan reapproval dari approved -> editing, bukan jalan buntu =====
reset role;
update public.approval_requests set status = 'reapproval_required'
where id = (select job_id from rpc_log where case_name = 'setup-req-item2');
select try_cancel_req('p121-cancel', 'e9400000-0000-4000-8000-0000000000a1', (select job_id from rpc_log where case_name = 'setup-req-item2'));
select ok((select ok from rpc_log where case_name = 'p121-cancel'),
  'P1-21: batalkan request reapproval_required dari konten approved berhasil');
select ok(
  (select production_status = 'editing' from public.content_items where id = 'e9400000-0000-4000-8000-000000000031'),
  'P1-21: produksi kembali ke editing sesudah pembatalan (bukan tetap approved)');
select try_create_req('p121-resubmit', 'e9400000-0000-4000-8000-0000000000a1', 'e9400000-0000-4000-8000-000000000031', 'e9400000-0000-4000-8000-000000000041');
select ok((select ok from rpc_log where case_name = 'p121-resubmit'),
  'P1-21: ajukan ulang sesudah pembatalan berhasil — tidak ada jalan buntu');

-- ===== P1-19: request reapproval basi versi lain tergantikan =====
select try_create_req('p119-stale-submit', 'e9400000-0000-4000-8000-0000000000a1', 'e9400000-0000-4000-8000-000000000032', 'e9400000-0000-4000-8000-000000000043');
select ok((select ok from rpc_log where case_name = 'p119-stale-submit'),
  'P1-19: ajukan versi terbaru berhasil walau ada reapproval basi versi lama');
select ok(
  exists(select 1 from public.approval_requests where id = 'e9400000-0000-4000-8000-000000000090' and status = 'cancelled'),
  'P1-19: request reapproval basi dibatalkan sebagai tergantikan');
select ok(
  exists(select 1 from public.approval_requests where target_id = 'e9400000-0000-4000-8000-000000000032' and content_version_id = 'e9400000-0000-4000-8000-000000000043' and status = 'in_review'),
  'P1-19: request baru versi terbaru berstatus in_review');
-- Kontrol negatif: dobel-submit saat in_review tetap ditolak.
select try_create_req('p119-double', 'e9400000-0000-4000-8000-0000000000a1', 'e9400000-0000-4000-8000-000000000032', 'e9400000-0000-4000-8000-000000000043');
select ok((select not ok from rpc_log where case_name = 'p119-double'),
  'P1-19 kontrol: dobel-submit saat in_review tetap ditolak');

select * from finish();
rollback;
