-- TEMPORARY: link Brand VR's logo to the ready logo-uji.png asset so the
-- BT-5a live delete-rejection test can run. Koordinator removes the link
-- again after the test (99_tmp_vr_unlink_logo.sql).
do $$
declare
  v_asset uuid;
  v_brand uuid;
begin
  select id into v_brand from public.brands where slug = 'brand-k3-vr';
  if v_brand is null then
    raise notice 'BRAND_NOT_FOUND';
    return;
  end if;

  select id into v_asset
  from public.assets
  where workspace_id = '8c6fa0a1-9c3f-43b2-b365-3b0af45de1fd'::uuid
    and original_filename = 'logo-uji.png'
    and processing_status = 'ready'
  order by created_at desc limit 1;

  if v_asset is null then
    raise notice 'ASSET_NOT_FOUND';
    return;
  end if;

  update public.brands set logo_asset_id = v_asset where id = v_brand;
  raise notice 'LINKED brand=% asset=%', v_brand, v_asset;
end $$;

select 'brand_logo' as k, id, name, logo_asset_id from public.brands where slug = 'brand-k3-vr';
select 'asset_logo' as k, id, original_filename, processing_status from public.assets where workspace_id = '8c6fa0a1-9c3f-43b2-b365-3b0af45de1fd'::uuid and original_filename like 'logo-uji%';
