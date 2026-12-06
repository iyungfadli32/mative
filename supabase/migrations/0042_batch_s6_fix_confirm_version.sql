-- 0042_batch_s6_fix_confirm_version.sql
-- Perbaikan atas 0041 (batch S-6, temuan S-5): guard PLACEMENT_CHANGED di
-- confirm_publishing_job membandingkan snapshot job (id placement_versions)
-- dengan id terbaru content_versions. Kedua tabel memakai UUID yang tidak
-- pernah sama, sehingga PLACEMENT_CHANGED selalu terpicu dan konfirmasi
-- manual tidak pernah berhasil (regresi dari 0041). Perbaikan ini
-- membandingkan dengan id terbaru placement_versions untuk placement itu,
-- pola yang sama dipakai create_publishing_job dan process_publishing_jobs.
-- Tidak ada perubahan skema; hanya definisi ulang confirm_publishing_job.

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
  select id into v_latest_version_id from public.placement_versions
    where placement_id = v_job.placement_id order by version_number desc limit 1;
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
