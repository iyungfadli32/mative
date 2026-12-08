-- TEMPORARY residue check for R-6 (koordinator-subagent). NOT part of the
-- batch: delete this file after the run. R-6 made NO DB changes (no
-- migration, no seed, no test org) — this only proves residue 0 + seeds
-- intact after the batch.
select 'residue_org' as k, count(*) as n from public.organizations where slug like 'org-e2e-%' or slug like 'org-k1-%' or slug like 'org-k1r-%' or slug like 'org-k2-%' or slug like 'org-k3-%' or slug like 'org-p6-%' or slug like 'org-p3-%';
select 'seed_org' as k, count(*) as n from public.organizations where slug = 'contoh-studio-sample';
select 'seed_ws' as k, count(*) as n from public.workspaces where slug = 'workspace-contoh-sample';
select 'clipper' as k, count(*) as n from public.organizations where slug = 'clipper';
select 'metrics_total' as k, count(*) as n from public.content_metrics;
select 'snapshots' as k, count(*) as n from public.analytics_snapshots;
select 'approvals' as k, count(*) as n from public.approval_requests;
select 'ai_generations' as k, count(*) as n from public.ai_generations;
