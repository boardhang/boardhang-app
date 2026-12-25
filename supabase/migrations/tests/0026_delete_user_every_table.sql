-- Second assertions for 0026: an account that has used everything is still deleted. Run on the
-- chain of every migration that links a row to an account (see run_rls_test.sh).
--
-- Why it exists: a foreign key that sets null on deletion does so with an UPDATE, which fires
-- the table's triggers. 0015's put the old value back, so the key failed and the account of
-- anybody who had used the queue in another person's session could not be deleted.
--
--   (0) The account has a row behind EVERY foreign key to auth.users and to profiles. A
--       migration that adds one, once it is in the chain, fails here until it is seeded below.
--   (1) delete_user() works; no row names the account any more.
--   (2) What belongs to other people stays, without the name.
--   (3) Members still cannot change or clear who added or checked off a queue item.
\set ON_ERROR_STOP on
\set H '11111111-1111-1111-1111-111111111111'
\set G '22222222-2222-2222-2222-222222222222'
\set HS '33333333-3333-3333-3333-333333333333'
\set GS '44444444-4444-4444-4444-444444444444'
\set HL '55555555-5555-5555-5555-555555555555'
\set P '66666666-6666-6666-6666-666666666666'
\set J '77777777-7777-7777-7777-777777777777'

-- H hosts a session and owns a list. G is a guest in both, and is the one who leaves.
insert into auth.users (id) values (:'H'), (:'G');
insert into public.profiles (id, display_name) values (:'H', 'Host'), (:'G', 'Guest');
insert into public.sessions (id, owner_id, name, board_layout_id, expires_at) values
    (:'HS', :'H', 'host', 7, now() + interval '1 hour'),
    (:'GS', :'G', 'guest', 7, now() + interval '1 hour');
insert into public.session_members (session_id, user_id) values (:'HS', :'G');
update public.sessions set lit_problem_id = 'p', lit_by = :'G' where id = :'HS';
insert into public.lists (id, owner_id, name) values (:'HL', :'H', 'host'), (gen_random_uuid(), :'G', 'guest');
insert into public.list_members (list_id, user_id) values (:'HL', :'G');
insert into public.list_problems (list_id, source_catalog_id, added_by) values (:'HL', 'p', :'G');
insert into public.session_queue (session_id, source_catalog_id, added_by, position) values
    (:'HS', 'added', :'G', 1), (:'HS', 'checked', :'H', 2), (:'HS', 'both', :'G', 3),
    (:'HS', 'removed', :'G', 4), (:'HS', 'host-only', :'H', 5), (:'GS', 'own', :'G', 1);

set role authenticated;
select set_config('test.uid', :'G', false);
update public.session_queue set done_at = now() where source_catalog_id in ('checked', 'both');
update public.session_queue set deleted = true where source_catalog_id = 'removed';
-- (3) As a member: neither name can be cleared or changed.
update public.session_queue set added_by = null, done_by = null where source_catalog_id = 'both';
update public.session_queue set done_by = :'H' where source_catalog_id = 'checked';
reset role;
do $$
declare _g uuid := '22222222-2222-2222-2222-222222222222';
begin
    assert (select added_by = _g and done_by = _g from public.session_queue where source_catalog_id = 'both'),
        'FAIL: (3) a member cleared who added or checked off an item';
    assert (select done_by = _g from public.session_queue where source_catalog_id = 'checked'),
        'FAIL: (3) a member changed who checked off an item';
    raise notice 'PASS: (3) a member can neither clear nor change the names on a queue item';
end $$;

insert into public.user_problems (id, user_id, name) values (:'P', :'G', 'mine');
insert into public.ascents (id, user_id, date, user_problem_id) values (gen_random_uuid(), :'G', now(), :'P');
insert into public.ascents (id, user_id, date, source_catalog_id) values (gen_random_uuid(), :'G', now(), 'p');
insert into public.logbook_imports (user_id, storage_path) values (:'G', 'gone.csv');
insert into public.problem_beta_videos (source_catalog_id, video_id, source, added_by)
    values ('p', 'abcdefghijk', 'user', :'G');
insert into public.notification_interests (user_id, layout_id, angle) values (:'G', 7, 40);
insert into public.push_subscriptions (user_id, endpoint, p256dh, auth) values (:'G', 'https://push.example/1', 'k', 'a');
insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng, state, boards)
    values ('gym-9001', 'g', 'sweden', 'umea', 'Gym', 'Sweden', 'Umeå', 63.8, 20.2, 'unconfirmed', '[]');
insert into public.gym_reports (gym_id, device_id, user_id, layout_id, angle, applied)
    values ('gym-9001', gen_random_uuid(), :'G', 7, 40, false);
insert into public.gym_flags (gym_id, device_id, user_id, listed_boards)
    values ('gym-9001', gen_random_uuid(), :'G', '[]');
insert into public.logbook_import_access (user_id) values (:'G');
insert into public.logbook_import_jobs (id, user_id) values (:'J', :'G');
insert into public.logbook_import_secrets (job_id, key_id, sealed) values (:'J', 'k', 's');
insert into public.logbook_import_waiting (id, user_id, source_catalog_id, layout_id, angle, climb)
    values (gen_random_uuid(), :'G', 'p', 7, 40, '{}');

-- How many rows name G, per foreign key to an account.
create function public._rows_naming(_who uuid) returns table (col text, n bigint) language plpgsql as $$
declare r record;
begin
    for r in select c.conrelid::regclass as tbl, a.attname
             from pg_constraint c
             join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
             where c.contype = 'f' and c.connamespace = 'public'::regnamespace
               and c.confrelid in ('auth.users'::regclass, 'public.profiles'::regclass)
    loop
        col := r.tbl || '.' || r.attname;
        execute format('select count(*) from %s where %I = $1', r.tbl, r.attname) into n using _who;
        return next;
    end loop;
end $$;

do $$
declare _none text;
begin
    select string_agg(col, ', ') into _none
    from public._rows_naming('22222222-2222-2222-2222-222222222222') where n = 0;
    assert _none is null, 'FAIL: (0) no row is seeded behind: ' || _none;
    raise notice 'PASS: (0) the account has a row behind every foreign key to an account';
end $$;

set role authenticated;
select set_config('test.uid', :'G', false);
select public.delete_user();
reset role;

do $$
declare
    _h uuid := '11111111-1111-1111-1111-111111111111';
    _g uuid := '22222222-2222-2222-2222-222222222222';
    _left text;
begin
    assert not exists (select 1 from auth.users where id = _g), 'FAIL: (1) the account is still there';
    select string_agg(col, ', ') into _left from public._rows_naming(_g) where n > 0;
    assert _left is null, 'FAIL: (1) rows still name the deleted account: ' || _left;
    raise notice 'PASS: (1) the account is deleted and no row names it';

    assert (select count(*) from auth.users where id = _h) = 1
       and (select count(*) from public.sessions) = 1 and (select count(*) from public.lists) = 1,
        'FAIL: (2) the host, their session or their list is gone';
    assert (select array_agg(source_catalog_id || ':' || coalesce(added_by = _h, false)::text || ':'
                             || (done_at is not null)::text order by position) from public.session_queue)
           = array['added:false:false', 'checked:true:true', 'both:false:true',
                   'removed:false:false', 'host-only:true:false'],
        'FAIL: (2) the host''s queue did not keep its five items as they were, without the name';
    assert (select count(*) from public.list_problems) = 1 and (select count(*) from public.gym_reports) = 1
       and (select count(*) from public.gym_flags) = 1 and (select count(*) from public.problem_beta_videos) = 1,
        'FAIL: (2) a shared row went with the account';
    raise notice 'PASS: (2) what others share stays, without the name';
end $$;

\echo 'ALL 0026 EVERY-TABLE ASSERTIONS PASSED'
