-- 0047: Tambah kolom error_message di ai_generations (perbaiki log_ai_generation, S3/S7).
-- 0045 meng-INSERT error_message, tetapi 0022 tidak membuat kolom itu (hanya error_category).
-- Kolom ini menyimpan rincian pesan galat/penolakan yang dicatat lewat RPC.
alter table public.ai_generations add column if not exists error_message text;
comment on column public.ai_generations.error_message is 'Rincian pesan galat/penolakan (S7); null bila tidak ada.';
