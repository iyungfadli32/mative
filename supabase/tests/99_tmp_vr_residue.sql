-- TEMPORARY residue check after Rendah verification (koordinator, read-only).
-- Verifikasi tidak mengukur residu; ukur di sini sebelum putaran perbaikan.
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
