-- TEMPORARY seed v2 for R-4 live UI verification (koordinator). NOT part of
-- the batch: delete this file (and the seeded org) after verification.
-- v2 fixes: all IDs are real gen_random_uuid() v4 IDs (zod v4 .uuid() in the
-- export endpoint rejects the v0-style synthetic IDs of seed v1), and adds
-- a campaign + campaign_metrics so the campaign report's Sumber column can
-- be verified live. Deletes the v1 seed org first (same slug).
do $$
declare
  v_org uuid := gen_random_uuid();
  v_ws uuid := gen_random_uuid();
  v_brand uuid := gen_random_uuid();
  v_channel uuid := gen_random_uuid();
  v_content uuid := gen_random_uuid();
  v_placement uuid := gen_random_uuid();
  v_snapshot uuid := gen_random_uuid();
  v_campaign uuid := gen_random_uuid();
  v_a uuid := 'b2e98541-1162-4cc7-9835-603a217e0d1b'::uuid;
begin
  delete from public.organizations where slug = 'org-k3-r4v';

  insert into public.organizations (id, name, slug, status, owner_user_id)
  values (v_org, 'Org Verifikasi R4', 'org-k3-r4v', 'active', v_a);

  insert into public.organization_members (organization_id, user_id, organization_role, membership_status, joined_at)
  values (v_org, v_a, 'owner', 'active', now());

  insert into public.workspaces (id, organization_id, name, slug, timezone)
  values (v_ws, v_org, 'Workspace Verifikasi R4', 'ws-k3-r4v', 'Asia/Jakarta');

  insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, brand_scope, joined_at)
  values (v_ws, v_a, 'owner', 'active', null, now());

  insert into public.brands (id, workspace_id, name, slug, status)
  values (v_brand, v_ws, 'Brand R4V', 'brand-k3-r4v', 'active');

  insert into public.social_channels (id, brand_id, platform, account_name, handle, connection_status, timezone)
  values (v_channel, v_brand, 'instagram', 'r4v.test', '@r4v.test', 'manual', 'Asia/Jakarta');

  insert into public.campaigns (id, workspace_id, name, status, owner_user_id)
  values (v_campaign, v_ws, 'Campaign R4V', 'active', v_a);

  insert into public.campaign_brands (campaign_id, brand_id)
  values (v_campaign, v_brand);

  insert into public.content_items (id, workspace_id, brand_id, campaign_id, title, production_status, owner_user_id, timezone)
  values (v_content, v_ws, v_brand, v_campaign, 'Konten R4V', 'idea', v_a, 'Asia/Jakarta');

  insert into public.content_placements (id, content_item_id, social_channel_id, distribution_status, timezone)
  values (v_placement, v_content, v_channel, 'draft', 'Asia/Jakarta');

  insert into public.analytics_snapshots (id, workspace_id, brand_id, source, period_start, period_end, raw_payload_reference, imported_by, created_by)
  values (v_snapshot, v_ws, v_brand, 'manual', '2026-11-01', '2026-11-30', 'csv:r4v-verify.csv:4', v_a, v_a);

  insert into public.content_metrics (snapshot_id, workspace_id, brand_id, subject_type, subject_id, metric_key, value, unit, source, period_start, period_end, created_by)
  values
    (v_snapshot, v_ws, v_brand, 'content_item', v_content, 'reach', 1000, 'akun', 'manual', '2026-11-01', '2026-11-30', v_a),
    (v_snapshot, v_ws, v_brand, 'content_item', v_content, 'engagements', 120, 'interaksi', 'manual', '2026-11-01', '2026-11-30', v_a),
    (v_snapshot, v_ws, v_brand, 'placement', v_placement, 'reach', 800, 'akun', 'manual', '2026-11-01', '2026-11-30', v_a),
    (v_snapshot, v_ws, v_brand, 'placement', v_placement, 'engagements', 90, 'interaksi', 'manual', '2026-11-01', '2026-11-30', v_a);

  insert into public.campaign_metrics (snapshot_id, workspace_id, brand_id, campaign_id, metric_key, value, unit, source, aggregation_rule, period_start, period_end, created_by)
  values
    (v_snapshot, v_ws, v_brand, v_campaign, 'reach', 1800, 'akun', 'manual', 'manual seed r4v', '2026-11-01', '2026-11-30', v_a),
    (v_snapshot, v_ws, v_brand, v_campaign, 'engagements', 210, 'interaksi', 'manual', 'manual seed r4v', '2026-11-01', '2026-11-30', v_a);

  raise notice 'SEED_IDS org=% ws=% brand=% campaign=% snapshot=%', v_org, v_ws, v_brand, v_campaign, v_snapshot;
end $$;

select 'seed_org' as k, count(*) as n from public.organizations where slug = 'org-k3-r4v';
select 'seed_metrics' as k, count(*) as n from public.content_metrics where workspace_id in (select id from public.workspaces where slug = 'ws-k3-r4v');
select 'seed_campaign_metrics' as k, count(*) as n from public.campaign_metrics where workspace_id in (select id from public.workspaces where slug = 'ws-k3-r4v');
