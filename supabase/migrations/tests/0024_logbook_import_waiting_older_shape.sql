-- Assertions for the case 0024_logbook_import_waiting_older_shape. Run after
-- stub_supabase.sql + stub_default_privileges.sql + 0002 + 0006 + 0007 + stub_realtime.sql +
-- 0012 + stub_extensions.sql + stub_cron.sql +
-- 0024_logbook_import_waiting_older_shape_before.sql + 0024 + 0025 (see run_rls_test.sh).
--
-- This database had logbook_import_waiting before 0024 was applied, in the shape an earlier
-- version of that file gave it: the fingerprint had to be there, and the table had no check.
-- `create table if not exists` keeps such a table. On it, a climb that waits under its catalog
-- id alone, with no fingerprint, ended the whole save with a not-null violation. 0024 brings
-- the older table to today's shape. Under test, on what 0024 and 0025 left:
--   (1) the save: a climb with a catalog id the catalog lacks and no fingerprint waits;
--   (2) the table: the fingerprint may be empty, and the one check is there and refuses what
--       it refuses on a table that 0024 made itself (0024's own case asserts that one);
--   (3) the climb that waited in the older table is still there, as it was.
-- Every climb here is made up.
\set ON_ERROR_STOP on

-- (1) The save. The import service's account and a running request of the person, made by
-- hand as the owner; the save is called as the import service calls it.
insert into auth.users (id) values ('0d000000-0000-4000-8000-000000000002');   -- the import service's account
update public.logbook_import_config set service_user_id = '0d000000-0000-4000-8000-000000000002' where id;
insert into public.logbook_import_jobs (id, user_id, status, stage, claimed_at, heartbeat_at)
values ('0d000000-0000-4000-8000-0000000000a1', '0d000000-0000-4000-8000-000000000001', 'running', 'saving', now(), now());
do $$
declare
    v_got jsonb;
    w     public.logbook_import_waiting;
begin
    perform set_config('test.uid', '0d000000-0000-4000-8000-000000000002', true);
    set local role authenticated;
    begin
        v_got := public.logbook_import_save(
            '0d000000-0000-4000-8000-0000000000a1',
            '[{"entry_id": 1, "kind": "send", "source_catalog_id": "not-in-the-catalog-yet", "layout_id": 7, "angle": 40,
               "hold_key": null, "name": "Known by its id", "voted_grade": null, "date": "2026-10-11T15:00:00+00:00",
               "tries": 2, "stars": 4, "comment": "", "day_start": null, "foot_rule": null}]'::jsonb, 0);
    exception when not_null_violation then
        raise exception 'FAIL: (1) the waiting table kept the shape an earlier version of 0024 gave it, and a climb that waits under its catalog id alone ended the save: %', sqlerrm;
    end;
    reset role;
    perform set_config('test.uid', '', true);
    assert v_got = '{"result": "ok", "added": 0, "already_there": 0, "waiting": 1, "left_out": 0}'::jsonb,
        'FAIL: (1) a climb with a catalog id the catalog lacks and no fingerprint was not counted as waiting: ' || v_got::text;
    select x.* into w from public.logbook_import_waiting x where x.source_catalog_id = 'not-in-the-catalog-yet';
    assert w.user_id = '0d000000-0000-4000-8000-000000000001' and w.hold_key is null and w.problem_name = 'Known by its id',
        'FAIL: (1) the climb does not wait under its catalog id with an empty (null) fingerprint: ' || to_jsonb(w)::text;
    raise notice 'PASS: (1) on a database whose waiting table an earlier version of 0024 made, a climb that waits under its catalog id alone is saved and waits';
end $$;

-- (2) The table has today's shape.
do $$
declare
    v_person constant uuid := '0d000000-0000-4000-8000-000000000001';
    v_case   text;
begin
    assert (select not a.attnotnull from pg_attribute a
            where a.attrelid = 'public.logbook_import_waiting'::regclass and a.attname = 'hold_key' and not a.attisdropped),
        'FAIL: (2) the fingerprint of the older table still has to be there (hold_key is NOT NULL)';
    assert (select count(*) from pg_constraint c
            where c.contype = 'c' and c.conrelid = 'public.logbook_import_waiting'::regclass) = 1
       and exists (select 1 from pg_constraint c
                   where c.conname = 'logbook_import_waiting_id_or_fingerprint' and c.contype = 'c' and c.convalidated
                     and c.conrelid = 'public.logbook_import_waiting'::regclass),
        'FAIL: (2) the older table does not have exactly one check, named logbook_import_waiting_id_or_fingerprint';

    -- A row with neither a catalog id nor a fingerprint is refused, and an empty text is none.
    -- (v_case is the catalog id and the fingerprint, as they stand in the statement.)
    foreach v_case in array array['null, null', $q$'', ''$q$, $q$null, ''$q$, $q$'', null$q$] loop
        begin
            execute format(
                'insert into public.logbook_import_waiting (id, user_id, layout_id, angle, source_catalog_id, hold_key, climb) '
                'values (gen_random_uuid(), %L, 7, 40, %s, ''{}'')', v_person, v_case);
            raise exception 'FAIL: (2) the older table took a waiting row with neither a catalog id nor a fingerprint (%)', v_case;
        exception when check_violation then null;
        end;
    end loop;
    raise notice 'PASS: (2) the older table was brought to today''s shape: the fingerprint may be empty, and the one check refuses a row with neither a catalog id nor a fingerprint';
end $$;

-- (3) What waited in the older table.
do $$
declare
    w public.logbook_import_waiting;
begin
    select x.* into w from public.logbook_import_waiting x where x.id = '0d000000-0000-4000-8000-0000000000e1';
    assert w.user_id = '0d000000-0000-4000-8000-000000000001' and w.source_catalog_id is null
       and w.layout_id = 5 and w.angle = 25 and w.hold_key = repeat('1', 64) and w.problem_name = 'Waited before'
       and w.created_at = '2026-10-10 18:00:00+00'::timestamptz and w.climb ->> 'kind' = 'send' and w.climb ->> 'stars' = '3',
        'FAIL: (3) the climb that waited in the older table is not there as it was: ' || coalesce(to_jsonb(w)::text, 'no row');
    assert (select count(*) from public.logbook_import_waiting) = 2,
        'FAIL: (3) the waiting table does not hold exactly the climb that waited before and the one saved here';
    raise notice 'PASS: (3) the climb that waited in the older table is still there, unchanged';
end $$;
