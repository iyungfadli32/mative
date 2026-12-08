-- 27: service_role mendapat hak CRUD pada public.profiles (migrasi 0051).
-- Latar: upsert profil saat daftar lewat service role gagal 42501 karena
-- service_role tidak punya GRANT INSERT pada profiles (hanya
-- REFERENCES/TRIGGER/TRUNCATE), meski FORCE RLS mati dan service_role
-- semestinya melewati RLS. Migrasi 0051 memberi SELECT/INSERT/UPDATE/DELETE
-- ke service_role. Tes ini memastikan hak itu ada, upsert sebagai
-- service_role berhasil, dan anon tetap tidak bisa INSERT (tidak ada
-- pelonggaran keamanan). R-1 (temuan R-5).
begin;
select plan(8);

-- Fixture: pengguna auth nyata (di dalam transaksi; rollback membersihkan).
insert into auth.users (id, email, encrypted_password, email_confirmed_at)
values ('11111111-1111-1111-1111-111111111111', 'pgtap-27-fixture@example.com', 'x', now())
on conflict (id) do nothing;

-- Helper: upsert profil sebagai pemanggil saat ini; false bila ditolak.
create or replace function try_upsert_profile(p_id uuid, p_name text)
returns boolean language plpgsql as $$
begin
  insert into public.profiles (id, display_name)
  values (p_id, p_name)
  on conflict (id) do update set display_name = excluded.display_name;
  return true;
exception
  when insufficient_privilege then return false;
end
$$;

-- 1-4: service_role punya hak CRUD pada profiles.
select ok(has_table_privilege('service_role', 'public.profiles', 'INSERT'), 'service_role has INSERT on profiles');
select ok(has_table_privilege('service_role', 'public.profiles', 'SELECT'), 'service_role has SELECT on profiles');
select ok(has_table_privilege('service_role', 'public.profiles', 'UPDATE'), 'service_role has UPDATE on profiles');
select ok(has_table_privilege('service_role', 'public.profiles', 'DELETE'), 'service_role has DELETE on profiles');

-- 5: anon tetap tidak punya hak INSERT (tidak ada pelonggaran).
select ok(not has_table_privilege('anon', 'public.profiles', 'INSERT'), 'anon has no INSERT on profiles');

-- 6: hanya kebijakan INSERT milik authenticated yang ada (tidak ada anon).
select is(
  (select array_agg(polname order by polname)::text from pg_policy where polrelid = 'public.profiles'::regclass and polcmd = 'a'),
  '{profiles_insert_own}',
  'only profiles_insert_own INSERT policy exists on profiles'
);

-- 7: service_role dapat upsert profil (seperti yang dilakukan signUpAction).
set local role service_role;
select ok(try_upsert_profile('11111111-1111-1111-1111-111111111111', 'PgTAP 27'), 'service_role can upsert a profile');
reset role;

-- 8: baris profil benar-benar dibuat dengan display_name yang benar.
select is(
  (select display_name from public.profiles where id = '11111111-1111-1111-1111-111111111111'),
  'PgTAP 27',
  'profile row created by service_role upsert'
);

select * from finish();
rollback;
