-- Assertions for 0022_logbook_import_save.sql. Run after stub_supabase.sql +
-- stub_default_privileges.sql + 0002 + 0006 + 0007 + stub_realtime.sql + 0012 +
-- stub_extensions.sql + stub_cron.sql + 0021 + 0022 + 0021 + 0022 (see run_rls_test.sh): both
-- files say they are safe to run twice, and the assertions run on what two applications leave.
-- The runner's post-migration grant block deliberately does not name the import's tables (see
-- 0021_logbook_import_jobs_rls.sql).
--
-- Every negative case RAISEs if the denied thing was allowed; psql runs with ON_ERROR_STOP,
-- so any raise fails the whole run.
\set ON_ERROR_STOP on

-- ─────────────────────────────────────────────────────────────────────────────
-- (0) The harness
-- (0a) Supabase's default privileges are in force: a function created now, as the migration's
-- were, is executable by `authenticated` until a revoke names the role. Without this a
-- "permission denied" below would pass on a migration that revoked nothing.
create table public._default_privilege_probe (x int);
create function public._default_privilege_probe_fn() returns int language sql as 'select 1';
do $$
declare v int;
begin
    assert has_table_privilege('anon', 'public._default_privilege_probe', 'insert')
       and has_table_privilege('authenticated', 'public._default_privilege_probe', 'delete'),
        'FAIL: no default grants to anon/authenticated in this chain (is stub_default_privileges.sql '
        'first in it?): the migration''s REVOKEs would go untested';
    assert (select count(*) from pg_proc p, aclexplode(p.proacl) a
            where p.oid = 'public._default_privilege_probe_fn()'::regprocedure
              and a.grantee in ('anon'::regrole, 'authenticated'::regrole)) = 2,
        'FAIL: no default function grants to anon/authenticated: the function REVOKEs would go untested';
    set local role authenticated;
    v := public._default_privilege_probe_fn();
    reset role;
    revoke all on function public._default_privilege_probe_fn() from public, anon, authenticated;
    set local role authenticated;
    begin
        v := public._default_privilege_probe_fn();
        raise exception 'FAIL: authenticated still runs a function revoked from public, anon and authenticated';
    exception when insufficient_privilege then null;
    end;
    reset role;
    raise notice 'PASS: (0a) the harness grants new public objects to anon/authenticated by default; a fresh function is callable by authenticated until a revoke names the role';
end $$;
drop function public._default_privilege_probe_fn();
drop table public._default_privilege_probe;

-- (0b) The pg_cron stub is in this chain. A migration schedules inside a guard that does nothing
-- when there is no `cron` schema, so a chain that forgot the stub would pass with nothing
-- scheduled. This fails instead. (0021_logbook_import_jobs_rls.sql checks how the stub behaves.)
do $$
begin
    assert to_regnamespace('cron') is not null and to_regprocedure('cron.schedule(text, text, text)') is not null,
        'FAIL: no cron schema in this chain (is stub_cron.sql in it?): a guarded schedule would be skipped unseen';
    raise notice 'PASS: (0b) the cron stub is loaded';
end $$;

-- (0c) uuid-ossp is in the `extensions` schema and computes the same UUIDv5 as everything else
-- that follows RFC 4122 (the example every implementation is checked against: the DNS
-- namespace and "www.example.com").
do $$
begin
    assert (select n.nspname = 'extensions' from pg_extension e join pg_namespace n on n.oid = e.extnamespace
            where e.extname = 'uuid-ossp'),
        'FAIL: uuid-ossp is not installed in the extensions schema';
    assert extensions.uuid_generate_v5('6ba7b810-9dad-11d1-80b4-00c04fd430c8'::uuid, 'www.example.com')
           = '2ed6657d-e927-568b-95e1-2665a8aea6a2'::uuid,
        'FAIL: extensions.uuid_generate_v5 does not give the RFC 4122 answer';
    raise notice 'PASS: (0c) uuid-ossp is in the extensions schema and computes the standard UUIDv5';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (1) Both files applied twice, in the order 0021, 0022, 0021, 0022, and raised nothing (the
-- runner stops on the first error). What 0021 makes is there, once.
do $$
begin
    assert to_regclass('public.logbook_import_config') is not null
       and to_regclass('public.logbook_import_jobs') is not null,
        'FAIL: the import''s tables are not there after both files ran twice';
    assert (select count(*) from public.logbook_import_config) = 1,
        'FAIL: applying the files twice did not leave exactly one config row';
    raise notice 'PASS: (1) 0021 and 0022 apply twice in turn and leave one config row';
end $$;

\echo 'ALL 0022 LOGBOOK IMPORT SAVE ASSERTIONS PASSED'
