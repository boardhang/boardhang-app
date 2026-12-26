-- Loaded BETWEEN the two applications of 0024_logbook_import_jobs.sql in the 0024 case (see
-- run_rls_test.sh). Not an assertion file of its own: it has no case and no label.
--
-- "Safe to run twice" has to hold on a database that is in use, where the owner has turned the
-- import on and people have requests, imports and climbs. Applying the file twice to an empty
-- database cannot show that. So this file
--   1. checks what the FIRST application left: one config row, with the import switched off
--      and nothing filled in;
--   2. puts the database in use: the switch on, every config column set, an invited person with
--      a finished import, a waiting request and its sealed login, a waiting climb and an
--      imported climb in the logbook;
--   3. keeps a picture of all of it in public._t_rerun_before;
--   4. hands the service role every privilege on the sealed logins and the right to run the
--      sweep, as a hosted project's default privileges do for every new table and function,
--      so that the second application has something to take away;
--   5. checks that the first application added ascents.imported LAST, after everything else
--      it made.
-- The second application then runs on top, and 0024_logbook_import_jobs_rls.sql starts by
-- comparing the database with that picture.
--
-- public._t_state() is made here and used by the assertion file as well: everything the import
-- owns or touches, row for row, as the table owner sees it.
\set ON_ERROR_STOP on

create function public._t_state() returns jsonb
    language sql
as $f$
    select jsonb_build_object(
        'config',   -- (without what 0025 and 0028 add: their own suites look at it)
                    (select coalesce(jsonb_agg(to_jsonb(c) - 'id_secret' - array['open_to_all', 'daily_limit', 'full_ping_at', 'row_code', 'row_user']), '[]'::jsonb)
                     from public.logbook_import_config c),
        'access',   (select coalesce(jsonb_agg(to_jsonb(a) order by a.user_id), '[]'::jsonb)
                     from public.logbook_import_access a),
        'jobs',     (select coalesce(jsonb_agg(to_jsonb(j) order by j.id), '[]'::jsonb)
                     from public.logbook_import_jobs j),
        'secrets',  (select coalesce(jsonb_agg(to_jsonb(s) order by s.job_id), '[]'::jsonb)
                     from public.logbook_import_secrets s),
        'waiting',  (select coalesce(jsonb_agg(to_jsonb(w) order by w.id), '[]'::jsonb)
                     from public.logbook_import_waiting w),
        'ascents',  (select coalesce(jsonb_agg(to_jsonb(a) order by a.id), '[]'::jsonb)
                     from public.ascents a),
        'profiles', (select coalesce(jsonb_agg(to_jsonb(p) order by p.id), '[]'::jsonb)
                     from public.profiles p)
    );
$f$;

-- 1. What the first application left.
do $$
declare c public.logbook_import_config;
begin
    assert (select count(*) from public.logbook_import_config) = 1,
        'FAIL: the first application did not leave exactly one config row';
    select * into c from public.logbook_import_config;
    assert c.id and c.enabled is false,
        'FAIL: the migration did not create the import switched OFF';
    assert c.line_stopped is false and c.stop_reason is null and c.service_user_id is null
       and c.webhook_url = '' and c.last_sweep_at is null and c.stale_ping_at is null and c.key_id = '',
        'FAIL: the migration filled in a config column the owner sets by hand: ' || to_jsonb(c)::text;
    assert public._t_state() = jsonb_build_object(
               'config', jsonb_build_array(to_jsonb(c)), 'access', '[]'::jsonb, 'jobs', '[]'::jsonb,
               'secrets', '[]'::jsonb, 'waiting', '[]'::jsonb, 'ascents', '[]'::jsonb, 'profiles', '[]'::jsonb),
        'FAIL: the migration created rows other than the one config row';
    raise notice 'PASS: (between runs) the first application leaves one config row, the import switched off, nothing filled in and no other row';
end $$;

-- 2. The database in use.
insert into auth.users (id) values
    ('0e000000-0000-4000-8000-000000000001'),   -- an invited person
    ('0e000000-0000-4000-8000-000000000002');   -- the import service's account
insert into public.profiles (id, display_name) values
    ('0e000000-0000-4000-8000-000000000001', 'Rerun person');

update public.logbook_import_config
   set enabled         = true,
       line_stopped    = true,
       stop_reason     = 'silent_job',
       service_user_id = '0e000000-0000-4000-8000-000000000002',
       webhook_url     = 'https://example.test/rerun-hook',
       last_sweep_at   = '2026-01-02 03:04:05+00',
       stale_ping_at   = '2026-01-01 00:00:00+00',
       key_id          = 'rerun-key';

insert into public.logbook_import_access (user_id, created_at)
values ('0e000000-0000-4000-8000-000000000001', '2026-01-01 00:00:00+00');

insert into public.logbook_import_jobs
    (id, user_id, status, stage, code, counts, created_at, claimed_at, heartbeat_at, finished_at, removed_at, seen)
values
    ('0e000000-0000-4000-8000-0000000000a1', '0e000000-0000-4000-8000-000000000001', 'succeeded', null, null,
     '{"added": 3, "already_there": 1, "waiting": 1, "left_out": 0}',
     '2026-01-01 10:00:00+00', '2026-01-01 10:01:00+00', '2026-01-01 10:02:00+00', '2026-01-01 10:02:00+00',
     '2026-01-01 12:00:00+00', true),
    ('0e000000-0000-4000-8000-0000000000a2', '0e000000-0000-4000-8000-000000000001', 'failed', null, 'login_rejected',
     null, '2026-01-01 13:00:00+00', '2026-01-01 13:01:00+00', '2026-01-01 13:02:00+00', '2026-01-01 13:02:00+00',
     null, false),
    ('0e000000-0000-4000-8000-0000000000a3', '0e000000-0000-4000-8000-000000000001', 'queued', null, null,
     null, '2026-01-02 03:00:00+00', null, null, null, null, false);

insert into public.logbook_import_secrets (job_id, key_id, sealed, created_at)
values ('0e000000-0000-4000-8000-0000000000a3', 'rerun-key', 'a-sealed-login-that-must-survive', '2026-01-02 03:00:00+00');

insert into public.logbook_import_waiting
    (id, user_id, source_catalog_id, layout_id, angle, hold_key, problem_name, foot_rule, day_start, climb, created_at)
values
    ('0e000000-0000-4000-8000-0000000000b1', '0e000000-0000-4000-8000-000000000001', 'catalog-id-not-here-yet',
     7, 40, '9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08', 'Waiting problem',
     'Feet follow hands', '2025-12-31 23:00:00+00',
     '{"kind": "send", "date": "2026-01-01T09:30:00+00:00", "tries": 2, "stars": 3, "voted_grade": "6B+", "comment": "kept"}',
     '2026-01-01 10:02:00+00');

insert into public.ascents
    (id, user_id, date, source_catalog_id, problem_name, problem_grade, voted_grade, tries, stars, comment, sent,
     board_layout_id, imported)
values
    ('0e000000-0000-4000-8000-0000000000c1', '0e000000-0000-4000-8000-000000000001', '2026-01-01 09:00:00+00',
     'prob-imported', 'Imported climb', '6B', '6B', 1, 2, 'an imported comment', true, 7, true),
    ('0e000000-0000-4000-8000-0000000000c2', '0e000000-0000-4000-8000-000000000001', '2026-01-01 09:10:00+00',
     'prob-by-hand', 'Hand-logged climb', '6A', '6A', 3, 1, 'a hand-logged comment', true, 7, false);

-- 3. The picture.
create table public._t_rerun_before as select public._t_state() as state;

-- 4. The service role and the sealed logins. On a hosted project every table `postgres` creates
-- is granted in full to the service role, and the migration takes that away again for the
-- sealed logins. This harness hands that role no defaults (stub_default_privileges.sql), so the
-- migration's REVOKE had nothing to do the first time. Here the role gets what a hosted project
-- would have given it, and is seen to read the sealed login with it. The second application
-- must take it away: (P1) and (N1) in the assertion file fail if it does not.
grant all on table public.logbook_import_secrets to service_role;
do $$
declare v_sealed text;
begin
    set local role service_role;
    select s.sealed into v_sealed from public.logbook_import_secrets s
    where s.job_id = '0e000000-0000-4000-8000-0000000000a3';
    reset role;
    assert v_sealed = 'a-sealed-login-that-must-survive',
        'FAIL: (between runs) with the table privilege granted, the service role did not read the sealed login: '
        'the grant that the second application must revoke is not in force';
    raise notice 'PASS: (between runs) the service role holds every privilege on the sealed logins and reads one, as on a hosted project before the migration''s revoke';
end $$;

-- The same for the sweep: a hosted project grants the service role EXECUTE on every new
-- function. The second application must take it away: (P3) and (P4) fail if it does not.
grant execute on function public.logbook_import_sweep() to service_role;
do $$
begin
    assert has_function_privilege('service_role', 'public.logbook_import_sweep()', 'execute'),
        'FAIL: (between runs) the grant on the sweep that the second application must revoke is not in force';
    raise notice 'PASS: (between runs) the service role may run the sweep, as on a hosted project before the migration''s revoke';
end $$;

-- 5. Where the first application put ascents.imported: last. Adding a column takes the
-- strongest lock there is on the logbook's table, and a file applied as one transaction keeps
-- it until its last statement is done. While it is held nobody reads or writes a climb. So the
-- column is the last thing the file does, and the lock is let go the moment it is taken.
--
-- "Last" can be read off. Everything a file creates is numbered from one counter that only
-- goes up, and the column's default has such a number. It must be higher than that of every
-- table, index, function, trigger and policy the file made. (Looked at here, between the runs:
-- the second application drops the triggers and the policies and makes them again, with new
-- numbers.)
do $$
declare v_column oid; v_latest oid; v_what text;
begin
    select d.oid into v_column
    from pg_attrdef d
    join pg_attribute a on a.attrelid = d.adrelid and a.attnum = d.adnum
    where d.adrelid = 'public.ascents'::regclass and a.attname = 'imported';
    assert v_column is not null,
        'FAIL: (between runs) ascents.imported has no default to tell its place in the file by';

    select o.oid, o.what into v_latest, v_what
    from (
        select p.oid, 'the function ' || p.proname as what
        from pg_proc p
        where p.pronamespace = 'public'::regnamespace
          and p.proname ~ '^(logbook_import_|request_logbook_import|cancel_logbook_import)'
        union all
        select c.oid, 'the table or index ' || c.relname
        from pg_class c
        where c.relnamespace = 'public'::regnamespace and c.relname like 'logbook\_import\_%'
        union all
        select t.oid, 'the trigger ' || t.tgname
        from pg_trigger t
        where t.tgrelid = 'public.logbook_import_jobs'::regclass and not t.tgisinternal
        union all
        select pol.oid, 'the policy "' || pol.polname || '"'
        from pg_policy pol
        where pol.polname in ('Users read their own import jobs', 'People receive their own logbook import nudges')
    ) o
    order by o.oid desc
    limit 1;
    -- (Whether the triggers and the policies are all there is not asked here: the assertions
    -- about each of them say so. The column is compared with whatever the file did make.)
    assert v_latest is not null, 'FAIL: (between runs) the first application made nothing to compare the column with';
    assert v_column > v_latest,
        format('FAIL: (between runs) ascents.imported was not added last: %s was made after it', v_what);
    raise notice 'PASS: (between runs) the first application added ascents.imported last, after every table, index, function, trigger and policy it made';
end $$;
