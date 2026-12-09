-- 32_fix_rendah_p0_p1.sql
-- PgTAP putaran perbaikan Rendah: P0-1 (comment_created), P0-4 (penolakan
-- SCHEDULE_NOT_APPROVED + alur re-approve), P1-16 (batal request kembali
-- ke Editing). P0-2 dibuktikan file 15, P0-3 file 23, P1-10 file 20
-- (re-run ketiganya sesudah 0056). Pola mengikuti 23: begin...rollback,
-- _set_user(), fixture di dalam transaksi, plan() eksplisit.
-- user_a = owner (094e...); user_b = creator (aabb...); user_c = approver
-- (b2e9..., akun e2e A).
-- CATATAN P0-4: preflight berjalan SEBELUM penolakan SCHEDULE_NOT_APPROVED
-- (brief: preflight harus tetap menang untuk ACTIVE_JOB_EXISTS dsb.), jadi
-- tiap kasus (i)/(ii)/(iii) disiapkan tanpa job aktif lain di placement
-- yang sama — kalau tidak, preflight menutupi penolakan P0-4.
begin;
select plan(26);

\set user_a '094e8752-eef4-4f0e-b6ae-2d5813445018'
\set user_b 'aabb1dab-77c1-4659-af0e-c703c9de279c'
\set user_c 'b2e98541-1162-4cc7-9835-603a217e0d1b'

create or replace function _set_user(p_user uuid, p_email text default 'test@example.com')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email)::text, true);
$$;

-- Hitung notifikasi tanpa RLS (cermin file 13).
create or replace function _notif_count(p_recipient uuid, p_type text, p_target uuid)
returns bigint language sql security definer as $$
  select count(*) from public.notifications
  where (p_recipient is null or recipient_user_id = p_recipient)
    and (p_type is null or type = p_type)
    and (p_target is null or target_id = p_target);
$$;

-- Log P0-1 (pola file 23): asersi HARUS top-level (select ok), bukan
-- perform ok di dalam DO — perform membuang baris TAP sehingga asersi tak
-- terlihat dan tak pernah bisa gagal (pola buta yang sama ada di file 13/14).
create table p01_log (comment_id uuid, created_ok boolean);
grant all on p01_log to authenticated;

-- ===== Fixture: org + workspace + anggota + brand + channel =====
insert into public.organizations (id, name, slug, owner_user_id)
values ('f6000000-0000-0000-0000-000000000001', 'Org Fix32', 'org-fix32-test', :'user_a');
insert into public.workspaces (id, organization_id, name, slug, timezone)
values ('f6000000-0000-0000-0000-000000000002', 'f6000000-0000-0000-0000-000000000001', 'WS Fix32', 'ws-fix32-test', 'Asia/Jakarta');
insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, joined_at) values
  ('f6000000-0000-0000-0000-000000000002', :'user_a', 'owner', 'active', now()),
  ('f6000000-0000-0000-0000-000000000002', :'user_b', 'creator', 'active', now()),
  ('f6000000-0000-0000-0000-000000000002', :'user_c', 'approver', 'active', now());
insert into public.brands (id, workspace_id, name, slug, status)
values ('f6000000-0000-0000-0000-000000000003', 'f6000000-0000-0000-0000-000000000002', 'Brand Fix32', 'brand-fix32', 'active');
insert into public.social_channels (id, brand_id, platform, account_name)
values
  ('f6000000-0000-0000-0000-000000000004', 'f6000000-0000-0000-0000-000000000003', 'instagram', 'Akun Fix32'),
  ('f6000000-0000-0000-0000-000000000005', 'f6000000-0000-0000-0000-000000000003', 'instagram', 'Akun Fix32 B');

-- Konten P04 (untuk P0-4) + konten P16 (untuk P1-16).
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id, timezone) values
  ('f6000000-0000-0000-0000-000000000010', 'f6000000-0000-0000-0000-000000000002', 'f6000000-0000-0000-0000-000000000003', 'Konten P04', 'internal_review', :'user_a', 'Asia/Jakarta'),
  ('f6000000-0000-0000-0000-000000000011', 'f6000000-0000-0000-0000-000000000002', 'f6000000-0000-0000-0000-000000000003', 'Konten P16', 'internal_review', :'user_a', 'Asia/Jakarta');
insert into public.content_versions (id, content_item_id, version_number, script, caption, cta, created_by) values
  ('f6000000-0000-0000-0000-000000000020', 'f6000000-0000-0000-0000-000000000010', 1, 'Skrip P04', 'Caption P04', 'CTA P04', :'user_a'),
  ('f6000000-0000-0000-0000-000000000021', 'f6000000-0000-0000-0000-000000000011', 1, 'Skrip P16', 'Caption P16', 'CTA P16', :'user_a');
insert into public.approval_workflows (id, workspace_id, name, is_default, created_by)
values ('f6000000-0000-0000-0000-000000000030', 'f6000000-0000-0000-0000-000000000002', 'Workflow Fix32', true, :'user_a');
insert into public.approval_steps (id, workflow_id, step_order, step_type, assignee_role, required_count)
values ('f6000000-0000-0000-0000-000000000031', 'f6000000-0000-0000-0000-000000000030', 1, 'sequential', 'approver', 1);
-- Placement A (...040, dipakai (i) + (iii)) dan B (...042, dipakai (ii)).
insert into public.content_placements (id, content_item_id, social_channel_id, platform_format, distribution_status, scheduled_at, timezone)
values
  ('f6000000-0000-0000-0000-000000000040', 'f6000000-0000-0000-0000-000000000010', 'f6000000-0000-0000-0000-000000000004', 'reel', 'draft', '2026-12-10T10:00:00Z', 'Asia/Jakarta'),
  ('f6000000-0000-0000-0000-000000000042', 'f6000000-0000-0000-0000-000000000010', 'f6000000-0000-0000-0000-000000000005', 'reel', 'draft', '2026-12-10T10:00:00Z', 'Asia/Jakarta');
insert into public.placement_versions (id, placement_id, version_number, payload_snapshot)
values
  ('f6000000-0000-0000-0000-000000000041', 'f6000000-0000-0000-0000-000000000040', 1, '{}'::jsonb),
  ('f6000000-0000-0000-0000-000000000043', 'f6000000-0000-0000-0000-000000000042', 1, '{}'::jsonb);

-- Setup P0-4: setujui v1 Konten P04 (pengaju owner A, pemutus approver C).
do $$
declare v_req uuid; v_res jsonb;
begin
  perform _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');
  v_res := public.create_approval_request('f6000000-0000-0000-0000-000000000010', 'f6000000-0000-0000-0000-000000000020', null, 'internal');
  v_req := (v_res ->> 'request_id')::uuid;
  if v_req is null then raise exception 'setup P04: request tidak dibuat: %', v_res; end if;
  perform _set_user('b2e98541-1162-4cc7-9835-603a217e0d1b');
  v_res := public.decide_approval_request(v_req, 'approved');
  if not coalesce((v_res ->> 'ok')::boolean, false) then raise exception 'setup P04: decide gagal: %', v_res; end if;
end $$;
-- Setup P1-16: buat request in_review untuk Konten P16 (pengaju owner A).
do $$
declare v_req uuid; v_res jsonb;
begin
  perform _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');
  v_res := public.create_approval_request('f6000000-0000-0000-0000-000000000011', 'f6000000-0000-0000-0000-000000000021', null, 'internal');
  v_req := (v_res ->> 'request_id')::uuid;
  if v_req is null then raise exception 'setup P16: request tidak dibuat: %', v_res; end if;
end $$;

set local role authenticated;

-- ===== P0-1: komentar biasa oleh non-owner/non-assignee =====
select _set_user(:'user_b');
do $$
declare
  v_result jsonb;
begin
  select public.create_comment_with_mentions(
  'f6000000-0000-0000-0000-000000000002',
  'content_item', 'f6000000-0000-0000-0000-000000000010', null, 'Komentar biasa fix32', '{}'::uuid[]) into v_result;
  insert into p01_log values ((v_result ->> 'comment_id')::uuid, coalesce((v_result ->> 'ok')::boolean, false));
end $$;
select ok((select created_ok from p01_log), 'P0-1: komentar biasa berhasil dibuat');
select ok((select public._notif_count('094e8752-eef4-4f0e-b6ae-2d5813445018', 'comment_created', comment_id) = 1 from p01_log), 'P0-1: pemilik konten mendapat 1 notifikasi comment_created');
select ok((select public._notif_count('aabb1dab-77c1-4659-af0e-c703c9de279c', 'comment_created', comment_id) = 0 from p01_log), 'P0-1: penulis komentar tidak mendapat notifikasi untuk komentarnya sendiri');
select ok((select public._notif_count(null, null, comment_id) = 1 from p01_log), 'P0-1: tepat 1 notifikasi untuk komentar biasa (tanpa ganda)');

-- ===== P0-4 (i): job di jadwal yang sama dengan placement =====
select _set_user(:'user_a');
select is((public.create_publishing_job('f6000000-0000-0000-0000-000000000040', '2026-12-10T10:00:00Z', 'Asia/Jakarta') ->> 'ok'), 'true', 'P0-4(i): job di jadwal placement berhasil dibuat');
select is((select status from public.approval_requests where target_id = 'f6000000-0000-0000-0000-000000000010' and request_type = 'internal' order by created_at desc limit 1), 'approved', 'P0-4(i): approval tetap approved sesudah job jadwal sama');
select is(((select count(*)::text from public.publishing_jobs where placement_id = 'f6000000-0000-0000-0000-000000000040' and scheduled_at = '2026-12-10T10:00:00Z'::timestamptz)), '1', 'P0-4(i): tepat 1 job di jadwal 10 Des');
-- Batalkan job (i) agar (iii) tidak terhalang ACTIVE_JOB_EXISTS; sekaligus
-- membuktikan batal job TIDAK membalik approval (GUC 0043).
select is((public.cancel_publishing_job((select id from public.publishing_jobs where placement_id = 'f6000000-0000-0000-0000-000000000040'), 'uji P0-4(i)') ->> 'ok'), 'true', 'P0-4(i): batalkan job berhasil');
select is((select status from public.approval_requests where target_id = 'f6000000-0000-0000-0000-000000000010' and request_type = 'internal' order by created_at desc limit 1), 'approved', 'P0-4(i): approval tetap approved sesudah job dibatalkan');

-- ===== P0-4 (ii): job di jadwal berbeda ditolak (placement B, tanpa job aktif) =====
select is((public.create_publishing_job('f6000000-0000-0000-0000-000000000042', '2026-12-11T10:00:00Z', 'Asia/Jakarta') ->> 'ok'), 'false', 'P0-4(ii): job di jadwal berbeda ditolak');
select is((public.create_publishing_job('f6000000-0000-0000-0000-000000000042', '2026-12-11T10:00:00Z', 'Asia/Jakarta') ->> 'code'), 'SCHEDULE_NOT_APPROVED', 'P0-4(ii): penolakan berkode SCHEDULE_NOT_APPROVED');
select ok((public.create_publishing_job('f6000000-0000-0000-0000-000000000042', '2026-12-11T10:00:00Z', 'Asia/Jakarta') ->> 'message') like '%berbeda dari jadwal%', 'P0-4(ii): pesan penolakan menyebut jadwal berbeda');
select is(((select count(*)::text from public.publishing_jobs where placement_id = 'f6000000-0000-0000-0000-000000000042' and scheduled_at = '2026-12-11T10:00:00Z'::timestamptz)), '0', 'P0-4(ii): TIDAK ada job yang tercipta di jadwal 11 Des');
select is((select status from public.approval_requests where target_id = 'f6000000-0000-0000-0000-000000000010' and request_type = 'internal' order by created_at desc limit 1), 'approved', 'P0-4(ii): approval tetap approved (tidak dibalik) sesudah penolakan');

-- ===== P0-4 (iii): ubah jadwal placement + ajukan ulang -> job baru berhasil =====
-- CATATAN: cancel_publishing_job menandai GUC lokal-transaksi
-- 'app.skip_placement_critical_check' = 'on' agar trigger critical-change
-- diam saat ia membersihkan jadwal. GUC itu otomatis hilang saat transaksi
-- selesai — tapi file pgTAP ini SATU transaksi, jadi GUC 'on' masih hidup
-- di sini dan akan membungkam trigger pada UPDATE di bawah. Reset eksplisit
-- (produksi tidak kena: tiap RPC adalah transaksinya sendiri).
reset role;
select set_config('app.skip_placement_critical_check', 'off', true);
update public.content_placements set scheduled_at = '2026-12-11T10:00:00Z' where id = 'f6000000-0000-0000-0000-000000000040';
select is((select status from public.approval_requests where target_id = 'f6000000-0000-0000-0000-000000000010' and request_type = 'internal' order by created_at desc limit 1), 'reapproval_required', 'P0-4(iii): ubah jadwal placement menandai approval jadi reapproval_required');
set local role authenticated;
select _set_user(:'user_a');
select is((public.transition_content_item_status('f6000000-0000-0000-0000-000000000010', 'editing', null) ->> 'ok'), 'true', 'P0-4(iii): konten approved kembali ke editing (ada request reapproval_required)');
select is((public.cancel_approval_request((select id from public.approval_requests where target_id = 'f6000000-0000-0000-0000-000000000010' and request_type = 'internal' and status = 'reapproval_required' order by created_at desc limit 1)) ->> 'ok'), 'true', 'P0-4(iii): batalkan request reapproval_required berhasil');
select is((public.create_approval_request('f6000000-0000-0000-0000-000000000010', 'f6000000-0000-0000-0000-000000000020', null, 'internal') ->> 'ok'), 'true', 'P0-4(iii): ajukan ulang approval berhasil');
select _set_user(:'user_c');
select is((public.decide_approval_request((select id from public.approval_requests where target_id = 'f6000000-0000-0000-0000-000000000010' and request_type = 'internal' and status = 'in_review' order by created_at desc limit 1), 'approved') ->> 'ok'), 'true', 'P0-4(iii): approver menyetujui pengajuan ulang');
select _set_user(:'user_a');
select is((public.create_publishing_job('f6000000-0000-0000-0000-000000000040', '2026-12-11T10:00:00Z', 'Asia/Jakarta') ->> 'ok'), 'true', 'P0-4(iii): job di jadwal baru berhasil dibuat sesudah re-approve');
-- created_at kedua request IDENTIK (satu transaksi -> now() sama), jadi
-- "request terbaru" (order by created_at desc limit 1) ambigu. Buktikan
-- tanpa mengurut: ada approval approved + TIDAK ADA yang reapproval_required.
select ok((exists(select 1 from public.approval_requests where target_id = 'f6000000-0000-0000-0000-000000000010' and request_type = 'internal' and status = 'approved')), 'P0-4(iii): ada approval yang tetap approved sesudah job jadwal baru');
select ok((not exists(select 1 from public.approval_requests where target_id = 'f6000000-0000-0000-0000-000000000010' and request_type = 'internal' and status = 'reapproval_required')), 'P0-4(iii): TIDAK ada approval yang dibalik jadi reapproval_required sesudah job jadwal baru');
select is(((select count(*)::text from public.publishing_jobs where placement_id = 'f6000000-0000-0000-0000-000000000040' and scheduled_at = '2026-12-11T10:00:00Z'::timestamptz)), '1', 'P0-4(iii): tepat 1 job di jadwal 11 Des');

-- ===== P1-16: batalkan request in_review -> konten kembali ke Editing =====
select is((public.cancel_approval_request((select id from public.approval_requests where target_id = 'f6000000-0000-0000-0000-000000000011' and request_type = 'internal' and status = 'in_review' order by created_at desc limit 1)) ->> 'ok'), 'true', 'P1-16: batalkan request in_review berhasil');
select is((select production_status from public.content_items where id = 'f6000000-0000-0000-0000-000000000011'), 'editing', 'P1-16: konten kembali ke Editing sesudah request dibatalkan');
select ok((exists(select 1 from public.content_status_events where content_item_id = 'f6000000-0000-0000-0000-000000000011' and from_status = 'internal_review' and to_status = 'editing' and reason = 'Approval dibatalkan')), 'P1-16: event internal_review -> editing tercatat');

select * from finish();
rollback;
