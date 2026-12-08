-- 0051: Beri service_role hak CRUD pada public.profiles.
-- Alasan: upsert profil saat daftar (signUpAction) berjalan lewat
-- getSupabaseAdminClient() (service role). Sebelumnya service_role hanya
-- punya REFERENCES/TRIGGER/TRUNCATE pada profiles sehingga upsert gagal
-- 42501 "permission denied for table profiles" meski RLS tidak memaksa
-- (FORCE RLS mati) dan service_role semestinya melewati RLS. Akar masalah
-- adalah GRANT yang hilang, bukan kebijakan RLS.
-- Perbaikan ini TIDAK menambah kebijakan INSERT anon (tetap dilarang);
-- hanya memberi hak ke peran backend tepercaya.
-- R-1 (temuan R-5).

grant select, insert, update, delete on public.profiles to service_role;

-- Tegaskan: anon tetap tidak punya akses apa pun ke profiles.
revoke all on public.profiles from anon;
