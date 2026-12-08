-- TEMPORARY cleanup for R-4 live verification (koordinator). NOT part of
-- the batch: delete this file after the cleanup run.
delete from public.organizations where slug = 'org-k3-r4v';

select 'residue_org' as k, count(*) as n from public.organizations where slug like 'org-e2e-%' or slug like 'org-k1-%' or slug like 'org-k1r-%' or slug like 'org-k2-%' or slug like 'org-k3-%' or slug like 'org-p6-%' or slug like 'org-p3-%';
select 'seed_contoh_studio' as k, count(*) as n from public.organizations where slug = 'contoh-studio-sample';
select 'seed_workspace_contoh' as k, count(*) as n from public.workspaces where slug = 'workspace-contoh-sample';
select 'seed_clipper' as k, count(*) as n from public.organizations where slug = 'clipper';
select 'metrics_total' as k, count(*) as n from public.content_metrics;
select 'approval_requests' as k, count(*) as n from public.approval_requests;
select 'org_k3_r4v' as k, count(*) as n from public.organizations where slug = 'org-k3-r4v';
