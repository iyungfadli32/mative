-- TEMPORARY diagnostic v2 (koordinator putaran perbaikan): live function
-- definitions as HEX (psql wrapped format flattens newlines; hex joins
-- unambiguously after stripping the trailing wrap marker). Read-only.
-- Delete this file after reading the logs.
select '=== decide_approval_request ===' as marker;
select encode(convert_to(pg_get_functiondef(p.oid), 'UTF8'), 'hex') as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'decide_approval_request';
select '=== cancel_publishing_job ===' as marker;
select encode(convert_to(pg_get_functiondef(p.oid), 'UTF8'), 'hex') as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'cancel_publishing_job';
select '=== confirm_publishing_job ===' as marker;
select encode(convert_to(pg_get_functiondef(p.oid), 'UTF8'), 'hex') as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'confirm_publishing_job';
select '=== change_placement_distribution ===' as marker;
select encode(convert_to(pg_get_functiondef(p.oid), 'UTF8'), 'hex') as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'change_placement_distribution';
select '=== create_publishing_job ===' as marker;
select encode(convert_to(pg_get_functiondef(p.oid), 'UTF8'), 'hex') as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'create_publishing_job';
select '=== cancel_approval_request ===' as marker;
select encode(convert_to(pg_get_functiondef(p.oid), 'UTF8'), 'hex') as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'cancel_approval_request';
select '=== reschedule_publishing_job ===' as marker;
select encode(convert_to(pg_get_functiondef(p.oid), 'UTF8'), 'hex') as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'reschedule_publishing_job';
select '=== process_publishing_jobs ===' as marker;
select encode(convert_to(pg_get_functiondef(p.oid), 'UTF8'), 'hex') as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'process_publishing_jobs';
select '=== publishing_preflight ===' as marker;
select encode(convert_to(pg_get_functiondef(p.oid), 'UTF8'), 'hex') as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'publishing_preflight';
select '=== check_critical_change_on_placement ===' as marker;
select encode(convert_to(pg_get_functiondef(p.oid), 'UTF8'), 'hex') as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'check_critical_change_on_placement';
select '=== schema_migrations 0038/0040/0041/0042/0043/0053 ===' as marker;
select version from supabase_migrations.schema_migrations where version in ('0038','0040','0041','0042','0043','0053') order by version;
select '=== overloads ===' as marker;
select p.proname, pg_get_function_identity_arguments(p.oid) as args from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname in ('decide_approval_request','cancel_publishing_job','confirm_publishing_job','change_placement_distribution','create_publishing_job','cancel_approval_request') order by p.proname, args;
