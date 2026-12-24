-- 0057 — Putaran tindak lanjut P1-18/19/20/21 (24 Des 2026).
-- Tiga fungsi didefinisikan ulang dari definisi LIVE terakhir:
--   create_approval_request  = 0040 (terakhir diubah di sana)
--   cancel_approval_request  = 0056
--   cancel_publishing_job    = 0056
-- Tanpa tabel/policy baru.
--
-- P1-21 + P1-19 (pemulihan reapproval ujung-ke-ujung):
--   * create_approval_request: pengajuan ulang saat request aktifnya
--     'reapproval_required' (versi sama) MEMBUKA ULANG request itu
--     (status -> in_review, step 1) alih-alih ditolak "Sudah ada request
--     approval aktif" — spanduk pemulihan menyuruh pindah ke Editing lalu
--     ajukan ulang, dan kini ajukan ulang itu benar-benar jalan tanpa
--     membatalkan request lama dulu. Request reapproval_required basi
--     (versi lain, target+tipe sama) dibatalkan sebagai tergantikan saat
--     request baru dibuat, supaya tidak menggantung selamanya.
--   * cancel_approval_request: membatalkan request 'reapproval_required'
--     dari konten 'approved' kini mengembalikan produksi ke 'editing'
--     (cermin P1-16 internal_review -> editing). Sebelumnya produksi
--     tetap 'approved' tanpa request aktif = jalan buntu (tidak bisa
--     ajukan ulang, tidak ada transisi approved -> editing).
-- P1-20 (lock-out placement):
--   * cancel_publishing_job: sinkronisasi S-2 TIDAK lagi mengosongkan
--     scheduled_at placement dan TIDAK lagi menandai distribution
--     'cancelled' saat job aktif terakhir dibatalkan. Jadwal yang tampil
--     tetap jadwal yang disetujui, sehingga job baru di jadwal sama
--     lolos P0-4 tanpa approval ulang; kartu placement tetap tampil di
--     kalender. Bila masih ada job aktif lain, jadwal tetap mengikuti
--     job aktif terawal (perilaku lama dipertahankan).

-- ===== P1-19: create_approval_request (live 0040 + buka-ulang reapproval) =====
create or replace function public.create_approval_request(
  p_content_item_id uuid,
  p_content_version_id uuid,
  p_placement_version_id uuid default null,
  p_request_type text default 'internal'
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_caller uuid := auth.uid();
  v_item public.content_items%rowtype;
  v_version public.content_versions%rowtype;
  v_pversion public.placement_versions%rowtype;
  v_placement public.content_placements%rowtype;
  v_wf jsonb;
  v_workflow_id uuid;
  v_request_id uuid;
  v_target_type text;
  v_target_id uuid;
  v_from_status text;
  v_client_enabled boolean := false;
  v_recipient uuid;
  v_reopen_id uuid;
  v_stale_id uuid;
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'message', 'Anda harus masuk dulu.');
  end if;
  if p_request_type is null or p_request_type not in ('internal', 'client') then
    return jsonb_build_object('ok', false, 'message', 'Tipe request tidak dikenal.');
  end if;

  select * into v_item from public.content_items where id = p_content_item_id;
  if v_item.id is null then
    return jsonb_build_object('ok', false, 'message', 'Content item tidak ditemukan.');
  end if;
  -- 7 poin Dok 06 §4 (1–6): submit = boleh edit konten ini.
  if not public.can_edit_content_item(p_content_item_id) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Anda tidak berhak mengajukan konten ini untuk approval.');
  end if;

  select * into v_version from public.content_versions where id = p_content_version_id;
  if v_version.id is null or v_version.content_item_id <> p_content_item_id then
    return jsonb_build_object('ok', false, 'message', 'Versi konten tidak ditemukan untuk item ini.');
  end if;
  -- Stale submit ditolak: hanya versi TERBARU yang boleh diajukan.
  if v_version.version_number <> (
    select max(version_number) from public.content_versions where content_item_id = p_content_item_id
  ) then
    return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
      'message', format('Versi yang diajukan sudah basi (v%s). Ajukan versi terbaru (v%s).',
        v_version.version_number,
        (select max(version_number) from public.content_versions where content_item_id = p_content_item_id)));
  end if;

  if p_placement_version_id is not null then
    select * into v_pversion from public.placement_versions where id = p_placement_version_id;
    if v_pversion.id is null then
      return jsonb_build_object('ok', false, 'message', 'Versi placement tidak ditemukan.');
    end if;
    select * into v_placement from public.content_placements where id = v_pversion.placement_id;
    if v_placement.id is null or v_placement.content_item_id <> p_content_item_id then
      return jsonb_build_object('ok', false, 'message', 'Versi placement bukan milik konten ini.');
    end if;
    if v_pversion.version_number <> (
      select max(version_number) from public.placement_versions where placement_id = v_pversion.placement_id
    ) then
      return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
        'message', 'Versi placement yang diajukan sudah basi. Ajukan versi placement terbaru.');
    end if;
    v_target_type := 'placement';
    v_target_id := v_pversion.placement_id;
  else
    v_target_type := 'content_item';
    v_target_id := p_content_item_id;
  end if;

  -- Gerbang client (ADR-0010 §5): opt-in + butuh internal approved dulu.
  if p_request_type = 'client' then
    select coalesce((value_json ->> 'enabled')::boolean, false) into v_client_enabled
    from public.workspace_settings
    where workspace_id = v_item.workspace_id and key = 'approval.client_review_enabled';
    if not coalesce(v_client_enabled, false) then
      return jsonb_build_object('ok', false, 'code', 'FORBIDDEN',
        'message', 'Review klien tidak diaktifkan di workspace ini. Aktifkan dulu di pengaturan approval.');
    end if;
    if not exists (
      select 1 from public.approval_requests
      where target_type = 'content_item' and target_id = p_content_item_id
        and content_version_id = p_content_version_id
        and request_type = 'internal' and status = 'approved'
    ) then
      return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
        'message', 'Review klien hanya bisa diminta setelah approval internal untuk versi ini disetujui.');
    end if;
    if v_item.production_status <> 'approved' then
      return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
        'message', 'Konten harus berstatus Disetujui (internal) sebelum review klien.');
    end if;
  else
    -- Internal: hanya dari editing / internal_review.
    if v_item.production_status not in ('editing', 'internal_review') then
      return jsonb_build_object('ok', false, 'code', 'INVALID_STATE_TRANSITION',
        'message', format('Konten berstatus %s tidak bisa diajukan untuk approval. Pindahkan dulu ke Editing.', v_item.production_status));
    end if;
  end if;

  -- Satu request aktif per (target, versi, placement, tipe) — cegah dobel.
  -- (0057) P1-19: pengecualian untuk 'reapproval_required' — pengajuan
  -- ulang MEMBUKA ULANG request itu (pemulihan resmi spanduk: pindah ke
  -- Editing -> perbaiki -> ajukan ulang), bukan ditolak dan bukan
  -- menuntut pembatalan request lama dulu (pembatalan dari 'approved'
  -- dulu menjebak ke jalan buntu P1-21).
  select id, workflow_id into v_reopen_id, v_workflow_id
  from public.approval_requests
  where target_type = v_target_type and target_id = v_target_id
    and content_version_id = p_content_version_id
    and coalesce(placement_version_id, '00000000-0000-0000-0000-000000000000'::uuid)
      = coalesce(p_placement_version_id, '00000000-0000-0000-0000-000000000000'::uuid)
    and request_type = p_request_type
    and status = 'reapproval_required'
  limit 1;

  if v_reopen_id is null and exists (
    select 1 from public.approval_requests
    where target_type = v_target_type and target_id = v_target_id
      and content_version_id = p_content_version_id
      and coalesce(placement_version_id, '00000000-0000-0000-0000-000000000000'::uuid)
        = coalesce(p_placement_version_id, '00000000-0000-0000-0000-000000000000'::uuid)
      and request_type = p_request_type
      and status in ('submitted', 'in_review')
  ) then
    return jsonb_build_object('ok', false, 'message', 'Sudah ada request approval aktif untuk versi ini.');
  end if;

  -- (0057) Request reapproval_required basi (versi lain, target+tipe sama)
  -- tergantikan oleh pengajuan ini — batalkan supaya tidak menggantung
  -- sebagai request aktif selamanya.
  for v_stale_id in
    update public.approval_requests
    set status = 'cancelled', completed_at = now(), updated_at = now()
    where target_type = v_target_type and target_id = v_target_id
      and request_type = p_request_type
      and status = 'reapproval_required'
      and (v_reopen_id is null or id <> v_reopen_id)
    returning id
  loop
    insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
    values (v_item.workspace_id, v_caller, 'approval_request', v_stale_id, 'cancelled',
      jsonb_build_object('status', 'reapproval_required'),
      jsonb_build_object('status', 'cancelled', 'reason', 'superseded_by_resubmission'));
  end loop;

  if v_reopen_id is not null then
    -- Buka ulang: kembali ke step 1 workflow yang sama, pengaju + tenggat
    -- diperbarui. Keputusan lama tetap append-only di riwayat.
    update public.approval_requests
    set status = 'in_review', submitted_by = v_caller, submitted_at = now(),
        current_step_order = 1, due_at = now() + interval '3 days',
        completed_at = null, updated_at = now()
    where id = v_reopen_id;
    v_request_id := v_reopen_id;
  else
    v_wf := public.get_or_create_default_workflow(v_item.workspace_id);
    if not (v_wf ->> 'ok')::boolean then
      return v_wf;
    end if;
    v_workflow_id := (v_wf ->> 'workflow_id')::uuid;

    insert into public.approval_requests (
      workspace_id, target_type, target_id, content_version_id,
      placement_version_id, workflow_id, request_type, status,
      submitted_by, current_step_order, due_at
    ) values (
      v_item.workspace_id, v_target_type, v_target_id, p_content_version_id,
      p_placement_version_id, v_workflow_id, p_request_type, 'in_review',
      v_caller, 1, now() + interval '3 days'
    ) returning id into v_request_id;
  end if;

  -- Internal: production → internal_review (bila belum) + event + log.
  if p_request_type = 'internal' and v_item.production_status = 'editing' then
    v_from_status := v_item.production_status;
    update public.content_items set production_status = 'internal_review', updated_at = now()
    where id = p_content_item_id;
    insert into public.content_status_events (content_item_id, from_status, to_status, actor_user_id, reason)
    values (p_content_item_id, v_from_status, 'internal_review', v_caller, 'Diajukan untuk approval');
    insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
    values (v_item.workspace_id, v_caller, 'content_item', p_content_item_id, 'submitted_for_approval',
      jsonb_build_object('production_status', v_from_status),
      jsonb_build_object('production_status', 'internal_review', 'approval_request_id', v_request_id,
        'reopened', v_reopen_id is not null));
  else
    insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
    values (v_item.workspace_id, v_caller, 'approval_request', v_request_id, 'submitted',
      jsonb_build_object('request_type', p_request_type),
      jsonb_build_object('status', 'in_review', 'content_version_id', p_content_version_id));
  end if;

  -- Notifikasi ke assignee step 1 (user eksplisit ATAU semua member role itu).
  for v_recipient in
    select distinct wm.user_id
    from public.approval_steps s
    join public.workspace_members wm on wm.workspace_id = v_item.workspace_id
      and wm.membership_status = 'active'
      and (s.assignee_user_id = wm.user_id
        or (s.assignee_role is not null and s.assignee_role = wm.workspace_role))
    where s.workflow_id = v_workflow_id and s.step_order = 1
  loop
    if v_recipient <> v_caller then
      insert into public.notifications (workspace_id, recipient_user_id, type, title, body, target_type, target_id)
      values (v_item.workspace_id, v_recipient,
        'approval_requested',
        case when p_request_type = 'client' then 'Review klien diminta' else 'Approval diminta' end,
        v_item.title || ' — versi v' || v_version.version_number,
        v_target_type, v_target_id);
    end if;
  end loop;

  return jsonb_build_object('ok', true, 'request_id', v_request_id,
    'request_type', p_request_type, 'status', 'in_review',
    'reopened', v_reopen_id is not null);
end;
$$;


revoke all on function public.create_approval_request(uuid, uuid, uuid, text) from public;
grant execute on function public.create_approval_request(uuid, uuid, uuid, text) to authenticated;

-- ===== P1-21: cancel_approval_request (live 0056 + approved -> editing) =====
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
  v_from_status text;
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
  -- (0057) P1-21: membatalkan request 'reapproval_required' dari konten
  -- 'approved' juga mengembalikan produksi ke 'editing'. Approval lama
  -- sudah tidak berlaku (itulah arti reapproval_required); membiarkan
  -- produksi 'approved' tanpa request aktif adalah jalan buntu — tidak
  -- bisa diajukan ulang dan tidak ada transisi approved -> editing.
  if v_req.target_type = 'content_item' then
    select production_status into v_from_status
    from public.content_items where id = v_req.target_id;
    if v_from_status = 'internal_review'
      or (v_from_status = 'approved' and v_req.status = 'reapproval_required') then
      update public.content_items set production_status = 'editing', updated_at = now()
      where id = v_req.target_id and production_status = v_from_status;
      if found then
        insert into public.content_status_events (content_item_id, from_status, to_status, actor_user_id, reason)
        values (v_req.target_id, v_from_status, 'editing', v_caller, 'Approval dibatalkan');
        insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
        values (v_req.workspace_id, v_caller, 'content_item', v_req.target_id, 'status_changed',
          jsonb_build_object('production_status', v_from_status),
          jsonb_build_object('production_status', 'editing'));
      end if;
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

-- ===== P1-20: cancel_publishing_job (live 0056 + S-2 tidak mengosongkan jadwal) =====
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
-- job aktif terawal.
-- (0057) P1-20: bila TIDAK ada job aktif tersisa, jadwal placement TIDAK
-- dikosongkan dan status distribusi TIDAK ditandai 'cancelled'. Perilaku
-- lama (scheduled_at = NULL + distribution 'cancelled') mengunci placement:
-- P0-4 menolak job baru di jadwal mana pun selagi approved (jadwal
-- disetujui terbaca "(segera)") dan kartu hilang dari grid kalender.
-- Jadwal yang dipertahankan adalah jadwal yang disetujui, jadi job baru
-- di jadwal sama lolos tanpa approval ulang.
-- S-6 (0043): pembatalan job bukan perubahan jadwal kritis. Tandai lewat
-- GUC lokal-transaksi agar trigger critical-change placement diam. GUC ini
-- otomatis hilang saat transaksi selesai; perubahan jadwal sungguhan tidak
-- menandainya sehingga tetap meminta approval ulang.
perform set_config('app.skip_placement_critical_check', 'on', true);
update public.content_placements
  set scheduled_at = coalesce((
        select j.scheduled_at from public.publishing_jobs j
        where j.placement_id = v_job.placement_id
          and j.status not in ('cancelled', 'failed')
        order by j.scheduled_at asc nulls last, j.created_at asc
        limit 1
      ), scheduled_at),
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
