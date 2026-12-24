-- 99_tmp_k4_seed.sql — SEMENTARA, verifikasi live putaran P1-18/19/20/21 (24 Des 2026).
-- Organisasi uji org-k4-fx; akun uji A owner, B approver. Hapus sesudah verifikasi
-- (cleanup org cascade + hapus file ini).
-- Pola fixture mengikuti supabase/tests/33_followup_p1_18_21.sql.
begin;

insert into public.organizations (id, name, slug, owner_user_id)
values ('e9500000-0000-4000-8000-000000000001', 'Org K4 FX', 'org-k4-fx',
        'b2e98541-1162-4cc7-9835-603a217e0d1b');
insert into public.workspaces (id, organization_id, name, slug, timezone)
values ('e9500000-0000-4000-8000-000000000002', 'e9500000-0000-4000-8000-000000000001',
        'Workspace Verifikasi P1-18-21', 'ws-k4-fx', 'Asia/Jakarta');
insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, brand_scope)
values
  ('e9500000-0000-4000-8000-000000000002', 'b2e98541-1162-4cc7-9835-603a217e0d1b', 'owner', 'active', null),
  ('e9500000-0000-4000-8000-000000000002', '8fb5b250-78a6-4776-b8e8-9bcedeceffa3', 'approver', 'active', null);
insert into public.brands (id, workspace_id, name, slug)
values ('e9500000-0000-4000-8000-000000000010', 'e9500000-0000-4000-8000-000000000002',
        'Brand FX4', 'brand-fx4');
insert into public.social_channels (id, brand_id, platform, account_name)
values ('e9500000-0000-4000-8000-000000000020', 'e9500000-0000-4000-8000-000000000010',
        'instagram', '@fx4.test');
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id)
values
  ('e9500000-0000-4000-8000-000000000030', 'e9500000-0000-4000-8000-000000000002',
   'e9500000-0000-4000-8000-000000000010', 'Konten FX-7', 'editing',
   'b2e98541-1162-4cc7-9835-603a217e0d1b'),
  ('e9500000-0000-4000-8000-000000000031', 'e9500000-0000-4000-8000-000000000002',
   'e9500000-0000-4000-8000-000000000010', 'Konten FX-8', 'editing',
   'b2e98541-1162-4cc7-9835-603a217e0d1b');
insert into public.content_versions (id, content_item_id, version_number, created_by)
values
  ('e9500000-0000-4000-8000-000000000040', 'e9500000-0000-4000-8000-000000000030', 1,
   'b2e98541-1162-4cc7-9835-603a217e0d1b'),
  ('e9500000-0000-4000-8000-000000000041', 'e9500000-0000-4000-8000-000000000031', 1,
   'b2e98541-1162-4cc7-9835-603a217e0d1b');
insert into public.approval_workflows (id, workspace_id, name, is_default, created_by)
values ('e9500000-0000-4000-8000-000000000050', 'e9500000-0000-4000-8000-000000000002',
        'Workflow K4', true, 'b2e98541-1162-4cc7-9835-603a217e0d1b');
insert into public.approval_steps (id, workflow_id, step_order, step_type, assignee_role, required_count)
values ('e9500000-0000-4000-8000-000000000051', 'e9500000-0000-4000-8000-000000000050',
        1, 'sequential', 'approver', 1);
insert into public.content_placements (id, content_item_id, social_channel_id, platform_format, distribution_status, scheduled_at, timezone)
values ('e9500000-0000-4000-8000-000000000060', 'e9500000-0000-4000-8000-000000000030',
        'e9500000-0000-4000-8000-000000000020', 'reel', 'draft',
        '2027-01-10T03:00:00Z', 'Asia/Jakarta');
insert into public.placement_versions (id, placement_id, version_number, payload_snapshot)
values ('e9500000-0000-4000-8000-000000000080', 'e9500000-0000-4000-8000-000000000060', 1, '{}'::jsonb);

select 'seed_org' as cek, count(*) as jumlah from public.organizations where slug = 'org-k4-fx'
union all
select 'seed_ws', count(*) from public.workspaces where slug = 'ws-k4-fx'
union all
select 'seed_members', count(*) from public.workspace_members
 where workspace_id = 'e9500000-0000-4000-8000-000000000002'
union all
select 'seed_contents', count(*) from public.content_items
 where workspace_id = 'e9500000-0000-4000-8000-000000000002';

commit;
