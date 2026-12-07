-- 25_batch_s8_fixes.sql — pgTAP untuk migrasi 0045 (Batch S-8, temuan AI S1–S9).
--
-- Konvensi file ini mengikuti 08_rls_phase8.sql dan 24_batch_s7_fixes.sql:
-- begin...rollback, _set_user() untuk simulasi auth.uid(), fixture di dalam
-- transaksi, asersi "must be rejected" lewat helper dengan
-- exception when insufficient_privilege then null. Variabel psql (:'user_a'
-- dan kawan-kawan) TIDAK dipakai di dalam $$...$$ — actor dilewatkan
-- sebagai parameter helper.
--
-- Yang diuji di sini adalah sisi DB dari S1/S2/S3/S6/S7/S9/S4:
--   S1 repurpose boleh insert; S2 input_reference terikat item + generasi
--     sekali pakai + hash tercatat; S3 INSERT langsung ditutup dan log
--     hanya lewat RPC (completed hanya service_role); S6 kuota atomik di
--     RPC; S7 status 'rejected'; S9 token tercatat; S4 cleanup.
-- S5 (timeout) dan S8 (brand scope campaign) adalah sisi aplikasi dan
-- diuji lewat vitest (tests/ai-s8-fixes.test.ts), bukan di sini.

begin;
select plan(31);

-- Helper: set JWT claims untuk satu pengguna (simulasi auth.uid()).
-- p_role diisi 'service_role' bila mensimulasikan server action.
create or replace function _set_user(p_user uuid, p_email text default 'test@example.com', p_role text default 'authenticated')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email, 'role', p_role)::text, true);
$$;

create or replace function _as_anon() returns void language sql as $$
  select set_config('request.jwt.claims', '{}', true);
$$;

-- Helper: coba insert log AI langsung dan telan penolakan 42501 (S3).
-- INSERT tanpa policy/grant melempar 42501 dan meng-abort transaksi —
-- tanpa helper ini, asersi hitungan sesudahnya tidak pernah jalan.
create or replace function try_insert_log(p_id uuid, p_ws uuid, p_actor uuid, p_feature text, p_ref text)
returns void language plpgsql as $$
begin
  insert into public.ai_generations (id, workspace_id, actor_user_id, feature, input_reference)
  values (p_id, p_ws, p_actor, p_feature, p_ref);
exception when insufficient_privilege then
  null;
end;
$$;

-- Helper: panggil log_ai_generation dan kembalikan 'OK:<uuid>' atau
-- 'ERR:<pesan>' (RPC melempar untuk completed tanpa hak / kuota / hash).
create or replace function try_log(
  p_ws uuid, p_actor uuid, p_feature text, p_status text, p_ref text,
  p_hash text default null, p_in integer default null, p_out integer default null,
  p_errcat text default 'none'
) returns text language plpgsql as $$
declare
  v_id uuid;
begin
  begin
    v_id := public.log_ai_generation(p_ws, p_actor, p_feature, p_status, p_ref, null, 'none', null, p_errcat, null, p_hash, p_in, p_out);
    return 'OK:' || v_id::text;
  exception when others then
    return 'ERR:' || sqlerrm;
  end;
end;
$$;

-- Helper: panggil insert_ai_draft_version dan catat hasilnya (RPC tidak
-- pernah melempar — selalu mengembalikan jsonb {ok, code, ...}).
create temp table ins_log (label text primary key, result jsonb);

create or replace function try_insert_version(
  p_label text, p_item uuid, p_script text, p_caption text, p_cta text,
  p_snapshot jsonb, p_summary text, p_gen uuid, p_hash text default null
) returns void language plpgsql as $$
begin
  insert into ins_log (label, result)
  values (p_label, public.insert_ai_draft_version(p_item, p_script, p_caption, p_cta, p_snapshot, p_summary, p_gen, p_hash));
end;
$$;

\set user_a '11111111-1111-1111-1111-111111111111'
\set user_b '22222222-2222-2222-2222-222222222222'
\set user_c '33333333-3333-3333-3333-333333333333'
\set org1 'a9000000-0000-0000-0000-000000000001'
\set ws1 'b9000000-0000-0000-0000-000000000001'
\set ws2 'b9000000-0000-0000-0000-000000000002'
\set brand_a 'e9000000-0000-0000-0000-000000000001'
\set brand_b 'e9000000-0000-0000-0000-000000000002'
\set brand_c 'e9000000-0000-0000-0000-000000000003'
\set camp1 'f9000000-0000-0000-0000-000000000001'
\set item1 'd9000000-0000-0000-0000-000000000001'
\set item2 'd9000000-0000-0000-0000-000000000002'
\set item3 'd9000000-0000-0000-0000-000000000003'
\set gen_rep 'a9100000-0000-0000-0000-000000000001'
\set gen_other 'a9100000-0000-0000-0000-000000000002'
\set gen_edit 'a9100000-0000-0000-0000-000000000003'
\set gen_old 'a9100000-0000-0000-0000-000000000004'
\set hash_a 'a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4'
\set hash_edit 'f1e2d3c4f1e2d3c4f1e2d3c4f1e2d3c4f1e2d3c4f1e2d3c4f1e2d3c4f1e2d3c4'
\set fake_log 'a9200000-0000-0000-0000-000000000001'

-- Fixture: org + 2 workspace dalam satu org.
-- Pengguna placeholder harus ada di auth.users: organizations.owner_user_id
-- (dan kolom user_id/owner_user_id/created_by lain) ber-FK ke auth.users(id).
-- Baris ini dibuat di dalam transaksi dan dihapus lagi di cleanup.
insert into auth.users (id, email, encrypted_password, email_confirmed_at, is_sso_user, is_anonymous, created_at, updated_at)
values
  (:'user_a', 'test-a9@example.com', 'x', now(), false, false, now(), now()),
  (:'user_b', 'test-b9@example.com', 'x', now(), false, false, now(), now()),
  (:'user_c', 'test-c9@example.com', 'x', now(), false, false, now(), now())
on conflict (id) do nothing;
insert into public.organizations (id, name, slug, owner_user_id)
values (:'org1', 'Org A9 (sample test)', 'org-a9-test', :'user_a')
on conflict (slug) do nothing;

insert into public.organization_members (organization_id, user_id, organization_role, membership_status, joined_at)
values (:'org1', :'user_a', 'owner', 'active', now()), (:'org1', :'user_b', 'member', 'active', now()), (:'org1', :'user_c', 'member', 'active', now())
on conflict (organization_id, user_id) do nothing;

insert into public.workspaces (id, organization_id, name, slug, timezone)
values
  (:'ws1', :'org1', 'WS A9-1 (sample test)', 'ws-a9-1-test', 'Asia/Jakarta'),
  (:'ws2', :'org1', 'WS A9-2 (sample test)', 'ws-a9-2-test', 'Asia/Jakarta')
on conflict (organization_id, slug) do nothing;

insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, joined_at)
values
  (:'ws1', :'user_a', 'owner', 'active', now()),
  (:'ws1', :'user_b', 'editor', 'active', now()),
  (:'ws1', :'user_c', 'approver', 'active', now()),
  (:'ws2', :'user_a', 'owner', 'active', now())
on conflict (workspace_id, user_id) do nothing;

-- User B scope brand A saja (WS-1); user A/C tanpa scope.
update public.workspace_members
   set brand_scope = '["e9000000-0000-0000-0000-000000000001"]'::jsonb
 where workspace_id = :'ws1' and user_id = :'user_b';

-- Pengaturan AI: WS-1 aktif limit 10, WS-2 aktif limit 1 (untuk S6).
insert into public.workspace_settings (workspace_id, key, value_json)
values
  (:'ws1', 'ai', '{"enabled": true, "dailyLimit": 10}'::jsonb),
  (:'ws2', 'ai', '{"enabled": true, "dailyLimit": 1}'::jsonb)
on conflict (workspace_id, key) do nothing;

insert into public.brands (id, workspace_id, name, slug, status)
values
  (:'brand_a', :'ws1', 'Brand A9 (sample test)', 'brand-a9-test', 'active'),
  (:'brand_b', :'ws1', 'Brand B9 (sample test)', 'brand-b9-test', 'active'),
  (:'brand_c', :'ws2', 'Brand C9 (sample test)', 'brand-c9-test', 'active')
on conflict (workspace_id, slug) do nothing;

insert into public.campaigns (id, workspace_id, name, status, owner_user_id)
values (:'camp1', :'ws1', 'Campaign A9 (sample test)', 'active', :'user_a')
on conflict (id) do nothing;

insert into public.campaign_brands (campaign_id, brand_id)
values (:'camp1', :'brand_a')
on conflict (campaign_id, brand_id) do nothing;

insert into public.content_items (id, workspace_id, brand_id, campaign_id, title, production_status, owner_user_id, timezone)
values
  (:'item1', :'ws1', :'brand_a', :'camp1', 'Item A9-1 (sample test)', 'approved', :'user_a', 'Asia/Jakarta'),
  (:'item2', :'ws1', :'brand_b', null, 'Item A9-2 (sample test)', 'approved', :'user_a', 'Asia/Jakarta'),
  (:'item3', :'ws2', :'brand_c', null, 'Item A9-3 (sample test)', 'approved', :'user_a', 'Asia/Jakarta')
on conflict (id) do nothing;

insert into public.content_versions (id, content_item_id, version_number, brief_snapshot, script, caption, cta, change_summary, created_by, ai_assisted)
values
  ('a9300000-0000-0000-0000-000000000001', :'item1', 1, '{}'::jsonb, 'Skrip v1', 'Caption v1', null, 'Versi awal', :'user_a', false),
  ('a9300000-0000-0000-0000-000000000002', :'item2', 1, '{}'::jsonb, 'Skrip v1', 'Caption v1', null, 'Versi awal', :'user_a', false),
  ('a9300000-0000-0000-0000-000000000003', :'item3', 1, '{}'::jsonb, 'Skrip v1', 'Caption v1', null, 'Versi awal', :'user_a', false)
on conflict (content_item_id, version_number) do nothing;

-- Generasi fixture (ditulis sebagai postgres, melewati RPC — mewakili
-- generasi completed yang dicatat server sebelum 0045).
insert into public.ai_generations (id, workspace_id, actor_user_id, feature, provider, model, input_reference, output_reference, status, error_category, output_hash, created_at)
values
  (:'gen_rep', :'ws1', :'user_b', 'repurpose', 'none', null, 'content_item:d9000000-0000-0000-0000-000000000001', 'ai-draft:repurpose:1', 'completed', 'none', :'hash_a', now()),
  (:'gen_other', :'ws1', :'user_b', 'repurpose', 'none', null, 'content_item:d9000000-0000-0000-0000-000000000002', 'ai-draft:repurpose:2', 'completed', 'none', :'hash_a', now()),
  (:'gen_edit', :'ws1', :'user_b', 'content_draft', 'none', null, 'content_item:d9000000-0000-0000-0000-000000000001', 'ai-draft:content_draft:3', 'completed', 'none', :'hash_a', now()),
  (:'gen_old', :'ws1', :'user_b', 'brief', 'none', null, 'content_item:d9000000-0000-0000-0000-000000000001', 'ai-draft:brief:old', 'rejected', 'none', null, now() - interval '100 days');

-- TES S1/S2: insert versi dari draft AI (sebagai user B, editor, scope brand A).
select _set_user(:'user_b', 'test@example.com', 'authenticated');

-- S1: repurpose kini diizinkan (dulu selalu INVALID_GENERATION di RPC 0022).
select try_insert_version('s1_repurpose', :'item1', 'Skrip repurpose', 'Caption repurpose', 'CTA repurpose', '{"title":"x"}'::jsonb, 'Ringkasan perubahan S1', :'gen_rep', :'hash_a');
select is(((select result from ins_log where label = 's1_repurpose')->>'ok')::boolean, true, 'S1: insert versi dari draft repurpose berhasil (dulu ditolak RPC)');
select is(((select result from ins_log where label = 's1_repurpose')->>'version_number')::int, 2, 'S1: insert repurpose membuat versi 2');
select is(((select result from ins_log where label = 's1_repurpose')->>'content_matches_generation')::boolean, true, 'S2: konten yang sama dengan draft AI tercatat cocok (content_matches_generation=true)');
select is((select ai_content_hash from public.content_versions where content_item_id = :'item1' and version_number = 2), :'hash_a', 'S2: ai_content_hash tersimpan di versi baru');
select ok((select consumed_at is not null from public.ai_generations where id = :'gen_rep'), 'S2: generasi ditandai sudah dipakai (consumed_at terisi)');

-- S2: generasi yang sama tidak bisa dipakai dua kali.
select try_insert_version('s2a_reuse', :'item1', 'Skrip repurpose', 'Caption repurpose', 'CTA repurpose', '{"title":"x"}'::jsonb, 'Ringkasan kedua', :'gen_rep', :'hash_a');
select is(((select result from ins_log where label = 's2a_reuse')->>'code'), 'INVALID_GENERATION', 'S2: generasi yang sudah dipakai ditolak pada insert kedua');

-- S2: generasi untuk item lain tidak bisa dipakai untuk item target.
select try_insert_version('s2b_other_item', :'item1', 'Skrip repurpose', 'Caption repurpose', 'CTA repurpose', '{"title":"x"}'::jsonb, 'Ringkasan lain', :'gen_other', :'hash_a');
select is(((select result from ins_log where label = 's2b_other_item')->>'code'), 'INVALID_GENERATION', 'S2: generasi untuk item lain ditolak (input_reference tidak menunjuk item target)');

-- S2: konten yang diedit pengguna tetap bisa dimasukkan, tapi provenance tercatat jujur.
select try_insert_version('s2c_edited', :'item1', 'Skrip edit pengguna', 'Caption edit', 'CTA edit', '{"title":"x"}'::jsonb, 'Ringkasan edit', :'gen_edit', :'hash_edit');
select is(((select result from ins_log where label = 's2c_edited')->>'ok')::boolean, true, 'S2: insert konten yang diedit tetap berhasil');
select is(((select result from ins_log where label = 's2c_edited')->>'version_number')::int, 3, 'S2: insert edit membuat versi 3');
select is(((select result from ins_log where label = 's2c_edited')->>'content_matches_generation')::boolean, false, 'S2: konten edit tercatat tidak sama dengan draft AI (content_matches_generation=false)');
select is((select ai_content_hash from public.content_versions where content_item_id = :'item1' and version_number = 3), :'hash_edit', 'S2: ai_content_hash konten edit tersimpan di versi 3');

-- TES S3: log AI hanya lewat RPC; INSERT langsung ditutup.
-- S3a: anggota tidak bisa insert langsung ke ai_generations.
select _set_user(:'user_b', 'test@example.com', 'authenticated');
set role authenticated;
select try_insert_log(:'fake_log', :'ws1', :'user_b', 'brief', 'content_item:d9000000-0000-0000-0000-000000000001');
reset role;
select is(count(*)::int, 0, 'S3: INSERT langsung ke ai_generations sebagai anggota ditolak (baris tidak ada)') from public.ai_generations where id = :'fake_log';

-- S3b: anggota tidak bisa mencatat status 'completed' lewat RPC.
select _set_user(:'user_b', 'test@example.com', 'authenticated');
select ok(try_log(:'ws1', :'user_b', 'brief', 'completed', 'content_item:d9000000-0000-0000-0000-000000000001', :'hash_a') like 'ERR:log_ai_generation: status completed hanya boleh dicatat server%', 'S3: completed sebagai anggota ditolak (hanya service_role)');

-- S3c: service_role boleh mencatat completed (jalur server action).
select _set_user(:'user_b', 'test@example.com', 'service_role');
set role service_role;
select ok(try_log(:'ws1', :'user_b', 'brief', 'completed', 'content_item:d9000000-0000-0000-0000-000000000001', :'hash_a') like 'OK:%', 'S3: completed sebagai service_role berhasil');
reset role;
select is(count(*)::int, 1, 'S3: baris completed jalur RPC tercatat dengan logged_via_rpc=true') from public.ai_generations where workspace_id = :'ws1' and status = 'completed' and logged_via_rpc;

-- S3e: baris completed palsu (bukan lewat RPC) tidak mengubah kuota.
insert into public.ai_generations (id, workspace_id, actor_user_id, feature, input_reference, output_reference, status, error_category, output_hash)
values ('a9200000-0000-0000-0000-000000000002', :'ws1', :'user_b', 'brief', 'content_item:d9000000-0000-0000-0000-000000000001', 'ai-draft:brief:palsu', 'completed', 'none', :'hash_a');
select _set_user(:'user_b', 'test@example.com', 'authenticated');
select is(public.ai_daily_usage_count(:'ws1'), 1, 'S3: baris completed palsu (logged_via_rpc=false) tidak dihitung kuota');

-- S3d: anggota boleh mencatat status non-completed lewat RPC (mis. rejected).
select _set_user(:'user_c', 'test@example.com', 'authenticated');
select ok(try_log(:'ws1', :'user_c', 'brief', 'rejected', 'content_item:d9000000-0000-0000-0000-000000000001', null, null, null, 'none') like 'OK:%', 'S3: rejected sebagai anggota berhasil dicatat lewat RPC');

-- TES S6: kuota atomik di RPC (WS-2 aktif, dailyLimit 1).
select _set_user(:'user_a', 'test@example.com', 'service_role');
set role service_role;
select ok(try_log(:'ws2', :'user_a', 'brief', 'completed', 'content_item:d9000000-0000-0000-0000-000000000003', :'hash_a') like 'OK:%', 'S6: completed pertama di WS-2 (limit 1) berhasil');
select ok(try_log(:'ws2', :'user_a', 'brief', 'completed', 'content_item:d9000000-0000-0000-0000-000000000003', :'hash_a') like 'ERR:AI_USAGE_LIMIT:%', 'S6: completed kedua di WS-2 ditolak kuota (AI_USAGE_LIMIT)');
reset role;
select _set_user(:'user_a', 'test@example.com', 'authenticated');
select is(public.ai_daily_usage_count(:'ws2'), 1, 'S6: ai_daily_usage_count WS-2 = 1 sesudah satu completed');

-- TES S7: penolakan pra-adapter tercatat dengan status 'rejected'.
select _set_user(:'user_b', 'test@example.com', 'authenticated');
select ok(try_log(:'ws1', :'user_b', 'brief', 'rejected', 'content_item:d9000000-0000-0000-0000-000000000001', null, null, null, 'forbidden') like 'OK:%', 'S7: penolakan forbidden tercatat lewat RPC');
select is(count(*)::int, 1, 'S7: baris rejected + forbidden ada di log') from public.ai_generations where workspace_id = :'ws1' and status = 'rejected' and error_category = 'forbidden';
select ok(try_log(:'ws1', :'user_b', 'brief', 'rejected', 'content_item:d9000000-0000-0000-0000-000000000001', null, null, null, 'ai_disabled') like 'OK:%', 'S7: penolakan ai_disabled tercatat lewat RPC');
select is(count(*)::int, 1, 'S7: baris rejected + ai_disabled ada di log') from public.ai_generations where workspace_id = :'ws1' and status = 'rejected' and error_category = 'ai_disabled';

-- TES S9: token usage tercatat dari respons adapter.
select _set_user(:'user_b', 'test@example.com', 'service_role');
set role service_role;
select ok(try_log(:'ws1', :'user_b', 'brief', 'completed', 'content_item:d9000000-0000-0000-0000-000000000002', :'hash_a', 120, 80) like 'OK:%', 'S9: completed dengan token tercatat lewat RPC');
reset role;
select is((select usage_input_tokens from public.ai_generations where workspace_id = :'ws1' and input_reference = 'content_item:d9000000-0000-0000-0000-000000000002' and status = 'completed' and logged_via_rpc), 120, 'S9: usage_input_tokens = 120 tercatat dari respons adapter');
select is((select usage_output_tokens from public.ai_generations where workspace_id = :'ws1' and input_reference = 'content_item:d9000000-0000-0000-0000-000000000002' and status = 'completed' and logged_via_rpc), 80, 'S9: usage_output_tokens = 80 tercatat dari respons adapter');

-- Validasi RPC: completed wajib hash yang valid.
select _set_user(:'user_b', 'test@example.com', 'service_role');
set role service_role;
select ok(try_log(:'ws1', :'user_b', 'brief', 'completed', 'content_item:d9000000-0000-0000-0000-000000000001', null) like 'ERR:log_ai_generation: completed wajib%', 'S2/S3: completed tanpa output_hash ditolak');
select ok(try_log(:'ws1', :'user_b', 'brief', 'completed', 'content_item:d9000000-0000-0000-0000-000000000001', 'xyz') like 'ERR:log_ai_generation: output_hash harus%', 'S2/S3: completed dengan hash bukan 64 heksadesimal ditolak');
reset role;

-- TES S4: cleanup menghapus baris lebih tua dari 90 hari.
select _set_user(:'user_a', 'test@example.com', 'authenticated');
select is(public.cleanup_ai_generations(:'ws1'), 1, 'S4: cleanup menghapus 1 baris lama (retensi 90 hari)');
select is(count(*)::int, 0, 'S4: baris lama tidak ada lagi sesudah cleanup') from public.ai_generations where id = :'gen_old';

-- Cleanup (agar berkas bisa dijalankan ulang tanpa bentrok; transaksi tetap di-rollback).
delete from public.ai_generations where workspace_id in (:'ws1', :'ws2');
delete from public.content_versions where content_item_id in (:'item1', :'item2', :'item3');
delete from public.content_items where id in (:'item1', :'item2', :'item3');
delete from public.campaign_brands where campaign_id = :'camp1';
delete from public.campaigns where id = :'camp1';
delete from public.brands where id in (:'brand_a', :'brand_b', :'brand_c');
delete from public.workspace_settings where workspace_id in (:'ws1', :'ws2');
delete from public.workspace_members where workspace_id in (:'ws1', :'ws2');
delete from public.workspaces where id in (:'ws1', :'ws2');
delete from public.organization_members where organization_id = :'org1';
delete from public.organizations where id = :'org1';
delete from auth.users where id in (:'user_a', :'user_b', :'user_c');

select * from finish();
rollback;
