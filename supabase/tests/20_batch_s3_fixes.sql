-- 20_batch_s3_fixes.sql
-- psql "$DATABASE_URL" -f supabase/tests/20_batch_s3_fixes.sql
-- user_a = owner workspace, user_b = creator workspace yang sama.
-- Batch S-3, temuan S-12: kind + placement_id di content_status_events.
-- Menguji: default kind=production, check kind, FK placement_id,
-- RPC change_placement_distribution mencatat kind + placement_id,
-- predikat backfill, dan on delete set null.
begin;
select plan(13);

create or replace function _set_user(p_user uuid, p_email text default 'test@example.com')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email)::text, true);
$$;

-- Log hasil RPC / insert per kasus; hasilnya dicek dari log.
create table rpc_log(case_name text primary key, ok boolean, message text);
grant all on rpc_log to authenticated;

create table insert_log(case_name text primary key, ok boolean, message text);
grant all on insert_log to authenticated;

create or replace function try_dist(p_case text, p_user uuid, p_placement uuid, p_to text, p_reason text default null)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_res jsonb;
begin
  perform _set_user(p_user);
  select public.change_placement_distribution(p_placement, p_to, p_reason) into v_res;
  insert into rpc_log values (p_case, (v_res ->> 'ok')::boolean, v_res ->> 'message');
  exception when others then
    insert into rpc_log values (p_case, false, 'ERROR: ' || sqlerrm);
end
$$;

create or replace function try_insert_event(p_case text, p_item uuid, p_from text, p_to text, p_kind text, p_reason text, p_placement uuid, p_actor uuid)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  insert into public.content_status_events (content_item_id, from_status, to_status, actor_user_id, reason, kind, placement_id)
  values (p_item, p_from, p_to, p_actor, p_reason, p_kind, p_placement);
  insert into insert_log values (p_case, true, 'insert ok');
  exception when others then
    insert into insert_log values (p_case, false, 'ERROR: ' || sqlerrm);
end
$$;

create or replace function try_insert_event_default(p_case text, p_item uuid, p_from text, p_to text, p_reason text, p_actor uuid)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  insert into public.content_status_events (content_item_id, from_status, to_status, actor_user_id, reason)
  values (p_item, p_from, p_to, p_actor, p_reason);
  insert into insert_log values (p_case, true, 'insert ok');
  exception when others then
    insert into insert_log values (p_case, false, 'ERROR: ' || sqlerrm);
end
$$;

-- Fixture (dibuat sebagai postgres, lolos RLS).
insert into public.organizations (id, name, slug, owner_user_id) values
  ('c9100000-0000-0000-0000-000000000001', 'org batch s-3', 'org-batch-s3', '094e8752-eef4-4f0e-b6ae-2d5813445018')
  on conflict (id) do nothing;
insert into public.organization_members (organization_id, user_id, organization_role, membership_status, joined_at) values
  ('c9100000-0000-0000-0000-000000000001', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'owner', 'active', now());
insert into public.workspaces (id, organization_id, name, slug, timezone) values
  ('c9100000-0000-0000-0000-000000000002', 'c9100000-0000-0000-0000-000000000001', 'Workspace Batch S3', 'ws-batch-s3', 'Asia/Jakarta');
insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, joined_at) values
  ('c9100000-0000-0000-0000-000000000002', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'owner', 'active', now());
insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, joined_at) values
  ('c9100000-0000-0000-0000-000000000002', 'aabb1dab-77c1-4659-af0e-c703c9de279c', 'creator', 'active', now());
insert into public.brands (id, workspace_id, name, slug, status) values
  ('c9100000-0000-0000-0000-000000000003', 'c9100000-0000-0000-0000-000000000002', 'Brand S3', 'brand-s3', 'active');
insert into public.social_channels (id, brand_id, platform) values
  ('c9100000-0000-0000-0000-000000000004', 'c9100000-0000-0000-0000-000000000003', 'instagram');
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id) values
  ('c9100000-0000-0000-0000-000000000005', 'c9100000-0000-0000-0000-000000000002', 'c9100000-0000-0000-0000-000000000003', 'Konten S3', 'idea', '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.content_placements (id, content_item_id, social_channel_id) values
  ('c9100000-0000-0000-0000-000000000006', 'c9100000-0000-0000-0000-000000000005', 'c9100000-0000-0000-0000-000000000004');

-- S-12: default kind.
select try_insert_event_default('s12-default-kind', 'c9100000-0000-0000-0000-000000000005'::uuid, 'internal_review', 'approved', 'kasus default S-3', '094e8752-eef4-4f0e-b6ae-2d5813445018');
select is((select kind from public.content_status_events where reason = 'kasus default S-3'), 'production', 'S-12: event tanpa kind memakai default production.');

-- S-12: check kind menolak nilai di luar production/distribution.
select try_insert_event('s12-check-kind', 'c9100000-0000-0000-0000-000000000005'::uuid, 'idea', 'brief', 'bogus', 'kasus check kind', null, '094e8752-eef4-4f0e-b6ae-2d5813445018');
select is((select ok from insert_log where case_name = 's12-check-kind'), false, 'S-12: kind di luar production/distribution ditolak check constraint.');

-- S-12: FK placement_id menolak placement yang tidak ada.
select try_insert_event('s12-fk-placement', 'c9100000-0000-0000-0000-000000000005'::uuid, 'draft', 'ready', 'distribution', 'kasus fk placement', 'c9100000-0000-0000-0000-000000000099'::uuid, '094e8752-eef4-4f0e-b6ae-2d5813445018');
select is((select ok from insert_log where case_name = 's12-fk-placement'), false, 'S-12: placement_id yang tidak ada ditolak foreign key.');

-- S-12: RPC mencatat kind + placement_id.
select try_dist('s12-rpc-draft-ready', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'c9100000-0000-0000-0000-000000000006'::uuid, 'ready', 'uji S-3');
select is((select ok from rpc_log where case_name = 's12-rpc-draft-ready'), true, 'S-12: RPC draft ke ready berhasil.');
select try_dist('s12-rpc-ready-scheduled', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'c9100000-0000-0000-0000-000000000006'::uuid, 'scheduled_locally');
select is((select ok from rpc_log where case_name = 's12-rpc-ready-scheduled'), true, 'S-12: RPC ready ke scheduled_locally berhasil.');
select ok((select kind = 'distribution' and placement_id = 'c9100000-0000-0000-0000-000000000006'::uuid and from_status = 'draft' and to_status = 'ready' from public.content_status_events where reason = 'distribusi: uji S-3'), 'S-12: event draft ke ready ber-kind distribution dengan placement_id dan from/to yang benar.');
select ok((select kind = 'distribution' and placement_id = 'c9100000-0000-0000-0000-000000000006'::uuid and from_status = 'ready' and to_status = 'scheduled_locally' from public.content_status_events where to_status = 'scheduled_locally' and content_item_id = 'c9100000-0000-0000-0000-000000000005'::uuid), 'S-12: event ready ke scheduled_locally ber-kind distribution dengan placement_id dan from/to yang benar.');

-- S-12: predikat backfill (simulasi baris lama, lalu jalankan predikat yang sama dengan migrasi).
select try_insert_event('s12-backfill-lama', 'c9100000-0000-0000-0000-000000000005'::uuid, 'draft', 'ready', 'production', 'distribusi: lama', null, '094e8752-eef4-4f0e-b6ae-2d5813445018');
select try_insert_event('s12-backfill-produksi', 'c9100000-0000-0000-0000-000000000005'::uuid, 'internal_review', 'approved', 'production', 'kasus produksi S-3', null, '094e8752-eef4-4f0e-b6ae-2d5813445018');
update public.content_status_events
set kind = 'distribution'
where reason like 'distribusi: %'
   or to_status in ('draft', 'ready', 'scheduled_locally', 'sending', 'uploaded_or_draft_created', 'published', 'failed', 'needs_manual_action')
   or from_status in ('draft', 'ready', 'scheduled_locally', 'sending', 'uploaded_or_draft_created', 'published', 'failed', 'needs_manual_action');
select is((select kind from public.content_status_events where reason = 'distribusi: lama'), 'distribution', 'S-12: backfill menandai event distribusi lama sebagai distribution.');
select is((select kind from public.content_status_events where reason = 'kasus produksi S-3'), 'production', 'S-12: backfill membiarkan event produksi sebagai production.');

-- S-12: RPC tetap menolak pengguna tanpa akses, status tak dikenal, dan placement tak ada.
select try_dist('s12-rpc-tanpa-akses', 'c9100000-0000-0000-0000-0000000000c3'::uuid, 'c9100000-0000-0000-0000-000000000006'::uuid, 'sending');
select is((select ok from rpc_log where case_name = 's12-rpc-tanpa-akses'), false, 'S-12: RPC ditolak untuk pengguna tanpa akses ke placement.');
select try_dist('s12-rpc-status-ngawur', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'c9100000-0000-0000-0000-000000000006'::uuid, 'ngawur');
select is((select ok from rpc_log where case_name = 's12-rpc-status-ngawur'), false, 'S-12: RPC ditolak untuk status distribusi tak dikenal.');
select try_dist('s12-rpc-placement-tak-ada', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'c9100000-0000-0000-0000-000000000099'::uuid, 'ready');
select is((select ok from rpc_log where case_name = 's12-rpc-placement-tak-ada'), false, 'S-12: RPC ditolak untuk placement yang tidak ada.');

-- S-12: hapus placement membuat placement_id event menjadi null (on delete set null).
delete from public.content_placements where id = 'c9100000-0000-0000-0000-000000000006'::uuid;
select ok((select count(*) = 2 and bool_and(placement_id is null) and bool_and(kind = 'distribution') from public.content_status_events where content_item_id = 'c9100000-0000-0000-0000-000000000005'::uuid and reason in ('distribusi: uji S-3', 'distribusi: perubahan status distribusi placement')), 'S-12: hapus placement membuat placement_id event null, kind tetap distribution.');

select * from finish();
rollback;
