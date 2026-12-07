-- 0045_batch_s8_fixes.sql — Batch S-8 (putaran Sedang), temuan AI S1 s.d. S9.
--
-- Semua temuan bersifat LATEN: adapter AI masih NullAdapter, belum ada provider.
-- Perbaikan dilakukan SEBELUM provider pertama dipasang agar jalur AI aman
-- sejak hari pertama. S4 (retensi otomatis) TIDAK diselesaikan di sini:
-- aplikasi tidak punya cron/worker dan tidak boleh diam-diam membuatnya;
-- yang dikerjakan untuk S4 ada di sisi kode (aksi pembersihan manual oleh
-- operator + teks UI yang jujur) dan dicatat sebagai RECORDED DECISION di
-- docs/decisions/ADR-0014-ai-assistant-phase8.md.
--
-- S1: RPC insert_ai_draft_version kini mengizinkan fitur 'repurpose'
--     (selaras dengan canInsert di AiDraftReview dan canInsertAsVersion
--     di katalog) — sebelumnya UI menawarkan insert repurpose lalu RPC
--     selalu menolaknya.
-- S2: provenance diperketat — generasi menyimpan output_hash (SHA-256
--     heksadesimal dari konten kanonis draft saat completed), RPC insert
--     menolak bila input_reference generasi tidak menunjuk item target
--     yang sama, dan generasi yang sudah dipakai (consumed_at terisi)
--     tidak dapat dipakai lagi. Hash konten yang dimasukkan disimpan di
--     content_versions.ai_content_hash agar dapat diaudit; isi yang diedit
--     pengguna tetap dapat dimasukkan, tetapi RPC mengembalikan
--     content_matches_generation=false sehingga label provenance jujur.
-- S3: INSERT langsung ke ai_generations ditutup (policy dicabut + grant
--     insert dicabut). Satu-satunya jalur tulis adalah RPC SECURITY
--     DEFINER log_ai_generation. Status 'completed' HANYA boleh dicatat
--     server (auth.role() = 'service_role', yakni server action memakai
--     service-role client); anggota yang memanggil RPC langsung hanya
--     dapat mencatat status non-completed yang tidak memengaruhi kuota
--     maupun provenance. ai_daily_usage_count hanya menghitung baris
--     logged_via_rpc = true.
--     Sisa risiko (dicatat jujur): RPC tetap dapat dipanggil anggota
--     untuk status non-completed; baris semacam itu tidak memengaruhi
--     kuota/provenance dan dibatasi retensi 90 hari.
-- S5: timeout ditegakkan di sisi aplikasi (AbortSignal.timeout +
--     race 30 detik di runAiAction); tidak ada perubahan DB.
-- S6: batas harian ditegakkan atomik di log_ai_generation (advisory lock
--     per workspace + hitung ulang di dalam transaksi yang sama) sehingga
--     dua permintaan bersamaan tidak dapat sama-sama lolos. Penolakan
--     dailyLimit = 0 saat enabled = true ada di sisi aplikasi (skema
--     aiSettingsSchema + peringatan di AiSettingsForm).
-- S7: status baru 'rejected' + kategori 'forbidden'/'ai_disabled' untuk
--     mencatat penolakan pra-adapter (tanpa hak / AI nonaktif / kuota).
-- S8: brand scope campaign ditegakkan di sisi aplikasi (campaign tidak
--     punya brand_id langsung; brand-nya lewat campaign_brands) — tidak
--     ada perubahan DB.
-- S9: kolom usage_input_tokens/usage_output_tokens kini diisi dari
--     respons adapter lewat log_ai_generation; tampilan token + anggaran
--     token harian ada di sisi aplikasi. Tidak ada angka yang dikarang:
--     NullAdapter melaporkan usage null.

-- ---------------------------------------------------------------- S2/S3 --
-- Kolom provenance + penanda jalur RPC pada ai_generations.
-- ----------------------------------------------------------------

alter table public.ai_generations
  add column if not exists output_hash text,
  add column if not exists consumed_at timestamptz,
  add column if not exists logged_via_rpc boolean not null default false;

comment on column public.ai_generations.output_hash is
  'SHA-256 (heksadesimal 64 karakter) dari konten kanonis draft saat status menjadi completed. Bukan payload mentah (ASUMSI-8D): hanya sidik jari yang dapat diverifikasi.';
comment on column public.ai_generations.consumed_at is
  'Waktu generasi dipakai sebagai provenance satu insert versi (S2). Generasi yang sudah terisi tidak dapat dipakai lagi.';
comment on column public.ai_generations.logged_via_rpc is
  'true bila baris ditulis lewat RPC log_ai_generation (S3). Kuota harian hanya menghitung baris jalur ini.';

-- Hash konten yang dimasukkan, untuk audit provenance (S2).
alter table public.content_versions
  add column if not exists ai_content_hash text;

comment on column public.content_versions.ai_content_hash is
  'SHA-256 konten (script/caption/cta) yang dimasukkan sebagai versi AI-assisted. Bandingkan dengan ai_generations.output_hash untuk memeriksa apakah isi sama dengan draft AI atau hasil edit pengguna.';

-- ------------------------------------------------------------- S7: status --
-- Status 'rejected' untuk penolakan pra-adapter + kategori penyebabnya.
-- Nama constraint diverifikasi di DB live (2026-12-07):
-- ai_generations_status_check dan ai_generations_error_check.
-- ---------------------------------------------------------------
alter table public.ai_generations
  drop constraint if exists ai_generations_status_check;
alter table public.ai_generations
  add constraint ai_generations_status_check
  check (status in ('completed', 'failed', 'blocked', 'not_configured', 'rejected'));

alter table public.ai_generations
  drop constraint if exists ai_generations_error_check;
alter table public.ai_generations
  add constraint ai_generations_error_check
  check (error_category in ('none', 'provider_not_configured', 'provider_error', 'rate_limited', 'invalid_output', 'prompt_injection', 'usage_limit', 'validation', 'forbidden', 'ai_disabled'));

-- ------------------------------------------- S3: tutup INSERT langsung --
-- Cabut policy INSERT anggota + grant insert. Baris ai_generations hanya
-- boleh dibuat lewat RPC log_ai_generation di bawah. SELECT tetap lewat
-- policy yang sudah ada (0022/0023).
-- ---------------------------------------------------------------
drop policy if exists ai_generations_insert_member_as_actor on public.ai_generations;

revoke all on public.ai_generations from anon, authenticated;
grant select on public.ai_generations to authenticated;

-- ---------------------------------------------- S3: RPC log_ai_generation --
-- Satu-satunya jalur tulis ai_generations (fase 8 §10.10 sengaja tidak
-- punya RPC ini — dibatalkan oleh S3: INSERT langsung terbukti dapat
-- dipalsukan anggota mana pun).
-- Aturan:
--   * Aktor = auth.uid() bila ada (mode anggota), atau p_actor_user_id
--     bila pemanggil service_role (auth.uid() null). Anggota TIDAK dapat
--     memalsukan aktor lain: auth.uid() selalu menang.
--   * Status 'completed' HANYA untuk service_role (server action).
--     Anggota yang memanggil RPC langsung hanya dapat mencatat status
--     non-completed (rejected/failed/blocked/not_configured) — baris itu
--     tidak memengaruhi kuota maupun provenance.
--   * 'completed' wajib menyertakan output_hash SHA-256 64 heksadesimal
--     dan melewati penegakan kuota atomik: advisory lock per workspace,
--     baca pengaturan AI, hitung ulang pemakaian hari ini, tolak bila
--     batas tercapai (AI_USAGE_LIMIT).
--   * Baris yang ditulis selalu logged_via_rpc = true; kuota hanya
--     menghitung baris jalur ini.
-- ---------------------------------------------------------------
create or replace function public.log_ai_generation(
  p_workspace_id uuid,
  p_actor_user_id uuid,
  p_feature text,
  p_status text,
  p_input_reference text,
  p_output_reference text default null,
  p_provider text default 'none',
  p_model text default null,
  p_error_category text default 'none',
  p_error_message text default null,
  p_output_hash text default null,
  p_usage_input_tokens integer default null,
  p_usage_output_tokens integer default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_actor uuid;
  v_enabled boolean;
  v_limit integer;
  v_used integer;
  v_id uuid;
begin
  v_actor := coalesce(auth.uid(), p_actor_user_id);
  if v_actor is null then
    raise exception 'log_ai_generation: aktor tidak diketahui';
  end if;

  if not public.is_ws_member(p_workspace_id, v_actor, array['owner', 'admin', 'manager', 'editor', 'approver', 'analyst', 'viewer', 'viewer_client']) then
    raise exception 'log_ai_generation: bukan anggota workspace';
  end if;

  if p_feature not in ('content_ideas', 'brief', 'content_draft', 'repurpose', 'checklist', 'feedback_summary', 'campaign_summary') then
    raise exception 'log_ai_generation: feature tidak dikenal: %', p_feature;
  end if;

  if p_status not in ('completed', 'failed', 'blocked', 'not_configured', 'rejected') then
    raise exception 'log_ai_generation: status tidak dikenal: %', p_status;
  end if;

  if p_error_category not in ('none', 'provider_not_configured', 'provider_error', 'rate_limited', 'invalid_output', 'prompt_injection', 'usage_limit', 'validation', 'forbidden', 'ai_disabled') then
    raise exception 'log_ai_generation: error_category tidak dikenal: %', p_error_category;
  end if;

  if p_input_reference is null or btrim(p_input_reference) = '' then
    raise exception 'log_ai_generation: input_reference wajib diisi';
  end if;

  if p_usage_input_tokens is not null and p_usage_input_tokens < 0 then
    raise exception 'log_ai_generation: usage_input_tokens tidak boleh negatif';
  end if;

  if p_usage_output_tokens is not null and p_usage_output_tokens < 0 then
    raise exception 'log_ai_generation: usage_output_tokens tidak boleh negatif';
  end if;

  if p_output_hash is not null and p_output_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'log_ai_generation: output_hash harus SHA-256 heksadesimal 64 karakter';
  end if;

  if p_status = 'completed' then
    -- Hanya server (service_role) yang boleh mencatat generasi selesai.
    if auth.role() <> 'service_role' then
      raise exception 'log_ai_generation: status completed hanya boleh dicatat server';
    end if;
    if p_output_hash is null then
      raise exception 'log_ai_generation: completed wajib menyertakan output_hash';
    end if;

    -- Penegakan kuota atomik (S6): kunci per workspace, lalu hitung ulang.
    perform pg_advisory_xact_lock(hashtext('ai_daily_usage:' || p_workspace_id::text));

    select coalesce((value_json ->> 'enabled')::boolean, false),
           coalesce((value_json ->> 'dailyLimit')::integer, 10)
      into v_enabled, v_limit
      from public.workspace_settings
     where workspace_id = p_workspace_id
       and key = 'ai';

    if not coalesce(v_enabled, false) then
      raise exception 'log_ai_generation: AI nonaktif untuk workspace ini';
    end if;

    select count(*)::int
      into v_used
      from public.ai_generations g
     where g.workspace_id = p_workspace_id
       and g.status = 'completed'
       and g.logged_via_rpc
       and g.created_at >= date_trunc('day', now() at time zone 'Asia/Jakarta') at time zone 'Asia/Jakarta';

    if v_used >= coalesce(v_limit, 10) then
      raise exception 'AI_USAGE_LIMIT: batas harian tercapai (%/%)', v_used, v_limit;
    end if;
  end if;

  insert into public.ai_generations (
    workspace_id, actor_user_id, feature, provider, model,
    input_reference, output_reference, status, error_category, error_message,
    usage_input_tokens, usage_output_tokens, output_hash, logged_via_rpc
  ) values (
    p_workspace_id, v_actor, p_feature, p_provider, p_model,
    p_input_reference, p_output_reference, p_status, p_error_category, p_error_message,
    p_usage_input_tokens, p_usage_output_tokens, p_output_hash, true
  )
  returning id into v_id;

  return v_id;
end;
$$;

revoke all on function public.log_ai_generation(uuid, uuid, text, text, text, text, text, text, text, text, text, integer, integer) from public;
grant execute on function public.log_ai_generation(uuid, uuid, text, text, text, text, text, text, text, text, text, integer, integer) to authenticated, service_role;

-- -------------------------------------------- S3: kuota hanya dari RPC --
-- ai_daily_usage_count ditulis ulang: hanya menghitung baris completed
-- yang ditulis lewat log_ai_generation (logged_via_rpc). Baris yang
-- disisipkan langsung (bila ada sisa dari sebelum 0045) tidak lagi
-- memengaruhi kuota. Semantik lain tidak berubah (-1 bila pemanggil
-- bukan anggota dengan hak use_ai; hari berjalan zona Asia/Jakarta).
-- ---------------------------------------------------------------
create or replace function public.ai_daily_usage_count(p_workspace_id uuid)
returns integer
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select case
    when not public.is_ws_member(p_workspace_id, array['owner', 'admin', 'manager', 'strategist', 'creator', 'editor', 'analyst']) then -1
    else (
      select count(*)::int
      from public.ai_generations g
      where g.workspace_id = p_workspace_id
        and g.status = 'completed'
        and g.logged_via_rpc
        and g.created_at >= date_trunc('day', now() at time zone 'Asia/Jakarta') at time zone 'Asia/Jakarta'
    )
  end;
$$;

-- --------------------------------- S1/S2: insert_ai_draft_version baru --
-- Ditulis ulang (tanda tangan bertambah p_content_hash): fungsi lama
-- 7-parameter di-drop dulu agar tidak ada overload lama yang lolos dari
-- pemeriksaan baru.
--   S1: fitur 'repurpose' kini diizinkan (selaras dengan UI + katalog).
--   S2: generasi harus dibuat untuk item target yang sama
--       (input_reference = 'content_item:<id>') dan belum pernah dipakai
--       (consumed_at null; baris generasi dikunci FOR UPDATE agar dua
--       insert bersamaan tidak dapat memakai generasi yang sama).
--       Hash konten yang dimasukkan disimpan di ai_content_hash dan
--       kecocokannya dengan output_hash generasi dikembalikan sebagai
--       content_matches_generation (false bila pengguna mengedit draft —
--       insert tetap berhasil, tetapi provenance tercatat jujur).
-- ---------------------------------------------------------------
drop function if exists public.insert_ai_draft_version(uuid, text, text, text, jsonb, text, uuid);

create or replace function public.insert_ai_draft_version(
  p_content_item_id uuid,
  p_script text,
  p_caption text,
  p_cta text,
  p_brief_snapshot jsonb,
  p_change_summary text,
  p_ai_generation_id uuid,
  p_content_hash text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_caller uuid := auth.uid();
  v_item_ws uuid;
  v_item_brand uuid;
  v_gen_ws uuid;
  v_gen_actor uuid;
  v_gen_status text;
  v_gen_feature text;
  v_gen_input_reference text;
  v_gen_output_hash text;
  v_gen_consumed_at timestamptz;
  v_matches boolean := false;
  v_next_version integer;
begin
  if v_caller is null then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Belum masuk.');
  end if;

  -- (0) Item harus ada.
  select workspace_id, brand_id into v_item_ws, v_item_brand
  from public.content_items where id = p_content_item_id;
  if v_item_ws is null then
    return jsonb_build_object('ok', false, 'code', 'INVALID_ITEM', 'message', 'Content item tidak ditemukan.');
  end if;

  -- (1) Peran: use_ai DAN create_edit_content (irisan keduanya).
  if not public.is_ws_member(v_item_ws, array['owner', 'admin', 'manager', 'strategist', 'creator', 'editor']) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Bukan member workspace ini atau peran tidak boleh menyimpan versi konten.');
  end if;

  -- (2) Brand item dalam scope pemanggil.
  if v_item_brand is not null and not public.brand_in_scope(v_item_brand) then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Brand content item di luar scope Anda.');
  end if;

  -- (3) Generasi AI wajib + provenance-nya harus cocok (S2).
  if p_ai_generation_id is null then
    return jsonb_build_object('ok', false, 'code', 'INVALID_GENERATION', 'message', 'Generasi AI wajib disertakan (insert versi AI butuh provenance).');
  end if;
  select workspace_id, actor_user_id, status, feature, input_reference, output_hash, consumed_at
  into v_gen_ws, v_gen_actor, v_gen_status, v_gen_feature, v_gen_input_reference, v_gen_output_hash, v_gen_consumed_at
  from public.ai_generations where id = p_ai_generation_id
  for update;
  if v_gen_ws is null then
    return jsonb_build_object('ok', false, 'code', 'INVALID_GENERATION', 'message', 'Generasi AI tidak ditemukan.');
  end if;
  if v_gen_ws <> v_item_ws then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Generasi AI bukan milik workspace ini.');
  end if;
  if v_gen_actor <> v_caller then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN', 'message', 'Generasi AI ini milik pengguna lain.');
  end if;
  if v_gen_status <> 'completed' then
    return jsonb_build_object('ok', false, 'code', 'INVALID_GENERATION', 'message', format('Generasi AI belum selesai (status: %s).', v_gen_status));
  end if;
  if v_gen_feature not in ('brief', 'content_draft', 'repurpose') then
    return jsonb_build_object('ok', false, 'code', 'INVALID_GENERATION', 'message', 'Fitur generasi ini tidak menghasilkan versi konten (hanya brief / content_draft / repurpose).');
  end if;
  if v_gen_input_reference <> 'content_item:' || p_content_item_id::text then
    return jsonb_build_object('ok', false, 'code', 'INVALID_GENERATION', 'message', 'Generasi AI ini dibuat untuk konten lain (input_reference tidak menunjuk item target).');
  end if;
  if v_gen_consumed_at is not null then
    return jsonb_build_object('ok', false, 'code', 'INVALID_GENERATION', 'message', 'Generasi AI ini sudah dipakai untuk satu insert versi.');
  end if;

  -- (4) change summary wajib (jejak alasan versi baru, pola 0008).
  if p_change_summary is null or btrim(p_change_summary) = '' then
    return jsonb_build_object('ok', false, 'code', 'INVALID_INPUT', 'message', 'change_summary wajib diisi.');
  end if;

  -- (5) Nomor versi berikutnya + insert (max(integer) — aman; Postgres
  -- TIDAK punya max(uuid) tapi max(integer) ada).
  select coalesce(max(version_number), 0) + 1 into v_next_version
  from public.content_versions where content_item_id = p_content_item_id;

  insert into public.content_versions (
    content_item_id, version_number, brief_snapshot, script, caption, cta,
    creative_notes, change_summary, created_by, ai_assisted, ai_generation_id,
    ai_content_hash
  ) values (
    p_content_item_id, v_next_version, coalesce(p_brief_snapshot, '{}'::jsonb),
    p_script, p_caption, p_cta, null, p_change_summary, v_caller, true, p_ai_generation_id,
    p_content_hash
  );

  update public.ai_generations set consumed_at = now() where id = p_ai_generation_id;

  v_matches := v_gen_output_hash is not null
    and p_content_hash is not null
    and v_gen_output_hash = p_content_hash;

  return jsonb_build_object('ok', true, 'version_number', v_next_version, 'content_matches_generation', v_matches);
end;
$$;

comment on function public.insert_ai_draft_version(uuid, text, text, text, jsonb, text, uuid, text) is
  'Insert draft AI sebagai content_versions baru (ADR-0014 §3, Dok 09 §4; Batch S-8): version_number = max + 1, ai_assisted = true, ai_generation_id terisi. TIDAK pernah melempar — mengembalikan jsonb {ok, code, message} / {ok, version_number, content_matches_generation}. Syarat: peran use_ai + create_edit_content, brand dalam scope, generasi completed milik pemanggil dengan fitur brief/content_draft/repurpose, input_reference menunjuk item target yang sama, generasi belum pernah dipakai, change_summary wajib.';

revoke all on function public.insert_ai_draft_version(uuid, text, text, text, jsonb, text, uuid, text) from public;
grant execute on function public.insert_ai_draft_version(uuid, text, text, text, jsonb, text, uuid, text) to authenticated;
