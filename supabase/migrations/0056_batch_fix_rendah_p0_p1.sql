-- 0056_batch_fix_rendah_p0_p1.sql
-- Putaran Perbaikan pasca-verifikasi Rendah MaTive (2026-12-09):
--   P0-1: kembalikan 'comment_created' ke notifications_type_check (0040
--         menciptakannya ulang tanpa nilai itu; komentar biasa gagal).
--   P0-2: gabungkan guard SoD (0031) + pemilihan step paralel F-04 (0031)
--         ke decide_approval_request (0040 menulisnya ulang dari basis
--         0014 sehingga kedua guard itu hilang).
--   P0-3: cancel_publishing_job -> 0043 (sinkronisasi jadwal S-2 + GUC
--         app.skip_placement_critical_check); confirm_publishing_job ->
--         0042 (empat guard S-5). 0053 menulis keduanya ulang dari salinan
--         lama sehingga S-2/S-5 hilang.
--   P0-4: create_publishing_job menolak pembuatan job yang jadwalnya
--         berbeda dari scheduled_at placement selagi ada request approved
--         (SCHEDULE_NOT_APPROVED) — jangan buat job lalu membalik approval.
--         JANGAN exempt via GUC (keputusan desain koordinator).
--   P1-10: change_placement_distribution mencatat kind='distribution' +
--          placement_id pada event (0038), TANPA menghapus guard T-3 0028.
--   P1-16: cancel_approval_request mengembalikan konten 'internal_review'
--          ke 'editing' (membebaskan workflow).
-- ATURAN REWRITE (pelajaran §1.5): setiap definisi ulang fungsi di bawah
-- ini berangkat dari definisi LIVE terbaru via pg_get_functiondef
-- (diambil 2026-12-09, run 48197532634 + 48197898012), BUKAN dari file
-- migrasi lama. Hanya blok yang ditandai (0056) yang berubah dari live.
-- Tidak ada tabel/kolom/policy baru.

-- ===== P0-1: notifications_type_check =====
alter table public.notifications drop constraint if exists notifications_type_check;
alter table public.notifications
  add constraint notifications_type_check
  check (type in ('mention', 'task_assigned', 'task_status_change', 'comment_reply', 'comment_created', 'approval_requested', 'approval_decided', 'approval_reapproval_required', 'approval_cancelled', 'approval_reminder'));

-- ===== P0-2: decide_approval_request (live + guard SoD 0031 + F-04 0031) =====
create or replace function public.decide_approval_request(p_request_id uuid, p_decision text, p_comment text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_caller uuid := auth.uid();
  v_req public.approval_requests%rowtype;
  v_item public.content_items%rowtype;
  v_version public.content_versions%rowtype;
  v_caller_role text;
  v_step public.approval_steps%rowtype;
  v_allow_self_approval boolean;
  v_approved_count integer;
  v_steps_open integer;
  v_next_order integer;
  v_current_version_id uuid;
  v_current_version_number integer;
  v_recipient uuid;
  v_is_final boolean := false;
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'message', 'Anda harus masuk dulu.');
  end if;
  if p_decision is null or p_decision not in ('approved', 'changes_requested', 'rejected') then
    return jsonb_build_object('ok', false, 'message', 'Keputusan tidak dikenal.');
  end if;
  -- Non-approval WAJIB komentar (Dok 07 §4, prompt 05).
  if p_decision <> 'approved' and (p_comment is null or btrim(p_comment) = '') then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
      'message', 'Minta revisi / tolak wajib disertai komentar (alasan).');
  end if;

  select * into v_req from public.approval_requests where id = p_request_id;
  if v_req.id is null then
    return jsonb_build_object('ok', false, 'message', 'Request approval tidak ditemukan.');
  end if;

  -- 7 poin (2–3): member aktif workspace pemilik request.
  if not public.is_ws_member(v_req.workspace_id) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Anda bukan member workspace ini.');
  end if;
  select workspace_role into v_caller_role
  from public.workspace_members
  where workspace_id = v_req.workspace_id and user_id = v_caller and membership_status = 'active';
  if v_caller_role is null then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Membership Anda tidak aktif di workspace ini.');
  end if;

  -- 7 poin (7): request harus 'in_review'.
  if v_req.status <> 'in_review' then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
      'message', format('Request ini sudah %s — tidak bisa diputuskan lagi.', v_req.status));
  end if;

  -- (0056) P0-2 / Batch 5 (0031) F-03: pemisahan tugas (SoD) - pengaju tidak
  -- boleh memutuskan request approval yang dia ajukan sendiri. Workspace
  -- satu orang bisa mengizinkan self-approval lewat setelan workspace
  -- approval.allow_self_approval (default: mati).
  if v_req.submitted_by = v_caller then
    select coalesce((value_json ->> 'enabled')::boolean, false) into v_allow_self_approval
    from public.workspace_settings
    where workspace_id = v_req.workspace_id and key = 'approval.allow_self_approval';
    if not coalesce(v_allow_self_approval, false) then
      return jsonb_build_object('ok', false, 'code', 'FORBIDDEN',
        'message', 'Pengaju tidak boleh memutuskan approval request yang dia ajukan sendiri. Minta approver lain yang memutuskan.');
    end if;
  end if;

  -- Step aktif: step di current_step_order yang menugaskan pemanggil
  -- (penting untuk step paralel: tiap step punya assignee sendiri).
  -- Bila tidak ada step yang menugaskan pemanggil, beri galat yang jelas.
  -- (0056) P0-2 / Batch 5 (0031) F-04: lewati step yang sudah diputuskan
  -- untuk request ini. Pada langkah paralel (step_order sama) dengan
  -- assignee yang sama - role atau user - pemanggil harus mendapat step
  -- berikutnya yang belum diputuskan, bukan step yang sama dua kali.
  select * into v_step from public.approval_steps
  where workflow_id = v_req.workflow_id and step_order = v_req.current_step_order
    and (assignee_user_id = v_caller
      or (assignee_role is not null and assignee_role = v_caller_role))
    and not exists (
      select 1 from public.approval_decisions d
      where d.approval_request_id = v_req.id
        and d.step_id = approval_steps.id
    )
  order by created_at asc limit 1;
  if v_step.id is null then
    if exists (
      select 1 from public.approval_steps
      where workflow_id = v_req.workflow_id and step_order = v_req.current_step_order
    ) then
      return jsonb_build_object('ok', false, 'code', 'FORBIDDEN',
        'message', 'Anda tidak ditugaskan memutuskan di step ini.');
    end if;
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
      'message', 'Step approval untuk request ini tidak ditemukan.');
  end if;

  -- 7 poin (4–5): kapabilitas + penugasan step.
  -- approver penuh; owner/admin/manager HANYA bila ditugaskan eksplisit
  -- sebagai assignee_user_id (matriks "limited", R4.3).
  if v_caller_role = 'approver' then
    if not (v_step.assignee_user_id = v_caller
      or (v_step.assignee_role is not null and v_step.assignee_role = 'approver')) then
      return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Anda tidak ditugaskan memutuskan di step ini.');
    end if;
  elsif v_caller_role in ('owner', 'admin', 'manager') then
    if v_step.assignee_user_id is distinct from v_caller then
      return jsonb_build_object('ok', false, 'code', 'FORBIDDEN',
        'message', 'Peran Anda hanya boleh memutuskan bila ditugaskan eksplisit di step ini.');
    end if;
  else
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Peran Anda tidak boleh memutuskan approval.');
  end if;

  -- Stale check (R4.1 / A4.5): versi yang ditinjau harus versi TERBARU.
  select * into v_version from public.content_versions where id = v_req.content_version_id;
  select * into v_item from public.content_items where id = v_version.content_item_id;
  select id, version_number into v_current_version_id, v_current_version_number
  from public.content_versions
  where content_item_id = v_item.id
  order by version_number desc limit 1;
  if v_req.content_version_id <> v_current_version_id then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
      'message', format('Versi yang ditinjau sudah basi (v%s). Versi terbaru adalah v%s — minta re-review eksplisit atas versi terbaru.',
        v_version.version_number, v_current_version_number));
  end if;
  if v_req.placement_version_id is not null then
    if v_req.placement_version_id <> (
      select id from public.placement_versions
      where placement_id = (select placement_id from public.placement_versions where id = v_req.placement_version_id)
      order by version_number desc limit 1
    ) then
      return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
        'message', 'Versi placement yang ditinjau sudah basi. Minta re-review atas versi placement terbaru.');
    end if;
  end if;

  -- Produksi harus masih dalam review untuk approve internal.
  if p_decision = 'approved' and v_req.request_type = 'internal'
    and v_item.production_status <> 'internal_review' then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
      'message', format('Konten sudah tidak lagi dalam review internal (sekarang %s). Ajukan ulang bila perlu.', v_item.production_status));
  end if;
  if p_decision = 'approved' and v_req.request_type = 'client'
    and v_item.production_status <> 'approved' then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
      'message', 'Konten harus berstatus Disetujui (internal) sebelum review klien disetujui.');
  end if;

  -- Tulis keputusan (append-only; unique melarang dobel per step).
  begin
    insert into public.approval_decisions (approval_request_id, step_id, approver_user_id, decision, comment)
    values (p_request_id, v_step.id, v_caller, p_decision, nullif(btrim(coalesce(p_comment, '')), ''));
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
      'message', 'Anda sudah memutuskan di step ini. Satu approver = satu keputusan per step.');
  end;

  insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
  values (v_req.workspace_id, v_caller, 'approval_request', p_request_id, 'decided',
    jsonb_build_object('status', 'in_review', 'step_order', v_req.current_step_order),
    jsonb_build_object('decision', p_decision, 'step_id', v_step.id,
      'comment', nullif(btrim(coalesce(p_comment, '')), '')));

  -- Evaluasi hasil.
  if p_decision in ('changes_requested', 'rejected') then
    update public.approval_requests
    set status = p_decision, completed_at = now(), updated_at = now()
    where id = p_request_id;
    -- Produksi kembali ke editing (ASUMSI-4.3) bila masih internal_review.
    if v_item.production_status = 'internal_review' then
      update public.content_items set production_status = 'editing', updated_at = now()
      where id = v_item.id;
      insert into public.content_status_events (content_item_id, from_status, to_status, actor_user_id, reason)
      values (v_item.id, 'internal_review', 'editing', v_caller,
        case when p_decision = 'changes_requested' then 'Minta revisi (approval)' else 'Ditolak (approval)' end);
      insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
      values (v_req.workspace_id, v_caller, 'content_item', v_item.id, 'status_changed',
        jsonb_build_object('production_status', 'internal_review'),
        jsonb_build_object('production_status', 'editing'));
    end if;
  else
    -- Approve: hitung quorum step ini (approver berbeda yang menyetujui).
    select count(distinct approver_user_id) into v_approved_count
    from public.approval_decisions
    where approval_request_id = p_request_id and step_id = v_step.id and decision = 'approved';
    if v_approved_count >= v_step.required_count then
      -- Apakah semua step di order ini sudah selesai? (paralel: order sama.)
      select count(*) into v_steps_open
      from public.approval_steps s
      where s.workflow_id = v_req.workflow_id and s.step_order = v_req.current_step_order
        and not exists (
          select 1 from public.approval_decisions d
          where d.approval_request_id = p_request_id and d.step_id = s.id and d.decision = 'approved'
          group by d.step_id
          having count(distinct d.approver_user_id) >= s.required_count
        );
      if v_steps_open = 0 then
        select min(step_order) into v_next_order
        from public.approval_steps
        where workflow_id = v_req.workflow_id and step_order > v_req.current_step_order;
        if v_next_order is null then
          -- Semua step selesai → request approved.
          v_is_final := true;
          update public.approval_requests
          set status = 'approved', completed_at = now(), updated_at = now()
          where id = p_request_id;
          if v_req.request_type = 'internal' and v_item.production_status = 'internal_review' then
            update public.content_items set production_status = 'approved', updated_at = now()
            where id = v_item.id;
            insert into public.content_status_events (content_item_id, from_status, to_status, actor_user_id, reason)
            values (v_item.id, 'internal_review', 'approved', v_caller, 'Disetujui (approval)');
            insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
            values (v_req.workspace_id, v_caller, 'content_item', v_item.id, 'status_changed',
              jsonb_build_object('production_status', 'internal_review'),
              jsonb_build_object('production_status', 'approved'));
          end if;
        else
          update public.approval_requests
          set current_step_order = v_next_order, updated_at = now()
          where id = p_request_id;
        end if;
      end if;
    end if;
  end if;

  -- Batch S-5 (F-07): judul notifikasi membedakan keputusan final vs perantara.
  -- "Approval disetujui" hanya bila request benar-benar approved; keputusan
  -- perantara menyebut step yang sudah lolos dan step berikutnya. Pengaju selalu
  -- diberitahu (termasuk saat self-approve) sebagai jejak; activity log
  -- 'decided' di atas sudah mencatat aktornya.
  insert into public.notifications (workspace_id, recipient_user_id, type, title, body, target_type, target_id)
  values (v_req.workspace_id, v_req.submitted_by, 'approval_decided',
    case
      when p_decision = 'changes_requested' then 'Approval minta revisi'
      when p_decision = 'rejected' then 'Approval ditolak'
      when v_is_final then 'Approval disetujui'
      when v_next_order is not null then 'Disetujui di step ' || v_req.current_step_order || ' — menunggu step ' || v_next_order
      else 'Disetujui di step ' || v_req.current_step_order || ' — menunggu approver lain'
    end,
    v_item.title || ' — versi v' || v_version.version_number,
    v_req.target_type, v_req.target_id);

  -- Beritahu assignee step berikutnya saat request maju ke step baru.
  if p_decision = 'approved' and v_next_order is not null then
    for v_recipient in
      select distinct wm.user_id
      from public.approval_steps s
      join public.workspace_members wm on wm.workspace_id = v_req.workspace_id
        and wm.membership_status = 'active'
        and (s.assignee_user_id = wm.user_id
          or (s.assignee_role is not null and s.assignee_role = wm.workspace_role))
      where s.workflow_id = v_req.workflow_id and s.step_order = v_next_order
    loop
      if v_recipient <> v_caller then
        insert into public.notifications (workspace_id, recipient_user_id, type, title, body, target_type, target_id)
        values (v_req.workspace_id, v_recipient, 'approval_requested',
          'Approval menunggu Anda — step ' || v_next_order,
          v_item.title || ' — versi v' || v_version.version_number,
          v_req.target_type, v_req.target_id);
      end if;
    end loop;
  end if;

  -- Kuorum belum penuh: ingatkan approver tersisa di step yang sama.
  if p_decision = 'approved' and not v_is_final and v_next_order is null then
    for v_recipient in
      select distinct wm.user_id
      from public.approval_steps s
      join public.workspace_members wm on wm.workspace_id = v_req.workspace_id
        and wm.membership_status = 'active'
        and (s.assignee_user_id = wm.user_id
          or (s.assignee_role is not null and s.assignee_role = wm.workspace_role))
      where s.workflow_id = v_req.workflow_id and s.step_order = v_req.current_step_order
        and not exists (
          select 1 from public.approval_decisions d
          where d.approval_request_id = p_request_id
            and d.step_id = s.id
            and d.decision = 'approved'
            and d.approver_user_id = wm.user_id
        )
    loop
      if v_recipient <> v_caller then
        insert into public.notifications (workspace_id, recipient_user_id, type, title, body, target_type, target_id)
        values (v_req.workspace_id, v_recipient, 'approval_requested',
          'Disetujui di step ' || v_req.current_step_order || ' — menunggu keputusan Anda',
          v_item.title || ' — versi v' || v_version.version_number,
          v_req.target_type, v_req.target_id);
      end if;
    end loop;
  end if;

  return jsonb_build_object('ok', true, 'request_id', p_request_id, 'decision', p_decision);
end;
$$;

revoke all on function public.decide_approval_request(uuid, text, text) from public;
grant execute on function public.decide_approval_request(uuid, text, text) to authenticated;

-- ===== P0-3: cancel_publishing_job (live + S-2 0041/0043 + GUC 0043) =====
-- Live = versi 0053 yang dipangkas (tanpa sinkronisasi jadwal S-2, tanpa
-- GUC). Blok 0043 disisipkan apa adanya; 'next_attempt_at = null' pada
-- update job dipertahankan dari live (0041/0043 tidak memilikinya).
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

-- ===== P0-3: confirm_publishing_job (live + empat guard S-5 0042) =====
-- Live = versi 0053 yang dipangkas (tanpa keempat guard S-5). Blok 0042
-- disisipkan apa adanya; 'next_attempt_at = null' pada update job
-- dipertahankan dari live (0042 tidak memilikinya).
create or replace function public.confirm_publishing_job(p_job_id uuid, p_canonical_url text, p_published_at timestamptz)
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

revoke all on function public.confirm_publishing_job(uuid, text, timestamptz) from public;
grant execute on function public.confirm_publishing_job(uuid, text, timestamptz) to authenticated;

-- ===== P0-4: create_publishing_job (live + penolakan SCHEDULE_NOT_APPROVED) =====
-- Keputusan desain koordinator: flip approval itu BENAR dan tetap (scheduled_time
-- bidang kritis, ADR-0010 §3). Yang diperbaiki adalah urutan diam-diam: preflight
-- lolos -> job dibuat di waktu yang tidak disetujui -> trigger baru membalik
-- approval. Kini pembuatan job DITOLAK di muka bila jadwal efektif berbeda
-- dari scheduled_at placement selagi ada request internal 'approved' untuk
-- item itu. JANGAN exempt via GUC — itu membiarkan publikasi di waktu yang
-- tidak pernah disetujui. Penolakan diletakkan SESUDAH preflight (agar
-- ACTIVE_JOB_EXISTS / DUPLICATE_JOB / APPROVAL_STALE tetap menang) dan
-- SEBELUM insert/write-back (agar tidak ada job yang tercipta).
create or replace function public.create_publishing_job(p_placement_id uuid, p_scheduled_at timestamptz default null, p_timezone text default null)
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

  -- (0056) P0-4: jadwal job yang berbeda dari jadwal placement yang
  -- disetujui tidak boleh dibuat diam-diam. Preflight di atas sudah
  -- memastikan ada request 'approved' untuk versi terbaru; bila jadwal
  -- efektif berbeda dari scheduled_at placement sementara request approved
  -- itu masih ada, TOLAK dengan pesan jelas — jangan buat job lalu membalik
  -- approval sesudahnya.
  if v_sched is distinct from v_placement.scheduled_at
    and exists (select 1 from public.approval_requests
                where target_type = 'content_item' and target_id = v_item.id
                  and request_type = 'internal' and status = 'approved') then
    return jsonb_build_object('ok', false, 'code', 'SCHEDULE_NOT_APPROVED',
      'message', format('Jadwal job (%s) berbeda dari jadwal placement yang disetujui (%s) — pakai jadwal placement, atau ubah jadwal placement lalu ajukan ulang approval.',
        coalesce(to_char(v_sched at time zone 'UTC', 'YYYY-MM-DD HH24:MI'), 'segera'),
        coalesce(to_char(v_placement.scheduled_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI'), 'segera')));
  end if;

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

-- ===== P1-10: change_placement_distribution (live 0028 + insert kind/placement_id 0038) =====
-- Live = definisi 0028 (guard T-3 + loop batal manual). JANGAN terapkan 0038
-- apa adanya — 0038 menghapus guard T-3. Yang digabung ke sini HANYA insert
-- event 7 kolom dari 0038:82-86 (kind='distribution', placement_id).
create or replace function public.change_placement_distribution(p_placement_id uuid, p_to_status text, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_pl public.content_placements%rowtype;
  v_item public.content_items%rowtype;
  v_allowed boolean := false;
  v_cancel_job record;
  v_caller uuid := auth.uid();
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'message', 'Anda harus masuk dulu.');
  end if;
  select * into v_pl from public.content_placements where id = p_placement_id;
  if v_pl.id is null then
    return jsonb_build_object('ok', false, 'message', 'Placement tidak ditemukan.');
  end if;
  select * into v_item from public.content_items where id = v_pl.content_item_id;
  if v_item.id is null then
    return jsonb_build_object('ok', false, 'message', 'Content item induk tidak ditemukan.');
  end if;
  if p_to_status is null or p_to_status not in (
    'draft', 'ready', 'scheduled_locally', 'sending',
    'uploaded_or_draft_created', 'published', 'failed',
    'needs_manual_action', 'cancelled'
  ) then
    return jsonb_build_object('ok', false, 'message', 'Status distribusi tujuan tidak dikenal.');
  end if;
  if v_pl.distribution_status = p_to_status then
    return jsonb_build_object('ok', false, 'message', 'Placement sudah berada di status distribusi tersebut.');
  end if;
  if not public.can_edit_placement(p_placement_id) then
    return jsonb_build_object('ok', false, 'message', 'Anda tidak berhak mengubah status distribusi placement ini.');
  end if;


  -- (e) T-3: 'published' dan 'uploaded_or_draft_created' HANYA boleh ditulis
  -- RPC publishing (confirm_publishing_job / alur proses). Perubahan manual ke
  -- sana memalsukan status tanpa job dan tanpa bukti terbit.
  if p_to_status in ('published', 'uploaded_or_draft_created') then
    return jsonb_build_object('ok', false, 'code', 'DISTRIBUTION_MANUAL_PUBLISH_FORBIDDEN',
      'message', 'Status "' || p_to_status || '" hanya boleh ditulis lewat alur publishing (konfirmasi manual job) — tidak bisa diubah manual dari form distribusi.');
  end if;
  v_allowed := case v_pl.distribution_status
    when 'draft' then p_to_status in ('ready', 'cancelled')
    when 'ready' then p_to_status in ('scheduled_locally', 'draft', 'cancelled')
    when 'scheduled_locally' then p_to_status in ('sending', 'ready', 'cancelled')
    when 'sending' then p_to_status in ('uploaded_or_draft_created', 'failed', 'needs_manual_action')
    when 'uploaded_or_draft_created' then p_to_status in ('published', 'failed', 'needs_manual_action')
    when 'published' then false
    when 'failed' then p_to_status in ('ready', 'cancelled')
    when 'needs_manual_action' then p_to_status in ('ready', 'cancelled')
    when 'cancelled' then p_to_status in ('ready')
    else false
  end;
  if not v_allowed then
    return jsonb_build_object('ok', false, 'message', format('Transisi distribusi %s → %s tidak diizinkan.', v_pl.distribution_status, p_to_status));
  end if;

  update public.content_placements set
    distribution_status = p_to_status,
    updated_at = now()
  where id = p_placement_id;

  -- (0056) P1-10 / Batch S-3 (0038): event distribusi mencatat
  -- kind='distribution' dan placement_id (guard T-3 di atas tetap utuh).
  insert into public.content_status_events (
    content_item_id, from_status, to_status, actor_user_id, reason, kind, placement_id
  ) values (
    v_pl.content_item_id, v_pl.distribution_status, p_to_status, v_caller,
    'distribusi: ' || coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'perubahan status distribusi placement'),
  'distribution', p_placement_id
  );

  insert into public.activity_logs (
    workspace_id, actor_user_id, entity_type, entity_id, action,
    before_snapshot, after_snapshot
  ) values (
    v_item.workspace_id, v_caller, 'content_placement', p_placement_id, 'distribution_status_changed',
    jsonb_build_object('distribution_status', v_pl.distribution_status),
    jsonb_build_object('distribution_status', p_to_status)
  );

  -- (e) T-3: perubahan manual ke 'cancelled' membatalkan job aktif terkait
  -- (ready/scheduled_locally/needs_manual_action, plus 'sending' yang lease-nya
  -- sudah kedaluwarsa) dan mencatatnya di publishing_attempts, supaya job tidak
  -- lagi menimpa status placement sesudah dibatalkan manual.
  if p_to_status = 'cancelled' then
    for v_cancel_job in
      select id from public.publishing_jobs
      where placement_id = p_placement_id
        and (status in ('ready', 'scheduled_locally', 'needs_manual_action')
          or (status = 'sending' and (lease_until is null or lease_until <= now())))
    loop
      update public.publishing_jobs
        set status = 'cancelled', lease_owner = null, lease_until = null, next_attempt_at = null, updated_at = now()
        where id = v_cancel_job.id;
      insert into public.publishing_attempts (publishing_job_id, attempt_number, result_status, error_message_safe, started_at, completed_at)
        values (v_cancel_job.id, (select coalesce(max(attempt_number), 0) + 1 from public.publishing_attempts where publishing_job_id = v_cancel_job.id),
          'cancelled', 'Dibatalkan: status distribusi placement diubah manual menjadi cancelled.', now(), now());
      update public.publishing_jobs set attempt_count = attempt_count + 1, updated_at = now() where id = v_cancel_job.id;
    end loop;
  end if;
  return jsonb_build_object('ok', true, 'from_status', v_pl.distribution_status, 'to_status', p_to_status);
end;
$$;

revoke all on function public.change_placement_distribution(uuid, text, text) from public;
grant execute on function public.change_placement_distribution(uuid, text, text) to authenticated;

-- ===== P1-16: cancel_approval_request (live + kembali ke Editing) =====
-- Live = versi 0040 (hanya membatalkan request; konten tetap
-- 'internal_review' sehingga workflow terasa terkunci). Kini pembatalan
-- mengembalikan konten 'internal_review' ke 'editing' — cermin perilaku
-- decide saat changes_requested/rejected (ASUMSI-4.3). Bila produksi sudah
-- 'approved' (request reapproval_required yang dibatalkan), status produksi
-- dibiarkan. Kunci workflow di assign_workflow_step (0041) sendiri sudah
-- benar — ia hanya menghitung request in_review/reapproval_required,
-- bukan yang dibatalkan — jadi tidak diubah.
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

  -- (0056) P1-16: pembatalan membebaskan workflow — konten yang masih
  -- 'internal_review' kembali ke 'editing' (beserta jejak event + log,
  -- cermin decide saat minta revisi/ditolak).
  if v_req.target_type = 'content_item' then
    update public.content_items set production_status = 'editing', updated_at = now()
    where id = v_req.target_id and production_status = 'internal_review';
    if found then
      insert into public.content_status_events (content_item_id, from_status, to_status, actor_user_id, reason)
      values (v_req.target_id, 'internal_review', 'editing', v_caller, 'Approval dibatalkan');
      insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
      values (v_req.workspace_id, v_caller, 'content_item', v_req.target_id, 'status_changed',
        jsonb_build_object('production_status', 'internal_review'),
        jsonb_build_object('production_status', 'editing'));
    end if;
  end if;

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
