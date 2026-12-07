-- 0046: Overload is_ws_member 3-argumen (perbaiki log_ai_generation, S3/S6).
-- 0045 memanggil is_ws_member(ws, actor, roles); helper yang ada hanya 2-argumen (ws, roles) memakai auth.uid().
-- Overload ini memeriksa user yang diberikan, agar jalur service_role (auth.uid() null) tetap terperiksa.
create or replace function public.is_ws_member(p_ws_id uuid, p_user_id uuid, p_roles text[] default null)
returns boolean
language sql
stable security definer
set search_path to 'public', 'pg_temp'
as $function$
  select exists (
    select 1
    from public.workspace_members wm
    where wm.workspace_id = p_ws_id
      and wm.user_id = p_user_id
      and wm.membership_status = 'active'
      and (p_roles is null or wm.workspace_role = any (p_roles))
  );
$function$;

revoke all on function public.is_ws_member(uuid, uuid, text[]) from public;
grant execute on function public.is_ws_member(uuid, uuid, text[]) to authenticated, service_role;
