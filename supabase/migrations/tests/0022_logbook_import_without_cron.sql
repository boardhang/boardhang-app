-- Assertions for 0021_logbook_import_jobs.sql and 0022_logbook_import_save.sql on a database
-- that has no pg_cron. Run after the same chain as 0022_logbook_import_save_rls.sql WITHOUT
-- stub_cron.sql (see run_rls_test.sh).
--
-- pg_cron is switched on by hand in the dashboard, and the migrations must apply on a project
-- where that has not been done yet: whatever they schedule, they schedule inside a guard that
-- does nothing when there is no `cron` schema. The runner stops on the first error, so reaching
-- this file at all is the first half of the proof.
\set ON_ERROR_STOP on

-- Supabase's default privileges are in force in this chain too (stub_default_privileges.sql is
-- first in it): a function created now is executable by `authenticated` until a revoke names
-- the role. The migrations' REVOKEs therefore ran against the defaults here as well.
create function public._default_privilege_probe_fn() returns int language sql as 'select 1';
do $$
declare v int;
begin
    assert (select count(*) from pg_proc p, aclexplode(p.proacl) a
            where p.oid = 'public._default_privilege_probe_fn()'::regprocedure
              and a.grantee in ('anon'::regrole, 'authenticated'::regrole)) = 2,
        'FAIL: no default function grants to anon/authenticated in this chain (is stub_default_privileges.sql first in it?)';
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
    raise notice 'PASS: the harness grants new public objects to anon/authenticated by default; a fresh function is callable by authenticated until a revoke names the role';
end $$;
drop function public._default_privilege_probe_fn();

do $$
begin
    assert to_regnamespace('cron') is null,
        'FAIL: there is a cron schema in this chain: either stub_cron.sql is in it, or a migration created the schema itself';
    assert not exists (select 1 from pg_extension where extname = 'pg_cron'),
        'FAIL: a migration created the pg_cron extension, which is a dashboard prerequisite';
    raise notice 'PASS: with no cron schema both files apply, create no scheduler of their own and schedule nothing';
end $$;

-- What the files make is there all the same.
do $$
begin
    assert to_regclass('public.logbook_import_config') is not null
       and to_regclass('public.logbook_import_jobs') is not null
       and (select count(*) from public.logbook_import_config) = 1,
        'FAIL: without pg_cron the import''s tables or its config row are missing';
    assert (select n.nspname = 'extensions' from pg_extension e join pg_namespace n on n.oid = e.extnamespace
            where e.extname = 'uuid-ossp'),
        'FAIL: without pg_cron uuid-ossp is not in the extensions schema';
    raise notice 'PASS: without pg_cron the import''s tables, its config row and uuid-ossp are in place';
end $$;

\echo 'ALL LOGBOOK IMPORT WITHOUT-CRON ASSERTIONS PASSED'
