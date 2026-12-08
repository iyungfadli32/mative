-- TEMPORARY check + seed-add for R-5 live verification follow-up (koordinator).
-- NOT part of the batch: delete this file after the run.
-- (1) Diagnose the "—" actor labels: do test accounts A/B have profiles?
select 'profile_A' as k, id, display_name from public.profiles where id = 'b2e98541-1162-4cc7-9835-603a217e0d1b';
select 'profile_B' as k, id, display_name from public.profiles where id = '8fb5b250-78a6-4776-b8e8-9bcedeceffa3';
-- (2) Add a brand to the R-5 verification workspace so /konten/baru renders
-- its form (the page requires a brand) and the content-prefill check can run.
insert into public.brands (id, workspace_id, name, slug, status)
values (gen_random_uuid(), '65b1a1e8-7d39-47d4-aebb-557aff188130', 'Brand R5V', 'brand-k3-r5v', 'active');
select 'seed_brand' as k, count(*) as n from public.brands where workspace_id = '65b1a1e8-7d39-47d4-aebb-557aff188130';
