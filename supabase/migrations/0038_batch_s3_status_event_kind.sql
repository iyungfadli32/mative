-- 0038_batch_s3_status_event_kind.sql
-- Batch S-3, temuan S-12: bedakan event produksi dan distribusi di content_status_events.
-- Menambah kind (production/distribution) + placement_id, backfill event lama,
-- dan mencatat kind + placement_id pada insert event di change_placement_distribution.

alter table public.content_status_events
  add column kind text not null default 'production' check (kind in ('production', 'distribution')),
  add column placement_id uuid references public.content_placements(id) on delete set null;

-- Backfill: event distribusi lama dikenali dari awalan alasan RPC ('distribusi: ...')
-- atau dari status yang hanya dimiliki distribusi (bukan status produksi).
-- placement_id baris lama tetap null (tidak tercatat sebelum 0038).
update public.content_status_events
set kind = 'distribution'
where reason like 'distribusi: %'
   or to_status in ('draft', 'ready', 'scheduled_locally', 'sending', 'uploaded_or_draft_created', 'published', 'failed', 'needs_manual_action')
   or from_status in ('draft', 'ready', 'scheduled_locally', 'sending', 'uploaded_or_draft_created', 'published', 'failed', 'needs_manual_action');

create or replace function public.change_placement_distribution(
  p_placement_id uuid,
  p_to_status text,
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_pl public.content_placements%rowtype;
  v_item public.content_items%rowtype;
  v_allowed boolean := false;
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

  return jsonb_build_object('ok', true, 'from_status', v_pl.distribution_status, 'to_status', p_to_status);
end;
$$;

comment on function public.change_placement_distribution(uuid, text, text) is 'RPC transaksional (0008, P2-14; diubah 0038 Batch S-3): transisi distribution_status placement + status event + activity log dalam satu transaksi. SECURITY DEFINER. Sejak 0038, event distribusi mencatat kind=''distribution'' dan placement_id.';
revoke all on function public.change_placement_distribution(uuid, text, text) from public;
grant execute on function public.change_placement_distribution(uuid, text, text) to authenticated;
