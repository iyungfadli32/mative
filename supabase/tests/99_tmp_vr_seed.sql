-- TEMPORARY seed for Rendah-verification browser tasks (koordinator).
-- Org org-k3-vr + workspace + A (owner) + B (analyst) + brand + channel.
-- Dipakai BT-1/BT-2/BT-3/BT-5/BT-6/BT-7. Hapus org + file ini sesudah semua
-- tugas browser selesai.
do $$
declare
  v_org uuid := gen_random_uuid();
  v_ws uuid := gen_random_uuid();
  v_brand uuid := gen_random_uuid();
  v_ch uuid := gen_random_uuid();
  v_a uuid := 'b2e98541-1162-4cc7-9835-603a217e0d1b'::uuid;
  v_b uuid := '8fb5b250-78a6-4776-b8e8-9bcedeceffa3'::uuid;
begin
  delete from public.organizations where slug = 'org-k3-vr';

  insert into public.organizations (id, name, slug, status, owner_user_id)
  values (v_org, 'Org Verifikasi Rendah', 'org-k3-vr', 'active', v_a);

  insert into public.organization_members (organization_id, user_id, organization_role, membership_status, joined_at)
  values (v_org, v_a, 'owner', 'active', now());

  insert into public.workspaces (id, organization_id, name, slug, timezone)
  values (v_ws, v_org, 'Workspace Verifikasi Rendah', 'ws-k3-vr', 'Asia/Jakarta');

  insert into public.workspace_members (workspace_id, user_id, workspace_role, membership_status, brand_scope, joined_at)
  values
    (v_ws, v_a, 'owner', 'active', null, now()),
    (v_ws, v_b, 'analyst', 'active', null, now());

  insert into public.brands (id, workspace_id, name, slug, status)
  values (v_brand, v_ws, 'Brand VR', 'brand-k3-vr', 'active');

  insert into public.social_channels (id, brand_id, platform, account_name, handle, connection_status, timezone)
  values (v_ch, v_brand, 'instagram', 'Akun VR', '@vr.test', 'manual', 'Asia/Jakarta');

  raise notice 'SEED_IDS org=% ws=% brand=% channel=%', v_org, v_ws, v_brand, v_ch;
end $$;

select 'seed_ws_vr' as k, id as n from public.workspaces where slug = 'ws-k3-vr';
