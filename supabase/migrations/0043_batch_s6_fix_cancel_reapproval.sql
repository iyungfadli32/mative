-- 0043_batch_s6_fix_cancel_reapproval.sql
-- Batch S-6: perbaikan cacat produk yang ditemukan saat diagnosis pgTAP 23.
--
-- CACAT (ditemukan 2026-12-07, tes pgTAP 23 nomor 8/10/11):
-- cancel_publishing_job (0041, perbaikan S-2) membersihkan/memulihkan
-- content_placements.scheduled_at saat job dibatalkan. Perubahan scheduled_at
-- itu memicu trigger trg_check_critical_change_on_placement, yang karena
-- 'scheduled_time' termasuk bidang kritis approval secara default, menandai
-- approval request konten yang sudah 'approved' menjadi 'reapproval_required'.
-- Akibatnya, sesudah satu job dibatalkan, konten tidak bisa lagi dibuatkan job
-- baru tanpa approval ulang, padahal kontennya sendiri tidak pernah berubah.
-- Alur S-4 (buat job pengganti sesudah batal) dan S-7 (job immediate) pun
-- tertutup oleh preflight (APPROVAL_REQUIRED).
--
-- PERBAIKAN (bukan pelonggaran keamanan):
-- Pembatalan job adalah tindakan operasional, bukan perubahan jadwal kritis.
-- cancel_publishing_job kini menandai operasinya lewat GUC lokal-transaksi
-- 'app.skip_placement_critical_check' = 'on' sebelum memperbarui placement;
-- trigger check_critical_change_on_placement diam bila GUC itu 'on'. GUC
-- lokal-transaksi otomatis hilang saat transaksi selesai, dan perubahan jadwal
-- sungguhan (reschedule_placement / edit placement langsung) tidak menandai
-- GUC itu, sehingga tetap meminta approval ulang seperti semula.
-- Tidak ada perubahan pada logika approval, preflight, atau indeks.
-- Migrasi 0041 tidak diubah (sudah live); perbaikan lewat migrasi baru ini.

-- ===== 1. Trigger critical-change placement: diam saat pembatalan job =====
CREATE OR REPLACE FUNCTION public.check_critical_change_on_placement()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_item public.content_items%rowtype;
  v_req public.approval_requests%rowtype;
  v_fields text[];
begin
  -- S-6 (0043): pembatalan publishing job bukan perubahan jadwal kritis.
  -- cancel_publishing_job menandai operasi ini lewat GUC lokal-transaksi
  -- 'app.skip_placement_critical_check' agar trigger ini diam. Perubahan
  -- jadwal sungguhan (reschedule_placement / edit placement) tidak menandai
  -- GUC itu sehingga tetap meminta approval ulang.
  if coalesce(current_setting('app.skip_placement_critical_check', true), '') = 'on' then
    return new;
  end if;
  if tg_op = 'UPDATE' and old.scheduled_at is not distinct from new.scheduled_at then
    return new;
  end if;
  select * into v_item from public.content_items where id = new.content_item_id;
  if v_item.id is null then
    return new;
  end if;
  v_fields := public.approval_critical_fields(v_item.workspace_id);
  if tg_op = 'INSERT' and not ('channel' = any (v_fields)) then
    return new;
  end if;
  if tg_op = 'UPDATE' and not ('scheduled_time' = any (v_fields)) then
    return new;
  end if;
  select * into v_req from public.approval_requests
  where target_type = 'content_item' and target_id = new.content_item_id
    and request_type = 'internal' and status = 'approved'
  order by completed_at desc nulls last, created_at desc limit 1;
  if v_req.id is null then
    return new;
  end if;
  perform public.flag_request_reapproval(v_req.id,
    case when tg_op = 'INSERT'
      then format('Channel baru ditambahkan ke konten "%s" sesudah disetujui — perlu approval ulang.', v_item.title)
      else format('Jadwal konten "%s" diubah sesudah disetujui — perlu approval ulang.', v_item.title)
    end);
  return new;
end;
$function$;

-- ===== 2. cancel_publishing_job: tandai pembatalan lewat GUC =====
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
-- S-6 (0043): pembatalan job bukan perubahan jadwal kritis. Tandai lewat
-- GUC lokal-transaksi agar trigger critical-change placement diam. GUC ini
-- otomatis hilang saat transaksi selesai; perubahan jadwal sungguhan tidak
-- menandainya sehingga tetap meminta approval ulang.
perform set_config('app.skip_placement_critical_check', 'on', true);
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
