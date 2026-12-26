-- Assertions for 0025_logbook_import_save.sql. Run after stub_supabase.sql +
-- stub_default_privileges.sql + 0002 + 0006 + 0007 + stub_realtime.sql + 0012 +
-- stub_extensions.sql + stub_cron.sql + 0024 + 0025 +
-- 0025_logbook_import_save_between_runs.sql + 0024 + 0025 (see run_rls_test.sh): both files
-- say they are safe to run twice, and the assertions run on what two applications leave. The
-- between-runs file saves one import after the first round, so that the second round runs on
-- a database in use. The runner's post-migration grant block deliberately does not name the
-- import's tables (see 0024_logbook_import_jobs_rls.sql).
--
-- Behaviours under test:
--   (0) the harness: Supabase's default privileges, the cron stub, uuid-ossp.
--   (1) both files apply twice in turn, and what each makes is there once. The id secret is
--       the one the first application made (1c), and a database that holds a saved import is
--       left as it was, so that a save afterwards knows the rows of the save before (1d).
--   (M) the mark on imported climbs. A person cannot write it, by insert, update or upsert; the
--       two cases in which a person's write takes it off, and every combination around them;
--       the table owner and the import's own kind of function are not pinned. (M13) is the
--       named safety property "a person cannot set the mark, with or without the quiet
--       setting".
--   (Q) the session nudge and the quiet flag. (Q1) is the named safety property "a hand-logged
--       insert and a hand edit still nudge a live session exactly as before". 50 climbs with
--       and without the flag; the flag belongs to one transaction; a person who sets it
--       themselves.
--   (F) the fingerprint of a problem's holds: the Python's key for rows of catalog-data/, the
--       values that have no key, the index, who may run the function, and a database with
--       another collation.
--   (V) the owner's list of the most-waited problems: its counts, its order, and that no
--       client role can read it. (V6) climbs that wait with no fingerprint are one row for
--       each catalog id.
--   (S) the save, public.logbook_import_save(). Every climb and every number in it is made up.
--         S0  what is there: one function, its rights, its settings, who may execute it
--             (S0b: the list of climbs is made in one place, for the save and the release)
--         S1  a save with no climbs; the answer and the request row
--         S2  only the import service may call it            (named safety property, in part)
--         S3  a request that is not running answers `gone`: a failed or late save writes
--             nothing                                        (named safety property)
--         S4  what it is handed must be a list and a number
--         S5  the happy path: three sends
--         S6  one climb that is not well formed refuses the whole list
--         S7  a climb on a problem the catalog lacks waits (S7b: also with a catalog id and
--             no fingerprint; with neither it is refused. S7c: a climb is in one place, the
--             logbook or the waiting table)
--         S8  sends the person logged by hand: their own day, 12 hours, one for one (S8b: one
--             send by hand never stands for two imported sends, across two days either. S8c:
--             the edges of the pairing. S8d: a day imported in its middle, and a send logged
--             in both places afterwards)
--         S9  importing again: nothing added, nothing written; deleted stays deleted (S9b: an
--             imported send the person turned into a tries row is left as it is. S9c: also
--             by a list that no longer carries its entry)
--         S10 a tries entry comes in under a random id; two people, one problem and day
--             (S10b: a save raises and takes out the tries rows of its own person only:
--             named safety property, in part)
--         S11 a tries entry gives way to what the person logged by hand; the unique index
--             (S11b: where the person's day ends)
--         S12 a tries entry imported before; a tries row the person deleted
--         S13 several tries entries of one day are one row (S13b: first is first by time;
--             climbs that wait are not folded. S13c: the day is the UTC day in a session
--             that keeps another time zone)
--         S14 a tries row an import made is raised and never lowered; a row the person made
--             their own is left alone (S14b: also beside a send they logged by hand)
--         S15 the day got a send: the tries row gives way, the send carries the total (S15b:
--             an imported send is raised when its entry's total has grown, never lowered)
--         S16 the ids: a UUIDv5 over the secret, the person and the entry
--         S17 nobody reads the secret, and nothing hands it back  (named safety property)
--         S18 a climb whose id another account holds is left out  (named safety property, in part)
--         S19 one session nudge for each board, not one for each climb
--         S20 the person's lock comes before the request row (two connections)
--         S21 the same save sent twice at once (two connections)
--         S22 a try logged by hand at the very moment of the save (two connections; S22b: the
--             sweep passes over a request that a save is at work on. S22c: rows of another
--             account that appear under the ids of the save's climbs while it runs are not
--             written, and those climbs are left out: named safety property, in part. S22d:
--             a send the person changes at the moment of the save is judged as they left it)
--         S23 a climb logged by hand is byte-for-byte unchanged by a save, at size
--                                                            (named safety property)
--         S24 one import from end to end, and a second one: request, pickup, save, overview
--         S25 no DELETE and no UPDATE without a WHERE, in the save and in the routine that
--             does its writing
--         S26 only at READ COMMITTED
--         S27 the nudge still goes out where no client role may run 0012's helper
--         S28 no rule reads the list once for every climb of the logbook: a logbook imported
--             again does not take the square of its size, also where the database's records
--             of the logbook are old
--         S29 a logbook that has just grown by many climbs is counted again, so that the
--             database knows it (S29c: the count never holds a save back, two connections;
--             S29d: 99 climbs are not counted, 100 are; S29e: a count that fails does not
--             fail the save)
--   (RL) the release of waiting climbs, public.logbook_import_release_waiting().
--         RL0  what is there, who may execute it, and a grant made by mistake
--                                                            (named safety property, in part)
--         RL1  a waiting send whose problem arrives: its old id, the catalog's name and grade
--         RL2  a released tries row: a random id, and deleted stays deleted
--         RL3  no shortcut: a climb parked after its problem arrived
--         RL4  several problems with one fingerprint: name, foot rule, repeats, id
--         RL5  by fingerprint, within the board and the angle; a catalog id comes first
--              (RL5b: a climb whose catalog id the catalog lacks waits for that id, and is not
--              released onto another problem with the same holds; the fingerprint decides
--              only for a climb with no catalog id, or with one that is marked deleted)
--         RL6  a catalog id and no fingerprint: found by the id, never by a fingerprint
--         RL7  a problem marked deleted releases nothing
--         RL8  a send the person has logged by hand meanwhile is dropped
--         RL9  two waiting tries entries of one day are one row
--         RL10 the person's own day, kept with the climb while it waits
--         RL11 one person's failure leaves that person's climbs waiting, and nobody else's
--         RL12 one session nudge for each board, one nudge to the person's own screen
--         RL13 a person whose release failed is tried again, with no change to the catalog
--              (RL13b: what the log says of a failure is one fixed sentence and the error's
--              SQLSTATE, nothing of the person)
--         RL14 the schedule: one job of its own name, after two applications
--         RL15 a send whose id another account holds is passed over
--                                                            (named safety property, in part)
--         RL16 save by save, oldest first, by the exact moment: a day imported in its middle;
--              two saves that show the same moment are one list
--         RL17 a problem that left the catalog and came back (RL17b: a send the person
--              switched to not sent is left as it is by a release, whose list does not carry
--              its entry. RL17c: what that rests on, the two kinds of id the import writes a
--              marked row under, and no third)
--         RL18 a climb logged by hand is byte-for-byte unchanged by a release, at size; and
--              park and release leave the logbook a save leaves  (named safety property)
--         RL19 the release never waits for a person, and goes on past them (two connections)
--         RL20 only at READ COMMITTED
--         RL21 a run with nothing to release writes nothing
--         RL22 each look at a waiting climb is an index probe
--         RL23 a waiting climb the rules cannot apply is never lost
--         RL24 a person with an open request is released all the same
--         RL25 what save by save cannot know, and the next import puts right
--         RL26 at most 50 people in one run, picked at random; the busy and the failed count
--              among them; the rest are put off, and the next runs take them (two connections)
--         RL27 the release run by a role that owns the tables and is no superuser
--         RL28 no rule of the release reads its list once for every climb of the logbook
--         RL29 a run counts the logbook table once, at its end, however many people it brought
--              climbs in for; and before a further list of one person; and not for a few climbs
--         RL30 the count never holds a run back (two connections)
--         RL31 a count that fails does not fail the run, or anyone in it
--   (RM) removing imported climbs, public.remove_imported_climbs().
--         RM0  what is there, who may execute it, a caller with no user id
--         RM1  what it deletes, stamps and leaves alone; a climb logged by hand is
--              byte-for-byte unchanged by a removal            (named safety property)
--         RM2  a removed climb keeps no comment text           (named safety property)
--         RM3  not while a request is open
--         RM4  an import after a removal brings every climb back
--         RM5  a removal and a release at once, in either order (two connections)
--         RM6  another account's climbs are untouched          (named safety property, in part)
--         RM7  one session nudge for each board
--         RM8  a save and a removal at once (two connections)
--         RM9  a second removal, the overview, a later import
--         RM10 only at READ COMMITTED
--         RM11 no DELETE and no UPDATE without a WHERE
--         RM12 a climb the person changes at the moment of the removal (two connections)
--   (B) the back-out statements of the migration's manual steps.
-- (M), (Q) and (S) were written before the release and the removal were. Where one of their
-- scenarios needs the state a removal leaves (a deleted climb whose mark is cleared), the row
-- is set by hand, and says so; where a scenario of (M) or (Q) needs "one of the import's
-- functions", a test-only SECURITY DEFINER function stands in for it. (RL) and (RM) use the
-- functions themselves.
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
-- scheduled. This fails instead. (0024_logbook_import_jobs_rls.sql checks how the stub behaves.)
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
-- (1) Both files applied twice, in the order 0024, 0025, 0024, 0025, and raised nothing (the
-- runner stops on the first error). What 0024 makes is there, once.
do $$
begin
    assert to_regclass('public.logbook_import_config') is not null
       and to_regclass('public.logbook_import_jobs') is not null,
        'FAIL: the import''s tables are not there after both files ran twice';
    assert (select count(*) from public.logbook_import_config) = 1,
        'FAIL: applying the files twice did not leave exactly one config row';
    raise notice 'PASS: (1) 0024 and 0025 apply twice in turn and leave one config row';
end $$;

-- (1b) What 0025 makes is there, once: its nine functions (none of them a second time under
-- another list of arguments), its trigger, its index and its two views. The blocks below check
-- each of them closely.
do $$
begin
    assert (select array_agg(p.proname::text || '(' || pg_get_function_identity_arguments(p.oid) || ')'
                             order by p.proname::text collate "C")
            from pg_proc p
            where p.pronamespace = 'public'::regnamespace
              and p.proname in ('ascents_pin_imported', 'ascents_emit_activity',
                                'logbook_import_quiet_nudges', 'catalog_hold_key', 'logbook_import_save',
                                'logbook_import_new_list', 'logbook_import_bring_in',
                                'logbook_import_release_waiting', 'remove_imported_climbs'))
           = array['ascents_emit_activity()', 'ascents_pin_imported()', 'catalog_hold_key(p_holds jsonb)',
                   'logbook_import_bring_in(p_user uuid, OUT added integer, OUT boards integer[])',
                   'logbook_import_new_list()',
                   'logbook_import_quiet_nudges()',
                   'logbook_import_release_waiting()',
                   'logbook_import_save(p_job uuid, p_rows jsonb, p_left_out integer)', 'remove_imported_climbs()'],
        'FAIL: (1b) the nine functions of 0025 are not there exactly once each';
    assert (select count(*) from pg_trigger t
            where t.tgrelid = 'public.ascents'::regclass and t.tgname = 'ascents_pin_imported') = 1,
        'FAIL: (1b) the pin trigger is not on ascents exactly once';
    assert (select c.relkind = 'i' from pg_class c where c.oid = to_regclass('public.catalog_problems_hold_key_idx'))
       and (select c.relkind = 'v' from pg_class c where c.oid = to_regclass('public.logbook_import_most_waited'))
       and (select c.relkind = 'v' from pg_class c where c.oid = to_regclass('public.logbook_import_releasable')),
        'FAIL: (1b) the fingerprint index, the most-waited view or the view of what can be released is missing';
    raise notice 'PASS: (1b) 0025 applied twice leaves its nine functions, its trigger, its index and its two views, once each';
end $$;

-- (1c) The id secret: logbook_import_config.id_secret, which 0025 adds. The ids of imported
-- sends and of waiting climbs are worked out with it, so it must be made once and never made
-- again: under another secret a later import would not know the sends it brought in before, and
-- would add them a second time. Between the two rounds of 0024 + 0025 the runner loaded
-- 0025_logbook_import_save_between_runs.sql, which kept the secret the FIRST application made.
-- The second round ran on top of that and must have left it as it was. It is a random uuid
-- (version 4) the database made itself, it is never empty, and a config row made anew would
-- get one of its own.
do $$
declare
    v_secret uuid;
begin
    assert to_regclass('public._t_rerun_before') is not null,
        'FAIL: (1c) the between-runs file did not run (is 0025_logbook_import_save_between_runs.sql in the chain, '
        'between the two rounds of 0024 + 0025?)';
    select c.id_secret into v_secret from public.logbook_import_config c where c.id;
    assert v_secret is not null,
        'FAIL: (1c) the config row has no id secret';
    assert v_secret = (select b.id_secret from public._t_rerun_before b),
        'FAIL: (1c) applying 0024 and 0025 a second time CHANGED the id secret: every later import would add the sends of the earlier ones again';
    assert v_secret::text ~ '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        'FAIL: (1c) the id secret is not a random (version 4) uuid';
    assert (select a.attnotnull and a.atthasdef and format_type(a.atttypid, a.atttypmod) = 'uuid'
            from pg_attribute a
            where a.attrelid = 'public.logbook_import_config'::regclass and a.attname = 'id_secret' and not a.attisdropped),
        'FAIL: (1c) logbook_import_config.id_secret is not a uuid column that is never empty and has a default';
    assert (select pg_get_expr(d.adbin, d.adrelid) = 'gen_random_uuid()'
            from pg_attrdef d join pg_attribute a on a.attrelid = d.adrelid and a.attnum = d.adnum
            where d.adrelid = 'public.logbook_import_config'::regclass and a.attname = 'id_secret'),
        'FAIL: (1c) the default of id_secret is not gen_random_uuid(): the secret must be one the database makes, never one written down';
    assert (select count(*) from public.logbook_import_config) = 1,
        'FAIL: (1c) there is not exactly one config row';
    raise notice 'PASS: (1c) the config row has an id secret, a random uuid the database made; applying both files a second time left it exactly as the first application made it';
end $$;

-- (1d) The second round ran on a database in use. The between-runs file had saved one import
-- before it (a send, a tries row, a climb that waits, beside a send the person logged by
-- hand) and kept a picture. After the second round every row is as it was: the config row,
-- the climbs with their marks (none was written again), the waiting climb, the request row.
-- And a save of the same climbs now, through the functions the second round made, knows the
-- rows of the save before it: nothing is added and nothing is written.
do $$
declare
    v_now    jsonb;
    v_got    jsonb;
    v_climbs jsonb;
    v_which  text;
begin
    select jsonb_build_object(
               -- (0028's columns, on the chain that ends in it, came after the picture)
               'config',  to_jsonb(c) - array['open_to_all', 'daily_limit', 'full_ping_at', 'row_code', 'row_user'],
               'ascents', (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text) order by a.id)
                           from public.ascents a),
               'waiting', (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id)
                           from public.logbook_import_waiting w),
               'jobs',    (select jsonb_agg(to_jsonb(j) order by j.id) from public.logbook_import_jobs j))
    into v_now
    from public.logbook_import_config c where c.id;
    foreach v_which in array array['config', 'ascents', 'waiting', 'jobs'] loop
        assert v_now -> v_which = (select b.picture -> v_which from public._t_rerun_before b),
            format('FAIL: (1d) applying 0024 and 0025 a second time, on a database in use, changed the %s', v_which);
    end loop;
    assert jsonb_array_length(v_now -> 'ascents') = 3 and jsonb_array_length(v_now -> 'waiting') = 1,
        'FAIL: (1d) the between-runs file did not leave the three climbs and the waiting climb this block compares';
    assert (select count(*) filter (where a.imported) = 2 and count(*) filter (where not a.imported) = 1
            from public.ascents a where a.user_id = '0f000000-0000-4000-8000-000000000001'),
        'FAIL: (1d) the second round changed the mark on a climb';

    insert into public.logbook_import_jobs (id, user_id, status, stage, claimed_at, heartbeat_at)
    values ('0f000000-0000-4000-8000-0000000000a2', '0f000000-0000-4000-8000-000000000001', 'running', 'saving', now(), now());
    select r.climbs into v_climbs from public._t_rerun_climbs r;
    perform set_config('test.uid', '0f000000-0000-4000-8000-000000000002', true);
    set local role authenticated;
    v_got := public.logbook_import_save('0f000000-0000-4000-8000-0000000000a2', v_climbs, 0);
    reset role;
    perform set_config('test.uid', '', true);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 3, "waiting": 1, "left_out": 0}'::jsonb,
        'FAIL: (1d) after the second round a save of the same climbs did not know the rows of the save before it: ' || v_got::text;
    assert (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text) order by a.id) from public.ascents a)
           = v_now -> 'ascents'
       and (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id) from public.logbook_import_waiting w)
           = v_now -> 'waiting',
        'FAIL: (1d) after the second round a save of the same climbs wrote a climb or a waiting climb';
    raise notice 'PASS: (1d) applying 0024 and 0025 a second time, on a database that holds a saved import, changed no row; a save of the same climbs afterwards adds nothing and writes nothing';
end $$;

-- That database is cleared the way an account goes, and the config row is put back.
delete from auth.users where id in ('0f000000-0000-4000-8000-000000000001', '0f000000-0000-4000-8000-000000000002');
delete from public.catalog_problems where source_catalog_id like 'rerun-problem-%';
update public.logbook_import_config set service_user_id = null where id;
delete from realtime.messages;
drop table public._t_rerun_before;
drop table public._t_rerun_climbs;
do $$
begin
    assert (select count(*) from public.ascents) = 0 and (select count(*) from public.logbook_import_waiting) = 0
       and (select count(*) from public.logbook_import_jobs) = 0,
        'FAIL: (1d) rows of the between-runs file outlived their accounts';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- Helpers for the scenarios. Test-only, made here as the superuser, who is also the owner of
-- every table: the role that applies the migrations, as on the hosted project.

-- An account.
create function public._t_person() returns uuid
    language plpgsql
as $f$
declare v_id uuid := gen_random_uuid();
begin
    insert into auth.users (id) values (v_id);
    return v_id;
end $f$;

-- A climb, written by whoever calls this. Below that is always the table owner, who may write
-- the mark. Every climb is on a problem of its own, so two unsent ones never meet on 0002's
-- unique index.
create function public._t_climb(
    p_uid      uuid,
    p_sent     boolean default true,
    p_imported boolean default false,
    p_deleted  boolean default false,
    p_tries    int     default 1,
    p_board    int     default 7
) returns uuid
    language plpgsql
as $f$
declare v_id uuid := gen_random_uuid();
begin
    insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, problem_grade,
                                voted_grade, tries, stars, comment, sent, board_layout_id, deleted, imported)
    values (v_id, p_uid, now(), 'problem-' || v_id::text, 'A problem', '6B+', '6B+', p_tries, 3,
            'as it was', p_sent, p_board, p_deleted, p_imported);
    return v_id;
end $f$;

-- The mark of a climb, as the table owner sees it.
create function public._t_marked(p_id uuid) returns boolean
    language sql
as $f$ select a.imported from public.ascents a where a.id = p_id $f$;

-- _t_as(account, statement): runs one statement as that signed-in account (role
-- `authenticated`) and answers how many rows it touched.
create function public._t_as(p_uid uuid, p_sql text) returns bigint
    language plpgsql
as $f$
declare v_rows bigint;
begin
    perform set_config('test.uid', coalesce(p_uid::text, ''), true);
    set local role authenticated;
    execute p_sql;
    get diagnostics v_rows = row_count;
    reset role;
    perform set_config('test.uid', '', true);
    return v_rows;
end $f$;

-- A climb as the app sends it in an upsert: every column but the two the app never sends, the
-- mark and updated_at.
create function public._t_payload(p_id uuid) returns jsonb
    language sql
as $f$ select to_jsonb(a) - 'imported' - 'updated_at' from public.ascents a where a.id = p_id $f$;

-- _t_upsert(account, row): the statement the API runs for an upsert on id. The row's keys are
-- the columns it inserts, and on a conflict exactly those columns are overwritten.
create function public._t_upsert(p_uid uuid, p_row jsonb) returns bigint
    language plpgsql
as $f$
declare
    v_columns text;
    v_set     text;
begin
    select string_agg(format('%I', k), ', ' order by k),
           string_agg(format('%I = excluded.%I', k, k), ', ' order by k)
    into v_columns, v_set
    from jsonb_object_keys(p_row) as k;
    return public._t_as(p_uid, format(
        'insert into public.ascents (%s) select %s from jsonb_populate_record(null::public.ascents, %L::jsonb) '
        'on conflict (id) do update set %s',
        v_columns, v_columns, p_row, v_set));
end $f$;

-- What the save and the removal are: SECURITY DEFINER, made by the role that applied the
-- migration. It runs one statement. And the same function without SECURITY DEFINER.
create function public._t_run_as_owner(p_sql text) returns void
    language plpgsql
    security definer
    set search_path = ''
as $f$ begin execute p_sql; end $f$;

create function public._t_run_as_caller(p_sql text) returns void
    language plpgsql
    set search_path = ''
as $f$ begin execute p_sql; end $f$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (M) The mark on imported climbs: ascents.imported, and the trigger that keeps it.

-- (M0) The trigger is there, once, and the way it has to be: BEFORE a row is inserted or
-- updated. Its function runs with the rights of whoever writes the row (that is how it tells a
-- person's write from the table owner's), and no client role holds EXECUTE on it. 0002's
-- trigger and 0012's are still beside it.
do $$
begin
    assert (select array_agg(t.tgname::text order by t.tgname) from pg_trigger t
            where t.tgrelid = 'public.ascents'::regclass and not t.tgisinternal)
           = array['ascents_emit_activity', 'ascents_pin_imported', 'ascents_set_updated_at'],
        'FAIL: (M0) the triggers on ascents are not exactly 0002''s, 0012''s and the pin: '
        || coalesce((select string_agg(t.tgname, ', ' order by t.tgname) from pg_trigger t
                     where t.tgrelid = 'public.ascents'::regclass and not t.tgisinternal), '<none>');
    -- tgtype: 1 = for each row, 2 = before, 4 = insert, 16 = update.
    assert (select t.tgtype = 1 + 2 + 4 + 16 and t.tgenabled = 'O'
                   and t.tgfoid = 'public.ascents_pin_imported()'::regprocedure
            from pg_trigger t
            where t.tgrelid = 'public.ascents'::regclass and t.tgname = 'ascents_pin_imported'),
        'FAIL: (M0) ascents_pin_imported is not an enabled BEFORE INSERT OR UPDATE row trigger on its function';
    assert (select not p.prosecdef and p.proconfig = array['search_path=""']
            from pg_proc p where p.oid = 'public.ascents_pin_imported()'::regprocedure),
        'FAIL: (M0) ascents_pin_imported() must run as the caller, with an empty search_path';
    assert not has_function_privilege('anon', 'public.ascents_pin_imported()', 'execute')
       and not has_function_privilege('authenticated', 'public.ascents_pin_imported()', 'execute')
       and not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                       where p.oid = 'public.ascents_pin_imported()'::regprocedure and a.grantee = 0),
        'FAIL: (M0) PUBLIC, anon or authenticated holds EXECUTE on ascents_pin_imported()';
    raise notice 'PASS: (M0) one BEFORE INSERT OR UPDATE row trigger pins the mark; its function runs as the caller and no client role may execute it; 0002''s and 0012''s triggers are still there';
end $$;

-- (M1) A person inserts a climb with the mark set: it is stored without it. Three ways in: one
-- row, several rows at once, and an upsert that finds nothing to update.
do $$
declare
    v_p        uuid := public._t_person();
    v_one      uuid := gen_random_uuid();
    v_two      uuid := gen_random_uuid();
    v_three    uuid := gen_random_uuid();
    v_four     uuid := gen_random_uuid();
    v_returned boolean;
begin
    perform set_config('test.uid', v_p::text, true);
    set local role authenticated;
    insert into public.ascents (id, user_id, date, source_catalog_id, imported)
    values (v_one, v_p, now(), 'm1-one', true)
    returning imported into v_returned;
    reset role;
    perform set_config('test.uid', '', true);
    assert v_returned is false, 'FAIL: (M1) a person''s insert handed a climb back with the mark set';
    assert public._t_marked(v_one) is false, 'FAIL: (M1) a person inserted a climb with the mark set';

    assert public._t_as(v_p, format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, imported)
           values (%L, %L, now(), 'm1-two', true), (%L, %L, now(), 'm1-three', true)$q$,
        v_two, v_p, v_three, v_p)) = 2,
        'FAIL: (M1) an insert of two rows did not store two rows';
    assert public._t_marked(v_two) is false and public._t_marked(v_three) is false,
        'FAIL: (M1) a person inserted several climbs at once with the mark set';

    assert public._t_upsert(v_p, jsonb_build_object('id', v_four, 'user_id', v_p, 'date', now(),
                                                    'source_catalog_id', 'm1-four', 'imported', true)) = 1,
        'FAIL: (M1) an upsert of a new climb did not store it';
    assert public._t_marked(v_four) is false,
        'FAIL: (M1) a person''s upsert stored a new climb with the mark set';
    raise notice 'PASS: (M1) a person''s insert with the mark set is stored without it: one row, several rows, and an upsert that inserts';
end $$;

-- (M2) A person changes the stars of an imported climb of theirs and sends the mark as false
-- along with it: the stars change, the mark stays. And the other way round: a person cannot put
-- the mark on a climb they logged by hand.
do $$
declare
    v_p        uuid := public._t_person();
    v_imported uuid := public._t_climb(v_p, p_imported => true);
    v_own      uuid := public._t_climb(v_p);
begin
    assert public._t_marked(v_imported) and not public._t_marked(v_own),
        'FAIL: (M2) the table owner could not store one marked and one unmarked climb';

    assert public._t_as(v_p, format('update public.ascents set stars = 5, imported = false where id = %L', v_imported)) = 1,
        'FAIL: (M2) a person could not update their own imported climb';
    assert (select a.stars = 5 and a.imported from public.ascents a where a.id = v_imported),
        'FAIL: (M2) a person took the mark off an imported climb while changing its stars (or the stars did not change)';

    assert public._t_as(v_p, format('update public.ascents set imported = true where id = %L', v_own)) = 1,
        'FAIL: (M2) a person could not update their own climb';
    assert public._t_marked(v_own) is false,
        'FAIL: (M2) a person put the mark on a climb of their own with an update';

    -- Every climb of theirs in one statement, each mark turned over.
    assert public._t_as(v_p, 'update public.ascents set imported = not imported') = 2,
        'FAIL: (M2) an update of all the person''s climbs did not touch both';
    assert public._t_marked(v_imported) and not public._t_marked(v_own),
        'FAIL: (M2) an update of every climb at once changed a mark';
    raise notice 'PASS: (M2) a person''s update cannot take the mark off an imported climb or put it on their own; the rest of the update is stored';
end $$;

-- (M3) A person's upsert that does not carry the column leaves the mark as it was, on a marked
-- climb and on an unmarked one. So does an upsert that carries it, and one that updates nothing.
do $$
declare
    v_p        uuid := public._t_person();
    v_imported uuid := public._t_climb(v_p, p_imported => true);
    v_own      uuid := public._t_climb(v_p);
begin
    assert (select array_agg(k order by k) from jsonb_object_keys(public._t_payload(v_own)) k)
           = array['board_layout_id', 'comment', 'date', 'deleted', 'id', 'problem_grade', 'problem_name', 'sent',
                   'source_catalog_id', 'stars', 'tries', 'user_id', 'user_problem_id', 'voted_grade'],
        'FAIL: (M3) the row this test upserts is not the fourteen columns the app sends';

    assert public._t_upsert(v_p, public._t_payload(v_imported) || '{"stars": 4, "comment": "edited"}') = 1
       and public._t_upsert(v_p, public._t_payload(v_own) || '{"stars": 4, "comment": "edited"}') = 1,
        'FAIL: (M3) a person''s upsert onto their own climb did not update it';
    assert (select a.stars = 4 and a.comment = 'edited' and a.imported from public.ascents a where a.id = v_imported),
        'FAIL: (M3) an upsert without the column changed the mark of an imported climb (or did not store the edit)';
    assert (select a.stars = 4 and a.comment = 'edited' and not a.imported from public.ascents a where a.id = v_own),
        'FAIL: (M3) an upsert without the column changed the mark of a hand-logged climb (or did not store the edit)';

    -- The column in the row: false onto a marked climb, true onto an unmarked one.
    perform public._t_upsert(v_p, public._t_payload(v_imported) || '{"stars": 2, "imported": false}');
    perform public._t_upsert(v_p, public._t_payload(v_own) || '{"stars": 2, "imported": true}');
    assert (select a.stars = 2 and a.imported from public.ascents a where a.id = v_imported),
        'FAIL: (M3) an upsert that carried the mark as false took it off an imported climb';
    assert (select a.stars = 2 and not a.imported from public.ascents a where a.id = v_own),
        'FAIL: (M3) an upsert that carried the mark as true put it on a hand-logged climb';

    -- "Insert, and leave a row that is there alone".
    perform public._t_as(v_p, format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, imported)
           values (%L, %L, now(), 'm3', false), (%L, %L, now(), 'm3', true) on conflict (id) do nothing$q$,
        v_imported, v_p, v_own, v_p));
    assert public._t_marked(v_imported) and not public._t_marked(v_own),
        'FAIL: (M3) an insert that skips existing rows changed a mark';
    raise notice 'PASS: (M3) a person''s upsert leaves the mark as it was, whether the row it sends leaves the column out, carries it, or is skipped';
end $$;

-- (M4) The first of the two cases in which a person's write takes the mark off: a deleted climb
-- that still has the mark is brought back. By an upsert, by an update, and by an upsert that
-- tries to keep the mark. A deleted climb that stays deleted keeps it.
do $$
declare
    v_p         uuid := public._t_person();
    v_by_upsert uuid := public._t_climb(v_p, p_imported => true, p_deleted => true);
    v_by_update uuid := public._t_climb(v_p, p_imported => true, p_deleted => true);
    v_insisting uuid := public._t_climb(v_p, p_imported => true, p_deleted => true);
    v_stays     uuid := public._t_climb(v_p, p_imported => true, p_deleted => true);
begin
    perform public._t_upsert(v_p, public._t_payload(v_by_upsert) || '{"deleted": false}');
    assert (select not a.deleted and not a.imported from public.ascents a where a.id = v_by_upsert),
        'FAIL: (M4) a person''s upsert brought a marked deleted climb back and it kept the mark';

    perform public._t_as(v_p, format('update public.ascents set deleted = false where id = %L', v_by_update));
    assert (select not a.deleted and not a.imported from public.ascents a where a.id = v_by_update),
        'FAIL: (M4) a person''s update brought a marked deleted climb back and it kept the mark';

    perform public._t_upsert(v_p, public._t_payload(v_insisting) || '{"deleted": false, "imported": true}');
    assert (select not a.deleted and not a.imported from public.ascents a where a.id = v_insisting),
        'FAIL: (M4) a person brought a marked deleted climb back and kept the mark by sending it';

    perform public._t_as(v_p, format($q$update public.ascents set comment = 'still gone', deleted = true where id = %L$q$, v_stays));
    assert (select a.deleted and a.imported and a.comment = 'still gone' from public.ascents a where a.id = v_stays),
        'FAIL: (M4) a marked deleted climb that stayed deleted lost its mark';
    raise notice 'PASS: (M4) a marked deleted climb a person brings back is stored unmarked (upsert, update, and with the mark sent along); one that stays deleted keeps the mark';
end $$;

-- (M5) The second case: a person changes `tries` or `sent` on an imported climb that is not
-- sent. Raising the tries (the app's upsert on the day's row, and a plain update), lowering
-- them, and turning the row into a send all store it unmarked. Sending the same numbers again
-- changes nothing, and neither do the stars or the comment.
do $$
declare
    v_p              uuid := public._t_person();
    v_raise_upsert   uuid := public._t_climb(v_p, p_sent => false, p_imported => true, p_tries => 3);
    v_raise_update   uuid := public._t_climb(v_p, p_sent => false, p_imported => true, p_tries => 3);
    v_lower          uuid := public._t_climb(v_p, p_sent => false, p_imported => true, p_tries => 3);
    v_send_update    uuid := public._t_climb(v_p, p_sent => false, p_imported => true, p_tries => 3);
    v_send_upsert    uuid := public._t_climb(v_p, p_sent => false, p_imported => true, p_tries => 3);
    v_same_again     uuid := public._t_climb(v_p, p_sent => false, p_imported => true, p_tries => 3);
    v_stars_comment  uuid := public._t_climb(v_p, p_sent => false, p_imported => true, p_tries => 3);
begin
    perform public._t_upsert(v_p, public._t_payload(v_raise_upsert) || '{"tries": 4}');
    assert (select a.tries = 4 and not a.sent and not a.imported from public.ascents a where a.id = v_raise_upsert),
        'FAIL: (M5) a person''s upsert raised the tries of an imported tries row and it kept the mark';

    perform public._t_as(v_p, format('update public.ascents set tries = tries + 1 where id = %L', v_raise_update));
    assert (select a.tries = 4 and not a.imported from public.ascents a where a.id = v_raise_update),
        'FAIL: (M5) a person''s update raised the tries of an imported tries row and it kept the mark';

    perform public._t_as(v_p, format('update public.ascents set tries = 1 where id = %L', v_lower));
    assert (select a.tries = 1 and not a.imported from public.ascents a where a.id = v_lower),
        'FAIL: (M5) a person lowered the tries of an imported tries row and it kept the mark';

    perform public._t_as(v_p, format('update public.ascents set sent = true where id = %L', v_send_update));
    assert (select a.sent and a.tries = 3 and not a.imported from public.ascents a where a.id = v_send_update),
        'FAIL: (M5) a person''s update turned an imported tries row into a send and it kept the mark';

    perform public._t_upsert(v_p, public._t_payload(v_send_upsert) || '{"sent": true}');
    assert (select a.sent and a.tries = 3 and not a.imported from public.ascents a where a.id = v_send_upsert),
        'FAIL: (M5) a person''s upsert turned an imported tries row into a send and it kept the mark';

    perform public._t_upsert(v_p, public._t_payload(v_same_again));
    perform public._t_as(v_p, format('update public.ascents set tries = 3, sent = false where id = %L', v_same_again));
    assert (select a.tries = 3 and not a.sent and a.imported from public.ascents a where a.id = v_same_again),
        'FAIL: (M5) writing the same tries and sent again took the mark off an imported tries row';

    perform public._t_as(v_p, format($q$update public.ascents set stars = 1, comment = 'hard' where id = %L$q$, v_stars_comment));
    assert (select a.stars = 1 and a.comment = 'hard' and a.imported from public.ascents a where a.id = v_stars_comment),
        'FAIL: (M5) changing the stars and the comment of an imported tries row took its mark off';
    raise notice 'PASS: (M5) a person who changes tries or sent on an imported tries row (more tries, fewer, a send; by upsert or update) gets it stored unmarked; the same numbers again, stars and a comment leave the mark';
end $$;

-- (M6) A person changes the stars, the comment, the date, the grade vote or the tries of an
-- imported SEND, or deletes it: the mark stays. A send they turn back into a tries row keeps it
-- too: the second case is about a row that was not sent before the write.
do $$
declare
    v_p       uuid := public._t_person();
    v_update  uuid := public._t_climb(v_p, p_imported => true);
    v_upsert  uuid := public._t_climb(v_p, p_imported => true);
    v_deleted uuid := public._t_climb(v_p, p_imported => true);
    v_unsent  uuid := public._t_climb(v_p, p_imported => true);
begin
    perform public._t_as(v_p, format(
        $q$update public.ascents set stars = 5, comment = 'what a line', date = now() - interval '2 days',
                                     voted_grade = '7A', tries = 9 where id = %L$q$, v_update));
    assert (select a.stars = 5 and a.comment = 'what a line' and a.voted_grade = '7A' and a.tries = 9
                   and a.date < now() - interval '1 day' and a.sent and a.imported
            from public.ascents a where a.id = v_update),
        'FAIL: (M6) a person''s edit of an imported send took its mark off (or was not stored)';

    perform public._t_upsert(v_p, public._t_payload(v_upsert) || '{"stars": 1, "comment": "soft", "tries": 2}');
    assert (select a.stars = 1 and a.comment = 'soft' and a.tries = 2 and a.sent and a.imported
            from public.ascents a where a.id = v_upsert),
        'FAIL: (M6) a person''s upsert onto an imported send took its mark off (or was not stored)';

    perform public._t_as(v_p, format('update public.ascents set deleted = true where id = %L', v_deleted));
    assert (select a.deleted and a.imported from public.ascents a where a.id = v_deleted),
        'FAIL: (M6) a person deleted an imported send and it lost its mark';

    perform public._t_as(v_p, format('update public.ascents set sent = false where id = %L', v_unsent));
    assert (select not a.sent and a.imported from public.ascents a where a.id = v_unsent),
        'FAIL: (M6) a person turned an imported send into a tries row and it lost its mark';
    raise notice 'PASS: (M6) a person''s edit of an imported send (stars, comment, date, grade vote, tries), deleting it, and turning it into a tries row all keep the mark';
end $$;

-- (M7) The logbook reads as before: a person selects every column of their own climbs, the
-- mark among them, and still sees and changes nobody else's.
do $$
declare
    v_p        uuid := public._t_person();
    v_other    uuid := public._t_person();
    v_imported uuid := public._t_climb(v_p, p_imported => true);
    v_own      uuid := public._t_climb(v_p);
    v_rows     jsonb;
begin
    perform set_config('test.uid', v_p::text, true);
    set local role authenticated;
    select jsonb_object_agg(r.id, to_jsonb(r)) into v_rows from (select * from public.ascents) r;
    reset role;
    perform set_config('test.uid', '', true);
    assert (select count(*) from jsonb_object_keys(v_rows)) = 2,
        'FAIL: (M7) select * as the person did not return exactly their two climbs';
    assert v_rows -> v_imported::text -> 'imported' = 'true'::jsonb
       and v_rows -> v_own::text -> 'imported' = 'false'::jsonb,
        'FAIL: (M7) select * as the person does not return the mark as it is stored';

    assert public._t_as(v_p, 'select 1 from public.ascents') = 2
       and public._t_as(v_other, 'select 1 from public.ascents') = 0,
        'FAIL: (M7) a person does not see exactly their own climbs';
    assert public._t_as(v_other, format('update public.ascents set stars = 1, imported = false where id = %L', v_imported)) = 0,
        'FAIL: (M7) a person updated another person''s climb';
    assert (select a.stars = 3 and a.imported from public.ascents a where a.id = v_imported),
        'FAIL: (M7) another person''s update changed the climb';
    raise notice 'PASS: (M7) select * as the person works and returns the mark; another person still reads and changes nothing of it';
end $$;

-- (M8) Every combination, by update and by upsert: a marked or unmarked climb, sent or not,
-- deleted or not, written by its person so that it ends up deleted or not, with one of five
-- changes (nothing, tries, sent, stars, comment), and with the mark left out, sent as true or
-- sent as false. The mark afterwards follows from two things only:
--   it was there before, and
--   the write did not bring a deleted climb back, and did not change tries or sent on a climb
--   that was not sent.
-- What the person sends for the mark never matters.
do $$
declare
    v_p           uuid := public._t_person();
    v_id          uuid;
    v_old_marked  boolean;
    v_old_sent    boolean;
    v_old_deleted boolean;
    v_new_deleted boolean;
    v_change      text;
    v_sends       text;
    v_how         text;
    v_patch       jsonb;
    v_set         text;
    v_expected    boolean;
    v_row         public.ascents;
    v_count       int := 0;
begin
    foreach v_old_marked in array array[true, false] loop
    foreach v_old_sent in array array[true, false] loop
    foreach v_old_deleted in array array[true, false] loop
    foreach v_new_deleted in array array[true, false] loop
    foreach v_change in array array['nothing', 'tries', 'sent', 'stars', 'comment'] loop
    foreach v_sends in array array['left out', 'true', 'false'] loop
    foreach v_how in array array['update', 'upsert'] loop
        v_id := public._t_climb(v_p, v_old_sent, v_old_marked, v_old_deleted, 2);
        v_patch := jsonb_build_object('deleted', v_new_deleted)
            || case v_change
                   when 'tries'   then '{"tries": 5}'::jsonb
                   when 'sent'    then jsonb_build_object('sent', not v_old_sent)
                   when 'stars'   then '{"stars": 1}'::jsonb
                   when 'comment' then '{"comment": "changed"}'::jsonb
                   else '{}'::jsonb
               end
            || case v_sends
                   when 'left out' then '{}'::jsonb
                   else jsonb_build_object('imported', v_sends = 'true')
               end;
        if v_how = 'update' then
            select string_agg(format('%I = %L', e.key, e.value #>> '{}'), ', ') into v_set from jsonb_each(v_patch) e;
            assert public._t_as(v_p, format('update public.ascents set %s where id = %L', v_set, v_id)) = 1,
                'FAIL: (M8) the person''s update did not touch their climb';
        else
            assert public._t_upsert(v_p, public._t_payload(v_id) || v_patch) = 1,
                'FAIL: (M8) the person''s upsert did not touch their climb';
        end if;

        v_expected := v_old_marked
                      and not (v_old_deleted and not v_new_deleted)
                      and not (not v_old_sent and v_change in ('tries', 'sent'));
        select a.* into v_row from public.ascents a where a.id = v_id;
        assert v_row.imported = v_expected,
            format('FAIL: (M8) %s of a climb that was %s, %s and %s, written as %s with %s changed and the mark %s: the mark is %s, expected %s',
                   v_how,
                   case when v_old_marked then 'marked' else 'unmarked' end,
                   case when v_old_sent then 'sent' else 'not sent' end,
                   case when v_old_deleted then 'deleted' else 'not deleted' end,
                   case when v_new_deleted then 'deleted' else 'not deleted' end,
                   v_change, v_sends, v_row.imported, v_expected);
        -- The rest of the write was stored as sent.
        assert v_row.deleted = v_new_deleted
           and v_row.tries = case when v_change = 'tries' then 5 else 2 end
           and v_row.sent = case when v_change = 'sent' then not v_old_sent else v_old_sent end
           and v_row.stars = case when v_change = 'stars' then 1 else 3 end
           and v_row.comment = case when v_change = 'comment' then 'changed' else 'as it was' end,
            format('FAIL: (M8) %s with %s changed was not stored as sent', v_how, v_change);
        v_count := v_count + 1;
    end loop; end loop; end loop; end loop; end loop; end loop; end loop;
    assert v_count = 480, 'FAIL: (M8) the combinations are not the 480 meant: ' || v_count;
    raise notice 'PASS: (M8) all 480 combinations of a person''s update or upsert: the mark is never set, and comes off only when a deleted marked climb is brought back or tries or sent change on a marked climb that was not sent';
end $$;

-- (M9) The table owner's own writes are not pinned: that is what the import's functions
-- write as. The owner sets the mark and takes it off, and neither of the two cases applies to
-- the owner: a marked deleted climb the owner brings back keeps its mark, and so does a marked
-- tries row whose tries the owner raises.
do $$
declare
    v_p        uuid := public._t_person();
    v_set      uuid := public._t_climb(v_p);
    v_clear    uuid := public._t_climb(v_p, p_imported => true);
    v_back     uuid := public._t_climb(v_p, p_imported => true, p_deleted => true);
    v_tries    uuid := public._t_climb(v_p, p_sent => false, p_imported => true, p_tries => 3);
    v_inserted uuid := gen_random_uuid();
begin
    insert into public.ascents (id, user_id, date, source_catalog_id, imported)
    values (v_inserted, v_p, now(), 'm9', true);
    update public.ascents set imported = true where id = v_set;
    update public.ascents set imported = false where id = v_clear;
    update public.ascents set deleted = false where id = v_back;
    update public.ascents set tries = 5 where id = v_tries;
    assert public._t_marked(v_inserted), 'FAIL: (M9) the table owner''s insert could not set the mark';
    assert public._t_marked(v_set), 'FAIL: (M9) the table owner''s update could not set the mark';
    assert public._t_marked(v_clear) is false, 'FAIL: (M9) the table owner''s update could not take the mark off';
    assert (select not a.deleted and a.imported from public.ascents a where a.id = v_back),
        'FAIL: (M9) the table owner brought a marked deleted climb back and it lost its mark';
    assert (select a.tries = 5 and a.imported from public.ascents a where a.id = v_tries),
        'FAIL: (M9) the table owner raised the tries of a marked tries row and it lost its mark';
    raise notice 'PASS: (M9) the table owner writes the mark freely, and the two cases that take it off do not apply to the owner''s writes';
end $$;

-- (M10) Inside a SECURITY DEFINER function made by the role that applied the migration, the
-- write is the owner's, whoever called the function: the mark can be set and taken off there.
-- That is how the import's functions write it. The same statements through a function
-- WITHOUT security definer are the person's own writes, and pinned.
do $$
declare
    v_p     uuid := public._t_person();
    v_set   uuid := public._t_climb(v_p);
    v_clear uuid := public._t_climb(v_p, p_imported => true);
    v_new   uuid := gen_random_uuid();
begin
    perform public._t_as(v_p, format('select public._t_run_as_caller(%L)',
        format('update public.ascents set imported = true where id = %L', v_set)));
    perform public._t_as(v_p, format('select public._t_run_as_caller(%L)',
        format('update public.ascents set imported = false where id = %L', v_clear)));
    assert public._t_marked(v_set) is false and public._t_marked(v_clear),
        'FAIL: (M10) a person changed the mark through a function that runs with their own rights';

    perform public._t_as(v_p, format('select public._t_run_as_owner(%L)',
        format('update public.ascents set imported = true where id = %L', v_set)));
    perform public._t_as(v_p, format('select public._t_run_as_owner(%L)',
        format('update public.ascents set imported = false where id = %L', v_clear)));
    perform public._t_as(v_p, format('select public._t_run_as_owner(%L)',
        format($q$insert into public.ascents (id, user_id, date, source_catalog_id, imported)
                  values (%L, %L, now(), 'm10', true)$q$, v_new, v_p)));
    assert public._t_marked(v_set) and public._t_marked(v_clear) is false and public._t_marked(v_new),
        'FAIL: (M10) a SECURITY DEFINER function of the table owner, called by a signed-in person, could not write the mark';
    raise notice 'PASS: (M10) a SECURITY DEFINER function of the table owner writes the mark when a signed-in person calls it; the same statements with the caller''s own rights are pinned';
end $$;

-- (M11) The other client role. anon has no policy on ascents, so its writes are refused before
-- the trigger matters, as they always were. With a policy that lets it write (test-only, gone
-- again below) the pin is what is left, and it holds for anon as for a signed-in person.
do $$
declare
    v_p   uuid := public._t_person();
    v_own uuid := public._t_climb(v_p);
    v_new uuid := gen_random_uuid();
begin
    set local role anon;
    begin
        insert into public.ascents (id, user_id, date, source_catalog_id, imported)
        values (v_new, v_p, now(), 'm11', true);
        raise exception 'FAIL: (M11) anon inserted a climb';
    exception when insufficient_privilege then null;
    end;
    reset role;

    create policy "_t anon writes" on public.ascents for all to anon using (true) with check (true);
    set local role anon;
    insert into public.ascents (id, user_id, date, source_catalog_id, imported)
    values (v_new, v_p, now(), 'm11', true);
    update public.ascents set imported = true where id = v_own;
    reset role;
    drop policy "_t anon writes" on public.ascents;
    assert public._t_marked(v_new) is false, 'FAIL: (M11) a write as anon stored a new climb with the mark set';
    assert public._t_marked(v_own) is false, 'FAIL: (M11) a write as anon put the mark on a climb';
    raise notice 'PASS: (M11) anon is refused by row level security as before, and where a policy let it write, the mark is pinned for anon too';
end $$;

-- (M12) The pin changes the mark and nothing else. 0002's trigger still stamps updated_at on a
-- person's update, and the row a person inserts is stored as they sent it. (The climb is made
-- in a statement of its own: updated_at is the time its transaction began, so it can only be
-- seen to move from one transaction to the next.)
create table public._t_m12 as
    select p.id as person, public._t_climb(p.id, p_imported => true) as climb
    from (select public._t_person() as id) p;
do $$
declare
    v_p      uuid := (select person from public._t_m12);
    v_id     uuid := (select climb from public._t_m12);
    v_new    uuid := gen_random_uuid();
    v_before timestamptz;
    v_sent   jsonb;
begin
    select a.updated_at into v_before from public.ascents a where a.id = v_id;
    assert v_before < now(), 'FAIL: (M12) the climb was not made in an earlier transaction';
    perform public._t_as(v_p, format('update public.ascents set stars = 4 where id = %L', v_id));
    assert (select a.updated_at = now() and a.updated_at > v_before from public.ascents a where a.id = v_id),
        'FAIL: (M12) a person''s update no longer moves updated_at';

    v_sent := jsonb_build_object(
        'id', v_new, 'user_id', v_p, 'date', '2026-11-30T18:45:00+00:00', 'source_catalog_id', 'm12',
        'user_problem_id', null, 'problem_name', 'Name as sent', 'problem_grade', '7A', 'voted_grade', '7A+',
        'tries', 4, 'stars', 2, 'comment', 'as sent', 'sent', false, 'board_layout_id', 5, 'deleted', false);
    perform public._t_upsert(v_p, v_sent);
    assert (public._t_payload(v_new) - 'date') = (v_sent - 'date')
       and (select a.date = '2026-11-30T18:45:00+00:00'::timestamptz from public.ascents a where a.id = v_new),
        'FAIL: (M12) a climb a person inserted is not stored as they sent it: ' || public._t_payload(v_new)::text;
    raise notice 'PASS: (M12) the pin touches the mark only: updated_at still moves on a person''s update, and a row is stored as the person sent it';
end $$;
drop table public._t_m12;

-- (M13) THE NAMED SAFETY PROPERTY: a person cannot set the mark, with or without the quiet
-- setting. The quiet setting (see Q) is one a signed-in session could set for itself, so the
-- pin must not look at it. Here the person sets it in the same transaction, to the one value
-- that counts, and then tries every way in: an insert, an update, an upsert onto their own
-- climb, and taking the mark off an imported send.
do $$
declare
    v_p        uuid := public._t_person();
    v_quiet    boolean;
    v_own      uuid;
    v_upserted uuid;
    v_imported uuid;
    v_new      uuid;
begin
    foreach v_quiet in array array[false, true] loop
        v_own      := public._t_climb(v_p);
        v_upserted := public._t_climb(v_p);
        v_imported := public._t_climb(v_p, p_imported => true);
        v_new      := gen_random_uuid();

        perform set_config('test.uid', v_p::text, true);
        set local role authenticated;
        if v_quiet then
            perform set_config('logbook_import.quiet', pg_current_xact_id()::text, true);
        end if;
        insert into public.ascents (id, user_id, date, source_catalog_id, imported)
        values (v_new, v_p, now(), 'm13-' || v_new::text, true);
        update public.ascents set imported = true where id = v_own;
        insert into public.ascents (id, user_id, date, source_catalog_id, imported)
        values (v_upserted, v_p, now(), 'm13-' || v_upserted::text, true)
        on conflict (id) do update set imported = excluded.imported, stars = 5;
        update public.ascents set stars = 5, imported = false where id = v_imported;
        reset role;
        perform set_config('logbook_import.quiet', '', true);
        perform set_config('test.uid', '', true);

        assert public._t_marked(v_new) is false,
            format('FAIL: (M13) a person inserted a marked climb (quiet setting %s)', v_quiet);
        assert public._t_marked(v_own) is false,
            format('FAIL: (M13) a person marked their own climb with an update (quiet setting %s)', v_quiet);
        assert (select a.stars = 5 and not a.imported from public.ascents a where a.id = v_upserted),
            format('FAIL: (M13) a person marked their own climb with an upsert (quiet setting %s)', v_quiet);
        assert (select a.stars = 5 and a.imported from public.ascents a where a.id = v_imported),
            format('FAIL: (M13) a person took the mark off an imported send (quiet setting %s)', v_quiet);
    end loop;
    raise notice 'PASS: (M13) NAMED SAFETY PROPERTY: a person cannot set the mark, with or without the quiet setting (insert, update, upsert), and cannot take it off an imported send either way';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (Q) The session nudge and the quiet flag.
--
-- 0012's trigger sends one content-free broadcast per written climb to each live session its
-- person is in, on the climb's board. This file replaces the function behind that trigger with
-- the same function plus one early return: nothing is sent while the setting
-- `logbook_import.quiet` holds the id of the transaction that is writing.
-- public.logbook_import_quiet_nudges() sets it. (0012's own suite runs again on the replaced
-- function in the case 0012_session_realtime_rls_after_logbook_import_save.)

-- A live session on one board. Its owner is seated in it by 0007's trigger.
create function public._t_session(p_owner uuid, p_board int default 7) returns uuid
    language plpgsql
as $f$
declare v_id uuid := gen_random_uuid();
begin
    insert into public.sessions (id, owner_id, name, board_layout_id, expires_at)
    values (v_id, p_owner, 'live', p_board, now() + interval '1 hour');
    return v_id;
end $f$;

-- The broadcasts recorded since the last call (the realtime stub keeps every one), as a list of
-- whole rows in the order they were sent. Reading them forgets them.
create function public._t_nudges() returns jsonb
    language plpgsql
as $f$
declare v jsonb;
begin
    select coalesce(jsonb_agg(jsonb_build_object('topic', m.topic, 'event', m.event, 'payload', m.payload,
                                                 'private', m.private, 'extension', m.extension) order by m.id),
                    '[]'::jsonb)
    into v from realtime.messages m;
    delete from realtime.messages;
    return v;
end $f$;

-- The one broadcast a write by this person must record in this session: what 0012 sends.
create function public._t_one_nudge(p_person uuid, p_session uuid) returns jsonb
    language sql
as $f$
    select jsonb_build_array(jsonb_build_object(
        'topic', 'session:' || p_session::text, 'event', 'ascents-changed',
        'payload', jsonb_build_object('author', p_person), 'private', true, 'extension', 'broadcast'))
$f$;

-- What the import's own functions do: a SECURITY DEFINER function, made by the role that
-- applied the migration and called by a signed-in account, writes many marked climbs for a
-- person on one board, quietly or not, and then sends the board's one nudge itself.
create function public._t_bulk(p_person uuid, p_count int, p_board int, p_quiet boolean) returns void
    language plpgsql
    security definer
    set search_path = ''
as $f$
begin
    if p_quiet then
        perform public.logbook_import_quiet_nudges();
    end if;
    insert into public.ascents (id, user_id, date, source_catalog_id, board_layout_id, imported)
    select gen_random_uuid(), p_person, now(), 'bulk-' || gen_random_uuid()::text, p_board, true
    from generate_series(1, p_count);
    perform public.emit_ascent_activity(p_person, p_board);
end $f$;

-- (Q0) What is there: the replaced function is still SECURITY DEFINER with an empty
-- search_path (replacing a function resets what is not written out again), 0012's trigger is
-- still an AFTER INSERT OR UPDATE row trigger on it, and the helper that sets the flag is
-- closed to every client role.
do $$
begin
    assert (select p.prosecdef and p.proconfig = array['search_path=""']
            from pg_proc p where p.oid = 'public.ascents_emit_activity()'::regprocedure),
        'FAIL: (Q0) ascents_emit_activity() is no longer SECURITY DEFINER with an empty search_path';
    -- tgtype: 1 = for each row, 4 = insert, 16 = update, and no 2 (before): an AFTER trigger.
    assert (select t.tgtype = 1 + 4 + 16 and t.tgenabled = 'O'
                   and t.tgfoid = 'public.ascents_emit_activity()'::regprocedure
            from pg_trigger t
            where t.tgrelid = 'public.ascents'::regclass and t.tgname = 'ascents_emit_activity'),
        'FAIL: (Q0) 0012''s trigger is no longer an enabled AFTER INSERT OR UPDATE row trigger on its function';
    assert to_regprocedure('public.logbook_import_quiet_nudges()') is not null,
        'FAIL: (Q0) there is no public.logbook_import_quiet_nudges()';
    assert (select not p.prosecdef and p.proconfig = array['search_path=""']
            from pg_proc p where p.oid = 'public.logbook_import_quiet_nudges()'::regprocedure),
        'FAIL: (Q0) logbook_import_quiet_nudges() must run as its caller, with an empty search_path';
    assert not has_function_privilege('anon', 'public.logbook_import_quiet_nudges()', 'execute')
       and not has_function_privilege('authenticated', 'public.logbook_import_quiet_nudges()', 'execute')
       and not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                       where p.oid = 'public.logbook_import_quiet_nudges()'::regprocedure and a.grantee = 0),
        'FAIL: (Q0) PUBLIC, anon or authenticated holds EXECUTE on logbook_import_quiet_nudges()';
    raise notice 'PASS: (Q0) the replaced nudge function is still SECURITY DEFINER with an empty search_path behind 0012''s AFTER trigger; the helper that sets the flag is closed to client roles';
end $$;

-- (Q1) THE NAMED SAFETY PROPERTY: a hand-logged insert and a hand edit still nudge a live
-- session exactly as before. A person in one live session on board 7 writes through the API
-- role, and each write records exactly one broadcast: on that session's topic, the event
-- 'ascents-changed', nothing in it but who wrote, private. A climb logged by hand, an edit of
-- it, an edit of an IMPORTED climb, the app's upsert (new, and onto a row that is there), and
-- a delete. A climb on a board the session is not on records nothing, as before.
do $$
declare
    v_p        uuid := public._t_person();
    v_s        uuid := public._t_session(v_p, 7);
    v_imported uuid := public._t_climb(v_p, p_imported => true);
    v_hand     uuid := gen_random_uuid();
    v_tries    uuid := gen_random_uuid();
    v_expected jsonb := public._t_one_nudge(v_p, v_s);
    v_got      jsonb;
begin
    perform public._t_nudges();   -- forget what the setup recorded

    perform public._t_as(v_p, format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, sent, board_layout_id)
           values (%L, %L, now(), 'q1-hand', true, 7)$q$, v_hand, v_p));
    v_got := public._t_nudges();
    assert v_got = v_expected, 'FAIL: (Q1) a hand-logged insert did not record exactly the one broadcast 0012 sends: ' || v_got::text;

    perform public._t_as(v_p, format($q$update public.ascents set stars = 4, comment = 'again' where id = %L$q$, v_hand));
    v_got := public._t_nudges();
    assert v_got = v_expected, 'FAIL: (Q1) a hand edit did not record exactly one broadcast: ' || v_got::text;

    perform public._t_as(v_p, format('update public.ascents set stars = 5 where id = %L', v_imported));
    v_got := public._t_nudges();
    assert v_got = v_expected, 'FAIL: (Q1) a hand edit of an imported climb did not record exactly one broadcast: ' || v_got::text;
    assert public._t_marked(v_imported), 'FAIL: (Q1) the edited imported climb lost its mark';

    perform public._t_upsert(v_p, jsonb_build_object(
        'id', v_tries, 'user_id', v_p, 'date', now(), 'source_catalog_id', 'q1-tries',
        'tries', 1, 'sent', false, 'board_layout_id', 7, 'deleted', false));
    v_got := public._t_nudges();
    assert v_got = v_expected, 'FAIL: (Q1) the app''s upsert of a new tries row did not record exactly one broadcast: ' || v_got::text;

    perform public._t_upsert(v_p, public._t_payload(v_tries) || '{"tries": 2}');
    v_got := public._t_nudges();
    assert v_got = v_expected, 'FAIL: (Q1) the app''s upsert onto a row that is there did not record exactly one broadcast: ' || v_got::text;

    perform public._t_as(v_p, format('update public.ascents set deleted = true where id = %L', v_hand));
    v_got := public._t_nudges();
    assert v_got = v_expected, 'FAIL: (Q1) a delete did not record exactly one broadcast: ' || v_got::text;

    perform public._t_as(v_p, format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, board_layout_id)
           values (gen_random_uuid(), %L, now(), 'q1-other-board', 5)$q$, v_p));
    v_got := public._t_nudges();
    assert v_got = '[]'::jsonb, 'FAIL: (Q1) a climb on another board nudged the session: ' || v_got::text;
    raise notice 'PASS: (Q1) NAMED SAFETY PROPERTY: a hand-logged insert and a hand edit still nudge a live session exactly as before (also an edit of an imported climb, the app''s upsert and a delete): one broadcast each, with 0012''s topic, event and payload';
end $$;

-- (Q2) The flag. 50 climbs written by the table owner record 50 broadcasts. The same 50 in a
-- transaction that has set the flag record none, and neither do 50 updates. The setting is
-- still there after the helper has returned. And the nudge the import sends itself, by calling
-- 0012's emit_ascent_activity() once, goes out while the flag is set.
do $$
declare
    v_p uuid := public._t_person();
    v_s uuid := public._t_session(v_p, 7);
    v_n int;
begin
    perform public._t_nudges();
    perform public._t_climb(v_p) from generate_series(1, 50);
    v_n := jsonb_array_length(public._t_nudges());
    assert v_n = 50, 'FAIL: (Q2) 50 inserts without the flag recorded ' || v_n || ' broadcasts, not 50';

    perform public.logbook_import_quiet_nudges();
    assert current_setting('logbook_import.quiet', true) = pg_current_xact_id()::text,
        'FAIL: (Q2) the helper did not leave the setting at this transaction''s id: '
        || coalesce(current_setting('logbook_import.quiet', true), '<null>');
    perform public._t_climb(v_p) from generate_series(1, 50);
    v_n := jsonb_array_length(public._t_nudges());
    assert v_n = 0, 'FAIL: (Q2) 50 inserts with the flag set recorded ' || v_n || ' broadcasts';

    update public.ascents set stars = 1 where user_id = v_p;
    v_n := jsonb_array_length(public._t_nudges());
    assert v_n = 0, 'FAIL: (Q2) updates with the flag set recorded ' || v_n || ' broadcasts';
    assert (select count(*) from public.ascents where user_id = v_p and stars = 1) = 100,
        'FAIL: (Q2) the quiet writes were not stored';

    perform public.emit_ascent_activity(v_p, 7);
    assert public._t_nudges() = public._t_one_nudge(v_p, v_s),
        'FAIL: (Q2) with the flag set, the one nudge sent by calling emit_ascent_activity() did not go out as 0012 sends it';
    raise notice 'PASS: (Q2) 50 inserts record 50 broadcasts without the flag and none with it, 100 updates with it record none, and one call of emit_ascent_activity() still sends the board''s nudge';
end $$;

-- (Q3) As the import's functions do it: a SECURITY DEFINER function called by a signed-in
-- account sets the flag, writes 50 marked climbs for a person who is in a live session, and
-- sends one nudge. One broadcast, not 51. Without the flag the same call records 51.
do $$
declare
    v_p       uuid := public._t_person();
    v_service uuid := public._t_person();
    v_s       uuid := public._t_session(v_p, 7);
    v_got     jsonb;
begin
    perform public._t_nudges();
    perform public._t_as(v_service, format('select public._t_bulk(%L, 50, 7, false)', v_p));
    v_got := public._t_nudges();
    assert jsonb_array_length(v_got) = 51,
        'FAIL: (Q3) 50 inserts and one nudge without the flag recorded ' || jsonb_array_length(v_got) || ' broadcasts, not 51';

    perform public._t_as(v_service, format('select public._t_bulk(%L, 50, 7, true)', v_p));
    v_got := public._t_nudges();
    assert v_got = public._t_one_nudge(v_p, v_s),
        'FAIL: (Q3) 50 quiet inserts and one nudge did not record exactly one broadcast: ' || jsonb_array_length(v_got);
    assert (select count(*) from public.ascents where user_id = v_p and imported) = 100,
        'FAIL: (Q3) the function did not store its 100 marked climbs';
    raise notice 'PASS: (Q3) a SECURITY DEFINER function called by a signed-in account writes 50 marked climbs with the flag set and sends one nudge: one broadcast, where the same call without the flag records 51';
end $$;

-- (Q4) The flag belongs to one transaction. Four statements on this one connection, each a
-- transaction of its own: a quiet one; the next, which nudges again; one that leaves the
-- setting behind on the CONNECTION (not only in its transaction), which is quiet itself; and
-- the one after it, which finds the setting still there and nudges all the same, because the
-- value names a transaction that is over. A connection of the API's pool serves one person
-- after another, so this is what keeps one person's setting from quieting the next person.
create table public._t_q4 as
    select p.id as person, public._t_session(p.id, 7) as session
    from (select public._t_person() as id) p;
do $$
declare v_n int;
begin
    perform public._t_nudges();
    perform public.logbook_import_quiet_nudges();
    perform public._t_climb((select person from public._t_q4));
    v_n := jsonb_array_length(public._t_nudges());
    assert v_n = 0, 'FAIL: (Q4) a write in a transaction that set the flag recorded ' || v_n || ' broadcasts';
end $$;
do $$
declare v_n int;
begin
    assert coalesce(current_setting('logbook_import.quiet', true), '') = '',
        'FAIL: (Q4) the setting outlived the transaction that set it: ' || current_setting('logbook_import.quiet', true);
    perform public._t_climb((select person from public._t_q4));
    v_n := jsonb_array_length(public._t_nudges());
    assert v_n = 1, 'FAIL: (Q4) the transaction after a quiet one recorded ' || v_n || ' broadcasts, not 1';
end $$;
do $$
declare v_n int;
begin
    perform set_config('logbook_import.quiet', pg_current_xact_id()::text, false);   -- false: for the connection
    perform public._t_climb((select person from public._t_q4));
    v_n := jsonb_array_length(public._t_nudges());
    assert v_n = 0, 'FAIL: (Q4) a write in the transaction the setting names recorded ' || v_n || ' broadcasts';
end $$;
do $$
declare v_n int;
begin
    assert current_setting('logbook_import.quiet', true) ~ '^[0-9]+$',
        'FAIL: (Q4) the setting left on the connection is gone, so this block tests nothing';
    perform public._t_climb((select person from public._t_q4));
    v_n := jsonb_array_length(public._t_nudges());
    assert v_n = 1, 'FAIL: (Q4) a setting left on the connection quieted a later transaction (' || v_n || ' broadcasts, not 1)';
    raise notice 'PASS: (Q4) the flag quiets the transaction that set it and no other: not the next one, and not a later one on a connection where the setting was left behind';
end $$;
reset logbook_import.quiet;
drop table public._t_q4;

-- (Q5) Only this transaction's id is the flag. Any other value, the ones a person would try
-- first among them, quiets nothing.
do $$
declare
    v_p     uuid := public._t_person();
    v_s     uuid := public._t_session(v_p, 7);
    v_value text;
    v_n     int;
begin
    perform public._t_nudges();
    foreach v_value in array array['on', 'true', '1', 'yes', '', ' ', '0',
                                   (pg_current_xact_id()::text::bigint + 1)::text,
                                   (pg_current_xact_id()::text::bigint - 1)::text,
                                   pg_current_xact_id()::text || ' '] loop
        perform set_config('logbook_import.quiet', v_value, true);
        perform public._t_climb(v_p);
        v_n := jsonb_array_length(public._t_nudges());
        assert v_n = 1, format('FAIL: (Q5) with the setting at %L a write recorded %s broadcasts, not 1', v_value, v_n);
    end loop;
    perform set_config('logbook_import.quiet', '', true);
    raise notice 'PASS: (Q5) no value but the writing transaction''s own id quiets a write: not on, true, 1, an empty value or a neighbouring id';
end $$;

-- (Q6) A person who sets the flag themselves. The helper is closed to them. Suppose they set
-- the setting by some other means, to the one value that counts, and for the whole connection,
-- which is the most a session could do. They quiet their own nudge in that one transaction and
-- gain nothing else: the mark stays pinned (M13 tries every way in), and the next person
-- served on the same connection nudges their crew as always.
create table public._t_q6 as
    select p.id as person, o.id as other, public._t_session(o.id, 7) as other_session
    from (select public._t_person() as id) p, (select public._t_person() as id) o;
do $$
declare
    v_p   uuid := (select person from public._t_q6);
    v_s   uuid := public._t_session(v_p, 7);
    v_new uuid := gen_random_uuid();
    v_n   int;
begin
    perform public._t_nudges();

    set local role authenticated;
    begin
        perform public.logbook_import_quiet_nudges();
        raise exception 'FAIL: (Q6) a signed-in person ran logbook_import_quiet_nudges()';
    exception when insufficient_privilege then null;
    end;
    set local role anon;
    begin
        perform public.logbook_import_quiet_nudges();
        raise exception 'FAIL: (Q6) anon ran logbook_import_quiet_nudges()';
    exception when insufficient_privilege then null;
    end;
    reset role;

    perform set_config('test.uid', v_p::text, true);
    set local role authenticated;
    perform set_config('logbook_import.quiet', pg_current_xact_id()::text, false);   -- false: for the connection
    insert into public.ascents (id, user_id, date, source_catalog_id, board_layout_id, imported)
    values (v_new, v_p, now(), 'q6', 7, true);
    reset role;
    perform set_config('test.uid', '', true);
    v_n := jsonb_array_length(public._t_nudges());
    assert v_n = 0, 'FAIL: (Q6) a person who set the flag for their own write still recorded ' || v_n || ' broadcasts';
    assert public._t_marked(v_new) is false, 'FAIL: (Q6) a person who set the flag stored a climb with the mark set';
end $$;
do $$
declare
    v_other uuid := (select other from public._t_q6);
    v_got   jsonb;
begin
    assert current_setting('logbook_import.quiet', true) ~ '^[0-9]+$',
        'FAIL: (Q6) the setting the person left on the connection is gone, so this block tests nothing';
    perform public._t_as(v_other, format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, sent, board_layout_id)
           values (gen_random_uuid(), %L, now(), 'q6-other', true, 7)$q$, v_other));
    v_got := public._t_nudges();
    assert v_got = public._t_one_nudge(v_other, (select other_session from public._t_q6)),
        'FAIL: (Q6) the setting one person left behind quieted the next person''s write: ' || v_got::text;
    raise notice 'PASS: (Q6) no client role may run the helper; a person who sets the flag by other means quiets their own nudge only, and still cannot write the mark';
end $$;
reset logbook_import.quiet;
drop table public._t_q6;

-- (Q7) The flag and a block with an exception handler, which the import's functions may well
-- write in. Such a block is a transaction within the transaction, and the flag is about the
-- whole one: set outside the block, it quiets the writes inside it. Set INSIDE a block that
-- then fails, it is undone with everything else the block did, so a function that fails
-- half-way does not leave the rest of its transaction quiet.
do $$
declare
    v_p uuid := public._t_person();
    v_s uuid := public._t_session(v_p, 7);
    v_n int;
begin
    perform public._t_nudges();
    perform public.logbook_import_quiet_nudges();
    begin
        perform public._t_climb(v_p) from generate_series(1, 5);
    exception when division_by_zero then null;
    end;
    v_n := jsonb_array_length(public._t_nudges());
    assert v_n = 0, 'FAIL: (Q7) with the flag set, 5 writes inside a block with an exception handler recorded ' || v_n || ' broadcasts';
    assert (select count(*) from public.ascents where user_id = v_p) = 5, 'FAIL: (Q7) the writes inside the block were not stored';
    perform set_config('logbook_import.quiet', '', true);

    begin
        perform public.logbook_import_quiet_nudges();
        perform public._t_climb(v_p);
        perform 1 / (select count(*) - 6 from public.ascents where user_id = v_p);
        raise exception 'FAIL: (Q7) the block that was meant to fail did not';
    exception when division_by_zero then null;
    end;
    assert coalesce(current_setting('logbook_import.quiet', true), '') = '',
        'FAIL: (Q7) a flag set inside a block that failed is still set: ' || current_setting('logbook_import.quiet', true);
    assert (select count(*) from public.ascents where user_id = v_p) = 5 and jsonb_array_length(public._t_nudges()) = 0,
        'FAIL: (Q7) the failed block left a climb or a broadcast behind';
    perform public._t_climb(v_p);
    assert public._t_nudges() = public._t_one_nudge(v_p, v_s),
        'FAIL: (Q7) after a block that set the flag and failed, a write did not nudge once';
    raise notice 'PASS: (Q7) the flag quiets writes inside a block with an exception handler, and a flag set inside a block that fails is undone with the block';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (F) The fingerprint of a problem's holds: public.catalog_hold_key(), and the index on it.
--
-- A waiting climb finds its catalog problem by the fingerprint of the problem's holds. The
-- snapshots in catalog-data/ carry that fingerprint as `hold_key`, computed by hold_key() in
-- scripts/catalog_lib.py; the catalog table carries the holds and no key. The function under
-- test must give the Python's key for the same holds.
--
-- THE VECTORS. Rows 1 to 23 are problems copied from the snapshots in catalog-data/: the
-- snapshot, its board and angle, the problem's id, its holds in the stored order, and the
-- `hold_key` stored beside them there, which is what the Python function returns for those
-- holds. Rows 24 to 28 are MADE UP, for shapes no catalog row has today: an empty list, roles
-- the catalog does not hold (it has start, right and end, and right is its one hand role),
-- numbers no board has, and role texts that would sort or split differently if the function
-- took a shortcut. Their keys come from the same Python function. No key here was worked out
-- by hand. To compute one, from the repository's root:
--
--   python3 -I -c "
--   import importlib.util, json, sys
--   spec = importlib.util.spec_from_file_location('catalog_lib', 'scripts/catalog_lib.py')
--   lib = importlib.util.module_from_spec(spec); spec.loader.exec_module(lib)
--   print(lib.hold_key(json.loads(sys.argv[1])))" '<the holds>'
--
-- The Python sorts by code point. THIS TEST IMAGE SORTS BYTEWISE WHATEVER THE COLLATION (its C
-- library knows no other order), so in this database the vectors cannot tell whether the
-- function names its sort order or leaves it to the database. (F6) therefore runs them again
-- in a second database whose own collation sorts these texts differently. A hosted project's
-- collation is of yet another kind, which no test here can stand in for: one vector is also
-- checked there by hand (the migration's manual steps give the statement).
create table public._t_vectors (
    n         int   primary key,
    snapshot  text,           -- the file in catalog-data/ without .json; null for a made-up row
    layout_id int,
    angle     int,
    id        text,           -- the problem's id in that snapshot
    note      text  not null, -- why this row was picked
    holds     jsonb not null,
    hold_key  text  not null
);
insert into public._t_vectors (n, snapshot, layout_id, angle, id, note, holds, hold_key) values
    (1, 'minimoonboard2020_40', 6, 40, '081553b5-7bb1-5785-b92b-e86f3cd5739c',
     'the fewest holds of any problem (3)',
     '[{"c":9,"r":6,"t":"start"},{"c":7,"r":9,"t":"right"},{"c":2,"r":12,"t":"end"}]',
     '93505a3b44675ac65c1145be4834c06c3a4d2d58fdf937838539f00dd491ce4a'),
    (2, 'moonboard2016_40', 2, 40, '74bb1245-dd98-566c-bb68-b589ae805d29',
     'the most holds of any problem: 28, seven holds each listed four times',
     '[{"c":5,"r":5,"t":"start"},{"c":5,"r":5,"t":"start"},{"c":5,"r":5,"t":"start"},
      {"c":5,"r":5,"t":"start"},{"c":6,"r":4,"t":"start"},{"c":6,"r":4,"t":"start"},
      {"c":6,"r":4,"t":"start"},{"c":6,"r":4,"t":"start"},{"c":4,"r":8,"t":"right"},
      {"c":4,"r":8,"t":"right"},{"c":4,"r":8,"t":"right"},{"c":4,"r":8,"t":"right"},
      {"c":5,"r":9,"t":"right"},{"c":5,"r":9,"t":"right"},{"c":5,"r":9,"t":"right"},
      {"c":5,"r":9,"t":"right"},{"c":3,"r":12,"t":"right"},{"c":3,"r":12,"t":"right"},
      {"c":3,"r":12,"t":"right"},{"c":3,"r":12,"t":"right"},{"c":1,"r":15,"t":"right"},
      {"c":1,"r":15,"t":"right"},{"c":1,"r":15,"t":"right"},{"c":1,"r":15,"t":"right"},
      {"c":3,"r":18,"t":"end"},{"c":3,"r":18,"t":"end"},{"c":3,"r":18,"t":"end"},
      {"c":3,"r":18,"t":"end"}]',
     'c0c757fde400983f2cf392b6dffa2c7e98da7b14840228aaf4384257576b025d'),
    (3, 'moonboard2016_25', 2, 25, '4f673f11-4408-5adc-aca8-6ebf9fc04504',
     'the same hold twice in the list',
     '[{"c":4,"r":10,"t":"right"},{"c":5,"r":7,"t":"right"},{"c":6,"r":2,"t":"start"},
      {"c":6,"r":13,"t":"right"},{"c":7,"r":16,"t":"right"},{"c":8,"r":4,"t":"start"},
      {"c":8,"r":10,"t":"right"},{"c":8,"r":18,"t":"end"},{"c":8,"r":18,"t":"end"},
      {"c":10,"r":14,"t":"right"}]',
     'e72c8511a175f9ed0de3e9be975c05c24b013929db927511a03b75d222cf958b'),
    (4, 'moonboard2016_40', 2, 40, '08e69dd6-bd09-5c3e-8847-0677a3c8fac7',
     'the same hold twice, on another board angle',
     '[{"c":2,"r":5,"t":"start"},{"c":1,"r":6,"t":"start"},{"c":4,"r":8,"t":"right"},
      {"c":8,"r":10,"t":"right"},{"c":7,"r":12,"t":"right"},{"c":10,"r":14,"t":"right"},
      {"c":1,"r":15,"t":"right"},{"c":3,"r":15,"t":"right"},{"c":7,"r":16,"t":"right"},
      {"c":6,"r":17,"t":"right"},{"c":6,"r":17,"t":"right"},{"c":0,"r":18,"t":"end"}]',
     '92b60a466d726ce6deb287587169d12613043b63ea8d82ab55a559182ff3549b'),
    (5, 'minimoonboard2025_40', 7, 40, '01267f58-ffe1-59c9-9956-6b7c113ea444',
     'row 1 and a two-digit row',
     '[{"c":0,"r":1,"t":"right"},{"c":0,"r":5,"t":"start"},{"c":0,"r":9,"t":"right"},
      {"c":0,"r":12,"t":"end"},{"c":3,"r":8,"t":"right"},{"c":3,"r":11,"t":"right"},
      {"c":5,"r":3,"t":"right"}]',
     '4ced1b5766d2e7d8f9b3d3f0a580b75c0a76ffff173b2ec5e8f1c996c9be3d33'),
    (6, 'moonboard2024_25', 3, 25, '00128533-3166-5cb4-8cb6-fdce6fa32750',
     'row 1 and row 18',
     '[{"c":0,"r":3,"t":"start"},{"c":1,"r":1,"t":"right"},{"c":1,"r":6,"t":"right"},
      {"c":2,"r":1,"t":"right"},{"c":2,"r":3,"t":"start"},{"c":2,"r":18,"t":"end"},
      {"c":3,"r":15,"t":"right"},{"c":3,"r":18,"t":"end"},{"c":4,"r":1,"t":"right"},
      {"c":4,"r":9,"t":"right"},{"c":5,"r":6,"t":"right"},{"c":5,"r":15,"t":"right"},
      {"c":6,"r":12,"t":"right"}]',
     '82a8148cba3751bd69d14e6967995366ce804c4c4c9aa229d9fc90bf6e9504bf'),
    (7, 'moonboard2024_25', 3, 25, '06f33aa7-e7f1-5bc1-8cdc-32f3a76fbfc5',
     'column 0 and column 10',
     '[{"c":0,"r":4,"t":"start"},{"c":2,"r":3,"t":"start"},{"c":4,"r":6,"t":"right"},
      {"c":6,"r":15,"t":"right"},{"c":6,"r":18,"t":"end"},{"c":7,"r":11,"t":"right"},
      {"c":9,"r":8,"t":"right"},{"c":10,"r":13,"t":"right"}]',
     'cb3d2bf025a60ad4c76e6b70931f7caf06e9017598a8ad553a995a65c4d33ece'),
    (8, 'moonboard2024_40', 3, 40, '00fd1352-5b30-5e52-ac0e-ff00b2cc6d75',
     'column 1 at a two-digit row beside column 10',
     '[{"c":10,"r":5,"t":"start"},{"c":5,"r":6,"t":"start"},{"c":3,"r":11,"t":"right"},
      {"c":4,"r":12,"t":"right"},{"c":1,"r":14,"t":"right"},{"c":5,"r":15,"t":"right"},
      {"c":3,"r":16,"t":"right"},{"c":0,"r":6,"t":"right"},{"c":7,"r":9,"t":"right"},
      {"c":5,"r":18,"t":"end"}]',
     '6279b9dc07393d69c65f293c58e1ca2ff677000326475175e13f1167f113b033'),
    (9, 'moonboardmasters2017_25', 4, 25, '007af6c5-7584-55d6-ad99-0eb0e365ffcc',
     'column 1 at a two-digit row beside column 10',
     '[{"c":7,"r":5,"t":"start"},{"c":10,"r":2,"t":"start"},{"c":8,"r":7,"t":"right"},
      {"c":9,"r":9,"t":"right"},{"c":9,"r":11,"t":"right"},{"c":4,"r":13,"t":"right"},
      {"c":3,"r":8,"t":"right"},{"c":1,"r":11,"t":"right"},{"c":2,"r":16,"t":"right"},
      {"c":1,"r":18,"t":"end"}]',
     'cdd2692b83c8ae3130509f0938d2408e8ca5fcd97012f1a4c3674b1ebb1e7988'),
    (10, 'moonboardmasters2017_40', 4, 40, '00627814-368a-5746-9a82-fd736ec3866b',
     'columns 1 and 10 at rows 1 to 9 and 10 to 18',
     '[{"c":0,"r":5,"t":"start"},{"c":2,"r":4,"t":"start"},{"c":5,"r":5,"t":"right"},
      {"c":9,"r":6,"t":"right"},{"c":10,"r":2,"t":"right"},{"c":7,"r":10,"t":"right"},
      {"c":5,"r":12,"t":"right"},{"c":1,"r":13,"t":"right"},{"c":2,"r":16,"t":"right"},
      {"c":4,"r":18,"t":"right"},{"c":5,"r":18,"t":"right"},{"c":7,"r":18,"t":"right"},
      {"c":9,"r":18,"t":"end"}]',
     '8c1454c13e21f8cfaee529f75dccccd8034b69af7fe916ea8a5882b208f35137'),
    (11, 'moonboardmasters2019_25', 5, 25, '004b5733-1229-5b01-91cf-71c2a2b27980',
     'two start holds and two end holds',
     '[{"c":1,"r":3,"t":"start"},{"c":7,"r":4,"t":"start"},{"c":1,"r":5,"t":"right"},
      {"c":6,"r":9,"t":"right"},{"c":1,"r":11,"t":"right"},{"c":5,"r":14,"t":"right"},
      {"c":2,"r":16,"t":"right"},{"c":4,"r":18,"t":"end"},{"c":6,"r":18,"t":"end"}]',
     '5ad35c20a78525eea20dd7fed457179d558ea5a991d6788e5ff13adf376ae04c'),
    (12, 'moonboardmasters2019_40', 5, 40, '00207a51-26f0-51be-be32-9f21dff994e8',
     'one start hold and one end hold',
     '[{"c":7,"r":4,"t":"start"},{"c":5,"r":6,"t":"right"},{"c":5,"r":8,"t":"right"},
      {"c":3,"r":10,"t":"right"},{"c":2,"r":3,"t":"right"},{"c":6,"r":12,"t":"right"},
      {"c":4,"r":14,"t":"right"},{"c":5,"r":17,"t":"right"},{"c":1,"r":18,"t":"end"}]',
     'd07071d7e611a3cac42e976c97b0b1eac095a1b1fc5efe428fff8637d5bf496f'),
    (13, 'minimoonboard2025_40', 7, 40, '00941faa-fa36-5513-ab6d-9b9cf4618b9c',
     'two start holds and one end hold',
     '[{"c":0,"r":5,"t":"right"},{"c":2,"r":7,"t":"right"},{"c":3,"r":4,"t":"start"},
      {"c":3,"r":10,"t":"right"},{"c":4,"r":5,"t":"start"},{"c":4,"r":7,"t":"right"},
      {"c":4,"r":9,"t":"right"},{"c":4,"r":12,"t":"end"}]',
     'a60ab9191a96a73685491a072437f49135d501ba12cdf8c5832ea0ea5e7f24be'),
    (14, 'moonboard2024_40', 3, 40, '1a238737-2b00-52c0-9727-f2eb41990cb6',
     'one hand hold between start and end',
     '[{"c":5,"r":6,"t":"start"},{"c":6,"r":12,"t":"right"},{"c":5,"r":18,"t":"end"}]',
     '0314323ba59e5be523a77a94bcf07fcbcec95b68aa03eeb517972e020bd6538c'),
    (15, 'moonboardmasters2017_40', 4, 40, '0797b208-bf16-569c-9896-1d944a46c63f',
     'many hand holds (12 or more)',
     '[{"c":5,"r":5,"t":"start"},{"c":2,"r":7,"t":"right"},{"c":2,"r":10,"t":"right"},
      {"c":3,"r":15,"t":"right"},{"c":3,"r":17,"t":"right"},{"c":7,"r":18,"t":"end"},
      {"c":9,"r":16,"t":"right"},{"c":7,"r":14,"t":"right"},{"c":10,"r":13,"t":"right"},
      {"c":9,"r":9,"t":"right"},{"c":8,"r":7,"t":"right"},{"c":7,"r":5,"t":"right"},
      {"c":1,"r":13,"t":"right"},{"c":7,"r":10,"t":"right"}]',
     '71d558a162a986d99ae4b1f30dd6e3236007fd3a5c1045aec56ce006460e4e0f'),
    (16, 'moonboard2016_40', 2, 40, '0010c9da-4386-568f-afd7-b3d3d725b344',
     'column 10 at row 18',
     '[{"c":6,"r":2,"t":"start"},{"c":1,"r":8,"t":"right"},{"c":5,"r":12,"t":"right"},
      {"c":5,"r":14,"t":"right"},{"c":10,"r":18,"t":"end"}]',
     'bbba53b24257497b31cc62ca156edf3834ddf2f150674446c1c13a2a69a9897a'),
    (17, 'moonboardmasters2019_40', 5, 40, '04192506-2e71-5aba-b9c0-fc47811052d8',
     'column 0 at row 18 and column 10',
     '[{"c":0,"r":18,"t":"end"},{"c":3,"r":18,"t":"right"},{"c":10,"r":10,"t":"right"},
      {"c":4,"r":17,"t":"right"},{"c":7,"r":12,"t":"right"},{"c":1,"r":11,"t":"right"},
      {"c":7,"r":16,"t":"right"},{"c":3,"r":10,"t":"right"},{"c":6,"r":10,"t":"right"},
      {"c":8,"r":15,"t":"right"},{"c":7,"r":18,"t":"right"},{"c":8,"r":8,"t":"right"},
      {"c":7,"r":4,"t":"start"},{"c":9,"r":3,"t":"start"}]',
     'c911e7078a923f1ba9d293559ead1a15817078cdab6d62e909789b1b52d398b4'),
    (18, 'moonboard2024_25', 3, 25, '04f4fb53-0317-5412-aca0-18c02701f9a8',
     'already stored in sorted order',
     '[{"c":4,"r":4,"t":"start"},{"c":4,"r":9,"t":"right"},{"c":5,"r":14,"t":"right"},
      {"c":5,"r":18,"t":"end"},{"c":6,"r":16,"t":"right"},{"c":7,"r":5,"t":"start"},
      {"c":8,"r":10,"t":"right"}]',
     '77dcb97af840d49652dbd23b10fca39bcc391741728760751319b34760bab8d2'),
    (19, 'moonboardmasters2019_25', 5, 25, '030806e4-3a66-5dd0-b88e-99948ebf524b',
     'row 1 and row 18, with column 10',
     '[{"c":0,"r":5,"t":"right"},{"c":0,"r":15,"t":"right"},{"c":1,"r":18,"t":"end"},
      {"c":3,"r":5,"t":"right"},{"c":3,"r":10,"t":"right"},{"c":3,"r":15,"t":"right"},
      {"c":6,"r":9,"t":"start"},{"c":6,"r":13,"t":"right"},{"c":7,"r":1,"t":"right"},
      {"c":7,"r":16,"t":"right"},{"c":8,"r":8,"t":"start"},{"c":9,"r":11,"t":"right"},
      {"c":10,"r":3,"t":"right"}]',
     '0c1f22a978efb36c6c70052b0ab2cadd68768064417e652509cbc6744e1a7462'),
    (20, 'moonboard2016_25', 2, 25, '003dd386-e4c7-5967-9a92-631ce7e04392',
     'one column at a one-digit and at a two-digit row',
     '[{"c":2,"r":8,"t":"right"},{"c":2,"r":13,"t":"right"},{"c":3,"r":15,"t":"right"},
      {"c":3,"r":18,"t":"end"},{"c":4,"r":6,"t":"right"},{"c":6,"r":4,"t":"start"},
      {"c":6,"r":14,"t":"right"},{"c":7,"r":8,"t":"right"},{"c":7,"r":10,"t":"right"}]',
     '4bdf5aaf2a9bffef328ae159b82117f3ef11a9ad6160551d8cad340139a8ca10'),
    (21, 'moonboard2016_40', 2, 40, '000ac5f3-3a77-5d84-a31f-6b6aac9c2fb7',
     'column 9 beside column 10',
     '[{"c":10,"r":5,"t":"start"},{"c":9,"r":8,"t":"right"},{"c":7,"r":10,"t":"right"},
      {"c":7,"r":11,"t":"right"},{"c":4,"r":13,"t":"right"},{"c":4,"r":15,"t":"right"},
      {"c":4,"r":18,"t":"end"}]',
     'c1d4610476c403ab71933081327df4a43f3ec9819304ab746b3517fced863bee'),
    (22, 'minimoonboard2020_40', 6, 40, '00c4640f-e2e6-5f7f-82e8-c009e29de5d0',
     'rows 10 to 12 with column 10',
     '[{"c":6,"r":12,"t":"end"},{"c":10,"r":12,"t":"end"},{"c":7,"r":9,"t":"right"},
      {"c":8,"r":11,"t":"right"},{"c":8,"r":6,"t":"start"},{"c":9,"r":6,"t":"start"},
      {"c":8,"r":3,"t":"right"}]',
     '36df8fae6a371fcda66d6394ccc4e86e90a2fc808c80822c512ed854318e6571'),
    (23, 'moonboardmasters2017_25', 4, 25, '0001f956-2006-535d-b6fd-54d78ef1b099',
     'the first problem of the snapshot',
     '[{"c":3,"r":18,"t":"end"},{"c":4,"r":13,"t":"right"},{"c":4,"r":16,"t":"right"},
      {"c":6,"r":10,"t":"right"},{"c":7,"r":5,"t":"start"}]',
     'ed91ac08a0939811d8c7cc150f5f8ddd2793aa7d8f97e4913474a2d48d8dd97a'),
    (24, null, null, null, null,
     'an empty list of holds',
     '[]',
     'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'),
    (25, null, null, null, null,
     'the hand roles Boardhang has besides right: left and match',
     '[{"c":3,"r":5,"t":"start"},{"c":4,"r":9,"t":"left"},{"c":6,"r":12,"t":"match"},
      {"c":5,"r":18,"t":"end"}]',
     '834a4c6966d2b69cbd98de9c339f099903011f4d88b26bf53a8a06a54ea8cb6d'),
    (26, null, null, null, null,
     'a foot role',
     '[{"c":2,"r":1,"t":"foot"},{"c":3,"r":5,"t":"start"},{"c":4,"r":10,"t":"right"},
      {"c":5,"r":18,"t":"end"}]',
     '38b0e57e40bd7b39f8f1f5db83e4faa01f0276e5d2e085a131ae24da1b5e57ce'),
    (27, null, null, null, null,
     'numbers no board has: below zero, zero and very large',
     '[{"c":-1,"r":0,"t":"start"},{"c":123456789012345678901234567890,"r":100,"t":"right"},
      {"c":0,"r":-12,"t":"end"}]',
     '7f69a679271f9ba920acb9ee7b257e12eaa940636ef2c2848bfe148538648d89'),
    (28, null, null, null, null,
     'role texts with a semicolon, a comma, capitals and letters beyond ASCII',
     '[{"c":1,"r":2,"t":"z"},{"c":1,"r":2,"t":"\u00e9"},{"c":1,"r":2,"t":"Z"},
      {"c":1,"r":2,"t":"a;b,c"},{"c":1,"r":2,"t":""},{"c":1,"r":2,"t":"\u65e5\u672c"}]',
     '19f78c9a036230a09e0d3e520740ae5e62d598d041279351584c443f420d8eda');

-- (F0) What is there: one function from jsonb to text, IMMUTABLE (an index is built on it),
-- answering for a missing value too, running as its caller with an empty search_path; and one
-- valid index on the catalog by board, angle and that function. No client role may run the
-- function. The service role may: the index runs it as whoever writes the catalog (F5).
do $$
begin
    assert to_regprocedure('public.catalog_hold_key(jsonb)') is not null,
        'FAIL: (F0) there is no public.catalog_hold_key(jsonb)';
    assert (select p.provolatile = 'i' and not p.proisstrict and not p.prosecdef
                   and p.prorettype = 'text'::regtype and p.proconfig = array['search_path=""']
            from pg_proc p where p.oid = 'public.catalog_hold_key(jsonb)'::regprocedure),
        'FAIL: (F0) catalog_hold_key(jsonb) is not an IMMUTABLE function to text that answers for null, runs as its caller and has an empty search_path';
    assert (select count(*) from pg_proc p
            where p.pronamespace = 'public'::regnamespace and p.proname = 'catalog_hold_key') = 1,
        'FAIL: (F0) there is more than one catalog_hold_key';

    assert not has_function_privilege('anon', 'public.catalog_hold_key(jsonb)', 'execute')
       and not has_function_privilege('authenticated', 'public.catalog_hold_key(jsonb)', 'execute')
       and not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                       where p.oid = 'public.catalog_hold_key(jsonb)'::regprocedure and a.grantee = 0),
        'FAIL: (F0) PUBLIC, anon or authenticated holds EXECUTE on catalog_hold_key(jsonb)';
    assert has_function_privilege('service_role', 'public.catalog_hold_key(jsonb)', 'execute'),
        'FAIL: (F0) the service role, which writes the catalog, may not run catalog_hold_key(jsonb)';

    assert (select count(*) from pg_index i where i.indrelid = 'public.catalog_problems'::regclass) = 4,
        'FAIL: (F0) the catalog does not have exactly four indexes (its key, 0006''s two and the fingerprint''s)';
    assert (select i.indisvalid and i.indisready and not i.indisunique and i.indpred is null
                   and pg_get_indexdef(i.indexrelid)
                       = 'CREATE INDEX catalog_problems_hold_key_idx ON public.catalog_problems USING btree '
                         '(layout_id, angle, catalog_hold_key(holds))'
            from pg_index i where i.indexrelid = to_regclass('public.catalog_problems_hold_key_idx')),
        'FAIL: (F0) catalog_problems_hold_key_idx is not a valid plain index on (layout_id, angle, catalog_hold_key(holds)): '
        || coalesce(pg_get_indexdef(to_regclass('public.catalog_problems_hold_key_idx')), '<no such index>');
    raise notice 'PASS: (F0) catalog_hold_key(jsonb) is IMMUTABLE, runs as its caller and is closed to client roles but open to the service role; one valid index on the catalog by board, angle and fingerprint';
end $$;

-- (F1) Every vector: the function returns the key the Python returns. And the vectors cover
-- what they are meant to: at least 20 catalog rows, every snapshot, the three roles the catalog
-- holds, one-digit and two-digit rows and columns, a hold listed twice, a list already in order
-- and one that is not; and among the made-up rows an empty list and the roles the catalog lacks.
do $$
declare
    v      record;
    v_key  text;
    v_real int := 0;
begin
    for v in select * from public._t_vectors order by n loop
        v_key := public.catalog_hold_key(v.holds);
        assert v_key = v.hold_key,
            format('FAIL: (F1) vector %s (%s, %s): the function gives %s, the Python gives %s',
                   v.n, coalesce(v.snapshot, 'made up'), v.note, coalesce(v_key, '<null>'), v.hold_key);
        assert v.hold_key ~ '^[0-9a-f]{64}$', format('FAIL: (F1) vector %s: its key is not 64 hex digits', v.n);
        if v.snapshot is not null then
            v_real := v_real + 1;
        end if;
    end loop;
    assert v_real >= 20, 'FAIL: (F1) fewer than 20 vectors come from catalog-data/: ' || v_real;

    assert (select count(distinct t.snapshot) from public._t_vectors t where t.snapshot is not null) = 10,
        'FAIL: (F1) the catalog vectors do not cover all ten snapshots';
    assert (select array_agg(distinct h ->> 't' order by h ->> 't')
            from public._t_vectors t, jsonb_array_elements(t.holds) h where t.snapshot is not null)
           = array['end', 'right', 'start'],
        'FAIL: (F1) the catalog vectors do not hold exactly the roles end, right and start';
    assert (select bool_or((h ->> 'r')::int = 1) and bool_or((h ->> 'r')::int between 2 and 9)
               and bool_or((h ->> 'r')::int between 10 and 17) and bool_or((h ->> 'r')::int = 18)
               and bool_or((h ->> 'c')::int = 0) and bool_or((h ->> 'c')::int = 1)
               and bool_or((h ->> 'c')::int = 9) and bool_or((h ->> 'c')::int = 10)
            from public._t_vectors t, jsonb_array_elements(t.holds) h where t.snapshot is not null),
        'FAIL: (F1) the catalog vectors do not cover one-digit and two-digit rows and columns, with both ends of each';
    assert exists (select 1 from public._t_vectors t where t.snapshot is not null
                   and jsonb_array_length(t.holds) > (select count(distinct h) from jsonb_array_elements(t.holds) h)),
        'FAIL: (F1) no catalog vector lists a hold twice';
    assert exists (select 1 from public._t_vectors t where t.snapshot is not null and (
                       select array_agg(s.x order by s.n) = array_agg(s.x order by s.x collate "C")
                       from (select (h ->> 'c') || ',' || (h ->> 'r') || ',' || (h ->> 't') as x, o.n
                             from jsonb_array_elements(t.holds) with ordinality as o(h, n)) s))
       and exists (select 1 from public._t_vectors t where t.snapshot is not null and (
                       select array_agg(s.x order by s.n) <> array_agg(s.x order by s.x collate "C")
                       from (select (h ->> 'c') || ',' || (h ->> 'r') || ',' || (h ->> 't') as x, o.n
                             from jsonb_array_elements(t.holds) with ordinality as o(h, n)) s)),
        'FAIL: (F1) the catalog vectors do not hold a list that is stored in sorted order and one that is not';
    assert (select count(*) from public._t_vectors t where t.snapshot is null and t.holds = '[]'::jsonb) = 1
       and (select array_agg(distinct h ->> 't' order by h ->> 't')
            from public._t_vectors t, jsonb_array_elements(t.holds) h where t.snapshot is null)
           @> array['foot', 'left', 'match'],
        'FAIL: (F1) the made-up vectors lack the empty list, or a foot, left or match role';
    raise notice 'PASS: (F1) the function returns the Python''s key for all % vectors, % of them rows from catalog-data/ (every snapshot; start, right and end; rows 1 to 18 and columns 0 to 10; a hold listed twice) and the rest made up (an empty list; foot, left and match roles; odd numbers and role texts)',
        (select count(*) from public._t_vectors), v_real;
end $$;

-- (F2) The order of the list does not matter, and every hold in it does: the list backwards
-- gives the same key; a hold less, a hold more, a hold listed twice, another role, column or
-- row each give another one.
do $$
declare
    v          record;
    v_key      text;
    v_reversed jsonb;
    v_first    jsonb;
begin
    for v in select * from public._t_vectors where jsonb_array_length(holds) > 0 order by n loop
        v_key   := public.catalog_hold_key(v.holds);
        v_first := v.holds -> 0;
        select jsonb_agg(o.h order by o.n desc) into v_reversed
        from jsonb_array_elements(v.holds) with ordinality as o(h, n);
        assert public.catalog_hold_key(v_reversed) = v_key,
            format('FAIL: (F2) vector %s: the list backwards has another key', v.n);
        assert public.catalog_hold_key(v.holds - 0) <> v_key,
            format('FAIL: (F2) vector %s: a hold less has the same key', v.n);
        assert public.catalog_hold_key(v.holds || '[{"c": 99, "r": 99, "t": "right"}]'::jsonb) <> v_key,
            format('FAIL: (F2) vector %s: a hold more has the same key', v.n);
        assert public.catalog_hold_key(v.holds || jsonb_build_array(v_first)) <> v_key,
            format('FAIL: (F2) vector %s: its first hold listed once more has the same key', v.n);
        assert public.catalog_hold_key(jsonb_set(v.holds, '{0,t}', '"other"')) <> v_key
           and public.catalog_hold_key(jsonb_set(v.holds, '{0,c}', to_jsonb((v_first ->> 'c')::numeric + 1))) <> v_key
           and public.catalog_hold_key(jsonb_set(v.holds, '{0,r}', to_jsonb((v_first ->> 'r')::numeric + 1))) <> v_key,
            format('FAIL: (F2) vector %s: another role, column or row of its first hold has the same key', v.n);
    end loop;
    -- A key that is not in a hold, and the order of the keys within a hold, change nothing.
    assert public.catalog_hold_key('[{"t": "start", "x": 1, "r": 5, "c": 3, "note": "extra"}]')
           = public.catalog_hold_key('[{"c": 3, "r": 5, "t": "start"}]'),
        'FAIL: (F2) an extra key in a hold, or the order of its keys, changed the fingerprint';
    raise notice 'PASS: (F2) the fingerprint does not depend on the order of the list, and changes with every hold in it: one less, one more, one twice, another role, column or row';
end $$;

-- (F3) Any value at all gets an answer, and never an error: the function sits inside an index,
-- where an error would make a write to the catalog fail. Nothing, JSON null and an empty list
-- give the key of the empty list, as the Python does (`holds or []`). A value that is not a
-- list of holds gives null, which matches nothing: not a key made from the part of it that
-- could be read. A hold is an object whose c and r are whole numbers and whose t is text; the
-- Python would raise on some of these, and print others in a form jsonb does not keep.
do $$
declare
    v_empty constant text := 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
    v_good  constant text := '{"c": 3, "r": 5, "t": "start"}';
    v_case  text;
    v_key   text;
    v_cases int := 0;
begin
    assert public.catalog_hold_key(null) = v_empty, 'FAIL: (F3) no value at all does not give the key of the empty list';
    assert public.catalog_hold_key('null'::jsonb) = v_empty, 'FAIL: (F3) JSON null does not give the key of the empty list';
    assert public.catalog_hold_key('[]'::jsonb) = v_empty, 'FAIL: (F3) an empty list does not give the key of the empty text';
    assert public.catalog_hold_key(('[' || v_good || ']')::jsonb) is not null,
        'FAIL: (F3) a list of one good hold has no key';

    foreach v_case in array array[
        -- not a list
        '{}', v_good, '5', '0', '"start"', '""', 'true', 'false',
        -- a list with something in it that is not an object
        '[1]', '["start"]', '[null]', '[true]', '[[3, 5, "start"]]', '[[]]',
        '[' || v_good || ', 7]', '[' || v_good || ', null]', '[null, ' || v_good || ']',
        -- a hold that lacks c, r or t
        '[{}]', '[{"c": 3, "r": 5}]', '[{"c": 3, "t": "start"}]', '[{"r": 5, "t": "start"}]',
        '[' || v_good || ', {"c": 3, "r": 6}]',
        -- c or r that is not a whole number
        '[{"c": "3", "r": 5, "t": "start"}]', '[{"c": 3, "r": "5", "t": "start"}]',
        '[{"c": 3.5, "r": 5, "t": "start"}]', '[{"c": 3, "r": 5.5, "t": "start"}]',
        '[{"c": 3.0, "r": 5, "t": "start"}]', '[{"c": 3, "r": 5.0, "t": "start"}]',
        '[{"c": true, "r": 5, "t": "start"}]', '[{"c": 3, "r": false, "t": "start"}]',
        '[{"c": null, "r": 5, "t": "start"}]', '[{"c": 3, "r": null, "t": "start"}]',
        '[{"c": [3], "r": 5, "t": "start"}]', '[{"c": 3, "r": {"n": 5}, "t": "start"}]',
        '[{"c": 1e-1, "r": 5, "t": "start"}]',
        -- t that is not text
        '[{"c": 3, "r": 5, "t": 1}]', '[{"c": 3, "r": 5, "t": null}]', '[{"c": 3, "r": 5, "t": true}]',
        '[{"c": 3, "r": 5, "t": ["start"]}]', '[{"c": 3, "r": 5, "t": {"is": "start"}}]',
        -- one bad hold among good ones
        '[' || v_good || ', {"c": 4, "r": 6, "t": "right"}, {"c": 5, "r": 18, "t": null}]'
    ] loop
        begin
            v_key := public.catalog_hold_key(v_case::jsonb);
        exception when others then
            raise exception 'FAIL: (F3) the function raised for %: %', v_case, sqlerrm;
        end;
        assert v_key is null, format('FAIL: (F3) %s is not a list of holds, and yet has the key %s', v_case, v_key);
        v_cases := v_cases + 1;
    end loop;
    raise notice 'PASS: (F3) the function answers for any value and never raises: nothing, JSON null and an empty list give the empty list''s key, and % values that are not a list of holds give null', v_cases;
end $$;

-- (F4) The index does its work, and stands in no write's way. The catalog vectors go into the
-- catalog as the table owner writes them. Looked up by board, angle and key, each comes back
-- alone; the same holds at another angle are another problem. Postgres can answer that lookup,
-- and the join from waiting climbs, from the index with all three columns. And a catalog row
-- whose holds are not a list of holds is still written: it only has no fingerprint.
do $$
declare
    v      record;
    v_ids  text[];
    v_plan text;
    v_line text;
begin
    insert into public.catalog_problems (source_catalog_id, layout_id, angle, name, holds)
    select t.id, t.layout_id, t.angle, 'Vector ' || t.n, t.holds
    from public._t_vectors t where t.snapshot is not null;
    -- Vector 1's holds again: at the other angle, and at the same angle under another name.
    insert into public.catalog_problems (source_catalog_id, layout_id, angle, name, holds)
    select 'f4-other-angle', t.layout_id, 25, 'Vector 1 at 25', t.holds from public._t_vectors t where t.n = 1;
    insert into public.catalog_problems (source_catalog_id, layout_id, angle, name, holds)
    select 'f4-twin', t.layout_id, t.angle, 'Vector 1 again', t.holds from public._t_vectors t where t.n = 1;

    for v in select * from public._t_vectors where snapshot is not null and n > 1 order by n loop
        select array_agg(c.source_catalog_id order by c.source_catalog_id) into v_ids
        from public.catalog_problems c
        where c.layout_id = v.layout_id and c.angle = v.angle and public.catalog_hold_key(c.holds) = v.hold_key;
        assert v_ids = array[v.id],
            format('FAIL: (F4) vector %s looked up by board, angle and key gave %s', v.n, coalesce(v_ids::text, 'nothing'));
    end loop;
    select t.* into v from public._t_vectors t where t.n = 1;
    assert (select array_agg(c.source_catalog_id order by c.source_catalog_id) from public.catalog_problems c
            where c.layout_id = v.layout_id and c.angle = 40 and public.catalog_hold_key(c.holds) = v.hold_key)
           = array[v.id, 'f4-twin'],
        'FAIL: (F4) two problems with the same holds on one board and angle are not both found by the key';
    assert (select array_agg(c.source_catalog_id) from public.catalog_problems c
            where c.layout_id = v.layout_id and c.angle = 25 and public.catalog_hold_key(c.holds) = v.hold_key)
           = array['f4-other-angle'],
        'FAIL: (F4) the same holds at another angle are not a problem of their own';

    -- The plans. The tables are tiny here, so the planner is told not to read them whole.
    set local enable_seqscan = off;
    set local enable_bitmapscan = off;
    set local enable_hashjoin = off;
    set local enable_mergejoin = off;
    v_plan := '';
    for v_line in execute format(
        'explain (costs off) select c.source_catalog_id from public.catalog_problems c '
        'where c.layout_id = %s and c.angle = %s and public.catalog_hold_key(c.holds) = %L',
        v.layout_id, v.angle, v.hold_key)
    loop
        v_plan := v_plan || v_line || E'\n';
    end loop;
    assert v_plan ~ 'Index Scan using catalog_problems_hold_key_idx'
       and v_plan ~ 'Index Cond: .*layout_id = .*angle = .*catalog_hold_key\(holds\) = ',
        'FAIL: (F4) a lookup by board, angle and key is not answered from the index with all three: ' || v_plan;

    v_plan := '';
    for v_line in execute
        'explain (costs off) select w.id, c.source_catalog_id '
        'from public.logbook_import_waiting w join public.catalog_problems c '
        '  on c.layout_id = w.layout_id and c.angle = w.angle and public.catalog_hold_key(c.holds) = w.hold_key '
        'where not c.deleted'
    loop
        v_plan := v_plan || v_line || E'\n';
    end loop;
    assert v_plan ~ 'Index Scan using catalog_problems_hold_key_idx'
       and v_plan ~ 'Index Cond: .*layout_id = w\.layout_id.*angle = w\.angle.*catalog_hold_key\((c\.)?holds\) = w\.hold_key',
        'FAIL: (F4) the join from waiting climbs to the catalog is not answered from the index with all three: ' || v_plan;
    reset enable_seqscan;
    reset enable_bitmapscan;
    reset enable_hashjoin;
    reset enable_mergejoin;

    -- Holds that are not a list of holds: written all the same, and found by nothing.
    insert into public.catalog_problems (source_catalog_id, layout_id, angle, name, holds) values
        ('f4-object', 6, 40, 'holds is an object', '{"c": 1, "r": 2, "t": "start"}'),
        ('f4-null',   6, 40, 'holds is JSON null', 'null'),
        ('f4-number', 6, 40, 'holds is a number', '7'),
        ('f4-broken', 6, 40, 'a hold without a role', '[{"c": 1, "r": 2}]');
    update public.catalog_problems set holds = '[{"c": "one", "r": 2, "t": "start"}]' where source_catalog_id = 'f4-number';
    assert (select count(*) from public.catalog_problems c
            where c.source_catalog_id in ('f4-object', 'f4-number', 'f4-broken')
              and public.catalog_hold_key(c.holds) is null) = 3,
        'FAIL: (F4) a catalog row whose holds are not a list of holds has a fingerprint';
    delete from public.catalog_problems where source_catalog_id like 'f4-%' and source_catalog_id not in ('f4-other-angle', 'f4-twin');
    raise notice 'PASS: (F4) every catalog vector is found alone by board, angle and key; the same holds at another angle are another problem; the lookup and the join from waiting climbs are answered from the index; a row whose holds cannot be read is still written';
end $$;

-- (F5) Everyone who uses the catalog still can. The index runs the function as whoever WRITES
-- a catalog row, and the catalog import writes as the service role: without EXECUTE on the
-- function its every insert and update would be refused. (This harness gives the service role
-- no table privileges of its own, so it is lent the hosted project's for this block.) Readers
-- need no right on the function: anon and a signed-in person read a board's problems as
-- before, also when the new index is the one Postgres reads them from. They cannot run the
-- function themselves.
do $$
declare
    v_one  record;
    v_two  record;
    v_plan text := '';
    v_line text;
    v_anon bigint;
    v_user bigint;
    v_want bigint;
    v_text text;
begin
    select count(*) into v_want from public._t_vectors t where t.layout_id = 2 and t.angle = 40;
    assert v_want >= 2, 'FAIL: (F5) fewer than two vectors are on board 2 at 40 degrees, so the read below shows little';
    select t.* into v_one from public._t_vectors t where t.n = 5;
    select t.* into v_two from public._t_vectors t where t.n = 6;

    grant select, insert, update on public.catalog_problems to service_role;
    set local role service_role;
    begin
        insert into public.catalog_problems (source_catalog_id, layout_id, angle, name, holds)
        values ('f5-service', 7, 40, 'Written by the catalog import', v_one.holds);
        update public.catalog_problems set holds = v_two.holds where source_catalog_id = 'f5-service';
        update public.catalog_problems set repeats = 11 where source_catalog_id = 'f5-service';
        insert into public.catalog_problems (source_catalog_id, layout_id, angle, name, holds)
        values ('f5-service', 7, 40, 'Written again', v_one.holds)
        on conflict (source_catalog_id) do update set name = excluded.name, holds = excluded.holds;
    exception when insufficient_privilege then
        raise exception 'FAIL: (F5) the service role could not write a catalog row: %', sqlerrm;
    end;
    reset role;
    revoke all on public.catalog_problems from service_role;
    assert (select array_agg(c.source_catalog_id) from public.catalog_problems c
            where c.layout_id = 7 and c.angle = 40 and c.source_catalog_id = 'f5-service'
              and c.name = 'Written again' and c.repeats = 11
              and public.catalog_hold_key(c.holds) = v_one.hold_key) = array['f5-service'],
        'FAIL: (F5) the row the service role wrote is not found by its fingerprint';
    delete from public.catalog_problems where source_catalog_id = 'f5-service';

    -- The read. 0006's own index on (layout_id, angle) is dropped inside a block that is undone
    -- again, so that the new index is the only one a board's problems can be read from.
    begin
        drop index public.catalog_problems_slab_idx;
        set local enable_seqscan = off;
        for v_line in execute
            'explain (costs off) select * from public.catalog_problems where layout_id = 2 and angle = 40'
        loop
            v_plan := v_plan || v_line || E'\n';
        end loop;
        set local role anon;
        select count(*) into v_anon from public.catalog_problems where layout_id = 2 and angle = 40;
        set local role authenticated;
        select count(*) into v_user from public.catalog_problems where layout_id = 2 and angle = 40;
        reset role;
        raise exception 'undo' using errcode = 'T0022';
    exception when sqlstate 'T0022' then null;
    end;
    assert to_regclass('public.catalog_problems_slab_idx') is not null, 'FAIL: (F5) the test dropped 0006''s index for good';
    assert v_plan ~ 'catalog_problems_hold_key_idx',
        'FAIL: (F5) the read was not planned on the new index, so this block shows nothing: ' || v_plan;
    assert v_anon = v_want and v_user = v_want,
        format('FAIL: (F5) reading a board''s problems through the new index gave anon %s and a signed-in person %s rows, not %s', v_anon, v_user, v_want);

    set local role anon;
    begin
        v_text := public.catalog_hold_key('[]'::jsonb);
        raise exception 'FAIL: (F5) anon ran catalog_hold_key()';
    exception when insufficient_privilege then null;
    end;
    set local role authenticated;
    begin
        v_text := public.catalog_hold_key('[]'::jsonb);
        raise exception 'FAIL: (F5) a signed-in person ran catalog_hold_key()';
    exception when insufficient_privilege then null;
    end;
    reset role;
    raise notice 'PASS: (F5) the service role inserts, updates and upserts catalog rows with the index in place; anon and a signed-in person read a board''s problems through the new index without any right on the function, and cannot run it themselves';
end $$;

-- (F6) The key does not follow the database's own collation. A second database is made whose
-- collation sorts the texts a fingerprint is made of in another order than Python does: it
-- skips the commas when it compares, as the collation of a hosted project also may. The
-- function is created there from its definition here, and every vector must give the same key.
-- (Without `collate "C"` in the function, the vectors named below would differ there.)
do $$
begin
    assert exists (select 1 from pg_collation where collprovider = 'i'),
        'FAIL: (F6) this Postgres has no ICU collations, so the check that the fingerprint does not follow the database''s collation cannot run';
end $$;
create database _t_other_collation template template0 locale_provider icu icu_locale 'und-u-ka-shifted';
create extension if not exists dblink;
do $$
declare
    v_conninfo constant text := format('host=%s port=%s dbname=_t_other_collation user=%s',
        split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), session_user);
    v           record;
    v_key       text;
    v_here      boolean;
    v_there     boolean;
    v_sensitive int[] := '{}';
    v_reordered boolean;
begin
    perform dblink_connect('other', v_conninfo);

    -- The two databases really do sort differently, and this one sorts as Python does.
    v_here := '1,10,right' < '10,1,right';
    select t.b into v_there from dblink('other', $q$select '1,10,right' < '10,1,right'$q$) as t(b boolean);
    assert v_here and not v_there,
        'FAIL: (F6) the second database sorts like this one, so running the vectors there shows nothing';

    perform dblink_exec('other', pg_get_functiondef('public.catalog_hold_key(jsonb)'::regprocedure));
    for v in select * from public._t_vectors order by n loop
        select t.k into v_key
        from dblink('other', format('select public.catalog_hold_key(%L::jsonb)', v.holds)) as t(k text);
        assert v_key = v.hold_key,
            format('FAIL: (F6) vector %s (%s): in a database with another collation the function gives %s, the Python gives %s',
                   v.n, v.note, coalesce(v_key, '<null>'), v.hold_key);
        -- Would that database's own order have put this vector's holds in another order?
        select t.b into v_reordered
        from dblink('other', format(
            $q$select array_agg(s.x order by s.x) <> array_agg(s.x order by s.x collate "C")
               from (select (h ->> 'c') || ',' || (h ->> 'r') || ',' || (h ->> 't') as x
                     from jsonb_array_elements(%L::jsonb) h) s$q$, v.holds)) as t(b boolean);
        if v_reordered then
            v_sensitive := v_sensitive || v.n;
        end if;
    end loop;
    perform dblink_disconnect('other');
    assert cardinality(v_sensitive) >= 8,
        'FAIL: (F6) fewer than 8 vectors are sorted differently by the second database, so the check is weak: ' || v_sensitive::text;
    raise notice 'PASS: (F6) in a database whose own collation sorts the fingerprint''s texts differently, the function still returns the Python''s key for every vector; that database''s order would have changed vectors %', v_sensitive;
end $$;
drop database _t_other_collation;

-- ─────────────────────────────────────────────────────────────────────────────
-- (V) The owner's list of the most-waited problems: public.logbook_import_most_waited.
--
-- A climb on a problem the catalog does not have waits in logbook_import_waiting (0024). The
-- view has one row for each problem climbs wait for (a board, an angle and a fingerprint), with
-- the name most of them carry and how many people and how many climbs wait, most people
-- first. It is for the owner, in the dashboard. No client role may read it, or the table under
-- it.

-- A waiting climb.
create function public._t_wait(p_person uuid, p_board int, p_angle int, p_key text, p_name text) returns void
    language sql
as $f$
    insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, problem_name, climb)
    values (gen_random_uuid(), p_person, p_board, p_angle, p_key, p_name, '{}'::jsonb)
$f$;

-- (V0) What is there: a view with these seven columns, which reads the waiting table with the
-- rights of whoever asks (security_invoker) and not with its owner's, and on which PUBLIC, anon
-- and authenticated hold nothing. The harness gave anon and authenticated every privilege on
-- it when it was created, as a hosted project does: the migration's REVOKE took them away.
do $$
begin
    assert to_regclass('public.logbook_import_most_waited') is not null,
        'FAIL: (V0) there is no public.logbook_import_most_waited';
    assert (select c.relkind = 'v' and coalesce(c.reloptions, '{}') @> array['security_invoker=true']
            from pg_class c where c.oid = 'public.logbook_import_most_waited'::regclass),
        'FAIL: (V0) logbook_import_most_waited is not a view that reads with the rights of whoever asks (security_invoker)';
    assert (select array_agg(a.attname::text || ' ' || format_type(a.atttypid, a.atttypmod) order by a.attnum)
            from pg_attribute a
            where a.attrelid = 'public.logbook_import_most_waited'::regclass and a.attnum > 0 and not a.attisdropped)
           = array['layout_id integer', 'angle integer', 'problem_name text', 'hold_key text', 'people bigint', 'climbs bigint',
                   'source_catalog_id text'],
        'FAIL: (V0) the view''s columns are not layout_id, angle, problem_name, hold_key, people, climbs, source_catalog_id';
    assert not exists (select 1 from pg_class c, aclexplode(c.relacl) a
                       where c.oid = 'public.logbook_import_most_waited'::regclass
                         and a.grantee in (0, 'anon'::regrole, 'authenticated'::regrole)),
        'FAIL: (V0) PUBLIC, anon or authenticated holds a privilege on the view';
    assert not exists (select 1 from pg_class c, aclexplode(c.relacl) a
                       where c.oid = 'public.logbook_import_waiting'::regclass
                         and a.grantee in (0, 'anon'::regrole, 'authenticated'::regrole)),
        'FAIL: (V0) PUBLIC, anon or authenticated holds a privilege on the waiting table';
    raise notice 'PASS: (V0) the view has its seven columns, reads with the rights of whoever asks, and PUBLIC, anon and authenticated hold nothing on it or on the waiting table';
end $$;

-- (V1) Nothing waits: the view is empty.
do $$
begin
    assert (select count(*) from public.logbook_import_waiting) = 0,
        'FAIL: (V1) an earlier block left waiting climbs behind, so this block cannot show an empty view';
    assert (select count(*) from public.logbook_import_most_waited) = 0,
        'FAIL: (V1) the view has rows while nothing waits';
    raise notice 'PASS: (V1) with nothing waiting the view has no rows';
end $$;

-- (V2) The counts and the order. Five problems wait:
--   C  board 7 at 40   two people, three climbs (one of them has two)
--   A  board 7 at 40   two people, two climbs
--   B  board 7 at 40   one person, five climbs
--   A's holds on board 3 at 40, and on board 7 at 25: one person, one climb each. The same
--      fingerprint on another board or at another angle is another problem.
-- Most people first, so A (two people) is above B (one person with more climbs); then most
-- climbs, so C is above A; then board, angle and fingerprint, so the order is always the same.
-- A problem's row carries the name most of its waiting climbs carry, spaces at the ends not
-- counted; a blank name counts for nothing; of two names equally common, the first in sort
-- order.
do $$
declare
    v_p1 uuid := public._t_person();
    v_p2 uuid := public._t_person();
    v_p3 uuid := public._t_person();
    v_p4 uuid := public._t_person();
    v_a  constant text := repeat('a', 64);
    v_b  constant text := repeat('b', 64);
    v_c  constant text := repeat('c', 64);
    v_row  record;
    v_got  jsonb := '[]'::jsonb;
    v_want jsonb;
begin
    perform public._t_wait(v_p1, 7, 40, v_a, 'Alpha');
    perform public._t_wait(v_p2, 7, 40, v_a, 'Alpha');
    perform public._t_wait(v_p1, 7, 40, v_b, 'Zulu');
    perform public._t_wait(v_p1, 7, 40, v_b, 'Echo');
    perform public._t_wait(v_p1, 7, 40, v_b, '');
    perform public._t_wait(v_p1, 7, 40, v_b, '   ');
    perform public._t_wait(v_p1, 7, 40, v_b, '');
    perform public._t_wait(v_p1, 7, 40, v_c, 'charlie');
    perform public._t_wait(v_p1, 7, 40, v_c, '  Charlie ');
    perform public._t_wait(v_p3, 7, 40, v_c, 'Charlie');
    perform public._t_wait(v_p4, 3, 40, v_a, '');
    perform public._t_wait(v_p4, 7, 25, v_a, 'Alpha at 25');

    -- Read in the order the view gives its rows.
    for v_row in select * from public.logbook_import_most_waited loop
        v_got := v_got || jsonb_build_array(jsonb_build_array(
            v_row.layout_id, v_row.angle, v_row.problem_name, v_row.hold_key, v_row.people, v_row.climbs));
    end loop;
    v_want := jsonb_build_array(
        jsonb_build_array(7, 40, 'Charlie',     v_c, 2, 3),
        jsonb_build_array(7, 40, 'Alpha',       v_a, 2, 2),
        jsonb_build_array(7, 40, 'Echo',        v_b, 1, 5),
        jsonb_build_array(3, 40, '',            v_a, 1, 1),
        jsonb_build_array(7, 25, 'Alpha at 25', v_a, 1, 1));
    assert v_got = v_want,
        'FAIL: (V2) the view does not list the waiting problems with these names and counts in this order: ' || v_got::text;
    raise notice 'PASS: (V2) one row per board, angle and fingerprint with the name most climbs carry; people and climbs are counted apart; most people first, then most climbs, then board, angle and fingerprint';
end $$;

-- (V3) Locked. anon and a signed-in person are refused on the view and on the waiting table,
-- the person with climbs of their own waiting included. And the view does not read with its
-- owner's rights: were SELECT on the view granted to a client role by mistake, the read would
-- still be refused, at the waiting table; were the table granted too, row level security,
-- which has no policy there, would still give no rows.
do $$
declare
    v_p    uuid;
    v_role text;
    v_rel  text;
    v_n    bigint;
begin
    select w.user_id into v_p from public.logbook_import_waiting w limit 1;
    assert v_p is not null and (select count(*) from public.logbook_import_most_waited) = 5,
        'FAIL: (V3) nothing waits, so this block shows nothing';

    foreach v_role in array array['anon', 'authenticated'] loop
        foreach v_rel in array array['public.logbook_import_most_waited', 'public.logbook_import_waiting'] loop
            perform set_config('test.uid', v_p::text, true);
            execute format('set local role %I', v_role);
            begin
                execute format('select count(*) from %s', v_rel) into v_n;
                raise exception 'FAIL: (V3) % read % (% rows)', v_role, v_rel, v_n;
            exception when insufficient_privilege then null;
            end;
            reset role;
        end loop;
    end loop;

    -- The mistaken grant on the view alone.
    grant select on public.logbook_import_most_waited to anon, authenticated;
    foreach v_role in array array['anon', 'authenticated'] loop
        execute format('set local role %I', v_role);
        begin
            select count(*) into v_n from public.logbook_import_most_waited;
            raise exception 'FAIL: (V3) with SELECT on the view alone, % read % rows through it', v_role, v_n;
        exception when insufficient_privilege then
            assert sqlerrm like '%logbook_import_waiting%',
                'FAIL: (V3) the read was refused, but not at the waiting table: ' || sqlerrm;
        end;
        reset role;
    end loop;

    -- The mistaken grant on the table as well.
    grant select on public.logbook_import_waiting to anon, authenticated;
    foreach v_role in array array['anon', 'authenticated'] loop
        execute format('set local role %I', v_role);
        select count(*) into v_n from public.logbook_import_most_waited;
        reset role;
        assert v_n = 0, format('FAIL: (V3) with SELECT on the view and the table, %s read %s rows through the view', v_role, v_n);
    end loop;

    revoke all on public.logbook_import_most_waited, public.logbook_import_waiting from anon, authenticated;
    perform set_config('test.uid', '', true);
    assert not has_table_privilege('authenticated', 'public.logbook_import_most_waited', 'select')
       and not has_table_privilege('anon', 'public.logbook_import_waiting', 'select'),
        'FAIL: (V3) the test left its grants behind';
    assert (select count(*) from public.logbook_import_most_waited) = 5,
        'FAIL: (V3) the table owner no longer reads the five rows';
    raise notice 'PASS: (V3) anon and a signed-in person cannot read the view or the waiting table; a mistaken grant on the view is still refused at the table, and one on both still gives no rows; the owner reads every row';
end $$;

-- (V4) The list follows the waiting table. One of the two people who wait for A deletes their
-- account, and their waiting climb goes with it (0024's foreign key): A is now waited for by
-- one person with one climb, and takes its place among the three such problems, which come in
-- the order of board, angle and fingerprint.
do $$
declare
    v_a    constant text := repeat('a', 64);
    v_gone uuid;
    v_row  record;
    v_got  jsonb := '[]'::jsonb;
begin
    select w.user_id into v_gone
    from public.logbook_import_waiting w
    where w.layout_id = 7 and w.angle = 40 and w.hold_key = v_a
      and (select count(*) from public.logbook_import_waiting o where o.user_id = w.user_id) = 1;
    assert v_gone is not null, 'FAIL: (V4) the person who waits for A alone was not found';
    delete from auth.users where id = v_gone;

    for v_row in select * from public.logbook_import_most_waited loop
        v_got := v_got || jsonb_build_array(jsonb_build_array(
            v_row.layout_id, v_row.angle, v_row.problem_name, left(v_row.hold_key, 1), v_row.people, v_row.climbs));
    end loop;
    assert v_got = jsonb_build_array(
            jsonb_build_array(7, 40, 'Charlie',     'c', 2, 3),
            jsonb_build_array(7, 40, 'Echo',        'b', 1, 5),
            jsonb_build_array(3, 40, '',            'a', 1, 1),
            jsonb_build_array(7, 25, 'Alpha at 25', 'a', 1, 1),
            jsonb_build_array(7, 40, 'Alpha',       'a', 1, 1)),
        'FAIL: (V4) after an account was deleted the view does not list what still waits, in order: ' || v_got::text;
    raise notice 'PASS: (V4) when an account is deleted its waiting climbs leave the list, and problems with the same counts come in the order of board, angle and fingerprint';
end $$;

-- (V5) The order among problems with the same counts, at a size where it could go wrong. Sixty
-- more problems wait, each for one person, half of them with one climb and half with two, on
-- two boards at two angles, their fingerprints in no order. Read as the dashboard reads it,
-- with no ORDER BY of its own, the view gives most people first, then most climbs, and every
-- run of problems with the same counts in the order of board, angle and fingerprint. (A
-- handful of rows with the same counts come out in the order they went in, whatever the view
-- says; this many do not, so this is where a missing last sort key would show.)
do $$
declare
    v_p     uuid := public._t_person();
    v_i     int;
    v_row   record;
    v_prev  record;
    v_first boolean := true;
    v_n     int := 0;
    v_ties  int := 0;
begin
    assert (select count(*) from public.logbook_import_most_waited) = 5,
        'FAIL: (V5) the list does not start from the five problems (V4) left';
    for v_i in 1..60 loop
        perform public._t_wait(v_p,
                               case when v_i % 3 = 0 then 3 else 7 end,
                               case when v_i % 4 < 2 then 40 else 25 end,
                               encode(sha256(convert_to('v5 problem ' || v_i, 'UTF8')), 'hex'),
                               'Problem ' || v_i)
        from generate_series(1, 1 + v_i % 2);
    end loop;

    for v_row in select * from public.logbook_import_most_waited loop
        v_n := v_n + 1;
        if not v_first then
            assert (v_prev.people, v_prev.climbs) >= (v_row.people, v_row.climbs),
                format('FAIL: (V5) row %s (%s people, %s climbs) comes after a row with %s people and %s climbs',
                       v_n, v_row.people, v_row.climbs, v_prev.people, v_prev.climbs);
            if (v_prev.people, v_prev.climbs) = (v_row.people, v_row.climbs) then
                v_ties := v_ties + 1;
                assert (v_prev.layout_id, v_prev.angle, v_prev.hold_key) < (v_row.layout_id, v_row.angle, v_row.hold_key),
                    format('FAIL: (V5) two problems with the same counts are not in the order of board, angle and fingerprint: row %s (%s, %s, %s) comes after (%s, %s, %s)',
                           v_n, v_row.layout_id, v_row.angle, left(v_row.hold_key, 8),
                           v_prev.layout_id, v_prev.angle, left(v_prev.hold_key, 8));
            end if;
        end if;
        v_prev := v_row;
        v_first := false;
    end loop;
    assert v_n = 65, 'FAIL: (V5) the view lists ' || v_n || ' problems, not the 65 that wait';
    -- 30 problems with one person and two climbs, 33 with one person and one climb.
    assert v_ties = 29 + 32, 'FAIL: (V5) ' || v_ties || ' neighbouring rows have the same counts, not the 61 this block was built to have';

    -- Leave the list as (V4) left it.
    delete from auth.users where id = v_p;
    assert (select count(*) from public.logbook_import_most_waited) = 5,
        'FAIL: (V5) the block did not leave the list as it found it';
    raise notice 'PASS: (V5) with 65 problems waiting the view reads most people first, then most climbs, and its 61 pairs of neighbours with the same counts are all in the order of board, angle and fingerprint';
end $$;

-- (V6) Climbs that wait with no fingerprint. A climb may wait under its catalog id alone
-- (S7b), and then the fingerprint says nothing about which problem it is: on one board and at
-- one angle every such climb has the same empty fingerprint. Those climbs are one row for each
-- CATALOG ID, and the row names that id in its last column. A row for a fingerprint leaves the
-- column empty, whatever catalog ids its climbs came with: there the fingerprint is the
-- problem. So a problem that two people wait for by its id stands above one that one person
-- waits for, and the two are not one problem that three people wait for.
-- An EMPTY TEXT where the fingerprint would be is no fingerprint either (the save never parks
-- one, a row written by hand can have it): such climbs, at an angle of their own here, are one
-- row for each catalog id as well, and not one row for all of them.
do $$
declare
    v_p1   uuid := public._t_person();
    v_p2   uuid := public._t_person();
    v_p3   uuid := public._t_person();
    v_k    constant text := repeat('d', 64);
    v_row  record;
    v_got  jsonb := '[]'::jsonb;
    v_ids  jsonb := '[]'::jsonb;
begin
    assert (select count(*) from public.logbook_import_most_waited) = 5,
        'FAIL: (V6) the list does not start from the five problems (V5) left';
    insert into public.logbook_import_waiting (id, user_id, source_catalog_id, layout_id, angle, hold_key, problem_name, climb) values
        (gen_random_uuid(), v_p1, 'v6-two-people', 9, 40, null, 'Waited for by two', '{}'),
        (gen_random_uuid(), v_p2, 'v6-two-people', 9, 40, null, 'Waited for by two', '{}'),
        (gen_random_uuid(), v_p3, 'v6-one-person', 9, 40, null, 'Waited for by one', '{}'),
        (gen_random_uuid(), v_p3, 'v6-one-person', 9, 40, null, 'Waited for by one', '{}'),
        (gen_random_uuid(), v_p3, 'v6-one-person', 9, 25, null, 'The same id at another angle', '{}'),
        -- An empty text for the fingerprint, at 30 degrees.
        (gen_random_uuid(), v_p1, 'v6-empty-two', 9, 30, '', 'An empty text, two people', '{}'),
        (gen_random_uuid(), v_p2, 'v6-empty-two', 9, 30, '', 'An empty text, two people', '{}'),
        (gen_random_uuid(), v_p3, 'v6-empty-one', 9, 30, '', 'An empty text, one person', '{}'),
        -- With a fingerprint, the fingerprint is the problem: two catalog ids and none, one row.
        (gen_random_uuid(), v_p1, 'v6-with-holds-a', 9, 40, v_k, 'Known by its holds', '{}'),
        (gen_random_uuid(), v_p2, 'v6-with-holds-b', 9, 40, v_k, 'Known by its holds', '{}'),
        (gen_random_uuid(), v_p3, null,              9, 40, v_k, 'Known by its holds', '{}');

    -- Read in the order the view gives its rows; board 9 is this block's alone.
    for v_row in select * from public.logbook_import_most_waited loop
        continue when v_row.layout_id <> 9;
        v_got := v_got || jsonb_build_array(jsonb_build_array(
            v_row.angle, v_row.problem_name, v_row.hold_key, v_row.people, v_row.climbs));
        v_ids := v_ids || jsonb_build_array(to_jsonb(v_row) -> 'source_catalog_id');
    end loop;
    assert v_got = jsonb_build_array(
            jsonb_build_array(40, 'Known by its holds',           v_k,  3, 3),
            jsonb_build_array(30, 'An empty text, two people',    '',   2, 2),
            jsonb_build_array(40, 'Waited for by two',            null, 2, 2),
            jsonb_build_array(40, 'Waited for by one',            null, 1, 2),
            jsonb_build_array(25, 'The same id at another angle', null, 1, 1),
            jsonb_build_array(30, 'An empty text, one person',    '',   1, 1)),
        'FAIL: (V6) climbs that wait with no fingerprint, or with an empty text for it, are not one row for each catalog id, most people first: ' || v_got::text;
    assert v_ids = '[null, "v6-empty-two", "v6-two-people", "v6-one-person", "v6-one-person", "v6-empty-one"]'::jsonb,
        'FAIL: (V6) a row for climbs with no fingerprint does not name their catalog id in source_catalog_id, or a row for a fingerprint names one: '
        || v_ids::text;

    delete from auth.users where id in (v_p1, v_p2, v_p3);
    assert (select count(*) from public.logbook_import_most_waited) = 5,
        'FAIL: (V6) the block did not leave the list as it found it';
    raise notice 'PASS: (V6) climbs that wait with no fingerprint, or with an empty text for it, are one row for each catalog id, named in the row''s last column, and a problem two people wait for by its id stands above one that one person waits for; climbs with a fingerprint are one row for the fingerprint, whatever their catalog ids';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (S) The save: public.logbook_import_save(request, climbs, left out).
--
-- The import service hands over the climbs of one import request in one call, and the function
-- turns them into logbook rows and waiting climbs, all or nothing. Every block below calls it
-- the way the import service does: as a signed-in account (the role `authenticated`) whose id
-- the config row names. Whatever it writes to `ascents` goes through the three triggers on that
-- table (the pin, 0002's updated_at and 0012's nudge) and under 0002's unique index: nothing
-- here writes around them.
--
-- Every climb and every number below is made up.

-- The import service's account for all of (S): an ordinary account that the config row names,
-- as the owner sets it by hand.
insert into auth.users (id) values ('5e000000-0000-4000-8000-0000000000ff');
update public.logbook_import_config set service_user_id = '5e000000-0000-4000-8000-0000000000ff' where id;

create function public._t_svc() returns uuid
    language sql immutable
as $f$ select '5e000000-0000-4000-8000-0000000000ff'::uuid $f$;

-- A problem in the catalog, with a name and an id of its own.
create function public._t_problem(p_grade text default '6B+', p_board int default 7, p_angle int default 40) returns text
    language plpgsql
as $f$
declare v_id text := 'save-' || gen_random_uuid()::text;
begin
    insert into public.catalog_problems (source_catalog_id, layout_id, angle, name, grade)
    values (v_id, p_board, p_angle, 'Catalog name ' || right(v_id, 6), p_grade);
    return v_id;
end $f$;

-- An import request that has been picked up and is running, made by hand as the owner.
create function public._t_running(p_person uuid) returns uuid
    language plpgsql
as $f$
declare v_id uuid := gen_random_uuid();
begin
    insert into public.logbook_import_jobs (id, user_id, status, stage, claimed_at, heartbeat_at)
    values (v_id, p_person, 'running', 'saving', now(), now());
    return v_id;
end $f$;

-- One climb as the import service sends it. Board 7 at 40 degrees unless p_more says otherwise;
-- p_more also carries whatever a scenario sets (stars, comment, voted_grade, day_start, ...).
create function public._t_entry(p_entry bigint, p_kind text, p_problem text, p_date timestamptz,
                                p_tries int default 1, p_more jsonb default '{}') returns jsonb
    language sql
as $f$
    select jsonb_build_object(
        'entry_id', p_entry, 'kind', p_kind, 'source_catalog_id', p_problem,
        'layout_id', 7, 'angle', 40, 'hold_key', repeat('0', 64), 'name', 'The name the import carries',
        'voted_grade', null, 'date', p_date, 'tries', p_tries, 'stars', 0, 'comment', '',
        'day_start', null, 'foot_rule', null) || p_more
$f$;

-- The save, called by the import service's account.
create function public._t_save(p_job uuid, p_rows jsonb, p_left_out int default 0) returns jsonb
    language plpgsql
as $f$
declare v jsonb;
begin
    perform set_config('test.uid', public._t_svc()::text, true);
    set local role authenticated;
    v := public.logbook_import_save(p_job, p_rows, p_left_out);
    reset role;
    perform set_config('test.uid', '', true);
    return v;
end $f$;

-- The save, called by anyone at all. Hands back 'answered: <the answer>', or
-- '<SQLSTATE>: <message>' when the call raised.
create function public._t_save_as(p_uid uuid, p_role text, p_job uuid, p_rows jsonb, p_left_out int default 0) returns text
    language plpgsql
as $f$
declare v jsonb; v_state text; v_msg text;
begin
    perform set_config('test.uid', coalesce(p_uid::text, ''), true);
    execute format('set local role %I', p_role);
    begin
        v := public.logbook_import_save(p_job, p_rows, p_left_out);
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

-- Everything a save may touch, row for row, as the table owner sees it. A climb comes with the
-- place its row is stored at (ctid) and the transaction that wrote it (xmin): a row that is
-- written again moves, also when every value stays the same. Equal before and after therefore
-- means that nothing was written at all.
create function public._t_all() returns jsonb
    language sql
as $f$
    select jsonb_build_object(
        'ascents',    (select coalesce(jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text)
                                                 order by a.id), '[]'::jsonb)
                       from public.ascents a),
        'waiting',    (select coalesce(jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id), '[]'::jsonb)
                       from public.logbook_import_waiting w),
        'jobs',       (select coalesce(jsonb_agg(to_jsonb(j) || jsonb_build_object('ctid', j.ctid::text) order by j.id), '[]'::jsonb)
                       from public.logbook_import_jobs j),
        'config',     (select to_jsonb(c) from public.logbook_import_config c),
        'broadcasts', (select count(*) from realtime.messages),
        'posts',      (select count(*) from net._test_calls))
$f$;

-- The climbs of a person that do NOT carry the mark, exactly as stored: every column, the place
-- the row is stored at and the transaction that wrote it. Equal before and after a save means
-- that not one of them was written, not even with the values it already had.
create function public._t_by_hand(p_person uuid) returns jsonb
    language sql
as $f$
    select coalesce(jsonb_object_agg(a.id, to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text)),
                    '{}'::jsonb)
    from public.ascents a
    where a.user_id = p_person and not a.imported
$f$;

-- What a person's logbook holds of one problem, oldest first: sent or not, the tries, the mark
-- and whether the row is deleted.
create function public._t_on(p_person uuid, p_problem text) returns jsonb
    language sql
as $f$
    select coalesce(jsonb_agg(jsonb_build_object('sent', a.sent, 'tries', a.tries, 'imported', a.imported,
                                                 'deleted', a.deleted)
                              order by a.date, a.sent, a.tries, a.deleted), '[]'::jsonb)
    from public.ascents a
    where a.user_id = p_person and a.source_catalog_id = p_problem
$f$;

-- A climb logged by hand: written by the person through the API's role, so that the pin, 0002's
-- trigger and 0012's nudge all see it as the app's own write.
create function public._t_hand(p_person uuid, p_problem text, p_date timestamptz,
                               p_sent boolean default true, p_tries int default 1) returns uuid
    language plpgsql
as $f$
declare v_id uuid := gen_random_uuid();
begin
    perform public._t_as(p_person, format(
        'insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, problem_grade, voted_grade, '
        '                            tries, stars, comment, sent, board_layout_id) '
        'values (%L, %L, %L, %L, %L, %L, %L, %s, 2, %L, %L, 7)',
        v_id, p_person, p_date, p_problem, 'Logged by hand', '6A', '6A', p_tries, 'my own words', p_sent));
    return v_id;
end $f$;

-- The topics of the broadcasts recorded since the last call, in the order they were sent.
-- Reading them forgets them.
create function public._t_topics() returns text[]
    language plpgsql
as $f$
declare v text[];
begin
    select coalesce(array_agg(m.topic order by m.id), '{}') into v from realtime.messages m;
    delete from realtime.messages;
    return v;
end $f$;

-- The id of an imported send and of a waiting climb, as this file works it out a second time:
-- a UUIDv5 in the import's namespace over the config row's secret, the person and the entry
-- (S16). The table owner reads the secret here. No client role can (S17).
create function public._t_entry_id(p_person uuid, p_entry bigint) returns uuid
    language sql
as $f$
    select extensions.uuid_generate_v5(
        'ffece1de-94a8-413c-b2db-baa750045ac6'::uuid,
        (select c.id_secret::text from public.logbook_import_config c where c.id) || '|' || p_person::text || '|' || p_entry::text)
$f$;

-- (S0) What is there: ONE function of that name, from a request id, a list of climbs and a
-- number to jsonb. It runs with its owner's rights (it writes tables no client role may write,
-- and the pin lets the mark through for the owner of `ascents` only), with an empty
-- search_path, and it answers for a missing argument itself instead of returning nothing. It
-- carries a statement timeout of its own, as a setting of the function: the API reads that
-- setting off the function and applies it to the call, which would otherwise run under the few
-- seconds a signed-in caller gets. PUBLIC and anon may not execute it. `authenticated` may: the
-- import service signs in as an ordinary account, and the function itself lets one account in
-- (S2).
do $$
begin
    assert to_regprocedure('public.logbook_import_save(uuid, jsonb, integer)') is not null,
        'FAIL: (S0) there is no public.logbook_import_save(uuid, jsonb, integer)';
    assert (select count(*) from pg_proc p
            where p.pronamespace = 'public'::regnamespace and p.proname = 'logbook_import_save') = 1,
        'FAIL: (S0) there is more than one logbook_import_save';
    assert (select pg_get_function_identity_arguments(p.oid) = 'p_job uuid, p_rows jsonb, p_left_out integer'
                   and p.prorettype = 'jsonb'::regtype and p.provolatile = 'v' and not p.proisstrict
            from pg_proc p where p.oid = 'public.logbook_import_save(uuid, jsonb, integer)'::regprocedure),
        'FAIL: (S0) logbook_import_save is not a volatile function of (p_job uuid, p_rows jsonb, p_left_out integer) to jsonb that answers for a missing argument';
    assert (select p.prosecdef
                   and p.proowner = (select c.relowner from pg_class c where c.oid = 'public.ascents'::regclass)
            from pg_proc p where p.oid = 'public.logbook_import_save(uuid, jsonb, integer)'::regprocedure),
        'FAIL: (S0) logbook_import_save does not run with the rights of the owner of the logbook''s table';
    assert (select p.proconfig = array['search_path=""', 'statement_timeout=120s']
            from pg_proc p where p.oid = 'public.logbook_import_save(uuid, jsonb, integer)'::regprocedure),
        'FAIL: (S0) the settings of logbook_import_save are not an empty search_path and a statement timeout of 120 seconds: '
        || coalesce((select p.proconfig::text from pg_proc p
                     where p.oid = 'public.logbook_import_save(uuid, jsonb, integer)'::regprocedure), '<none>');
    assert not has_function_privilege('anon', 'public.logbook_import_save(uuid, jsonb, integer)', 'execute')
       and not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                       where p.oid = 'public.logbook_import_save(uuid, jsonb, integer)'::regprocedure and a.grantee = 0),
        'FAIL: (S0) PUBLIC or anon holds EXECUTE on logbook_import_save';
    assert has_function_privilege('authenticated', 'public.logbook_import_save(uuid, jsonb, integer)', 'execute'),
        'FAIL: (S0) a signed-in account, which is what the import service is, may not execute logbook_import_save';

    -- What every save below writes through: the three triggers on `ascents`, all switched on,
    -- and 0002's unique index on the rows that are not sends.
    assert (select array_agg(t.tgname::text order by t.tgname) from pg_trigger t
            where t.tgrelid = 'public.ascents'::regclass and not t.tgisinternal and t.tgenabled = 'O')
           = array['ascents_emit_activity', 'ascents_pin_imported', 'ascents_set_updated_at'],
        'FAIL: (S0) the triggers on ascents are not 0002''s, 0012''s and the pin, all three switched on: the saves below would write around one of them';
    assert (select i.indisunique and i.indisvalid and i.indisready and i.indpred is not null
            from pg_index i where i.indexrelid = to_regclass('public.ascents_unsent_attempt_key')),
        'FAIL: (S0) 0002''s unique index on the rows that are not sends is not in place';
    raise notice 'PASS: (S0) one logbook_import_save(uuid, jsonb, integer): SECURITY DEFINER as the owner of the logbook''s table, an empty search_path, its own statement timeout of 120 seconds; closed to PUBLIC and anon, open to a signed-in caller; the three triggers on ascents and the unique index are in place for every save that follows';
end $$;

-- (S0b) The list of climbs that the rules work on is made in ONE place, for the save and for
-- the release alike: logbook_import_new_list(). It is a temporary table that goes with the
-- transaction, with these 24 columns, in this order, of these types, every one of them free to
-- be empty; the five that the rules fill in start out as the rules expect them (nothing worked
-- out, not held, not there). Made a second time in one transaction, it is empty again.
-- No other function makes a temporary table: the save and the release call this one, and fill
-- the list by naming its columns. So the two cannot hand the rules lists of different shapes.
-- It runs as whoever calls it, and no client role may execute it.
do $$
declare
    v_shape text;
    v_names text[];
    v_fn    text;
begin
    assert to_regprocedure('public.logbook_import_new_list()') is not null,
        'FAIL: (S0b) there is no public.logbook_import_new_list()';
    assert (select p.prorettype = 'void'::regtype and p.provolatile = 'v' and not p.prosecdef
                   and p.proconfig = array['search_path=""']
            from pg_proc p where p.oid = 'public.logbook_import_new_list()'::regprocedure),
        'FAIL: (S0b) logbook_import_new_list is not a volatile function that runs as whoever calls it, with an empty search_path';
    assert not has_function_privilege('anon', 'public.logbook_import_new_list()', 'execute')
       and not has_function_privilege('authenticated', 'public.logbook_import_new_list()', 'execute')
       and not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                       where p.oid = 'public.logbook_import_new_list()'::regprocedure and a.grantee = 0),
        'FAIL: (S0b) PUBLIC, anon or a signed-in account may execute logbook_import_new_list';

    assert to_regclass('pg_temp._logbook_import_climbs') is null,
        'FAIL: (S0b) a list is there before one was made: a list outlived its transaction';
    perform public.logbook_import_new_list();
    select string_agg(format('%s %s%s%s%s', a.attname, format_type(a.atttypid, a.atttypmod),
                             case when a.attnotnull then ' not null' else '' end,
                             case when a.attcollation not in (0, (select c.oid from pg_collation c where c.collname = 'default'))
                                  then ' collated' else '' end,
                             coalesce(' default ' || pg_get_expr(d.adbin, d.adrelid), '')),
                      ', ' order by a.attnum)
    into v_shape
    from pg_attribute a
    left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
    where a.attrelid = 'pg_temp._logbook_import_climbs'::regclass and a.attnum > 0 and not a.attisdropped;
    assert v_shape = 'entry_id bigint, kind text, source_catalog_id text, layout_id integer, angle integer, hold_key text, '
                     'name text, voted_grade text, date timestamp with time zone, tries integer, stars integer, comment text, '
                     'day_start timestamp with time zone, foot_rule text, in_catalog boolean, catalog_name text, '
                     'catalog_grade text, board integer, entry_uuid uuid, utc_day date, day_from timestamp with time zone, '
                     'held boolean default false, row_tries integer, there boolean default false',
        'FAIL: (S0b) the list is not made with its 24 columns, in their order, of their types, each free to be empty, and with the two defaults: ' || v_shape;
    assert (select c.relpersistence = 't' from pg_class c where c.oid = 'pg_temp._logbook_import_climbs'::regclass),
        'FAIL: (S0b) the list is not a temporary table';

    -- A row that names only some columns starts out as the rules expect it.
    insert into pg_temp._logbook_import_climbs (entry_id, kind) values (1, 'send');
    assert (select i.utc_day is null and i.day_from is null and i.held = false and i.row_tries is null and i.there = false
            from pg_temp._logbook_import_climbs i),
        'FAIL: (S0b) the five columns the rules fill in do not start out as empty, empty, false, empty, false';
    -- Made again in the same transaction, the list is empty.
    perform public.logbook_import_new_list();
    assert (select count(*) from pg_temp._logbook_import_climbs) = 0,
        'FAIL: (S0b) a list made a second time in one transaction still has the rows of the first';

    -- One place: no other function makes a temporary table, and the two callers fill the list
    -- by naming its columns.
    select array_agg(p.proname::text order by p.proname::text collate "C") into v_names
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.proname !~ '^_t_'
      and p.prosrc ~* 'create\s+((local|global)\s+)?(temp|temporary)\s+table';
    assert v_names = array['logbook_import_new_list'],
        'FAIL: (S0b) a function other than logbook_import_new_list makes a temporary table: ' || coalesce(v_names::text, 'none makes one');
    foreach v_fn in array array['public.logbook_import_save(uuid, jsonb, integer)', 'public.logbook_import_release_waiting()'] loop
        assert (select p.prosrc ~ 'perform public\.logbook_import_new_list\(\);\s+insert into pg_temp\._logbook_import_climbs\s*\(\s*entry_id,'
                from pg_proc p where p.oid = v_fn::regprocedure),
            format('FAIL: (S0b) %s does not make its list with logbook_import_new_list() and fill it by naming the columns', v_fn);
    end loop;
end $$;
-- The list went with the transaction that made it.
do $$
begin
    assert to_regclass('pg_temp._logbook_import_climbs') is null,
        'FAIL: (S0b) the list outlived the transaction that made it';
    raise notice 'PASS: (S0b) the list of climbs is made in one place, logbook_import_new_list(): a temporary table of 24 columns that goes with its transaction, every column free to be empty and the five the rules fill in starting out empty or false; empty again when made a second time; no other function makes a temporary table, the save and the release call this one and fill the list by naming its columns; no client role may execute it';
end $$;

-- (S1) A save with no climbs is a finished import. The answer says ok with four zero counts,
-- and the request row reads the same: succeeded, no stage, no code, the four counts, an ending
-- time, and not yet seen by its person. The number the import service says it left out is
-- passed through as it came. No climb and no waiting climb is written, the owner is told
-- nothing (a success is silent), and the person's own screen gets its one nudge.
do $$
declare
    v_p      uuid := public._t_person();
    v_q      uuid := public._t_person();
    v_job    uuid := public._t_running(v_p);
    v_job_q  uuid := public._t_running(v_q);
    v_before jsonb;
    v_got    jsonb;
    v_row    public.logbook_import_jobs;
    v_topics text[];
begin
    perform public._t_topics();
    v_before := public._t_all();

    v_got := public._t_save(v_job, '[]'::jsonb, 0);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 0, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S1) a save with no climbs did not answer ok with four zero counts: ' || v_got::text;
    select j.* into v_row from public.logbook_import_jobs j where j.id = v_job;
    assert v_row.status = 'succeeded' and v_row.stage is null and v_row.code is null
       and v_row.counts = '{"added": 0, "already_there": 0, "waiting": 0, "left_out": 0}'::jsonb
       and v_row.finished_at = now() and v_row.heartbeat_at = now() and v_row.removed_at is null and not v_row.seen,
        'FAIL: (S1) after a save with no climbs the request row is not succeeded, without a stage, with four zero counts, ended now and not yet seen: '
        || to_jsonb(v_row)::text;
    v_topics := public._t_topics();
    assert v_topics = array['logbook-import:' || v_p::text],
        'FAIL: (S1) a save with no climbs did not send exactly the one nudge to its person''s own screen: ' || v_topics::text;

    v_got := public._t_save(v_job_q, '[]'::jsonb, 4);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 0, "waiting": 0, "left_out": 4}'::jsonb,
        'FAIL: (S1) the number left out was not passed through: ' || v_got::text;
    assert (select j.counts = '{"added": 0, "already_there": 0, "waiting": 0, "left_out": 4}'::jsonb and j.status = 'succeeded'
            from public.logbook_import_jobs j where j.id = v_job_q),
        'FAIL: (S1) the request row does not carry the number left out';
    perform public._t_topics();

    assert (public._t_all() - 'jobs') = (v_before - 'jobs'),
        'FAIL: (S1) a save with no climbs wrote a climb, a waiting climb or the config row, or posted to the owner';
    raise notice 'PASS: (S1) a save with no climbs ends its request as succeeded with four zero counts and passes the number left out through; nothing else is written, the owner is not told, the person''s screen is nudged once';
end $$;

-- (S2) Only the import service. Everyone else is refused before a row is read: the person whose
-- request it is, another signed-in account, a signed-in caller with no user id. anon and the
-- service role are stopped at the grant in this harness; handed EXECUTE, as a hosted project's
-- defaults hand it to the service role, they are refused by the function itself, having no user
-- id. And while the config row names nobody, the account that was the import service is refused
-- like the rest. With climbs or without, none of these calls writes anything: the request is
-- still running afterwards, and the import service's own call then goes through.
do $$
declare
    v_p      uuid := public._t_person();
    v_other  uuid := public._t_person();
    v_prob   text := public._t_problem();
    v_job    uuid := public._t_running(v_p);
    v_rows   jsonb := jsonb_build_array(public._t_entry(1, 'send', v_prob, now() - interval '1 day'));
    v_list   jsonb;
    v_before jsonb;
    v_got    text;
    r        record;
begin
    v_before := public._t_all();
    foreach v_list in array array[v_rows, '[]'::jsonb] loop
        for r in select * from (values (v_p,        'the person whose request it is'),
                                       (v_other,    'another signed-in account'),
                                       (null::uuid, 'a signed-in caller with no user id')) as c(uid, who)
        loop
            v_got := public._t_save_as(r.uid, 'authenticated', v_job, v_list);
            assert v_got = '42501: not the import service',
                format('FAIL: (S2) %s called the save (%s climbs): %s', r.who, jsonb_array_length(v_list), v_got);
        end loop;

        v_got := public._t_save_as(null, 'anon', v_job, v_list);
        assert v_got = '42501: permission denied for function logbook_import_save',
            'FAIL: (S2) anon was not stopped at the grant: ' || v_got;
        v_got := public._t_save_as(null, 'service_role', v_job, v_list);
        assert v_got = '42501: permission denied for function logbook_import_save',
            'FAIL: (S2) the service role, which holds no EXECUTE in this harness, was not stopped at the grant: ' || v_got;

        grant execute on function public.logbook_import_save(uuid, jsonb, int) to anon, service_role;
        v_got := public._t_save_as(null, 'anon', v_job, v_list);
        assert v_got = '42501: not the import service',
            'FAIL: (S2) with EXECUTE handed to it, anon was not refused by the function itself: ' || v_got;
        v_got := public._t_save_as(null, 'service_role', v_job, v_list);
        assert v_got = '42501: not the import service',
            'FAIL: (S2) with EXECUTE handed to it, the service role was not refused by the function itself: ' || v_got;
        revoke execute on function public.logbook_import_save(uuid, jsonb, int) from anon, service_role;

        update public.logbook_import_config set service_user_id = null where id;
        v_got := public._t_save_as(public._t_svc(), 'authenticated', v_job, v_list);
        assert v_got = '42501: not the import service',
            'FAIL: (S2) while the config row names nobody, the account that was the import service called the save: ' || v_got;
        update public.logbook_import_config set service_user_id = public._t_svc() where id;
    end loop;
    assert public._t_all() = v_before,
        'FAIL: (S2) a call that was refused wrote something';
    assert not has_function_privilege('anon', 'public.logbook_import_save(uuid, jsonb, integer)', 'execute')
       and not has_function_privilege('service_role', 'public.logbook_import_save(uuid, jsonb, integer)', 'execute'),
        'FAIL: (S2) the test left its grants behind';

    assert (select j.status = 'running' from public.logbook_import_jobs j where j.id = v_job),
        'FAIL: (S2) the request is no longer running after the refused calls';
    assert public._t_save(v_job, '[]'::jsonb) ->> 'result' = 'ok',
        'FAIL: (S2) after the refused calls the import service could not save the request';
    perform public._t_topics();
    raise notice 'PASS: (S2) NAMED SAFETY PROPERTY (the save''s part of it): no account can change another''s climbs through the save. Its own person, another account, a caller with no user id, anon and the service role are all refused and write nothing; only the account the config row names gets through';
end $$;

-- (S3) NAMED SAFETY PROPERTY: a failed or late save writes nothing. A request that is not
-- running is not an error either: the answer is `gone`, and the line of waiting requests is
-- left as it is. Tried for a request that
--   • the sweep failed because it gave no sign of life for 10 minutes (which stopped the line),
--   • is not there at all, and for no id at all,
--   • is still waiting to be picked up,
--   • already succeeded: a save that is sent a second time adds nothing,
--   • the import service failed itself,
--   • was canceled, or expired,
--   • went with its account, which was deleted while the request ran.
-- Each time the save carries a send the logbook does not have, and each time every climb,
-- waiting climb and request row is afterwards exactly as it was.
do $$
declare
    v_prob   text := public._t_problem();
    v_rows   jsonb := jsonb_build_array(public._t_entry(1, 'send', v_prob, now() - interval '1 day'),
                                        public._t_entry(2, 'tries', v_prob, now() - interval '3 days', 2),
                                        public._t_entry(3, 'send', null, now() - interval '2 days'));
    v_p      uuid;
    v_job    uuid;
    v_before jsonb;
    v_got    jsonb;
    v_what   text;
begin
    -- The sweep first: it tidies every request row there is, so it runs before the others are made.
    v_p := public._t_person();
    perform public._t_hand(v_p, v_prob, now() - interval '5 days');
    v_job := public._t_running(v_p);
    update public.logbook_import_jobs set heartbeat_at = now() - interval '11 minutes' where id = v_job;
    perform public.logbook_import_sweep();
    assert (select j.status = 'failed' and j.code = 'service_error' from public.logbook_import_jobs j where j.id = v_job)
       and (select c.line_stopped and c.stop_reason = 'silent_job' from public.logbook_import_config c),
        'FAIL: (S3) the sweep did not fail the silent request and stop the line, so this block shows nothing';
    v_before := public._t_all();
    v_got := public._t_save(v_job, v_rows);
    assert v_got = '{"result": "gone"}'::jsonb,
        'FAIL: (S3) a save after the sweep failed the request did not answer gone: ' || v_got::text;
    assert public._t_all() = v_before,
        'FAIL: (S3) a save after the sweep failed the request wrote something';
    assert (select count(*) from public.ascents a where a.user_id = v_p and a.imported) = 0
       and (select count(*) from public.logbook_import_waiting w where w.user_id = v_p) = 0,
        'FAIL: (S3) a save after the sweep failed the request left rows behind';
    update public.logbook_import_config set line_stopped = false, stop_reason = null, last_sweep_at = null where id;

    -- No such request, and no id.
    v_before := public._t_all();
    v_got := public._t_save(gen_random_uuid(), v_rows);
    assert v_got = '{"result": "gone"}'::jsonb, 'FAIL: (S3) a save for a request that is not there did not answer gone: ' || v_got::text;
    v_got := public._t_save(null, v_rows);
    assert v_got = '{"result": "gone"}'::jsonb, 'FAIL: (S3) a save with no request id did not answer gone: ' || v_got::text;
    assert public._t_all() = v_before, 'FAIL: (S3) a save for a request that is not there wrote something';

    -- Waiting, ended by the import service, canceled, expired.
    foreach v_what in array array['queued', 'failed', 'canceled', 'expired'] loop
        v_p := public._t_person();
        perform public._t_hand(v_p, v_prob, now() - interval '5 days');
        v_job := gen_random_uuid();
        insert into public.logbook_import_jobs (id, user_id, status, code, finished_at)
        values (v_job, v_p, v_what,
                case v_what when 'failed' then 'login_rejected' when 'canceled' then 'canceled_by_service' end,
                case when v_what <> 'queued' then now() end);
        v_before := public._t_all();
        v_got := public._t_save(v_job, v_rows);
        assert v_got = '{"result": "gone"}'::jsonb,
            format('FAIL: (S3) a save for a request that is %s did not answer gone: %s', v_what, v_got);
        assert public._t_all() = v_before,
            format('FAIL: (S3) a save for a request that is %s wrote something', v_what);
    end loop;

    -- Already succeeded: the same save sent again.
    v_p := public._t_person();
    perform public._t_hand(v_p, v_prob, now() - interval '5 days');
    v_job := public._t_running(v_p);
    v_got := public._t_save(v_job, '[]'::jsonb);
    assert v_got ->> 'result' = 'ok', 'FAIL: (S3) the first save did not go through: ' || v_got::text;
    v_before := public._t_all();
    v_got := public._t_save(v_job, v_rows);
    assert v_got = '{"result": "gone"}'::jsonb,
        'FAIL: (S3) a second save for a request that already succeeded did not answer gone: ' || v_got::text;
    v_got := public._t_save(v_job, '[]'::jsonb);
    assert v_got = '{"result": "gone"}'::jsonb,
        'FAIL: (S3) a second save with no climbs for a request that already succeeded did not answer gone: ' || v_got::text;
    assert public._t_all() = v_before,
        'FAIL: (S3) a second save for a request that already succeeded wrote something';

    -- The account was deleted while its request ran: the request row went with it.
    v_p := public._t_person();
    perform public._t_hand(v_p, v_prob, now() - interval '5 days');
    v_job := public._t_running(v_p);
    delete from auth.users where id = v_p;
    assert not exists (select 1 from public.logbook_import_jobs j where j.id = v_job),
        'FAIL: (S3) the request row did not go with its account, so this block shows nothing';
    v_before := public._t_all();
    v_got := public._t_save(v_job, v_rows);
    assert v_got = '{"result": "gone"}'::jsonb,
        'FAIL: (S3) a save for a request whose account was deleted did not answer gone: ' || v_got::text;
    assert public._t_all() = v_before
       and not exists (select 1 from public.ascents a where a.user_id = v_p)
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (S3) a save for a request whose account was deleted wrote something';

    assert (select not c.line_stopped and c.stop_reason is null from public.logbook_import_config c),
        'FAIL: (S3) a save that answered gone stopped the line';
    perform public._t_topics();
    raise notice 'PASS: (S3) NAMED SAFETY PROPERTY: a failed or late save writes nothing. For a request the sweep failed, one that is not there, still waiting, already succeeded, failed, canceled, expired, or gone with its account, the save answers gone and every row is as it was';
end $$;

-- (S4) What the save is handed must be a list of climbs and a number that is not below zero.
-- Anything else raises (SQLSTATE 22023), for a running request and for one that is not there
-- alike (as the stage and the failure do for a stage or a code they do not know). Nothing is
-- written, the request is still running, and a proper save then goes through.
do $$
declare
    v_p      uuid := public._t_person();
    v_job    uuid := public._t_running(v_p);
    v_before jsonb;
    v_got    text;
    v_list   jsonb;
    v_which  uuid;
begin
    v_before := public._t_all();
    foreach v_which in array array[v_job, gen_random_uuid()] loop
        v_got := public._t_save_as(public._t_svc(), 'authenticated', v_which, null);
        assert v_got like '22023: %', 'FAIL: (S4) a save with no list of climbs at all did not raise 22023: ' || v_got;
        foreach v_list in array array['null'::jsonb, '{}'::jsonb, '{"entry_id": 1}'::jsonb, '"climbs"'::jsonb,
                                      '5'::jsonb, 'true'::jsonb] loop
            v_got := public._t_save_as(public._t_svc(), 'authenticated', v_which, v_list);
            assert v_got like '22023: %',
                format('FAIL: (S4) a save handed %s for its list of climbs did not raise 22023: %s', v_list, v_got);
        end loop;
        v_got := public._t_save_as(public._t_svc(), 'authenticated', v_which, '[]'::jsonb, null);
        assert v_got like '22023: %', 'FAIL: (S4) a save with no number left out did not raise 22023: ' || v_got;
        v_got := public._t_save_as(public._t_svc(), 'authenticated', v_which, '[]'::jsonb, -1);
        assert v_got like '22023: %', 'FAIL: (S4) a save with -1 left out did not raise 22023: ' || v_got;
    end loop;
    assert public._t_all() = v_before, 'FAIL: (S4) a save that raised for what it was handed wrote something';
    assert (select j.status = 'running' from public.logbook_import_jobs j where j.id = v_job),
        'FAIL: (S4) the request is no longer running';
    assert public._t_save(v_job, '[]'::jsonb) ->> 'result' = 'ok',
        'FAIL: (S4) after the refused calls the import service could not save the request';
    perform public._t_topics();
    raise notice 'PASS: (S4) a save that is not handed a list of climbs and a number of 0 or more raises 22023 and writes nothing; the request stays running';
end $$;

-- (S5) The happy path. Three sends on problems the catalog has come in as three logbook rows
-- that carry the mark. Each row has the catalog's name, grade and board, not what the import
-- carried for them; the climb's own date, tries, stars and comment; the grade the person voted,
-- or the catalog's where they voted none; it is a send, and not deleted. The counts say 3
-- added, and the number left out is the one that was passed.
-- The rows went through the triggers on `ascents`: the mark is on them (the pin lets the write
-- of the table's owner through), and updated_at is this transaction's time (0002's trigger).
-- The person reads them as their own through the API, the mark included. Nobody else does.
do $$
declare
    v_p     uuid := public._t_person();
    v_other uuid := public._t_person();
    v_a     text := public._t_problem('6B+', 7);
    v_b     text := public._t_problem('7A', 5);
    v_c     text := public._t_problem('6C', 7);
    v_job   uuid := public._t_running(v_p);
    v_got   jsonb;
    v_row   record;
    v_n     int := 0;
begin
    perform public._t_topics();
    v_got := public._t_save(v_job, jsonb_build_array(
        public._t_entry(101, 'send', v_a, '2026-10-10 15:00:00+00', 2,
                        '{"stars": 4, "comment": "what a line", "voted_grade": "6C"}'),
        public._t_entry(102, 'send', v_b, '2026-10-11 09:30:00+00', 1,
                        '{"stars": 0, "comment": null, "voted_grade": null}'),
        public._t_entry(103, 'send', v_c, '2026-10-12 18:45:00+00', 7,
                        '{"stars": 5, "comment": "", "voted_grade": ""}')), 2);
    assert v_got = '{"result": "ok", "added": 3, "already_there": 0, "waiting": 0, "left_out": 2}'::jsonb,
        'FAIL: (S5) three sends on catalog problems did not answer 3 added: ' || v_got::text;
    assert (select j.status = 'succeeded' and j.stage is null
                   and j.counts = '{"added": 3, "already_there": 0, "waiting": 0, "left_out": 2}'::jsonb
            from public.logbook_import_jobs j where j.id = v_job),
        'FAIL: (S5) the request row does not read succeeded with the four counts';
    assert (select count(*) from public.ascents a where a.user_id = v_p) = 3,
        'FAIL: (S5) the person does not have exactly three climbs';

    for v_row in
        select a.*, c.name as catalog_name, c.grade as catalog_grade, c.layout_id as catalog_board, e.*
        from (values (v_a, '2026-10-10 15:00:00+00'::timestamptz, 2, 4, 'what a line', '6C'),
                     (v_b, '2026-10-11 09:30:00+00'::timestamptz, 1, 0, '',            '7A'),
                     (v_c, '2026-10-12 18:45:00+00'::timestamptz, 7, 5, '',            '6C'))
                 as e(problem, e_date, e_tries, e_stars, e_comment, e_voted)
        join public.catalog_problems c on c.source_catalog_id = e.problem
        left join public.ascents a on a.user_id = v_p and a.source_catalog_id = e.problem
    loop
        assert v_row.id is not null, 'FAIL: (S5) a send did not come in';
        assert v_row.imported and v_row.sent and not v_row.deleted,
            'FAIL: (S5) an imported send is not a marked, live send';
        assert v_row.problem_name = v_row.catalog_name and v_row.problem_name like 'Catalog name %'
           and v_row.problem_grade = v_row.catalog_grade and v_row.board_layout_id = v_row.catalog_board,
            format('FAIL: (S5) an imported send does not carry the catalog''s name, grade and board: %s, %s, board %s',
                   v_row.problem_name, v_row.problem_grade, v_row.board_layout_id);
        assert v_row.date = v_row.e_date and v_row.tries = v_row.e_tries and v_row.stars = v_row.e_stars
           and v_row.comment = v_row.e_comment and v_row.voted_grade = v_row.e_voted,
            format('FAIL: (S5) an imported send does not carry the climb''s date, tries, stars, comment and grade vote: %s',
                   to_jsonb(v_row));
        assert v_row.user_problem_id is null and v_row.updated_at = now(),
            'FAIL: (S5) an imported send names a problem of the person''s own, or 0002''s trigger did not stamp it';
        v_n := v_n + 1;
    end loop;
    assert v_n = 3, 'FAIL: (S5) the three sends were not all looked at';
    assert (select count(distinct a.board_layout_id) from public.ascents a where a.user_id = v_p) = 2,
        'FAIL: (S5) the sends are not on the two boards their problems are on';

    assert public._t_as(v_p, 'select 1 from public.ascents where imported') = 3,
        'FAIL: (S5) the person does not read their three imported climbs, with the mark, through the API';
    assert public._t_as(v_other, 'select 1 from public.ascents') = 0,
        'FAIL: (S5) another account reads the imported climbs';
    assert public._t_topics() = array['logbook-import:' || v_p::text],
        'FAIL: (S5) the save did not send exactly the one nudge to its person''s own screen';
    raise notice 'PASS: (S5) three sends on catalog problems come in as three marked rows with the catalog''s name, grade and board and the climb''s own date, tries, stars, comment and grade vote; the counts say 3 added; the person reads them as their own';
end $$;

-- (S6) One climb that is not well formed, anywhere in the list, refuses the whole save: it
-- raises, not one of the good climbs beside it is written, and the request is still running.
-- Each of these is tried alone, first, in the middle and last among three good climbs (a send
-- and a tries entry in the catalog, and a send that would wait):
--   tries below 1 or missing; stars outside 0 to 5 or missing; no date; a kind that is not
--   `send` or `tries`, or missing; no entry id; an entry id the list already has (also when the
--   two climbs differ); a climb that would wait without its board or its angle; and a climb
--   that would wait with NEITHER a catalog id NOR a fingerprint, an empty text counting as
--   none. (With a catalog id and no fingerprint it waits: S7.) These raise SQLSTATE 22023.
--   A list entry that is not a climb at all, and a value of the wrong type (a word for the
--   tries, a number with a fraction for the stars, a date that is none): these raise too, with
--   whatever SQLSTATE of class 22 reading them gives.
do $$
declare
    v_p      uuid := public._t_person();
    v_prob   text := public._t_problem();
    v_other  text := public._t_problem();
    v_job    uuid := public._t_running(v_p);
    v_day    constant timestamptz := '2026-10-10 15:00:00+00';
    v_good   jsonb;
    v_bad    jsonb;
    v_list   jsonb;
    v_before jsonb;
    v_got    text;
    v_at     int;
    v_cases  int := 0;
    r        record;
begin
    v_good := jsonb_build_array(public._t_entry(1, 'send', v_prob, v_day, 2),
                                public._t_entry(2, 'tries', v_other, v_day, 3),
                                public._t_entry(3, 'send', null, v_day, 1));
    v_before := public._t_all();
    for r in
        select * from (values
            ('tries of 0',                        public._t_entry(9, 'send', v_other, v_day, 0),                       '22023'),
            ('tries below 0',                     public._t_entry(9, 'tries', v_prob, v_day, -3),                      '22023'),
            ('no tries',                          public._t_entry(9, 'send', v_other, v_day) - 'tries',                '22023'),
            ('tries that are null',               public._t_entry(9, 'send', v_other, v_day, null),                    '22023'),
            ('stars of -1',                       public._t_entry(9, 'send', v_other, v_day, 1, '{"stars": -1}'),      '22023'),
            ('stars of 6',                        public._t_entry(9, 'send', v_other, v_day, 1, '{"stars": 6}'),       '22023'),
            ('no stars',                          public._t_entry(9, 'send', v_other, v_day) - 'stars',                '22023'),
            ('no date',                           public._t_entry(9, 'send', v_other, null),                           '22023'),
            ('a date left out',                   public._t_entry(9, 'send', v_other, v_day) - 'date',                 '22023'),
            ('a kind that is neither',            public._t_entry(9, 'flash', v_other, v_day),                         '22023'),
            ('a kind in capitals',                public._t_entry(9, 'SEND', v_other, v_day),                          '22023'),
            ('an empty kind',                     public._t_entry(9, '', v_other, v_day),                              '22023'),
            ('no kind',                           public._t_entry(9, null, v_other, v_day),                            '22023'),
            ('no entry id',                       public._t_entry(null, 'send', v_other, v_day),                       '22023'),
            ('an entry id the list has (same climb)',    public._t_entry(1, 'send', v_prob, v_day, 2),                 '22023'),
            ('an entry id the list has (another climb)', public._t_entry(2, 'send', v_prob, v_day - interval '9 days'), '22023'),
            ('a waiting climb with neither a catalog id nor a fingerprint',
                                                  public._t_entry(9, 'send', null, v_day, 1, '{"hold_key": null}'),    '22023'),
            ('a waiting climb with no catalog id and an empty fingerprint',
                                                  public._t_entry(9, 'send', null, v_day, 1, '{"hold_key": ""}'),      '22023'),
            ('a waiting climb with an empty catalog id and no fingerprint',
                                                  public._t_entry(9, 'tries', '', v_day, 1, '{"hold_key": null}'),     '22023'),
            ('a waiting climb with an empty catalog id and an empty fingerprint',
                                                  public._t_entry(9, 'tries', '', v_day, 1, '{"hold_key": ""}'),       '22023'),
            ('a waiting climb with no angle',     public._t_entry(9, 'tries', null, v_day, 1, '{"angle": null}'),      '22023'),
            ('a waiting climb with a catalog id, no fingerprint and no angle',
                                                  public._t_entry(9, 'send', 'not-in-the-catalog', v_day, 1, '{"hold_key": null, "angle": null}'), '22023'),
            ('a waiting climb with no board',     public._t_entry(9, 'send', 'not-in-the-catalog', v_day, 1, '{"layout_id": null}'), '22023'),
            ('a number in place of a climb',      '5'::jsonb,                                                          '22'),
            ('a text in place of a climb',        '"a climb"'::jsonb,                                                  '22'),
            ('nothing in place of a climb',       'null'::jsonb,                                                       '22'),
            ('a list in place of a climb',        '[1, 2]'::jsonb,                                                     '22'),
            ('a word for the tries',              public._t_entry(9, 'send', v_other, v_day) || '{"tries": "three"}',  '22'),
            ('stars with a fraction',             public._t_entry(9, 'send', v_other, v_day) || '{"stars": 2.5}',      '22'),
            ('a date that is none',               public._t_entry(9, 'send', v_other, v_day) || '{"date": "the day after"}', '22'),
            ('an entry id that is no number',     public._t_entry(9, 'send', v_other, v_day) || '{"entry_id": "abc"}', '22'),
            ('tries beyond what a row can hold',  public._t_entry(9, 'send', v_other, v_day) || '{"tries": 99999999999}', '22')
        ) as c(what, climb, state)
    loop
        for v_at in 0 .. 3 loop
            continue when v_at = 2;   -- first, after the first, and last
            select jsonb_agg(e.v order by e.n) into v_list
            from (select g.v, g.n * 10 as n from jsonb_array_elements(v_good) with ordinality as g(v, n)
                  union all
                  select r.climb, v_at * 10 + 5) e;
            v_got := public._t_save_as(public._t_svc(), 'authenticated', v_job, v_list);
            assert v_got like r.state || '%: %',
                format('FAIL: (S6) a save with %s (placed after %s good climbs) did not raise as it should: %s', r.what, v_at, v_got);
            assert public._t_all() = v_before,
                format('FAIL: (S6) a save with %s wrote something', r.what);
            v_cases := v_cases + 1;
        end loop;
    end loop;
    assert v_cases = 32 * 3, 'FAIL: (S6) not every case was tried: ' || v_cases;
    assert (select j.status = 'running' and j.stage = 'saving' and j.counts is null and j.finished_at is null
            from public.logbook_import_jobs j where j.id = v_job),
        'FAIL: (S6) the request is no longer running as it was';

    -- The three good climbs alone go through, on the same request.
    v_got := public._t_save_as(public._t_svc(), 'authenticated', v_job, v_good);
    assert v_got like 'answered: %' and v_got like '%"result": "ok"%',
        'FAIL: (S6) after the refused saves the good climbs did not go through: ' || v_got;
    perform public._t_topics();
    raise notice 'PASS: (S6) a save with one climb that is not well formed (% kinds of it, at three places in the list) raises, writes not one of the good climbs beside it and leaves the request running', v_cases / 3;
end $$;

-- (S7) A climb on a problem the catalog does not have waits: it is counted as waiting and is
-- not in the logbook. Three ways a problem is not there: the import service gave no catalog
-- id; it gave one the catalog does not know; it gave one of a problem the catalog has marked
-- deleted. The waiting row keeps what a later release needs to find the problem and to apply
-- the same rules: the catalog id when one was given, the board, the angle, the fingerprint, the
-- name and the foot rule of the problem, the start of the person's day, and the climb itself.
-- A second save of the same climbs leaves every waiting row exactly as it was (no second row,
-- nothing written again) and counts them as waiting once more. The owner's list shows them.
do $$
declare
    v_p       uuid := public._t_person();
    v_prob    text := public._t_problem();
    v_retired text := public._t_problem();
    v_job     uuid := public._t_running(v_p);
    v_key     constant text := repeat('a1', 32);
    v_rows    jsonb;
    v_got     jsonb;
    v_before  jsonb;
    w         public.logbook_import_waiting;
begin
    update public.catalog_problems set deleted = true where source_catalog_id = v_retired;
    v_rows := jsonb_build_array(
        public._t_entry(201, 'send', null, '2026-10-10 15:00:00+00', 3,
            jsonb_build_object('layout_id', 5, 'angle', 25, 'hold_key', v_key, 'name', 'Not in the catalog yet',
                               'voted_grade', '7A+', 'stars', 4, 'comment', 'hard',
                               'day_start', '2026-10-09 22:00:00+00', 'foot_rule', 'Feet follow hands')),
        public._t_entry(202, 'tries', 'no-such-problem', '2026-10-11 16:20:00+00', 2,
            '{"comment": null, "voted_grade": null, "name": null}'),
        public._t_entry(203, 'send', v_retired, '2026-10-12 12:00:00+00'),
        public._t_entry(204, 'send', v_prob, '2026-10-12 13:00:00+00'));

    v_got := public._t_save(v_job, v_rows);
    assert v_got = '{"result": "ok", "added": 1, "already_there": 0, "waiting": 3, "left_out": 0}'::jsonb,
        'FAIL: (S7) one send in the catalog and three climbs that are not did not answer 1 added and 3 waiting: ' || v_got::text;
    assert (select count(*) from public.logbook_import_waiting x where x.user_id = v_p) = 3,
        'FAIL: (S7) the three climbs on problems the catalog lacks are not waiting';
    assert (select count(*) from public.ascents a where a.user_id = v_p) = 1
       and (select a.source_catalog_id = v_prob from public.ascents a where a.user_id = v_p),
        'FAIL: (S7) a climb that waits is in the logbook as well, or the send in the catalog is not';

    select x.* into w from public.logbook_import_waiting x where x.user_id = v_p and x.hold_key = v_key;
    assert w.source_catalog_id is null and w.layout_id = 5 and w.angle = 25
       and w.problem_name = 'Not in the catalog yet' and w.foot_rule = 'Feet follow hands'
       and w.day_start = '2026-10-09 22:00:00+00'::timestamptz and w.created_at = now(),
        'FAIL: (S7) a waiting climb does not keep the board, angle, fingerprint, name, foot rule and day start it came with: ' || to_jsonb(w)::text;
    assert (w.climb - 'date') = '{"kind": "send", "tries": 3, "stars": 4, "voted_grade": "7A+", "comment": "hard"}'::jsonb
       and (w.climb ->> 'date')::timestamptz = '2026-10-10 15:00:00+00'::timestamptz,
        'FAIL: (S7) a waiting climb does not keep the climb itself (kind, date, tries, stars, grade vote, comment): ' || w.climb::text;

    select x.* into w from public.logbook_import_waiting x where x.user_id = v_p and x.source_catalog_id = 'no-such-problem';
    assert w.id is not null and w.layout_id = 7 and w.angle = 40 and w.hold_key = repeat('0', 64)
       and w.problem_name = '' and w.foot_rule is null and w.day_start is null,
        'FAIL: (S7) a climb whose catalog id the catalog does not know does not wait under that id, with an empty name where none was given: ' || to_jsonb(w)::text;
    assert (w.climb - 'date') = '{"kind": "tries", "tries": 2, "stars": 0, "voted_grade": "", "comment": ""}'::jsonb
       and (w.climb ->> 'date')::timestamptz = '2026-10-11 16:20:00+00'::timestamptz,
        'FAIL: (S7) a waiting tries entry does not keep the climb itself, with empty text where none was given: ' || w.climb::text;

    assert (select count(*) from public.logbook_import_waiting x where x.user_id = v_p and x.source_catalog_id = v_retired) = 1,
        'FAIL: (S7) a climb on a problem the catalog has marked deleted does not wait under its catalog id';

    assert (select m.people = 1 and m.climbs = 1 and m.problem_name = 'Not in the catalog yet'
            from public.logbook_import_most_waited m
            where m.layout_id = 5 and m.angle = 25 and m.hold_key = v_key),
        'FAIL: (S7) the owner''s list does not show the waiting climb';

    -- The same climbs again.
    v_before := public._t_all() -> 'waiting';
    v_job := public._t_running(v_p);
    v_got := public._t_save(v_job, v_rows);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 1, "waiting": 3, "left_out": 0}'::jsonb,
        'FAIL: (S7) a second save of the same climbs did not answer 0 added, 1 already there and 3 waiting: ' || v_got::text;
    assert public._t_all() -> 'waiting' = v_before,
        'FAIL: (S7) a second save of the same climbs added a waiting row or wrote one again';
    perform public._t_topics();
    raise notice 'PASS: (S7) a climb on a problem the catalog lacks (no id, an unknown id, a problem marked deleted) waits with its catalog id when given, its board, angle, fingerprint, name, foot rule and day start and the climb itself; it is counted as waiting, on a second save too, and never written twice';
end $$;

-- (S7b) A climb may wait with a catalog id and no fingerprint. The import service can know
-- which problem a climb is on, by the catalog's id for it, before the catalog has that problem
-- and without knowing its holds. Such a climb waits under its catalog id with NO fingerprint:
-- the column is empty (null), and an empty text that came in the fingerprint's place is stored
-- as nothing too. It is counted as waiting, and the save does not raise. Tried with the
-- fingerprint null, left out, and an empty text, and with a problem the catalog has marked
-- deleted.
-- What a waiting climb may not lack is both: with neither a catalog id nor a fingerprint
-- nothing could ever find its problem. The save refuses that as a climb that is not well
-- formed (S6), and the table refuses such a row whoever writes it (0024's check, asserted in
-- 0024's own case and once more here).
-- An empty catalog id counts as none: with a fingerprint, the climb waits under that alone.
do $$
declare
    v_p       uuid := public._t_person();
    v_retired text := public._t_problem();
    v_rows    jsonb;
    v_got     jsonb;
    v_before  jsonb;
    w         public.logbook_import_waiting;
    v_entry   bigint;
begin
    update public.catalog_problems set deleted = true where source_catalog_id = v_retired;
    v_rows := jsonb_build_array(
        public._t_entry(301, 'send', 'not-here-yet-301', '2026-10-10 15:00:00+00', 2,
            '{"hold_key": null, "layout_id": 5, "angle": 25, "name": "Known by its id", "foot_rule": "Feet follow hands",
              "day_start": "2026-10-09T22:00:00+00:00", "stars": 4, "comment": "waits by its id", "voted_grade": "7A"}'),
        public._t_entry(302, 'tries', 'not-here-yet-302', '2026-10-10 16:00:00+00', 3) - 'hold_key',
        public._t_entry(303, 'send', 'not-here-yet-303', '2026-10-10 17:00:00+00', 1, '{"hold_key": ""}'),
        public._t_entry(304, 'send', v_retired, '2026-10-10 18:00:00+00', 1, '{"hold_key": null}'),
        public._t_entry(305, 'send', '', '2026-10-10 19:00:00+00'));

    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 0, "waiting": 5, "left_out": 0}'::jsonb,
        'FAIL: (S7b) four climbs with a catalog id the catalog lacks and no fingerprint, and one with a fingerprint alone, did not answer 5 waiting: ' || v_got::text;
    assert (select count(*) from public.logbook_import_waiting x where x.user_id = v_p) = 5
       and not exists (select 1 from public.ascents a where a.user_id = v_p),
        'FAIL: (S7b) the five climbs are not waiting, or one of them is in the logbook';

    for v_entry in 301 .. 304 loop
        select x.* into w from public.logbook_import_waiting x where x.id = public._t_entry_id(v_p, v_entry);
        assert w.user_id = v_p
           and w.source_catalog_id = case v_entry when 304 then v_retired else 'not-here-yet-' || v_entry end,
            format('FAIL: (S7b) climb %s does not wait under its own id and the catalog id it came with: %s', v_entry, to_jsonb(w));
        assert w.hold_key is null,
            format('FAIL: (S7b) climb %s, which came with no fingerprint, does not wait with an empty (null) fingerprint: %L', v_entry, w.hold_key);
    end loop;
    select x.* into w from public.logbook_import_waiting x where x.id = public._t_entry_id(v_p, 301);
    assert w.layout_id = 5 and w.angle = 25 and w.problem_name = 'Known by its id' and w.foot_rule = 'Feet follow hands'
       and w.day_start = '2026-10-09 22:00:00+00'::timestamptz
       and (w.climb - 'date') = '{"kind": "send", "tries": 2, "stars": 4, "voted_grade": "7A", "comment": "waits by its id"}'::jsonb
       and (w.climb ->> 'date')::timestamptz = '2026-10-10 15:00:00+00'::timestamptz,
        'FAIL: (S7b) a climb that waits by its catalog id alone does not keep its board, angle, name, foot rule, day start and the climb itself: ' || to_jsonb(w)::text;
    select x.* into w from public.logbook_import_waiting x where x.id = public._t_entry_id(v_p, 305);
    assert w.user_id = v_p and w.source_catalog_id is null and w.hold_key = repeat('0', 64),
        'FAIL: (S7b) a climb that came with an empty catalog id and a fingerprint does not wait under the fingerprint alone: ' || to_jsonb(w)::text;

    -- The same climbs again: they wait as they did, and are counted as waiting once more.
    v_before := public._t_all() -> 'waiting';
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 0, "waiting": 5, "left_out": 0}'::jsonb
       and public._t_all() -> 'waiting' = v_before,
        'FAIL: (S7b) a second save of the same climbs did not leave the five waiting rows as they were: ' || v_got::text;

    -- The table itself: a waiting row with neither is refused, whoever writes it.
    begin
        insert into public.logbook_import_waiting (id, user_id, layout_id, angle, climb)
        values (gen_random_uuid(), v_p, 7, 40, '{}');
        raise exception 'FAIL: (S7b) the waiting table took a row with neither a catalog id nor a fingerprint';
    exception when check_violation then null;
    end;
    -- And the owner's list can still be read with such rows in the table.
    assert (select count(*) from public.logbook_import_most_waited) > 0,
        'FAIL: (S7b) the owner''s list cannot be read';
    perform public._t_topics();
    raise notice 'PASS: (S7b) a climb with a catalog id the catalog lacks and no fingerprint (null, left out or an empty text; also on a problem marked deleted) waits under its catalog id with an empty fingerprint, is counted as waiting and never raises; an empty catalog id counts as none; a row with neither is refused by the table';
end $$;

-- (S7c) A climb is in one place: in the logbook, or waiting. Never in both.
--   (a) A climb waited, and the catalog has its problem now. A save that carries its entry
--       takes it out of the waiting table, whatever the rules then make of the climb:
--         1     a send: it comes in.
--         2     a tries entry: it comes in.
--         3     a send the person has logged by hand meanwhile: it is passed over.
--         4, 5  a send and a tries entry of one day: the tries are folded into the send, the
--               send comes in, and the tries entry's own waiting row goes as well.
--       A climb whose problem the catalog still lacks (6) goes on waiting, and is not written
--       again. Another person's climbs that wait for the same problems are left as they are.
--   (b) A send was imported, and the catalog has marked its problem deleted since. A save that
--       carries its entry does not make it wait: it is in the logbook, under its id, and
--       counts as already there. That holds for a live send (7) and for one the person
--       deleted (8). What is NOT in the logbook waits on such a problem like any other climb:
--       a send that was taken out with its mark cleared (9: what removing imported climbs
--       leaves; set by hand here), and a send that was never imported (10).
-- Every answer's three counts add up to the climbs in its list.
do $$
declare
    v_p      uuid := public._t_person();
    v_q      uuid := public._t_person();
    v_r7     text := public._t_problem();
    v_r8     text := public._t_problem();
    v_r9     text := public._t_problem();
    v_r10    text := public._t_problem();
    v_rows   jsonb;
    v_got    jsonb;
    v_before jsonb;
    v_others jsonb;
    v_logged jsonb;
    v_entry  bigint;
begin
    -- (a) Six climbs on problems the catalog does not have: they wait, for two people.
    v_rows := jsonb_build_array(
        public._t_entry(1, 'send',  's7c-one',   '2026-10-10 15:00:00+00', 2),
        public._t_entry(2, 'tries', 's7c-two',   '2026-10-10 16:00:00+00', 3),
        public._t_entry(3, 'send',  's7c-three', '2026-10-10 17:00:00+00'),
        public._t_entry(4, 'send',  's7c-four',  '2026-10-11 15:00:00+00', 1),
        public._t_entry(5, 'tries', 's7c-four',  '2026-10-11 14:00:00+00', 4),
        public._t_entry(6, 'send',  's7c-six',   '2026-10-12 15:00:00+00'));
    v_got := public._t_save(public._t_running(v_q), v_rows);
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 0, "waiting": 6, "left_out": 0}'::jsonb
       and (select count(*) from public.logbook_import_waiting w where w.user_id = v_p) = 6
       and (select count(*) from public.logbook_import_waiting w where w.user_id = v_q) = 6,
        'FAIL: (S7c) six climbs on problems the catalog lacks do not wait, for each of two people: ' || v_got::text;

    -- The catalog gets four of the five problems, and the person logs a send of one by hand.
    insert into public.catalog_problems (source_catalog_id, layout_id, angle, name, grade) values
        ('s7c-one', 7, 40, 'One', '6A'), ('s7c-two', 7, 40, 'Two', '6B'),
        ('s7c-three', 7, 40, 'Three', '6C'), ('s7c-four', 7, 40, 'Four', '7A');
    perform public._t_hand(v_p, 's7c-three', '2026-10-10 17:05:00+00');
    select to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) into v_before
    from public.logbook_import_waiting w where w.id = public._t_entry_id(v_p, 6);
    select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id) into v_others
    from public.logbook_import_waiting w where w.user_id = v_q;

    v_got := public._t_save(public._t_running(v_p), v_rows);
    for v_entry in 1 .. 5 loop
        assert not exists (select 1 from public.logbook_import_waiting w where w.id = public._t_entry_id(v_p, v_entry)),
            format('FAIL: (S7c) (a) climb %s still waits though the catalog has its problem now and this save carried it (%s)',
                   v_entry,
                   case v_entry when 1 then 'a send that came in' when 2 then 'a tries entry that came in'
                                when 3 then 'a send passed over for one logged by hand'
                                when 4 then 'a send that came in with the day''s tries'
                                else 'a tries entry folded into the day''s send' end);
    end loop;
    assert v_got = '{"result": "ok", "added": 3, "already_there": 2, "waiting": 1, "left_out": 0}'::jsonb,
        'FAIL: (S7c) (a) the save did not answer 3 added, 2 already there and 1 waiting: ' || v_got::text;
    assert public._t_on(v_p, 's7c-one')   = '[{"sent": true,  "tries": 2, "imported": true,  "deleted": false}]'::jsonb
       and public._t_on(v_p, 's7c-two')   = '[{"sent": false, "tries": 3, "imported": true,  "deleted": false}]'::jsonb
       and public._t_on(v_p, 's7c-three') = '[{"sent": true,  "tries": 1, "imported": false, "deleted": false}]'::jsonb
       and public._t_on(v_p, 's7c-four')  = '[{"sent": true,  "tries": 5, "imported": true,  "deleted": false}]'::jsonb,
        'FAIL: (S7c) (a) the climbs that waited are not in the logbook as the rules have them';
    assert (select to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text)
            from public.logbook_import_waiting w where w.user_id = v_p) = v_before,
        'FAIL: (S7c) (a) the climb whose problem the catalog still lacks does not wait exactly as before, alone';
    assert (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id)
            from public.logbook_import_waiting w where w.user_id = v_q) = v_others,
        'FAIL: (S7c) (a) another person''s waiting climbs were written or taken out';

    -- The same climbs once more: nothing is added, nothing waits anew, nothing is written.
    v_logged := public._t_all();
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 5, "waiting": 1, "left_out": 0}'::jsonb
       and public._t_all() -> 'ascents' = v_logged -> 'ascents'
       and public._t_all() -> 'waiting' = v_logged -> 'waiting',
        'FAIL: (S7c) (a) a further save of the same climbs did not leave the logbook and the waiting climbs as they were: ' || v_got::text;

    -- (b) Three sends on problems the catalog has are imported.
    v_rows := jsonb_build_array(
        public._t_entry(7, 'send', v_r7, '2026-10-13 15:00:00+00'),
        public._t_entry(8, 'send', v_r8, '2026-10-13 16:00:00+00'),
        public._t_entry(9, 'send', v_r9, '2026-10-13 17:00:00+00'));
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 3, "already_there": 0, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S7c) (b) three sends on catalog problems were not added: ' || v_got::text;
    assert public._t_as(v_p, format('update public.ascents set deleted = true where id = %L', public._t_entry_id(v_p, 8))) = 1,
        'FAIL: (S7c) (b) the person could not delete an imported send';
    update public.ascents set deleted = true, imported = false, comment = '' where id = public._t_entry_id(v_p, 9);
    -- The catalog marks the three problems deleted, and a fourth that has no climb yet.
    update public.catalog_problems set deleted = true where source_catalog_id in (v_r7, v_r8, v_r9, v_r10);
    v_logged := public._t_all() -> 'ascents';

    v_rows := v_rows || jsonb_build_array(public._t_entry(10, 'send', v_r10, '2026-10-13 18:00:00+00'));
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert not exists (select 1 from public.logbook_import_waiting w
                       where w.id in (public._t_entry_id(v_p, 7), public._t_entry_id(v_p, 8))),
        'FAIL: (S7c) (b) a send that is in the logbook under its id was made to wait as well, when its problem had been marked deleted';
    assert (select count(*) from public.logbook_import_waiting w
            where w.id in (public._t_entry_id(v_p, 9), public._t_entry_id(v_p, 10)) and w.user_id = v_p) = 2,
        'FAIL: (S7c) (b) a send that is not in the logbook (taken out with its mark cleared, or never imported) does not wait on a problem marked deleted';
    assert v_got = '{"result": "ok", "added": 0, "already_there": 2, "waiting": 2, "left_out": 0}'::jsonb,
        'FAIL: (S7c) (b) the save did not answer 2 already there and 2 waiting: ' || v_got::text;
    assert public._t_all() -> 'ascents' = v_logged,
        'FAIL: (S7c) (b) the save wrote a climb of a problem marked deleted';
    assert not exists (select 1 from public.logbook_import_waiting w
                       join public.ascents a on a.id = w.id
                       where a.user_id = v_p and (not a.deleted or a.imported)),
        'FAIL: (S7c) a climb of this person is in the logbook and waits as well';
    perform public._t_topics();
    raise notice 'PASS: (S7c) a climb is in one place: a waiting climb whose problem the catalog now has leaves the waiting table when a save carries its entry (it comes in, is passed over or is folded), and a send that is in the logbook under its id does not wait when its problem has been marked deleted, but counts as already there; the counts add up';
end $$;

-- (S8) Sends the person already logged by hand. An imported send is skipped, and counted as
-- already there, when the person has a send of that problem that they logged by hand
--   • inside the person's own day: the 24 hours from the climb's day_start (the first moment
--     counts, the last does not), or
--   • within 12 hours of the climb's own time, before or after (exactly 12 hours counts).
-- The person's day is not the UTC day. Here it starts at 22:00 UTC, as for someone two hours
-- ahead: a send they typed in at 46 minutes past their midnight is stored on the UTC day
-- before the imported send's, and blocks it all the same. A climb that came with no day_start
-- has the UTC day of its own time for its day.
-- Sends pair off one for one: of two imported sends on a day with one hand-logged send, the
-- earlier is skipped and the later comes in.
-- What does not block: a hand-logged send the person deleted; a hand-logged send of another
-- problem; a hand-logged tries row of that problem (the send comes in beside it); a send of
-- that day that an earlier import brought in; another person's send.
-- Every climb the person logged by hand is afterwards exactly as it was.
do $$
declare
    v_p      uuid := public._t_person();
    v_other  uuid := public._t_person();
    v_job    uuid;
    d0       constant timestamptz := '2026-10-09 22:00:00+00';   -- the person's day: from here, 24 hours
    d1       constant timestamptz := '2026-10-10 22:00:00+00';   -- and the day after it
    v_rows   jsonb := '[]'::jsonb;
    v_hand   jsonb;
    v_hand_o jsonb;
    v_got    jsonb;
    v_id     uuid;
    v_added  int := 0;
    v_there  int := 0;
    c        record;
begin
    create temp table _t_s8 (
        entry bigint primary key, what text, problem text, at timestamptz, day_start timestamptz, comes_in boolean
    ) on commit drop;
    insert into _t_s8 (entry, what, at, day_start, comes_in) values
        ( 1, 'a send by hand the same day, six hours before',                     '2026-10-10 15:00:00+00', d0,   false),
        ( 2, 'a send by hand at 46 minutes past the person''s midnight',          '2026-10-10 16:00:00+00', d0,   false),
        ( 3, 'a send by hand one second before the person''s day began',          '2026-10-10 16:00:00+00', d0,   true),
        ( 4, 'a send by hand at the moment the person''s day ended',              '2026-10-10 03:00:00+00', d0,   true),
        ( 5, 'a send by hand at the first moment of the person''s day',           '2026-10-10 16:00:00+00', d0,   false),
        ( 6, 'a send by hand eight hours before, on the day before',              '2026-10-10 23:00:00+00', d1,   false),
        ( 7, 'a send by hand twelve hours and a second before, the day before',   '2026-10-10 23:00:00+00', d1,   true),
        ( 8, 'a send by hand exactly twelve hours before, the day before',        '2026-10-10 23:00:00+00', d1,   false),
        ( 9, 'a send by hand eleven hours after, on the day after',               '2026-10-11 21:00:00+00', d1,   false),
        (10, 'a send by hand twelve hours and a second after, the day after',     '2026-10-11 21:00:00+00', d1,   true),
        (11, 'one send by hand that day (the earlier of two imported sends)',     '2026-10-10 10:00:00+00', d0,   false),
        (12, 'one send by hand that day (the later of two imported sends)',       '2026-10-10 14:00:00+00', d0,   true),
        (13, 'two sends by hand that day (the first of three imported sends)',    '2026-10-10 09:00:00+00', d0,   false),
        (14, 'two sends by hand that day (the second of three imported sends)',   '2026-10-10 11:00:00+00', d0,   false),
        (15, 'two sends by hand that day (the third of three imported sends)',    '2026-10-10 13:00:00+00', d0,   true),
        (16, 'a send by hand that day which the person deleted',                  '2026-10-10 15:00:00+00', d0,   true),
        (17, 'a send by hand that day of another problem, and tries on this one', '2026-10-10 15:00:00+00', d0,   true),
        (18, 'a send of that day which an earlier import brought in',             '2026-10-10 15:00:00+00', d0,   true),
        (19, 'another person''s send by hand that day',                           '2026-10-10 15:00:00+00', d0,   true),
        (20, 'no day_start, and a send by hand the same UTC day, 23 hours before', '2026-10-10 23:50:00+00', null, false),
        (21, 'no day_start, and a send by hand on the UTC day before, 36 hours before', '2026-10-10 23:55:00+00', null, true);
    -- One problem for each case; the two sends of 11 and 12 share one, and so do 13, 14 and 15.
    update _t_s8 s set problem = p.problem
    from (select g.grp, public._t_problem() as problem
          from (select distinct case when entry in (11, 12) then 11 when entry in (13, 14, 15) then 13 else entry end as grp
                from _t_s8) g) p
    where p.grp = case when s.entry in (11, 12) then 11 when s.entry in (13, 14, 15) then 13 else s.entry end;

    -- What the person logged by hand.
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 1),  '2026-10-10 09:00:00+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 2),  '2026-10-09 22:46:00+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 3),  '2026-10-09 21:59:59+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 4),  '2026-10-10 22:00:00+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 5),  '2026-10-09 22:00:00+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 6),  '2026-10-10 15:00:00+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 7),  '2026-10-10 10:59:59+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 8),  '2026-10-10 11:00:00+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 9),  '2026-10-12 08:00:00+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 10), '2026-10-12 09:00:01+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 11), '2026-10-10 12:00:00+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 13), '2026-10-10 10:00:00+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 13), '2026-10-10 20:00:00+00');
    v_id := public._t_hand(v_p, (select problem from _t_s8 where entry = 16), '2026-10-10 09:00:00+00');
    perform public._t_as(v_p, format('update public.ascents set deleted = true where id = %L', v_id));
    perform public._t_hand(v_p, public._t_problem(), '2026-10-10 09:00:00+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 17), '2026-10-10 09:30:00+00', false, 4);
    perform public._t_hand(v_other, (select problem from _t_s8 where entry = 19), '2026-10-10 09:00:00+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 20), '2026-10-10 00:10:00+00');
    perform public._t_hand(v_p, (select problem from _t_s8 where entry = 21), '2026-10-09 11:50:00+00');
    -- And what an earlier import brought in: a send of case 18's problem, that morning.
    v_job := public._t_running(v_p);
    v_got := public._t_save(v_job, jsonb_build_array(
        public._t_entry(900, 'send', (select problem from _t_s8 where entry = 18), '2026-10-10 09:00:00+00', 1,
                        jsonb_build_object('day_start', d0))));
    assert v_got ->> 'added' = '1', 'FAIL: (S8) the earlier import did not bring its send in: ' || v_got::text;

    select jsonb_agg(public._t_entry(s.entry, 'send', s.problem, s.at, 1, jsonb_build_object('day_start', s.day_start))
                     order by s.entry desc)
    into v_rows from _t_s8 s;
    v_hand   := public._t_by_hand(v_p);
    v_hand_o := public._t_by_hand(v_other);
    assert (select count(*) from jsonb_object_keys(v_hand)) = 18,
        'FAIL: (S8) the person does not have the 18 climbs by hand this block is built on';

    v_job := public._t_running(v_p);
    v_got := public._t_save(v_job, v_rows);

    for c in select * from _t_s8 order by entry loop
        assert c.comes_in = exists (select 1 from public.ascents a
                                    where a.user_id = v_p and a.source_catalog_id = c.problem and a.date = c.at
                                      and a.imported and a.sent and not a.deleted),
            format('FAIL: (S8) an imported send, with %s: %s', c.what,
                   case when c.comes_in then 'it did not come in' else 'it came in beside the one logged by hand' end);
        if c.comes_in then v_added := v_added + 1; else v_there := v_there + 1; end if;
    end loop;
    assert v_added = 11 and v_there = 10, 'FAIL: (S8) the cases are not the 11 and 10 meant';
    assert v_got = '{"result": "ok", "added": 11, "already_there": 10, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S8) the counts are not 11 added and 10 already there: ' || v_got::text;
    assert (select count(*) from public.ascents a where a.user_id = v_p and a.imported) = 12,
        'FAIL: (S8) the person does not have exactly the 11 sends of this import and the one of the earlier import';
    assert public._t_by_hand(v_p) = v_hand and public._t_by_hand(v_other) = v_hand_o,
        'FAIL: (S8) a climb logged by hand was written by the save';
    perform public._t_topics();
    raise notice 'PASS: (S8) an imported send is skipped as already there when the person logged a send of that problem by hand inside their own day (also when it is stored on the UTC day before) or within 12 hours; sends pair off one for one; a deleted send, another problem, a tries row, an earlier import''s send and another person''s send do not block; no climb logged by hand is written';
end $$;

-- (S8b) One send by hand never stands for two imported sends. The person's own day and the 12
-- hours are two ways for an imported send to meet a send by hand, and one send by hand can
-- meet two imported sends at once: typed in late in the evening, it is inside that day, and
-- within 12 hours of a send of the next morning. Sends pair off one for one all the same. An
-- imported send is passed over only when there is a send by hand of its own for it, and a
-- send by hand is used once.
-- The order is fixed. First by day: within a problem and a day of the person's, the imported
-- sends in order of time pair with the sends by hand that fall in that day. Then every send by
-- hand that is still free takes the nearest imported send that is still free and within 12
-- hours of it; of two equally near, the earlier.
--   A  by hand late in the evening; an imported send that day and one the next morning: the
--      day's send is passed over, the morning's comes in.
--   B  the mirror: by hand early in the morning; an imported send that day and one the evening
--      before: the day's send is passed over, the evening's comes in.
--   C  two sends by hand, an evening and the next morning, and an imported send on each of the
--      two days: both are passed over, each for a send by hand of its own.
--   D  by hand late in the evening; two imported sends that day and one the next morning: the
--      first of the day is passed over, the two others come in.
--   E  by hand in no day of an imported send, three hours after one imported send and three
--      hours before another: the earlier is passed over, the later comes in.
--   F  two sends by hand in no day of an imported send, both nearest to the same imported
--      send: that one is passed over, once.
--   G  two sends by hand late in the evening; an imported send that day and one the next
--      morning: both are passed over. The second send by hand is not spent on the day's send,
--      which has its own, though that one is the nearer.
--   H  by hand in no day of an imported send, an hour and a half after one imported send and
--      three hours before another: the nearer is passed over, the other comes in.
-- (The days of A to D and G start at 22:00 UTC, as for someone two hours ahead. In E, F and H
-- the days the imported sends came with leave the hours between 22:00 and 01:00 UTC to
-- neither.)
do $$
declare
    v_p     uuid := public._t_person();
    d1      constant timestamptz := '2026-10-09 22:00:00+00';   -- the person's first day: from here, 24 hours
    d2      constant timestamptz := '2026-10-10 22:00:00+00';   -- and their second
    d3      constant timestamptz := '2026-10-11 01:00:00+00';   -- a day that starts three hours late (E and F)
    v_rows  jsonb;
    v_hand  jsonb;
    v_got   jsonb;
    v_added int := 0;
    v_there int := 0;
    c       record;
begin
    create temp table _t_s8b (
        entry bigint primary key, scenario text, what text, problem text, at timestamptz, day_start timestamptz,
        comes_in boolean
    ) on commit drop;
    insert into _t_s8b (entry, scenario, what, at, day_start, comes_in) values
        ( 1, 'A', 'the send of the day the send by hand was typed in, late in the evening', '2026-10-10 17:00:00+00', d1, false),
        ( 2, 'A', 'the send of the next morning, 8 hours 30 after the send by hand',        '2026-10-11 05:00:00+00', d2, true),
        ( 3, 'B', 'the send of the evening before, 9 hours before the send by hand',        '2026-10-10 19:00:00+00', d1, true),
        ( 4, 'B', 'the send of the day the send by hand was typed in, early in the morning', '2026-10-11 15:00:00+00', d2, false),
        ( 5, 'C', 'the first day''s send, with a send by hand on each of two days',         '2026-10-10 17:00:00+00', d1, false),
        ( 6, 'C', 'the second day''s send, with a send by hand on each of two days',        '2026-10-11 05:00:00+00', d2, false),
        ( 7, 'D', 'the first of two sends of the day of the one send by hand',              '2026-10-10 16:00:00+00', d1, false),
        ( 8, 'D', 'the second of two sends of the day of the one send by hand',             '2026-10-10 18:00:00+00', d1, true),
        ( 9, 'D', 'the send of the morning after the day of the one send by hand',          '2026-10-11 05:00:00+00', d2, true),
        (10, 'E', 'the send three hours before a send by hand that is in no imported day',  '2026-10-10 20:00:00+00', d1, false),
        (11, 'E', 'the send three hours after that send by hand',                           '2026-10-11 02:00:00+00', d3, true),
        (12, 'F', 'the one send that two sends by hand are both nearest to',                '2026-10-10 20:00:00+00', d1, false),
        (13, 'G', 'the send of the day two sends by hand were typed in, late in the evening', '2026-10-10 17:00:00+00', d1, false),
        (14, 'G', 'the send of the next morning, with a second send by hand still free',    '2026-10-11 05:00:00+00', d2, false),
        (15, 'H', 'the send an hour and a half before a send by hand that is in no imported day', '2026-10-10 21:30:00+00', d1, false),
        (16, 'H', 'the send three hours after that send by hand',                           '2026-10-11 02:00:00+00', d3, true);
    update _t_s8b s set problem = p.problem
    from (select g.scenario, public._t_problem() as problem from (select distinct scenario from _t_s8b) g) p
    where p.scenario = s.scenario;

    -- By hand.
    perform public._t_hand(v_p, (select problem from _t_s8b where entry = 1),  '2026-10-10 20:30:00+00');   -- A
    perform public._t_hand(v_p, (select problem from _t_s8b where entry = 3),  '2026-10-11 04:00:00+00');   -- B
    perform public._t_hand(v_p, (select problem from _t_s8b where entry = 5),  '2026-10-10 20:30:00+00');   -- C
    perform public._t_hand(v_p, (select problem from _t_s8b where entry = 5),  '2026-10-11 04:00:00+00');   -- C
    perform public._t_hand(v_p, (select problem from _t_s8b where entry = 7),  '2026-10-10 20:30:00+00');   -- D
    perform public._t_hand(v_p, (select problem from _t_s8b where entry = 10), '2026-10-10 23:00:00+00');   -- E
    perform public._t_hand(v_p, (select problem from _t_s8b where entry = 12), '2026-10-10 23:00:00+00');   -- F
    perform public._t_hand(v_p, (select problem from _t_s8b where entry = 12), '2026-10-10 23:30:00+00');   -- F
    perform public._t_hand(v_p, (select problem from _t_s8b where entry = 13), '2026-10-10 20:30:00+00');   -- G
    perform public._t_hand(v_p, (select problem from _t_s8b where entry = 13), '2026-10-10 21:00:00+00');   -- G
    perform public._t_hand(v_p, (select problem from _t_s8b where entry = 15), '2026-10-10 23:00:00+00');   -- H

    select jsonb_agg(public._t_entry(s.entry, 'send', s.problem, s.at, 1, jsonb_build_object('day_start', s.day_start))
                     order by s.entry desc)
    into v_rows from _t_s8b s;
    v_hand := public._t_by_hand(v_p);
    assert (select count(*) from jsonb_object_keys(v_hand)) = 11,
        'FAIL: (S8b) the person does not have the 11 sends by hand this block is built on';

    v_got := public._t_save(public._t_running(v_p), v_rows);

    for c in select * from _t_s8b order by entry loop
        assert c.comes_in = exists (select 1 from public.ascents a
                                    where a.user_id = v_p and a.source_catalog_id = c.problem and a.date = c.at
                                      and a.imported and a.sent and not a.deleted),
            format('FAIL: (S8b) %s: %s: %s', c.scenario, c.what,
                   case when c.comes_in then 'it did not come in: one send by hand stood for two imported sends'
                        else 'it came in beside the send by hand that is its own' end);
        if c.comes_in then v_added := v_added + 1; else v_there := v_there + 1; end if;
    end loop;
    assert v_added = 6 and v_there = 10, 'FAIL: (S8b) the cases are not the 6 and 10 meant';
    assert v_got = '{"result": "ok", "added": 6, "already_there": 10, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S8b) the counts are not 6 added and 10 already there: ' || v_got::text;
    -- Never more imported sends passed over than there are sends by hand, problem by problem.
    assert not exists (
        select 1
        from (select s.problem, count(*) filter (where not s.comes_in) as passed_over from _t_s8b s group by s.problem) i
        join (select a.source_catalog_id, count(*) as by_hand from public.ascents a
              where a.user_id = v_p and a.sent and not a.imported group by a.source_catalog_id) h
          on h.source_catalog_id = i.problem
        where i.passed_over > h.by_hand),
        'FAIL: (S8b) this block expects more imported sends passed over than there are sends by hand';
    assert public._t_by_hand(v_p) = v_hand, 'FAIL: (S8b) a send logged by hand was written by the save';

    -- The same climbs again: the same sends are passed over, and nothing is written.
    v_hand := public._t_all() -> 'ascents';
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 16, "waiting": 0, "left_out": 0}'::jsonb
       and public._t_all() -> 'ascents' = v_hand,
        'FAIL: (S8b) a second save of the same climbs paired them otherwise: ' || v_got::text;
    perform public._t_topics();
    raise notice 'PASS: (S8b) one send by hand never stands for two imported sends: typed in late in the evening it takes the imported send of its own day and leaves the next morning''s to come in (and the mirror); two sends by hand take one each; a second send by hand of the evening takes the next morning''s; where no day decides, the nearest within 12 hours is taken, the earlier of two equally near; and two sends by hand nearest to one imported send pass it over once';
end $$;

-- (S8c) The edges of the pairing, where (S8) and (S8b) have times and numbers that run the same
-- way, or stop a second short of the edge.
--   A  a send by hand exactly 12 hours AFTER the imported send, and outside its day (at the
--      very moment that day ended): it stands for the send. Exactly 12 hours counts on this
--      side as well.
--   B  two imported sends of one day whose entry numbers run against their times, and one send
--      by hand that day: the one passed over is the EARLIER BY TIME, though it has the higher
--      number.
--   C  two sends by hand of one day whose ids run against their times; an imported send that
--      day, and one the next morning that is within 12 hours of the later send by hand only.
--      The day's send goes to the EARLIER send by hand, so the later one is free for the
--      morning's: both imported sends are passed over.
--   D  one send by hand inside the days of two imported sends (their days overlap: one starts
--      at midnight, the other at noon). It belongs to the EARLIEST day that holds it, so that
--      day's send is passed over and the other comes in.
do $$
declare
    v_p     uuid := public._t_person();
    d0      constant jsonb := '{"day_start": "2026-10-09T22:00:00+00:00"}';
    d1      constant jsonb := '{"day_start": "2026-10-10T22:00:00+00:00"}';
    v_a     text := public._t_problem();
    v_b     text := public._t_problem();
    v_c     text := public._t_problem();
    v_d     text := public._t_problem();
    v_x     uuid := gen_random_uuid();
    v_y     uuid := gen_random_uuid();
    v_hand  jsonb;
    v_got   jsonb;
begin
    perform public._t_hand(v_p, v_a, '2026-10-10 22:00:00+00');
    perform public._t_hand(v_p, v_b, '2026-10-10 12:00:00+00');
    -- C: the earlier send by hand gets the higher of two ids, the later the lower.
    perform public._t_as(v_p, format(
        'insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, tries, stars, comment, sent, board_layout_id) '
        'values (%L, %L, %L, %L, ''Logged by hand'', 1, 2, ''my own words'', true, 7), '
        '       (%L, %L, %L, %L, ''Logged by hand'', 1, 2, ''my own words'', true, 7)',
        greatest(v_x, v_y), v_p, '2026-10-10 02:00:00+00', v_c,
        least(v_x, v_y),    v_p, '2026-10-10 20:00:00+00', v_c));
    perform public._t_hand(v_p, v_d, '2026-10-10 18:00:00+00');
    v_hand := public._t_by_hand(v_p);

    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1,  'send', v_a, '2026-10-10 10:00:00+00', 1, d0),
        public._t_entry(20, 'send', v_b, '2026-10-10 09:00:00+00', 1, d0),
        public._t_entry(10, 'send', v_b, '2026-10-10 14:00:00+00', 1, d0),
        public._t_entry(31, 'send', v_c, '2026-10-10 12:00:00+00', 1, d0),
        public._t_entry(32, 'send', v_c, '2026-10-11 07:00:00+00', 1, d1),
        public._t_entry(41, 'send', v_d, '2026-10-10 06:00:00+00', 1, '{"day_start": "2026-10-10T00:00:00+00:00"}'),
        public._t_entry(42, 'send', v_d, '2026-10-10 20:00:00+00', 1, '{"day_start": "2026-10-10T12:00:00+00:00"}')));

    assert not exists (select 1 from public.ascents a where a.user_id = v_p and a.imported and a.source_catalog_id = v_a),
        'FAIL: (S8c) A: a send by hand exactly 12 hours after the imported send did not stand for it';
    assert (select array_agg(a.date order by a.date) from public.ascents a
            where a.user_id = v_p and a.imported and a.source_catalog_id = v_b)
           = array['2026-10-10 14:00:00+00'::timestamptz],
        'FAIL: (S8c) B: of two imported sends of a day with one send by hand, the one passed over is not the earlier by time';
    assert not exists (select 1 from public.ascents a where a.user_id = v_p and a.imported and a.source_catalog_id = v_c),
        'FAIL: (S8c) C: the day''s imported send did not go to the earlier send by hand, so the later one was not free for the next morning''s';
    assert (select array_agg(a.date order by a.date) from public.ascents a
            where a.user_id = v_p and a.imported and a.source_catalog_id = v_d)
           = array['2026-10-10 20:00:00+00'::timestamptz],
        'FAIL: (S8c) D: a send by hand inside two overlapping days did not belong to the earliest of them';
    assert v_got = '{"result": "ok", "added": 2, "already_there": 5, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S8c) the counts are not 2 added and 5 already there: ' || v_got::text;
    assert public._t_by_hand(v_p) = v_hand, 'FAIL: (S8c) a send logged by hand was written by the save';
    perform public._t_topics();
    raise notice 'PASS: (S8c) the edges of the pairing: exactly 12 hours after counts; of two imported sends the earlier by time is passed over, whatever the entry numbers; the day''s send goes to the earlier send by hand, whatever the ids; a send by hand inside two overlapping days belongs to the earliest';
end $$;

-- (S8d) A day imported in its middle, and a send logged in both places afterwards. The first
-- save brings the morning's send in. In the afternoon the person sends the problem again and
-- logs it by hand, and the next save carries both entries of the day. The send by hand stands
-- for the afternoon's entry. The morning's is in the logbook already, under its id, and needs
-- none to stand for it: a send that is there under its id takes no part in the pairing.
--   A  as above. The day ends with two sends, as it does for a person who imports once, at
--      the end of the day.
--   B  three entries. The first was passed over in the morning for a send by hand of its
--      own, the second came in; a second send by hand in the afternoon stands for the third.
--   C  the person deleted the morning's imported send. It stays deleted, and takes no send by
--      hand either: the afternoon's send by hand stands for the afternoon's entry.
--   D  what removing imported climbs leaves under an entry's id (deleted, the mark cleared;
--      set by hand here) is not "there". Its entry is paired like any other, so a send by
--      hand stands for it, and it does not come back beside that one.
do $$
declare
    v_p     uuid := public._t_person();
    v_once  uuid := public._t_person();   -- A once more, for a person who imports at the end of the day
    v_a     text := public._t_problem();
    v_b     text := public._t_problem();
    v_c     text := public._t_problem();
    v_d     text := public._t_problem();
    v_first jsonb;
    v_all   jsonb;
    v_hand  jsonb;
    v_rows  jsonb;
    v_got   jsonb;
    v_n     int;
begin
    -- The morning. The first send by hand of B is there before the first save.
    perform public._t_hand(v_p, v_b, '2026-10-10 10:05:00+00');
    v_first := jsonb_build_array(
        public._t_entry(1,  'send', v_a, '2026-10-10 10:00:00+00'),
        public._t_entry(11, 'send', v_b, '2026-10-10 10:00:00+00'),
        public._t_entry(12, 'send', v_b, '2026-10-10 12:00:00+00'),
        public._t_entry(21, 'send', v_c, '2026-10-10 10:00:00+00'),
        public._t_entry(31, 'send', v_d, '2026-10-10 10:00:00+00'));
    v_got := public._t_save(public._t_running(v_p), v_first);
    assert v_got = '{"result": "ok", "added": 4, "already_there": 1, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S8d) the morning''s save did not answer 4 added and 1 already there: ' || v_got::text;

    -- The afternoon, by hand.
    perform public._t_hand(v_p, v_a, '2026-10-10 16:05:00+00');
    perform public._t_hand(v_p, v_b, '2026-10-10 16:05:00+00');
    assert public._t_as(v_p, format('update public.ascents set deleted = true where id = %L',
                                    public._t_entry_id(v_p, 21))) = 1,
        'FAIL: (S8d) the person could not delete the morning''s imported send of C';
    perform public._t_hand(v_p, v_c, '2026-10-10 16:05:00+00');
    update public.ascents set deleted = true, imported = false, comment = '' where id = public._t_entry_id(v_p, 31);
    perform public._t_hand(v_p, v_d, '2026-10-10 10:05:00+00');
    v_hand := public._t_by_hand(v_p);

    -- The evening's save: the morning's five entries and the afternoon's three.
    v_all := v_first || jsonb_build_array(
        public._t_entry(2,  'send', v_a, '2026-10-10 16:00:00+00'),
        public._t_entry(13, 'send', v_b, '2026-10-10 16:00:00+00'),
        public._t_entry(22, 'send', v_c, '2026-10-10 16:00:00+00'));
    v_got := public._t_save(public._t_running(v_p), v_all);

    select count(*) into v_n from public.ascents a
    where a.user_id = v_p and a.source_catalog_id = v_a and a.sent and not a.deleted;
    assert v_n = 2,
        format('FAIL: (S8d) A: the day has %s sends, not 2: the send by hand was spent on the morning''s entry, '
               'which was in the logbook already, and the afternoon''s entry came in beside it', v_n);
    assert public._t_on(v_p, v_a) = '[{"sent": true, "tries": 1, "imported": true,  "deleted": false},
                                      {"sent": true, "tries": 1, "imported": false, "deleted": false}]'::jsonb,
        'FAIL: (S8d) A: the day is not the morning''s imported send and the afternoon''s send by hand: ' || public._t_on(v_p, v_a)::text;
    assert public._t_on(v_p, v_b) = '[{"sent": true, "tries": 1, "imported": false, "deleted": false},
                                      {"sent": true, "tries": 1, "imported": true,  "deleted": false},
                                      {"sent": true, "tries": 1, "imported": false, "deleted": false}]'::jsonb,
        'FAIL: (S8d) B: the day is not two sends by hand with the one imported send between them: ' || public._t_on(v_p, v_b)::text;
    assert public._t_on(v_p, v_c) = '[{"sent": true, "tries": 1, "imported": true,  "deleted": true},
                                      {"sent": true, "tries": 1, "imported": false, "deleted": false}]'::jsonb,
        'FAIL: (S8d) C: the day is not the deleted imported send and the one send by hand: ' || public._t_on(v_p, v_c)::text;
    assert public._t_on(v_p, v_d) = '[{"sent": true, "tries": 1, "imported": false, "deleted": true},
                                      {"sent": true, "tries": 1, "imported": false, "deleted": false}]'::jsonb,
        'FAIL: (S8d) D: a send that was taken out with its mark cleared came back beside the send by hand that stands for it: '
        || public._t_on(v_p, v_d)::text;
    assert v_got = '{"result": "ok", "added": 0, "already_there": 8, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S8d) the evening''s save did not answer 0 added and 8 already there: ' || v_got::text;
    assert public._t_by_hand(v_p) = v_hand, 'FAIL: (S8d) a climb without the mark was written by the save';

    -- The same climbs again: nothing is added, nothing is written.
    v_rows := public._t_all() -> 'ascents';
    v_got := public._t_save(public._t_running(v_p), v_all);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 8, "waiting": 0, "left_out": 0}'::jsonb
       and public._t_all() -> 'ascents' = v_rows,
        'FAIL: (S8d) a further save of the same climbs paired them otherwise: ' || v_got::text;

    -- A for a person who imports once, at the end of the day: two sends as well.
    perform public._t_hand(v_once, v_a, '2026-10-10 16:05:00+00');
    v_got := public._t_save(public._t_running(v_once), jsonb_build_array(
        public._t_entry(1, 'send', v_a, '2026-10-10 10:00:00+00'),
        public._t_entry(2, 'send', v_a, '2026-10-10 16:00:00+00')));
    assert v_got = '{"result": "ok", "added": 1, "already_there": 1, "waiting": 0, "left_out": 0}'::jsonb
       and (select count(*) from public.ascents a
            where a.user_id = v_once and a.source_catalog_id = v_a and a.sent and not a.deleted) = 2,
        'FAIL: (S8d) A, imported once at the end of the day, does not end with two sends: ' || v_got::text;
    perform public._t_topics();
    raise notice 'PASS: (S8d) a send that is in the logbook under its id takes no part in the pairing: a send logged by hand later in the day stands for the later entry (two sends, as with one import at the end of the day), also after an entry that was passed over and beside one the person deleted; what a removal leaves is paired like any other';
end $$;

-- (S9) Importing again. An imported send has an id worked out from its entry, so a later save
-- knows it. Four statements, each a transaction of its own, so that a row written again would
-- show in its updated_at as well as in the place it is stored at:
--   1. a save brings four sends in;
--   2. a second save of the same climbs adds nothing and writes no row again;
--   3. the person deletes one of the sends and edits another, and a third is taken out the way
--      removing imported climbs takes one out: deleted, with its mark cleared and its comment
--      blanked (the removal itself is not in this file yet; the row is set by hand here);
--   4. a third save of the same climbs. The send the person deleted stays deleted. The one they
--      edited keeps their edit. The one whose mark was cleared comes back under its id, live
--      and marked, as the import carries it. The fourth is not written.
create table public._t_s9 as
    select p.id as person, null::jsonb as climbs, null::jsonb as before
    from (select public._t_person() as id) p;
do $$
declare
    v_p   uuid := (select person from public._t_s9);
    v_got jsonb;
begin
    update public._t_s9 set climbs = jsonb_build_array(
        public._t_entry(1, 'send', public._t_problem(), '2026-10-10 15:00:00+00', 2, '{"stars": 3, "comment": "first"}'),
        public._t_entry(2, 'send', public._t_problem(), '2026-10-11 15:00:00+00', 3, '{"stars": 3, "comment": "second"}'),
        public._t_entry(3, 'send', public._t_problem(), '2026-10-12 15:00:00+00', 4, '{"stars": 3, "comment": "third"}'),
        public._t_entry(4, 'send', public._t_problem(), '2026-10-13 15:00:00+00', 5, '{"stars": 3, "comment": "fourth"}'));
    v_got := public._t_save(public._t_running(v_p), (select climbs from public._t_s9));
    assert v_got = '{"result": "ok", "added": 4, "already_there": 0, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S9) the first save did not add its four sends: ' || v_got::text;
end $$;
do $$
declare
    v_p      uuid := (select person from public._t_s9);
    v_before jsonb := public._t_all();
    v_got    jsonb;
begin
    assert (select max(a.updated_at) < now() from public.ascents a where a.user_id = v_p),
        'FAIL: (S9) the first save was not made in an earlier transaction';
    v_got := public._t_save(public._t_running(v_p), (select climbs from public._t_s9));
    assert v_got = '{"result": "ok", "added": 0, "already_there": 4, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S9) a second save of the same climbs did not answer 0 added and 4 already there: ' || v_got::text;
    assert public._t_all() -> 'ascents' = v_before -> 'ascents',
        'FAIL: (S9) a second save of the same climbs wrote a climb again';
    assert (select count(*) from public.ascents a where a.user_id = v_p and a.updated_at >= now()) = 0,
        'FAIL: (S9) a second save of the same climbs moved a row''s updated_at';
    assert (select count(*) from public.ascents a where a.user_id = v_p) = 4,
        'FAIL: (S9) a second save of the same climbs left the person with other than four climbs';
end $$;
do $$
declare
    v_p uuid := (select person from public._t_s9);
begin
    assert public._t_as(v_p, 'update public.ascents set deleted = true where tries = 3') = 1
       and public._t_as(v_p, $q$update public.ascents set stars = 1, comment = 'my own note' where tries = 4$q$) = 1,
        'FAIL: (S9) the person could not delete one imported send and edit another';
    update public.ascents set deleted = true, imported = false, comment = '' where user_id = v_p and tries = 5;
    update public._t_s9 set before = public._t_all();
end $$;
do $$
declare
    v_p      uuid := (select person from public._t_s9);
    v_before jsonb := (select before from public._t_s9);
    v_got    jsonb;
    v_kept   int;
begin
    v_got := public._t_save(public._t_running(v_p), (select climbs from public._t_s9));
    assert v_got = '{"result": "ok", "added": 1, "already_there": 3, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S9) the third save did not answer 1 added (the send whose mark was cleared) and 3 already there: ' || v_got::text;

    assert (select a.deleted and a.imported and a.comment = 'second' from public.ascents a where a.user_id = v_p and a.tries = 3),
        'FAIL: (S9) an imported send the person deleted by hand did not stay deleted';
    assert (select not a.deleted and a.imported and a.stars = 1 and a.comment = 'my own note'
            from public.ascents a where a.user_id = v_p and a.tries = 4),
        'FAIL: (S9) an imported send the person edited lost the edit, or its mark';
    assert (select not a.deleted and a.imported and a.sent and a.stars = 3 and a.comment = 'fourth'
                   and a.updated_at = now()
            from public.ascents a where a.user_id = v_p and a.tries = 5),
        'FAIL: (S9) a send that was taken out with its mark cleared did not come back live, marked and as the import carries it';
    -- The three other rows were not written: same place, same transaction, same values.
    select count(*) into v_kept
    from jsonb_array_elements(v_before -> 'ascents') b
    join jsonb_array_elements(public._t_all() -> 'ascents') n on n = b
    where b ->> 'user_id' = v_p::text;
    assert v_kept = 3,
        'FAIL: (S9) the third save wrote one of the three sends it had nothing to do with (' || v_kept || ' of 3 untouched)';
    assert (select count(*) from public.ascents a where a.user_id = v_p) = 4,
        'FAIL: (S9) the third save left the person with other than four rows: the send did not come back under its own id';
    perform public._t_topics();
    raise notice 'PASS: (S9) a second save of the same climbs adds nothing and writes no row again (no updated_at moves); a send the person deleted stays deleted, one they edited keeps the edit, and one that was taken out with its mark cleared comes back under its id';
end $$;
drop table public._t_s9;

-- (S9b) An imported send the person turned into a tries row. The app's edit sheet lets a
-- person switch "sent" off on any climb, and on an imported send that leaves the mark on
-- (M6). The row is then marked, live and not a send, which is also how a tries row an import
-- made looks. It is not one: it sits under the id of its entry, and a row under an entry's id
-- is left exactly as it is. Three such rows, one problem each:
--   A  the same list again. The day's send in the list is the row's own entry, and the row is
--      not taken out for it.
--   B  the person also moved the row to another day, and the list now has a tries entry with
--      more tries for that problem and day. The row is not raised. The entry is passed over:
--      the day has its one row that is not a send.
--   C  moved likewise, and the list now has another send on that day. The row is not taken
--      out for that send either, and the send comes in beside it.
-- Afterwards each of the three rows is as the person left it, and was not written at all.
do $$
declare
    v_p      uuid := public._t_person();
    v_a      text := public._t_problem();
    v_b      text := public._t_problem();
    v_c      text := public._t_problem();
    v_rows   jsonb;
    v_before jsonb;
    v_got    jsonb;
    c        record;
begin
    v_rows := jsonb_build_array(
        public._t_entry(1, 'send', v_a, '2026-10-10 15:00:00+00', 2, '{"stars": 3, "comment": "as imported"}'),
        public._t_entry(2, 'send', v_b, '2026-10-10 15:00:00+00', 2),
        public._t_entry(3, 'send', v_c, '2026-10-10 15:00:00+00', 2));
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 3, "already_there": 0, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S9b) the first save did not add its three sends: ' || v_got::text;

    -- The person's edits, each one update of a row by its id, as the app sends them.
    assert public._t_as(v_p, format(
               $q$update public.ascents set sent = false, tries = 4, comment = 'not a send after all' where id = %L$q$,
               public._t_entry_id(v_p, 1))) = 1
       and public._t_as(v_p, format(
               $q$update public.ascents set sent = false, date = '2026-10-12 15:00:00+00' where id in (%L, %L)$q$,
               public._t_entry_id(v_p, 2), public._t_entry_id(v_p, 3))) = 2,
        'FAIL: (S9b) the person could not turn their three imported sends into tries rows';
    assert (select count(*) from public.ascents a
            where a.user_id = v_p and a.imported and not a.sent and not a.deleted) = 3,
        'FAIL: (S9b) the three rows are not marked, live and not sends: the block is built on that (M6)';
    select jsonb_object_agg(a.id, to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text))
    into v_before from public.ascents a where a.user_id = v_p;

    v_got := public._t_save(public._t_running(v_p), v_rows || jsonb_build_array(
        public._t_entry(5, 'tries', v_b, '2026-10-12 16:00:00+00', 9),
        public._t_entry(6, 'send', v_c, '2026-10-12 17:00:00+00', 1)));

    for c in
        select t.entry, t.what, a.deleted, a.tries,
               to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) as now
        from (values (1, 'A: the same list again'),
                     (2, 'B: moved to a day for which the list has a tries entry with more tries'),
                     (3, 'C: moved to a day for which the list has another send')) as t(entry, what)
        join public.ascents a on a.id = public._t_entry_id(v_p, t.entry)
        order by t.entry
    loop
        assert not c.deleted,
            format('FAIL: (S9b) %s: the save deleted an imported send that the person had turned into a tries row', c.what);
        assert c.tries = (v_before -> (c.now ->> 'id') ->> 'tries')::int,
            format('FAIL: (S9b) %s: the save raised the tries of an imported send that the person had turned into a tries row, to %s',
                   c.what, c.tries);
        assert c.now = v_before -> (c.now ->> 'id'),
            format('FAIL: (S9b) %s: the save wrote an imported send that the person had turned into a tries row: %s', c.what, c.now);
    end loop;
    assert v_got = '{"result": "ok", "added": 1, "already_there": 4, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S9b) the second save did not answer 1 added (the new send of C) and 4 already there: ' || v_got::text;
    assert public._t_on(v_p, v_b) = '[{"sent": false, "tries": 2, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S9b) B: the tries entry came in as a second row: ' || public._t_on(v_p, v_b)::text;
    assert public._t_on(v_p, v_c) = '[{"sent": false, "tries": 2, "imported": true, "deleted": false},
                                      {"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S9b) C: the new send of that day is not there beside the row: ' || public._t_on(v_p, v_c)::text;
    perform public._t_topics();
    raise notice 'PASS: (S9b) an imported send the person turned into a tries row is left exactly as it is by a later save: not taken out for the send of its day (its own entry, or another), not raised by a tries entry of its day, not written';
end $$;

-- (S9c) The same when the list no longer carries the row's entry. In (S9b) every list still had
-- the entry of each row, and a row under the id of one of the list's entries is passed over.
-- A list can be without it: the entry is gone from the person's logbook at the source, or the
-- import service left it out. The row is still what it is, an imported send the person switched
-- to not sent, and it is known by its id alone: an id worked out from an entry is a UUID of
-- version 5, and a tries row an import made has a random one, of version 4. Two such rows:
--   D  the list has a tries entry with more tries for the row's problem and day. The row is
--      not raised, and the entry is passed over: the day has its one row that is not a send.
--   E  the list has another send on the row's problem and day. The row is not taken out for
--      it, and the send comes in beside it.
-- Each of the two rows is as the person left it, and was not written at all. A tries row an
-- import MADE, beside them on a third problem, is raised as before: rule 6 has not gone blind.
do $$
declare
    v_p      uuid := public._t_person();
    v_d      text := public._t_problem();
    v_e      text := public._t_problem();
    v_f      text := public._t_problem();
    v_before jsonb;
    v_got    jsonb;
    c        record;
begin
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'send',  v_d, '2026-10-10 15:00:00+00', 2),
        public._t_entry(2, 'send',  v_e, '2026-10-10 15:00:00+00', 2),
        public._t_entry(3, 'tries', v_f, '2026-10-10 15:00:00+00', 2)));
    assert v_got = '{"result": "ok", "added": 3, "already_there": 0, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S9c) the first save did not add its three climbs: ' || v_got::text;
    assert public._t_as(v_p, format($q$update public.ascents set sent = false where id in (%L, %L)$q$,
                                    public._t_entry_id(v_p, 1), public._t_entry_id(v_p, 2))) = 2,
        'FAIL: (S9c) the person could not switch their two imported sends to not sent';
    assert (select count(*) from public.ascents a
            where a.user_id = v_p and a.imported and not a.sent and not a.deleted
              and a.id in (public._t_entry_id(v_p, 1), public._t_entry_id(v_p, 2))
              and substr(a.id::text, 15, 1) = '5') = 2
       and (select substr(a.id::text, 15, 1) = '4' and a.imported and not a.sent
            from public.ascents a where a.user_id = v_p and a.source_catalog_id = v_f),
        'FAIL: (S9c) the two switched rows are not marked, live, not sends and under version-5 ids, or the tries row an import made is not under a version-4 id: the block is built on that';
    select jsonb_object_agg(a.id, to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text))
    into v_before from public.ascents a where a.user_id = v_p;

    -- The next list: without entries 1 and 2.
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(5, 'tries', v_d, '2026-10-10 16:00:00+00', 9),
        public._t_entry(6, 'send',  v_e, '2026-10-10 17:00:00+00', 1),
        public._t_entry(3, 'tries', v_f, '2026-10-10 15:00:00+00', 7)));

    for c in
        select t.entry, t.what, a.deleted, a.tries,
               to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) as now
        from (values (1, 'D: the list has a tries entry with more tries for its problem and day, and not its own entry'),
                     (2, 'E: the list has another send on its problem and day, and not its own entry')) as t(entry, what)
        join public.ascents a on a.id = public._t_entry_id(v_p, t.entry)
        order by t.entry
    loop
        assert not c.deleted,
            format('FAIL: (S9c) %s: the save deleted an imported send that the person had switched to not sent', c.what);
        assert c.tries = (v_before -> (c.now ->> 'id') ->> 'tries')::int,
            format('FAIL: (S9c) %s: the save raised the tries of an imported send that the person had switched to not sent, to %s',
                   c.what, c.tries);
        assert c.now = v_before -> (c.now ->> 'id'),
            format('FAIL: (S9c) %s: the save wrote an imported send that the person had switched to not sent: %s', c.what, c.now);
    end loop;
    assert v_got = '{"result": "ok", "added": 1, "already_there": 2, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S9c) the second save did not answer 1 added (the new send of E) and 2 already there: ' || v_got::text;
    assert public._t_on(v_p, v_d) = '[{"sent": false, "tries": 2, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S9c) D: the tries entry came in as a second row, or the row changed: ' || public._t_on(v_p, v_d)::text;
    assert public._t_on(v_p, v_e) = '[{"sent": false, "tries": 2, "imported": true, "deleted": false},
                                      {"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S9c) E: the new send of that day is not there beside the row: ' || public._t_on(v_p, v_e)::text;
    assert public._t_on(v_p, v_f) = '[{"sent": false, "tries": 7, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S9c) a tries row an import made was not raised by its entry (2 to 7): ' || public._t_on(v_p, v_f)::text;
    perform public._t_topics();
    raise notice 'PASS: (S9c) an imported send the person switched to not sent is left exactly as it is also by a list that no longer carries its entry: not raised by a tries entry of its day, not taken out for another send of its day, not written; a tries row an import made is still raised';
end $$;

-- (S10) A tries entry on a catalog problem comes in as a marked row that is not a send: the
-- catalog's name, grade and board, the catalog's grade for its vote (a tries row has no vote of
-- its own), and its own date, tries, stars and comment.
-- Its id is RANDOM. It is not worked out from the problem and the day, which would be the same
-- for everyone, nor from the person and the entry. So two people who each have a tries entry
-- on the same problem and the same UTC day, here even under the same entry number, both get a
-- row of their own. And when the same entry is saved once more after the row was taken out
-- with its mark cleared (what removing imported climbs leaves; set by hand here), it comes in
-- as a new row under a new id, and the old row is left as it is.
do $$
declare
    v_a      uuid := public._t_person();
    v_b      uuid := public._t_person();
    v_prob   text := public._t_problem('7A', 5);
    v_rows   jsonb := jsonb_build_array(public._t_entry(7, 'tries', v_prob, '2026-10-10 15:00:00+00', 3,
                                                        '{"stars": 2, "comment": "close", "voted_grade": "6A"}'));
    v_got    jsonb;
    v_row    public.ascents;
    v_id_a   uuid;
    v_id_b   uuid;
    v_old    jsonb;
    v_who    uuid;
begin
    foreach v_who in array array[v_a, v_b] loop
        v_got := public._t_save(public._t_running(v_who), v_rows);
        assert v_got = '{"result": "ok", "added": 1, "already_there": 0, "waiting": 0, "left_out": 0}'::jsonb,
            'FAIL: (S10) a tries entry on a catalog problem was not added: ' || v_got::text;
        assert (select count(*) from public.ascents a where a.user_id = v_who) = 1,
            'FAIL: (S10) the person does not have exactly one row after a save of one tries entry';
        select a.* into v_row from public.ascents a where a.user_id = v_who;
        assert not v_row.sent and v_row.imported and not v_row.deleted and v_row.source_catalog_id = v_prob
           and v_row.problem_name = (select c.name from public.catalog_problems c where c.source_catalog_id = v_prob)
           and v_row.problem_grade = '7A' and v_row.voted_grade = '7A' and v_row.board_layout_id = 5
           and v_row.date = '2026-10-10 15:00:00+00'::timestamptz and v_row.tries = 3 and v_row.stars = 2
           and v_row.comment = 'close' and v_row.user_problem_id is null and v_row.updated_at = now(),
            'FAIL: (S10) an imported tries row is not a marked, live row that is not a send, with the catalog''s name, grade and board and its own date, tries, stars and comment: '
            || to_jsonb(v_row)::text;
        assert v_row.id::text ~ '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
            'FAIL: (S10) the id of an imported tries row is not a random (version 4) uuid: ' || v_row.id::text;
        assert v_row.id <> public._t_entry_id(v_who, 7)
           and v_row.id <> extensions.uuid_generate_v5('ffece1de-94a8-413c-b2db-baa750045ac6'::uuid, v_who::text || '|7'),
            'FAIL: (S10) the id of an imported tries row is worked out from the person and the entry';
    end loop;
    select a.id into v_id_a from public.ascents a where a.user_id = v_a;
    select a.id into v_id_b from public.ascents a where a.user_id = v_b;
    assert v_id_a <> v_id_b,
        'FAIL: (S10) two people with the same tries entry on the same problem and day did not each get a row of their own';

    -- Taken out with its mark cleared, then saved once more.
    update public.ascents set deleted = true, imported = false, comment = '' where id = v_id_a;
    select to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text) into v_old from public.ascents a where a.id = v_id_a;
    v_got := public._t_save(public._t_running(v_a), v_rows);
    assert v_got = '{"result": "ok", "added": 1, "already_there": 0, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S10) after its row was taken out with the mark cleared, the tries entry was not added again: ' || v_got::text;
    assert (select count(*) from public.ascents a where a.user_id = v_a) = 2
       and (select to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text) from public.ascents a where a.id = v_id_a) = v_old,
        'FAIL: (S10) the tries entry did not come in as a new row beside the old one, or the old row was written';
    assert (select not a.sent and a.imported and not a.deleted and a.tries = 3 and a.comment = 'close'
                   and a.id::text ~ '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
            from public.ascents a where a.user_id = v_a and a.id <> v_id_a),
        'FAIL: (S10) the tries entry saved once more is not a new marked, live row under a new random id';
    perform public._t_topics();
    raise notice 'PASS: (S10) a tries entry comes in as a marked row that is not a send, under a random id: two people with the same entry on the same problem and day each get their own row, and the same entry saved once more after a removal gets a new id';
end $$;

-- (S10b) NAMED SAFETY PROPERTY (the save's part of it): no account can change another's climbs
-- through the save. Here for the two statements of the save that write rows which are already
-- in a logbook: the one that raises a tries row an import made, and the one that takes it out
-- for the day's send. Two people each have such a row, on the same problem and the same UTC
-- day. The second person's next saves carry, for that problem and day, first a tries entry
-- with more tries and then a send. Their own row is raised, and then taken out. The first
-- person's row is exactly as it was after each: not raised, not taken out, not written.
do $$
declare
    v_a      uuid := public._t_person();
    v_b      uuid := public._t_person();
    v_prob   text := public._t_problem();
    v_before jsonb;
    v_got    jsonb;
begin
    v_got := public._t_save(public._t_running(v_a), jsonb_build_array(
        public._t_entry(1, 'tries', v_prob, '2026-10-10 10:00:00+00', 3)));
    assert v_got ->> 'added' = '1', 'FAIL: (S10b) the first person''s tries row was not added: ' || v_got::text;
    v_got := public._t_save(public._t_running(v_b), jsonb_build_array(
        public._t_entry(1, 'tries', v_prob, '2026-10-10 11:00:00+00', 2)));
    assert v_got ->> 'added' = '1', 'FAIL: (S10b) the second person''s tries row was not added: ' || v_got::text;
    select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) order by a.id)
    into v_before from public.ascents a where a.user_id = v_a;

    -- More tries, in the second person's import.
    v_got := public._t_save(public._t_running(v_b), jsonb_build_array(
        public._t_entry(1, 'tries', v_prob, '2026-10-10 11:00:00+00', 9)));
    assert public._t_on(v_b, v_prob) = '[{"sent": false, "tries": 9, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S10b) the second person''s own tries row was not raised to 9, so this block shows nothing: ' || public._t_on(v_b, v_prob)::text;
    assert (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) order by a.id)
            from public.ascents a where a.user_id = v_a) = v_before,
        'FAIL: (S10b) a tries entry in ANOTHER person''s save raised or wrote this person''s imported tries row: ' || public._t_on(v_a, v_prob)::text;

    -- The day's send, in the second person's import.
    v_got := public._t_save(public._t_running(v_b), jsonb_build_array(
        public._t_entry(2, 'send', v_prob, '2026-10-10 12:00:00+00', 1)));
    assert public._t_on(v_b, v_prob) = '[{"sent": false, "tries": 9, "imported": true, "deleted": true},
                                         {"sent": true,  "tries": 1, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S10b) the second person''s send did not take their own tries row out, so this block shows nothing: ' || public._t_on(v_b, v_prob)::text;
    assert (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) order by a.id)
            from public.ascents a where a.user_id = v_a) = v_before,
        'FAIL: (S10b) a send in ANOTHER person''s save took this person''s imported tries row out, or wrote it: ' || public._t_on(v_a, v_prob)::text;
    perform public._t_topics();
    raise notice 'PASS: (S10b) NAMED SAFETY PROPERTY (the save''s part of it): a save raises and takes out the tries rows of its own person only: another person''s imported tries row on the same problem and day is left exactly as it was by both';
end $$;

-- (S11) A tries entry gives way to what the person logged by hand. It is skipped, and counted
-- as already there, when the person has, on that problem,
--   • any climb they logged by hand inside their own day (the 24 hours from the entry's
--     day_start), a send or a tries row; or
--   • a tries row they logged by hand on the same UTC day, whatever their own day says and
--     whatever id that row has. 0002's unique index allows one live row that is not a send per
--     person, problem and UTC day, so a second one would be more than a double: the index
--     would refuse it, and the whole save with it. The save does not raise.
-- (The person's day here starts at 14:00 UTC, as for someone ten hours ahead: half past
-- midnight UTC and eleven at night UTC are one UTC day and two days of theirs.)
-- What it does not give way to: a tries row by hand on another UTC day and outside the
-- person's day; a send by hand on the same UTC day but outside the person's day (a send does
-- not hold the tries row's place: the entry comes in beside it); a tries row on another
-- problem; another person's tries row; and a tries row the person logged by hand and deleted,
-- which is left as it is while the entry comes in as a new marked row.
-- Every climb the person logged by hand is afterwards exactly as it was.
do $$
declare
    v_p      uuid := public._t_person();
    v_other  uuid := public._t_person();
    d0       constant timestamptz := '2026-10-09 22:00:00+00';   -- a day that starts at 22:00 UTC
    d14      constant timestamptz := '2026-10-10 14:00:00+00';   -- a day that starts at 14:00 UTC
    v_hand   jsonb;
    v_hand_o jsonb;
    v_rows   jsonb;
    v_got    jsonb;
    v_id     uuid;
    v_added  int := 0;
    v_there  int := 0;
    c        record;
begin
    create temp table _t_s11 (
        entry bigint primary key, what text, problem text, at timestamptz, day_start timestamptz, comes_in boolean
    ) on commit drop;
    insert into _t_s11 (entry, what, at, day_start, comes_in) values
        ( 1, 'a tries row by hand that day',                                         '2026-10-10 15:00:00+00', d0,  false),
        ( 2, 'a send by hand that day',                                              '2026-10-10 15:00:00+00', d0,  false),
        ( 3, 'a tries row by hand on the same UTC day, on another day of the person''s', '2026-10-10 23:00:00+00', d14, false),
        ( 4, 'the same, the row by hand under an id of another make',                '2026-10-10 22:30:00+00', d14, false),
        ( 5, 'a tries row by hand inside the person''s day, on the UTC day before',  '2026-10-10 15:00:00+00', d0,  false),
        ( 6, 'a tries row by hand on the UTC day before, outside the person''s day', '2026-10-10 15:00:00+00', d0,  true),
        ( 7, 'a send by hand on the same UTC day, outside the person''s day',        '2026-10-10 23:00:00+00', d14, true),
        ( 8, 'a tries row by hand that day, on another problem',                     '2026-10-10 15:00:00+00', d0,  true),
        ( 9, 'another person''s tries row by hand that day',                         '2026-10-10 15:00:00+00', d0,  true),
        (10, 'a tries row by hand that day, deleted by the person',                  '2026-10-10 15:00:00+00', d0,  true);
    update _t_s11 set problem = public._t_problem();

    perform public._t_hand(v_p, (select problem from _t_s11 where entry = 1), '2026-10-10 09:00:00+00', false, 4);
    perform public._t_hand(v_p, (select problem from _t_s11 where entry = 2), '2026-10-10 09:00:00+00', true, 2);
    perform public._t_hand(v_p, (select problem from _t_s11 where entry = 3), '2026-10-10 00:30:00+00', false, 4);
    -- An id as the app made them once: worked out, not random.
    perform public._t_as(v_p, format(
        'insert into public.ascents (id, user_id, date, source_catalog_id, tries, sent, board_layout_id) '
        'values (%L, %L, %L, %L, 4, false, 7)',
        extensions.uuid_generate_v5('6ba7b810-9dad-11d1-80b4-00c04fd430c8'::uuid, 'an id of another make'),
        v_p, '2026-10-10 01:00:00+00', (select problem from _t_s11 where entry = 4)));
    perform public._t_hand(v_p, (select problem from _t_s11 where entry = 5), '2026-10-09 22:30:00+00', false, 4);
    perform public._t_hand(v_p, (select problem from _t_s11 where entry = 6), '2026-10-09 21:00:00+00', false, 4);
    perform public._t_hand(v_p, (select problem from _t_s11 where entry = 7), '2026-10-10 00:30:00+00', true, 2);
    perform public._t_hand(v_p, public._t_problem(), '2026-10-10 09:00:00+00', false, 4);
    perform public._t_hand(v_other, (select problem from _t_s11 where entry = 9), '2026-10-10 09:00:00+00', false, 4);
    v_id := public._t_hand(v_p, (select problem from _t_s11 where entry = 10), '2026-10-10 09:00:00+00', false, 4);
    perform public._t_as(v_p, format('update public.ascents set deleted = true where id = %L', v_id));

    select jsonb_agg(public._t_entry(s.entry, 'tries', s.problem, s.at, 3, jsonb_build_object('day_start', s.day_start))
                     order by s.entry)
    into v_rows from _t_s11 s;
    v_hand   := public._t_by_hand(v_p);
    v_hand_o := public._t_by_hand(v_other);
    assert (select count(*) from jsonb_object_keys(v_hand)) = 9,
        'FAIL: (S11) the person does not have the 9 climbs by hand this block is built on';

    v_got := public._t_save(public._t_running(v_p), v_rows);

    for c in select * from _t_s11 order by entry loop
        assert c.comes_in = exists (select 1 from public.ascents a
                                    where a.user_id = v_p and a.source_catalog_id = c.problem and a.date = c.at
                                      and a.imported and not a.sent and not a.deleted and a.tries = 3),
            format('FAIL: (S11) a tries entry, with %s: %s', c.what,
                   case when c.comes_in then 'it did not come in' else 'it came in beside what the person logged by hand' end);
        if c.comes_in then v_added := v_added + 1; else v_there := v_there + 1; end if;
    end loop;
    assert v_added = 5 and v_there = 5, 'FAIL: (S11) the cases are not the 5 and 5 meant';
    assert v_got = '{"result": "ok", "added": 5, "already_there": 5, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S11) the counts are not 5 added and 5 already there: ' || v_got::text;
    assert (select count(*) from public.ascents a where a.user_id = v_p and a.imported) = 5,
        'FAIL: (S11) the person does not have exactly the 5 tries rows of this import';
    assert public._t_by_hand(v_p) = v_hand and public._t_by_hand(v_other) = v_hand_o,
        'FAIL: (S11) a climb logged by hand was written by the save';
    perform public._t_topics();
    raise notice 'PASS: (S11) a tries entry is skipped as already there when the person logged anything of that problem by hand inside their own day, or a tries row on the same UTC day whatever its id; the save never runs into the unique index; a row on another day, a send outside the person''s day, another problem, another person and a deleted row do not block; no climb logged by hand is written';
end $$;

-- (S11b) Where the person's day ends, for a tries entry. The day is the 24 hours from its
-- start, and its last moment is not part of it: a send by hand at the very moment the day
-- ended does not hold the entry back, and one a second earlier does. (Both sends by hand are
-- on the entry's UTC day, where a send holds no tries row's place, so only the person's day
-- decides.)
do $$
declare
    v_p    uuid := public._t_person();
    d0     constant jsonb := '{"day_start": "2026-10-09T22:00:00+00:00"}';
    v_at   text := public._t_problem();
    v_in   text := public._t_problem();
    v_hand jsonb;
    v_got  jsonb;
begin
    perform public._t_hand(v_p, v_at, '2026-10-10 22:00:00+00', true, 2);
    perform public._t_hand(v_p, v_in, '2026-10-10 21:59:59+00', true, 2);
    v_hand := public._t_by_hand(v_p);
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'tries', v_at, '2026-10-10 15:00:00+00', 3, d0),
        public._t_entry(2, 'tries', v_in, '2026-10-10 15:00:00+00', 3, d0)));
    assert exists (select 1 from public.ascents a where a.user_id = v_p and a.imported and a.source_catalog_id = v_at),
        'FAIL: (S11b) a send by hand at the very moment the person''s day ended held a tries entry of that day back';
    assert not exists (select 1 from public.ascents a where a.user_id = v_p and a.imported and a.source_catalog_id = v_in),
        'FAIL: (S11b) a send by hand one second before the person''s day ended did not hold a tries entry of that day back';
    assert v_got = '{"result": "ok", "added": 1, "already_there": 1, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S11b) the counts are not 1 added and 1 already there: ' || v_got::text;
    assert public._t_by_hand(v_p) = v_hand, 'FAIL: (S11b) a send logged by hand was written by the save';
    perform public._t_topics();
    raise notice 'PASS: (S11b) for a tries entry the person''s day ends 24 hours after its start, the last moment not included';
end $$;

-- (S12) A tries entry that was imported before. Its row has a random id, so a later save cannot
-- know it by its id: it finds it by what it is, the person's row on that problem and UTC day
-- that is not a send.
--   • The same entry saved again is already there, and nothing is written.
--   • An imported tries row the person deleted by hand stays deleted, and no new row comes in.
--     The deleted row still carries its mark. That is what tells it from a row the person
--     logged themselves and deleted, which does not block (S11), and from one that was taken
--     out with its mark cleared, after which the entry comes in anew (S10).
do $$
declare
    v_p      uuid := public._t_person();
    v_one    text := public._t_problem();
    v_two    text := public._t_problem();
    v_rows   jsonb := jsonb_build_array(public._t_entry(1, 'tries', v_one, '2026-10-10 15:00:00+00', 3),
                                        public._t_entry(2, 'tries', v_two, '2026-10-10 16:00:00+00', 4));
    v_before jsonb;
    v_got    jsonb;
begin
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 2, "already_there": 0, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S12) the first save did not add its two tries rows: ' || v_got::text;

    v_before := public._t_all() -> 'ascents';
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 2, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S12) a second save of the same tries entries did not answer 0 added and 2 already there: ' || v_got::text;
    assert public._t_all() -> 'ascents' = v_before,
        'FAIL: (S12) a second save of the same tries entries wrote a climb';

    assert public._t_as(v_p, format('update public.ascents set deleted = true where source_catalog_id = %L', v_two)) = 1,
        'FAIL: (S12) the person could not delete their imported tries row';
    assert public._t_on(v_p, v_two) = '[{"sent": false, "tries": 4, "imported": true, "deleted": true}]'::jsonb,
        'FAIL: (S12) a tries row the person deleted by hand did not keep its mark, so this block shows nothing';
    v_before := public._t_all() -> 'ascents';
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 2, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S12) after the person deleted an imported tries row, a save of the same entries did not answer 0 added and 2 already there: ' || v_got::text;
    assert public._t_on(v_p, v_two) = '[{"sent": false, "tries": 4, "imported": true, "deleted": true}]'::jsonb,
        'FAIL: (S12) an imported tries row the person deleted did not stay deleted, or a new row came in beside it: ' || public._t_on(v_p, v_two)::text;
    assert public._t_all() -> 'ascents' = v_before,
        'FAIL: (S12) a save after the person deleted an imported tries row wrote a climb';
    perform public._t_topics();
    raise notice 'PASS: (S12) a tries entry imported before is found by person, problem and UTC day: saved again it is already there and nothing is written; an imported tries row the person deleted stays deleted and no new row comes in';
end $$;

-- (S13) Several tries entries of one problem on one UTC day, in one save, are ONE logbook row
-- with the tries added up. (The unique index allows one such row; two would be refused, and the
-- save with them.) The row has the date, stars and comment of the earliest entry, by time and
-- then by entry number, whatever the order of the list. Entries of one problem on two UTC days
-- are two rows, one second apart or not, and so are entries of two problems on one day.
-- The counts still add up to the climbs that were sent: one added for the day's row, and the
-- entries folded into it counted as already there.
do $$
declare
    v_p    uuid := public._t_person();
    v_a    text := public._t_problem();
    v_b    text := public._t_problem();
    v_c    text := public._t_problem();
    v_d    text := public._t_problem();
    v_got  jsonb;
begin
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(2, 'tries', v_a, '2026-10-10 17:00:00+00', 3, '{"stars": 4, "comment": "later"}'),
        public._t_entry(1, 'tries', v_a, '2026-10-10 15:00:00+00', 2, '{"stars": 1, "comment": "first go"}'),
        public._t_entry(5, 'tries', v_b, '2026-10-11 00:00:00+00', 4),
        public._t_entry(4, 'tries', v_b, '2026-10-10 23:59:59+00', 2),
        public._t_entry(3, 'tries', v_b, '2026-10-10 08:00:00+00', 1),
        public._t_entry(6, 'tries', v_c, '2026-10-10 15:00:00+00', 5),
        public._t_entry(8, 'tries', v_d, '2026-10-10 12:00:00+00', 1, '{"stars": 5, "comment": "entry 8"}'),
        public._t_entry(7, 'tries', v_d, '2026-10-10 12:00:00+00', 6, '{"stars": 2, "comment": "entry 7"}')));
    assert public._t_on(v_p, v_a) = '[{"sent": false, "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S13) two tries entries of one problem on one UTC day are not one row with the tries added up: ' || public._t_on(v_p, v_a)::text;
    assert (select a.date = '2026-10-10 15:00:00+00'::timestamptz and a.stars = 1 and a.comment = 'first go'
            from public.ascents a where a.user_id = v_p and a.source_catalog_id = v_a),
        'FAIL: (S13) the day''s row does not carry the date, stars and comment of the earliest entry';
    assert public._t_on(v_p, v_b) = '[{"sent": false, "tries": 3, "imported": true, "deleted": false},
                                      {"sent": false, "tries": 4, "imported": true, "deleted": false}]'::jsonb
       and (select array_agg(a.date order by a.date) from public.ascents a where a.user_id = v_p and a.source_catalog_id = v_b)
           = array['2026-10-10 08:00:00+00'::timestamptz, '2026-10-11 00:00:00+00'::timestamptz],
        'FAIL: (S13) tries entries of one problem on two UTC days are not two rows, each with its own day''s tries: ' || public._t_on(v_p, v_b)::text;
    assert public._t_on(v_p, v_c) = '[{"sent": false, "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S13) a single tries entry was changed by the folding: ' || public._t_on(v_p, v_c)::text;
    assert public._t_on(v_p, v_d) = '[{"sent": false, "tries": 7, "imported": true, "deleted": false}]'::jsonb
       and (select a.stars = 2 and a.comment = 'entry 7' from public.ascents a where a.user_id = v_p and a.source_catalog_id = v_d),
        'FAIL: (S13) of two entries at the same moment, the row does not carry what the lower entry number has';
    assert v_got = '{"result": "ok", "added": 5, "already_there": 3, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S13) eight tries entries that make five rows did not answer 5 added and 3 already there: ' || v_got::text;
    perform public._t_topics();
    raise notice 'PASS: (S13) tries entries of one problem on one UTC day in one save are one row with the tries added up and the earliest entry''s date, stars and comment; other days and other problems keep rows of their own; the counts add up to the climbs sent';
end $$;

-- (S13b) "First" in the fold is first BY TIME, whatever the entry numbers say, and climbs that
-- wait are never folded.
--   A  two tries entries of one problem and day, the earlier one with the higher number: the
--      day's row has the date, stars and comment of the earlier.
--   B  two sends and a tries entry of one problem and day, the earlier send with the higher
--      number: the tries are added to the earlier send.
--   C  two tries entries of one day on a problem the catalog lacks, and two on one day that
--      came with no catalog id at all: each waits with its own tries.
do $$
declare
    v_p    uuid := public._t_person();
    v_a    text := public._t_problem();
    v_b    text := public._t_problem();
    v_got  jsonb;
begin
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(20, 'tries', v_a, '2026-10-10 09:00:00+00', 2, '{"stars": 3, "comment": "the earlier"}'),
        public._t_entry(10, 'tries', v_a, '2026-10-10 14:00:00+00', 4, '{"stars": 1, "comment": "the later"}'),
        public._t_entry(40, 'send',  v_b, '2026-10-10 09:00:00+00', 1),
        public._t_entry(30, 'send',  v_b, '2026-10-10 14:00:00+00', 1),
        public._t_entry(35, 'tries', v_b, '2026-10-10 11:00:00+00', 3),
        public._t_entry(51, 'tries', 's13b-not-in-the-catalog', '2026-10-10 10:00:00+00', 2),
        public._t_entry(52, 'tries', 's13b-not-in-the-catalog', '2026-10-10 11:00:00+00', 3),
        public._t_entry(53, 'tries', null, '2026-10-10 12:00:00+00', 4, '{"hold_key": "aa"}'),
        public._t_entry(54, 'tries', null, '2026-10-10 13:00:00+00', 5, '{"hold_key": "bb"}')));
    assert (select a.tries = 6 and a.stars = 3 and a.comment = 'the earlier' and a.date = '2026-10-10 09:00:00+00'::timestamptz
            from public.ascents a where a.user_id = v_p and a.source_catalog_id = v_a),
        'FAIL: (S13b) A: the day''s row does not carry the date, stars and comment of the entry that is earlier by time, which has the higher number';
    assert (select array_agg(a.tries order by a.date) from public.ascents a
            where a.user_id = v_p and a.source_catalog_id = v_b and a.sent) = array[4, 1],
        'FAIL: (S13b) B: the day''s tries were not added to the send that is earlier by time, which has the higher number: '
        || public._t_on(v_p, v_b)::text;
    assert (select array_agg((w.climb ->> 'tries')::int order by (w.climb ->> 'date')::timestamptz)
            from public.logbook_import_waiting w where w.user_id = v_p) = array[2, 3, 4, 5],
        'FAIL: (S13b) C: climbs that wait were folded: their tries are not each their own';
    assert v_got = '{"result": "ok", "added": 3, "already_there": 2, "waiting": 4, "left_out": 0}'::jsonb,
        'FAIL: (S13b) the counts are not 3 added, 2 already there and 4 waiting: ' || v_got::text;
    perform public._t_topics();
    raise notice 'PASS: (S13b) the fold follows time, not entry numbers: the day''s tries row has what the earlier entry carries, and a day''s tries go to its earlier send; climbs that wait are never folded';
end $$;

-- (S13c) The day of a climb is its UTC day, whatever time zone the session keeps. The API can
-- hand a call a session whose time zone is not UTC, and a day worked out in that zone would be
-- another day for the same climb. So this whole block runs in a session 14 hours ahead of UTC,
-- where half past eleven at night UTC is already the next day.
--   A  two tries entries of one problem at 23:30 and at 00:30 UTC are on two UTC days: two
--      rows.
--   B  a tries row an import made at 23:30 UTC is found again by its UTC day: the same entry
--      with more tries raises it.
--   C  such a row gives way to a send of its UTC day, at 23:45 UTC.
--   D  such a row, deleted by the person, is found again as well: its entry does not come in
--      anew.
--   E  a send that came with no day_start has the UTC day of its own time for its day: a send
--      by hand at 00:10 UTC stands for an imported send at 23:50 UTC, nearly 24 hours later.
do $$
declare
    v_p   uuid := public._t_person();
    v_a   text := public._t_problem();
    v_b   text := public._t_problem();
    v_c   text := public._t_problem();
    v_d   text := public._t_problem();
    v_e   text := public._t_problem();
    v_got jsonb;
begin
    set local timezone = 'Pacific/Kiritimati';
    perform public._t_hand(v_p, v_e, '2026-10-10 00:10:00+00');
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'tries', v_a, '2026-10-10 23:30:00+00', 2),
        public._t_entry(2, 'tries', v_a, '2026-10-11 00:30:00+00', 3),
        public._t_entry(3, 'tries', v_b, '2026-10-10 23:30:00+00', 2),
        public._t_entry(4, 'tries', v_c, '2026-10-10 23:30:00+00', 2),
        public._t_entry(5, 'tries', v_d, '2026-10-10 23:30:00+00', 2),
        public._t_entry(6, 'send',  v_e, '2026-10-10 23:50:00+00')));
    assert public._t_on(v_p, v_a) = '[{"sent": false, "tries": 2, "imported": true, "deleted": false},
                                      {"sent": false, "tries": 3, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S13c) A: in a session 14 hours ahead of UTC, two tries entries on two UTC days are not two rows: ' || public._t_on(v_p, v_a)::text;
    assert not exists (select 1 from public.ascents a where a.user_id = v_p and a.imported and a.source_catalog_id = v_e),
        'FAIL: (S13c) E: in a session 14 hours ahead of UTC, a send with no day_start did not have its own UTC day for its day';
    assert v_got = '{"result": "ok", "added": 5, "already_there": 1, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S13c) the first save did not answer 5 added and 1 already there: ' || v_got::text;

    assert public._t_as(v_p, format('update public.ascents set deleted = true where source_catalog_id = %L', v_d)) = 1,
        'FAIL: (S13c) the person could not delete their imported tries row';
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(3, 'tries', v_b, '2026-10-10 23:30:00+00', 5),
        public._t_entry(4, 'tries', v_c, '2026-10-10 23:30:00+00', 2),
        public._t_entry(7, 'send',  v_c, '2026-10-10 23:45:00+00', 1),
        public._t_entry(5, 'tries', v_d, '2026-10-10 23:30:00+00', 2)));
    assert public._t_on(v_p, v_b) = '[{"sent": false, "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S13c) B: in a session 14 hours ahead of UTC, an imported tries row was not found by its UTC day and raised: ' || public._t_on(v_p, v_b)::text;
    assert public._t_on(v_p, v_c) = '[{"sent": false, "tries": 2, "imported": true, "deleted": true},
                                      {"sent": true,  "tries": 3, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S13c) C: in a session 14 hours ahead of UTC, an imported tries row did not give way to the send of its UTC day: ' || public._t_on(v_p, v_c)::text;
    assert public._t_on(v_p, v_d) = '[{"sent": false, "tries": 2, "imported": true, "deleted": true}]'::jsonb,
        'FAIL: (S13c) D: in a session 14 hours ahead of UTC, an imported tries row the person deleted was not found by its UTC day: ' || public._t_on(v_p, v_d)::text;
    assert v_got = '{"result": "ok", "added": 1, "already_there": 3, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S13c) the second save did not answer 1 added and 3 already there: ' || v_got::text;
    perform public._t_topics();
    raise notice 'PASS: (S13c) the day of a climb is its UTC day in a session that keeps another time zone: for the fold, for finding, raising and taking out an imported tries row, and for the day of a send that came with no day_start';
end $$;

-- (S14) Importing in the middle of a day, and again later. A tries row an import made still
-- carries the mark as long as the person has not changed its tries, and while it does, a later
-- save keeps it in step with the import:
--   A  the day's total grew from 3 to 5: the row reads 5.
--   B  the row reads 5 and the import now says 4: it stays 5. It is never lowered.
--   C  the same total again: nothing is written.
--   F  the person gave the row stars and a comment, which leaves the mark on: the row is
--      raised to the new total, and keeps their stars and their comment.
-- Once the person adds a try by hand the row is their own (the pin takes the mark off), and the
-- import leaves it alone: the entry is skipped as already there, whatever total it carries.
--   D  the person's write left the row inside the entry's day;
--   E  the person's write left it outside that day, on the same UTC day.
-- An entry that meets its row is counted as already there, raised or not: no climb was added.
do $$
declare
    v_p     uuid := public._t_person();
    v_a     text := public._t_problem();
    v_b     text := public._t_problem();
    v_c     text := public._t_problem();
    v_d     text := public._t_problem();
    v_e     text := public._t_problem();
    v_f     text := public._t_problem();
    d0      constant jsonb := '{"day_start": "2026-10-09T22:00:00+00:00"}';
    d14     constant jsonb := '{"day_start": "2026-10-10T14:00:00+00:00"}';
    v_at    constant timestamptz := '2026-10-10 15:00:00+00';
    v_late  constant timestamptz := '2026-10-10 23:00:00+00';
    v_got   jsonb;
    v_ctid  jsonb;
    v_hand  jsonb;
    v_moved text[];
begin
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'tries', v_a, v_at, 3, d0), public._t_entry(2, 'tries', v_b, v_at, 5, d0),
        public._t_entry(3, 'tries', v_c, v_at, 3, d0), public._t_entry(4, 'tries', v_d, v_at, 3, d0),
        public._t_entry(5, 'tries', v_e, v_late, 3, d14), public._t_entry(6, 'tries', v_f, v_at, 3, d0)));
    assert v_got ->> 'added' = '6', 'FAIL: (S14) the first save did not add its six tries rows: ' || v_got::text;

    -- The person, through the API: a try more on D and on E, stars and a comment on F.
    assert public._t_as(v_p, format($q$update public.ascents set tries = 6, date = '2026-10-10 16:30:00+00' where source_catalog_id = %L$q$, v_d)) = 1
       and public._t_as(v_p, format($q$update public.ascents set tries = 6, date = '2026-10-10 02:00:00+00' where source_catalog_id = %L$q$, v_e)) = 1
       and public._t_as(v_p, format($q$update public.ascents set stars = 5, comment = 'my note' where source_catalog_id = %L$q$, v_f)) = 1,
        'FAIL: (S14) the person could not change their imported tries rows';
    assert public._t_on(v_p, v_d) = '[{"sent": false, "tries": 6, "imported": false, "deleted": false}]'::jsonb
       and public._t_on(v_p, v_e) = '[{"sent": false, "tries": 6, "imported": false, "deleted": false}]'::jsonb
       and public._t_on(v_p, v_f) = '[{"sent": false, "tries": 3, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S14) the pin did not take the mark off the two rows the person added a try to, or took it off the one they only annotated: this block shows nothing';

    select jsonb_object_agg(a.source_catalog_id, a.ctid::text) into v_ctid from public.ascents a where a.user_id = v_p;
    v_hand := public._t_by_hand(v_p);
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'tries', v_a, v_at, 5, d0), public._t_entry(2, 'tries', v_b, v_at, 4, d0),
        public._t_entry(3, 'tries', v_c, v_at, 3, d0), public._t_entry(4, 'tries', v_d, v_at, 4, d0),
        public._t_entry(5, 'tries', v_e, v_late, 9, d14), public._t_entry(6, 'tries', v_f, v_at, 7, d0)));

    assert public._t_on(v_p, v_a) = '[{"sent": false, "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S14) A: an imported tries row of 3 was not raised to the day''s new total of 5: ' || public._t_on(v_p, v_a)::text;
    assert public._t_on(v_p, v_b) = '[{"sent": false, "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S14) B: an imported tries row of 5 did not stay 5 when the import said 4: ' || public._t_on(v_p, v_b)::text;
    assert public._t_on(v_p, v_c) = '[{"sent": false, "tries": 3, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S14) C: an imported tries row changed though the total did not: ' || public._t_on(v_p, v_c)::text;
    assert public._t_on(v_p, v_d) = '[{"sent": false, "tries": 6, "imported": false, "deleted": false}]'::jsonb,
        'FAIL: (S14) D: a tries row the person raised by hand to 6 did not stay 6 and their own: ' || public._t_on(v_p, v_d)::text;
    assert public._t_on(v_p, v_e) = '[{"sent": false, "tries": 6, "imported": false, "deleted": false}]'::jsonb,
        'FAIL: (S14) E: a tries row the person raised by hand to 6 did not stay 6 and their own when the import said 9: ' || public._t_on(v_p, v_e)::text;
    assert public._t_on(v_p, v_f) = '[{"sent": false, "tries": 7, "imported": true, "deleted": false}]'::jsonb
       and (select a.stars = 5 and a.comment = 'my note' and a.date = v_at
            from public.ascents a where a.user_id = v_p and a.source_catalog_id = v_f),
        'FAIL: (S14) F: an imported tries row the person annotated was not raised to 7, or lost their stars and comment';
    assert v_got = '{"result": "ok", "added": 0, "already_there": 6, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S14) six tries entries that met their rows did not answer 0 added and 6 already there: ' || v_got::text;

    -- Only the two rows that were raised were written.
    select array_agg(w.row_name order by w.row_name)
    into v_moved
    from (select case a.source_catalog_id when v_a then 'A' when v_b then 'B' when v_c then 'C'
                                          when v_d then 'D' when v_e then 'E' when v_f then 'F' end as row_name
          from public.ascents a
          where a.user_id = v_p and a.ctid::text <> v_ctid ->> a.source_catalog_id) w;
    assert v_moved = array['A', 'F'],
        'FAIL: (S14) the rows the second save wrote are not exactly the two it raised: ' || coalesce(v_moved::text, 'none');
    assert public._t_by_hand(v_p) = v_hand,
        'FAIL: (S14) a tries row the person had made their own was written by the save';
    assert (select count(*) from public.ascents a where a.user_id = v_p) = 6,
        'FAIL: (S14) the second save left the person with other than six rows';
    perform public._t_topics();
    raise notice 'PASS: (S14) a tries row that still has the mark is raised to the import''s new total (3 to 5), never lowered (5 stays 5 at 4) and keeps the person''s stars and comment; a row the person added a try to is their own: the entry is skipped as already there and the row stays 6';
end $$;

-- (S14b) What a save does to a tries row an import made depends on what the import carries for
-- that problem and day, and not on what the person logged by hand beside it. The person logs a
-- send by hand on a day that has an imported tries row of 3. A later save carries 5 tries for
-- that day: no climb is added (the entry is already there), the import's own row reads 5, and
-- the send the person logged is not written.
do $$
declare
    v_p    uuid := public._t_person();
    v_prob text := public._t_problem();
    d0     constant jsonb := '{"day_start": "2026-10-09T22:00:00+00:00"}';
    v_hand jsonb;
    v_got  jsonb;
begin
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'tries', v_prob, '2026-10-10 15:00:00+00', 3, d0)));
    assert v_got ->> 'added' = '1', 'FAIL: (S14b) the first save did not add its tries row: ' || v_got::text;
    perform public._t_hand(v_p, v_prob, '2026-10-10 18:00:00+00', true, 2);
    v_hand := public._t_by_hand(v_p);

    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'tries', v_prob, '2026-10-10 15:00:00+00', 5, d0)));
    assert v_got = '{"result": "ok", "added": 0, "already_there": 1, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S14b) the tries entry was not counted as already there: ' || v_got::text;
    assert public._t_on(v_p, v_prob) = '[{"sent": false, "tries": 5, "imported": true, "deleted": false},
                                         {"sent": true, "tries": 2, "imported": false, "deleted": false}]'::jsonb,
        'FAIL: (S14b) beside a send the person logged by hand, the import''s own tries row was not raised from 3 to 5: '
        || public._t_on(v_p, v_prob)::text;
    assert public._t_by_hand(v_p) = v_hand, 'FAIL: (S14b) the send the person logged by hand was written by the save';
    perform public._t_topics();
    raise notice 'PASS: (S14b) an imported tries row follows the import''s total also on a day the person logged a send by hand: it is raised from 3 to 5, no climb is added, and the person''s send is not written';
end $$;

-- (S15) The day got a send. An import in the middle of a day brought a tries row of 3; later
-- the person sent the problem, in 2 more tries. The next save carries the send, and the tries
-- row the import made gives way to it, so that the day ends as if it had been imported once,
-- at its end:
--   A  the send arrives with the day's tries folded in (5): the tries row is deleted, keeping
--      its mark, and the send comes in with 5 tries.
--   B  the list carries the tries entry (3) and the send (2) as two climbs: the save folds them
--      itself, and the result is the same, a send with 5.
--   C  the person added a try by hand in between, so the tries row is their own (6 tries, no
--      mark): the send comes in beside it, and their row is not written.
--   D  the person logged the send by hand too: the import's send is skipped as already there,
--      and the import's tries row is taken out all the same.
--   E  a send of the same problem on another UTC day, and a send of another problem that day,
--      leave the tries row alone.
-- A third save of the same climbs changes nothing. And should a later save carry the day's
-- tries entry again without the send, the deleted tries row stays deleted: it still has its
-- mark.
do $$
declare
    v_p    uuid := public._t_person();
    v_a    text := public._t_problem();
    v_b    text := public._t_problem();
    v_c    text := public._t_problem();
    v_d    text := public._t_problem();
    v_e    text := public._t_problem();
    v_e2   text := public._t_problem();
    d0     constant jsonb := '{"day_start": "2026-10-09T22:00:00+00:00"}';
    d1     constant jsonb := '{"day_start": "2026-10-10T22:00:00+00:00"}';
    v_noon constant timestamptz := '2026-10-10 15:00:00+00';
    v_eve  constant timestamptz := '2026-10-10 17:00:00+00';
    v_list jsonb;
    v_got  jsonb;
    v_hand jsonb;
    v_all  jsonb;
begin
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'tries', v_a, v_noon, 3, d0), public._t_entry(2, 'tries', v_b, v_noon, 3, d0),
        public._t_entry(3, 'tries', v_c, v_noon, 3, d0), public._t_entry(4, 'tries', v_d, v_noon, 3, d0),
        public._t_entry(5, 'tries', v_e, v_noon, 3, d0)));
    assert v_got ->> 'added' = '5', 'FAIL: (S15) the first save did not add its five tries rows: ' || v_got::text;

    assert public._t_as(v_p, format($q$update public.ascents set tries = 6, date = '2026-10-10 16:30:00+00' where source_catalog_id = %L$q$, v_c)) = 1,
        'FAIL: (S15) the person could not add a try to their imported tries row';
    perform public._t_hand(v_p, v_d, '2026-10-10 18:00:00+00', true, 2);
    v_hand := public._t_by_hand(v_p);
    assert (select count(*) from jsonb_object_keys(v_hand)) = 2,
        'FAIL: (S15) the person does not have the two climbs of their own this block is built on';

    v_list := jsonb_build_array(
        public._t_entry(11, 'send', v_a, v_eve, 5, d0),
        public._t_entry(12, 'send', v_b, v_eve, 2, d0), public._t_entry(2, 'tries', v_b, v_noon, 3, d0),
        public._t_entry(13, 'send', v_c, v_eve, 5, d0),
        public._t_entry(14, 'send', v_d, v_eve, 5, d0),
        public._t_entry(15, 'send', v_e, '2026-10-11 15:00:00+00', 1, d1),
        public._t_entry(16, 'send', v_e2, v_eve, 1, d0));
    v_got := public._t_save(public._t_running(v_p), v_list);

    assert public._t_on(v_p, v_a) = '[{"sent": false, "tries": 3, "imported": true, "deleted": true},
                                      {"sent": true, "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S15) A: when the send arrived with the day''s tries folded in, the import''s tries row was not deleted with its mark kept, or the send does not carry 5: '
        || public._t_on(v_p, v_a)::text;
    assert public._t_on(v_p, v_b) = '[{"sent": false, "tries": 3, "imported": true, "deleted": true},
                                      {"sent": true, "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S15) B: a tries entry of 3 and a send in 2 for one day did not end as a deleted tries row and a send with 5: '
        || public._t_on(v_p, v_b)::text;
    assert public._t_on(v_p, v_c) = '[{"sent": false, "tries": 6, "imported": false, "deleted": false},
                                      {"sent": true, "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S15) C: the send did not come in beside the tries row the person had made their own: '
        || public._t_on(v_p, v_c)::text;
    assert public._t_on(v_p, v_d) = '[{"sent": false, "tries": 3, "imported": true, "deleted": true},
                                      {"sent": true, "tries": 2, "imported": false, "deleted": false}]'::jsonb,
        'FAIL: (S15) D: with the send logged by hand too, the import''s send was not skipped, or its tries row was not taken out: '
        || public._t_on(v_p, v_d)::text;
    assert public._t_on(v_p, v_e) = '[{"sent": false, "tries": 3, "imported": true, "deleted": false},
                                      {"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb
       and public._t_on(v_p, v_e2) = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S15) E: a send on another UTC day, or of another problem, touched the tries row: ' || public._t_on(v_p, v_e)::text;
    assert v_got = '{"result": "ok", "added": 5, "already_there": 2, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S15) the counts are not 5 added and 2 already there: ' || v_got::text;
    assert public._t_by_hand(v_p) = v_hand, 'FAIL: (S15) a climb of the person''s own was written by the save';

    -- The same climbs once more: nothing changes.
    v_all := public._t_all() -> 'ascents';
    v_got := public._t_save(public._t_running(v_p), v_list);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 7, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S15) a third save of the same climbs did not answer 0 added and 7 already there: ' || v_got::text;
    assert public._t_all() -> 'ascents' = v_all, 'FAIL: (S15) a third save of the same climbs wrote a climb';

    -- The day's tries entry alone, without the send: the deleted row stays deleted.
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(public._t_entry(1, 'tries', v_a, v_noon, 4, d0)));
    assert v_got = '{"result": "ok", "added": 0, "already_there": 1, "waiting": 0, "left_out": 0}'::jsonb
       and public._t_all() -> 'ascents' = v_all,
        'FAIL: (S15) a tries entry for a day whose tries row gave way to a send brought a tries row back: ' || v_got::text;
    perform public._t_topics();
    raise notice 'PASS: (S15) when the day gets a send, the tries row the import made is deleted (keeping its mark) and the send carries the folded total of 5, whether the import service folded or the save did; a row the person made their own stays beside the send; a send the person logged by hand too still takes the import''s tries row out; other days and problems are left alone';
end $$;

-- (S15b) An imported send follows its entry too: it is raised when the entry's total has
-- grown, and never lowered. The send is found by its id, and it is raised only while it is in
-- the person's logbook live, still a send and still marked. Only its tries change, and its
-- updated_at with them. The entry counts as already there, and the row's board is nudged.
--   A  imported with 2 tries, and the entry now carries 5: the row reads 5. In a later save the
--      entry carries 3: the row stays 5, and is not written.
--   B  the entry still carries 2, and a tries entry of 3 for that problem and day has joined
--      the list: the tries are folded into the send, its total is 5, and the row reads 5.
--   F  the person typed 4 on the imported send (it keeps its mark): 5 is higher, and the row
--      reads 5.
--   J  the catalog has marked the send's problem deleted since: the row is found by its id
--      all the same, and reads 5. It does not wait.
-- Not raised and not written, though the entry of each now carries 5:
--   C  a send logged by hand, for which the entry was passed over;
--   D  an imported send the person deleted;
--   E  an imported send the person turned into a tries row;
--   G  an imported send on which the person typed 7 (nothing lowers a send);
--   H  an imported send the person deleted and brought back, which took its mark off: it is
--      their own now.
-- And K, whose entry carries what the row has, is not written either.
-- Each save is a statement, and so a transaction, of its own: a row that is written shows in
-- its updated_at as well as in the place it is stored at.
create table public._t_s15b as
    select p.id as person, public._t_session(p.id, 7) as session,
           public._t_problem() as p_a, public._t_problem() as p_b, public._t_problem() as p_c, public._t_problem() as p_d,
           public._t_problem() as p_e, public._t_problem() as p_f, public._t_problem() as p_g, public._t_problem() as p_h,
           public._t_problem() as p_j, public._t_problem() as p_k, null::jsonb as before
    from (select public._t_person() as id) p;
do $$
declare
    s     public._t_s15b := (select t from public._t_s15b t);
    v_got jsonb;
begin
    perform public._t_hand(s.person, s.p_c, '2026-10-10 15:05:00+00');
    v_got := public._t_save(public._t_running(s.person), jsonb_build_array(
        public._t_entry(1,  'send', s.p_a, '2026-10-10 15:00:00+00', 2, '{"stars": 3, "comment": "as imported"}'),
        public._t_entry(2,  'send', s.p_b, '2026-10-10 15:00:00+00', 2),
        public._t_entry(3,  'send', s.p_c, '2026-10-10 15:00:00+00', 2),
        public._t_entry(4,  'send', s.p_d, '2026-10-10 15:00:00+00', 2),
        public._t_entry(5,  'send', s.p_e, '2026-10-10 15:00:00+00', 2),
        public._t_entry(6,  'send', s.p_f, '2026-10-10 15:00:00+00', 2),
        public._t_entry(7,  'send', s.p_g, '2026-10-10 15:00:00+00', 2),
        public._t_entry(8,  'send', s.p_h, '2026-10-10 15:00:00+00', 2),
        public._t_entry(9,  'send', s.p_j, '2026-10-10 15:00:00+00', 2),
        public._t_entry(10, 'send', s.p_k, '2026-10-10 15:00:00+00', 2)));
    assert v_got = '{"result": "ok", "added": 9, "already_there": 1, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S15b) the first save did not answer 9 added and 1 already there: ' || v_got::text;

    -- What the person does to their imported sends, and what the catalog does to one problem.
    assert public._t_as(s.person, format('update public.ascents set deleted = true where id = %L', public._t_entry_id(s.person, 4))) = 1
       and public._t_as(s.person, format('update public.ascents set sent = false where id = %L', public._t_entry_id(s.person, 5))) = 1
       and public._t_as(s.person, format('update public.ascents set tries = 4 where id = %L', public._t_entry_id(s.person, 6))) = 1
       and public._t_as(s.person, format('update public.ascents set tries = 7 where id = %L', public._t_entry_id(s.person, 7))) = 1
       and public._t_as(s.person, format('update public.ascents set deleted = true where id = %L', public._t_entry_id(s.person, 8))) = 1
       and public._t_as(s.person, format('update public.ascents set deleted = false where id = %L', public._t_entry_id(s.person, 8))) = 1,
        'FAIL: (S15b) the person could not edit their imported sends';
    assert (select bool_and(a.imported) from public.ascents a
            where a.id in (public._t_entry_id(s.person, 4), public._t_entry_id(s.person, 5),
                           public._t_entry_id(s.person, 6), public._t_entry_id(s.person, 7)))
       and (select not a.imported and not a.deleted from public.ascents a where a.id = public._t_entry_id(s.person, 8)),
        'FAIL: (S15b) the marks are not as this block is built on them: kept by D, E, F and G, taken off H';
    update public.catalog_problems set deleted = true where source_catalog_id = s.p_j;
    update public._t_s15b t
       set before = (select jsonb_object_agg(a.id, to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text))
                     from public.ascents a where a.user_id = t.person);
    perform public._t_topics();
end $$;
do $$
declare
    s      public._t_s15b := (select t from public._t_s15b t);
    v_got  jsonb;
    v_sent jsonb;
    v_now  jsonb;
    c      record;
begin
    assert (select max(a.updated_at) < now() from public.ascents a where a.user_id = s.person),
        'FAIL: (S15b) the first save and the edits were not made in an earlier transaction';
    v_got := public._t_save(public._t_running(s.person), jsonb_build_array(
        public._t_entry(1,  'send',  s.p_a, '2026-10-10 15:00:00+00', 5, '{"stars": 3, "comment": "as imported"}'),
        public._t_entry(2,  'send',  s.p_b, '2026-10-10 15:00:00+00', 2),
        public._t_entry(11, 'tries', s.p_b, '2026-10-10 14:00:00+00', 3),
        public._t_entry(3,  'send',  s.p_c, '2026-10-10 15:00:00+00', 5),
        public._t_entry(4,  'send',  s.p_d, '2026-10-10 15:00:00+00', 5),
        public._t_entry(5,  'send',  s.p_e, '2026-10-10 15:00:00+00', 5),
        public._t_entry(6,  'send',  s.p_f, '2026-10-10 15:00:00+00', 5),
        public._t_entry(7,  'send',  s.p_g, '2026-10-10 15:00:00+00', 5),
        public._t_entry(8,  'send',  s.p_h, '2026-10-10 15:00:00+00', 5),
        public._t_entry(9,  'send',  s.p_j, '2026-10-10 15:00:00+00', 5),
        public._t_entry(10, 'send',  s.p_k, '2026-10-10 15:00:00+00', 2)));
    select coalesce(jsonb_agg(n), '[]'::jsonb) into v_sent
    from jsonb_array_elements(public._t_nudges()) n where n ->> 'topic' like 'session:%';
    select jsonb_object_agg(a.id, to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text))
    into v_now from public.ascents a where a.user_id = s.person;

    -- Raised: to 5, and nothing else of the row is other than it was.
    for c in
        select t.what, public._t_entry_id(s.person, t.entry)::text as id
        from (values (1, 'A: imported with 2, and the entry now carries 5'),
                     (2, 'B: imported with 2, and a tries entry of 3 is folded into the entry'),
                     (6, 'F: the person typed 4, and the entry carries 5'),
                     (9, 'J: its problem is marked deleted in the catalog, and the entry carries 5')) as t(entry, what)
        order by t.entry
    loop
        assert (v_now -> c.id ->> 'tries')::int = 5,
            format('FAIL: (S15b) %s: the row reads %s, not 5', c.what, v_now -> c.id ->> 'tries');
        assert (v_now -> c.id) - array['tries', 'updated_at', 'ctid', 'xmin'] = (s.before -> c.id) - array['tries', 'updated_at', 'ctid', 'xmin']
           and (v_now -> c.id ->> 'updated_at')::timestamptz = now(),
            format('FAIL: (S15b) %s: raising the row changed more than its tries and its updated_at: %s', c.what, v_now -> c.id);
    end loop;
    -- Not raised: every other row of the person is exactly as it was, and was not written.
    for c in
        select t.what, coalesce(public._t_entry_id(s.person, t.entry)::text,
                                (select a.id::text from public.ascents a where a.user_id = s.person and a.source_catalog_id = s.p_c)) as id
        from (values (null, 'C: a send logged by hand'),
                     (4,    'D: an imported send the person deleted'),
                     (5,    'E: an imported send the person turned into a tries row'),
                     (7,    'G: an imported send on which the person typed 7'),
                     (8,    'H: an imported send the person deleted and brought back'),
                     (10,   'K: an imported send whose entry carries what the row has')) as t(entry, what)
    loop
        assert v_now -> c.id = s.before -> c.id,
            format('FAIL: (S15b) %s: the save wrote the row, or raised it: %s', c.what, v_now -> c.id);
    end loop;
    assert (select count(*) from public.ascents a where a.user_id = s.person) = 10
       and (select count(*) from public.ascents a where a.user_id = s.person and a.updated_at = now()) = 4,
        'FAIL: (S15b) the person does not have their ten rows, or the save did not write exactly the four it raised';
    assert v_got = '{"result": "ok", "added": 0, "already_there": 11, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S15b) the save did not answer 0 added and 11 already there: ' || v_got::text;
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id = s.person),
        'FAIL: (S15b) J: a send that is in the logbook was made to wait';
    assert v_sent = public._t_one_nudge(s.person, s.session),
        'FAIL: (S15b) a save that only raised sends on one board did not send exactly one broadcast there: ' || left(v_sent::text, 300);
    update public._t_s15b t set before = v_now;
end $$;
do $$
declare
    s      public._t_s15b := (select t from public._t_s15b t);
    v_got  jsonb;
    v_sent jsonb;
begin
    -- Lower totals, and equal ones: nothing is lowered, nothing is written, nothing is sent.
    v_got := public._t_save(public._t_running(s.person), jsonb_build_array(
        public._t_entry(1,  'send', s.p_a, '2026-10-10 15:00:00+00', 3, '{"stars": 3, "comment": "as imported"}'),
        public._t_entry(2,  'send', s.p_b, '2026-10-10 15:00:00+00', 2),
        public._t_entry(6,  'send', s.p_f, '2026-10-10 15:00:00+00', 5),
        public._t_entry(7,  'send', s.p_g, '2026-10-10 15:00:00+00', 6),
        public._t_entry(9,  'send', s.p_j, '2026-10-10 15:00:00+00', 1),
        public._t_entry(10, 'send', s.p_k, '2026-10-10 15:00:00+00', 1)));
    select coalesce(jsonb_agg(n), '[]'::jsonb) into v_sent
    from jsonb_array_elements(public._t_nudges()) n where n ->> 'topic' like 'session:%';
    assert (select jsonb_object_agg(a.id, to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text))
            from public.ascents a where a.user_id = s.person) = s.before,
        'FAIL: (S15b) a save whose entries carry lower or equal totals wrote a row: A, imported with 2 and raised to 5, reads '
        || (select a.tries::text from public.ascents a where a.id = public._t_entry_id(s.person, 1)) || ' after an entry of 3';
    assert (select count(*) from public.ascents a where a.user_id = s.person and a.updated_at >= now()) = 0,
        'FAIL: (S15b) a save whose entries carry lower or equal totals moved a row''s updated_at';
    assert v_got = '{"result": "ok", "added": 0, "already_there": 6, "waiting": 0, "left_out": 0}'::jsonb and v_sent = '[]'::jsonb,
        'FAIL: (S15b) a save that wrote nothing did not answer 6 already there, or sent a session broadcast: ' || v_got::text;
    perform public._t_topics();
    raise notice 'PASS: (S15b) an imported send is raised to its entry''s total when that has grown (2 to 5; with the day''s tries folded in; over a number the person typed; on a problem marked deleted) and never lowered (5 stays 5 at 3): only its tries and updated_at change, it counts as already there and its board is nudged once; a send by hand, an imported send the person deleted, turned into a tries row or made their own, and one with as many tries or more are not written';
end $$;
drop table public._t_s15b;

-- (S16) The ids of imported sends and of waiting climbs. Such an id is a UUIDv5, in the
-- import's own namespace, over three things: the config row's secret, the person and the
-- entry. So
--   • the same entry of the same person has the same id every time: that is how a second save
--     knows the rows of the first;
--   • the same entry number gives two people two ids, and two entries give one person two;
--   • it is NOT the id the person and the entry alone give. Without the secret, anyone who
--     knows an account id could work such ids out, try to insert under them, and learn from
--     the refusals which entries that person has imported;
--   • under another secret the same entry has yet another id, and a save would then add a send
--     it brought in before a second time. Shown here inside a block that is undone, and the
--     reason the secret is never changed.
do $$
declare
    c_ns      constant uuid := 'ffece1de-94a8-413c-b2db-baa750045ac6';
    v_a       uuid := public._t_person();
    v_b       uuid := public._t_person();
    v_prob    text := public._t_problem();
    v_rows    jsonb := jsonb_build_array(public._t_entry(41, 'send', v_prob, '2026-10-10 15:00:00+00'),
                                         public._t_entry(42, 'send', null, '2026-10-10 16:00:00+00'),
                                         public._t_entry(43, 'tries', null, '2026-10-11 16:00:00+00'));
    v_secret  uuid := (select c.id_secret from public.logbook_import_config c);
    v_got     jsonb;
    v_send_a  uuid;
    v_wait_a  uuid[];
    v_new     uuid;
    v_who     uuid;
begin
    foreach v_who in array array[v_a, v_b] loop
        v_got := public._t_save(public._t_running(v_who), v_rows);
        assert v_got = '{"result": "ok", "added": 1, "already_there": 0, "waiting": 2, "left_out": 0}'::jsonb,
            'FAIL: (S16) the save did not add one send and park two climbs: ' || v_got::text;
        assert (select a.id = public._t_entry_id(v_who, 41) from public.ascents a where a.user_id = v_who),
            'FAIL: (S16) the id of an imported send is not the UUIDv5 over the secret, the person and the entry';
        assert (select array_agg(w.id order by w.climb ->> 'kind') from public.logbook_import_waiting w where w.user_id = v_who)
               = array[public._t_entry_id(v_who, 42), public._t_entry_id(v_who, 43)],
            'FAIL: (S16) the ids of waiting climbs (a send and a tries entry) are not the UUIDv5 over the secret, the person and the entry';
        assert (select a.id <> extensions.uuid_generate_v5(c_ns, v_who::text || '|41') from public.ascents a where a.user_id = v_who)
           and not exists (select 1 from public.logbook_import_waiting w
                           where w.user_id = v_who
                             and w.id in (extensions.uuid_generate_v5(c_ns, v_who::text || '|42'),
                                          extensions.uuid_generate_v5(c_ns, v_who::text || '|43'))),
            'FAIL: (S16) the id of an imported send or of a waiting climb is the one the person and the entry alone give: it can be worked out without the secret';
        assert (select a.id::text ~ '^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
                from public.ascents a where a.user_id = v_who),
            'FAIL: (S16) the id of an imported send is not a UUIDv5';
    end loop;
    select a.id into v_send_a from public.ascents a where a.user_id = v_a;
    select array_agg(w.id order by w.id) into v_wait_a from public.logbook_import_waiting w where w.user_id = v_a;
    assert not exists (select 1 from public.ascents a where a.user_id = v_b and a.id = v_send_a)
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_b and w.id = any (v_wait_a))
       and v_wait_a[1] <> v_wait_a[2] and v_send_a <> all (v_wait_a),
        'FAIL: (S16) two people, or two entries, share an id';

    -- The same climbs again: the same ids, and nothing new.
    v_got := public._t_save(public._t_running(v_a), v_rows);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 1, "waiting": 2, "left_out": 0}'::jsonb,
        'FAIL: (S16) a second save of the same climbs did not know its rows: ' || v_got::text;
    assert (select array_agg(a.id) from public.ascents a where a.user_id = v_a) = array[v_send_a]
       and (select array_agg(w.id order by w.id) from public.logbook_import_waiting w where w.user_id = v_a) = v_wait_a,
        'FAIL: (S16) a second save of the same climbs gave a row another id';

    -- Another secret, inside a block that is undone.
    begin
        update public.logbook_import_config set id_secret = gen_random_uuid() where id;
        v_got := public._t_save(public._t_running(v_a), v_rows);
        select a.id into v_new from public.ascents a where a.user_id = v_a and a.id <> v_send_a;
        assert v_got ->> 'added' = '1' and v_new is not null
           and (select count(*) from public.ascents a where a.user_id = v_a and a.source_catalog_id = v_prob and not a.deleted) = 2
           and (select count(*) from public.logbook_import_waiting w where w.user_id = v_a) = 4,
            'FAIL: (S16) under another secret the save still knew the rows of the earlier one, so the id does not depend on the secret: ' || v_got::text;
        assert v_new = public._t_entry_id(v_a, 41) and v_new <> v_send_a
           and v_new <> extensions.uuid_generate_v5(c_ns, v_a::text || '|41'),
            'FAIL: (S16) under another secret the same entry does not have the id that secret gives';
        raise exception 'undo' using errcode = 'T0025';
    exception when sqlstate 'T0025' then null;
    end;
    assert (select c.id_secret from public.logbook_import_config c) = v_secret
       and (select array_agg(a.id) from public.ascents a where a.user_id = v_a) = array[v_send_a]
       and public._t_entry_id(v_a, 41) = v_send_a,
        'FAIL: (S16) the block that changed the secret was not undone';
    perform public._t_topics();
    raise notice 'PASS: (S16) an imported send and a waiting climb have a UUIDv5 over the secret, the person and the entry: the same on every save, different for another person or entry, not the id the person and the entry alone give, and different again under another secret';
end $$;

-- Two readers of a function's source, the ones 0024's assertion file reads its functions with
-- (each case has a database of its own, so they are made again here).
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

-- _t_try(account, statement): runs one statement as that signed-in account and hands back
-- 'answered: <its one value, as text>', or '<SQLSTATE>: <message>' when it raised.
create function public._t_try(p_uid uuid, p_sql text) returns text
    language plpgsql
as $f$
declare v text; v_state text; v_msg text;
begin
    perform set_config('test.uid', coalesce(p_uid::text, ''), true);
    set local role authenticated;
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
    return 'answered: ' || coalesce(v, 'null');
end $f$;

-- (S17) The secret stays where it is.
--   (a) No client role can read it: the config table is closed to anon and to a signed-in
--       person, the import service's account included (it is an ordinary signed-in account),
--       and so is that one column. No view shows it, and the table is in no publication.
--   (b) No function a person or the import service may call hands it back. Every one of them
--       is called here, by a person and by the import service: the four for a person, the
--       seven of the import service, the save, and the removal of imported climbs. The secret
--       is in no answer and no error, in no request row, in no broadcast and in nothing that
--       was posted to the owner. (All of it runs inside a block that is undone.)
--   (c) In the source: of every function in the public schema only the save reads the column,
--       and no function that touches the config table reads a whole row of it.
do $$
declare
    v_secret  text := (select c.id_secret::text from public.logbook_import_config c);
    v_p       uuid := public._t_person();
    v_q       uuid := public._t_person();
    v_svc     constant uuid := public._t_svc();
    v_prob    text := public._t_problem();
    v_sealed  constant text := rpad('', 683, 'U2VhbGVk') || '=';
    v_job1    constant uuid := gen_random_uuid();
    v_job2    constant uuid := gen_random_uuid();
    v_job3    constant uuid := gen_random_uuid();
    v_said    text := '';
    v_role    text;
    v_who     uuid;
    v_sql     text;
    v_got     text;
    v_names   text[];
    f         record;
begin
    -- (a)
    foreach v_role in array array['anon', 'authenticated'] loop
        assert not has_table_privilege(v_role, 'public.logbook_import_config', 'select')
           and not has_column_privilege(v_role, 'public.logbook_import_config', 'id_secret', 'select')
           and not has_any_column_privilege(v_role, 'public.logbook_import_config', 'select, insert, update, references'),
            format('FAIL: (S17a) %s holds a privilege on the config table or on its id_secret column', v_role);
    end loop;
    foreach v_who in array array[v_p, v_svc, null::uuid] loop
        foreach v_sql in array array['select c.id_secret::text from public.logbook_import_config c',
                                     'select to_jsonb(c)::text from public.logbook_import_config c',
                                     'select count(*)::text from public.logbook_import_config c where c.id_secret is not null'] loop
            v_got := public._t_try(v_who, v_sql);
            assert v_got = '42501: permission denied for table logbook_import_config',
                format('FAIL: (S17a) a signed-in caller (%s) was not refused on the config table: %s',
                       case when v_who = v_svc then 'the import service''s account' when v_who is null then 'no user id' else 'a person' end,
                       left(v_got, 60));
        end loop;
    end loop;
    set local role anon;
    begin
        perform c.id_secret from public.logbook_import_config c;
        raise exception 'FAIL: (S17a) anon read the id secret';
    exception when insufficient_privilege then null;
    end;
    reset role;
    assert not exists (select 1 from pg_views v where v.schemaname = 'public' and v.definition ~* 'id_secret'),
        'FAIL: (S17a) a view in the public schema shows the id secret';
    assert not exists (select 1 from pg_publication_tables t where t.schemaname = 'public' and t.tablename = 'logbook_import_config'),
        'FAIL: (S17a) the config table is in a publication';

    -- (b)
    begin
        insert into public.profiles (id, display_name) values (v_p, 'S17 one'), (v_q, 'S17 two');
        insert into public.logbook_import_access (user_id) values (v_p), (v_q);
        update public.logbook_import_config
           set enabled = true, last_sweep_at = now(), key_id = 'key-1', webhook_url = 'https://example.test/s17'
         where id;

        -- A person, the four functions that are theirs.
        v_said := v_said || public._t_try(v_p, 'select public.logbook_import_overview()::text')
                         || public._t_try(v_p, format('select public.request_logbook_import(%L, %L, %L)::text', v_job1, 'key-1', v_sealed))
                         || public._t_try(v_p, 'select public.logbook_import_overview()::text')
                         || public._t_try(v_p, format('select public.cancel_logbook_import(%L)::text', v_job1))
                         || public._t_try(v_p, format('select public.logbook_import_mark_seen(%L)::text', v_job1))
                         || public._t_try(v_p, format('select public.request_logbook_import(%L, %L, %L)::text', v_job2, 'key-1', v_sealed))
                         || public._t_try(v_q, format('select public.request_logbook_import(%L, %L, %L)::text', v_job3, 'key-1', v_sealed));
        -- (Both requests were made in this one transaction, at the same moment. The first is
        -- made a minute older, so that it is the one a pickup hands over first.)
        update public.logbook_import_jobs set created_at = now() - interval '1 minute' where id = v_job2;
        -- A person and the import service, the eight functions that are the service's.
        foreach v_who in array array[v_p, v_svc] loop
            v_said := v_said
                || public._t_try(v_who, 'select public.logbook_import_peek()::text')
                || public._t_try(v_who, 'select coalesce(jsonb_agg(to_jsonb(c)), ''[]''::jsonb)::text from public.logbook_import_claim() c')
                || public._t_try(v_who, format('select public.logbook_import_stage(%L, %L)::text', v_job2, 'saving'))
                || public._t_try(v_who, format('select public.logbook_import_save(%L, %L::jsonb, 0)::text', v_job2, '[{"tries": 0}]'))
                || public._t_try(v_who, format('select public.logbook_import_save(%L, %L::jsonb, 0)::text', v_job2,
                       jsonb_build_array(public._t_entry(1, 'send', v_prob, '2026-10-10 15:00:00+00'),
                                         public._t_entry(2, 'tries', null, '2026-10-10 16:00:00+00'))))
                || public._t_try(v_who, format('select public.logbook_import_save(%L, %L::jsonb, 0)::text', v_job2, '[]'))
                || public._t_try(v_who, 'select coalesce(jsonb_agg(to_jsonb(c)), ''[]''::jsonb)::text from public.logbook_import_claim() c')
                || public._t_try(v_who, format('select public.logbook_import_fail(%L, %L)::text', v_job3, 'service_error'))
                || public._t_try(v_who, 'select public.logbook_import_peek()::text')
                || public._t_try(v_who, 'select public.logbook_import_stop_line(''test'')::text')
                || public._t_try(v_who, 'select public.logbook_import_resume_line()::text')
                || public._t_try(v_who, 'select public.logbook_import_emergency_stop()::text')
                || public._t_try(v_who, 'select public.logbook_import_overview()::text');
        end loop;
        -- The person takes out what the save above brought into their logbook.
        v_said := v_said || public._t_try(v_p, 'select public.remove_imported_climbs()::text');
        -- What the calls left behind.
        v_said := v_said
            || (select coalesce(string_agg(to_jsonb(j)::text, ' '), '') from public.logbook_import_jobs j where j.user_id in (v_p, v_q))
            || (select coalesce(string_agg(to_jsonb(m)::text, ' '), '') from realtime.messages m)
            || (select coalesce(string_agg(to_jsonb(n)::text, ' '), '') from net._test_calls n)
            || (select coalesce(string_agg(to_jsonb(a)::text, ' '), '') from public.ascents a where a.user_id = v_p)
            || (select coalesce(string_agg(to_jsonb(w)::text, ' '), '') from public.logbook_import_waiting w where w.user_id = v_p);
        raise exception 'undo' using errcode = 'T0025';
    exception when sqlstate 'T0025' then null;
    end;
    -- The calls did run: a request was accepted, a pickup handed over, a save went through and
    -- one was refused for its climbs, a failure was posted to the owner, a person was refused,
    -- and a removal took the saved climbs out.
    foreach v_got in array array[
        '%"available": true%', '%answered: {"result": "ok"}%', '%"sealed": "U2VhbGVk%', '%"added": 1%', '%"waiting": 1%',
        '%22023: logbook_import_save: a climb in the list is not well formed%', '%answered: {"result": "gone"}%',
        '%logbook_import_service_error%', '%42501: not the import service%', '%logbook-import:%', '%"logins_deleted"%',
        '%answered: {"result": "ok", "removed": 1, "waiting_removed": 1}%'
    ] loop
        assert v_said like v_got,
            'FAIL: (S17b) the calls whose answers are searched did not all run, so the search shows little: nothing like ' || v_got;
    end loop;
    assert position(lower(v_secret) in lower(v_said)) = 0
       and position(replace(lower(v_secret), '-', '') in lower(v_said)) = 0,
        'FAIL: (S17b) the id secret is in an answer, an error, a request row, a broadcast or a post to the owner';
    assert (select c.id_secret::text from public.logbook_import_config c) = v_secret
       and not exists (select 1 from public.logbook_import_jobs j where j.user_id in (v_p, v_q)),
        'FAIL: (S17b) the block of calls was not undone';

    -- (c)
    select array_agg(p.proname::text order by p.proname) into v_names
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.proname !~ '^_t_'
      and public._t_code_only(p.prosrc) ~ 'id_secret';
    assert v_names = array['logbook_import_save'],
        'FAIL: (S17c) the functions that read the id secret are not the save alone: ' || coalesce(v_names::text, 'none');
    for f in
        select p.proname::text as name, public._t_code_only(p.prosrc) as code
        from pg_proc p
        where p.pronamespace = 'public'::regnamespace and p.proname !~ '^_t_'
          and public._t_code_only(p.prosrc) ~ 'logbook_import_config'
    loop
        assert f.code !~ 'logbook_import_config\s*(;|%)' and f.code !~ 'select\s+\*' and f.code !~ '[a-z_]\.\*'
           and f.code !~ 'returning\s+\*',
            format('FAIL: (S17c) %s reads a whole row where it touches the config table (a variable of the row''s type, select *, alias.* or returning *)', f.name);
    end loop;
    perform public._t_topics();
    raise notice 'PASS: (S17) NAMED SAFETY PROPERTY: the id secret cannot be read by anon, a signed-in person or the import service''s account; no answer, error, request row, broadcast or owner post of the thirteen callable functions contains it; and in the source only the save reads it';
end $$;

-- (S18) NAMED SAFETY PROPERTY (the save's part of it): no account can change another's climbs
-- through the save. Here: an id that is taken. The id of a send and of a waiting climb is
-- worked out, so a row could be there under it already and belong to another account. Only
-- the person can arrange that, since nobody else can work the id out: they free the id of one
-- of their imported climbs and take it under a second account. The save does not refuse. It
-- leaves that one climb out, as if it were not in the list, and counts it as already there.
-- The other account's row is exactly as it was, the rest of the list is saved, and nothing is
-- raised. Tried with another account's row under the id of
--   • one of this save's sends: a live climb, a deleted climb without the mark (the one kind
--     of row a save writes into), and a waiting climb;
--   • one of this save's waiting climbs: a waiting climb, and a climb.
-- The list also has a tries entry on the day of that send. Where the send is in the list, the
-- tries are folded into it. Where it is left out, they are not lost with it: the entry comes
-- in as the day's tries row.
-- The person's OWN row under the id is no clash: that is the entry, imported before.
do $$
declare
    v_a      uuid := public._t_person();
    v_b      uuid := public._t_person();
    v_prob   text := public._t_problem();
    v_other  text := public._t_problem();
    v_job    uuid := public._t_running(v_a);
    v_rows   jsonb := jsonb_build_array(public._t_entry(51, 'send', v_prob, '2026-10-10 15:00:00+00'),
                                        public._t_entry(52, 'send', null, '2026-10-10 16:00:00+00'),
                                        public._t_entry(53, 'send', v_other, '2026-10-10 17:00:00+00'),
                                        public._t_entry(54, 'tries', v_prob, '2026-10-10 14:00:00+00', 3));
    v_send   uuid := public._t_entry_id(v_a, 51);
    v_wait   uuid := public._t_entry_id(v_a, 52);
    v_id     uuid;
    v_theirs jsonb;
    v_got    text;
    v_case   text;
begin
    foreach v_case in array array['a live climb under a send''s id', 'a deleted climb without the mark under a send''s id',
                                  'a waiting climb under a send''s id', 'a waiting climb under a waiting climb''s id',
                                  'a climb under a waiting climb''s id'] loop
        begin
            v_id := case when v_case like '%send''s id' then v_send else v_wait end;
            if v_case like 'a waiting climb under%' then
                insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, climb)
                values (v_id, v_b, 7, 40, repeat('0', 64), '{}');
            else
                insert into public.ascents (id, user_id, date, source_catalog_id, comment, deleted)
                values (v_id, v_b, '2026-01-01 12:00:00+00', 'another-problem', 'the other account''s own',
                        v_case like '%deleted%');
            end if;
            select jsonb_build_object(
                       'ascents', (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text))
                                   from public.ascents a where a.user_id = v_b),
                       'waiting', (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text, 'xmin', w.xmin::text))
                                   from public.logbook_import_waiting w where w.user_id = v_b))
            into v_theirs;

            v_got := public._t_save_as(public._t_svc(), 'authenticated', v_job, v_rows);
            assert v_got like 'answered: %',
                format('FAIL: (S18) with another account''s %s, the save did not go through: %s', v_case, v_got);
            assert (select jsonb_build_object(
                               'ascents', (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text))
                                           from public.ascents a where a.user_id = v_b),
                               'waiting', (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text, 'xmin', w.xmin::text))
                                           from public.logbook_import_waiting w where w.user_id = v_b))) = v_theirs,
                format('FAIL: (S18) with another account''s %s, the save wrote a row of the other account', v_case);
            assert not exists (select 1 from public.ascents a where a.id = v_id and a.user_id = v_a)
               and not exists (select 1 from public.logbook_import_waiting w where w.id = v_id and w.user_id = v_a),
                format('FAIL: (S18) with another account''s %s, the person has a row under the id that is taken', v_case);
            if v_id = v_send then
                -- The send is left out. The day's tries come in as a tries row of their own, the
                -- other send comes in, and the third climb waits.
                assert v_got = 'answered: {"added": 2, "result": "ok", "waiting": 1, "left_out": 0, "already_there": 1}',
                    format('FAIL: (S18) with another account''s %s, the counts are not 2 added, 1 waiting and 1 already there: %s', v_case, v_got);
                assert public._t_on(v_a, v_prob) = '[{"sent": false, "tries": 3, "imported": true, "deleted": false}]'::jsonb
                   and public._t_on(v_a, v_other) = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb
                   and exists (select 1 from public.logbook_import_waiting w where w.id = v_wait and w.user_id = v_a),
                    format('FAIL: (S18) with another account''s %s, the rest of the list was not saved as if the send were not in it: %s',
                           v_case, public._t_on(v_a, v_prob));
            else
                -- The waiting climb is left out: it does not wait, and is not counted as waiting.
                assert v_got = 'answered: {"added": 2, "result": "ok", "waiting": 0, "left_out": 0, "already_there": 2}',
                    format('FAIL: (S18) with another account''s %s, the counts are not 2 added, 0 waiting and 2 already there: %s', v_case, v_got);
                assert public._t_on(v_a, v_prob) = '[{"sent": true, "tries": 4, "imported": true, "deleted": false}]'::jsonb
                   and public._t_on(v_a, v_other) = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb
                   and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_a),
                    format('FAIL: (S18) with another account''s %s, the rest of the list was not saved: %s', v_case, public._t_on(v_a, v_prob));
            end if;
            assert (select j.status = 'succeeded' from public.logbook_import_jobs j where j.id = v_job),
                format('FAIL: (S18) with another account''s %s, the request did not end as succeeded', v_case);
            raise exception 'undo' using errcode = 'T0025';
        exception when sqlstate 'T0025' then null;
        end;
    end loop;
    assert (select j.status = 'running' from public.logbook_import_jobs j where j.id = v_job)
       and not exists (select 1 from public.ascents a where a.user_id in (v_a, v_b))
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id in (v_a, v_b)),
        'FAIL: (S18) a case of this block was not undone: the request is no longer running, or a row was left behind';

    -- Nothing in the way: the whole list is saved. And again: the person's own rows are no clash.
    v_got := public._t_save_as(public._t_svc(), 'authenticated', v_job, v_rows);
    assert v_got = 'answered: {"added": 2, "result": "ok", "waiting": 1, "left_out": 0, "already_there": 1}'
       and public._t_on(v_a, v_prob) = '[{"sent": true, "tries": 4, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S18) with nothing in the way the save did not go through: ' || v_got;
    v_got := public._t_save_as(public._t_svc(), 'authenticated', public._t_running(v_a), v_rows);
    assert v_got = 'answered: {"added": 0, "result": "ok", "waiting": 1, "left_out": 0, "already_there": 3}',
        'FAIL: (S18) the person''s own rows under the ids were taken for a clash: ' || v_got;
    perform public._t_topics();
    raise notice 'PASS: (S18) NAMED SAFETY PROPERTY (the save''s part of it): no account can change another''s climbs through the save. A climb whose id another account holds, as a climb or as a waiting climb, is left out and counted as already there: the other account''s row is exactly as it was, the rest of the list is saved as if the climb were not in it, and nothing is raised; the person''s own earlier rows are no clash';
end $$;

-- (S19) A save and the person's live sessions. 0012's trigger sends one broadcast for every
-- climb written. A save writes many, so it sets the quiet flag, and afterwards sends the
-- board's nudge itself: once for each board it wrote a climb on, whatever the number of
-- climbs. The person is in four live sessions: two on board 7, one on board 5, one on board 3.
--   1. 30 sends on board 7, 20 on board 5 and a climb that waits (board 3): three broadcasts,
--      one in each session on boards 7 and 5, and none on board 3 (a waiting climb is not in
--      the logbook). Not 80.
--   2. the same climbs again: nothing is written, nothing is sent.
--   3. a tries entry on board 3: one broadcast there.
--   4. the same entry with more tries (the row is raised): one broadcast there.
--   5. a send for that day which the person logged by hand as well (the send is skipped, the
--      import's tries row is taken out): one broadcast there.
--   6. a save with no climbs: nothing is sent.
-- Each broadcast is 0012's own, word for word: the session's topic, the event
-- `ascents-changed`, the person as author, private. And the person's own writes nudge as
-- before: between the saves here, and in the transaction after them, where nothing is left of
-- the flag.
create table public._t_s19 as
    select p.id as person, public._t_session(p.id, 7) as s7a, public._t_session(p.id, 7) as s7b,
           public._t_session(p.id, 5) as s5, public._t_session(p.id, 3) as s3
    from (select public._t_person() as id) p;
do $$
declare
    v_p     uuid := (select person from public._t_s19);
    s       public._t_s19 := (select t from public._t_s19 t);
    v_p3    text := public._t_problem('6A', 3);
    v_rows  jsonb;
    v_tries jsonb;
    v_got   jsonb;
    v_sent  jsonb;
    v_want  jsonb;
begin
    select jsonb_agg(public._t_entry(g, 'send', public._t_problem('6B', case when g <= 30 then 7 else 5 end),
                                     '2026-10-10 15:00:00+00'::timestamptz + g * interval '1 minute'))
    into v_rows from generate_series(1, 50) g;
    v_rows := v_rows || jsonb_build_array(public._t_entry(51, 'send', null, '2026-10-10 15:00:00+00', 1, '{"layout_id": 3}'));
    perform public._t_nudges();

    -- 1.
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 50, "already_there": 0, "waiting": 1, "left_out": 0}'::jsonb,
        'FAIL: (S19) the save did not add its 50 sends and park one climb: ' || v_got::text;
    select coalesce(jsonb_agg(n order by n ->> 'topic'), '[]'::jsonb) into v_sent
    from jsonb_array_elements(public._t_nudges()) n where n ->> 'topic' like 'session:%';
    select jsonb_agg(w.n order by w.n ->> 'topic') into v_want
    from (select public._t_one_nudge(v_p, x.id) -> 0 as n from unnest(array[s.s7a, s.s7b, s.s5]) as x(id)) w;
    assert v_sent = v_want,
        format('FAIL: (S19) a save of 30 sends on board 7 and 20 on board 5 recorded %s session broadcasts, not exactly one in each of the three sessions on those boards: %s',
               jsonb_array_length(v_sent), left(v_sent::text, 300));

    -- 2.
    v_got := public._t_save(public._t_running(v_p), v_rows);
    select coalesce(jsonb_agg(n), '[]'::jsonb) into v_sent
    from jsonb_array_elements(public._t_nudges()) n where n ->> 'topic' like 'session:%';
    assert v_got ->> 'added' = '0' and v_sent = '[]'::jsonb,
        'FAIL: (S19) a second save of the same climbs, which wrote nothing, sent a session broadcast: ' || left(v_sent::text, 300);

    -- 3. to 5.: board 3, one broadcast each time.
    v_want := public._t_one_nudge(v_p, s.s3);
    v_tries := jsonb_build_array(public._t_entry(61, 'tries', v_p3, '2026-10-11 15:00:00+00', 3));
    v_got := public._t_save(public._t_running(v_p), v_tries);
    select coalesce(jsonb_agg(n), '[]'::jsonb) into v_sent
    from jsonb_array_elements(public._t_nudges()) n where n ->> 'topic' like 'session:%';
    assert v_got ->> 'added' = '1' and v_sent = v_want,
        'FAIL: (S19) a save that added a tries row on board 3 did not send exactly one broadcast there: ' || left(v_sent::text, 300);

    v_tries := jsonb_build_array(public._t_entry(61, 'tries', v_p3, '2026-10-11 15:00:00+00', 5));
    v_got := public._t_save(public._t_running(v_p), v_tries);
    select coalesce(jsonb_agg(n), '[]'::jsonb) into v_sent
    from jsonb_array_elements(public._t_nudges()) n where n ->> 'topic' like 'session:%';
    assert public._t_on(v_p, v_p3) = '[{"sent": false, "tries": 5, "imported": true, "deleted": false}]'::jsonb and v_sent = v_want,
        'FAIL: (S19) a save that raised a tries row on board 3 did not send exactly one broadcast there: ' || left(v_sent::text, 300);

    -- The person logs the send by hand. (The flag of the saves above is still set in this one
    -- transaction, which is a thing of this test: through the API a save is a transaction of
    -- its own. It is cleared here, so that the person's write is what it would be.)
    perform set_config('logbook_import.quiet', '', true);
    perform public._t_as(v_p, format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, sent, board_layout_id)
           values (gen_random_uuid(), %L, '2026-10-11 18:00:00+00', %L, true, 3)$q$, v_p, v_p3));
    select coalesce(jsonb_agg(n), '[]'::jsonb) into v_sent
    from jsonb_array_elements(public._t_nudges()) n where n ->> 'topic' like 'session:%';
    assert v_sent = v_want, 'FAIL: (S19) a climb the person logged by hand between two saves did not nudge once: ' || left(v_sent::text, 300);

    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(62, 'send', v_p3, '2026-10-11 17:00:00+00', 5)));
    select coalesce(jsonb_agg(n), '[]'::jsonb) into v_sent
    from jsonb_array_elements(public._t_nudges()) n where n ->> 'topic' like 'session:%';
    assert v_got ->> 'added' = '0' and v_got ->> 'already_there' = '1'
       and public._t_on(v_p, v_p3) = '[{"sent": false, "tries": 5, "imported": true, "deleted": true},
                                       {"sent": true, "tries": 1, "imported": false, "deleted": false}]'::jsonb
       and v_sent = v_want,
        'FAIL: (S19) a save that only took a tries row out on board 3 did not send exactly one broadcast there: ' || left(v_sent::text, 300);

    -- 6.
    v_got := public._t_save(public._t_running(v_p), '[]'::jsonb);
    select coalesce(jsonb_agg(n), '[]'::jsonb) into v_sent
    from jsonb_array_elements(public._t_nudges()) n where n ->> 'topic' like 'session:%';
    assert v_sent = '[]'::jsonb, 'FAIL: (S19) a save with no climbs sent a session broadcast: ' || left(v_sent::text, 300);
end $$;
do $$
declare
    v_p    uuid := (select person from public._t_s19);
    v_sent jsonb;
begin
    assert coalesce(current_setting('logbook_import.quiet', true), '') = '',
        'FAIL: (S19) the quiet flag outlived the transaction of the saves: ' || current_setting('logbook_import.quiet', true);
    perform public._t_as(v_p, format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, sent, board_layout_id)
           values (gen_random_uuid(), %L, now(), 's19-by-hand', true, 5)$q$, v_p));
    v_sent := public._t_nudges();
    assert v_sent = public._t_one_nudge(v_p, (select s5 from public._t_s19)),
        'FAIL: (S19) in the transaction after the saves, a climb logged by hand did not nudge its session once: ' || left(v_sent::text, 300);
    raise notice 'PASS: (S19) a save sends one session broadcast for each board it wrote a climb on (50 sends on two boards: one in each of three sessions, not 80), 0012''s own broadcast word for word; nothing when it wrote nothing or only parked a climb; one for a tries row added, raised or taken out; and the person''s own writes nudge as before, between the saves and after them';
end $$;
drop table public._t_s19;

-- ─────────────────────────────────────────────────────────────────────────────
-- (S20) to (S22d) The save beside other calls, over real connections.
-- Everything above ran one call at a time. Here connection ONE stops in the middle of something
-- (an open transaction) while connection TWO runs the save. dblink ships with Postgres
-- (contrib); the connections are plain local ones. A connection is the table owner until it is
-- told to be a signed-in account.
create function public._t_connect() returns void
    language plpgsql
as $f$
declare
    v_conninfo constant text := format('host=%s port=%s dbname=%s user=%s',
        split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'),
        current_database(), session_user);
    v_conn text;
begin
    foreach v_conn in array array['one', 'two'] loop
        if not (v_conn = any (coalesce(dblink_get_connections(), '{}'))) then
            perform dblink_connect(v_conn, v_conninfo);
        end if;
        perform dblink_exec(v_conn, 'reset role');
        perform dblink_exec(v_conn, $q$set test.uid = ''$q$);
        -- Nothing here should wait for long. A call that would wait for ever fails after 20
        -- seconds instead of hanging the run.
        perform dblink_exec(v_conn, $q$set statement_timeout = '20s'$q$);
    end loop;
end $f$;

-- Makes a connection a signed-in account.
create function public._t_be(p_conn text, p_uid uuid) returns void
    language plpgsql
as $f$
begin
    perform dblink_exec(p_conn, 'set role authenticated');
    perform dblink_exec(p_conn, format('set test.uid = %L', p_uid::text));
end $f$;

-- Waits until the statement sent on TWO is queued behind a lock of one of the given kinds.
-- Fails when TWO finishes without ever waiting (it was not held back), and after 10 seconds.
create function public._t_until_two_waits(p_kinds text[]) returns void
    language plpgsql
as $f$
declare i int;
begin
    for i in 1 .. 400 loop
        if exists (select 1 from pg_locks l where not l.granted and l.locktype = any (p_kinds)) then
            return;
        end if;
        if dblink_is_busy('two') = 0 then
            raise exception 'FAIL: the call on the second connection did not wait: it ran alongside the open transaction';
        end if;
        perform pg_sleep(0.025);
    end loop;
    raise exception 'FAIL: the call on the second connection neither finished nor waited behind a lock of kind %', p_kinds;
end $f$;

-- What the statement sent on TWO came back with: 'answered: <its one jsonb value>', or
-- 'error: <the message>'.
create function public._t_two_answer() returns text
    language plpgsql
as $f$
declare v jsonb; v_error text;
begin
    select t.v into v from dblink_get_result('two', false) as t(v jsonb);
    v_error := dblink_error_message('two');
    perform * from dblink_get_result('two', false) as t(v jsonb);   -- drained, so TWO can be used again
    if v_error is not null and v_error <> 'OK' then
        return 'error: ' || v_error;
    end if;
    return 'answered: ' || coalesce(v::text, 'null');
end $f$;

-- What a race needs must be COMMITTED before it starts: the other connections see nothing the
-- block that runs them has not committed. So the people, their climbs and their requests are
-- made here, in statements of their own.
create table public._t_s20 as
    select p.person, public._t_running(p.person) as job, public._t_problem() as problem, null::jsonb as climbs
    from (select public._t_person() as person from generate_series(1, 7)) p;
alter table public._t_s20 add column n int generated always as identity;
update public._t_s20 set climbs = jsonb_build_array(
    public._t_entry(1, 'send', problem, '2026-10-10 15:00:00+00', 2),
    public._t_entry(2, 'tries', public._t_problem(), '2026-10-10 16:00:00+00', 3),
    public._t_entry(3, 'send', null, '2026-10-10 17:00:00+00'));

-- (S20) The person's lock comes first. Every call a person makes takes one lock for that
-- person before anything else, and so does the save, BEFORE it touches a request row: two
-- callers can then never hold the lock and a row in opposite order, and the save can never run
-- in between the steps of another call for the same person (the removal of imported climbs
-- takes the same lock, and the release of waiting climbs tries it: (RM5), (RM8), (RL19)).
--   (a) ONE holds the person's lock. The save on TWO waits for it. While it waits it has
--       locked no request row and has not come near the logbook: another caller can still take
--       the request row. When ONE lets go, the save goes through.
--   (b) The same with a real call as the holder: the person's overview, open on ONE.
--   (c) A lock held for ANOTHER person does not hold the save back.
--   (d) A save for a request that has ended does not wait for anything: it answers `gone`.
do $$
declare
    r       public._t_s20;
    v_other uuid := (select person from public._t_s20 where n = 5);
    v_pid   int;
    v_free  boolean;
    v_got   text;
    v_how   text;
begin
    perform public._t_connect();
    foreach v_how in array array['the bare lock', 'the person''s overview'] loop
        select t.* into r from public._t_s20 t where t.n = case v_how when 'the bare lock' then 1 else 2 end;
        perform public._t_connect();
        perform public._t_be('two', public._t_svc());
        select t.pid into v_pid from dblink('two', 'select pg_backend_pid()') as t(pid int);
        perform dblink_exec('one', 'begin');
        if v_how = 'the bare lock' then
            perform * from dblink('one', format('select public.logbook_import_lock_person(%L)::text', r.person)) as t(x text);
        else
            perform public._t_be('one', r.person);
            perform * from dblink('one', 'select public.logbook_import_overview()') as t(x jsonb);
        end if;

        perform dblink_send_query('two', format('select public.logbook_import_save(%L, %L::jsonb, 0)', r.job, r.climbs));
        begin
            perform public._t_until_two_waits(array['advisory']);
        exception when others then
            perform dblink_exec('one', 'rollback');
            raise exception 'FAIL: (S20) with % held on another connection, the save did not wait for the person''s lock: %', v_how, sqlerrm;
        end;

        -- While it waits: nothing of the request rows or of the logbook is locked by it.
        assert not exists (select 1 from pg_locks l
                           where l.pid = v_pid and l.locktype = 'relation'
                             and l.relation = 'public.logbook_import_jobs'::regclass
                             and l.mode <> 'AccessShareLock')
           and not exists (select 1 from pg_locks l
                           where l.pid = v_pid and l.locktype = 'relation'
                             and l.relation in ('public.ascents'::regclass, 'public.logbook_import_waiting'::regclass)),
            format('FAIL: (S20) waiting for the person''s lock (%s), the save already holds a lock on the request rows or on the logbook', v_how);
        begin
            perform 1 from public.logbook_import_jobs j where j.id = r.job for update nowait;
            raise exception 'undo' using errcode = 'T0025';
        exception
            when sqlstate 'T0025' then v_free := true;
            when lock_not_available then v_free := false;
        end;
        assert v_free,
            format('FAIL: (S20) waiting for the person''s lock (%s), the save already holds the request row', v_how);
        assert (select j.status = 'running' from public.logbook_import_jobs j where j.id = r.job)
           and not exists (select 1 from public.ascents a where a.user_id = r.person),
            'FAIL: (S20) the save wrote before it had the person''s lock';

        perform dblink_exec('one', 'commit');
        v_got := public._t_two_answer();
        assert v_got like 'answered: %' and v_got::text like '%"result": "ok"%' and v_got like '%"added": 2%' and v_got like '%"waiting": 1%',
            format('FAIL: (S20) once %s was let go, the save did not go through: %s', v_how, v_got);
    end loop;

    -- (c) Another person's lock is no concern of this save.
    select t.* into r from public._t_s20 t where t.n = 3;
    perform public._t_connect();
    perform public._t_be('two', public._t_svc());
    perform dblink_exec('one', 'begin');
    perform * from dblink('one', format('select public.logbook_import_lock_person(%L)::text', v_other)) as t(x text);
    begin
        select 'answered: ' || t.v::text into v_got
        from dblink('two', format('select public.logbook_import_save(%L, %L::jsonb, 0)', r.job, r.climbs)) as t(v jsonb);
    -- (A wait ends in the 20 seconds' time limit of the connection. `others` does not take in
    -- a cancelled statement, so that is named.)
    exception when query_canceled or others then
        perform dblink_exec('one', 'rollback');
        raise exception 'FAIL: (S20) the save waited for a lock held for another person, or failed: %', sqlerrm;
    end;
    perform dblink_exec('one', 'commit');
    assert v_got like '%"result": "ok"%', 'FAIL: (S20) beside another person''s lock the save did not go through: ' || v_got;

    -- (d) A save for a request that is not running answers `gone` at once: it does not wait
    -- for the person's lock first. (The request of (a) has succeeded; its person's lock is held.)
    select t.* into r from public._t_s20 t where t.n = 1;
    perform public._t_connect();
    perform public._t_be('two', public._t_svc());
    perform dblink_exec('one', 'begin');
    perform * from dblink('one', format('select public.logbook_import_lock_person(%L)::text', r.person)) as t(x text);
    begin
        select 'answered: ' || t.v::text into v_got
        from dblink('two', format('select public.logbook_import_save(%L, %L::jsonb, 0)', r.job, r.climbs)) as t(v jsonb);
    exception when query_canceled or others then
        perform dblink_exec('one', 'rollback');
        raise exception 'FAIL: (S20) a save for a request that has ended waited for the person''s lock, or failed: %', sqlerrm;
    end;
    perform dblink_exec('one', 'commit');
    assert v_got = 'answered: {"result": "gone"}',
        'FAIL: (S20) a save for a request that has ended did not answer gone: ' || v_got;
    perform public._t_topics();
    raise notice 'PASS: (S20) the save takes the person''s lock before it touches a request row: it waits while the lock is held (bare, and by the person''s own overview), holding nothing of the request rows or the logbook meanwhile, and goes through when the lock is let go; another person''s lock does not hold it back, and a save for a request that has ended answers gone without waiting';
end $$;

-- (S21) The same save sent twice at once. A save can arrive a second time while the first is
-- still running: its answer may have been lost on the way. The second waits for the first.
--   (a) The first commits: the second answers gone and adds nothing. The climbs are there
--       once, and the request row carries the first save's counts.
--   (b) The first is rolled back (it failed, or its connection was lost): the second finds the
--       request still running and saves everything itself.
do $$
declare
    r       public._t_s20;
    v_first jsonb;
    v_got   text;
    v_ends  text;
begin
    foreach v_ends in array array['commit', 'rollback'] loop
        select t.* into r from public._t_s20 t where t.n = case v_ends when 'commit' then 4 else 6 end;
        perform public._t_connect();
        perform public._t_be('one', public._t_svc());
        perform public._t_be('two', public._t_svc());
        perform dblink_exec('one', 'begin');
        select t.v into v_first
        from dblink('one', format('select public.logbook_import_save(%L, %L::jsonb, 0)', r.job, r.climbs)) as t(v jsonb);
        assert v_first = '{"result": "ok", "added": 2, "already_there": 0, "waiting": 1, "left_out": 0}'::jsonb,
            'FAIL: (S21) the first of the two saves did not go through: ' || v_first::text;
        perform dblink_send_query('two', format('select public.logbook_import_save(%L, %L::jsonb, 0)', r.job, r.climbs));
        begin
            perform public._t_until_two_waits(array['advisory', 'transactionid', 'tuple']);
        exception when others then
            perform dblink_exec('one', 'rollback');
            raise exception 'FAIL: (S21) the second of two saves at once did not wait for the first: %', sqlerrm;
        end;
        perform dblink_exec('one', v_ends);
        v_got := public._t_two_answer();

        if v_ends = 'commit' then
            assert v_got = 'answered: {"result": "gone"}',
                'FAIL: (S21) after the first save committed, the second did not answer gone: ' || v_got;
        else
            assert v_got like 'answered: %' and v_got like '%"result": "ok"%' and v_got like '%"added": 2%' and v_got like '%"waiting": 1%',
                'FAIL: (S21) after the first save was rolled back, the second did not save everything itself: ' || v_got;
        end if;
        assert (select count(*) from public.ascents a where a.user_id = r.person) = 2
           and (select count(*) from public.logbook_import_waiting w where w.user_id = r.person) = 1
           and (select j.status = 'succeeded'
                       and j.counts = '{"added": 2, "already_there": 0, "waiting": 1, "left_out": 0}'::jsonb
                from public.logbook_import_jobs j where j.id = r.job),
            format('FAIL: (S21) after two saves at once (the first ended in a %s) the climbs are not there exactly once, or the request row does not carry the counts of the save that went through', v_ends);
    end loop;
    perform public._t_topics();
    raise notice 'PASS: (S21) of the same save sent twice at once, the second waits: when the first commits it answers gone and adds nothing; when the first is rolled back it saves everything itself. Either way the climbs are there once';
end $$;

-- (S22) A try logged by hand at the very moment of the save. The person logs a try on a
-- problem and day for which the save carries a tries entry, and their write is not committed
-- yet when the save looks: the save cannot see it. 0002's unique index would then refuse the
-- save's row, and the whole save with it. It does not: the save waits for the person's write,
--   (a) and when that commits, counts the entry as already there, leaving the person's row as
--       it is;
--   (b) and when that is rolled back, adds its row.
do $$
declare
    r      public._t_s20;
    v_rows jsonb;
    v_hand uuid;
    v_got  text;
    v_ends text;
begin
    foreach v_ends in array array['commit', 'rollback'] loop
        select t.* into r from public._t_s20 t where t.n = case v_ends when 'commit' then 5 else 7 end;
        v_rows := jsonb_build_array(public._t_entry(9, 'tries', r.problem, '2026-10-10 15:00:00+00', 3));
        v_hand := gen_random_uuid();
        perform public._t_connect();
        perform public._t_be('one', r.person);
        perform public._t_be('two', public._t_svc());
        perform dblink_exec('one', 'begin');
        perform dblink_exec('one', format(
            $q$insert into public.ascents (id, user_id, date, source_catalog_id, tries, sent, board_layout_id)
               values (%L, %L, '2026-10-10 09:00:00+00', %L, 4, false, 7)$q$, v_hand, r.person, r.problem));
        perform dblink_send_query('two', format('select public.logbook_import_save(%L, %L::jsonb, 0)', r.job, v_rows));
        begin
            perform public._t_until_two_waits(array['transactionid', 'tuple', 'spectoken']);
        exception when others then
            perform dblink_exec('one', 'rollback');
            raise exception 'FAIL: (S22) the save did not meet the person''s uncommitted row: %', sqlerrm;
        end;
        perform dblink_exec('one', v_ends);
        v_got := public._t_two_answer();

        if v_ends = 'commit' then
            assert v_got = 'answered: {"added": 0, "result": "ok", "waiting": 0, "left_out": 0, "already_there": 1}',
                'FAIL: (S22) a try logged by hand at the moment of the save: the save did not count its entry as already there: ' || v_got;
            assert public._t_on(r.person, r.problem) = '[{"sent": false, "tries": 4, "imported": false, "deleted": false}]'::jsonb
               and (select a.id = v_hand from public.ascents a where a.user_id = r.person),
                'FAIL: (S22) the person''s own row is not the one row of that problem and day, as they wrote it';
        else
            assert v_got = 'answered: {"added": 1, "result": "ok", "waiting": 0, "left_out": 0, "already_there": 0}',
                'FAIL: (S22) after the person''s write was rolled back, the save did not add its row: ' || v_got;
            assert public._t_on(r.person, r.problem) = '[{"sent": false, "tries": 3, "imported": true, "deleted": false}]'::jsonb,
                'FAIL: (S22) after the person''s write was rolled back, the import''s row is not the one row of that problem and day';
        end if;
        assert (select j.status = 'succeeded' from public.logbook_import_jobs j where j.id = r.job),
            'FAIL: (S22) the request did not end as succeeded';
    end loop;
    perform dblink_disconnect('one');
    perform dblink_disconnect('two');
    perform public._t_topics();
    raise notice 'PASS: (S22) a try the person logs by hand at the very moment of the save never makes the save fail on the unique index: the save waits for their write, then counts its entry as already there (their row is left as it is) or, if their write was undone, adds its row';
end $$;
drop table public._t_s20;

-- (S22b) A save holds its request row to the end. While a save is at work on a request, the
-- sweep must not take it for a request that has gone silent: it would fail the request and
-- stop the line, and the save would then write "succeeded" over that. Here the request's last
-- sign of life is 11 minutes old, which is silent, and the save on TWO is stopped in the middle
-- of its writes (a test-only trigger on the logbook waits at one row until this block lets
-- go). The sweep runs meanwhile: it passes the request over, fails nothing and leaves the line
-- open. Let go, the save ends the request as succeeded.
create table public._t_s22b as
    select p.person, public._t_running(p.person) as job, public._t_problem() as problem
    from (select public._t_person() as person) p;
update public.logbook_import_jobs set heartbeat_at = now() - interval '11 minutes'
 where id = (select job from public._t_s22b);
create function public._t_stop_here() returns trigger
    language plpgsql
as $f$
begin
    if new.comment = 'the save stops here' then
        perform pg_advisory_xact_lock(2222);
    end if;
    return new;
end $f$;
create trigger _t_stop_here before insert on public.ascents
    for each row execute function public._t_stop_here();
do $$
declare
    r       public._t_s22b;
    v_sweep jsonb;
    v_got   text;
begin
    select t.* into r from public._t_s22b t;
    perform public._t_connect();
    perform public._t_be('two', public._t_svc());
    perform pg_advisory_lock(2222);
    perform dblink_send_query('two', format('select public.logbook_import_save(%L, %L::jsonb, 0)', r.job,
        jsonb_build_array(public._t_entry(1, 'send', r.problem, '2026-10-10 15:00:00+00', 1,
                                          '{"comment": "the save stops here"}'))));
    begin
        perform public._t_until_two_waits(array['advisory']);
    exception when others then
        perform pg_advisory_unlock(2222);
        raise exception 'FAIL: (S22b) the save did not stop in the middle of its writes: %', sqlerrm;
    end;

    v_sweep := public.logbook_import_sweep();
    assert v_sweep ->> 'silent' = '0'
       and (select j.status = 'running' and j.code is null from public.logbook_import_jobs j where j.id = r.job)
       and (select not c.line_stopped from public.logbook_import_config c),
        'FAIL: (S22b) the sweep took a request out of the hands of the save that was at work on it: ' || v_sweep::text;

    perform pg_advisory_unlock(2222);
    v_got := public._t_two_answer();
    assert v_got like 'answered: %' and v_got like '%"result": "ok"%' and v_got like '%"added": 1%',
        'FAIL: (S22b) once let go, the save did not go through: ' || v_got;
    assert (select j.status = 'succeeded' and j.code is null from public.logbook_import_jobs j where j.id = r.job)
       and (select not c.line_stopped and c.stop_reason is null from public.logbook_import_config c),
        'FAIL: (S22b) the request did not end as succeeded, with no code and the line open';
    -- The sweep's stamp is taken off again: the blocks below start from a sweep that never ran.
    update public.logbook_import_config set last_sweep_at = null where id;
    perform dblink_disconnect('one');
    perform dblink_disconnect('two');
    perform public._t_topics();
    raise notice 'PASS: (S22b) a save holds its request row to the end: the sweep passes over a request that a save is at work on, silent for 11 minutes or not, and the request ends as succeeded with the line open';
end $$;
drop trigger _t_stop_here on public.ascents;
drop function public._t_stop_here();
drop table public._t_s22b;

-- (S22c) NAMED SAFETY PROPERTY (the save's part of it): no account can change another's climbs
-- through the save. Here: an id that another account takes WHILE the save runs. The save looks
-- for taken ids when it starts (S18). What appears after that look meets the same rule in the
-- statements that write: each has the condition once more, on the very row or id it is about
-- to use. This block makes such rows appear. ONE holds the person's imported tries row; the
-- save on TWO has made its look and waits for that row; ONE then commits rows of ANOTHER
-- account under ids of the save's climbs:
--   2  under a send's id, a climb: deleted and without the mark, the one kind of row the
--      statement that brings sends in writes into;
--   3  under a send's id, a waiting climb;
--   4  under a waiting climb's id, a waiting climb;
--   5  under a waiting climb's id, a climb;
--   6  under a send's id, in the place of the person's own imported send, which was there
--      when the save looked (ONE, as the table owner, takes that row away and puts this one
--      there): a climb that looks like the row the save raises, a live send with the mark
--      and fewer tries than the entry carries. (The table owner can write the mark. No
--      account can.)
-- The save goes through and raises nothing. None of those climbs comes in or waits, each
-- counts as already there, and the other account's rows are exactly as they were written.
create table public._t_s22c as
    select p.person, public._t_person() as other, public._t_problem() as tries_problem,
           public._t_problem() as problem_2, public._t_problem() as problem_3, public._t_problem() as problem_6,
           null::uuid as job, null::uuid as tries_row
    from (select public._t_person() as person) p;
do $$
declare
    r     public._t_s22c;
    v_got jsonb;
begin
    select t.* into r from public._t_s22c t;
    v_got := public._t_save(public._t_running(r.person), jsonb_build_array(
        public._t_entry(1, 'tries', r.tries_problem, '2026-10-10 15:00:00+00', 3),
        public._t_entry(6, 'send', r.problem_6, '2026-10-10 16:00:00+00', 1)));
    assert v_got ->> 'added' = '2', 'FAIL: (S22c) the person''s tries row and send were not imported: ' || v_got::text;
    update public._t_s22c
       set job = public._t_running(r.person),
           tries_row = (select a.id from public.ascents a where a.user_id = r.person and not a.sent);
    perform public._t_topics();
end $$;
do $$
declare
    r        public._t_s22c;
    v_theirs jsonb;
    v_got    text;
    -- What ONE reads of the other account's rows: every column, the place each row is stored
    -- at and the transaction that wrote it.
    c_theirs constant text :=
        $q$select jsonb_build_object(
               'climbs',  (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) order by a.id)
                           from public.ascents a where a.user_id = %1$L),
               'waiting', (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text, 'xmin', w.xmin::text) order by w.id)
                           from public.logbook_import_waiting w where w.user_id = %1$L))$q$;
begin
    select t.* into r from public._t_s22c t;
    perform public._t_connect();
    perform public._t_be('two', public._t_svc());
    -- ONE, as the table owner, holds the person's tries row. The save reaches it when it
    -- raises that row, after its look for taken ids and before it writes a climb.
    perform dblink_exec('one', 'begin');
    perform * from dblink('one', format('select 1 from public.ascents where id = %L for update', r.tries_row)) as t(x int);
    perform dblink_send_query('two', format('select public.logbook_import_save(%L, %L::jsonb, 0)', r.job,
        jsonb_build_array(public._t_entry(1, 'tries', r.tries_problem, '2026-10-10 15:00:00+00', 9),
                          public._t_entry(2, 'send', r.problem_2, '2026-10-10 16:00:00+00', 1),
                          public._t_entry(3, 'send', r.problem_3, '2026-10-10 16:00:00+00', 1),
                          public._t_entry(4, 'tries', 'no-such-problem-s22c', '2026-10-10 16:00:00+00', 2),
                          public._t_entry(5, 'send', null, '2026-10-10 16:00:00+00', 1),
                          public._t_entry(6, 'send', r.problem_6, '2026-10-10 16:00:00+00', 5))));
    begin
        perform public._t_until_two_waits(array['transactionid', 'tuple']);
    exception when others then
        perform dblink_exec('one', 'rollback');
        raise exception 'FAIL: (S22c) the save did not wait for the row held on the other connection: %', sqlerrm;
    end;
    -- The other account's rows under ids of the save's climbs, written and committed by ONE.
    perform dblink_exec('one', format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, tries, stars, comment, sent,
                                       board_layout_id, deleted)
           values (%L, %L, '2026-09-01 12:00:00+00', 'a-problem-of-their-own', 'Their own climb', 2, 5, 'their own words',
                   true, 5, true)$q$, public._t_entry_id(r.person, 2), r.other));
    perform dblink_exec('one', format(
        $q$insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, problem_name, climb)
           values (%1$L, %3$L, 5, 25, repeat('2', 64), 'Their own waiting climb', '{"kind": "send"}'),
                  (%2$L, %3$L, 5, 25, repeat('3', 64), 'Their own waiting climb', '{"kind": "tries"}')$q$,
        public._t_entry_id(r.person, 3), public._t_entry_id(r.person, 4), r.other));
    perform dblink_exec('one', format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, tries, stars, comment, sent,
                                       board_layout_id)
           values (%L, %L, '2026-09-02 12:00:00+00', 'a-problem-of-their-own', 'Their own climb', 1, 4, 'their own words',
                   true, 5)$q$, public._t_entry_id(r.person, 5), r.other));
    perform dblink_exec('one', format('delete from public.ascents where id = %L and user_id = %L',
                                      public._t_entry_id(r.person, 6), r.person));
    perform dblink_exec('one', format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, tries, stars, comment, sent,
                                       board_layout_id, imported)
           values (%L, %L, '2026-10-10 16:00:00+00', %L, 'Their own climb', 1, 4, 'their own words', true, 7, true)$q$,
        public._t_entry_id(r.person, 6), r.other, r.problem_6));
    select t.x into v_theirs from dblink('one', format(c_theirs, r.other)) as t(x jsonb);
    perform dblink_exec('one', 'commit');
    v_got := public._t_two_answer();

    assert jsonb_array_length(v_theirs -> 'climbs') = 3 and jsonb_array_length(v_theirs -> 'waiting') = 2
       and exists (select 1 from jsonb_array_elements(v_theirs -> 'climbs') e
                   where e ->> 'id' = public._t_entry_id(r.person, 2)::text
                     and (e ->> 'deleted')::boolean and not (e ->> 'imported')::boolean)
       and exists (select 1 from jsonb_array_elements(v_theirs -> 'climbs') e
                   where e ->> 'id' = public._t_entry_id(r.person, 6)::text
                     and not (e ->> 'deleted')::boolean and (e ->> 'imported')::boolean and (e ->> 'sent')::boolean
                     and e ->> 'tries' = '1'),
        'FAIL: (S22c) the other account''s rows are not the ones this block is built on: ' || v_theirs::text;
    assert v_got like 'answered: %', 'FAIL: (S22c) the save did not go through: ' || v_got;
    assert (select t.x from dblink('one', format(c_theirs, r.other)) as t(x jsonb)) = v_theirs,
        'FAIL: (S22c) the save wrote a row of ANOTHER account that had taken the id of one of its climbs: '
        || (select t.x::text from dblink('one', format(c_theirs, r.other)) as t(x jsonb));
    assert not exists (select 1 from public.ascents a where a.user_id = r.person and a.source_catalog_id = r.problem_2),
        'FAIL: (S22c) 2: a send came in under another id beside the id that another account holds as a climb';
    assert not exists (select 1 from public.ascents a where a.user_id = r.person and a.source_catalog_id = r.problem_3),
        'FAIL: (S22c) 3: a send came in under an id that another account holds as a waiting climb';
    assert not exists (select 1 from public.logbook_import_waiting w where w.id = public._t_entry_id(r.person, 5)),
        'FAIL: (S22c) 5: a climb was made to wait under an id that another account holds as a climb';
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id = r.person),
        'FAIL: (S22c) a climb of the person waits, though every id it could wait under was taken';
    assert v_got like '%"waiting": 0%',
        'FAIL: (S22c) 4: a climb that does not wait, because another account holds its id as a waiting climb, was counted as waiting: ' || v_got;
    assert not exists (select 1 from public.ascents a where a.user_id = r.person and a.source_catalog_id = r.problem_6),
        'FAIL: (S22c) 6: the person has a send of that problem again, though another account holds the id it would come in under';
    assert v_got = 'answered: {"added": 0, "result": "ok", "waiting": 0, "left_out": 0, "already_there": 6}',
        'FAIL: (S22c) the counts are not 0 added, 0 waiting and 6 already there: ' || v_got;
    assert public._t_on(r.person, r.tries_problem) = '[{"sent": false, "tries": 9, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (S22c) the person''s own tries row was not raised to 9 after the wait';
    perform dblink_disconnect('one');
    perform dblink_disconnect('two');
    perform public._t_topics();
    raise notice 'PASS: (S22c) NAMED SAFETY PROPERTY (the save''s part of it): rows of another account that appear under the ids of the save''s climbs after the save looked for taken ids are not written: the save leaves those climbs out, counts them as already there and goes through';
end $$;
drop table public._t_s22c;

-- (S22d) A send the person changes at the very moment of the save. Each of five imported sends
-- had fewer tries than its entry carries when the save looked at it, so each is one the save
-- means to raise. The person's writes, open on ONE and not committed yet, change four of them:
--   1  switched to not sent;
--   2  deleted;
--   3  given more tries than the entry carries;
--   4  deleted and brought back, which takes the mark off.
-- The save on TWO waits for the first of them it comes to. When the person's writes are
-- committed it judges each row as they left it: none of the four is raised, and none is
-- written. The fifth, which nobody touched, is raised: the save did go on.
create table public._t_s22d as
    select p.person, null::uuid as job, null::jsonb as climbs
    from (select public._t_person() as person) p;
do $$
declare
    r     public._t_s22d;
    v_got jsonb;
begin
    select t.* into r from public._t_s22d t;
    select jsonb_agg(public._t_entry(g, 'send', public._t_problem(), '2026-10-10 15:00:00+00', 2) order by g)
    into r.climbs from generate_series(1, 5) g;
    v_got := public._t_save(public._t_running(r.person), r.climbs);
    assert v_got ->> 'added' = '5', 'FAIL: (S22d) the person''s five sends were not imported: ' || v_got::text;
    -- The next list: the same entries, each with 5 tries.
    update public._t_s22d
       set job = public._t_running(r.person),
           climbs = (select jsonb_agg(e || '{"tries": 5}'::jsonb order by (e ->> 'entry_id')::int)
                     from jsonb_array_elements(r.climbs) e);
    perform public._t_topics();
end $$;
do $$
declare
    r       public._t_s22d;
    v_left  jsonb;
    v_got   text;
    -- The four rows as ONE reads them: every column, the place and the writing transaction.
    c_rows  constant text :=
        $q$select jsonb_object_agg(a.id, to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text))
           from public.ascents a where a.id in (%L, %L, %L, %L)$q$;
begin
    select t.* into r from public._t_s22d t;
    perform public._t_connect();
    perform public._t_be('one', r.person);
    perform public._t_be('two', public._t_svc());
    perform dblink_exec('one', 'begin');
    perform dblink_exec('one', format('update public.ascents set sent = false where id = %L', public._t_entry_id(r.person, 1)));
    perform dblink_exec('one', format('update public.ascents set deleted = true where id = %L', public._t_entry_id(r.person, 2)));
    perform dblink_exec('one', format('update public.ascents set tries = 9 where id = %L', public._t_entry_id(r.person, 3)));
    perform dblink_exec('one', format('update public.ascents set deleted = true where id = %L', public._t_entry_id(r.person, 4)));
    perform dblink_exec('one', format('update public.ascents set deleted = false where id = %L', public._t_entry_id(r.person, 4)));
    select t.x into v_left
    from dblink('one', format(c_rows, public._t_entry_id(r.person, 1), public._t_entry_id(r.person, 2),
                              public._t_entry_id(r.person, 3), public._t_entry_id(r.person, 4))) as t(x jsonb);

    perform dblink_send_query('two', format('select public.logbook_import_save(%L, %L::jsonb, 0)', r.job, r.climbs));
    begin
        perform public._t_until_two_waits(array['transactionid', 'tuple']);
    exception when others then
        perform dblink_exec('one', 'rollback');
        raise exception 'FAIL: (S22d) the save did not wait for a send the person was writing: %', sqlerrm;
    end;
    perform dblink_exec('one', 'commit');
    v_got := public._t_two_answer();

    assert (v_left -> public._t_entry_id(r.person, 1)::text ->> 'sent') = 'false'
       and (v_left -> public._t_entry_id(r.person, 2)::text ->> 'deleted') = 'true'
       and (v_left -> public._t_entry_id(r.person, 3)::text ->> 'tries') = '9'
       and (v_left -> public._t_entry_id(r.person, 4)::text ->> 'imported') = 'false'
       and (select count(*) from jsonb_object_keys(v_left)) = 4,
        'FAIL: (S22d) the person''s four writes are not the ones this block is built on: ' || v_left::text;
    assert v_got like 'answered: %', 'FAIL: (S22d) the save did not go through: ' || v_got;
    assert (select bool_and(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) = v_left -> a.id::text)
            from public.ascents a where v_left ? a.id::text),
        'FAIL: (S22d) the save raised or wrote a send that the person had changed while it waited (not sent, deleted, more tries, their own): '
        || (select jsonb_agg(jsonb_build_object('sent', a.sent, 'deleted', a.deleted, 'tries', a.tries, 'imported', a.imported) order by a.source_catalog_id)::text
            from public.ascents a where v_left ? a.id::text);
    assert (select a.tries = 5 and a.sent and a.imported and not a.deleted
            from public.ascents a where a.id = public._t_entry_id(r.person, 5)),
        'FAIL: (S22d) the send that nobody touched was not raised to 5 after the wait';
    assert v_got = 'answered: {"added": 0, "result": "ok", "waiting": 0, "left_out": 0, "already_there": 5}',
        'FAIL: (S22d) the counts are not 0 added and 5 already there: ' || v_got;
    perform dblink_disconnect('one');
    perform dblink_disconnect('two');
    perform public._t_topics();
    raise notice 'PASS: (S22d) a send the person changes at the very moment of the save is waited for and then judged as they left it: switched to not sent, deleted, given more tries or made their own, it is not raised and not written; a send that was left alone is raised';
end $$;
drop table public._t_s22d;

-- ─────────────────────────────────────────────────────────────────────────────
-- (S23) NAMED SAFETY PROPERTY: a climb logged by hand is byte-for-byte unchanged by a save.
-- The blocks above show it rule by rule. This one shows it at a size and in combinations nobody
-- wrote down: a logbook of about a hundred climbs by hand and an import of 150 climbs, both made
-- up from a fixed seed, on the same thirty problems over the same six days, so that the two
-- meet in every way the rules know (sends and tries on one day, several entries a day, days of
-- the person's that are not UTC days, deleted climbs, climbs that wait).
-- After a first save, after the same save again, after the person has changed imported climbs
-- by hand (more tries, which makes a row their own; deleted; brought back; given stars), and
-- after a third save with grown totals and some fifty more sends, and that save again:
--   • every climb of the person's that does not carry the mark is exactly as it was: every
--     column, the place the row is stored at, the transaction that wrote it;
--   • the save did not raise, on the unique index or anything else;
--   • added, already there and waiting add up to the climbs that were sent, and left out is the
--     number that was passed;
--   • what was added is what is new in the logbook, and what waits is what the catalog lacks;
--   • no tries row of the import is left on a problem and day for which the import has a send;
--   • the same save a second time writes nothing at all.
-- (The climbs here carry a number at the end of their comment, the one they were made up
-- under. What the person does below is chosen by that number and never by chance over the
-- order rows happen to be read in, so that every run does the same.)
create function public._t_n(p_comment text) returns int
    language sql immutable
as $f$ select case when p_comment ~ ' [0-9]+$' then split_part(p_comment, ' ', 2)::int end $f$;

do $$
declare
    v_p      uuid := public._t_person();
    v_probs  text[];
    v_list   jsonb;
    v_more   jsonb;
    v_hand   jsonb;
    v_all    jsonb;
    v_got    jsonb;
    v_live   bigint;
    v_n      int;
    v_edits  bigint[];
    v_first  jsonb;
    v_third  jsonb;
    v_tries  bigint;
    v_out    bigint;
begin
    perform setseed(0.25);
    select array_agg(public._t_problem('6B', case when g <= 2 then 5 else 7 end)) into v_probs from generate_series(1, 30) g;

    -- The logbook by hand, written by the person through the API's role. A tries row that would
    -- be a second one for its problem and UTC day is left out, as the unique index has it.
    v_n := public._t_as(v_p, format($q$
        insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, problem_grade, voted_grade,
                                    tries, stars, comment, sent, board_layout_id)
        select gen_random_uuid(), %L, h.at, h.problem, 'By hand', '6A', '6A', h.tries, h.stars, 'mine ' || h.n, h.sent, 7
        from (select g as n,
                     (%L::text[])[1 + floor(random() * 30)::int] as problem,
                     '2026-10-08 00:00:00+00'::timestamptz + floor(random() * 8640) * interval '1 minute' as at,
                     1 + floor(random() * 6)::int as tries,
                     floor(random() * 6)::int as stars,
                     random() < 0.55 as sent
              from generate_series(1, 110) g) h
        on conflict do nothing$q$, v_p, v_probs));
    assert v_n between 90 and 110, 'FAIL: (S23) the logbook by hand was not written: ' || v_n;
    v_n := public._t_as(v_p, 'update public.ascents set deleted = true where public._t_n(comment) % 5 = 0');
    assert v_n > 5, 'FAIL: (S23) the person deleted too few climbs for this block to show much: ' || v_n;
    -- A climb on a problem of the person's own, which no import touches.
    perform public._t_as(v_p, format(
        $q$insert into public.ascents (id, user_id, date, tries, sent) values (gen_random_uuid(), %L, '2026-10-10 12:00:00+00', 2, false)$q$, v_p));

    -- The import: sends and tries entries, one in ten on a problem the catalog lacks. A third
    -- come with no day_start, a third with the day of someone two hours ahead of UTC, a third
    -- with the day of someone ten hours ahead.
    select jsonb_agg(public._t_entry(e.n, e.kind, e.problem, e.at, e.tries,
               jsonb_build_object(
                   'stars', e.stars, 'comment', 'imported ' || e.n,
                   'hold_key', encode(sha256(convert_to('s23 problem ' || (e.n % 5), 'UTF8')), 'hex'),
                   'day_start', case when e.ahead = 0 then null
                                     else (date_trunc('day', (e.at at time zone 'utc') + e.ahead * interval '1 hour')
                                           - e.ahead * interval '1 hour') at time zone 'utc' end))
           order by e.n)
    into v_list
    from (select g as n,
                 case when random() < 0.55 then 'send' else 'tries' end as kind,
                 case when random() < 0.9 then v_probs[1 + floor(random() * 30)::int] end as problem,
                 '2026-10-08 00:00:00+00'::timestamptz + floor(random() * 8640) * interval '1 minute' as at,
                 1 + floor(random() * 6)::int as tries,
                 floor(random() * 6)::int as stars,
                 (array[0, 2, 10])[1 + floor(random() * 3)::int] as ahead
          from generate_series(1, 150) g) e;

    -- The first save.
    v_hand := public._t_by_hand(v_p);
    v_got := public._t_save(public._t_running(v_p), v_list, 3);
    assert public._t_by_hand(v_p) = v_hand,
        'FAIL: (S23) the first save wrote a climb the person logged by hand';
    assert (v_got ->> 'added')::int + (v_got ->> 'already_there')::int + (v_got ->> 'waiting')::int = 150
       and v_got ->> 'left_out' = '3' and v_got ->> 'result' = 'ok',
        'FAIL: (S23) the counts of the first save do not add up to the 150 climbs sent, with 3 left out: ' || v_got::text;
    assert (v_got ->> 'added')::int >= 20 and (v_got ->> 'already_there')::int >= 20 and (v_got ->> 'waiting')::int >= 5,
        'FAIL: (S23) the first save did not add, skip and park enough climbs for this block to show much: ' || v_got::text;
    select count(*) into v_live from public.ascents a where a.user_id = v_p and a.imported and not a.deleted;
    assert v_live = (v_got ->> 'added')::int
       and (select count(*) from public.ascents a where a.user_id = v_p and a.imported) = v_live,
        format('FAIL: (S23) the first save says %s added, and the logbook has %s new climbs', v_got ->> 'added', v_live);
    assert (select count(*) from public.logbook_import_waiting w where w.user_id = v_p) = (v_got ->> 'waiting')::int
       and (v_got ->> 'waiting')::int = (select count(*) from jsonb_array_elements(v_list) e where e ->> 'source_catalog_id' is null),
        'FAIL: (S23) what waits is not exactly the climbs on problems the catalog lacks';
    assert not exists (
        select 1 from public.ascents a
        join jsonb_array_elements(v_list) e
          on e ->> 'kind' = 'send' and e ->> 'source_catalog_id' = a.source_catalog_id
         and ((e ->> 'date')::timestamptz at time zone 'utc')::date = (a.date at time zone 'utc')::date
        where a.user_id = v_p and a.imported and not a.sent and not a.deleted),
        'FAIL: (S23) a tries row of the import is left on a problem and day for which the import has a send';

    v_first := v_got;
    select count(*) into v_tries from public.ascents a where a.user_id = v_p and a.imported and not a.sent and not a.deleted;
    assert v_tries >= 8, 'FAIL: (S23) the first save added too few tries rows for this block to show much: ' || v_tries;

    -- The same save again.
    v_all := public._t_all();
    v_got := public._t_save(public._t_running(v_p), v_list, 3);
    assert v_got ->> 'added' = '0' and (v_got ->> 'already_there')::int + (v_got ->> 'waiting')::int = 150,
        'FAIL: (S23) the same save again added a climb: ' || v_got::text;
    assert public._t_all() -> 'ascents' = v_all -> 'ascents' and public._t_all() -> 'waiting' = v_all -> 'waiting',
        'FAIL: (S23) the same save again wrote a climb or a waiting climb';

    -- The person, through the API: more tries on some imported tries rows (those are their own
    -- from then on), some imported climbs deleted, one deleted send brought back (their own
    -- too), stars on some, and a few new climbs.
    v_edits := array[
        public._t_as(v_p, 'update public.ascents set tries = tries + 2
                           where imported and not sent and not deleted and public._t_n(comment) % 2 = 0'),
        public._t_as(v_p, 'update public.ascents set deleted = true
                           where imported and not deleted and public._t_n(comment) % 4 = 1'),
        public._t_as(v_p, 'update public.ascents set deleted = false
                           where id = (select id from public.ascents where imported and sent and deleted
                                       order by public._t_n(comment) limit 1)'),
        public._t_as(v_p, 'update public.ascents set stars = 5
                           where imported and not deleted and public._t_n(comment) % 5 = 2')];
    assert v_edits[1] >= 2 and v_edits[2] >= 3 and v_edits[3] = 1 and v_edits[4] >= 3,
        'FAIL: (S23) the person did not change enough of their imported climbs for this block to show much (more tries, deleted, brought back, stars): '
        || v_edits::text;
    perform public._t_hand(v_p, v_probs[1 + g % 30], '2026-10-09 06:00:00+00'::timestamptz + g * interval '7 hours', true)
    from generate_series(1, 6) g;

    -- The third save: totals that grew, 30 more sends on the same problems and days, and a send
    -- for most of the days that have a tries row, the import's own and the person's alike.
    select jsonb_agg(case when e ->> 'kind' = 'tries' and random() < 0.5
                          then e || jsonb_build_object('tries', (e ->> 'tries')::int + 1 + floor(random() * 3)::int)
                          else e end order by (e ->> 'entry_id')::int)
    into v_more from jsonb_array_elements(v_list) e;
    select v_more || jsonb_agg(public._t_entry(1000 + g, 'send', v_probs[1 + floor(random() * 30)::int],
                                               '2026-10-08 00:00:00+00'::timestamptz + floor(random() * 8640) * interval '1 minute',
                                               1 + floor(random() * 9)::int))
    into v_more from generate_series(1, 30) g;
    select v_more || jsonb_agg(public._t_entry(2000 + t.n, 'send', t.source_catalog_id, t.date + interval '20 minutes', t.tries + 2)),
           count(*)
    into v_more, v_n
    from (select a.source_catalog_id, a.date, a.tries,
                 row_number() over (order by a.imported, public._t_n(a.comment)) as n
          from public.ascents a
          where a.user_id = v_p and not a.sent and not a.deleted and a.source_catalog_id = any (v_probs)
            and public._t_n(a.comment) % 10 < 7) t;
    assert v_n >= 10, 'FAIL: (S23) too few days with a tries row got a send for this block to show much: ' || v_n;

    v_hand := public._t_by_hand(v_p);
    select count(*) into v_live from public.ascents a where a.user_id = v_p and a.imported;
    v_got := public._t_save(public._t_running(v_p), v_more, 0);
    assert public._t_by_hand(v_p) = v_hand,
        'FAIL: (S23) the third save wrote a climb the person logged by hand, or one they had made their own';
    assert (v_got ->> 'added')::int + (v_got ->> 'already_there')::int + (v_got ->> 'waiting')::int = jsonb_array_length(v_more)
       and jsonb_array_length(v_more) >= 190 and v_got ->> 'left_out' = '0',
        format('FAIL: (S23) the counts of the third save do not add up to the %s climbs sent: %s', jsonb_array_length(v_more), v_got);
    assert (v_got ->> 'added')::int >= 5
       and (select count(*) from public.ascents a where a.user_id = v_p and a.imported) = v_live + (v_got ->> 'added')::int,
        'FAIL: (S23) what the third save says it added is not what is new among the imported climbs: ' || v_got::text;
    assert not exists (
        select 1 from public.ascents a
        join jsonb_array_elements(v_more) e
          on e ->> 'kind' = 'send' and e ->> 'source_catalog_id' = a.source_catalog_id
         and ((e ->> 'date')::timestamptz at time zone 'utc')::date = (a.date at time zone 'utc')::date
        where a.user_id = v_p and a.imported and not a.sent and not a.deleted),
        'FAIL: (S23) after the third save a tries row of the import is left on a problem and day for which the import has a send';

    v_third := v_got;
    select count(*) into v_out from public.ascents a where a.user_id = v_p and a.imported and not a.sent and a.deleted;
    assert v_out >= 3, 'FAIL: (S23) too few tries rows of the import gave way to a send for this block to show much: ' || v_out;

    v_all := public._t_all();
    v_got := public._t_save(public._t_running(v_p), v_more, 0);
    assert v_got ->> 'added' = '0'
       and public._t_all() -> 'ascents' = v_all -> 'ascents' and public._t_all() -> 'waiting' = v_all -> 'waiting',
        'FAIL: (S23) the third save sent again wrote something: ' || v_got::text;
    perform public._t_topics();
    raise notice 'PASS: (S23) NAMED SAFETY PROPERTY: a climb logged by hand is byte-for-byte unchanged by a save. Over a made-up logbook of % climbs without the mark and two imports (% climbs: % added, % already there, % waiting, % of the added tries rows; then % climbs: % added, % already there, with % deleted tries rows of the import behind it), no unmarked row was written, no save raised, the counts added up, and every save sent a second time wrote nothing',
        (select count(*) from jsonb_object_keys(v_hand)), jsonb_array_length(v_list), v_first ->> 'added', v_first ->> 'already_there',
        v_first ->> 'waiting', v_tries, jsonb_array_length(v_more), v_third ->> 'added', v_third ->> 'already_there', v_out;
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (S24) One import from end to end, and a second one, through the functions as they are meant
-- to be used together: the person's request, the import service's pickup and stages, the save,
-- and the person's overview. Every step is a statement of its own here, as every call is a
-- transaction of its own through the API, so the times in the rows are real.
--   The person has one send they logged by hand, typed in at 46 minutes past their own
--   midnight (they are two hours ahead of UTC, so it is stored on the UTC day before).
--   The import carries six climbs: that same send (already there); three more sends, two of
--   them with a comment; a tries entry; and a send on a problem the catalog lacks. One further
--   climb was left out by the import service.
--   First import:  4 added, 1 already there, 1 waiting, 1 left out.
--   Second import: 0 added, 5 already there, 1 waiting, 1 left out, and no row is written.
create function public._t_ask(p_uid uuid, p_sql text) returns jsonb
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

create table public._t_s24 as
    select p.id as person, gen_random_uuid() as job1, gen_random_uuid() as job2,
           public._t_problem() as hand_problem, null::uuid as by_hand, null::jsonb as climbs,
           null::jsonb as hand_before, null::jsonb as all_before, null::timestamptz as newest_before
    from (select public._t_person() as id) p;
insert into public.profiles (id, display_name) select person, 'End to end' from public._t_s24;
insert into public.logbook_import_access (user_id) select person from public._t_s24;
update public.logbook_import_config set enabled = true, last_sweep_at = now(), key_id = 'key-1' where id;

-- The person: their own send, then the request.
do $$
declare
    s     public._t_s24 := (select t from public._t_s24 t);
    v_got jsonb;
begin
    update public._t_s24
       set by_hand = public._t_hand(s.person, s.hand_problem, '2026-10-09 22:46:00+00', true, 7),
           climbs = jsonb_build_array(
               public._t_entry(1, 'send', s.hand_problem, '2026-10-10 16:00:00+00', 4, '{"day_start": "2026-10-09T22:00:00+00:00", "comment": "from the import"}'),
               public._t_entry(2, 'send', public._t_problem(), '2026-10-10 16:10:00+00', 1, '{"day_start": "2026-10-09T22:00:00+00:00", "comment": "flashed"}'),
               public._t_entry(3, 'send', public._t_problem(), '2026-10-11 16:00:00+00', 2, '{"day_start": "2026-10-10T22:00:00+00:00"}'),
               public._t_entry(4, 'send', public._t_problem(), '2026-10-12 16:00:00+00', 6, '{"day_start": "2026-10-11T22:00:00+00:00", "comment": "at last"}'),
               public._t_entry(5, 'tries', public._t_problem(), '2026-10-12 17:00:00+00', 3, '{"day_start": "2026-10-11T22:00:00+00:00"}'),
               public._t_entry(6, 'send', null, '2026-10-12 18:00:00+00', 2, '{"day_start": "2026-10-11T22:00:00+00:00", "name": "Not in the catalog"}'));
    v_got := public._t_ask(s.person, 'select public.logbook_import_overview()');
    assert v_got @> '{"available": true, "open_job": null, "imported_count": 0, "waiting_count": 0}'::jsonb,
        'FAIL: (S24) before the import the overview does not say available with nothing imported: ' || v_got::text;
    v_got := public._t_ask(s.person, format('select public.request_logbook_import(%L, %L, %L)',
                                            s.job1, 'key-1', rpad('', 683, 'U2VhbGVk') || '='));
    assert v_got = '{"result": "ok"}'::jsonb, 'FAIL: (S24) the request was not accepted: ' || v_got::text;
end $$;
-- The import service: the pickup and the stages.
do $$
declare
    s     public._t_s24 := (select t from public._t_s24 t);
    v_got jsonb;
begin
    v_got := public._t_ask(public._t_svc(), 'select coalesce(jsonb_agg(to_jsonb(c)), ''[]''::jsonb) from public.logbook_import_claim() c');
    assert jsonb_array_length(v_got) = 1 and v_got -> 0 ->> 'job_id' = s.job1::text and v_got -> 0 ->> 'user_id' = s.person::text,
        'FAIL: (S24) the pickup did not hand the request over: ' || left(v_got::text, 200);
    assert public._t_ask(public._t_svc(), format('select public.logbook_import_stage(%L, %L)', s.job1, 'reading')) = '{"result": "ok"}'::jsonb
       and public._t_ask(public._t_svc(), format('select public.logbook_import_stage(%L, %L)', s.job1, 'saving')) = '{"result": "ok"}'::jsonb,
        'FAIL: (S24) the stages were not accepted';
    update public._t_s24 set hand_before = public._t_by_hand(s.person);
end $$;
-- The save.
do $$
declare
    s     public._t_s24 := (select t from public._t_s24 t);
    v_got jsonb;
begin
    v_got := public._t_ask(public._t_svc(), format('select public.logbook_import_save(%L, %L::jsonb, 1)', s.job1, s.climbs));
    assert v_got = '{"result": "ok", "added": 4, "already_there": 1, "waiting": 1, "left_out": 1}'::jsonb,
        'FAIL: (S24) the first import did not answer 4 added, 1 already there, 1 waiting, 1 left out: ' || v_got::text;
    assert (select j.status = 'succeeded' and j.stage is null and j.finished_at = now() and not j.seen
                   and j.counts = '{"added": 4, "already_there": 1, "waiting": 1, "left_out": 1}'::jsonb
            from public.logbook_import_jobs j where j.id = s.job1),
        'FAIL: (S24) the request row does not read succeeded with the four counts';
    assert public._t_by_hand(s.person) = s.hand_before
       and (select a.tries = 7 and a.stars = 2 and a.comment = 'my own words' and a.problem_name = 'Logged by hand'
                   and not a.imported and a.updated_at < now()
            from public.ascents a where a.id = s.by_hand),
        'FAIL: (S24) the send the person logged by hand was written by the import';
    assert (select count(*) filter (where a.sent) = 3 and count(*) filter (where not a.sent) = 1
                   and count(*) filter (where a.comment <> '') = 2 and count(*) = 4
            from public.ascents a where a.user_id = s.person and a.imported and not a.deleted),
        'FAIL: (S24) the logbook does not hold the import''s three sends and one tries row, two of them with a comment';
    assert (select count(*) = 1 and min(w.problem_name) = 'Not in the catalog' from public.logbook_import_waiting w where w.user_id = s.person),
        'FAIL: (S24) the climb on a problem the catalog lacks does not wait';
    -- A save that comes late answers gone.
    v_got := public._t_ask(public._t_svc(), format('select public.logbook_import_save(%L, %L::jsonb, 1)', s.job1, s.climbs));
    assert v_got = '{"result": "gone"}'::jsonb, 'FAIL: (S24) a late save did not answer gone: ' || v_got::text;
end $$;
-- The person looks, and asks again.
do $$
declare
    s     public._t_s24 := (select t from public._t_s24 t);
    v_got jsonb;
begin
    v_got := public._t_ask(s.person, 'select public.logbook_import_overview()');
    assert v_got @> '{"open_job": null, "imported_count": 4, "waiting_count": 1}'::jsonb
       and v_got -> 'unseen' @> jsonb_build_object('id', s.job1, 'status', 'succeeded', 'seen', false,
               'counts', '{"added": 4, "already_there": 1, "waiting": 1, "left_out": 1}'::jsonb)
       and jsonb_array_length(v_got -> 'past_imports') = 1,
        'FAIL: (S24) after the import the overview does not show it: 4 imported, 1 waiting, the request not yet seen with its counts: ' || v_got::text;
    v_got := public._t_ask(s.person, format('select public.request_logbook_import(%L, %L, %L)',
                                            s.job2, 'key-1', rpad('', 683, 'U2VhbGVk') || '='));
    assert v_got = '{"result": "ok"}'::jsonb, 'FAIL: (S24) the second request was not accepted: ' || v_got::text;
end $$;
do $$
declare
    s     public._t_s24 := (select t from public._t_s24 t);
    v_got jsonb;
begin
    v_got := public._t_ask(public._t_svc(), 'select coalesce(jsonb_agg(to_jsonb(c)), ''[]''::jsonb) from public.logbook_import_claim() c');
    assert v_got -> 0 ->> 'job_id' = s.job2::text, 'FAIL: (S24) the second pickup did not hand the second request over';
    update public._t_s24
       set all_before = public._t_all(),
           newest_before = (select max(a.updated_at) from public.ascents a where a.user_id = s.person);
end $$;
-- The second save, of the same climbs.
do $$
declare
    s     public._t_s24 := (select t from public._t_s24 t);
    v_got jsonb;
begin
    assert s.newest_before < now(), 'FAIL: (S24) the second save does not run in a later transaction than the first';
    v_got := public._t_ask(public._t_svc(), format('select public.logbook_import_save(%L, %L::jsonb, 1)', s.job2, s.climbs));
    assert v_got = '{"result": "ok", "added": 0, "already_there": 5, "waiting": 1, "left_out": 1}'::jsonb,
        'FAIL: (S24) the second import did not answer 0 added, 5 already there, 1 waiting, 1 left out: ' || v_got::text;
    assert (select count(*) from public.ascents a where a.user_id = s.person and a.updated_at > s.newest_before) = 0,
        'FAIL: (S24) the second import touched a climb (its updated_at moved)';
    assert public._t_all() -> 'ascents' = s.all_before -> 'ascents' and public._t_all() -> 'waiting' = s.all_before -> 'waiting',
        'FAIL: (S24) the second import wrote a climb or a waiting climb';
    v_got := public._t_ask(s.person, 'select public.logbook_import_overview()');
    assert v_got @> '{"open_job": null, "imported_count": 4, "waiting_count": 1}'::jsonb
       and jsonb_array_length(v_got -> 'past_imports') = 2
       and v_got -> 'unseen' @> jsonb_build_object('id', s.job2, 'counts', '{"added": 0, "already_there": 5, "waiting": 1, "left_out": 1}'::jsonb),
        'FAIL: (S24) after the second import the overview does not show 4 imported, 1 waiting and two past imports: ' || v_got::text;
    raise notice 'PASS: (S24) one import from end to end (request, pickup, stages, save, overview): 4 added, 1 already there, 1 waiting, 1 left out, the send the person logged by hand untouched; a late save answers gone; a second import of the same climbs adds 0 and writes no row';
end $$;
update public.logbook_import_config set enabled = false, last_sweep_at = null, key_id = '' where id;
delete from realtime.messages;
drop table public._t_s24;

-- (S25) No DELETE and no UPDATE without a WHERE in the save, or in the routine that does its
-- writing. A hosted project refuses such a statement on the connections the API uses, and that
-- reaches the statements inside a function called over the API, as the save is, and inside
-- what that function calls. This image has no such rule, so the source is read, as the
-- database stores it, with the reader of 0024's assertion file. The reader is first tried on
-- statements whose answer is known, and it must find every statement there is:
--   the save                     one, on the request row;
--   logbook_import_bring_in()    twelve: eight on the list of climbs it works on, three on the
--                                logbook, one on the waiting climbs.
do $$
declare
    r record;
begin
    select * into r from public._t_dml(
        'update t set a = 1; delete from t where true; with x as (delete from t returning *) select 1 from x where true; '
        'insert into t values (1) on conflict (id) do update set a = 2; perform 1 from t for update; '
        'with d as (select 1), u as (update t set a = 1 from d where t.id = 1) delete from t using d;');
    assert r.statements = 5 and r.without_where = array['update t set a ;', 'delete from t returning )', 'delete from t using d ;'],
        'FAIL: (S25) the reader does not find the statements without a WHERE in a text whose answer is known: '
        || r.statements || ' ' || r.without_where::text;

    for r in
        select f.name, f.statements as expected, d.statements, d.without_where
        from (values ('logbook_import_save', 1), ('logbook_import_bring_in', 12)) as f(name, statements)
        left join pg_proc p on p.pronamespace = 'public'::regnamespace and p.proname = f.name
        left join lateral public._t_dml(p.prosrc) d on true
    loop
        assert r.statements = r.expected,
            format('FAIL: (S25) the reader found %s UPDATE and DELETE statements in %s, not the %s it has: either the function changed (then change this number) or the reader misses some',
                   coalesce(r.statements::text, 'no'), r.name, r.expected);
        assert r.without_where = '{}',
            format('FAIL: (S25) %s has a DELETE or an UPDATE without a WHERE, which a hosted project refuses over the API: %s',
                   r.name, r.without_where);
    end loop;

    -- The other functions of this file have none at all.
    for r in
        select p.proname::text as name, d.statements
        from pg_proc p, public._t_dml(p.prosrc) d
        where p.pronamespace = 'public'::regnamespace
          and p.proname in ('ascents_pin_imported', 'logbook_import_quiet_nudges', 'ascents_emit_activity', 'catalog_hold_key',
                            'logbook_import_new_list')
    loop
        assert r.statements = 0, format('FAIL: (S25) %s has an UPDATE or a DELETE: look at its WHERE, and name it in this block', r.name);
    end loop;
    raise notice 'PASS: (S25) every UPDATE and DELETE of the save (1 statement) and of the routine that does its writing (12) has a WHERE of its own, so none is refused where a hosted project refuses a statement without one';
end $$;

-- (S26) Only at READ COMMITTED. The save takes a lock and then decides on what it reads, which
-- is sound only when a statement sees what was committed while it waited. Under a frozen
-- snapshot it raises instead, as the other functions of the import service do, and writes
-- nothing. (Everyone else is still told that they are not the import service.)
begin isolation level repeatable read;
do $$
declare
    v_p      uuid := public._t_person();
    v_job    uuid := public._t_running(v_p);
    v_rows   jsonb := jsonb_build_array(public._t_entry(1, 'send', public._t_problem(), '2026-10-10 15:00:00+00'));
    v_before jsonb := public._t_all();
    v_got    text;
begin
    v_got := public._t_save_as(public._t_svc(), 'authenticated', v_job, v_rows);
    assert v_got = '25000: the logbook import must run at READ COMMITTED isolation, not repeatable read',
        'FAIL: (S26) the import service ran the save at REPEATABLE READ: ' || v_got;
    v_got := public._t_save_as(public._t_svc(), 'authenticated', v_job, '[]'::jsonb);
    assert v_got = '25000: the logbook import must run at READ COMMITTED isolation, not repeatable read',
        'FAIL: (S26) the import service ran a save with no climbs at REPEATABLE READ: ' || v_got;
    v_got := public._t_save_as(v_p, 'authenticated', v_job, v_rows);
    assert v_got = '42501: not the import service',
        'FAIL: (S26) a person calling the save at REPEATABLE READ was told: ' || v_got;
    assert public._t_all() = v_before, 'FAIL: (S26) a save refused for its isolation level wrote something';
    raise notice 'PASS: (S26) above READ COMMITTED the save raises instead of deciding on a frozen snapshot, and writes nothing';
end $$;
rollback;

-- (S27) Where 0022 has been applied, no client role may run emit_ascent_activity(): it takes
-- EXECUTE from PUBLIC, anon and authenticated. The import service's account is a client role's
-- account, and the save must still send the board's nudge. It does: it calls the helper as its
-- own owner. (0022 is not in this chain. Its revoke is made here, inside a transaction that is
-- rolled back.)
begin;
revoke all on function public.emit_ascent_activity(uuid, int) from public, anon, authenticated;
do $$
declare
    v_p    uuid := public._t_person();
    v_s    uuid := public._t_session(v_p, 7);
    v_sent jsonb;
    v_got  text;
begin
    v_got := public._t_try(public._t_svc(), format('select public.emit_ascent_activity(%L, 7)::text', v_p));
    assert v_got = '42501: permission denied for function emit_ascent_activity',
        'FAIL: (S27) with 0022''s revoke in place the import service''s account still runs emit_ascent_activity() itself, so this block shows nothing: ' || v_got;
    perform public._t_nudges();
    v_got := public._t_save_as(public._t_svc(), 'authenticated', public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'send', public._t_problem(), '2026-10-10 15:00:00+00'),
        public._t_entry(2, 'send', public._t_problem(), '2026-10-10 16:00:00+00')));
    assert v_got like 'answered: %' and v_got like '%"added": 2%',
        'FAIL: (S27) with emit_ascent_activity() closed to client roles the save did not go through: ' || v_got;
    select coalesce(jsonb_agg(n), '[]'::jsonb) into v_sent
    from jsonb_array_elements(public._t_nudges()) n where n ->> 'topic' like 'session:%';
    assert v_sent = public._t_one_nudge(v_p, v_s),
        'FAIL: (S27) with emit_ascent_activity() closed to client roles the save did not send the board''s one nudge: ' || left(v_sent::text, 300);
    raise notice 'PASS: (S27) with emit_ascent_activity() closed to every client role, as 0022 leaves it, the save still sends the board''s one nudge';
end $$;
rollback;

-- (S28) No rule reads the list once for every climb of the logbook. Every statement of the
-- rules joins the list to the person's logbook, and the database picks how. Where what it has
-- on record about the logbook is from before the person had a climb, it takes the person for
-- someone with hardly a climb, and for one statement (rule 6) it then went through the whole
-- list once for every imported tries row the person has. A large logbook imported a second
-- time took the square of its size: 24,000 climbs, every fourth a tries entry, about 20
-- seconds where 1 is enough. The list therefore has an index on the catalog id and one on the
-- id of the entry, so that a look into the list for one row of the logbook is a probe and not
-- a read of the list.
-- Counted here, by the database's own count of the rows it read from the list by going through
-- it: a logbook of 2,000 climbs, 500 of them tries entries, imported again in one save. Going
-- through the list a few dozen times is what the rules need. Once for every tries row would be
-- 500 times.
-- THE RECORDS HAVE TO BE OLD for this block to show anything, and a save that adds 100 climbs
-- or more brings them up to date itself (S29). So the logbook is built by saves of 99 climbs,
-- and the block checks that the database still takes the person for someone with hardly a
-- climb when the large save comes. The indexes are what carries a save then, which is the case
-- of a count that was left out (S29c).
-- From here to the end of (S29) the database's own upkeep leaves the logbook table alone, so
-- that it neither brings the records up to date behind a block's back nor holds the lock a
-- count needs at the moment a block expects one.
alter table public.ascents set (autovacuum_enabled = false);

-- Whether this transaction holds the lock a count of the logbook table takes, and keeps to
-- its end: that it has counted.
create function public._t_counted() returns boolean
    language sql
as $f$
    select exists (select 1 from pg_locks l
                   where l.pid = pg_backend_pid() and l.locktype = 'relation'
                     and l.relation = 'public.ascents'::regclass and l.mode = 'ShareUpdateExclusiveLock')
$f$;

-- How many marked climbs of a person the database expects, from what it has on record.
create function public._t_expected(p_person uuid) returns numeric
    language plpgsql
as $f$
declare v_plan json;
begin
    execute format('explain (format json) select 1 from public.ascents a where a.user_id = %L and a.imported', p_person) into v_plan;
    return (v_plan -> 0 -> 'Plan' ->> 'Plan Rows')::numeric;
end $f$;

analyze public.ascents;
do $$
declare
    c_climbs constant int := 2000;
    c_piece  constant int := 99;      -- climbs to a save while the logbook is built: too few for a count
    c_most   constant int := 100;     -- times the list may be read through in one save
    v_p      uuid;
    v_rows   jsonb;
    v_piece  jsonb;
    v_got    jsonb;
    v_list   regclass;
    v_from   int := 0;
    v_read   bigint;
begin
    v_p := public._t_person();
    select jsonb_agg(public._t_entry(n, case when n % 4 = 0 then 'tries' else 'send' end, public._t_problem(),
                                     '2015-01-01 15:00:00+00'::timestamptz + n * interval '1 day', 2) order by n)
    into v_rows from generate_series(1, c_climbs) n;

    while v_from < c_climbs loop
        select jsonb_agg(t.e order by t.n) into v_piece
        from jsonb_array_elements(v_rows) with ordinality as t(e, n)
        where t.n > v_from and t.n <= v_from + c_piece;
        v_got := public._t_save(public._t_running(v_p), v_piece);
        assert (v_got ->> 'added')::int = jsonb_array_length(v_piece),
            'FAIL: (S28) a piece of the logbook this block is built on did not come in: ' || v_got::text;
        v_from := v_from + c_piece;
    end loop;
    assert (select count(*) from public.ascents a where a.user_id = v_p and a.imported and not a.sent and not a.deleted) = c_climbs / 4,
        'FAIL: (S28) the person does not have the 500 imported tries rows this block is built on';
    assert not public._t_counted() and public._t_expected(v_p) <= 50,
        format('FAIL: (S28) the database''s records of the logbook are not old: a save of %s climbs counted the table, or the database already expects %s marked climbs of this person. This block shows nothing then',
               c_piece, public._t_expected(v_p));

    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = jsonb_build_object('result', 'ok', 'added', 0, 'already_there', c_climbs, 'waiting', 0, 'left_out', 0),
        format('FAIL: (S28) the %s climbs sent again in one save are not all there already: %s', c_climbs, v_got);
    v_list := to_regclass('pg_temp._logbook_import_climbs');
    assert v_list is not null, 'FAIL: (S28) the list of a save is not there within the transaction of the save';
    select t.seq_tup_read into v_read from pg_stat_xact_all_tables t where t.relid = v_list;
    assert v_read >= c_climbs,
        'FAIL: (S28) the database kept no count of the rows read from the list, so this block shows nothing: ' || coalesce(v_read::text, 'none');
    assert v_read <= c_most::bigint * c_climbs,
        format('FAIL: (S28) the save read %s rows from its list of %s climbs by going through it, which is the whole list %s times: a rule reads the list once for every climb of the logbook',
               v_read, c_climbs, v_read / c_climbs);
    raise notice 'PASS: (S28) no rule reads the list once for every climb of the logbook: with the database''s records of the logbook old, 2,000 climbs, 500 of them tries entries, sent again in one save went through the list % times, where once for every tries row would be 500',
        v_read / c_climbs;
end $$;

-- (S29) A logbook that has just grown is known to the database. The database picks how to run
-- a statement from what it has on record about a table, and it brings that up to date by
-- itself only now and then. Until it does, it takes a person who has just imported for
-- someone with hardly a climb, and the next import of the same logbook reads the person's
-- logbook once for every climb of theirs (on a small hosted project: 6 seconds at 5,000
-- climbs, 24 at 10,000). So the save counts the logbook table again, at its end, when it has
-- added 100 climbs or more. (The release counts for a run: RL29.)
--   (a) A save that adds a handful does not count: afterwards its transaction holds no lock of
--       the kind a count takes.
--   (b) A save that adds 2,000 does. Before it the database expects a climb or two of this
--       person with the mark; after it, a number of the right size. The same import again then
--       reads a few rows of the logbook for each climb, not the whole logbook for each climb.
--       (The planner is given the hosted project's price for reading a page, at which it
--       picked the slow way.)
-- The table is counted here first, in a statement of its own: what the database has on record
-- is then from before this person had a climb, and the lock of that count is gone again.
analyze public.ascents;
do $$
declare
    c_climbs constant int := 2000;
    v_p      uuid;
    v_rows   jsonb;
    v_got    jsonb;
    v_plan   json;
    v_guess  numeric;
    v_before bigint;
    v_read   bigint;
begin
    set local random_page_cost = 1.1;
    v_p := public._t_person();
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'send', public._t_problem(), '2014-06-01 15:00:00+00'),
        public._t_entry(2, 'send', public._t_problem(), '2014-06-02 15:00:00+00'),
        public._t_entry(3, 'tries', public._t_problem(), '2014-06-03 15:00:00+00', 4)));
    assert (v_got ->> 'added')::int = 3, 'FAIL: (S29a) the three climbs did not come in: ' || v_got::text;
    assert not exists (select 1 from pg_locks l
                       where l.pid = pg_backend_pid() and l.locktype = 'relation'
                         and l.relation = 'public.ascents'::regclass and l.mode = 'ShareUpdateExclusiveLock'),
        'FAIL: (S29a) a save that added three climbs counted the logbook table again';

    execute format('explain (format json) select 1 from public.ascents a where a.user_id = %L and a.imported', v_p) into v_plan;
    v_guess := (v_plan -> 0 -> 'Plan' ->> 'Plan Rows')::numeric;
    assert v_guess <= 50,
        'FAIL: (S29b) before the large save the database already expects many marked climbs of this person, so this block shows nothing: ' || v_guess;

    select jsonb_agg(public._t_entry(100 + n, case when n % 4 = 0 then 'tries' else 'send' end, public._t_problem(),
                                     '2015-01-01 15:00:00+00'::timestamptz + n * interval '1 day', 2) order by n)
    into v_rows from generate_series(1, c_climbs) n;
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert (v_got ->> 'added')::int = c_climbs, 'FAIL: (S29b) the 2,000 climbs did not come in: ' || v_got::text;
    assert exists (select 1 from pg_locks l
                   where l.pid = pg_backend_pid() and l.locktype = 'relation'
                     and l.relation = 'public.ascents'::regclass and l.mode = 'ShareUpdateExclusiveLock'),
        'FAIL: (S29b) a save that added 2,000 climbs did not count the logbook table again';
    execute format('explain (format json) select 1 from public.ascents a where a.user_id = %L and a.imported', v_p) into v_plan;
    v_guess := (v_plan -> 0 -> 'Plan' ->> 'Plan Rows')::numeric;
    assert v_guess >= c_climbs / 10,
        format('FAIL: (S29b) after a save that added %s climbs the database expects %s marked climbs of this person: it does not know the logbook has grown',
               c_climbs, v_guess);

    select t.seq_tup_read + coalesce(t.idx_tup_fetch, 0) into v_before
    from pg_stat_xact_all_tables t where t.relid = 'public.ascents'::regclass;
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert (v_got ->> 'already_there')::int = c_climbs, 'FAIL: (S29b) the same 2,000 climbs sent again are not all there already: ' || v_got::text;
    select t.seq_tup_read + coalesce(t.idx_tup_fetch, 0) - v_before into v_read
    from pg_stat_xact_all_tables t where t.relid = 'public.ascents'::regclass;
    assert v_read >= c_climbs,
        'FAIL: (S29b) the database kept no count of the rows read from the logbook, so this block shows nothing: ' || coalesce(v_read::text, 'none');
    assert v_read <= 100::bigint * c_climbs,
        format('FAIL: (S29b) the same import again read %s rows of the logbook for its %s climbs, %s for each: it reads the person''s logbook once for every climb',
               v_read, c_climbs, v_read / c_climbs);
    raise notice 'PASS: (S29) a save that adds three climbs does not count the logbook table again, and one that adds 2,000 does: the database then expects % marked climbs of the person, and the same import again read % rows of the logbook for each climb, where once for every climb would be 2,000',
        v_guess, v_read / c_climbs;
end $$;

-- (S29c) The count never holds a save back and never fails one. Connection ONE holds the
-- lock on the logbook table that a count needs (as the database's own upkeep does while it
-- runs). A save of 150 climbs on TWO goes through all the same, without waiting: it leaves
-- the count out. (Were it to wait, TWO would give up after 20 seconds and this block would
-- fail.)
create table public._t_s29 as
    select p.person, public._t_running(p.person) as job,
           (select jsonb_agg(public._t_entry(n, 'send', public._t_problem(),
                                             '2015-01-01 15:00:00+00'::timestamptz + n * interval '1 day') order by n)
            from generate_series(1, 150) n) as climbs
    from (select public._t_person() as person) p;
do $$
declare
    r     public._t_s29;
    v_got jsonb;
begin
    select t.* into r from public._t_s29 t;
    perform public._t_connect();
    perform public._t_be('two', public._t_svc());
    perform dblink_exec('one', 'begin');
    perform dblink_exec('one', 'lock table public.ascents in share update exclusive mode');
    select t.v into v_got from dblink('two', format('select public.logbook_import_save(%L, %L::jsonb, 0)', r.job, r.climbs)) as t(v jsonb);
    assert exists (select 1 from pg_locks l where l.locktype = 'relation' and l.relation = 'public.ascents'::regclass
                     and l.mode = 'ShareUpdateExclusiveLock' and l.granted and l.pid <> pg_backend_pid()),
        'FAIL: (S29c) the first connection no longer held its lock on the logbook table when the save ended, so this block shows nothing';
    perform dblink_exec('one', 'rollback');
    assert v_got = '{"result": "ok", "added": 150, "already_there": 0, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S29c) with the logbook table busy, a save of 150 climbs did not go through: ' || coalesce(v_got::text, 'no answer');
    assert (select count(*) from public.ascents a where a.user_id = r.person and a.imported) = 150,
        'FAIL: (S29c) the 150 climbs are not in the logbook';
    raise notice 'PASS: (S29c) while something else holds the lock a count of the logbook table needs, a save of 150 climbs goes through without waiting and leaves the count out';
end $$;
drop table public._t_s29;

-- (S29d) The number itself. A save that adds 99 climbs does not count the logbook table, and
-- one that adds 100 does.
do $$
declare
    v_p   uuid := public._t_person();
    v_got jsonb;
begin
    select public._t_save(public._t_running(v_p),
                          jsonb_agg(public._t_entry(n, 'send', public._t_problem(),
                                                    '2015-01-01 15:00:00+00'::timestamptz + n * interval '1 day') order by n))
    into v_got from generate_series(1, 99) n;
    assert (v_got ->> 'added')::int = 99, 'FAIL: (S29d) the 99 climbs did not come in: ' || v_got::text;
    assert not public._t_counted(), 'FAIL: (S29d) a save that added 99 climbs counted the logbook table again';
    select public._t_save(public._t_running(v_p),
                          jsonb_agg(public._t_entry(n, 'send', public._t_problem(),
                                                    '2016-01-01 15:00:00+00'::timestamptz + n * interval '1 day') order by n))
    into v_got from generate_series(101, 200) n;
    assert (v_got ->> 'added')::int = 100, 'FAIL: (S29d) the 100 climbs did not come in: ' || v_got::text;
    assert public._t_counted(), 'FAIL: (S29d) a save that added 100 climbs did not count the logbook table again';
    raise notice 'PASS: (S29d) a save that adds 99 climbs does not count the logbook table again, and one that adds 100 does';
end $$;

-- (S29e) A count that fails does not fail the save: no rule depends on the count, so nothing
-- it does may cost a person their import. Made to fail here by an index on the logbook table
-- whose expression raises: it covers one row only, a bystander's, so nothing else that touches
-- the table meets it, and a count does (it reads every row of a table this small).
-- _t_count_breaks(row) makes every count fail from then on, _t_count_mends() ends that.
create function public._t_count_breaks(p_row uuid) returns void
    language plpgsql
as $f$
begin
    create function public._t_boom(uuid) returns int language plpgsql immutable as $b$ begin return 1; end $b$;
    execute format('create index _t_boom_idx on public.ascents ((public._t_boom(id))) where id = %L', p_row);
    create or replace function public._t_boom(uuid) returns int language plpgsql immutable
        as $b$ begin raise exception 'a count that fails, made for this test'; end $b$;
end $f$;

create function public._t_count_mends() returns void
    language plpgsql
as $f$
begin
    drop index public._t_boom_idx;
    drop function public._t_boom(uuid);
end $f$;

-- Whether a count of the logbook table fails right now, and with what.
create function public._t_count_now() returns text
    language plpgsql
as $f$
begin
    analyze public.ascents;
    return 'counted';
exception when others then
    return sqlerrm;
end $f$;

do $$
declare
    v_other uuid := public._t_person();
    v_p     uuid := public._t_person();
    v_row   uuid;
    v_got   jsonb;
begin
    v_got := public._t_save(public._t_running(v_other), jsonb_build_array(
        public._t_entry(1, 'send', public._t_problem(), '2014-06-01 15:00:00+00')));
    select a.id into strict v_row from public.ascents a where a.user_id = v_other;
    perform public._t_count_breaks(v_row);
    assert public._t_count_now() = 'a count that fails, made for this test',
        'FAIL: (S29e) a count of the logbook table does not fail here, so this block shows nothing: ' || public._t_count_now();

    select public._t_save(public._t_running(v_p),
                          jsonb_agg(public._t_entry(n, 'send', public._t_problem(),
                                                    '2015-01-01 15:00:00+00'::timestamptz + n * interval '1 day') order by n))
    into v_got from generate_series(1, 150) n;
    assert v_got = '{"result": "ok", "added": 150, "already_there": 0, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (S29e) with a count that fails, a save of 150 climbs did not go through: ' || coalesce(v_got::text, 'no answer');
    assert (select count(*) from public.ascents a where a.user_id = v_p and a.imported) = 150,
        'FAIL: (S29e) the 150 climbs are not in the logbook';
    perform public._t_count_mends();
    raise notice 'PASS: (S29e) where the count of the logbook table fails, a save of 150 climbs goes through all the same';
end $$;

alter table public.ascents reset (autovacuum_enabled);

-- ─────────────────────────────────────────────────────────────────────────────
-- (RL) The release of waiting climbs: public.logbook_import_release_waiting().
--
-- A climb on a problem the catalog does not have waits (S7). The release is what the scheduler
-- runs every 5 minutes. It looks at every waiting climb, and one whose problem the catalog has
-- by now leaves the waiting table and goes through the rules of a save, by the very routine
-- the save uses. Every block below runs the release as the scheduler does, as the owner of the
-- tables. What it writes to `ascents` goes through the three triggers on that table (the pin,
-- 0002's updated_at and 0012's nudge) and under 0002's unique index, as every save above did.
--
-- Every block starts from a database in which nobody but the import service has an account, so
-- that what a run answers is about the block's own people. Every climb is made up.

-- Every account but the import service's goes, and its rows with it.
create function public._t_fresh() returns void
    language plpgsql
as $f$
begin
    delete from auth.users u where u.id <> public._t_svc();
    delete from realtime.messages;
    delete from net._test_calls;
    assert (select count(*) from public.ascents) = 0 and (select count(*) from public.logbook_import_waiting) = 0
       and (select count(*) from public.logbook_import_jobs) = 0,
        'FAIL: rows outlived the accounts they belonged to';
end $f$;

-- The holds of a made-up problem: two holds in a column no board has, one column for every
-- number, so that every number has a fingerprint no other problem has. And that fingerprint.
create function public._t_holds(p_n int) returns jsonb
    language sql immutable
as $f$
    select jsonb_build_array(jsonb_build_object('c', p_n, 'r', 1, 't', 'start'),
                             jsonb_build_object('c', p_n, 'r', 18, 't', 'end'))
$f$;

create function public._t_key(p_n int) returns text
    language sql
as $f$ select public.catalog_hold_key(public._t_holds(p_n)) $f$;

-- A problem in the catalog under an id the block chooses. Board 7 at 40 degrees, no holds, no
-- method, no repeats and not deleted, unless p_more says otherwise.
create function public._t_catalog(p_id text, p_more jsonb default '{}') returns void
    language sql
as $f$
    insert into public.catalog_problems (source_catalog_id, layout_id, angle, name, grade, method, repeats, holds, deleted)
    values (p_id,
            coalesce((p_more ->> 'layout_id')::int, 7), coalesce((p_more ->> 'angle')::int, 40),
            coalesce(p_more ->> 'name', 'Catalog name of ' || p_id), coalesce(p_more ->> 'grade', '6B+'),
            p_more ->> 'method', coalesce((p_more ->> 'repeats')::int, 0),
            coalesce(p_more -> 'holds', '[]'::jsonb), coalesce((p_more ->> 'deleted')::boolean, false))
$f$;

-- Climbs that are meant to wait, handed over by the import service in a save of their own.
create function public._t_park(p_person uuid, p_rows jsonb) returns void
    language plpgsql
as $f$
declare v jsonb;
begin
    v := public._t_save(public._t_running(p_person), p_rows);
    assert v ->> 'result' = 'ok' and (v ->> 'waiting')::int = jsonb_array_length(p_rows),
        'FAIL: the climbs a block meant to park do not all wait: ' || v::text;
    perform public._t_topics();
end $f$;

-- One run of the release, as the scheduler makes it: the function, called by the owner of the
-- tables. (RL14) runs the scheduled command itself.
create function public._t_tick() returns jsonb
    language sql
as $f$ select public.logbook_import_release_waiting() $f$;

-- The one nudge a person's own screen gets: 0024's, on the private topic that carries their id.
create function public._t_import_nudge(p_person uuid) returns jsonb
    language sql
as $f$
    select jsonb_build_object('topic', 'logbook-import:' || p_person::text, 'event', 'import-changed',
                              'payload', '{}'::jsonb, 'private', true, 'extension', 'broadcast')
$f$;

-- The answer of a run that found nothing to do.
create function public._t_nothing() returns jsonb
    language sql immutable
as $f$ select '{"people": 0, "released": 0, "added": 0, "busy": 0, "failed": 0, "put_off": 0}'::jsonb $f$;

-- (RL0) What is there.
--   • The release: ONE function of that name, with no argument, to jsonb. It is NOT SECURITY
--     DEFINER: the scheduler runs it as the role that owns the tables, and it needs no more
--     than that role has. No API role may execute it: not anon, not a signed-in account, and
--     not the service role (the between-runs file handed that role EXECUTE, as a hosted
--     project does for every new function, and the second application took it away).
--   • The routine the save and the release share, logbook_import_bring_in(): ONE function,
--     which runs as whoever calls it, closed to every client role.
--   • The view that says which waiting climbs have their problem in the catalog now,
--     logbook_import_releasable: it reads with the rights of whoever asks, and no client role
--     holds anything on it.
--   The routine, the function that makes its list (S0b) and the view are closed to the service
--   role as well, like the release. The between-runs file handed that role all four, as a
--   hosted project does, and the second application took them away. Checked in the catalog,
--   and by trying each of the four as that role.
-- And should EXECUTE ever be granted by mistake, neither function gives a client anything: the
-- call runs with the client's own rights and is refused at the waiting table. Tried by a
-- signed-in person, with the release and with the routine (for which the person makes a list of
-- their own, naming ANOTHER person and that person's waiting climb).
do $$
declare
    v_p      uuid;
    v_q      uuid;
    v_theirs uuid;
    v_role   text;
    v_what   text;
    v_got    text;
    v_before jsonb;
begin
    perform public._t_fresh();
    assert to_regprocedure('public.logbook_import_release_waiting()') is not null,
        'FAIL: (RL0) there is no public.logbook_import_release_waiting()';
    assert to_regprocedure('public.logbook_import_bring_in(uuid)') is not null,
        'FAIL: (RL0) there is no public.logbook_import_bring_in(uuid)';
    assert (select count(*) from pg_proc p
            where p.pronamespace = 'public'::regnamespace
              and p.proname in ('logbook_import_release_waiting', 'logbook_import_bring_in')) = 2,
        'FAIL: (RL0) the release or the routine behind it is there a second time, under another list of arguments';
    assert (select p.prorettype = 'jsonb'::regtype and p.provolatile = 'v' and not p.prosecdef
                   and p.proconfig = array['search_path=""']
            from pg_proc p where p.oid = 'public.logbook_import_release_waiting()'::regprocedure),
        'FAIL: (RL0) the release is not a volatile function to jsonb that runs as whoever calls it, with an empty search_path';
    assert (select pg_get_function_arguments(p.oid) = 'p_user uuid, OUT added integer, OUT boards integer[]'
                   and p.provolatile = 'v' and not p.prosecdef and p.proconfig = array['search_path=""']
            from pg_proc p where p.oid = 'public.logbook_import_bring_in(uuid)'::regprocedure),
        'FAIL: (RL0) logbook_import_bring_in is not a function of a person to (added, boards) that runs as whoever calls it, with an empty search_path';
    assert (select c.relkind = 'v' and coalesce(c.reloptions, '{}') @> array['security_invoker=true']
            from pg_class c where c.oid = to_regclass('public.logbook_import_releasable')),
        'FAIL: (RL0) logbook_import_releasable is not a view that reads with the rights of whoever asks (security_invoker)';
    -- The person's lock is tried through 0024's helper. Its key is written in 0024's two lock
    -- helpers and nowhere else, so that a copy of it here cannot come apart from them.
    assert (select array_agg(p.proname::text order by p.proname::text collate "C")
            from pg_proc p
            where p.pronamespace = 'public'::regnamespace and p.proname !~ '^_t_'
              and position('logbook_import:person:' in p.prosrc) > 0)
           = array['logbook_import_lock_person', 'logbook_import_try_lock_person'],
        'FAIL: (RL0) the key of the person''s lock is written somewhere else than in 0024''s two lock helpers';
    assert (select p.prosrc ~ 'if not public\.logbook_import_try_lock_person\(v_person\) then'
            from pg_proc p where p.oid = 'public.logbook_import_release_waiting()'::regprocedure),
        'FAIL: (RL0) the release does not try the person''s lock through 0024''s helper';

    foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
        assert not has_function_privilege(v_role, 'public.logbook_import_release_waiting()', 'execute'),
            format('FAIL: (RL0) %s may execute the release', v_role);
        assert not has_function_privilege(v_role, 'public.logbook_import_bring_in(uuid)', 'execute'),
            format('FAIL: (RL0) %s may execute logbook_import_bring_in', v_role);
        assert not has_function_privilege(v_role, 'public.logbook_import_new_list()', 'execute'),
            format('FAIL: (RL0) %s may execute logbook_import_new_list', v_role);
        assert not has_table_privilege(v_role, 'public.logbook_import_releasable', 'select'),
            format('FAIL: (RL0) %s may read logbook_import_releasable', v_role);
    end loop;
    assert not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                       where p.oid in ('public.logbook_import_release_waiting()'::regprocedure,
                                       'public.logbook_import_bring_in(uuid)'::regprocedure,
                                       'public.logbook_import_new_list()'::regprocedure)
                         and a.grantee in (0, 'anon'::regrole, 'authenticated'::regrole, 'service_role'::regrole))
       and not exists (select 1 from pg_class c, aclexplode(c.relacl) a
                       where c.oid = 'public.logbook_import_releasable'::regclass
                         and a.grantee in (0, 'anon'::regrole, 'authenticated'::regrole, 'service_role'::regrole)),
        'FAIL: (RL0) PUBLIC or an API role holds EXECUTE on the release, on the routine behind it or on the function that makes its list, or holds something on the view';

    -- Refused at the grant: the release, the routine and the view, for a signed-in person and
    -- for anon.
    v_p := public._t_person();
    v_q := public._t_person();
    perform public._t_park(v_q, jsonb_build_array(public._t_entry(1, 'send', 'rl0-problem', '2026-10-10 15:00:00+00')));
    perform public._t_catalog('rl0-problem');
    v_theirs := public._t_entry_id(v_q, 1);
    v_before := public._t_all();
    foreach v_what in array array['select public.logbook_import_release_waiting()::text',
                                  format('select added::text from public.logbook_import_bring_in(%L)', v_q),
                                  'select public.logbook_import_new_list()::text',
                                  'select count(*)::text from public.logbook_import_releasable'] loop
        v_got := public._t_try(v_p, v_what);
        assert v_got like '42501: permission denied for %',
            format('FAIL: (RL0) a signed-in person was not refused at the grant (%s): %s', v_what, v_got);
        foreach v_role in array array['anon', 'service_role'] loop
            execute format('set local role %I', v_role);
            begin
                execute v_what into v_got;
                raise exception 'FAIL: (RL0) % was not refused at the grant (%): %', v_role, v_what, v_got;
            exception when insufficient_privilege then
                get stacked diagnostics v_got = message_text;
            end;
            reset role;
            assert v_got ~ '^permission denied for (function logbook_import_(release_waiting|bring_in|new_list)|view logbook_import_releasable)$',
                format('FAIL: (RL0) %s was refused by something other than the grant (%s): %s', v_role, v_what, v_got);
        end loop;
    end loop;

    -- The mistaken grant. The release then runs as the person, and is refused where it first
    -- reads a waiting climb.
    grant execute on function public.logbook_import_release_waiting() to authenticated;
    grant execute on function public.logbook_import_bring_in(uuid) to authenticated;
    grant select on public.logbook_import_releasable to authenticated;
    v_got := public._t_try(v_p, 'select public.logbook_import_release_waiting()::text');
    assert v_got = '42501: permission denied for table logbook_import_waiting',
        'FAIL: (RL0) with EXECUTE and the view granted by mistake, the release run by a signed-in person was not refused at the waiting table: ' || v_got;
    -- The routine: the person makes the list themselves, in their own session, and names the
    -- other person and that person's waiting climb. (The list of the save that parked the
    -- climb is still there in this one transaction, and goes first.)
    drop table if exists pg_temp._logbook_import_climbs;
    perform set_config('test.uid', v_p::text, true);
    set local role authenticated;
    create temp table _logbook_import_climbs on commit drop as
    select 1::bigint as entry_id, 'send'::text as kind, 'rl0-problem'::text as source_catalog_id, 7 as layout_id, 40 as angle,
           null::text as hold_key, 'x'::text as name, ''::text as voted_grade, '2026-10-10 15:00:00+00'::timestamptz as date,
           1 as tries, 0 as stars, ''::text as comment, null::timestamptz as day_start, null::text as foot_rule,
           true as in_catalog, 'x'::text as catalog_name, '6A'::text as catalog_grade, 7 as board,
           v_theirs as entry_uuid, null::date as utc_day, null::timestamptz as day_from,
           false as held, null::int as row_tries, false as there;
    reset role;
    v_got := public._t_try(v_p, format('select added::text from public.logbook_import_bring_in(%L)', v_q));
    assert v_got = '42501: permission denied for table logbook_import_waiting',
        'FAIL: (RL0) with EXECUTE granted by mistake, the routine run by a signed-in person against another person was not refused at the waiting table: ' || v_got;
    drop table pg_temp._logbook_import_climbs;
    perform set_config('test.uid', '', true);
    revoke execute on function public.logbook_import_release_waiting() from authenticated;
    revoke execute on function public.logbook_import_bring_in(uuid) from authenticated;
    revoke select on public.logbook_import_releasable from authenticated;

    assert public._t_all() = v_before,
        'FAIL: (RL0) a call that was refused wrote something';
    assert not has_function_privilege('authenticated', 'public.logbook_import_release_waiting()', 'execute')
       and not has_function_privilege('authenticated', 'public.logbook_import_bring_in(uuid)', 'execute')
       and not has_table_privilege('authenticated', 'public.logbook_import_releasable', 'select'),
        'FAIL: (RL0) the test left its grants behind';
    raise notice 'PASS: (RL0) NAMED SAFETY PROPERTY (the release''s part of it): no account can read or change another''s climbs or waiting climbs through the release. One release function, run as the owner of the tables and executable by no API role, the service role included; the routine behind it, the function that makes its list and the view of what can be released are closed to every client role and to the service role, in the catalog and by trying; and with every one of those rights granted by mistake a signed-in person is still refused at the waiting table, and nothing is written';
end $$;

-- (RL1) A waiting send whose problem arrives. The climb came with a catalog id the catalog did
-- not have. As long as the catalog lacks the problem a run of the release changes nothing at
-- all. When the problem is added, the next run brings the climb in: a marked logbook row under
-- the climb's OLD id (the id it waited under is the id of its send, so that a later import
-- knows it), with the catalog's name, grade and board, and the climb's own date, tries, stars,
-- comment and grade vote. Its waiting row is gone. The row went through the triggers on
-- `ascents`: the mark is on it, and 0002's trigger stamped it. The person reads it as their
-- own; nobody else does. A further run changes nothing.
do $$
declare
    v_p      uuid;
    v_other  uuid;
    v_id     uuid;
    v_before jsonb;
    v_got    jsonb;
    a        public.ascents;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    v_other := public._t_person();
    v_id := public._t_entry_id(v_p, 1);
    perform public._t_park(v_p, jsonb_build_array(public._t_entry(1, 'send', 'rl1-problem', '2026-10-10 15:00:00+00', 3,
        '{"stars": 4, "comment": "kept while it waited", "voted_grade": "7A", "day_start": "2026-10-09T22:00:00+00:00"}')));
    assert exists (select 1 from public.logbook_import_waiting w where w.id = v_id and w.user_id = v_p),
        'FAIL: (RL1) the climb does not wait under the id of its entry';

    v_before := public._t_all();
    v_got := public._t_tick();
    assert v_got = public._t_nothing(),
        'FAIL: (RL1) while the catalog lacks the problem, a run of the release did not answer that it found nothing: ' || v_got::text;
    assert public._t_all() = v_before,
        'FAIL: (RL1) while the catalog lacks the problem, a run of the release wrote something or sent a broadcast';

    perform public._t_catalog('rl1-problem', '{"name": "The catalog''s own name", "grade": "6C+", "layout_id": 5}');
    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 1, "added": 1, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL1) with the problem in the catalog, a run of the release did not answer one climb released and added, for one person: ' || v_got::text;
    assert (select count(*) from public.ascents x where x.user_id = v_p) = 1,
        'FAIL: (RL1) the person does not have exactly one climb after the release';
    select x.* into a from public.ascents x where x.user_id = v_p;
    assert a.id = v_id,
        'FAIL: (RL1) the released send is not under the id it waited under';
    assert a.imported and a.sent and not a.deleted,
        'FAIL: (RL1) the released send is not a marked, live send';
    assert a.source_catalog_id = 'rl1-problem' and a.problem_name = 'The catalog''s own name'
       and a.problem_grade = '6C+' and a.board_layout_id = 5,
        format('FAIL: (RL1) the released send does not carry the catalog''s id, name, grade and board: %s, %s, board %s',
               a.problem_name, a.problem_grade, a.board_layout_id);
    assert a.date = '2026-10-10 15:00:00+00'::timestamptz and a.tries = 3 and a.stars = 4
       and a.comment = 'kept while it waited' and a.voted_grade = '7A',
        'FAIL: (RL1) the released send does not carry the climb''s own date, tries, stars, comment and grade vote: ' || to_jsonb(a)::text;
    assert a.user_problem_id is null and a.updated_at = now(),
        'FAIL: (RL1) the released send names a problem of the person''s own, or 0002''s trigger did not stamp it';
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RL1) the climb is in the logbook and still waits';
    assert public._t_as(v_p, 'select 1 from public.ascents where imported') = 1
       and public._t_as(v_other, 'select 1 from public.ascents') = 0,
        'FAIL: (RL1) the person does not read the released climb as their own, or another account reads it';

    perform public._t_topics();
    v_before := public._t_all();
    v_got := public._t_tick();
    assert v_got = public._t_nothing() and public._t_all() = v_before,
        'FAIL: (RL1) a further run of the release, with nothing left to release, wrote something: ' || v_got::text;
    raise notice 'PASS: (RL1) a waiting send whose catalog id is added to the catalog is released at the next run: a marked row under its old id with the catalog''s name, grade and board and the climb''s own date, tries, stars, comment and grade vote, and its waiting row is gone; before the problem is there, and after the release, a run writes nothing';
end $$;

-- (RL2) A released tries row. A tries row has a random id in the logbook (S10), also when its
-- climb waited: it does NOT keep the id it waited under. Two people with the same entry on the
-- same problem and day each get a row of their own. The row carries the mark, and the
-- catalog's grade as its grade vote. And it is found again by what it is: the person deletes
-- it, imports again, and it stays deleted. Nothing is written and no new row comes in.
do $$
declare
    v_p      uuid;
    v_q      uuid;
    v_rows   jsonb := jsonb_build_array(public._t_entry(2, 'tries', 'rl2-problem', '2026-10-10 15:00:00+00', 4,
                                                        '{"stars": 2, "comment": "close"}'));
    v_row    uuid;
    v_before jsonb;
    v_got    jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    v_q := public._t_person();
    perform public._t_park(v_p, v_rows);
    perform public._t_park(v_q, v_rows);
    perform public._t_catalog('rl2-problem', '{"grade": "7A+"}');

    v_got := public._t_tick();
    assert v_got = '{"people": 2, "released": 2, "added": 2, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL2) two people''s waiting tries entries were not both released and added: ' || v_got::text;
    assert public._t_on(v_p, 'rl2-problem') = '[{"sent": false, "tries": 4, "imported": true, "deleted": false}]'::jsonb
       and public._t_on(v_q, 'rl2-problem') = '[{"sent": false, "tries": 4, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL2) each of the two people does not have one marked tries row of 4: ' || public._t_on(v_p, 'rl2-problem')::text;
    select a.id into v_row from public.ascents a where a.user_id = v_p;
    assert v_row <> public._t_entry_id(v_p, 2)
       and not exists (select 1 from public.ascents a
                       where a.id in (public._t_entry_id(v_p, 2), public._t_entry_id(v_q, 2))),
        'FAIL: (RL2) a released tries row kept the id it waited under';
    assert v_row::text ~ '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
       and (select count(distinct a.id) from public.ascents a where a.user_id in (v_p, v_q)) = 2,
        'FAIL: (RL2) a released tries row does not have a random id of its own';
    assert (select a.problem_grade = '7A+' and a.voted_grade = '7A+' and a.stars = 2 and a.comment = 'close'
                   and a.date = '2026-10-10 15:00:00+00'::timestamptz and a.board_layout_id = 7
            from public.ascents a where a.id = v_row),
        'FAIL: (RL2) the released tries row does not carry the catalog''s grade (as its grade vote too) and the climb''s date, stars and comment';
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id in (v_p, v_q)),
        'FAIL: (RL2) a released tries entry still waits';

    -- The person deletes the row, and imports again.
    assert public._t_as(v_p, format('update public.ascents set deleted = true where id = %L', v_row)) = 1,
        'FAIL: (RL2) the person could not delete the released tries row';
    v_before := public._t_all() -> 'ascents';
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 1, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (RL2) an import after the person deleted the released tries row did not count its entry as already there: ' || v_got::text;
    assert public._t_all() -> 'ascents' = v_before
       and public._t_on(v_p, 'rl2-problem') = '[{"sent": false, "tries": 4, "imported": true, "deleted": true}]'::jsonb,
        'FAIL: (RL2) the released tries row the person deleted did not stay deleted, or a row was written: ' || public._t_on(v_p, 'rl2-problem')::text;
    perform public._t_topics();
    assert public._t_tick() = public._t_nothing(),
        'FAIL: (RL2) a run of the release afterwards found something to do';
    raise notice 'PASS: (RL2) a released tries row has a random id that is not the id it waited under, one for each of two people with the same entry; after the person deletes it and imports again it stays deleted and nothing is written';
end $$;

-- (RL3) No shortcut. The release looks at every waiting climb on every run, whether or not the
-- catalog has changed. A climb can be parked while its problem is ALREADY in the catalog: the
-- import service did not know the problem, the save finds a problem by its catalog id alone,
-- and so the climb waits with a fingerprint that a catalog problem has had all along. Here the
-- problem has been in the catalog, unchanged, for a day when the climb is parked, and nothing
-- in the catalog changes after that. The next run releases the climb all the same.
do $$
declare
    v_p   uuid;
    v_got jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_catalog('rl3-problem', jsonb_build_object('holds', public._t_holds(103), 'name', 'There all along'));
    -- (0006's trigger stamps every write to the catalog with the present moment, so it is
    -- switched off for the one statement that makes the problem a day old.)
    alter table public.catalog_problems disable trigger catalog_problems_set_updated_at;
    update public.catalog_problems set updated_at = now() - interval '1 day' where source_catalog_id = 'rl3-problem';
    alter table public.catalog_problems enable trigger catalog_problems_set_updated_at;
    perform public._t_park(v_p, jsonb_build_array(public._t_entry(3, 'send', null, '2026-10-10 15:00:00+00', 2,
        jsonb_build_object('hold_key', public._t_key(103)))));
    assert (select w.source_catalog_id is null and w.hold_key = public._t_key(103)
            from public.logbook_import_waiting w where w.id = public._t_entry_id(v_p, 3))
       and (select c.updated_at < (select w.created_at from public.logbook_import_waiting w where w.id = public._t_entry_id(v_p, 3))
            from public.catalog_problems c where c.source_catalog_id = 'rl3-problem'),
        'FAIL: (RL3) the climb does not wait under its fingerprint alone, for a problem that was in the catalog before it was parked';

    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 1, "added": 1, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL3) a climb parked while its problem was already in the catalog was not released at the next run: ' || v_got::text;
    assert (select a.source_catalog_id = 'rl3-problem' and a.problem_name = 'There all along' and a.sent and a.imported
                   and not a.deleted and a.tries = 2
            from public.ascents a where a.id = public._t_entry_id(v_p, 3) and a.user_id = v_p)
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RL3) the climb is not in the logbook on the problem its fingerprint names, under its own id, and gone from the waiting table';
    raise notice 'PASS: (RL3) a climb parked while its problem was already in the catalog, found by its fingerprint with no change to the catalog since, is released at the next run';
end $$;

-- (RL4) Several problems with the same holds. On one board at one angle the catalog can hold
-- more than one live problem with the fingerprint a waiting climb carries. The climb goes to
-- ONE of them, chosen in this order: the problem whose name is the climb's (spaces at the ends
-- and upper and lower case aside); then the problem whose method fits the climb's foot rule;
-- then the one with the most repeats; then the higher id. Six problems share one fingerprint:
--     id        name   method                 repeats
--     rl4-twin  Twin   (none)                       1
--     rl4-big   Big    (none)                     500
--     rl4-foot  Foot   Footless                    60
--     rl4-kick  Kick   Footless + kickboard       900
--     rl4-nk-a  Third  No kickboard                50
--     rl4-nk-b  Third  No kickboard                50
-- and two share another (rl4-plain: Footless, 1 repeat; rl4-none: no method, 100 repeats).
-- Nine climbs wait, each with a name and a foot rule that single one problem out. The view
-- names that problem for each, and the release brings each climb in on it.
do $$
declare
    v_p    uuid;
    v_rows jsonb;
    v_got  jsonb;
    v_is   text;
    c      record;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_catalog(x.id, jsonb_build_object('holds', public._t_holds(x.holds), 'name', x.name,
                                                       'method', x.method, 'repeats', x.repeats))
    from (values ('rl4-twin',  104,  'Twin',  null,                   1),
                 ('rl4-big',   104,  'Big',   null,                   500),
                 ('rl4-foot',  104,  'Foot',  'Footless',             60),
                 ('rl4-kick',  104,  'Kick',  'Footless + kickboard', 900),
                 ('rl4-nk-a',  104,  'Third', 'No kickboard',         50),
                 ('rl4-nk-b',  104,  'Third', 'No kickboard',         50),
                 ('rl4-plain', 1041, 'Plain', 'Footless',             1),
                 ('rl4-none',  1041, 'None',  null,                   100)) as x(id, holds, name, method, repeats);

    create temp table _t_rl4 on commit drop as
    select * from (values
        (41, '  TWIN ', null,               104,  'rl4-twin',  'the problem with the climb''s name wins, spaces and case aside, over one with 900 repeats'),
        (42, 'Nobody',  null,               104,  'rl4-kick',  'with no problem of that name and no foot rule, the most repeats win'),
        (43, 'Nobody',  'No kickboard',     104,  'rl4-nk-b',  'the foot rule wins over repeats, and of two problems alike in everything the higher id'),
        (44, 'Nobody',  'Any marked holds', 104,  'rl4-big',   '"Any marked holds" is a problem with no method, over one with a method and more repeats; and of two, more repeats'),
        (45, 'Nobody',  'Footless',         104,  'rl4-kick',  '"Footless" fits both footless methods, and of the two the one with more repeats'),
        (46, 'Foot',    'No kickboard',     104,  'rl4-foot',  'the name wins over the foot rule'),
        (47, 'Nobody',  'Screw ons only',   104,  'rl4-kick',  'a foot rule the catalog has no method for decides nothing'),
        (48, 'Third',   'Footless',         104,  'rl4-nk-b',  'the name first: of the two Thirds, neither footless and alike in repeats, the higher id'),
        (49, 'Nobody',  'Footless',         1041, 'rl4-plain', 'the plain footless method fits "Footless", over a problem with 100 repeats')
    ) as t(entry, name, foot_rule, holds, expected, why);

    select jsonb_agg(public._t_entry(t.entry, 'send', null, '2026-10-01 15:00:00+00'::timestamptz + t.entry * interval '1 day', 1,
                                     jsonb_build_object('hold_key', public._t_key(t.holds), 'name', t.name, 'foot_rule', t.foot_rule))
                     order by t.entry)
    into v_rows from pg_temp._t_rl4 t;
    perform public._t_park(v_p, v_rows);

    for c in select * from pg_temp._t_rl4 order by entry loop
        select r.catalog_id into v_is from public.logbook_import_releasable r where r.id = public._t_entry_id(v_p, c.entry);
        assert v_is = c.expected,
            format('FAIL: (RL4) a climb named %L with the foot rule %L was matched to %s, not to %s: %s',
                   c.name, coalesce(c.foot_rule, '<none>'), coalesce(v_is, '<nothing>'), c.expected, c.why);
    end loop;
    assert (select count(*) from public.logbook_import_releasable r where r.user_id = v_p) = 9,
        'FAIL: (RL4) the view does not have exactly one row for each of the nine waiting climbs';

    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 9, "added": 9, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL4) the nine climbs were not all released and added: ' || v_got::text;
    for c in select * from pg_temp._t_rl4 order by entry loop
        select a.source_catalog_id into v_is from public.ascents a where a.id = public._t_entry_id(v_p, c.entry) and a.user_id = v_p;
        assert v_is = c.expected,
            format('FAIL: (RL4) a climb named %L with the foot rule %L came in on %s, not on %s: %s',
                   c.name, coalesce(c.foot_rule, '<none>'), coalesce(v_is, '<nothing>'), c.expected, c.why);
    end loop;
    assert (select count(*) from public.ascents a where a.user_id = v_p) = 9
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RL4) the person does not have exactly the nine climbs, or one still waits';
    raise notice 'PASS: (RL4) of several live problems with a waiting climb''s fingerprint the release takes the one with the climb''s name (trimmed, any case), then the one whose method fits the climb''s foot rule, then the one with the most repeats, then the higher id: nine climbs, each on the one problem these rules name';
end $$;

-- (RL5) By fingerprint, within the board and the angle. A climb with no catalog id is released
-- when a problem with its fingerprint is added on ITS board at ITS angle. The same holds at
-- another angle are another problem, and so are the same holds on another board. Three climbs
-- wait with one fingerprint: on board 7 at 40, on board 7 at 25, on board 5 at 40. A problem
-- with those holds is added on board 7 at 40: only the first climb is released, and the other
-- two wait exactly as before. Then one is added on board 7 at 25: the second follows.
-- And the catalog id comes FIRST. Two more climbs wait on board 7 at 40 with that fingerprint
-- and with a catalog id as well. The catalog has the one id, on a problem with other holds:
-- that climb goes to the problem its id names, not to the one its fingerprint finds. It lacks
-- the other id: that climb waits for its id. The problem that has its fingerprint is not taken
-- for it ((RL5b) follows such a climb to its end).
do $$
declare
    v_p      uuid;
    v_before jsonb;
    v_got    jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_park(v_p, jsonb_build_array(
        public._t_entry(51, 'send', null, '2026-10-10 15:00:00+00', 1, jsonb_build_object('hold_key', public._t_key(105))),
        public._t_entry(52, 'send', null, '2026-10-11 15:00:00+00', 1, jsonb_build_object('hold_key', public._t_key(105), 'angle', 25)),
        public._t_entry(53, 'send', null, '2026-10-12 15:00:00+00', 1, jsonb_build_object('hold_key', public._t_key(105), 'layout_id', 5)),
        public._t_entry(54, 'send', 'rl5-by-id', '2026-10-13 15:00:00+00', 1, jsonb_build_object('hold_key', public._t_key(105))),
        public._t_entry(55, 'send', 'rl5-id-not-there', '2026-10-14 15:00:00+00', 1, jsonb_build_object('hold_key', public._t_key(105)))));

    perform public._t_catalog('rl5-at-40', jsonb_build_object('holds', public._t_holds(105)));
    perform public._t_catalog('rl5-by-id', jsonb_build_object('holds', public._t_holds(1051)));
    select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id) into v_before
    from public.logbook_import_waiting w
    where w.id in (public._t_entry_id(v_p, 52), public._t_entry_id(v_p, 53), public._t_entry_id(v_p, 55));
    assert not exists (select 1 from public.logbook_import_releasable r where r.id = public._t_entry_id(v_p, 55)),
        'FAIL: (RL5) a climb whose catalog id the catalog lacks is matched to the problem that has its fingerprint: it has to wait for its id';
    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 2, "added": 2, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL5) with the problem added on board 7 at 40, not exactly two climbs were released (the one that waits there with its fingerprint and no catalog id, and the one whose catalog id the catalog has): ' || v_got::text;
    assert (select a.source_catalog_id = 'rl5-at-40' from public.ascents a where a.id = public._t_entry_id(v_p, 51)),
        'FAIL: (RL5) the climb on board 7 at 40 did not come in on the new problem';
    assert (select a.source_catalog_id = 'rl5-by-id' from public.ascents a where a.id = public._t_entry_id(v_p, 54)),
        'FAIL: (RL5) a climb whose catalog id the catalog has was matched by its fingerprint instead: the id comes first';
    assert not exists (select 1 from public.ascents a where a.id = public._t_entry_id(v_p, 55)),
        'FAIL: (RL5) a climb whose catalog id the catalog lacks came in on the problem that has its fingerprint';
    assert (select count(*) from public.ascents a where a.user_id = v_p) = 2,
        'FAIL: (RL5) the person does not have exactly the two climbs';
    assert (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id)
            from public.logbook_import_waiting w where w.user_id = v_p) = v_before,
        'FAIL: (RL5) a climb with the same fingerprint at another angle or on another board, or one that names another problem by its catalog id, was released or written';

    perform public._t_catalog('rl5-at-25', jsonb_build_object('holds', public._t_holds(105), 'angle', 25));
    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 1, "added": 1, "busy": 0, "failed": 0, "put_off": 0}'::jsonb
       and (select a.source_catalog_id = 'rl5-at-25' from public.ascents a where a.id = public._t_entry_id(v_p, 52))
       and (select array_agg(w.id order by w.id) from public.logbook_import_waiting w where w.user_id = v_p)
           = (select array_agg(x.id order by x.id) from unnest(array[public._t_entry_id(v_p, 53), public._t_entry_id(v_p, 55)]) as x(id)),
        'FAIL: (RL5) with the problem added at 25 as well, the climb at 25 did not follow, or the climb on board 5 or the climb that waits for its catalog id did not go on waiting: ' || v_got::text;
    raise notice 'PASS: (RL5) a waiting climb with no catalog id is released when a problem with its fingerprint is added on its board at its angle; the same fingerprint at another angle or on another board releases nothing; a catalog id the catalog has comes before the fingerprint, and a climb whose catalog id the catalog lacks waits for that id, whatever its fingerprint finds';
end $$;

-- (RL5b) A climb that carries a catalog id waits for THAT id. The catalog can hold a problem
-- with the very holds of a problem it does not have yet (a twin: the same holds, another
-- problem). A climb that names the missing problem by its catalog id is not released onto the
-- twin. Released there, a send would stay on the twin for good, because it is known by its
-- id wherever it sits, and a tries entry would come in a second time on its own problem at
-- the next import, because a save finds a problem by its catalog id alone.
-- The person has two rows on the twin: a send logged by hand, and a tries row an import made.
-- Two climbs name the missing problem, on those same two days.
--   (a) The id is not in the catalog. The view has no row for either climb, a run releases
--       nothing and writes nothing: the climbs wait exactly as before, and the two rows on the
--       twin are untouched (released onto the twin, the send would be passed over for the send
--       by hand, and the tries entry would raise the twin's tries row).
--   (b) The id arrives. The next run brings both in on THAT problem: the send under its id,
--       the tries entry as a row of its own. The rows on the twin are still untouched.
--   (c) An import of the same entries afterwards adds nothing and writes nothing: the day has
--       ONE tries row on the problem, and the twin has its own.
-- The fingerprint still decides for the two kinds of climb it is for:
--   (d) a climb whose catalog id the catalog HAS, marked deleted: it is released onto a live
--       problem with its fingerprint as soon as there is one (a send and a tries entry);
--   (e) a climb that waits with an empty text where the catalog id would be, which is no id.
do $$
declare
    v_p      uuid;
    v_q      uuid;
    v_r      uuid;
    v_rows   jsonb;
    v_before jsonb;
    v_twin   jsonb;
    v_got    jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_catalog('rl5b-twin', jsonb_build_object('holds', public._t_holds(1055), 'name', 'The twin'));
    perform public._t_hand(v_p, 'rl5b-twin', '2026-10-10 15:05:00+00', true, 2);
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(3, 'tries', 'rl5b-twin', '2026-10-11 15:00:00+00', 2)));
    assert v_got ->> 'added' = '1', 'FAIL: (RL5b) the tries entry on the twin was not imported: ' || v_got::text;
    v_rows := jsonb_build_array(
        public._t_entry(1, 'send',  'rl5b-real', '2026-10-10 15:00:00+00', 3, jsonb_build_object('hold_key', public._t_key(1055))),
        public._t_entry(2, 'tries', 'rl5b-real', '2026-10-11 16:00:00+00', 4, jsonb_build_object('hold_key', public._t_key(1055))));
    perform public._t_park(v_p, v_rows);
    assert (select count(*) from public.logbook_import_waiting w
            where w.user_id = v_p and w.source_catalog_id = 'rl5b-real' and w.hold_key = public._t_key(1055)) = 2
       and (select public.catalog_hold_key(c.holds) = public._t_key(1055) and not c.deleted
            from public.catalog_problems c where c.source_catalog_id = 'rl5b-twin'),
        'FAIL: (RL5b) the two climbs do not wait under their catalog id with the fingerprint of a live problem: the block is built on that';

    -- (a) The catalog lacks the id.
    assert not exists (select 1 from public.logbook_import_releasable r where r.user_id = v_p),
        'FAIL: (RL5b) a climb that names a problem the catalog lacks by its catalog id is matched to ANOTHER problem, one with the same holds';
    v_before := public._t_all();
    v_got := public._t_tick();
    assert v_got = public._t_nothing(),
        'FAIL: (RL5b) a run released a climb whose catalog id the catalog lacks, onto another problem with the same holds: ' || v_got::text;
    assert public._t_all() = v_before,
        'FAIL: (RL5b) a run with the catalog id still missing wrote something: the two climbs do not wait exactly as before, or a row on the other problem was written';

    -- (b) The id arrives, on a problem with the same holds as the twin.
    perform public._t_catalog('rl5b-real', jsonb_build_object('holds', public._t_holds(1055), 'name', 'The one they climbed', 'grade', '7A'));
    select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) order by a.id) into v_twin
    from public.ascents a where a.user_id = v_p and a.source_catalog_id = 'rl5b-twin';
    assert jsonb_array_length(v_twin) = 2, 'FAIL: (RL5b) the person does not have the two rows on the twin this block compares';
    assert (select array_agg(r.catalog_id order by r.id) from public.logbook_import_releasable r where r.user_id = v_p)
           = array['rl5b-real', 'rl5b-real'],
        'FAIL: (RL5b) with their catalog id in the catalog, the two climbs are not each matched to that problem';
    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 2, "added": 2, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL5b) when their catalog id arrived, the two climbs were not released and added: ' || v_got::text;
    assert (select a.source_catalog_id = 'rl5b-real' and a.problem_name = 'The one they climbed' and a.problem_grade = '7A'
                   and a.sent and a.imported and not a.deleted and a.tries = 3
            from public.ascents a where a.id = public._t_entry_id(v_p, 1) and a.user_id = v_p),
        'FAIL: (RL5b) the send did not come in under its id on the problem its catalog id names';
    assert public._t_on(v_p, 'rl5b-real') = '[{"sent": true, "tries": 3, "imported": true, "deleted": false},
                                              {"sent": false, "tries": 4, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL5b) the problem the catalog id names does not hold the send and the tries row of 4: ' || public._t_on(v_p, 'rl5b-real')::text;
    assert (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) order by a.id)
            from public.ascents a where a.user_id = v_p and a.source_catalog_id = 'rl5b-twin') = v_twin,
        'FAIL: (RL5b) the release wrote a row on the other problem with the same holds';
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RL5b) a climb still waits';

    -- (c) The next import carries the same entries.
    perform public._t_topics();
    v_before := public._t_all() -> 'ascents';
    v_got := public._t_save(public._t_running(v_p), v_rows || jsonb_build_array(
        public._t_entry(3, 'tries', 'rl5b-twin', '2026-10-11 15:00:00+00', 2)));
    assert v_got = '{"result": "ok", "added": 0, "already_there": 3, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (RL5b) an import of the same entries afterwards did not count all three as already there: ' || v_got::text;
    assert public._t_all() -> 'ascents' = v_before,
        'FAIL: (RL5b) an import of the same entries afterwards wrote a climb';
    assert (select count(*) from public.ascents a
            where a.user_id = v_p and a.source_catalog_id = 'rl5b-real' and not a.sent and not a.deleted) = 1
       and (select count(*) from public.ascents a
            where a.user_id = v_p and a.source_catalog_id = 'rl5b-twin' and not a.sent and not a.deleted) = 1,
        'FAIL: (RL5b) the day does not have ONE tries row on the problem, and one on the other problem with the same holds';

    -- (d) A catalog id that the catalog has, marked deleted; and (e) an empty text for the id.
    v_q := public._t_person();
    v_r := public._t_person();
    perform public._t_catalog('rl5b-retired', jsonb_build_object('holds', public._t_holds(1056), 'deleted', true));
    perform public._t_park(v_q, jsonb_build_array(
        public._t_entry(5, 'send',  'rl5b-retired', '2026-10-12 15:00:00+00', 2, jsonb_build_object('hold_key', public._t_key(1056))),
        public._t_entry(6, 'tries', 'rl5b-retired', '2026-10-13 15:00:00+00', 5, jsonb_build_object('hold_key', public._t_key(1056)))));
    perform public._t_park(v_r, jsonb_build_array(
        public._t_entry(7, 'send', null, '2026-10-14 15:00:00+00', 1, jsonb_build_object('hold_key', public._t_key(1056)))));
    update public.logbook_import_waiting set source_catalog_id = '' where id = public._t_entry_id(v_r, 7);
    perform public._t_topics();
    v_before := public._t_all();
    v_got := public._t_tick();
    assert v_got = public._t_nothing() and public._t_all() = v_before,
        'FAIL: (RL5b) a run released a climb while no live problem had its catalog id or its fingerprint: ' || v_got::text;
    perform public._t_catalog('rl5b-kept', jsonb_build_object('holds', public._t_holds(1056), 'name', 'The one the catalog kept'));
    assert (select array_agg(r.catalog_id order by r.id) from public.logbook_import_releasable r where r.user_id = v_q)
           = array['rl5b-kept', 'rl5b-kept'],
        'FAIL: (RL5b) a climb whose catalog id the catalog has marked deleted is not matched to a live problem with its fingerprint';
    assert (select array_agg(r.catalog_id) from public.logbook_import_releasable r where r.user_id = v_r) = array['rl5b-kept'],
        'FAIL: (RL5b) a climb that waits with an empty text for its catalog id is not matched by its fingerprint: an empty text is no id';
    v_got := public._t_tick();
    assert v_got = '{"people": 2, "released": 3, "added": 3, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL5b) the climbs that the fingerprint decides for were not released and added: ' || v_got::text;
    assert public._t_on(v_q, 'rl5b-kept') = '[{"sent": true, "tries": 2, "imported": true, "deleted": false},
                                              {"sent": false, "tries": 5, "imported": true, "deleted": false}]'::jsonb
       and (select a.source_catalog_id = 'rl5b-kept' from public.ascents a where a.id = public._t_entry_id(v_q, 5) and a.user_id = v_q)
       and not exists (select 1 from public.ascents a where a.user_id = v_q and a.source_catalog_id = 'rl5b-retired'),
        'FAIL: (RL5b) the climbs whose catalog id is marked deleted did not come in on the live problem with their fingerprint: '
        || public._t_on(v_q, 'rl5b-kept')::text;
    assert (select a.source_catalog_id = 'rl5b-kept' and a.sent and a.imported
            from public.ascents a where a.id = public._t_entry_id(v_r, 7) and a.user_id = v_r),
        'FAIL: (RL5b) the climb with an empty text for its catalog id did not come in on the problem with its fingerprint';
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id in (v_q, v_r)),
        'FAIL: (RL5b) a climb that the fingerprint decides for still waits';
    perform public._t_topics();
    raise notice 'PASS: (RL5b) a climb that names a problem the catalog lacks by its catalog id waits for that id: it has no row in the view and a run writes nothing, although a live problem has its very holds; when the id arrives the send and the tries entry come in on that problem, the rows on the other problem untouched, and an import of the same entries afterwards adds nothing (one tries row for the day). The fingerprint decides for a climb whose catalog id is marked deleted, and for one with an empty text for its id';
end $$;

-- (RL6) A climb that waits under a catalog id and with NO fingerprint (S7b) is found by that id
-- and by nothing else. Before the id is in the catalog it is matched to no problem, whatever
-- the catalog holds on its board at its angle: not a problem with no holds at all (whose
-- fingerprint is that of the empty list), not a problem whose holds cannot be read (which has
-- no fingerprint either). An empty text in the fingerprint's place is no fingerprint as well.
-- When the id appears, the climb is released on that problem, wherever the catalog has it: the
-- catalog's board is what counts.
do $$
declare
    v_p      uuid;
    v_id     uuid;
    v_before jsonb;
    v_got    jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    v_id := public._t_entry_id(v_p, 6);
    perform public._t_catalog('rl6-no-holds', '{"holds": []}');
    perform public._t_catalog('rl6-unreadable', '{"holds": {"c": 1, "r": 2, "t": "start"}}');
    assert (select public.catalog_hold_key(c.holds) is null from public.catalog_problems c where c.source_catalog_id = 'rl6-unreadable')
       and (select public.catalog_hold_key(c.holds) is not null from public.catalog_problems c where c.source_catalog_id = 'rl6-no-holds'),
        'FAIL: (RL6) the two catalog problems this block is built on do not have an empty-list fingerprint and no fingerprint';
    perform public._t_park(v_p, jsonb_build_array(public._t_entry(6, 'send', 'rl6-problem', '2026-10-10 15:00:00+00', 2,
                                                                  '{"hold_key": null}')));
    assert (select w.hold_key is null and w.source_catalog_id = 'rl6-problem' and w.layout_id = 7 and w.angle = 40
            from public.logbook_import_waiting w where w.id = v_id),
        'FAIL: (RL6) the climb does not wait under its catalog id with no fingerprint';

    v_before := public._t_all();
    v_got := public._t_tick();
    assert v_got = public._t_nothing() and public._t_all() = v_before,
        'FAIL: (RL6) a climb with a catalog id the catalog lacks and no fingerprint was matched by something else: ' || v_got::text;
    update public.logbook_import_waiting set hold_key = '' where id = v_id;
    v_before := public._t_all();
    v_got := public._t_tick();
    assert v_got = public._t_nothing() and public._t_all() = v_before
       and not exists (select 1 from public.logbook_import_releasable r where r.user_id = v_p),
        'FAIL: (RL6) a climb with an empty text for its fingerprint was matched to a problem: ' || v_got::text;
    update public.logbook_import_waiting set hold_key = null where id = v_id;

    perform public._t_catalog('rl6-problem', '{"layout_id": 5, "angle": 25, "name": "Found by its id"}');
    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 1, "added": 1, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL6) when its catalog id appeared, the climb was not released: ' || v_got::text;
    assert (select a.source_catalog_id = 'rl6-problem' and a.problem_name = 'Found by its id' and a.board_layout_id = 5
                   and a.sent and a.imported and a.tries = 2
            from public.ascents a where a.id = v_id and a.user_id = v_p)
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RL6) the climb is not in the logbook on the problem its catalog id names, on the catalog''s board';
    raise notice 'PASS: (RL6) a climb that waits under a catalog id with no fingerprint is never matched by fingerprint (not to a problem with no holds, not to one whose holds cannot be read, not with an empty text in the fingerprint''s place) and is released when that id appears in the catalog, on the catalog''s board';
end $$;

-- (RL7) A problem the catalog has marked deleted is not there. A climb waits under the id of
-- such a problem, and another under the fingerprint of one: a run releases nothing. When the
-- catalog takes the mark off again, the next run releases both.
do $$
declare
    v_p      uuid;
    v_before jsonb;
    v_got    jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_catalog('rl7-by-id', '{"deleted": true}');
    perform public._t_catalog('rl7-by-holds', jsonb_build_object('holds', public._t_holds(107), 'deleted', true));
    perform public._t_park(v_p, jsonb_build_array(
        public._t_entry(71, 'send', 'rl7-by-id', '2026-10-10 15:00:00+00'),
        public._t_entry(72, 'tries', null, '2026-10-11 15:00:00+00', 3, jsonb_build_object('hold_key', public._t_key(107)))));

    v_before := public._t_all();
    v_got := public._t_tick();
    assert v_got = public._t_nothing() and public._t_all() = v_before,
        'FAIL: (RL7) a problem that is marked deleted released a waiting climb, by its id or by its fingerprint: ' || v_got::text;

    update public.catalog_problems set deleted = false where source_catalog_id in ('rl7-by-id', 'rl7-by-holds');
    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 2, "added": 2, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL7) with the two problems no longer marked deleted, the two climbs were not released: ' || v_got::text;
    assert public._t_on(v_p, 'rl7-by-id') = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb
       and public._t_on(v_p, 'rl7-by-holds') = '[{"sent": false, "tries": 3, "imported": true, "deleted": false}]'::jsonb
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RL7) the two climbs are not in the logbook, or one still waits';
    raise notice 'PASS: (RL7) a problem that exists but is marked deleted releases nothing, by its id or by its fingerprint; when the mark is taken off, the next run releases the climbs that waited for it';
end $$;

-- (RL8) Logged by hand in the meantime. A send waited for its problem. The problem arrived, and
-- before the release ran the person logged a send of it by hand, on that very day. The release
-- applies the rule a save applies (S8): the waiting send is passed over. It leaves the waiting
-- table and comes in nowhere, and the person's own row is exactly as they wrote it. The same
-- for a waiting tries entry when the person has logged anything of its problem by hand inside
-- that day (S11). A third climb, on a day with nothing logged by hand, comes in.
do $$
declare
    v_p    uuid;
    v_hand jsonb;
    v_got  jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_park(v_p, jsonb_build_array(
        public._t_entry(81, 'send',  'rl8-sent',  '2026-10-10 15:00:00+00', 2, '{"day_start": "2026-10-09T22:00:00+00:00"}'),
        public._t_entry(82, 'tries', 'rl8-tried', '2026-10-10 16:00:00+00', 3, '{"day_start": "2026-10-09T22:00:00+00:00"}'),
        public._t_entry(83, 'send',  'rl8-sent',  '2026-10-12 15:00:00+00', 1, '{"day_start": "2026-10-11T22:00:00+00:00"}')));
    perform public._t_catalog('rl8-sent');
    perform public._t_catalog('rl8-tried');
    perform public._t_hand(v_p, 'rl8-sent', '2026-10-10 15:05:00+00', true, 4);
    perform public._t_hand(v_p, 'rl8-tried', '2026-10-10 18:00:00+00', false, 6);
    perform public._t_topics();
    v_hand := public._t_by_hand(v_p);

    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 3, "added": 1, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL8) of three waiting climbs, two of them logged by hand in the meantime, not all three left the waiting table with one coming in: ' || v_got::text;
    assert public._t_on(v_p, 'rl8-sent') = '[{"sent": true, "tries": 4, "imported": false, "deleted": false},
                                             {"sent": true, "tries": 1, "imported": true,  "deleted": false}]'::jsonb,
        'FAIL: (RL8) a waiting send whose problem the person logged as sent by hand that day was added beside it, or the send of another day did not come in: '
        || public._t_on(v_p, 'rl8-sent')::text;
    assert public._t_on(v_p, 'rl8-tried') = '[{"sent": false, "tries": 6, "imported": false, "deleted": false}]'::jsonb,
        'FAIL: (RL8) a waiting tries entry came in beside the tries the person logged by hand that day: ' || public._t_on(v_p, 'rl8-tried')::text;
    assert public._t_by_hand(v_p) = v_hand,
        'FAIL: (RL8) the release wrote a climb the person logged by hand';
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p)
       and not exists (select 1 from public.ascents a where a.id = public._t_entry_id(v_p, 81)),
        'FAIL: (RL8) a climb that was passed over still waits, or has a row under its id';
    raise notice 'PASS: (RL8) a waiting send whose problem the person has logged as sent by hand on that day in the meantime is dropped, not added, and so is a waiting tries entry on a day with a climb by hand; the rows by hand are exactly as they were';
end $$;

-- (RL9) A day's tries belong together, in a release as in a save (S13). Two tries entries of
-- one problem on one UTC day wait, parked by one save, which does not fold climbs that wait
-- (S13b). Both would land on the logbook's ONE tries row for that person, problem and day,
-- which 0002's unique index allows once. They are released as one row: the tries added up, and
-- the date, stars and comment of the earlier entry. On another problem a tries entry and a
-- send of one day wait: the send comes in with the tries entry's tries added, and no tries row.
do $$
declare
    v_p   uuid;
    v_got jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_park(v_p, jsonb_build_array(
        public._t_entry(91, 'tries', 'rl9-tries', '2026-10-10 16:00:00+00', 3, '{"stars": 5, "comment": "the later entry"}'),
        public._t_entry(92, 'tries', 'rl9-tries', '2026-10-10 10:00:00+00', 2, '{"stars": 1, "comment": "the earlier entry"}'),
        public._t_entry(93, 'tries', 'rl9-send',  '2026-10-10 10:00:00+00', 3),
        public._t_entry(94, 'send',  'rl9-send',  '2026-10-10 16:00:00+00', 2)));
    perform public._t_catalog('rl9-tries');
    perform public._t_catalog('rl9-send');

    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 4, "added": 2, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL9) four waiting climbs of two days'' worth were not released as two rows, or the release failed on the unique index: ' || v_got::text;
    assert public._t_on(v_p, 'rl9-tries') = '[{"sent": false, "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL9) two waiting tries entries of one problem and day were not released as one row with the tries added up: '
        || public._t_on(v_p, 'rl9-tries')::text;
    assert (select a.date = '2026-10-10 10:00:00+00'::timestamptz and a.stars = 1 and a.comment = 'the earlier entry'
            from public.ascents a where a.user_id = v_p and a.source_catalog_id = 'rl9-tries'),
        'FAIL: (RL9) the one tries row does not carry the date, stars and comment of the earlier of the two entries';
    assert public._t_on(v_p, 'rl9-send') = '[{"sent": true, "tries": 5, "imported": true, "deleted": false}]'::jsonb
       and (select a.id = public._t_entry_id(v_p, 94) from public.ascents a where a.user_id = v_p and a.source_catalog_id = 'rl9-send'),
        'FAIL: (RL9) a waiting send did not come in with the waiting tries of its day added, under its own id: ' || public._t_on(v_p, 'rl9-send')::text;
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RL9) a climb that was folded into another still waits';
    raise notice 'PASS: (RL9) two waiting tries entries that would land on one tries row of the logbook are released as one row, with the tries added up and the earlier entry''s date, stars and comment; a waiting send takes the waiting tries of its day with it';
end $$;

-- (RL10) The person's own day, kept with the climb while it waits. A waiting climb carries the
-- start of the person's day, as the import service gave it, and the release applies the day
-- rule with it as a save does (S8). The person is two hours ahead of UTC. They logged a send
-- by hand at 46 minutes past their midnight, which is stored on the UTC day BEFORE, and more
-- than 12 hours before the climb's own time. The waiting send of that day is dropped: the send
-- by hand is inside the 24 hours from the day's start. The same two climbs on a second
-- problem, where the waiting climb carries no day start: its day is then the UTC day, the send
-- by hand is outside it, and the climb comes in.
do $$
declare
    v_p    uuid;
    v_hand jsonb;
    v_got  jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_park(v_p, jsonb_build_array(
        public._t_entry(101, 'send', 'rl10-with-day',    '2026-10-10 16:00:00+00', 2, '{"day_start": "2026-10-09T22:00:00+00:00"}'),
        public._t_entry(102, 'send', 'rl10-without-day', '2026-10-10 16:00:00+00', 2)));
    assert (select w.day_start = '2026-10-09 22:00:00+00'::timestamptz from public.logbook_import_waiting w
            where w.id = public._t_entry_id(v_p, 101))
       and (select w.day_start is null from public.logbook_import_waiting w where w.id = public._t_entry_id(v_p, 102)),
        'FAIL: (RL10) the waiting climbs do not carry the day starts this block is built on';
    perform public._t_catalog('rl10-with-day');
    perform public._t_catalog('rl10-without-day');
    perform public._t_hand(v_p, 'rl10-with-day', '2026-10-09 22:46:00+00');
    perform public._t_hand(v_p, 'rl10-without-day', '2026-10-09 22:46:00+00');
    perform public._t_topics();
    v_hand := public._t_by_hand(v_p);

    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 2, "added": 1, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL10) of the two waiting sends not exactly one came in: ' || v_got::text;
    assert public._t_on(v_p, 'rl10-with-day') = '[{"sent": true, "tries": 1, "imported": false, "deleted": false}]'::jsonb,
        'FAIL: (RL10) a waiting send came in beside a send by hand that is inside the 24 hours from the day start the climb waited with: '
        || public._t_on(v_p, 'rl10-with-day')::text;
    assert public._t_on(v_p, 'rl10-without-day') = '[{"sent": true, "tries": 1, "imported": false, "deleted": false},
                                                     {"sent": true, "tries": 2, "imported": true,  "deleted": false}]'::jsonb,
        'FAIL: (RL10) a waiting send with no day start, whose UTC day does not hold the send by hand, did not come in: '
        || public._t_on(v_p, 'rl10-without-day')::text;
    assert public._t_by_hand(v_p) = v_hand,
        'FAIL: (RL10) the release wrote a climb the person logged by hand';
    raise notice 'PASS: (RL10) a waiting send whose own day, from the day start it waited with, holds a send by hand that is stored on the UTC day before is dropped, as in a save; with no day start the day is the UTC day, and the send comes in';
end $$;

-- (RL11) and (RL13) One person's failure is that person's alone, and it is tried again. Two
-- people each have a climb waiting for the same problem; the first of them has a second climb
-- whose row cannot be written (a test-only trigger on the logbook refuses it). The release
-- takes people one after the other, each inside a block of their own, in the order of their
-- ids: the person who fails comes FIRST here.
--   (RL11) The run does not stop at the failure. The second person's climb is released, with
--          its two nudges. Of the first person NOTHING is written: both their climbs wait
--          exactly as before, the one that could have come in as well (a person's release is
--          all or nothing), no row is in their logbook, and nobody is nudged for them. The run
--          answers one person failed.
--   (RL13) The next run tries the first person again, with no change to the catalog (a day
--          later here: nothing in the release remembers a failure, and nothing in it waits
--          for the catalog to change). While the cause is still there it fails again and
--          leaves everything as it was; once the cause is gone it releases both climbs.
-- The second person is in a live session, and gets exactly ONE session broadcast: the quiet
-- flag that the failed block had set went with that block, and is set again for the next.
create function public._t_fail_here() returns trigger
    language plpgsql
as $f$
begin
    if new.comment = 'the release fails here' then
        raise exception 'a failure made for this test' using errcode = 'T0011';
    end if;
    return new;
end $f$;
create trigger _t_fail_here before insert on public.ascents
    for each row execute function public._t_fail_here();
do $$
declare
    v_one  uuid;
    v_two  uuid;
    v_a    uuid;
    v_b    uuid;
    v_sa   uuid;
    v_sb   uuid;
    v_wait jsonb;
    v_got  jsonb;
    v_sent jsonb;
    v_want jsonb;
begin
    perform public._t_fresh();
    v_one := public._t_person();
    v_two := public._t_person();
    v_a := least(v_one, v_two);
    v_b := greatest(v_one, v_two);
    v_sa := public._t_session(v_a, 7);
    v_sb := public._t_session(v_b, 7);
    perform public._t_park(v_a, jsonb_build_array(
        public._t_entry(111, 'send', 'rl11-problem', '2026-10-10 15:00:00+00'),
        public._t_entry(112, 'send', 'rl11-other',   '2026-10-11 15:00:00+00', 1, '{"comment": "the release fails here"}')));
    perform public._t_park(v_b, jsonb_build_array(public._t_entry(111, 'send', 'rl11-problem', '2026-10-10 15:00:00+00')));
    perform public._t_catalog('rl11-problem');
    perform public._t_catalog('rl11-other');
    select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id) into v_wait
    from public.logbook_import_waiting w where w.user_id = v_a;
    perform public._t_nudges();
    -- (The flag of the saves that parked the climbs is still set in this one transaction, which
    -- is a thing of this test: the scheduler's run is a transaction of its own. It is cleared
    -- here, so that the release is quiet only if it says so itself.)
    perform set_config('logbook_import.quiet', '', true);

    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 1, "added": 1, "busy": 0, "failed": 1, "put_off": 0}'::jsonb,
        'FAIL: (RL11) with one person''s release failing, the run did not answer one person released and one failed: ' || v_got::text;
    assert public._t_on(v_b, 'rl11-problem') = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_b),
        'FAIL: (RL11) the release that failed for one person did not release the next person''s climb';
    assert (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id)
            from public.logbook_import_waiting w where w.user_id = v_a) = v_wait,
        'FAIL: (RL11) the person whose release failed does not have both climbs waiting exactly as before';
    assert not exists (select 1 from public.ascents a where a.user_id = v_a),
        'FAIL: (RL11) the person whose release failed has a climb in the logbook: their release was not all or nothing';
    select jsonb_agg(n order by n ->> 'topic') into v_sent from jsonb_array_elements(public._t_nudges()) n;
    select jsonb_agg(n order by n ->> 'topic') into v_want
    from (values (public._t_one_nudge(v_b, v_sb) -> 0), (public._t_import_nudge(v_b))) as w(n);
    assert v_sent = v_want,
        'FAIL: (RL11) what was sent is not exactly one session broadcast and one nudge of their own for the person whose climb was released, and nothing for the person whose release failed: '
        || coalesce(v_sent::text, '<nothing>');
    raise notice 'PASS: (RL11) a release that fails for one person leaves that person''s climbs waiting exactly as they were, writes nothing of theirs and nudges nobody for them, and still releases the next person''s climb';

    -- (RL13) A day goes by in which the catalog does not change: its two problems, and the
    -- person's waiting climbs, are a day old. (0006's trigger stamps every write to the catalog
    -- with the present moment, so it is switched off for the statement that puts the stamp
    -- back.) Then the next run, with the cause still there, and then without it.
    alter table public.catalog_problems disable trigger catalog_problems_set_updated_at;
    update public.catalog_problems set updated_at = now() - interval '1 day'
     where source_catalog_id in ('rl11-problem', 'rl11-other');
    alter table public.catalog_problems enable trigger catalog_problems_set_updated_at;
    update public.logbook_import_waiting set created_at = created_at - interval '1 day' where user_id = v_a;
    assert (select bool_and(c.updated_at = now() - interval '1 day') from public.catalog_problems c
            where c.source_catalog_id in ('rl11-problem', 'rl11-other')),
        'FAIL: (RL13) the catalog''s two problems could not be made a day old';
    select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id) into v_wait
    from public.logbook_import_waiting w where w.user_id = v_a;
    v_got := public._t_tick();
    assert v_got = '{"people": 0, "released": 0, "added": 0, "busy": 0, "failed": 1, "put_off": 0}'::jsonb
       and (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id)
            from public.logbook_import_waiting w where w.user_id = v_a) = v_wait
       and public._t_nudges() = '[]'::jsonb,
        'FAIL: (RL13) the next run did not try the person again and fail in the same way, leaving everything as it was: ' || v_got::text;
    drop trigger _t_fail_here on public.ascents;
    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 2, "added": 2, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL13) with the cause of the failure gone and no change to the catalog, the next run did not release the person''s two climbs: ' || v_got::text;
    assert public._t_on(v_a, 'rl11-problem') = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb
       and public._t_on(v_a, 'rl11-other') = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_a),
        'FAIL: (RL13) the two climbs are not in the logbook of the person whose release had failed';
    select jsonb_agg(n order by n ->> 'topic') into v_sent from jsonb_array_elements(public._t_nudges()) n;
    select jsonb_agg(n order by n ->> 'topic') into v_want
    from (values (public._t_one_nudge(v_a, v_sa) -> 0), (public._t_import_nudge(v_a))) as w(n);
    assert v_sent = v_want,
        'FAIL: (RL13) the release that went through at last did not send that person''s one session broadcast and one nudge of their own: '
        || coalesce(v_sent::text, '<nothing>');
    raise notice 'PASS: (RL13) a person whose release failed is tried again at every run, with no change to the catalog: it fails the same way while the cause is there, and releases their climbs once it is gone';
end $$;
drop function public._t_fail_here();

-- (RL13b) What the database's log says of such a failure: one fixed sentence with the error's
-- SQLSTATE in it, and nothing of the person, of their climbs or of the error's own words (an
-- error's message and detail can quote a row). The two runs above each wrote that line. A
-- warning cannot be caught by the statement that raises it, so this reads the function as the
-- database stores it: for a person's failure it raises ONE message that is not an error, that
-- message is the fixed sentence with one value put in, the value is the SQLSTATE, and the
-- function reads nothing else of an error it has caught.
-- The only other message it raises is as bare: the fixed sentence for a count of the logbook
-- table that failed (RL31), in the two places a run counts, with the SQLSTATE and no more.
do $$
declare
    v_src text := (select p.prosrc from pg_proc p where p.oid = 'public.logbook_import_release_waiting()'::regprocedure);
begin
    assert (select count(*) from regexp_matches(v_src, '\mraise\s+(debug|log|info|notice|warning)\M', 'gi')) = 3
       and (select count(*) from regexp_matches(v_src, $re$raise warning 'logbook import: the logbook table could not be counted again \(SQLSTATE %\)\. No rule depends on the count\.', sqlstate;$re$, 'g')) = 2,
        'FAIL: (RL13b) the release raises a message that is not an error and is neither the one for a person whose release failed nor the one, in two places, for a count that failed';
    assert v_src ~ $re$get stacked diagnostics v_state = returned_sqlstate;\s+v_failed := v_failed \+ 1;\s+raise warning 'logbook import: the waiting climbs of one person could not be released \(SQLSTATE %\)\. They wait as before, and the next run tries again\.', v_state;$re$,
        'FAIL: (RL13b) what the release writes to the log for a person whose release failed is not the fixed sentence with the SQLSTATE, and nothing else, put in';
    assert v_src !~* '\m(sqlerrm|message_text|pg_exception_detail|pg_exception_hint|pg_exception_context|column_name|constraint_name|pg_datatype_name|table_name|schema_name)\M',
        'FAIL: (RL13b) the release reads more of an error it has caught than its SQLSTATE: the error''s own words can quote a person''s row';
    raise notice 'PASS: (RL13b) what the release writes to the log for a person whose release failed is one fixed sentence with the error''s SQLSTATE in it: nothing of the person or of the error''s own words is read, and the only other message raised is the fixed sentence for a count that failed, with its SQLSTATE';
end $$;

-- (RL12) Who hears of a release.
--   • The person's live sessions: ONE broadcast for each board a climb was written on, whatever
--     the number of climbs (50 sends on two boards: one in each of three sessions, not 50),
--     and none on a board where nothing was written. 0012's own broadcast, word for word.
--   • The person's own screen: ONE nudge on their private topic (0024's), for a release that
--     added a row. And one as well for a release that only took climbs out of the waiting
--     table (here: a send that the person has logged by hand meanwhile), because the number of
--     waiting climbs on their screen has changed. That person's sessions hear nothing: nothing
--     was written to their logbook.
--   • A person whose climbs go on waiting hears nothing.
-- A further run, with nothing to release, sends nothing. And the quiet flag does not outlive
-- the run's transaction.
do $$
declare
    v_p    uuid;
    v_q    uuid;
    v_r    uuid;
    v_s7a  uuid;
    v_s7b  uuid;
    v_s5   uuid;
    v_rows jsonb;
    v_got  jsonb;
    v_sent jsonb;
    v_want jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    v_q := public._t_person();
    v_r := public._t_person();
    v_s7a := public._t_session(v_p, 7);
    v_s7b := public._t_session(v_p, 7);
    v_s5  := public._t_session(v_p, 5);
    perform public._t_session(v_p, 3);
    perform public._t_session(v_q, 7);
    perform public._t_session(v_r, 7);

    select jsonb_agg(public._t_entry(g, 'send', 'rl12-' || g, '2026-10-10 15:00:00+00'::timestamptz + g * interval '1 minute'))
    into v_rows from generate_series(1, 50) g;
    v_rows := v_rows || jsonb_build_array(public._t_entry(51, 'send', 'rl12-not-there', '2026-10-10 15:00:00+00', 1, '{"layout_id": 3}'));
    perform public._t_park(v_p, v_rows);
    perform public._t_park(v_q, jsonb_build_array(public._t_entry(1, 'send', 'rl12-1', '2026-10-10 15:00:00+00')));
    perform public._t_park(v_r, jsonb_build_array(public._t_entry(1, 'send', 'rl12-not-there', '2026-10-10 15:00:00+00')));
    perform public._t_catalog('rl12-' || g, jsonb_build_object('layout_id', case when g <= 30 then 7 else 5 end))
    from generate_series(1, 50) g;
    perform public._t_hand(v_q, 'rl12-1', '2026-10-10 15:05:00+00');
    perform public._t_nudges();
    -- (As in (RL11): the flag the parking saves set is cleared, so that the release is quiet
    -- only if it says so itself.)
    perform set_config('logbook_import.quiet', '', true);

    v_got := public._t_tick();
    assert v_got = '{"people": 2, "released": 51, "added": 50, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL12) the run did not release 51 climbs of two people and add 50 of them: ' || v_got::text;
    select jsonb_agg(n order by n ->> 'topic') into v_sent from jsonb_array_elements(public._t_nudges()) n;
    select jsonb_agg(w.n order by w.n ->> 'topic') into v_want
    from (select public._t_one_nudge(v_p, x.id) -> 0 as n from unnest(array[v_s7a, v_s7b, v_s5]) as x(id)
          union all
          select public._t_import_nudge(x.id) from unnest(array[v_p, v_q]) as x(id)) w;
    assert v_sent = v_want,
        format('FAIL: (RL12) a release of 30 sends on board 7 and 20 on board 5 for one person, and of one climb that was passed over for another, recorded %s broadcasts, not exactly one in each of the first person''s three sessions on those boards and one nudge of their own for each of the two: %s',
               jsonb_array_length(coalesce(v_sent, '[]'::jsonb)), left(v_sent::text, 400));

    v_got := public._t_tick();
    assert v_got = public._t_nothing() and public._t_nudges() = '[]'::jsonb,
        'FAIL: (RL12) a run with nothing to release sent a broadcast: ' || v_got::text;
end $$;
do $$
begin
    assert coalesce(current_setting('logbook_import.quiet', true), '') = '',
        'FAIL: (RL12) the quiet flag outlived the transaction of the release: ' || current_setting('logbook_import.quiet', true);
    raise notice 'PASS: (RL12) a release sends one session broadcast for each board it wrote a climb on (50 sends on two boards: one in each of three sessions) and one nudge on the private topic of each person of whom a climb left the waiting table, also when none came in; a person whose climbs go on waiting hears nothing, a run with nothing to release sends nothing, and the quiet flag ends with the run';
end $$;

-- (RL14) The schedule. Each application of 0025 asked the scheduler for the release under one
-- fixed name of its own, every 5 minutes, and took no job away: after two applications there
-- is ONE job of that name, beside the sweep's, which 0024 scheduled and which is as it was.
-- The two are separate jobs, so that a fault in the release can never hold back the stamp the
-- sweep leaves. The job's command is run here as the scheduler would run it, and it is the
-- release: a climb whose problem is in the catalog comes in. It does not stamp the sweep's
-- time, and touches nothing of the config row.
do $$
declare
    v_p       uuid;
    v_calls   text[];
    v_command text;
    v_config  jsonb;
    v_got     jsonb;
begin
    perform public._t_fresh();
    select array_agg(c.fn order by c.id) into v_calls
    from cron._test_calls c where c.job_name = 'logbook_import_release_waiting';
    assert v_calls = array['schedule', 'schedule'],
        'FAIL: (RL14) two applications of 0025 did not ask the scheduler for the release exactly twice, and for nothing else under that name: '
        || coalesce(v_calls::text, '<no call>');
    assert (select count(*) from cron.job j where j.jobname = 'logbook_import_release_waiting') = 1,
        'FAIL: (RL14) there is not exactly one scheduled job named logbook_import_release_waiting';
    assert (select j.schedule = '*/5 * * * *' and j.active from cron.job j where j.jobname = 'logbook_import_release_waiting'),
        'FAIL: (RL14) the release is not scheduled every 5 minutes';
    assert (select count(*) from cron._test_calls c
            where c.job_name = 'logbook_import_release_waiting' and c.schedule = '*/5 * * * *'
              and c.command = 'select public.logbook_import_release_waiting()') = 2,
        'FAIL: (RL14) the two applications did not schedule the same thing';
    assert (select array_agg(j.jobname order by j.jobname) from cron.job j) = array['logbook_import_release_waiting', 'logbook_import_sweep']
       and (select j.schedule = '*/5 * * * *' and j.command = 'select public.logbook_import_sweep()' from cron.job j where j.jobname = 'logbook_import_sweep')
       and not exists (select 1 from cron._test_calls c where c.fn = 'unschedule'),
        'FAIL: (RL14) the scheduler does not hold exactly the sweep, as 0024 scheduled it, and the release; or a job was taken away';

    select j.command into v_command from cron.job j where j.jobname = 'logbook_import_release_waiting';
    assert v_command = 'select public.logbook_import_release_waiting()', 'FAIL: (RL14) the scheduled command: ' || v_command;
    v_p := public._t_person();
    perform public._t_park(v_p, jsonb_build_array(public._t_entry(14, 'send', 'rl14-problem', '2026-10-10 15:00:00+00')));
    perform public._t_catalog('rl14-problem');
    select to_jsonb(c) into v_config from public.logbook_import_config c where c.id;
    execute v_command into v_got;
    assert v_got = '{"people": 1, "released": 1, "added": 1, "busy": 0, "failed": 0, "put_off": 0}'::jsonb
       and public._t_on(v_p, 'rl14-problem') = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL14) running the scheduled command did not release the waiting climb: ' || v_got::text;
    assert (select to_jsonb(c) from public.logbook_import_config c where c.id) = v_config
       and (v_config ->> 'last_sweep_at') is null,
        'FAIL: (RL14) the release wrote the config row, or stamped the sweep''s time';

    -- The statement the migration's back-out notes give for taking the release off the
    -- schedule, word for word, inside a block that is undone: the release's job goes, and the
    -- sweep's stays.
    begin
        perform cron.unschedule('logbook_import_release_waiting');
        assert (select array_agg(j.jobname) from cron.job j) = array['logbook_import_sweep'],
            'FAIL: (RL14) taking the release off the schedule did not leave the sweep''s job, alone';
        raise exception 'undo' using errcode = 'T0025';
    exception when sqlstate 'T0025' then null;
    end;
    assert (select count(*) from cron.job) = 2, 'FAIL: (RL14) the block that took the release off the schedule was not undone';
    raise notice 'PASS: (RL14) two applications of 0025 leave one scheduled job named logbook_import_release_waiting, every 5 minutes, beside the sweep''s; its command runs the release, which leaves the config row and the sweep''s stamp alone; the back-out statement takes that one job off the schedule';
end $$;

-- (RL15) NAMED SAFETY PROPERTY (the release's part of it): no account can change another's
-- climbs through the release. Here: an id that is taken. A waiting send comes in under the id
-- it waited under, and another account can hold a climb under that very id (S18 says who can
-- arrange that, and how). The release does what a save does: it passes that one climb over.
-- Nothing of it is written, the other account's rows are exactly as they were, the rest of the
-- person's climbs are released, and nothing is raised: the run does not count a failure. The
-- climb goes on waiting, and is passed over again at every run, quietly. When the id is free,
-- the next run brings it in.
-- The other account holds two rows here: under the id of the person's waiting SEND, a deleted
-- climb without the mark (the one kind of row the statement that brings sends in writes into);
-- and under the id of the person's waiting TRIES entry, a live climb. A tries entry comes in
-- under a random id, so the second is in nobody's way.
do $$
declare
    v_a      uuid;
    v_b      uuid;
    v_send   uuid;
    v_tries  uuid;
    v_theirs jsonb;
    v_wait   jsonb;
    v_before jsonb;
    v_got    jsonb;
begin
    perform public._t_fresh();
    v_a := public._t_person();
    v_b := public._t_person();
    v_send := public._t_entry_id(v_a, 151);
    v_tries := public._t_entry_id(v_a, 152);
    perform public._t_park(v_a, jsonb_build_array(
        public._t_entry(151, 'send',  'rl15-taken', '2026-10-10 15:00:00+00', 2),
        public._t_entry(152, 'tries', 'rl15-tries', '2026-10-11 15:00:00+00', 3),
        public._t_entry(153, 'send',  'rl15-free',  '2026-10-12 15:00:00+00', 1)));
    insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, tries, stars, comment, sent,
                                board_layout_id, deleted)
    values (v_send,  v_b, '2026-01-01 12:00:00+00', 'a-problem-of-their-own', 'Their own climb', 2, 5, 'their own words', true, 5, true),
           (v_tries, v_b, '2026-01-02 12:00:00+00', 'a-problem-of-their-own', 'Their own climb', 1, 4, 'their own words', true, 5, false);
    select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) order by a.id) into v_theirs
    from public.ascents a where a.user_id = v_b;
    select to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) into v_wait
    from public.logbook_import_waiting w where w.id = v_send;
    perform public._t_catalog('rl15-taken');
    perform public._t_catalog('rl15-tries');
    perform public._t_catalog('rl15-free');
    perform public._t_topics();

    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 2, "added": 2, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL15) with another account''s climb under the id of one waiting send, the run did not release the person''s two other climbs and count no failure: ' || v_got::text;
    assert (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) order by a.id)
            from public.ascents a where a.user_id = v_b) = v_theirs,
        'FAIL: (RL15) the release wrote a row of ANOTHER account that holds the id of a waiting climb';
    assert not exists (select 1 from public.ascents a where a.user_id = v_a and a.source_catalog_id = 'rl15-taken')
       and (select to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text)
            from public.logbook_import_waiting w where w.id = v_send and w.user_id = v_a) = v_wait,
        'FAIL: (RL15) the send whose id another account holds came in under another id, or does not wait exactly as before';
    assert public._t_on(v_a, 'rl15-tries') = '[{"sent": false, "tries": 3, "imported": true, "deleted": false}]'::jsonb
       and (select a.id not in (v_tries, v_send) from public.ascents a where a.user_id = v_a and a.source_catalog_id = 'rl15-tries')
       and public._t_on(v_a, 'rl15-free') = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL15) the person''s other climbs were not released: the tries entry (under a random id) and the send whose id is free';

    -- Every further run passes it over again, and writes nothing.
    perform public._t_topics();
    v_before := public._t_all();
    v_got := public._t_tick();
    assert v_got = public._t_nothing() and public._t_all() = v_before,
        'FAIL: (RL15) a further run did not pass the climb over again, quietly: ' || v_got::text;

    -- The id is free again: the other account is deleted.
    delete from auth.users where id = v_b;
    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 1, "added": 1, "busy": 0, "failed": 0, "put_off": 0}'::jsonb
       and (select a.user_id = v_a and a.sent and a.imported and not a.deleted and a.tries = 2 and a.source_catalog_id = 'rl15-taken'
            from public.ascents a where a.id = v_send)
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_a),
        'FAIL: (RL15) once the id was free, the next run did not bring the send in under it: ' || v_got::text;
    raise notice 'PASS: (RL15) NAMED SAFETY PROPERTY (the release''s part of it): a waiting send whose id another account holds as a climb is passed over at every run: the other account''s rows are exactly as they were, the climb goes on waiting, the person''s other climbs are released and no failure is counted; when the id is free the climb comes in';
end $$;

-- (RL16) A day imported in its middle, on a problem the catalog lacked. Waiting climbs come in
-- SAVE BY SAVE: the climbs one save parked are one list for the rules, and the lists go
-- through the rules in the order they were parked. That is what makes the release end where
-- the imports would have, had the catalog had the problem all along.
--   The person imports in the middle of a day with 3 tries on a problem so far: a tries entry
--   of 3 waits. They send the problem later that day and import again. The import service
--   folds a day (rule 4), so the second import carries the SEND, with the day's 5 tries in it,
--   and no tries entry: the send waits beside the tries entry of the first import.
--   When the problem arrives, the release brings in the tries entry first, and then the send,
--   to which the tries row gives way (rule 7): the logbook has a send of 5 and no tries row.
--   Taken as one list, the two would be folded and the send would come in with 8, and no later
--   import lowers a send.
-- What tells the two lists apart is the moment at which each save parked its climbs, and it is
-- the exact moment: the two are put ONE MICROSECOND apart here, the smallest difference there
-- is.
-- A second person has the same two climbs parked by ONE save. That is a list that carries a
-- tries entry and a send side by side, which is what the fold is for: their send has 8.
-- A third person has them from TWO saves that show the SAME moment. Over the API a person's
-- saves do not (every call is a transaction of its own, and a person's next save starts after
-- this one is through: 0025's header says what it would take); here the two run in one
-- transaction. The release cannot tell such saves apart. Their climbs are one list for it, as
-- the second person's are: a send of 8, which the person's next import does not lower.
-- On a second problem the first import parked a tries entry of 3 and the second carried the
-- same entry with 7. A climb that waits already is left as it is, so 3 is what waits, and 3 is
-- what is released. The person's next import, which finds the problem in the catalog, raises
-- the row to 7 (rule 6).
create table public._t_rl16 (person uuid, twin uuid, tied uuid);
do $$
begin
    perform public._t_fresh();
    insert into public._t_rl16 values (public._t_person(), public._t_person(), public._t_person());
end $$;
-- The first import, in the middle of the day.
do $$
declare r public._t_rl16 := (select t from public._t_rl16 t);
begin
    perform public._t_park(r.person, jsonb_build_array(
        public._t_entry(161, 'tries', 'rl16-sent-later', '2026-10-10 10:00:00+00', 3),
        public._t_entry(163, 'tries', 'rl16-grew',       '2026-10-10 10:00:00+00', 3)));
end $$;
-- The second import, after the day; and the second person's one import.
do $$
declare
    r     public._t_rl16 := (select t from public._t_rl16 t);
    v_got jsonb;
begin
    assert (select count(distinct w.created_at) = 1 and max(w.created_at) < now()
            from public.logbook_import_waiting w where w.user_id = r.person),
        'FAIL: (RL16) the second import does not run in a later transaction than the first';
    perform public._t_park(r.person, jsonb_build_array(
        public._t_entry(162, 'send',  'rl16-sent-later', '2026-10-10 16:00:00+00', 5),
        public._t_entry(163, 'tries', 'rl16-grew',       '2026-10-10 10:00:00+00', 7)));
    assert (select w.climb ->> 'tries' = '3' from public.logbook_import_waiting w where w.id = public._t_entry_id(r.person, 163))
       and (select count(*) from public.logbook_import_waiting w where w.user_id = r.person) = 3,
        'FAIL: (RL16) the person does not have three climbs waiting, the tries entry that grew still with its 3';
    -- The first import's climbs are moved up to one microsecond before the second's.
    update public.logbook_import_waiting w
    set created_at = now() - interval '1 microsecond'
    where w.user_id = r.person and w.created_at < now();
    assert (select count(*) filter (where w.created_at = now() - interval '1 microsecond') = 2
               and count(*) filter (where w.created_at = now()) = 1
            from public.logbook_import_waiting w where w.user_id = r.person),
        'FAIL: (RL16) the climbs of the person''s two imports are not one microsecond apart';
    perform public._t_park(r.twin, jsonb_build_array(
        public._t_entry(161, 'tries', 'rl16-sent-later', '2026-10-10 10:00:00+00', 3),
        public._t_entry(162, 'send',  'rl16-sent-later', '2026-10-10 16:00:00+00', 5)));
    -- The third person's two saves, both in this one transaction.
    perform public._t_park(r.tied, jsonb_build_array(
        public._t_entry(161, 'tries', 'rl16-sent-later', '2026-10-10 10:00:00+00', 3)));
    perform public._t_park(r.tied, jsonb_build_array(
        public._t_entry(162, 'send',  'rl16-sent-later', '2026-10-10 16:00:00+00', 5)));
    assert (select count(*) = 2 and count(distinct w.created_at) = 1
            from public.logbook_import_waiting w where w.user_id = r.tied),
        'FAIL: (RL16) the third person''s two saves do not show the same moment';
end $$;
-- The problems arrive, and the release runs.
do $$
declare
    r     public._t_rl16 := (select t from public._t_rl16 t);
    v_got jsonb;
begin
    perform public._t_catalog('rl16-sent-later');
    perform public._t_catalog('rl16-grew');
    v_got := public._t_tick();
    -- (Five rows came in: for the first person the tries row that then gave way, the send and
    -- the tries row of the second problem; for the second and the third person one folded send
    -- each.)
    assert v_got = '{"people": 3, "released": 7, "added": 5, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL16) the run did not release the seven waiting climbs of the three people, five of them as rows: ' || v_got::text;
    assert public._t_on(r.person, 'rl16-sent-later') = '[{"sent": false, "tries": 3, "imported": true, "deleted": true},
                                                         {"sent": true,  "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL16) a tries entry parked by an earlier import and the day''s send parked by a later one did not end as a send of 5 with the tries row taken out: '
        || public._t_on(r.person, 'rl16-sent-later')::text;
    assert (select a.id = public._t_entry_id(r.person, 162) from public.ascents a
            where a.user_id = r.person and a.source_catalog_id = 'rl16-sent-later' and a.sent),
        'FAIL: (RL16) the send is not under the id it waited under';
    assert public._t_on(r.twin, 'rl16-sent-later') = '[{"sent": true, "tries": 8, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL16) a tries entry and a send that ONE save parked side by side were not folded as a save folds them: '
        || public._t_on(r.twin, 'rl16-sent-later')::text;
    assert public._t_on(r.tied, 'rl16-sent-later') = '[{"sent": true, "tries": 8, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL16) a tries entry and a send from two saves that show the same moment were not taken as one list and folded: '
        || public._t_on(r.tied, 'rl16-sent-later')::text;
    assert public._t_on(r.person, 'rl16-grew') = '[{"sent": false, "tries": 3, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL16) the tries entry that waited with 3 was not released with 3: ' || public._t_on(r.person, 'rl16-grew')::text;
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id in (r.person, r.twin, r.tied)),
        'FAIL: (RL16) a climb still waits';

    -- The person's next import, with the problems in the catalog: the day as it ended.
    v_got := public._t_save(public._t_running(r.person), jsonb_build_array(
        public._t_entry(162, 'send',  'rl16-sent-later', '2026-10-10 16:00:00+00', 5),
        public._t_entry(163, 'tries', 'rl16-grew',       '2026-10-10 10:00:00+00', 7)));
    assert v_got = '{"result": "ok", "added": 0, "already_there": 2, "waiting": 0, "left_out": 0}'::jsonb
       and public._t_on(r.person, 'rl16-grew') = '[{"sent": false, "tries": 7, "imported": true, "deleted": false}]'::jsonb
       and public._t_on(r.person, 'rl16-sent-later') = '[{"sent": false, "tries": 3, "imported": true, "deleted": true},
                                                          {"sent": true,  "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL16) the person''s next import did not raise the released tries row to the day''s 7 and leave the send of 5 as it was: ' || v_got::text;
    -- The third person's next import carries the day's send with its 5.
    v_got := public._t_save(public._t_running(r.tied), jsonb_build_array(
        public._t_entry(162, 'send', 'rl16-sent-later', '2026-10-10 16:00:00+00', 5)));
    assert v_got = '{"result": "ok", "added": 0, "already_there": 1, "waiting": 0, "left_out": 0}'::jsonb
       and public._t_on(r.tied, 'rl16-sent-later') = '[{"sent": true, "tries": 8, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL16) the third person''s next import did not leave the send of 8 as it was: ' || v_got::text;
    perform public._t_topics();
    raise notice 'PASS: (RL16) waiting climbs come in save by save, oldest first, told apart by the exact moment they were parked: a tries entry of an import in the middle of a day and the day''s send of an import one microsecond later end as a send with the send''s own tries (5, not 8) and the tries row taken out; the same two parked by one save, or by two saves that show the same moment, are folded (8); a tries entry that waited with an older total is released with it and raised by the person''s next import';
end $$;
drop table public._t_rl16;

-- (RL17) A problem that left the catalog and came back. The catalog marks a problem deleted,
-- and takes the mark off again later. In between, an import parks climbs that the logbook
-- knows already, each in its own way. The release makes of each what a save would:
--   • a tries row an import made, when its entry has grown from 5 to 7: a tries row has no id
--     to be known by, so its entry is parked again while the problem is away. Released, the
--     entry finds its row by person, problem and day, raises it to 7 and adds nothing.
--   • the same with an entry of 4: the row stays at 5. It is never lowered.
--   • what removing imported climbs left (a deleted send without the mark, under its entry's
--     id): its entry waits again while the problem is away, and released it brings the send
--     back, live and marked, as the import carries it.
create table public._t_rl17 (person uuid, other uuid);
do $$
declare
    v_p   uuid;
    v_q   uuid;
    v_got jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    v_q := public._t_person();
    insert into public._t_rl17 values (v_p, v_q);
    perform public._t_catalog('rl17-grew');
    perform public._t_catalog('rl17-shrank');
    perform public._t_catalog('rl17-removed');
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(171, 'tries', 'rl17-grew',   '2026-10-10 15:00:00+00', 5),
        public._t_entry(172, 'tries', 'rl17-shrank', '2026-10-10 16:00:00+00', 5)));
    assert v_got ->> 'added' = '2', 'FAIL: (RL17) the two tries entries were not imported: ' || v_got::text;
    v_got := public._t_save(public._t_running(v_q), jsonb_build_array(
        public._t_entry(173, 'send', 'rl17-removed', '2026-10-10 17:00:00+00', 2, '{"comment": "as the import carries it"}')));
    assert v_got ->> 'added' = '1', 'FAIL: (RL17) the send was not imported: ' || v_got::text;
    v_got := public._t_ask(v_q, 'select public.remove_imported_climbs()');
    assert v_got = '{"result": "ok", "removed": 1, "waiting_removed": 0}'::jsonb
       and (select a.deleted and not a.imported and a.comment = '' from public.ascents a where a.id = public._t_entry_id(v_q, 173)),
        'FAIL: (RL17) removing imported climbs did not leave the send deleted, without its mark and its comment: ' || v_got::text;

    -- The catalog marks the three problems deleted, and both people import again.
    update public.catalog_problems set deleted = true where source_catalog_id in ('rl17-grew', 'rl17-shrank', 'rl17-removed');
    perform public._t_park(v_p, jsonb_build_array(
        public._t_entry(171, 'tries', 'rl17-grew',   '2026-10-10 15:00:00+00', 7),
        public._t_entry(172, 'tries', 'rl17-shrank', '2026-10-10 16:00:00+00', 4)));
    perform public._t_park(v_q, jsonb_build_array(
        public._t_entry(173, 'send', 'rl17-removed', '2026-10-10 17:00:00+00', 2, '{"comment": "as the import carries it"}')));
    assert public._t_tick() = public._t_nothing(),
        'FAIL: (RL17) a run released a climb while its problem was marked deleted';
    perform public._t_topics();
end $$;
do $$
declare
    r        public._t_rl17 := (select t from public._t_rl17 t);
    v_before jsonb;
    v_got    jsonb;
begin
    update public.catalog_problems set deleted = false where source_catalog_id in ('rl17-grew', 'rl17-shrank', 'rl17-removed');
    select to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) into v_before
    from public.ascents a where a.user_id = r.person and a.source_catalog_id = 'rl17-shrank';
    v_got := public._t_tick();
    assert v_got = '{"people": 2, "released": 3, "added": 1, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL17) with the problems back, the run did not release the three climbs and add one: ' || v_got::text;
    assert public._t_on(r.person, 'rl17-grew') = '[{"sent": false, "tries": 7, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL17) a tries entry parked again beside the row an import had made did not raise that row to 7 and add nothing: '
        || public._t_on(r.person, 'rl17-grew')::text;
    assert (select to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text)
            from public.ascents a where a.user_id = r.person and a.source_catalog_id = 'rl17-shrank') = v_before,
        'FAIL: (RL17) a tries entry with fewer tries than the row an import had made lowered that row, or wrote it: '
        || public._t_on(r.person, 'rl17-shrank')::text;
    assert (select count(*) from public.ascents a where a.user_id = r.person) = 2,
        'FAIL: (RL17) the person has a second row for a tries entry that was parked again';
    assert (select a.sent and a.imported and not a.deleted and a.tries = 2 and a.comment = 'as the import carries it'
                   and a.updated_at = now()
            from public.ascents a where a.id = public._t_entry_id(r.other, 173) and a.user_id = r.other)
       and (select count(*) from public.ascents a where a.user_id = r.other) = 1,
        'FAIL: (RL17) what removing imported climbs left did not come back live and marked, under its id, when its entry was released';
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id in (r.person, r.other)),
        'FAIL: (RL17) a climb still waits';
    perform public._t_topics();
    raise notice 'PASS: (RL17) when a problem leaves the catalog and comes back, the release makes of the climbs parked in between what a save would: a tries entry finds the row an import made and raises it (5 to 7), never lowers it (5 stays 5 at 4) and adds no second row; and what removing imported climbs left comes back live and marked under its id';
end $$;
drop table public._t_rl17;

-- (RL17b) A send the person switched to not sent, and a release. The list of a release holds
-- only what one save parked, so it does not carry the entry of a climb that is in the logbook.
-- An imported send that the person has switched to not sent looks like a tries row an import
-- made (marked, live, not a send) and is none: rules 6 and 7 leave it alone whoever calls,
-- because it is known by its id (version 5: worked out from its entry), not by the list.
--   • One problem, for rule 7. The send of entry 10 is imported, and the person switches it to
--     not sent. The catalog marks the problem deleted. The next import carries entries 10 and
--     11, a second send of that day: 10 is in the logbook under its id and does not wait, 11
--     waits. The mark is taken off, and a run releases 11, alone in its list. The switched row
--     is NOT taken out for it: it is live and was not written, and the send comes in beside it.
--   • One problem, for rule 6: the same with entry 21, a tries entry of that day with more
--     tries. The switched row is NOT raised. The entry is passed over: the day has its one row
--     that is not a send.
-- A control person ends in the same place by one save that carries all four entries while the
-- problems are in the catalog, which is what (S9b) shows a save to do.
do $$
declare
    v_p      uuid;
    v_c      uuid;
    v_first  jsonb;
    v_all    jsonb;
    v_before jsonb;
    v_got    jsonb;
    v_who    uuid;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    v_c := public._t_person();
    perform public._t_catalog('rl17b-send');
    perform public._t_catalog('rl17b-tries');
    v_first := jsonb_build_array(
        public._t_entry(10, 'send', 'rl17b-send',  '2026-10-10 15:00:00+00', 2),
        public._t_entry(20, 'send', 'rl17b-tries', '2026-10-10 16:00:00+00', 2));
    v_all := v_first || jsonb_build_array(
        public._t_entry(11, 'send',  'rl17b-send',  '2026-10-10 17:00:00+00', 1),
        public._t_entry(21, 'tries', 'rl17b-tries', '2026-10-10 18:00:00+00', 9));
    foreach v_who in array array[v_p, v_c] loop
        v_got := public._t_save(public._t_running(v_who), v_first);
        assert v_got ->> 'added' = '2', 'FAIL: (RL17b) the two sends were not imported: ' || v_got::text;
        -- The person's own edit, as the app sends it: one update of each row by its id.
        assert public._t_as(v_who, format($q$update public.ascents set sent = false where id in (%L, %L)$q$,
                                          public._t_entry_id(v_who, 10), public._t_entry_id(v_who, 20))) = 2,
            'FAIL: (RL17b) the person could not switch their two imported sends to not sent';
    end loop;
    assert (select count(*) from public.ascents a
            where a.user_id in (v_p, v_c) and a.imported and not a.sent and not a.deleted) = 4,
        'FAIL: (RL17b) the four rows are not marked, live and not sends: the block is built on that (M6)';

    -- The control: one save with all four entries, while the catalog has the problems.
    v_got := public._t_save(public._t_running(v_c), v_all);
    assert v_got = '{"result": "ok", "added": 1, "already_there": 3, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (RL17b) the control person''s save of all four entries did not add the second send and count the rest as already there: ' || v_got::text;

    -- The other person: the same four entries while the problems are marked deleted.
    update public.catalog_problems set deleted = true where source_catalog_id in ('rl17b-send', 'rl17b-tries');
    v_got := public._t_save(public._t_running(v_p), v_all);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 2, "waiting": 2, "left_out": 0}'::jsonb,
        'FAIL: (RL17b) with the problems marked deleted, the save did not count the two entries the logbook holds as already there and park the two others: ' || v_got::text;
    assert (select array_agg(w.id order by w.id) from public.logbook_import_waiting w where w.user_id = v_p)
           = (select array_agg(x.id order by x.id) from unnest(array[public._t_entry_id(v_p, 11), public._t_entry_id(v_p, 21)]) as x(id)),
        'FAIL: (RL17b) not exactly the two entries the logbook does not hold wait';
    update public.catalog_problems set deleted = false where source_catalog_id in ('rl17b-send', 'rl17b-tries');
    perform public._t_topics();
    select jsonb_object_agg(a.source_catalog_id, to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text))
    into v_before from public.ascents a where a.user_id = v_p;

    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 2, "added": 1, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL17b) the run did not release the two waiting climbs and add one of them, the send: ' || v_got::text;
    assert (select not a.deleted from public.ascents a where a.id = public._t_entry_id(v_p, 10)),
        'FAIL: (RL17b) the release DELETED an imported send that the person had switched to not sent, for another send of its day (rule 7)';
    assert (select to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text)
            from public.ascents a where a.id = public._t_entry_id(v_p, 10)) = v_before -> 'rl17b-send',
        'FAIL: (RL17b) the release wrote an imported send that the person had switched to not sent (rule 7)';
    assert (select a.tries = 2 from public.ascents a where a.id = public._t_entry_id(v_p, 20)),
        'FAIL: (RL17b) the release RAISED the tries of an imported send that the person had switched to not sent, by a tries entry of its day (rule 6): '
        || public._t_on(v_p, 'rl17b-tries')::text;
    assert (select to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text)
            from public.ascents a where a.id = public._t_entry_id(v_p, 20)) = v_before -> 'rl17b-tries',
        'FAIL: (RL17b) the release wrote an imported send that the person had switched to not sent (rule 6)';
    assert public._t_on(v_p, 'rl17b-send') = '[{"sent": false, "tries": 2, "imported": true, "deleted": false},
                                               {"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb
       and (select a.sent and a.imported and not a.deleted from public.ascents a
            where a.id = public._t_entry_id(v_p, 11) and a.user_id = v_p),
        'FAIL: (RL17b) the second send of the day did not come in under its id, beside the switched row: ' || public._t_on(v_p, 'rl17b-send')::text;
    assert public._t_on(v_p, 'rl17b-tries') = '[{"sent": false, "tries": 2, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL17b) the tries entry came in as a second row beside the switched row: ' || public._t_on(v_p, 'rl17b-tries')::text;
    assert public._t_on(v_p, 'rl17b-send') = public._t_on(v_c, 'rl17b-send')
       and public._t_on(v_p, 'rl17b-tries') = public._t_on(v_c, 'rl17b-tries'),
        'FAIL: (RL17b) park and release did not leave the logbook that one save of the same entries leaves';
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RL17b) a climb still waits';
    perform public._t_topics();
    raise notice 'PASS: (RL17b) an imported send the person switched to not sent is left exactly as it is by a release whose list does not carry its entry: not taken out for another send of its day, not raised by a tries entry of its day, not written; the logbook ends as one save of the same entries leaves it';
end $$;

-- (RL17c) What (S9c) and (RL17b) rest on. Among a person's marked rows that are not sends, a
-- version-5 id says "came in as a send" and a version-4 id says "a tries row an import made".
-- That holds as long as the import writes a marked row in two ways, and in no third.
-- Read from the functions as the database stores them:
--   • ONE function in `public` puts a row into the logbook or sets the mark: the routine
--     behind the save and the release.
--   • It has two statements that put rows there. One writes the sends, each under the id of
--     its entry; its second half is the only place where the mark is set on a row that is
--     there already, and that row is under the same id. The other writes the tries entries,
--     each under gen_random_uuid(), and nothing else in the routine makes an id.
--   • The id of an entry is made in one place, by a save, as a version-5 uuid. A climb is
--     parked under that id, and the release hands the routine the id a climb waited under.
-- And by looking at every row that one save and one run leave: two sends and two tries
-- entries, one of each waiting first. The waiting climbs are under the version-5 ids of their
-- entries, whatever their kind. In the logbook every send is under a version-5 id and every
-- tries row under a version-4 one, also the tries row that waited under a version-5 id.
do $$
declare
    v_routine text := (select p.prosrc from pg_proc p where p.oid = 'public.logbook_import_bring_in(uuid)'::regprocedure);
    v_save    text := (select p.prosrc from pg_proc p where p.oid = 'public.logbook_import_save(uuid, jsonb, integer)'::regprocedure);
    v_release text := (select p.prosrc from pg_proc p where p.oid = 'public.logbook_import_release_waiting()'::regprocedure);
    v_names   text[];
    v_p       uuid;
    v_got     jsonb;
begin
    select array_agg(p.proname::text order by p.proname::text collate "C") into v_names
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.proname !~ '^_t_'
      and (p.prosrc ~* 'insert\s+into\s+(public\.)?ascents\M' or p.prosrc ~* '\mimported\s*:?=\s*true\M');
    assert v_names = array['logbook_import_bring_in'],
        'FAIL: (RL17c) a function other than the routine puts a row into the logbook or sets the mark: ' || coalesce(v_names::text, 'none does');

    assert (select count(*) from regexp_matches(v_routine, 'insert\s+into\s+(public\.)?ascents\M', 'gi')) = 2
       and (select count(*) from regexp_matches(v_routine, '\mimported\s*:?=\s*true\M', 'gi')) = 1
       and (select count(*) from regexp_matches(v_routine, 'gen_random_uuid|uuid_generate', 'gi')) = 1,
        'FAIL: (RL17c) the routine does not put rows into the logbook in exactly two statements, set the mark on a row that is there in exactly one place, and make an id in exactly one';
    assert v_routine ~ ('insert into public\.ascents \(id, user_id, [^)]*\)\s+select i\.entry_uuid, p_user,[^;]*'
                        'from pg_temp\._logbook_import_climbs i\s+where i\.in_catalog and i\.kind = ''send'' and not i\.there[^;]*'
                        'on conflict \(id\) do update\s+set [^;]*\mimported = true,[^;]*'
                        'where public\.ascents\.user_id = excluded\.user_id\s+and public\.ascents\.deleted\s+and not public\.ascents\.imported'),
        'FAIL: (RL17c) the sends are not written under the id of their entry, by the one statement that also sets the mark on a row that is there under that id';
    assert v_routine ~ ('insert into public\.ascents \(id, user_id, [^)]*\)\s+select gen_random_uuid\(\), p_user,[^;]*'
                        'from pg_temp\._logbook_import_climbs i\s+where i\.in_catalog and i\.kind = ''tries'' and not i\.there\s+on conflict do nothing'),
        'FAIL: (RL17c) the tries entries are not written as new rows under gen_random_uuid()';
    assert v_routine ~ 'insert into public\.logbook_import_waiting\s+\(id, user_id, [^)]*\)\s+select i\.entry_uuid, p_user,',
        'FAIL: (RL17c) a climb is not parked under the id of its entry';
    assert (select count(*) from regexp_matches(v_save, 'gen_random_uuid|uuid_generate', 'gi')) = 1
       and v_save ~ 'extensions\.uuid_generate_v5\(\s*c_namespace, v_secret::text \|\| ''\|'' \|\| v_user::text \|\| ''\|'' \|\| x\.entry_id::text\)',
        'FAIL: (RL17c) a save does not make the id of an entry in one place, as a version-5 uuid';
    assert v_release !~* 'gen_random_uuid|uuid_generate'
       and v_release ~ 'r\.catalog_board,\s+r\.id\s+from public\.logbook_import_releasable r',
        'FAIL: (RL17c) the release makes an id of its own, or does not hand the routine the id a climb waited under';

    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_catalog('rl17c-there');
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'send',  'rl17c-there', '2026-10-10 15:00:00+00', 2),
        public._t_entry(2, 'tries', 'rl17c-there', '2026-10-11 15:00:00+00', 2),
        public._t_entry(3, 'send',  'rl17c-later', '2026-10-10 15:00:00+00', 2),
        public._t_entry(4, 'tries', 'rl17c-later', '2026-10-11 15:00:00+00', 2)));
    assert v_got = '{"result": "ok", "added": 2, "already_there": 0, "waiting": 2, "left_out": 0}'::jsonb,
        'FAIL: (RL17c) the save did not add two climbs and park two: ' || v_got::text;
    assert (select count(*) = 2 and bool_and(substr(w.id::text, 15, 1) = '5')
                   and bool_and(w.id in (public._t_entry_id(v_p, 3), public._t_entry_id(v_p, 4)))
            from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RL17c) a climb does not wait under the version-5 id of its entry';
    perform public._t_catalog('rl17c-later');
    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 2, "added": 2, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL17c) the run did not release and add the two waiting climbs: ' || v_got::text;
    assert (select count(*) = 4 and bool_and(a.imported and not a.deleted)
                   and count(*) filter (where a.sent and substr(a.id::text, 15, 1) = '5') = 2
                   and count(*) filter (where not a.sent and substr(a.id::text, 15, 1) = '4') = 2
            from public.ascents a where a.user_id = v_p),
        'FAIL: (RL17c) after a save and a run, not every imported send is under a version-5 id and every imported tries row under a version-4 one: '
        || (select jsonb_agg(jsonb_build_object('sent', a.sent, 'version', substr(a.id::text, 15, 1), 'problem', a.source_catalog_id)
                             order by a.source_catalog_id, a.sent)
            from public.ascents a where a.user_id = v_p)::text;
    assert (select array_agg(a.id order by a.id) from public.ascents a where a.user_id = v_p and a.sent)
           = (select array_agg(x.id order by x.id) from unnest(array[public._t_entry_id(v_p, 1), public._t_entry_id(v_p, 3)]) as x(id))
       and not exists (select 1 from public.ascents a
                       where a.id in (public._t_entry_id(v_p, 2), public._t_entry_id(v_p, 4))),
        'FAIL: (RL17c) a send is not under the id of its entry, or a tries row is under the id of its entry';
    perform public._t_topics();
    raise notice 'PASS: (RL17c) the import writes a marked row in two ways and no third: one function puts rows into the logbook or sets the mark, in two statements, the sends under the version-5 id of their entry and the tries entries under a random version-4 id; a climb waits under the id of its entry, and after a save and a run every imported send is under a version-5 id and every imported tries row under a version-4 one';
end $$;

-- (RL18) NAMED SAFETY PROPERTY: a climb logged by hand is byte-for-byte unchanged by a release.
-- And the release brings climbs in as a save does, shown at a size and in combinations nobody
-- wrote down. Two people have the same logbook by hand: about a hundred climbs, made up from a
-- fixed seed, on thirty problems over six days, some of them deleted. The same 150 climbs are
-- imported for both, on those problems over those days (sends and tries, several a day, days
-- of the person's that are not UTC days), no two at the same moment.
--   For the first person the catalog lacks every one of the problems: all 150 climbs wait.
--   Then the catalog gets the thirty problems, and the release runs.
--   For the second person the save runs with the problems in the catalog.
-- Afterwards:
--   • every climb of the first person that does not carry the mark is exactly as it was: every
--     column, the place the row is stored at, the transaction that wrote it;
--   • the release did not fail, on the unique index or on anything else, and nothing waits;
--   • the two logbooks are the same, climb for climb: every column but the row's id, its
--     person and its updated_at. A climb that waited and was released is the climb a save
--     would have written;
--   • every imported send, of either person, is under the id of its entry;
--   • a further run writes nothing at all.
do $$
declare
    v_p     uuid;
    v_q     uuid;
    v_who   uuid;
    v_ids   text[];
    v_rows  jsonb;
    v_list  jsonb;
    v_hand  jsonb;
    v_save  jsonb;
    v_got   jsonb;
    v_all   jsonb;
    v_n     bigint;
    v_tries bigint;
begin
    perform public._t_fresh();
    perform setseed(0.5);
    v_p := public._t_person();
    v_q := public._t_person();
    select array_agg('rl18-' || g order by g) into v_ids from generate_series(1, 30) g;

    -- The logbook by hand, written by each person through the API's role. A tries row that
    -- would be a second one for its problem and UTC day is left out, as the unique index has it.
    select jsonb_agg(jsonb_build_object(
               'n', g, 'problem', v_ids[1 + floor(random() * 30)::int],
               'at', '2026-10-08 00:00:00+00'::timestamptz + floor(random() * 8640) * interval '1 minute',
               'tries', 1 + floor(random() * 6)::int, 'stars', floor(random() * 6)::int, 'sent', random() < 0.55) order by g)
    into v_rows from generate_series(1, 110) g;
    foreach v_who in array array[v_p, v_q] loop
        v_n := public._t_as(v_who, format($q$
            insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, problem_grade, voted_grade,
                                        tries, stars, comment, sent, board_layout_id)
            select gen_random_uuid(), %L, h.at, h.problem, 'By hand', '6A', '6A', h.tries, h.stars, 'mine ' || h.n, h.sent, 7
            from jsonb_to_recordset(%L::jsonb) as h(n int, problem text, at timestamptz, tries int, stars int, sent boolean)
            order by h.n
            on conflict do nothing$q$, v_who, v_rows));
        assert v_n between 90 and 110, 'FAIL: (RL18) the logbook by hand was not written: ' || v_n;
        v_n := public._t_as(v_who, 'update public.ascents set deleted = true where public._t_n(comment) % 5 = 0');
        assert v_n > 5, 'FAIL: (RL18) too few climbs by hand were deleted for this block to show much: ' || v_n;
    end loop;

    -- The import. A third of the climbs come with no day_start, a third with the day of
    -- someone two hours ahead of UTC, a third with the day of someone ten hours ahead.
    select jsonb_agg(public._t_entry(e.n, e.kind, e.problem, e.at, e.tries,
               jsonb_build_object(
                   'stars', e.stars, 'comment', 'imported ' || e.n,
                   'day_start', case when e.ahead = 0 then null
                                     else (date_trunc('day', (e.at at time zone 'utc') + e.ahead * interval '1 hour')
                                           - e.ahead * interval '1 hour') at time zone 'utc' end))
           order by e.n)
    into v_list
    from (select g as n,
                 case when random() < 0.55 then 'send' else 'tries' end as kind,
                 v_ids[1 + floor(random() * 30)::int] as problem,
                 '2026-10-08 00:00:00+00'::timestamptz + ((g * 577) % 8640) * interval '1 minute' as at,
                 1 + floor(random() * 6)::int as tries,
                 floor(random() * 6)::int as stars,
                 (array[0, 2, 10])[1 + floor(random() * 3)::int] as ahead
          from generate_series(1, 150) g) e;

    -- The first person: the catalog has none of the problems, and everything waits.
    v_got := public._t_save(public._t_running(v_p), v_list);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 0, "waiting": 150, "left_out": 0}'::jsonb,
        'FAIL: (RL18) the 150 climbs do not all wait: ' || v_got::text;
    perform public._t_catalog(v_ids[g], jsonb_build_object('grade', '6B', 'layout_id', case when g <= 2 then 5 else 7 end))
    from generate_series(1, 30) g;
    -- The second person: the same climbs, saved with the problems in the catalog.
    v_save := public._t_save(public._t_running(v_q), v_list);
    assert v_save ->> 'waiting' = '0' and (v_save ->> 'added')::int >= 20 and (v_save ->> 'already_there')::int >= 20,
        'FAIL: (RL18) the save did not add and skip enough climbs for this block to show much: ' || v_save::text;
    perform public._t_topics();

    v_hand := public._t_by_hand(v_p);
    v_got := public._t_tick();
    assert public._t_by_hand(v_p) = v_hand,
        'FAIL: (RL18) the release wrote a climb the person logged by hand';
    assert v_got ->> 'failed' = '0' and v_got ->> 'busy' = '0' and v_got ->> 'people' = '1' and v_got ->> 'released' = '150'
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RL18) the release did not take all 150 climbs out of the waiting table without a failure: ' || v_got::text;
    assert v_got ->> 'added' = v_save ->> 'added',
        format('FAIL: (RL18) the release added %s climbs where the save of the same climbs added %s', v_got ->> 'added', v_save ->> 'added');
    assert (select jsonb_agg(x.climb order by x.climb)
            from (select to_jsonb(a) - 'id' - 'user_id' - 'updated_at' as climb from public.ascents a where a.user_id = v_p) x)
         = (select jsonb_agg(x.climb order by x.climb)
            from (select to_jsonb(a) - 'id' - 'user_id' - 'updated_at' as climb from public.ascents a where a.user_id = v_q) x),
        'FAIL: (RL18) the logbook after park and release is not, climb for climb, the logbook after a save of the same climbs: '
        || (select count(*) from public.ascents a where a.user_id = v_p) || ' and '
        || (select count(*) from public.ascents a where a.user_id = v_q) || ' climbs';
    assert (select bool_and(a.id = public._t_entry_id(a.user_id, public._t_n(a.comment))) and count(*) >= 40
            from public.ascents a where a.user_id in (v_p, v_q) and a.imported and a.sent),
        'FAIL: (RL18) an imported send is not under the id of its entry';
    select count(*) into v_tries from public.ascents a where a.user_id = v_p and a.imported and not a.sent;
    assert v_tries >= 8, 'FAIL: (RL18) the release added too few tries rows for this block to show much: ' || v_tries;

    v_all := public._t_all();
    assert public._t_tick() = public._t_nothing() and public._t_all() = v_all,
        'FAIL: (RL18) a further run of the release wrote something';
    perform public._t_topics();
    raise notice 'PASS: (RL18) NAMED SAFETY PROPERTY: a climb logged by hand is byte-for-byte unchanged by a release. Over a made-up logbook of % climbs without the mark and 150 waiting climbs, no unmarked row was written and nothing failed; and the logbook after park and release is, climb for climb, the logbook a save of the same climbs leaves (% added, % of them tries rows, % already there)',
        (select count(*) from jsonb_object_keys(v_hand)), v_got ->> 'added', v_tries, v_save ->> 'already_there';
end $$;

-- The release and the removal beside other calls, over real connections, as in (S20) to
-- (S22d): the blocks (RL19), (RM5) and (RM8). Three more helpers, for blocks in which BOTH
-- connections are stopped at once:
-- _t_pid(connection) is the process behind a connection, _t_until_waits(connection, process,
-- kinds) waits until the statement sent on THAT connection is queued behind a lock of one of
-- the kinds, and _t_answer(connection) is _t_two_answer() for either connection.
create function public._t_pid(p_conn text) returns int
    language sql
as $f$ select t.pid from dblink(p_conn, 'select pg_backend_pid()') as t(pid int) $f$;

create function public._t_until_waits(p_conn text, p_pid int, p_kinds text[]) returns void
    language plpgsql
as $f$
declare i int;
begin
    for i in 1 .. 400 loop
        if exists (select 1 from pg_locks l where not l.granted and l.pid = p_pid and l.locktype = any (p_kinds)) then
            return;
        end if;
        if dblink_is_busy(p_conn) = 0 then
            raise exception 'FAIL: the call on connection % did not wait: it ran alongside the open transaction', p_conn;
        end if;
        perform pg_sleep(0.025);
    end loop;
    raise exception 'FAIL: the call on connection % neither finished nor waited behind a lock of kind %', p_conn, p_kinds;
end $f$;

create function public._t_answer(p_conn text) returns text
    language plpgsql
as $f$
declare v jsonb; v_error text;
begin
    select t.v into v from dblink_get_result(p_conn, false) as t(v jsonb);
    v_error := dblink_error_message(p_conn);
    perform * from dblink_get_result(p_conn, false) as t(v jsonb);
    if v_error is not null and v_error <> 'OK' then
        return 'error: ' || v_error;
    end if;
    return 'answered: ' || coalesce(v::text, 'null');
end $f$;

-- (RL19) The release never waits for a person. It takes the lock every call of a person takes
-- (0024's), but it only tries: a person who is in the middle of a call of their own, or of a
-- save, is left for the next run, and everybody else is released meanwhile. Three people each
-- have a climb whose problem is in the catalog. A run takes people in the order of their ids,
-- and ONE holds the lock of the person in the MIDDLE in an open transaction. The release on
-- TWO does not wait: it answers at once, with one person busy and the climbs of the person
-- before and of the person after released. The run went on past the one it left out. That
-- person's climb waits exactly as it did, and nobody is nudged for them. When ONE lets go, the
-- next run releases it.
create table public._t_rl19 (busy uuid, others uuid[]);
do $$
declare v_ids uuid[];
begin
    perform public._t_fresh();
    select array_agg(p.id order by p.id) into v_ids
    from (select public._t_person() as id from generate_series(1, 3)) p;
    insert into public._t_rl19 values (v_ids[2], array[v_ids[1], v_ids[3]]);
    perform public._t_park(p.id, jsonb_build_array(public._t_entry(191, 'send', 'rl19-problem', '2026-10-10 15:00:00+00')))
    from unnest(v_ids) as p(id);
    perform public._t_catalog('rl19-problem');
end $$;
do $$
declare
    r      public._t_rl19 := (select t from public._t_rl19 t);
    v_wait jsonb;
    v_got  text;
begin
    assert (select count(*) filter (where u.id < r.busy) = 1 and count(*) filter (where u.id > r.busy) = 1
            from unnest(r.others) as u(id)),
        'FAIL: (RL19) the person whose lock is held is not the one in the middle';
    select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id) into v_wait
    from public.logbook_import_waiting w where w.user_id = r.busy;
    perform public._t_connect();
    perform dblink_exec('one', 'begin');
    perform * from dblink('one', format('select public.logbook_import_lock_person(%L)::text', r.busy)) as t(x text);
    begin
        select 'answered: ' || t.v::text into v_got
        from dblink('two', 'select public.logbook_import_release_waiting()') as t(v jsonb);
    -- (A wait ends in the 20 seconds' time limit of the connection. `others` does not take in
    -- a cancelled statement, so that is named.)
    exception when query_canceled or others then
        perform dblink_exec('one', 'rollback');
        raise exception 'FAIL: (RL19) the release waited for a person whose lock is held, or failed: %', sqlerrm;
    end;
    assert v_got = 'answered: {"busy": 1, "added": 2, "failed": 0, "people": 2, "put_off": 0, "released": 2}',
        'FAIL: (RL19) beside a person whose lock is held, the release did not answer one person busy and the two others released: ' || v_got;
    assert (select bool_and(public._t_on(o.id, 'rl19-problem') = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb)
            from unnest(r.others) as o(id))
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = any (r.others)),
        'FAIL: (RL19) the run did not go on past the person whose lock was held: the climb of the person before, or of the person after, was not released';
    assert (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id)
            from public.logbook_import_waiting w where w.user_id = r.busy) = v_wait
       and not exists (select 1 from public.ascents a where a.user_id = r.busy),
        'FAIL: (RL19) the climb of the person whose lock was held does not wait exactly as before, or is in the logbook';
    assert (select array_agg(t.topic order by t.topic) from unnest(public._t_topics()) as t(topic))
           = (select array_agg('logbook-import:' || o.id::text order by 'logbook-import:' || o.id::text)
              from unnest(r.others) as o(id)),
        'FAIL: (RL19) what was sent is not exactly one nudge of their own for each of the two people who were released';
    perform dblink_exec('one', 'commit');

    select 'answered: ' || t.v::text into v_got
    from dblink('two', 'select public.logbook_import_release_waiting()') as t(v jsonb);
    assert v_got = 'answered: {"busy": 0, "added": 1, "failed": 0, "people": 1, "put_off": 0, "released": 1}'
       and public._t_on(r.busy, 'rl19-problem') = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = r.busy),
        'FAIL: (RL19) once the lock was let go, the next run did not release the person''s climb: ' || v_got;
    assert public._t_topics() = array['logbook-import:' || r.busy::text],
        'FAIL: (RL19) the run that released the person at last did not send exactly their one nudge';
    perform dblink_disconnect('one');
    perform dblink_disconnect('two');
    raise notice 'PASS: (RL19) the release takes the person''s lock without waiting for it: a person whose lock is held is left for the next run, their climb waiting exactly as before and nobody nudged for them; the run goes on past them, and the people before and after them are released; the next run releases that person''s climb';
end $$;
drop table public._t_rl19;

-- (RL20) Only at READ COMMITTED. The release takes a lock and then decides on what it reads,
-- which is sound only when a statement sees what was committed before it began. Under a frozen
-- snapshot it raises, as the other functions of the import do, and writes nothing.
begin isolation level repeatable read;
do $$
declare
    v_p      uuid := public._t_person();
    v_before jsonb;
    v_got    text;
begin
    -- (The save refuses this isolation level too (S26), so the waiting climb is written by hand.)
    insert into public.logbook_import_waiting (id, user_id, source_catalog_id, layout_id, angle, problem_name, climb)
    values (gen_random_uuid(), v_p, 'rl20-problem', 7, 40, 'A waiting climb',
            '{"kind": "send", "date": "2026-10-10T15:00:00+00:00", "tries": 1, "stars": 0, "voted_grade": "", "comment": ""}');
    perform public._t_catalog('rl20-problem');
    assert exists (select 1 from public.logbook_import_releasable r where r.user_id = v_p),
        'FAIL: (RL20) the waiting climb this block is built on has no problem in the catalog';
    v_before := public._t_all();
    begin
        perform public.logbook_import_release_waiting();
        v_got := 'answered';
    exception when others then
        v_got := sqlstate || ': ' || sqlerrm;
    end;
    assert v_got = '25000: the logbook import must run at READ COMMITTED isolation, not repeatable read',
        'FAIL: (RL20) the release ran at REPEATABLE READ: ' || v_got;
    assert public._t_all() = v_before, 'FAIL: (RL20) a release refused for its isolation level wrote something';
    raise notice 'PASS: (RL20) above READ COMMITTED the release raises instead of deciding on a frozen snapshot, and writes nothing';
end $$;
rollback;

-- (RL21) A run with nothing to release writes nothing: it does not even take a transaction id.
-- That is every run but a few. Here climbs do wait, for problems the catalog lacks, and a
-- problem the catalog has is one nobody waits for.
do $$
declare v_p uuid;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_park(v_p, jsonb_build_array(
        public._t_entry(1, 'send', 'rl21-not-there', '2026-10-10 15:00:00+00'),
        public._t_entry(2, 'tries', null, '2026-10-11 15:00:00+00', 2, jsonb_build_object('hold_key', public._t_key(121)))));
    perform public._t_catalog('rl21-nobody-waits', jsonb_build_object('holds', public._t_holds(1211)));
end $$;
do $$
declare v_got jsonb;
begin
    v_got := public._t_tick();
    assert v_got = public._t_nothing(),
        'FAIL: (RL21) a run with nothing to release did not answer so: ' || v_got::text;
    assert pg_current_xact_id_if_assigned() is null,
        'FAIL: (RL21) a run of the release with nothing to release took a transaction id: it wrote something, or set the quiet flag before it had anything to write';
    raise notice 'PASS: (RL21) a run of the release with waiting climbs and nothing to release writes nothing, and takes no transaction id';
end $$;

-- (RL22) Every run looks at every waiting climb, and each look has to stay cheap. One probe
-- of the catalog's primary key for the climb's catalog id. For a climb that is not found that
-- way, has a fingerprint and has a catalog id, a second probe of that key, which says whether
-- the id is in the catalog, marked deleted. And only for a climb the fingerprint may decide
-- for (no catalog id, or one that is marked deleted), one probe of the index on board, angle
-- and fingerprint, with all three. Postgres can answer the view that way only while the view
-- compares the very expression the index is built on. Read from Postgres' query plan, as in
-- (F4): the tables are tiny here, so the planner is told not to read them whole.
do $$
declare
    v_plan text := '';
    v_line text;
begin
    set local enable_seqscan = off;
    set local enable_bitmapscan = off;
    set local enable_hashjoin = off;
    set local enable_mergejoin = off;
    for v_line in execute 'explain (costs off) select r.user_id, r.catalog_id from public.logbook_import_releasable r' loop
        v_plan := v_plan || v_line || E'\n';
    end loop;
    reset enable_seqscan;
    reset enable_bitmapscan;
    reset enable_hashjoin;
    reset enable_mergejoin;
    assert v_plan ~ 'Index Scan using catalog_problems_pkey on catalog_problems by_id'
       and v_plan ~ 'Index Cond: \(source_catalog_id = w\.source_catalog_id\)',
        'FAIL: (RL22) a waiting climb''s catalog id is not looked up in the catalog''s primary key: ' || v_plan;
    assert v_plan ~ 'Index Scan using catalog_problems_hold_key_idx on catalog_problems k'
       and v_plan ~ 'Index Cond: .*layout_id = w\.layout_id.*angle = w\.angle.*catalog_hold_key\((k\.)?holds\) = w\.hold_key',
        'FAIL: (RL22) a waiting climb''s fingerprint is not looked up in the index with all three of its columns: ' || v_plan;
    assert v_plan ~ 'One-Time Filter: \(\(by_id\.source_catalog_id IS NULL\) AND \(w\.hold_key IS NOT NULL\) AND \(\(NULLIF\(w\.source_catalog_id, ''''::text\) IS NULL\) OR ',
        'FAIL: (RL22) the fingerprint is looked up also for a climb that was found by its catalog id, or that has no fingerprint, or before it is known whether the fingerprint may decide for the climb: ' || v_plan;
    assert v_plan ~ 'Index Scan using catalog_problems_pkey on catalog_problems gone\s+Index Cond: \(source_catalog_id = w\.source_catalog_id\)\s+Filter: deleted',
        'FAIL: (RL22) whether a climb''s catalog id is in the catalog, marked deleted, is not looked up in the catalog''s primary key: ' || v_plan;
    raise notice 'PASS: (RL22) the view the release reads finds a waiting climb''s problem by one probe of the catalog''s primary key; a second probe of that key says whether an id that was not found is marked deleted; and only for a climb the fingerprint may decide for, one probe of the index on board, angle and fingerprint';
end $$;

-- (RL23) A climb the rules cannot apply is never lost. A waiting climb is taken out of the
-- waiting table on its way through the rules, so a climb the rules do not know what to do with
-- (a kind that is neither a send nor a tries entry, tries below 1, stars outside 0 to 5) would
-- leave the waiting table and come in nowhere. The save refuses such a climb before it parks
-- it (S6), so this takes a row written by hand. The routine refuses the list instead: that
-- person's release fails, the row waits as it was, a good climb of the same person waits with
-- it, and another person's climb is released.
do $$
declare
    v_one   uuid;
    v_two   uuid;
    v_a     uuid;
    v_b     uuid;
    v_wait  jsonb;
    v_got   jsonb;
    v_climb jsonb;
begin
    foreach v_climb in array array[
        '{"kind": "repeat", "date": "2026-10-11T15:00:00+00:00", "tries": 1, "stars": 0, "voted_grade": "", "comment": ""}'::jsonb,
        '{"date": "2026-10-11T15:00:00+00:00", "tries": 1, "stars": 0}'::jsonb,
        '{"kind": "send", "date": "2026-10-11T15:00:00+00:00", "tries": 0, "stars": 0, "voted_grade": "", "comment": ""}'::jsonb,
        '{"kind": "tries", "date": "2026-10-11T15:00:00+00:00", "tries": 2, "stars": 6, "voted_grade": "", "comment": ""}'::jsonb,
        '{"kind": "send", "tries": 1, "stars": 0, "voted_grade": "", "comment": ""}'::jsonb] loop
        perform public._t_fresh();
        v_one := public._t_person();
        v_two := public._t_person();
        v_a := least(v_one, v_two);
        v_b := greatest(v_one, v_two);
        perform public._t_park(v_a, jsonb_build_array(public._t_entry(231, 'send', 'rl23-problem', '2026-10-10 15:00:00+00')));
        perform public._t_park(v_b, jsonb_build_array(public._t_entry(231, 'send', 'rl23-problem', '2026-10-10 15:00:00+00')));
        insert into public.logbook_import_waiting (id, user_id, source_catalog_id, layout_id, angle, problem_name, climb, created_at)
        select gen_random_uuid(), v_a, 'rl23-problem', 7, 40, 'Written by hand', v_climb, w.created_at
        from public.logbook_import_waiting w where w.user_id = v_a;
        perform public._t_catalog('rl23-problem');
        select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id) into v_wait
        from public.logbook_import_waiting w where w.user_id = v_a;

        v_got := public._t_tick();
        assert v_got = '{"people": 1, "released": 1, "added": 1, "busy": 0, "failed": 1, "put_off": 0}'::jsonb,
            format('FAIL: (RL23) with a waiting climb that is not well formed (%s), the run did not fail for its person and release the other person''s climb: %s',
                   v_climb, v_got);
        assert (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id)
                from public.logbook_import_waiting w where w.user_id = v_a) = v_wait
           and not exists (select 1 from public.ascents a where a.user_id = v_a),
            format('FAIL: (RL23) a waiting climb that is not well formed (%s) left the waiting table, or took a good climb of its person out or in with it', v_climb);
        assert public._t_on(v_b, 'rl23-problem') = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb,
            'FAIL: (RL23) the other person''s climb was not released';
        delete from public.catalog_problems where source_catalog_id = 'rl23-problem';
    end loop;
    perform public._t_topics();
    raise notice 'PASS: (RL23) a waiting climb the rules cannot apply (five kinds of it) never leaves the waiting table: its person''s release fails as a whole and is counted, and everybody else is released';
end $$;

-- (RL24) The release does not look at requests. A person whose import request is open has
-- their waiting climbs released like anyone else (the removal is what an open request holds
-- back, (RM3)). The request row is left exactly as it is. And the two fit together: when the
-- request's save then carries the same entry, it finds the climb in the logbook under its id,
-- counts it as already there and writes nothing.
do $$
declare
    v_p      uuid;
    v_job    uuid;
    v_rows   jsonb := jsonb_build_array(public._t_entry(241, 'send', 'rl24-problem', '2026-10-10 15:00:00+00', 2));
    v_before jsonb;
    v_got    jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_park(v_p, v_rows);
    perform public._t_catalog('rl24-problem');
    v_job := public._t_running(v_p);
    update public.logbook_import_jobs set stage = 'reading' where id = v_job;
    perform public._t_topics();
    select to_jsonb(j) || jsonb_build_object('ctid', j.ctid::text) into v_before from public.logbook_import_jobs j where j.id = v_job;

    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 1, "added": 1, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL24) a person whose import request is running did not get their waiting climb released: ' || v_got::text;
    assert (select to_jsonb(j) || jsonb_build_object('ctid', j.ctid::text) from public.logbook_import_jobs j where j.id = v_job) = v_before,
        'FAIL: (RL24) the release wrote the person''s request row';
    perform public._t_topics();
    v_before := public._t_all() -> 'ascents';
    v_got := public._t_save(v_job, v_rows);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 1, "waiting": 0, "left_out": 0}'::jsonb
       and public._t_all() -> 'ascents' = v_before,
        'FAIL: (RL24) the save that followed did not find the released climb in the logbook and leave it as it was: ' || v_got::text;
    perform public._t_topics();
    raise notice 'PASS: (RL24) a person whose import request is open has their waiting climbs released all the same, the request row untouched; the request''s save then counts the released climb as already there and writes nothing';
end $$;

-- (RL25) What save by save cannot know, and how the next import puts it right. The release
-- takes a person's waiting climbs in the lists their saves parked ((RL16) says why). It cannot
-- know which of the older climbs a later import still carried, so on four kinds of day it
-- leaves the logbook other than ONE import of the whole logbook would have made it: a total
-- too small, a send missing, or a tries row still standing beside the day's send. On each of
-- them the person's next import, which carries the whole day and finds the problem in the
-- catalog, ends where that one import would have. Nothing the person logged by hand is
-- written on the way.
--   A  two tries entries of one day, parked by two saves (3, then 4): ONE row with the larger,
--      4, not their sum. The next import carries the day's 7 and raises the row (rule 6).
--   B  two sends of one day, parked by two saves, and one send by hand on that day: each list
--      meets the send by hand on its own, so both are passed over. The next import carries
--      both, pairs one with the send by hand and brings the other in (rule 5).
--   C  a tries entry waits, the problem arrives, and an import brings in the day's send (5,
--      the tries in it) before the release has run: the tries entry comes in as a row beside
--      that send. The next import takes the row out (rule 7).
--   D  a send parked by one save (2 tries) and a tries entry of its day parked by a later one
--      (4): the tries entry comes in as a row beside the send. The next import carries the
--      send with the day's 6, raises it (rule 6) and takes the row out (rule 7).
create table public._t_rl25 (person uuid, by_hand jsonb);
do $$
declare v_p uuid;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    insert into public._t_rl25 values (v_p, null);
    -- The first import.
    perform public._t_park(v_p, jsonb_build_array(
        public._t_entry(251, 'tries', 'rl25-a', '2026-10-10 10:00:00+00', 3),
        public._t_entry(253, 'send',  'rl25-b', '2026-10-10 15:00:00+00', 1),
        public._t_entry(255, 'tries', 'rl25-c', '2026-10-10 10:00:00+00', 3),
        public._t_entry(257, 'send',  'rl25-d', '2026-10-10 15:00:00+00', 2)));
end $$;
do $$
declare
    r     public._t_rl25 := (select t from public._t_rl25 t);
    v_got jsonb;
begin
    assert (select max(w.created_at) < now() from public.logbook_import_waiting w where w.user_id = r.person),
        'FAIL: (RL25) the second import does not run in a later transaction than the first';
    -- The second import parks three more climbs.
    perform public._t_park(r.person, jsonb_build_array(
        public._t_entry(252, 'tries', 'rl25-a', '2026-10-10 14:00:00+00', 4),
        public._t_entry(254, 'send',  'rl25-b', '2026-10-10 16:00:00+00', 1),
        public._t_entry(258, 'tries', 'rl25-d', '2026-10-10 11:00:00+00', 4)));
    -- The four problems arrive. The person logs a send of B by hand on that day, and a third
    -- import, before the release has run, brings in the day's send of C.
    perform public._t_catalog('rl25-' || x) from unnest(array['a', 'b', 'c', 'd']) x;
    perform public._t_hand(r.person, 'rl25-b', '2026-10-10 15:30:00+00');
    v_got := public._t_save(public._t_running(r.person), jsonb_build_array(
        public._t_entry(256, 'send', 'rl25-c', '2026-10-10 16:00:00+00', 5)));
    assert v_got = '{"result": "ok", "added": 1, "already_there": 0, "waiting": 0, "left_out": 0}'::jsonb
       and (select count(*) from public.logbook_import_waiting w where w.user_id = r.person) = 7,
        'FAIL: (RL25) the third import did not bring in the send of C and leave the seven climbs waiting: ' || v_got::text;
    update public._t_rl25 set by_hand = public._t_by_hand(r.person);
    perform public._t_topics();
end $$;
do $$
declare
    r     public._t_rl25 := (select t from public._t_rl25 t);
    v_got jsonb;
begin
    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 7, "added": 4, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL25) the run did not release the seven waiting climbs, four of them as rows: ' || v_got::text;
    assert public._t_on(r.person, 'rl25-a') = '[{"sent": false, "tries": 4, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL25) A: two tries entries of one day that two saves parked did not end as one row with the larger total: '
        || public._t_on(r.person, 'rl25-a')::text;
    assert public._t_on(r.person, 'rl25-b') = '[{"sent": true, "tries": 1, "imported": false, "deleted": false}]'::jsonb,
        'FAIL: (RL25) B: two sends of one day that two saves parked were not both passed over for the one send by hand: '
        || public._t_on(r.person, 'rl25-b')::text;
    assert public._t_on(r.person, 'rl25-c') = '[{"sent": false, "tries": 3, "imported": true, "deleted": false},
                                               {"sent": true,  "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL25) C: a tries entry released after an import brought in the day''s send did not come in as a row beside it: '
        || public._t_on(r.person, 'rl25-c')::text;
    assert public._t_on(r.person, 'rl25-d') = '[{"sent": false, "tries": 4, "imported": true, "deleted": false},
                                               {"sent": true,  "tries": 2, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL25) D: a tries entry parked by a later save than the day''s send did not come in as a row beside it: '
        || public._t_on(r.person, 'rl25-d')::text;
    assert public._t_by_hand(r.person) = r.by_hand,
        'FAIL: (RL25) the release wrote a climb the person logged by hand';

    -- The person's next import: the whole logbook, each day as it ended.
    v_got := public._t_save(public._t_running(r.person), jsonb_build_array(
        public._t_entry(251, 'tries', 'rl25-a', '2026-10-10 10:00:00+00', 7),
        public._t_entry(253, 'send',  'rl25-b', '2026-10-10 15:00:00+00', 1),
        public._t_entry(254, 'send',  'rl25-b', '2026-10-10 16:00:00+00', 1),
        public._t_entry(256, 'send',  'rl25-c', '2026-10-10 16:00:00+00', 5),
        public._t_entry(257, 'send',  'rl25-d', '2026-10-10 15:00:00+00', 6)));
    assert v_got = '{"result": "ok", "added": 1, "already_there": 4, "waiting": 0, "left_out": 0}'::jsonb,
        'FAIL: (RL25) the next import did not add the one send that was missing and count the rest as already there: ' || v_got::text;
    assert public._t_on(r.person, 'rl25-a') = '[{"sent": false, "tries": 7, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL25) A: the next import did not raise the tries row to the day''s 7: ' || public._t_on(r.person, 'rl25-a')::text;
    assert public._t_on(r.person, 'rl25-b') = '[{"sent": true, "tries": 1, "imported": false, "deleted": false},
                                               {"sent": true, "tries": 1, "imported": true,  "deleted": false}]'::jsonb
       and (select a.id = public._t_entry_id(r.person, 254) from public.ascents a
            where a.user_id = r.person and a.source_catalog_id = 'rl25-b' and a.imported),
        'FAIL: (RL25) B: the next import did not pass one send over for the send by hand and bring the other in: '
        || public._t_on(r.person, 'rl25-b')::text;
    assert public._t_on(r.person, 'rl25-c') = '[{"sent": false, "tries": 3, "imported": true, "deleted": true},
                                               {"sent": true,  "tries": 5, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL25) C: the next import did not take the tries row out beside the day''s send: ' || public._t_on(r.person, 'rl25-c')::text;
    assert public._t_on(r.person, 'rl25-d') = '[{"sent": false, "tries": 4, "imported": true, "deleted": true},
                                               {"sent": true,  "tries": 6, "imported": true, "deleted": false}]'::jsonb,
        'FAIL: (RL25) D: the next import did not raise the send to the day''s 6 and take the tries row out: '
        || public._t_on(r.person, 'rl25-d')::text;
    assert public._t_by_hand(r.person) = r.by_hand,
        'FAIL: (RL25) the next import wrote a climb the person logged by hand';
    perform public._t_topics();
    raise notice 'PASS: (RL25) what save by save cannot know shows on four kinds of day (the larger of two tries totals, two sends passed over for one send by hand, a tries row beside the day''s send, twice), and the person''s next import ends each of them where one import of the whole logbook would have; no climb logged by hand is written on the way';
end $$;
drop table public._t_rl25;

-- (RL26) At most 50 people in one run. A run is one transaction: it keeps the lock of everyone
-- it has handled, and the rows it wrote for them, until it ends, and a call of such a person's
-- own waits behind it meanwhile. So one run takes at most 50 of the people who have a climb to
-- release, and answers how many more there were ("put_off"): the next runs take those. The 50
-- are picked AT RANDOM among them, anew at every run. A person who is busy counts among the
-- 50, and so does a person whose release fails.
-- 60 people each have one climb whose problem is in the catalog.
--   (a) ONE holds the lock of all 60. A run answers 50 busy and 10 put off, and writes
--       nothing: it does not go on to the other ten for the 50 it found busy.
--   (b) The locks are let go, and not one of the climbs can come in (tries of 0, which the
--       rules refuse: RL23). A run answers 50 failed and 10 put off, and writes nothing.
--   (c) The climbs are put right. The same run, made six times from the same state (each is
--       undone before the next), releases 50 people and puts 10 off every time, and NOT the
--       same ten every time.
--   (d) Runs that are kept: the first releases 50 people and puts 10 off, the second releases
--       those ten and puts nobody off, and the third has nothing to do. The 50 of a run are
--       handled in the order of their ids, which the order of their nudges shows.
create table public._t_rl26 (people uuid[]);
do $$
declare v_ids uuid[];
begin
    perform public._t_fresh();
    select array_agg(p.id order by p.id) into v_ids
    from (select public._t_person() as id from generate_series(1, 60)) p;
    insert into public._t_rl26 values (v_ids);
    perform public._t_park(p.id, jsonb_build_array(public._t_entry(261, 'send', 'rl26-problem', '2026-10-10 15:00:00+00')))
    from unnest(v_ids) as p(id);
    update public.logbook_import_waiting set climb = climb || '{"tries": 0}' where user_id = any (v_ids);
    perform public._t_catalog('rl26-problem');
    assert (select count(distinct r.user_id) from public.logbook_import_releasable r) = 60,
        'FAIL: (RL26) the 60 people do not each have a climb to release: the block is built on that';
end $$;
do $$
declare
    r        public._t_rl26 := (select t from public._t_rl26 t);
    v_before jsonb;
    v_got    text;
    v_run    jsonb;
    v_left   text;
    v_runs   text[] := '{}';
    v_topics text[];
    i        int;
begin
    v_before := public._t_all();
    perform public._t_connect();

    -- (a) Everyone is busy.
    perform dblink_exec('one', 'begin');
    perform * from dblink('one', format('select string_agg(public.logbook_import_lock_person(p.id)::text, %L) '
                                        'from unnest(%L::uuid[]) as p(id)', '', r.people)) as t(x text);
    begin
        select 'answered: ' || t.v::text into v_got
        from dblink('two', 'select public.logbook_import_release_waiting()') as t(v jsonb);
    exception when query_canceled or others then
        perform dblink_exec('one', 'rollback');
        raise exception 'FAIL: (RL26) the release waited for a person whose lock is held, or failed: %', sqlerrm;
    end;
    perform dblink_exec('one', 'rollback');
    assert v_got = 'answered: {"busy": 50, "added": 0, "failed": 0, "people": 0, "put_off": 10, "released": 0}',
        'FAIL: (RL26) with all 60 people busy, a run did not answer 50 busy and 10 put off: a busy person does not count among the 50, or the run takes more than 50: ' || v_got;
    assert public._t_all() = v_before, 'FAIL: (RL26) a run that found everyone busy wrote something';

    -- (b) Everyone fails.
    select 'answered: ' || t.v::text into v_got
    from dblink('two', 'select public.logbook_import_release_waiting()') as t(v jsonb);
    assert v_got = 'answered: {"busy": 0, "added": 0, "failed": 50, "people": 0, "put_off": 10, "released": 0}',
        'FAIL: (RL26) with the release failing for all 60 people, a run did not answer 50 failed and 10 put off: a person whose release fails does not count among the 50, or the run takes more than 50: ' || v_got;
    assert public._t_all() = v_before, 'FAIL: (RL26) a run that failed for everyone wrote something';
    perform dblink_disconnect('one');
    perform dblink_disconnect('two');

    -- (c) The same run, six times from the same state.
    update public.logbook_import_waiting set climb = climb || '{"tries": 1}' where user_id = any (r.people);
    v_before := public._t_all();
    for i in 1 .. 6 loop
        begin
            v_run := public._t_tick();
            select string_agg(w.user_id::text, ',' order by w.user_id) into v_left from public.logbook_import_waiting w;
            raise exception using errcode = 'T0026', message = v_run::text || '|' || coalesce(v_left, '');
        exception when sqlstate 'T0026' then
            v_runs := array_append(v_runs, sqlerrm);
        end;
    end loop;
    assert public._t_all() = v_before, 'FAIL: (RL26) the six runs that were undone left something behind';
    assert (select bool_and(split_part(x.run, '|', 1)::jsonb
                            = '{"people": 50, "released": 50, "added": 50, "busy": 0, "failed": 0, "put_off": 10}'::jsonb
                            and cardinality(string_to_array(split_part(x.run, '|', 2), ',')) = 10)
            from unnest(v_runs) as x(run)),
        'FAIL: (RL26) with 60 people to release, a run did not release exactly 50 and put 10 off: ' || split_part(v_runs[1], '|', 1);
    assert (select count(distinct split_part(x.run, '|', 2)) from unnest(v_runs) as x(run)) > 1,
        'FAIL: (RL26) six runs from the same state put the SAME ten people off: the 50 are not picked at random, and a person no run can do anything for would keep others out for good';

    -- (d) Runs that are kept.
    perform public._t_topics();
    v_run := public._t_tick();
    assert v_run = '{"people": 50, "released": 50, "added": 50, "busy": 0, "failed": 0, "put_off": 10}'::jsonb,
        'FAIL: (RL26) the first run did not release 50 people and put 10 off: ' || v_run::text;
    v_topics := public._t_topics();
    assert cardinality(v_topics) = 50
       and v_topics = (select array_agg('logbook-import:' || p.id::text order by p.id) from unnest(r.people) as p(id)
                       where not exists (select 1 from public.logbook_import_waiting w where w.user_id = p.id)),
        'FAIL: (RL26) the 50 people of the run were not handled in the order of their ids (their nudges are not in that order), or not each of them was nudged once';
    assert (select count(*) from public.logbook_import_waiting w) = 10
       and (select count(*) from public.ascents a where a.imported and a.sent and not a.deleted and a.source_catalog_id = 'rl26-problem') = 50
       and not exists (select 1 from public.logbook_import_waiting w join public.ascents a on a.user_id = w.user_id),
        'FAIL: (RL26) after the first run, not exactly 50 people have their climb in the logbook and the 10 others theirs waiting';
    v_run := public._t_tick();
    assert v_run = '{"people": 10, "released": 10, "added": 10, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL26) the second run did not release the ten people who were put off, and put nobody off: ' || v_run::text;
    assert not exists (select 1 from public.logbook_import_waiting w)
       and (select count(*) = 60 and count(distinct a.user_id) = 60 from public.ascents a
            where a.user_id = any (r.people) and a.imported and a.sent and not a.deleted and a.source_catalog_id = 'rl26-problem'),
        'FAIL: (RL26) after the second run, not every one of the 60 people has their one climb in the logbook';
    v_run := public._t_tick();
    assert v_run = public._t_nothing(), 'FAIL: (RL26) the third run found something to do: ' || v_run::text;
    perform public._t_topics();
    raise notice 'PASS: (RL26) a run takes at most 50 of the people who have a climb to release and answers the rest as put off (60 people: 50 and 10, then 10 and 0, then nothing to do); a busy person and a person whose release fails count among the 50; and the 50 are picked at random, so that six runs from the same state do not put the same ten off';
end $$;
drop table public._t_rl26;

-- (RL26b) With exactly 50 people nobody is put off. And what the pick at random is for: people
-- for whom a run can do nothing do not keep the others out. 50 such people have the LOWEST ids
-- (a run handles its people in the order of their ids). For 25 of them the release fails at
-- every run, and the one climb of each of the other 25 is passed over at every run, because
-- another account holds its id (RL15). Three more people, with the highest ids, have an
-- ordinary climb. Runs in a row release all three: a pick of the first 50 by their ids would
-- never reach them. (A run leaves a given one of the three out with a chance of 3 in 53 at
-- most, so twelve runs miss one of them by chance less than once in 10^14 runs of this file.)
-- The 50 wait exactly as before, and the other account's rows are untouched.
do $$
declare
    v_ids    uuid[];
    v_fail   uuid[];
    v_held   uuid[];
    v_free   uuid[];
    v_holder uuid;
    v_got    jsonb;
    v_wait   jsonb;
    v_theirs jsonb;
    v_n      int;
    v_free_n int;
    v_runs   int := 0;
begin
    perform public._t_fresh();
    select array_agg(p.id order by p.id) into v_ids
    from (select public._t_person() as id from generate_series(1, 50)) p;
    perform public._t_park(p.id, jsonb_build_array(public._t_entry(262, 'send', 'rl26-fifty', '2026-10-10 15:00:00+00')))
    from unnest(v_ids) as p(id);
    perform public._t_catalog('rl26-fifty');
    v_got := public._t_tick();
    assert v_got = '{"people": 50, "released": 50, "added": 50, "busy": 0, "failed": 0, "put_off": 0}'::jsonb
       and not exists (select 1 from public.logbook_import_waiting w),
        'FAIL: (RL26b) with exactly 50 people to release, a run did not release all 50 and put nobody off: ' || v_got::text;

    perform public._t_fresh();
    select array_agg(p.id order by p.id) into v_ids
    from (select public._t_person() as id from generate_series(1, 53)) p;
    v_fail := v_ids[1:25];
    v_held := v_ids[26:50];
    v_free := v_ids[51:53];
    v_holder := public._t_person();
    perform public._t_park(p.id, jsonb_build_array(public._t_entry(263, 'send', 'rl26b-problem', '2026-10-10 15:00:00+00')))
    from unnest(v_ids) as p(id);
    update public.logbook_import_waiting set climb = climb || '{"tries": 0}' where user_id = any (v_fail);
    insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, tries, stars, comment, sent, board_layout_id)
    select w.id, v_holder, '2026-01-01 12:00:00+00', 'a-problem-of-their-own', 'Their own climb', 1, 4, 'their own words', true, 5
    from public.logbook_import_waiting w where w.user_id = any (v_held);
    perform public._t_catalog('rl26b-problem');
    perform public._t_topics();
    select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id) into v_wait
    from public.logbook_import_waiting w where w.user_id = any (v_fail || v_held);
    select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) order by a.id) into v_theirs
    from public.ascents a where a.user_id = v_holder;
    assert jsonb_array_length(v_wait) = 50 and jsonb_array_length(v_theirs) = 25
       and (select count(distinct r.user_id) from public.logbook_import_releasable r) = 53
       and (select bool_and(s.id < f.id) from unnest(v_fail || v_held) as s(id), unnest(v_free) as f(id)),
        'FAIL: (RL26b) not 53 people with a climb to release, the 50 a run can do nothing for with the lowest ids: the block is built on that';

    -- (25 people fail at every run. Their warnings are not what this block is about.)
    set local client_min_messages = error;
    loop
        select count(distinct r.user_id), count(distinct r.user_id) filter (where r.user_id = any (v_free))
        into v_n, v_free_n from public.logbook_import_releasable r;
        exit when v_free_n = 0 or v_runs = 12;
        v_runs := v_runs + 1;
        v_got := public._t_tick();
        if not ((v_got ->> 'put_off')::int = v_n - 50 and (v_got ->> 'busy')::int = 0
                and (v_got ->> 'people')::int = v_free_n - (select count(distinct w.user_id) from public.logbook_import_waiting w
                                                            where w.user_id = any (v_free))
                and (v_got ->> 'released')::int = (v_got ->> 'people')::int and (v_got ->> 'added')::int = (v_got ->> 'people')::int
                and (v_got ->> 'failed')::int <= 25) then
            raise exception 'FAIL: (RL26b) run % of the release, with % people to release of whom % can be released, answered %',
                v_runs, v_n, v_free_n, v_got;
        end if;
    end loop;
    reset client_min_messages;
    assert v_free_n = 0,
        format('FAIL: (RL26b) after %s runs, %s of the three people whose climb can be released still wait: the people a run can do nothing for keep them out', v_runs, v_free_n);
    assert (select bool_and(public._t_on(f.id, 'rl26b-problem') = '[{"sent": true, "tries": 1, "imported": true, "deleted": false}]'::jsonb)
            from unnest(v_free) as f(id)),
        'FAIL: (RL26b) the three people whose climb could be released do not each have it in the logbook';
    assert (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id)
            from public.logbook_import_waiting w) = v_wait,
        'FAIL: (RL26b) the climbs of the 50 people a run can do nothing for do not wait exactly as before';
    assert (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) order by a.id)
            from public.ascents a where a.user_id = v_holder) = v_theirs,
        'FAIL: (RL26b) a run wrote a row of the account that holds the ids';
    perform public._t_topics();
    raise notice 'PASS: (RL26b) with exactly 50 people to release nobody is put off; and 50 people a run can do nothing for (25 whose release fails, 25 whose one climb is passed over for an id another account holds), with the lowest ids, do not keep the three others out: runs in a row release all three (% here), the 50 wait exactly as before',
        v_runs;
end $$;

-- (RL27) The release run by a role that owns the tables and is NO superuser. Everything above
-- ran it as the superuser of this test database, who is refused nothing. On a hosted project
-- the scheduler runs it as the role that applied the migrations: that role owns the tables,
-- the views and the functions, and it is no superuser. So here, inside a transaction that is
-- undone, a role that is no superuser and is not let past row level security is made the
-- owner of every table, view and function in `public` that belongs to no extension, is let
-- into the schema of the broadcasts (as the owner of 0012's functions is on a hosted project),
-- and runs the release: a send and a tries entry of a person in a live session come in, with
-- the mark, and the person's session and their own screen are nudged once each. Nothing in the
-- release needs a right that owning these objects does not give.
begin;
create role _t_owner_only nologin;
grant usage on schema realtime to _t_owner_only;
do $$
declare
    o        record;
    v_p      uuid;
    v_s      uuid;
    v_got    jsonb;
    v_who    text;
    v_sent   jsonb;
    v_want   jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    v_s := public._t_session(v_p, 7);
    perform public._t_park(v_p, jsonb_build_array(
        public._t_entry(271, 'send',  'rl27-problem', '2026-10-10 15:00:00+00', 2),
        public._t_entry(272, 'tries', 'rl27-problem', '2026-10-11 15:00:00+00', 3)));
    perform public._t_catalog('rl27-problem');
    perform public._t_nudges();
    perform set_config('logbook_import.quiet', '', true);
    -- (Two things of this one transaction, which the scheduler's run never meets, because it
    -- is a transaction of its own: the quiet flag of the save that parked the climbs, cleared
    -- above, and that save's list, which belongs to the role that made it and goes here.)
    drop table if exists pg_temp._logbook_import_climbs;

    for o in
        select c.oid::regclass::text as name, case c.relkind when 'v' then 'view' else 'table' end as kind
        from pg_class c
        where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'v')
          and not exists (select 1 from pg_depend d where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype = 'e')
        union all
        select p.oid::regprocedure::text, 'function'
        from pg_proc p
        where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
          and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
    loop
        execute format('alter %s %s owner to _t_owner_only', o.kind, o.name);
    end loop;
    assert (select not r.rolsuper and not r.rolbypassrls from pg_roles r where r.rolname = '_t_owner_only')
       and (select bool_and(c.relowner = '_t_owner_only'::regrole) from pg_class c
            where c.oid in ('public.ascents'::regclass, 'public.logbook_import_waiting'::regclass,
                            'public.catalog_problems'::regclass, 'public.logbook_import_releasable'::regclass))
       and (select bool_and(p.proowner = '_t_owner_only'::regrole) from pg_proc p
            where p.oid in ('public.logbook_import_release_waiting()'::regprocedure, 'public.logbook_import_bring_in(uuid)'::regprocedure,
                            'public.logbook_import_new_list()'::regprocedure, 'public.logbook_import_try_lock_person(uuid)'::regprocedure)),
        'FAIL: (RL27) the role that is to run the release is a superuser, or does not own the tables, the view and the functions: the block is built on that';

    set local role _t_owner_only;
    v_who := current_user;
    v_got := public.logbook_import_release_waiting();
    reset role;

    assert v_who = '_t_owner_only', 'FAIL: (RL27) the release was not run as the owner that is no superuser';
    assert v_got = '{"people": 1, "released": 2, "added": 2, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL27) run by a role that owns the tables and is no superuser, the release did not bring the two climbs in: ' || v_got::text;
    assert public._t_on(v_p, 'rl27-problem') = '[{"sent": true, "tries": 2, "imported": true, "deleted": false},
                                                 {"sent": false, "tries": 3, "imported": true, "deleted": false}]'::jsonb
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RL27) the two climbs are not in the logbook with the mark, or still wait: ' || public._t_on(v_p, 'rl27-problem')::text;
    select jsonb_agg(n order by n ->> 'topic') into v_sent from jsonb_array_elements(public._t_nudges()) n;
    select jsonb_agg(n order by n ->> 'topic') into v_want
    from (values (public._t_one_nudge(v_p, v_s) -> 0), (public._t_import_nudge(v_p))) as w(n);
    assert v_sent = v_want,
        'FAIL: (RL27) the release run by the owner did not send the person''s one session broadcast and one nudge of their own: '
        || coalesce(v_sent::text, '<nothing>');
    raise notice 'PASS: (RL27) run by a role that owns the tables, the views and the functions and is no superuser, as the scheduler''s role is on a hosted project, the release brings a send and a tries entry in with the mark and sends the session broadcast and the person''s own nudge';
end $$;
rollback;

-- (RL28) Nor does a rule of the release read its list once for every climb of the logbook
-- (S28): the release makes its lists with the same function and hands them to the same
-- routine. A person with 2,000 imported climbs, 500 of them tries rows, has 1,000 more that
-- wait, and their problems arrive. The release makes a list of its own, of those 1,000, and
-- goes through it a few dozen times, not once for every tries row the person has.
-- As in (S28) the logbook is built by saves of 99 climbs, so that what the database has on
-- record is from before the person had a climb. And the run ends with a count of its own,
-- having brought 1,000 climbs in (RL29).
-- From here to the end of (RL31) the database's own upkeep leaves the logbook table alone
-- (S28 says why).
alter table public.ascents set (autovacuum_enabled = false);
do $$ begin perform public._t_fresh(); end $$;
analyze public.ascents;
do $$
declare
    c_piece  constant int := 99;      -- climbs to a save while the logbook is built: too few for a count
    c_most   constant int := 100;     -- times the list may be read through
    v_p      uuid;
    v_rows   jsonb;
    v_got    jsonb;
    v_saved  oid;
    v_list   regclass;
    v_from   int := 0;
    v_read   bigint;
begin
    v_p := public._t_person();
    while v_from < 2000 loop
        select jsonb_agg(public._t_entry(n, case when n % 4 = 0 then 'tries' else 'send' end, public._t_problem(),
                                         '2015-01-01 15:00:00+00'::timestamptz + n * interval '1 day', 2) order by n)
        into v_rows from generate_series(v_from + 1, least(v_from + c_piece, 2000)) n;
        v_got := public._t_save(public._t_running(v_p), v_rows);
        assert (v_got ->> 'added')::int = jsonb_array_length(v_rows),
            'FAIL: (RL28) a piece of the logbook this block is built on did not come in: ' || v_got::text;
        v_from := v_from + c_piece;
    end loop;
    assert (select count(*) from public.ascents a where a.user_id = v_p and a.imported and not a.sent) = 500,
        'FAIL: (RL28) the person does not have the 500 imported tries rows this block is built on';

    select jsonb_agg(public._t_entry(10000 + n, case when n % 4 = 0 then 'tries' else 'send' end, 'rl28-' || n,
                                     '2021-01-01 15:00:00+00'::timestamptz + n * interval '1 day', 2) order by n)
    into v_rows from generate_series(1, 1000) n;
    perform public._t_park(v_p, v_rows);
    v_saved := to_regclass('pg_temp._logbook_import_climbs')::oid;
    assert v_saved is not null, 'FAIL: (RL28) the list of the save that parked the climbs is not there, so this block cannot tell it from the release''s';
    perform public._t_catalog('rl28-' || n) from generate_series(1, 1000) n;
    assert not public._t_counted() and public._t_expected(v_p) <= 50,
        format('FAIL: (RL28) the database''s records of the logbook are not old: the table was counted, or the database already expects %s marked climbs of this person. This block shows nothing then',
               public._t_expected(v_p));

    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 1000, "added": 1000, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL28) the release did not bring in the 1,000 climbs whose problems arrived: ' || v_got::text;
    v_list := to_regclass('pg_temp._logbook_import_climbs');
    assert v_list is not null and v_list::oid <> v_saved, 'FAIL: (RL28) the release did not make a list of its own';
    select t.seq_tup_read into v_read from pg_stat_xact_all_tables t where t.relid = v_list;
    assert v_read >= 1000,
        'FAIL: (RL28) the database kept no count of the rows read from the list, so this block shows nothing: ' || coalesce(v_read::text, 'none');
    assert v_read <= c_most::bigint * 1000,
        format('FAIL: (RL28) the release read %s rows from its list of 1,000 climbs by going through it, which is the whole list %s times: a rule reads the list once for every climb of the logbook',
               v_read, v_read / 1000);
    assert public._t_counted(), 'FAIL: (RL28) a run that brought 1,000 climbs in did not count the logbook table again';
    raise notice 'PASS: (RL28) no rule of the release reads its list once for every climb of the logbook: with the database''s records of the logbook old, for a person with 500 imported tries rows, the release of 1,000 waiting climbs went through its list % times; and the run counted the logbook table again', v_read / 1000;
end $$;

-- (RL29) A run counts the logbook table ONCE, at its end, however many people it brought
-- climbs in for. Every person a run has handled stands still until the run ends, and a count
-- reads a sample of the whole table: one for each person would be 50 in a full run.
-- Counted by what a count writes: the database's records of the table, a row for each column.
-- A count made by hand right after the run, of the table as the run left it, says how many
-- rows one count writes.
--   (a) Three people have 100 climbs each to release. One run, one count.
--   (b) One person has two lists of 100 climbs each (two saves parked them). The table is
--       counted before the second list, so that the rules do not run on what the database
--       knew before the first list came in, and once more at the end: two counts.
--   (c) A run that brings 99 climbs in counts nothing.
-- Statistics rows written in this transaction so far.
create function public._t_stat_writes() returns bigint
    language sql
as $f$
    select coalesce(sum(t.n_tup_ins + t.n_tup_upd), 0)::bigint
    from pg_stat_xact_sys_tables t where t.relid = 'pg_catalog.pg_statistic'::regclass
$f$;

do $$
declare
    v_ids  uuid[];
    v_got  jsonb;
    v_run  bigint;
    v_one  bigint;
begin
    perform public._t_fresh();
    select array_agg(p.id) into v_ids from (select public._t_person() as id from generate_series(1, 3)) p;
    perform public._t_park(p.id, (select jsonb_agg(public._t_entry(n, 'send', 'rl29a-' || n,
                                                                    '2021-01-01 15:00:00+00'::timestamptz + n * interval '1 day') order by n)
                                  from generate_series(1, 100) n))
    from unnest(v_ids) as p(id);
    perform public._t_catalog('rl29a-' || n) from generate_series(1, 100) n;
    assert not public._t_counted(), 'FAIL: (RL29a) the logbook table was counted before the run, so this block shows nothing';

    v_run := public._t_stat_writes();
    v_got := public._t_tick();
    v_run := public._t_stat_writes() - v_run;
    assert v_got = '{"people": 3, "released": 300, "added": 300, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL29a) the release did not bring in the 100 climbs of each of the three people: ' || v_got::text;
    v_one := public._t_stat_writes();
    analyze public.ascents;
    v_one := public._t_stat_writes() - v_one;
    assert v_one > 0, 'FAIL: (RL29a) a count of the logbook table wrote no records, so this block shows nothing';
    assert public._t_counted() and v_run = v_one,
        format('FAIL: (RL29a) a run that brought 100 climbs in for each of three people did not count the logbook table exactly once: it wrote %s rows of records, where one count writes %s',
               v_run, v_one);
    raise notice 'PASS: (RL29a) a run that brings 100 climbs in for each of three people counts the logbook table once, at its end';
end $$;

do $$
declare
    v_p    uuid;
    v_got  jsonb;
    v_run  bigint;
    v_one  bigint;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_park(v_p, (select jsonb_agg(public._t_entry(n, 'send', 'rl29b-' || n,
                                                                   '2021-01-01 15:00:00+00'::timestamptz + n * interval '1 day') order by n)
                                 from generate_series(1, 100) n));
    perform public._t_park(v_p, (select jsonb_agg(public._t_entry(n, 'send', 'rl29b-' || n,
                                                                   '2021-01-01 15:00:00+00'::timestamptz + n * interval '1 day') order by n)
                                 from generate_series(101, 200) n));
    -- (Two saves in one transaction show the same moment, and the lists are told apart by the
    -- moment: the second save's climbs are moved a moment on.)
    update public.logbook_import_waiting w set created_at = w.created_at + interval '1 second'
    where w.user_id = v_p and w.source_catalog_id in (select 'rl29b-' || n from generate_series(101, 200) n);
    perform public._t_catalog('rl29b-' || n) from generate_series(1, 200) n;
    assert (select count(distinct r.created_at) from public.logbook_import_releasable r where r.user_id = v_p) = 2,
        'FAIL: (RL29b) the person does not have two lists to release';

    v_run := public._t_stat_writes();
    v_got := public._t_tick();
    v_run := public._t_stat_writes() - v_run;
    assert v_got = '{"people": 1, "released": 200, "added": 200, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL29b) the release did not bring in the person''s two lists of 100 climbs: ' || v_got::text;
    v_one := public._t_stat_writes();
    analyze public.ascents;
    v_one := public._t_stat_writes() - v_one;
    assert v_one > 0 and v_run = 2 * v_one,
        format('FAIL: (RL29b) a run that brought in two lists of 100 climbs of one person did not count the logbook table twice, before the second list and at its end: it wrote %s rows of records, where one count writes %s',
               v_run, v_one);
    raise notice 'PASS: (RL29b) a run counts the logbook table before a further list of a person whose list before it brought 100 climbs in, and once more at its end';
end $$;

do $$
declare
    v_p    uuid;
    v_got  jsonb;
    v_run  bigint;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_park(v_p, (select jsonb_agg(public._t_entry(n, 'send', 'rl29c-' || n,
                                                                   '2021-01-01 15:00:00+00'::timestamptz + n * interval '1 day') order by n)
                                 from generate_series(1, 99) n));
    perform public._t_catalog('rl29c-' || n) from generate_series(1, 99) n;
    v_run := public._t_stat_writes();
    v_got := public._t_tick();
    v_run := public._t_stat_writes() - v_run;
    assert v_got = '{"people": 1, "released": 99, "added": 99, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL29c) the release did not bring in the 99 climbs: ' || v_got::text;
    assert not public._t_counted() and v_run = 0,
        'FAIL: (RL29c) a run that brought 99 climbs in counted the logbook table again';
    raise notice 'PASS: (RL29c) a run that brings 99 climbs in does not count the logbook table again';
end $$;

-- (RL30) The count never holds a run back. Connection ONE holds the lock on the logbook table
-- that a count needs. A run on TWO that brings 100 climbs in answers all the same, without
-- waiting: it leaves the count out. (Were it to wait, TWO would give up after 20 seconds and
-- this block would fail.)
do $$
declare v_p uuid;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_park(v_p, (select jsonb_agg(public._t_entry(n, 'send', 'rl30-' || n,
                                                                   '2021-01-01 15:00:00+00'::timestamptz + n * interval '1 day') order by n)
                                 from generate_series(1, 100) n));
    perform public._t_catalog('rl30-' || n) from generate_series(1, 100) n;
end $$;
do $$
declare v_got text;
begin
    perform public._t_connect();
    perform dblink_exec('one', 'begin');
    perform dblink_exec('one', 'lock table public.ascents in share update exclusive mode');
    begin
        select 'answered: ' || t.v::text into v_got
        from dblink('two', 'select public.logbook_import_release_waiting()') as t(v jsonb);
    exception when query_canceled or others then
        perform dblink_exec('one', 'rollback');
        raise exception 'FAIL: (RL30) the release waited for the lock a count needs, or failed: %', sqlerrm;
    end;
    assert exists (select 1 from pg_locks l where l.locktype = 'relation' and l.relation = 'public.ascents'::regclass
                     and l.mode = 'ShareUpdateExclusiveLock' and l.granted and l.pid <> pg_backend_pid()),
        'FAIL: (RL30) the first connection no longer held its lock on the logbook table when the run ended, so this block shows nothing';
    perform dblink_exec('one', 'rollback');
    assert v_got = 'answered: {"busy": 0, "added": 100, "failed": 0, "people": 1, "put_off": 0, "released": 100}',
        'FAIL: (RL30) with the logbook table busy, the run did not bring the 100 climbs in: ' || v_got;
    perform dblink_disconnect('one');
    perform dblink_disconnect('two');
    raise notice 'PASS: (RL30) while something else holds the lock a count of the logbook table needs, a run that brings 100 climbs in answers without waiting and leaves the count out';
end $$;

-- (RL31) A count that fails does not fail the run, or anyone in it: the climbs of the run are
-- in, and nobody is counted as failed. (S29e says how a count is made to fail.)
do $$
declare
    v_other uuid;
    v_p     uuid;
    v_row   uuid;
    v_got   jsonb;
begin
    perform public._t_fresh();
    v_other := public._t_person();
    v_p := public._t_person();
    v_got := public._t_save(public._t_running(v_other), jsonb_build_array(
        public._t_entry(1, 'send', public._t_problem(), '2014-06-01 15:00:00+00')));
    select a.id into strict v_row from public.ascents a where a.user_id = v_other;
    perform public._t_park(v_p, (select jsonb_agg(public._t_entry(n, 'send', 'rl31-' || n,
                                                                   '2021-01-01 15:00:00+00'::timestamptz + n * interval '1 day') order by n)
                                 from generate_series(1, 100) n));
    perform public._t_catalog('rl31-' || n) from generate_series(1, 100) n;
    perform public._t_count_breaks(v_row);
    assert public._t_count_now() = 'a count that fails, made for this test',
        'FAIL: (RL31) a count of the logbook table does not fail here, so this block shows nothing: ' || public._t_count_now();

    v_got := public._t_tick();
    assert v_got = '{"people": 1, "released": 100, "added": 100, "busy": 0, "failed": 0, "put_off": 0}'::jsonb,
        'FAIL: (RL31) with a count that fails, the run did not bring the 100 climbs in, or counted the person as failed: ' || v_got::text;
    assert (select count(*) from public.ascents a where a.user_id = v_p and a.imported) = 100
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RL31) the 100 climbs are not in the logbook, or still wait';
    perform public._t_count_mends();
    raise notice 'PASS: (RL31) where the count of the logbook table fails, a run brings its climbs in all the same and counts nobody as failed';
end $$;

alter table public.ascents reset (autovacuum_enabled);

-- ─────────────────────────────────────────────────────────────────────────────
-- (RM) Removing imported climbs: public.remove_imported_climbs().
--
-- A signed-in person takes every climb an import brought into THEIR logbook out again, and
-- with them every climb of theirs that waits. A climb that carries the mark is deleted (the
-- logbook's kind of deleting: the row stays, marked deleted), loses the mark and loses its
-- comment. What the person logged by hand is not touched. The function takes no argument: the
-- logbook is the caller's, and nobody else's can be named.
-- Every block calls it as the app does: as a signed-in account, through the API's role.

-- The removal, called by a signed-in person.
create function public._t_remove(p_person uuid) returns jsonb
    language sql
as $f$ select public._t_ask(p_person, 'select public.remove_imported_climbs()') $f$;

-- (RM0) What is there: ONE function of that name, with no argument, to jsonb. It runs with its
-- owner's rights (a person may write neither the mark nor a waiting climb nor a request row),
-- with an empty search_path, and it carries a statement timeout of its own, as the save does
-- and for the same reason (S0). PUBLIC and anon may not execute it; a signed-in account may.
-- A caller with no user id is answered `not_signed_in` and changes nothing: a signed-in role
-- without an id, and anon and the service role once they are handed EXECUTE (anon is stopped at
-- the grant before that; the service role holds EXECUTE on a hosted project and has no id).
do $$
declare
    v_p      uuid;
    v_before jsonb;
    v_got    jsonb;
    v_text   text;
    v_role   text;
begin
    perform public._t_fresh();
    assert to_regprocedure('public.remove_imported_climbs()') is not null,
        'FAIL: (RM0) there is no public.remove_imported_climbs()';
    assert (select count(*) from pg_proc p
            where p.pronamespace = 'public'::regnamespace and p.proname = 'remove_imported_climbs') = 1,
        'FAIL: (RM0) there is more than one remove_imported_climbs';
    assert (select p.prorettype = 'jsonb'::regtype and p.provolatile = 'v' and p.pronargs = 0
            from pg_proc p where p.oid = 'public.remove_imported_climbs()'::regprocedure),
        'FAIL: (RM0) remove_imported_climbs is not a volatile function of no argument to jsonb';
    assert (select p.prosecdef
                   and p.proowner = (select c.relowner from pg_class c where c.oid = 'public.ascents'::regclass)
            from pg_proc p where p.oid = 'public.remove_imported_climbs()'::regprocedure),
        'FAIL: (RM0) remove_imported_climbs does not run with the rights of the owner of the logbook''s table';
    assert (select p.proconfig = array['search_path=""', 'statement_timeout=120s']
            from pg_proc p where p.oid = 'public.remove_imported_climbs()'::regprocedure),
        'FAIL: (RM0) the settings of remove_imported_climbs are not an empty search_path and a statement timeout of 120 seconds: '
        || coalesce((select p.proconfig::text from pg_proc p where p.oid = 'public.remove_imported_climbs()'::regprocedure), '<none>');
    assert not has_function_privilege('anon', 'public.remove_imported_climbs()', 'execute')
       and not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                       where p.oid = 'public.remove_imported_climbs()'::regprocedure and a.grantee = 0),
        'FAIL: (RM0) PUBLIC or anon holds EXECUTE on remove_imported_climbs';
    assert has_function_privilege('authenticated', 'public.remove_imported_climbs()', 'execute'),
        'FAIL: (RM0) a signed-in account may not execute remove_imported_climbs';

    -- A person with an imported climb and a waiting one: what a call with no user id could harm.
    v_p := public._t_person();
    perform public._t_catalog('rm0-problem');
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'send', 'rm0-problem', '2026-10-10 15:00:00+00'),
        public._t_entry(2, 'send', 'rm0-not-there', '2026-10-11 15:00:00+00')));
    perform public._t_topics();
    v_before := public._t_all();

    v_got := public._t_remove(null);
    assert v_got = '{"result": "not_signed_in"}'::jsonb,
        'FAIL: (RM0) a signed-in role with no user id was not answered not_signed_in: ' || v_got::text;
    set local role anon;
    begin
        v_got := public.remove_imported_climbs();
        raise exception 'FAIL: (RM0) anon was not stopped at the grant: %', v_got;
    exception when insufficient_privilege then null;
    end;
    reset role;
    grant execute on function public.remove_imported_climbs() to anon, service_role;
    foreach v_role in array array['anon', 'service_role'] loop
        execute format('set local role %I', v_role);
        v_got := public.remove_imported_climbs();
        reset role;
        assert v_got = '{"result": "not_signed_in"}'::jsonb,
            format('FAIL: (RM0) with EXECUTE handed to it, %s was not answered not_signed_in: %s', v_role, v_got);
    end loop;
    revoke execute on function public.remove_imported_climbs() from anon, service_role;
    assert public._t_all() = v_before,
        'FAIL: (RM0) a removal by a caller with no user id changed something';
    assert not has_function_privilege('anon', 'public.remove_imported_climbs()', 'execute')
       and not has_function_privilege('service_role', 'public.remove_imported_climbs()', 'execute'),
        'FAIL: (RM0) the test left its grants behind';
    raise notice 'PASS: (RM0) one remove_imported_climbs(): SECURITY DEFINER as the owner of the logbook''s table, an empty search_path, its own statement timeout of 120 seconds; closed to PUBLIC and anon, open to a signed-in caller; a caller with no user id is answered not_signed_in and changes nothing';
end $$;

-- (RM1) and (RM2) What a removal does, and what it leaves alone. The person has
--   • by hand: a send, a tries row and a climb they deleted;
--   • from an import: a send, a send they have deleted since (it keeps its mark), a tries row,
--     and a tries row they added a try to, which made it their own (M5): it has no mark;
--   • two climbs that wait;
--   • three requests: the import above, a second one that added nothing, and one that failed.
-- The removal runs in a later transaction, so that a stamp it leaves can be told from the ones
-- that were there.
--   (RM1) Every climb that carried the mark is deleted and has lost the mark, also the one the
--         person had deleted already. Nothing else of those rows changed but their comment
--         (RM2) and updated_at, which 0002's trigger stamps so that the app's sync sees the
--         rows go. The waiting climbs are gone. Both requests that succeeded are stamped as
--         removed; the one that failed is not. Every climb without the mark (those by hand,
--         and the one the person made their own) is exactly as it was: every column, its
--         updated_at among them, the place the row is stored at, the transaction that wrote
--         it. The answer counts what left the logbook, 2, and what waited, 2.
--   (RM2) NAMED SAFETY PROPERTY: a removed climb keeps no comment text. Not one of the three
--         rows, and nothing else of the person's, holds a word an import brought. The
--         comments the person wrote on their own climbs are as they were.
create table public._t_rm1 (person uuid, job_one uuid, job_two uuid, job_failed uuid, by_hand jsonb, marked jsonb);
do $$
declare
    v_p   uuid;
    v_one uuid;
    v_two uuid;
    v_bad uuid := gen_random_uuid();
    v_got jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_catalog('rm1-' || x) from unnest(array['hand', 'send', 'deleted', 'tries', 'own']) x;
    perform public._t_hand(v_p, 'rm1-hand', '2026-10-01 10:00:00+00', true, 2);
    perform public._t_hand(v_p, 'rm1-hand', '2026-10-02 10:00:00+00', false, 3);
    perform public._t_as(v_p, format('update public.ascents set deleted = true where id = %L',
                                     public._t_hand(v_p, 'rm1-hand', '2026-10-03 10:00:00+00')));
    insert into public.logbook_import_jobs (id, user_id, status, code, finished_at)
    values (v_bad, v_p, 'failed', 'login_rejected', now());

    v_one := public._t_running(v_p);
    v_got := public._t_save(v_one, jsonb_build_array(
        public._t_entry(1, 'send',  'rm1-send',      '2026-10-10 15:00:00+00', 2, '{"stars": 4, "comment": "words an import brought: a send"}'),
        public._t_entry(2, 'send',  'rm1-deleted',   '2026-10-10 16:00:00+00', 1, '{"comment": "words an import brought: deleted by the person"}'),
        public._t_entry(3, 'tries', 'rm1-tries',     '2026-10-10 17:00:00+00', 4, '{"comment": "words an import brought: a tries row"}'),
        public._t_entry(4, 'tries', 'rm1-own',       '2026-10-10 18:00:00+00', 2, '{"comment": "words an import brought: made their own"}'),
        public._t_entry(5, 'send',  'rm1-not-there', '2026-10-11 15:00:00+00', 1, '{"comment": "words an import brought: waiting"}'),
        public._t_entry(6, 'tries', 'rm1-nor-this',  '2026-10-11 16:00:00+00', 2, '{"comment": "words an import brought: waiting too"}')));
    assert v_got = '{"result": "ok", "added": 4, "already_there": 0, "waiting": 2, "left_out": 0}'::jsonb,
        'FAIL: (RM1) the import this block is built on did not add four climbs and park two: ' || v_got::text;
    assert public._t_as(v_p, format('update public.ascents set deleted = true where id = %L', public._t_entry_id(v_p, 2))) = 1
       and public._t_as(v_p, $q$update public.ascents set tries = 3, comment = 'my own words on a row I made mine'
                                where source_catalog_id = 'rm1-own'$q$) = 1,
        'FAIL: (RM1) the person could not delete an imported send and add a try to an imported tries row';
    v_two := public._t_running(v_p);
    v_got := public._t_save(v_two, '[]'::jsonb);
    assert (select count(*) filter (where a.imported) = 3 and count(*) filter (where a.imported and a.deleted) = 1
                   and count(*) filter (where not a.imported) = 4
            from public.ascents a where a.user_id = v_p),
        'FAIL: (RM1) the person does not have three marked climbs, one of them deleted, and four without the mark';
    insert into public._t_rm1
    select v_p, v_one, v_two, v_bad, public._t_by_hand(v_p),
           (select jsonb_object_agg(a.id, to_jsonb(a) - 'deleted' - 'imported' - 'comment' - 'updated_at')
            from public.ascents a where a.user_id = v_p and a.imported);
    perform public._t_topics();
end $$;
do $$
declare
    r     public._t_rm1 := (select t from public._t_rm1 t);
    v_got jsonb;
    v_ids uuid[];
begin
    select array_agg(k::uuid) into v_ids from jsonb_object_keys(r.marked) k;
    assert (select max(a.updated_at) < now() from public.ascents a where a.user_id = r.person)
       and (select max(j.finished_at) < now() from public.logbook_import_jobs j where j.user_id = r.person),
        'FAIL: (RM1) the removal does not run in a later transaction than the imports';

    v_got := public._t_remove(r.person);
    assert v_got = '{"result": "ok", "removed": 2, "waiting_removed": 2}'::jsonb,
        'FAIL: (RM1) the removal did not answer two climbs removed from the logbook and two waiting climbs removed: ' || v_got::text;
    assert (select count(*) = 3 and bool_and(a.deleted) and bool_and(not a.imported)
            from public.ascents a where a.id = any (v_ids)),
        'FAIL: (RM1) not every climb that carried the mark is deleted and without the mark, the one the person had deleted already included';
    assert not exists (select 1 from public.ascents a where a.user_id = r.person and a.imported),
        'FAIL: (RM1) a climb of the person still carries the mark';
    assert (select jsonb_object_agg(a.id, to_jsonb(a) - 'deleted' - 'imported' - 'comment' - 'updated_at')
            from public.ascents a where a.id = any (v_ids)) = r.marked,
        'FAIL: (RM1) the removal changed more of a removed climb than deleted, the mark, the comment and updated_at';
    assert (select bool_and(a.updated_at = now()) from public.ascents a where a.id = any (v_ids)),
        'FAIL: (RM1) 0002''s trigger did not stamp a removed climb: the app''s sync would not see it go';
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id = r.person),
        'FAIL: (RM1) a climb of the person still waits';
    assert (select j.removed_at = now() from public.logbook_import_jobs j where j.id = r.job_one)
       and (select j.removed_at = now() from public.logbook_import_jobs j where j.id = r.job_two)
       and (select j.removed_at is null from public.logbook_import_jobs j where j.id = r.job_failed),
        'FAIL: (RM1) the two requests that succeeded are not both stamped as removed, or the one that failed is';
    assert (select count(*) from jsonb_object_keys(r.by_hand)) = 4
       and (select jsonb_object_agg(e.key, e.value) from jsonb_each(public._t_by_hand(r.person)) e where r.by_hand ? e.key) = r.by_hand,
        'FAIL: (RM1) the removal wrote a climb without the mark: one logged by hand, or the tries row the person had made their own';
    raise notice 'PASS: (RM1) a removal deletes every climb that carried the mark and takes the mark off (2 that were in the logbook, 1 the person had deleted), stamps them for the app''s sync and changes nothing else of them but the comment; it deletes the waiting climbs and stamps the requests that succeeded; every climb without the mark is byte-for-byte as it was, its updated_at included';

    assert not exists (select 1 from public.ascents a where a.id = any (v_ids) and a.comment <> ''),
        'FAIL: (RM2) a removed climb kept comment text: '
        || (select string_agg(a.comment, ' | ') from public.ascents a where a.id = any (v_ids) and a.comment <> '');
    assert not exists (select 1 from public.ascents a where a.user_id = r.person and to_jsonb(a)::text like '%words an import brought%')
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = r.person)
       and not exists (select 1 from public.logbook_import_jobs j where j.user_id = r.person and to_jsonb(j)::text like '%words an import brought%'),
        'FAIL: (RM2) words an import brought are still held for the person after the removal';
    assert (select count(*) from public.ascents a where a.user_id = r.person and a.comment = 'my own words') = 3
       and (select a.comment = 'my own words on a row I made mine' and not a.deleted and a.tries = 3
            from public.ascents a where a.user_id = r.person and a.source_catalog_id = 'rm1-own'),
        'FAIL: (RM2) the removal touched a comment the person wrote on a climb of their own';
    raise notice 'PASS: (RM2) NAMED SAFETY PROPERTY: a removed climb keeps no comment text. None of the removed rows has a comment, no word an import brought is left for the person in the logbook, the waiting table or the request rows, and the comments on climbs logged by hand, and on the row the person made their own, are untouched';
end $$;
drop table public._t_rm1;

-- (RM3) Not while a request is open. A removal while an import request of the person's waits
-- or runs is not an error: it answers `open_request`, and changes nothing at all. (A request
-- that runs may be saving at that very moment.) Once the request has ended, the removal goes
-- through.
do $$
declare
    v_p      uuid;
    v_job    uuid;
    v_status text;
    v_before jsonb;
    v_got    jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_catalog('rm3-problem');
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'send', 'rm3-problem', '2026-10-10 15:00:00+00', 1, '{"comment": "still here"}'),
        public._t_entry(2, 'send', 'rm3-not-there', '2026-10-11 15:00:00+00')));
    assert v_got ->> 'added' = '1' and v_got ->> 'waiting' = '1', 'FAIL: (RM3) the import this block is built on: ' || v_got::text;

    foreach v_status in array array['queued', 'running'] loop
        v_job := gen_random_uuid();
        insert into public.logbook_import_jobs (id, user_id, status, stage, claimed_at, heartbeat_at)
        values (v_job, v_p, v_status,
                case v_status when 'running' then 'saving' end,
                case v_status when 'running' then now() end, case v_status when 'running' then now() end);
        perform public._t_topics();
        perform set_config('logbook_import.quiet', '', true);
        v_before := public._t_all();
        v_got := public._t_remove(v_p);
        assert v_got = '{"result": "open_request"}'::jsonb,
            format('FAIL: (RM3) a removal while a request is %s was not answered open_request: %s', v_status, v_got);
        assert public._t_all() = v_before,
            format('FAIL: (RM3) a removal while a request is %s changed something', v_status);
        assert coalesce(current_setting('logbook_import.quiet', true), '') = '',
            format('FAIL: (RM3) a removal that was refused while a request is %s set the quiet flag', v_status);
        update public.logbook_import_jobs set status = 'canceled', stage = null, finished_at = now() where id = v_job;
    end loop;
    perform public._t_topics();

    v_got := public._t_remove(v_p);
    assert v_got = '{"result": "ok", "removed": 1, "waiting_removed": 1}'::jsonb
       and (select a.deleted and not a.imported and a.comment = '' from public.ascents a where a.id = public._t_entry_id(v_p, 1)),
        'FAIL: (RM3) once no request was open, the removal did not go through: ' || v_got::text;
    perform public._t_topics();
    raise notice 'PASS: (RM3) a removal while a request of the person''s waits or runs answers open_request and changes nothing; once the request has ended it goes through';
end $$;

-- (RM4) An import after a removal starts clean: every climb comes back. Five climbs were
-- imported, and the person then deleted one send by hand and wrote stars and words of their own
-- on another. They remove imported climbs, and import again:
--   • the send comes back live and marked, under its id, AS THE IMPORT CARRIES IT: the stars
--     and the words the person had put on it went with the removal;
--   • the send the person had deleted by hand BEFORE the removal comes back as well. The
--     removal took its mark, and a save brings back a deleted climb without the mark;
--   • the tries entry comes in as a NEW row under a new random id. The row the removal deleted
--     stays as it is;
--   • the climb on a problem the catalog lacks waits again;
--   • a send the person has logged by hand since the removal is passed over, as always.
do $$
declare
    v_p    uuid;
    v_rows jsonb;
    v_old  uuid;
    v_hand uuid;
    v_got  jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_catalog('rm4-' || x) from unnest(array['kept', 'deleted', 'tries', 'by-hand-since']) x;
    v_rows := jsonb_build_array(
        public._t_entry(1, 'send',  'rm4-kept',          '2026-10-10 15:00:00+00', 2, '{"stars": 4, "comment": "as the import carries it"}'),
        public._t_entry(2, 'send',  'rm4-deleted',       '2026-10-10 16:00:00+00', 1, '{"comment": "deleted by hand before the removal"}'),
        public._t_entry(3, 'tries', 'rm4-tries',         '2026-10-10 17:00:00+00', 4),
        public._t_entry(4, 'send',  'rm4-by-hand-since', '2026-10-10 18:00:00+00', 1),
        public._t_entry(5, 'send',  'rm4-not-there',     '2026-10-11 15:00:00+00', 1));
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 4, "already_there": 0, "waiting": 1, "left_out": 0}'::jsonb,
        'FAIL: (RM4) the first import did not add four climbs and park one: ' || v_got::text;
    assert public._t_as(v_p, format('update public.ascents set deleted = true where id = %L', public._t_entry_id(v_p, 2))) = 1
       and public._t_as(v_p, format('update public.ascents set stars = 1, comment = %L where id = %L',
                                    'words of my own on an imported send', public._t_entry_id(v_p, 1))) = 1,
        'FAIL: (RM4) the person could not delete one imported send and edit another';
    select a.id into v_old from public.ascents a where a.user_id = v_p and not a.sent;

    v_got := public._t_remove(v_p);
    assert v_got = '{"result": "ok", "removed": 3, "waiting_removed": 1}'::jsonb,
        'FAIL: (RM4) the removal did not remove the three climbs still in the logbook and the one waiting: ' || v_got::text;
    assert not exists (select 1 from public.ascents a where a.user_id = v_p and (a.imported or not a.deleted or a.comment <> '')),
        'FAIL: (RM4) after the removal a climb of the person is not deleted, or has the mark or a comment';
    v_hand := public._t_hand(v_p, 'rm4-by-hand-since', '2026-10-10 18:05:00+00');
    perform public._t_topics();

    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got = '{"result": "ok", "added": 3, "already_there": 1, "waiting": 1, "left_out": 0}'::jsonb,
        'FAIL: (RM4) the import after the removal did not add three climbs, pass one over and park one: ' || v_got::text;
    assert (select a.sent and a.imported and not a.deleted and a.stars = 4 and a.tries = 2 and a.comment = 'as the import carries it'
            from public.ascents a where a.id = public._t_entry_id(v_p, 1) and a.user_id = v_p),
        'FAIL: (RM4) a removed send did not come back live and marked under its id, as the import carries it';
    assert (select a.sent and a.imported and not a.deleted and a.comment = 'deleted by hand before the removal'
            from public.ascents a where a.id = public._t_entry_id(v_p, 2) and a.user_id = v_p),
        'FAIL: (RM4) the send the person had deleted by hand before the removal did not come back';
    assert public._t_on(v_p, 'rm4-tries') = '[{"sent": false, "tries": 4, "imported": true,  "deleted": false},
                                              {"sent": false, "tries": 4, "imported": false, "deleted": true}]'::jsonb
       and (select a.id <> v_old from public.ascents a where a.user_id = v_p and a.source_catalog_id = 'rm4-tries' and not a.deleted),
        'FAIL: (RM4) the tries entry did not come in as a new row under a new id, beside the row the removal deleted: '
        || public._t_on(v_p, 'rm4-tries')::text;
    assert public._t_on(v_p, 'rm4-by-hand-since') = '[{"sent": true, "tries": 1, "imported": false, "deleted": true},
                                                      {"sent": true, "tries": 1, "imported": false, "deleted": false}]'::jsonb
       and (select not a.deleted from public.ascents a where a.id = v_hand)
       and (select a.deleted and a.comment = '' from public.ascents a where a.id = public._t_entry_id(v_p, 4)),
        'FAIL: (RM4) a send the person logged by hand after the removal did not keep the removed send out: '
        || public._t_on(v_p, 'rm4-by-hand-since')::text;
    assert (select count(*) = 1 and bool_and(w.id = public._t_entry_id(v_p, 5)) from public.logbook_import_waiting w where w.user_id = v_p),
        'FAIL: (RM4) the climb on a problem the catalog lacks does not wait again';
    perform public._t_topics();
    raise notice 'PASS: (RM4) an import after a removal brings every climb back: the sends live and marked under their ids, as the import carries them, the one the person had deleted by hand before the removal included; the tries entry as a new row; the waiting climb waits again; a send logged by hand since the removal is passed over';
end $$;

-- A test-only trigger on the logbook, for stopping a call in the middle of its writes: a row
-- whose comment says so, new or old, waits until this file lets go of lock 2222. It is there
-- for the blocks (RM5) and (RM8), does nothing in the two between them, and is taken away
-- after (RM8).
create function public._t_stop_here() returns trigger
    language plpgsql
as $f$
begin
    if new.comment = 'stops here' or (tg_op = 'UPDATE' and old.comment = 'stops here') then
        perform pg_advisory_xact_lock(2222);
    end if;
    return new;
end $f$;
create trigger _t_stop_here before insert or update on public.ascents
    for each row execute function public._t_stop_here();

-- (RM5) A removal and a release at once, in either order: afterwards the person has no climb
-- that is both marked and in the logbook, and no climb that waits. Both take the person's lock
-- first (0024's), so that one can never run between the steps of the other.
--   1. The release is at work on the person (stopped in the middle of its writes, on ONE) when
--      their removal arrives on TWO. The removal WAITS, and for the person's lock: not for a
--      row the release happens to hold. Meanwhile nothing of the person has changed for anyone
--      else. Let go, the release brings the climb in, and the removal then takes it out again.
--      Without the lock the removal would look for marked climbs before the release had
--      written this one, find none, and leave it in the logbook, marked.
--   2. The removal is at work on a second person (stopped in the middle, on ONE) when the
--      release runs on TWO. The release does NOT wait: it answers at once that one person is
--      busy, and leaves them alone. Let go, the removal deletes the person's imported climb
--      and the climb that waited, whose problem is in the catalog. A further run finds
--      nothing.
create table public._t_rm5 (first uuid, second uuid);
do $$
declare
    v_one uuid;
    v_two uuid;
    v_got jsonb;
begin
    perform public._t_fresh();
    v_one := public._t_person();
    v_two := public._t_person();
    insert into public._t_rm5 values (v_one, v_two);
    -- The first person: a climb that waits, whose problem is in the catalog by the time of 1.
    perform public._t_park(v_one, jsonb_build_array(
        public._t_entry(1, 'send', 'rm5-first', '2026-10-10 15:00:00+00', 1, '{"comment": "stops here"}')));
    perform public._t_catalog('rm5-first');
    -- The second person: an imported climb, and a climb that waits for a problem that 2 adds.
    perform public._t_catalog('rm5-imported');
    v_got := public._t_save(public._t_running(v_two), jsonb_build_array(
        public._t_entry(1, 'send', 'rm5-imported', '2026-10-10 15:00:00+00', 1, '{"comment": "stops here"}'),
        public._t_entry(2, 'send', 'rm5-second',   '2026-10-11 15:00:00+00')));
    assert v_got ->> 'added' = '1' and v_got ->> 'waiting' = '1', 'FAIL: (RM5) the second person''s import: ' || v_got::text;
    perform public._t_topics();
end $$;
do $$
declare
    r         public._t_rm5 := (select t from public._t_rm5 t);
    v_pid_one int;
    v_pid_two int;
    v_release text;
    v_removal text;
begin
    -- 1.
    perform public._t_connect();
    v_pid_one := public._t_pid('one');
    v_pid_two := public._t_pid('two');
    perform public._t_be('two', r.first);
    perform pg_advisory_lock(2222);
    perform dblink_send_query('one', 'select public.logbook_import_release_waiting()');
    begin
        perform public._t_until_waits('one', v_pid_one, array['advisory']);
    exception when others then
        perform pg_advisory_unlock(2222);
        raise exception 'FAIL: (RM5) 1: the release did not stop in the middle of its writes: %', sqlerrm;
    end;
    perform dblink_send_query('two', 'select public.remove_imported_climbs()');
    begin
        perform public._t_until_waits('two', v_pid_two, array['advisory', 'transactionid', 'tuple']);
    exception when others then
        perform pg_advisory_unlock(2222);
        raise exception 'FAIL: (RM5) 1: a removal that arrived while the release was at work on its person did not wait: %', sqlerrm;
    end;
    if not exists (select 1 from pg_locks l where l.pid = v_pid_two and not l.granted and l.locktype = 'advisory') then
        perform pg_advisory_unlock(2222);
        raise exception 'FAIL: (RM5) 1: the removal waits, but not for the person''s lock: it has gone ahead as far as a row the release holds';
    end if;
    if exists (select 1 from public.ascents a where a.user_id = r.first)
       or not exists (select 1 from public.logbook_import_waiting w where w.user_id = r.first) then
        perform pg_advisory_unlock(2222);
        raise exception 'FAIL: (RM5) 1: while the two calls wait, something of the person''s has changed for everyone else';
    end if;
    perform pg_advisory_unlock(2222);
    v_release := public._t_answer('one');
    v_removal := public._t_answer('two');
    assert v_release = 'answered: {"busy": 0, "added": 1, "failed": 0, "people": 1, "put_off": 0, "released": 1}',
        'FAIL: (RM5) 1: once let go, the release did not bring the climb in: ' || v_release;
    assert v_removal = 'answered: {"result": "ok", "removed": 1, "waiting_removed": 0}',
        'FAIL: (RM5) 1: the removal that had waited did not take out the climb the release had just brought in: ' || v_removal;
    assert not exists (select 1 from public.ascents a where a.user_id = r.first and a.imported and not a.deleted),
        'FAIL: (RM5) 1: after a removal and a release at once, a climb of the person is marked and in the logbook';
    assert not exists (select 1 from public.logbook_import_waiting w where w.user_id = r.first),
        'FAIL: (RM5) 1: after a removal and a release at once, a climb of the person waits';
    assert (select count(*) = 1 and bool_and(a.deleted and not a.imported and a.comment = '')
            from public.ascents a where a.user_id = r.first),
        'FAIL: (RM5) 1: the climb is not there as a removal leaves it';
end $$;
-- The problem the second person's climb waits for is added, and committed: the release that 2
-- runs on another connection has to see it.
do $$ begin perform public._t_catalog('rm5-second'); end $$;
do $$
declare
    r         public._t_rm5 := (select t from public._t_rm5 t);
    v_pid_one int;
    v_release text;
    v_removal text;
begin
    -- 2.
    perform public._t_connect();
    v_pid_one := public._t_pid('one');
    perform public._t_be('one', r.second);
    perform pg_advisory_lock(2222);
    perform dblink_send_query('one', 'select public.remove_imported_climbs()');
    begin
        perform public._t_until_waits('one', v_pid_one, array['advisory']);
    exception when others then
        perform pg_advisory_unlock(2222);
        raise exception 'FAIL: (RM5) 2: the removal did not stop in the middle of its writes: %', sqlerrm;
    end;
    begin
        select 'answered: ' || t.v::text into v_release
        from dblink('two', 'select public.logbook_import_release_waiting()') as t(v jsonb);
    -- (A wait ends in the 20 seconds' time limit of the connection. `others` does not take in
    -- a cancelled statement, so that is named.)
    exception when query_canceled or others then
        perform pg_advisory_unlock(2222);
        raise exception 'FAIL: (RM5) 2: the release waited for a person whose removal was under way, or failed: %', sqlerrm;
    end;
    perform pg_advisory_unlock(2222);
    v_removal := public._t_answer('one');
    assert v_release = 'answered: {"busy": 1, "added": 0, "failed": 0, "people": 0, "put_off": 0, "released": 0}',
        'FAIL: (RM5) 2: beside a removal under way, the release did not answer that the person was busy and leave them alone: ' || v_release;
    assert v_removal = 'answered: {"result": "ok", "removed": 1, "waiting_removed": 1}',
        'FAIL: (RM5) 2: the removal did not delete the imported climb and the waiting one: ' || v_removal;
    assert not exists (select 1 from public.ascents a where a.user_id = r.second and a.imported and not a.deleted)
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = r.second)
       and (select count(*) = 1 and bool_and(a.deleted and not a.imported and a.comment = '')
            from public.ascents a where a.user_id = r.second),
        'FAIL: (RM5) 2: after a removal and a release at once, a climb of the person is marked and in the logbook, or one waits';
    select 'answered: ' || t.v::text into v_release
    from dblink('two', 'select public.logbook_import_release_waiting()') as t(v jsonb);
    assert v_release = 'answered: {"busy": 0, "added": 0, "failed": 0, "people": 0, "put_off": 0, "released": 0}',
        'FAIL: (RM5) 2: a further run of the release found something to do: ' || v_release;
    perform dblink_disconnect('one');
    perform dblink_disconnect('two');
    perform public._t_topics();
    raise notice 'PASS: (RM5) a removal and a release at once, in either order, leave the person with no climb that is marked and in the logbook and with no waiting climb: the removal waits for the person''s lock while the release is at work on them, and the release leaves a person alone while their removal is under way';
end $$;
drop table public._t_rm5;

-- (RM6) NAMED SAFETY PROPERTY (the removal's part of it): no account can read or change
-- another's climbs or waiting climbs through the removal. Two people have each imported the
-- same climbs: two in the logbook, one waiting. One of them removes theirs. Of the other
-- person everything is exactly as it was: every climb with its mark and its comment, the
-- waiting climb, the request row. The answer is three keys, the two numbers the caller's own.
do $$
declare
    v_a      uuid;
    v_b      uuid;
    v_rows   jsonb;
    v_theirs jsonb;
    v_got    jsonb;
begin
    perform public._t_fresh();
    v_a := public._t_person();
    v_b := public._t_person();
    perform public._t_catalog('rm6-problem');
    v_rows := jsonb_build_array(
        public._t_entry(1, 'send',  'rm6-problem',   '2026-10-10 15:00:00+00', 2, '{"comment": "an import''s words"}'),
        public._t_entry(2, 'tries', 'rm6-problem',   '2026-10-11 15:00:00+00', 3),
        public._t_entry(3, 'send',  'rm6-not-there', '2026-10-12 15:00:00+00'));
    v_got := public._t_save(public._t_running(v_a), v_rows);
    v_got := public._t_save(public._t_running(v_b), v_rows);
    assert (select count(*) from public.ascents a where a.user_id in (v_a, v_b) and a.imported and not a.deleted) = 4
       and (select count(*) from public.logbook_import_waiting w where w.user_id in (v_a, v_b)) = 2,
        'FAIL: (RM6) the two people do not each have two imported climbs and one waiting';
    select jsonb_build_object(
               'climbs',  (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) order by a.id)
                           from public.ascents a where a.user_id = v_b),
               'waiting', (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text, 'xmin', w.xmin::text) order by w.id)
                           from public.logbook_import_waiting w where w.user_id = v_b),
               'jobs',    (select jsonb_agg(to_jsonb(j) || jsonb_build_object('ctid', j.ctid::text, 'xmin', j.xmin::text) order by j.id)
                           from public.logbook_import_jobs j where j.user_id = v_b))
    into v_theirs;

    v_got := public._t_remove(v_a);
    assert v_got = '{"result": "ok", "removed": 2, "waiting_removed": 1}'::jsonb,
        'FAIL: (RM6) the removal did not answer with the caller''s own two climbs and one waiting climb: ' || v_got::text;
    assert (select jsonb_build_object(
                       'climbs',  (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text) order by a.id)
                                   from public.ascents a where a.user_id = v_b),
                       'waiting', (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text, 'xmin', w.xmin::text) order by w.id)
                                   from public.logbook_import_waiting w where w.user_id = v_b),
                       'jobs',    (select jsonb_agg(to_jsonb(j) || jsonb_build_object('ctid', j.ctid::text, 'xmin', j.xmin::text) order by j.id)
                                   from public.logbook_import_jobs j where j.user_id = v_b))) = v_theirs,
        'FAIL: (RM6) a removal by one account wrote a climb, a waiting climb or a request row of ANOTHER account';
    assert (select count(*) from public.ascents a where a.user_id = v_b and a.imported and not a.deleted) = 2
       and not exists (select 1 from public.ascents a where a.user_id = v_a and (a.imported or not a.deleted)),
        'FAIL: (RM6) the other account''s imported climbs are not all still there, or the caller''s are';
    perform public._t_topics();
    raise notice 'PASS: (RM6) NAMED SAFETY PROPERTY (the removal''s part of it): no account can read or change another''s climbs or waiting climbs through the removal. It takes no argument and works on the caller''s own logbook: another account''s imported climbs, waiting climb and request row are byte-for-byte as they were, and the answer carries the caller''s own counts and nothing else';
end $$;

-- (RM7) A removal and the person's live sessions. 0012's trigger sends one broadcast for every
-- climb written, and a removal writes as many as an import brought. It sets the quiet flag and
-- sends the board's nudge itself: ONE for each board on which it took a climb out of the
-- logbook, whatever the number of climbs. The person is in four live sessions, two on board 7,
-- one on board 5 and one on board 3, and has 30 imported climbs on board 7, 20 on board 5, and
-- on board 3 one imported climb they have deleted already and one climb that waits. The
-- removal records three broadcasts, one in each session on boards 7 and 5, not 50; none on
-- board 3, where nothing left the logbook; nothing on the person's private topic (the request
-- rows change neither status nor stage); and nothing is posted to the owner. A second removal,
-- with nothing to remove, sends nothing.
do $$
declare
    v_p    uuid;
    v_s7a  uuid;
    v_s7b  uuid;
    v_s5   uuid;
    v_rows jsonb;
    v_got  jsonb;
    v_sent jsonb;
    v_want jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    v_s7a := public._t_session(v_p, 7);
    v_s7b := public._t_session(v_p, 7);
    v_s5  := public._t_session(v_p, 5);
    perform public._t_session(v_p, 3);
    perform public._t_catalog('rm7-' || g, jsonb_build_object('layout_id', case when g <= 30 then 7 when g <= 50 then 5 else 3 end))
    from generate_series(1, 51) g;
    select jsonb_agg(public._t_entry(g, 'send', 'rm7-' || g, '2026-10-10 15:00:00+00'::timestamptz + g * interval '1 minute'))
    into v_rows from generate_series(1, 51) g;
    v_rows := v_rows || jsonb_build_array(public._t_entry(52, 'send', 'rm7-not-there', '2026-10-10 15:00:00+00', 1, '{"layout_id": 3}'));
    v_got := public._t_save(public._t_running(v_p), v_rows);
    assert v_got ->> 'added' = '51' and v_got ->> 'waiting' = '1', 'FAIL: (RM7) the import this block is built on: ' || v_got::text;
    assert public._t_as(v_p, $q$update public.ascents set deleted = true where source_catalog_id = 'rm7-51'$q$) = 1,
        'FAIL: (RM7) the person could not delete their imported climb on board 3';
    perform public._t_nudges();
    delete from net._test_calls;
    -- (The flag of the save above is still set in this one transaction, which is a thing of
    -- this test: through the API a removal is a transaction of its own. It is cleared here, so
    -- that the removal is quiet only if it says so itself.)
    perform set_config('logbook_import.quiet', '', true);

    v_got := public._t_remove(v_p);
    assert v_got = '{"result": "ok", "removed": 50, "waiting_removed": 1}'::jsonb,
        'FAIL: (RM7) the removal did not remove the 50 climbs in the logbook and the one waiting: ' || v_got::text;
    select coalesce(jsonb_agg(n order by n ->> 'topic'), '[]'::jsonb) into v_sent from jsonb_array_elements(public._t_nudges()) n;
    select jsonb_agg(w.n order by w.n ->> 'topic') into v_want
    from (select public._t_one_nudge(v_p, x.id) -> 0 as n from unnest(array[v_s7a, v_s7b, v_s5]) as x(id)) w;
    assert v_sent = v_want,
        format('FAIL: (RM7) a removal of 30 climbs on board 7 and 20 on board 5 recorded %s broadcasts, not exactly one in each of the three sessions on those boards and nothing else: %s',
               jsonb_array_length(v_sent), left(v_sent::text, 400));
    assert (select count(*) from net._test_calls) = 0,
        'FAIL: (RM7) a removal posted to the owner';
    assert (select not a.imported and a.deleted and a.comment = '' from public.ascents a where a.user_id = v_p and a.source_catalog_id = 'rm7-51'),
        'FAIL: (RM7) the imported climb the person had deleted already did not lose its mark';

    perform set_config('logbook_import.quiet', '', true);
    v_got := public._t_remove(v_p);
    assert v_got = '{"result": "ok", "removed": 0, "waiting_removed": 0}'::jsonb and public._t_nudges() = '[]'::jsonb,
        'FAIL: (RM7) a second removal, with nothing to remove, removed something or sent a broadcast: ' || v_got::text;
    raise notice 'PASS: (RM7) a removal sends one session broadcast for each board on which it took a climb out of the logbook (50 climbs on two boards: one in each of three sessions, not 50), none on a board where nothing left the logbook, nothing on the person''s private topic and nothing to the owner; with nothing to remove it sends nothing';
end $$;

-- (RM8) A save and a removal at once. The save is at work on the person's request (stopped in
-- the middle of its writes, on ONE) when their removal arrives on TWO. The removal waits for
-- the person's lock, holding nothing meanwhile. Let go, the save ends the request as
-- succeeded, and the removal, which then finds no request open, takes out what the save
-- brought in: the result is that of the save followed by the removal, one of the two orders
-- run alone. (The other order is (RM3): the removal answers open_request, and the save then
-- brings its climbs in.)
create table public._t_rm8 (person uuid, job uuid);
do $$
declare v_p uuid;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_catalog('rm8-problem');
    insert into public._t_rm8 values (v_p, public._t_running(v_p));
    perform public._t_topics();
end $$;
do $$
declare
    r         public._t_rm8 := (select t from public._t_rm8 t);
    v_pid_one int;
    v_pid_two int;
    v_save    text;
    v_removal text;
begin
    perform public._t_connect();
    v_pid_one := public._t_pid('one');
    v_pid_two := public._t_pid('two');
    perform public._t_be('one', public._t_svc());
    perform public._t_be('two', r.person);
    perform pg_advisory_lock(2222);
    perform dblink_send_query('one', format('select public.logbook_import_save(%L, %L::jsonb, 0)', r.job,
        jsonb_build_array(public._t_entry(1, 'send', 'rm8-problem', '2026-10-10 15:00:00+00', 1, '{"comment": "stops here"}'),
                          public._t_entry(2, 'send', 'rm8-not-there', '2026-10-11 15:00:00+00'))));
    begin
        perform public._t_until_waits('one', v_pid_one, array['advisory']);
    exception when others then
        perform pg_advisory_unlock(2222);
        raise exception 'FAIL: (RM8) the save did not stop in the middle of its writes: %', sqlerrm;
    end;
    perform dblink_send_query('two', 'select public.remove_imported_climbs()');
    begin
        perform public._t_until_waits('two', v_pid_two, array['advisory', 'transactionid', 'tuple']);
    exception when others then
        perform pg_advisory_unlock(2222);
        raise exception 'FAIL: (RM8) a removal that arrived while a save was at work on its person did not wait: %', sqlerrm;
    end;
    if not exists (select 1 from pg_locks l where l.pid = v_pid_two and not l.granted and l.locktype = 'advisory')
       or exists (select 1 from pg_locks l
                  where l.pid = v_pid_two and l.locktype = 'relation'
                    and l.relation in ('public.ascents'::regclass, 'public.logbook_import_waiting'::regclass)) then
        perform pg_advisory_unlock(2222);
        raise exception 'FAIL: (RM8) the removal does not wait for the person''s lock, or holds a lock on the logbook while it waits';
    end if;
    perform pg_advisory_unlock(2222);
    v_save := public._t_answer('one');
    v_removal := public._t_answer('two');
    assert v_save = 'answered: {"added": 1, "result": "ok", "waiting": 1, "left_out": 0, "already_there": 0}',
        'FAIL: (RM8) once let go, the save did not go through: ' || v_save;
    assert v_removal = 'answered: {"result": "ok", "removed": 1, "waiting_removed": 1}',
        'FAIL: (RM8) the removal that had waited for the save did not take out what the save brought in: ' || v_removal;
    assert (select count(*) = 1 and bool_and(a.deleted and not a.imported and a.comment = '')
            from public.ascents a where a.user_id = r.person)
       and not exists (select 1 from public.logbook_import_waiting w where w.user_id = r.person)
       and (select j.status = 'succeeded' and j.removed_at is not null from public.logbook_import_jobs j where j.id = r.job),
        'FAIL: (RM8) after a save and a removal at once the person''s rows are not those of the save followed by the removal';
    perform dblink_disconnect('one');
    perform dblink_disconnect('two');
    perform public._t_topics();
    raise notice 'PASS: (RM8) a removal that arrives while a save is at work on its person waits for the person''s lock, holding nothing of the logbook, and then takes out what the save brought in: the result of the save followed by the removal';
end $$;
drop table public._t_rm8;
drop trigger _t_stop_here on public.ascents;
drop function public._t_stop_here();

-- (RM9) Again, and afterwards. A second removal finds nothing: it answers two zeros and
-- writes no row a second time, so a stamp that is there stays as it is. The person's overview
-- shows what is left: no imported climb, none waiting, and the import as removed. A new import
-- is not removed until the person removes again, and that removal stamps the new request and
-- leaves the old stamp alone.
create table public._t_rm9 (person uuid, job_one uuid, removed_first timestamptz);
do $$
declare
    v_p      uuid;
    v_job    uuid;
    v_before jsonb;
    v_got    jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_catalog('rm9-problem');
    v_job := public._t_running(v_p);
    v_got := public._t_save(v_job, jsonb_build_array(
        public._t_entry(1, 'send', 'rm9-problem', '2026-10-10 15:00:00+00'),
        public._t_entry(2, 'send', 'rm9-not-there', '2026-10-11 15:00:00+00')));
    v_got := public._t_ask(v_p, 'select public.logbook_import_overview()');
    assert v_got @> '{"imported_count": 1, "waiting_count": 1}'::jsonb and v_got -> 'past_imports' -> 0 -> 'removed_at' = 'null'::jsonb,
        'FAIL: (RM9) before the removal the overview does not show one imported climb, one waiting and an import that is not removed: ' || v_got::text;

    v_got := public._t_remove(v_p);
    assert v_got = '{"result": "ok", "removed": 1, "waiting_removed": 1}'::jsonb, 'FAIL: (RM9) the removal: ' || v_got::text;
    perform public._t_topics();
    v_before := public._t_all();
    v_got := public._t_remove(v_p);
    assert v_got = '{"result": "ok", "removed": 0, "waiting_removed": 0}'::jsonb,
        'FAIL: (RM9) a second removal did not answer two zeros: ' || v_got::text;
    assert public._t_all() = v_before,
        'FAIL: (RM9) a second removal, with nothing to remove, wrote a row';
    v_got := public._t_ask(v_p, 'select public.logbook_import_overview()');
    assert v_got @> '{"imported_count": 0, "waiting_count": 0, "open_job": null}'::jsonb
       and jsonb_array_length(v_got -> 'past_imports') = 1
       and (v_got -> 'past_imports' -> 0 ->> 'removed_at')::timestamptz = now(),
        'FAIL: (RM9) after the removal the overview does not show no imported climb, none waiting and the import as removed: ' || v_got::text;
    insert into public._t_rm9 values (v_p, v_job, now());
    perform public._t_topics();
end $$;
do $$
declare
    r     public._t_rm9 := (select t from public._t_rm9 t);
    v_job uuid;
    v_got jsonb;
begin
    assert r.removed_first < now(), 'FAIL: (RM9) the second import does not run in a later transaction than the first removal';
    v_job := public._t_running(r.person);
    v_got := public._t_save(v_job, jsonb_build_array(public._t_entry(1, 'send', 'rm9-problem', '2026-10-10 15:00:00+00')));
    assert v_got ->> 'added' = '1'
       and (select j.removed_at is null from public.logbook_import_jobs j where j.id = v_job),
        'FAIL: (RM9) the import after the removal did not bring its climb back, or is stamped as removed already: ' || v_got::text;
    v_got := public._t_remove(r.person);
    assert v_got = '{"result": "ok", "removed": 1, "waiting_removed": 0}'::jsonb
       and (select j.removed_at = now() from public.logbook_import_jobs j where j.id = v_job)
       and (select j.removed_at = r.removed_first from public.logbook_import_jobs j where j.id = r.job_one),
        'FAIL: (RM9) the removal after a second import did not stamp that import, or moved the stamp of the first: ' || v_got::text;
    perform public._t_topics();
    raise notice 'PASS: (RM9) a second removal answers two zeros and writes nothing; the overview then shows no imported climb, none waiting and the import as removed; an import after it is removed by the next removal, which leaves the earlier stamp as it was';
end $$;
drop table public._t_rm9;

-- (RM10) Only at READ COMMITTED, like every call that takes the person's lock: under a frozen
-- snapshot the removal raises instead of deciding on stale rows, and writes nothing.
begin isolation level repeatable read;
do $$
declare
    v_p      uuid := public._t_person();
    v_before jsonb;
    v_got    text;
begin
    insert into public.ascents (id, user_id, date, source_catalog_id, comment, imported)
    values (gen_random_uuid(), v_p, now(), 'rm10-problem', 'an import''s words', true);
    v_before := public._t_all();
    v_got := public._t_try(v_p, 'select public.remove_imported_climbs()::text');
    assert v_got = '25000: the logbook import must run at READ COMMITTED isolation, not repeatable read',
        'FAIL: (RM10) a person ran the removal at REPEATABLE READ: ' || v_got;
    assert public._t_all() = v_before, 'FAIL: (RM10) a removal refused for its isolation level wrote something';
    raise notice 'PASS: (RM10) above READ COMMITTED the removal raises instead of deciding on a frozen snapshot, and writes nothing';
end $$;
rollback;

-- (RM11) No DELETE and no UPDATE without a WHERE in the removal, which is called over the API
-- like the save (S25 says why that matters, and reads the save and its routine). The removal
-- has three such statements: one on the logbook, one on the waiting climbs, one on the request
-- rows. The release has none of its own: its writing is the routine's.
do $$
declare
    r record;
begin
    select * into r from public._t_dml((select p.prosrc from pg_proc p
                                        where p.oid = 'public.remove_imported_climbs()'::regprocedure));
    assert r.statements = 3,
        'FAIL: (RM11) the reader found ' || r.statements || ' UPDATE and DELETE statements in the removal, not the 3 it has: either the function changed (then change this number) or the reader misses some';
    assert r.without_where = '{}',
        'FAIL: (RM11) the removal has a DELETE or an UPDATE without a WHERE, which a hosted project refuses over the API: ' || r.without_where::text;
    select * into r from public._t_dml((select p.prosrc from pg_proc p
                                        where p.oid = 'public.logbook_import_release_waiting()'::regprocedure));
    assert r.statements = 0,
        'FAIL: (RM11) the release has an UPDATE or a DELETE of its own (' || r.statements || '): look at its WHERE, and count it in this block';
    raise notice 'PASS: (RM11) every UPDATE and DELETE of the removal (3 statements) has a WHERE of its own, and the release has none outside the routine it shares with the save';
end $$;

-- (RM12) A climb the person changes at the very moment of the removal is judged as they left
-- it. The removal takes the person's lock, but the app's own writes to the logbook do not: a
-- person can be writing an imported climb while their removal runs, on another screen. Three
-- imported climbs: a tries row, and two sends. The person's writes, open on ONE and not
-- committed yet,
--   • add a try to the tries row, which makes it their own (M5): it has no mark any more;
--   • delete the first send. It keeps its mark.
-- The removal on TWO does not see either write yet. It waits for the rows, and when the
-- person's writes are committed it reads them as they are now:
--   • the tries row is the person's own, and stays in the logbook exactly as they left it;
--   • the first send is deleted already: it loses its mark and its comment, and is NOT counted
--     among the climbs the removal took out of the logbook;
--   • the second send, which nobody touched, is removed and counted: the answer says 1.
create table public._t_rm12 (person uuid, tries_row uuid, send_one uuid, send_two uuid);
do $$
declare
    v_p   uuid;
    v_got jsonb;
begin
    perform public._t_fresh();
    v_p := public._t_person();
    perform public._t_catalog('rm12-' || x) from unnest(array['tries', 'one', 'two']) x;
    v_got := public._t_save(public._t_running(v_p), jsonb_build_array(
        public._t_entry(1, 'tries', 'rm12-tries', '2026-10-10 15:00:00+00', 4, '{"comment": "an import''s words"}'),
        public._t_entry(2, 'send',  'rm12-one',   '2026-10-10 16:00:00+00', 1, '{"comment": "an import''s words"}'),
        public._t_entry(3, 'send',  'rm12-two',   '2026-10-10 17:00:00+00', 1, '{"comment": "an import''s words"}')));
    assert v_got ->> 'added' = '3', 'FAIL: (RM12) the import this block is built on: ' || v_got::text;
    insert into public._t_rm12
    select v_p, (select a.id from public.ascents a where a.user_id = v_p and not a.sent),
           public._t_entry_id(v_p, 2), public._t_entry_id(v_p, 3);
    perform public._t_topics();
end $$;
do $$
declare
    r         public._t_rm12 := (select t from public._t_rm12 t);
    v_pid_two int;
    v_left    jsonb;
    v_got     text;
begin
    perform public._t_connect();
    v_pid_two := public._t_pid('two');
    perform public._t_be('one', r.person);
    perform public._t_be('two', r.person);
    perform dblink_exec('one', 'begin');
    perform dblink_exec('one', format('update public.ascents set tries = 5 where id = %L', r.tries_row));
    perform dblink_exec('one', format('update public.ascents set deleted = true where id = %L', r.send_one));
    -- The tries row as ONE reads it now: every column, the place and the writing transaction.
    select t.x into v_left
    from dblink('one', format(
        $q$select to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text)
           from public.ascents a where a.id = %L$q$, r.tries_row)) as t(x jsonb);

    perform dblink_send_query('two', 'select public.remove_imported_climbs()');
    begin
        perform public._t_until_waits('two', v_pid_two, array['transactionid', 'tuple']);
    exception when others then
        perform dblink_exec('one', 'rollback');
        raise exception 'FAIL: (RM12) the removal did not wait for a climb the person was writing: %', sqlerrm;
    end;
    perform dblink_exec('one', 'commit');
    v_got := public._t_answer('two');

    assert (v_left ->> 'imported') = 'false' and (v_left ->> 'tries') = '5' and (v_left ->> 'deleted') = 'false',
        'FAIL: (RM12) the person''s write did not make the tries row their own, so this block shows nothing: ' || v_left::text;
    assert v_got = 'answered: {"result": "ok", "removed": 1, "waiting_removed": 0}',
        'FAIL: (RM12) the removal did not answer one climb removed (the send nobody touched): ' || v_got;
    assert (select to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text, 'xmin', a.xmin::text)
            from public.ascents a where a.id = r.tries_row) = v_left,
        'FAIL: (RM12) the removal deleted, or wrote, a tries row the person had made their own while it waited: '
        || (select jsonb_build_object('deleted', a.deleted, 'imported', a.imported, 'tries', a.tries, 'comment', a.comment)::text
            from public.ascents a where a.id = r.tries_row);
    assert (select bool_and(a.deleted and not a.imported and a.comment = '') and count(*) = 2
            from public.ascents a where a.id in (r.send_one, r.send_two)),
        'FAIL: (RM12) the two sends are not both deleted, without the mark and without a comment';
    perform dblink_disconnect('one');
    perform dblink_disconnect('two');
    perform public._t_topics();
    raise notice 'PASS: (RM12) a climb the person changes at the very moment of the removal is waited for and judged as they left it: a tries row they made their own stays exactly as it is, a send they deleted loses its mark and comment without being counted as removed, and the send nobody touched is removed';
end $$;
drop table public._t_rm12;

-- ─────────────────────────────────────────────────────────────────────────────
-- (B) The back-out. The migration's manual steps end with two statements for the day a logbook
-- write misbehaves after the file is applied: drop the pin trigger, and put the function behind
-- 0012's trigger back as 0012 made it. They are copied here word for word, and run inside a
-- transaction that is rolled back, so that whatever follows this block finds everything the
-- migration made in its place.
begin;

drop trigger if exists ascents_pin_imported on public.ascents;

create or replace function public.ascents_emit_activity()
    returns trigger
    language plpgsql
    security definer
    set search_path = ''
as $$
begin
    perform public.emit_ascent_activity(new.user_id, new.board_layout_id);
    return null;
end;
$$;

do $$
declare
    v_p      uuid := public._t_person();
    v_s      uuid := public._t_session(v_p, 7);
    v_hand   uuid := gen_random_uuid();
    v_marked uuid := gen_random_uuid();
    v_one    jsonb := public._t_one_nudge(v_p, v_s);
    v_got    jsonb;
    v_n      int;
begin
    -- (B1) What the two statements leave: 0002's and 0012's triggers and no other, and the
    -- function behind 0012's trigger with 0012's body, word for word.
    assert (select array_agg(t.tgname::text order by t.tgname) from pg_trigger t
            where t.tgrelid = 'public.ascents'::regclass and not t.tgisinternal)
           = array['ascents_emit_activity', 'ascents_set_updated_at'],
        'FAIL: (B1) after the back-out the triggers on ascents are not exactly 0002''s and 0012''s';
    assert (select p.prosrc = E'\nbegin\n    perform public.emit_ascent_activity(new.user_id, new.board_layout_id);\n    return null;\nend;\n'
                   and p.prosecdef and p.proconfig = array['search_path=""']
            from pg_proc p where p.oid = 'public.ascents_emit_activity()'::regprocedure),
        'FAIL: (B1) after the back-out the function behind 0012''s trigger is not 0012''s, word for word';
    assert (select t.tgtype = 1 + 4 + 16 and t.tgenabled = 'O'
                   and t.tgfoid = 'public.ascents_emit_activity()'::regprocedure
            from pg_trigger t
            where t.tgrelid = 'public.ascents'::regclass and t.tgname = 'ascents_emit_activity'),
        'FAIL: (B1) after the back-out 0012''s trigger is not as 0012 made it';

    -- (B2) The logbook writes as it did before the migration: a person's insert, edit, upsert
    -- and delete are stored, and each nudges their live session once.
    perform public._t_nudges();
    perform public._t_as(v_p, format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, sent, board_layout_id)
           values (%L, %L, now(), 'b2-hand', true, 7)$q$, v_hand, v_p));
    v_got := public._t_nudges();
    assert v_got = v_one, 'FAIL: (B2) after the back-out a hand-logged insert did not record one broadcast: ' || v_got::text;
    perform public._t_as(v_p, format('update public.ascents set stars = 4 where id = %L', v_hand));
    v_got := public._t_nudges();
    assert v_got = v_one, 'FAIL: (B2) after the back-out a hand edit did not record one broadcast: ' || v_got::text;
    perform public._t_upsert(v_p, public._t_payload(v_hand) || '{"comment": "after the back-out"}');
    v_got := public._t_nudges();
    assert v_got = v_one, 'FAIL: (B2) after the back-out the app''s upsert did not record one broadcast: ' || v_got::text;
    perform public._t_as(v_p, format('update public.ascents set deleted = true where id = %L', v_hand));
    v_got := public._t_nudges();
    assert v_got = v_one, 'FAIL: (B2) after the back-out a delete did not record one broadcast: ' || v_got::text;
    assert (select a.stars = 4 and a.comment = 'after the back-out' and a.deleted and not a.imported
            from public.ascents a where a.id = v_hand),
        'FAIL: (B2) after the back-out a person''s writes were not stored as sent';

    -- (B3) What backing out gives up, as the manual steps say. The mark is open to a person
    -- again, as it was between the two files; and the quiet flag quiets nothing.
    perform public._t_as(v_p, format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, board_layout_id, imported)
           values (%L, %L, now(), 'b3-marked', 5, true)$q$, v_marked, v_p));
    assert public._t_marked(v_marked),
        'FAIL: (B3) after the back-out a person''s insert with the mark set was stored without it: the pin is still there';
    perform public._t_nudges();
    perform public.logbook_import_quiet_nudges();
    perform public._t_climb(v_p) from generate_series(1, 50);
    v_n := jsonb_array_length(public._t_nudges());
    assert v_n = 50, 'FAIL: (B3) after the back-out 50 inserts with the flag set recorded ' || v_n || ' broadcasts, not 50';
    raise notice 'PASS: (B) the two back-out statements leave 0002''s and 0012''s triggers and 0012''s function word for word; a person''s insert, edit, upsert and delete are stored and nudge once each; the mark is no longer pinned and the flag no longer quiets, as the manual steps warn';
end $$;

rollback;

-- (B4) The rollback put everything back: the three triggers, the pin and the quiet flag.
do $$
declare
    v_p   uuid := public._t_person();
    v_s   uuid := public._t_session(v_p, 7);
    v_new uuid := gen_random_uuid();
    v_n   int;
begin
    assert (select array_agg(t.tgname::text order by t.tgname) from pg_trigger t
            where t.tgrelid = 'public.ascents'::regclass and not t.tgisinternal)
           = array['ascents_emit_activity', 'ascents_pin_imported', 'ascents_set_updated_at'],
        'FAIL: (B4) the back-out test did not leave the three triggers on ascents in place';
    perform public._t_as(v_p, format(
        $q$insert into public.ascents (id, user_id, date, source_catalog_id, board_layout_id, imported)
           values (%L, %L, now(), 'b4-marked', 7, true)$q$, v_new, v_p));
    assert public._t_marked(v_new) is false, 'FAIL: (B4) the back-out test left the mark unpinned';
    assert jsonb_array_length(public._t_nudges()) = 1, 'FAIL: (B4) the hand-logged insert did not nudge once';
    perform public.logbook_import_quiet_nudges();
    perform public._t_climb(v_p) from generate_series(1, 5);
    v_n := jsonb_array_length(public._t_nudges());
    assert v_n = 0, 'FAIL: (B4) the back-out test left the quiet flag without effect (' || v_n || ' broadcasts)';
    raise notice 'PASS: (B4) the back-out ran inside a transaction that was rolled back: the pin and the quiet flag are in place again';
end $$;

\echo 'ALL 0025 LOGBOOK IMPORT SAVE ASSERTIONS PASSED'
