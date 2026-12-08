-- 0055_batch_r5_ai_low_fixes.sql — MaTive Batch R-5 (g) R1–R7 (Rendah, AI laten).
-- Semua temuan bersifat laten (NullAdapter): tidak berdampak selama AI
-- nonaktif, tetapi WAJIB sebelum provider AI pertama dipasang.
--
-- R4: log AI menyimpan label pola injeksi yang cocok.
--   (1) Kolom baru ai_generations.matched_patterns (text[], default '{}').
--   (2) RPC log_ai_generation ditulis ulang dengan parameter baru
--       p_matched_patterns — overload lama 13-arg di-DROP dulu (pelajaran
--       0048: CREATE OR REPLACE yang menambah parameter membuat overload
--       dan memecah resolusi RPC PostgREST dengan PGRST203).
-- R5: paritas gerbang halaman vs RLS log AI.
--   Policy SELECT ai_generations ditulis ulang TANPA 'approver' — sama
--   dengan matriks use_ai (lib/permissions.ts) yang menolak approver,
--   dan sama dengan ai_daily_usage_count (7 peran, tanpa approver).
--   CATATAN: pemeriksaan keanggotaan DI DALAM RPC log_ai_generation
--   SENGAJA tetap luas (termasuk approver) — server action mencatat
--   penolakan pra-adapter (status 'rejected', S7) untuk peran tanpa
--   use_ai; RPC hanya dipanggil dari server action yang sudah menegakkan
--   use_ai di jalur utama. Yang ditutup R5 adalah BACA log lewat API.
-- R1/R2/R3/R6/R7 murni kode aplikasi (tanpa perubahan DB).

-- ============================================================================
-- R4: kolom matched_patterns
-- ============================================================================
alter table public.ai_generations
  add column if not exists matched_patterns text[] not null default '{}';

comment on column public.ai_generations.matched_patterns is
  'Label pola injeksi yang cocok dari scanUntrustedContent (R-5/R4); diisi hanya untuk status blocked, kosong bila tidak diblokir.';

-- ============================================================================
-- R4: log_ai_generation + p_matched_patterns (drop overload lama dulu)
-- ============================================================================
drop function if exists public.log_ai_generation(uuid, uuid, text, text, text, text, text, text, text, text, text, integer, integer);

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
  p_usage_output_tokens integer default null,
  p_matched_patterns text[] default '{}'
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
    usage_input_tokens, usage_output_tokens, output_hash, logged_via_rpc,
    matched_patterns
  ) values (
    p_workspace_id, v_actor, p_feature, p_provider, p_model,
    p_input_reference, p_output_reference, p_status, p_error_category, p_error_message,
    p_usage_input_tokens, p_usage_output_tokens, p_output_hash, true,
    coalesce(p_matched_patterns, '{}')
  )
  returning id into v_id;

  return v_id;
end;
$$;

comment on function public.log_ai_generation(uuid, uuid, text, text, text, text, text, text, text, text, text, integer, integer, text[]) is
  'Satu-satunya jalur tulis log AI (SECURITY DEFINER, 0045; 0055 menambah p_matched_patterns).';

revoke all on function public.log_ai_generation(uuid, uuid, text, text, text, text, text, text, text, text, text, integer, integer, text[]) from public;
grant execute on function public.log_ai_generation(uuid, uuid, text, text, text, text, text, text, text, text, text, integer, integer, text[]) to authenticated, service_role;

-- ============================================================================
-- R5: policy SELECT ai_generations tanpa 'approver' (paritas use_ai)
-- ============================================================================
-- Semantik visibilitas SAMA dengan 0023 kecuali approver dikeluarkan:
-- member aktif workspace dengan peran use_ai (owner/admin/manager/
-- strategist/creator/editor/analyst). viewer_client tetap tidak melihat.
drop policy if exists "ai_generations_select_member" on public.ai_generations;
create policy "ai_generations_select_member"
  on public.ai_generations for select
  to authenticated
  using (
    public.is_ws_member(ai_generations.workspace_id, array['owner', 'admin', 'manager', 'strategist', 'creator', 'editor', 'analyst'])
  );
