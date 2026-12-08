-- 0049 - Kunci accept_invitation (R-6): SELECT FOR UPDATE dan UPDATE WHERE status pending dan cek FOUND. Mempertahankan cek S-8 dari 0034.
create or replace function public.accept_invitation(p_token_hash text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_inv public.workspace_invitations%rowtype;
  v_email text;
begin
  v_email := lower((auth.jwt() ->> 'email')::text);
  if v_email is null or v_email = '' then
    return jsonb_build_object('ok', false, 'message', 'Anda harus masuk dulu.');
  end if;

  select * into v_inv
  from public.workspace_invitations
  where token_hash = p_token_hash for update;

  if v_inv.id is null then
    return jsonb_build_object('ok', false, 'message', 'Undangan tidak ditemukan atau sudah tidak berlaku.');
  end if;
  if v_inv.status <> 'pending' then
    return jsonb_build_object('ok', false, 'message', 'Undangan ini sudah dipakai atau dicabut.');
  end if;
  if v_inv.expires_at < now() then
    return jsonb_build_object('ok', false, 'message', 'Undangan sudah kedaluwarsa (7 hari).');
  end if;
  if lower(v_inv.email) <> v_email then
    return jsonb_build_object('ok', false, 'message', 'Undangan ini ditujukan ke email lain.');
  end if;

  -- S-8: penerima sudah menjadi anggota aktif workspace ini.
  if exists (
    select 1
    from public.workspace_members
    where workspace_id = v_inv.workspace_id
      and user_id = auth.uid()
      and membership_status = 'active'
  ) then
    return jsonb_build_object('ok', false, 'message', 'Anda sudah menjadi anggota aktif workspace ini.');
  end if;

  -- S-8: pengundang harus masih owner/admin aktif workspace ini.
  if not exists (
    select 1
    from public.workspace_members
    where workspace_id = v_inv.workspace_id
      and user_id = v_inv.invited_by
      and workspace_role in ('owner', 'admin')
      and membership_status = 'active'
  ) then
    return jsonb_build_object('ok', false, 'message', 'Undangan ini tidak lagi berlaku karena pengundang bukan lagi owner atau admin workspace.');
  end if;

  insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, invited_by, joined_at)
  values (v_inv.workspace_id, auth.uid(), v_inv.role, 'active', v_inv.invited_by, now())
  on conflict (workspace_id, user_id) do nothing;

  update public.workspace_invitations
  set status = 'accepted'
where id = v_inv.id and status = 'pending';
  if not found then
    return jsonb_build_object('ok', false, 'message', 'Undangan ini sudah dipakai atau dicabut.');
  end if;

  return jsonb_build_object('ok', true, 'message', 'Undangan diterima.', 'workspace_id', v_inv.workspace_id);
end;
$$;

-- CREATE OR REPLACE mempertahankan hibah 0003; ditegaskan ulang agar fungsi security definer ini tetap hanya dapat dipanggil authenticated (R-6).
revoke all on function public.accept_invitation(text) from public;
grant execute on function public.accept_invitation(text) to authenticated;
