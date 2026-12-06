-- 0041_batch_s6_fixes.sql -- Batch S-6: temuan S-1 s.d. S-10 + bawaan F-08/F-10(a).
-- Dibuat oleh generator /tmp/gen0041.py dari definisi TERBARU 0020/0028/0040;
-- migrasi lama tidak diubah. Setiap fungsi ditulis ulang utuh (create or replace).
--
-- KEPUTUSAN TERCATAT (S-1): aplikasi TIDAK memiliki cron/worker terjadwal dan
-- migrasi ini TIDAK membuatnya. Job jatuh tempo hanya diproses saat halaman
-- /publishing dibuka (atau endpoint dipanggil). Yang diperbaiki sisi kode:
-- (a) galat RPC proses kini ditampilkan sebagai peringatan di halaman,
-- (b) badge "Perlu perhatian" di dashboard + sidebar. Worker terjadwal
-- (cron/penjadwal) tetap dibutuhkan agar job diproses tepat waktu tanpa
-- kunjungan halaman — itu pekerjaan infrastruktur di luar batch ini.
--
-- Isi: S-7 indeks unik coalesce; S-8 kolom assigned_to; S-3/S-4 preflight;
-- S-6 brand scope di claim; S-10 backoff retry; S-2 sinkronisasi placement
-- saat cancel; S-5 guard konfirmasi; F-10(a) notifikasi submitter;
-- F-08 RPC assign_workflow_step.

-- S-7: kunci duplikat job "segera" (scheduled_at NULL). PostgreSQL
-- menganggap NULL berbeda di indeks unik, jadi dua job immediate untuk
-- placement yang sama bisa lolos bersamaan. coalesce ke -infinity
-- membuat NULL ikut terkunci; predikat sama dengan preflight.
drop index if exists idx_publishing_jobs_idempotency_active;
create unique index idx_publishing_jobs_idempotency_active
  on public.publishing_jobs (placement_id, coalesce(scheduled_at, '-infinity'::timestamptz))
  where status not in ('cancelled', 'failed');

-- S-8: penanggung jawab handoff manual.
alter table public.publishing_jobs
  add column if not exists assigned_to uuid references auth.users(id) on delete set null;
update public.publishing_jobs set assigned_to = created_by where assigned_to is null;

-- S-3/S-4: preflight menolak job kedua dan bentrok kanal.
create or replace function public.publishing_preflight(
  p_placement_id uuid,
  p_scheduled_at timestamptz default null,
  p_timezone text default null,
  p_exclude_job_id uuid default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_caller uuid := auth.uid();
  v_placement public.content_placements%rowtype;
  v_item public.content_items%rowtype;
  v_tz text;
  v_latest_cv uuid;
  v_latest_cv_number integer;
  v_approved boolean := false;
  v_any_approved boolean := false;
  v_client_enabled boolean := false;
  v_latest_client_status text;
  v_checks jsonb := '[]'::jsonb;
  v_block jsonb;
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'code', 'UNAUTHENTICATED', 'message', 'Anda harus masuk dulu.', 'checks', v_checks);
  end if;

  select * into v_placement from public.content_placements where id = p_placement_id;
  if v_placement.id is null then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND', 'message', 'Placement tidak ditemukan.', 'checks', v_checks);
  end if;
  select * into v_item from public.content_items where id = v_placement.content_item_id;
  if v_item.id is null then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND', 'message', 'Content item placement tidak ditemukan.', 'checks', v_checks);
  end if;

  -- Peran + scope (FORBIDDEN hanya untuk peran/scope — pola Phase 5).
  if not public.is_ws_member(v_item.workspace_id, array['owner', 'admin', 'manager', 'strategist']) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Peran Anda tidak boleh menjadwalkan publikasi.', 'checks', v_checks);
  end if;
  if not public.brand_in_scope(v_item.brand_id) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Brand placement ini di luar scope Anda.', 'checks', v_checks);
  end if;

  -- Zona waktu efektif = override (bila diberikan) atau timezone placement
  -- (ASUMSI-6.6: placement menang atas item). Validasi IANA lewat katalog
  -- Postgres — bukan tebak-tebakan string.
  v_tz := coalesce(nullif(btrim(p_timezone), ''), v_placement.timezone);
  if not exists (select 1 from pg_timezone_names where name = v_tz) then
    v_checks := v_checks || jsonb_build_object('key', 'timezone', 'severity', 'block', 'passed', false, 'message', format('Zona waktu "%s" bukan IANA valid.', v_tz));
    return jsonb_build_object('ok', false, 'code', 'TIMEZONE_INVALID', 'message', format('Zona waktu "%s" bukan IANA valid.', v_tz), 'checks', v_checks);
  end if;
  v_checks := v_checks || jsonb_build_object('key', 'timezone', 'severity', 'block', 'passed', true, 'message', format('Zona waktu %s valid (sumber: placement).', v_tz));

  -- Sudah terbit? Satu placement = maksimal satu published_posts (0..1).
  if exists (select 1 from public.published_posts where placement_id = p_placement_id) then
    v_checks := v_checks || jsonb_build_object('key', 'already_published', 'severity', 'block', 'passed', false, 'message', 'Placement ini sudah terbit — tidak bisa dijadwalkan lagi.');
    return jsonb_build_object('ok', false, 'code', 'ALREADY_PUBLISHED', 'message', 'Placement ini sudah terbit — tidak bisa dijadwalkan lagi.', 'checks', v_checks);
  end if;

  -- Approval: versi konten TERBARU harus approved (internal). Request
  -- approved untuk versi lama = basi.
  select id, version_number into v_latest_cv, v_latest_cv_number
    from public.content_versions
    where content_item_id = v_item.id
    order by version_number desc limit 1;
  if v_latest_cv is null then
    v_checks := v_checks || jsonb_build_object('key', 'approval', 'severity', 'block', 'passed', false, 'message', 'Konten ini belum punya versi — tidak bisa dijadwalkan.');
    return jsonb_build_object('ok', false, 'code', 'APPROVAL_REQUIRED', 'message', 'Konten ini belum punya versi — tidak bisa dijadwalkan.', 'checks', v_checks);
  end if;
  select exists (
    select 1 from public.approval_requests
    where target_type = 'content_item' and request_type = 'internal' and status = 'approved'
      and content_version_id = v_latest_cv
  ) into v_approved;
  select exists (
    select 1 from public.approval_requests ar
    where ar.target_type = 'content_item' and ar.request_type = 'internal' and ar.status = 'approved'
      and ar.content_version_id in (select id from public.content_versions where content_item_id = v_item.id)
  ) into v_any_approved;
  if not v_approved then
    if v_any_approved then
      v_checks := v_checks || jsonb_build_object('key', 'approval', 'severity', 'block', 'passed', false, 'message', format('Versi terbaru konten (v%s) belum disetujui — approval lama menunjuk versi yang sudah basi.', v_latest_cv_number));
      return jsonb_build_object('ok', false, 'code', 'APPROVAL_STALE', 'message', format('Versi terbaru konten (v%s) belum disetujui — ajukan dan setujui dulu versi terbarunya.', v_latest_cv_number), 'checks', v_checks);
    end if;
    v_checks := v_checks || jsonb_build_object('key', 'approval', 'severity', 'block', 'passed', false, 'message', format('Versi terbaru konten (v%s) belum disetujui.', v_latest_cv_number));
    return jsonb_build_object('ok', false, 'code', 'APPROVAL_REQUIRED', 'message', format('Konten ini belum disetujui (versi terbaru v%s belum approved). Ajukan dan setujui dulu di tab Approval.', v_latest_cv_number), 'checks', v_checks);
  end if;
  v_checks := v_checks || jsonb_build_object('key', 'approval', 'severity', 'block', 'passed', true, 'message', format('Versi terbaru konten (v%s) sudah disetujui.', v_latest_cv_number));

  -- Gerbang client (0025, F-01 / ADR-0010 §5): bila workspace mengaktifkan
  -- review klien, versi konten TERBARU juga harus disetujui klien.
  -- Semantik "request TERBARU yang menang": status request client terbaru
  -- untuk versi ini yang menentukan — 'approved' → lolos; 'changes_requested' /
  -- 'rejected' → CLIENT_REJECTED; belum ada / masih berjalan / reapproval →
  -- CLIENT_APPROVAL_REQUIRED. Hanya request target content_item yang
  -- diperiksa (sama seperti cek internal di atas; aplikasi hanya membuat
  -- request client target content_item, lihat submit_content_for_client_review).
  -- Bila gerbang mati, blok ini dilewati seluruhnya dan perilaku lama
  -- tidak berubah.
  select coalesce((value_json ->> 'enabled')::boolean, false) into v_client_enabled
    from public.workspace_settings
    where workspace_id = v_item.workspace_id and key = 'approval.client_review_enabled';
  if coalesce(v_client_enabled, false) then
    select status into v_latest_client_status
      from public.approval_requests
      where target_type = 'content_item' and request_type = 'client'
        and content_version_id = v_latest_cv
      order by created_at desc, id desc limit 1;
    if v_latest_client_status = 'approved' then
      v_checks := v_checks || jsonb_build_object('key', 'client_approval', 'severity', 'block', 'passed', true, 'message', format('Review klien untuk versi terbaru (v%s) sudah disetujui.', v_latest_cv_number));
    elsif v_latest_client_status in ('changes_requested', 'rejected') then
      v_checks := v_checks || jsonb_build_object('key', 'client_approval', 'severity', 'block', 'passed', false, 'message', format('Review klien untuk versi terbaru (v%s) %s — konten belum bisa dijadwalkan.', v_latest_cv_number, case when v_latest_client_status = 'rejected' then 'ditolak' else 'minta revisi' end));
      return jsonb_build_object('ok', false, 'code', 'CLIENT_REJECTED', 'message', format('Review klien untuk versi terbaru (v%s) %s — konten belum bisa dijadwalkan sampai klien menyetujui versi terbaru.', v_latest_cv_number, case when v_latest_client_status = 'rejected' then 'ditolak' else 'minta revisi' end), 'checks', v_checks);
    else
      v_checks := v_checks || jsonb_build_object('key', 'client_approval', 'severity', 'block', 'passed', false, 'message', format('Versi terbaru konten (v%s) belum disetujui klien.', v_latest_cv_number));
      return jsonb_build_object('ok', false, 'code', 'CLIENT_APPROVAL_REQUIRED', 'message', format('Versi terbaru konten (v%s) belum disetujui klien — ajukan client review dan tunggu persetujuan klien sebelum menjadwalkan.', v_latest_cv_number), 'checks', v_checks);
    end if;
  end if;

  -- Jadwal: bila diberikan, harus di masa depan.
  if p_scheduled_at is not null and p_scheduled_at <= now() then
    v_checks := v_checks || jsonb_build_object('key', 'schedule', 'severity', 'block', 'passed', false, 'message', 'Jadwal harus di masa depan.');
    return jsonb_build_object('ok', false, 'code', 'SCHEDULE_PAST', 'message', 'Jadwal harus di masa depan — pilih waktu yang belum lewat.', 'checks', v_checks);
  end if;
  if p_scheduled_at is not null then
    v_checks := v_checks || jsonb_build_object('key', 'schedule', 'severity', 'block', 'passed', true, 'message', 'Jadwal di masa depan.');
  end if;

  -- Duplikat: job aktif (bukan cancelled/failed) untuk placement + waktu yang sama.
  if exists (
    select 1 from public.publishing_jobs j
    where j.placement_id = p_placement_id
      and j.scheduled_at is not distinct from p_scheduled_at
      and j.status not in ('cancelled', 'failed')
      and (p_exclude_job_id is null or j.id <> p_exclude_job_id)
  ) then
    v_checks := v_checks || jsonb_build_object('key', 'duplicate', 'severity', 'block', 'passed', false, 'message', 'Sudah ada job aktif untuk placement ini pada waktu yang sama.');
    return jsonb_build_object('ok', false, 'code', 'DUPLICATE_JOB', 'message', 'Sudah ada job aktif untuk placement ini pada waktu yang sama — batalkan dulu job itu atau pilih waktu lain.', 'checks', v_checks);
  end if;

  -- S-4 (batch S-6): satu placement tidak boleh punya dua job aktif pada
  -- waktu berbeda. Job kedua harus menunggu job pertama selesai/dibatalkan.
  if p_exclude_job_id is null and exists (
    select 1 from public.publishing_jobs j
    where j.placement_id = p_placement_id
      and j.scheduled_at is distinct from p_scheduled_at
      and j.status not in ('cancelled', 'failed')
  ) then
    v_checks := v_checks || jsonb_build_object('key', 'active_job', 'severity', 'block', 'passed', false, 'message', 'Placement ini sudah memiliki job aktif pada waktu lain.');
    return jsonb_build_object('ok', false, 'code', 'ACTIVE_JOB_EXISTS', 'message', 'Placement ini sudah memiliki job aktif pada waktu lain — batalkan dulu job itu atau pilih waktu yang sama.', 'checks', v_checks);
  end if;
  -- S-3 (batch S-6): bentrok kanal — placement lain di channel yang sama
  -- pada waktu yang sama persis tidak boleh dijadwalkan bersamaan.
  if p_scheduled_at is not null and exists (
    select 1 from public.content_placements p2
    join public.content_items ci2 on ci2.id = p2.content_item_id
    where p2.id <> p_placement_id
      and ci2.workspace_id = v_item.workspace_id
      and p2.social_channel_id = v_placement.social_channel_id
      and p2.scheduled_at = p_scheduled_at
      and p2.distribution_status not in ('cancelled', 'failed')
  ) then
    v_checks := v_checks || jsonb_build_object('key', 'channel_collision', 'severity', 'block', 'passed', false, 'message', 'Channel ini sudah dipakai placement lain pada waktu yang sama.');
    return jsonb_build_object('ok', false, 'code', 'CHANNEL_COLLISION', 'message', 'Channel ini sudah dipakai placement lain pada waktu yang sama — pilih waktu lain.', 'checks', v_checks);
  end if;
  -- Peringatan (tidak memblokir): belum ada koneksi → manual; format kosong.
  v_checks := v_checks || jsonb_build_object('key', 'connection', 'severity', 'warn', 'passed', true, 'message', 'Belum ada koneksi provider — publikasi dilakukan manual di luar MaTive.');
  if v_placement.platform_format is null or btrim(v_placement.platform_format) = '' then
    v_checks := v_checks || jsonb_build_object('key', 'format', 'severity', 'warn', 'passed', false, 'message', 'Format media belum diisi — lengkapi sebelum publikasi manual.');
  else
    v_checks := v_checks || jsonb_build_object('key', 'format', 'severity', 'warn', 'passed', true, 'message', format('Format media: %s.', v_placement.platform_format));
  end if;

  return jsonb_build_object('ok', true, 'code', 'READY', 'message', 'Preflight lolos — job siap dibuat/diproses.', 'checks', v_checks);
end;
$$;
revoke all on function public.publishing_preflight(uuid, timestamptz, text, uuid) from public;
grant execute on function public.publishing_preflight(uuid, timestamptz, text, uuid) to authenticated;

-- S-8: create mengisi assigned_to = pembuat job.
create or replace function public.create_publishing_job(
  p_placement_id uuid,
  p_scheduled_at timestamptz default null,
  p_timezone text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_caller uuid := auth.uid();
  v_placement public.content_placements%rowtype;
  v_item public.content_items%rowtype;
  v_pre jsonb;
  v_tz text;
  v_sched timestamptz;
  v_status text;
  v_key text;
  v_latest_pv uuid;
  v_job_id uuid;
  v_warn jsonb;
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'code', 'UNAUTHENTICATED', 'message', 'Anda harus masuk dulu.');
  end if;

  select * into v_placement from public.content_placements where id = p_placement_id;
  if v_placement.id is null then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND', 'message', 'Placement tidak ditemukan.');
  end if;
  select * into v_item from public.content_items where id = v_placement.content_item_id;
  if v_item.id is null then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND', 'message', 'Content item placement tidak ditemukan.');
  end if;

  -- Jadwal + zona waktu efektif (ASUMSI-6.6: placement menang).
  v_sched := coalesce(p_scheduled_at, v_placement.scheduled_at);
  v_tz := coalesce(nullif(btrim(p_timezone), ''), v_placement.timezone);

  -- Preflight (blokir + peringatan). Jadwal yang diperiksa = jadwal efektif.
  v_pre := public.publishing_preflight(p_placement_id, v_sched, v_tz, null);
  if not (v_pre ->> 'ok')::boolean then
    return v_pre;
  end if;
  v_warn := jsonb_build_object('warnings', (v_pre -> 'checks'));

  -- Snapshot versi placement terbaru (untuk deteksi PLACEMENT_CHANGED).
  select id into v_latest_pv
    from public.placement_versions
    where placement_id = p_placement_id
    order by version_number desc limit 1;
  if v_latest_pv is null then
    return jsonb_build_object('ok', false, 'code', 'PREFLIGHT_FAILED', 'message', 'Placement ini belum punya versi — tidak bisa dijadwalkan.');
  end if;

  v_status := case when v_sched is not null and v_sched > now() then 'scheduled_locally' else 'ready' end;
  v_key := 'pub:' || p_placement_id::text || ':' || coalesce(to_char(v_sched at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'), 'immediate');

  begin
    insert into public.publishing_jobs (
      workspace_id, placement_id, placement_version_id, scheduled_at, timezone,
      status, idempotency_key, provider_job_id, created_by, assigned_to
    ) values (
      v_item.workspace_id, p_placement_id, v_latest_pv, v_sched, v_tz,
      v_status, v_key, null, v_caller, v_caller
    ) returning id into v_job_id;
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'code', 'DUPLICATE_JOB', 'message', 'Sudah ada job aktif untuk placement ini pada waktu yang sama — batalkan dulu job itu atau pilih waktu lain.');
  end;

  -- Jadwal/status placement mengikuti job (penjadwalan = pembuatan job).
  update public.content_placements
    set scheduled_at = v_sched,
        timezone = v_tz,
        distribution_status = v_status,
        updated_at = now()
    where id = p_placement_id;

  return jsonb_build_object(
    'ok', true, 'code', 'CREATED', 'job_id', v_job_id, 'status', v_status,
    'message', case when v_status = 'scheduled_locally'
      then 'Job publikasi dibuat — dijadwalkan secara lokal (bukan jadwal provider).'
      else 'Job publikasi dibuat — siap dipublikasikan manual.' end,
    'warnings', v_warn
  );
end;
$$;
revoke all on function public.create_publishing_job(uuid, timestamptz, text) from public;
grant execute on function public.create_publishing_job(uuid, timestamptz, text) to authenticated;

-- S-6: claim hanya mengambil job dalam brand scope pemanggil.
create or replace function public.claim_publishing_job(
  p_workspace_id uuid,
  p_job_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_caller uuid := auth.uid();
  v_job public.publishing_jobs%rowtype;
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'code', 'UNAUTHENTICATED', 'message', 'Anda harus masuk dulu.');
  end if;
  if not public.is_ws_member(p_workspace_id, array['owner', 'admin', 'manager', 'strategist']) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Peran Anda tidak boleh memproses antrean publishing.');
  end if;

  update public.publishing_jobs j
    set status = 'sending',
        lease_owner = v_caller,
        lease_until = now() + interval '5 minutes',
        updated_at = now()
    where j.id = (
      select j2.id from public.publishing_jobs j2
      where j2.workspace_id = p_workspace_id
        and public.brand_in_scope((
          select ci.brand_id from public.content_placements pl
          join public.content_items ci on ci.id = pl.content_item_id
          where pl.id = j2.placement_id
        ))
        and (
          (p_job_id is null and (
            (j2.status in ('ready', 'scheduled_locally')
              and (j2.scheduled_at is null or j2.scheduled_at <= now())
              and (j2.next_attempt_at is null or j2.next_attempt_at <= now()))
            or (j2.status = 'sending' and j2.lease_until is not null and j2.lease_until < now())
          ))
          or (p_job_id is not null and j2.id = p_job_id
            and j2.status in ('ready', 'scheduled_locally', 'needs_manual_action', 'sending')
            and (j2.status <> 'sending' or j2.lease_until is null or j2.lease_until < now()))
        )
      order by j2.scheduled_at nulls first, j2.created_at
      limit 1
      for update skip locked
    )
    returning j.* into v_job;

  if v_job.id is null then
    return jsonb_build_object('ok', true, 'code', 'NO_DUE_JOB', 'job_id', null, 'message', 'Tidak ada job yang jatuh tempo.');
  end if;
  return jsonb_build_object('ok', true, 'code', 'CLAIMED', 'job_id', v_job.id, 'placement_id', v_job.placement_id, 'message', 'Job diklaim (lease 5 menit).');
end;
$$;
revoke all on function public.claim_publishing_job(uuid, uuid) from public;
grant execute on function public.claim_publishing_job(uuid, uuid) to authenticated;

-- S-10: backoff retry pertama 1 menit.
create or replace function public.retry_publishing_job(p_job_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_caller uuid := auth.uid();
  v_job public.publishing_jobs%rowtype;
  v_item public.content_items%rowtype;
  v_failures integer;
  v_last_error text;
  v_backoff integer;
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'code', 'UNAUTHENTICATED', 'message', 'Anda harus masuk dulu.');
  end if;

  select * into v_job from public.publishing_jobs where id = p_job_id for update;
  if v_job.id is null then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND', 'message', 'Job tidak ditemukan.');
  end if;
  select * into v_item from public.content_items ci
    join public.content_placements pl on pl.content_item_id = ci.id
    where pl.id = v_job.placement_id;
  if v_item.id is null then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND', 'message', 'Content item job tidak ditemukan.');
  end if;
  if not public.is_ws_member(v_item.workspace_id, array['owner', 'admin', 'manager', 'strategist']) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Peran Anda tidak boleh me-retry job publishing.');
  end if;
  if not public.brand_in_scope(v_item.brand_id) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Brand job ini di luar scope Anda.');
  end if;
  if v_job.status <> 'failed' then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION', 'message', format('Hanya job failed yang bisa di-retry (status saat ini: %s).', v_job.status));
  end if;

  select count(*) into v_failures from public.publishing_attempts
    where publishing_job_id = p_job_id and result_status = 'failed';
  select error_code into v_last_error from public.publishing_attempts
    where publishing_job_id = p_job_id
    order by attempt_number desc limit 1;
  if v_last_error is distinct from 'TRANSIENT_ERROR' then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION', 'message', 'Hanya galat transient yang bisa di-retry — galat terakhir job ini bukan transient, perbaiki manual atau batalkan.');
  end if;
  if v_failures >= 3 then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION', 'message', 'Batas percobaan (3) tercapai — batalkan job ini atau buat job baru.');
  end if;

  -- S-10 (batch S-6): backoff(v_failures) agar retry pertama 1 menit (ASUMSI-6.3: 1-5-15).
  v_backoff := public.publishing_backoff_minutes(v_failures);
  update public.publishing_jobs
    set status = 'ready',
        next_attempt_at = now() + (v_backoff || ' minutes')::interval,
        lease_owner = null, lease_until = null,
        updated_at = now()
    where id = p_job_id;
  update public.content_placements
    set distribution_status = 'ready', updated_at = now()
    where id = v_job.placement_id;
  insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_message_safe, started_at, completed_at)
    values (p_job_id, (select coalesce(max(attempt_number), 0) + 1 from public.publishing_attempts where publishing_job_id = p_job_id),
      'retry_scheduled', format('Retry dijadwalkan sesudah backoff %s menit (percobaan gagal ke-%s dari 3).', v_backoff, v_failures + 1), now(), now());
  update public.publishing_jobs set attempt_count = attempt_count + 1, updated_at = now() where id = p_job_id;

  return jsonb_build_object('ok', true, 'code', 'RETRY_SCHEDULED', 'job_id', p_job_id,
    'next_attempt_at', (now() + (v_backoff || ' minutes')::interval)::text,
    'message', format('Retry dijadwalkan sesudah backoff %s menit.', v_backoff));
end;
$$;
revoke all on function public.retry_publishing_job(uuid) from public;
grant execute on function public.retry_publishing_job(uuid) to authenticated;

-- S-2: cancel membersihkan/menyesuaikan jadwal placement.
create or replace function public.cancel_publishing_job(p_job_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_caller uuid := auth.uid();
  v_job public.publishing_jobs%rowtype;
  v_item public.content_items%rowtype;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'code', 'UNAUTHENTICATED', 'message', 'Anda harus masuk dulu.');
  end if;
  if v_reason = '' then
    return jsonb_build_object('ok', false, 'code', 'INVALID_REASON', 'message', 'Alasan pembatalan wajib diisi.');
  end if;
  if length(v_reason) > 500 then
    return jsonb_build_object('ok', false, 'code', 'INVALID_REASON', 'message', 'Alasan pembatalan maksimal 500 karakter.');
  end if;

  select * into v_job from public.publishing_jobs where id = p_job_id for update;
  if v_job.id is null then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND', 'message', 'Job tidak ditemukan.');
  end if;
  select * into v_item from public.content_items ci
    join public.content_placements pl on pl.content_item_id = ci.id
    where pl.id = v_job.placement_id;
  if v_item.id is null then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND', 'message', 'Content item job tidak ditemukan.');
  end if;
  if not public.is_ws_member(v_item.workspace_id, array['owner', 'admin', 'manager', 'strategist']) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Peran Anda tidak boleh membatalkan job publishing.');
  end if;
  if not public.brand_in_scope(v_item.brand_id) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Brand job ini di luar scope Anda.');
  end if;
  if v_job.status in ('published', 'cancelled') then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION', 'message', format('Job %s tidak bisa dibatalkan (status terminal).', v_job.status));
  end if;
  if v_job.status = 'sending' and v_job.lease_until is not null and v_job.lease_until > now() then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION', 'message', 'Job sedang diproses (lease aktif) — tunggu sampai lease selesai, lalu batalkan.');
  end if;

  update public.publishing_jobs
    set status = 'cancelled', lease_owner = null, lease_until = null, updated_at = now()
    where id = p_job_id;
-- S-2 (batch S-6): sinkronkan placement dengan job aktif yang tersisa.
-- Job aktif = bukan cancelled/failed (definisi yang sama dipakai preflight
-- dan indeks unik). Bila masih ada job aktif lain, jadwal placement mengikuti
-- job aktif terawal; bila tidak ada, bersihkan jadwalnya.
update public.content_placements
  set distribution_status = case
        when exists (select 1 from public.publishing_jobs j
                     where j.placement_id = v_job.placement_id
                       and j.status not in ('cancelled', 'failed'))
        then distribution_status else 'cancelled' end,
      scheduled_at = (
        select j.scheduled_at from public.publishing_jobs j
        where j.placement_id = v_job.placement_id
          and j.status not in ('cancelled', 'failed')
        order by j.scheduled_at asc nulls last, j.created_at asc
        limit 1
      ),
      updated_at = now()
  where id = v_job.placement_id;
  insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_message_safe, started_at, completed_at)
    values (p_job_id, (select coalesce(max(attempt_number), 0) + 1 from public.publishing_attempts where publishing_job_id = p_job_id),
      'cancelled', v_reason, now(), now());
  update public.publishing_jobs set attempt_count = attempt_count + 1, updated_at = now() where id = p_job_id;

  return jsonb_build_object('ok', true, 'code', 'CANCELLED', 'job_id', p_job_id,
    'message', 'Job dibatalkan sebelum terkirim — tanpa efek samping. Slot jadwalnya bebas dipakai lagi.');
end;
$$;
revoke all on function public.cancel_publishing_job(uuid, text) from public;
grant execute on function public.cancel_publishing_job(uuid, text) to authenticated;

-- S-5: confirm menjalankan preflight + guard jadwal/versi/host URL.
create or replace function public.confirm_publishing_job(
  p_job_id uuid,
  p_canonical_url text,
  p_published_at timestamptz
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_caller uuid := auth.uid();
  v_job public.publishing_jobs%rowtype;
  v_item public.content_items%rowtype;
  v_url text := btrim(coalesce(p_canonical_url, ''));
  v_latest_version_id uuid;
  v_preflight jsonb;
  v_url_host text;
  v_platform text;
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'code', 'UNAUTHENTICATED', 'message', 'Anda harus masuk dulu.');
  end if;
  if v_url = '' or length(v_url) > 2048 or v_url ~ '\s' or v_url !~ '^https?://[^/]+' then
    return jsonb_build_object('ok', false, 'code', 'INVALID_URL', 'message', 'URL publikasi tidak valid — isi URL lengkap (http:// atau https://) tanpa spasi.');
  end if;
  if p_published_at is null then
    return jsonb_build_object('ok', false, 'code', 'INVALID_PUBLISHED_AT', 'message', 'Waktu publikasi wajib diisi.');
  end if;
  if p_published_at > now() + interval '5 minutes' then
    return jsonb_build_object('ok', false, 'code', 'INVALID_PUBLISHED_AT', 'message', 'Waktu publikasi tidak boleh di masa depan.');
  end if;

  select * into v_job from public.publishing_jobs where id = p_job_id for update;
  if v_job.id is null then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND', 'message', 'Job tidak ditemukan.');
  end if;
  select * into v_item from public.content_items ci
    join public.content_placements pl on pl.content_item_id = ci.id
    where pl.id = v_job.placement_id;
  if v_item.id is null then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND', 'message', 'Content item job tidak ditemukan.');
  end if;
  if not public.is_ws_member(v_item.workspace_id, array['owner', 'admin', 'manager', 'strategist']) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Peran Anda tidak boleh mengonfirmasi publikasi.');
  end if;
  if not public.brand_in_scope(v_item.brand_id) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Brand job ini di luar scope Anda.');
  end if;
  if v_job.status in ('published', 'cancelled') then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION', 'message', format('Job %s tidak bisa dikonfirmasi terbit (status terminal — buat job baru).', v_job.status));
  end if;
  if v_job.status = 'sending' and v_job.lease_until is not null and v_job.lease_until > now() then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION', 'message', 'Job sedang diproses (lease aktif) — tunggu sampai lease selesai, lalu konfirmasi.');
  end if;
  if exists (select 1 from public.published_posts where placement_id = v_job.placement_id) then
    return jsonb_build_object('ok', false, 'code', 'ALREADY_PUBLISHED', 'message', 'Placement ini sudah terbit — tidak bisa dikonfirmasi dua kali.');
  end if;

  -- S-5 (batch S-6): konfirmasi tidak boleh mendahului jadwal job.
  if v_job.scheduled_at is not null and p_published_at < v_job.scheduled_at then
    return jsonb_build_object('ok', false, 'code', 'PUBLISHED_BEFORE_SCHEDULED', 'message', 'Waktu publikasi lebih awal dari jadwal job — terbitkan sesuai jadwal atau batalkan job ini.');
  end if;
  -- S-5 (batch S-6): placement yang diedit sesudah job dibuat tidak boleh
  -- dikonfirmasi dengan snapshot lama.
  select id into v_latest_version_id from public.content_versions
    where content_item_id = v_item.id order by version_number desc limit 1;
  if v_job.placement_version_id is not null
    and v_latest_version_id is not null
    and v_job.placement_version_id <> v_latest_version_id then
    return jsonb_build_object('ok', false, 'code', 'PLACEMENT_CHANGED', 'message', 'Placement sudah diedit sesudah job ini dibuat — buat job baru dari versi terbaru.');
  end if;
  -- S-5 (batch S-6): jalankan preflight (tanpa cek jadwal/duplikat — pola
  -- yang sama dipakai process_publishing_jobs) sebelum mengonfirmasi.
  v_preflight := public.publishing_preflight(v_job.placement_id, null, v_job.timezone, p_job_id);
  if not coalesce((v_preflight ->> 'ok')::boolean, false) then
    return v_preflight;
  end if;
  -- S-5 (batch S-6): host URL harus cocok dengan platform placement.
  -- Platform yang tidak dikenal dilewati (tidak memblokir).
  select sc.platform into v_platform
    from public.content_placements pl
    join public.social_channels sc on sc.id = pl.social_channel_id
    where pl.id = v_job.placement_id;
  if v_platform is not null and lower(v_platform) in ('instagram', 'tiktok', 'youtube', 'facebook', 'linkedin', 'x', 'threads') then
    v_url_host := lower(split_part(split_part(v_url, '://', 2), '/', 1));
    v_url_host := split_part(v_url_host, ':', 1);
    if not (
      (lower(v_platform) = 'instagram' and v_url_host in ('instagram.com', 'www.instagram.com'))
      or (lower(v_platform) = 'tiktok' and v_url_host in ('tiktok.com', 'www.tiktok.com'))
      or (lower(v_platform) = 'youtube' and v_url_host in ('youtube.com', 'www.youtube.com', 'youtu.be', 'studio.youtube.com'))
      or (lower(v_platform) = 'facebook' and v_url_host in ('facebook.com', 'www.facebook.com'))
      or (lower(v_platform) = 'linkedin' and v_url_host in ('linkedin.com', 'www.linkedin.com'))
      or (lower(v_platform) = 'x' and v_url_host in ('x.com', 'twitter.com', 'www.twitter.com'))
      or (lower(v_platform) = 'threads' and v_url_host in ('threads.net', 'www.threads.net'))
    ) then
      return jsonb_build_object('ok', false, 'code', 'URL_PLATFORM_MISMATCH', 'message', format('URL %s bukan URL %s — isi URL publikasi dari platform placement.', v_url_host, v_platform));
    end if;
  end if;
  insert into public.published_posts (
    workspace_id, placement_id, provider_post_id, canonical_url, published_at,
    confirmation_source, raw_metadata_reference, created_by
  ) values (
    v_item.workspace_id, v_job.placement_id, null, v_url, p_published_at,
    'manual_user_confirmation', 'publishing_job:' || p_job_id::text, v_caller
  );
  update public.publishing_jobs
    set status = 'published', lease_owner = null, lease_until = null, updated_at = now()
    where id = p_job_id;
  update public.content_placements
    set distribution_status = 'published', published_url = v_url, updated_at = now()
    where id = v_job.placement_id;
  insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_message_safe, started_at, completed_at)
    values (p_job_id, (select coalesce(max(attempt_number), 0) + 1 from public.publishing_attempts where publishing_job_id = p_job_id),
      'published', format('Dikonfirmasi manual oleh pengguna — %s.', v_url), now(), now());
  update public.publishing_jobs set attempt_count = attempt_count + 1, updated_at = now() where id = p_job_id;

  return jsonb_build_object('ok', true, 'code', 'PUBLISHED', 'job_id', p_job_id,
    'message', 'Publikasi dikonfirmasi manual — status Published (konfirmasi pengguna, bukan provider).');
end;
$$;
revoke all on function public.confirm_publishing_job(uuid, text, timestamptz) from public;
grant execute on function public.confirm_publishing_job(uuid, text, timestamptz) to authenticated;

-- F-10(a): cancel_approval_request memberi tahu submitter.
create or replace function public.cancel_approval_request(p_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_caller uuid := auth.uid();
  v_req public.approval_requests%rowtype;
  v_role text;
  v_assignee uuid;
  v_item_title text;
begin
  if v_caller is null then
    raise exception 'Autentikasi diperlukan.' using errcode = '42501';
  end if;

  select * into v_req from public.approval_requests where id = p_request_id;
  if not found then
    raise exception 'Approval request tidak ditemukan.' using errcode = 'P0002';
  end if;

  if v_req.status not in ('in_review', 'reapproval_required') then
    raise exception 'Hanya request in_review atau reapproval_required yang dapat dibatalkan (status saat ini: %).', v_req.status
      using errcode = '23514';
  end if;

  select wm.workspace_role into v_role
  from public.workspace_members wm
  where wm.workspace_id = v_req.workspace_id
    and wm.user_id = v_caller
    and wm.membership_status = 'active';

  if v_req.submitted_by <> v_caller and coalesce(v_role, '') not in ('owner', 'admin', 'manager') then
    raise exception 'Hanya pengaju, owner, admin, atau manager yang dapat membatalkan request ini.'
      using errcode = '42501';
  end if;

  update public.approval_requests
  set status = 'cancelled', completed_at = now(), updated_at = now()
  where id = p_request_id;

  insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
  values (v_req.workspace_id, v_caller, 'approval_request', p_request_id, 'cancelled',
    jsonb_build_object('status', v_req.status),
    jsonb_build_object('status', 'cancelled'));

  if v_req.target_type = 'content_item' then
    select title into v_item_title from public.content_items where id = v_req.target_id;
  end if;

  for v_assignee in
    select distinct wm.user_id
    from public.approval_steps s
    join public.workspace_members wm on wm.workspace_id = v_req.workspace_id
      and wm.membership_status = 'active'
      and (s.assignee_user_id = wm.user_id
        or (s.assignee_role is not null and s.assignee_role = wm.workspace_role))
    where s.workflow_id = v_req.workflow_id and s.step_order = v_req.current_step_order
  loop
    if v_assignee <> v_caller then
      insert into public.notifications (workspace_id, recipient_user_id, type, title, body, target_type, target_id)
      values (v_req.workspace_id, v_assignee, 'approval_cancelled',
        'Approval dibatalkan',
        coalesce(v_item_title, 'Request approval') || ' — dibatalkan.',
        v_req.target_type, v_req.target_id);
    end if;
  end loop;

  -- F-10(a) (batch S-6): beri tahu pengaju bila orang lain yang membatalkan.
  -- Lewati bila pengaju = pembatal (sudah tahu) atau pengaju sudah dapat
  -- notifikasi sebagai assignee step aktif di loop di atas.
  if v_req.submitted_by is not null
    and v_req.submitted_by <> v_caller
    and not exists (
      select 1 from public.approval_steps s
      join public.workspace_members wm on wm.workspace_id = v_req.workspace_id
        and wm.membership_status = 'active'
        and (s.assignee_user_id = wm.user_id
          or (s.assignee_role is not null and s.assignee_role = wm.workspace_role))
      where s.workflow_id = v_req.workflow_id
        and s.step_order = v_req.current_step_order
        and wm.user_id = v_req.submitted_by
    )
  then
    insert into public.notifications (workspace_id, recipient_user_id, type, title, body, target_type, target_id)
    values (v_req.workspace_id, v_req.submitted_by, 'approval_cancelled',
      'Approval dibatalkan',
      coalesce(v_item_title, 'Request approval') || ' — dibatalkan.',
      v_req.target_type, v_req.target_id);
  end if;
  return jsonb_build_object('ok', true, 'request_id', p_request_id, 'status', 'cancelled');
end;
$$;
revoke all on function public.cancel_approval_request(uuid) from public;
grant execute on function public.cancel_approval_request(uuid) to authenticated;

-- F-08: RPC assign_workflow_step.
-- F-08: penugasan approver step sebagai RPC (dulu hanya guard di kode TS).
-- Urutan guard sama dengan assignWorkflowStepAction: F-03 dulu, lalu F-08.
create or replace function public.assign_workflow_step(
  p_workspace_id uuid,
  p_step_id uuid,
  p_assignee_role text default null,
  p_assignee_user_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_caller uuid := auth.uid();
  v_step public.approval_steps%rowtype;
  v_allow_self boolean := false;
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'code', 'UNAUTHENTICATED', 'message', 'Anda harus masuk dulu.');
  end if;
  if not public.is_ws_member(p_workspace_id, array['owner', 'admin', 'manager']) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Hanya owner/admin/manager yang boleh mengatur penugasan workflow.');
  end if;
  select * into v_step from public.approval_steps where id = p_step_id;
  if v_step.id is null then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND', 'message', 'Step approval tidak ditemukan.');
  end if;
  if not exists (select 1 from public.approval_workflows w
                 where w.id = v_step.workflow_id and w.workspace_id = p_workspace_id) then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND', 'message', 'Step approval tidak ditemukan.');
  end if;
  -- F-03: jangan tugaskan pengaju request in_review sebagai approver,
  -- kecuali workspace mengizinkan self-approval (value_json.enabled).
  if p_assignee_user_id is not null then
    select coalesce((value_json ->> 'enabled')::boolean, false) into v_allow_self
    from public.workspace_settings
    where workspace_id = p_workspace_id and key = 'approval.allow_self_approval';
    if not coalesce(v_allow_self, false)
      and exists (select 1 from public.approval_requests r
                  where r.workflow_id = v_step.workflow_id
                    and r.workspace_id = p_workspace_id
                    and r.submitted_by = p_assignee_user_id
                    and r.status = 'in_review') then
      return jsonb_build_object('ok', false, 'code', 'SELF_APPROVAL_BLOCKED', 'message', 'Pengguna tersebut sedang mengajukan approval pada workflow ini — tugaskan approver lain (pemisahan tugas).');
    end if;
  end if;
  -- F-08: tolak perubahan step yang sedang dipakai request aktif.
  if exists (select 1 from public.approval_requests r
             where r.workflow_id = v_step.workflow_id
               and r.status in ('in_review', 'reapproval_required')) then
    return jsonb_build_object('ok', false, 'code', 'WORKFLOW_IN_USE', 'message', 'Workflow ini sedang dipakai oleh request approval yang masih ditinjau. Selesaikan atau batalkan request tersebut sebelum mengubah step.');
  end if;
  update public.approval_steps
    set assignee_role = p_assignee_role,
        assignee_user_id = p_assignee_user_id,
        updated_at = now()
    where id = p_step_id;
  insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
  values (p_workspace_id, v_caller, 'approval_step', p_step_id, 'approval_step_assigned',
    jsonb_build_object('assignee_role', v_step.assignee_role, 'assignee_user_id', v_step.assignee_user_id),
    jsonb_build_object('assignee_role', p_assignee_role, 'assignee_user_id', p_assignee_user_id));
  return jsonb_build_object('ok', true, 'step_id', p_step_id);
end;
$$;
revoke all on function public.assign_workflow_step(uuid, uuid, text, uuid) from public;
grant execute on function public.assign_workflow_step(uuid, uuid, text, uuid) to authenticated;

