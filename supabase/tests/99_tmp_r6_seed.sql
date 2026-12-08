-- TEMPORARY seed for R-6 live UI verification (koordinator). NOT part of
-- the batch: delete this file (and the seeded org) after verification.
-- Org org-k3-r6v + workspace + A (owner) + brand + channel + 4 konten +
-- 4 placement + 4 publishing job (status ready/sending/failed/published =
-- 4 tone badge berbeda) agar StatusBadge R-2 bisa dilihat live di /publishing.
do $$
declare
  v_org uuid := gen_random_uuid();
  v_ws uuid := gen_random_uuid();
  v_brand uuid := gen_random_uuid();
  v_ch uuid := gen_random_uuid();
  v_a uuid := 'b2e98541-1162-4cc7-9835-603a217e0d1b'::uuid;
  v_item uuid;
  v_pl uuid;
  v_statuses text[] := array['ready','sending','failed','published'];
  i int;
begin
  delete from public.organizations where slug = 'org-k3-r6v';

  insert into public.organizations (id, name, slug, status, owner_user_id)
  values (v_org, 'Org Verifikasi R6', 'org-k3-r6v', 'active', v_a);

  insert into public.organization_members (organization_id, user_id, organization_role, membership_status, joined_at)
  values (v_org, v_a, 'owner', 'active', now());

  insert into public.workspaces (id, organization_id, name, slug, timezone)
  values (v_ws, v_org, 'Workspace Verifikasi R6', 'ws-k3-r6v', 'Asia/Jakarta');

  insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, brand_scope, joined_at)
  values (v_ws, v_a, 'owner', 'active', null, now());

  insert into public.brands (id, workspace_id, name, slug, status)
  values (v_brand, v_ws, 'Brand R6V', 'brand-k3-r6v', 'active');

  insert into public.social_channels (id, brand_id, platform, account_name, handle, connection_status, timezone)
  values (v_ch, v_brand, 'instagram', 'Akun R6V', '@r6v.test', 'manual', 'Asia/Jakarta');

  for i in 1..4 loop
    v_item := gen_random_uuid();
    v_pl := gen_random_uuid();
    insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id)
    values (v_item, v_ws, v_brand, 'Konten R6V ' || i, 'approved', v_a);
    insert into public.content_placements (id, content_item_id, social_channel_id, distribution_status, scheduled_at, timezone)
    values (v_pl, v_item, v_ch, 'ready', now() + (i || ' days')::interval, 'Asia/Jakarta');
    insert into public.publishing_jobs (workspace_id, placement_id, status, scheduled_at, timezone, idempotency_key, created_by)
    values (v_ws, v_pl, v_statuses[i], now() + (i || ' days')::interval, 'Asia/Jakarta', 'pub:' || v_pl || ':immediate', v_a);
  end loop;

  raise notice 'SEED_IDS org=% ws=%', v_org, v_ws;
end $$;

select 'seed_jobs' as k, count(*) as n from public.publishing_jobs where workspace_id in (select id from public.workspaces where slug = 'ws-k3-r6v');
select 'seed_job_statuses' as k, status, count(*) as n from public.publishing_jobs where workspace_id in (select id from public.workspaces where slug = 'ws-k3-r6v') group by status order by status;
