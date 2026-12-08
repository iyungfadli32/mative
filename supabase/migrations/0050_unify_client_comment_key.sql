-- 0050 - Satukan kunci komentar klien (F-13, R-1 d).
-- Dua kunci mengatur konsep yang sama dengan bentuk berbeda:
--  * allow_client_comments (0009): boolean telanjang; dibaca helper is_client_comment_allowed() dan dipakai RLS/policy komentar produksi (0009:1010, 0010:262, 0029:76, 0033:388).
--  * approval.client_can_comment (0014): {"allowed": bool}; dibaca RPC create_client_comment dan isClientCommentAllowed().
-- Akibatnya dua saklar UI (toggle Pengaturan dan pengaturan Persetujuan) saling tidak mememengaruhi. Mulai migrasi ini hanya satu kunci yang berlaku: approval.client_can_comment.
-- Gabung (OR): bila salah satu mengizinkan, hasil mengizinkan - tidak ada workspace yang diam-diam kehilangan izin komentar yang sudah diaktifkan admin di salah satu tempat. Lalu hapus kunci lama.
insert into public.workspace_settings (workspace_id, key, value_json, updated_at)
select
  workspace_id,
  'approval.client_can_comment',
  jsonb_build_object('allowed', value_json::text = 'true'),
  now()
from public.workspace_settings
where key = 'allow_client_comments'
on conflict (workspace_id, key) do update
  set value_json = jsonb_build_object(
    'allowed',
    coalesce((excluded.value_json ->> 'allowed')::boolean, false)
    or coalesce((public.workspace_settings.value_json ->> 'allowed')::boolean, false)
  ),
  updated_at = now();

delete from public.workspace_settings where key = 'allow_client_comments';

-- Helper RLS kini membaca kunci yang disatukan (semua pemakai 0009:1010, 0010:262, 0029:76, 0033:388 ikut beralih tanpa diubah).
create or replace function public.is_client_comment_allowed(p_ws_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    ((select value_json ->> 'allowed' from public.workspace_settings
      where workspace_id = p_ws_id and key = 'approval.client_can_comment') = 'true'),
  false
  );
$$;

comment on function public.is_client_comment_allowed(uuid) is 'Helper RLS (0009, disatukan 0050/F-13): apakah workspace mengizinkan viewer_client berkomentar. Setting workspace_settings approval.client_can_comment ({"allowed": bool}). default TIDAK BOLEH. SECURITY DEFINER - hanya boolean.';

revoke all on function public.is_client_comment_allowed(uuid) from public;
grant execute on function public.is_client_comment_allowed(uuid) to authenticated;
