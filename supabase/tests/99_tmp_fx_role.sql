-- TEMPORARY: ubah peran B (analyst -> approver) di ws-k3-fx agar bisa
-- memutuskan approval Konten FX-4. UI Anggota TIDAK punya kontrol ubah peran
-- untuk anggota yang sudah ada (role tampil sebagai teks biasa) — jadi
-- perubahan peran test-data ini lewat SQL. Hapus file ini sesudah dispatch.
update public.workspace_members
set workspace_role = 'approver'
where workspace_id = 'e9a48b09-f966-4bf3-95f7-2c95350e8269'::uuid
  and user_id = '8fb5b250-78a6-4776-b8e8-9bcedeceffa3'::uuid;

select 'role_b_fx' as k, workspace_role as n from public.workspace_members
where workspace_id = 'e9a48b09-f966-4bf3-95f7-2c95350e8269'::uuid
  and user_id = '8fb5b250-78a6-4776-b8e8-9bcedeceffa3'::uuid;
