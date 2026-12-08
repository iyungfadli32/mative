-- TEMPORARY seed for R-5 live UI verification (koordinator). NOT part of
-- the batch: delete this file (and the seeded org) after verification.
-- Org org-k3-r5v + workspace + A (owner) + B (analyst) + 25 ai_generations
-- rows (varied feature/actor/status; 2 blocked prompt_injection rows with
-- matched_patterns) so the /ai log filter + pagination can be verified live.
do $$
declare
  v_org uuid := gen_random_uuid();
  v_ws uuid := gen_random_uuid();
  v_a uuid := 'b2e98541-1162-4cc7-9835-603a217e0d1b'::uuid;
  v_b uuid := '8fb5b250-78a6-4776-b8e8-9bcedeceffa3'::uuid;
  v_features text[] := array['content_ideas','brief','content_draft','repurpose','checklist','feedback_summary','campaign_summary'];
  i int;
  v_feature text;
  v_status text;
  v_actor uuid;
  v_err text;
  v_patterns text[];
begin
  delete from public.organizations where slug = 'org-k3-r5v';

  insert into public.organizations (id, name, slug, status, owner_user_id)
  values (v_org, 'Org Verifikasi R5', 'org-k3-r5v', 'active', v_a);

  insert into public.organization_members (organization_id, user_id, organization_role, membership_status, joined_at)
  values (v_org, v_a, 'owner', 'active', now());

  insert into public.workspaces (id, organization_id, name, slug, timezone)
  values (v_ws, v_org, 'Workspace Verifikasi R5', 'ws-k3-r5v', 'Asia/Jakarta');

  insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, brand_scope, joined_at)
  values
    (v_ws, v_a, 'owner', 'active', null, now()),
    (v_ws, v_b, 'analyst', 'active', null, now());

  for i in 1..25 loop
    v_feature := v_features[1 + ((i - 1) % 7)];
    v_status := case when i % 8 = 0 then 'failed' when i % 9 = 0 then 'blocked' when i % 10 = 0 then 'not_configured' else 'completed' end;
    v_actor := case when i % 3 = 0 then v_b else v_a end;
    v_err := case when v_status = 'blocked' then 'prompt_injection' when v_status = 'failed' then 'provider_error' when v_status = 'not_configured' then 'provider_not_configured' else 'none' end;
    v_patterns := case when i = 9 then array['ignore-instructions'] when i = 18 then array['jailbreak','act-as-system'] else '{}'::text[] end;
    insert into public.ai_generations (workspace_id, actor_user_id, feature, provider, input_reference, output_reference, status, error_category, matched_patterns, created_at)
    values (v_ws, v_actor, v_feature, 'none', 'manual:seed-r5-' || i, case when v_status = 'completed' then 'ai-draft:' || v_feature || ':20261209' else null end, v_status, v_err, v_patterns, now() - (i || ' hours')::interval);
  end loop;

  raise notice 'SEED_IDS org=% ws=%', v_org, v_ws;
end $$;

select 'seed_ai_rows' as k, count(*) as n from public.ai_generations where workspace_id in (select id from public.workspaces where slug = 'ws-k3-r5v');
select 'seed_ai_blocked' as k, count(*) as n from public.ai_generations where workspace_id in (select id from public.workspaces where slug = 'ws-k3-r5v') and status = 'blocked';
