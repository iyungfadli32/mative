-- 0053_publishing_r3_timeouts_queue.sql
-- Batch R-3: enforce the 2-minute process timeout at the DB (R-1),
-- report the remaining claimable queue from the process RPC (R-2),
-- and clear next_attempt_at when a job leaves ready (R-3).
-- The caller also enforces the same timeout via AbortSignal.timeout.

create or replace function public.process_publishing_jobs(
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
  v_claim jsonb;
  v_job_id uuid;
  v_job public.publishing_jobs%rowtype;
  v_pre jsonb;
  v_pre_ok boolean;
  v_pre_code text;
  v_pre_msg text;
  v_prior_status text;
  v_recovered_status text;
  v_latest_pv uuid;
  v_n integer := 0;
  v_remaining_due integer := 0;
  v_results jsonb := '[]'::jsonb;
  v_outcome text;
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'code', 'UNAUTHENTICATED', 'message', 'Anda harus masuk dulu.');
  end if;
  if not public.is_ws_member(p_workspace_id, array['owner', 'admin', 'manager', 'strategist']) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Peran Anda tidak boleh memproses antrean publishing.');
  end if;

  loop
    exit when v_n >= 20;
    -- Klaim satu job (p_job_id = satu job saja; null = job jatuh tempo).
    -- (e) T-1: catat status SEBELUM klaim — klaim mengubah status menjadi
    -- 'sending', sehingga jalur periksa-ulang (dari 'needs_manual_action')
    -- tidak lagi bisa dibedakan sesudah klaim.
    v_prior_status := null;
    if p_job_id is not null then
      select status into v_prior_status from public.publishing_jobs where id = p_job_id;
    end if;
    v_claim := public.claim_publishing_job(p_workspace_id, p_job_id);
    if not (v_claim ->> 'ok')::boolean then
      return v_claim;
    end if;
    v_job_id := (v_claim ->> 'job_id')::uuid;
    exit when v_job_id is null;
    -- Bila p_job_id diberikan, proses tepat satu job lalu berhenti.
    v_n := v_n + 1;

    begin
      select * into v_job from public.publishing_jobs where id = v_job_id;

      -- Placement diedit sesudah job dibuat? (snapshot versi ≠ terbaru)
      select id into v_latest_pv
        from public.placement_versions
        where placement_id = v_job.placement_id
        order by version_number desc limit 1;
      if v_latest_pv is distinct from v_job.placement_version_id then
    if v_prior_status = 'needs_manual_action' then
        -- (e) T-1 — periksa ulang: preflight ulang TANPA cek jadwal (job yang
        -- diperiksa ulang sudah jatuh tempo; SCHEDULE_PAST tidak relevan) dan
        -- TANPA cek duplikat waktu (slot job ini sendiri dikecualikan; job aktif
        -- lain tidak bisa memakai slot yang sama selama job ini masih aktif).
        v_pre := public.publishing_preflight(v_job.placement_id, null, v_job.timezone, v_job_id);
        v_pre_ok := (v_pre ->> 'ok')::boolean;
        v_pre_code := v_pre ->> 'code';
        v_pre_msg := v_pre ->> 'message';
        if v_pre_ok then
          -- Pemulihan: snapshot ke versi terbaru + kembali ke ready/scheduled_locally.
          v_recovered_status := case when v_job.scheduled_at <= now() then 'ready' else 'scheduled_locally' end;
          update public.publishing_jobs
            set status = v_recovered_status, placement_version_id = v_latest_pv, lease_owner = null, lease_until = null, next_attempt_at = null, updated_at = now()
            where id = v_job_id;
          update public.content_placements
            set distribution_status = v_recovered_status, updated_at = now()
            where id = v_job.placement_id;
          insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_message_safe, started_at, completed_at)
            values (v_job_id, (select coalesce(max(attempt_number), 0) + 1 from public.publishing_attempts where publishing_job_id = v_job_id),
              'recovered_ready', 'Periksa ulang lolos — snapshot diperbarui ke versi placement terbaru; job kembali ke ' || v_recovered_status || '.', now(), now());
          update public.publishing_jobs set attempt_count = attempt_count + 1, updated_at = now() where id = v_job_id;
          v_results := v_results || jsonb_build_object('job_id', v_job_id, 'outcome', 'recovered_ready', 'code', 'RECOVERED_READY', 'status', v_recovered_status);
        else
          -- Masih ada penghalang nyata: tetap menunggu aksi manual, dengan alasan
          -- preflight terbaru (bukan PLACEMENT_CHANGED).
          update public.publishing_jobs
            set status = 'needs_manual_action', lease_owner = null, lease_until = null, next_attempt_at = null, updated_at = now()
            where id = v_job_id;
          update public.content_placements
            set distribution_status = 'needs_manual_action', updated_at = now()
            where id = v_job.placement_id;
          insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_code, error_message_safe, started_at, completed_at)
            values (v_job_id, (select coalesce(max(attempt_number), 0) + 1 from public.publishing_attempts where publishing_job_id = v_job_id),
              'preflight_failed', v_pre_code, v_pre_msg, now(), now());
          update public.publishing_jobs set attempt_count = attempt_count + 1, updated_at = now() where id = v_job_id;
          v_results := v_results || jsonb_build_object('job_id', v_job_id, 'outcome', 'needs_manual_action', 'code', v_pre_code);
        end if;
    else
          update public.publishing_jobs
            set status = 'needs_manual_action', lease_owner = null, lease_until = null, next_attempt_at = null, updated_at = now()
            where id = v_job_id;
          update public.content_placements
            set distribution_status = 'needs_manual_action', updated_at = now()
            where id = v_job.placement_id;
          insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_code, error_message_safe, started_at, completed_at)
            values (v_job_id, (select coalesce(max(attempt_number), 0) + 1 from public.publishing_attempts where publishing_job_id = v_job_id),
              'handoff_manual', 'PLACEMENT_CHANGED', 'Placement diedit sesudah job dibuat — periksa ulang sebelum publikasi manual.', now(), now());
          update public.publishing_jobs set attempt_count = attempt_count + 1, updated_at = now() where id = v_job_id;
          v_results := v_results || jsonb_build_object('job_id', v_job_id, 'outcome', 'needs_manual_action', 'code', 'PLACEMENT_CHANGED');
    end if;
      else
        -- Preflight ulang (jadwal job sendiri dikecualikan dari cek duplikat).
        v_pre := public.publishing_preflight(v_job.placement_id, v_job.scheduled_at, v_job.timezone, v_job_id);
        v_pre_ok := (v_pre ->> 'ok')::boolean;
        v_pre_code := v_pre ->> 'code';
        v_pre_msg := v_pre ->> 'message';
        if v_pre_ok then
          if v_prior_status = 'needs_manual_action' then
            -- (e) T-1 — periksa ulang lolos: job pulih ke ready/scheduled_locally
            -- (snapshot sudah sama dengan versi terbaru di cabang ini).
            v_recovered_status := case when v_job.scheduled_at <= now() then 'ready' else 'scheduled_locally' end;
            update public.publishing_jobs
              set status = v_recovered_status, lease_owner = null, lease_until = null, next_attempt_at = null, updated_at = now()
              where id = v_job_id;
            update public.content_placements
              set distribution_status = v_recovered_status, updated_at = now()
              where id = v_job.placement_id;
            insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_message_safe, started_at, completed_at)
              values (v_job_id, (select coalesce(max(attempt_number), 0) + 1 from public.publishing_attempts where publishing_job_id = v_job_id),
                'recovered_ready', 'Periksa ulang lolos — job kembali ke ' || v_recovered_status || '.', now(), now());
            update public.publishing_jobs set attempt_count = attempt_count + 1, updated_at = now() where id = v_job_id;
            v_outcome := 'recovered_ready';
            v_pre_code := 'RECOVERED_READY';
          else
            -- Tidak ada provider: handoff ke manual (bukan 'failed').
            update public.publishing_jobs
              set status = 'needs_manual_action', lease_owner = null, lease_until = null, next_attempt_at = null, updated_at = now()
              where id = v_job_id;
            update public.content_placements
              set distribution_status = 'needs_manual_action', updated_at = now()
              where id = v_job.placement_id;
            insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_message_safe, started_at, completed_at)
              values (v_job_id, (select coalesce(max(attempt_number), 0) + 1 from public.publishing_attempts where publishing_job_id = v_job_id),
                'handoff_manual', 'Siap dipublikasikan manual — tidak ada provider di fase ini.', now(), now());
            update public.publishing_jobs set attempt_count = attempt_count + 1, updated_at = now() where id = v_job_id;
            v_outcome := 'needs_manual_action';
          end if;
        else
          -- Preflight gagal → manual juga (bukan blind retry; R6.3).
          update public.publishing_jobs
            set status = 'needs_manual_action', lease_owner = null, lease_until = null, next_attempt_at = null, updated_at = now()
            where id = v_job_id;
          update public.content_placements
            set distribution_status = 'needs_manual_action', updated_at = now()
            where id = v_job.placement_id;
          insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_code, error_message_safe, started_at, completed_at)
            values (v_job_id, (select coalesce(max(attempt_number), 0) + 1 from public.publishing_attempts where publishing_job_id = v_job_id),
              'handoff_manual', v_pre_code, v_pre_msg, now(), now());
          update public.publishing_jobs set attempt_count = attempt_count + 1, updated_at = now() where id = v_job_id;
          v_outcome := 'needs_manual_action';
        end if;
        v_results := v_results || jsonb_build_object('job_id', v_job_id, 'outcome', v_outcome, 'code', v_pre_code);
      end if;
    exception when others then
      -- Galat tak terduga saat memproses job ini → 'failed' (retryable),
      -- loop lanjut ke job berikutnya. TIDAK PERNAH menggagalkan seluruh batch.
      update public.publishing_jobs
        set status = 'failed', lease_owner = null, lease_until = null, next_attempt_at = null, updated_at = now()
        where id = v_job_id;
      update public.content_placements
        set distribution_status = 'failed', updated_at = now()
        where id = (select placement_id from public.publishing_jobs where id = v_job_id);
      insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_code, error_message_safe, started_at, completed_at)
        values (v_job_id, (select coalesce(max(attempt_number), 0) + 1 from public.publishing_attempts where publishing_job_id = v_job_id),
          'failed', 'TRANSIENT_ERROR', 'Pemrosesan job gagal (galat transient) — bisa di-retry.', now(), now());
      update public.publishing_jobs set attempt_count = attempt_count + 1, updated_at = now() where id = v_job_id;
      v_results := v_results || jsonb_build_object('job_id', v_job_id, 'outcome', 'failed', 'code', 'TRANSIENT_ERROR');
    end;

    exit when p_job_id is not null;
  end loop;

  -- R-3 (R-2): jobs still claimable after this call.
  select count(*) into v_remaining_due
    from public.publishing_jobs j2
   where j2.workspace_id = p_workspace_id
     and ((j2.status in ('ready', 'scheduled_locally')
           and (j2.scheduled_at is null or j2.scheduled_at <= now())
           and (j2.next_attempt_at is null or j2.next_attempt_at <= now()))
          or (j2.status = 'sending'
           and j2.lease_until is not null and j2.lease_until < now()));
  return jsonb_build_object('ok', true, 'code', 'PROCESSED', 'processed', v_n, 'remaining_due', v_remaining_due, 'results', v_results,
    'message', format('%s job diproses — tidak ada provider di fase ini, job yang jatuh tempo diserahkan ke publikasi manual.', v_n));
end;
$$;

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

  insert into public.published_posts (
    workspace_id, placement_id, provider_post_id, canonical_url, published_at,
    confirmation_source, raw_metadata_reference, created_by
  ) values (
    v_item.workspace_id, v_job.placement_id, null, v_url, p_published_at,
    'manual_user_confirmation', 'publishing_job:' || p_job_id::text, v_caller
  );
  update public.publishing_jobs
    set status = 'published', lease_owner = null, lease_until = null, next_attempt_at = null, updated_at = now()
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
    set status = 'cancelled', lease_owner = null, lease_until = null, next_attempt_at = null, updated_at = now()
    where id = p_job_id;
  update public.content_placements
    set distribution_status = 'cancelled', updated_at = now()
    where id = v_job.placement_id;
  insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_message_safe, started_at, completed_at)
    values (p_job_id, (select coalesce(max(attempt_number), 0) + 1 from public.publishing_attempts where publishing_job_id = p_job_id),
      'cancelled', v_reason, now(), now());
  update public.publishing_jobs set attempt_count = attempt_count + 1, updated_at = now() where id = p_job_id;

  return jsonb_build_object('ok', true, 'code', 'CANCELLED', 'job_id', p_job_id,
    'message', 'Job dibatalkan sebelum terkirim — tanpa efek samping. Slot jadwalnya bebas dipakai lagi.');
end;
$$;

comment on function public.cancel_publishing_job(uuid, text) is 'RPC Phase 6 (0020): batal eksplisit + alasan wajib (maks 500 karakter). Ditolak dari sending ber-lease aktif dan dari status terminal. SECURITY DEFINER — ditinjau.';

revoke all on function public.cancel_publishing_job(uuid, text) from public;
grant execute on function public.cancel_publishing_job(uuid, text) to authenticated;

-- ============================================================================
-- (12) RPC — confirm_publishing_job
-- ============================================================================
-- Konfirmasi manual: SATU-SATUNYA jalan ke Published di Phase 6.
-- Menulis published_posts + placement published_url + status, satu transaksi.

-- R-1: cap the process RPC at the declared 2-minute budget.
alter function public.process_publishing_jobs(uuid, uuid)
  set statement_timeout = '2min';

-- R-3: backfill rows that already left ready with a stale retry time.
update public.publishing_jobs
   set next_attempt_at = null
 where status in ('published', 'cancelled', 'needs_manual_action', 'failed')
   and next_attempt_at is not null;
