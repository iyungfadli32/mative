-- 0052: Batch R-2 — perbaikan Rendah (c) R-1–R-10.
-- - R-4: izinkan 'video/quicktime' (MOV) di assets.mime_type.
-- - R-2/R-3: kunci unik sort_order checklist & lampiran + RPC tukar urutan.
-- - R-6: gerbang capability comment di kebijakan UPDATE komentar.
-- - R-10: (tanpa perubahan DB) kedalaman balasan dibatasi di server + UI.

-- R-2 R-4: MOV (ftyp brand "qt ") adalah video/quicktime, bukan video/mp4.
alter table public.assets drop constraint assets_mime_type_check;
alter table public.assets
  add constraint assets_mime_type_check
  check (mime_type in ('image/png', 'image/jpeg', 'image/webp', 'video/mp4', 'video/quicktime', 'video/webm', 'application/pdf'));

-- R-2 R-3: isi sort_order lampiran yang masih 0 secara berurutan per konten,
-- lalu kunci unik agar dua lampiran tak pernah berbagi sort_order.
with ranked as (
  select id, row_number() over (partition by content_item_id order by created_at, id) - 1 as rn
  from public.content_assets
)
update public.content_assets ca
set sort_order = ranked.rn
from ranked
where ca.id = ranked.id;

create unique index if not exists content_assets_item_sort_unique
  on public.content_assets (content_item_id, sort_order);

-- R-2 R-2: isi sort_order checklist yang duplikat secara berurutan per task,
-- lalu kunci unik agar dua tambah bersamaan tak menghasilkan sort_order sama.
with ranked as (
  select id, row_number() over (partition by task_id order by sort_order, created_at, id) - 1 as rn
  from public.task_checklist_items
)
update public.task_checklist_items t
set sort_order = ranked.rn
from ranked
where t.id = ranked.id;

create unique index if not exists task_checklist_items_task_sort_unique
  on public.task_checklist_items (task_id, sort_order);

-- R-2 R-6: samakan gerbang UPDATE komentar dengan CREATE — hanya penulis yang
-- perannya punya capability comment (owner..approver), atau viewer_client
-- bila target dibagikan DAN pengaturan komentar klien mengizinkan. WITH CHECK
-- tetap tanpa deleted_at IS NULL agar soft-delete tetap bisa.
drop policy if exists comments_update_author_not_deleted on public.comments;
create policy comments_update_author_not_deleted
on public.comments for update
using (
  author_user_id = auth.uid()
  and deleted_at is null
  and public.comment_target_in_scope(target_type, target_id)
  and (
    public.is_ws_member(workspace_id, array['owner','admin','manager','strategist','creator','editor','approver'])
    or (
      public.is_comment_target_shared(target_type, target_id)
      and public.is_client_comment_allowed(workspace_id)
    )
  )
)
with check (
  author_user_id = auth.uid()
  and public.comment_target_in_scope(target_type, target_id)
  and (
    public.is_ws_member(workspace_id, array['owner','admin','manager','strategist','creator','editor','approver'])
    or (
      public.is_comment_target_shared(target_type, target_id)
      and public.is_client_comment_allowed(workspace_id)
    )
  )
);

-- R-2 R-3: tukar urutan dua lampiran dalam satu transaksi. Sentinel -1 aman
-- karena sort_order selalu >= 0 (backfill + insert max+1).
create or replace function public.swap_content_asset_order(p_link_a uuid, p_link_b uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_item_a uuid;
  v_item_b uuid;
  v_sort_a integer;
  v_sort_b integer;
  v_ws uuid;
  v_owner uuid;
begin
  select content_item_id, sort_order into v_item_a, v_sort_a
  from public.content_assets where id = p_link_a for update;
  select content_item_id, sort_order into v_item_b, v_sort_b
  from public.content_assets where id = p_link_b for update;
  if v_item_a is null or v_item_b is null then
    raise exception 'lampiran tidak ditemukan';
  end if;
  if v_item_a <> v_item_b then
    raise exception 'lampiran beda konten';
  end if;
  select workspace_id, owner_user_id into v_ws, v_owner
  from public.content_items where id = v_item_a;
  if v_ws is null then
    raise exception 'konten tidak ditemukan';
  end if;
  if not (
    public.is_ws_member(v_ws, array['owner','admin','manager','strategist'])
    or (public.is_ws_member(v_ws, array['creator','editor']) and v_owner = auth.uid())
  ) then
    raise exception 'tidak berhak mengubah urutan lampiran';
  end if;
  update public.content_assets set sort_order = -1 where id = p_link_a;
  update public.content_assets set sort_order = v_sort_a where id = p_link_b;
  update public.content_assets set sort_order = v_sort_b where id = p_link_a;
  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.swap_content_asset_order(uuid, uuid) from public;
grant execute on function public.swap_content_asset_order(uuid, uuid) to authenticated;
