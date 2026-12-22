-- Loaded BETWEEN the two rounds of 0024_logbook_import_jobs.sql + 0025_logbook_import_save.sql
-- in the 0025 case (see run_rls_test.sh): both files have been applied once, and both are
-- applied again after this. Not an assertion file of its own: it has no case and no label.
--
-- "Safe to run twice" has to hold on a database that is in use, and above all for the one
-- thing 0025 makes that can never be made again: the id secret in the config row. The ids of
-- imported sends are worked out with it, so a second application that changed it would make
-- every later import add the same sends once more. Applying the files twice and looking
-- afterwards cannot show that it stayed the same. So this file
--   1. checks what the FIRST application left: the config row has a secret;
--   2. puts the database in use: an account for the import service, a person with a climb
--      they logged by hand, and one import saved through public.logbook_import_save(): a send,
--      a tries row and a climb that waits;
--   3. keeps a picture of all of it in public._t_rerun_before: the secret, the config row, and
--      every climb, waiting climb and request row as stored.
-- The second round then runs on top, and 0025_logbook_import_save_rls.sql starts by comparing,
-- and by saving the same climbs again.
\set ON_ERROR_STOP on

-- 1. What the first application left.
do $$
declare v_secret uuid;
begin
    assert exists (select 1 from pg_attribute a
                   where a.attrelid = 'public.logbook_import_config'::regclass
                     and a.attname = 'id_secret' and a.atttypid = 'uuid'::regtype and not a.attisdropped),
        'FAIL: (between runs) the first application of 0025 did not add logbook_import_config.id_secret (uuid)';
    execute 'select c.id_secret from public.logbook_import_config c where c.id' into v_secret;
    assert v_secret is not null,
        'FAIL: (between runs) the first application of 0025 left the config row without an id secret';
    raise notice 'PASS: (between runs) the first application of 0025 gave the config row an id secret';
end $$;

-- 2. The database in use. Every climb here is made up.
insert into auth.users (id) values
    ('0f000000-0000-4000-8000-000000000001'),   -- a person
    ('0f000000-0000-4000-8000-000000000002');   -- the import service's account
update public.logbook_import_config set service_user_id = '0f000000-0000-4000-8000-000000000002' where id;
insert into public.catalog_problems (source_catalog_id, layout_id, angle, name, grade) values
    ('rerun-problem-one', 7, 40, 'Rerun problem one', '6B'),
    ('rerun-problem-two', 7, 40, 'Rerun problem two', '6C'),
    ('rerun-problem-three', 7, 40, 'Rerun problem three', '7A');
insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, tries, stars, comment, sent)
values ('0f000000-0000-4000-8000-0000000000c1', '0f000000-0000-4000-8000-000000000001', '2026-10-10 09:00:00+00',
        'rerun-problem-three', 'Logged by hand', 2, 4, 'a hand-logged comment', true);
insert into public.logbook_import_jobs (id, user_id, status, stage, claimed_at, heartbeat_at)
values ('0f000000-0000-4000-8000-0000000000a1', '0f000000-0000-4000-8000-000000000001', 'running', 'saving', now(), now());

create table public._t_rerun_climbs as
    select '[{"entry_id": 1, "kind": "send", "source_catalog_id": "rerun-problem-one", "layout_id": 7, "angle": 40,
              "hold_key": "0000000000000000000000000000000000000000000000000000000000000000", "name": "One",
              "voted_grade": "6B+", "date": "2026-10-10T15:00:00+00:00", "tries": 2, "stars": 3, "comment": "kept",
              "day_start": "2026-10-09T22:00:00+00:00", "foot_rule": null},
             {"entry_id": 2, "kind": "tries", "source_catalog_id": "rerun-problem-two", "layout_id": 7, "angle": 40,
              "hold_key": "0000000000000000000000000000000000000000000000000000000000000000", "name": "Two",
              "voted_grade": null, "date": "2026-10-10T16:00:00+00:00", "tries": 4, "stars": 0, "comment": "",
              "day_start": "2026-10-09T22:00:00+00:00", "foot_rule": null},
             {"entry_id": 3, "kind": "send", "source_catalog_id": null, "layout_id": 5, "angle": 25,
              "hold_key": "1111111111111111111111111111111111111111111111111111111111111111", "name": "Not here yet",
              "voted_grade": "7A", "date": "2026-10-11T15:00:00+00:00", "tries": 1, "stars": 5, "comment": "waits",
              "day_start": "2026-10-10T22:00:00+00:00", "foot_rule": "Feet follow hands"},
             {"entry_id": 4, "kind": "send", "source_catalog_id": "rerun-problem-three", "layout_id": 7, "angle": 40,
              "hold_key": "0000000000000000000000000000000000000000000000000000000000000000", "name": "Three",
              "voted_grade": null, "date": "2026-10-10T15:30:00+00:00", "tries": 2, "stars": 4, "comment": "",
              "day_start": "2026-10-09T22:00:00+00:00", "foot_rule": null}]'::jsonb as climbs;
do $$
declare v_got jsonb;
begin
    perform set_config('test.uid', '0f000000-0000-4000-8000-000000000002', true);
    set local role authenticated;
    v_got := public.logbook_import_save('0f000000-0000-4000-8000-0000000000a1',
                                        (select climbs from public._t_rerun_climbs), 0);
    reset role;
    perform set_config('test.uid', '', true);
    assert v_got = '{"result": "ok", "added": 2, "already_there": 1, "waiting": 1, "left_out": 0}'::jsonb,
        'FAIL: (between runs) the save after the first application did not answer 2 added, 1 already there, 1 waiting: ' || v_got::text;
    raise notice 'PASS: (between runs) after the first application a save brings in a send and a tries row, skips a send the person logged by hand and parks one climb';
end $$;

-- 3. The picture. Closed to the client roles: the harness grants every new table to them.
create table public._t_rerun_before as
    select c.id_secret,
           jsonb_build_object(
               'config',  to_jsonb(c),
               'ascents', (select jsonb_agg(to_jsonb(a) || jsonb_build_object('ctid', a.ctid::text) order by a.id)
                           from public.ascents a),
               'waiting', (select jsonb_agg(to_jsonb(w) || jsonb_build_object('ctid', w.ctid::text) order by w.id)
                           from public.logbook_import_waiting w),
               'jobs',    (select jsonb_agg(to_jsonb(j) order by j.id) from public.logbook_import_jobs j)) as picture
    from public.logbook_import_config c
    where c.id;
revoke all on table public._t_rerun_before, public._t_rerun_climbs from public, anon, authenticated;

-- 4. The service role and the release. A hosted project grants that role EXECUTE on every new
-- function and every privilege on every new view, and the migration takes that away again for
-- the release, which is for the scheduler alone, and for what stands behind it: the routine
-- that applies the rules, the function that makes its list, and the view of what can be
-- released. This harness hands the role no defaults (stub_default_privileges.sql), so those
-- REVOKEs had nothing to do the first time. Here the role gets what a hosted project would
-- have given it. The second application must take it away: (RL0) in the assertion file fails
-- if it does not. And the first application scheduled the release once.
grant execute on function public.logbook_import_release_waiting() to service_role;
grant execute on function public.logbook_import_bring_in(uuid) to service_role;
grant execute on function public.logbook_import_new_list() to service_role;
grant all on table public.logbook_import_releasable to service_role;
do $$
begin
    assert has_function_privilege('service_role', 'public.logbook_import_release_waiting()', 'execute')
       and has_function_privilege('service_role', 'public.logbook_import_bring_in(uuid)', 'execute')
       and has_function_privilege('service_role', 'public.logbook_import_new_list()', 'execute')
       and has_table_privilege('service_role', 'public.logbook_import_releasable', 'select'),
        'FAIL: (between runs) a grant that the second application must revoke is not in force: on the release, on the routine behind it, on the function that makes its list or on the view of what can be released';
    assert (select count(*) from cron.job j where j.jobname = 'logbook_import_release_waiting') = 1,
        'FAIL: (between runs) the first application of 0025 did not schedule the release exactly once';
    raise notice 'PASS: (between runs) the service role may run the release, the routine behind it and the function that makes its list, and read the view of what can be released, as on a hosted project before the migration''s revokes; the first application scheduled the release once';
end $$;
