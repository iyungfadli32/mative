-- 0054_batch_r4_analytics_fixes.sql
-- Batch R-4 (f) F-19: metrik subject yang sudah dihapus tidak boleh terus
-- dihitung di dashboard/laporan (orphan — content_metrics.subject_id plain
-- uuid tanpa FK ke subject).
-- (1) Trigger AFTER DELETE pada content_placements / content_items /
--     published_posts yang menghapus baris content_metrics subject itu.
--     Fungsi trigger SECURITY DEFINER: content_metrics punya policy
--     "content_metrics_no_delete" (using false) + hanya grant select ke
--     authenticated, jadi trigger SECURITY INVOKER tidak akan pernah bisa
--     menghapus (42501). BEFORE DELETE trigger yang sudah ada (larang hapus
--     placement ber-approval aktif / berbukti terbit) tetap jalan dulu —
--     AFTER trigger ini hanya berjalan bila hapus diizinkan.
-- (2) soft_delete_content_item() (0030) ikut menghapus metrik item +
--     placement + postingan milik item itu — soft-delete tidak memicu
--     trigger DELETE, jadi harus dibersihkan di RPC.
-- (3) Backfill: hapus metrik yatim yang sudah ada (subject tidak ada, atau
--     induknya sudah di-soft-delete).

create or replace function public.delete_orphan_content_metrics()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_subject_type text;
begin
  v_subject_type := case TG_TABLE_NAME
    when 'content_placements' then 'placement'
    when 'content_items' then 'content_item'
    when 'published_posts' then 'published_post'
    else null
  end;
  if v_subject_type is not null then
    delete from public.content_metrics
    where subject_type = v_subject_type and subject_id = old.id;
  end if;
  return old;
end;
$$;

comment on function public.delete_orphan_content_metrics() is 'Trigger (0054) Batch R-4 F-19: hapus baris content_metrics saat subject (placement/konten/postingan) dihapus, agar dashboard/laporan tidak terus menjumlah metrik subject yang sudah hilang. SECURITY DEFINER — content_metrics_no_delete melarang hapus oleh authenticated.';

revoke all on function public.delete_orphan_content_metrics() from public;

drop trigger if exists trg_delete_placement_metrics on public.content_placements;
create trigger trg_delete_placement_metrics
  after delete on public.content_placements
  for each row execute function public.delete_orphan_content_metrics();

drop trigger if exists trg_delete_content_item_metrics on public.content_items;
create trigger trg_delete_content_item_metrics
  after delete on public.content_items
  for each row execute function public.delete_orphan_content_metrics();

drop trigger if exists trg_delete_published_post_metrics on public.published_posts;
create trigger trg_delete_published_post_metrics
  after delete on public.published_posts
  for each row execute function public.delete_orphan_content_metrics();

-- (2) soft_delete_content_item: definisi ulang (0030) + hapus metrik.
create or replace function public.soft_delete_content_item(
  p_content_item_id uuid,
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_item public.content_items%rowtype;
  v_caller uuid := auth.uid();
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'message', 'Anda harus masuk dulu.');
  end if;
  select * into v_item from public.content_items where id = p_content_item_id;
  if v_item.id is null then
    return jsonb_build_object('ok', false, 'message', 'Content item tidak ditemukan.');
  end if;
  if v_item.deleted_at is not null then
    return jsonb_build_object('ok', false, 'message', 'Konten sudah dihapus.');
  end if;
  if not public.can_edit_content_item(p_content_item_id) then
    return jsonb_build_object('ok', false, 'message', 'Anda tidak berhak menghapus konten ini.');
  end if;

  update public.content_items set
    deleted_at = now(),
    deleted_by = v_caller,
    updated_at = now()
  where id = p_content_item_id;

  -- R-4 (f) F-19: metrik subject yang dihapus tidak boleh terus dihitung di
  -- dashboard — hapus metrik konten ini + placement + postingan miliknya.
  -- Soft-delete tidak memicu trigger DELETE, jadi dibersihkan di sini.
  delete from public.content_metrics
  where (subject_type = 'content_item' and subject_id = p_content_item_id)
     or (subject_type = 'placement'
         and subject_id in (select id from public.content_placements where content_item_id = p_content_item_id))
     or (subject_type = 'published_post'
         and subject_id in (
           select pp.id
           from public.published_posts pp
           join public.content_placements cp on cp.id = pp.placement_id
           where cp.content_item_id = p_content_item_id
         ));

  insert into public.activity_logs (
    workspace_id, actor_user_id, entity_type, entity_id, action,
    before_snapshot, after_snapshot
  ) values (
    v_item.workspace_id, v_caller, 'content_item', p_content_item_id, 'deleted',
    jsonb_build_object('production_status', v_item.production_status),
    jsonb_build_object('deleted_at', now()::text, 'reason', nullif(btrim(coalesce(p_reason, '')), ''))
  );

  return jsonb_build_object('ok', true, 'content_item_id', p_content_item_id);
end;
$$;

comment on function public.soft_delete_content_item(uuid, text) is 'RPC transaksional (0030; diubah 0054) T-6: soft-delete konten (deleted_at/deleted_by) + activity log + hapus metrik konten/placement/postingan miliknya (F-19). SECURITY DEFINER — ditinjau.';

revoke all on function public.soft_delete_content_item(uuid, text) from public;
grant execute on function public.soft_delete_content_item(uuid, text) to authenticated;

-- (3) Backfill F-19: hapus metrik yatim yang sudah ada sebelum 0054 —
-- subject tidak ada, atau induknya sudah di-soft-delete.
delete from public.content_metrics cm
where (cm.subject_type = 'placement'
       and not exists (select 1 from public.content_placements cp where cp.id = cm.subject_id))
   or (cm.subject_type = 'content_item'
       and not exists (select 1 from public.content_items ci where ci.id = cm.subject_id and ci.deleted_at is null))
   or (cm.subject_type = 'published_post'
       and not exists (select 1 from public.published_posts pp where pp.id = cm.subject_id))
   or (cm.subject_type = 'placement'
       and exists (select 1 from public.content_placements cp join public.content_items ci on ci.id = cp.content_item_id where cp.id = cm.subject_id and ci.deleted_at is not null))
   or (cm.subject_type = 'published_post'
       and exists (select 1 from public.published_posts pp join public.content_placements cp on cp.id = pp.placement_id join public.content_items ci on ci.id = cp.content_item_id where pp.id = cm.subject_id and ci.deleted_at is not null));
