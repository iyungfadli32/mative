-- 30_batch_r4_analytics_orphan_metrics.sql
-- Batch R-4 (f) F-19: metrik subject yang dihapus ikut terhapus — trigger
-- AFTER DELETE pada placement/konten/postingan + soft_delete_content_item
-- ikut menghapus metrik milik item yang di-soft-delete.
-- Follows supabase/tests/29_publishing_r3_timeouts_queue.sql:
-- begin...rollback, _set_user(), fixtures inside the transaction.
-- Prerequisite: migration 0054 applied on the target database.
begin;
select plan(14);
create or replace function public._set_user(p_user uuid, p_email text default 'test@example.com')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email)::text, true);
$$;
-- Fixture: org/workspace/brand/channel (prefix 9).
insert into public.organizations (id, name, slug, owner_user_id) values ('a9000000-0000-0000-0000-000000000001', 'Org A9 (sample test)', 'org-a9-test', '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.workspaces (id, organization_id, name, slug, timezone) values ('b9000000-0000-0000-0000-000000000001', 'a9000000-0000-0000-0000-000000000001', 'Workspace A9', 'ws-a9-test', 'Asia/Jakarta');
insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, joined_at) values ('b9000000-0000-0000-0000-000000000001', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'owner', 'active', now());
insert into public.brands (id, workspace_id, name, slug) values ('e9000000-0000-0000-0000-000000000001', 'b9000000-0000-0000-0000-000000000001', 'Brand A9', 'brand-a9');
insert into public.social_channels (id, brand_id, platform, account_name, handle, connection_status) values ('e9100000-0000-0000-0000-000000000001', 'e9000000-0000-0000-0000-000000000001', 'instagram', 'Akun A9', '@akun-a9', 'manual');
insert into public.analytics_snapshots (id, workspace_id, brand_id, source, period_start, period_end, retrieved_at, raw_payload_reference, created_by) values ('s9000000-0000-0000-0000-000000000001', 'b9000000-0000-0000-0000-000000000001', 'e9000000-0000-0000-0000-000000000001', 'manual', '2026-11-01', '2026-11-30', now(), 'csv:r4-test.csv:5', '094e8752-eef4-4f0e-b6ae-2d5813445018');
-- Item 1 + placement p1 + postingan pp1; item 2 + placement p2.
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id, timezone) values ('d9000000-0000-0000-0000-000000000001', 'b9000000-0000-0000-0000-000000000001', 'e9000000-0000-0000-0000-000000000001', 'Konten A9-1', 'approved', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'Asia/Jakarta');
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id, timezone) values ('d9000000-0000-0000-0000-000000000002', 'b9000000-0000-0000-0000-000000000001', 'e9000000-0000-0000-0000-000000000001', 'Konten A9-2', 'approved', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'Asia/Jakarta');
insert into public.content_placements (id, content_item_id, social_channel_id, platform_format, scheduled_at, distribution_status, timezone) values ('c9000000-0000-0000-0000-000000000001', 'd9000000-0000-0000-0000-000000000001', 'e9100000-0000-0000-0000-000000000001', 'reel', '2026-11-15T10:00:00Z', 'draft', 'Asia/Jakarta');
insert into public.content_placements (id, content_item_id, social_channel_id, platform_format, scheduled_at, distribution_status, timezone) values ('c9000000-0000-0000-0000-000000000002', 'd9000000-0000-0000-0000-000000000002', 'e9100000-0000-0000-0000-000000000001', 'reel', '2026-11-15T10:00:00Z', 'draft', 'Asia/Jakarta');
insert into public.published_posts (id, workspace_id, placement_id, canonical_url, published_at) values ('f9000000-0000-0000-0000-000000000001', 'b9000000-0000-0000-0000-000000000001', 'c9000000-0000-0000-0000-000000000001', 'https://instagram.com/p/r4-test-1', '2026-11-15T10:00:00Z');
-- Metrik: satu reach per subject (5 baris).
insert into public.content_metrics (id, snapshot_id, workspace_id, brand_id, subject_type, subject_id, metric_key, value, unit, period_start, period_end) values
  ('a9100000-0000-0000-0000-000000000001', 's9000000-0000-0000-0000-000000000001', 'b9000000-0000-0000-0000-000000000001', 'e9000000-0000-0000-0000-000000000001', 'content_item', 'd9000000-0000-0000-0000-000000000001', 'reach', 100, 'akun', '2026-11-01', '2026-11-30'),
  ('a9100000-0000-0000-0000-000000000002', 's9000000-0000-0000-0000-000000000001', 'b9000000-0000-0000-0000-000000000001', 'e9000000-0000-0000-0000-000000000001', 'placement', 'c9000000-0000-0000-0000-000000000001', 'reach', 50, 'akun', '2026-11-01', '2026-11-30'),
  ('a9100000-0000-0000-0000-000000000003', 's9000000-0000-0000-0000-000000000001', 'b9000000-0000-0000-0000-000000000001', 'e9000000-0000-0000-0000-000000000001', 'published_post', 'f9000000-0000-0000-0000-000000000001', 'reach', 25, 'akun', '2026-11-01', '2026-11-30'),
  ('a9100000-0000-0000-0000-000000000004', 's9000000-0000-0000-0000-000000000001', 'b9000000-0000-0000-0000-000000000001', 'e9000000-0000-0000-0000-000000000001', 'content_item', 'd9000000-0000-0000-0000-000000000002', 'reach', 200, 'akun', '2026-11-01', '2026-11-30'),
  ('a9100000-0000-0000-0000-000000000005', 's9000000-0000-0000-0000-000000000001', 'b9000000-0000-0000-0000-000000000001', 'e9000000-0000-0000-0000-000000000001', 'placement', 'c9000000-0000-0000-0000-000000000002', 'reach', 75, 'akun', '2026-11-01', '2026-11-30');
-- F-19: trigger + SECURITY DEFINER ada.
select ok(exists (select 1 from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relname = 'content_placements' and t.tgname = 'trg_delete_placement_metrics'), 'F-19: trigger trg_delete_placement_metrics ada');
select ok(exists (select 1 from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relname = 'content_items' and t.tgname = 'trg_delete_content_item_metrics'), 'F-19: trigger trg_delete_content_item_metrics ada');
select ok(exists (select 1 from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relname = 'published_posts' and t.tgname = 'trg_delete_published_post_metrics'), 'F-19: trigger trg_delete_published_post_metrics ada');
select ok((select prosecdef from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'delete_orphan_content_metrics'), 'F-19: fungsi trigger SECURITY DEFINER (content_metrics_no_delete melarang hapus invoker)');
-- Hapus postingan pp1 dulu (placement ber-postingan tidak boleh dihapus — trigger 0028).
delete from public.published_posts where id = 'f9000000-0000-0000-0000-000000000001';
select is((select count(*)::int from public.content_metrics where subject_type = 'published_post' and subject_id = 'f9000000-0000-0000-0000-000000000001'), 0, 'F-19: hapus postingan -> metrik postingan ikut terhapus');
select is((select count(*)::int from public.content_metrics where subject_type = 'placement' and subject_id = 'c9000000-0000-0000-0000-000000000001'), 1, 'F-19: metrik placement lain tidak ikut terhapus');
-- Hapus placement p1.
delete from public.content_placements where id = 'c9000000-0000-0000-0000-000000000001';
select is((select count(*)::int from public.content_metrics where subject_type = 'placement' and subject_id = 'c9000000-0000-0000-0000-000000000001'), 0, 'F-19: hapus placement -> metrik placement ikut terhapus');
select is((select count(*)::int from public.content_metrics where subject_type = 'content_item' and subject_id = 'd9000000-0000-0000-0000-000000000001'), 1, 'F-19: metrik konten induk tidak ikut terhapus');
-- Soft-delete item2 sebagai owner (authenticated + JWT).
set local role authenticated;
select _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');
select is((public.soft_delete_content_item('d9000000-0000-0000-0000-000000000002', 'tes R-4') ->> 'ok')::boolean, true, 'F-19: soft_delete_content_item item2 ok');
reset role;
select is((select count(*)::int from public.content_metrics where subject_type = 'content_item' and subject_id = 'd9000000-0000-0000-0000-000000000002'), 0, 'F-19: soft-delete konten -> metrik konten ikut terhapus');
select is((select count(*)::int from public.content_metrics where subject_type = 'placement' and subject_id = 'c9000000-0000-0000-0000-000000000002'), 0, 'F-19: soft-delete konten -> metrik placement miliknya ikut terhapus');
select is((select count(*)::int from public.content_metrics where subject_type = 'content_item' and subject_id = 'd9000000-0000-0000-0000-000000000001'), 1, 'F-19: metrik konten lain tidak ikut terhapus');
-- Hard delete item1 -> metriknya ikut terhapus (placement/postingannya sudah dihapus di atas).
delete from public.content_items where id = 'd9000000-0000-0000-0000-000000000001';
select is((select count(*)::int from public.content_metrics where subject_type = 'content_item' and subject_id = 'd9000000-0000-0000-0000-000000000001'), 0, 'F-19: hard delete konten -> metrik konten ikut terhapus');
select is((select count(*)::int from public.content_metrics where workspace_id = 'b9000000-0000-0000-0000-000000000001'), 0, 'F-19: tidak ada metrik yatim tersisa di workspace fixture');
reset role;
rollback;
