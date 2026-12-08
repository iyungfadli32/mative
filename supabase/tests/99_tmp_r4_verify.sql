-- 99_tmp_r4_verify.sql — VERIFIKASI SEMENTARA Batch R-4 (HAPUS sesudah jalan).
-- Bukan pgTAP (tanpa begin/rollback): setup -> verifikasi -> cleanup, semua
-- ter-commit. Bila gagal di tengah, jalankan file cleanup terpisah.
-- Org uji: org-k3-r4.
delete from public.organizations where slug = 'org-k3-r4';
insert into public.organizations (id, name, slug, owner_user_id) values ('a9400000-0000-0000-0000-000000000001', 'Org R4 Uji', 'org-k3-r4', '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.workspaces (id, organization_id, name, slug, timezone) values ('b9400000-0000-0000-0000-000000000001', 'a9400000-0000-0000-0000-000000000001', 'Workspace R4', 'ws-k3-r4', 'Asia/Jakarta');
insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, joined_at) values ('b9400000-0000-0000-0000-000000000001', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'owner', 'active', now());
insert into public.brands (id, workspace_id, name, slug) values ('e9400000-0000-0000-0000-000000000001', 'b9400000-0000-0000-0000-000000000001', 'Brand R4', 'brand-k3-r4');
insert into public.social_channels (id, brand_id, platform, account_name, handle, connection_status) values ('e9500000-0000-0000-0000-000000000001', 'e9400000-0000-0000-0000-000000000001', 'instagram', 'Akun R4', '@akun-r4', 'manual');
insert into public.analytics_snapshots (id, workspace_id, brand_id, source, period_start, period_end, retrieved_at, raw_payload_reference, created_by) values ('59400000-0000-0000-0000-000000000001', 'b9400000-0000-0000-0000-000000000001', 'e9400000-0000-0000-0000-000000000001', 'manual', '2026-11-01', '2026-11-30', now(), 'csv:r4-live.csv:3', '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id, timezone) values ('d9400000-0000-0000-0000-000000000001', 'b9400000-0000-0000-0000-000000000001', 'e9400000-0000-0000-0000-000000000001', 'Konten R4', 'approved', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'Asia/Jakarta');
insert into public.content_placements (id, content_item_id, social_channel_id, platform_format, scheduled_at, distribution_status, timezone) values ('c9400000-0000-0000-0000-000000000001', 'd9400000-0000-0000-0000-000000000001', 'e9500000-0000-0000-0000-000000000001', 'reel', '2026-11-15T10:00:00Z', 'draft', 'Asia/Jakarta');
insert into public.content_metrics (id, snapshot_id, workspace_id, brand_id, subject_type, subject_id, metric_key, value, unit, period_start, period_end) values
  ('a9500000-0000-0000-0000-000000000001', '59400000-0000-0000-0000-000000000001', 'b9400000-0000-0000-0000-000000000001', 'e9400000-0000-0000-0000-000000000001', 'content_item', 'd9400000-0000-0000-0000-000000000001', 'reach', 100, 'akun', '2026-11-01', '2026-11-30'),
  ('a9500000-0000-0000-0000-000000000002', '59400000-0000-0000-0000-000000000001', 'b9400000-0000-0000-0000-000000000001', 'e9400000-0000-0000-0000-000000000001', 'placement', 'c9400000-0000-0000-0000-000000000001', 'reach', 50, 'akun', '2026-11-01', '2026-11-30');
-- R4-VERIFY-1: objek migrasi 0054 ada.
select 'R4-VERIFY-1 triggers=' || count(*)::text from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and t.tgname in ('trg_delete_placement_metrics', 'trg_delete_content_item_metrics', 'trg_delete_published_post_metrics');
select 'R4-VERIFY-1b fn_security_definer=' || prosecdef::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'delete_orphan_content_metrics';
-- R4-VERIFY-2: predikat backfill 0054 bekerja di data live — sisipkan 1 metrik yatim lalu jalankan predikat yang sama.
insert into public.content_metrics (id, snapshot_id, workspace_id, brand_id, subject_type, subject_id, metric_key, value, unit, period_start, period_end) values ('a9500000-0000-0000-0000-000000000099', '59400000-0000-0000-0000-000000000001', 'b9400000-0000-0000-0000-000000000001', 'e9400000-0000-0000-0000-000000000001', 'placement', 'c94fffff-ffff-ffff-ffff-ffffffffffff', 'reach', 9, 'akun', '2026-11-01', '2026-11-30');
select 'R4-VERIFY-2 orphan_sebelum=' || count(*)::text from public.content_metrics where workspace_id = 'b9400000-0000-0000-0000-000000000001' and subject_type = 'placement' and not exists (select 1 from public.content_placements cp where cp.id = subject_id);
delete from public.content_metrics cm
where cm.workspace_id = 'b9400000-0000-0000-0000-000000000001'
  and ((cm.subject_type = 'placement' and not exists (select 1 from public.content_placements cp where cp.id = cm.subject_id))
    or (cm.subject_type = 'content_item' and not exists (select 1 from public.content_items ci where ci.id = cm.subject_id and ci.deleted_at is null))
    or (cm.subject_type = 'published_post' and not exists (select 1 from public.published_posts pp where pp.id = cm.subject_id)));
select 'R4-VERIFY-2 orphan_sesudah=' || count(*)::text from public.content_metrics where workspace_id = 'b9400000-0000-0000-0000-000000000001' and subject_type = 'placement' and not exists (select 1 from public.content_placements cp where cp.id = subject_id);
-- R4-VERIFY-3: trigger live — hapus placement -> metrik placement hilang, metrik konten tetap.
delete from public.content_placements where id = 'c9400000-0000-0000-0000-000000000001';
select 'R4-VERIFY-3 metrik_placement=' || count(*)::text from public.content_metrics where subject_type = 'placement' and subject_id = 'c9400000-0000-0000-0000-000000000001';
select 'R4-VERIFY-3 metrik_konten=' || count(*)::text from public.content_metrics where subject_type = 'content_item' and subject_id = 'd9400000-0000-0000-0000-000000000001';
-- R4-VERIFY-4: semantik hitung F-16 (penyebut = semua subject terlihat) di workspace uji.
select 'R4-VERIFY-4 items=' || count(*)::text from public.content_items where workspace_id = 'b9400000-0000-0000-0000-000000000001' and deleted_at is null;
select 'R4-VERIFY-4 placements=' || count(*)::text from public.content_placements cp join public.content_items ci on ci.id = cp.content_item_id where ci.workspace_id = 'b9400000-0000-0000-0000-000000000001' and ci.deleted_at is null;
select 'R4-VERIFY-4 posts=' || count(*)::text from public.published_posts pp join public.content_placements cp on cp.id = pp.placement_id join public.content_items ci on ci.id = cp.content_item_id where ci.workspace_id = 'b9400000-0000-0000-0000-000000000001' and ci.deleted_at is null;
-- CLEANUP: hapus org uji (cascade) + verifikasi residu.
delete from public.organizations where slug = 'org-k3-r4';
select 'R4-CLEANUP residue_org=' || count(*)::text from public.organizations where slug like 'org-e2e-%' or slug like 'org-k1-%' or slug like 'org-k1r-%' or slug like 'org-k2-%' or slug like 'org-k3-%' or slug like 'org-p6-%' or slug like 'org-p3-%';
select 'R4-CLEANUP seed_contoh_studio=' || count(*)::text from public.organizations where slug = 'contoh-studio-sample';
select 'R4-CLEANUP seed_workspace_contoh=' || count(*)::text from public.workspaces where slug = 'workspace-contoh-sample';
select 'R4-CLEANUP seed_clipper=' || count(*)::text from public.organizations where slug = 'clipper';
select 'R4-CLEANUP metrics_total=' || count(*)::text from public.content_metrics;
select 'R4-CLEANUP approval_requests=' || count(*)::text from public.approval_requests;
select 'R4-CLEANUP org_k3_r4=' || count(*)::text from public.organizations where slug = 'org-k3-r4';
