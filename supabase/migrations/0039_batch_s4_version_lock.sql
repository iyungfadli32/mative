-- Batch S-4, temuan S-6 + S-8: kunci penomoran versi dan deteksi konflik edit.
-- S-6: dua simpan bersamaan bisa gagal 23505 karena penomoran memakai
--   select coalesce(max(version_number), 0) + 1 tanpa kunci baris. Fungsi
--   ini sekarang mengambil baris content_items dengan FOR UPDATE di awal
--   transaksi, sehingga penomoran per item menjadi serial dan bentrokan
--   unique(content_item_id, version_number) tidak lagi terjadi.
-- S-8: dua pengguna mengedit brief/script yang sama sebelumnya last-writer-
--   wins tanpa peringatan. Parameter baru p_base_version (opsional, default
--   null agar pemanggil lama seperti restore_content_version tetap jalan)
--   menolak simpan bila versi terbaru di DB sudah melewati base_version
--   yang dikirim form, tanpa membuat versi baru.
-- Hanya mendefinisikan ulang fungsi di atas; tanpa tabel/kolom/policy baru.

create or replace function public.update_content_item_with_version(
  p_content_item_id uuid,
  p_title text,
  p_internal_description text default null,
  p_objective text default null,
  p_funnel_stage text default null,
  p_priority text default null,
  p_due_at timestamptz default null,
  p_campaign_id uuid default null,
  p_pillar_id uuid default null,
  p_audience_id uuid default null,
  p_script text default null,
  p_caption text default null,
  p_cta text default null,
  p_creative_notes text default null,
  p_brief_snapshot jsonb default '{}'::jsonb,
  p_change_summary text default null,
  p_base_version integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_item public.content_items%rowtype;
  v_next_version integer;
  v_caller uuid := auth.uid();
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'message', 'Anda harus masuk dulu.');
  end if;
  if p_change_summary is null or btrim(p_change_summary) = '' then
    return jsonb_build_object('ok', false, 'message', 'Ringkasan perubahan (change_summary) wajib diisi.');
  end if;
  if p_title is null or btrim(p_title) = '' then
    return jsonb_build_object('ok', false, 'message', 'Judul konten wajib diisi.');
  end if;
  if p_priority is not null and p_priority not in ('low', 'medium', 'high', 'urgent') then
    return jsonb_build_object('ok', false, 'message', 'Prioritas tidak dikenal.');
  end if;
  if p_funnel_stage is not null and p_funnel_stage not in ('awareness', 'consideration', 'conversion', 'retention', 'advocacy') then
    return jsonb_build_object('ok', false, 'message', 'Funnel stage tidak dikenal.');
  end if;

  select * into v_item from public.content_items  where id = p_content_item_id for update;
  if v_item.id is null then
    return jsonb_build_object('ok', false, 'message', 'Content item tidak ditemukan.');
  end if;
  if not public.can_edit_content_item(p_content_item_id) then
    return jsonb_build_object('ok', false, 'message', 'Anda tidak berhak mengedit konten ini.');
  end if;

  select coalesce(max(version_number), 0) + 1 into v_next_version
    from public.content_versions where content_item_id = p_content_item_id;

  -- Batch S-4 (S-8): tolak simpan bila versi terbaru di DB sudah melewati
  -- base_version yang dikirim form. Pemeriksaan ini berjalan sesudah kunci
  -- FOR UPDATE di atas, sehingga nomor versi yang dibaca tidak bisa
  -- berubah di tengah jalan oleh penulis lain.
  if p_base_version is not null and v_next_version - 1 <> p_base_version then
    return jsonb_build_object(
      'ok', false,
      'message', 'Konten ini sudah berubah sejak Anda membukanya (versi terbaru v' || (v_next_version - 1)::text || '). Muat ulang halaman lalu simpan kembali perubahan Anda.',
      'version_number', v_next_version - 1
    );
  end if;

  update public.content_items set
    title = btrim(p_title),
    internal_description = p_internal_description,
    objective = p_objective,
    funnel_stage = p_funnel_stage,
    priority = p_priority,
    due_at = p_due_at,
    campaign_id = p_campaign_id,
    pillar_id = p_pillar_id,
    audience_id = p_audience_id,
    updated_at = now()
  where id = p_content_item_id;

  insert into public.content_versions (
    content_item_id, version_number, brief_snapshot, script, caption,
    cta, creative_notes, change_summary, created_by
  ) values (
    p_content_item_id, v_next_version, coalesce(p_brief_snapshot, '{}'::jsonb),
    p_script, p_caption, p_cta, p_creative_notes, btrim(p_change_summary), v_caller
  );

  insert into public.activity_logs (
    workspace_id, actor_user_id, entity_type, entity_id, action,
    before_snapshot, after_snapshot
  ) values (
    v_item.workspace_id, v_caller, 'content_item', p_content_item_id, 'content_updated',
    jsonb_build_object('title', v_item.title),
    jsonb_build_object('title', btrim(p_title), 'version_number', v_next_version)
  );

  return jsonb_build_object('ok', true, 'content_item_id', p_content_item_id, 'version_number', v_next_version);
end;
$$;

comment on function public.update_content_item_with_version(uuid, text, text, text, text, text, timestamptz, uuid, uuid, uuid, text, text, text, text, jsonb, text, integer) is 'RPC transaksional (0008, P2-09): edit field kunci + versi baru + activity log dalam satu transaksi. TIDAK mengubah production_status. SECURITY DEFINER — ditinjau.';

-- ============================================================================
-- Fungsi 3 — transition_content_item_status
-- Pindah production_status + content_status_events + activity_logs dalam
-- SATU transaksi. Tabel transisi (cermin features/planning/transitions.ts):
--   idea → brief | brief → scripting | scripting → ready_for_production |
--   ready_for_production → in_production | in_production → editing |
--   editing → internal_review | internal_review → approved |
--   approved → archived; setiap tahap boleh mundur satu langkah ke
--   tahap sebelumnya; tahap normal mana pun → changes_requested/blocked/
--   cancelled (alasan WAJIB); dari changes_requested/blocked/cancelled
--   HANYA ke editing/idea (alasan WAJIB); archived → idea (alasan WAJIB).
-- ============================================================================
