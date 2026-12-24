-- 99_tmp_k4_cleanup.sql — SEMENTARA, cleanup verifikasi live P1-18/19/20/21 (24 Des 2026).
-- Hapus organisasi uji org-k4-fx (cascade) + cek residu. Hapus file ini dan
-- 99_tmp_k4_seed.sql dari repo sesudah dijalankan.
begin;

delete from public.organizations where slug = 'org-k4-fx';

select 'org_k4_fx' as cek, count(*) as jumlah from public.organizations where slug = 'org-k4-fx'
union all
select 'residu_org_uji', count(*) from public.organizations
 where slug like 'org-e2e-%' or slug like 'org-k1-%' or slug like 'org-k1r-%'
    or slug like 'org-k2-%' or slug like 'org-k3-%' or slug like 'org-k4-%'
    or slug like 'org-p6-%' or slug like 'org-p3-%'
union all
select 'seed_org', count(*) from public.organizations where slug = 'contoh-studio-sample'
union all
select 'seed_ws', count(*) from public.workspaces where slug = 'workspace-contoh-sample'
union all
select 'clipper', count(*) from public.organizations where slug = 'clipper'
union all
select 'orgs_total', count(*) from public.organizations;

commit;
