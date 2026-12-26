-- Assertions for 0028_logbook_import_open.sql. Run after stub_supabase.sql +
-- stub_default_privileges.sql + 0002 + 0006 + 0007 + stub_realtime.sql + 0012 +
-- stub_extensions.sql + stub_cron.sql + 0024 + 0025 + 0028 + 0028 (see run_rls_test.sh).
--
-- Behaviours under test:
--   (S) The three columns, their defaults and the check; the privileges of the four new functions,
--       and that the six replaced ones kept 0024's.
--   (O) Who may use the import: with the switch off only the invited, with it on every real
--       account; anonymous, deleted, banned and unconfirmed accounts never.
--   (X) The switch turned off again with requests waiting.
--   (T) What a signed-out caller may ask.
--   (D) The limit for all people together: the last place, the refusal, who is not refused, what
--       counts, the ping, no limit and a limit of 0, and two people after the last place at once.
--   (E) logbook_empty and login_not_entered: one person never stops the line, two different
--       people in a row do, and what ends the row. Neither pauses the person.
--   (W) No DELETE and no UPDATE without a WHERE clause.
\set ON_ERROR_STOP on

create function public._t_person(p_invited boolean default false, p_real boolean default true) returns uuid
    language plpgsql
as $f$
declare v_id uuid := gen_random_uuid();
begin
    insert into auth.users (id, email_confirmed_at) values (v_id, case when p_real then now() end);
    insert into public.profiles (id, display_name) values (v_id, 'Person ' || left(v_id::text, 8));
    if p_invited then insert into public.logbook_import_access (user_id) values (v_id); end if;
    return v_id;
end $f$;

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
    language sql as $f$ select public._t_as(p_uid, 'select public.logbook_import_overview()') $f$;
create function public._t_ask_sql(p_job uuid default gen_random_uuid()) returns text
    language sql as $f$ select format('select public.request_logbook_import(%L, ''key-1'', %L)', p_job, rpad('', 683, 'U2VhbGVk') || '=') $f$;
create function public._t_ask(p_uid uuid, p_job uuid default gen_random_uuid()) returns text
    language sql as $f$ select public._t_as(p_uid, public._t_ask_sql(p_job)) ->> 'result' $f$;

-- `n` requests by people who are not in the test, made `p_ago` ago.
create function public._t_fill(n int, p_status text default 'succeeded', p_ago interval default '1 hour') returns void
    language plpgsql
as $f$
begin
    for i in 1 .. n loop
        insert into public.logbook_import_jobs (id, user_id, status, created_at, finished_at)
        values (gen_random_uuid(), public._t_person(), p_status, now() - p_ago, now() - p_ago);
    end loop;
end $f$;

create function public._t_start(p_open boolean default true, p_limit int default 30) returns void
    language sql
as $f$
    delete from public.logbook_import_jobs;
    delete from public.logbook_import_access;
    delete from net._test_calls;
    update public.logbook_import_config
    set enabled = true, last_sweep_at = now(), key_id = 'key-1', webhook_url = 'https://hook.test/x', open_to_all = p_open,
        daily_limit = p_limit, full_ping_at = null, stale_ping_at = null, line_stopped = false, stop_reason = null;
$f$;
create function public._t_pings(p_event text) returns bigint
    language sql as $f$ select count(*) from net._test_calls c where c.body ->> 'event' = 'logbook_import_' || p_event $f$;

-- (S)
do $$
declare v_fn text;
begin
    assert (select not c.open_to_all and c.daily_limit = 30 and c.full_ping_at is null and not c.enabled
            from public.logbook_import_config c),
        'FAIL: (S) after the migration the import is open, or the limit is not 30';
    begin
        update public.logbook_import_config set daily_limit = -1;
        raise exception 'FAIL: (S) a limit below 0 was taken';
    exception when check_violation then null;
    end;
    foreach v_fn in array array['logbook_import_is_invited(uuid)', 'logbook_import_may_use(uuid)',
                                'logbook_import_day_is_full()', 'logbook_import_tidy()', 'logbook_import_line()',
                                'logbook_import_ping_owner(text)'] loop
        assert not has_function_privilege('anon', 'public.' || v_fn, 'execute')
           and not has_function_privilege('authenticated', 'public.' || v_fn, 'execute'),
            'FAIL: (S) a client may run ' || v_fn;
    end loop;
    foreach v_fn in array array['logbook_import_overview()', 'request_logbook_import(uuid, text, text)',
                                'logbook_import_fail(uuid, text)'] loop
        assert not has_function_privilege('anon', 'public.' || v_fn, 'execute')
           and has_function_privilege('authenticated', 'public.' || v_fn, 'execute'),
            'FAIL: (S) the privileges of ' || v_fn || ' are not 0024''s';
    end loop;
    assert not has_table_privilege('authenticated', 'public.logbook_import_config', 'select, update')
       and not has_table_privilege('anon', 'public.logbook_import_config', 'select, update'),
        'FAIL: (S) a client reads or writes the config row';
    raise notice 'PASS: (S) applied twice, the import is still for the invited only with a limit of 30; privileges as meant';
end $$;

-- (O)
do $$
declare
    v_invited uuid := public._t_person(true);
    v_real    uuid := public._t_person();
    v_anon    uuid := public._t_person();
    v_gone    uuid := public._t_person();
    v_banned  uuid := public._t_person();
    v_free    uuid := public._t_person();
    v_unsure  uuid := public._t_person(false, false);
    v         uuid;
begin
    update auth.users set is_anonymous = true where id = v_anon;
    update auth.users set deleted_at = now() where id = v_gone;
    update auth.users set banned_until = now() + interval '1 day' where id = v_banned;
    update auth.users set banned_until = now() - interval '1 day' where id = v_free;

    perform public._t_start(false);
    insert into public.logbook_import_access (user_id) values (v_invited);
    assert (public._t_overview(v_invited) -> 'available')::boolean and public._t_ask(v_invited) = 'ok',
        'FAIL: (O) switch off: an invited account is not let in';
    foreach v in array array[v_real, v_anon, v_gone, v_banned, v_free, v_unsure] loop
        assert not (public._t_overview(v) -> 'available')::boolean and public._t_ask(v) = 'not_invited',
            'FAIL: (O) switch off: an account that is not invited is let in';
    end loop;

    perform public._t_start(true);
    insert into public.logbook_import_access (user_id) values (v_invited);
    foreach v in array array[v_invited, v_real, v_free] loop
        assert (public._t_overview(v) -> 'available')::boolean and public._t_ask(v) = 'ok',
            'FAIL: (O) switch on: a real account is not let in';
    end loop;
    foreach v in array array[v_anon, v_gone, v_banned, v_unsure] loop
        assert not (public._t_overview(v) -> 'available')::boolean and public._t_ask(v) = 'not_invited',
            'FAIL: (O) switch on: an anonymous, deleted, banned or unconfirmed account is let in';
    end loop;
    assert (select count(*) from public.logbook_import_jobs) = 3, 'FAIL: (O) a refused request left a row';
    assert public._t_as(null, public._t_ask_sql()) ->> 'result' = 'not_invited', 'FAIL: (O) a caller with no user id is let in';

    -- Open to all is not the master switch.
    update public.logbook_import_config set enabled = false;
    v := public._t_person();
    assert not (public._t_overview(v) -> 'available')::boolean and public._t_ask(v) = 'switched_off',
        'FAIL: (O) open to all lets people in while the master switch is off';
    raise notice 'PASS: (O) switch off: the invited only; switch on: every real account, and no anonymous, deleted, banned or unconfirmed one; the master switch stands above it';
end $$;

-- (X)
do $$
declare
    v_invited uuid;
    v_other   uuid := public._t_person();
    v_service uuid := public._t_person();
    v         jsonb;
begin
    perform public._t_start(true);
    v_invited := public._t_person(true);
    update public.logbook_import_config set service_user_id = v_service;
    assert public._t_ask(v_other) = 'ok' and public._t_ask(v_invited) = 'ok', 'FAIL: (X) the requests were not taken';
    assert (public._t_as(v_service, 'select public.logbook_import_peek()') ->> 'waiting')::int = 2,
        'FAIL: (X) the line does not hold the request of an account that is not invited';
    update public.logbook_import_config set open_to_all = false;
    assert (select count(*) from public.logbook_import_line()) = 1, 'FAIL: (X) the line still hands over the request, before any tidy';
    perform public.logbook_import_sweep();
    v := public._t_overview(v_other);
    assert v -> 'latest_ending' ->> 'code' = 'canceled_by_service' and jsonb_typeof(v -> 'unseen') = 'object'
       and v -> 'open_job' = 'null'::jsonb and not (v -> 'available')::boolean,
        'FAIL: (X) the person is not told that the request was canceled: ' || v::text;
    assert (select array_agg(j.user_id) from public.logbook_import_secrets s join public.logbook_import_jobs j on j.id = s.job_id) = array[v_invited],
        'FAIL: (X) after closing, the sealed logins are not the invited account''s alone';
    raise notice 'PASS: (X) closing cancels the waiting requests of people who are not invited, deletes their logins and tells them; an invited one still waits';
end $$;

-- (T)
do $$
declare v_open boolean;
begin
    perform public._t_start(true);
    set local role anon;
    assert public.logbook_import_is_open(), 'FAIL: (T) open, and a signed-out caller is told it is not';
    begin
        perform public.logbook_import_overview();
        raise exception 'FAIL: (T) a signed-out caller read the overview';
    exception when insufficient_privilege then null;
    end;
    begin
        perform public.request_logbook_import(gen_random_uuid(), 'key-1', 'x');
        raise exception 'FAIL: (T) a signed-out caller made a request';
    exception when insufficient_privilege then null;
    end;
    reset role;
    update public.logbook_import_config set open_to_all = false;
    assert not public.logbook_import_is_open(), 'FAIL: (T) for invited accounts only, and called open';
    update public.logbook_import_config set open_to_all = true, enabled = false;
    assert not public.logbook_import_is_open(), 'FAIL: (T) switched off, and called open';
    update public.logbook_import_config set enabled = true, last_sweep_at = now() - interval '16 minutes';
    assert not public.logbook_import_is_open(), 'FAIL: (T) the sweep is stale, and it is called open';
    update public.logbook_import_config set last_sweep_at = null;
    assert public.logbook_import_is_open() is false, 'FAIL: (T) never swept is not answered with false';
    assert (select stale_ping_at is null from public.logbook_import_config) and public._t_pings('sweep_stale') = 0,
        'FAIL: (T) the question wrote or posted something';
    raise notice 'PASS: (T) a signed-out caller learns whether the import is open and nothing else, and asking writes nothing';
end $$;

-- (D)
do $$
declare
    v_a       uuid := public._t_person();
    v_b       uuid := public._t_person();
    v_c       uuid := public._t_person();
    v_invited uuid;
    v_job     uuid := gen_random_uuid();
begin
    perform public._t_start(true, 30);
    v_invited := public._t_person(true);
    perform public._t_fill(29);
    perform public._t_fill(5, 'canceled');
    perform public._t_fill(5, 'succeeded', '24 hours');
    assert not (public._t_overview(v_a) -> 'full')::boolean, 'FAIL: (D) full with 29 of 30';
    assert public._t_ask(v_a, v_job) = 'ok', 'FAIL: (D) the 30th request was refused';
    assert public._t_pings('daily_full') = 1, 'FAIL: (D) the owner was not told once that the limit is reached';
    assert (public._t_overview(v_b) -> 'full')::boolean and (public._t_overview(v_b) -> 'available')::boolean,
        'FAIL: (D) the overview does not say full at 30';
    assert public._t_ask(v_b) = 'full', 'FAIL: (D) the 31st request was not answered with full';
    assert not exists (select 1 from public.logbook_import_jobs where user_id = v_b), 'FAIL: (D) a refused request left a row';
    assert public._t_ask(v_a, v_job) = 'ok', 'FAIL: (D) the same request sent again is not recognised on a full day';
    assert public._t_ask(v_a) = 'open_request', 'FAIL: (D) full is answered before the person''s own reasons';
    assert not (public._t_overview(v_invited) -> 'full')::boolean and public._t_ask(v_invited) = 'ok',
        'FAIL: (D) an invited account is held to the limit';
    -- a cancel frees a place; taking it again within 24 hours does not tell the owner twice
    update public.logbook_import_config set daily_limit = 31;
    perform public._t_as(v_a, format('select public.cancel_logbook_import(%L)', v_job));
    assert public._t_ask(v_b) = 'ok' and public._t_ask(v_c) = 'full', 'FAIL: (D) a canceled request still counts';
    assert public._t_pings('daily_full') = 1, 'FAIL: (D) the owner was told twice in one day';
    update public.logbook_import_config set daily_limit = null;
    assert not (public._t_overview(v_c) -> 'full')::boolean and public._t_ask(v_c) = 'ok', 'FAIL: (D) no limit refuses';

    perform public._t_start(true, 0);
    insert into public.logbook_import_access (user_id) values (v_invited);
    assert public._t_ask(v_a) = 'full' and public._t_ask(v_invited) = 'ok', 'FAIL: (D) a limit of 0 is not invited accounts only';

    perform public._t_start(false, 0);
    assert not (public._t_overview(v_a) -> 'full')::boolean, 'FAIL: (D) an account the import is not open to is told it is full';
    raise notice 'PASS: (D) the 30th request of 24 hours is taken and the 31st answered with full; canceled and older ones do not count; the invited are never refused; the owner is told once';
end $$;

-- Two people after the last place at the same moment.
create extension if not exists dblink;
select public._t_start(true, 1);
create table public._t_two as select public._t_person() as a, public._t_person() as b;
do $$
declare
    v_conn constant text := format('host=%s port=%s dbname=%s user=%s',
        split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), current_database(), session_user);
    v_a uuid; v_b uuid; v_first jsonb; v_second jsonb; v_waited boolean := false;
begin
    select a, b into v_a, v_b from public._t_two;
    perform dblink_connect('one', v_conn), dblink_connect('two', v_conn);
    perform dblink_exec(n, 'set statement_timeout = ''20s''') from unnest(array['one', 'two']) n;
    perform dblink_exec(n, 'set role authenticated') from unnest(array['one', 'two']) n;
    perform dblink_exec('one', format('set test.uid = %L', v_a)), dblink_exec('two', format('set test.uid = %L', v_b));
    perform dblink_exec('one', 'begin');
    select t.v into v_first from dblink('one', public._t_ask_sql()) as t(v jsonb);
    perform dblink_send_query('two', public._t_ask_sql());
    for i in 1 .. 200 loop
        v_waited := exists (select 1 from pg_locks where not granted and locktype = 'advisory');
        exit when v_waited;
        perform pg_sleep(0.025);
    end loop;
    perform dblink_exec('one', 'commit');
    select t.v into v_second from dblink_get_result('two') as t(v jsonb);
    perform dblink_disconnect('one'), dblink_disconnect('two');
    assert v_waited and v_first ->> 'result' = 'ok' and v_second ->> 'result' = 'full',
        format('FAIL: (D) two people after the last place at once: waited %s, %s, %s', v_waited, v_first, v_second);
    raise notice 'PASS: (D) of two people after the last place at once, one waits and then finds it taken';
end $$;
drop table public._t_two;

-- (E)
create function public._t_ends(p_uid uuid, p_code text) returns void
    language plpgsql
as $f$
declare v_job uuid := gen_random_uuid(); v_service uuid;
begin
    select service_user_id into v_service from public.logbook_import_config;
    insert into public.logbook_import_jobs (id, user_id, status, stage, claimed_at, heartbeat_at, created_at)
    values (v_job, p_uid, 'running', 'signing_in', clock_timestamp(), clock_timestamp(), clock_timestamp());
    if p_code = 'done' then
        update public.logbook_import_jobs set status = 'succeeded', stage = null where id = v_job;
    else
        assert public._t_as(v_service, format('select public.logbook_import_fail(%L, %L)', v_job, p_code)) = '{"result": "ok"}',
            'FAIL: (E) a failure was not taken: ' || p_code;
    end if;
    -- one transaction has one now(): the endings are put in the order they were made
    update public.logbook_import_jobs set finished_at = clock_timestamp() where id = v_job;
end $f$;

do $$
declare
    v_service uuid := public._t_person();
    a uuid := public._t_person();
    b uuid := public._t_person();
    v_code text; v_other text; v_between text;
begin
    foreach v_code in array array['logbook_empty', 'login_not_entered'] loop
        v_other := case v_code when 'logbook_empty' then 'login_not_entered' else 'logbook_empty' end;
        perform public._t_start();
        update public.logbook_import_config set service_user_id = v_service;

        perform public._t_ends(a, v_code), public._t_ends(a, v_code), public._t_ends(a, v_code);
        assert (select not line_stopped from public.logbook_import_config) and (select count(*) from net._test_calls) = 0,
            'FAIL: (E) one person alone stopped the line or told the owner: ' || v_code;
        assert public._t_overview(a) -> 'paused_until' = 'null'::jsonb and public._t_overview(a) -> 'unseen' ->> 'code' = v_code,
            'FAIL: (E) it paused the person, or the person is not told: ' || v_code;

        foreach v_between in array array['done', 'service_error', 'login_unclear', v_other] loop
            perform public._t_ends(a, v_between);
            perform public._t_as(v_service, 'select to_jsonb(public.logbook_import_resume_line()::text)');
            perform public._t_ends(b, v_code);
            assert (select not line_stopped from public.logbook_import_config),
                format('FAIL: (E) %s between two people did not end the row of %s', v_between, v_code);
            perform public._t_ends(a, 'done');
        end loop;

        delete from net._test_calls;
        perform public._t_ends(a, v_code), public._t_ends(b, 'login_rejected');
        assert (select not line_stopped from public.logbook_import_config), 'FAIL: (E) a rejected login stopped the line';
        perform public._t_ends(b, v_code);
        assert (select line_stopped and stop_reason = v_code from public.logbook_import_config),
            'FAIL: (E) two different people in a row did not stop the line: ' || v_code;
        assert (select count(*) from net._test_calls) = 1 and public._t_pings(v_code) = 1,
            'FAIL: (E) the owner was not told once: ' || v_code;
    end loop;
    begin
        perform public._t_as(v_service, format('select public.logbook_import_fail(%L, ''made_up'')', gen_random_uuid()));
        raise exception 'FAIL: (E) an unknown code was taken';
    exception when invalid_parameter_value then null;
    end;
    assert public._t_as(v_service, format('select public.logbook_import_fail(%L, ''logbook_empty'')', gen_random_uuid())) = '{"result": "gone"}',
        'FAIL: (E) a request that is not running is not gone';
    raise notice 'PASS: (E) an empty logbook or a login that could not be entered fails one request; two different people in a row stop the line and the owner is told once';
end $$;

-- (W) A hosted project refuses a DELETE or an UPDATE without a WHERE clause over the API.
do $$
declare r record;
begin
    for r in
        select p.proname, regexp_replace(m[1], '--[^\n]*', '', 'g') as statement
        from pg_proc p, regexp_matches(regexp_replace(p.prosrc, '--[^\n]*', '', 'g'),
                                       '((?:delete from|update) public\.[^;]*);', 'gi') m
        where p.pronamespace = 'public'::regnamespace
          and p.proname in ('logbook_import_tidy', 'request_logbook_import', 'logbook_import_fail', 'logbook_import_overview')
    loop
        assert r.statement ~* '\mwhere\M', format('FAIL: (W) %s has a statement without WHERE: %s', r.proname, r.statement);
    end loop;
    raise notice 'PASS: (W) every DELETE and UPDATE has a WHERE clause';
end $$;
