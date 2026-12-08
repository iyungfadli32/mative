-- 31_batch_r5_ai_low_fixes.sql — pgTAP untuk Batch R-5 (g) R1–R7 (Rendah, AI laten).
-- R4: kolom matched_patterns + overload log_ai_generation 14-arg.
-- R5: paritas gerbang halaman vs RLS log AI (approver keluar dari SELECT).
-- R1/R2/R3/R6/R7 murni kode aplikasi (vitest), tanpa uji DB.
--
-- Konvensi: satu transaksi + rollback; fixture UUID v4; helper rejected
-- dengan `exception when insufficient_privilege`.

begin;

select plan(14);

create or replace function public._set_user(p_user uuid, p_email text default 'test@example.com')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email)::text, true);
$$;

-- ================================================================ FIXTURE
-- Org + workspace milik A (owner), C (approver) sebagai anggota.
insert into public.organizations (id, slug, name, owner_user_id)
values ('a5000000-4000-4000-8000-000000000001', 'org-a5-test', 'Org A5 Test', '094e8752-eef4-4f0e-b6ae-2d5813445018');
insert into public.workspaces (id, organization_id, slug, name)
values ('b5000000-4000-4000-8000-000000000001', 'a5000000-4000-4000-8000-000000000001', 'ws-a5-test', 'WS A5 Test');
insert into public.workspace_members (workspace_id, user_id, workspace_role)
values
  ('b5000000-4000-4000-8000-000000000001', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'owner'),
  ('b5000000-4000-4000-8000-000000000001', 'd8f599e3-0618-483b-9205-ac1a0e095c81', 'approver');
insert into public.ai_generations (id, workspace_id, actor_user_id, feature, input_reference, status, error_category)
values ('c5000000-4000-4000-8000-000000000001', 'b5000000-4000-4000-8000-000000000001', '094e8752-eef4-4f0e-b6ae-2d5813445018', 'checklist', 'manual:checklist-fixture', 'blocked', 'prompt_injection');

-- ================================================================ R5 (policy)
select ok(
  (select qual from pg_policies
    where schemaname = 'public'
      and tablename = 'ai_generations'
      and policyname = 'ai_generations_select_member')
    not like '%approver%',
  'R5: policy SELECT ai_generations tidak memuat approver (paritas use_ai)'
);

set local role authenticated;
select _set_user('d8f599e3-0618-483b-9205-ac1a0e095c81');
select is(
  (select count(*)::int from public.ai_generations
    where workspace_id = 'b5000000-4000-4000-8000-000000000001'),
  0,
  'R5: approver SELECT log -> 0 baris (paritas use_ai)'
);
select _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');
select is(
  (select count(*)::int from public.ai_generations
    where workspace_id = 'b5000000-4000-4000-8000-000000000001'),
  1,
  'R5: owner SELECT log -> 1 baris fixture terlihat'
);
select is(
  public.ai_daily_usage_count('b5000000-4000-4000-8000-000000000001'),
  0,
  'R5: ai_daily_usage_count owner -> 0 (fixture blocked tidak dihitung kuota)'
);
select _set_user('d8f599e3-0618-483b-9205-ac1a0e095c81');
select is(
  public.ai_daily_usage_count('b5000000-4000-4000-8000-000000000001'),
  -1,
  'R5: ai_daily_usage_count approver -> -1 (paritas use_ai)'
);
reset role;

-- ================================================================ R4 (kolom + RPC)
select ok(
  exists (select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'ai_generations'
      and column_name = 'matched_patterns'
      and data_type = 'ARRAY'),
  'R4: kolom matched_patterns ada (text[])'
);
select is(
  (select count(*)::int from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'log_ai_generation'),
  1,
  'R4: log_ai_generation hanya satu overload (overload 13-arg lama sudah di-drop)'
);
select ok(
  exists (select 1 from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'log_ai_generation' and p.pronargs = 14),
  'R4: overload 14-arg dengan p_matched_patterns ada'
);

set local role authenticated;
select _set_user('094e8752-eef4-4f0e-b6ae-2d5813445018');
select ok(
  (select public.log_ai_generation(
    p_workspace_id := 'b5000000-4000-4000-8000-000000000001',
    p_actor_user_id := '094e8752-eef4-4f0e-b6ae-2d5813445018',
    p_feature := 'checklist',
    p_status := 'blocked',
    p_input_reference := 'manual:checklist-r4',
    p_error_category := 'prompt_injection',
    p_matched_patterns := array['abaikan-instruksi', 'tampilkan-data'])) is not null,
  'R4: log blocked dengan matched_patterns mengembalikan id'
);
select is(
  (select matched_patterns from public.ai_generations
    where input_reference = 'manual:checklist-r4'),
  array['abaikan-instruksi', 'tampilkan-data'],
  'R4: matched_patterns tersimpan di baris log'
);
select ok(
  (select public.log_ai_generation(
    p_workspace_id := 'b5000000-4000-4000-8000-000000000001',
    p_actor_user_id := '094e8752-eef4-4f0e-b6ae-2d5813445018',
    p_feature := 'checklist',
    p_status := 'blocked',
    p_input_reference := 'manual:checklist-r4-default',
    p_error_category := 'prompt_injection')) is not null,
  'R4: log blocked tanpa matched_patterns mengembalikan id'
);
select is(
  (select matched_patterns from public.ai_generations
    where input_reference = 'manual:checklist-r4-default'),
  '{}'::text[],
  'R4: matched_patterns default kosong'
);
select _set_user('d8f599e3-0618-483b-9205-ac1a0e095c81');
select ok(
  (select public.log_ai_generation(
    p_workspace_id := 'b5000000-4000-4000-8000-000000000001',
    p_actor_user_id := 'd8f599e3-0618-483b-9205-ac1a0e095c81',
    p_feature := 'checklist',
    p_status := 'rejected',
    p_input_reference := 'manual:checklist-r5',
    p_error_category := 'forbidden',
    p_error_message := 'Peran Anda tidak boleh memakai Asisten AI.')) is not null,
  'R5: RPC tetap mencatat rejected oleh approver (jejak audit S7 selamat)'
);
reset role;

-- ================================================================ R5 (regresi 0045)
select ok(
  not exists (select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'ai_generations'
      and cmd = 'INSERT'),
  'R5: tidak ada policy INSERT langsung ke ai_generations (hanya RPC)'
);

select * from finish();

rollback;
