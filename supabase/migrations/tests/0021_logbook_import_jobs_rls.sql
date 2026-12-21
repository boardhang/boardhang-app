-- Assertions for 0021_logbook_import_jobs.sql. Run after stub_supabase.sql +
-- stub_default_privileges.sql + 0002 + 0006 + 0007 + stub_realtime.sql + 0012 +
-- stub_extensions.sql + stub_cron.sql + 0021 + 0021_logbook_import_jobs_between_runs.sql + 0021
-- (see run_rls_test.sh). 0022 is NOT in this chain: nothing in 0021 may need it. The runner's
-- post-migration grant block deliberately does not name the import's tables: they are created
-- with Supabase's default grants (the stub), and the migration's own REVOKEs and GRANTs are
-- what these assertions exercise.
--
-- Behaviours under test:
--   (0)  The harness: Supabase's default privileges are in force, and the pg_cron and pg_net
--        stubs do what the assertions below rely on.
--   (R)  Safe to run twice: the second application of the file changed nothing in a database
--        that was in use (the switch on, a waiting request with its sealed login, a finished
--        import, a waiting climb, climbs in the logbook).
--   (S)  Table shape, defaults, checks and foreign keys are the fixed contract. Every table
--        goes when its account goes; the service's account is a plain id.
--   (P)  Privileges. anon reads and writes nothing. A signed-in person reads their own request
--        rows and nothing else, and writes nothing. PUBLIC and anon execute nothing; a signed-in
--        person executes the four functions meant for them and none of the private helpers.
--        Row level security is a second layer, and the helpers have no rights of their own.
--   (N)  The named safety properties:
--          (N1) no API role can read a sealed login;
--          (N2) no account can read or change another's request, invite or climbs through any
--               function of this file;
--          (N3) a person cannot set the invite;
--          (N4) a sealed login cannot outlive 24 hours as long as a person makes one call.
--   (A)  Asking: who the import is available to (the invite, the switch, a sweep that went
--        stale), an accepted request, the refusals and the order they come in, a retry.
--   (C)  Cancelling, and what stays reachable when the switch goes off or the invite goes.
--   (T)  Tidying: expiry after 24 hours, a request whose invite is gone, a sealed login without
--        a waiting request, a running request that went silent. Never waiting on another caller.
--   (O)  The overview: the whole answer, the seen mark, counts that are the caller's own.
--   (G)  The owner ping for a stale sweep: once per stale spell, a fixed message, and a post
--        that fails undoes nothing.
--   (I)  Only at READ COMMITTED: under a frozen snapshot the functions raise.
--   (L)  Races, over two real connections.
--   (D)  Deleting an account removes everything of it; deleting the service's account does not
--        touch the config row.
--
-- "After every scenario no sealed login exists for a request that is not waiting": every
-- scenario ends in public._t_end(), which checks exactly that before it clears the tables.
--
-- Every negative case RAISEs if the denied thing was allowed; psql runs with ON_ERROR_STOP,
-- so any raise fails the whole run. A block that needs both a caller's role and the owner's
-- view switches with `set local role` and `reset role` inside the block.
\set ON_ERROR_STOP on

-- ─────────────────────────────────────────────────────────────────────────────
-- (0) The harness
-- (0a) Supabase's default privileges are in force. A table, sequence and function created now,
-- as the migration's were, are granted to anon and authenticated in full. Without this every
-- "permission denied" below would pass on a migration that revoked nothing.
-- A function is the case that matters most here: it is executable by `authenticated` the moment
-- it exists, and taking EXECUTE from PUBLIC alone does not change that. Only a revoke that
-- names the role does, which is why the migration revokes from public, anon AND authenticated.
create table public._default_privilege_probe (x int);
create sequence public._default_privilege_probe_seq;
create function public._default_privilege_probe_fn() returns int language sql as 'select 1';
do $$
declare v int;
begin
    assert has_table_privilege('anon', 'public._default_privilege_probe', 'insert')
       and has_table_privilege('anon', 'public._default_privilege_probe', 'truncate')
       and has_table_privilege('authenticated', 'public._default_privilege_probe', 'delete')
       and has_sequence_privilege('anon', 'public._default_privilege_probe_seq', 'usage')
       and has_sequence_privilege('authenticated', 'public._default_privilege_probe_seq', 'usage'),
        'FAIL: no default grants to anon/authenticated in this chain (is stub_default_privileges.sql '
        'first in it?): the migration''s REVOKEs would go untested';
    assert (select count(*) from pg_proc p, aclexplode(p.proacl) a
            where p.oid = 'public._default_privilege_probe_fn()'::regprocedure
              and a.grantee in ('anon'::regrole, 'authenticated'::regrole)) = 2,
        'FAIL: no default function grants to anon/authenticated: the function REVOKEs would go untested';

    -- By doing it: a fresh function runs for a signed-in caller and for a signed-out one.
    set local role authenticated;
    v := public._default_privilege_probe_fn();
    set local role anon;
    v := public._default_privilege_probe_fn();
    reset role;

    -- Taking it from PUBLIC is not enough …
    revoke all on function public._default_privilege_probe_fn() from public;
    set local role authenticated;
    v := public._default_privilege_probe_fn();
    reset role;

    -- … naming the roles is.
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
drop sequence public._default_privilege_probe_seq;
drop table public._default_privilege_probe;

-- (0b) The pg_cron stub is loaded, keeps one job per name and records every call. A migration
-- schedules inside a guard that does nothing when there is no `cron` schema, so a chain that
-- forgot the stub would pass with nothing scheduled. This fails instead.
do $$
declare v_first bigint; v_second bigint;
begin
    assert to_regnamespace('cron') is not null,
        'FAIL: no cron schema in this chain (is stub_cron.sql in it?): a guarded schedule would be skipped unseen';
    v_first  := cron.schedule('_probe', '*/5 * * * *', 'select 1');
    v_second := cron.schedule('_probe', '*/10 * * * *', 'select 2');
    assert v_first = v_second, 'FAIL: scheduling one name twice made two jobs';
    assert (select count(*) from cron.job where jobname = '_probe') = 1
       and (select schedule = '*/10 * * * *' and command = 'select 2' from cron.job where jobname = '_probe'),
        'FAIL: the cron stub does not keep one job per name with the last schedule and command';
    assert cron.unschedule('_probe'), 'FAIL: the cron stub did not unschedule';
    assert not exists (select 1 from cron.job where jobname = '_probe'), 'FAIL: the unscheduled job is still there';
    begin
        perform cron.unschedule('_probe');
        raise exception 'FAIL: unscheduling a job that does not exist did not raise';
    exception when raise_exception then
        if sqlerrm like 'FAIL%' then raise; end if;
    end;
    assert (select array_agg(fn order by id) from cron._test_calls where job_name = '_probe')
           = array['schedule', 'schedule', 'unschedule'],
        'FAIL: the cron stub did not record the calls that took effect';
    -- No client role reaches the scheduler, as on the hosted project.
    assert not has_schema_privilege('anon', 'cron', 'usage')
       and not has_schema_privilege('authenticated', 'cron', 'usage'),
        'FAIL: a client role has the cron schema';
    delete from cron._test_calls where job_name = '_probe';
    raise notice 'PASS: (0b) the cron stub keeps one job per name, raises on an unknown name, records its calls and is closed to client roles';
end $$;

-- (0c) The pg_net stub records the body of a call as well as its url.
do $$
declare v_id bigint;
begin
    v_id := net.http_post(url := 'https://example.test/probe',
                          body := jsonb_build_object('content', 'probe', 'text', 'probe'),
                          headers := jsonb_build_object('Content-Type', 'application/json'));
    assert (select url = 'https://example.test/probe' and body = '{"content": "probe", "text": "probe"}'::jsonb
            from net._test_calls where id = v_id),
        'FAIL: the net stub did not record the url and the body of a call';
    delete from net._test_calls where id = v_id;
    raise notice 'PASS: (0c) the net stub records the url and the body of each call';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (R) Safe to run twice
-- Between the two applications of 0021 the runner loaded
-- 0021_logbook_import_jobs_between_runs.sql. It checked that the first application left the
-- import switched off, then put the database in use and kept a picture of it. The second
-- application ran on top of that, and must have changed none of it.
do $$
begin
    assert to_regclass('public._t_rerun_before') is not null,
        'FAIL: the between-runs seed did not run (is 0021_logbook_import_jobs_between_runs.sql in the chain, '
        'between the two applications of 0021?)';
    assert public._t_state() = (select state from public._t_rerun_before),
        'FAIL: (R) the second application of 0021 changed data. Before: '
        || (select state::text from public._t_rerun_before) || ' After: ' || public._t_state()::text;
    -- The things that matter most, once more in plain words.
    assert (select enabled and line_stopped and key_id = 'rerun-key'
                   and service_user_id = '0e000000-0000-4000-8000-000000000002'
                   and webhook_url = 'https://example.test/rerun-hook'
            from public.logbook_import_config),
        'FAIL: (R) the second application reset the config row';
    assert (select count(*) from public.logbook_import_config) = 1,
        'FAIL: (R) the second application left other than one config row';
    assert (select sealed = 'a-sealed-login-that-must-survive' from public.logbook_import_secrets
            where job_id = '0e000000-0000-4000-8000-0000000000a3'),
        'FAIL: (R) the second application lost or changed a waiting sealed login';
    assert (select imported from public.ascents where id = '0e000000-0000-4000-8000-0000000000c1')
       and not (select imported from public.ascents where id = '0e000000-0000-4000-8000-0000000000c2'),
        'FAIL: (R) the second application changed the mark on a climb';
    raise notice 'PASS: (R) applying 0021 a second time, on a database in use, changed no row: the switch, the config, the invite, the requests, the sealed login, the waiting climb and the logbook are as they were';
end $$;

-- That database is cleared the way an account goes: its rows follow it (D checks each table).
delete from auth.users
where id in ('0e000000-0000-4000-8000-000000000001', '0e000000-0000-4000-8000-000000000002');
update public.logbook_import_config
   set enabled = false, line_stopped = false, stop_reason = null, service_user_id = null,
       webhook_url = '', last_sweep_at = null, stale_ping_at = null, key_id = '';
drop table public._t_rerun_before;
do $$
begin
    assert public._t_state() - 'config'
           = '{"access": [], "jobs": [], "secrets": [], "waiting": [], "ascents": [], "profiles": []}'::jsonb,
        'FAIL: rows of the between-runs seed outlived their accounts: ' || public._t_state()::text;
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- Helpers for the scenarios. Test-only, made here as the superuser (the table owner).

-- A sealed login of the length the request accepts: 684 characters, the base64 of 512 bytes.
create function public._t_sealed(p_len int default 684) returns text
    language sql immutable
as $f$ select rpad('', p_len - 1, 'U2VhbGVk') || '=' $f$;

-- An account with a profile and, unless told otherwise, an invite.
create function public._t_person(p_invited boolean default true) returns uuid
    language plpgsql
as $f$
declare v_id uuid := gen_random_uuid();
begin
    insert into auth.users (id) values (v_id);
    insert into public.profiles (id, display_name) values (v_id, 'Person ' || left(v_id::text, 8));
    if p_invited then
        insert into public.logbook_import_access (user_id) values (v_id);
    end if;
    return v_id;
end $f$;

-- _t_as(account, statement): runs one statement as that signed-in account (role
-- `authenticated`) and hands back its one jsonb value. A null account is a signed-in role with
-- no user id.
create function public._t_as(p_uid uuid, p_sql text) returns jsonb
    language plpgsql
as $f$
declare v jsonb;
begin
    perform set_config('test.uid', coalesce(p_uid::text, ''), true);
    set local role authenticated;
    execute p_sql into v;
    reset role;
    perform set_config('test.uid', '', true);
    return v;
end $f$;

create function public._t_overview(p_uid uuid) returns jsonb
    language sql
as $f$ select public._t_as(p_uid, 'select public.logbook_import_overview()') $f$;

create function public._t_request(p_uid uuid, p_job uuid, p_key text default 'key-1',
                                  p_sealed text default public._t_sealed()) returns jsonb
    language sql
as $f$
    select public._t_as(p_uid, format('select public.request_logbook_import(%L, %L, %L)', p_job, p_key, p_sealed))
$f$;

create function public._t_cancel(p_uid uuid, p_job uuid) returns jsonb
    language sql
as $f$ select public._t_as(p_uid, format('select public.cancel_logbook_import(%L)', p_job)) $f$;

create function public._t_seen(p_uid uuid, p_job uuid) returns void
    language plpgsql
as $f$
begin
    perform set_config('test.uid', coalesce(p_uid::text, ''), true);
    set local role authenticated;
    perform public.logbook_import_mark_seen(p_job);
    reset role;
    perform set_config('test.uid', '', true);
end $f$;

-- The import switched on as the owner would have it: the switch, a sweep that just ran, and
-- the key id the tests seal under.
create function public._t_switch_on() returns void
    language sql
as $f$
    update public.logbook_import_config set enabled = true, last_sweep_at = now(), key_id = 'key-1';
$f$;

-- A request row made by hand, as the owner: for the endings and the ages a test cannot wait
-- for. Ages count back from now(). A waiting request gets a sealed login beside it unless told
-- otherwise.
create function public._t_job(
    p_uid          uuid,
    p_status       text,
    p_created_ago  interval default '0',
    p_code         text     default null,
    p_finished_ago interval default null,   -- an ended request: when it ended (default: when it was made)
    p_beat_ago     interval default '0',    -- a running request: its last sign of life
    p_seen         boolean  default false,
    p_login        boolean  default null,
    p_counts       jsonb    default null
) returns uuid
    language plpgsql
as $f$
declare
    v_id uuid := gen_random_uuid();
begin
    insert into public.logbook_import_jobs
        (id, user_id, status, stage, code, counts, created_at, claimed_at, heartbeat_at, finished_at, seen)
    values
        (v_id, p_uid, p_status,
         case when p_status = 'running' then 'signing_in' end,
         p_code, p_counts,
         now() - p_created_ago,
         case when p_status in ('running', 'succeeded', 'failed') then now() - p_created_ago end,
         case when p_status = 'running' then now() - p_beat_ago
              when p_status in ('succeeded', 'failed') then now() - coalesce(p_finished_ago, p_created_ago) end,
         case when p_status not in ('queued', 'running') then now() - coalesce(p_finished_ago, p_created_ago) end,
         p_seen);
    if coalesce(p_login, p_status = 'queued') then
        insert into public.logbook_import_secrets (job_id, key_id, sealed, created_at)
        values (v_id, 'key-1', public._t_sealed(), now() - p_created_ago);
    end if;
    return v_id;
end $f$;

-- What the overview says to an account the import knows nothing about.
create function public._t_empty_overview() returns jsonb
    language sql immutable
as $f$
    select '{"available": false, "open_job": null, "latest_ending": null, "paused_until": null,
             "too_many_until": null, "imported_count": 0, "waiting_count": 0, "past_imports": [],
             "unseen": null}'::jsonb
$f$;

-- A request as the overview shows it, built here from the row (as the owner sees it), so that
-- the overview's own shape is compared with something written down in this file.
create function public._t_job_json(p_job uuid) returns jsonb
    language sql
as $f$
    select jsonb_build_object(
        'id', j.id, 'status', j.status, 'stage', j.stage, 'code', j.code, 'counts', j.counts,
        'created_at', j.created_at, 'finished_at', j.finished_at, 'removed_at', j.removed_at, 'seen', j.seen)
    from public.logbook_import_jobs j where j.id = p_job
$f$;

-- The end of a scenario: no sealed login may exist for a request that is not waiting. Then the
-- tables are cleared and the config row is put back as the migration made it.
create function public._t_end(p_scenario text) returns void
    language plpgsql
as $f$
declare v_stray int;
begin
    select count(*) into v_stray
    from public.logbook_import_secrets s
    left join public.logbook_import_jobs j on j.id = s.job_id
    where j.status is distinct from 'queued';
    if v_stray > 0 then
        raise exception 'FAIL: after scenario %, % sealed login(s) exist for a request that is not waiting',
            p_scenario, v_stray;
    end if;
    delete from public.logbook_import_jobs;      -- the sealed logins go with their requests
    delete from public.logbook_import_waiting;
    delete from public.logbook_import_access;
    delete from public.ascents;
    delete from net._test_calls;
    update public.logbook_import_config
       set enabled = false, line_stopped = false, stop_reason = null, service_user_id = null,
           webhook_url = '', last_sweep_at = null, stale_ping_at = null, key_id = '';
end $f$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (S) Shape, defaults, checks and foreign keys
do $$
declare v_diff text;
begin
    with expected(tbl, col, typ, required) as (values
        ('logbook_import_config', 'id', 'boolean', true),
        ('logbook_import_config', 'enabled', 'boolean', true),
        ('logbook_import_config', 'line_stopped', 'boolean', true),
        ('logbook_import_config', 'stop_reason', 'text', false),
        ('logbook_import_config', 'service_user_id', 'uuid', false),
        ('logbook_import_config', 'webhook_url', 'text', true),
        ('logbook_import_config', 'last_sweep_at', 'timestamp with time zone', false),
        ('logbook_import_config', 'stale_ping_at', 'timestamp with time zone', false),
        ('logbook_import_config', 'key_id', 'text', true),
        ('logbook_import_access', 'user_id', 'uuid', true),
        ('logbook_import_access', 'created_at', 'timestamp with time zone', true),
        ('logbook_import_jobs', 'id', 'uuid', true),
        ('logbook_import_jobs', 'user_id', 'uuid', true),
        ('logbook_import_jobs', 'status', 'text', true),
        ('logbook_import_jobs', 'stage', 'text', false),
        ('logbook_import_jobs', 'code', 'text', false),
        ('logbook_import_jobs', 'counts', 'jsonb', false),
        ('logbook_import_jobs', 'created_at', 'timestamp with time zone', true),
        ('logbook_import_jobs', 'claimed_at', 'timestamp with time zone', false),
        ('logbook_import_jobs', 'heartbeat_at', 'timestamp with time zone', false),
        ('logbook_import_jobs', 'finished_at', 'timestamp with time zone', false),
        ('logbook_import_jobs', 'removed_at', 'timestamp with time zone', false),
        ('logbook_import_jobs', 'seen', 'boolean', true),
        ('logbook_import_secrets', 'job_id', 'uuid', true),
        ('logbook_import_secrets', 'key_id', 'text', true),
        ('logbook_import_secrets', 'sealed', 'text', true),
        ('logbook_import_secrets', 'created_at', 'timestamp with time zone', true),
        ('logbook_import_waiting', 'id', 'uuid', true),
        ('logbook_import_waiting', 'user_id', 'uuid', true),
        ('logbook_import_waiting', 'source_catalog_id', 'text', false),
        ('logbook_import_waiting', 'layout_id', 'integer', true),
        ('logbook_import_waiting', 'angle', 'integer', true),
        ('logbook_import_waiting', 'hold_key', 'text', true),
        ('logbook_import_waiting', 'problem_name', 'text', true),
        ('logbook_import_waiting', 'foot_rule', 'text', false),
        ('logbook_import_waiting', 'day_start', 'timestamp with time zone', false),
        ('logbook_import_waiting', 'climb', 'jsonb', true),
        ('logbook_import_waiting', 'created_at', 'timestamp with time zone', true)
    ),
    actual as (
        select c.relname::text as tbl, a.attname::text as col,
               format_type(a.atttypid, a.atttypmod) as typ, a.attnotnull as required
        from pg_attribute a
        join pg_class c on c.oid = a.attrelid
        where c.relnamespace = 'public'::regnamespace
          and c.relname like 'logbook\_import\_%' and c.relkind = 'r'
          and a.attnum > 0 and not a.attisdropped
    ),
    diff as (
        (select 'missing or different: ' as what, e.* from (select * from expected except select * from actual) e)
        union all
        (select 'not in the contract: ', x.* from (select * from actual except select * from expected) x)
    )
    select string_agg(what || tbl || '.' || col || ' ' || typ || case when required then ' not null' else '' end, '; ')
    into v_diff from diff;
    assert v_diff is null, 'FAIL: (S) the tables differ from the contract. ' || v_diff;

    -- The mark on a climb: a column of ascents, false unless an import sets it.
    assert (select format_type(a.atttypid, a.atttypmod) = 'boolean' and a.attnotnull
                   and pg_get_expr(d.adbin, d.adrelid) = 'false'
            from pg_attribute a
            join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
            where a.attrelid = 'public.ascents'::regclass and a.attname = 'imported'),
        'FAIL: (S) ascents.imported is not a boolean, not null, default false';
    raise notice 'PASS: (S) the five tables have exactly the contract''s columns, types and nullability; ascents.imported is boolean not null default false';
end $$;

do $$
declare v_diff text; n int;
begin
    -- Defaults. What a column is when nobody sets it is part of the contract: the switch is off.
    with expected(tbl, col, def) as (values
        ('logbook_import_config', 'id', 'true'),
        ('logbook_import_config', 'enabled', 'false'),
        ('logbook_import_config', 'line_stopped', 'false'),
        ('logbook_import_config', 'webhook_url', '''''::text'),
        ('logbook_import_config', 'key_id', '''''::text'),
        ('logbook_import_access', 'created_at', 'now()'),
        ('logbook_import_jobs', 'status', '''queued''::text'),
        ('logbook_import_jobs', 'created_at', 'now()'),
        ('logbook_import_jobs', 'seen', 'false'),
        ('logbook_import_secrets', 'created_at', 'now()'),
        ('logbook_import_waiting', 'problem_name', '''''::text'),
        ('logbook_import_waiting', 'created_at', 'now()')
    ),
    actual as (
        select c.relname::text as tbl, a.attname::text as col, pg_get_expr(d.adbin, d.adrelid) as def
        from pg_attrdef d
        join pg_attribute a on a.attrelid = d.adrelid and a.attnum = d.adnum
        join pg_class c on c.oid = d.adrelid
        where c.relnamespace = 'public'::regnamespace and c.relname like 'logbook\_import\_%' and c.relkind = 'r'
    ),
    diff as (
        (select 'missing or different: ' as what, e.* from (select * from expected except select * from actual) e)
        union all
        (select 'not in the contract: ', x.* from (select * from actual except select * from expected) x)
    )
    select string_agg(what || tbl || '.' || col || ' default ' || def, '; ') into v_diff from diff;
    assert v_diff is null, 'FAIL: (S) the column defaults differ from the contract. ' || v_diff;

    -- One config row, and no second one possible.
    select count(*) into n from public.logbook_import_config;
    assert n = 1, 'FAIL: (S) expected exactly one config row, got ' || n;
    begin
        insert into public.logbook_import_config (id) values (true);
        raise exception 'FAIL: (S) a second config row was accepted';
    exception when unique_violation then null;
    end;
    begin
        insert into public.logbook_import_config (id) values (false);
        raise exception 'FAIL: (S) a config row with id false was accepted';
    exception when check_violation then null;
    end;
    raise notice 'PASS: (S) column defaults (the switch off, the line open, nothing filled in); one config row and no second row possible';
end $$;

do $$
declare
    a uuid := public._t_person();
    v_fks text[];
begin
    -- A request's status and stage are one of the fixed lists.
    begin
        insert into public.logbook_import_jobs (id, user_id, status) values (gen_random_uuid(), a, 'paused');
        raise exception 'FAIL: (S) a request with an unknown status was accepted';
    exception when check_violation then null;
    end;
    begin
        insert into public.logbook_import_jobs (id, user_id, status, stage)
        values (gen_random_uuid(), a, 'running', 'thinking');
        raise exception 'FAIL: (S) a request with an unknown stage was accepted';
    exception when check_violation then null;
    end;
    -- Each of the six statuses and three stages is accepted (ended ones, so the index below is not in the way).
    insert into public.logbook_import_jobs (id, user_id, status)
    select gen_random_uuid(), a, s from unnest(array['succeeded', 'failed', 'canceled', 'expired']) as s;
    insert into public.logbook_import_jobs (id, user_id, status) values (gen_random_uuid(), a, 'queued');
    delete from public.logbook_import_jobs where user_id = a and status = 'queued';
    insert into public.logbook_import_jobs (id, user_id, status, stage) values (gen_random_uuid(), a, 'running', 'signing_in');
    update public.logbook_import_jobs set stage = 'reading' where user_id = a and status = 'running';
    update public.logbook_import_jobs set stage = 'saving' where user_id = a and status = 'running';

    -- One open request per person, by a unique index: a second waiting or running row is refused.
    begin
        insert into public.logbook_import_jobs (id, user_id, status) values (gen_random_uuid(), a, 'queued');
        raise exception 'FAIL: (S) a second open request for one person was accepted';
    exception when unique_violation then null;
    end;
    assert (select indexdef from pg_indexes where schemaname = 'public' and indexname = 'logbook_import_jobs_one_open')
           ~ 'UNIQUE INDEX .* \(user_id\) WHERE \(status = ANY \(ARRAY\[''queued''::text, ''running''::text\]\)\)',
        'FAIL: (S) the one-open index is not unique over user_id where the request is waiting or running: '
        || coalesce((select indexdef from pg_indexes where indexname = 'logbook_import_jobs_one_open'), '<none>');

    -- Foreign keys: every table goes with its account (ON DELETE CASCADE), the invite hangs on
    -- the profile, and the service's account is a plain id with no foreign key at all.
    select array_agg(conrelid::regclass::text || '.' || (select attname from pg_attribute
                                                         where attrelid = conrelid and attnum = conkey[1])
                     || ' -> ' || confrelid::regclass::text || ' ' || confdeltype::text
                     order by conrelid::regclass::text)
    into v_fks
    from pg_constraint
    where contype = 'f'
      and conrelid in ('public.logbook_import_config'::regclass, 'public.logbook_import_access'::regclass,
                       'public.logbook_import_jobs'::regclass, 'public.logbook_import_secrets'::regclass,
                       'public.logbook_import_waiting'::regclass);
    assert v_fks = array['logbook_import_access.user_id -> profiles c',
                         'logbook_import_jobs.user_id -> auth.users c',
                         'logbook_import_secrets.job_id -> logbook_import_jobs c',
                         'logbook_import_waiting.user_id -> auth.users c'],
        'FAIL: (S) the foreign keys are not the four cascading ones of the contract: ' || coalesce(v_fks::text, '<none>');

    -- request_logbook_import() tells three collisions apart by the name of what was violated,
    -- so these three names are part of the contract too.
    assert exists (select 1 from pg_constraint where conname = 'logbook_import_jobs_pkey' and contype = 'p'
                   and conrelid = 'public.logbook_import_jobs'::regclass)
       and exists (select 1 from pg_constraint where conname = 'logbook_import_jobs_user_id_fkey' and contype = 'f'
                   and conrelid = 'public.logbook_import_jobs'::regclass)
       and to_regclass('public.logbook_import_jobs_one_open') is not null,
        'FAIL: (S) the primary key, the account foreign key or the one-open index of logbook_import_jobs does not have the name the request function matches on';
    raise notice 'PASS: (S) status and stage are checked; one open request per person by a unique index; four cascading foreign keys and none on the service''s account';
    perform public._t_end('S');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (P) Privileges
-- (P1) Read from the catalog: the only client privilege on the five tables is SELECT on the
-- request rows for a signed-in person. Nothing for anon, nothing for PUBLIC, nothing by column.
do $$
declare r text; t text; p text; v_want boolean;
begin
    foreach r in array array['anon', 'authenticated', 'public'] loop
        foreach t in array array['logbook_import_config', 'logbook_import_access', 'logbook_import_jobs',
                                 'logbook_import_secrets', 'logbook_import_waiting'] loop
            foreach p in array array['select', 'insert', 'update', 'delete', 'truncate', 'references', 'trigger'] loop
                v_want := (t = 'logbook_import_jobs' and p = 'select' and r = 'authenticated');
                assert has_table_privilege(r, 'public.' || t, p) = v_want,
                    format('FAIL: (P1) %s %s %s on %s', r, case when v_want then 'lacks' else 'has' end, p, t);
            end loop;
            foreach p in array array['select', 'insert', 'update', 'references'] loop
                v_want := (t = 'logbook_import_jobs' and p = 'select' and r = 'authenticated');
                assert has_any_column_privilege(r, 'public.' || t, p) = v_want,
                    format('FAIL: (P1) %s %s a column-level %s on %s', r, case when v_want then 'lacks' else 'has' end, p, t);
            end loop;
        end loop;
    end loop;
    -- The migration hands the service role nothing either. That role has no default grants in
    -- this harness (stub_default_privileges.sql), so anything it held here would be a GRANT
    -- written in the migration. Nothing in the import uses that role.
    foreach t in array array['logbook_import_config', 'logbook_import_access', 'logbook_import_jobs',
                             'logbook_import_secrets', 'logbook_import_waiting'] loop
        foreach p in array array['select', 'insert', 'update', 'delete', 'truncate', 'references', 'trigger'] loop
            assert not has_table_privilege('service_role', 'public.' || t, p),
                format('FAIL: (P1) the migration grants the service role %s on %s', p, t);
        end loop;
    end loop;
    raise notice 'PASS: (P1) the only client privilege on the five tables is SELECT on logbook_import_jobs for authenticated; the migration grants the service role nothing';
end $$;

-- Row level security is on for all five, and the one policy is a person's read of their own
-- request rows.
do $$
declare n int;
begin
    select count(*) into n from pg_class
    where oid in ('public.logbook_import_config'::regclass, 'public.logbook_import_access'::regclass,
                  'public.logbook_import_jobs'::regclass, 'public.logbook_import_secrets'::regclass,
                  'public.logbook_import_waiting'::regclass)
      and relrowsecurity;
    assert n = 5, 'FAIL: (P1) row level security is on for ' || n || ' of the 5 tables';
    select count(*) into n from pg_policies where schemaname = 'public' and tablename like 'logbook\_import\_%';
    assert n = 1, 'FAIL: (P1) expected exactly one policy across the five tables, got ' || n;
    assert (select tablename = 'logbook_import_jobs' and cmd = 'SELECT' and permissive = 'PERMISSIVE'
                   and roles::text[] = array['authenticated'] and qual = '(user_id = auth.uid())'
            from pg_policies where schemaname = 'public' and tablename like 'logbook\_import\_%'),
        'FAIL: (P1) the one policy is not "a signed-in person selects rows where user_id = auth.uid()" on logbook_import_jobs';
    raise notice 'PASS: (P1) RLS is on for all five tables; the one policy lets a signed-in person select their own request rows';
end $$;

-- (P2) By doing it. A is invited and has a waiting request with its sealed login and a waiting
-- climb, so every statement below has a row of the caller's own to reach for. Each must be
-- stopped by the TABLE PRIVILEGE ("permission denied for table …"), which is the migration's
-- REVOKE at work. An RLS refusal has the same SQLSTATE and another message, and would mean the
-- revoke is missing.
do $$
declare
    a uuid := public._t_person();
    v_job uuid;
    r text; v_sql text; v_msg text; v_table text; v_before jsonb;
    v_statements text[];
begin
    v_job := public._t_job(a, 'queued');
    insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, climb)
    values (gen_random_uuid(), a, 7, 40, repeat('0', 64), '{"kind": "send"}');
    v_before := public._t_state();

    v_statements := array[
        $q$select count(*) from public.logbook_import_config$q$,
        $q$select enabled, service_user_id, webhook_url, key_id from public.logbook_import_config$q$,
        $q$insert into public.logbook_import_config (id) values (true)$q$,
        $q$update public.logbook_import_config set enabled = true$q$,
        $q$delete from public.logbook_import_config$q$,
        $q$select count(*) from public.logbook_import_access$q$,
        $q$insert into public.logbook_import_access (user_id) values (auth.uid())$q$,
        $q$update public.logbook_import_access set created_at = now()$q$,
        $q$delete from public.logbook_import_access$q$,
        $q$select count(*) from public.logbook_import_secrets$q$,
        $q$select sealed from public.logbook_import_secrets$q$,
        format($q$insert into public.logbook_import_secrets (job_id, key_id, sealed) values (%L, 'key-1', 'x')$q$, v_job),
        $q$update public.logbook_import_secrets set sealed = 'x'$q$,
        $q$delete from public.logbook_import_secrets$q$,
        $q$select count(*) from public.logbook_import_waiting$q$,
        format($q$insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, climb)
                  values (gen_random_uuid(), %L, 7, 40, 'x', '{}')$q$, a),
        $q$update public.logbook_import_waiting set problem_name = 'x'$q$,
        $q$delete from public.logbook_import_waiting$q$,
        format($q$insert into public.logbook_import_jobs (id, user_id) values (gen_random_uuid(), %L)$q$, a),
        $q$update public.logbook_import_jobs set status = 'succeeded'$q$,
        $q$update public.logbook_import_jobs set seen = true$q$,
        $q$update public.logbook_import_jobs set removed_at = now()$q$,
        $q$delete from public.logbook_import_jobs$q$,
        $q$truncate public.logbook_import_jobs cascade$q$,
        $q$truncate public.logbook_import_secrets$q$
    ];
    foreach r in array array['anon', 'authenticated'] loop
        foreach v_sql in array v_statements || case when r = 'anon'
                then array[$q$select count(*) from public.logbook_import_jobs$q$] else '{}'::text[] end
        loop
            v_table := substring(v_sql from 'public\.(\w+)');
            perform set_config('test.uid', case when r = 'authenticated' then a::text else '' end, true);
            execute format('set local role %I', r);
            begin
                execute v_sql;
                raise exception 'FAIL: (P2) % was allowed to run: %', r, v_sql;
            exception when insufficient_privilege then
                get stacked diagnostics v_msg = message_text;
            end;
            reset role;
            assert v_msg = 'permission denied for table ' || v_table,
                format('FAIL: (P2) %s was stopped by something other than the table privilege (%s): %s', r, v_msg, v_sql);
        end loop;
    end loop;
    perform set_config('test.uid', '', true);

    assert public._t_state() = v_before, 'FAIL: (P2) a denied client statement changed something';
    raise notice 'PASS: (P2) anon is denied every statement on the five tables, and a signed-in person every statement but a read of the request rows, by the table privilege; nothing changed';
    perform public._t_end('P2');
end $$;

-- A signed-in person reads their own request rows, every column, and nobody else's.
do $$
declare
    a uuid := public._t_person();
    b uuid := public._t_person();
    v_job_a uuid; v_job_b uuid; n int; r public.logbook_import_jobs;
begin
    v_job_a := public._t_job(a, 'queued');
    v_job_b := public._t_job(b, 'succeeded', '2 hours', p_counts => '{"added": 1}');
    perform set_config('test.uid', a::text, true);
    set local role authenticated;
    select count(*) into n from public.logbook_import_jobs;
    select * into r from public.logbook_import_jobs where id = v_job_a;
    reset role;
    assert n = 1 and r.id = v_job_a and r.user_id = a and r.status = 'queued',
        'FAIL: (P2) a signed-in person does not read exactly their own request rows (' || n || ')';
    perform set_config('test.uid', a::text, true);
    set local role authenticated;
    select count(*) into n from public.logbook_import_jobs where id = v_job_b or user_id = b;
    reset role;
    assert n = 0, 'FAIL: (P2) a signed-in person reads another account''s request row';
    perform set_config('test.uid', '', true);
    raise notice 'PASS: (P2) a signed-in person selects their own request rows and no other account''s';
    perform public._t_end('P2 read');
end $$;

-- (P3) Who may execute what, read from the catalog.
do $$
declare f text;
begin
    -- The four functions for a signed-in person: not PUBLIC, not anon.
    foreach f in array array[
        'public.logbook_import_overview()',
        'public.request_logbook_import(uuid, text, text)',
        'public.cancel_logbook_import(uuid)',
        'public.logbook_import_mark_seen(uuid)'
    ] loop
        assert not has_function_privilege('public', f, 'execute'), 'FAIL: (P3) PUBLIC can execute ' || f;
        assert not has_function_privilege('anon', f, 'execute'), 'FAIL: (P3) anon can execute ' || f;
        assert has_function_privilege('authenticated', f, 'execute'), 'FAIL: (P3) authenticated cannot execute ' || f;
        -- definer rights with the search path pinned to nothing
        assert (select p.prosecdef and p.proconfig = array['search_path=""'] and p.provolatile = 'v'
                from pg_proc p where p.oid = f::regprocedure),
            'FAIL: (P3) ' || f || ' is not a volatile SECURITY DEFINER function with search_path = ''''';
    end loop;
    assert (select prorettype = 'jsonb'::regtype from pg_proc where oid = 'public.logbook_import_overview()'::regprocedure)
       and (select prorettype = 'jsonb'::regtype from pg_proc where oid = 'public.request_logbook_import(uuid, text, text)'::regprocedure)
       and (select prorettype = 'jsonb'::regtype from pg_proc where oid = 'public.cancel_logbook_import(uuid)'::regprocedure)
       and (select prorettype = 'void'::regtype from pg_proc where oid = 'public.logbook_import_mark_seen(uuid)'::regprocedure),
        'FAIL: (P3) a function for a signed-in person does not return what the contract says';
    -- The API passes arguments by name, so the names are part of the contract.
    assert pg_get_function_identity_arguments('public.request_logbook_import(uuid, text, text)'::regprocedure)
           = 'p_job_id uuid, p_key_id text, p_sealed text'
       and pg_get_function_identity_arguments('public.cancel_logbook_import(uuid)'::regprocedure) = 'p_job_id uuid'
       and pg_get_function_identity_arguments('public.logbook_import_mark_seen(uuid)'::regprocedure) = 'p_job_id uuid',
        'FAIL: (P3) the argument names differ from the contract';

    -- The private helpers: no client role, and no rights of their own (they run as whoever
    -- calls them, which is one of the functions above or the owner).
    foreach f in array array[
        'public.logbook_import_lock_person(uuid)',
        'public.logbook_import_ping_owner(text)',
        'public.logbook_import_is_on()',
        'public.logbook_import_tidy()',
        'public.logbook_import_limits(uuid)',
        'public.logbook_import_job_json(public.logbook_import_jobs)'
    ] loop
        assert not has_function_privilege('public', f, 'execute')
           and not has_function_privilege('anon', f, 'execute')
           and not has_function_privilege('authenticated', f, 'execute'),
            'FAIL: (P3) a client role can execute the private helper ' || f;
        assert (select not p.prosecdef and p.proconfig = array['search_path=""']
                from pg_proc p where p.oid = f::regprocedure),
            'FAIL: (P3) the private helper ' || f || ' is SECURITY DEFINER or has no pinned search path';
    end loop;

    -- Exactly these ten, each name with one signature. A function added to this file must be
    -- added here, with its privileges stated above.
    assert (select array_agg(proname::text order by proname) from pg_proc
            where pronamespace = 'public'::regnamespace
              and proname ~ '^(logbook_import_|request_logbook_import|cancel_logbook_import)')
           = array['cancel_logbook_import', 'logbook_import_is_on', 'logbook_import_job_json',
                   'logbook_import_limits', 'logbook_import_lock_person', 'logbook_import_mark_seen',
                   'logbook_import_overview', 'logbook_import_ping_owner', 'logbook_import_tidy',
                   'request_logbook_import'],
        'FAIL: (P3) the import''s functions are not exactly the ten of the contract, each with one signature: '
        || (select array_agg(proname::text order by proname)::text from pg_proc
            where pronamespace = 'public'::regnamespace
              and proname ~ '^(logbook_import_|request_logbook_import|cancel_logbook_import)');
    raise notice 'PASS: (P3) PUBLIC and anon execute none of the import''s functions; authenticated executes the four meant for a person and none of the six private helpers; ten functions, one signature each';
end $$;

-- (P4) The same, by doing it.
create role logbook_import_no_grants nologin;
do $$
declare r text; v_sql text; v_msg text; v_fn text; v_before jsonb := public._t_state();
begin
    -- A signed-out caller, and a role that has only what PUBLIC has, are refused all four at the grant.
    foreach r in array array['anon', 'logbook_import_no_grants'] loop
        foreach v_sql in array array[
            $q$select public.logbook_import_overview()$q$,
            $q$select public.request_logbook_import(gen_random_uuid(), 'key-1', 'x')$q$,
            $q$select public.cancel_logbook_import(gen_random_uuid())$q$,
            $q$select public.logbook_import_mark_seen(gen_random_uuid())$q$
        ] loop
            v_fn := substring(v_sql from 'public\.(\w+)');
            execute format('set local role %I', r);
            begin
                execute v_sql;
                raise exception 'FAIL: (P4) % executed %', r, v_fn;
            exception when insufficient_privilege then
                get stacked diagnostics v_msg = message_text;
            end;
            reset role;
            assert v_msg = 'permission denied for function ' || v_fn,
                format('FAIL: (P4) %s was refused %s by something other than the grant: %s', r, v_fn, v_msg);
        end loop;
    end loop;

    -- No client role runs a private helper.
    foreach r in array array['anon', 'authenticated', 'logbook_import_no_grants'] loop
        foreach v_sql in array array[
            $q$select public.logbook_import_lock_person(gen_random_uuid())$q$,
            $q$select public.logbook_import_ping_owner('sweep_stale')$q$,
            $q$select public.logbook_import_is_on()$q$,
            $q$select public.logbook_import_tidy()$q$,
            $q$select public.logbook_import_limits(gen_random_uuid())$q$,
            $q$select public.logbook_import_job_json(null)$q$
        ] loop
            v_fn := substring(v_sql from 'public\.(\w+)');
            perform set_config('test.uid', gen_random_uuid()::text, true);
            execute format('set local role %I', r);
            begin
                execute v_sql;
                raise exception 'FAIL: (P4) % executed the private helper %', r, v_fn;
            exception when insufficient_privilege then
                get stacked diagnostics v_msg = message_text;
            end;
            reset role;
            assert v_msg = 'permission denied for function ' || v_fn,
                format('FAIL: (P4) %s was refused %s by something other than the grant: %s', r, v_fn, v_msg);
        end loop;
    end loop;
    perform set_config('test.uid', '', true);
    assert public._t_state() = v_before, 'FAIL: (P4) a refused call changed something';
    raise notice 'PASS: (P4) anon and a role with only PUBLIC''s rights are refused the four functions at the grant; every client role is refused the six private helpers';
end $$;

-- (P5) The second layers. Handed back for the length of one transaction, which is then rolled
-- back: every table privilege, and EXECUTE on the helpers that read or write a table.
--   • Row level security still shows a client nothing in the four locked tables and takes no
--     write in any of the five. The request rows show the caller's own and nobody else's.
--   • The helpers have no rights of their own, so with EXECUTE alone they reach no table.
begin;
grant all on table public.logbook_import_config, public.logbook_import_access, public.logbook_import_jobs,
                   public.logbook_import_secrets, public.logbook_import_waiting
    to anon, authenticated;
grant execute on function public.logbook_import_tidy(), public.logbook_import_is_on(),
                          public.logbook_import_ping_owner(text), public.logbook_import_limits(uuid)
    to anon, authenticated;
do $$
declare
    a uuid := public._t_person();
    b uuid := public._t_person();
    v_job_a uuid; v_job_b uuid; r text; t text; n int; v_sql text; v_msg text; v_before jsonb;
begin
    update public.logbook_import_config set webhook_url = 'https://example.test/hook';
    v_job_a := public._t_job(a, 'queued');
    v_job_b := public._t_job(b, 'queued');
    insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, climb)
    values (gen_random_uuid(), a, 7, 40, repeat('0', 64), '{"kind": "send"}');
    v_before := public._t_state();

    foreach r in array array['anon', 'authenticated'] loop
        perform set_config('test.uid', case when r = 'authenticated' then a::text else '' end, true);
        -- Nothing to see in the four locked tables, the caller's own rows included.
        foreach t in array array['logbook_import_config', 'logbook_import_access',
                                 'logbook_import_secrets', 'logbook_import_waiting'] loop
            execute format('set local role %I', r);
            execute format('select count(*) from public.%I', t) into n;
            reset role;
            assert n = 0, format('FAIL: (P5) with the table privilege handed back, %s sees %s row(s) of %s', r, n, t);
        end loop;
        -- The request rows: the caller's own for a signed-in person, none for anon.
        execute format('set local role %I', r);
        select count(*) into n from public.logbook_import_jobs;
        reset role;
        assert n = case when r = 'authenticated' then 1 else 0 end,
            format('FAIL: (P5) with the table privilege handed back, %s sees %s request row(s)', r, n);

        -- No insert passes: there is no policy to pass it.
        foreach v_sql in array array[
            format($q$insert into public.logbook_import_access (user_id) values (%L)$q$, a),
            format($q$insert into public.logbook_import_jobs (id, user_id, status) values (gen_random_uuid(), %L, 'succeeded')$q$, a),
            format($q$insert into public.logbook_import_secrets (job_id, key_id, sealed) values (%L, 'key-1', 'x')$q$, v_job_a),
            format($q$insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, climb)
                      values (gen_random_uuid(), %L, 7, 40, 'x', '{}')$q$, a),
            $q$insert into public.logbook_import_config (id) values (true)$q$
        ] loop
            execute format('set local role %I', r);
            begin
                execute v_sql;
                raise exception 'FAIL: (P5) with the table privilege handed back, % inserted: %', r, v_sql;
            exception when insufficient_privilege then
                get stacked diagnostics v_msg = message_text;
            end;
            reset role;
            assert v_msg like 'new row violates row-level security policy for table %',
                format('FAIL: (P5) %s was stopped by something other than row level security (%s): %s', r, v_msg, v_sql);
        end loop;

        -- No update and no delete touches a row.
        foreach v_sql in array array[
            $q$update public.logbook_import_config set enabled = true$q$,
            $q$delete from public.logbook_import_config$q$,
            $q$update public.logbook_import_access set created_at = now() - interval '1 day'$q$,
            $q$delete from public.logbook_import_access$q$,
            $q$update public.logbook_import_jobs set status = 'succeeded', seen = true$q$,
            $q$delete from public.logbook_import_jobs$q$,
            $q$update public.logbook_import_secrets set sealed = 'x'$q$,
            $q$delete from public.logbook_import_secrets$q$,
            $q$update public.logbook_import_waiting set problem_name = 'x'$q$,
            $q$delete from public.logbook_import_waiting$q$
        ] loop
            execute format('set local role %I', r);
            execute v_sql;
            get diagnostics n = row_count;
            reset role;
            assert n = 0, format('FAIL: (P5) with the table privilege handed back, %s changed %s row(s): %s', r, n, v_sql);
        end loop;

        -- The helpers, with EXECUTE handed back, run as the caller and reach no table. (The
        -- table privileges are taken away again for this part: what is left is EXECUTE alone.)
        revoke all on table public.logbook_import_config, public.logbook_import_access, public.logbook_import_jobs,
                            public.logbook_import_secrets, public.logbook_import_waiting
            from anon, authenticated;
        foreach v_sql in array array[
            $q$select public.logbook_import_tidy()$q$,
            $q$select public.logbook_import_is_on()$q$,
            $q$select public.logbook_import_ping_owner('sweep_stale')$q$,
            format($q$select public.logbook_import_limits(%L)$q$, a)
        ] loop
            execute format('set local role %I', r);
            begin
                execute v_sql;
                raise exception 'FAIL: (P5) with EXECUTE handed back, % ran %', r, v_sql;
            exception when insufficient_privilege then
                get stacked diagnostics v_msg = message_text;
            end;
            reset role;
            assert v_msg like 'permission denied for table logbook_import_%',
                format('FAIL: (P5) %s was stopped by something other than the table privilege (%s): %s', r, v_msg, v_sql);
        end loop;
        grant all on table public.logbook_import_config, public.logbook_import_access, public.logbook_import_jobs,
                           public.logbook_import_secrets, public.logbook_import_waiting
            to anon, authenticated;
    end loop;
    perform set_config('test.uid', '', true);

    assert public._t_state() = v_before, 'FAIL: (P5) something changed with the privileges handed back';
    assert (select count(*) from net._test_calls) = 0, 'FAIL: (P5) a client role made the owner ping fire';
    raise notice 'PASS: (P5) with every table privilege handed back, RLS shows a client nothing but a person''s own request rows and takes no write; with EXECUTE handed back, the helpers reach no table';
end $$;
rollback;

-- ─────────────────────────────────────────────────────────────────────────────
-- (N) The named safety properties

-- (N1) NO API ROLE CAN READ A SEALED LOGIN. Not a signed-out caller, not another account, not
-- the person it belongs to, not the import service's own account. And nothing a function of
-- this file answers ever carries one.
do $$
declare
    a   uuid := public._t_person();
    b   uuid := public._t_person();
    svc uuid := public._t_person(false);
    v_job uuid := gen_random_uuid();
    v_sealed constant text := rpad('', 683, 'TG9naW5PZkE') || '=';   -- A's, and unlike any other
    v_who text; v_uid uuid; v_sql text; v_msg text; v jsonb; v_said text := '';
begin
    perform public._t_switch_on();
    update public.logbook_import_config set service_user_id = svc;
    v := public._t_request(a, v_job, 'key-1', v_sealed);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (N1) setup: ' || v::text;
    assert (select sealed = v_sealed from public.logbook_import_secrets where job_id = v_job),
        'FAIL: (N1) setup: the sealed login was not stored as sent';

    foreach v_who in array array['anon', 'another account', 'its owner', 'the service account'] loop
        v_uid := case v_who when 'another account' then b when 'its owner' then a when 'the service account' then svc end;
        foreach v_sql in array array[
            $q$select sealed from public.logbook_import_secrets$q$,
            $q$select count(*) from public.logbook_import_secrets$q$,
            format($q$select key_id from public.logbook_import_secrets where job_id = %L$q$, v_job),
            $q$select s.sealed from public.logbook_import_jobs j join public.logbook_import_secrets s on s.job_id = j.id$q$
        ] loop
            perform set_config('test.uid', coalesce(v_uid::text, ''), true);
            execute format('set local role %I', case when v_who = 'anon' then 'anon' else 'authenticated' end);
            begin
                execute v_sql;
                raise exception 'FAIL: (N1) % read the sealed logins: %', v_who, v_sql;
            exception when insufficient_privilege then
                get stacked diagnostics v_msg = message_text;
            end;
            reset role;
            assert v_msg in ('permission denied for table logbook_import_secrets', 'permission denied for table logbook_import_jobs'),
                format('FAIL: (N1) %s was stopped by something other than a table privilege: %s', v_who, v_msg);
        end loop;
    end loop;
    perform set_config('test.uid', '', true);

    -- Everything the four functions answer, to the owner, to another account and to the
    -- service's account, and everything a person can read of their own request row.
    foreach v_uid in array array[a, b, svc] loop
        v_said := v_said || public._t_overview(v_uid)::text
                         || public._t_request(v_uid, v_job, 'key-1', v_sealed)::text   -- a retry, or another account using the id
                         || public._t_request(v_uid, gen_random_uuid())::text
                         || public._t_as(v_uid, 'select coalesce(jsonb_agg(to_jsonb(j)), ''[]''::jsonb) from public.logbook_import_jobs j')::text;
    end loop;
    v_said := v_said || public._t_cancel(b, v_job)::text || public._t_cancel(svc, v_job)::text
                     || public._t_cancel(a, v_job)::text || public._t_overview(a)::text;
    assert position(v_sealed in v_said) = 0 and position('TG9naW5PZkE' in v_said) = 0,
        'FAIL: (N1) an answer carried a sealed login: ' || v_said;
    assert not exists (select 1 from public.logbook_import_secrets where job_id = v_job),
        'FAIL: (N1) the cancel at the end left the sealed login behind';
    raise notice 'PASS: (N1) no API role can read a sealed login: anon, another account, its owner and the service account are all stopped at the table, and no function''s answer carries one';
    perform public._t_end('N1');
end $$;

-- (N2) NO ACCOUNT CAN READ OR CHANGE ANOTHER'S REQUEST, INVITE OR CLIMBS THROUGH ANY FUNCTION OF
-- THIS FILE. B is invited too, and tries each function with A's ids. A has a waiting request, an
-- ended one that A has not seen, an imported climb, a hand-logged climb and a waiting climb.
do $$
declare
    a uuid := public._t_person();
    b uuid := public._t_person();
    v_open uuid; v_ended uuid; v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();
    v_ended := public._t_job(a, 'failed', '3 hours', 'service_error');
    v_open  := public._t_job(a, 'queued', '1 hour');
    insert into public.ascents (id, user_id, date, source_catalog_id, sent, board_layout_id, imported)
    values (gen_random_uuid(), a, now(), 'prob-1', true, 7, true),
           (gen_random_uuid(), a, now(), 'prob-2', true, 7, false);
    insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, climb)
    values (gen_random_uuid(), a, 7, 40, repeat('0', 64), '{"kind": "send"}');
    v_before := public._t_state();

    -- B's overview is that of an invited account with nothing: none of A's request, endings or counts.
    v := public._t_overview(b);
    assert v = public._t_empty_overview() || '{"available": true}'::jsonb,
        'FAIL: (N2) another account''s overview shows something of the first account: ' || v::text;

    -- B cancels A's waiting request: the same answer as for an id that does not exist.
    v := public._t_cancel(b, v_open);
    assert v = '{"result": "not_waiting"}'::jsonb and v = public._t_cancel(b, gen_random_uuid()),
        'FAIL: (N2) cancelling another account''s request did not answer like an unknown id: ' || v::text;

    -- B marks A's ended request seen, and A's waiting one.
    perform public._t_seen(b, v_ended);
    perform public._t_seen(b, v_open);

    -- B sends a request under A's request ids. Refused, with the answer a malformed request
    -- gets: it does not say whose request the id belongs to. Nothing is written.
    v := public._t_request(b, v_open);
    assert v = '{"result": "update_app"}'::jsonb and v = public._t_request(b, gen_random_uuid(), 'not-the-key'),
        'FAIL: (N2) a request under another account''s waiting request id: ' || v::text;
    v := public._t_request(b, v_ended);
    assert v = '{"result": "update_app"}'::jsonb,
        'FAIL: (N2) a request under another account''s ended request id: ' || v::text;

    assert public._t_state() = v_before,
        'FAIL: (N2) a call by another account changed a row. Before: ' || v_before::text || ' After: ' || public._t_state()::text;

    -- And A still has all of it: the waiting request can be cancelled by A, and only then is it gone.
    v := public._t_cancel(a, v_open);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (N2) the owner could not cancel afterwards: ' || v::text;
    raise notice 'PASS: (N2) no account can read or change another''s request, invite or climbs through the overview, the request, the cancel or the seen mark; the answers say nothing about the other account';
    perform public._t_end('N2');
end $$;

-- (N3) A PERSON CANNOT SET THE INVITE. Not their own, not anyone's: no table privilege (P2), no
-- policy under it (P5), and no function of this file writes the table. C is signed in and not
-- invited, and tries everything there is.
do $$
declare
    c uuid := public._t_person(false);
    a uuid := public._t_person();
    v_sql text; v_msg text; v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();
    v_before := public._t_state();
    foreach v_sql in array array[
        format($q$insert into public.logbook_import_access (user_id) values (%L)$q$, c),
        $q$insert into public.logbook_import_access (user_id) values (auth.uid())$q$,
        format($q$update public.logbook_import_access set user_id = %L$q$, c),
        $q$delete from public.logbook_import_access$q$,
        $q$select count(*) from public.logbook_import_access$q$
    ] loop
        perform set_config('test.uid', c::text, true);
        set local role authenticated;
        begin
            execute v_sql;
            raise exception 'FAIL: (N3) a person ran: %', v_sql;
        exception when insufficient_privilege then
            get stacked diagnostics v_msg = message_text;
        end;
        reset role;
        assert v_msg = 'permission denied for table logbook_import_access', 'FAIL: (N3) unexpected refusal: ' || v_msg;
    end loop;
    perform set_config('test.uid', '', true);

    -- Every function, called by the person who is not invited: none of them invites.
    v := public._t_overview(c);
    v := public._t_request(c, gen_random_uuid());
    assert v = '{"result": "not_invited"}'::jsonb, 'FAIL: (N3) ' || v::text;
    v := public._t_cancel(c, gen_random_uuid());
    perform public._t_seen(c, gen_random_uuid());
    assert public._t_state() = v_before, 'FAIL: (N3) a person changed the invite list or something else';
    assert not exists (select 1 from public.logbook_import_access where user_id = c)
       and (select count(*) from public.logbook_import_access) = 1,
        'FAIL: (N3) the invite list is not as the owner left it';
    raise notice 'PASS: (N3) a person cannot set the invite: the table is closed to them and no function writes it';
    perform public._t_end('N3');
end $$;

-- (N4) A SEALED LOGIN CANNOT OUTLIVE 24 HOURS AS LONG AS A PERSON MAKES ONE CALL. The scheduler
-- has never run and the import is switched off. One overview, by the person or by any other
-- signed-in account, is enough; so is a request that is itself refused.
do $$
declare
    a uuid := public._t_person();
    b uuid := public._t_person();
    c uuid := public._t_person(false);
    v_job uuid; v jsonb;
begin
    -- by the person's own overview
    v_job := public._t_job(a, 'queued', '24 hours 1 second');
    assert exists (select 1 from public.logbook_import_secrets where job_id = v_job), 'FAIL: (N4) setup';
    v := public._t_overview(a);
    assert not exists (select 1 from public.logbook_import_secrets where job_id = v_job),
        'FAIL: (N4) a sealed login older than 24 hours survived its person''s overview';
    assert (select status = 'expired' and finished_at = now() and code is null and not seen
            from public.logbook_import_jobs where id = v_job),
        'FAIL: (N4) the request older than 24 hours did not expire';
    assert v -> 'open_job' = 'null'::jsonb and v #>> '{latest_ending,status}' = 'expired'
       and (v #>> '{unseen,id}')::uuid = v_job,
        'FAIL: (N4) the overview that expired the request does not show it as expired: ' || v::text;

    -- by the overview of an account that has nothing to do with it and is not invited
    v_job := public._t_job(b, 'queued', '30 hours');
    v := public._t_overview(c);
    assert not exists (select 1 from public.logbook_import_secrets where job_id = v_job)
       and (select status = 'expired' from public.logbook_import_jobs where id = v_job),
        'FAIL: (N4) a sealed login older than 24 hours survived another account''s overview';

    -- by a request that is refused (the import is switched off)
    delete from public.logbook_import_jobs where user_id = b;
    v_job := public._t_job(b, 'queued', '25 hours');
    v := public._t_request(a, gen_random_uuid());
    assert v = '{"result": "switched_off"}'::jsonb, 'FAIL: (N4) ' || v::text;
    assert not exists (select 1 from public.logbook_import_secrets where job_id = v_job)
       and (select status = 'expired' from public.logbook_import_jobs where id = v_job),
        'FAIL: (N4) a sealed login older than 24 hours survived a refused request';

    -- A request that is not yet 24 hours old keeps its login through all of that.
    delete from public.logbook_import_jobs where user_id = b;
    v_job := public._t_job(b, 'queued', '23 hours 59 minutes');
    v := public._t_overview(a);
    v := public._t_overview(b);
    v := public._t_request(a, gen_random_uuid());
    assert exists (select 1 from public.logbook_import_secrets where job_id = v_job)
       and (select status = 'queued' from public.logbook_import_jobs where id = v_job),
        'FAIL: (N4) a request younger than 24 hours lost its login or expired';
    raise notice 'PASS: (N4) a sealed login cannot outlive 24 hours as long as a person makes one call: an overview by anyone signed in, or a refused request, expires the request and deletes the login, with no scheduler and the import switched off';
    perform public._t_end('N4');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (A) Asking

-- (A1) Not invited: the overview says not available and a request answers not_invited. No row.
do $$
declare
    c uuid := public._t_person(false);
    v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();
    v_before := public._t_state();
    v := public._t_overview(c);
    assert v = public._t_empty_overview(), 'FAIL: (A1) the overview of an account that is not invited: ' || v::text;
    v := public._t_request(c, gen_random_uuid());
    assert v = '{"result": "not_invited"}'::jsonb, 'FAIL: (A1) a request by an account that is not invited: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (A1) the overview or the refused request wrote a row';
    raise notice 'PASS: (A1) not invited: the overview says not available, a request answers not_invited, nothing is written';
    perform public._t_end('A1');
end $$;

-- (A2) Invited, the switch off: not available, switched_off, no row.
do $$
declare
    a uuid := public._t_person();
    v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();
    update public.logbook_import_config set enabled = false;
    v_before := public._t_state();
    v := public._t_overview(a);
    assert v = public._t_empty_overview(), 'FAIL: (A2) the overview with the switch off: ' || v::text;
    v := public._t_request(a, gen_random_uuid());
    assert v = '{"result": "switched_off"}'::jsonb, 'FAIL: (A2) a request with the switch off: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (A2) the overview or the refused request wrote a row';
    raise notice 'PASS: (A2) invited with the switch off: the overview says not available, a request answers switched_off, nothing is written';
    perform public._t_end('A2');
end $$;

-- (A3) Invited, the switch on, but the sweep is stale: that counts as switched off. Stale is
-- "last ran more than 15 minutes ago", or never.
do $$
declare
    a uuid := public._t_person();
    v jsonb;
begin
    perform public._t_switch_on();
    update public.logbook_import_config set last_sweep_at = now() - interval '20 minutes';
    v := public._t_overview(a);
    assert v ->> 'available' = 'false', 'FAIL: (A3) available with a sweep 20 minutes old: ' || v::text;
    v := public._t_request(a, gen_random_uuid());
    assert v = '{"result": "switched_off"}'::jsonb, 'FAIL: (A3) a request with a sweep 20 minutes old: ' || v::text;

    update public.logbook_import_config set last_sweep_at = null;
    v := public._t_overview(a);
    assert v ->> 'available' = 'false', 'FAIL: (A3) available with a sweep that never ran: ' || v::text;
    v := public._t_request(a, gen_random_uuid());
    assert v = '{"result": "switched_off"}'::jsonb, 'FAIL: (A3) a request with a sweep that never ran: ' || v::text;

    update public.logbook_import_config set last_sweep_at = now() - interval '15 minutes 1 second';
    v := public._t_overview(a);
    assert v ->> 'available' = 'false', 'FAIL: (A3) available with a sweep 15 minutes and a second old: ' || v::text;
    assert (select count(*) from public.logbook_import_jobs) = 0, 'FAIL: (A3) a request refused for a stale sweep wrote a row';

    -- Exactly 15 minutes is not "more than", and 14 is fresh: available, and a request is accepted.
    update public.logbook_import_config set last_sweep_at = now() - interval '15 minutes';
    v := public._t_overview(a);
    assert v ->> 'available' = 'true', 'FAIL: (A3) not available with a sweep exactly 15 minutes old: ' || v::text;
    update public.logbook_import_config set last_sweep_at = now() - interval '14 minutes';
    v := public._t_overview(a);
    assert v ->> 'available' = 'true', 'FAIL: (A3) not available with a sweep 14 minutes old: ' || v::text;
    v := public._t_request(a, gen_random_uuid());
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A3) a request with a sweep 14 minutes old: ' || v::text;
    raise notice 'PASS: (A3) the switch on with a sweep more than 15 minutes old, or none, is treated as switched off; 15 minutes or less is on';
    perform public._t_end('A3');
end $$;

-- (A4) Invited and available: ok, one waiting request, one sealed login, stored as sent. The
-- overview shows the open request. Earlier requests are marked seen.
do $$
declare
    a uuid := public._t_person();
    b uuid := public._t_person();
    v_job uuid := gen_random_uuid();
    v_old1 uuid; v_old2 uuid; v jsonb; r public.logbook_import_jobs; s public.logbook_import_secrets;
    v_other_ended uuid; v_other_open uuid; v_others_before jsonb;
begin
    perform public._t_switch_on();
    v_old1 := public._t_job(a, 'failed', '3 days', 'service_error');
    v_old2 := public._t_job(a, 'expired', '2 days');
    -- another person's requests: an ending they have not seen yet, and a waiting one
    v_other_ended := public._t_job(b, 'failed', '1 day', 'login_rejected');
    v_other_open  := public._t_job(b, 'queued', '1 hour');
    select jsonb_agg(to_jsonb(j) order by j.id) into v_others_before
    from public.logbook_import_jobs j where j.user_id = b;
    -- arguments by name, as the API passes them
    perform set_config('test.uid', a::text, true);
    set local role authenticated;
    v := public.request_logbook_import(p_job_id => v_job, p_key_id => 'key-1', p_sealed => public._t_sealed());
    reset role;
    perform set_config('test.uid', '', true);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A4) a request by an invited account with the import on: ' || v::text;

    assert (select count(*) from public.logbook_import_jobs where user_id = a and status = 'queued') = 1
       and (select count(*) from public.logbook_import_jobs where user_id = a) = 3
       and (select count(*) from public.logbook_import_secrets s2
            join public.logbook_import_jobs j2 on j2.id = s2.job_id where j2.user_id = a) = 1,
        'FAIL: (A4) an accepted request did not leave exactly one waiting request and one sealed login';
    select * into r from public.logbook_import_jobs where id = v_job;
    assert r.user_id = a and r.status = 'queued' and r.stage is null and r.code is null and r.counts is null
       and r.created_at = now() and r.claimed_at is null and r.heartbeat_at is null and r.finished_at is null
       and r.removed_at is null and r.seen is false,
        'FAIL: (A4) the new request row is not a plain waiting one: ' || to_jsonb(r)::text;
    select * into s from public.logbook_import_secrets where job_id = v_job;
    assert s.key_id = 'key-1' and s.sealed = public._t_sealed() and s.created_at = now(),
        'FAIL: (A4) the sealed login was not stored as sent, under the key id sent';
    assert (select bool_and(seen) from public.logbook_import_jobs where id in (v_old1, v_old2)),
        'FAIL: (A4) a new request did not mark the earlier requests seen';
    assert (select jsonb_agg(to_jsonb(j) order by j.id) from public.logbook_import_jobs j where j.user_id = b)
           = v_others_before
       and (select count(*) from public.logbook_import_secrets where job_id = v_other_open) = 1,
        'FAIL: (A4) an accepted request changed another person''s requests (their seen marks are theirs)';

    v := public._t_overview(a);
    assert v = jsonb_build_object(
               'available', true,
               'open_job', jsonb_build_object('id', v_job, 'status', 'queued', 'stage', null, 'code', null,
                                              'counts', null, 'created_at', now(), 'finished_at', null,
                                              'removed_at', null, 'seen', false),
               'latest_ending', public._t_job_json(v_old2),
               'paused_until', null, 'too_many_until', null,
               'imported_count', 0, 'waiting_count', 0, 'past_imports', '[]'::jsonb, 'unseen', null),
        'FAIL: (A4) the overview after an accepted request: ' || v::text;
    raise notice 'PASS: (A4) an accepted request answers ok and leaves one waiting request and one sealed login, stored as sent; the caller''s earlier requests are marked seen and nobody else''s are touched; the overview shows the open request';
    perform public._t_end('A4');
end $$;

-- (A5) One open request per person: a second request while one waits, or runs, answers
-- open_request and writes nothing.
do $$
declare
    a uuid := public._t_person();
    v_job uuid := gen_random_uuid();
    v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();
    v := public._t_request(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A5) setup: ' || v::text;
    v_before := public._t_state();
    v := public._t_request(a, gen_random_uuid());
    assert v = '{"result": "open_request"}'::jsonb, 'FAIL: (A5) a second request while one waits: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (A5) the refused second request wrote something';

    -- the same while it runs (picked up: the login is gone, the request is running)
    delete from public.logbook_import_secrets where job_id = v_job;
    update public.logbook_import_jobs
       set status = 'running', stage = 'reading', claimed_at = now(), heartbeat_at = now() where id = v_job;
    v_before := public._t_state();
    v := public._t_request(a, gen_random_uuid());
    assert v = '{"result": "open_request"}'::jsonb, 'FAIL: (A5) a second request while one runs: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (A5) the refused second request wrote something';

    -- and another person is not held back by it
    v := public._t_request(public._t_person(), gen_random_uuid());
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A5) another person''s request while the first person has one open: ' || v::text;
    raise notice 'PASS: (A5) a second request while one is waiting or running answers open_request and writes nothing; other people are not affected';
    perform public._t_end('A5');
end $$;

-- (A6) At most 5 requests per person in 24 hours. Every accepted request counts, whatever its
-- ending. The sixth answers too_many with the time the oldest of the five leaves the window.
do $$
declare
    a uuid := public._t_person();
    v_oldest uuid; v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();
    v_oldest := public._t_job(a, 'succeeded', '23 hours', p_seen => true);
    perform public._t_job(a, 'failed',    '20 hours', 'service_error', p_seen => true);
    perform public._t_job(a, 'canceled',  '10 hours', p_seen => true);
    perform public._t_job(a, 'expired',   '5 hours', p_finished_ago => '1 hour', p_seen => true);
    perform public._t_job(a, 'canceled',  '1 hour', 'canceled_by_service', p_seen => true);
    -- outside the window: these two do not count
    perform public._t_job(a, 'succeeded', '24 hours', p_seen => true);
    perform public._t_job(a, 'succeeded', '3 days', p_seen => true);
    v_before := public._t_state();

    v := public._t_request(a, gen_random_uuid());
    assert v = jsonb_build_object('result', 'too_many', 'until', now() + interval '1 hour'),
        'FAIL: (A6) the sixth request inside 24 hours: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (A6) the refused sixth request wrote something';
    v := public._t_overview(a);
    assert v -> 'too_many_until' = to_jsonb(now() + interval '1 hour') and v -> 'paused_until' = 'null'::jsonb
       and v ->> 'available' = 'true',
        'FAIL: (A6) the overview does not say when the cap ends: ' || v::text;

    -- When the oldest has left the window there is room again.
    update public.logbook_import_jobs set created_at = now() - interval '24 hours' where id = v_oldest;
    v := public._t_overview(a);
    assert v -> 'too_many_until' = 'null'::jsonb, 'FAIL: (A6) the cap is still shown with four requests in the window: ' || v::text;
    v := public._t_request(a, gen_random_uuid());
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A6) a request with four in the window: ' || v::text;
    -- … and that one counts at once: five again, the oldest now the one made 20 hours ago.
    update public.logbook_import_jobs set status = 'canceled', finished_at = now(), seen = true
     where user_id = a and status = 'queued';
    delete from public.logbook_import_secrets;
    v := public._t_request(a, gen_random_uuid());
    assert v = jsonb_build_object('result', 'too_many', 'until', now() + interval '4 hours'),
        'FAIL: (A6) the request after the fifth: ' || v::text;

    -- More than five in the window (two more rows, made by hand): there is room again when all
    -- but four have left it, which is when the fifth newest does. Here that is the one made 12
    -- hours ago.
    perform public._t_job(a, 'succeeded', '15 hours', p_seen => true);
    perform public._t_job(a, 'succeeded', '12 hours', p_seen => true);
    v := public._t_request(a, gen_random_uuid());
    assert v = jsonb_build_object('result', 'too_many', 'until', now() + interval '12 hours'),
        'FAIL: (A6) with seven requests in the window: ' || v::text;
    v := public._t_overview(a);
    assert v -> 'too_many_until' = to_jsonb(now() + interval '12 hours'),
        'FAIL: (A6) the overview with seven requests in the window: ' || v::text;
    raise notice 'PASS: (A6) the sixth request inside 24 hours answers too_many with the time the oldest leaves the window; every accepted request counts whatever its ending; a request 24 hours old does not';
    perform public._t_end('A6');
end $$;

-- (A7) The pause. Two sign-ins that were rejected or unclear, within 24 hours of each other,
-- pause the person's requests until 24 hours after the second. A failure on our side does not
-- count.
do $$
declare
    v_person uuid; v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();

    -- two rejected, 3 hours and 1 hour ago
    v_person := public._t_person();
    perform public._t_job(v_person, 'failed', '3 hours', 'login_rejected', p_seen => true);
    perform public._t_job(v_person, 'failed', '1 hour',  'login_rejected', p_seen => true);
    v_before := public._t_state();
    v := public._t_request(v_person, gen_random_uuid());
    assert v = jsonb_build_object('result', 'paused', 'until', now() + interval '23 hours'),
        'FAIL: (A7) a request after two rejected sign-ins: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (A7) the refused request wrote something';
    v := public._t_overview(v_person);
    assert v -> 'paused_until' = to_jsonb(now() + interval '23 hours') and v -> 'too_many_until' = 'null'::jsonb
       and v ->> 'available' = 'true',
        'FAIL: (A7) the overview does not say when the pause ends: ' || v::text;

    -- one rejected and one unclear pause the same way
    v_person := public._t_person();
    perform public._t_job(v_person, 'failed', '5 hours', 'login_rejected', p_seen => true);
    perform public._t_job(v_person, 'failed', '2 hours', 'login_unclear',  p_seen => true);
    v := public._t_request(v_person, gen_random_uuid());
    assert v = jsonb_build_object('result', 'paused', 'until', now() + interval '22 hours'),
        'FAIL: (A7) a request after one rejected and one unclear sign-in: ' || v::text;

    -- a failure on our side does not count: one rejected and one service_error is no pause
    v_person := public._t_person();
    perform public._t_job(v_person, 'failed', '3 hours', 'login_rejected', p_seen => true);
    perform public._t_job(v_person, 'failed', '1 hour',  'service_error',  p_seen => true);
    v := public._t_overview(v_person);
    assert v -> 'paused_until' = 'null'::jsonb, 'FAIL: (A7) a service_error counted toward the pause: ' || v::text;
    v := public._t_request(v_person, gen_random_uuid());
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A7) a request after one rejected sign-in and one service_error: ' || v::text;

    -- two rejected more than 24 hours apart: no pause
    v_person := public._t_person();
    perform public._t_job(v_person, 'failed', '30 hours', 'login_rejected', p_seen => true);
    perform public._t_job(v_person, 'failed', '2 hours',  'login_rejected', p_seen => true);
    v := public._t_request(v_person, gen_random_uuid());
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A7) a request after two rejected sign-ins 28 hours apart: ' || v::text;

    -- "within 24 hours" stops short of 24 hours: rejected exactly 24 hours apart is no pause
    v_person := public._t_person();
    perform public._t_job(v_person, 'failed', '25 hours', 'login_rejected', p_seen => true);
    perform public._t_job(v_person, 'failed', '1 hour',   'login_rejected', p_seen => true);
    v := public._t_request(v_person, gen_random_uuid());
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A7) a request after two rejected sign-ins exactly 24 hours apart: ' || v::text;

    -- and the pause is over at the moment it says: rejected 30 and exactly 24 hours ago
    v_person := public._t_person();
    perform public._t_job(v_person, 'failed', '30 hours', 'login_rejected', p_seen => true);
    perform public._t_job(v_person, 'failed', '24 hours', 'login_rejected', p_seen => true);
    v := public._t_overview(v_person);
    assert v -> 'paused_until' = 'null'::jsonb, 'FAIL: (A7) a pause that ends now is still shown: ' || v::text;
    v := public._t_request(v_person, gen_random_uuid());
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A7) a request at the moment the pause ends: ' || v::text;

    -- the pause lasts 24 hours from the SECOND, also when the first has left the last 24 hours:
    -- rejected 40 and 20 hours ago is paused for 4 more hours
    v_person := public._t_person();
    perform public._t_job(v_person, 'failed', '40 hours', 'login_rejected', p_seen => true);
    perform public._t_job(v_person, 'failed', '20 hours', 'login_unclear',  p_seen => true);
    v := public._t_request(v_person, gen_random_uuid());
    assert v = jsonb_build_object('result', 'paused', 'until', now() + interval '4 hours'),
        'FAIL: (A7) a request 20 hours after the second of two sign-ins that failed 20 hours apart: ' || v::text;

    -- and it is over 24 hours after the second: rejected 47 and 25 hours ago is no pause
    v_person := public._t_person();
    perform public._t_job(v_person, 'failed', '47 hours', 'login_rejected', p_seen => true);
    perform public._t_job(v_person, 'failed', '25 hours', 'login_rejected', p_seen => true);
    v := public._t_overview(v_person);
    assert v -> 'paused_until' = 'null'::jsonb, 'FAIL: (A7) the pause is still shown 25 hours after the second: ' || v::text;
    v := public._t_request(v_person, gen_random_uuid());
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A7) a request 25 hours after the second rejected sign-in: ' || v::text;

    -- three in a row: 24 hours after the last
    v_person := public._t_person();
    perform public._t_job(v_person, 'failed', '10 hours', 'login_rejected', p_seen => true);
    perform public._t_job(v_person, 'failed', '5 hours',  'login_unclear',  p_seen => true);
    perform public._t_job(v_person, 'failed', '1 hour',   'login_rejected', p_seen => true);
    v := public._t_request(v_person, gen_random_uuid());
    assert v = jsonb_build_object('result', 'paused', 'until', now() + interval '23 hours'),
        'FAIL: (A7) a request after three failed sign-ins: ' || v::text;

    -- what counts is when the sign-in failed, not when the request was made
    v_person := public._t_person();
    perform public._t_job(v_person, 'failed', '30 hours', 'login_rejected', p_finished_ago => '6 hours', p_seen => true);
    perform public._t_job(v_person, 'failed', '26 hours', 'login_rejected', p_finished_ago => '2 hours', p_seen => true);
    v := public._t_request(v_person, gen_random_uuid());
    assert v = jsonb_build_object('result', 'paused', 'until', now() + interval '22 hours'),
        'FAIL: (A7) the pause is not counted from when the sign-ins failed: ' || v::text;

    -- one person's pause is nobody else's
    v := public._t_request(public._t_person(), gen_random_uuid());
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A7) another person is paused too: ' || v::text;
    raise notice 'PASS: (A7) two rejected or unclear sign-ins within 24 hours of each other pause requests until 24 hours after the second; service_error does not count; more than 24 hours apart is no pause';
    perform public._t_end('A7');
end $$;

-- (A8) The key id and the sealed text. A request sealed under another key id than the config's,
-- or with a sealed text that is not exactly what sealing produces (the base64 text of 512 bytes:
-- 683 characters of the base64 alphabet and one closing =), answers update_app and writes nothing.
do $$
declare
    a uuid := public._t_person();
    v_job uuid := gen_random_uuid();
    v jsonb; v_before jsonb; v_case text;
begin
    perform public._t_switch_on();
    v_before := public._t_state();
    v := public._t_request(a, v_job, 'key-0');
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A8) a request under another key id: ' || v::text;
    v := public._t_request(a, v_job, 'key-1', public._t_sealed(683));
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A8) a sealed text one character short: ' || v::text;
    v := public._t_request(a, v_job, 'key-1', public._t_sealed(685));
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A8) a sealed text one character long: ' || v::text;
    v := public._t_request(a, v_job, 'key-1', '');
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A8) an empty sealed text: ' || v::text;
    v := public._t_request(a, v_job, 'key-1', rpad('', 683, 'A') || 'é');
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A8) 684 characters that are not 684 bytes: ' || v::text;
    v := public._t_request(a, v_job, 'key-1', repeat('é', 342));
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A8) 684 bytes that are not 684 characters: ' || v::text;
    -- the right length, one byte a character, and still not what sealing produces
    foreach v_case in array array[
        rpad('', 684, 'A'),                                         -- no closing =
        rpad('', 682, 'A') || '==',                                 -- two of them
        rpad('', 341, 'A') || '=' || rpad('', 341, 'A') || '=',     -- one in the middle
        ' ' || rpad('', 682, 'A') || '=',                           -- a space
        rpad('', 682, 'A') || E'\n=',                               -- a line break
        rpad('', 682, 'A') || E'=\n',                               -- a line break after the =
        rpad('', 682, 'A') || E'\t=',                               -- a tab
        rpad('', 682, 'A') || '-=',                                 -- the other base64 alphabet
        rpad('', 682, 'A') || '_=',
        rpad('', 682, 'A') || '''=',                                -- a quote
        rpad('', 682, 'A') || '\='                                  -- a backslash
    ] loop
        assert char_length(v_case) = 684 and octet_length(v_case) = 684, 'FAIL: (A8) setup: ' || char_length(v_case);
        v := public._t_request(a, v_job, 'key-1', v_case);
        assert v = '{"result": "update_app"}'::jsonb,
            'FAIL: (A8) 684 one-byte characters that are not base64 text ending in one =: ' || v::text || ' for …' || right(v_case, 4);
    end loop;
    v := public._t_request(a, v_job, null);
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A8) no key id: ' || v::text;
    v := public._t_request(a, v_job, 'key-1', null);
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A8) no sealed text: ' || v::text;
    v := public._t_request(a, null);
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A8) no request id: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (A8) a request refused with update_app wrote something';

    -- A config with no key id accepts nothing, an empty key id included.
    update public.logbook_import_config set key_id = '';
    v := public._t_request(a, v_job, '');
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A8) an empty key id against a config with none: ' || v::text;
    v := public._t_request(a, v_job, 'key-1');
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A8) a key id against a config with none: ' || v::text;
    assert (select count(*) from public.logbook_import_jobs) = 0, 'FAIL: (A8) a refused request wrote a row';

    -- The same request with the config's key id and the right length is accepted.
    update public.logbook_import_config set key_id = 'key-1';
    v := public._t_request(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A8) the well-formed request: ' || v::text;
    raise notice 'PASS: (A8) another key id, a sealed text that is not 683 base64 characters and one closing =, or a missing argument answers update_app and writes nothing';
    perform public._t_end('A8');
end $$;

-- (A9) A retry. The same request id from the same person answers ok again and leaves one
-- request, whatever has become of it and whatever the invite and the switch say now. The same
-- id from another account is refused and leaves nothing.
do $$
declare
    a uuid := public._t_person();
    b uuid := public._t_person();
    v_job uuid := gen_random_uuid();
    v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();
    v := public._t_request(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A9) setup: ' || v::text;
    v_before := public._t_state();

    v := public._t_request(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A9) a retry with the same request id: ' || v::text;
    -- a retry is the answer to "did you get my request": what it carries this time is not looked at
    v := public._t_request(a, v_job, 'key-0', 'something else');
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A9) a retry with the same request id and other contents: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (A9) a retry changed the request or its sealed login';

    -- the same id from another account, which could otherwise send a request
    v := public._t_request(b, v_job);
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A9) the same request id from another account: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (A9) the same request id from another account changed something';

    -- a retry after the switch went off and the request was cancelled: still ok, still one request
    update public.logbook_import_config set enabled = false;
    v := public._t_cancel(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A9) setup: ' || v::text;
    v := public._t_request(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A9) a retry of a cancelled request with the switch off: ' || v::text;
    assert (select count(*) from public.logbook_import_jobs) = 1
       and (select status = 'canceled' from public.logbook_import_jobs where id = v_job)
       and (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (A9) a retry of a cancelled request made a new request or a new sealed login';
    raise notice 'PASS: (A9) a retry with the same request id answers ok and leaves one request; the same id from another account is refused and changes nothing';
    perform public._t_end('A9');
end $$;

-- (A10) The order of the answers is fixed: a retry, then not_invited, switched_off, update_app,
-- open_request, paused, too_many. One person, every reason at once, one reason taken away at a
-- time.
do $$
declare
    x uuid := public._t_person(false);
    v_open uuid; v_r1 uuid; v_r2 uuid; v_old uuid; v_new uuid := gen_random_uuid(); v jsonb;
begin
    update public.logbook_import_config set enabled = false, last_sweep_at = now(), key_id = 'key-1';
    v := public._t_request(x, v_new, 'key-0', 'short');
    assert v = '{"result": "not_invited"}'::jsonb, 'FAIL: (A10) not invited does not come first: ' || v::text;

    insert into public.logbook_import_access (user_id) values (x);
    v_r1   := public._t_job(x, 'failed', '3 hours', 'login_rejected', p_seen => true);
    v_r2   := public._t_job(x, 'failed', '2 hours', 'login_rejected', p_seen => true);
    v_old  := public._t_job(x, 'succeeded', '23 hours', p_seen => true);
    perform public._t_job(x, 'succeeded', '22 hours', p_seen => true);
    perform public._t_job(x, 'succeeded', '21 hours', p_seen => true);
    v_open := public._t_job(x, 'queued', '1 hour');
    v := public._t_request(x, v_new, 'key-0', 'short');
    assert v = '{"result": "switched_off"}'::jsonb, 'FAIL: (A10) switched_off does not come second: ' || v::text;

    update public.logbook_import_config set enabled = true;
    v := public._t_request(x, v_new, 'key-0', 'short');
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A10) update_app does not come before open_request: ' || v::text;
    v := public._t_request(x, v_new, 'key-1', 'short');
    assert v = '{"result": "update_app"}'::jsonb, 'FAIL: (A10) update_app (the length) does not come before open_request: ' || v::text;

    v := public._t_request(x, v_new);
    assert v = '{"result": "open_request"}'::jsonb, 'FAIL: (A10) open_request does not come before paused: ' || v::text;

    delete from public.logbook_import_jobs where id = v_open;
    v := public._t_request(x, v_new);
    assert v = jsonb_build_object('result', 'paused', 'until', now() + interval '22 hours'),
        'FAIL: (A10) paused does not come before too_many: ' || v::text;

    update public.logbook_import_jobs set code = 'service_error' where id in (v_r1, v_r2);
    v := public._t_request(x, v_new);
    assert v = jsonb_build_object('result', 'too_many', 'until', now() + interval '1 hour'),
        'FAIL: (A10) too_many does not come last: ' || v::text;
    assert not exists (select 1 from public.logbook_import_jobs where id = v_new),
        'FAIL: (A10) a refused request wrote a row';

    update public.logbook_import_jobs set created_at = now() - interval '25 hours' where id = v_old;
    v := public._t_request(x, v_new);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A10) with every reason gone the request is not accepted: ' || v::text;

    -- And a retry comes before all of them: every reason back, and the invite gone as well.
    update public.logbook_import_config set enabled = false, key_id = 'key-9';
    delete from public.logbook_import_access where user_id = x;
    v := public._t_request(x, v_new, 'key-0', 'short');
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (A10) a retry does not come before every refusal: ' || v::text;
    raise notice 'PASS: (A10) the answers come in the fixed order: a retry, not_invited, switched_off, update_app, open_request, paused, too_many';
    perform public._t_end('A10');
end $$;

-- (A11) A caller with no user id gets each function's refusal and nothing happens, not even the
-- tidying. (anon never gets this far: it is refused at the grant, see P4. This is the second
-- layer inside the functions.)
do $$
declare
    a uuid := public._t_person();
    v_job uuid; v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();
    v_job := public._t_job(a, 'queued', '2 days');   -- something a tidy would expire
    v_before := public._t_state();
    v := public._t_overview(null);
    assert v = public._t_empty_overview(), 'FAIL: (A11) the overview with no user id: ' || v::text;
    v := public._t_request(null, gen_random_uuid());
    assert v = '{"result": "not_invited"}'::jsonb, 'FAIL: (A11) a request with no user id: ' || v::text;
    v := public._t_cancel(null, v_job);
    assert v = '{"result": "not_waiting"}'::jsonb, 'FAIL: (A11) a cancel with no user id: ' || v::text;
    perform public._t_seen(null, v_job);
    assert public._t_state() = v_before, 'FAIL: (A11) a call with no user id changed something';
    delete from public.logbook_import_jobs where id = v_job;
    raise notice 'PASS: (A11) with no user id the overview says not available, a request answers not_invited, a cancel not_waiting, the seen mark does nothing, and nothing is written';
    perform public._t_end('A11');
end $$;

-- (A12) With no config row at all (the owner deleted it by hand), everything reads as off and
-- nothing raises: closed is the safe answer to "unknown". A request that went silent is left
-- alone, because there is nowhere to record that the line stopped. Applying the migration again
-- puts the row back, switched off.
do $$
declare
    a uuid := public._t_person();
    v_silent uuid; v jsonb;
begin
    perform public._t_switch_on();
    update public.logbook_import_config set webhook_url = 'https://example.test/owner-hook';
    v_silent := public._t_job(public._t_person(), 'running', '1 hour', p_beat_ago => '30 minutes');
    delete from public.logbook_import_config;

    v := public._t_overview(a);
    assert v = public._t_empty_overview(), 'FAIL: (A12) the overview with no config row: ' || v::text;
    v := public._t_request(a, gen_random_uuid());
    assert v = '{"result": "switched_off"}'::jsonb, 'FAIL: (A12) a request with no config row: ' || v::text;
    v := public.logbook_import_tidy();
    assert v ->> 'silent' = '0' and (select status = 'running' from public.logbook_import_jobs where id = v_silent),
        'FAIL: (A12) with no config row a silent request was failed, with nowhere to stop the line: ' || v::text;
    perform public.logbook_import_ping_owner('sweep_stale');
    assert public.logbook_import_is_on() is false, 'FAIL: (A12) the import reads as on with no config row';
    assert (select count(*) from net._test_calls) = 0, 'FAIL: (A12) a ping was posted with no config row';
    assert (select count(*) from public.logbook_import_jobs) = 1 and (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (A12) a request was stored with no config row';

    -- With the row back, the next tidy does what it could not do before.
    insert into public.logbook_import_config (id) values (true);
    v := public.logbook_import_tidy();
    assert v ->> 'silent' = '1'
       and (select status = 'failed' and code = 'service_error' from public.logbook_import_jobs where id = v_silent)
       and (select line_stopped and stop_reason = 'silent_job' and not enabled from public.logbook_import_config),
        'FAIL: (A12) with the config row back, the silent request was not failed and the line stopped: ' || v::text;
    raise notice 'PASS: (A12) with no config row the import reads as off, a request answers switched_off, nothing is posted and nothing raises';
    perform public._t_end('A12');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (C) Cancelling

-- (C1) Cancel while waiting: canceled, the sealed login gone at once, stored as already seen,
-- no code. Cancel while running, of an ended request, of an unknown id, or a second time, answers
-- not_waiting and changes nothing.
do $$
declare
    a uuid := public._t_person();
    b uuid := public._t_person();
    v_job uuid := gen_random_uuid();
    v_running uuid; v_ended uuid; v jsonb; v_before jsonb; r public.logbook_import_jobs;
    v_other uuid; v_other_before jsonb;
begin
    perform public._t_switch_on();
    v := public._t_request(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (C1) setup: ' || v::text;
    -- someone else is waiting too: their request and their sealed login are not this cancel's
    v_other := public._t_job(public._t_person(), 'queued', '2 hours');
    select to_jsonb(j) || jsonb_build_object('login', (select to_jsonb(s) from public.logbook_import_secrets s where s.job_id = j.id))
    into v_other_before from public.logbook_import_jobs j where j.id = v_other;
    v := public._t_cancel(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (C1) cancelling a waiting request: ' || v::text;
    assert (select to_jsonb(j) || jsonb_build_object('login', (select to_jsonb(s) from public.logbook_import_secrets s where s.job_id = j.id))
            from public.logbook_import_jobs j where j.id = v_other) = v_other_before
       and v_other_before -> 'login' <> 'null'::jsonb,
        'FAIL: (C1) a cancel touched another person''s waiting request or its sealed login';
    select * into r from public.logbook_import_jobs where id = v_job;
    assert r.status = 'canceled' and r.seen and r.code is null and r.finished_at = now() and r.stage is null
       and r.claimed_at is null and r.counts is null,
        'FAIL: (C1) a cancelled request is not canceled, seen and without a code: ' || to_jsonb(r)::text;
    assert not exists (select 1 from public.logbook_import_secrets where job_id = v_job),
        'FAIL: (C1) the sealed login outlived the cancel';
    -- A cancel the person made shows no card afterwards: nothing is unseen.
    v := public._t_overview(a);
    assert v -> 'unseen' = 'null'::jsonb and v -> 'open_job' = 'null'::jsonb
       and v -> 'latest_ending' = public._t_job_json(v_job),
        'FAIL: (C1) the overview after a cancel: ' || v::text;

    -- a second cancel, an unknown id, no id
    v_before := public._t_state();
    v := public._t_cancel(a, v_job);
    assert v = '{"result": "not_waiting"}'::jsonb, 'FAIL: (C1) a second cancel: ' || v::text;
    v := public._t_cancel(a, gen_random_uuid());
    assert v = '{"result": "not_waiting"}'::jsonb, 'FAIL: (C1) cancelling an unknown id: ' || v::text;
    v := public._t_cancel(a, null);
    assert v = '{"result": "not_waiting"}'::jsonb, 'FAIL: (C1) cancelling no id: ' || v::text;

    -- while running, and after it ended
    v_running := public._t_job(b, 'running', '5 minutes');
    v_ended   := public._t_job(a, 'succeeded', '1 hour', p_seen => true);
    v_before := public._t_state();
    v := public._t_cancel(b, v_running);
    assert v = '{"result": "not_waiting"}'::jsonb, 'FAIL: (C1) cancelling a running request: ' || v::text;
    v := public._t_cancel(a, v_ended);
    assert v = '{"result": "not_waiting"}'::jsonb, 'FAIL: (C1) cancelling an ended request: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (C1) a refused cancel changed something';
    update public.logbook_import_jobs set status = 'failed', code = 'service_error', finished_at = now() where id = v_running;
    raise notice 'PASS: (C1) cancel while waiting: canceled, the sealed login gone, stored as seen, and nobody else''s request or login touched; while running, ended, unknown or twice: not_waiting and nothing changes';
    perform public._t_end('C1');
end $$;

-- (C2) An open request, its status and its cancel stay reachable whatever the switch and the
-- invite say. With a request waiting and the switch then turned off, the overview still returns
-- it and the cancel still works and deletes the login. The same with the invite taken away,
-- when the person cancels before anything has tidied.
do $$
declare
    a uuid := public._t_person();
    b uuid := public._t_person();
    v_job_a uuid := gen_random_uuid(); v_job_b uuid := gen_random_uuid(); v jsonb;
begin
    perform public._t_switch_on();
    v := public._t_request(a, v_job_a);
    v := public._t_request(b, v_job_b);
    assert (select count(*) from public.logbook_import_secrets) = 2, 'FAIL: (C2) setup';

    update public.logbook_import_config set enabled = false;
    v := public._t_overview(a);
    assert v ->> 'available' = 'false' and v -> 'open_job' = public._t_job_json(v_job_a)
       and v #>> '{open_job,status}' = 'queued',
        'FAIL: (C2) with the switch off the overview does not return the waiting request: ' || v::text;
    v := public._t_cancel(a, v_job_a);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (C2) with the switch off the cancel did not work: ' || v::text;
    assert (select status = 'canceled' and seen and code is null from public.logbook_import_jobs where id = v_job_a)
       and not exists (select 1 from public.logbook_import_secrets where job_id = v_job_a),
        'FAIL: (C2) with the switch off the cancel did not cancel the request and delete the login';

    delete from public.logbook_import_access where user_id = b;
    v := public._t_cancel(b, v_job_b);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (C2) with the invite gone the cancel did not work: ' || v::text;
    assert (select status = 'canceled' and seen and code is null from public.logbook_import_jobs where id = v_job_b)
       and not exists (select 1 from public.logbook_import_secrets),
        'FAIL: (C2) with the invite gone the cancel did not cancel the request and delete the login';
    raise notice 'PASS: (C2) with the switch off or the invite gone, a waiting request is still shown and still cancelled by its person, and its login is deleted';
    perform public._t_end('C2');
end $$;

-- (C3) With a request waiting and the invite then taken away, the next overview shows it
-- canceled with the code canceled_by_service, and the sealed login is gone. It is not stored as
-- seen: the person did not do it, so they are told.
do $$
declare
    a uuid := public._t_person();
    v_job uuid := gen_random_uuid(); v jsonb; r public.logbook_import_jobs;
begin
    perform public._t_switch_on();
    v := public._t_request(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (C3) setup: ' || v::text;
    delete from public.logbook_import_access where user_id = a;

    v := public._t_overview(a);
    select * into r from public.logbook_import_jobs where id = v_job;
    assert r.status = 'canceled' and r.code = 'canceled_by_service' and r.finished_at = now() and not r.seen,
        'FAIL: (C3) the request of a person whose invite is gone was not canceled by the service: ' || to_jsonb(r)::text;
    assert not exists (select 1 from public.logbook_import_secrets where job_id = v_job),
        'FAIL: (C3) the sealed login outlived the invite';
    assert v = jsonb_build_object(
               'available', false, 'open_job', null,
               'latest_ending', jsonb_build_object('id', v_job, 'status', 'canceled', 'stage', null,
                                                   'code', 'canceled_by_service', 'counts', null,
                                                   'created_at', now(), 'finished_at', now(),
                                                   'removed_at', null, 'seen', false),
               'paused_until', null, 'too_many_until', null, 'imported_count', 0, 'waiting_count', 0,
               'past_imports', '[]'::jsonb,
               'unseen', public._t_job_json(v_job)),
        'FAIL: (C3) the overview after the invite was taken away: ' || v::text;
    -- and a cancel by the person now finds nothing waiting
    v := public._t_cancel(a, v_job);
    assert v = '{"result": "not_waiting"}'::jsonb, 'FAIL: (C3) ' || v::text;
    raise notice 'PASS: (C3) with the invite taken away, the next overview shows the waiting request canceled with canceled_by_service, not seen, and the sealed login is gone';
    perform public._t_end('C3');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (T) Tidying
-- logbook_import_tidy() is what the overview and the request run first. Here it is called as
-- the table owner, the way the scheduler will.

-- (T1) With no sweep for an hour and a request made 25 hours ago, the person's overview expires
-- it and deletes the login. A request made 23 hours ago is untouched.
do $$
declare
    a uuid := public._t_person();
    b uuid := public._t_person();
    v_old uuid; v_young uuid; v jsonb; r public.logbook_import_jobs;
begin
    perform public._t_switch_on();
    update public.logbook_import_config set last_sweep_at = now() - interval '1 hour';
    v_old   := public._t_job(a, 'queued', '25 hours');
    v_young := public._t_job(b, 'queued', '23 hours');
    v := public._t_overview(a);
    select * into r from public.logbook_import_jobs where id = v_old;
    assert r.status = 'expired' and r.finished_at = now() and r.code is null and not r.seen,
        'FAIL: (T1) the person''s overview did not expire a request made 25 hours ago: ' || to_jsonb(r)::text;
    assert not exists (select 1 from public.logbook_import_secrets where job_id = v_old),
        'FAIL: (T1) the login of the expired request was not deleted';
    assert v -> 'open_job' = 'null'::jsonb and v -> 'latest_ending' = public._t_job_json(v_old)
       and v -> 'unseen' = public._t_job_json(v_old),
        'FAIL: (T1) the overview does not show the expired request: ' || v::text;
    assert (select status = 'queued' and finished_at is null from public.logbook_import_jobs where id = v_young)
       and exists (select 1 from public.logbook_import_secrets where job_id = v_young),
        'FAIL: (T1) a request made 23 hours ago was touched';
    raise notice 'PASS: (T1) with no sweep for an hour, the person''s overview expires a request made 25 hours ago and deletes its login; one made 23 hours ago is untouched';
    perform public._t_end('T1');
end $$;

-- (T2) The four rules, called as the owner, and what the helper answers.
do $$
declare
    a uuid := public._t_person();   b uuid := public._t_person();   c uuid := public._t_person();
    d uuid := public._t_person();   e uuid := public._t_person();   f uuid := public._t_person(false);
    g uuid := public._t_person();   h uuid := public._t_person();   i uuid := public._t_person(false);
    v_exact uuid; v_fresh uuid; v_uninvited uuid; v_no_login uuid; v_stale_login uuid; v_running uuid;
    v_ended uuid; v_before_ended jsonb; v_before_running jsonb; v jsonb;
begin
    -- a request that was picked up is past both rules for waiting ones: it is not expired at 24
    -- hours and not canceled when its person's invite goes
    v_running := public._t_job(i, 'running', '25 hours');
    select to_jsonb(j) into v_before_running from public.logbook_import_jobs j where j.id = v_running;
    v_exact     := public._t_job(a, 'queued', '24 hours');             -- exactly 24 hours: expires
    v_fresh     := public._t_job(b, 'queued', '23 hours 59 minutes');  -- stays
    v_uninvited := public._t_job(f, 'queued', '1 hour');               -- its person has no invite
    v_no_login  := public._t_job(c, 'queued', '2 hours', p_login => false);   -- waiting without a login: stays as it is
    -- a login that is itself older than 24 hours goes, even beside a request that looks younger
    v_stale_login := public._t_job(d, 'queued', '1 hour');
    update public.logbook_import_secrets set created_at = now() - interval '25 hours' where job_id = v_stale_login;
    -- ended requests are never touched, and a login beside one (which should not exist) is deleted
    v_ended := public._t_job(e, 'succeeded', '26 hours', p_login => true, p_counts => '{"added": 2}');
    perform public._t_job(g, 'canceled', '30 hours', p_login => true, p_seen => true);
    perform public._t_job(h, 'failed', '3 days', 'login_rejected', p_login => true);
    select jsonb_agg(to_jsonb(j) order by j.id) into v_before_ended
    from public.logbook_import_jobs j where j.status not in ('queued', 'running');

    v := public.logbook_import_tidy();
    assert v = '{"expired": 1, "canceled": 1, "logins_deleted": 6, "silent": 0}'::jsonb,
        'FAIL: (T2) the tidy''s answer: ' || v::text;
    assert (select status = 'expired' and finished_at = now() and code is null and not seen
            from public.logbook_import_jobs where id = v_exact),
        'FAIL: (T2) a request made exactly 24 hours ago did not expire';
    assert (select status = 'queued' from public.logbook_import_jobs where id = v_fresh)
       and exists (select 1 from public.logbook_import_secrets where job_id = v_fresh),
        'FAIL: (T2) a request made 23 hours 59 minutes ago was touched';
    assert (select status = 'canceled' and code = 'canceled_by_service' and finished_at = now() and not seen
            from public.logbook_import_jobs where id = v_uninvited),
        'FAIL: (T2) a waiting request whose person has no invite was not canceled by the service';
    assert (select status = 'queued' and finished_at is null from public.logbook_import_jobs where id = v_no_login),
        'FAIL: (T2) a waiting request without a login was touched';
    assert (select status = 'queued' from public.logbook_import_jobs where id = v_stale_login)
       and not exists (select 1 from public.logbook_import_secrets where job_id = v_stale_login),
        'FAIL: (T2) a sealed login older than 24 hours survived beside a younger request';
    assert (select array_agg(job_id order by job_id) from public.logbook_import_secrets) = array[v_fresh],
        'FAIL: (T2) the sealed logins left are not exactly the one of the fresh waiting request';
    assert (select jsonb_agg(to_jsonb(j) order by j.id) from public.logbook_import_jobs j
            where j.id in (select (x ->> 'id')::uuid from jsonb_array_elements(v_before_ended) x)) = v_before_ended,
        'FAIL: (T2) the tidy changed a request that had already ended';
    assert (select to_jsonb(j) from public.logbook_import_jobs j where j.id = v_running) = v_before_running,
        'FAIL: (T2) the tidy expired or canceled a request that was already picked up: '
        || (select to_jsonb(j)::text from public.logbook_import_jobs j where j.id = v_running);

    -- A second tidy finds nothing left to do.
    v := public.logbook_import_tidy();
    assert v = '{"expired": 0, "canceled": 0, "logins_deleted": 0, "silent": 0}'::jsonb,
        'FAIL: (T2) a second tidy found something to do: ' || v::text;
    raise notice 'PASS: (T2) the tidy expires at 24 hours, cancels a waiting request whose invite is gone, deletes every login that has no waiting request or is older than 24 hours, leaves ended and picked-up requests alone, and a second run does nothing';
    perform public._t_end('T2');
end $$;

-- (T3) A running request that has given no sign of life for 10 minutes fails with service_error
-- and stops the line with the reason silent_job. At 9 minutes it is untouched.
do $$
declare
    a uuid := public._t_person(); b uuid := public._t_person();
    v_job uuid; v jsonb; r public.logbook_import_jobs; c public.logbook_import_config;
begin
    perform public._t_switch_on();
    v_job := public._t_job(a, 'running', '30 minutes', p_beat_ago => '9 minutes');
    v := public.logbook_import_tidy();
    assert v ->> 'silent' = '0'
       and (select status = 'running' and stage = 'signing_in' and finished_at is null from public.logbook_import_jobs where id = v_job)
       and (select not line_stopped and stop_reason is null from public.logbook_import_config),
        'FAIL: (T3) a running request silent for 9 minutes was failed, or the line stopped: ' || v::text;

    update public.logbook_import_jobs set heartbeat_at = now() - interval '10 minutes' where id = v_job;
    v := public.logbook_import_tidy();
    select * into r from public.logbook_import_jobs where id = v_job;
    select * into c from public.logbook_import_config;
    assert v ->> 'silent' = '1' and r.status = 'failed' and r.code = 'service_error' and r.stage is null
       and r.finished_at = now() and not r.seen,
        'FAIL: (T3) a running request silent for 10 minutes did not fail with service_error: ' || to_jsonb(r)::text;
    assert c.line_stopped and c.stop_reason = 'silent_job',
        'FAIL: (T3) a silent request did not stop the line with the reason silent_job: ' || to_jsonb(c)::text;
    assert c.enabled, 'FAIL: (T3) stopping the line turned the master switch off';

    -- The person's own overview does it too: nobody else has to be awake.
    update public.logbook_import_config set line_stopped = false, stop_reason = null;
    v_job := public._t_job(b, 'running', '1 hour', p_beat_ago => '11 minutes');
    v := public._t_overview(b);
    assert (select status = 'failed' and code = 'service_error' from public.logbook_import_jobs where id = v_job)
       and (select line_stopped and stop_reason = 'silent_job' from public.logbook_import_config),
        'FAIL: (T3) the person''s overview did not fail a request silent for 11 minutes and stop the line';
    assert v -> 'open_job' = 'null'::jsonb and v #>> '{latest_ending,code}' = 'service_error'
       and (v #>> '{unseen,id}')::uuid = v_job,
        'FAIL: (T3) the overview does not show the request that went silent as failed: ' || v::text;
    -- Requests are still accepted while the line is stopped.
    v := public._t_request(public._t_person(), gen_random_uuid());
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (T3) a request while the line is stopped: ' || v::text;

    -- A running request whose sign-of-life time is missing is measured from when it was picked
    -- up, not from when it was made: one that waited an hour and was picked up 5 minutes ago is
    -- left alone, and 10 minutes after the pickup it fails.
    update public.logbook_import_config set line_stopped = false, stop_reason = null;
    v_job := public._t_job(public._t_person(), 'running', '1 hour');
    update public.logbook_import_jobs set heartbeat_at = null, claimed_at = now() - interval '5 minutes' where id = v_job;
    v := public.logbook_import_tidy();
    assert v ->> 'silent' = '0' and (select status = 'running' from public.logbook_import_jobs where id = v_job)
       and (select not line_stopped from public.logbook_import_config),
        'FAIL: (T3) a request picked up 5 minutes ago, with no sign of life yet, was failed: ' || v::text;
    update public.logbook_import_jobs set claimed_at = now() - interval '10 minutes' where id = v_job;
    v := public.logbook_import_tidy();
    assert v ->> 'silent' = '1' and (select status = 'failed' from public.logbook_import_jobs where id = v_job),
        'FAIL: (T3) a running request with no sign-of-life time, picked up 10 minutes ago, did not fail: ' || v::text;
    -- With neither time (no function leaves a running request so), it is measured from when it
    -- was made: it cannot run on for ever.
    update public.logbook_import_config set line_stopped = false, stop_reason = null;
    v_job := public._t_job(public._t_person(), 'running', '20 minutes');
    update public.logbook_import_jobs set heartbeat_at = null, claimed_at = null where id = v_job;
    v := public.logbook_import_tidy();
    assert v ->> 'silent' = '1' and (select status = 'failed' from public.logbook_import_jobs where id = v_job),
        'FAIL: (T3) a running request with no sign-of-life time and no pickup time never fails: ' || v::text;
    raise notice 'PASS: (T3) a running request silent for 10 minutes fails with service_error and stops the line (silent_job); at 9 minutes it is untouched; with no sign of life yet the 10 minutes count from the pickup; the person''s overview does it too; requests are still accepted while the line is stopped';
    perform public._t_end('T3');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (O) The overview

-- (O1) The whole answer, for a person with a history. Counts and lists are the caller's own.
do $$
declare
    a uuid := public._t_person();
    b uuid := public._t_person();
    v_s1 uuid; v_s2 uuid; v_f1 uuid; v_x1 uuid; v_e1 uuid; v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();
    v_s1 := public._t_job(a, 'succeeded', '3 days', p_seen => true,
                          p_counts => '{"added": 10, "already_there": 2, "waiting": 1, "left_out": 0}');
    update public.logbook_import_jobs set removed_at = now() - interval '2 days 12 hours' where id = v_s1;
    v_s2 := public._t_job(a, 'succeeded', '2 days', p_seen => true,
                          p_counts => '{"added": 4, "already_there": 12, "waiting": 0, "left_out": 1}');
    v_e1 := public._t_job(a, 'expired', '40 hours', p_finished_ago => '30 hours');
    v_f1 := public._t_job(a, 'failed', '26 hours', 'login_rejected', p_finished_ago => '25 hours 30 minutes');
    v_x1 := public._t_job(a, 'canceled', '12 hours', p_seen => true);
    -- A's climbs: three imported and live, one imported and deleted, two logged by hand
    insert into public.ascents (id, user_id, date, source_catalog_id, sent, board_layout_id, imported, deleted)
    select gen_random_uuid(), a, now() - make_interval(days => n), 'prob-' || n, true, 7, n <= 4, n = 4
    from generate_series(1, 6) as n;
    insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, climb)
    select gen_random_uuid(), a, 7, 40, repeat('0', 64), '{"kind": "send"}' from generate_series(1, 2);
    -- B's: none of it may show up in A's answer, nor A's in B's
    perform public._t_job(b, 'succeeded', '1 hour', p_counts => '{"added": 99}');
    insert into public.ascents (id, user_id, date, source_catalog_id, sent, board_layout_id, imported)
    select gen_random_uuid(), b, now(), 'prob-b' || n, true, 7, true from generate_series(1, 5) as n;
    insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, climb)
    select gen_random_uuid(), b, 7, 40, repeat('1', 64), '{"kind": "tries"}' from generate_series(1, 7);
    v_before := public._t_state();

    v := public._t_overview(a);
    assert v = jsonb_build_object(
               'available', true,
               'open_job', null,
               'latest_ending', public._t_job_json(v_x1),           -- the last to end, seen or not
               'paused_until', null, 'too_many_until', null,
               'imported_count', 3,                                 -- imported and not deleted
               'waiting_count', 2,
               'past_imports', jsonb_build_array(public._t_job_json(v_s2), public._t_job_json(v_s1)),
               'unseen', public._t_job_json(v_f1)),                 -- the last to end that A has not seen
        'FAIL: (O1) the overview of a person with a history: ' || v::text;
    -- A request as the overview shows it has exactly these nine keys.
    assert (select array_agg(k order by k) from jsonb_object_keys(v -> 'latest_ending') as k)
           = array['code', 'counts', 'created_at', 'finished_at', 'id', 'removed_at', 'seen', 'stage', 'status']
       and v #>> '{past_imports,1,removed_at}' is not null
       and v #> '{past_imports,0,counts}' = '{"added": 4, "already_there": 12, "waiting": 0, "left_out": 1}'::jsonb,
        'FAIL: (O1) a request in the overview does not have the nine keys of the contract: ' || v::text;

    v := public._t_overview(b);
    assert (v ->> 'imported_count')::int = 5 and (v ->> 'waiting_count')::int = 7
       and jsonb_array_length(v -> 'past_imports') = 1 and v #> '{past_imports,0,counts}' = '{"added": 99}'::jsonb,
        'FAIL: (O1) the other person''s overview: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (O1) an overview with nothing to tidy wrote something';
    raise notice 'PASS: (O1) the overview: the last ending, the last unseen ending, the past imports newest first, and counts of the caller''s own live imported climbs and waiting climbs';
    perform public._t_end('O1');
end $$;

-- (O2) The seen mark. Marking an ended request seen marks it and every earlier one of the
-- caller's. It marks nothing of another account, nothing later, and no request that is still open.
do $$
declare
    a uuid := public._t_person();
    b uuid := public._t_person();
    v_j1 uuid; v_j2 uuid; v_j3 uuid; v_open uuid; v_b1 uuid; v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();
    v_j1   := public._t_job(a, 'failed', '3 days', 'service_error');
    v_j2   := public._t_job(a, 'succeeded', '2 days', p_counts => '{"added": 1}');
    v_j3   := public._t_job(a, 'expired', '30 hours', p_finished_ago => '6 hours');
    v_open := public._t_job(a, 'queued', '1 hour');
    v_b1   := public._t_job(b, 'succeeded', '4 days', p_counts => '{"added": 1}');
    v := public._t_overview(a);
    assert v -> 'unseen' = public._t_job_json(v_j3), 'FAIL: (O2) setup: ' || v::text;

    -- another account marks the first account's requests: nothing changes, for either
    v_before := public._t_state();
    perform public._t_seen(b, v_j1);
    perform public._t_seen(b, v_j2);
    perform public._t_seen(b, v_j3);
    perform public._t_seen(b, v_open);
    assert public._t_state() = v_before, 'FAIL: (O2) another account''s seen mark changed a row';

    -- the caller marks a request that is still open, an unknown id, no id: nothing
    perform public._t_seen(a, v_open);
    perform public._t_seen(a, gen_random_uuid());
    perform public._t_seen(a, null);
    assert public._t_state() = v_before, 'FAIL: (O2) marking an open request, an unknown id or no id changed a row';

    -- the caller marks the middle one: it and the earlier one, not the later one, not the open one, not B's
    perform public._t_seen(a, v_j2);
    assert (select seen from public.logbook_import_jobs where id = v_j1)
       and (select seen from public.logbook_import_jobs where id = v_j2)
       and not (select seen from public.logbook_import_jobs where id = v_j3)
       and not (select seen from public.logbook_import_jobs where id = v_open)
       and not (select seen from public.logbook_import_jobs where id = v_b1),
        'FAIL: (O2) marking a request seen did not mark exactly it and the caller''s earlier ones';
    assert (select jsonb_agg(to_jsonb(j) - 'seen' order by j.id) from public.logbook_import_jobs j)
           = (select jsonb_agg(x - 'seen' order by x ->> 'id') from jsonb_array_elements(v_before -> 'jobs') x),
        'FAIL: (O2) the seen mark changed something other than the mark';
    v := public._t_overview(a);
    assert v -> 'unseen' = public._t_job_json(v_j3), 'FAIL: (O2) the later request is no longer the unseen one: ' || v::text;

    -- the last one: nothing is left unseen
    perform public._t_seen(a, v_j3);
    v := public._t_overview(a);
    assert v -> 'unseen' = 'null'::jsonb and v -> 'open_job' = public._t_job_json(v_open)
       and (v #>> '{latest_ending,id}')::uuid = v_j3 and v #>> '{latest_ending,seen}' = 'true',
        'FAIL: (O2) after marking the last ended request seen: ' || v::text;
    raise notice 'PASS: (O2) the seen mark sets the request and the caller''s earlier ones, nothing later, nothing open and nothing of another account';
    perform public._t_end('O2');
end $$;

-- (O3) The list of past imports stops at 50, and they are the newest 50.
do $$
declare
    a uuid := public._t_person();
    v jsonb;
begin
    insert into public.logbook_import_jobs (id, user_id, status, counts, created_at, finished_at, seen)
    select gen_random_uuid(), a, 'succeeded', jsonb_build_object('added', n),
           now() - make_interval(hours => n), now() - make_interval(hours => n), true
    from generate_series(1, 53) as n;
    v := public._t_overview(a);
    assert jsonb_array_length(v -> 'past_imports') = 50,
        'FAIL: (O3) the list of past imports has ' || jsonb_array_length(v -> 'past_imports') || ' entries, not 50';
    assert (select array_agg((e #>> '{counts,added}')::int order by o) from jsonb_array_elements(v -> 'past_imports') with ordinality as t(e, o))
           = (select array_agg(n order by n) from generate_series(1, 50) as n),
        'FAIL: (O3) the 50 past imports are not the newest 50, newest first';
    assert (v #>> '{latest_ending,counts,added}')::int = 1 and v -> 'unseen' = 'null'::jsonb,
        'FAIL: (O3) the latest ending is not the newest: ' || (v -> 'latest_ending')::text;
    raise notice 'PASS: (O3) the overview lists the newest 50 past imports, newest first';
    perform public._t_end('O3');
end $$;

-- (O4) The open request is in the answer while it waits AND while it runs, with its stage, and
-- stays there when the switch goes off and when the invite goes.
do $$
declare
    a uuid := public._t_person();
    v_job uuid := gen_random_uuid();
    v jsonb;
begin
    perform public._t_switch_on();
    v := public._t_request(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (O4) setup: ' || v::text;
    v := public._t_overview(a);
    assert v -> 'open_job' = public._t_job_json(v_job) and v #>> '{open_job,status}' = 'queued'
       and v -> 'open_job' -> 'stage' = 'null'::jsonb,
        'FAIL: (O4) the overview does not show the waiting request as the open one: ' || v::text;

    -- picked up: the login is gone and the request is running
    delete from public.logbook_import_secrets where job_id = v_job;
    update public.logbook_import_jobs
       set status = 'running', stage = 'reading', claimed_at = now(), heartbeat_at = now() where id = v_job;
    v := public._t_overview(a);
    assert v -> 'open_job' = public._t_job_json(v_job) and v #>> '{open_job,status}' = 'running'
       and v #>> '{open_job,stage}' = 'reading'
       and v -> 'latest_ending' = 'null'::jsonb and v -> 'unseen' = 'null'::jsonb,
        'FAIL: (O4) the overview does not show a running request as the open one, with its stage: ' || v::text;

    -- the switch goes off and the invite goes: the running request is still in sight
    update public.logbook_import_config set enabled = false;
    delete from public.logbook_import_access where user_id = a;
    v := public._t_overview(a);
    assert v ->> 'available' = 'false' and v -> 'open_job' = public._t_job_json(v_job)
       and v #>> '{open_job,status}' = 'running',
        'FAIL: (O4) a running request went out of sight when the switch went off and the invite went: ' || v::text;
    raise notice 'PASS: (O4) the overview shows the open request while it waits and while it runs, with its stage, whatever the switch and the invite say';
    perform public._t_end('O4');
end $$;

-- (O5) "Last" means ended last, for the overview and for the seen mark alike. The functions never
-- let two of one person's requests overlap, so the two rows here are made by hand: one request
-- was made first and ended last.
do $$
declare
    a uuid := public._t_person();
    v_long uuid; v_short uuid; v jsonb;
begin
    perform public._t_switch_on();
    v_long  := public._t_job(a, 'failed', '20 hours', 'service_error', p_finished_ago => '1 hour');
    v_short := public._t_job(a, 'canceled', '12 hours', 'canceled_by_service', p_finished_ago => '11 hours');
    v := public._t_overview(a);
    assert (v #>> '{latest_ending,id}')::uuid = v_long and (v #>> '{unseen,id}')::uuid = v_long,
        'FAIL: (O5) the latest ending is not the request that ended last: ' || v::text;
    -- marking the one that ended first leaves the one that ended after it unseen
    perform public._t_seen(a, v_short);
    assert (select seen from public.logbook_import_jobs where id = v_short)
       and not (select seen from public.logbook_import_jobs where id = v_long),
        'FAIL: (O5) marking a request seen also marked one that ended after it';
    v := public._t_overview(a);
    assert (v #>> '{unseen,id}')::uuid = v_long, 'FAIL: (O5) the later ending is no longer shown as unseen: ' || v::text;
    -- marking the one that ended last marks both
    update public.logbook_import_jobs set seen = false where id = v_short;
    perform public._t_seen(a, v_long);
    assert (select bool_and(seen) from public.logbook_import_jobs where user_id = a),
        'FAIL: (O5) marking the request that ended last did not mark the one that ended before it';
    raise notice 'PASS: (O5) the latest ending and the seen mark go by when a request ended, not by when it was made';
    perform public._t_end('O5');
end $$;

-- The address is the webhook_url of the config row. The stub records each post.

-- (G1) With the switch on and the sweep stale, the first overview or request records one ping,
-- and a second call in the same stale spell records none. The message is a fixed sentence, sent
-- as both `content` and `text`, and names no one.
do $$
declare
    a uuid := public._t_person();
    c uuid := public._t_person(false);
    v jsonb; v_body jsonb; n int;
    v_message constant text := 'Boardhang: the logbook import is switched on, but its sweep has not run for '
                            || 'more than 15 minutes. New import requests are refused until it runs again.';
begin
    perform public._t_switch_on();
    update public.logbook_import_config
       set webhook_url = 'https://example.test/owner-hook', last_sweep_at = now() - interval '20 minutes';

    -- the first call is an overview
    v := public._t_overview(a);
    select count(*) into n from net._test_calls;
    assert n = 1, 'FAIL: (G1) the first overview in a stale spell recorded ' || n || ' pings';
    assert (select url from net._test_calls) = 'https://example.test/owner-hook',
        'FAIL: (G1) the ping did not go to the address in the config row';
    select body into v_body from net._test_calls;
    assert v_body = jsonb_build_object('content', v_message, 'text', v_message, 'event', 'logbook_import_sweep_stale'),
        'FAIL: (G1) the ping is not the fixed message under content and text: ' || v_body::text;
    assert v_body::text !~* '[0-9a-f]{8}-[0-9a-f]{4}' and position(left(a::text, 8) in v_body::text) = 0,
        'FAIL: (G1) the ping carries an id';
    assert (select stale_ping_at = now() from public.logbook_import_config), 'FAIL: (G1) the ping was not noted in the config row';

    -- further calls in the same spell: an overview, a request, another person's overview
    v := public._t_overview(a);
    v := public._t_request(a, gen_random_uuid());
    assert v = '{"result": "switched_off"}'::jsonb, 'FAIL: (G1) ' || v::text;
    v := public._t_overview(c);
    select count(*) into n from net._test_calls;
    assert n = 1, 'FAIL: (G1) a second call in the same stale spell pinged again (' || n || ' pings)';

    -- the sweep ran after that ping and has gone stale again: a new spell, one new ping
    update public.logbook_import_config
       set stale_ping_at = now() - interval '2 hours', last_sweep_at = now() - interval '1 hour';
    v := public._t_request(a, gen_random_uuid());       -- this time the first call is a request
    assert v = '{"result": "switched_off"}'::jsonb, 'FAIL: (G1) ' || v::text;
    v := public._t_overview(a);
    select count(*) into n from net._test_calls;
    assert n = 2, 'FAIL: (G1) a new stale spell did not ping exactly once more (' || n || ' pings in all)';

    -- pinged after the last sweep: the same spell, however long ago
    update public.logbook_import_config
       set stale_ping_at = now() - interval '1 hour', last_sweep_at = now() - interval '2 hours';
    v := public._t_overview(a);
    -- a fresh sweep, or the switch off: nothing to say
    update public.logbook_import_config set stale_ping_at = null, last_sweep_at = now();
    v := public._t_overview(a);
    update public.logbook_import_config set enabled = false, last_sweep_at = now() - interval '3 hours';
    v := public._t_overview(a);
    v := public._t_request(a, gen_random_uuid());
    select count(*) into n from net._test_calls;
    assert n = 2, 'FAIL: (G1) a ping was sent in the same spell, with a fresh sweep, or with the switch off (' || n || ' in all)';

    -- a request by an account that is not invited answers before the switch is looked at
    update public.logbook_import_config set enabled = true, stale_ping_at = null;
    v := public._t_request(c, gen_random_uuid());
    assert v = '{"result": "not_invited"}'::jsonb, 'FAIL: (G1) ' || v::text;
    select count(*) into n from net._test_calls;
    assert n = 2, 'FAIL: (G1) a request by an account that is not invited pinged';
    -- its overview does look, like anyone's
    v := public._t_overview(c);
    select count(*) into n from net._test_calls;
    assert n = 3, 'FAIL: (G1) the overview of an account that is not invited did not ping for a stale sweep';
    raise notice 'PASS: (G1) a stale sweep with the switch on pings the owner once per stale spell, from an overview or a request, with one fixed sentence as content and text and no id in it';
    perform public._t_end('G1');
end $$;

-- (G2) With no address nothing is posted and everything else works. A post that raises undoes
-- nothing. The helper says nothing for an event it does not know.
do $$
declare
    a uuid := public._t_person();
    v jsonb; n int;
begin
    perform public._t_switch_on();
    -- no address
    update public.logbook_import_config set last_sweep_at = now() - interval '20 minutes';
    v := public._t_overview(a);
    assert v ->> 'available' = 'false', 'FAIL: (G2) ' || v::text;
    update public.logbook_import_config set webhook_url = '   ', stale_ping_at = null;
    v := public._t_overview(a);
    select count(*) into n from net._test_calls;
    assert n = 0, 'FAIL: (G2) a ping was posted with no address (' || n || ')';

    -- a post that raises: pg_net is not there at all
    update public.logbook_import_config set webhook_url = 'https://example.test/owner-hook', stale_ping_at = null;
    alter schema net rename to _net_gone;
    v := public._t_overview(a);
    assert v ->> 'available' = 'false' and v -> 'open_job' = 'null'::jsonb,
        'FAIL: (G2) the overview did not answer when the post raised: ' || v::text;
    update public.logbook_import_config set stale_ping_at = null;
    v := public._t_request(a, gen_random_uuid());
    assert v = '{"result": "switched_off"}'::jsonb, 'FAIL: (G2) the request did not answer when the post raised: ' || v::text;
    assert (select stale_ping_at = now() from public.logbook_import_config),
        'FAIL: (G2) a post that raised undid the note in the config row';
    alter schema _net_gone rename to net;
    select count(*) into n from net._test_calls;
    assert n = 0, 'FAIL: (G2) setup: the post that was meant to raise was recorded';

    -- the helper itself, as the owner: a known event posts, an unknown one and none do not
    perform public.logbook_import_ping_owner('sweep_stale');
    perform public.logbook_import_ping_owner('something_else');
    perform public.logbook_import_ping_owner(null);
    select count(*) into n from net._test_calls;
    assert n = 1, 'FAIL: (G2) the helper posted ' || n || ' times for one known event, one unknown and none';
    raise notice 'PASS: (G2) no address, no post; a post that raises undoes nothing and the functions still answer; the helper posts only for an event it knows';
    perform public._t_end('G2');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (I) Only at READ COMMITTED
-- Each function takes the person's lock and then reads and counts. That is sound only when a
-- statement sees what was committed while it waited for the lock, which is READ COMMITTED. Under
-- a frozen snapshot the functions raise instead of deciding on stale rows: a fault in the setup,
-- not an answer. The refusal that needs no lock (no user id) still comes back.
begin isolation level repeatable read;
do $$
declare
    a uuid := public._t_person();
    v_job uuid := public._t_job(a, 'queued');
    v jsonb; v_sql text; v_before jsonb;
begin
    perform public._t_switch_on();
    v_before := public._t_state();
    assert public._t_overview(null) = public._t_empty_overview()
       and public._t_request(null, gen_random_uuid()) = '{"result": "not_invited"}'::jsonb
       and public._t_cancel(null, v_job) = '{"result": "not_waiting"}'::jsonb,
        'FAIL: (I) a call with no user id at REPEATABLE READ did not get the plain refusal';
    foreach v_sql in array array[
        $q$select public.logbook_import_overview()$q$,
        format($q$select public.request_logbook_import(%L, 'key-1', %L)$q$, gen_random_uuid(), public._t_sealed()),
        format($q$select public.cancel_logbook_import(%L)$q$, v_job)
    ] loop
        begin
            v := public._t_as(a, v_sql);
            raise exception 'FAIL: (I) ran at REPEATABLE READ: % answered %', v_sql, v;
        exception when invalid_transaction_state then null;
        end;
    end loop;
    begin
        perform public._t_seen(a, v_job);
        raise exception 'FAIL: (I) the seen mark ran at REPEATABLE READ';
    exception when invalid_transaction_state then null;
    end;
    assert public._t_state() = v_before, 'FAIL: (I) a call refused for its isolation level changed something';
    raise notice 'PASS: (I) above READ COMMITTED the four functions raise instead of deciding on a frozen snapshot, and change nothing';
end $$;
rollback;

-- (I2) The lock helper never runs on without a lock: handed no person, it raises. (Each of the
-- four functions answers a caller with no user id before it gets that far; this is the layer
-- under that.)
do $$
begin
    begin
        perform public.logbook_import_lock_person(null);
        raise exception 'FAIL: (I2) the lock helper ran with no person, and so without a lock';
    exception when null_value_not_allowed then null;
    end;
    raise notice 'PASS: (I2) the lock helper raises when it is handed no person';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (L) Races, over two real connections
-- Everything above ran one call at a time. Here connection ONE stops in the middle of a call (an
-- open transaction) while connection TWO makes a competing call. dblink ships with Postgres
-- (contrib); the connections are plain local ones. A connection is a signed-in account when it
-- is given one, and the table owner when not.
create extension if not exists dblink;

create function public._t_connect(p_first_uid uuid, p_second_uid uuid) returns void
    language plpgsql
as $f$
declare
    v_conninfo constant text := format('host=%s port=%s dbname=%s user=%s',
        split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'),
        current_database(), session_user);
begin
    if not ('one' = any (coalesce(dblink_get_connections(), '{}'))) then
        perform dblink_connect('one', v_conninfo);
        perform dblink_connect('two', v_conninfo);
    end if;
    perform dblink_exec('one', case when p_first_uid is null then 'reset role' else 'set role authenticated' end);
    perform dblink_exec('one', format('set test.uid = %L', coalesce(p_first_uid::text, '')));
    perform dblink_exec('two', case when p_second_uid is null then 'reset role' else 'set role authenticated' end);
    perform dblink_exec('two', format('set test.uid = %L', coalesce(p_second_uid::text, '')));
    perform dblink_exec('two', 'set statement_timeout = ''20s''');
end $f$;

-- _t_race: runs the first statement on ONE inside a transaction and leaves it open, sends the
-- second on TWO, waits until TWO is queued behind a lock (and fails if it never is: a call that
-- does not wait was not serialized), commits ONE and hands back both answers. Each statement
-- returns one jsonb value.
create function public._t_race(p_first_uid uuid, p_first text, p_second_uid uuid, p_second text,
                               out first_answer jsonb, out second_answer jsonb)
    language plpgsql
as $f$
declare i int;
begin
    perform public._t_connect(p_first_uid, p_second_uid);
    perform dblink_exec('one', 'begin');
    select t.v into first_answer from dblink('one', p_first) as t(v jsonb);
    perform dblink_send_query('two', p_second);
    for i in 1 .. 400 loop
        exit when exists (select 1 from pg_locks
                          where not granted and locktype in ('advisory', 'transactionid', 'tuple'));
        if i = 400 then
            perform dblink_exec('one', 'rollback');
            raise exception 'FAIL: the competing call did not wait (it ran alongside the open one)';
        end if;
        perform pg_sleep(0.025);
    end loop;
    perform dblink_exec('one', 'commit');
    select t.v into second_answer from dblink_get_result('two') as t(v jsonb);
    perform * from dblink_get_result('two') as t(v jsonb);   -- drained, so TWO can be used again
end $f$;

-- _t_alongside: the opposite. Runs the first statement on ONE inside a transaction and leaves it
-- open, then runs the second on TWO to its end WHILE ONE IS STILL OPEN, and only then commits
-- ONE. If TWO waited for ONE it could never finish (ONE commits after it), so it would run into
-- its statement timeout, and that is the failure.
create function public._t_alongside(p_first_uid uuid, p_first text, p_second_uid uuid, p_second text,
                                    out first_answer jsonb, out second_answer jsonb)
    language plpgsql
as $f$
begin
    perform public._t_connect(p_first_uid, p_second_uid);
    perform dblink_exec('one', 'begin');
    select t.v into first_answer from dblink('one', p_first) as t(v jsonb);
    begin
        select t.v into second_answer from dblink('two', p_second) as t(v jsonb);
    exception when others then
        perform dblink_exec('one', 'rollback');
        raise exception 'FAIL: the second call waited for the open one, or failed: %', sqlerrm;
    end;
    perform dblink_exec('one', 'commit');
end $f$;

-- What a race needs must be COMMITTED before it starts: the two connections see nothing the
-- block that runs them has not committed, and would wait on any row it still holds. So each
-- setup below is a statement of its own, outside the block.
insert into auth.users (id) values
    ('1a000000-0000-4000-8000-000000000001'), ('1a000000-0000-4000-8000-000000000002'),
    ('1a000000-0000-4000-8000-000000000003');
insert into public.profiles (id, display_name) values
    ('1a000000-0000-4000-8000-000000000001', 'Race one'), ('1a000000-0000-4000-8000-000000000002', 'Race two'),
    ('1a000000-0000-4000-8000-000000000003', 'Race three');
insert into public.logbook_import_access (user_id) values
    ('1a000000-0000-4000-8000-000000000001'), ('1a000000-0000-4000-8000-000000000002'),
    ('1a000000-0000-4000-8000-000000000003');
select public._t_switch_on();

-- (L1) Two requests at once for one person: exactly one request exists. The second waits for the
-- first (the per-person lock) and then finds it open.
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    r record;
begin
    select * into r from public._t_race(
        a, format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000001', 'key-1', %L)$q$, public._t_sealed()),
        a, format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000002', 'key-1', %L)$q$, public._t_sealed()));
    assert r.first_answer = '{"result": "ok"}'::jsonb, 'FAIL: (L1) the first of two requests at once: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "open_request"}'::jsonb,
        'FAIL: (L1) the second of two requests at once: ' || r.second_answer::text;
    assert (select count(*) from public.logbook_import_jobs where user_id = a) = 1
       and (select id = '1b000000-0000-4000-8000-000000000001' and status = 'queued'
            from public.logbook_import_jobs where user_id = a)
       and (select count(*) from public.logbook_import_secrets) = 1,
        'FAIL: (L1) two requests at once for one person did not leave exactly one request and one sealed login';
    raise notice 'PASS: (L1) of two requests at once for one person exactly one is accepted; the other waits and answers open_request';
end $$;

-- (L1b) The SAME request sent twice at once by one person (the button pressed twice, or a retry
-- while the first call is still on its way): both answer ok, and there is one request. This is
-- the per-person lock at work. Without it the second call would pass the "is it a retry" check
-- before the first had committed, and then be refused at the insert like another account's id.
delete from public.logbook_import_jobs;
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    r record;
begin
    select * into r from public._t_race(
        a, format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000008', 'key-1', %L)$q$, public._t_sealed()),
        a, format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000008', 'key-1', %L)$q$, public._t_sealed()));
    assert r.first_answer = '{"result": "ok"}'::jsonb and r.second_answer = '{"result": "ok"}'::jsonb,
        'FAIL: (L1b) one request sent twice at once: ' || r.first_answer::text || ' / ' || r.second_answer::text;
    assert (select count(*) from public.logbook_import_jobs where user_id = a) = 1
       and (select count(*) from public.logbook_import_secrets) = 1,
        'FAIL: (L1b) one request sent twice at once did not leave exactly one request and one sealed login';
    raise notice 'PASS: (L1b) one request sent twice at once by its person answers ok both times and is stored once';
end $$;

-- (L2) The same request id from two accounts at once: the first has it, the second is refused
-- and has nothing. Neither call raises.
delete from public.logbook_import_jobs;
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    b constant uuid := '1a000000-0000-4000-8000-000000000002';
    r record;
begin
    select * into r from public._t_race(
        b, format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000003', 'key-1', %L)$q$, public._t_sealed()),
        a, format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000003', 'key-1', %L)$q$, public._t_sealed()));
    assert r.first_answer = '{"result": "ok"}'::jsonb, 'FAIL: (L2) the first account''s request: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "update_app"}'::jsonb,
        'FAIL: (L2) the same request id from a second account at the same moment: ' || r.second_answer::text;
    assert (select count(*) from public.logbook_import_jobs) = 1
       and (select user_id = b from public.logbook_import_jobs where id = '1b000000-0000-4000-8000-000000000003')
       and (select count(*) from public.logbook_import_secrets) = 1,
        'FAIL: (L2) the same request id from two accounts at once did not leave one request, the first account''s';
    raise notice 'PASS: (L2) one request id sent by two accounts at once belongs to the first; the second is refused with update_app and has no row';
end $$;

-- (L3) A cancel and a second request at once, for one person: the request waits for the cancel
-- and is then accepted, because nothing is open any more.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued') is not null as waiting_request_made;
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    r record;
begin
    select * into r from public._t_race(
        a, format($q$select public.cancel_logbook_import(%L)$q$, (select id from public.logbook_import_jobs where user_id = a)),
        a, format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000004', 'key-1', %L)$q$, public._t_sealed()));
    assert r.first_answer = '{"result": "ok"}'::jsonb, 'FAIL: (L3) the cancel: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "ok"}'::jsonb, 'FAIL: (L3) the request sent while the cancel ran: ' || r.second_answer::text;
    assert (select count(*) from public.logbook_import_jobs where user_id = a and status = 'canceled' and seen) = 1
       and (select count(*) from public.logbook_import_jobs where user_id = a and status = 'queued') = 1
       and (select array_agg(job_id) from public.logbook_import_secrets) = array['1b000000-0000-4000-8000-000000000004'::uuid],
        'FAIL: (L3) a cancel and a request at once did not leave one canceled request, one waiting one and its login alone';
    raise notice 'PASS: (L3) a request sent while the same person''s cancel runs waits for it and is then accepted';
end $$;

-- (L4) Two tidies at once over the same expired request: neither waits for the other, and the
-- request expires once.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '25 hours') is not null as old_request_made;
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    r record;
begin
    select * into r from public._t_alongside(
        null, $q$select public.logbook_import_tidy()$q$,
        null, $q$select public.logbook_import_tidy()$q$);
    assert r.first_answer = '{"expired": 1, "canceled": 0, "logins_deleted": 1, "silent": 0}'::jsonb,
        'FAIL: (L4) the first tidy: ' || r.first_answer::text;
    assert r.second_answer = '{"expired": 0, "canceled": 0, "logins_deleted": 0, "silent": 0}'::jsonb,
        'FAIL: (L4) the second tidy did not leave the rows the first one holds alone: ' || r.second_answer::text;
    assert (select count(*) from public.logbook_import_jobs where user_id = a and status = 'expired') = 1
       and (select count(*) from public.logbook_import_jobs) = 1
       and (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (L4) the request did not end expired with its login gone';
    raise notice 'PASS: (L4) two tidies at once over one expired request: neither waits for the other, and the request expires once';
end $$;

-- (L4b) The same for a waiting request whose invite is gone: of two tidies at once, one cancels
-- it, and the other leaves the row alone without waiting.
delete from public.logbook_import_jobs;
delete from public.logbook_import_access where user_id = '1a000000-0000-4000-8000-000000000003';
select public._t_job('1a000000-0000-4000-8000-000000000003', 'queued', '1 hour') is not null as uninvited_request_made;
do $$
declare
    c constant uuid := '1a000000-0000-4000-8000-000000000003';
    r record;
begin
    select * into r from public._t_alongside(
        null, $q$select public.logbook_import_tidy()$q$,
        null, $q$select public.logbook_import_tidy()$q$);
    assert r.first_answer = '{"expired": 0, "canceled": 1, "logins_deleted": 1, "silent": 0}'::jsonb,
        'FAIL: (L4b) the first tidy: ' || r.first_answer::text;
    assert r.second_answer = '{"expired": 0, "canceled": 0, "logins_deleted": 0, "silent": 0}'::jsonb,
        'FAIL: (L4b) the second tidy did not leave the row the first one holds alone: ' || r.second_answer::text;
    assert (select count(*) from public.logbook_import_jobs
            where user_id = c and status = 'canceled' and code = 'canceled_by_service') = 1
       and (select count(*) from public.logbook_import_jobs) = 1
       and (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (L4b) the request did not end canceled by the service with its login gone';
    raise notice 'PASS: (L4b) two tidies at once over one waiting request whose invite is gone: neither waits for the other, and the request is canceled once';
end $$;
insert into public.logbook_import_access (user_id) values ('1a000000-0000-4000-8000-000000000003');

-- (L4c) A running request that looks silent while someone else holds its row (a sign of life
-- arriving at that very moment): the tidy does not wait for it, fails nothing and leaves the
-- line running.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000002', 'running', '1 hour', p_beat_ago => '11 minutes')
       is not null as silent_request_made;
do $$
declare
    b constant uuid := '1a000000-0000-4000-8000-000000000002';
    r record;
begin
    select * into r from public._t_alongside(
        null, format($q$update public.logbook_import_jobs set heartbeat_at = now() where user_id = %L returning '{}'::jsonb$q$, b),
        null, $q$select public.logbook_import_tidy()$q$);
    assert r.second_answer = '{"expired": 0, "canceled": 0, "logins_deleted": 0, "silent": 0}'::jsonb,
        'FAIL: (L4c) a tidy beside a running request whose row is held: ' || r.second_answer::text;
    assert (select status = 'running' and heartbeat_at > now() - interval '1 minute'
            from public.logbook_import_jobs where user_id = b)
       and (select not line_stopped and stop_reason is null from public.logbook_import_config),
        'FAIL: (L4c) a running request whose row was held was failed, or the line stopped';
    raise notice 'PASS: (L4c) a tidy does not wait for a running request whose row someone holds: it fails nothing and the line keeps running';
end $$;

-- (L5) A person's overview does not wait for a tidy that is still open, nor for the config row
-- while someone holds it. A silent request is then simply left for the next tidy: a request is
-- never failed without the line being stopped with it.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000002', 'queued', '25 hours') is not null as old_request_made;
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    r record;
begin
    select * into r from public._t_alongside(
        null, $q$select public.logbook_import_tidy()$q$,
        a,    $q$select public.logbook_import_overview()$q$);
    assert r.first_answer ->> 'expired' = '1' and r.second_answer ->> 'available' = 'true',
        'FAIL: (L5) an overview beside an open tidy: ' || r.first_answer::text || ' / ' || r.second_answer::text;
end $$;
-- someone holds the config row; a request has been silent for 11 minutes
select public._t_job('1a000000-0000-4000-8000-000000000002', 'running', '1 hour', p_beat_ago => '11 minutes')
       is not null as silent_request_made;
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    b constant uuid := '1a000000-0000-4000-8000-000000000002';
    r record; v jsonb;
begin
    select * into r from public._t_alongside(
        null, $q$update public.logbook_import_config set stop_reason = stop_reason returning '{}'::jsonb$q$,
        a,    $q$select public.logbook_import_overview()$q$);
    assert r.second_answer ->> 'available' = 'true', 'FAIL: (L5) an overview while the config row is held: ' || r.second_answer::text;
    assert (select status = 'running' from public.logbook_import_jobs where user_id = b and status <> 'expired')
       and (select not line_stopped from public.logbook_import_config),
        'FAIL: (L5) with the config row held, the silent request was failed without the line being stopped';
    -- the next tidy, with the row free, does both
    v := public.logbook_import_tidy();
    assert v ->> 'silent' = '1'
       and (select status = 'failed' and code = 'service_error' from public.logbook_import_jobs
            where user_id = b and status <> 'expired')
       and (select line_stopped and stop_reason = 'silent_job' from public.logbook_import_config),
        'FAIL: (L5) the next tidy did not fail the silent request and stop the line: ' || v::text;
    raise notice 'PASS: (L5) an overview waits neither for an open tidy nor for a held config row; a silent request is failed only together with the line stop';
end $$;
update public.logbook_import_config set line_stopped = false, stop_reason = null;

-- (L6) The one-open index is the backstop under the per-person lock. A waiting request made for
-- the person by another path (here the owner, by hand, in a transaction still open) is invisible
-- to the person's own request, which passes every check and then meets the index. It waits, and
-- answers open_request: not a raised error, and no second request.
delete from public.logbook_import_jobs;
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    r record;
begin
    select * into r from public._t_race(
        null, format($q$insert into public.logbook_import_jobs (id, user_id)
                        values ('1b000000-0000-4000-8000-000000000005', %L) returning '{}'::jsonb$q$, a),
        a,    format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000006', 'key-1', %L)$q$, public._t_sealed()));
    assert r.second_answer = '{"result": "open_request"}'::jsonb,
        'FAIL: (L6) a request that met the one-open index: ' || r.second_answer::text;
    assert (select array_agg(id) from public.logbook_import_jobs where user_id = a)
           = array['1b000000-0000-4000-8000-000000000005'::uuid]
       and (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (L6) the refused request left a row or a sealed login';
    raise notice 'PASS: (L6) a request that passes every check and then meets the one-open index answers open_request and leaves nothing';
end $$;

-- (L7) The account is deleted while its request is on the way. The request waits for the
-- delete, is refused with not_invited, and nothing of the account is left.
delete from public.logbook_import_jobs;
do $$
declare
    c constant uuid := '1a000000-0000-4000-8000-000000000003';
    r record;
begin
    select * into r from public._t_race(
        null, format($q$delete from auth.users where id = %L returning '{}'::jsonb$q$, c),
        c,    format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000007', 'key-1', %L)$q$, public._t_sealed()));
    assert r.second_answer = '{"result": "not_invited"}'::jsonb,
        'FAIL: (L7) a request by an account deleted at that moment: ' || r.second_answer::text;
    assert not exists (select 1 from auth.users where id = c)
       and not exists (select 1 from public.logbook_import_jobs)
       and not exists (select 1 from public.logbook_import_secrets)
       and not exists (select 1 from public.logbook_import_access where user_id = c),
        'FAIL: (L7) something of the deleted account is left, or its request was stored';
    raise notice 'PASS: (L7) a request by an account that is deleted at that moment answers not_invited and stores nothing';
end $$;

-- (L8) Two people open the screen at the same moment while the sweep is stale: the owner is
-- told once, and the second call does not wait for the first.
delete from net._test_calls;
update public.logbook_import_config
   set webhook_url = 'https://example.test/owner-hook', last_sweep_at = now() - interval '20 minutes',
       stale_ping_at = null;
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    b constant uuid := '1a000000-0000-4000-8000-000000000002';
    r record;
begin
    select * into r from public._t_alongside(
        a, $q$select public.logbook_import_overview()$q$,
        b, $q$select public.logbook_import_overview()$q$);
    assert r.first_answer ->> 'available' = 'false' and r.second_answer ->> 'available' = 'false',
        'FAIL: (L8) two overviews at once with a stale sweep: ' || r.first_answer::text || ' / ' || r.second_answer::text;
    assert (select count(*) from net._test_calls) = 1,
        'FAIL: (L8) two overviews at once in one stale spell pinged ' || (select count(*) from net._test_calls) || ' times';
    assert (select stale_ping_at is not null from public.logbook_import_config),
        'FAIL: (L8) the ping was not noted in the config row';
    raise notice 'PASS: (L8) two overviews at once in one stale spell ping the owner once, and neither waits for the other';
end $$;

do $$ begin perform dblink_disconnect('one'); perform dblink_disconnect('two'); end $$;
select public._t_end('L');
delete from auth.users where id in ('1a000000-0000-4000-8000-000000000001', '1a000000-0000-4000-8000-000000000002');

-- ─────────────────────────────────────────────────────────────────────────────
-- (D) Deleting an account
-- public.delete_user() deletes the caller's row in auth.users and is not changed by this
-- migration, so everything the import keeps about a person must follow that row.
do $$
declare
    d   uuid := public._t_person();
    e   uuid := public._t_person();     -- stays: nothing of E may go with D
    svc uuid := public._t_person(false);
    v_job_e uuid; v jsonb; c0 public.logbook_import_config; c1 public.logbook_import_config;
begin
    perform public._t_switch_on();
    update public.logbook_import_config set service_user_id = svc;
    perform public._t_job(d, 'succeeded', '2 days', p_counts => '{"added": 1}');
    perform public._t_job(d, 'failed', '1 day', 'login_rejected');
    v := public._t_request(d, gen_random_uuid());
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (D) setup: ' || v::text;
    insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, climb)
    values (gen_random_uuid(), d, 7, 40, repeat('0', 64), '{"kind": "send"}');
    insert into public.ascents (id, user_id, date, source_catalog_id, sent, board_layout_id, imported)
    values (gen_random_uuid(), d, now(), 'prob-d', true, 7, true);
    v_job_e := gen_random_uuid();
    v := public._t_request(e, v_job_e);
    insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, climb)
    values (gen_random_uuid(), e, 7, 40, repeat('0', 64), '{"kind": "send"}');
    assert (select count(*) from public.logbook_import_secrets) = 2
       and (select count(*) from public.logbook_import_jobs where user_id = d) = 3,
        'FAIL: (D) setup';

    delete from auth.users where id = d;      -- what delete_user() does for its caller
    assert not exists (select 1 from public.logbook_import_jobs where user_id = d)
       and not exists (select 1 from public.logbook_import_access where user_id = d)
       and not exists (select 1 from public.logbook_import_waiting where user_id = d)
       and not exists (select 1 from public.ascents where user_id = d)
       and not exists (select 1 from public.profiles where id = d),
        'FAIL: (D) a row of the deleted account is still there';
    assert (select array_agg(job_id) from public.logbook_import_secrets) = array[v_job_e],
        'FAIL: (D) the deleted account''s sealed login is still there, or another account''s went with it';
    assert (select count(*) from public.logbook_import_jobs where user_id = e) = 1
       and exists (select 1 from public.logbook_import_access where user_id = e)
       and (select count(*) from public.logbook_import_waiting where user_id = e) = 1,
        'FAIL: (D) deleting one account removed something of another';

    -- The service's account is a plain id: deleting that account leaves the config row whole.
    select * into c0 from public.logbook_import_config;
    delete from auth.users where id = svc;
    select * into c1 from public.logbook_import_config;
    assert c1 = c0 and c1.service_user_id = svc and (select count(*) from public.logbook_import_config) = 1,
        'FAIL: (D) deleting the service''s account changed or removed the config row';
    raise notice 'PASS: (D) deleting an account removes its requests, its sealed login, its invite, its waiting climbs and its climbs, and nothing of anyone else; deleting the service''s account leaves the config row whole';
    perform public._t_end('D');
end $$;

\echo 'ALL 0021 LOGBOOK IMPORT JOBS ASSERTIONS PASSED'
