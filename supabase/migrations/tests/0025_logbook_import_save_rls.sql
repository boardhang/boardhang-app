-- Assertions for 0025_logbook_import_save.sql. Run after stub_supabase.sql +
-- stub_default_privileges.sql + 0002 + 0006 + 0007 + stub_realtime.sql + 0012 +
-- stub_extensions.sql + stub_cron.sql + 0024 + 0025 + 0024 + 0025 (see run_rls_test.sh): both
-- files say they are safe to run twice, and the assertions run on what two applications leave.
-- The runner's post-migration grant block deliberately does not name the import's tables (see
-- 0024_logbook_import_jobs_rls.sql).
--
-- Behaviours under test:
--   (0) the harness: Supabase's default privileges, the cron stub, uuid-ossp.
--   (1) both files apply twice in turn, and what each makes is there once.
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
--       client role can read it.
--   (B) the back-out statements of the migration's manual steps.
-- The save, the release and the removal are not in 0025 yet. Where a scenario needs "one of
-- the import's functions", a test-only SECURITY DEFINER function stands in for it.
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

-- (1b) What 0025 makes is there, once: its four functions (none of them a second time under
-- another list of arguments), its trigger, its index and its view. The blocks below check each
-- of them closely.
do $$
begin
    assert (select array_agg(p.proname::text || '(' || pg_get_function_identity_arguments(p.oid) || ')'
                             order by p.proname::text collate "C")
            from pg_proc p
            where p.pronamespace = 'public'::regnamespace
              and p.proname in ('ascents_pin_imported', 'ascents_emit_activity',
                                'logbook_import_quiet_nudges', 'catalog_hold_key'))
           = array['ascents_emit_activity()', 'ascents_pin_imported()', 'catalog_hold_key(p_holds jsonb)',
                   'logbook_import_quiet_nudges()'],
        'FAIL: (1b) the four functions of 0025 are not there exactly once each';
    assert (select count(*) from pg_trigger t
            where t.tgrelid = 'public.ascents'::regclass and t.tgname = 'ascents_pin_imported') = 1,
        'FAIL: (1b) the pin trigger is not on ascents exactly once';
    assert (select c.relkind = 'i' from pg_class c where c.oid = to_regclass('public.catalog_problems_hold_key_idx'))
       and (select c.relkind = 'v' from pg_class c where c.oid = to_regclass('public.logbook_import_most_waited')),
        'FAIL: (1b) the fingerprint index or the most-waited view is missing';
    raise notice 'PASS: (1b) 0025 applied twice leaves its four functions, its trigger, its index and its view, once each';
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

-- What the import's own functions will be: SECURITY DEFINER, made by the role that applied the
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

-- (M9) The table owner's own writes are not pinned: that is what the import's functions will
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
-- That is how the import's functions will write it. The same statements through a function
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

-- What the import's own functions will do: a SECURITY DEFINER function, made by the role that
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

-- (Q3) As the import's functions will do it: a SECURITY DEFINER function called by a signed-in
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

-- (V0) What is there: a view with these six columns, which reads the waiting table with the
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
           = array['layout_id integer', 'angle integer', 'problem_name text', 'hold_key text', 'people bigint', 'climbs bigint'],
        'FAIL: (V0) the view''s columns are not layout_id, angle, problem_name, hold_key, people, climbs';
    assert not exists (select 1 from pg_class c, aclexplode(c.relacl) a
                       where c.oid = 'public.logbook_import_most_waited'::regclass
                         and a.grantee in (0, 'anon'::regrole, 'authenticated'::regrole)),
        'FAIL: (V0) PUBLIC, anon or authenticated holds a privilege on the view';
    assert not exists (select 1 from pg_class c, aclexplode(c.relacl) a
                       where c.oid = 'public.logbook_import_waiting'::regclass
                         and a.grantee in (0, 'anon'::regrole, 'authenticated'::regrole)),
        'FAIL: (V0) PUBLIC, anon or authenticated holds a privilege on the waiting table';
    raise notice 'PASS: (V0) the view has its six columns, reads with the rights of whoever asks, and PUBLIC, anon and authenticated hold nothing on it or on the waiting table';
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
