-- TEMP F3g prep: link logo-uji.png (ready) sebagai logo Brand FX.
-- File sementara — HAPUS saat cleanup §5. Bukan migrasi produk.
update public.brands
set logo_asset_id = (
  select id from public.assets
  where original_filename = 'logo-uji.png'
    and workspace_id = 'e9a48b09-f966-4bf3-95f7-2c95350e8269'
    and processing_status = 'ready'
  limit 1
)
where name = 'Brand FX'
  and workspace_id = 'e9a48b09-f966-4bf3-95f7-2c95350e8269';

select b.name as brand, b.logo_asset_id, a.original_filename as logo_filename, a.processing_status as logo_status
from public.brands b
left join public.assets a on a.id = b.logo_asset_id
where b.name = 'Brand FX'
  and b.workspace_id = 'e9a48b09-f966-4bf3-95f7-2c95350e8269';
