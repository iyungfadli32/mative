-- TEMPORARY diagnostic (koordinator putaran perbaikan): live function definitions.
-- Read-only. Delete this file after reading the logs.
select '=== decide_approval_request ===' as marker;
select pg_get_functiondef(p.oid) as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'decide_approval_request';
select '=== cancel_publishing_job ===' as marker;
select pg_get_functiondef(p.oid) as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'cancel_publishing_job';
select '=== confirm_publishing_job ===' as marker;
select pg_get_functiondef(p.oid) as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'confirm_publishing_job';
select '=== change_placement_distribution ===' as marker;
select pg_get_functiondef(p.oid) as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'change_placement_distribution';
select '=== create_publishing_job ===' as marker;
select pg_get_functiondef(p.oid) as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'create_publishing_job';
select '=== cancel_approval_request ===' as marker;
select pg_get_functiondef(p.oid) as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'cancel_approval_request';
select '=== notifications_type_check ===' as marker;
select pg_get_constraintdef(oid) as def from pg_constraint where conname = 'notifications_type_check';
select '=== schema_migrations 0038/0040/0041/0042/0043/0053 ===' as marker;
select version, name from public.schema_migrations where version in ('0038','0040','0041','0042','0043','0053') order by version;
select '=== overloads ===' as marker;
select p.proname, pg_get_function_identity_arguments(p.oid) as args from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname in ('decide_approval_request','cancel_publishing_job','confirm_publishing_job','change_placement_distribution','create_publishing_job','cancel_approval_request') order by p.proname, args;
