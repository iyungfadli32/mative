-- 0058 — Perbaikan desain P1-19: ajukan ulang TIDAK membuka ulang request
-- yang sama (24 Des 2026).
-- Satu fungsi didefinisikan ulang dari definisi LIVE terakhir:
--   create_approval_request = 0057
-- Tanpa tabel/policy baru. Migrasi 0057 sudah terpasang live dan tidak
-- diubah; berkas ini menimpanya.
--
-- Kenapa buka-ulang (0057) diganti: request 'reapproval_required' yang
-- dibuka ulang membawa keputusan approved LAMA di step 1 (append-only).
-- decide_approval_request (0056) memilih step dengan syarat NOT EXISTS
-- keputusan untuk (request, step) itu, jadi step tersaring habis dan
-- approver ditolak FORBIDDEN "Anda tidak ditugaskan memutuskan di step
-- ini." — pemulihan tidak pernah tuntas (bukti: pgTAP 33 tes 13/14
-- gagal di run 51557245457). Kalaupun lolos, unique
-- (approval_request_id, step_id, approver_user_id) di approval_decisions
-- (0013) menolak keputusan kedua dari approver yang sama.
--
-- Perilaku baru (kriteria pengguna tidak berubah): ajukan ulang saat ada
-- request 'reapproval_required' — versi sama maupun versi lain —
-- membatalkan request itu sebagai tergantikan (activity log, reason
-- 'superseded_by_resubmission', pola yang sama seperti request basi di
-- 0057) lalu membuat request BARU yang bersih di step 1. Riwayat
-- keputusan lama tetap append-only di request lama yang dibatalkan.
-- Pembatalan dilakukan sebelum insert agar partial unique index
-- idx_approval_requests_one_active (status submitted/in_review/
-- reapproval_required) tidak bentrok. Kunci return 'reopened' diganti
-- 'superseded_reapproval' (tidak ada pemakai UI yang membacanya).

-- ===== P1-19: create_approval_request (live 0057, tanpa buka-ulang) =====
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
  v_stale_id uuid;
  v_superseded_count integer := 0;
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
  -- Request 'submitted'/'in_review' yang masih berjalan tetap menolak
  -- pengajuan baru. (0057/0058) P1-19: 'reapproval_required' TIDAK
  -- menolak — pengajuan ulang adalah jalur pemulihan resmi spanduk
  -- (pindah ke Editing -> perbaiki -> ajukan ulang) dan tidak menuntut
  -- pembatalan request lama dulu oleh pengguna.
  if exists (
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

  -- (0058) Semua request 'reapproval_required' untuk target+tipe ini —
  -- versi sama maupun versi lain — tergantikan oleh pengajuan ini:
  -- batalkan sebagai superseded, lalu buat request baru yang bersih di
  -- bawah. Request lama TIDAK dibuka ulang: keputusan approved lamanya
  -- (append-only) akan menyaring habis step di decide_approval_request
  -- dan unique keputusan per (request, step, approver) menolak
  -- keputusan kedua — pemulihan tidak akan pernah tuntas. Pembatalan
  -- mendahului insert agar idx_approval_requests_one_active bebas.
  for v_stale_id in
    update public.approval_requests
    set status = 'cancelled', completed_at = now(), updated_at = now()
    where target_type = v_target_type and target_id = v_target_id
      and request_type = p_request_type
      and status = 'reapproval_required'
    returning id
  loop
    v_superseded_count := v_superseded_count + 1;
    insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
    values (v_item.workspace_id, v_caller, 'approval_request', v_stale_id, 'cancelled',
      jsonb_build_object('status', 'reapproval_required'),
      jsonb_build_object('status', 'cancelled', 'reason', 'superseded_by_resubmission'));
  end loop;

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
      jsonb_build_object('production_status', 'internal_review', 'approval_request_id', v_request_id,
        'superseded_reapproval_count', v_superseded_count));
  else
    insert into public.activity_logs (workspace_id, actor_user_id, entity_type, entity_id, action, before_snapshot, after_snapshot)
    values (v_item.workspace_id, v_caller, 'approval_request', v_request_id, 'submitted',
      jsonb_build_object('request_type', p_request_type),
      jsonb_build_object('status', 'in_review', 'content_version_id', p_content_version_id,
        'superseded_reapproval_count', v_superseded_count));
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
    'superseded_reapproval', v_superseded_count > 0);
end;
$$;

revoke all on function public.create_approval_request(uuid, uuid, uuid, text) from public;
grant execute on function public.create_approval_request(uuid, uuid, uuid, text) to authenticated;
