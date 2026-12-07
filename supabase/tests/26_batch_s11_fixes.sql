-- 26: Verifikasi perbaikan overload update_content_item_with_version (verifikasi putaran Sedang, S-11).
-- Lihat migrasi 0048: overload 0008 (16 parameter) dihapus agar PostgREST tidak lagi
-- ambigu (PGRST203) saat p_base_version tidak dikirim.
begin;
select plan(3);

select is(
  (select count(*)
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'update_content_item_with_version'),
  1::bigint,
  'hanya satu overload update_content_item_with_version yang tersisa'
);

select is(
  (select p.pronargs::bigint
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'update_content_item_with_version'),
  17::bigint,
  'overload yang tersisa punya 17 parameter (termasuk p_base_version)'
);

select ok(
  (select 'p_base_version' = any (p.proargnames)
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'update_content_item_with_version'),
  'overload yang tersisa memiliki parameter p_base_version'
);

select * from finish();
rollback;
