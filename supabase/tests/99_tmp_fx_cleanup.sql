-- TEMPORARY cleanup after P1-14 follow-up live check (12 Des 2026).
-- Hapus org org-k3-fx (cascade) + verifikasi residu 0. Hapus file ini
-- sesudah dispatch berhasil, bersama 99_tmp_fx_seed/role/logo.
do $$
declare
  v_org uuid;
  v_ws uuid;
begin
  select id into v_org from public.organizations where slug = 'org-k3-fx';
  if v_org is null then
    raise notice 'CLEANUP org-k3-fx already gone';
    return;
  end if;
  select id into v_ws from public.workspaces where slug = 'ws-k3-fx';
  -- Unset any default brief template first (default cannot be deleted).
  update public.brief_templates set is_default = false where workspace_id = v_ws and is_default;
  delete from public.organizations where id = v_org;
  raise notice 'CLEANUP deleted org-k3-fx % ws=%', v_org, v_ws;
end $$;

select 'residue_org' as k, count(*) as n from public.organizations where slug like 'org-e2e-%' or slug like 'org-k1-%' or slug like 'org-k1r-%' or slug like 'org-k2-%' or slug like 'org-k3-%' or slug like 'org-p6-%' or slug like 'org-p3-%';
select 'seed_org' as k, count(*) as n from public.organizations where slug = 'contoh-studio-sample';
select 'seed_ws' as k, count(*) as n from public.workspaces where slug = 'workspace-contoh-sample';
select 'clipper' as k, count(*) as n from public.organizations where slug = 'clipper';
select 'fx_org' as k, count(*) as n from public.organizations where slug = 'org-k3-fx';
select 'fx_ws' as k, count(*) as n from public.workspaces where slug = 'ws-k3-fx';
select 'fx_content' as k, count(*) as n from public.content_items where id = 'bc4984ad-2f2e-4d95-8b05-37dbcb9fda20';
select 'fx_jobs' as k, count(*) as n from public.publishing_jobs where id in ('85df23de-35af-4c8f-bac1-36b6c96f68d8', 'cf71ee6f-fbb4-41a1-ba54-64be8ebdd687');
select 'orgs_total' as k, count(*) as n from public.organizations;
