-- ===========================================================================
-- 0040_batch_s5_approval_fixes.sql
-- Batch S-5 Putaran Sedang MaTive - Approval 1: temuan F-06 s.d. F-12.
--
-- KEPUTUSAN TERCATAT (F-06): aplikasi TIDAK menjalankan cron/worker/penjadwal
-- apa pun. Migrasi ini hanya menambah kolom due_at (tenggat SLA) yang dihitung
-- di sisi kode (umur + penanda basi di UI, urutan antrean tertua dulu, aksi
-- manual ingatkan/batalkan). Pengingat otomatis, eskalasi ke manager, dan
-- auto-batal request basi MASIH BUTUH worker terjadwal di luar batch ini.
-- ===========================================================================

-- F-06: tenggat SLA approval (default: submitted_at + 3 hari).
alter table public.approval_requests
  add column if not exists due_at timestamptz;
comment on column public.approval_requests.due_at is
  'Tenggat SLA approval (default: submitted_at + 3 hari). Tidak ada cron/worker yang berjalan; penanda basi dihitung di sisi kode.';
update public.approval_requests
set due_at = submitted_at + interval '3 days'
where due_at is null;

-- F-10: status 'cancelled' untuk request yang dibatalkan/ditarik.
alter table public.approval_requests
  drop constraint if exists approval_requests_status_check;
alter table public.approval_requests
  add constraint approval_requests_status_check
  check (status in ('submitted', 'in_review', 'approved', 'changes_requested', 'rejected', 'reapproval_required', 'cancelled'));

-- Tipe notifikasi baru untuk pembatalan dan pengingat manual (F-06/F-10).
alter table public.notifications drop constraint if exists notifications_type_check;
alter table public.notifications
  add constraint notifications_type_check
  check (type in ('mention', 'task_assigned', 'task_status_change', 'comment_reply', 'approval_requested', 'approval_decided', 'approval_reapproval_required', 'approval_cancelled', 'approval_reminder'));

-- F-11: klien yang dibagikan hanya boleh membaca keputusan request client.
-- Sebelumnya policy ini mengizinkan klien membaca SEMUA keputusan, termasuk
-- komentar internal reviewer pada request internal.
drop policy if exists "decisions_select_member_or_shared" on public.approval_decisions;
create policy "decisions_select_member_or_shared"
  on public.approval_decisions for select
  to authenticated
  using (
    public.is_approval_request_member(approval_decisions.approval_request_id, array['owner', 'admin', 'manager', 'strategist', 'creator', 'editor', 'approver', 'analyst'])
    or (
      public.is_approval_request_visible_to_client(approval_decisions.approval_request_id)
      and exists (
        select 1 from public.approval_requests r
        where r.id = approval_decisions.approval_request_id
          and r.request_type = 'client'
      )
    )
  );

-- F-12: larang hapus placement yang masih punya approval request aktif.
-- Tanpa trigger ini, CASCADE dari placement -> placement_versions ->
-- approval_requests akan menghapus riwayat approval tanpa jejak.
create or replace function public.prevent_placement_delete_with_active_approval()
returns trigger
language plpgsql
as $$
begin
  if exists (
    select 1
    from public.placement_versions pv
    join public.approval_requests ar on ar.placement_version_id = pv.id
    where pv.placement_id = old.id
      and ar.status in ('approved', 'in_review', 'reapproval_required')
  ) or exists (
    select 1
    from public.approval_requests ar
    where ar.target_type = 'placement'
      and ar.target_id = old.id
      and ar.status in ('approved', 'in_review', 'reapproval_required')
  ) then
    raise exception 'Placement tidak dapat dihapus: masih ada approval request aktif (approved/in_review/reapproval_required) pada placement ini.';
  end if;
  return old;
end;
$$;

revoke all on function public.prevent_placement_delete_with_active_approval() from public;

drop trigger if exists placement_delete_block_active_approval on public.content_placements;
create trigger placement_delete_block_active_approval
  before delete on public.content_placements
  for each row execute function public.prevent_placement_delete_with_active_approval();

-- F-07: decide_approval_request diperbarui (menggantikan versi 0014).
create or replace function public.decide_approval_request(
  p_request_id uuid,
  p_decision text,
  p_comment text default null
)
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

  -- Step aktif: step di current_step_order yang menugaskan pemanggil
  -- (penting untuk step paralel: tiap step punya assignee sendiri).
  -- Bila tidak ada step yang menugaskan pemanggil, beri galat yang jelas.
  select * into v_step from public.approval_steps
  where workflow_id = v_req.workflow_id and step_order = v_req.current_step_order
    and (assignee_user_id = v_caller
      or (assignee_role is not null and assignee_role = v_caller_role))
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

-- F-06: create_approval_request diperbarui - due_at SLA 3 hari (menggantikan versi 0014).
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
  if exists (
    select 1 from public.approval_requests
    where target_type = v_target_type and target_id = v_target_id
      and content_version_id = p_content_version_id
      and coalesce(placement_version_id, '00000000-0000-0000-0000-000000000000'::uuid)
        = coalesce(p_placement_version_id, '00000000-0000-0000-0000-000000000000'::uuid)
      and request_type = p_request_type
      and status in ('submitted', 'in_review', 'reapproval_required')
  ) then
    return jsonb_build_object('ok', false, 'message', 'Sudah ada request approval aktif untuk versi ini.');
  end if;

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
      jsonb_build_object('production_status', 'internal_review', 'approval_request_id', v_request_id));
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
    'request_type', p_request_type, 'status', 'in_review');
end;
$$;

-- Batch S-5 (F-10): batalkan/tarik request approval. Hanya pengaju atau
-- owner/admin/manager workspace; hanya saat in_review/reapproval_required.
-- Dicatat di activity_logs dan diberitahukan ke assignee step aktif.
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

  return jsonb_build_object('ok', true, 'request_id', p_request_id, 'status', 'cancelled');
end;
$$;

revoke all on function public.cancel_approval_request(uuid) from public;
grant execute on function public.cancel_approval_request(uuid) to authenticated;

-- Batch S-5 (F-06): pengingat MANUAL ke approver step aktif. Tidak ada
-- cron/worker - RPC ini hanya dipanggil dari aksi manual di UI.
create or replace function public.remind_approval_request(p_request_id uuid)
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
  v_reminded integer := 0;
  v_item_title text;
begin
  if v_caller is null then
    raise exception 'Autentikasi diperlukan.' using errcode = '42501';
  end if;

  select * into v_req from public.approval_requests where id = p_request_id;
  if not found then
    raise exception 'Approval request tidak ditemukan.' using errcode = 'P0002';
  end if;

  if v_req.status <> 'in_review' then
    raise exception 'Hanya request in_review yang dapat diingatkan (status saat ini: %).', v_req.status
      using errcode = '23514';
  end if;

  select wm.workspace_role into v_role
  from public.workspace_members wm
  where wm.workspace_id = v_req.workspace_id
    and wm.user_id = v_caller
    and wm.membership_status = 'active';

  if v_req.submitted_by <> v_caller and coalesce(v_role, '') not in ('owner', 'admin', 'manager') then
    raise exception 'Hanya pengaju, owner, admin, atau manager yang dapat mengirim pengingat.'
      using errcode = '42501';
  end if;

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
      values (v_req.workspace_id, v_assignee, 'approval_reminder',
        'Pengingat: approval menunggu Anda',
        coalesce(v_item_title, 'Request approval') || ' — step ' || v_req.current_step_order,
        v_req.target_type, v_req.target_id);
      v_reminded := v_reminded + 1;
    end if;
  end loop;

  if v_reminded = 0 then
    raise exception 'Tidak ada approver aktif di step saat ini untuk diingatkan.' using errcode = 'P0002';
  end if;

  insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
  values (v_req.workspace_id, v_caller, 'approval_request', p_request_id, 'approval_reminder_sent',
    jsonb_build_object('status', v_req.status, 'current_step_order', v_req.current_step_order),
    jsonb_build_object('status', v_req.status, 'current_step_order', v_req.current_step_order, 'reminded_count', v_reminded));

  return jsonb_build_object('ok', true, 'request_id', p_request_id, 'reminded_count', v_reminded);
end;
$$;

revoke all on function public.remind_approval_request(uuid) from public;
grant execute on function public.remind_approval_request(uuid) to authenticated;
