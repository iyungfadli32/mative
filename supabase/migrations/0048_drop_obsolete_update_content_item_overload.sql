-- 0048: Hapus overload lama update_content_item_with_version (verifikasi putaran Sedang, S-11).
-- Migrasi 0039 menambah parameter p_base_version lewat CREATE OR REPLACE, tetapi karena
-- signaturenya berubah, Postgres membuat overload baru dan overload 0008 (16 parameter)
-- tetap ada. PostgREST tidak bisa memilih overload bila p_base_version tidak dikirim
-- (galat PGRST203 "Could not choose the best candidate function"), sehingga edit
-- Ringkasan (updateContentAction, yang tidak mengirim p_base_version) selalu gagal dengan
-- "Gagal menyimpan perubahan" di live. Overload lama sudah tidak bisa dipanggil lewat
-- PostgREST dan tidak dipakai server action mana pun; hapus agar hanya overload 0039
-- yang tersisa. Overload 0039 tetap dipertahankan (p_base_version integer default null),
-- jadi pemanggil lama tanpa p_base_version tetap jalan.
drop function if exists public.update_content_item_with_version(
  uuid, text, text, text, text, text, timestamptz, uuid, uuid, uuid, text, text, text, text, jsonb, text
);
