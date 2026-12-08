-- 99_tmp_r5_check.sql — cek residu sementara Batch R-5 (HAPUS sesudah jalan).
-- R-5 tidak membuat org uji (pgTAP 31 rollback); file ini hanya guard:
-- residu pola org uji = 0, seed = 1/1/1, metrik = 0/0, approval_requests = 0.
do $$
declare
  v_orgs int;
  v_seed_org int;
  v_seed_ws int;
  v_seed_clipper int;
  v_metrics int;
  v_snapshots int;
  v_approvals int;
  v_ai_gen int;
begin
  select count(*) into v_orgs from public.organizations
   where slug like 'org-e2e-%' or slug like 'org-k1-%' or slug like 'org-k1r-%'
      or slug like 'org-k2-%' or slug like 'org-k3-%' or slug like 'org-p6-%'
      or slug like 'org-p3-%';
  select count(*) into v_seed_org from public.organizations where slug = 'contoh-studio-sample';
  select count(*) into v_seed_ws from public.workspaces where slug = 'workspace-contoh-sample';
  select count(*) into v_seed_clipper from public.organizations where slug = 'clipper';
  select count(*) into v_metrics from public.content_metrics;
  select count(*) into v_snapshots from public.analytics_snapshots;
  select count(*) into v_approvals from public.approval_requests;
  select count(*) into v_ai_gen from public.ai_generations;
  raise info 'R5-CLEANUP: orgs_test=% seed_org=% seed_ws=% clipper=% metrics=% snapshots=% approvals=% ai_generations=%',
    v_orgs, v_seed_org, v_seed_ws, v_seed_clipper, v_metrics, v_snapshots, v_approvals, v_ai_gen;
  if v_orgs <> 0 then raise exception 'R5-CLEANUP: residu org uji = % (harus 0)', v_orgs; end if;
  if v_seed_org <> 1 or v_seed_ws <> 1 or v_seed_clipper <> 1 then
    raise exception 'R5-CLEANUP: seed org=% ws=% clipper=% (harus 1/1/1)', v_seed_org, v_seed_ws, v_seed_clipper;
  end if;
  if v_metrics <> 0 or v_snapshots <> 0 then
    raise exception 'R5-CLEANUP: metrik=% snapshot=% (harus 0/0)', v_metrics, v_snapshots;
  end if;
  if v_approvals <> 0 then raise exception 'R5-CLEANUP: approval_requests = % (harus 0)', v_approvals; end if;
end $$;
