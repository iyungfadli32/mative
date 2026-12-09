-- DIAG TEMP (hapus sebelum commit final): selidiki kenapa UPDATE scheduled_at
-- di file 23 tidak membalik approval ke reapproval_required, padahal pola
-- yang sama di file 32 berhasil. Hipotesis: GUC skip_placement_critical_check
-- bocor sesudah cancel — tapi hanya bila cancel dipanggil lewat helper
-- SECURITY DEFINER (try_cancel_job) vs langsung.
begin;
select plan(6);

create or replace function _set_user(p_user uuid, p_email text default 'test@example.com')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email)::text, true);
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
create table rpc_log (case_name text primary key, ok boolean, code text, job_id uuid);
grant all on rpc_log to authenticated;

-- Fixture: 2 item (A = cancel via wrapper, B = cancel langsung).
insert into public.organizations (id, name, slug, owner_user_id)
values ('f6000000-0000-0000-0000-000000000101', 'Org Diag', 'org-diag-test', '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.workspaces (id, organization_id, name, slug, timezone)
values ('f6000000-0000-0000-0000-000000000102', 'f6000000-0000-0000-0000-000000000101', 'WS Diag', 'ws-diag-test', 'Asia/Jakarta');
insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, joined_at) values
  ('f6000000-0000-0000-0000-000000000102', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'owner', 'active', now()),
  ('f6000000-0000-0000-0000-000000000102', 'b2e98541-1162-4cc7-9835-603a217e0d1b', 'approver', 'active', now());
insert into public.brands (id, workspace_id, name, slug, status)
values ('f6000000-0000-0000-0000-000000000103', 'f6000000-0000-0000-0000-000000000102', 'Brand Diag', 'brand-diag', 'active');
insert into public.social_channels (id, brand_id, platform, account_name)
values ('f6000000-0000-0000-0000-000000000104', 'f6000000-0000-0000-0000-000000000103', 'instagram', 'Akun Diag');
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id, timezone) values
  ('f6000000-0000-0000-0000-000000000110', 'f6000000-0000-0000-0000-000000000102', 'f6000000-0000-0000-0000-000000000103', 'Konten Diag A', 'internal_review', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'Asia/Jakarta'),
  ('f6000000-0000-0000-0000-000000000111', 'f6000000-0000-0000-0000-000000000102', 'f6000000-0000-0000-0000-000000000103', 'Konten Diag B', 'internal_review', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'Asia/Jakarta');
insert into public.content_versions (id, content_item_id, version_number, script, caption, cta, created_by) values
  ('f6000000-0000-0000-0000-000000000120', 'f6000000-0000-0000-0000-000000000110', 1, 'S A', 'C A', 'CTA', '094e8752-eef4-4f0e-b6ae-2d5813445018'),
  ('f6000000-0000-0000-0000-000000000121', 'f6000000-0000-0000-0000-000000000111', 1, 'S B', 'C B', 'CTA', '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.approval_workflows (id, workspace_id, name, is_default, created_by)
values ('f6000000-0000-0000-0000-000000000130', 'f6000000-0000-0000-0000-000000000102', 'Workflow Diag', true, '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.approval_steps (id, workflow_id, step_order, step_type, assignee_role, required_count)
values ('f6000000-0000-0000-0000-000000000131', 'f6000000-0000-0000-0000-000000000130', 1, 'sequential', 'approver', 1);
insert into public.content_placements (id, content_item_id, social_channel_id, platform_format, distribution_status, scheduled_at, timezone)
values
  ('f6000000-0000-0000-0000-000000000140', 'f6000000-0000-0000-0000-000000000110', 'f6000000-0000-0000-0000-000000000104', 'reel', 'draft', '2026-12-10T10:00:00Z', 'Asia/Jakarta'),
  ('f6000000-0000-0000-0000-000000000141', 'f6000000-0000-0000-0000-000000000111', 'f6000000-0000-0000-0000-000000000104', 'reel', 'draft', '2026-12-10T10:00:00Z', 'Asia/Jakarta');
insert into public.placement_versions (id, placement_id, version_number, payload_snapshot)
values
  ('f6000000-0000-0000-0000-000000000142', 'f6000000-0000-0000-0000-000000000140', 1, '{}'::jsonb),
  ('f6000000-0000-0000-0000-000000000143', 'f6000000-0000-0000-0000-000000000141', 1, '{}'::jsonb');

-- Setup: setujui v1 kedua konten.
do $$
declare v_req uuid; v_res jsonb;
begin
  perform _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');
  v_res := public.create_approval_request('f6000000-0000-0000-0000-000000000110', 'f6000000-0000-0000-0000-000000000120', null, 'internal');
  v_req := (v_res ->> 'request_id')::uuid;
  perform _set_user('b2e98541-1162-4cc7-9835-603a217e0d1b');
  v_res := public.decide_approval_request(v_req, 'approved');
  perform _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');
  v_res := public.create_approval_request('f6000000-0000-0000-0000-000000000111', 'f6000000-0000-0000-0000-000000000121', null, 'internal');
  v_req := (v_res ->> 'request_id')::uuid;
  perform _set_user('b2e98541-1162-4cc7-9835-603a217e0d1b');
  v_res := public.decide_approval_request(v_req, 'approved');
end $$;

set local role authenticated;
select _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');

-- Skenario A: buat job + batal via WRAPPER (pola file 23).
select is((public.create_publishing_job('f6000000-0000-0000-0000-000000000140', '2026-12-10T10:00:00Z', 'Asia/Jakarta') ->> 'ok'), 'true', 'diag A: buat job berhasil');
select try_cancel_job('diag-a-cancel', '094e8752-eef4-4f0e-b6ae-2d5813445018', (select id from public.publishing_jobs where placement_id = 'f6000000-0000-0000-0000-000000000140'), 'uji diag A');
select ok((select ok from rpc_log where case_name = 'diag-a-cancel'), 'diag A: batal via wrapper berhasil');
select diag('diag A: GUC sesudah cancel via wrapper = [' || coalesce(current_setting('app.skip_placement_critical_check', true), '<null>') || ']');
reset role;
update public.content_placements set scheduled_at = '2026-12-11T10:00:00Z' where id = 'f6000000-0000-0000-0000-000000000140';
select is((select status from public.approval_requests where target_id = 'f6000000-0000-0000-0000-000000000110' and request_type = 'internal' order by created_at desc limit 1), 'reapproval_required', 'diag A: UPDATE sesudah cancel-wrapper membalik approval');

-- Skenario B: buat job + batal LANGSUNG (pola file 32).
set local role authenticated;
select _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');
select is((public.create_publishing_job('f6000000-0000-0000-0000-000000000141', '2026-12-10T10:00:00Z', 'Asia/Jakarta') ->> 'ok'), 'true', 'diag B: buat job berhasil');
select is((public.cancel_publishing_job((select id from public.publishing_jobs where placement_id = 'f6000000-0000-0000-0000-000000000141'), 'uji diag B') ->> 'ok'), 'true', 'diag B: batal langsung berhasil');
select diag('diag B: GUC sesudah cancel langsung = [' || coalesce(current_setting('app.skip_placement_critical_check', true), '<null>') || ']');
reset role;
update public.content_placements set scheduled_at = '2026-12-11T10:00:00Z' where id = 'f6000000-0000-0000-0000-000000000141';
select is((select status from public.approval_requests where target_id = 'f6000000-0000-0000-0000-000000000111' and request_type = 'internal' order by created_at desc limit 1), 'reapproval_required', 'diag B: UPDATE sesudah cancel-langsung membalik approval');

select * from finish();
rollback;
