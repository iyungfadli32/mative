-- TEMPORARY seed for R-4 live UI verification (koordinator). NOT part of the
-- batch: delete this file (and the seeded org) after verification.
-- Org org-k3-r4v + workspace + brand + channel + content + placement +
-- one analytics snapshot (Nov 2026) with 4 metrics, all owned by test
-- account A (b2e98541-1162-4cc7-9835-603a217e0d1b).
begin;

insert into public.organizations (id, name, slug, status, owner_user_id)
values ('a4b00000-0000-0000-0000-000000000001', 'Org Verifikasi R4', 'org-k3-r4v', 'active', 'b2e98541-1162-4cc7-9835-603a217e0d1b');

insert into public.organization_members (organization_id, user_id, organization_role, membership_status, joined_at)
values ('a4b00000-0000-0000-0000-000000000001', 'b2e98541-1162-4cc7-9835-603a217e0d1b', 'owner', 'active', now());

insert into public.workspaces (id, organization_id, name, slug, timezone)
values ('a4b00000-0000-0000-0000-000000000002', 'a4b00000-0000-0000-0000-000000000001', 'Workspace Verifikasi R4', 'ws-k3-r4v', 'Asia/Jakarta');

insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, brand_scope, joined_at)
values ('a4b00000-0000-0000-0000-000000000002', 'b2e98541-1162-4cc7-9835-603a217e0d1b', 'owner', 'active', null, now());

insert into public.brands (id, workspace_id, name, slug, status)
values ('a4b00000-0000-0000-0000-000000000003', 'a4b00000-0000-0000-0000-000000000002', 'Brand R4V', 'brand-k3-r4v', 'active');

insert into public.social_channels (id, brand_id, platform, account_name, handle, connection_status, timezone)
values ('a4b00000-0000-0000-0000-000000000004', 'a4b00000-0000-0000-0000-000000000003', 'instagram', 'r4v.test', '@r4v.test', 'manual', 'Asia/Jakarta');

insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id, timezone)
values ('a4b00000-0000-0000-0000-000000000005', 'a4b00000-0000-0000-0000-000000000002', 'a4b00000-0000-0000-0000-000000000003', 'Konten R4V', 'idea', 'b2e98541-1162-4cc7-9835-603a217e0d1b', 'Asia/Jakarta');

insert into public.content_placements (id, content_item_id, social_channel_id, distribution_status, timezone)
values ('a4b00000-0000-0000-0000-000000000006', 'a4b00000-0000-0000-0000-000000000005', 'a4b00000-0000-0000-0000-000000000004', 'draft', 'Asia/Jakarta');

insert into public.analytics_snapshots (id, workspace_id, brand_id, source, period_start, period_end, raw_payload_reference, imported_by, created_by)
values ('a4b00000-0000-0000-0000-000000000007', 'a4b00000-0000-0000-0000-000000000002', 'a4b00000-0000-0000-0000-000000000003', 'manual', '2026-11-01', '2026-11-30', 'csv:r4v-verify.csv:4', 'b2e98541-1162-4cc7-9835-603a217e0d1b', 'b2e98541-1162-4cc7-9835-603a217e0d1b');

insert into public.content_metrics (snapshot_id, workspace_id, brand_id, subject_type, subject_id, metric_key, value, unit, source, period_start, period_end, created_by)
values
  ('a4b00000-0000-0000-0000-000000000007', 'a4b00000-0000-0000-0000-000000000002', 'a4b00000-0000-0000-0000-000000000003', 'content_item', 'a4b00000-0000-0000-0000-000000000005', 'reach', 1000, 'akun', 'manual', '2026-11-01', '2026-11-30', 'b2e98541-1162-4cc7-9835-603a217e0d1b'),
  ('a4b00000-0000-0000-0000-000000000007', 'a4b00000-0000-0000-0000-000000000002', 'a4b00000-0000-0000-0000-000000000003', 'content_item', 'a4b00000-0000-0000-0000-000000000005', 'engagements', 120, 'interaksi', 'manual', '2026-11-01', '2026-11-30', 'b2e98541-1162-4cc7-9835-603a217e0d1b'),
  ('a4b00000-0000-0000-0000-000000000007', 'a4b00000-0000-0000-0000-000000000002', 'a4b00000-0000-0000-0000-000000000003', 'placement', 'a4b00000-0000-0000-0000-000000000006', 'reach', 800, 'akun', 'manual', '2026-11-01', '2026-11-30', 'b2e98541-1162-4cc7-9835-603a217e0d1b'),
  ('a4b00000-0000-0000-0000-000000000007', 'a4b00000-0000-0000-0000-000000000002', 'a4b00000-0000-0000-0000-000000000003', 'placement', 'a4b00000-0000-0000-0000-000000000006', 'engagements', 90, 'interaksi', 'manual', '2026-11-01', '2026-11-30', 'b2e98541-1162-4cc7-9835-603a217e0d1b');

commit;

select 'seed_org' as k, count(*) as n from public.organizations where slug = 'org-k3-r4v';
select 'seed_metrics' as k, count(*) as n from public.content_metrics where workspace_id = 'a4b00000-0000-0000-0000-000000000002';
select 'seed_snapshots' as k, count(*) as n from public.analytics_snapshots where workspace_id = 'a4b00000-0000-0000-0000-000000000002';
