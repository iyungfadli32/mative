-- TEMPORARY cleanup after Rendah-verification browser tasks (koordinator).
-- Hapus org org-k3-vr (cascade) + verifikasi residu 0. Hapus file ini
-- sesudah dispatch berhasil, bersama 99_tmp_vr_seed/logo/residue.
do $$
declare
  v_org uuid;
  v_ws uuid;
begin
  select id into v_org from public.organizations where slug = 'org-k3-vr';
  if v_org is null then
    raise notice 'CLEANUP org-k3-vr already gone';
    return;
  end if;
  select id into v_ws from public.workspaces where slug = 'ws-k3-vr';
  -- Unset any default brief template first (default cannot be deleted).
  update public.brief_templates set is_default = false where workspace_id = v_ws and is_default;
  delete from public.organizations where id = v_org;
  raise notice 'CLEANUP deleted org-k3-vr % ws=%', v_org, v_ws;
end $$;

select 'residue_org' as k, count(*) as n from public.organizations where slug like 'org-e2e-%' or slug like 'org-k1-%' or slug like 'org-k1r-%' or slug like 'org-k2-%' or slug like 'org-k3-%' or slug like 'org-p6-%' or slug like 'org-p3-%';
select 'seed_org' as k, count(*) as n from public.organizations where slug = 'contoh-studio-sample';
select 'seed_ws' as k, count(*) as n from public.workspaces where slug = 'workspace-contoh-sample';
select 'clipper' as k, count(*) as n from public.organizations where slug = 'clipper';
select 'metrics_total' as k, count(*) as n from public.content_metrics;
select 'snapshots' as k, count(*) as n from public.analytics_snapshots;
select 'approvals' as k, count(*) as n from public.approval_requests;
select 'ai_generations' as k, count(*) as n from public.ai_generations;
select 'pub_jobs' as k, count(*) as n from public.publishing_jobs;
select 'orgs_total' as k, count(*) as n from public.organizations;
