-- Assertions for 0024_logbook_import_jobs.sql. Run after stub_supabase.sql +
-- stub_default_privileges.sql + 0002 + 0006 + 0007 + stub_realtime.sql + 0012 +
-- stub_extensions.sql + stub_cron.sql + 0024 + 0024_logbook_import_jobs_between_runs.sql + 0024
-- (see run_rls_test.sh). 0025 is NOT in this chain: nothing in 0024 may need it. The runner's
-- post-migration grant block deliberately does not name the import's tables: they are created
-- with Supabase's default grants (the stub), and the migration's own REVOKEs and GRANTs are
-- what these assertions exercise.
--
-- The runner also runs this file on a chain that ends in 0025 and 0028, which replaces eight of
-- 0024's functions: with 0028's switch off everything here must hold there too. Where 0025 and
-- 0028 add a column, a function or a key, the assertion says so and leaves it to their suites.
--
-- Behaviours under test:
--   (0)  The harness: Supabase's default privileges are in force, and the pg_cron and pg_net
--        stubs do what the assertions below rely on.
--   (R)  Safe to run twice: the second application of the file changed nothing in a database
--        that was in use (the switch on, a waiting request with its sealed login, a finished
--        import, a waiting climb, climbs in the logbook). The two triggers and the policy for
--        listening are there once each, the second application posted nothing and nudged
--        nobody, and the sweep is scheduled once, every 5 minutes. (That the first application
--        added the column on ascents LAST is checked between the two, in the between-runs
--        file.)
--   (S)  Table shape, defaults, checks and foreign keys are the fixed contract. Every table
--        goes when its account goes; the service's account is a plain id.
--   (P)  Privileges. anon reads and writes nothing. A signed-in person reads their own request
--        rows and nothing else, and writes nothing. The service role holds nothing on the
--        sealed logins and does not run the sweep. PUBLIC and anon execute nothing; a
--        signed-in caller executes the four functions for a person and the seven for the
--        import service, and none of the private helpers. Row level security is a second
--        layer, the helpers have no rights of their own, and the seven refuse a caller with no
--        user id by themselves. No function of the file has a DELETE or an UPDATE without a
--        WHERE clause, which a hosted project refuses on the connections the API uses (P7).
--   (N)  The named safety properties:
--          (N1) no API role can read a sealed login;
--          (N2) no account can read or change another's request, invite or climbs through any
--               function of this file;
--          (N3) a person cannot set the invite;
--          (N4) a sealed login cannot outlive 24 hours as long as a person makes one call;
--          (N4b) nor as long as the scheduler or the import service makes one call.
--   (A)  Asking: who the import is available to (the invite, the switch, a sweep that went
--        stale), an accepted request, the refusals and the order they come in, a retry.
--   (C)  Cancelling, and what stays reachable when the switch goes off or the invite goes.
--   (T)  Tidying: expiry after 24 hours, a request whose invite is gone, a sealed login without
--        a waiting request, a running request that went silent. Never waiting on another caller.
--   (V)  The import service's seven functions: only the account the config row names may call
--        them (V0); the peek (V1); the pickup, what it hands over and when it hands over
--        nothing (V2 to V2f), and what follows when a running request goes with its account
--        (V2g); the stage and the sign of life (V3); a failure and what it does to the line
--        (V4); stopping and opening the line (V5); the emergency stop (V6).
--   (W)  The sweep: the tidy and the stamp, together or not at all.
--   (O)  The overview: the whole answer, the seen mark, counts that are the caller's own.
--   (G)  The owner ping: a stale sweep once per stale spell (G1, G2); a new request, a failure
--        on our side, an expiry, a silent request and a stop by the import service, one post
--        each (G3 to G6); the mark that tells a silent request from a reported failure names
--        its transaction, so nothing left in the setting is taken for it (G5b); fixed
--        sentences with no id and no name; nothing for a rejected login or a cancel; and a
--        post that fails undoes nothing (G7, G8).
--   (B)  The live nudge: one private, empty broadcast on the person's own topic for every new
--        request row and every change of status or stage; who may listen, and that a topic
--        that is not well formed is closed without raising; a nudge that fails undoes nothing.
--   (I)  Only at READ COMMITTED: under a frozen snapshot the functions raise.
--   (L)  Races, over two and three real connections: two requests, two tidies, two pickups, a
--        pickup beside a cancel, the emergency stop beside a request, a cancel and a pickup.
--        An overview that a request's ending falls into the middle of: the answer is one
--        moment, whole (L26). And a report by the import service that arrives while a tidy is
--        failing the same silent request (L27).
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

-- Is this the chain that ends in 0028?
create function public._t_has_0028() returns boolean
    language sql stable
as $f$ select to_regprocedure('public.logbook_import_is_open()') is not null $f$;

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
-- Between the two applications of 0024 the runner loaded
-- 0024_logbook_import_jobs_between_runs.sql. It checked that the first application left the
-- import switched off, then put the database in use and kept a picture of it. The second
-- application ran on top of that, and must have changed none of it.
do $$
begin
    assert to_regclass('public._t_rerun_before') is not null,
        'FAIL: the between-runs seed did not run (is 0024_logbook_import_jobs_between_runs.sql in the chain, '
        'between the two applications of 0024?)';
    assert public._t_state() = (select state from public._t_rerun_before),
        'FAIL: (R) the second application of 0024 changed data. Before: '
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
    raise notice 'PASS: (R) applying 0024 a second time, on a database in use, changed no row: the switch, the config, the invite, the requests, the sealed login, the waiting climb and the logbook are as they were';
end $$;

-- (Rb) The two triggers on the request rows and the policy for listening are there once each
-- after two applications. And the second application said nothing to anyone: what was posted
-- and sent is exactly what the three request rows of the between-runs seed caused when they
-- were added, by hand, after the first application: one post for the one waiting request, and
-- one nudge per row to the person they belong to.
do $$
declare v_triggers text[]; v_events text[]; v_topics text[];
begin
    select array_agg(pg_get_triggerdef(tg.oid) order by tg.tgname) into v_triggers
    from pg_trigger tg where tg.tgrelid = 'public.logbook_import_jobs'::regclass and not tg.tgisinternal
      and not (public._t_has_0028() and tg.tgname in ('logbook_import_jobs_gone', 'logbook_import_jobs_row_ends'));
    assert v_triggers = array[
        'CREATE TRIGGER logbook_import_jobs_nudge AFTER INSERT OR UPDATE OF status, stage ON public.logbook_import_jobs FOR EACH ROW EXECUTE FUNCTION logbook_import_jobs_nudge()',
        'CREATE TRIGGER logbook_import_jobs_ping AFTER INSERT OR UPDATE OF status ON public.logbook_import_jobs FOR EACH ROW EXECUTE FUNCTION logbook_import_jobs_ping()'],
        'FAIL: (Rb) the triggers on the request rows are not exactly the nudge and the ping, once each: ' || coalesce(v_triggers::text, '<none>');
    assert (select count(*) from pg_policies p where p.schemaname = 'realtime' and p.tablename = 'messages'
              and p.policyname = 'People receive their own logbook import nudges') = 1,
        'FAIL: (Rb) the policy for listening is not there exactly once';

    select array_agg(c.body ->> 'event' order by c.id) into v_events from net._test_calls c;
    assert v_events = array['logbook_import_new_request']
       and (select c.url = 'https://example.test/rerun-hook' from net._test_calls c),
        'FAIL: (Rb) what was posted is not the one post for the waiting request of the between-runs seed: ' || coalesce(v_events::text, '<nothing>');
    select array_agg(m.topic order by m.id) into v_topics from realtime.messages m;
    assert v_topics = array['logbook-import:0e000000-0000-4000-8000-000000000001',
                            'logbook-import:0e000000-0000-4000-8000-000000000001',
                            'logbook-import:0e000000-0000-4000-8000-000000000001'],
        'FAIL: (Rb) what was sent is not one nudge for each of the three request rows of the between-runs seed: ' || coalesce(v_topics::text, '<nothing>');
    delete from net._test_calls;
    delete from realtime.messages;
    raise notice 'PASS: (Rb) after two applications the request rows have the nudge and the ping trigger once each and the policy for listening is there once; the second application posted nothing and nudged nobody';
end $$;

-- (Rc) The schedule. Each application asked the scheduler for the sweep under one fixed name,
-- every 5 minutes, and never took a job away: after two applications there is ONE job. Its
-- command is run here as the scheduler would run it, and it is the sweep: the stamp moves.
do $$
declare v_calls text[]; v_command text;
begin
    select array_agg(c.fn order by c.id) into v_calls from cron._test_calls c where c.job_name like 'logbook_import_sweep%';
    assert v_calls = array['schedule', 'schedule'],
        'FAIL: (Rc) two applications of 0024 did not ask the scheduler for the sweep exactly twice, and for nothing else: '
        || coalesce(v_calls::text, '<no call>');
    assert (select count(*) from cron.job j where j.jobname = 'logbook_import_sweep') = 1,
        'FAIL: (Rc) there is not exactly one scheduled job named logbook_import_sweep';
    assert (select j.schedule = '*/5 * * * *' and j.active from cron.job j where j.jobname = 'logbook_import_sweep'),
        'FAIL: (Rc) the sweep is not scheduled every 5 minutes';
    assert (select count(*) from cron._test_calls c
            where c.job_name = 'logbook_import_sweep' and c.schedule = '*/5 * * * *'
              and c.command = 'select public.logbook_import_sweep()') = 2,
        'FAIL: (Rc) the two applications did not schedule the same thing';
    select j.command into v_command from cron.job j where j.jobname = 'logbook_import_sweep';
    assert v_command = 'select public.logbook_import_sweep()', 'FAIL: (Rc) the scheduled command: ' || v_command;
    update public.logbook_import_config set last_sweep_at = null;
    execute v_command;
    assert (select last_sweep_at = now() from public.logbook_import_config),
        'FAIL: (Rc) running the scheduled command did not stamp the sweep''s time';
    raise notice 'PASS: (Rc) two applications of 0024 leave one scheduled job, logbook_import_sweep, every 5 minutes; its command runs the sweep';
end $$;

-- That database is cleared the way an account goes: its rows follow it (D checks each table).
delete from auth.users
where id in ('0e000000-0000-4000-8000-000000000001', '0e000000-0000-4000-8000-000000000002');
update public.logbook_import_config
   set enabled = false, line_stopped = false, stop_reason = null, service_user_id = null,
       webhook_url = '', last_sweep_at = null, stale_ping_at = null, key_id = '';
delete from net._test_calls;       -- the sweep that (Rc) ran expired the seed's old request, which is news
delete from realtime.messages;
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
as $f$
    -- 0028 adds one key, which is false for everyone here.
    select case when public._t_has_0028() and v -> 'full' = 'false'::jsonb then v - 'full' else v end
    from public._t_as(p_uid, 'select public.logbook_import_overview()') as v
$f$;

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
-- tables are cleared, what the stubs recorded (owner pings, nudges) is cleared, and the config
-- row is put back as the migration made it.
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
    delete from realtime.messages;
    update public.logbook_import_config
       set enabled = false, line_stopped = false, stop_reason = null, service_user_id = null,
           webhook_url = '', last_sweep_at = null, stale_ping_at = null, key_id = '';
end $f$;

-- The import service's account: an ordinary account, not invited, that the config row names.
create function public._t_service() returns uuid
    language plpgsql
as $f$
declare v_id uuid := public._t_person(false);
begin
    update public.logbook_import_config set service_user_id = v_id;
    return v_id;
end $f$;

-- _t_try(account, statement[, role]): like _t_as, for a statement that may raise. Hands back
-- 'answered: <the jsonb value>', or '<SQLSTATE>: <message>' when the statement raised.
create function public._t_try(p_uid uuid, p_sql text, p_role text default 'authenticated') returns text
    language plpgsql
as $f$
declare v jsonb; v_state text; v_msg text;
begin
    perform set_config('test.uid', coalesce(p_uid::text, ''), true);
    execute format('set local role %I', p_role);
    begin
        execute p_sql into v;
    exception when others then
        get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text;
        reset role;
        perform set_config('test.uid', '', true);
        return v_state || ': ' || v_msg;
    end;
    reset role;
    perform set_config('test.uid', '', true);
    return 'answered: ' || coalesce(v::text, 'null');
end $f$;

-- The seven functions of the import service, each as one statement that hands back one jsonb
-- value, so that _t_as, _t_try and the two-connection helpers can all run them. A pickup comes
-- back the way the API answers it: a list of rows, empty when nothing was handed over. The two
-- functions that return nothing come back as `true`.
create function public._t_sql_peek() returns text
    language sql immutable
as $f$ select 'select public.logbook_import_peek()' $f$;

create function public._t_sql_claim() returns text
    language sql immutable
as $f$ select 'select coalesce(jsonb_agg(to_jsonb(c)), ''[]''::jsonb) from public.logbook_import_claim() c' $f$;

create function public._t_sql_stage(p_job uuid, p_stage text) returns text
    language sql immutable
as $f$ select format('select public.logbook_import_stage(%L, %L)', p_job, p_stage) $f$;

create function public._t_sql_fail(p_job uuid, p_code text) returns text
    language sql immutable
as $f$ select format('select public.logbook_import_fail(%L, %L)', p_job, p_code) $f$;

create function public._t_sql_stop(p_reason text) returns text
    language sql immutable
as $f$ select format('select to_jsonb(public.logbook_import_stop_line(%L) is not null)', p_reason) $f$;

create function public._t_sql_resume() returns text
    language sql immutable
as $f$ select 'select to_jsonb(public.logbook_import_resume_line() is not null)' $f$;

create function public._t_sql_estop() returns text
    language sql immutable
as $f$ select 'select public.logbook_import_emergency_stop()' $f$;

create function public._t_peek(p_svc uuid) returns jsonb
    language sql
as $f$ select public._t_as(p_svc, public._t_sql_peek()) $f$;

create function public._t_claim(p_svc uuid) returns jsonb
    language sql
as $f$ select public._t_as(p_svc, public._t_sql_claim()) $f$;

create function public._t_stage(p_svc uuid, p_job uuid, p_stage text) returns jsonb
    language sql
as $f$ select public._t_as(p_svc, public._t_sql_stage(p_job, p_stage)) $f$;

create function public._t_fail(p_svc uuid, p_job uuid, p_code text) returns jsonb
    language sql
as $f$ select public._t_as(p_svc, public._t_sql_fail(p_job, p_code)) $f$;

create function public._t_stop(p_svc uuid, p_reason text) returns jsonb
    language sql
as $f$ select public._t_as(p_svc, public._t_sql_stop(p_reason)) $f$;

create function public._t_resume(p_svc uuid) returns jsonb
    language sql
as $f$ select public._t_as(p_svc, public._t_sql_resume()) $f$;

create function public._t_estop(p_svc uuid) returns jsonb
    language sql
as $f$ select public._t_as(p_svc, public._t_sql_estop()) $f$;

-- The owner pings. _t_ping_body(event) is the whole body the owner is sent for that event, the
-- sentences written down here a second time, so that what the migration sends is compared with
-- something this file states. _t_pings() is every body posted so far, oldest first.
create function public._t_ping_body(p_event text) returns jsonb
    language sql immutable
as $f$
    select jsonb_build_object('content', s.m, 'text', s.m, 'event', 'logbook_import_' || p_event)
    from (select case
        when p_event = 'new_request' then
            'Boardhang: a new logbook import request is waiting.'
        when p_event = 'expired' then
            'Boardhang: a logbook import request waited 24 hours without being picked up and has expired.'
        when p_event = 'login_unclear' then
            'Boardhang: a logbook import failed because the sign-in gave no clear answer (login_unclear). The line of waiting requests is stopped.'
        when p_event = 'service_error' then
            'Boardhang: a logbook import failed on our side (service_error). The line of waiting requests is stopped.'
        when p_event = 'silent_job' then
            'Boardhang: a running logbook import gave no sign of life for 10 minutes and was failed (silent_job). The line of waiting requests is stopped.'
        when p_event like 'stopped\_%' then
            'Boardhang: the import service stopped the line of waiting logbook import requests (' || substr(p_event, 9) || ').'
    end) s(m)
$f$;

create function public._t_pings() returns jsonb
    language sql
as $f$ select coalesce(jsonb_agg(c.body order by c.id), '[]'::jsonb) from net._test_calls c $f$;

-- The live nudges. _t_nudges() is the topic of every broadcast sent so far, oldest first.
-- _t_receives(account, topic[, role]) is how many broadcasts that account may read when it
-- listens on that topic: 0 means the topic is closed to it, -1 that the check itself raised.
create function public._t_nudges() returns text[]
    language sql
as $f$ select coalesce(array_agg(m.topic order by m.id), '{}') from realtime.messages m $f$;

create function public._t_receives(p_uid uuid, p_topic text, p_role text default 'authenticated') returns int
    language plpgsql
as $f$
declare n int;
begin
    perform set_config('test.uid', coalesce(p_uid::text, ''), true);
    perform set_config('realtime.topic', coalesce(p_topic, ''), true);
    execute format('set local role %I', p_role);
    begin
        select count(*) into n from realtime.messages;
    exception when others then
        n := -1;
    end;
    reset role;
    perform set_config('test.uid', '', true);
    perform set_config('realtime.topic', '', true);
    return n;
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
        ('logbook_import_waiting', 'hold_key', 'text', false),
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
          and not (public._t_has_0028()
                   and (c.relname = 'logbook_import_day_gone'
                        or a.attname in ('id_secret', 'open_to_all', 'daily_limit', 'full_ping_at', 'row_code', 'row_user')))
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
          and not (public._t_has_0028() and a.attname in ('id_secret', 'open_to_all', 'daily_limit'))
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

    -- A waiting climb finds its problem by the catalog id it came with or by the fingerprint of
    -- the problem's holds. It may lack one of the two, never both, and an empty text counts as
    -- none: with neither, nothing could ever find its problem. One check on the table says so,
    -- under a name of its own.
    begin
        insert into public.logbook_import_waiting (id, user_id, layout_id, angle, climb)
        values (gen_random_uuid(), a, 7, 40, '{}');
        raise exception 'FAIL: (S) a waiting climb with neither a catalog id nor a fingerprint was accepted';
    exception when check_violation then null;
    end;
    begin
        insert into public.logbook_import_waiting (id, user_id, source_catalog_id, layout_id, angle, hold_key, climb)
        values (gen_random_uuid(), a, '', 7, 40, '', '{}');
        raise exception 'FAIL: (S) a waiting climb with an empty catalog id and an empty fingerprint was accepted';
    exception when check_violation then null;
    end;
    begin
        insert into public.logbook_import_waiting (id, user_id, source_catalog_id, layout_id, angle, hold_key, climb)
        values (gen_random_uuid(), a, null, 7, 40, '', '{}');
        raise exception 'FAIL: (S) a waiting climb with no catalog id and an empty fingerprint was accepted';
    exception when check_violation then null;
    end;
    begin
        insert into public.logbook_import_waiting (id, user_id, source_catalog_id, layout_id, angle, hold_key, climb)
        values (gen_random_uuid(), a, 'a-catalog-id', 7, 40, repeat('a', 64), '{}');
        update public.logbook_import_waiting set source_catalog_id = null, hold_key = null where user_id = a;
        raise exception 'FAIL: (S) an update took both the catalog id and the fingerprint off a waiting climb';
    exception when check_violation then null;
    end;
    insert into public.logbook_import_waiting (id, user_id, source_catalog_id, layout_id, angle, hold_key, climb) values
        (gen_random_uuid(), a, 'a-catalog-id', 7, 40, null, '{}'),
        (gen_random_uuid(), a, null, 7, 40, repeat('a', 64), '{}'),
        (gen_random_uuid(), a, 'a-catalog-id', 7, 40, repeat('a', 64), '{}');
    assert (select count(*) from public.logbook_import_waiting where user_id = a) = 3,
        'FAIL: (S) a waiting climb with a catalog id alone, a fingerprint alone, or both, was not accepted';
    assert (select count(*) from pg_constraint
            where contype = 'c' and conrelid = 'public.logbook_import_waiting'::regclass) = 1
       and exists (select 1 from pg_constraint
                   where conname = 'logbook_import_waiting_id_or_fingerprint' and contype = 'c' and convalidated
                     and conrelid = 'public.logbook_import_waiting'::regclass),
        'FAIL: (S) the waiting table does not have exactly one check, named logbook_import_waiting_id_or_fingerprint';

    -- request_logbook_import() tells three collisions apart by the name of what was violated,
    -- so these three names are part of the contract too.
    assert exists (select 1 from pg_constraint where conname = 'logbook_import_jobs_pkey' and contype = 'p'
                   and conrelid = 'public.logbook_import_jobs'::regclass)
       and exists (select 1 from pg_constraint where conname = 'logbook_import_jobs_user_id_fkey' and contype = 'f'
                   and conrelid = 'public.logbook_import_jobs'::regclass)
       and to_regclass('public.logbook_import_jobs_one_open') is not null,
        'FAIL: (S) the primary key, the account foreign key or the one-open index of logbook_import_jobs does not have the name the request function matches on';
    raise notice 'PASS: (S) status and stage are checked; one open request per person by a unique index; four cascading foreign keys and none on the service''s account; a waiting climb has a catalog id or a fingerprint, and may lack one of the two';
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
    -- The service role. On the sealed logins it must hold NOTHING, and the migration is what
    -- sees to that: between the two applications the role was granted every privilege on that
    -- table (0024_logbook_import_jobs_between_runs.sql, which also saw it read a sealed login),
    -- so what is checked here is the second application's REVOKE. On the other four tables the
    -- migration hands that role nothing: it has no default grants in this harness
    -- (stub_default_privileges.sql), so anything it held there would be a GRANT written in the
    -- migration. Nothing in the import uses that role.
    foreach t in array array['logbook_import_config', 'logbook_import_access', 'logbook_import_jobs',
                             'logbook_import_secrets', 'logbook_import_waiting'] loop
        foreach p in array array['select', 'insert', 'update', 'delete', 'truncate', 'references', 'trigger'] loop
            assert not has_table_privilege('service_role', 'public.' || t, p),
                format('FAIL: (P1) the service role holds %s on %s', p, t);
        end loop;
        foreach p in array array['select', 'insert', 'update', 'references'] loop
            assert not has_any_column_privilege('service_role', 'public.' || t, p),
                format('FAIL: (P1) the service role holds a column-level %s on %s', p, t);
        end loop;
    end loop;
    raise notice 'PASS: (P1) the only client privilege on the five tables is SELECT on logbook_import_jobs for authenticated; the service role holds nothing on the sealed logins (taken away by the migration) and is granted nothing on the other four';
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
declare f text; v_names text[];
begin
    -- The four functions for a signed-in person, and the functions for the import service
    -- (which signs in as an ordinary account, so the grant is to `authenticated` and the
    -- function itself tells the service from everyone else: see (V0)). Not PUBLIC, not anon.
    foreach f in array array[
        'public.logbook_import_overview()',
        'public.request_logbook_import(uuid, text, text)',
        'public.cancel_logbook_import(uuid)',
        'public.logbook_import_mark_seen(uuid)',
        'public.logbook_import_peek()',
        'public.logbook_import_claim()',
        'public.logbook_import_stage(uuid, text)',
        'public.logbook_import_fail(uuid, text)',
        'public.logbook_import_stop_line(text)',
        'public.logbook_import_resume_line()',
        'public.logbook_import_emergency_stop()'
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
    assert pg_get_function_result('public.logbook_import_peek()'::regprocedure) = 'jsonb'
       and pg_get_function_result('public.logbook_import_claim()'::regprocedure)
           = 'TABLE(job_id uuid, user_id uuid, key_id text, sealed text)'
       and pg_get_function_result('public.logbook_import_stage(uuid, text)'::regprocedure) = 'jsonb'
       and pg_get_function_result('public.logbook_import_fail(uuid, text)'::regprocedure) = 'jsonb'
       and pg_get_function_result('public.logbook_import_stop_line(text)'::regprocedure) = 'void'
       and pg_get_function_result('public.logbook_import_resume_line()'::regprocedure) = 'void'
       and pg_get_function_result('public.logbook_import_emergency_stop()'::regprocedure) = 'jsonb',
        'FAIL: (P3) a function for the import service does not return what the contract says';
    -- The API passes arguments by name, so the names are part of the contract.
    assert pg_get_function_identity_arguments('public.request_logbook_import(uuid, text, text)'::regprocedure)
           = 'p_job_id uuid, p_key_id text, p_sealed text'
       and pg_get_function_identity_arguments('public.cancel_logbook_import(uuid)'::regprocedure) = 'p_job_id uuid'
       and pg_get_function_identity_arguments('public.logbook_import_mark_seen(uuid)'::regprocedure) = 'p_job_id uuid'
       and pg_get_function_identity_arguments('public.logbook_import_stage(uuid, text)'::regprocedure) = 'p_job uuid, p_stage text'
       and pg_get_function_identity_arguments('public.logbook_import_fail(uuid, text)'::regprocedure) = 'p_job uuid, p_code text'
       and pg_get_function_identity_arguments('public.logbook_import_stop_line(text)'::regprocedure) = 'p_reason text',
        'FAIL: (P3) the argument names differ from the contract';

    -- The private helpers: no client role, and no rights of their own (they run as whoever
    -- calls them, which is one of the functions above, the scheduler or the owner).
    foreach f in array array[
        'public.logbook_import_lock_person(uuid)',
        'public.logbook_import_try_lock_person(uuid)',
        'public.logbook_import_ping_owner(text)',
        'public.logbook_import_is_on()',
        'public.logbook_import_tidy()',
        'public.logbook_import_limits(uuid)',
        'public.logbook_import_job_json(public.logbook_import_jobs)',
        'public.logbook_import_assert_service()',
        'public.logbook_import_line()',
        'public.logbook_import_sweep()',
        'public.logbook_import_jobs_ping()',
        'public.logbook_import_nudge_person(uuid)',
        'public.logbook_import_jobs_nudge()'
    ] loop
        assert not has_function_privilege('public', f, 'execute')
           and not has_function_privilege('anon', f, 'execute')
           and not has_function_privilege('authenticated', f, 'execute'),
            'FAIL: (P3) a client role can execute the private helper ' || f;
        assert (select not p.prosecdef and p.proconfig = array['search_path=""']
                from pg_proc p where p.oid = f::regprocedure),
            'FAIL: (P3) the private helper ' || f || ' is SECURITY DEFINER or has no pinned search path';
    end loop;
    -- The sweep is for the scheduler and the owner alone: no API role runs it, the service
    -- role included. (Between the two applications that role was handed EXECUTE on it, as a
    -- hosted project hands it out; the migration took it away.)
    assert not has_function_privilege('service_role', 'public.logbook_import_sweep()', 'execute'),
        'FAIL: (P3) the service role can execute the sweep';

    -- Exactly these, each name with one signature. A function added to this file must be added
    -- here, with its privileges stated above.
    select array_agg(proname::text order by proname) into v_names from pg_proc
    where pronamespace = 'public'::regnamespace
      and proname ~ '^(logbook_import_|request_logbook_import|cancel_logbook_import)'
      and not (public._t_has_0028() and proname in (
          'logbook_import_bring_in', 'logbook_import_new_list', 'logbook_import_quiet_nudges',
          'logbook_import_release_waiting', 'logbook_import_save',
          'logbook_import_day_is_full', 'logbook_import_is_invited', 'logbook_import_is_open',
          'logbook_import_jobs_gone', 'logbook_import_jobs_row_ends', 'logbook_import_may_use'));
    assert v_names
           = array['cancel_logbook_import', 'logbook_import_assert_service', 'logbook_import_claim',
                   'logbook_import_emergency_stop', 'logbook_import_fail', 'logbook_import_is_on',
                   'logbook_import_job_json', 'logbook_import_jobs_nudge', 'logbook_import_jobs_ping',
                   'logbook_import_limits', 'logbook_import_line',
                   'logbook_import_lock_person', 'logbook_import_mark_seen', 'logbook_import_nudge_person',
                   'logbook_import_overview',
                   'logbook_import_peek', 'logbook_import_ping_owner', 'logbook_import_resume_line',
                   'logbook_import_stage', 'logbook_import_stop_line', 'logbook_import_sweep',
                   'logbook_import_tidy', 'logbook_import_try_lock_person', 'request_logbook_import'],
        'FAIL: (P3) the import''s functions are not exactly those of the contract, each with one signature: ' || v_names::text;
    raise notice 'PASS: (P3) PUBLIC and anon execute none of the import''s functions; authenticated executes the four meant for a person and those meant for the import service, and none of the private helpers; % functions, one signature each', array_length(v_names, 1);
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
            $q$select public.logbook_import_try_lock_person(gen_random_uuid())$q$,
            $q$select public.logbook_import_ping_owner('sweep_stale')$q$,
            $q$select public.logbook_import_is_on()$q$,
            $q$select public.logbook_import_tidy()$q$,
            $q$select public.logbook_import_limits(gen_random_uuid())$q$,
            $q$select public.logbook_import_job_json(null)$q$,
            $q$select public.logbook_import_assert_service()$q$,
            $q$select count(*) from public.logbook_import_line()$q$,
            $q$select public.logbook_import_sweep()$q$,
            $q$select public.logbook_import_nudge_person(gen_random_uuid())$q$,
            $q$select public.logbook_import_jobs_ping()$q$,
            $q$select public.logbook_import_jobs_nudge()$q$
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

    -- Nor does the service role run the sweep.
    set local role service_role;
    begin
        perform public.logbook_import_sweep();
        raise exception 'FAIL: (P4) the service role executed the sweep';
    exception when insufficient_privilege then
        get stacked diagnostics v_msg = message_text;
    end;
    reset role;
    assert v_msg = 'permission denied for function logbook_import_sweep',
        'FAIL: (P4) the service role was refused the sweep by something other than the grant: ' || v_msg;

    assert public._t_state() = v_before, 'FAIL: (P4) a refused call changed something';
    assert (select count(*) from realtime.messages) = 0 and (select count(*) from net._test_calls) = 0,
        'FAIL: (P4) a refused call sent a nudge or a post';
    raise notice 'PASS: (P4) anon and a role with only PUBLIC''s rights are refused the four functions for a person at the grant; every client role is refused every private helper, and the service role the sweep';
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
                          public.logbook_import_ping_owner(text), public.logbook_import_limits(uuid),
                          public.logbook_import_assert_service(), public.logbook_import_line(),
                          public.logbook_import_sweep()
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
    delete from net._test_calls;        -- the two requests made above, as the owner, were news
    delete from realtime.messages;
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
            format($q$select public.logbook_import_limits(%L)$q$, a),
            $q$select public.logbook_import_assert_service()$q$,
            $q$select count(*) from public.logbook_import_line()$q$,
            $q$select public.logbook_import_sweep()$q$
        ] loop
            execute format('set local role %I', r);
            begin
                execute v_sql;
                raise exception 'FAIL: (P5) with EXECUTE handed back, % ran %', r, v_sql;
            exception when insufficient_privilege then
                get stacked diagnostics v_msg = message_text;
            end;
            reset role;
            -- (The caller check refuses a caller with no user id before it reads the config
            -- row: no table reached either way.)
            assert v_msg like 'permission denied for table logbook_import_%'
                or (r = 'anon' and v_sql like '%logbook_import_assert_service%' and v_msg = 'not the import service'),
                format('FAIL: (P5) %s was stopped by something other than the table privilege (%s): %s', r, v_msg, v_sql);
        end loop;
        grant all on table public.logbook_import_config, public.logbook_import_access, public.logbook_import_jobs,
                           public.logbook_import_secrets, public.logbook_import_waiting
            to anon, authenticated;
    end loop;
    perform set_config('test.uid', '', true);

    assert public._t_state() = v_before, 'FAIL: (P5) something changed with the privileges handed back';
    assert (select count(*) from net._test_calls) = 0, 'FAIL: (P5) a client role made the owner ping fire';
    assert (select count(*) from realtime.messages) = 0, 'FAIL: (P5) a client role made a nudge go out';
    raise notice 'PASS: (P5) with every table privilege handed back, RLS shows a client nothing but a person''s own request rows and takes no write; with EXECUTE handed back, the helpers reach no table';
end $$;
rollback;

-- (P6) The second layer under the import service's seven functions. EXECUTE is handed to anon
-- (as a mistake would) and to the service role (as a hosted project's defaults do), for the
-- length of one transaction that is then rolled back. A caller with no user id is still
-- refused, by the function itself: the grant is not what tells the import service from
-- everyone else. Nothing changes, whether the config row names an account or not.
begin;
grant execute on function public.logbook_import_peek(), public.logbook_import_claim(),
                          public.logbook_import_stage(uuid, text), public.logbook_import_fail(uuid, text),
                          public.logbook_import_stop_line(text), public.logbook_import_resume_line(),
                          public.logbook_import_emergency_stop()
    to anon, service_role;
do $$
declare
    a uuid := public._t_person();   b uuid := public._t_person();
    svc uuid := public._t_person(false);
    v_waiting uuid; v_running uuid; r text; v_sql text; v_got text; v_named text; v_before jsonb;
begin
    perform public._t_switch_on();
    v_waiting := public._t_job(a, 'queued', '1 hour');
    v_running := public._t_job(b, 'running', '5 minutes', p_beat_ago => '1 minute');
    foreach v_named in array array['nobody', 'the service'] loop
        update public.logbook_import_config set service_user_id = case when v_named = 'the service' then svc end;
        v_before := public._t_state();
        foreach r in array array['anon', 'service_role'] loop
            foreach v_sql in array array[
                public._t_sql_peek(), public._t_sql_claim(), public._t_sql_stage(v_running, 'reading'),
                public._t_sql_fail(v_running, 'service_error'), public._t_sql_stop('test'), public._t_sql_resume(),
                public._t_sql_estop()
            ] loop
                v_got := public._t_try(null, v_sql, r);
                assert v_got = '42501: not the import service',
                    format('FAIL: (P6) with EXECUTE handed over and %s named, %s with no user id ran %s: %s', v_named, r, v_sql, v_got);
            end loop;
        end loop;
        assert public._t_state() = v_before, 'FAIL: (P6) a call with no user id changed something';
    end loop;
    raise notice 'PASS: (P6) with EXECUTE handed to anon and to the service role, a caller with no user id is refused by each of the seven service functions itself, and nothing changes';
end $$;
rollback;

-- (P7) NO DELETE AND NO UPDATE WITHOUT A WHERE, in any function of this file. A hosted project
-- refuses a DELETE or an UPDATE that has no WHERE clause on the connections the API uses, and
-- that reaches the statements inside a function called over the API. This image has no such
-- rule: a statement like that would pass every other assertion here and then raise where it
-- matters. So the source of every function of the file is read, as the database stores it.
--
-- _t_code_only(source): the source in lower case with its comments taken out and every string
-- literal emptied, so that only statements are left.
create function public._t_code_only(p_src text) returns text
    language plpgsql immutable
as $f$
declare
    v_out text := '';
    v_len constant int := length(p_src);
    i int := 1;
    v_end int;
    v_tag text;
begin
    while i <= v_len loop
        if substr(p_src, i, 2) = '--' then                      -- a comment, to the end of its line
            v_end := position(E'\n' in substr(p_src, i));
            exit when v_end = 0;
            i := i + v_end - 1;
        elsif substr(p_src, i, 2) = '/*' then                   -- a comment between marks
            v_end := position('*/' in substr(p_src, i + 2));
            exit when v_end = 0;
            i := i + 2 + v_end + 1;
            v_out := v_out || ' ';
        elsif substr(p_src, i, 1) = '''' then                   -- a string; two quotes inside it are one
            i := i + 1;
            while i <= v_len loop
                if substr(p_src, i, 2) = '''''' then
                    i := i + 2;
                elsif substr(p_src, i, 1) = '''' then
                    i := i + 1;
                    exit;
                else
                    i := i + 1;
                end if;
            end loop;
            v_out := v_out || '''''';
        elsif substr(p_src, i, 1) = '$' and substr(p_src, i, 64) ~ '^\$[A-Za-z_]*\$' then   -- a dollar-quoted string
            v_tag := substring(substr(p_src, i, 64) from '^\$[A-Za-z_]*\$');
            v_end := position(v_tag in substr(p_src, i + length(v_tag)));
            exit when v_end = 0;
            i := i + length(v_tag) + v_end - 1 + length(v_tag);
            v_out := v_out || '''''';
        else
            v_out := v_out || substr(p_src, i, 1);
            i := i + 1;
        end if;
    end loop;
    return lower(v_out);
end $f$;

-- _t_dml(source): how many DELETE and UPDATE statements the source has, and those among them
-- that have no WHERE of their own. A statement runs from its DELETE FROM or its UPDATE to the
-- semicolon that ends it, or to the bracket that closes the WITH part it sits in. Only a WHERE
-- at that statement's own level counts: one inside a subquery, or one that belongs to another
-- part of a WITH statement, does not. FOR UPDATE and ON CONFLICT DO UPDATE are not statements.
create function public._t_dml(p_src text, out statements int, out without_where text[])
    language plpgsql immutable
as $f$
declare
    v_tok text[];
    v_n int;
    i int; j int;
    v_depth int;
    v_where boolean;
begin
    statements := 0;
    without_where := '{}';
    select array_agg(m.tok[1] order by m.ord) into v_tok
    from regexp_matches(public._t_code_only(p_src), '([a-z_][a-z0-9_$.]*|[();])', 'g') with ordinality as m(tok, ord);
    v_n := coalesce(array_length(v_tok, 1), 0);
    for i in 1 .. v_n loop
        if (v_tok[i] = 'delete' and v_tok[i + 1] is not distinct from 'from')
           or (v_tok[i] = 'update' and (i = 1 or v_tok[i - 1] not in ('for', 'key', 'do'))) then
            statements := statements + 1;
            v_depth := 0;
            v_where := false;
            j := i + 1;
            while j <= v_n loop
                if v_tok[j] = '(' then
                    v_depth := v_depth + 1;
                elsif v_tok[j] = ')' then
                    v_depth := v_depth - 1;
                    exit when v_depth < 0;
                elsif v_tok[j] = ';' and v_depth = 0 then
                    exit;
                elsif v_tok[j] = 'where' and v_depth = 0 then
                    v_where := true;
                end if;
                j := j + 1;
            end loop;
            if not v_where then
                without_where := without_where || array_to_string(v_tok[i : least(j, v_n)], ' ');
            end if;
        end if;
    end loop;
end $f$;

-- The reader, tried on statements whose answer is known.
do $$
declare v_case text; v_expected int; r record;
begin
    for v_case, v_expected in
        select * from (values
            ('delete from t;', 1),
            ('delete from t where true;', 0),
            ('DELETE FROM public.t s WHERE true;', 0),
            ('update t set a = 1;', 1),
            ('update t set a = 1 where t.id;', 0),
            ('delete from t using u;', 1),
            ('delete from t using u join v on u.a = v.a;', 1),
            -- a WHERE in the WITH part is not the UPDATE's own
            ('with due as (select 1 from t where a for update skip locked) update t set a = 1 from due;', 1),
            ('with due as (select 1 from t where a for update skip locked) update t set a = 1 from due where t.id = due.id;', 0),
            -- nor is one inside a subquery
            ('update t set a = (select max(b) from u where u.x = 1);', 1),
            -- nor one that belongs to the statement around a DELETE in a WITH part
            ('with gone as (delete from t returning *) select * from gone where true;', 1),
            ('with gone as (delete from t where t.old returning *) select * from gone;', 0),
            -- what is not a statement
            ('perform 1 from t for update; perform 1 from t for no key update skip locked;', 0),
            ('insert into t values (1) on conflict (id) do update set a = 2;', 0),
            ('if tg_op = ''UPDATE'' then return null; end if;', 0),
            (E'-- delete from t;\n/* update t set a = 1; */ perform ''delete from t; update t set a = 1;'';', 0),
            ('perform $q$delete from t;$q$; perform ''it''''s; delete from t;'';', 0),
            -- two statements, one of them bare
            ('update t set a = 1 where true; delete from t; update t set b = 2 where b is null;', 1)
        ) as c(src, n)
    loop
        select * into r from public._t_dml(v_case);
        assert coalesce(array_length(r.without_where, 1), 0) = v_expected,
            format('FAIL: (P7) the reader found %s statement(s) without a WHERE in "%s", not %s: %s',
                   coalesce(array_length(r.without_where, 1), 0), v_case, v_expected, r.without_where);
    end loop;
    select * into r from public._t_dml('update t set a = 1 where true; delete from t; update t set b = 2 where b is null;');
    assert r.statements = 3 and r.without_where = array['delete from t ;'],
        'FAIL: (P7) the reader did not count three statements and name the bare one: ' || r.statements || ' ' || r.without_where::text;
end $$;

-- Every function of the file.
do $$
declare f record; r record; v_functions int := 0; v_statements int := 0; v_bare text[] := '{}';
begin
    for f in
        select p.proname::text as name, p.prosrc as src
        from pg_proc p
        where p.pronamespace = 'public'::regnamespace
          and p.proname ~ '^(logbook_import_|request_logbook_import|cancel_logbook_import)'
        order by p.proname
    loop
        -- The reader does not know backslash escapes or dynamic SQL; the file uses neither.
        assert f.src !~* '\me''' and f.src !~* '\mexecute\M',
            'FAIL: (P7) ' || f.name || ' has an escape string or dynamic SQL, which the reader cannot follow';
        select * into r from public._t_dml(f.src);
        v_functions := v_functions + 1;
        v_statements := v_statements + r.statements;
        if coalesce(array_length(r.without_where, 1), 0) > 0 then
            v_bare := v_bare || (select array_agg(f.name || ': ' || s) from unnest(r.without_where) s);
        end if;
    end loop;
    assert v_functions = 24 + case when public._t_has_0028() then 11 else 0 end,
        'FAIL: (P7) the source of ' || v_functions || ' functions was read, not of the 24 of the file (35 with 0025 and 0028)';
    -- There are about twenty. Far fewer means the reader is not reading them. (The number is
    -- not pinned: what each statement must do is for the assertions about that function.)
    assert v_statements >= 15,
        'FAIL: (P7) the reader found only ' || v_statements || ' DELETE and UPDATE statements in the file''s functions: it is not reading them';
    assert v_bare = '{}',
        'FAIL: (P7) a DELETE or an UPDATE has no WHERE, which a hosted project refuses on the API''s connections: ' || v_bare::text;
    raise notice 'PASS: (P7) none of the % DELETE and UPDATE statements in the file''s % functions is without a WHERE', v_statements, v_functions;
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (N) The named safety properties

-- (N1) NO API ROLE CAN READ A SEALED LOGIN, AND IT IS HANDED OVER ONCE, TO THE IMPORT SERVICE.
-- The table is closed to a signed-out caller, to another account, to the person the login
-- belongs to, to the import service's own account and to the service role. Nothing a function
-- answers to a person carries a sealed login, and nothing a refusal says does. The one answer
-- that carries it is the pickup's, to the import service's account, once: the login is deleted
-- in that step and no later answer has it.
do $$
declare
    a   uuid := public._t_person();
    b   uuid := public._t_person();
    svc uuid := public._t_person(false);
    v_job uuid := gen_random_uuid();
    v_again uuid := gen_random_uuid();
    v_sealed constant text := rpad('', 683, 'TG9naW5PZkE') || '=';   -- A's, and unlike any other
    v_who text; v_uid uuid; v_sql text; v_msg text; v jsonb; v_said text := '';
begin
    perform public._t_switch_on();
    update public.logbook_import_config set service_user_id = svc;
    v := public._t_request(a, v_job, 'key-1', v_sealed);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (N1) setup: ' || v::text;
    assert (select sealed = v_sealed from public.logbook_import_secrets where job_id = v_job),
        'FAIL: (N1) setup: the sealed login was not stored as sent';

    foreach v_who in array array['anon', 'another account', 'its owner', 'the service account', 'the service role'] loop
        v_uid := case v_who when 'another account' then b when 'its owner' then a when 'the service account' then svc end;
        foreach v_sql in array array[
            $q$select sealed from public.logbook_import_secrets$q$,
            $q$select count(*) from public.logbook_import_secrets$q$,
            format($q$select key_id from public.logbook_import_secrets where job_id = %L$q$, v_job),
            $q$select s.sealed from public.logbook_import_jobs j join public.logbook_import_secrets s on s.job_id = j.id$q$
        ] loop
            perform set_config('test.uid', coalesce(v_uid::text, ''), true);
            execute format('set local role %I', case v_who when 'anon' then 'anon' when 'the service role' then 'service_role'
                                                             else 'authenticated' end);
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

    -- Everything the four functions for a person answer, to the owner, to another account and
    -- to the service's account, and everything a person can read of their own request row.
    foreach v_uid in array array[a, b, svc] loop
        v_said := v_said || public._t_overview(v_uid)::text
                         || public._t_request(v_uid, v_job, 'key-1', v_sealed)::text   -- a retry, or another account using the id
                         || public._t_request(v_uid, gen_random_uuid())::text
                         || public._t_as(v_uid, 'select coalesce(jsonb_agg(to_jsonb(j)), ''[]''::jsonb) from public.logbook_import_jobs j')::text;
    end loop;
    -- Everything the import service's functions say to a person, the login's owner included
    -- (each is a refusal), and to the service role with no user id.
    foreach v_sql in array array[
        public._t_sql_peek(), public._t_sql_claim(), public._t_sql_stage(v_job, 'reading'),
        public._t_sql_fail(v_job, 'service_error'), public._t_sql_stop('test'), public._t_sql_resume(),
        public._t_sql_estop()
    ] loop
        v_said := v_said || public._t_try(a, v_sql) || public._t_try(b, v_sql);
        v_msg := public._t_try(null, v_sql, 'service_role');
        assert v_msg like '42501: %', format('FAIL: (N1) the service role ran %s: %s', v_sql, v_msg);
        v_said := v_said || v_msg;
    end loop;
    assert (select sealed = v_sealed from public.logbook_import_secrets where job_id = v_job),
        'FAIL: (N1) a refused call touched the sealed login';
    -- What the import service's own account is told by everything but the pickup.
    v_said := v_said || public._t_peek(svc)::text || public._t_stage(svc, v_job, 'reading')::text
                     || public._t_fail(svc, v_job, 'login_rejected')::text;
    v_said := v_said || public._t_cancel(b, v_job)::text || public._t_cancel(svc, v_job)::text
                     || public._t_cancel(a, v_job)::text || public._t_overview(a)::text;
    assert position(v_sealed in v_said) = 0 and position('TG9naW5PZkE' in v_said) = 0,
        'FAIL: (N1) an answer carried a sealed login: ' || v_said;
    assert not exists (select 1 from public.logbook_import_secrets where job_id = v_job),
        'FAIL: (N1) the cancel at the end left the sealed login behind';

    -- The one answer that carries it. A asks again; the import service's account picks the
    -- request up and is handed the sealed login as A sent it. That is the only time: the row
    -- is gone, and nothing said afterwards has it, to anyone.
    delete from public.logbook_import_jobs where user_id = b;
    v := public._t_request(a, v_again, 'key-1', v_sealed);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (N1) setup: ' || v::text;
    v := public._t_claim(svc);
    assert jsonb_array_length(v) = 1 and (v #>> '{0,job_id}')::uuid = v_again and v #>> '{0,sealed}' = v_sealed,
        'FAIL: (N1) the pickup did not hand the sealed login to the import service''s account: ' || v::text;
    assert (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (N1) the sealed login is still in the table after it was handed over';
    v_said := public._t_claim(svc)::text || public._t_peek(svc)::text || public._t_stage(svc, v_again, 'reading')::text
              || public._t_overview(a)::text || public._t_request(a, v_again, 'key-1', v_sealed)::text
              || public._t_as(a, 'select coalesce(jsonb_agg(to_jsonb(j)), ''[]''::jsonb) from public.logbook_import_jobs j')::text
              || public._t_fail(svc, v_again, 'login_rejected')::text || public._t_estop(svc)::text
              || public._t_overview(a)::text;
    assert position('TG9naW5PZkE' in v_said) = 0,
        'FAIL: (N1) a sealed login was said a second time, after the pickup: ' || v_said;
    raise notice 'PASS: (N1) no API role can read a sealed login: anon, another account, its owner, the service account and the service role are all stopped at the table; no answer to a person and no refusal carries one; the pickup hands it to the import service''s account once and it is gone';
    perform public._t_end('N1');
end $$;

-- (N2) NO PERSON CAN READ OR CHANGE ANOTHER'S REQUEST, INVITE OR CLIMBS THROUGH ANY FUNCTION OF
-- THIS FILE. B is invited too, and tries each function with A's ids: the four for a person, and
-- the seven of the import service, which refuse B outright. A has a waiting request, an ended
-- one that A has not seen, an imported climb, a hand-logged climb and a waiting climb. (The
-- import service's account is the one account that reaches other people's requests, through
-- its seven functions and nothing else; (V) has what each of them may do.)
do $$
declare
    a uuid := public._t_person();
    b uuid := public._t_person();
    svc uuid := public._t_service();
    v_open uuid; v_ended uuid; v jsonb; v_before jsonb; v_sql text; v_got text;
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

    -- B calls the import service's functions with A's ids: refused, each of them.
    foreach v_sql in array array[
        public._t_sql_peek(), public._t_sql_claim(), public._t_sql_stage(v_open, 'reading'),
        public._t_sql_fail(v_open, 'login_rejected'), public._t_sql_stage(v_ended, 'reading'),
        public._t_sql_fail(v_ended, 'service_error'), public._t_sql_stop('test'), public._t_sql_resume(),
        public._t_sql_estop()
    ] loop
        v_got := public._t_try(b, v_sql);
        assert v_got = '42501: not the import service', format('FAIL: (N2) a person ran %s: %s', v_sql, v_got);
    end loop;

    assert public._t_state() = v_before,
        'FAIL: (N2) a call by another account changed a row. Before: ' || v_before::text || ' After: ' || public._t_state()::text;

    -- And A still has all of it: the waiting request can be cancelled by A, and only then is it gone.
    v := public._t_cancel(a, v_open);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (N2) the owner could not cancel afterwards: ' || v::text;
    raise notice 'PASS: (N2) no person can read or change another''s request, invite or climbs through the overview, the request, the cancel or the seen mark, and the import service''s seven functions refuse a person; the answers say nothing about the other account';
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

-- (N4b) ... OR THE SCHEDULER MAKES ONE CALL, OR THE IMPORT SERVICE DOES. Nobody opens the screen
-- and the import is switched off. One sweep is enough. With no scheduler at all, one peek by
-- the import service is enough, and so is one pickup (which hands nothing over). A login that
-- is itself 24 hours old goes the same way, whatever the age of its request. A request that is
-- not yet 24 hours old keeps its login through all three.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();
    v_job uuid; v jsonb; v_call text; v_case text;
begin
    foreach v_call in array array['one sweep', 'one peek', 'one pickup'] loop
        foreach v_case in array array['a request made 24 hours and a second ago', 'a login that is 24 hours old', 'a request made 23 hours 59 minutes ago'] loop
            delete from public.logbook_import_jobs;
            update public.logbook_import_config set last_sweep_at = null;
            if v_case = 'a request made 24 hours and a second ago' then
                v_job := public._t_job(a, 'queued', '24 hours 1 second');
            elsif v_case = 'a login that is 24 hours old' then
                v_job := public._t_job(a, 'queued', '2 hours');
                update public.logbook_import_secrets set created_at = now() - interval '24 hours' where job_id = v_job;
            else
                v_job := public._t_job(a, 'queued', '23 hours 59 minutes');
            end if;
            assert exists (select 1 from public.logbook_import_secrets where job_id = v_job), 'FAIL: (N4b) setup';

            if v_call = 'one sweep' then
                v := public.logbook_import_sweep();
            elsif v_call = 'one peek' then
                v := public._t_peek(svc);
            else
                v := public._t_claim(svc);
                assert v = '[]'::jsonb, format('FAIL: (N4b) with the import switched off a pickup handed over %s: %s', v_case, v);
            end if;

            if v_case = 'a request made 23 hours 59 minutes ago' then
                assert exists (select 1 from public.logbook_import_secrets where job_id = v_job)
                   and (select status = 'queued' from public.logbook_import_jobs where id = v_job),
                    format('FAIL: (N4b) %s lost its login or expired at %s', v_case, v_call);
            else
                assert not exists (select 1 from public.logbook_import_secrets where job_id = v_job),
                    format('FAIL: (N4b) the sealed login of %s survived %s', v_case, v_call);
                assert (select status = case when v_case = 'a login that is 24 hours old' then 'queued' else 'expired' end
                        from public.logbook_import_jobs where id = v_job),
                    format('FAIL: (N4b) after %s, %s is not as the tidy leaves it', v_call, v_case);
            end if;
        end loop;
    end loop;
    raise notice 'PASS: (N4b) a sealed login cannot outlive 24 hours as long as the scheduler or the import service makes one call: one sweep, one peek or one pickup expires the request and deletes the login, with nobody opening the screen and the import switched off';
    perform public._t_end('N4b');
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
-- (V) The import service's functions
-- Seven functions that only the import service's account may call: it looks at the line, picks
-- up a request, reports a stage, fails a request, stops and restarts the line, and runs the
-- emergency stop. The account is an ordinary signed-in one that the config row names.

-- (V0) ONLY THE IMPORT SERVICE'S ACCOUNT. A is invited and has a waiting request with its sealed
-- login, B has a running one, the import is on and the owner's address is set: every one of the
-- seven calls below would do something if it were let through. A signed-out caller and a role
-- with only PUBLIC's rights are refused at the grant. A signed-in caller who is not the account
-- the config row names is refused by the function itself, with SQLSTATE 42501, and that is
-- everyone while the config row names nobody. Nothing changes, nothing is posted, nobody is
-- nudged. At the end the same seven statements run for the service's own account and answer,
-- so the refusals were about the caller and nothing else.
do $$
declare
    a   uuid := public._t_person();
    b   uuid := public._t_person();
    c   uuid := public._t_person(false);
    svc uuid := public._t_person(false);
    v_waiting uuid; v_running uuid;
    v_statements text[]; v_sql text; v_fn text; v_who text; v_uid uuid; v_got text; v_named text;
    v_before jsonb;
begin
    perform public._t_switch_on();
    update public.logbook_import_config set webhook_url = 'https://example.test/owner-hook';
    v_waiting := public._t_job(a, 'queued', '1 hour');
    v_running := public._t_job(b, 'running', '5 minutes', p_beat_ago => '1 minute');
    delete from net._test_calls;
    delete from realtime.messages;
    v_before := public._t_state();

    v_statements := array[
        public._t_sql_peek(),
        public._t_sql_claim(),
        public._t_sql_stage(v_running, 'reading'),
        public._t_sql_fail(v_running, 'service_error'),
        public._t_sql_stop('test'),
        public._t_sql_resume(),
        public._t_sql_estop()
    ];

    -- Signed out, or with nothing but PUBLIC's rights: refused at the grant.
    foreach v_who in array array['anon', 'logbook_import_no_grants'] loop
        foreach v_sql in array v_statements loop
            v_fn := substring(v_sql from 'public\.(\w+)');
            v_got := public._t_try(null, v_sql, v_who);
            assert v_got = '42501: permission denied for function ' || v_fn,
                format('FAIL: (V0) %s was not refused %s at the grant: %s', v_who, v_fn, v_got);
        end loop;
    end loop;

    -- Signed in, and not the import service. First with nobody named in the config row (then
    -- the account that will be named is nobody special either), then with the service named.
    foreach v_named in array array['nobody', 'the service'] loop
        update public.logbook_import_config
           set service_user_id = case when v_named = 'the service' then svc end;
        v_before := public._t_state();
        foreach v_who in array array['a person with a waiting request', 'a person with a running request',
                                     'an account that is not invited', 'a signed-in caller with no user id',
                                     'the account that is not named yet'] loop
            continue when v_who = 'the account that is not named yet' and v_named = 'the service';
            v_uid := case v_who when 'a person with a waiting request' then a
                                when 'a person with a running request' then b
                                when 'an account that is not invited' then c
                                when 'the account that is not named yet' then svc end;
            foreach v_sql in array v_statements loop
                v_fn := substring(v_sql from 'public\.(\w+)');
                v_got := public._t_try(v_uid, v_sql);
                assert v_got = '42501: not the import service',
                    format('FAIL: (V0) with %s named in the config row, %s called %s and got: %s', v_named, v_who, v_fn, v_got);
            end loop;
        end loop;
        assert public._t_state() = v_before,
            'FAIL: (V0) a refused call changed something. Before: ' || v_before::text || ' After: ' || public._t_state()::text;
    end loop;
    assert (select count(*) from net._test_calls) = 0, 'FAIL: (V0) a refused call pinged the owner';
    assert (select count(*) from realtime.messages) = 0, 'FAIL: (V0) a refused call nudged someone';

    -- The same seven statements, by the service's account: each answers.
    foreach v_sql in array v_statements loop
        v_fn := substring(v_sql from 'public\.(\w+)');
        v_got := public._t_try(svc, v_sql);
        assert v_got like 'answered: %', format('FAIL: (V0) the import service called %s and got: %s', v_fn, v_got);
    end loop;
    raise notice 'PASS: (V0) anon and a role with only PUBLIC''s rights are refused the seven service functions at the grant; every signed-in caller but the account the config row names is refused with 42501, everyone while it names nobody; nothing changes, nothing is posted, nobody is nudged; the service''s own account is answered';
    perform public._t_end('V0');
end $$;

-- (V1) Peek: the master switch, the stop mark with its reason, how many requests a pickup
-- could hand over, the running request and the current key id. It tidies first, and it reads:
-- it never stamps the sweep's time and changes nothing a tidy would not.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();      b uuid := public._t_person();   c uuid := public._t_person();
    d uuid := public._t_person(false); e uuid := public._t_person();   f uuid := public._t_person();
    g uuid := public._t_person();
    v jsonb; v_running uuid; v_second uuid; v_old uuid; v_uninvited uuid; v_no_login uuid; v_before jsonb;
begin
    -- Not for a person: refused by the function, whoever they are. ((V0) has every caller.)
    assert public._t_try(a, public._t_sql_peek()) = '42501: not the import service',
        'FAIL: (V1) a person peeked: ' || public._t_try(a, public._t_sql_peek());

    -- As the migration leaves the config row: everything off and empty.
    v := public._t_peek(svc);
    assert v = '{"enabled": false, "line_stopped": false, "stop_reason": null, "waiting": 0, "running_job": null, "key_id": ""}'::jsonb,
        'FAIL: (V1) the peek on an import that was never switched on: ' || v::text;

    perform public._t_switch_on();
    update public.logbook_import_config set last_sweep_at = now() - interval '1 hour';
    perform public._t_job(a, 'queued', '2 hours');
    perform public._t_job(b, 'queued', '1 hour');
    v_no_login  := public._t_job(c, 'queued', '3 hours', p_login => false);   -- waiting with no sealed login: nothing to hand over
    v_uninvited := public._t_job(d, 'queued', '30 minutes');                  -- its person is not invited: the tidy cancels it
    v_old       := public._t_job(e, 'queued', '25 hours');                    -- the tidy expires it
    v_running   := public._t_job(f, 'running', '10 minutes', p_beat_ago => '1 minute');
    v := public._t_peek(svc);
    assert v = jsonb_build_object('enabled', true, 'line_stopped', false, 'stop_reason', null,
                                  'waiting', 2, 'running_job', v_running, 'key_id', 'key-1'),
        'FAIL: (V1) the peek with two requests to hand over and one running: ' || v::text;
    assert jsonb_typeof(v -> 'waiting') = 'number' and jsonb_typeof(v -> 'running_job') = 'string',
        'FAIL: (V1) waiting is not a number or running_job is not an id: ' || v::text;

    -- It tidied first: with no scheduler, the peek expired the old request, canceled the one
    -- whose person is not invited, and deleted both logins.
    assert (select status = 'expired' and finished_at = now() from public.logbook_import_jobs where id = v_old)
       and (select status = 'canceled' and code = 'canceled_by_service' from public.logbook_import_jobs where id = v_uninvited)
       and not exists (select 1 from public.logbook_import_secrets where job_id in (v_old, v_uninvited)),
        'FAIL: (V1) the peek did not tidy before it answered';
    assert (select status = 'queued' from public.logbook_import_jobs where id = v_no_login),
        'FAIL: (V1) the peek touched a waiting request that has no sealed login';
    assert (select last_sweep_at = now() - interval '1 hour' from public.logbook_import_config),
        'FAIL: (V1) the peek stamped the sweep''s time: only the sweep does that';

    -- A second peek has nothing left to tidy, changes nothing and says the same.
    v_before := public._t_state();
    assert public._t_peek(svc) = v, 'FAIL: (V1) a second peek answered differently';
    assert public._t_state() = v_before, 'FAIL: (V1) a peek with nothing to tidy changed something';

    -- One request runs at a time. Should two ever be running (the second set by hand here,
    -- picked up later than the first), the peek names the one that was picked up first.
    v_second := public._t_job(g, 'running', '5 minutes', p_beat_ago => '1 minute');
    assert public._t_peek(svc) -> 'running_job' = to_jsonb(v_running),
        'FAIL: (V1) with two requests running the peek does not name the one picked up first: ' || public._t_peek(svc)::text;
    delete from public.logbook_import_jobs where id = v_second;

    -- The stop mark and its reason; requests are still counted while the line is stopped.
    update public.logbook_import_config set line_stopped = true, stop_reason = 'service_error';
    v := public._t_peek(svc);
    assert v -> 'line_stopped' = 'true'::jsonb and v ->> 'stop_reason' = 'service_error' and v -> 'waiting' = '2'::jsonb,
        'FAIL: (V1) the peek while the line is stopped: ' || v::text;

    -- The master switch off, the running request ended, the key changed.
    update public.logbook_import_config set enabled = false, line_stopped = false, stop_reason = null, key_id = 'key-2';
    update public.logbook_import_jobs set status = 'succeeded', stage = null, finished_at = now() where id = v_running;
    v := public._t_peek(svc);
    assert v = '{"enabled": false, "line_stopped": false, "stop_reason": null, "waiting": 2, "running_job": null, "key_id": "key-2"}'::jsonb,
        'FAIL: (V1) the peek with the switch off and nothing running: ' || v::text;
    raise notice 'PASS: (V1) the peek answers the master switch, the stop mark and its reason, the requests a pickup could hand over, the running request and the key id; it tidies first, never stamps the sweep''s time and changes nothing else';
    perform public._t_end('V1');
end $$;

-- (V2) The pickup. The oldest request in the line is handed over with its sealed login, the
-- login is deleted in the same step, and the request is running at signing_in. One at a time:
-- while a request runs, nothing else is handed over. A login is handed over once.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();
    v_job_a uuid := gen_random_uuid();   v_job_b uuid := gen_random_uuid();
    v_sealed_a constant text := rpad('', 683, 'TG9naW5PZkE') || '=';   -- what A sent, unlike any other
    v_sealed_b constant text := rpad('', 683, 'TG9naW5PZkI') || '=';   -- what B sent
    v jsonb; r public.logbook_import_jobs; v_before jsonb;
begin
    perform public._t_switch_on();
    -- Not for a person. ((V0) has every caller.)
    assert public._t_try(a, public._t_sql_claim()) = '42501: not the import service',
        'FAIL: (V2) a person called the pickup: ' || public._t_try(a, public._t_sql_claim());

    -- Nothing waits: nothing is handed over, and the answer is an empty list.
    v := public._t_claim(svc);
    assert v = '[]'::jsonb, 'FAIL: (V2) a pickup with nothing waiting: ' || v::text;

    -- A asked two hours ago and B one hour ago, each through the request function, so the
    -- sealed text beside each request is what that person sent.
    assert public._t_request(a, v_job_a, 'key-1', v_sealed_a) = '{"result": "ok"}'::jsonb
       and public._t_request(b, v_job_b, 'key-1', v_sealed_b) = '{"result": "ok"}'::jsonb, 'FAIL: (V2) setup';
    update public.logbook_import_jobs set created_at = now() - interval '2 hours' where id = v_job_a;
    update public.logbook_import_jobs set created_at = now() - interval '1 hour' where id = v_job_b;

    -- The pickup: one row, and exactly the four things the import service needs.
    v := public._t_claim(svc);
    assert v = jsonb_build_array(jsonb_build_object('job_id', v_job_a, 'user_id', a, 'key_id', 'key-1', 'sealed', v_sealed_a)),
        'FAIL: (V2) the pickup did not hand over the oldest request, its person, the key id and the sealed login as sent: ' || v::text;
    select * into r from public.logbook_import_jobs where id = v_job_a;
    assert r.status = 'running' and r.stage = 'signing_in' and r.claimed_at = now() and r.heartbeat_at = now()
       and r.finished_at is null and r.code is null and r.counts is null and not r.seen,
        'FAIL: (V2) after the pickup the request is not running at signing_in, picked up now: ' || to_jsonb(r)::text;
    assert not exists (select 1 from public.logbook_import_secrets where job_id = v_job_a),
        'FAIL: (V2) the sealed login was not deleted in the step that handed it over';
    assert (select status = 'queued' and claimed_at is null from public.logbook_import_jobs where id = v_job_b)
       and (select sealed = v_sealed_b from public.logbook_import_secrets where job_id = v_job_b)
       and (select count(*) from public.logbook_import_secrets) = 1,
        'FAIL: (V2) the pickup touched the request behind the one it handed over';

    -- While A's request runs, nothing else is handed over and nothing changes.
    v_before := public._t_state();
    v := public._t_claim(svc);
    assert v = '[]'::jsonb, 'FAIL: (V2) a second pickup while a request runs handed something over: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (V2) a pickup that handed nothing over changed something';

    -- A's request ends (here by hand). The next pickup is B's. A's login is never handed over again.
    -- In between the owner has changed the key: B's login is handed over with the id of the
    -- key it was sealed under, not with the one requests are sealed under now.
    update public.logbook_import_jobs set status = 'succeeded', stage = null, finished_at = now() where id = v_job_a;
    update public.logbook_import_config set key_id = 'key-2';
    v := public._t_claim(svc);
    assert v = jsonb_build_array(jsonb_build_object('job_id', v_job_b, 'user_id', b, 'key_id', 'key-1', 'sealed', v_sealed_b)),
        'FAIL: (V2) the next pickup did not hand over the next request, with the id of the key its login was sealed under: ' || v::text;
    assert public._t_peek(svc) ->> 'key_id' = 'key-2', 'FAIL: (V2) setup: the peek does not show the key id of now';
    assert position('TG9naW5PZkE' in v::text) = 0, 'FAIL: (V2) a sealed login was handed over a second time';
    assert (select count(*) from public.logbook_import_secrets) = 0
       and (select status = 'running' and stage = 'signing_in' from public.logbook_import_jobs where id = v_job_b),
        'FAIL: (V2) after the second pickup a sealed login is left, or the request is not running';
    raise notice 'PASS: (V2) the pickup hands over the oldest request with its person, the id of the key its login was sealed under and the sealed login as sent, deletes the login in the same step and leaves the request running at signing_in; one at a time; a login is handed over once';
    perform public._t_end('V2');
end $$;

-- (V2b) When nothing is handed over: the master switch is off, the line is stopped, or another
-- request is running. Each time the waiting request and its login stay exactly as they were.
-- With all three out of the way it is handed over, so each refusal was for its own reason.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();
    v_job uuid; v_running uuid; v jsonb; v_before jsonb; v_case text;
begin
    perform public._t_switch_on();
    v_job := public._t_job(a, 'queued', '1 hour');
    foreach v_case in array array['the switch is off', 'the line is stopped', 'another request is running'] loop
        if v_case = 'the switch is off' then
            update public.logbook_import_config set enabled = false;
        elsif v_case = 'the line is stopped' then
            update public.logbook_import_config set enabled = true, line_stopped = true, stop_reason = 'login_unclear';
        else
            update public.logbook_import_config set line_stopped = false, stop_reason = null;
            v_running := public._t_job(b, 'running', '5 minutes', p_beat_ago => '1 minute');
        end if;
        v_before := public._t_state();
        v := public._t_claim(svc);
        assert v = '[]'::jsonb, format('FAIL: (V2b) while %s a pickup handed over: %s', v_case, v);
        assert public._t_state() = v_before, format('FAIL: (V2b) while %s a pickup changed something', v_case);
    end loop;
    update public.logbook_import_jobs set status = 'failed', stage = null, code = 'login_rejected', finished_at = now()
    where id = v_running;
    v := public._t_claim(svc);
    assert jsonb_array_length(v) = 1 and (v #>> '{0,job_id}')::uuid = v_job,
        'FAIL: (V2b) with the switch on, the line open and nothing running, the waiting request was not handed over: ' || v::text;

    -- The sweep's time plays no part in a pickup: it is what keeps NEW logins out while nobody
    -- sweeps, and a pickup takes a login out. Stale, or never run, a waiting request is handed over.
    update public.logbook_import_jobs set status = 'failed', stage = null, code = 'login_rejected', finished_at = now()
    where id = v_job;
    update public.logbook_import_config set last_sweep_at = null;
    v_job := public._t_job(b, 'queued', '2 hours');
    assert public._t_overview(b) ->> 'available' = 'false', 'FAIL: (V2b) setup: the import should read as off to a person';
    v := public._t_claim(svc);
    assert jsonb_array_length(v) = 1 and (v #>> '{0,job_id}')::uuid = v_job,
        'FAIL: (V2b) with the sweep never run, a waiting request was not handed over: ' || v::text;
    raise notice 'PASS: (V2b) nothing is handed over while the switch is off, the line is stopped or another request runs, and the waiting request stays as it was; a sweep that is stale or never ran does not hold a pickup back';
    perform public._t_end('V2b');
end $$;

-- (V2c) What is never handed over, because the pickup tidies first: a request made 24 hours ago
-- or more (it expires), a request whose person is no longer invited (it is canceled), a login
-- that is itself 24 hours old (it is deleted). And a waiting request with no sealed login is
-- passed over: the next one in the line is handed over, never a row without a login.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person(false);   c uuid := public._t_person();
    d uuid := public._t_person();   e uuid := public._t_person();        f uuid := public._t_person();
    g uuid := public._t_person();
    v_old uuid; v_exact uuid; v_uninvited uuid; v_old_login uuid; v_no_login uuid; v_good uuid; v_twin uuid;
    v jsonb;
begin
    perform public._t_switch_on();
    v_old       := public._t_job(a, 'queued', '25 hours');
    v_exact     := public._t_job(g, 'queued', '24 hours');
    v_uninvited := public._t_job(b, 'queued', '5 hours');
    v_old_login := public._t_job(c, 'queued', '4 hours');
    update public.logbook_import_secrets set created_at = now() - interval '24 hours' where job_id = v_old_login;
    v_no_login  := public._t_job(d, 'queued', '3 hours', p_login => false);

    -- Five requests wait, and none of them may be handed over.
    v := public._t_claim(svc);
    assert v = '[]'::jsonb, 'FAIL: (V2c) a pickup handed over a request that should never be: ' || v::text;
    assert (select status = 'expired' from public.logbook_import_jobs where id = v_old)
       and (select status = 'expired' from public.logbook_import_jobs where id = v_exact)
       and (select status = 'canceled' and code = 'canceled_by_service' from public.logbook_import_jobs where id = v_uninvited)
       and (select status = 'queued' from public.logbook_import_jobs where id = v_old_login)
       and (select status = 'queued' and claimed_at is null from public.logbook_import_jobs where id = v_no_login)
       and (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (V2c) the pickup did not tidy first: an old request, one whose invite is gone or an old login is still there';

    -- Two more ask at the same moment, behind the two that wait without a login. The pickup
    -- passes over those two and hands over the first of the pair (by id, when the time is the same).
    v_good := public._t_job(e, 'queued', '1 hour');
    v_twin := public._t_job(f, 'queued', '1 hour');
    v := public._t_claim(svc);
    assert jsonb_array_length(v) = 1 and (v #>> '{0,job_id}')::uuid = least(v_good, v_twin)
       and v #>> '{0,sealed}' = public._t_sealed() and v #>> '{0,key_id}' = 'key-1',
        'FAIL: (V2c) with login-less requests ahead in the line, the next request was not handed over: ' || v::text;
    assert (select count(*) from public.logbook_import_jobs
            where id in (v_old_login, v_no_login) and status = 'queued' and claimed_at is null) = 2,
        'FAIL: (V2c) a waiting request without a sealed login was picked up or changed';
    raise notice 'PASS: (V2c) a request 24 hours old, one whose invite is gone and a login 24 hours old are tidied away and never handed over; a waiting request without a login is passed over for the next in the line, oldest first and then by id';
    perform public._t_end('V2c');
end $$;

-- (V2d) The pickup tidies BEFORE it looks at the line's stop mark. A running request that went
-- silent is failed by the pickup's own tidy, which stops the line, so that same pickup hands
-- nothing over although a request waits and the line was open when it was called.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();
    v_silent uuid; v_waiting uuid; v jsonb;
begin
    perform public._t_switch_on();
    v_silent  := public._t_job(a, 'running', '1 hour', p_beat_ago => '11 minutes');
    v_waiting := public._t_job(b, 'queued', '30 minutes');
    v := public._t_claim(svc);
    assert v = '[]'::jsonb, 'FAIL: (V2d) a pickup handed over a request in the call that stopped the line: ' || v::text;
    assert (select status = 'failed' and code = 'service_error' from public.logbook_import_jobs where id = v_silent)
       and (select line_stopped and stop_reason = 'silent_job' from public.logbook_import_config)
       and (select status = 'queued' from public.logbook_import_jobs where id = v_waiting)
       and exists (select 1 from public.logbook_import_secrets where job_id = v_waiting),
        'FAIL: (V2d) the pickup''s tidy did not fail the silent request and stop the line, or the waiting request was touched';
    raise notice 'PASS: (V2d) a pickup that finds a silent request fails it, stops the line and hands nothing over in that same call';
    perform public._t_end('V2d');
end $$;

-- (V2e) The line's own rules, with the tidy taken out of the picture. The pickup and the peek
-- lean on logbook_import_line() and not on a tidy having run: a tidy leaves a row alone when
-- someone else holds it. Here the tidy is replaced by one that does nothing (inside a
-- transaction that is rolled back), and still nothing that should not be is counted or handed
-- over.
begin;
create or replace function public.logbook_import_tidy() returns jsonb
    language sql set search_path = ''
as $f$ select '{"expired": 0, "canceled": 0, "logins_deleted": 0, "silent": 0}'::jsonb $f$;
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person(false);   c uuid := public._t_person();
    d uuid := public._t_person();   e uuid := public._t_person();        f uuid := public._t_person();
    v_old uuid; v_uninvited uuid; v_old_login uuid; v_no_login uuid; v_first uuid; v_second uuid;
    v jsonb; v_line uuid[];
begin
    perform public._t_switch_on();
    v_old       := public._t_job(a, 'queued', '24 hours');                    -- 24 hours old: not in the line,
    update public.logbook_import_secrets set created_at = now() where job_id = v_old;   -- however new its login
    v_uninvited := public._t_job(b, 'queued', '5 hours');                     -- its person is not invited
    v_old_login := public._t_job(c, 'queued', '4 hours');                     -- its login is 24 hours old
    update public.logbook_import_secrets set created_at = now() - interval '24 hours' where job_id = v_old_login;
    v_no_login  := public._t_job(d, 'queued', '3 hours', p_login => false);   -- no login to hand over
    v_second    := public._t_job(f, 'queued', '1 hour');
    v_first     := public._t_job(e, 'queued', '23 hours 59 minutes');
    perform public._t_job(public._t_person(), 'failed', '2 hours', 'login_rejected', p_login => true);   -- ended, with a stray login

    select array_agg(l.job_id order by l.created_at) into v_line from public.logbook_import_line() l;
    assert v_line = array[v_first, v_second],
        'FAIL: (V2e) the line is not exactly the two requests that may be handed over: ' || coalesce(v_line::text, '<none>');
    assert (select array_agg(l.user_id order by l.created_at) from public.logbook_import_line() l) = array[e, f]
       and (select bool_and(l.created_at = j.created_at) from public.logbook_import_line() l
            join public.logbook_import_jobs j on j.id = l.job_id),
        'FAIL: (V2e) the line does not name each request''s own person and when it was made';
    v := public._t_peek(svc);
    assert v -> 'waiting' = '2'::jsonb, 'FAIL: (V2e) the peek counts a request that may not be handed over: ' || v::text;
    v := public._t_claim(svc);
    assert jsonb_array_length(v) = 1 and (v #>> '{0,job_id}')::uuid = v_first and (v #>> '{0,user_id}')::uuid = e,
        'FAIL: (V2e) the pickup did not hand over the oldest request of the line: ' || v::text;
    update public.logbook_import_jobs set status = 'succeeded', stage = null, finished_at = now() where id = v_first;
    v := public._t_claim(svc);
    assert (v #>> '{0,job_id}')::uuid = v_second, 'FAIL: (V2e) the second pickup: ' || v::text;
    update public.logbook_import_jobs set status = 'succeeded', stage = null, finished_at = now() where id = v_second;
    v := public._t_claim(svc);
    assert v = '[]'::jsonb,
        'FAIL: (V2e) with no tidy, the pickup handed over a request that is 24 hours old, has no invite, has a login 24 hours old or has none: ' || v::text;
    assert (select count(*) from public.logbook_import_jobs
            where id in (v_old, v_uninvited, v_old_login, v_no_login) and status = 'queued' and claimed_at is null) = 4,
        'FAIL: (V2e) a request outside the line was picked up or changed';
    raise notice 'PASS: (V2e) with the tidy taken away, the line still holds only waiting requests younger than 24 hours, with an invite and a login younger than 24 hours; the peek counts exactly those and the pickup hands over exactly those, oldest first';
end $$;
rollback;

-- (V2f) What the pickup looks at AGAIN once it holds the person's lock. Between choosing a
-- request and taking it, a cancel or a tidy on another connection can end that request. Here
-- the line is replaced by one that lists every request, as a read from before that moment
-- would (and the tidy by one that does nothing, so a stray login stays where it is). A request
-- that has ended is not set running and its login is not handed over; a waiting request whose
-- login is gone is not set running.
begin;
create or replace function public.logbook_import_tidy() returns jsonb
    language sql set search_path = ''
as $f$ select '{"expired": 0, "canceled": 0, "logins_deleted": 0, "silent": 0}'::jsonb $f$;
create or replace function public.logbook_import_line()
    returns table (job_id uuid, user_id uuid, created_at timestamptz)
    language sql stable set search_path = ''
as $f$ select j.id, j.user_id, j.created_at from public.logbook_import_jobs j $f$;
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();
    v_ended uuid; v_no_login uuid; v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();
    v_ended := public._t_job(a, 'canceled', '2 hours', 'canceled_by_user', p_login => true);
    v_before := public._t_state();
    v := public._t_claim(svc);
    assert v = '[]'::jsonb, 'FAIL: (V2f) the pickup handed over the login of a request that had ended: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (V2f) the pickup changed a request that had ended, or its login';

    delete from public.logbook_import_jobs where id = v_ended;
    v_no_login := public._t_job(b, 'queued', '1 hour', p_login => false);
    v_before := public._t_state();
    v := public._t_claim(svc);
    assert v = '[]'::jsonb, 'FAIL: (V2f) the pickup handed over a request whose login was gone: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (V2f) the pickup set a request running without a login to hand over';
    raise notice 'PASS: (V2f) under the person''s lock the pickup looks again: a request that has ended since it was chosen is not set running and its login is not handed over, and a waiting request whose login is gone stays waiting';
end $$;
rollback;

-- (V2g) A RUNNING REQUEST WHOSE ROW WENT WITH ITS ACCOUNT. The person deleted their account
-- while their import ran. The row is gone, so nothing is running any more: the peek names no
-- running request, and the next pickup hands over the next request in the line. Nothing
-- failed, so the line is not stopped. What the import service then reports about the request
-- that is gone is answered with `gone` ((V4) has that), and changes nothing of the request
-- that is running now.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();
    v_job_a uuid := gen_random_uuid();   v_job_b uuid := gen_random_uuid();
    v_sealed_b constant text := rpad('', 683, 'TG9naW5PZkI') || '=';
    v jsonb; v_before jsonb;
begin
    perform public._t_switch_on();
    assert public._t_request(a, v_job_a) = '{"result": "ok"}'::jsonb
       and public._t_request(b, v_job_b, 'key-1', v_sealed_b) = '{"result": "ok"}'::jsonb, 'FAIL: (V2g) setup';
    update public.logbook_import_jobs set created_at = now() - interval '2 hours' where id = v_job_a;
    update public.logbook_import_jobs set created_at = now() - interval '1 hour' where id = v_job_b;
    v := public._t_claim(svc);
    assert v #>> '{0,job_id}' = v_job_a::text, 'FAIL: (V2g) setup: the pickup should have handed over the older request: ' || v::text;
    v := public._t_claim(svc);
    assert v = '[]'::jsonb and public._t_peek(svc) -> 'running_job' = to_jsonb(v_job_a),
        'FAIL: (V2g) setup: while a request runs nothing else is handed over: ' || v::text;

    delete from auth.users where id = a;      -- what delete_user() does for its caller
    assert not exists (select 1 from public.logbook_import_jobs where id = v_job_a),
        'FAIL: (V2g) setup: the running request should have gone with its account';

    v := public._t_peek(svc);
    assert v = jsonb_build_object('enabled', true, 'line_stopped', false, 'stop_reason', null,
                                  'waiting', 1, 'running_job', null, 'key_id', 'key-1'),
        'FAIL: (V2g) the peek after the running request went with its account: ' || v::text;
    v := public._t_claim(svc);
    assert v = jsonb_build_array(jsonb_build_object('job_id', v_job_b, 'user_id', b, 'key_id', 'key-1', 'sealed', v_sealed_b)),
        'FAIL: (V2g) the pickup after the running request went with its account did not hand over the next request: ' || v::text;
    assert (select status = 'running' and stage = 'signing_in' from public.logbook_import_jobs where id = v_job_b)
       and (select count(*) from public.logbook_import_secrets) = 0
       and (select enabled and not line_stopped and stop_reason is null from public.logbook_import_config),
        'FAIL: (V2g) the next request is not running, a login is left or the line was stopped';

    -- The late reports about the request that is gone.
    v_before := public._t_state();
    assert public._t_stage(svc, v_job_a, 'saving') = '{"result": "gone"}'::jsonb
       and public._t_fail(svc, v_job_a, 'service_error') = '{"result": "gone"}'::jsonb,
        'FAIL: (V2g) a report about the request that went with its account did not answer gone';
    assert public._t_state() = v_before,
        'FAIL: (V2g) a report about the request that went with its account changed the request that runs now, or stopped the line';
    raise notice 'PASS: (V2g) when a running request goes with its account nothing is running any more: the peek names none, the next pickup hands over the next request, the line stays open, and a late report about the one that is gone changes nothing';
    perform public._t_end('V2g');
end $$;

-- (V3) The stage of a running request, which is also its sign of life. Each of the three stages
-- is accepted, in any order; sending the current stage again refreshes the sign of life and
-- changes nothing else. A stage outside the three raises. For a request that is not running
-- (missing, waiting or ended) the answer is `gone` and nothing changes.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();   c uuid := public._t_person();
    v_job uuid; v_waiting uuid; v_ended uuid[]; v_id uuid;
    v jsonb; v_before jsonb; v_other jsonb; v_stage text; v_got text;
    r public.logbook_import_jobs;
begin
    perform public._t_switch_on();
    v_job     := public._t_job(a, 'running', '1 hour', p_beat_ago => '9 minutes');
    v_waiting := public._t_job(b, 'queued', '10 minutes');
    select to_jsonb(j) into v_other from public.logbook_import_jobs j where j.id = v_waiting;
    -- Not for a person, not even for the person whose request it is. ((V0) has every caller.)
    v_before := public._t_state();
    assert public._t_try(a, public._t_sql_stage(v_job, 'reading')) = '42501: not the import service',
        'FAIL: (V3) a person set a stage: ' || public._t_try(a, public._t_sql_stage(v_job, 'reading'));
    assert public._t_state() = v_before, 'FAIL: (V3) a refused stage changed something';

    -- Each stage in turn; then the current one again; then back to an earlier one.
    foreach v_stage in array array['signing_in', 'reading', 'saving', 'saving', 'reading'] loop
        update public.logbook_import_jobs set heartbeat_at = now() - interval '9 minutes' where id = v_job;
        v := public._t_stage(svc, v_job, v_stage);
        assert v = '{"result": "ok"}'::jsonb, format('FAIL: (V3) the stage %s on a running request: %s', v_stage, v);
        select * into r from public.logbook_import_jobs where id = v_job;
        assert r.status = 'running' and r.stage = v_stage and r.heartbeat_at = now(),
            format('FAIL: (V3) after the stage %s the request is not running at that stage with a sign of life now: %s', v_stage, to_jsonb(r));
        assert r.created_at = now() - interval '1 hour' and r.claimed_at = now() - interval '1 hour'
           and r.finished_at is null and r.code is null and r.counts is null and r.removed_at is null and not r.seen,
            format('FAIL: (V3) the stage %s changed more than the stage and the sign of life: %s', v_stage, to_jsonb(r));
    end loop;
    assert public._t_state() - 'jobs' = v_before - 'jobs'
       and (select to_jsonb(j) from public.logbook_import_jobs j where j.id = v_waiting) = v_other,
        'FAIL: (V3) a stage for one request changed another request, a sealed login or the config row';

    -- The sign of life is what the tidy goes by. Silent for 11 minutes and not yet failed: a
    -- stage that arrives before any tidy still counts, and the tidy then leaves the request.
    update public.logbook_import_jobs set heartbeat_at = now() - interval '11 minutes' where id = v_job;
    assert public._t_stage(svc, v_job, 'saving') = '{"result": "ok"}'::jsonb, 'FAIL: (V3) a late sign of life was not accepted';
    v := public.logbook_import_tidy();
    assert v -> 'silent' = '0'::jsonb
       and (select status = 'running' from public.logbook_import_jobs where id = v_job)
       and (select not line_stopped from public.logbook_import_config),
        'FAIL: (V3) a request that just gave a sign of life was failed as silent';

    -- The switch and the stop mark are about what is picked up next. The request that is
    -- already running goes on reporting.
    update public.logbook_import_config set enabled = false, line_stopped = true, stop_reason = 'test';
    update public.logbook_import_jobs set heartbeat_at = now() - interval '9 minutes' where id = v_job;
    v := public._t_stage(svc, v_job, 'reading');
    assert v = '{"result": "ok"}'::jsonb
       and (select stage = 'reading' and heartbeat_at = now() from public.logbook_import_jobs where id = v_job),
        'FAIL: (V3) with the switch off and the line stopped, a running request could not report its stage: ' || v::text;
    assert (select not enabled and line_stopped and stop_reason = 'test' from public.logbook_import_config),
        'FAIL: (V3) a stage changed the switch or the stop mark';
    update public.logbook_import_config set enabled = true, line_stopped = false, stop_reason = null;

    -- A stage outside the three raises, for a running request and for any other, and changes nothing.
    update public.logbook_import_jobs set heartbeat_at = now() - interval '9 minutes' where id = v_job;
    v_before := public._t_state();
    foreach v_stage in array array['done', 'Reading', '', ' reading', 'succeeded', 'queued'] loop
        foreach v_id in array array[v_job, v_waiting, gen_random_uuid()] loop
            v_got := public._t_try(svc, public._t_sql_stage(v_id, v_stage));
            assert v_got = '22023: unknown stage', format('FAIL: (V3) the stage "%s" did not raise: %s', v_stage, v_got);
        end loop;
    end loop;
    v_got := public._t_try(svc, format('select public.logbook_import_stage(%L, null)', v_job));
    assert v_got = '22023: unknown stage', 'FAIL: (V3) a stage of null did not raise: ' || v_got;
    assert public._t_state() = v_before, 'FAIL: (V3) a refused stage changed something';

    -- gone: no such request, no id, a waiting request, and each ending.
    v_ended := array[
        public._t_job(c, 'succeeded', '5 hours', p_counts => '{"added": 1, "skipped": 0, "waiting": 0, "invalid": 0}'),
        public._t_job(c, 'failed', '4 hours', 'login_rejected'),
        public._t_job(c, 'failed', '3 hours', 'service_error'),
        public._t_job(c, 'canceled', '2 hours', 'canceled_by_user'),
        public._t_job(c, 'expired', '30 hours', p_finished_ago => '6 hours')
    ];
    v_before := public._t_state();
    foreach v_id in array v_ended || array[v_waiting, gen_random_uuid()] loop
        v := public._t_stage(svc, v_id, 'reading');
        assert v = '{"result": "gone"}'::jsonb,
            format('FAIL: (V3) a stage for a request that is not running (%s) answered: %s',
                   coalesce((select status from public.logbook_import_jobs where id = v_id), 'no such request'), v);
    end loop;
    v := public._t_as(svc, $q$select public.logbook_import_stage(null, 'reading')$q$);
    assert v = '{"result": "gone"}'::jsonb, 'FAIL: (V3) a stage with no request id answered: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (V3) a stage that answered gone changed something';
    raise notice 'PASS: (V3) each of the three stages is accepted on a running request in any order and is its sign of life, whatever the switch and the stop mark; another stage raises; a request that is not running answers gone and nothing changes';
    perform public._t_end('V3');
end $$;

-- (V4) Failing a running request. login_rejected ends it and leaves the line open; login_unclear
-- and service_error end it and stop the line with that reason. Any other code raises. For a
-- request that is not running the answer is `gone`, nothing changes and the line is not stopped.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();   c uuid := public._t_person();
    d uuid := public._t_person();   e uuid := public._t_person();
    v_job uuid; v_waiting uuid; v_ended uuid[]; v_id uuid;
    v jsonb; v_before jsonb; v_code text; v_got text;
    r public.logbook_import_jobs;
begin
    perform public._t_switch_on();
    v_job     := public._t_job(a, 'running', '1 hour', p_beat_ago => '2 minutes');
    update public.logbook_import_jobs set stage = 'reading' where id = v_job;
    v_waiting := public._t_job(b, 'queued', '10 minutes');
    -- Not for a person, not even for the person whose request it is. ((V0) has every caller.)
    v_before := public._t_state();
    assert public._t_try(a, public._t_sql_fail(v_job, 'login_rejected')) = '42501: not the import service',
        'FAIL: (V4) a person failed a request: ' || public._t_try(a, public._t_sql_fail(v_job, 'login_rejected'));
    assert public._t_state() = v_before, 'FAIL: (V4) a refused fail changed something';

    -- A code outside the three raises and changes nothing: not for a running request, not for
    -- any other. (The codes the tidy and the cancel write are theirs alone.)
    foreach v_code in array array['canceled_by_user', 'canceled_by_service', 'silent_job', 'expired', 'test',
                                  'LOGIN_REJECTED', ' service_error', ''] loop
        foreach v_id in array array[v_job, v_waiting, gen_random_uuid()] loop
            v_got := public._t_try(svc, public._t_sql_fail(v_id, v_code));
            assert v_got = '22023: unknown failure code', format('FAIL: (V4) the code "%s" did not raise: %s', v_code, v_got);
        end loop;
    end loop;
    v_got := public._t_try(svc, format('select public.logbook_import_fail(%L, null)', v_job));
    assert v_got = '22023: unknown failure code', 'FAIL: (V4) a code of null did not raise: ' || v_got;
    assert public._t_state() = v_before, 'FAIL: (V4) a fail with an unknown code changed something';

    -- login_rejected: the request ends, the line stays open.
    v := public._t_fail(svc, v_job, 'login_rejected');
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (V4) a fail with login_rejected on a running request: ' || v::text;
    select * into r from public.logbook_import_jobs where id = v_job;
    assert r.status = 'failed' and r.stage is null and r.code = 'login_rejected' and r.finished_at = now() and not r.seen,
        'FAIL: (V4) after login_rejected the request is not failed with that code, ended now, without a stage and unseen: ' || to_jsonb(r)::text;
    assert r.created_at = now() - interval '1 hour' and r.claimed_at = now() - interval '1 hour'
       and r.heartbeat_at = now() - interval '2 minutes' and r.counts is null and r.removed_at is null,
        'FAIL: (V4) the fail changed more of the request than its ending: ' || to_jsonb(r)::text;
    assert (select enabled and not line_stopped and stop_reason is null from public.logbook_import_config),
        'FAIL: (V4) a rejected login stopped the line or touched the switch';
    assert (select status = 'queued' from public.logbook_import_jobs where id = v_waiting)
       and (select count(*) from public.logbook_import_secrets where job_id = v_waiting) = 1,
        'FAIL: (V4) failing one request touched another, or its sealed login';

    -- Failing it a second time, even with a code that would stop the line: gone, nothing changes.
    v_before := public._t_state();
    v := public._t_fail(svc, v_job, 'service_error');
    assert v = '{"result": "gone"}'::jsonb, 'FAIL: (V4) a second fail for the same request: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (V4) a second fail changed the request or stopped the line';

    -- login_unclear: the request ends and the line stops with that reason.
    v_job := public._t_job(c, 'running', '30 minutes', p_beat_ago => '1 minute');
    v := public._t_fail(svc, v_job, 'login_unclear');
    assert v = '{"result": "ok"}'::jsonb
       and (select status = 'failed' and stage is null and code = 'login_unclear' and finished_at = now() and not seen
            from public.logbook_import_jobs where id = v_job),
        'FAIL: (V4) a fail with login_unclear: ' || v::text;
    assert (select enabled and line_stopped and stop_reason = 'login_unclear' from public.logbook_import_config),
        'FAIL: (V4) login_unclear did not stop the line with that reason, or touched the switch';

    -- service_error: the same, and the newer reason replaces the older one.
    v_job := public._t_job(d, 'running', '20 minutes', p_beat_ago => '1 minute');
    v := public._t_fail(svc, v_job, 'service_error');
    assert v = '{"result": "ok"}'::jsonb
       and (select status = 'failed' and stage is null and code = 'service_error' and finished_at = now() and not seen
            from public.logbook_import_jobs where id = v_job),
        'FAIL: (V4) a fail with service_error: ' || v::text;
    assert (select enabled and line_stopped and stop_reason = 'service_error' from public.logbook_import_config),
        'FAIL: (V4) service_error did not stop the line with that reason, or touched the switch';

    -- A rejected login while the line is already stopped for something else leaves that mark alone.
    update public.logbook_import_config set stop_reason = 'test';
    v_job := public._t_job(e, 'running', '15 minutes', p_beat_ago => '1 minute');
    v := public._t_fail(svc, v_job, 'login_rejected');
    assert v = '{"result": "ok"}'::jsonb
       and (select status = 'failed' and code = 'login_rejected' from public.logbook_import_jobs where id = v_job)
       and (select line_stopped and stop_reason = 'test' from public.logbook_import_config),
        'FAIL: (V4) a rejected login changed a stop mark that was already there';

    -- gone: no such request, no id, a waiting request, and each ending. With the line open
    -- again, a `gone` leaves it open, service_error or not.
    update public.logbook_import_config set line_stopped = false, stop_reason = null;
    v_ended := array[
        public._t_job(e, 'succeeded', '5 hours', p_counts => '{"added": 1, "skipped": 0, "waiting": 0, "invalid": 0}'),
        public._t_job(e, 'canceled', '2 hours', 'canceled_by_user'),
        public._t_job(e, 'expired', '30 hours', p_finished_ago => '6 hours'),
        v_job
    ];
    v_before := public._t_state();
    foreach v_code in array array['service_error', 'login_unclear', 'login_rejected'] loop
        foreach v_id in array v_ended || array[v_waiting, gen_random_uuid()] loop
            v := public._t_fail(svc, v_id, v_code);
            assert v = '{"result": "gone"}'::jsonb,
                format('FAIL: (V4) a fail with %s for a request that is not running (%s) answered: %s', v_code,
                       coalesce((select status from public.logbook_import_jobs where id = v_id), 'no such request'), v);
        end loop;
        v := public._t_as(svc, format('select public.logbook_import_fail(null, %L)', v_code));
        assert v = '{"result": "gone"}'::jsonb, 'FAIL: (V4) a fail with no request id answered: ' || v::text;
    end loop;
    assert public._t_state() = v_before,
        'FAIL: (V4) a fail that answered gone changed a request, deleted a login or stopped the line';
    assert (select status = 'queued' from public.logbook_import_jobs where id = v_waiting)
       and (select count(*) from public.logbook_import_secrets where job_id = v_waiting) = 1,
        'FAIL: (V4) a waiting request was failed, or lost its sealed login';

    -- A request whose account was deleted while it ran: its row went with the account, so the
    -- fail and the stage answer gone, and the line stays open.
    v_job := public._t_job(d, 'running', '10 minutes', p_beat_ago => '1 minute');
    delete from auth.users where id = d;
    assert not exists (select 1 from public.logbook_import_jobs where id = v_job), 'FAIL: (V4) setup: the request should have gone with its account';
    assert public._t_fail(svc, v_job, 'service_error') = '{"result": "gone"}'::jsonb
       and public._t_stage(svc, v_job, 'saving') = '{"result": "gone"}'::jsonb,
        'FAIL: (V4) a fail or a stage for a request whose account was deleted did not answer gone';
    assert (select enabled and not line_stopped and stop_reason is null from public.logbook_import_config),
        'FAIL: (V4) a fail for a request whose account was deleted stopped the line';

    -- The switch plays no part: with the import switched off, a running request can still be failed.
    update public.logbook_import_config set enabled = false;
    v_job := public._t_job(a, 'running', '10 minutes', p_beat_ago => '1 minute');
    v := public._t_fail(svc, v_job, 'service_error');
    assert v = '{"result": "ok"}'::jsonb
       and (select status = 'failed' and code = 'service_error' from public.logbook_import_jobs where id = v_job)
       and (select not enabled and line_stopped and stop_reason = 'service_error' from public.logbook_import_config),
        'FAIL: (V4) with the import switched off, a running request could not be failed: ' || v::text;
    raise notice 'PASS: (V4) login_rejected ends a running request and leaves the line open; login_unclear and service_error end it and stop the line with that reason; another code raises; a request that is not running, or went with its account, answers gone and the line stays as it was; the switch plays no part';
    perform public._t_end('V4');
end $$;

-- (V5) Stopping the line and opening it again. A stop takes one of seven reasons and nothing
-- else; the newest reason is the one shown. While the line is stopped a pickup hands nothing
-- over; after the restart it does. Neither touches the master switch, a request or a login.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();
    v_job uuid; v_reason text; v_got text; v jsonb; v_before jsonb; v_rows jsonb;
begin
    perform public._t_switch_on();
    v_job := public._t_job(a, 'queued', '1 hour');
    v_rows := public._t_state() - 'config';
    -- Not for a person. ((V0) has every caller.)
    v_before := public._t_state();
    assert public._t_try(a, public._t_sql_stop('test')) = '42501: not the import service'
       and public._t_try(a, public._t_sql_resume()) = '42501: not the import service',
        'FAIL: (V5) a person stopped or restarted the line: ' || public._t_try(a, public._t_sql_stop('test'))
        || ' / ' || public._t_try(a, public._t_sql_resume());
    assert public._t_state() = v_before, 'FAIL: (V5) a refused stop or restart changed something';

    -- Each of the seven reasons is accepted, on an open line and over the reason before it.
    foreach v_reason in array array['login_unclear', 'service_error', 'silent_job', 'service_not_ready',
                                    'login_left_behind', 'source_changed', 'test'] loop
        v_got := public._t_try(svc, public._t_sql_stop(v_reason));
        assert v_got = 'answered: true', format('FAIL: (V5) a stop with the reason %s: %s', v_reason, v_got);
        assert (select line_stopped and stop_reason = v_reason and enabled from public.logbook_import_config),
            format('FAIL: (V5) after a stop with the reason %s the line is not stopped with it, or the switch was touched', v_reason);
        v := public._t_claim(svc);
        assert v = '[]'::jsonb, format('FAIL: (V5) with the line stopped (%s) a pickup handed over: %s', v_reason, v);
    end loop;
    assert public._t_state() - 'config' = v_rows, 'FAIL: (V5) a stop changed a request or a sealed login';

    -- The same reason again: nothing changes.
    v_before := public._t_state();
    v_got := public._t_try(svc, public._t_sql_stop('test'));
    assert v_got = 'answered: true', 'FAIL: (V5) the same stop a second time: ' || v_got;
    assert public._t_state() = v_before, 'FAIL: (V5) the same stop a second time changed something';

    -- Any other reason raises, and the line stays as it was. (login_rejected is a way for a
    -- request to end, never a reason to stop the line.)
    foreach v_reason in array array['login_rejected', 'canceled_by_service', 'canceled_by_user', 'expired',
                                    'sweep_stale', 'Test', ' test', 'because', ''] loop
        v_got := public._t_try(svc, public._t_sql_stop(v_reason));
        assert v_got = '22023: unknown stop reason', format('FAIL: (V5) a stop with the reason "%s" did not raise: %s', v_reason, v_got);
    end loop;
    v_got := public._t_try(svc, 'select to_jsonb(public.logbook_import_stop_line(null) is not null)');
    assert v_got = '22023: unknown stop reason', 'FAIL: (V5) a stop with no reason did not raise: ' || v_got;
    assert public._t_state() = v_before, 'FAIL: (V5) a refused stop changed something';

    -- The restart clears the mark and its reason, and the waiting request is picked up.
    v_got := public._t_try(svc, public._t_sql_resume());
    assert v_got = 'answered: true', 'FAIL: (V5) the restart: ' || v_got;
    assert (select not line_stopped and stop_reason is null and enabled from public.logbook_import_config),
        'FAIL: (V5) after the restart the line is not open with no reason, or the switch was touched';
    assert public._t_state() - 'config' = v_rows, 'FAIL: (V5) the restart changed a request or a sealed login';
    -- A restart of an open line changes nothing.
    v_before := public._t_state();
    v_got := public._t_try(svc, public._t_sql_resume());
    assert v_got = 'answered: true' and public._t_state() = v_before, 'FAIL: (V5) a restart of an open line: ' || v_got;
    v := public._t_claim(svc);
    assert jsonb_array_length(v) = 1 and (v #>> '{0,job_id}')::uuid = v_job,
        'FAIL: (V5) after the restart the waiting request was not handed over: ' || v::text;

    -- With the import switched off both still work, and neither switches it on.
    update public.logbook_import_config set enabled = false;
    v_got := public._t_try(svc, public._t_sql_stop('source_changed'));
    assert v_got = 'answered: true'
       and (select not enabled and line_stopped and stop_reason = 'source_changed' from public.logbook_import_config),
        'FAIL: (V5) a stop while the import is switched off: ' || v_got;
    v_got := public._t_try(svc, public._t_sql_resume());
    assert v_got = 'answered: true'
       and (select not enabled and not line_stopped and stop_reason is null from public.logbook_import_config),
        'FAIL: (V5) a restart while the import is switched off: ' || v_got;
    raise notice 'PASS: (V5) a stop takes each of the seven reasons and no other, and the newest reason shows; a stopped line hands nothing over; the restart clears the mark and the next pickup works; neither touches the switch, a request or a login';
    perform public._t_end('V5');
end $$;

-- (V6) THE EMERGENCY STOP. Every sealed login is deleted, every waiting request is canceled
-- with the code canceled_by_service, and the master switch is turned off. A running request is
-- untouched and can still report and be failed. A second call changes nothing. Nothing in the
-- import service's reach switches the import on again.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();   c uuid := public._t_person();
    d uuid := public._t_person();   e uuid := public._t_person();
    v_first uuid; v_second uuid; v_no_login uuid; v_running uuid; v_ended uuid;
    v jsonb; v_before jsonb; v_untouched jsonb; v_config jsonb; v_got text; v_id uuid;
    r public.logbook_import_jobs;
begin
    perform public._t_switch_on();
    update public.logbook_import_config set line_stopped = true, stop_reason = 'test';
    v_first    := public._t_job(a, 'queued', '2 hours');
    v_second   := public._t_job(b, 'queued', '1 hour');
    v_no_login := public._t_job(c, 'queued', '30 minutes', p_login => false);
    v_running  := public._t_job(d, 'running', '10 minutes', p_beat_ago => '1 minute');
    -- An ended request with a login still beside it (made by hand: no function leaves one).
    -- "Every sealed login" means this one too.
    v_ended    := public._t_job(e, 'failed', '3 hours', 'login_rejected', p_login => true);
    select jsonb_agg(to_jsonb(j) order by j.id) into v_untouched
    from public.logbook_import_jobs j where j.id in (v_running, v_ended);
    select to_jsonb(cfg) - 'enabled' into v_config from public.logbook_import_config cfg;

    -- Not for a person. ((V0) has every caller.)
    v_before := public._t_state();
    v_got := public._t_try(a, public._t_sql_estop());
    assert v_got = '42501: not the import service', 'FAIL: (V6) a person ran the emergency stop: ' || v_got;
    assert public._t_state() = v_before, 'FAIL: (V6) a refused emergency stop changed something';

    v := public._t_estop(svc);
    assert v = '{"logins_deleted": 3, "canceled": 3}'::jsonb, 'FAIL: (V6) the emergency stop answered: ' || v::text;
    assert (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (V6) a sealed login is left after the emergency stop';
    foreach v_id in array array[v_first, v_second, v_no_login] loop
        select * into r from public.logbook_import_jobs where id = v_id;
        assert r.status = 'canceled' and r.code = 'canceled_by_service' and r.finished_at = now() and not r.seen
           and r.stage is null and r.claimed_at is null and r.heartbeat_at is null and r.counts is null,
            'FAIL: (V6) a waiting request is not canceled by the service, ended now and unseen: ' || to_jsonb(r)::text;
    end loop;
    assert (select jsonb_agg(to_jsonb(j) order by j.id) from public.logbook_import_jobs j where j.id in (v_running, v_ended))
           = v_untouched,
        'FAIL: (V6) the emergency stop changed a running request or one that had ended';
    assert (select not enabled from public.logbook_import_config), 'FAIL: (V6) the master switch is still on';
    assert (select to_jsonb(cfg) - 'enabled' from public.logbook_import_config cfg) = v_config,
        'FAIL: (V6) the emergency stop changed more of the config row than the master switch';

    -- A second call changes nothing more.
    v_before := public._t_state();
    v := public._t_estop(svc);
    assert v = '{"logins_deleted": 0, "canceled": 0}'::jsonb, 'FAIL: (V6) a second emergency stop answered: ' || v::text;
    assert public._t_state() = v_before, 'FAIL: (V6) a second emergency stop changed something';

    -- The people: a canceled request they did not cancel is shown to them as not yet seen, the
    -- import reads as off, and a new request is refused.
    v := public._t_overview(a);
    assert v ->> 'available' = 'false' and v -> 'open_job' = 'null'::jsonb
       and v #>> '{unseen,status}' = 'canceled' and v #>> '{unseen,code}' = 'canceled_by_service',
        'FAIL: (V6) after the emergency stop the person''s overview: ' || v::text;
    v := public._t_request(a, gen_random_uuid());
    assert v = '{"result": "switched_off"}'::jsonb, 'FAIL: (V6) a request after the emergency stop: ' || v::text;
    assert (select count(*) from public.logbook_import_secrets) = 0, 'FAIL: (V6) a sealed login came in after the emergency stop';

    -- The import service: nothing to pick up, and the peek says why.
    v := public._t_claim(svc);
    assert v = '[]'::jsonb, 'FAIL: (V6) a pickup after the emergency stop handed over: ' || v::text;
    v := public._t_peek(svc);
    assert v = jsonb_build_object('enabled', false, 'line_stopped', true, 'stop_reason', 'test',
                                  'waiting', 0, 'running_job', v_running, 'key_id', 'key-1'),
        'FAIL: (V6) the peek after the emergency stop: ' || v::text;
    -- Opening the line again does not switch the import on: only the owner does that.
    v := public._t_resume(svc);
    assert (select not enabled and not line_stopped from public.logbook_import_config),
        'FAIL: (V6) restarting the line switched the import on again, or did not open the line';

    -- The request that was running goes on: it reports a stage, and it can be failed.
    v := public._t_stage(svc, v_running, 'reading');
    assert v = '{"result": "ok"}'::jsonb and (select stage = 'reading' from public.logbook_import_jobs where id = v_running),
        'FAIL: (V6) after the emergency stop the running request could not report its stage: ' || v::text;
    v := public._t_fail(svc, v_running, 'service_error');
    assert v = '{"result": "ok"}'::jsonb
       and (select status = 'failed' and code = 'service_error' from public.logbook_import_jobs where id = v_running)
       and (select not enabled and line_stopped and stop_reason = 'service_error' from public.logbook_import_config),
        'FAIL: (V6) after the emergency stop the running request could not be failed: ' || v::text;
    raise notice 'PASS: (V6) the emergency stop deletes every sealed login, cancels every waiting request with canceled_by_service and switches the import off; a running request is untouched and can still report and be failed; a second call changes nothing; nothing the import service can call switches the import on again';
    perform public._t_end('V6');
end $$;

-- (V6b) The emergency stop with the import already switched off: what waits is still canceled
-- and every login still deleted. And with nothing at all to do it answers two zeros.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();
    v_job uuid; v jsonb; v_before jsonb;
begin
    v_before := public._t_state();
    v := public._t_estop(svc);
    assert v = '{"logins_deleted": 0, "canceled": 0}'::jsonb and public._t_state() = v_before,
        'FAIL: (V6b) an emergency stop with nothing to do: ' || v::text;

    update public.logbook_import_config set key_id = 'key-1';   -- the switch stays off
    v_job := public._t_job(a, 'queued', '1 hour');
    v := public._t_estop(svc);
    assert v = '{"logins_deleted": 1, "canceled": 1}'::jsonb, 'FAIL: (V6b) the emergency stop with the switch already off: ' || v::text;
    assert (select status = 'canceled' and code = 'canceled_by_service' from public.logbook_import_jobs where id = v_job)
       and (select count(*) from public.logbook_import_secrets) = 0
       and (select not enabled from public.logbook_import_config),
        'FAIL: (V6b) with the switch already off, the waiting request was not canceled or its login not deleted';
    raise notice 'PASS: (V6b) with the import already switched off the emergency stop still cancels what waits and deletes every login; with nothing to do it answers two zeros and changes nothing';
    perform public._t_end('V6b');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (W) The sweep
-- What the scheduler runs every 5 minutes: the tidy, and the stamp that says the sweep is
-- alive. It is called here as the scheduler calls it, as the owner of the tables.

-- (W1) One sweep over a database with everything in it. A request made 25 hours ago expires and
-- its login is deleted; one made 23 hours ago is untouched. A running request silent for 11
-- minutes fails with service_error and the line stops; one silent for 9 minutes is untouched.
-- A waiting request whose invite is gone is canceled. The stamp is now, so the import reads as
-- on again. The answer is the tidy's.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();   c uuid := public._t_person();
    d uuid := public._t_person();   e uuid := public._t_person(false);
    v_old uuid; v_young uuid; v_silent uuid; v_quiet uuid; v_uninvited uuid;
    v jsonb; v_before jsonb; v_untouched jsonb;
begin
    -- With no request at all and the import never switched on, the sweep still stamps: the
    -- stamp says the scheduler is alive, whatever there is to do.
    v := public.logbook_import_sweep();
    assert v = '{"expired": 0, "canceled": 0, "logins_deleted": 0, "silent": 0}'::jsonb
       and (select last_sweep_at = now() and not enabled from public.logbook_import_config),
        'FAIL: (W1) a sweep over an empty database did not stamp its time, or did more: ' || v::text;

    perform public._t_switch_on();
    update public.logbook_import_config set last_sweep_at = now() - interval '1 hour';
    v_old       := public._t_job(a, 'queued', '25 hours');
    v_young     := public._t_job(b, 'queued', '23 hours');
    v_silent    := public._t_job(c, 'running', '1 hour', p_beat_ago => '11 minutes');
    v_quiet     := public._t_job(d, 'running', '1 hour', p_beat_ago => '9 minutes');
    v_uninvited := public._t_job(e, 'queued', '1 hour');
    select jsonb_agg(to_jsonb(j) order by j.id) into v_untouched
    from public.logbook_import_jobs j where j.id in (v_young, v_quiet);
    assert not public.logbook_import_is_on(), 'FAIL: (W1) setup: with the sweep an hour stale the import should read as off';
    update public.logbook_import_config set stale_ping_at = null;

    v := public.logbook_import_sweep();
    assert v = '{"expired": 1, "canceled": 1, "logins_deleted": 2, "silent": 1}'::jsonb,
        'FAIL: (W1) the sweep answered: ' || v::text;
    assert (select status = 'expired' and finished_at = now() from public.logbook_import_jobs where id = v_old)
       and (select status = 'canceled' and code = 'canceled_by_service' from public.logbook_import_jobs where id = v_uninvited)
       and (select status = 'failed' and code = 'service_error' and stage is null and finished_at = now()
            from public.logbook_import_jobs where id = v_silent),
        'FAIL: (W1) the sweep did not expire the 25-hour-old request, cancel the one without an invite and fail the silent one';
    assert (select array_agg(s.job_id) from public.logbook_import_secrets s) = array[v_young],
        'FAIL: (W1) after the sweep the sealed logins are not exactly the one of the 23-hour-old request';
    assert (select jsonb_agg(to_jsonb(j) order by j.id) from public.logbook_import_jobs j where j.id in (v_young, v_quiet))
           = v_untouched,
        'FAIL: (W1) the sweep touched a request made 23 hours ago or one silent for 9 minutes';
    assert (select line_stopped and stop_reason = 'silent_job' and enabled from public.logbook_import_config),
        'FAIL: (W1) the sweep failed a silent request without stopping the line, or touched the switch';
    assert (select last_sweep_at = now() from public.logbook_import_config),
        'FAIL: (W1) the sweep did not stamp its time';
    v := public._t_overview(b);
    assert v ->> 'available' = 'true', 'FAIL: (W1) after a sweep the import does not read as on: ' || v::text;

    -- A second sweep finds nothing to do. It still stamps.
    update public.logbook_import_config set last_sweep_at = now() - interval '20 minutes';
    v_before := public._t_state();
    v := public.logbook_import_sweep();
    assert v = '{"expired": 0, "canceled": 0, "logins_deleted": 0, "silent": 0}'::jsonb,
        'FAIL: (W1) a second sweep answered: ' || v::text;
    assert (select last_sweep_at = now() from public.logbook_import_config), 'FAIL: (W1) a sweep with nothing to do did not stamp its time';
    update public.logbook_import_config set last_sweep_at = now() - interval '20 minutes';
    assert public._t_state() = v_before, 'FAIL: (W1) a sweep with nothing to do changed more than its stamp';
    raise notice 'PASS: (W1) one sweep expires a 25-hour-old request and deletes its login, leaves a 23-hour-old one, fails a request silent for 11 minutes and stops the line, leaves one silent for 9, cancels a request whose invite is gone, and stamps its time, so the import reads as on again';
    perform public._t_end('W1');
end $$;

-- (W2) A pickup whose answer never arrived. The request is running, at signing_in, and nothing
-- follows. 9 minutes after the pickup a sweep leaves it; at 10 minutes the sweep fails it with
-- service_error and stops the line. The login was deleted at the pickup, so nothing of it is
-- left to delete.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();
    v_job uuid; v jsonb;
begin
    perform public._t_switch_on();
    v_job := public._t_job(a, 'queued', '1 hour');
    v := public._t_claim(svc);
    assert (v #>> '{0,job_id}')::uuid = v_job and (select count(*) from public.logbook_import_secrets) = 0, 'FAIL: (W2) setup: ' || v::text;

    update public.logbook_import_jobs set claimed_at = now() - interval '9 minutes', heartbeat_at = now() - interval '9 minutes'
    where id = v_job;
    v := public.logbook_import_sweep();
    assert v -> 'silent' = '0'::jsonb and (select status = 'running' and stage = 'signing_in' from public.logbook_import_jobs where id = v_job),
        'FAIL: (W2) 9 minutes after the pickup the sweep did not leave the request running: ' || v::text;

    update public.logbook_import_jobs set claimed_at = now() - interval '10 minutes', heartbeat_at = now() - interval '10 minutes'
    where id = v_job;
    v := public.logbook_import_sweep();
    assert v = '{"expired": 0, "canceled": 0, "logins_deleted": 0, "silent": 1}'::jsonb, 'FAIL: (W2) the sweep 10 minutes after the pickup: ' || v::text;
    assert (select status = 'failed' and code = 'service_error' and stage is null and not seen from public.logbook_import_jobs where id = v_job)
       and (select line_stopped and stop_reason = 'silent_job' from public.logbook_import_config),
        'FAIL: (W2) 10 minutes after a pickup that was never followed up, the request is not failed with service_error and the line stopped';
    raise notice 'PASS: (W2) a request picked up and never heard of again is left at 9 minutes and failed with service_error at 10, and the line stops';
    perform public._t_end('W2');
end $$;

-- (W3) The sweep stamps only when its tidy went through. Here the tidy is replaced by one that
-- raises (inside a transaction that is rolled back): the sweep raises too, and the stamp is as
-- it was, so a sweep that cannot do its work goes stale and the import closes.
begin;
create or replace function public.logbook_import_tidy() returns jsonb
    language plpgsql set search_path = ''
as $f$ begin raise exception 'the tidy failed' using errcode = 'P0001'; end $f$;
do $$
declare v_msg text;
begin
    update public.logbook_import_config set enabled = true, last_sweep_at = now() - interval '1 hour';
    begin
        perform public.logbook_import_sweep();
        raise exception 'FAIL: (W3) the sweep answered although its tidy failed';
    exception when raise_exception then
        get stacked diagnostics v_msg = message_text;
        if v_msg like 'FAIL%' then raise; end if;
        assert v_msg = 'the tidy failed', 'FAIL: (W3) the sweep raised something else: ' || v_msg;
    end;
    assert (select last_sweep_at = now() - interval '1 hour' from public.logbook_import_config),
        'FAIL: (W3) a sweep whose tidy failed left its stamp behind';
    raise notice 'PASS: (W3) a sweep whose tidy fails raises and leaves no stamp';
end $$;
rollback;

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

-- (G3) A new request: one post, the fixed sentence, to the address in the config row. Nothing
-- else a person does posts anything: not a retry, not a refused request, not an overview, not
-- the seen mark, not a cancel.
do $$
declare
    a uuid := public._t_person();   b uuid := public._t_person();   c uuid := public._t_person(false);
    v_job uuid := gen_random_uuid(); v jsonb;
begin
    perform public._t_switch_on();
    update public.logbook_import_config set webhook_url = 'https://example.test/owner-hook';
    v := public._t_request(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (G3) setup: ' || v::text;
    assert public._t_pings() = jsonb_build_array(public._t_ping_body('new_request')),
        'FAIL: (G3) a new request did not post exactly the one fixed sentence: ' || public._t_pings()::text;
    assert (select array_agg(url) from net._test_calls) = array['https://example.test/owner-hook'],
        'FAIL: (G3) the post did not go to the address in the config row';

    v := public._t_request(a, v_job);                    -- the same request again
    v := public._t_request(a, gen_random_uuid());        -- a second one while the first waits
    assert v = '{"result": "open_request"}'::jsonb, 'FAIL: (G3) setup: ' || v::text;
    v := public._t_request(c, gen_random_uuid());        -- not invited
    v := public._t_request(b, gen_random_uuid(), 'another-key');
    v := public._t_overview(a);
    v := public._t_cancel(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (G3) setup: ' || v::text;
    perform public._t_seen(a, v_job);
    assert jsonb_array_length(public._t_pings()) = 1,
        'FAIL: (G3) a retry, a refused request, an overview, a cancel or the seen mark posted something: ' || public._t_pings()::text;

    -- The next accepted request, by anyone: one more.
    v := public._t_request(b, gen_random_uuid());
    assert v = '{"result": "ok"}'::jsonb
       and public._t_pings() = jsonb_build_array(public._t_ping_body('new_request'), public._t_ping_body('new_request')),
        'FAIL: (G3) a second accepted request did not post exactly once more: ' || public._t_pings()::text;
    assert public._t_pings()::text !~* '[0-9a-f]{8}-[0-9a-f]{4}' and position('Person' in public._t_pings()::text) = 0,
        'FAIL: (G3) a post carries an id or a name: ' || public._t_pings()::text;
    raise notice 'PASS: (G3) a new request posts one fixed sentence to the owner''s address; a retry, a refused request, an overview, a cancel and the seen mark post nothing';
    perform public._t_end('G3');
end $$;

-- (G4) How a request ends, as the import service reports it. service_error: exactly one post,
-- the failure's, though it stops the line as well. login_unclear: the same. login_rejected:
-- none. Nothing for a pickup, a stage, a `gone`, or opening the line again.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();   c uuid := public._t_person();
    v_job uuid; v jsonb;
begin
    perform public._t_switch_on();
    update public.logbook_import_config set webhook_url = 'https://example.test/owner-hook';
    v_job := public._t_job(a, 'queued', '1 hour');
    delete from net._test_calls;

    v := public._t_claim(svc);
    assert (v #>> '{0,job_id}')::uuid = v_job, 'FAIL: (G4) setup: ' || v::text;
    v := public._t_stage(svc, v_job, 'reading');
    v := public._t_stage(svc, v_job, 'saving');
    v := public._t_fail(svc, v_job, 'login_rejected');
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (G4) setup: ' || v::text;
    assert public._t_pings() = '[]'::jsonb,
        'FAIL: (G4) a pickup, a stage or a rejected login posted something: ' || public._t_pings()::text;

    v_job := public._t_job(b, 'running', '10 minutes', p_beat_ago => '1 minute');
    v := public._t_fail(svc, v_job, 'login_unclear');
    assert v = '{"result": "ok"}'::jsonb and (select line_stopped from public.logbook_import_config), 'FAIL: (G4) setup: ' || v::text;
    assert public._t_pings() = jsonb_build_array(public._t_ping_body('login_unclear')),
        'FAIL: (G4) login_unclear did not post exactly one sentence, the failure''s: ' || public._t_pings()::text;

    delete from net._test_calls;
    v := public._t_resume(svc);
    v_job := public._t_job(c, 'running', '10 minutes', p_beat_ago => '1 minute');
    v := public._t_fail(svc, v_job, 'service_error');
    assert v = '{"result": "ok"}'::jsonb and (select line_stopped from public.logbook_import_config), 'FAIL: (G4) setup: ' || v::text;
    assert public._t_pings() = jsonb_build_array(public._t_ping_body('service_error')),
        'FAIL: (G4) service_error did not post exactly one sentence, the failure''s, although it stops the line too: '
        || public._t_pings()::text;

    -- The same failure reported again answers gone and posts nothing; neither does a peek, nor
    -- a row that is written again without its status changing.
    v := public._t_fail(svc, v_job, 'service_error');
    assert v = '{"result": "gone"}'::jsonb, 'FAIL: (G4) setup: ' || v::text;
    v := public._t_peek(svc);
    update public.logbook_import_jobs set status = status, seen = true where id = v_job;
    assert jsonb_array_length(public._t_pings()) = 1,
        'FAIL: (G4) a gone, a peek or a row written without a change of status posted something: ' || public._t_pings()::text;
    assert public._t_pings()::text !~* '[0-9a-f]{8}-[0-9a-f]{4}' and position('Person' in public._t_pings()::text) = 0,
        'FAIL: (G4) a post carries an id or a name: ' || public._t_pings()::text;
    raise notice 'PASS: (G4) service_error and login_unclear each post exactly one sentence, the failure''s, though they stop the line too; a rejected login, a pickup, a stage, a gone and a restart post nothing';
    perform public._t_end('G4');
end $$;

-- (G5) What the tidy does. An expiry posts one sentence per expired request. A running request
-- that went silent posts one sentence of its own, not the service_error one beside it. A
-- request canceled because its invite is gone posts nothing (the owner took the invite away).
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();   c uuid := public._t_person();
    d uuid := public._t_person(false);   e uuid := public._t_person();   f uuid := public._t_person();
    v_job uuid; v jsonb;
begin
    perform public._t_switch_on();
    update public.logbook_import_config set webhook_url = 'https://example.test/owner-hook';
    perform public._t_job(a, 'queued', '25 hours');
    perform public._t_job(b, 'queued', '26 hours');
    perform public._t_job(c, 'queued', '23 hours');
    perform public._t_job(d, 'queued', '1 hour');
    delete from net._test_calls;
    v := public.logbook_import_tidy();
    assert v = '{"expired": 2, "canceled": 1, "logins_deleted": 3, "silent": 0}'::jsonb, 'FAIL: (G5) setup: ' || v::text;
    assert public._t_pings() = jsonb_build_array(public._t_ping_body('expired'), public._t_ping_body('expired')),
        'FAIL: (G5) two expired requests and one canceled for its invite did not post exactly two expiry sentences: '
        || public._t_pings()::text;

    -- A silent request, found here by a person's overview.
    delete from net._test_calls;
    v_job := public._t_job(e, 'running', '1 hour', p_beat_ago => '11 minutes');
    assert public._t_pings() = '[]'::jsonb, 'FAIL: (G5) a running request made by hand posted something';
    v := public._t_overview(c);
    assert (select status = 'failed' and code = 'service_error' from public.logbook_import_jobs where id = v_job)
       and (select line_stopped and stop_reason = 'silent_job' from public.logbook_import_config), 'FAIL: (G5) setup';
    assert public._t_pings() = jsonb_build_array(public._t_ping_body('silent_job')),
        'FAIL: (G5) a silent request did not post exactly one sentence, its own: ' || public._t_pings()::text;

    -- The mark that told the two apart is gone again: a service_error reported by the import
    -- service right after it, in the same transaction, gets the service_error sentence, and
    -- the setting no longer names this transaction.
    delete from net._test_calls;
    v_job := public._t_job(f, 'running', '10 minutes', p_beat_ago => '1 minute');
    v := public._t_fail(svc, v_job, 'service_error');
    assert public._t_pings() = jsonb_build_array(public._t_ping_body('service_error')),
        'FAIL: (G5) a service_error after a silent request, in the same transaction, was posted as something else: ' || public._t_pings()::text;
    assert current_setting('logbook_import.silent_job', true) is distinct from pg_current_xact_id()::text,
        'FAIL: (G5) the tidy left its mark for a silent request behind';
    assert public._t_pings()::text !~* '[0-9a-f]{8}-[0-9a-f]{4}' and position('Person' in public._t_pings()::text) = 0,
        'FAIL: (G5) a post carries an id or a name: ' || public._t_pings()::text;
    raise notice 'PASS: (G5) the tidy posts one sentence per expired request and one of its own for a silent request; a request canceled because its invite is gone posts nothing';
    perform public._t_end('G5');
end $$;

-- (G5b) THE MARK NAMES ITS TRANSACTION. What tells a silent request's failure from a failure
-- the import service reports is a custom setting, and a setting is something a connection can
-- carry from one call to the next: the API serves one caller after another on the same
-- connections, and a signed-in caller can set a custom setting for themselves (0011 records
-- that). So the mark is the id of the transaction that is failing a silent request, and the
-- setting counts only while it names the transaction at hand. Anything else in it is not the
-- mark: `on` left on the whole connection, or the id of a transaction that is over.
--
-- _t_mark_holds(what is left in the setting): three failures in ONE transaction, each posted
-- as what it is. The import service reports a service_error; then a tidy finds a silent
-- request; then the import service reports a service_error again, with the tidy's work behind
-- it in the same transaction.
create function public._t_mark_holds(p_left text) returns void
    language plpgsql
as $f$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();
    v_job uuid; v jsonb;
begin
    perform public._t_switch_on();
    update public.logbook_import_config set webhook_url = 'https://example.test/owner-hook';

    v_job := public._t_job(a, 'running', '10 minutes', p_beat_ago => '1 minute');
    delete from net._test_calls;
    v := public._t_fail(svc, v_job, 'service_error');
    assert v = '{"result": "ok"}'::jsonb
       and public._t_pings() = jsonb_build_array(public._t_ping_body('service_error')),
        format('FAIL: (G5b) with %s left in the setting, a failure the import service reported was not posted as service_error: %s',
               p_left, public._t_pings());

    v_job := public._t_job(b, 'running', '1 hour', p_beat_ago => '11 minutes');
    delete from net._test_calls;
    v := public.logbook_import_tidy();
    assert v ->> 'silent' = '1'
       and (select status = 'failed' and code = 'service_error' from public.logbook_import_jobs where id = v_job)
       and (select line_stopped and stop_reason = 'silent_job' from public.logbook_import_config)
       and public._t_pings() = jsonb_build_array(public._t_ping_body('silent_job')),
        format('FAIL: (G5b) with %s left in the setting, a silent request was not posted as silent_job: %s',
               p_left, public._t_pings());

    v_job := public._t_job(a, 'running', '10 minutes', p_beat_ago => '1 minute');
    delete from net._test_calls;
    v := public._t_fail(svc, v_job, 'service_error');
    assert v = '{"result": "ok"}'::jsonb
       and (select line_stopped and stop_reason = 'service_error' from public.logbook_import_config)
       and public._t_pings() = jsonb_build_array(public._t_ping_body('service_error')),
        format('FAIL: (G5b) with %s left in the setting, a failure the import service reported after a silent request, in the same transaction, was not posted as service_error: %s',
               p_left, public._t_pings());
    perform public._t_end('G5b');
end $f$;

-- `on`, on the whole connection.
set logbook_import.silent_job = 'on';
select public._t_mark_holds('"on"') is not null as mark_holds_with_on_left_behind;
-- The tidy in there set the mark for its own transaction only: the connection has what it had.
do $$
begin
    assert current_setting('logbook_import.silent_job', true) = 'on',
        'FAIL: (G5b) a tidy that failed a silent request changed the setting beyond its own transaction: '
        || coalesce(current_setting('logbook_import.silent_job', true), 'null');
end $$;

-- The id of a transaction that is over, on the whole connection: this block is that
-- transaction.
do $$ begin perform set_config('logbook_import.silent_job', pg_current_xact_id()::text, false); end $$;
do $$
declare v_left constant text := current_setting('logbook_import.silent_job', true);
begin
    assert v_left ~ '^[0-9]+$' and v_left <> pg_current_xact_id()::text,
        'FAIL: (G5b) setup: the setting should hold the id of a transaction that is over: ' || coalesce(v_left, 'null');
    perform public._t_mark_holds('the id of a transaction that is over');
    assert current_setting('logbook_import.silent_job', true) is distinct from pg_current_xact_id()::text,
        'FAIL: (G5b) the tidy left its mark behind';
end $$;
-- Nothing at all in it, as on a connection that never met the import.
reset logbook_import.silent_job;
do $$
begin
    assert coalesce(current_setting('logbook_import.silent_job', true), '') = '', 'FAIL: (G5b) setup: the setting should be empty';
    perform public._t_mark_holds('nothing');
    raise notice 'PASS: (G5b) the mark for a silent request is the id of the transaction failing it: with "on", or the id of a transaction that is over, left in the setting, a failure the import service reports is posted as service_error, before and after a silent request in the same transaction, and a silent request as silent_job';
end $$;

-- (G6) A stop by the import service that is not a request failing: one post, which names the
-- reason. The same stop again changes nothing and posts nothing; another reason is news and
-- posts once. Opening the line and the emergency stop post nothing.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();
    v_reason text; v jsonb; v_got text; v_expected jsonb := '[]'::jsonb;
begin
    perform public._t_switch_on();
    update public.logbook_import_config set webhook_url = 'https://example.test/owner-hook';
    perform public._t_job(a, 'queued', '1 hour');
    delete from net._test_calls;

    foreach v_reason in array array['login_unclear', 'service_error', 'silent_job', 'service_not_ready',
                                    'login_left_behind', 'source_changed', 'test'] loop
        v := public._t_stop(svc, v_reason);
        v_expected := v_expected || jsonb_build_array(public._t_ping_body('stopped_' || v_reason));
        assert public._t_pings() = v_expected,
            format('FAIL: (G6) a stop with the reason %s did not post exactly one sentence naming it: %s', v_reason, public._t_pings());
        v := public._t_stop(svc, v_reason);            -- the same stop again
        assert public._t_pings() = v_expected,
            format('FAIL: (G6) the same stop (%s) a second time posted again: %s', v_reason, public._t_pings());
    end loop;
    assert public._t_ping_body('stopped_test') ->> 'content'
           = 'Boardhang: the import service stopped the line of waiting logbook import requests (test).',
        'FAIL: (G6) the sentence for a stop is not the one written down';

    -- Stopped again for the same reason after the line was open in between: that is news.
    v := public._t_resume(svc);
    v := public._t_stop(svc, 'test');
    v_expected := v_expected || jsonb_build_array(public._t_ping_body('stopped_test'));
    assert public._t_pings() = v_expected, 'FAIL: (G6) a stop after a restart did not post: ' || public._t_pings()::text;

    -- A refused stop, a restart and the emergency stop post nothing.
    v_got := public._t_try(svc, public._t_sql_stop('because'));
    v := public._t_resume(svc);
    v := public._t_estop(svc);
    assert v = '{"logins_deleted": 1, "canceled": 1}'::jsonb, 'FAIL: (G6) setup: ' || v::text;
    assert public._t_pings() = v_expected,
        'FAIL: (G6) a refused stop, a restart or the emergency stop posted something: ' || public._t_pings()::text;
    assert public._t_pings()::text !~* '[0-9a-f]{8}-[0-9a-f]{4}' and position('Person' in public._t_pings()::text) = 0,
        'FAIL: (G6) a post carries an id or a name: ' || public._t_pings()::text;
    raise notice 'PASS: (G6) a stop by the import service posts one sentence naming its reason, once per stop; a restart, a refused stop and the emergency stop post nothing';
    perform public._t_end('G6');
end $$;

-- (G7) With no address nothing is posted, and with a post that raises nothing is undone: the
-- request is accepted, the failure recorded, the line stopped, the old request expired, the
-- silent one failed, each exactly as with a working address.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();   c uuid := public._t_person();
    d uuid := public._t_person();
    v_mode text; v_job uuid; v_running uuid; v_old uuid; v_silent uuid; v jsonb; n int;
begin
    foreach v_mode in array array['no address', 'a post that raises'] loop
        delete from public.logbook_import_jobs;
        perform public._t_switch_on();
        update public.logbook_import_config
           set line_stopped = false, stop_reason = null,
               webhook_url = case when v_mode = 'no address' then '' else 'https://example.test/owner-hook' end;
        v_running := public._t_job(b, 'running', '10 minutes', p_beat_ago => '1 minute');
        v_old     := public._t_job(c, 'queued', '25 hours');
        delete from net._test_calls;
        if v_mode = 'a post that raises' then
            alter schema net rename to _net_gone;      -- pg_net is not there at all
        end if;

        v_job := gen_random_uuid();
        v := public._t_request(a, v_job);
        assert v = '{"result": "ok"}'::jsonb and exists (select 1 from public.logbook_import_secrets where job_id = v_job),
            format('FAIL: (G7) with %s the request was not accepted: %s', v_mode, v);
        assert (select status = 'expired' from public.logbook_import_jobs where id = v_old),
            format('FAIL: (G7) with %s the old request did not expire', v_mode);
        v := public._t_fail(svc, v_running, 'service_error');
        assert v = '{"result": "ok"}'::jsonb
           and (select status = 'failed' and code = 'service_error' from public.logbook_import_jobs where id = v_running)
           and (select line_stopped and stop_reason = 'service_error' from public.logbook_import_config),
            format('FAIL: (G7) with %s the failure was not recorded or the line not stopped: %s', v_mode, v);
        v := public._t_stop(svc, 'test');
        assert (select line_stopped and stop_reason = 'test' from public.logbook_import_config),
            format('FAIL: (G7) with %s the stop was not recorded', v_mode);
        v_silent := public._t_job(d, 'running', '1 hour', p_beat_ago => '11 minutes');
        v := public.logbook_import_sweep();
        assert (select status = 'failed' and code = 'service_error' from public.logbook_import_jobs where id = v_silent)
           and (select line_stopped and stop_reason = 'silent_job' and last_sweep_at = now() from public.logbook_import_config),
            format('FAIL: (G7) with %s the sweep did not fail the silent request, stop the line and stamp its time', v_mode);

        if v_mode = 'a post that raises' then
            alter schema _net_gone rename to net;
        end if;
        select count(*) into n from net._test_calls;
        assert n = 0, format('FAIL: (G7) with %s, %s post(s) were recorded', v_mode, n);
    end loop;
    raise notice 'PASS: (G7) with no address nothing is posted, and a post that raises undoes nothing: the request, the failure, the stop, the expiry and the silent failure all stand';
    perform public._t_end('G7');
end $$;

-- (G8) The helper posts for the events it knows and for nothing else. A stop reason outside the
-- seven makes no sentence, so nothing a caller could put together is ever sent.
do $$
declare v_event text; n int;
begin
    update public.logbook_import_config set webhook_url = 'https://example.test/owner-hook';
    foreach v_event in array array['stopped_', 'stopped_because', 'stopped_login_rejected', 'stopped_Test', 'stopped',
                                   'stopped_test ', 'new_request ', 'New_request', 'succeeded', 'canceled',
                                   'canceled_by_service', 'login_rejected', ''] loop
        perform public.logbook_import_ping_owner(v_event);
        select count(*) into n from net._test_calls;
        assert n = 0, format('FAIL: (G8) the helper posted for "%s": %s', v_event, public._t_pings());
    end loop;
    foreach v_event in array array['sweep_stale', 'new_request', 'expired', 'login_unclear', 'service_error', 'silent_job',
                                   'stopped_login_unclear', 'stopped_service_error', 'stopped_silent_job',
                                   'stopped_service_not_ready', 'stopped_login_left_behind', 'stopped_source_changed',
                                   'stopped_test'] loop
        delete from net._test_calls;
        perform public.logbook_import_ping_owner(v_event);
        select count(*) into n from net._test_calls;
        assert n = 1, format('FAIL: (G8) the helper did not post once for %s', v_event);
        assert v_event = 'sweep_stale' or public._t_pings() = jsonb_build_array(public._t_ping_body(v_event)),
            format('FAIL: (G8) the helper''s sentence for %s is not the one written down: %s', v_event, public._t_pings());
        assert (select c.body - 'content' - 'text' - 'event' = '{}'::jsonb and c.body ->> 'content' = c.body ->> 'text'
                       and c.body ->> 'content' like 'Boardhang: %' and c.body ->> 'event' = 'logbook_import_' || v_event
                from net._test_calls c),
            format('FAIL: (G8) the post for %s is not one sentence under content and text, with its event name: %s', v_event, public._t_pings());
    end loop;
    raise notice 'PASS: (G8) the helper posts one fixed sentence for each of its thirteen events and nothing for anything else';
    perform public._t_end('G8');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (B) The live nudge
-- A person's screen hears that something about their request changed, and reads the overview
-- again. The nudge says nothing else: an empty payload on a topic only that person may hear.

-- (B1) Every new request row and every change of a request's status or stage sends ONE private
-- broadcast, event import-changed, empty payload, on the topic logbook-import:<the person's
-- id>. A change of anything else sends none. Whoever makes the change: the person, the import
-- service, the tidy, the emergency stop, the owner by hand.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();   c uuid := public._t_person();
    d uuid := public._t_person(false);
    v_topic_a text; v_topic_b text; v_topic_c text; v_topic_d text;
    v_job uuid := gen_random_uuid(); v_job_b uuid := gen_random_uuid(); v_id uuid;
    v jsonb; v_step text;
begin
    v_topic_a := 'logbook-import:' || a::text;   v_topic_b := 'logbook-import:' || b::text;
    v_topic_c := 'logbook-import:' || c::text;   v_topic_d := 'logbook-import:' || d::text;
    perform public._t_switch_on();
    assert public._t_nudges() = '{}', 'FAIL: (B1) setup: a nudge was sent before anything happened';

    -- A asks: one nudge, and this is all of it.
    v := public._t_request(a, v_job);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (B1) setup: ' || v::text;
    assert (select jsonb_agg(to_jsonb(m) - 'id' - 'inserted_at') from realtime.messages m)
           = jsonb_build_array(jsonb_build_object('topic', v_topic_a, 'event', 'import-changed', 'payload', '{}'::jsonb,
                                                  'private', true, 'extension', 'broadcast')),
        'FAIL: (B1) a new request did not send exactly one private, empty broadcast on the person''s topic: '
        || coalesce((select jsonb_agg(to_jsonb(m)) from realtime.messages m)::text, '<none>');

    -- What does not change a status or a stage sends nothing.
    v := public._t_request(a, v_job);                -- a retry
    v := public._t_request(a, gen_random_uuid());    -- refused: one is open
    v := public._t_overview(a);
    v := public._t_peek(svc);
    assert public._t_nudges() = array[v_topic_a], 'FAIL: (B1) a retry, a refused request, an overview or a peek sent a nudge: ' || public._t_nudges()::text;

    -- The pickup changes the status and the stage in one step: one nudge.
    v := public._t_claim(svc);
    assert (v #>> '{0,job_id}')::uuid = v_job, 'FAIL: (B1) setup: ' || v::text;
    assert public._t_nudges() = array[v_topic_a, v_topic_a], 'FAIL: (B1) the pickup did not send exactly one nudge: ' || public._t_nudges()::text;
    -- The stage the request is already at: a sign of life, no nudge. A new stage: one each.
    v := public._t_stage(svc, v_job, 'signing_in');
    assert public._t_nudges() = array[v_topic_a, v_topic_a], 'FAIL: (B1) a sign of life sent a nudge: ' || public._t_nudges()::text;
    v := public._t_stage(svc, v_job, 'reading');
    v := public._t_stage(svc, v_job, 'reading');
    v := public._t_stage(svc, v_job, 'saving');
    assert public._t_nudges() = array[v_topic_a, v_topic_a, v_topic_a, v_topic_a],
        'FAIL: (B1) two new stages and one repeated did not send exactly two nudges: ' || public._t_nudges()::text;
    -- The ending: one.
    v := public._t_fail(svc, v_job, 'login_rejected');
    assert public._t_nudges() = array[v_topic_a, v_topic_a, v_topic_a, v_topic_a, v_topic_a],
        'FAIL: (B1) the ending did not send exactly one nudge: ' || public._t_nudges()::text;
    -- The seen mark, and a change by hand to a column that is neither status nor stage: none.
    perform public._t_seen(a, v_job);
    update public.logbook_import_jobs set removed_at = now(), counts = '{"added": 0}', heartbeat_at = now() where id = v_job;
    update public.logbook_import_jobs set status = status, stage = stage where id = v_job;   -- written, not changed
    assert public._t_nudges() = array[v_topic_a, v_topic_a, v_topic_a, v_topic_a, v_topic_a],
        'FAIL: (B1) the seen mark or a change to another column sent a nudge: ' || public._t_nudges()::text;

    -- B asks and cancels: one each, on B's topic and not on A's.
    delete from realtime.messages;
    v := public._t_request(b, v_job_b);
    v := public._t_cancel(b, v_job_b);
    assert v = '{"result": "ok"}'::jsonb, 'FAIL: (B1) setup: ' || v::text;
    assert public._t_nudges() = array[v_topic_b, v_topic_b], 'FAIL: (B1) a request and its cancel did not send two nudges on that person''s topic: ' || public._t_nudges()::text;

    -- The tidy: an expiry, a cancel for a lost invite and a silent failure, one nudge each, each
    -- on its own person's topic.
    perform public._t_job(a, 'queued', '25 hours');
    perform public._t_job(d, 'queued', '1 hour');
    perform public._t_job(c, 'running', '1 hour', p_beat_ago => '11 minutes');
    delete from realtime.messages;
    v := public.logbook_import_tidy();
    assert v = '{"expired": 1, "canceled": 1, "logins_deleted": 2, "silent": 1}'::jsonb, 'FAIL: (B1) setup: ' || v::text;
    assert (select array_agg(m.topic order by m.topic) from realtime.messages m)
           = (select array_agg(tp order by tp) from unnest(array[v_topic_a, v_topic_d, v_topic_c]) tp),
        'FAIL: (B1) the tidy did not send one nudge to each of the three people it touched: ' || public._t_nudges()::text;

    -- The emergency stop: one nudge for each request it cancels.
    v := public._t_resume(svc);
    perform public._t_job(a, 'queued', '1 hour');
    perform public._t_job(b, 'queued', '2 hours');
    delete from realtime.messages;
    v := public._t_estop(svc);
    assert v = '{"logins_deleted": 2, "canceled": 2}'::jsonb, 'FAIL: (B1) setup: ' || v::text;
    assert (select array_agg(m.topic order by m.topic) from realtime.messages m)
           = (select array_agg(tp order by tp) from unnest(array[v_topic_a, v_topic_b]) tp),
        'FAIL: (B1) the emergency stop did not send one nudge to each person whose request it canceled: ' || public._t_nudges()::text;

    -- By hand, as the owner: a new row of any status, and a status set by hand, are changes too.
    delete from realtime.messages;
    v_id := public._t_job(c, 'succeeded', '1 hour', p_counts => '{"added": 2}');
    update public.logbook_import_jobs set status = 'failed', code = 'login_rejected' where id = v_id;
    assert public._t_nudges() = array[v_topic_c, v_topic_c], 'FAIL: (B1) a row added and a status set by hand did not send one nudge each: ' || public._t_nudges()::text;

    -- Every one of them was private, empty and the same event.
    assert (select bool_and(m.private and m.payload = '{}'::jsonb and m.event = 'import-changed' and m.extension = 'broadcast')
            from realtime.messages m),
        'FAIL: (B1) a nudge was not private, not empty or not the import-changed event';
    raise notice 'PASS: (B1) every new request row and every change of status or stage sends one private, empty import-changed broadcast on logbook-import:<the person''s id>, whoever made the change; a sign of life, the seen mark and other columns send none';
    perform public._t_end('B1');
end $$;

-- (B2) WHO MAY LISTEN. A signed-in person receives on the topic that carries their own id and
-- on no other. A topic that is not exactly logbook-import:<a uuid> is closed to everyone, and
-- the check answers no without raising, whatever the topic looks like. Nobody can publish.
do $$
declare
    a uuid := public._t_person();   b uuid := public._t_person();   c uuid := public._t_person(false);
    v_topic text; v_role text; n int; v_msg text;
begin
    perform public._t_switch_on();
    assert public._t_request(a, gen_random_uuid()) = '{"result": "ok"}'::jsonb
       and public._t_request(b, gen_random_uuid()) = '{"result": "ok"}'::jsonb, 'FAIL: (B2) setup';
    assert (select count(*) from realtime.messages) = 2, 'FAIL: (B2) setup: two requests should have sent two nudges';
    -- A message of another kind, put there by hand: the policy is for broadcasts only.
    insert into realtime.messages (topic, event, payload, private, extension)
    values ('logbook-import:' || a::text, 'something-else', '{}', true, 'presence');

    -- Their own topic: open. Someone else's: closed. Invited or not makes no difference.
    n := public._t_receives(a, 'logbook-import:' || a::text);
    assert n = 2, 'FAIL: (B2) a person on their own topic does not receive the broadcasts, and only those (' || n || ')';
    assert public._t_receives(b, 'logbook-import:' || b::text) = 2,
        'FAIL: (B2) a person cannot receive on their own topic';
    assert public._t_receives(c, 'logbook-import:' || c::text) >= 1,
        'FAIL: (B2) a signed-in person who is not invited cannot receive on their own topic';
    assert public._t_receives(a, 'logbook-import:' || upper(a::text)) >= 1,
        'FAIL: (B2) a person cannot receive on their own topic when the id is written in capitals';
    n := public._t_receives(a, 'logbook-import:' || b::text);
    assert n = 0, 'FAIL: (B2) a person received on another person''s topic (' || n || ')';
    n := public._t_receives(b, 'logbook-import:' || a::text);
    assert n = 0, 'FAIL: (B2) a person received on another person''s topic (' || n || ')';
    n := public._t_receives(c, 'logbook-import:' || a::text);
    assert n = 0, 'FAIL: (B2) an account that is not invited received on a person''s topic (' || n || ')';

    -- Not signed in, or signed in with no user id: closed, their "own" topic included.
    n := public._t_receives(null, 'logbook-import:' || a::text, 'anon');
    assert n = 0, 'FAIL: (B2) a signed-out caller received on a person''s topic (' || n || ')';
    n := public._t_receives(a, 'logbook-import:' || a::text, 'anon');
    assert n = 0, 'FAIL: (B2) the anon role received on a topic (' || n || ')';
    n := public._t_receives(null, 'logbook-import:' || a::text);
    assert n = 0, 'FAIL: (B2) a signed-in caller with no user id received on a person''s topic (' || n || ')';

    -- Topics that are not exactly the form: closed, and the check does not raise.
    foreach v_topic in array array[
        'logbook-import:', 'logbook-import:garbage', 'logbook-import:' || left(a::text, 35),
        'logbook-import:' || a::text || 'x', 'logbook-import:' || a::text || ' ', ' logbook-import:' || a::text,
        'logbook-import:' || a::text || E'\n', 'Logbook-Import:' || a::text, 'logbook_import:' || a::text,
        'logbook-import::' || a::text, 'logbook-import:' || replace(a::text, '-', ''), 'logbook-import:{' || a::text || '}',
        'x-logbook-import:' || a::text, a::text, 'session:' || a::text, 'lobby', '', '%', 'logbook-import:%'
    ] loop
        n := public._t_receives(a, v_topic);
        assert n = 0, format('FAIL: (B2) the topic "%s" was not closed without raising (%s)', v_topic, n);
    end loop;

    -- Nobody publishes: there is no policy for writing, on this topic or any other.
    foreach v_role in array array['authenticated', 'anon'] loop
        perform set_config('test.uid', a::text, true);
        perform set_config('realtime.topic', 'logbook-import:' || a::text, true);
        execute format('set local role %I', v_role);
        begin
            insert into realtime.messages (topic, event, payload, private, extension)
            values ('logbook-import:' || a::text, 'import-changed', '{}', true, 'broadcast');
            raise exception 'FAIL: (B2) % published on a topic', v_role;
        exception when insufficient_privilege then
            get stacked diagnostics v_msg = message_text;
        end;
        reset role;
        assert v_msg = 'new row violates row-level security policy for table "messages"',
            'FAIL: (B2) publishing was stopped by something other than row level security: ' || v_msg;
    end loop;
    perform set_config('test.uid', '', true);
    perform set_config('realtime.topic', '', true);

    -- One policy of ours on the table, for reading, for signed-in people; the session
    -- broadcasts' own policy is still there beside it.
    assert (select array_agg(p.policyname::text order by p.policyname) from pg_policies p
            where p.schemaname = 'realtime' and p.tablename = 'messages')
           = array['Members receive session broadcasts', 'People receive their own logbook import nudges'],
        'FAIL: (B2) the policies on realtime.messages are not the session one and the import one: '
        || (select array_agg(p.policyname::text) from pg_policies p where p.schemaname = 'realtime' and p.tablename = 'messages')::text;
    assert (select p.cmd = 'SELECT' and p.roles = '{authenticated}' and p.permissive = 'PERMISSIVE' from pg_policies p
            where p.schemaname = 'realtime' and p.policyname = 'People receive their own logbook import nudges'),
        'FAIL: (B2) the import''s policy is not a SELECT policy for authenticated';
    raise notice 'PASS: (B2) a signed-in person receives on logbook-import:<their own id> and on no other topic; a malformed topic is closed without raising; anon and a caller with no user id receive nothing; nobody can publish';
    perform public._t_end('B2');
end $$;

-- (B3) A nudge that cannot be sent undoes nothing. With Realtime's send gone, a request is
-- still accepted, picked up and ended. And the helper, handed no person, sends nothing.
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();
    v_job uuid := gen_random_uuid(); v jsonb;
begin
    perform public._t_switch_on();
    perform public.logbook_import_nudge_person(null);
    assert public._t_nudges() = '{}', 'FAIL: (B3) the helper sent a nudge for no person';
    perform public.logbook_import_nudge_person(a);
    assert public._t_nudges() = array['logbook-import:' || a::text], 'FAIL: (B3) the helper did not send one nudge on the person''s topic';
    delete from realtime.messages;

    alter function realtime.send(jsonb, text, text, boolean) rename to _send_gone;
    v := public._t_request(a, v_job);
    assert v = '{"result": "ok"}'::jsonb and exists (select 1 from public.logbook_import_secrets where job_id = v_job),
        'FAIL: (B3) with the nudge failing, the request was not accepted: ' || v::text;
    v := public._t_claim(svc);
    assert (v #>> '{0,job_id}')::uuid = v_job, 'FAIL: (B3) with the nudge failing, the pickup did not hand the request over: ' || v::text;
    v := public._t_stage(svc, v_job, 'reading');
    v := public._t_fail(svc, v_job, 'service_error');
    assert v = '{"result": "ok"}'::jsonb
       and (select status = 'failed' and code = 'service_error' from public.logbook_import_jobs where id = v_job)
       and (select line_stopped from public.logbook_import_config),
        'FAIL: (B3) with the nudge failing, the failure was not recorded: ' || v::text;
    alter function realtime._send_gone(jsonb, text, text, boolean) rename to send;
    assert public._t_nudges() = '{}', 'FAIL: (B3) setup: a nudge that was meant to fail was recorded';
    raise notice 'PASS: (B3) a nudge that cannot be sent undoes nothing: the request, the pickup, the stage and the failure all stand; the helper sends nothing for no person';
    perform public._t_end('B3');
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

-- (I3) The same for the import service's seven functions: above READ COMMITTED each raises for
-- the service's account and changes nothing. A caller who is not the import service is told
-- that first, as at any level.
begin isolation level repeatable read;
do $$
declare
    svc uuid := public._t_service();
    a uuid := public._t_person();   b uuid := public._t_person();
    v_waiting uuid; v_running uuid; v_sql text; v_got text; v_before jsonb;
begin
    perform public._t_switch_on();
    v_waiting := public._t_job(a, 'queued', '1 hour');
    v_running := public._t_job(b, 'running', '5 minutes', p_beat_ago => '1 minute');
    v_before := public._t_state();
    foreach v_sql in array array[
        public._t_sql_peek(), public._t_sql_claim(), public._t_sql_stage(v_running, 'reading'),
        public._t_sql_fail(v_running, 'service_error'), public._t_sql_stop('test'), public._t_sql_resume(),
        public._t_sql_estop()
    ] loop
        v_got := public._t_try(svc, v_sql);
        assert v_got = '25000: the logbook import must run at READ COMMITTED isolation, not repeatable read',
            format('FAIL: (I3) the import service ran %s at REPEATABLE READ: %s', v_sql, v_got);
        v_got := public._t_try(a, v_sql);
        assert v_got = '42501: not the import service',
            format('FAIL: (I3) a person calling %s at REPEATABLE READ was told: %s', v_sql, v_got);
    end loop;
    assert public._t_state() = v_before, 'FAIL: (I3) a call refused for its isolation level changed something';
    raise notice 'PASS: (I3) above READ COMMITTED the import service''s seven functions raise instead of deciding on a frozen snapshot, and change nothing';
end $$;
rollback;

-- (I2) The lock helper never runs on without a lock: handed no person, it raises. (Each of the
-- four functions answers a caller with no user id before it gets that far; this is the layer
-- under that.) The same goes for the helper that only TRIES the lock: with no person it must
-- not answer at all, because an answer that is neither yes nor no reads as "not refused".
do $$
declare v_got boolean;
begin
    begin
        perform public.logbook_import_lock_person(null);
        raise exception 'FAIL: (I2) the lock helper ran with no person, and so without a lock';
    exception when null_value_not_allowed then null;
    end;
    begin
        v_got := public.logbook_import_try_lock_person(null);
        raise exception 'FAIL: (I2) the helper that tries the lock answered % for no person, and so without a lock', coalesce(v_got::text, 'null');
    exception when null_value_not_allowed then null;
    end;
    raise notice 'PASS: (I2) the lock helper raises when it is handed no person, and so does the helper that tries the lock';
end $$;

-- (I2b) Above READ COMMITTED the helper that tries the lock raises, as the lock helper does.
begin isolation level repeatable read;
do $$
declare v_got boolean;
begin
    begin
        v_got := public.logbook_import_try_lock_person(gen_random_uuid());
        raise exception 'FAIL: (I2b) the helper that tries the lock ran at REPEATABLE READ and answered %', v_got;
    exception when invalid_transaction_state then null;
    end;
    raise notice 'PASS: (I2b) above READ COMMITTED the helper that tries the lock raises';
end $$;
rollback;

-- (I2c) The person's lock has ONE key, and it is written in the two helpers that take the lock
-- and nowhere else: logbook_import_lock_person() waits for it, logbook_import_try_lock_person()
-- tries it. Whatever else takes a person's lock calls one of the two, so that no third copy of
-- the key can come apart from them. The pickup calls the second. Read from the functions as
-- the database stores them.
do $$
declare v_names text[];
begin
    select array_agg(p.proname::text order by p.proname::text collate "C") into v_names
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and p.proname !~ '^_t_'
      and position('logbook_import:person:' in p.prosrc) > 0;
    assert v_names = array['logbook_import_lock_person', 'logbook_import_try_lock_person'],
        'FAIL: (I2c) the key of the person''s lock is not written in exactly the two lock helpers: ' || coalesce(v_names::text, 'nowhere');
    assert (select p.prosrc ~ '(if not|exit when) public\.logbook_import_try_lock_person\(v_user\)'
            from pg_proc p where p.oid = 'public.logbook_import_claim()'::regprocedure),
        'FAIL: (I2c) the pickup does not try the person''s lock through the helper';
    raise notice 'PASS: (I2c) the key of the person''s lock is written in the two lock helpers and nowhere else, and the pickup tries the lock through the helper';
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
    -- Nothing here should wait for long. A call that would wait for ever (behind a lock that is
    -- never let go) fails after 20 seconds instead of hanging the run.
    perform dblink_exec('one', 'set statement_timeout = ''20s''');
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

-- The races from here on are the import service's. Its account is committed like everything a
-- race needs, and the import is put back as it is when it runs: on, the line open.
insert into auth.users (id) values ('1a000000-0000-4000-8000-00000000000f');
insert into public.profiles (id, display_name) values ('1a000000-0000-4000-8000-00000000000f', 'Race service');
update public.logbook_import_config
   set enabled = true, line_stopped = false, stop_reason = null, webhook_url = '', last_sweep_at = now(),
       stale_ping_at = null, service_user_id = '1a000000-0000-4000-8000-00000000000f';
delete from net._test_calls;

-- (L9) Two pickups at once, with two requests waiting: the second waits for the first (the
-- config row), then finds a request running and hands nothing over. One request runs, never two.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '2 hours') is not null as older_request_made,
       public._t_job('1a000000-0000-4000-8000-000000000002', 'queued', '1 hour') is not null as younger_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    b   constant uuid := '1a000000-0000-4000-8000-000000000002';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    r record;
begin
    select * into r from public._t_race(svc, public._t_sql_claim(), svc, public._t_sql_claim());
    assert jsonb_array_length(r.first_answer) = 1 and (r.first_answer #>> '{0,user_id}')::uuid = a
       and r.first_answer #>> '{0,sealed}' = public._t_sealed(),
        'FAIL: (L9) the first of two pickups at once: ' || r.first_answer::text;
    assert r.second_answer = '[]'::jsonb, 'FAIL: (L9) the second of two pickups at once was handed a request too: ' || r.second_answer::text;
    assert (select count(*) from public.logbook_import_jobs where status = 'running') = 1
       and (select status = 'running' from public.logbook_import_jobs where user_id = a)
       and (select status = 'queued' and claimed_at is null from public.logbook_import_jobs where user_id = b)
       and (select array_agg(s.job_id) from public.logbook_import_secrets s)
           = array[(select id from public.logbook_import_jobs where user_id = b)],
        'FAIL: (L9) two pickups at once did not leave one request running and the other waiting with its login';
    raise notice 'PASS: (L9) of two pickups at once one is handed the oldest request; the other waits, finds it running and is handed nothing';
end $$;

-- (L10) A cancel and a pickup at once, the cancel first. The pickup does not wait for the
-- person: it finds their lock taken and hands nothing over. The request ends canceled.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '1 hour') is not null as waiting_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    r record;
begin
    select * into r from public._t_alongside(
        a,   format($q$select public.cancel_logbook_import(%L)$q$, (select id from public.logbook_import_jobs where user_id = a)),
        svc, public._t_sql_claim());
    assert r.first_answer = '{"result": "ok"}'::jsonb, 'FAIL: (L10) the cancel: ' || r.first_answer::text;
    assert r.second_answer = '[]'::jsonb,
        'FAIL: (L10) a pickup beside an open cancel was handed the request being canceled: ' || r.second_answer::text;
    assert (select status = 'canceled' and seen and claimed_at is null from public.logbook_import_jobs where user_id = a)
       and (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (L10) after a cancel and a pickup at once the request is not canceled with its login gone';
    raise notice 'PASS: (L10) a pickup beside a cancel in progress does not wait and hands nothing over; the request ends canceled and its login is gone';
end $$;

-- (L11) The other way round: the pickup first, the cancel second. The cancel waits (the
-- person's lock, which the pickup holds), then finds the request running: not_waiting. Together
-- with (L10): the request ends as exactly one of canceled or running, and its login is gone
-- either way.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '1 hour') is not null as waiting_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    r record;
begin
    select * into r from public._t_race(
        svc, public._t_sql_claim(),
        a,   format($q$select public.cancel_logbook_import(%L)$q$, (select id from public.logbook_import_jobs where user_id = a)));
    assert jsonb_array_length(r.first_answer) = 1 and (r.first_answer #>> '{0,user_id}')::uuid = a
       and r.first_answer #>> '{0,sealed}' = public._t_sealed(),
        'FAIL: (L11) the pickup: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "not_waiting"}'::jsonb,
        'FAIL: (L11) a cancel sent while the pickup ran: ' || r.second_answer::text;
    assert (select status = 'running' and stage = 'signing_in' and not seen from public.logbook_import_jobs where user_id = a)
       and (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (L11) after a pickup and a cancel at once the request is not running with its login gone';
    raise notice 'PASS: (L11) a cancel sent while the pickup runs waits for it and answers not_waiting; the request is running and its login is gone';
end $$;

-- (L12) The person's lock is the one their own calls take: while ANY call of theirs is open
-- (here an overview, which touches no row of the request), a pickup hands nothing over and
-- does not wait. The request is still there afterwards, and the next pickup takes it.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '1 hour') is not null as waiting_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    r record; v jsonb;
begin
    select * into r from public._t_alongside(
        a,   $q$select public.logbook_import_overview()$q$,
        svc, public._t_sql_claim());
    assert r.first_answer #>> '{open_job,status}' = 'queued', 'FAIL: (L12) the overview: ' || r.first_answer::text;
    assert r.second_answer = '[]'::jsonb,
        'FAIL: (L12) a pickup took a request while its person''s own call held their lock: ' || r.second_answer::text;
    assert (select status = 'queued' from public.logbook_import_jobs where user_id = a)
       and (select count(*) from public.logbook_import_secrets) = 1,
        'FAIL: (L12) the request passed over is not waiting with its login';
    v := public._t_claim(svc);
    assert jsonb_array_length(v) = 1 and (v #>> '{0,user_id}')::uuid = a,
        'FAIL: (L12) the next pickup did not hand over the request that was passed over: ' || v::text;
    raise notice 'PASS: (L12) while a person''s own call is open a pickup hands nothing over and does not wait; the next pickup hands the request over';
end $$;

-- (L12b) The helper behind that, on its own: logbook_import_try_lock_person() is about the very
-- lock that logbook_import_lock_person() takes, and never waits for it. While ONE holds a
-- person's lock, taken the waiting way, TWO is answered false for that person at once, and
-- true for another person, a second time too (a transaction may take its own lock again).
-- Once ONE has let go, the answer is true, and from then on the lock is HELD, to the end of
-- the transaction that asked: another connection is answered false.
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    b constant uuid := '1a000000-0000-4000-8000-000000000002';
    r record; v jsonb;
begin
    select * into r from public._t_alongside(
        null, format($q$select to_jsonb(public.logbook_import_lock_person(%L)::text)$q$, a),
        null, format($q$select jsonb_build_array(public.logbook_import_try_lock_person(%L),
                                                 public.logbook_import_try_lock_person(%L),
                                                 public.logbook_import_try_lock_person(%L))$q$, a, b, b));
    assert r.second_answer = '[false, true, true]'::jsonb,
        'FAIL: (L12b) beside a held lock of one person, the helper did not answer false for that person and true, twice, for another: '
        || r.second_answer::text;
    assert public.logbook_import_try_lock_person(a),
        'FAIL: (L12b) with nobody holding the person''s lock, the helper did not take it';
    select t.v into v from dblink('two', format($q$select to_jsonb(public.logbook_import_try_lock_person(%L))$q$, a)) as t(v jsonb);
    assert v = 'false'::jsonb,
        'FAIL: (L12b) the helper answered true and does not hold the lock: another connection could take it';
    raise notice 'PASS: (L12b) the helper that tries a person''s lock answers false at once while the lock is held, true for another person, and true, holding the lock from then on, once it is free';
end $$;

-- (L13) Someone holds the waiting request's row, or its sealed login (the owner by hand, say).
-- The pickup does not wait and hands nothing over, and the request is NOT set running: it is
-- never set running unless its login was handed over in the same step.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '1 hour') is not null as waiting_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    r record; v_held text;
begin
    foreach v_held in array array['logbook_import_jobs', 'logbook_import_secrets'] loop
        select * into r from public._t_alongside(
            null, format($q$select '{}'::jsonb from public.%I for update$q$, v_held),
            svc,  public._t_sql_claim());
        assert r.second_answer = '[]'::jsonb,
            format('FAIL: (L13) a pickup while a row of %s was held handed over: %s', v_held, r.second_answer);
        assert (select status = 'queued' and stage is null and claimed_at is null from public.logbook_import_jobs where user_id = a)
           and (select count(*) from public.logbook_import_secrets) = 1,
            format('FAIL: (L13) a pickup while a row of %s was held changed the request or its login', v_held);
    end loop;
    raise notice 'PASS: (L13) a pickup does not wait for a held request row or a held sealed login: it hands nothing over and leaves the request waiting with its login';
end $$;

-- (L14) A request made 25 hours ago whose row someone holds: the pickup's tidy cannot expire
-- it, and still it is not handed over. Its login, 25 hours old, is deleted by that pickup: a
-- sealed login does not outlive 24 hours even while its request's row is held.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '25 hours') is not null as old_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    r record;
begin
    select * into r from public._t_alongside(
        null, $q$select '{}'::jsonb from public.logbook_import_jobs for update$q$,
        svc,  public._t_sql_claim());
    assert r.second_answer = '[]'::jsonb,
        'FAIL: (L14) a pickup handed over a request made 25 hours ago: ' || r.second_answer::text;
    assert (select status = 'queued' from public.logbook_import_jobs where user_id = a)
       and (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (L14) the held request was changed, or its 25-hour-old login survived the pickup''s tidy';
    raise notice 'PASS: (L14) a 25-hour-old request whose row is held is not handed over, and its login is deleted all the same';
end $$;

-- (L15) Another person is in the middle of asking. A pickup neither waits for that nor is held
-- up by it: it hands over the request that was already waiting.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '1 hour') is not null as waiting_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    b   constant uuid := '1a000000-0000-4000-8000-000000000002';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    r record;
begin
    select * into r from public._t_alongside(
        b,   format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000009', 'key-1', %L)$q$, public._t_sealed()),
        svc, public._t_sql_claim());
    assert r.first_answer = '{"result": "ok"}'::jsonb, 'FAIL: (L15) the request: ' || r.first_answer::text;
    assert jsonb_array_length(r.second_answer) = 1 and (r.second_answer #>> '{0,user_id}')::uuid = a,
        'FAIL: (L15) a pickup beside another person''s request in progress: ' || r.second_answer::text;
    assert (select status = 'running' from public.logbook_import_jobs where user_id = a)
       and (select status = 'queued' from public.logbook_import_jobs where user_id = b)
       and (select count(*) from public.logbook_import_secrets) = 1,
        'FAIL: (L15) a pickup and another person''s request at once did not leave one running and one waiting with its login';
    raise notice 'PASS: (L15) a pickup beside another person''s request in progress does not wait and hands over the request that was waiting';
end $$;

-- (L16) A request is on its way in (its row and its sealed login written, not yet committed)
-- when the emergency stop is called. The stop waits for it, and then cancels it and deletes its
-- login like every other: no sealed login slips in behind an emergency stop.
delete from public.logbook_import_jobs;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    r record;
begin
    select * into r from public._t_race(
        a,   format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000016', 'key-1', %L)$q$, public._t_sealed()),
        svc, public._t_sql_estop());
    assert r.first_answer = '{"result": "ok"}'::jsonb, 'FAIL: (L16) the request: ' || r.first_answer::text;
    assert r.second_answer = '{"logins_deleted": 1, "canceled": 1}'::jsonb,
        'FAIL: (L16) an emergency stop called while a request was on its way in did not take that request too: ' || r.second_answer::text;
    assert (select status = 'canceled' and code = 'canceled_by_service' from public.logbook_import_jobs where user_id = a)
       and (select count(*) from public.logbook_import_secrets) = 0
       and (select not enabled from public.logbook_import_config),
        'FAIL: (L16) after the emergency stop a request waits, a sealed login is left or the switch is on';
    raise notice 'PASS: (L16) an emergency stop waits for a request that is on its way in, then cancels it and deletes its login';
end $$;
update public.logbook_import_config set enabled = true;

-- (L17) The other way round: the emergency stop is under way (not yet committed) when a person
-- asks. The request waits for it, then finds the import switched off and writes nothing.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000002', 'queued', '1 hour') is not null as waiting_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    b   constant uuid := '1a000000-0000-4000-8000-000000000002';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    r record;
begin
    select * into r from public._t_race(
        svc, public._t_sql_estop(),
        a,   format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000017', 'key-1', %L)$q$, public._t_sealed()));
    assert r.first_answer = '{"logins_deleted": 1, "canceled": 1}'::jsonb, 'FAIL: (L17) the emergency stop: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "switched_off"}'::jsonb,
        'FAIL: (L17) a request sent while the emergency stop ran was not refused: ' || r.second_answer::text;
    assert not exists (select 1 from public.logbook_import_jobs where user_id = a)
       and (select status = 'canceled' from public.logbook_import_jobs where user_id = b)
       and (select count(*) from public.logbook_import_secrets) = 0
       and (select not enabled from public.logbook_import_config),
        'FAIL: (L17) a request or a sealed login came in behind the emergency stop';
    raise notice 'PASS: (L17) a request sent while the emergency stop runs waits for it, is refused as switched off and writes nothing';
end $$;
update public.logbook_import_config set enabled = true;

-- (L18) A cancel and the emergency stop at once, the cancel first. The stop waits for the
-- cancel, then finds nothing left to do for that request: it stays canceled by the person.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '1 hour') is not null as waiting_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    r record;
begin
    select * into r from public._t_race(
        a,   format($q$select public.cancel_logbook_import(%L)$q$, (select id from public.logbook_import_jobs where user_id = a)),
        svc, public._t_sql_estop());
    assert r.first_answer = '{"result": "ok"}'::jsonb, 'FAIL: (L18) the cancel: ' || r.first_answer::text;
    assert r.second_answer = '{"logins_deleted": 0, "canceled": 0}'::jsonb,
        'FAIL: (L18) the emergency stop behind a cancel: ' || r.second_answer::text;
    assert (select status = 'canceled' and code is null and seen from public.logbook_import_jobs where user_id = a)
       and (select count(*) from public.logbook_import_secrets) = 0
       and (select not enabled from public.logbook_import_config),
        'FAIL: (L18) after a cancel and the emergency stop at once the request is not the person''s own cancel, or a login is left';
    raise notice 'PASS: (L18) the emergency stop waits for a cancel in progress and leaves that request as the person canceled it';
end $$;
update public.logbook_import_config set enabled = true;

-- (L19) THE ORDER OF THE LOCKS. A cancel takes the request row first and the sealed login
-- second. The emergency stop must take them in the same order, or the two could each hold what
-- the other waits for. Here ONE is half-way through what a cancel does (it holds the request
-- row and has not reached the login) when the emergency stop is called on TWO: the stop waits,
-- and ONE can still delete the login and commit. Had the stop taken the login first, ONE would
-- be stuck behind it and Postgres would break the knot by ending one of the two with an error.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '1 hour') is not null as waiting_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    v jsonb; i int;
begin
    perform public._t_connect(null, svc);
    perform dblink_exec('one', 'begin');
    perform dblink_exec('one', format(
        $q$update public.logbook_import_jobs set status = 'canceled', finished_at = now(), seen = true where user_id = %L$q$, a));
    perform dblink_send_query('two', public._t_sql_estop());
    for i in 1 .. 400 loop
        exit when exists (select 1 from pg_locks where not granted and locktype in ('advisory', 'transactionid', 'tuple'));
        if i = 400 then
            perform dblink_exec('one', 'rollback');
            raise exception 'FAIL: (L19) the emergency stop did not wait for the held request row';
        end if;
        perform pg_sleep(0.025);
    end loop;
    begin
        perform dblink_exec('one', 'set local statement_timeout = ''10s''');
        perform dblink_exec('one', 'delete from public.logbook_import_secrets');
        perform dblink_exec('one', 'commit');
        select t.v into v from dblink_get_result('two') as t(v jsonb);
        perform * from dblink_get_result('two') as t(v jsonb);
    exception when others then
        raise exception 'FAIL: (L19) the emergency stop and a half-finished cancel got in each other''s way: %', sqlerrm;
    end;
    assert v = '{"logins_deleted": 0, "canceled": 0}'::jsonb, 'FAIL: (L19) the emergency stop behind a half-finished cancel: ' || v::text;
    assert (select status = 'canceled' and code is null from public.logbook_import_jobs where user_id = a)
       and (select count(*) from public.logbook_import_secrets) = 0
       and (select not enabled from public.logbook_import_config),
        'FAIL: (L19) the request is not canceled, a login is left or the switch is on';
    raise notice 'PASS: (L19) the emergency stop takes a request row before its sealed login, as a cancel does: behind a half-finished cancel it waits and the cancel finishes';
end $$;
update public.logbook_import_config set enabled = true;

-- (L20) A pickup and the emergency stop at once, the pickup first. The stop waits (the config
-- row), then leaves the request that is now running alone and cancels the one still waiting.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '2 hours') is not null as older_request_made,
       public._t_job('1a000000-0000-4000-8000-000000000002', 'queued', '1 hour') is not null as younger_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    b   constant uuid := '1a000000-0000-4000-8000-000000000002';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    r record;
begin
    select * into r from public._t_race(svc, public._t_sql_claim(), svc, public._t_sql_estop());
    assert jsonb_array_length(r.first_answer) = 1 and (r.first_answer #>> '{0,user_id}')::uuid = a,
        'FAIL: (L20) the pickup: ' || r.first_answer::text;
    assert r.second_answer = '{"logins_deleted": 1, "canceled": 1}'::jsonb,
        'FAIL: (L20) the emergency stop behind a pickup: ' || r.second_answer::text;
    assert (select status = 'running' and stage = 'signing_in' from public.logbook_import_jobs where user_id = a)
       and (select status = 'canceled' and code = 'canceled_by_service' from public.logbook_import_jobs where user_id = b)
       and (select count(*) from public.logbook_import_secrets) = 0
       and (select not enabled from public.logbook_import_config),
        'FAIL: (L20) after a pickup and the emergency stop at once: the picked-up request is not running, the other not canceled, a login is left or the switch is on';
    raise notice 'PASS: (L20) the emergency stop waits for a pickup in progress, leaves the request it took running and cancels the rest';
end $$;
update public.logbook_import_config set enabled = true;

-- (L21) The other way round: the emergency stop first, the pickup second. The pickup waits,
-- then finds the import switched off and is handed nothing.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '1 hour') is not null as waiting_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    r record;
begin
    select * into r from public._t_race(svc, public._t_sql_estop(), svc, public._t_sql_claim());
    assert r.first_answer = '{"logins_deleted": 1, "canceled": 1}'::jsonb, 'FAIL: (L21) the emergency stop: ' || r.first_answer::text;
    assert r.second_answer = '[]'::jsonb,
        'FAIL: (L21) a pickup sent while the emergency stop ran was handed a request: ' || r.second_answer::text;
    assert (select status = 'canceled' and code = 'canceled_by_service' and claimed_at is null from public.logbook_import_jobs where user_id = a)
       and (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (L21) after the emergency stop and a pickup at once the request is not canceled or a login is left';
    raise notice 'PASS: (L21) a pickup sent while the emergency stop runs waits for it and is handed nothing';
end $$;
update public.logbook_import_config set enabled = true;

-- (L22) People asking do not wait for each other: the lock a request shares with the emergency
-- stop is shared among requests. B asks while A's request is still on its way in.
-- With 0028 they do wait, for as long as one request takes: it counts the day's requests of all
-- people together, and two at once must not both take the last place. Both are still accepted.
delete from public.logbook_import_jobs;
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    b constant uuid := '1a000000-0000-4000-8000-000000000002';
    r record;
begin
    if public._t_has_0028() then
        select * into r from public._t_race(
            a, format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000022', 'key-1', %L)$q$, public._t_sealed()),
            b, format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000023', 'key-1', %L)$q$, public._t_sealed()));
    else
        select * into r from public._t_alongside(
            a, format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000022', 'key-1', %L)$q$, public._t_sealed()),
            b, format($q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000023', 'key-1', %L)$q$, public._t_sealed()));
    end if;
    assert r.first_answer = '{"result": "ok"}'::jsonb and r.second_answer = '{"result": "ok"}'::jsonb,
        'FAIL: (L22) two people asking at once: ' || r.first_answer::text || ' / ' || r.second_answer::text;
    assert (select count(*) from public.logbook_import_jobs where status = 'queued') = 2
       and (select count(*) from public.logbook_import_secrets) = 2,
        'FAIL: (L22) two people asking at once did not leave two waiting requests with their logins';
    raise notice 'PASS: (L22) two people asking at once are both accepted, and do not wait for each other (with 0028: one after the other)';
end $$;

-- (L23) WHAT THE EMERGENCY STOP HOLDS WHILE IT WAITS. It takes its locks in one order: the lock
-- it shares with the requests, the config row, the waiting request rows, the sealed logins.
-- So while it waits for one of them it holds nothing that comes later, and nobody is stuck
-- behind it. A third connection shows it, twice:
--   • a request is on its way in, so the stop waits for the shared lock. It does not hold the
--     config row yet: the import service can still stop the line.
--   • someone holds the config row, so the stop waits for that. It does not hold a request row
--     yet: the person can still cancel.
create function public._t_three_as(p_uid uuid, p_timeout text default '5s') returns void
    language plpgsql
as $f$
begin
    if not ('three' = any (coalesce(dblink_get_connections(), '{}'))) then
        perform dblink_connect('three', format('host=%s port=%s dbname=%s user=%s',
            split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'),
            current_database(), session_user));
    end if;
    perform dblink_exec('three', format('set statement_timeout = %L', p_timeout));
    perform dblink_exec('three', case when p_uid is null then 'reset role' else 'set role authenticated' end);
    perform dblink_exec('three', format('set test.uid = %L', coalesce(p_uid::text, '')));
end $f$;

create function public._t_third(p_uid uuid, p_sql text) returns text
    language plpgsql
as $f$
declare v jsonb;
begin
    perform public._t_three_as(p_uid);
    select t.v into v from dblink('three', p_sql) as t(v jsonb);
    return 'answered: ' || coalesce(v::text, 'null');
exception when query_canceled or others then   -- a timeout over there arrives here as a cancel
    return 'did not answer: ' || sqlerrm;
end $f$;

delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '1 hour') is not null as waiting_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    b   constant uuid := '1a000000-0000-4000-8000-000000000002';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    v jsonb; v_got text; i int;
begin
    -- A request by B is on its way in; the emergency stop waits for it.
    perform public._t_connect(b, svc);
    perform dblink_exec('one', 'begin');
    perform * from dblink('one', format(
        $q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000024', 'key-1', %L)$q$, public._t_sealed())) as t(v jsonb);
    perform dblink_send_query('two', public._t_sql_estop());
    for i in 1 .. 400 loop
        exit when exists (select 1 from pg_locks where not granted and locktype in ('advisory', 'transactionid', 'tuple'));
        if i = 400 then
            perform dblink_exec('one', 'rollback');
            raise exception 'FAIL: (L23) the emergency stop did not wait for the request on its way in';
        end if;
        perform pg_sleep(0.025);
    end loop;
    v_got := public._t_third(svc, public._t_sql_stop('service_not_ready'));
    perform dblink_exec('one', 'commit');
    select t.v into v from dblink_get_result('two') as t(v jsonb);
    perform * from dblink_get_result('two') as t(v jsonb);
    assert v_got = 'answered: true',
        'FAIL: (L23) while the emergency stop waited for a request on its way in, the config row was not free: ' || v_got;
    assert v = '{"logins_deleted": 2, "canceled": 2}'::jsonb, 'FAIL: (L23) the emergency stop behind a request on its way in: ' || v::text;
    assert (select not enabled and line_stopped and stop_reason = 'service_not_ready' from public.logbook_import_config)
       and (select count(*) from public.logbook_import_jobs where status = 'canceled' and code = 'canceled_by_service') = 2
       and (select count(*) from public.logbook_import_secrets) = 0,
        'FAIL: (L23) the stop of the line was lost, a request waits or a login is left';
end $$;
update public.logbook_import_config set enabled = true, line_stopped = false, stop_reason = null;
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '1 hour') is not null as waiting_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    v jsonb; v_got text; i int;
begin
    -- Someone holds the config row; the emergency stop waits for it.
    perform public._t_connect(null, svc);
    perform dblink_exec('one', 'begin');
    perform * from dblink('one', 'select 1 from public.logbook_import_config for update') as t(v int);
    perform dblink_send_query('two', public._t_sql_estop());
    for i in 1 .. 400 loop
        exit when exists (select 1 from pg_locks where not granted and locktype in ('advisory', 'transactionid', 'tuple'));
        if i = 400 then
            perform dblink_exec('one', 'rollback');
            raise exception 'FAIL: (L23) the emergency stop did not wait for the held config row';
        end if;
        perform pg_sleep(0.025);
    end loop;
    v_got := public._t_third(a, format($q$select public.cancel_logbook_import(%L)$q$,
                                       (select id from public.logbook_import_jobs where user_id = a)));
    perform dblink_exec('one', 'commit');
    select t.v into v from dblink_get_result('two') as t(v jsonb);
    perform * from dblink_get_result('two') as t(v jsonb);
    assert v_got = 'answered: {"result": "ok"}',
        'FAIL: (L23) while the emergency stop waited for the config row, a person could not cancel: ' || v_got;
    assert v = '{"logins_deleted": 0, "canceled": 0}'::jsonb, 'FAIL: (L23) the emergency stop behind a held config row: ' || v::text;
    assert (select status = 'canceled' and code is null and seen from public.logbook_import_jobs where user_id = a)
       and (select count(*) from public.logbook_import_secrets) = 0
       and (select not enabled from public.logbook_import_config),
        'FAIL: (L23) the request is not the person''s own cancel, a login is left or the switch is on';
    raise notice 'PASS: (L23) while the emergency stop waits for a request on its way in it does not hold the config row, and while it waits for the config row it holds no request row: the import service can still stop the line and a person can still cancel';
end $$;
update public.logbook_import_config set enabled = true;

-- (L24) WHAT A SWEEP AND A PICKUP HOLD WHILE THEY WAIT. Both tidy, and a tidy takes rows: a
-- stray sealed login it deletes stays locked until its caller is done. Both also wait for the
-- config row (the sweep to stamp it, the pickup to hold it). So the config row comes FIRST and
-- the tidy second: while they wait they hold nothing. Here the emergency stop holds the config
-- row and is itself waiting for a request row that someone holds (a cancel in progress, say)
-- when a sweep, and then a pickup, arrives. Each waits for the stop and lets it finish. Had it
-- tidied first, it would hold the stray login the stop is about to delete while the stop holds
-- the config row it wants, and Postgres would break the knot by ending one of the two with an
-- error: possibly the emergency stop.
create function public._t_stop_meets(p_what text, p_uid uuid, p_sql text,
                                     out stop_answer jsonb, out other_answer jsonb)
    language plpgsql
as $f$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    i int;
begin
    perform public._t_connect(null, svc);
    perform public._t_three_as(p_uid, '20s');
    perform dblink_exec('one', 'begin');
    perform * from dblink('one', format(
        'select 1 from public.logbook_import_jobs where user_id = %L for update', a)) as t(v int);
    perform dblink_send_query('two', public._t_sql_estop());
    for i in 1 .. 400 loop
        exit when exists (select 1 from pg_locks where not granted and locktype in ('advisory', 'transactionid', 'tuple'));
        if i = 400 then
            perform dblink_exec('one', 'rollback');
            raise exception 'FAIL: (L24) the emergency stop did not wait for the held request row';
        end if;
        perform pg_sleep(0.025);
    end loop;
    perform dblink_send_query('three', p_sql);
    for i in 1 .. 400 loop
        exit when (select count(distinct l.pid) from pg_locks l
                   where not l.granted and l.locktype in ('advisory', 'transactionid', 'tuple')) >= 2;
        if i = 400 then
            perform dblink_exec('one', 'rollback');
            raise exception 'FAIL: (L24) % did not wait for the config row the emergency stop holds', p_what;
        end if;
        perform pg_sleep(0.025);
    end loop;
    perform dblink_exec('one', 'rollback');      -- the held request row is let go
    begin
        select t.v into stop_answer from dblink_get_result('two') as t(v jsonb);
        perform * from dblink_get_result('two') as t(v jsonb);
        select t.v into other_answer from dblink_get_result('three') as t(v jsonb);
        perform * from dblink_get_result('three') as t(v jsonb);
    exception when query_canceled or others then
        raise exception 'FAIL: (L24) the emergency stop and % got in each other''s way: %', p_what, sqlerrm;
    end;
end $f$;

delete from public.logbook_import_jobs;
update public.logbook_import_config set last_sweep_at = now() - interval '5 minutes';
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '1 hour') is not null as waiting_request_made;
select public._t_job('1a000000-0000-4000-8000-000000000002', 'failed', '2 hours', 'login_rejected', p_login => true)
       is not null as ended_request_with_a_stray_login_made;
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    v record;
begin
    select * into v from public._t_stop_meets('a sweep', null, 'select public.logbook_import_sweep()');
    assert v.stop_answer = '{"logins_deleted": 2, "canceled": 1}'::jsonb,
        'FAIL: (L24) the emergency stop with a sweep behind it: ' || v.stop_answer::text;
    assert v.other_answer = '{"expired": 0, "canceled": 0, "logins_deleted": 0, "silent": 0}'::jsonb,
        'FAIL: (L24) the sweep behind the emergency stop: ' || v.other_answer::text;
    assert (select status = 'canceled' and code = 'canceled_by_service' from public.logbook_import_jobs where user_id = a)
       and (select count(*) from public.logbook_import_secrets) = 0
       and (select not enabled and last_sweep_at >= now() from public.logbook_import_config),
        'FAIL: (L24) after the emergency stop and the sweep a request waits, a login is left, the switch is on or the sweep left no stamp';
end $$;
update public.logbook_import_config set enabled = true;
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'queued', '1 hour') is not null as waiting_request_made;
select public._t_job('1a000000-0000-4000-8000-000000000002', 'failed', '2 hours', 'login_rejected', p_login => true)
       is not null as ended_request_with_a_stray_login_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    v record;
begin
    select * into v from public._t_stop_meets('a pickup', svc, public._t_sql_claim());
    assert v.stop_answer = '{"logins_deleted": 2, "canceled": 1}'::jsonb,
        'FAIL: (L24) the emergency stop with a pickup behind it: ' || v.stop_answer::text;
    assert v.other_answer = '[]'::jsonb,
        'FAIL: (L24) the pickup behind the emergency stop was handed something: ' || v.other_answer::text;
    assert (select status = 'canceled' and code = 'canceled_by_service' from public.logbook_import_jobs where user_id = a)
       and (select count(*) from public.logbook_import_secrets) = 0
       and not exists (select 1 from public.logbook_import_jobs where status = 'running')
       and (select not enabled from public.logbook_import_config),
        'FAIL: (L24) after the emergency stop and the pickup a request waits or runs, a login is left or the switch is on';
    raise notice 'PASS: (L24) a sweep and a pickup wait for the config row before they tidy: behind an emergency stop that is itself waiting they hold nothing it needs, and it finishes';
end $$;
update public.logbook_import_config set enabled = true;

-- (L25) A REQUEST TAKES THE PERSON'S LOCK FIRST and the lock it shares with the emergency stop
-- second. So a request that is waiting for the same person's other call (here their overview,
-- still open on ONE) holds nothing yet, and the emergency stop does not wait for it. Had the
-- request taken the shared lock first, the stop would be stuck behind a call that is itself
-- stuck behind another.
delete from public.logbook_import_jobs;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    v jsonb; v_got text; i int;
begin
    perform public._t_connect(a, a);
    perform dblink_exec('one', 'begin');
    perform * from dblink('one', 'select public.logbook_import_overview()') as t(v jsonb);
    perform dblink_send_query('two', format(
        $q$select public.request_logbook_import('1b000000-0000-4000-8000-000000000025', 'key-1', %L)$q$, public._t_sealed()));
    for i in 1 .. 400 loop
        exit when exists (select 1 from pg_locks where not granted and locktype in ('advisory', 'transactionid', 'tuple'));
        if i = 400 then
            perform dblink_exec('one', 'rollback');
            raise exception 'FAIL: (L25) the request did not wait for the same person''s open call';
        end if;
        perform pg_sleep(0.025);
    end loop;
    v_got := public._t_third(svc, public._t_sql_estop());
    perform dblink_exec('one', 'commit');
    select t.v into v from dblink_get_result('two') as t(v jsonb);
    perform * from dblink_get_result('two') as t(v jsonb);
    assert v_got = 'answered: {"canceled": 0, "logins_deleted": 0}',
        'FAIL: (L25) the emergency stop waited for a request that was itself waiting for its person''s other call: ' || v_got;
    assert v = '{"result": "switched_off"}'::jsonb,
        'FAIL: (L25) the request that came through after the emergency stop: ' || v::text;
    assert (select count(*) from public.logbook_import_jobs) = 0
       and (select count(*) from public.logbook_import_secrets) = 0
       and (select not enabled from public.logbook_import_config),
        'FAIL: (L25) a request or a login is left, or the switch is on';
    raise notice 'PASS: (L25) a request takes its person''s lock before the lock it shares with the emergency stop: while it waits for the person''s other call it does not hold the stop up';
end $$;
update public.logbook_import_config set enabled = true;

-- (L26) ONE ANSWER IS ONE MOMENT. A request can end at any time while its person's overview is
-- being put together: neither the import service's report nor somebody else's tidy waits for
-- the person's lock. Read one after the other, two parts of the answer could fall on either
-- side of such an ending, and one answer would show the same request as open and as ended. So
-- the overview reads everything it says about the person's requests and climbs in ONE
-- statement, and a statement sees one moment.
--
-- To show it, the overview is stopped in the middle of that statement. For the length of this
-- case the helper that writes a request as JSON is swapped for one that, before it writes a
-- RUNNING request, waits for a lock held here. While the overview waits, the request ends and
-- the ending is committed; then the lock is let go. The answer must be the moment before the
-- ending, whole: the request open, and nothing of what came with its ending. The next answer
-- is the moment after, whole. It is done twice, for the two ways a running request ends:
--   • the import service reports that the sign-in was refused, for the second time in a day:
--     with the ending comes a pause;
--   • the import is saved: with the ending come a past import, a climb and a waiting climb.
--     (No function saves an import yet. The owner's write stands in for it here, everything
--     in one transaction.)
-- Afterwards the helper is put back exactly as the migration made it.
create table public._t_kept_helper as
select pg_get_functiondef(p.oid) as definition,
       row(p.prosrc, p.prolang, p.provolatile, p.prosecdef, p.proconfig, p.proacl, p.proowner)::text as made_as
from pg_proc p
where p.oid = 'public.logbook_import_job_json(public.logbook_import_jobs)'::regprocedure;

create or replace function public.logbook_import_job_json(p_job public.logbook_import_jobs)
    returns jsonb
    language plpgsql
    stable
    set search_path = ''
as $f$
begin
    if (p_job).status = 'running' then
        perform pg_advisory_xact_lock_shared(hashtextextended('test:overview_pause', 0));
    end if;
    return jsonb_build_object(
        'id', (p_job).id, 'status', (p_job).status, 'stage', (p_job).stage, 'code', (p_job).code,
        'counts', (p_job).counts, 'created_at', (p_job).created_at, 'finished_at', (p_job).finished_at,
        'removed_at', (p_job).removed_at, 'seen', (p_job).seen);
end $f$;

-- _t_overview_meets(person, who makes the change, the change): the person's overview on TWO,
-- stopped at its open request; the change on THREE, committed; then the lock is let go. Hands
-- back that overview's answer, the change's, and the person's next overview.
create function public._t_overview_meets(p_uid uuid, p_change_uid uuid, p_change text,
                                         out answer jsonb, out change_answer text, out next_answer jsonb)
    language plpgsql
as $f$
declare i int;
begin
    perform public._t_connect(null, p_uid);
    -- The answers are compared whole, times included, with JSON built in this session: TWO
    -- writes its times the way this session does.
    perform dblink_exec('two', format('set timezone = %L', current_setting('TimeZone')));
    perform dblink_exec('one', 'begin');
    perform * from dblink('one',
        $q$select to_jsonb(pg_advisory_xact_lock(hashtextextended('test:overview_pause', 0)) is not null)$q$) as t(v jsonb);
    perform dblink_send_query('two', 'select public.logbook_import_overview()');
    for i in 1 .. 400 loop
        exit when exists (select 1 from pg_locks where not granted and locktype = 'advisory');
        if i = 400 then
            perform dblink_exec('one', 'rollback');
            raise exception 'FAIL: (L26) the overview never came to its open request: nothing stopped it';
        end if;
        perform pg_sleep(0.025);
    end loop;
    change_answer := public._t_third(p_change_uid, p_change);    -- committed while the overview is stopped
    perform dblink_exec('one', 'commit');
    select t.v into answer from dblink_get_result('two') as t(v jsonb);
    perform * from dblink_get_result('two') as t(v jsonb);
    select t.v into next_answer from dblink('two', 'select public.logbook_import_overview()') as t(v jsonb);
    if public._t_has_0028() and answer -> 'full' = 'false'::jsonb and next_answer -> 'full' = 'false'::jsonb then
        answer := answer - 'full';
        next_answer := next_answer - 'full';
    end if;
end $f$;

-- The sign-in is refused, for the second time in a day.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'failed', '2 hours', 'login_rejected', p_finished_ago => '1 hour')
       is not null as earlier_refusal_made;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'running', '5 minutes', p_beat_ago => '1 minute')
       is not null as running_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    v_earlier uuid; v_job uuid; v_before jsonb; v_earlier_json jsonb; r record;
begin
    select id into v_earlier from public.logbook_import_jobs where user_id = a and status = 'failed';
    select id into v_job from public.logbook_import_jobs where user_id = a and status = 'running';
    v_before := public._t_job_json(v_job);
    v_earlier_json := public._t_job_json(v_earlier);

    select * into r from public._t_overview_meets(a, svc, public._t_sql_fail(v_job, 'login_rejected'));
    assert r.change_answer = 'answered: {"result": "ok"}',
        'FAIL: (L26) the import service''s report did not go through while the overview was stopped: ' || r.change_answer;
    assert r.answer = jsonb_build_object(
               'available', true,
               'open_job', v_before,
               'latest_ending', v_earlier_json,
               'paused_until', null, 'too_many_until', null,
               'imported_count', 0, 'waiting_count', 0,
               'past_imports', jsonb_build_array(),
               'unseen', v_earlier_json),
        'FAIL: (L26) an overview that a refused sign-in fell into the middle of is not the moment before it, whole: ' || r.answer::text;
    assert r.next_answer = jsonb_build_object(
               'available', true,
               'open_job', null,
               'latest_ending', public._t_job_json(v_job),
               'paused_until', (select finished_at + interval '24 hours' from public.logbook_import_jobs where id = v_job),
               'too_many_until', null,
               'imported_count', 0, 'waiting_count', 0,
               'past_imports', jsonb_build_array(),
               'unseen', public._t_job_json(v_job))
       and (select status = 'failed' and code = 'login_rejected' from public.logbook_import_jobs where id = v_job),
        'FAIL: (L26) the overview after the refused sign-in is not the moment after it, whole: ' || r.next_answer::text;
end $$;

-- The import is saved.
delete from public.logbook_import_jobs;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'expired', '3 days', p_finished_ago => '2 days', p_seen => true)
       is not null as earlier_ending_made;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'running', '5 minutes', p_beat_ago => '1 minute')
       is not null as running_request_made;
do $$
declare
    a constant uuid := '1a000000-0000-4000-8000-000000000001';
    v_earlier uuid; v_job uuid; v_before jsonb; r record;
begin
    select id into v_earlier from public.logbook_import_jobs where user_id = a and status = 'expired';
    select id into v_job from public.logbook_import_jobs where user_id = a and status = 'running';
    v_before := public._t_job_json(v_job);

    select * into r from public._t_overview_meets(a, null, format($q$
        with saved as (
            update public.logbook_import_jobs
               set status = 'succeeded', stage = null, finished_at = now(),
                   counts = '{"added": 1, "already_there": 0, "waiting": 1, "left_out": 0}'
             where id = %L and status = 'running'
            returning 1
        ), climb as (
            insert into public.ascents (id, user_id, date, source_catalog_id, sent, board_layout_id, imported)
            values (gen_random_uuid(), %L, now(), 'prob-l26', true, 7, true)
            returning 1
        ), kept as (
            insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, climb)
            values (gen_random_uuid(), %L, 7, 40, repeat('0', 64), '{"kind": "send"}')
            returning 1
        )
        select to_jsonb((select count(*) from saved) + (select count(*) from climb) + (select count(*) from kept))
        $q$, v_job, a, a));
    assert r.change_answer = 'answered: 3',
        'FAIL: (L26) the save did not go through while the overview was stopped: ' || r.change_answer;
    assert r.answer = jsonb_build_object(
               'available', true,
               'open_job', v_before,
               'latest_ending', public._t_job_json(v_earlier),
               'paused_until', null, 'too_many_until', null,
               'imported_count', 0, 'waiting_count', 0,
               'past_imports', jsonb_build_array(),
               'unseen', null),
        'FAIL: (L26) an overview that a saved import fell into the middle of is not the moment before it, whole: ' || r.answer::text;
    assert r.next_answer = jsonb_build_object(
               'available', true,
               'open_job', null,
               'latest_ending', public._t_job_json(v_job),
               'paused_until', null, 'too_many_until', null,
               'imported_count', 1, 'waiting_count', 1,
               'past_imports', jsonb_build_array(public._t_job_json(v_job)),
               'unseen', public._t_job_json(v_job))
       and (select status = 'succeeded' from public.logbook_import_jobs where id = v_job),
        'FAIL: (L26) the overview after the saved import is not the moment after it, whole: ' || r.next_answer::text;
end $$;

-- The helper goes back, exactly as the migration made it, and no later case meets the swap.
do $$
begin
    execute (select definition from public._t_kept_helper);
    assert (select row(p.prosrc, p.prolang, p.provolatile, p.prosecdef, p.proconfig, p.proacl, p.proowner)::text
            from pg_proc p
            where p.oid = 'public.logbook_import_job_json(public.logbook_import_jobs)'::regprocedure)
           = (select made_as from public._t_kept_helper),
        'FAIL: (L26) the helper was not put back as the migration made it';
    -- The limits are read inside that one statement too. They are read as of its moment only
    -- because their function is STABLE: a function that is not would look again, later.
    assert (select p.provolatile = 's' from pg_proc p
            where p.oid = 'public.logbook_import_limits(uuid)'::regprocedure),
        'FAIL: (L26) logbook_import_limits is not STABLE, so the overview''s limits are not read at the moment of its other parts';
    raise notice 'PASS: (L26) an overview that a request''s ending falls into the middle of is one moment, whole: the request open and nothing that came with its ending (the pause, the past import, the climb, the waiting climb); the next overview has all of it';
end $$;
drop table public._t_kept_helper;
delete from public.ascents;
delete from public.logbook_import_waiting;

-- (L27) A REPORT ARRIVES WHILE A TIDY IS FAILING THE SAME REQUEST. The request went silent. A
-- tidy has failed it and stopped the line, and is not committed yet, when the import
-- service's own report about that request comes in after all: a failure, or a stage. The
-- report waits for the tidy, finds the request no longer running and answers `gone`. So the
-- request is ended once and the line is stopped once, with the reason silent_job, and the
-- owner is sent one sentence: the late report does not turn the reason into its own, does not
-- bring the request back to life and does not post a second time.
delete from public.logbook_import_jobs;
delete from net._test_calls;
update public.logbook_import_config set webhook_url = 'https://example.test/owner-hook';
select public._t_job('1a000000-0000-4000-8000-000000000001', 'running', '1 hour', p_beat_ago => '11 minutes')
       is not null as silent_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    v_job uuid; r record;
begin
    select id into v_job from public.logbook_import_jobs where user_id = a;
    select * into r from public._t_race(
        null, $q$select public.logbook_import_tidy()$q$,
        svc,  public._t_sql_fail(v_job, 'service_error'));
    assert r.first_answer ->> 'silent' = '1' and r.second_answer = '{"result": "gone"}'::jsonb,
        'FAIL: (L27) a failure reported while a tidy was failing the same silent request: '
        || r.first_answer::text || ' / ' || r.second_answer::text;
    assert (select status = 'failed' and code = 'service_error' from public.logbook_import_jobs where id = v_job)
       and (select line_stopped and stop_reason = 'silent_job' from public.logbook_import_config),
        'FAIL: (L27) after the tidy and the late failure the request is not failed once, or the line is not stopped with silent_job';
    assert public._t_pings() = jsonb_build_array(public._t_ping_body('silent_job')),
        'FAIL: (L27) the tidy and the late failure did not post exactly one sentence, the silent request''s: ' || public._t_pings()::text;
end $$;
-- The same with a stage for the late report.
update public.logbook_import_config set line_stopped = false, stop_reason = null;
delete from public.logbook_import_jobs;
delete from net._test_calls;
select public._t_job('1a000000-0000-4000-8000-000000000001', 'running', '1 hour', p_beat_ago => '11 minutes')
       is not null as silent_request_made;
do $$
declare
    a   constant uuid := '1a000000-0000-4000-8000-000000000001';
    svc constant uuid := '1a000000-0000-4000-8000-00000000000f';
    v_job uuid; r record;
begin
    select id into v_job from public.logbook_import_jobs where user_id = a;
    select * into r from public._t_race(
        null, $q$select public.logbook_import_tidy()$q$,
        svc,  public._t_sql_stage(v_job, 'reading'));
    assert r.first_answer ->> 'silent' = '1' and r.second_answer = '{"result": "gone"}'::jsonb,
        'FAIL: (L27) a stage reported while a tidy was failing the same silent request: '
        || r.first_answer::text || ' / ' || r.second_answer::text;
    assert (select status = 'failed' and code = 'service_error' and stage is null
                   and heartbeat_at < now() - interval '10 minutes'
            from public.logbook_import_jobs where id = v_job)
       and (select line_stopped and stop_reason = 'silent_job' from public.logbook_import_config),
        'FAIL: (L27) after the tidy and the late stage the request is not failed, has a stage or a new sign of life, or the line is not stopped with silent_job';
    assert public._t_pings() = jsonb_build_array(public._t_ping_body('silent_job')),
        'FAIL: (L27) the tidy and the late stage did not post exactly one sentence, the silent request''s: ' || public._t_pings()::text;
    raise notice 'PASS: (L27) a failure or a stage reported while a tidy is failing the same silent request waits for it and answers gone: the request is failed once, the line is stopped once with silent_job, and one sentence is posted';
end $$;
update public.logbook_import_config set line_stopped = false, stop_reason = null, webhook_url = '';
delete from net._test_calls;
do $$ begin perform dblink_disconnect('three'); end $$;

do $$ begin perform dblink_disconnect('one'); perform dblink_disconnect('two'); end $$;
select public._t_end('L');
delete from auth.users where id in ('1a000000-0000-4000-8000-000000000001', '1a000000-0000-4000-8000-000000000002',
                                    '1a000000-0000-4000-8000-00000000000f');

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

\echo 'ALL 0024 LOGBOOK IMPORT JOBS ASSERTIONS PASSED'
