-- 29_publishing_r3_timeouts_queue.sql
-- Batch R-3: process RPC reports remaining_due + enforces a 2-minute
-- statement_timeout (R-1/R-2); next_attempt_at is cleared when a job
-- leaves ready via process / confirm / cancel (R-3).
-- Follows supabase/tests/12_rls_publishing_recovery_t1_t5.sql:
-- begin...rollback, _set_user(), fixtures inside the transaction.
-- Prerequisite: migration 0053 applied on the target database.
begin;
select plan(14);
create or replace function public._set_user(p_user uuid, p_email text default 'test@example.com')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email)::text, true);
$$;
-- Fixture: org/workspace/brand/channel (prefix 8, separate from test 12).
insert into public.organizations (id, name, slug, owner_user_id) values ('a8000000-0000-0000-0000-000000000001', 'Org A8 (sample test)', 'org-a8-test', '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.workspaces (id, organization_id, name, slug, timezone) values ('b8000000-0000-0000-0000-000000000001', 'a8000000-0000-0000-0000-000000000001', 'Workspace A8', 'ws-a8-test', 'Asia/Jakarta');
insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, joined_at) values ('b8000000-0000-0000-0000-000000000001', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'owner', 'active', now());
insert into public.brands (id, workspace_id, name, slug) values ('e8000000-0000-0000-0000-000000000001', 'b8000000-0000-0000-0000-000000000001', 'Brand A8', 'brand-a8');
insert into public.social_channels (id, brand_id, platform, account_name, handle, connection_status) values ('e8100000-0000-0000-0000-000000000001', 'e8000000-0000-0000-0000-000000000001', 'instagram', 'Akun A8', '@akun-a8', 'manual');
insert into public.approval_workflows (id, workspace_id, name, is_default, created_by) values ('f8000000-0000-0000-0000-000000000001', 'b8000000-0000-0000-0000-000000000001', 'Internal default', true, '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.approval_steps (id, workflow_id, step_order, step_type, assignee_role, assignee_user_id, required_count) values ('f8100000-0000-0000-0000-000000000001', 'f8000000-0000-0000-0000-000000000001', 1, 'sequential', 'manager', null, 1);
-- Fixture chain 001 (job 1: queue-mode process).
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id, timezone) values ('d8000000-0000-0000-0000-000000000001', 'b8000000-0000-0000-0000-000000000001', 'e8000000-0000-0000-0000-000000000001', 'Konten A8-1', 'approved', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'Asia/Jakarta');
insert into public.content_versions (id, content_item_id, version_number, script, caption, cta, created_by) values ('d8100000-0000-0000-0000-000000000001', 'd8000000-0000-0000-0000-000000000001', 1, 'Skrip A8-1', 'Caption A8-1', 'CTA A8-1', '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.content_placements (id, content_item_id, social_channel_id, platform_format, scheduled_at, distribution_status, timezone) values ('c8100000-0000-0000-0000-000000000001', 'd8000000-0000-0000-0000-000000000001', 'e8100000-0000-0000-0000-000000000001', 'reel', '2027-01-01T10:00:00Z', 'draft', 'Asia/Jakarta');
insert into public.placement_versions (id, placement_id, version_number, payload_snapshot, created_by) values ('c8200000-0000-0000-0000-000000000001', 'c8100000-0000-0000-0000-000000000001', 1, '{"platform_format": "reel", "scheduled_at": "2027-01-01T10:00:00Z", "timezone": "Asia/Jakarta", "distribution_status": "draft"}'::jsonb, '094e8752-eef4-4f0e-b6ae-2d5813445018');
-- Fixture chain 002 (job 2: confirm).
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id, timezone) values ('d8000000-0000-0000-0000-000000000002', 'b8000000-0000-0000-0000-000000000001', 'e8000000-0000-0000-0000-000000000001', 'Konten A8-2', 'approved', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'Asia/Jakarta');
insert into public.content_versions (id, content_item_id, version_number, script, caption, cta, created_by) values ('d8100000-0000-0000-0000-000000000002', 'd8000000-0000-0000-0000-000000000002', 1, 'Skrip A8-2', 'Caption A8-2', 'CTA A8-2', '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.content_placements (id, content_item_id, social_channel_id, platform_format, scheduled_at, distribution_status, timezone) values ('c8100000-0000-0000-0000-000000000002', 'd8000000-0000-0000-0000-000000000002', 'e8100000-0000-0000-0000-000000000001', 'reel', '2027-01-01T11:00:00Z', 'draft', 'Asia/Jakarta');
insert into public.placement_versions (id, placement_id, version_number, payload_snapshot, created_by) values ('c8200000-0000-0000-0000-000000000002', 'c8100000-0000-0000-0000-000000000002', 1, '{"platform_format": "reel", "scheduled_at": "2027-01-01T11:00:00Z", "timezone": "Asia/Jakarta", "distribution_status": "draft"}'::jsonb, '094e8752-eef4-4f0e-b6ae-2d5813445018');
-- Fixture chain 003 (job 3: cancel).
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id, timezone) values ('d8000000-0000-0000-0000-000000000003', 'b8000000-0000-0000-0000-000000000001', 'e8000000-0000-0000-0000-000000000001', 'Konten A8-3', 'approved', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'Asia/Jakarta');
insert into public.content_versions (id, content_item_id, version_number, script, caption, cta, created_by) values ('d8100000-0000-0000-0000-000000000003', 'd8000000-0000-0000-0000-000000000003', 1, 'Skrip A8-3', 'Caption A8-3', 'CTA A8-3', '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.content_placements (id, content_item_id, social_channel_id, platform_format, scheduled_at, distribution_status, timezone) values ('c8100000-0000-0000-0000-000000000003', 'd8000000-0000-0000-0000-000000000003', 'e8100000-0000-0000-0000-000000000001', 'reel', '2027-01-01T12:00:00Z', 'draft', 'Asia/Jakarta');
insert into public.placement_versions (id, placement_id, version_number, payload_snapshot, created_by) values ('c8200000-0000-0000-0000-000000000003', 'c8100000-0000-0000-0000-000000000003', 1, '{"platform_format": "reel", "scheduled_at": "2027-01-01T12:00:00Z", "timezone": "Asia/Jakarta", "distribution_status": "draft"}'::jsonb, '094e8752-eef4-4f0e-b6ae-2d5813445018');
-- Approvals last: a placement_version insert flips approvals to reapproval_required.
insert into public.approval_requests (id, workspace_id, target_type, target_id, content_version_id, workflow_id, request_type, status, submitted_by, submitted_at, completed_at, current_step_order) values ('f8200000-0000-0000-0000-000000000001', 'b8000000-0000-0000-0000-000000000001', 'content_item', 'd8000000-0000-0000-0000-000000000001', 'd8100000-0000-0000-0000-000000000001', 'f8000000-0000-0000-0000-000000000001', 'internal', 'approved', '094e8752-eef4-4f0e-b6ae-2d5813445018', now(), now(), 1);
insert into public.approval_requests (id, workspace_id, target_type, target_id, content_version_id, workflow_id, request_type, status, submitted_by, submitted_at, completed_at, current_step_order) values ('f8200000-0000-0000-0000-000000000002', 'b8000000-0000-0000-0000-000000000001', 'content_item', 'd8000000-0000-0000-0000-000000000002', 'd8100000-0000-0000-0000-000000000002', 'f8000000-0000-0000-0000-000000000001', 'internal', 'approved', '094e8752-eef4-4f0e-b6ae-2d5813445018', now(), now(), 1);
insert into public.approval_requests (id, workspace_id, target_type, target_id, content_version_id, workflow_id, request_type, status, submitted_by, submitted_at, completed_at, current_step_order) values ('f8200000-0000-0000-0000-000000000003', 'b8000000-0000-0000-0000-000000000001', 'content_item', 'd8000000-0000-0000-0000-000000000003', 'd8100000-0000-0000-0000-000000000003', 'f8000000-0000-0000-0000-000000000001', 'internal', 'approved', '094e8752-eef4-4f0e-b6ae-2d5813445018', now(), now(), 1);
set local role authenticated;
select _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');
-- R-1: statement_timeout on the process RPC.
select ok(exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'process_publishing_jobs' and p.proconfig::text like '%statement_timeout%'), 'R-1: statement_timeout diset pada process_publishing_jobs');
select ok(exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'process_publishing_jobs' and p.proconfig::text like '%statement_timeout=2min%'), 'R-1: statement_timeout bernilai 2 menit');
-- Job 1: due job with a stale retry time, processed in queue mode.
select is((public.create_publishing_job('c8100000-0000-0000-0000-000000000001', '2027-01-01T10:00:00Z', 'Asia/Jakarta') ->> 'ok')::boolean, true, 'R-3: buat job 1 berhasil');
reset role;
update public.publishing_jobs set scheduled_at = '2026-01-01T10:00:00Z', status = 'ready', next_attempt_at = now() - interval '1 hour' where placement_id = 'c8100000-0000-0000-0000-000000000001';
set local role authenticated;
select _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');
select is((select (res ->> 'ok')::boolean and (res ? 'remaining_due') and (res ->> 'remaining_due') = '0' from (select public.process_publishing_jobs('b8000000-0000-0000-0000-000000000001', null) as res) s), true, 'R-2: process ok + remaining_due 0');
select is((select status from public.publishing_jobs where placement_id = 'c8100000-0000-0000-0000-000000000001'), 'needs_manual_action', 'R-3: proses antrean -> needs_manual_action');
select ok((select next_attempt_at is null from public.publishing_jobs where placement_id = 'c8100000-0000-0000-0000-000000000001'), 'R-3: proses membersihkan next_attempt_at');
-- Job 2: preflight passes -> handoff, then confirm publishes.
select is((public.create_publishing_job('c8100000-0000-0000-0000-000000000002', '2027-01-01T11:00:00Z', 'Asia/Jakarta') ->> 'ok')::boolean, true, 'R-3: buat job 2 berhasil');
select public.process_publishing_jobs('b8000000-0000-0000-0000-000000000001', (select id from public.publishing_jobs where placement_id = 'c8100000-0000-0000-0000-000000000002'));
select is((select status from public.publishing_jobs where placement_id = 'c8100000-0000-0000-0000-000000000002'), 'needs_manual_action', 'R-3: job 2 diproses -> needs_manual_action');
reset role;
update public.publishing_jobs set next_attempt_at = now() - interval '1 hour' where placement_id = 'c8100000-0000-0000-0000-000000000002';
set local role authenticated;
select _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');
select public.confirm_publishing_job((select id from public.publishing_jobs where placement_id = 'c8100000-0000-0000-0000-000000000002'), 'https://instagram.com/p/r3-a8-2', now());
select is((select status from public.publishing_jobs where placement_id = 'c8100000-0000-0000-0000-000000000002'), 'published', 'R-3: konfirmasi -> published');
select ok((select next_attempt_at is null from public.publishing_jobs where placement_id = 'c8100000-0000-0000-0000-000000000002'), 'R-3: konfirmasi membersihkan next_attempt_at');
select ok(exists (select 1 from public.published_posts where placement_id = 'c8100000-0000-0000-0000-000000000002'), 'R-3: published_posts tercatat untuk job 2');
-- Job 3: cancel a scheduled job with a stale retry time.
select is((public.create_publishing_job('c8100000-0000-0000-0000-000000000003', '2027-01-01T12:00:00Z', 'Asia/Jakarta') ->> 'ok')::boolean, true, 'R-3: buat job 3 berhasil');
reset role;
update public.publishing_jobs set next_attempt_at = now() - interval '1 hour' where placement_id = 'c8100000-0000-0000-0000-000000000003';
set local role authenticated;
select _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');
select public.cancel_publishing_job((select id from public.publishing_jobs where placement_id = 'c8100000-0000-0000-0000-000000000003'), 'dibatalkan untuk tes R-3');
select is((select status from public.publishing_jobs where placement_id = 'c8100000-0000-0000-0000-000000000003'), 'cancelled', 'R-3: batal -> cancelled');
select ok((select next_attempt_at is null from public.publishing_jobs where placement_id = 'c8100000-0000-0000-0000-000000000003'), 'R-3: batal membersihkan next_attempt_at');
reset role;
rollback;
