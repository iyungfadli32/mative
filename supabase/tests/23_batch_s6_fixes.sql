-- 23_batch_s6_fixes.sql
-- PgTAP batch S-6: S-2 (cancel job; sejak 0057/P1-20 jadwal placement
-- DIPERTAHANKAN, bukan dibersihkan), S-3 (bentrok kanal),
-- S-4 (satu placement satu job aktif), S-5 (guard konfirmasi), S-6 (brand
-- scope di claim/process), S-7 (duplikat immediate), S-10 (backoff retry
-- 1 menit), F-08 (assign_workflow_step RPC), F-10(a) (notifikasi submitter
-- saat request dibatalkan).
-- Jalankan: psql "$DATABASE_URL" -f supabase/tests/23_batch_s6_fixes.sql
-- user_a = owner; user_b = manager; user_s = strategist scope [Brand A];
-- user_c = approver. Semua fixture dibuat sebagai postgres (bypass RLS)
-- lalu dibatalkan (rollback) di akhir. Asumsi: migrasi 0041 + 0042 live.
-- Catatan: 0042 memperbaiki guard PLACEMENT_CHANGED di confirm (0041
-- membandingkan snapshot job dengan content_versions — selalu berbeda).
-- Tanggal fixture RELATIF terhadap now() (basis: jadwal utama = now()+2
-- hari; klaster konfirmasi S-5 = now()-9 hari) agar tidak busuk tanggal
-- — versi tanggal tetap Des 2026 gagal 9 tes pada 24 Des 2026 sesudah
-- jadwalnya lewat. now() konstan dalam satu transaksi, jadi asersi
-- kesamaan jadwal tetap persis. String idempotency_key fixture sisip
-- langsung sengaja dibiarkan apa adanya (hanya penanda unik).
begin;
select plan(39);

-- Helper: ganti identitas pemanggil (klaim JWT palsu, mengikuti 22).
create or replace function _set_user(p_user uuid, p_email text default 'test@example.com')
returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'email', p_email)::text, true);
$$;

-- Log hasil pemanggilan RPC (job_id menampung job_id/request_id).
create table rpc_log (
  case_name text primary key,
  ok boolean,
  code text,
  job_id uuid
);
grant all on rpc_log to authenticated;

create or replace function try_preflight(p_case text, p_user uuid, p_placement uuid, p_sched timestamptz, p_tz text)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.publishing_preflight(p_placement, p_sched, p_tz, null);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', null);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;
create or replace function try_create_job(p_case text, p_user uuid, p_placement uuid, p_sched timestamptz, p_tz text)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.create_publishing_job(p_placement, p_sched, p_tz);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', (v_res ->> 'job_id')::uuid);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

create or replace function try_claim(p_case text, p_user uuid, p_ws uuid, p_job uuid default null)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.claim_publishing_job(p_ws, p_job);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', (v_res ->> 'job_id')::uuid);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

create or replace function try_process(p_case text, p_user uuid, p_ws uuid)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.process_publishing_jobs(p_ws);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', null);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

create or replace function try_retry(p_case text, p_user uuid, p_job uuid)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.retry_publishing_job(p_job);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', (v_res ->> 'job_id')::uuid);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;
create or replace function try_cancel_job(p_case text, p_user uuid, p_job uuid, p_reason text default 'uji')
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.cancel_publishing_job(p_job, p_reason);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', (v_res ->> 'job_id')::uuid);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

create or replace function try_confirm(p_case text, p_user uuid, p_job uuid, p_url text, p_published_at timestamptz)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.confirm_publishing_job(p_job, p_url, p_published_at);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', (v_res ->> 'job_id')::uuid);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

create or replace function try_assign_step(p_case text, p_user uuid, p_ws uuid, p_step uuid, p_role text, p_assignee uuid)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.assign_workflow_step(p_ws, p_step, p_role, p_assignee);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', null);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;
create or replace function try_create_req(p_case text, p_user uuid, p_item uuid, p_version uuid)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.create_approval_request(p_item, p_version, null, 'internal');
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', (v_res ->> 'request_id')::uuid);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

create or replace function try_decide(p_case text, p_user uuid, p_request uuid, p_decision text)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.decide_approval_request(p_request, p_decision);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', null);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

create or replace function try_cancel_req(p_case text, p_user uuid, p_request uuid)
returns void language plpgsql security definer as $$
declare v_res jsonb;
begin
  perform _set_user(p_user);
  v_res := public.cancel_approval_request(p_request);
  insert into rpc_log values (p_case, coalesce((v_res ->> 'ok')::boolean, false), v_res ->> 'code', null);
exception when others then insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;

-- Sisip langsung (bypass RPC) untuk uji indeks unik S-7 dan job khusus.
create or replace function try_insert_job(p_case text, p_ws uuid, p_placement uuid, p_sched timestamptz, p_key text)
returns void language plpgsql as $$
begin
  insert into public.publishing_jobs (workspace_id, placement_id, scheduled_at, status, idempotency_key)
  values (p_ws, p_placement, p_sched, 'ready', p_key);
  insert into rpc_log values (p_case, true, 'INSERTED', null);
exception when unique_violation then
  insert into rpc_log values (p_case, false, 'unique_violation', null);
when others then
  insert into rpc_log values (p_case, false, sqlerrm, null);
end;
$$;
-- ===== Fixture: org + workspace + anggota =====
-- UA=owner, UB=manager, US=strategist scope [Brand A], UC=approver.
-- Pengguna fixture dibuat di dalam transaksi (akun uji di auth.users live
-- berubah-ubah karena proses lain; fixture mandiri dan dibatalkan di akhir).
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, created_at, updated_at)
values
('e9300000-0000-4000-8000-0000000000a1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's6-owner@test.local', 'x', now(), now(), now()),
('e9300000-0000-4000-8000-0000000000a2', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's6-manager@test.local', 'x', now(), now(), now()),
('e9300000-0000-4000-8000-0000000000a3', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's6-strategist@test.local', 'x', now(), now(), now()),
('e9300000-0000-4000-8000-0000000000a4', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's6-approver@test.local', 'x', now(), now(), now());
-- UA = e9300000-0000-4000-8000-0000000000a1 (owner)
-- UB = e9300000-0000-4000-8000-0000000000a2 (manager)
-- US = e9300000-0000-4000-8000-0000000000a3 (strategist, scope Brand A)
-- UC = e9300000-0000-4000-8000-0000000000a4 (approver)
insert into public.organizations (id, name, slug, owner_user_id)
values ('e9300000-0000-4000-8000-000000000001', 'Org S6 Test', 'org-s6-test', 'e9300000-0000-4000-8000-0000000000a1');
insert into public.workspaces (id, organization_id, name, slug, timezone)
values ('e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000001', 'WS S6 Test', 'ws-s6-test', 'Asia/Jakarta');
insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, brand_scope)
values
  ('e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-0000000000a1', 'owner', 'active', null),
  ('e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-0000000000a2', 'manager', 'active', null),
  ('e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-0000000000a3', 'strategist', 'active', '["e9300000-0000-4000-8000-000000000010"]'::jsonb),
  ('e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-0000000000a4', 'approver', 'active', null);

-- ===== Fixture: brand + channel =====
insert into public.brands (id, workspace_id, name, slug)
values
  ('e9300000-0000-4000-8000-000000000010', 'e9300000-0000-4000-8000-000000000002', 'Brand A S6', 'brand-a-s6'),
  ('e9300000-0000-4000-8000-000000000011', 'e9300000-0000-4000-8000-000000000002', 'Brand B S6', 'brand-b-s6');
insert into public.social_channels (id, brand_id, platform, account_name)
values
  ('e9300000-0000-4000-8000-000000000020', 'e9300000-0000-4000-8000-000000000010', 'instagram', 'Akun A S6'),
  ('e9300000-0000-4000-8000-000000000021', 'e9300000-0000-4000-8000-000000000011', 'instagram', 'Akun B S6');

-- ===== Fixture: konten + versi + workflow =====
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id)
values
  ('e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000010', 'Konten S6 Satu', 'internal_review', 'e9300000-0000-4000-8000-0000000000a1'),
  ('e9300000-0000-4000-8000-000000000031', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000011', 'Konten S6 Tiga', 'internal_review', 'e9300000-0000-4000-8000-0000000000a1'),
  ('e9300000-0000-4000-8000-000000000032', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000010', 'Konten S6 Empat', 'internal_review', 'e9300000-0000-4000-8000-0000000000a1');
insert into public.content_versions (id, content_item_id, version_number, created_by)
values
  ('e9300000-0000-4000-8000-000000000040', 'e9300000-0000-4000-8000-000000000030', 1, 'e9300000-0000-4000-8000-0000000000a1'),
  ('e9300000-0000-4000-8000-000000000042', 'e9300000-0000-4000-8000-000000000032', 1, 'e9300000-0000-4000-8000-0000000000a1');
insert into public.approval_workflows (id, workspace_id, name, is_default, created_by)
values ('e9300000-0000-4000-8000-000000000050', 'e9300000-0000-4000-8000-000000000002', 'Workflow S6', true, 'e9300000-0000-4000-8000-0000000000a1');
insert into public.approval_steps (id, workflow_id, step_order, step_type, assignee_role, required_count)
values ('e9300000-0000-4000-8000-000000000051', 'e9300000-0000-4000-8000-000000000050', 1, 'sequential', 'approver', 1);
-- ===== Fixture: placement (P2 tanpa jadwal agar tidak mengganggu job P1) =====
insert into public.content_placements (id, content_item_id, social_channel_id, platform_format, distribution_status, scheduled_at, timezone)
values
  ('e9300000-0000-4000-8000-000000000060', 'e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000020', 'reel', 'draft', (now() + interval '2 days'), 'Asia/Jakarta'),
  ('e9300000-0000-4000-8000-000000000061', 'e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000020', 'reel', 'draft', null, 'Asia/Jakarta'),
  ('e9300000-0000-4000-8000-000000000062', 'e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000020', 'reel', 'draft', null, 'Asia/Jakarta'),
  ('e9300000-0000-4000-8000-000000000063', 'e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000020', 'reel', 'draft', (now() - interval '9 days'), 'Asia/Jakarta'),
  ('e9300000-0000-4000-8000-000000000064', 'e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000020', 'reel', 'draft', (now() + interval '4 days 1 hour'), 'Asia/Jakarta'),
  ('e9300000-0000-4000-8000-000000000065', 'e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000020', 'reel', 'draft', (now() - interval '9 days' + interval '2 hours'), 'Asia/Jakarta'),
  ('e9300000-0000-4000-8000-000000000066', 'e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000020', 'reel', 'draft', (now() - interval '9 days' + interval '3 hours'), 'Asia/Jakarta'),
  ('e9300000-0000-4000-8000-000000000067', 'e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000020', 'reel', 'draft', (now() - interval '9 days' + interval '4 hours'), 'Asia/Jakarta'),
  ('e9300000-0000-4000-8000-000000000068', 'e9300000-0000-4000-8000-000000000031', 'e9300000-0000-4000-8000-000000000021', 'reel', 'draft', (now() + interval '3 days'), 'Asia/Jakarta'),
  ('e9300000-0000-4000-8000-000000000069', 'e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000020', 'reel', 'draft', (now() + interval '5 days'), 'Asia/Jakarta'),
  ('e9300000-0000-4000-8000-00000000006a', 'e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000020', 'reel', 'draft', (now() + interval '6 days'), 'Asia/Jakarta'),
('e9300000-0000-4000-8000-00000000006b', 'e9300000-0000-4000-8000-000000000031', 'e9300000-0000-4000-8000-000000000021', 'reel', 'draft', null, 'Asia/Jakarta');
insert into public.placement_versions (id, placement_id, version_number, payload_snapshot)
values
  ('e9300000-0000-4000-8000-000000000080', 'e9300000-0000-4000-8000-000000000060', 1, '{}'::jsonb),
  ('e9300000-0000-4000-8000-000000000081', 'e9300000-0000-4000-8000-000000000061', 1, '{}'::jsonb),
  ('e9300000-0000-4000-8000-000000000082', 'e9300000-0000-4000-8000-000000000062', 1, '{}'::jsonb),
  ('e9300000-0000-4000-8000-000000000083', 'e9300000-0000-4000-8000-000000000063', 1, '{}'::jsonb),
  ('e9300000-0000-4000-8000-000000000084', 'e9300000-0000-4000-8000-000000000064', 1, '{}'::jsonb),
  ('e9300000-0000-4000-8000-000000000085', 'e9300000-0000-4000-8000-000000000065', 1, '{}'::jsonb),
  ('e9300000-0000-4000-8000-000000000086', 'e9300000-0000-4000-8000-000000000066', 1, '{}'::jsonb),
  ('e9300000-0000-4000-8000-000000000087', 'e9300000-0000-4000-8000-000000000067', 1, '{}'::jsonb),
  ('e9300000-0000-4000-8000-000000000088', 'e9300000-0000-4000-8000-000000000068', 1, '{}'::jsonb),
  ('e9300000-0000-4000-8000-000000000089', 'e9300000-0000-4000-8000-000000000069', 1, '{}'::jsonb),
  ('e9300000-0000-4000-8000-00000000008a', 'e9300000-0000-4000-8000-00000000006a', 1, '{}'::jsonb),
('e9300000-0000-4000-8000-00000000008c', 'e9300000-0000-4000-8000-00000000006b', 1, '{}'::jsonb);
-- ===== Setup: setujui VER1 ITEM1 agar preflight lolos (pola 22) =====
do $$
declare v_req uuid; v_res jsonb;
begin
  perform _set_user('e9300000-0000-4000-8000-0000000000a1');
  v_res := public.create_approval_request('e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000040', null, 'internal');
  v_req := (v_res ->> 'request_id')::uuid;
  if v_req is null then raise exception 'setup approval: request tidak dibuat: %', v_res; end if;
  perform _set_user('e9300000-0000-4000-8000-0000000000a4');
  v_res := public.decide_approval_request(v_req, 'approved');
  if not coalesce((v_res ->> 'ok')::boolean, false) then raise exception 'setup approval: decide gagal: %', v_res; end if;
end $$;

-- ===== S-3: bentrok kanal =====
select try_preflight('s3-collision', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000061', (now() + interval '2 days'), 'Asia/Jakarta');
select ok((select (not ok) and code = 'CHANNEL_COLLISION' from rpc_log where case_name = 's3-collision'),
  'S-3: preflight menolak placement kedua di channel yang sama pada waktu yang sama (CHANNEL_COLLISION)');
select try_preflight('s3-ok', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000061', (now() + interval '2 days 1 hour'), 'Asia/Jakarta');
select ok((select ok from rpc_log where case_name = 's3-ok'),
  'S-3: preflight lolos untuk waktu berbeda di channel yang sama (kontrol)');

-- ===== S-4: satu placement satu job aktif =====
select try_create_job('s4-first', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000060', (now() + interval '2 days'), 'Asia/Jakarta');
select ok((select ok from rpc_log where case_name = 's4-first'),
  'S-4: job pertama untuk placement berhasil dibuat (kontrol)');
select try_create_job('s4-second', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000060', (now() + interval '3 days'), 'Asia/Jakarta');
select ok((select (not ok) and code = 'ACTIVE_JOB_EXISTS' from rpc_log where case_name = 's4-second'),
  'S-4: job kedua untuk placement yang sama di waktu berbeda ditolak (ACTIVE_JOB_EXISTS)');
select try_create_job('s4-dup', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000060', (now() + interval '2 days'), 'Asia/Jakarta');
select ok((select (not ok) and code = 'DUPLICATE_JOB' from rpc_log where case_name = 's4-dup'),
  'S-4: job kedua untuk placement yang sama di waktu yang sama ditolak (DUPLICATE_JOB)');
-- ===== S-4 lanjutan: batal lalu buat lagi; P1-20: cancel pertahankan jadwal =====
select try_cancel_job('s4-cancel', 'e9300000-0000-4000-8000-0000000000a1', (select job_id from rpc_log where case_name = 's4-first'), 'uji S-4');
select ok((select ok from rpc_log where case_name = 's4-cancel'),
  'S-4: batal job pertama berhasil (kontrol)');
select ok(
  (select scheduled_at = (now() + interval '2 days')::timestamptz and distribution_status <> 'cancelled' from public.content_placements where id = 'e9300000-0000-4000-8000-000000000060'),
  'P1-20: batalkan job satu-satunya MEMPERTAHANKAN scheduled_at placement dan tidak menandai cancelled');
-- P0-4: buat job di jadwal berbeda dari jadwal placement yang disetujui
-- DITOLAK (SCHEDULE_NOT_APPROVED) — bukan dibuat lalu membalik approval.
-- (Sejak 0057/P1-20 scheduled_at placement tetap jadwal awal sesudah
-- cancel; jadwal job sehari sesudahnya berbeda dari jadwal yang
-- disetujui itu, jadi penolakan ini yang benar. Job baru di jadwal awal
-- akan lolos — dibuktikan pgTAP 33.)
select try_create_job('s4-after-cancel', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000060', (now() + interval '3 days'), 'Asia/Jakarta');
select ok((select (not ok) and code = 'SCHEDULE_NOT_APPROVED' from rpc_log where case_name = 's4-after-cancel'),
  'P0-4: buat job di jadwal berbeda dari jadwal yang disetujui ditolak (SCHEDULE_NOT_APPROVED)');
select ok(
  (select status = 'approved' from public.approval_requests where target_id = 'e9300000-0000-4000-8000-000000000030' and request_type = 'internal' order by created_at desc limit 1),
  'P0-4: approval tetap approved sesudah penolakan (tidak dibalik)');
select ok(
  (select count(*) = 0 from public.publishing_jobs where placement_id = 'e9300000-0000-4000-8000-000000000060' and scheduled_at = (now() + interval '3 days')::timestamptz),
  'P0-4: TIDAK ada job yang tercipta di jadwal berbeda itu');
-- P0-4 (iii): ubah jadwal placement + ajukan ulang -> job di jadwal baru berhasil.
-- CATATAN GUC: cancel_publishing_job menandai GUC lokal-transaksi
-- 'app.skip_placement_critical_check' = 'on' agar trigger critical-change
-- diam saat ia menyinkronkan jadwal. GUC itu otomatis hilang saat transaksi
-- selesai — tapi file pgTAP ini SATU transaksi, jadi GUC 'on' masih hidup
-- di sini dan akan membungkam trigger pada UPDATE di bawah (bukti: run
-- 48200954093, tes 11-15 gagal). Reset eksplisit; produksi tidak kena
-- (tiap RPC adalah transaksinya sendiri).
reset role;
select set_config('app.skip_placement_critical_check', 'off', true);
update public.content_placements set scheduled_at = (now() + interval '3 days') where id = 'e9300000-0000-4000-8000-000000000060';
select ok(
  (select status = 'reapproval_required' from public.approval_requests where target_id = 'e9300000-0000-4000-8000-000000000030' and request_type = 'internal' order by created_at desc limit 1),
  'P0-4(iii): ubah jadwal placement menandai approval jadi reapproval_required');
select _set_user('e9300000-0000-4000-8000-0000000000a1');
select ok((public.transition_content_item_status('e9300000-0000-4000-8000-000000000030', 'editing', null) ->> 'ok') = 'true',
  'P0-4(iii): konten kembali ke editing (ada request reapproval_required)');
select try_cancel_req('p04-cancel-reapproval', 'e9300000-0000-4000-8000-0000000000a1', (select id from public.approval_requests where target_id = 'e9300000-0000-4000-8000-000000000030' and request_type = 'internal' and status = 'reapproval_required' order by created_at desc limit 1));
select ok((select ok from rpc_log where case_name = 'p04-cancel-reapproval'),
  'P0-4(iii): batalkan request reapproval_required berhasil');
select try_create_req('p04-recreate', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000030', 'e9300000-0000-4000-8000-000000000040');
select ok((select ok from rpc_log where case_name = 'p04-recreate'),
  'P0-4(iii): ajukan ulang approval berhasil');
select try_decide('p04-redecide', 'e9300000-0000-4000-8000-0000000000a4', (select job_id from rpc_log where case_name = 'p04-recreate'), 'approved');
select ok((select ok from rpc_log where case_name = 'p04-redecide'),
  'P0-4(iii): approver menyetujui pengajuan ulang');
select try_create_job('p04-job-new', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000060', (now() + interval '3 days'), 'Asia/Jakarta');
select ok((select ok from rpc_log where case_name = 'p04-job-new'),
  'P0-4(iii): job di jadwal baru berhasil dibuat sesudah re-approve');
-- created_at kedua request IDENTIK (satu transaksi -> now() sama), jadi
-- "request terbaru" (order by created_at desc limit 1) ambigu. Buktikan
-- tanpa mengurut: ada approval approved + TIDAK ADA yang reapproval_required.
select ok(
  (exists(select 1 from public.approval_requests where target_id = 'e9300000-0000-4000-8000-000000000030' and request_type = 'internal' and status = 'approved')),
  'P0-4(iii): ada approval yang tetap approved sesudah job jadwal baru');
select ok(
  (not exists(select 1 from public.approval_requests where target_id = 'e9300000-0000-4000-8000-000000000030' and request_type = 'internal' and status = 'reapproval_required')),
  'P0-4(iii): TIDAK ada approval yang dibalik jadi reapproval_required sesudah job jadwal baru');
select ok(
  (select count(*) = 1 from public.publishing_jobs where placement_id = 'e9300000-0000-4000-8000-000000000060' and scheduled_at = (now() + interval '3 days')::timestamptz),
  'P0-4(iii): tepat 1 job di jadwal baru');

-- ===== S-2 (legacy): batalkan satu dari dua job langsung, jadwal pulih ke job aktif terawal =====
insert into public.publishing_jobs (id, workspace_id, placement_id, placement_version_id, scheduled_at, timezone, status, idempotency_key)
values
  ('e9300000-0000-4000-8000-000000000079', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-00000000006a', 'e9300000-0000-4000-8000-00000000008a', (now() + interval '6 days'), 'Asia/Jakarta', 'ready', 'pub:e9300000-0000-4000-8000-00000000006a:2026-12-14T10:00:00Z'),
  ('e9300000-0000-4000-8000-00000000007a', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-00000000006a', 'e9300000-0000-4000-8000-00000000008a', (now() + interval '7 days'), 'Asia/Jakarta', 'ready', 'pub:e9300000-0000-4000-8000-00000000006a:2026-12-15T10:00:00Z');
select try_cancel_job('s2-legacy-cancel', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000079', 'uji S-2 legacy');
select ok(
  (select scheduled_at = (now() + interval '7 days')::timestamptz from public.content_placements where id = 'e9300000-0000-4000-8000-00000000006a'),
  'S-2: batalkan satu dari dua job langsung memulihkan scheduled_at ke job aktif terawal');

-- ===== S-7: duplikat immediate =====
select try_create_job('s7-first', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000062', null, 'Asia/Jakarta');
select ok((select ok from rpc_log where case_name = 's7-first'),
  'S-7: job immediate pertama berhasil dibuat (kontrol)');
select try_create_job('s7-second', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000062', null, 'Asia/Jakarta');
select ok((select (not ok) and code = 'DUPLICATE_JOB' from rpc_log where case_name = 's7-second'),
  'S-7: job immediate kedua untuk placement yang sama ditolak (DUPLICATE_JOB)');
select try_insert_job('s7-direct', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000062', null, 'pub:e9300000-0000-4000-8000-000000000062:immediate-2');
select ok((select (not ok) and code = 'unique_violation' from rpc_log where case_name = 's7-direct'),
  'S-7: sisip langsung job immediate kedua melanggar indeks unik (placement, scheduled_at NULL)');
-- ===== S-5: job konfirmasi (sisip langsung, snapshot versi placement v1; JD tanpa snapshot) =====
insert into public.publishing_jobs (id, workspace_id, placement_id, placement_version_id, scheduled_at, timezone, status, idempotency_key)
values
  ('e9300000-0000-4000-8000-000000000070', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000063', 'e9300000-0000-4000-8000-000000000083', (now() - interval '9 days'), 'Asia/Jakarta', 'ready', 'pub:e9300000-0000-4000-8000-000000000063:2026-12-01T10:00:00Z'),
  ('e9300000-0000-4000-8000-000000000071', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000064', 'e9300000-0000-4000-8000-000000000084', (now() + interval '4 days 1 hour'), 'Asia/Jakarta', 'ready', 'pub:e9300000-0000-4000-8000-000000000064:2026-12-12T11:00:00Z'),
  ('e9300000-0000-4000-8000-000000000072', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000065', 'e9300000-0000-4000-8000-000000000085', (now() - interval '9 days' + interval '2 hours'), 'Asia/Jakarta', 'ready', 'pub:e9300000-0000-4000-8000-000000000065:2026-12-01T12:00:00Z'),
  ('e9300000-0000-4000-8000-000000000073', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000066', null, (now() - interval '9 days' + interval '3 hours'), 'Asia/Jakarta', 'ready', 'pub:e9300000-0000-4000-8000-000000000066:2026-12-01T13:00:00Z'),
  ('e9300000-0000-4000-8000-000000000074', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000067', 'e9300000-0000-4000-8000-000000000087', (now() - interval '9 days' + interval '4 hours'), 'Asia/Jakarta', 'ready', 'pub:e9300000-0000-4000-8000-000000000067:2026-12-01T14:00:00Z');

-- ===== S-5: guard konfirmasi (sebelum ada versi baru) =====
select try_confirm('s5-url', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000070', 'https://www.youtube.com/watch?v=contoh', (now() - interval '9 days' + interval '30 minutes'));
select ok((select (not ok) and code = 'URL_PLATFORM_MISMATCH' from rpc_log where case_name = 's5-url'),
  'S-5: konfirmasi dengan URL YouTube untuk placement Instagram ditolak (URL_PLATFORM_MISMATCH)');
select try_confirm('s5-early', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000071', 'https://www.instagram.com/p/contoh/', (now() - interval '9 days'));
select ok((select (not ok) and code = 'PUBLISHED_BEFORE_SCHEDULED' from rpc_log where case_name = 's5-early'),
  'S-5: konfirmasi dengan published_at lebih awal dari jadwal ditolak (PUBLISHED_BEFORE_SCHEDULED)');
select try_confirm('s5-ok', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000074', 'https://www.instagram.com/p/contoh/', (now() - interval '9 days' + interval '4 hours 30 minutes'));
select ok((select ok from rpc_log where case_name = 's5-ok'),
  'S-5: konfirmasi valid (URL Instagram + published_at sesudah jadwal) berhasil (kontrol)');
-- ===== S-6: brand scope di claim/process =====
-- Job jatuh tempo: JB6 (Brand B, P3), JA6 (Brand A, P6), JB6b (Brand B, P3b).
insert into public.publishing_jobs (id, workspace_id, placement_id, placement_version_id, scheduled_at, timezone, status, idempotency_key)
values
  ('e9300000-0000-4000-8000-000000000076', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000068', 'e9300000-0000-4000-8000-000000000088', null, 'Asia/Jakarta', 'ready', 'pub:e9300000-0000-4000-8000-000000000068:immediate'),
  ('e9300000-0000-4000-8000-000000000077', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000069', 'e9300000-0000-4000-8000-000000000089', null, 'Asia/Jakarta', 'ready', 'pub:e9300000-0000-4000-8000-000000000069:immediate'),
  ('e9300000-0000-4000-8000-000000000078', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-00000000006b', 'e9300000-0000-4000-8000-00000000008c', null, 'Asia/Jakarta', 'ready', 'pub:e9300000-0000-4000-8000-00000000006b:immediate');
select try_claim('s6-claim-b', 'e9300000-0000-4000-8000-0000000000a3', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000076');
select ok((select code = 'NO_DUE_JOB' from rpc_log where case_name = 's6-claim-b')
  and (select status = 'ready' and lease_owner is null from public.publishing_jobs where id = 'e9300000-0000-4000-8000-000000000076'),
  'S-6: strategist scope [Brand A] tidak bisa mengklaim job Brand B walau disebut langsung (NO_DUE_JOB, job tetap ready)');
select try_claim('s6-claim-a', 'e9300000-0000-4000-8000-0000000000a3', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000077');
select ok((select code = 'CLAIMED' from rpc_log where case_name = 's6-claim-a')
  and (select status = 'sending' and lease_owner = 'e9300000-0000-4000-8000-0000000000a3' from public.publishing_jobs where id = 'e9300000-0000-4000-8000-000000000077'),
  'S-6: strategist scope [Brand A] bisa mengklaim job Brand A (CLAIMED, lease miliknya)');
select try_process('s6-process', 'e9300000-0000-4000-8000-0000000000a3', 'e9300000-0000-4000-8000-000000000002');
select ok((select status = 'ready' and lease_owner is null from public.publishing_jobs where id = 'e9300000-0000-4000-8000-000000000078'),
  'S-6: process sebagai strategist scope [Brand A] melewati job Brand B (tetap ready)');
-- ===== S-10: backoff retry pertama = 1 menit =====
insert into public.publishing_jobs (id, workspace_id, placement_id, placement_version_id, scheduled_at, timezone, status, idempotency_key, attempt_count)
values ('e9300000-0000-4000-8000-000000000075', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000069', 'e9300000-0000-4000-8000-000000000089', (now() + interval '5 days'), 'Asia/Jakarta', 'failed', 'pub:e9300000-0000-4000-8000-000000000069:2026-12-13T10:00:00Z', 1);
insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_code, error_message_safe, started_at, completed_at)
values ('e9300000-0000-4000-8000-000000000075', 1, 'failed', 'TRANSIENT_ERROR', 'galat sementara (uji S-10)', now(), now());
select try_retry('s10-retry', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000075');
select ok((select ok from rpc_log where case_name = 's10-retry')
  and (select next_attempt_at >= now() + interval '30 seconds' and next_attempt_at <= now() + interval '2 minutes' from public.publishing_jobs where id = 'e9300000-0000-4000-8000-000000000075'),
  'S-10: retry pertama dijadwalkan ~1 menit lagi (bukan 5 menit)');

-- ===== S-5 lanjutan: versi berubah + preflight basi =====
-- Tambah versi placement v2 untuk P4c (picu PLACEMENT_CHANGED pada JC).
insert into public.placement_versions (id, placement_id, version_number, payload_snapshot)
values ('e9300000-0000-4000-8000-00000000008b', 'e9300000-0000-4000-8000-000000000065', 2, '{}'::jsonb);
select try_confirm('s5-changed', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000072', 'https://www.instagram.com/p/contoh/', (now() - interval '9 days' + interval '2 hours 30 minutes'));
select ok((select (not ok) and code = 'PLACEMENT_CHANGED' from rpc_log where case_name = 's5-changed'),
  'S-5: konfirmasi job yang placement-nya sudah diedit (versi placement baru) ditolak (PLACEMENT_CHANGED)');
-- Tambah versi konten v2 (belum disetujui) untuk ITEM1 (picu preflight basi pada JD).
insert into public.content_versions (id, content_item_id, version_number, created_by)
values ('e9300000-0000-4000-8000-000000000041', 'e9300000-0000-4000-8000-000000000030', 2, 'e9300000-0000-4000-8000-0000000000a1');
select try_confirm('s5-stale', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000073', 'https://www.instagram.com/p/contoh/', (now() - interval '9 days' + interval '3 hours 30 minutes'));
select ok((select (not ok) and code in ('APPROVAL_STALE', 'APPROVAL_REQUIRED') from rpc_log where case_name = 's5-stale'),
  'S-5: konfirmasi job tanpa snapshot saat approval sudah basi diteruskan dari preflight (APPROVAL_STALE/APPROVAL_REQUIRED)');
-- ===== F-08: assign_workflow_step RPC (audit trail + guard) =====
-- Versi untuk ITEM3 (dipakai request aktif penguji guard).
insert into public.content_versions (id, content_item_id, version_number, created_by)
values ('e9300000-0000-4000-8000-000000000043', 'e9300000-0000-4000-8000-000000000031', 1, 'e9300000-0000-4000-8000-0000000000a1');
select try_assign_step('f08-forbidden', 'e9300000-0000-4000-8000-0000000000a3', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000051', 'approver', 'e9300000-0000-4000-8000-0000000000a4');
select ok((select (not ok) and code = 'FORBIDDEN' from rpc_log where case_name = 'f08-forbidden'),
  'F-08: strategist tidak boleh mengubah step workflow (FORBIDDEN)');
select try_assign_step('f08-ok', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000051', 'approver', 'e9300000-0000-4000-8000-0000000000a4');
select ok((select ok from rpc_log where case_name = 'f08-ok')
  and (select assignee_user_id = 'e9300000-0000-4000-8000-0000000000a4' from public.approval_steps where id = 'e9300000-0000-4000-8000-000000000051')
  and exists (select 1 from public.activity_logs where entity_type = 'approval_step' and action = 'approval_step_assigned' and actor_user_id = 'e9300000-0000-4000-8000-0000000000a1'),
  'F-08: owner berhasil menugaskan step (assignee tersimpan) + ada baris activity_logs approval_step_assigned');
-- Request aktif oleh UA (owner) untuk menguji guard F-03/F-08.
select try_create_req('f08-req', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000031', 'e9300000-0000-4000-8000-000000000043');
select try_assign_step('f08-self', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000051', 'approver', 'e9300000-0000-4000-8000-0000000000a1');
select ok((select (not ok) and code = 'SELF_APPROVAL_BLOCKED' from rpc_log where case_name = 'f08-self'),
  'F-08: menugaskan pengaju aktif sebagai approver ditolak (SELF_APPROVAL_BLOCKED)');
select try_assign_step('f08-inuse', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000051', 'approver', 'e9300000-0000-4000-8000-0000000000a4');
select ok((select (not ok) and code = 'WORKFLOW_IN_USE' from rpc_log where case_name = 'f08-inuse'),
  'F-08: mengubah step saat request aktif ditolak (WORKFLOW_IN_USE)');
select try_cancel_req('f08-cleanup', 'e9300000-0000-4000-8000-0000000000a1', (select job_id from rpc_log where case_name = 'f08-req'));
-- ===== F-10(a): notifikasi submitter saat request dibatalkan orang lain =====
-- Item tambahan agar target notifikasi tiap uji berbeda.
insert into public.content_items (id, workspace_id, brand_id, title, production_status, owner_user_id)
values
  ('e9300000-0000-4000-8000-000000000033', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000010', 'Konten S6 Lima', 'internal_review', 'e9300000-0000-4000-8000-0000000000a1'),
  ('e9300000-0000-4000-8000-000000000034', 'e9300000-0000-4000-8000-000000000002', 'e9300000-0000-4000-8000-000000000010', 'Konten S6 Enam', 'internal_review', 'e9300000-0000-4000-8000-0000000000a1');
insert into public.content_versions (id, content_item_id, version_number, created_by)
values
  ('e9300000-0000-4000-8000-000000000044', 'e9300000-0000-4000-8000-000000000033', 1, 'e9300000-0000-4000-8000-0000000000a1'),
  ('e9300000-0000-4000-8000-000000000045', 'e9300000-0000-4000-8000-000000000034', 1, 'e9300000-0000-4000-8000-0000000000a1');
-- (a) Owner membatalkan request orang lain (UB) -> submitter UB diberitahu.
select try_create_req('f10a-req', 'e9300000-0000-4000-8000-0000000000a2', 'e9300000-0000-4000-8000-000000000032', 'e9300000-0000-4000-8000-000000000042');
select try_cancel_req('f10a-cancel', 'e9300000-0000-4000-8000-0000000000a1', (select job_id from rpc_log where case_name = 'f10a-req'));
select is((select count(*) from public.notifications where recipient_user_id = 'e9300000-0000-4000-8000-0000000000a2' and type = 'approval_cancelled' and title = 'Approval dibatalkan' and target_id = 'e9300000-0000-4000-8000-000000000032')::int, 1,
  'F-10: submitter diberitahu saat owner membatalkan request-nya');
-- (b) Pengaju membatalkan request sendiri -> tidak ada notifikasi untuk dirinya.
select try_create_req('f10b-req', 'e9300000-0000-4000-8000-0000000000a1', 'e9300000-0000-4000-8000-000000000033', 'e9300000-0000-4000-8000-000000000044');
select try_cancel_req('f10b-cancel', 'e9300000-0000-4000-8000-0000000000a1', (select job_id from rpc_log where case_name = 'f10b-req'));
select is((select count(*) from public.notifications where recipient_user_id = 'e9300000-0000-4000-8000-0000000000a1' and type = 'approval_cancelled' and title = 'Approval dibatalkan' and target_id = 'e9300000-0000-4000-8000-000000000033')::int, 0,
  'F-10: pengaju yang membatalkan sendiri tidak mendapat notifikasi duplikat');
-- (c) Assignee yang juga submitter hanya mendapat satu notifikasi (dedup).
-- UC (approver) tidak boleh membuat request, jadi dedup diuji lewat UB:
-- tetapkan UB sebagai assignee step aktif, lalu UB yang mengajukan.
update public.approval_steps set assignee_user_id = 'e9300000-0000-4000-8000-0000000000a2' where id = 'e9300000-0000-4000-8000-000000000051';
select try_create_req('f10c-req', 'e9300000-0000-4000-8000-0000000000a2', 'e9300000-0000-4000-8000-000000000034', 'e9300000-0000-4000-8000-000000000045');
select try_cancel_req('f10c-cancel', 'e9300000-0000-4000-8000-0000000000a1', (select job_id from rpc_log where case_name = 'f10c-req'));
select is((select count(*) from public.notifications where recipient_user_id = 'e9300000-0000-4000-8000-0000000000a2' and type = 'approval_cancelled' and title = 'Approval dibatalkan' and target_id = 'e9300000-0000-4000-8000-000000000034')::int, 1,
  'F-10: assignee yang juga submitter hanya mendapat satu notifikasi (bukan dua)');

select * from finish();
rollback;
