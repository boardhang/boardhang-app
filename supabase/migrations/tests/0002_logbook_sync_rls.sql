-- Two-person assertions for the `ascents` rules of 0002_logbook_sync.sql. Run after
-- stub_supabase.sql + the 0002 → 0007 → stub_realtime → 0012 chain + the "Supabase default
-- grants" step (see run_rls_test.sh). That is the 0012 case's chain, so the only trigger a
-- later migration puts on `ascents` (0012's ascents_emit_activity) is live for every write here.
--
-- What is pinned (issue #231, docs/plans/2026-12-21-002-fix-web-attempt-row-clash-plan.md, U1):
--   1. `ascents.id` is one primary key across everyone and the policies are owner-only. A
--      second person who writes under an id the first person holds cannot see the row, and
--      their `insert … on conflict (id) do update` is REFUSED (42501). It is not turned into a
--      row of their own. An id computed from problem and day therefore clashes between people.
--   2. Under different ids two people each hold a live unsent row for the same problem and UTC
--      day, and a lookup by problem, day, `sent = false` and `deleted = false` returns only the
--      caller's row.
--   3. `ascents_unsent_attempt_key`: one person holds at most one live unsent row per problem
--      and UTC day. A send, a row on the next UTC day and a row started after a tombstone are
--      all allowed next to it.
--   4. The update the web app makes on a found row (`tries` and `date`, where the row is still
--      unsent and live) changes one row, and changes no row and raises nothing when the row
--      has become a send or a tombstone in the meantime.
-- Negative cases wrap the refused statement in a block and RAISE when it is wrongly allowed;
-- psql runs with ON_ERROR_STOP so any raise fails the whole run. True state is read after
-- `reset role` (the superuser bypasses row security).
--
-- NB: psql :'A' interpolation does not reach inside a do $$ … $$ block, so the uuids are
-- written as literals there. They are the same constants as the \set lines below.
\set ON_ERROR_STOP on

-- A and B are two signed-in people on the same gym board.
\set A 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
\set B 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'

-- Row ids. A1 stands for the id both people would compute for 'prob-1' on 2026-07-04.
--   A1 = 0000000a-0000-0000-0000-000000000001   A's tries row for prob-1 on 07-04
--   B1 = 0000000b-0000-0000-0000-000000000001   B's tries row for prob-1 on 07-04
-- A live session of A's on board 7, so the 0012 trigger has somebody to tell.
\set S_LIVE '11111111-1111-1111-1111-111111111111'

insert into auth.users (id) values (:'A'), (:'B');
insert into public.sessions (id, owner_id, name, board_layout_id, expires_at, deleted)
    values (:'S_LIVE', :'A', 's-live', 7, now() + interval '1 hour', false);

-- ── A logs 2 tries on prob-1 ──────────────────────────────────────────────────
set role authenticated;
select set_config('test.uid', :'A', false);
insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, problem_grade,
                            tries, comment, sent, board_layout_id)
    values ('0000000a-0000-0000-0000-000000000001', auth.uid(), '2026-07-04T10:00:00Z', 'prob-1',
            'Problem one', '6B+', 2, 'A''s note', false, 7);
do $$
begin
    assert (select count(*) from public.ascents) = 1
       and (select tries from public.ascents
            where id = '0000000a-0000-0000-0000-000000000001') = 2,
        'FAIL: A cannot read the tries row A just saved';
    raise notice 'PASS: A saves and reads an unsent row';
end $$;

-- The chain's trigger on ascents is live: a write made as `authenticated` goes through it.
reset role;
do $$
begin
    assert (select count(*) from realtime.messages
            where event = 'ascents-changed'
              and topic = 'session:11111111-1111-1111-1111-111111111111') = 1,
        'FAIL: the 0012 trigger on ascents did not run for a write made as authenticated';
    raise notice 'PASS: 0012''s ascents trigger is live on this chain';
end $$;

-- ── As B: A's row is hidden, by id ────────────────────────────────────────────
set role authenticated;
select set_config('test.uid', :'B', false);
do $$
begin
    assert not exists (select 1 from public.ascents
                       where id = '0000000a-0000-0000-0000-000000000001'),
        'FAIL: B read A''s unsent row by its id';
    assert (select count(*) from public.ascents) = 0,
        'FAIL: B reads rows before saving any';
    raise notice 'PASS: B''s select of A''s row by id returns no row';
end $$;

-- ── As B: an upsert on the id A holds is refused. This is the failure in issue #231 ──
-- The statement is the one the web app's `.upsert(row, { onConflict: 'id' })` becomes: every
-- column is in the insert and in the `do update set`. The new row is B's own, so the INSERT
-- check passes, the id clashes, and the update of A's row is then refused by row security.
do $$
begin
    begin
        insert into public.ascents (id, user_id, date, source_catalog_id, user_problem_id,
                                    problem_name, problem_grade, voted_grade, tries, stars,
                                    comment, sent, board_layout_id, deleted)
            values ('0000000a-0000-0000-0000-000000000001', auth.uid(), '2026-07-04T11:00:00Z',
                    'prob-1', null, 'Problem one', '6B+', '', 3, 0, '', false, 7, false)
        on conflict (id) do update set
            user_id = excluded.user_id, date = excluded.date,
            source_catalog_id = excluded.source_catalog_id,
            user_problem_id = excluded.user_problem_id,
            problem_name = excluded.problem_name, problem_grade = excluded.problem_grade,
            voted_grade = excluded.voted_grade, tries = excluded.tries, stars = excluded.stars,
            comment = excluded.comment, sent = excluded.sent,
            board_layout_id = excluded.board_layout_id, deleted = excluded.deleted;
        raise exception 'FAIL: B''s upsert on the id of A''s row went through';
    exception when insufficient_privilege then
        raise notice 'PASS: B''s upsert on the id of A''s row is refused (insufficient_privilege)';
    end;
end $$;

reset role;
do $$
begin
    assert (select user_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
               and tries = 2 and comment = 'A''s note' and sent = false and deleted = false
               and date = '2026-07-04T10:00:00Z'
            from public.ascents where id = '0000000a-0000-0000-0000-000000000001'),
        'FAIL: B''s refused upsert changed A''s row';
    assert (select count(*) from public.ascents
            where user_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb') = 0,
        'FAIL: B''s refused upsert left a row of B''s behind';
    raise notice 'PASS: A''s row is unchanged and B has no row';
end $$;

-- ── As B: an update and a delete of A's row by id change no row ───────────────
set role authenticated;
select set_config('test.uid', :'B', false);
do $$
declare _n int;
begin
    update public.ascents set tries = 99, date = '2026-07-04T12:00:00Z'
        where id = '0000000a-0000-0000-0000-000000000001';
    get diagnostics _n = row_count;
    assert _n = 0, 'FAIL: B''s update of A''s row changed ' || _n || ' row(s)';
    delete from public.ascents where id = '0000000a-0000-0000-0000-000000000001';
    get diagnostics _n = row_count;
    assert _n = 0, 'FAIL: B''s delete of A''s row removed ' || _n || ' row(s)';
    raise notice 'PASS: B''s update and delete of A''s row by id change no row';
end $$;

-- ── As B: a row saved in A's name is refused ──────────────────────────────────
do $$
begin
    begin
        insert into public.ascents (id, user_id, date, source_catalog_id, tries, sent, board_layout_id)
            values ('0000000b-0000-0000-0000-0000000000ff', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
                    '2026-07-04T11:00:00Z', 'prob-9', 1, false, 7);
        raise exception 'FAIL: B inserted a row with user_id set to A';
    exception when insufficient_privilege then
        raise notice 'PASS: B''s insert with user_id set to A is refused (insufficient_privilege)';
    end;
end $$;

reset role;
do $$
begin
    assert (select count(*) from public.ascents) = 1
       and (select tries = 2 and date = '2026-07-04T10:00:00Z' and deleted = false
            from public.ascents where id = '0000000a-0000-0000-0000-000000000001'),
        'FAIL: one of B''s refused writes took effect';
    raise notice 'PASS: A''s row is still the only row, unchanged';
end $$;

-- ── AE1: under different ids both people hold a live unsent row for the problem and day ──
set role authenticated;
select set_config('test.uid', :'B', false);
insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, problem_grade,
                            tries, sent, board_layout_id)
    values ('0000000b-0000-0000-0000-000000000001', auth.uid(), '2026-07-04T11:00:00Z', 'prob-1',
            'Problem one', '6B+', 3, false, 7);
do $$
begin
    assert (select count(*) from public.ascents) = 1
       and (select tries from public.ascents
            where id = '0000000b-0000-0000-0000-000000000001') = 3,
        'FAIL: B does not read exactly B''s own row with 3 tries';
    raise notice 'PASS: B saves a row with 3 tries under another id and reads only that row';
end $$;

-- The lookup the web app makes: problem, UTC day, unsent, live. It names no person here, so
-- row security alone is what keeps A's row for the same problem and day out of the answer.
do $$
declare _ids uuid[];
begin
    select array_agg(id) into _ids from public.ascents
        where source_catalog_id = 'prob-1'
          and sent = false and deleted = false
          and date >= '2026-07-04T00:00:00Z' and date < '2026-07-05T00:00:00Z';
    assert _ids = array['0000000b-0000-0000-0000-000000000001'::uuid],
        'FAIL: B''s lookup by problem and UTC day returned ' || coalesce(_ids::text, '<no row>');
    raise notice 'PASS: B''s lookup by problem and UTC day returns B''s row only';
end $$;

select set_config('test.uid', :'A', false);
do $$
begin
    assert (select count(*) from public.ascents) = 1
       and (select tries from public.ascents
            where id = '0000000a-0000-0000-0000-000000000001') = 2,
        'FAIL: A does not read exactly A''s own row, still with 2 tries';
    raise notice 'PASS: A reads only A''s row, still with 2 tries';
end $$;

reset role;
do $$
begin
    assert (select count(*) from public.ascents
            where source_catalog_id = 'prob-1' and sent = false and deleted = false) = 2,
        'FAIL: the table does not hold one live unsent row each for A and B';
    raise notice 'PASS (AE1): A and B each hold a live unsent row for the same problem and UTC day';
end $$;

-- ── The unsent index: one person, one live unsent row per problem and UTC day ──
set role authenticated;
select set_config('test.uid', :'A', false);
do $$
declare _constraint text;
begin
    begin
        insert into public.ascents (id, user_id, date, source_catalog_id, tries, sent, board_layout_id)
            values ('0000000a-0000-0000-0000-000000000002', auth.uid(), '2026-07-04T23:59:59Z',
                    'prob-1', 1, false, 7);
        raise exception 'FAIL: A saved a second live unsent row for the same problem and UTC day';
    exception when unique_violation then
        get stacked diagnostics _constraint = constraint_name;
        assert _constraint = 'ascents_unsent_attempt_key',
            'FAIL: the second row was refused by ' || _constraint || ', not by the unsent index';
        raise notice 'PASS: a second live unsent row the same day is a unique_violation on ascents_unsent_attempt_key';
    end;
end $$;

-- Allowed next to the live unsent row: a send the same day.
insert into public.ascents (id, user_id, date, source_catalog_id, tries, stars, comment, sent, board_layout_id)
    values ('0000000a-0000-0000-0000-000000000003', auth.uid(), '2026-07-04T15:00:00Z', 'prob-1',
            4, 3, 'sent it', true, 7);

-- Allowed: 00:30 UTC on the next day beside 23:30 UTC. The bucket is the UTC calendar day.
insert into public.ascents (id, user_id, date, source_catalog_id, tries, sent, board_layout_id)
    values ('0000000a-0000-0000-0000-000000000004', auth.uid(), '2026-07-04T23:30:00Z', 'prob-2', 1, false, 7),
           ('0000000a-0000-0000-0000-000000000005', auth.uid(), '2026-07-05T00:30:00Z', 'prob-2', 1, false, 7);

-- Allowed: a new unsent row once the first is tombstoned. The tombstone stays a tombstone.
update public.ascents set deleted = true where id = '0000000a-0000-0000-0000-000000000001';
insert into public.ascents (id, user_id, date, source_catalog_id, tries, sent, board_layout_id)
    values ('0000000a-0000-0000-0000-000000000006', auth.uid(), '2026-07-04T16:00:00Z', 'prob-1', 2, false, 7);

do $$
declare _ids uuid[];
begin
    assert (select sent and tries = 4 and stars = 3 and comment = 'sent it'
            from public.ascents where id = '0000000a-0000-0000-0000-000000000003'),
        'FAIL: the send of the same day is not as it was saved';
    assert (select count(*) from public.ascents
            where source_catalog_id = 'prob-2' and sent = false and deleted = false) = 2,
        'FAIL: 23:30 UTC and 00:30 UTC the next day did not make two rows';
    assert (select deleted and tries = 2
            from public.ascents where id = '0000000a-0000-0000-0000-000000000001'),
        'FAIL: the tombstoned row is not a tombstone with its 2 tries';
    -- The lookup skips the tombstone and the send, and finds the row started after them.
    select array_agg(id) into _ids from public.ascents
        where source_catalog_id = 'prob-1'
          and sent = false and deleted = false
          and date >= '2026-07-04T00:00:00Z' and date < '2026-07-05T00:00:00Z';
    assert _ids = array['0000000a-0000-0000-0000-000000000006'::uuid],
        'FAIL: A''s lookup after the tombstone returned ' || coalesce(_ids::text, '<no row>');
    raise notice 'PASS: a send the same day, a row on the next UTC day and a row after a tombstone are all allowed';
end $$;

-- ── The update the web app makes: tries and date, only while the row is live and unsent ──
-- `update … where id = … and sent = false and deleted = false returning *`. On a row that was
-- sent or tombstoned after the lookup found it, no row changes and nothing is raised; the app
-- reads the empty answer as a miss and inserts.
do $$
declare _n int; _tries int;
begin
    update public.ascents set tries = 9, date = '2026-07-04T20:00:00Z'
        where id = '0000000a-0000-0000-0000-000000000001' and sent = false and deleted = false;
    get diagnostics _n = row_count;
    assert _n = 0, 'FAIL: the conditional update changed a tombstone';
    update public.ascents set tries = 9, date = '2026-07-04T20:00:00Z'
        where id = '0000000a-0000-0000-0000-000000000003' and sent = false and deleted = false;
    get diagnostics _n = row_count;
    assert _n = 0, 'FAIL: the conditional update changed a send';
    assert (select deleted and tries = 2 and date = '2026-07-04T10:00:00Z'
            from public.ascents where id = '0000000a-0000-0000-0000-000000000001')
       and (select sent and tries = 4 and stars = 3 and comment = 'sent it'
               and date = '2026-07-04T15:00:00Z'
            from public.ascents where id = '0000000a-0000-0000-0000-000000000003'),
        'FAIL: the tombstone or the send is not as it was';

    update public.ascents set tries = 5, date = '2026-07-04T20:00:00Z'
        where id = '0000000a-0000-0000-0000-000000000006' and sent = false and deleted = false
        returning tries into _tries;
    get diagnostics _n = row_count;
    assert _n = 1 and _tries = 5,
        'FAIL: the conditional update did not change the live unsent row and return it';
    raise notice 'PASS: the tries update changes a live unsent row, and no row once it is sent or tombstoned';
end $$;

-- ── As B: the id clash is the same when A's row is a tombstone ────────────────
-- After A sends the problem, A's tries row is folded in and tombstoned. It still holds its id.
select set_config('test.uid', :'B', false);
do $$
begin
    begin
        insert into public.ascents (id, user_id, date, source_catalog_id, tries, sent, board_layout_id)
            values ('0000000a-0000-0000-0000-000000000001', auth.uid(), '2026-07-04T17:00:00Z',
                    'prob-7', 1, false, 7)
        on conflict (id) do update set
            user_id = excluded.user_id, date = excluded.date,
            source_catalog_id = excluded.source_catalog_id, tries = excluded.tries,
            sent = excluded.sent, deleted = excluded.deleted;
        raise exception 'FAIL: B''s upsert on the id of A''s tombstone went through';
    exception when insufficient_privilege then
        raise notice 'PASS: B''s upsert on the id of A''s tombstone is refused (insufficient_privilege)';
    end;
end $$;

-- ── A problem the person made: the index and the lookup use user_problem_id ───
-- The index key is coalesce(source_catalog_id, user_problem_id::text, ''), so for a user
-- problem the lookup is `user_problem_id = …` together with `source_catalog_id is null`.
select set_config('test.uid', :'A', false);
insert into public.user_problems (id, user_id, name, grade)
    values ('000000a0-0000-0000-0000-000000000001', auth.uid(), 'A''s own problem', '6C');
insert into public.ascents (id, user_id, date, user_problem_id, tries, sent, board_layout_id)
    values ('0000000a-0000-0000-0000-000000000007', auth.uid(), '2026-07-04T18:00:00Z',
            '000000a0-0000-0000-0000-000000000001', 1, false, 7);
do $$
declare _constraint text; _ids uuid[];
begin
    begin
        insert into public.ascents (id, user_id, date, user_problem_id, tries, sent, board_layout_id)
            values ('0000000a-0000-0000-0000-000000000008', auth.uid(), '2026-07-04T19:00:00Z',
                    '000000a0-0000-0000-0000-000000000001', 1, false, 7);
        raise exception 'FAIL: A saved a second live unsent row for the same user problem and UTC day';
    exception when unique_violation then
        get stacked diagnostics _constraint = constraint_name;
        assert _constraint = 'ascents_unsent_attempt_key',
            'FAIL: the second user-problem row was refused by ' || _constraint;
    end;
    select array_agg(id) into _ids from public.ascents
        where user_problem_id = '000000a0-0000-0000-0000-000000000001'
          and source_catalog_id is null
          and sent = false and deleted = false
          and date >= '2026-07-04T00:00:00Z' and date < '2026-07-05T00:00:00Z';
    assert _ids = array['0000000a-0000-0000-0000-000000000007'::uuid],
        'FAIL: the user-problem lookup returned ' || coalesce(_ids::text, '<no row>');
    raise notice 'PASS: a user problem has one live unsent row per UTC day, found by user_problem_id';
end $$;

-- ── True state at the end ─────────────────────────────────────────────────────
reset role;
do $$
begin
    assert (select count(*) from public.ascents
            where user_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb') = 1
       and (select tries = 3 and sent = false and deleted = false
            from public.ascents where id = '0000000b-0000-0000-0000-000000000001'),
        'FAIL: B does not end with exactly the one row of 3 tries';
    assert (select count(*) from public.ascents
            where user_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa') = 6,
        'FAIL: A does not end with the six rows A saved';
    assert (select user_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' and deleted and tries = 2
               and source_catalog_id = 'prob-1'
            from public.ascents where id = '0000000a-0000-0000-0000-000000000001'),
        'FAIL: B''s refused upsert changed A''s tombstone';
    raise notice 'PASS: nothing either person did changed a row of the other';
end $$;
