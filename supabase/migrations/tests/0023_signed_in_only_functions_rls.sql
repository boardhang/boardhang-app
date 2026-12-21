-- Assertions for 0023_signed_in_only_functions.sql. Run after stub_supabase.sql +
-- stub_default_privileges.sql + 0002 + 0003 + 0007 + 0008 + 0009 + stub_realtime + 0012 + 0013
-- + 0015 + 0016 + 0017 + 0022 + 0023 + 0023 (see run_rls_test.sh; 0023 is applied twice, to
-- show a second run changes nothing).
--
-- What is under test:
--   (0) The harness has Supabase's default privileges in force, so (1) and (3) prove the
--       migration's REVOKE and not a privilege that was never there.
--   (1) None of the ten functions is executable by PUBLIC or anon; authenticated and the
--       owner keep the right. And no other function of this chain that can be called is
--       open to PUBLIC or anon either.
--   (2) A signed-in person can still do everything the ten are for, and the row policies
--       that call the two membership functions still let members read and keep others out.
--   (3) A direct call by a signed-out client is refused, for all ten, with ids that are real.
--   (4) A signed-out read of the tables behind those policies still finds no rows, and is
--       not refused.
--   (5) The two helpers 0022 closed are still closed.
\set ON_ERROR_STOP on

\set A 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
\set B 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
\set C 'cccccccc-cccc-cccc-cccc-cccccccccccc'
\set S '11111111-1111-1111-1111-111111111111'
\set L '22222222-2222-2222-2222-222222222222'

-- ─────────────────────────────────────────────────────────────────────────────
-- (0) The harness: a function made now is granted to anon and to authenticated BY NAME, as on
-- a hosted project. Read entry by entry, as 0022's assertions do.
create function public._default_privilege_probe_fn() returns int language sql as 'select 1';
do $$
begin
    assert (select count(*)
            from pg_proc p, aclexplode(p.proacl) a
            where p.oid = 'public._default_privilege_probe_fn()'::regprocedure
              and a.privilege_type = 'EXECUTE'
              and a.grantee in ('anon'::regrole, 'authenticated'::regrole)) = 2,
        'FAIL: (0) the default privileges are not in force: load stub_default_privileges.sql first in the chain';
    raise notice 'PASS: (0) the default privileges are in force: a new function is granted to anon and authenticated by name';
end $$;
drop function public._default_privilege_probe_fn();

-- The ten, for the blocks below.
create temp table _ten (fn regprocedure primary key);
insert into _ten values
    ('public.delete_user()'),
    ('public.is_list_member(uuid, uuid)'),
    ('public.is_session_member(uuid, uuid)'),
    ('public.join_session_by_token(uuid)'),
    ('public.session_member_ascents(uuid)'),
    ('public.touch_session(uuid)'),
    ('public.session_invite_token(uuid)'),
    ('public.reorder_session_queue(uuid, uuid[])'),
    ('public.list_my_live_sessions()'),
    ('public.set_session_lit_problem(uuid, text)');

-- ─────────────────────────────────────────────────────────────────────────────
-- (1) Who may run the ten: their owner, authenticated, and nobody else a client can be.
do $$
declare
    _fn   regprocedure;
    _left text;
begin
    for _fn in select fn from _ten loop
        -- The list is there at all: a null list would mean the built-in default, which
        -- includes PUBLIC.
        assert (select p.proacl is not null from pg_proc p where p.oid = _fn),
            'FAIL: (1) ' || _fn::text || ' has no privilege list, so PUBLIC may run it';
        -- Entry by entry. has_function_privilege('anon', ...) alone would not do: it also
        -- answers through PUBLIC, and it would hide which of the two is left.
        select string_agg(
                   case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end, ', ')
        into _left
        from pg_proc p, aclexplode(p.proacl) a
        where p.oid = _fn and (a.grantee = 0 or a.grantee = 'anon'::regrole);
        assert _left is null,
            'FAIL: (1) ' || _fn::text || ' is still granted to: ' || _left;
        assert not has_function_privilege('anon', _fn, 'execute'),
            'FAIL: (1) anon may run ' || _fn::text;
        assert exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                       where p.oid = _fn and a.grantee = 'authenticated'::regrole
                         and a.privilege_type = 'EXECUTE'),
            'FAIL: (1) authenticated has lost the right to run ' || _fn::text;
        assert exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                       where p.oid = _fn and a.grantee = p.proowner
                         and a.privilege_type = 'EXECUTE'),
            'FAIL: (1) the owner of ' || _fn::text || ' has lost its own right to run it';
    end loop;
    raise notice 'PASS: (1) the ten functions are executable by authenticated and their owner, not by PUBLIC or anon';
end $$;

-- (1b) Nothing else either. Every function of this chain that can be called (a trigger
-- function cannot) and that PUBLIC or anon may run. The chain makes none on purpose, so an
-- eleventh function written with the same `revoke ... from public` alone shows up here.
do $$
declare _open text;
begin
    select string_agg(p.oid::regprocedure::text, ', ' order by p.oid::regprocedure::text)
    into _open
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and p.prorettype <> 'trigger'::regtype
      and exists (select 1
                  from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                  where a.privilege_type = 'EXECUTE'
                    and (a.grantee = 0 or a.grantee = 'anon'::regrole));
    assert _open is null,
        'FAIL: (1b) a signed-out caller may still run: ' || _open;
    raise notice 'PASS: (1b) no function of this chain that can be called is open to PUBLIC or anon';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- Fixtures: three accounts. A and B share a session and A has a list; C is a stranger.
-- Everything else is made by the accounts themselves, as signed-in clients.
insert into auth.users (id) values (:'A'), (:'B'), (:'C');

set role authenticated;
select set_config('test.uid', :'A', false);
insert into public.sessions (id, owner_id, name, board_layout_id, expires_at, deleted)
    values (:'S', :'A', 'evening', 7, now() + interval '1 hour', false);
insert into public.lists (id, owner_id, name) values (:'L', :'A', 'projects');
reset role;

-- ─────────────────────────────────────────────────────────────────────────────
-- (2) Signed in, everything still works.
-- (2a) A reads the invite; B joins by it.
set role authenticated;
select set_config('test.uid', :'A', false);
select public.session_invite_token(:'S') as token \gset
select set_config('test.uid', :'B', false);
select count(*) as joined from public.join_session_by_token(:'token') \gset
reset role;
select set_config('test.joined', :'joined', false);
do $$
begin
    assert current_setting('test.joined') = '1',
        'FAIL: (2a) join_session_by_token did not return the session to a signed-in person';
    assert (select count(*) from public.session_members
            where session_id = '11111111-1111-1111-1111-111111111111') = 2,
        'FAIL: (2a) the session does not have its two members after the join';
    raise notice 'PASS: (2a) a signed-in member reads the invite and a signed-in person joins by it';
end $$;

-- (2b) The member-only calls, as B, and the two membership functions called directly.
set role authenticated;
select set_config('test.uid', :'B', false);
do $$
declare
    _s  uuid := '11111111-1111-1111-1111-111111111111';
    _q1 uuid;
    _q2 uuid;
begin
    assert (select count(*) from public.list_my_live_sessions()) = 1,
        'FAIL: (2b) list_my_live_sessions does not show a member their live session';
    perform public.touch_session(_s);
    assert (select count(*) from public.session_member_ascents(_s)) = 2,
        'FAIL: (2b) session_member_ascents does not show a member the two members';
    perform public.set_session_lit_problem(_s, 'prob-1');
    assert (select lit_problem_id from public.sessions where id = _s) = 'prob-1',
        'FAIL: (2b) set_session_lit_problem did not set the problem for a member';

    insert into public.session_queue (session_id, source_catalog_id, added_by, position)
        values (_s, 'prob-1', auth.uid(), 1) returning id into _q1;
    insert into public.session_queue (session_id, source_catalog_id, added_by, position)
        values (_s, 'prob-2', auth.uid(), 2) returning id into _q2;
    perform public.reorder_session_queue(_s, array[_q2, _q1]);
    assert (select array_agg(source_catalog_id order by position) from public.session_queue
            where session_id = _s) = array['prob-2', 'prob-1'],
        'FAIL: (2b) reorder_session_queue did not reorder the queue for a member';

    assert public.is_session_member(_s, auth.uid()),
        'FAIL: (2b) is_session_member does not answer a signed-in member';
    assert not public.is_list_member('22222222-2222-2222-2222-222222222222', auth.uid()),
        'FAIL: (2b) is_list_member answers true for somebody who is not on the list';
    raise notice 'PASS: (2b) a signed-in member lists, touches, reads, lights, queues and reorders as before';
end $$;
reset role;

-- (2c) The row policies that call the two membership functions: members read, a stranger
-- finds nothing, and neither is refused.
set role authenticated;
select set_config('test.uid', :'B', false);
do $$
declare _s uuid := '11111111-1111-1111-1111-111111111111';
begin
    assert (select count(*) from public.sessions where id = _s) = 1,
        'FAIL: (2c) a member cannot read their session';
    assert (select count(*) from public.session_members where session_id = _s) = 2,
        'FAIL: (2c) a member cannot read the roster';
    assert (select count(*) from public.session_queue where session_id = _s) = 2,
        'FAIL: (2c) a member cannot read the queue';
    -- 0012's policy on realtime.messages is the one policy outside `public` that calls
    -- is_session_member. The joins and the queue writes above were broadcast on the
    -- session's channel; a member subscribed to it receives them.
    perform set_config('realtime.topic', 'session:' || _s, false);
    assert (select count(*) from realtime.messages) >= 1,
        'FAIL: (2c) a member cannot receive on their session''s channel';
end $$;
select set_config('test.uid', :'A', false);
do $$
declare _l uuid := '22222222-2222-2222-2222-222222222222';
begin
    assert (select count(*) from public.lists where id = _l) = 1,
        'FAIL: (2c) an owner cannot read their list';
    assert (select count(*) from public.list_members where list_id = _l) = 1,
        'FAIL: (2c) a list member cannot read the roster';
    insert into public.list_problems (list_id, source_catalog_id, added_by)
        values (_l, 'prob-1', auth.uid());
    assert (select count(*) from public.list_problems where list_id = _l) = 1,
        'FAIL: (2c) a list member cannot add to the pile and read it';
end $$;
select set_config('test.uid', :'C', false);
do $$
begin
    assert (select count(*) from public.sessions) = 0
       and (select count(*) from public.session_members) = 0
       and (select count(*) from public.session_queue) = 0
       and (select count(*) from public.lists) = 0
       and (select count(*) from public.list_members) = 0
       and (select count(*) from public.list_problems) = 0,
        'FAIL: (2c) a signed-in stranger reads a session or a list they are not in';
    assert (select count(*) from public.list_my_live_sessions()) = 0,
        'FAIL: (2c) list_my_live_sessions shows a stranger a session';
    assert (select count(*) from realtime.messages) = 0,
        'FAIL: (2c) a signed-in stranger receives on a session''s channel';
    raise notice 'PASS: (2c) members read their session, its channel and their list through the row policies, and a signed-in stranger finds nothing';
end $$;
reset role;

-- ─────────────────────────────────────────────────────────────────────────────
-- (2d) delete_user(), signed in, as the stranger: the account goes, the others stay.
set role authenticated;
select set_config('test.uid', :'C', false);
select public.delete_user();
reset role;
do $$
begin
    assert not exists (select 1 from auth.users where id = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
        'FAIL: (2d) delete_user did not delete the signed-in caller';
    assert (select count(*) from auth.users) = 2,
        'FAIL: (2d) delete_user deleted somebody else';
    raise notice 'PASS: (2d) a signed-in person can still delete their own account';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (3) A signed-out direct call is refused, for each of the ten. The session is live, the
-- list is there and the invite is real, so the only thing in the way is the privilege.
select set_config('test.token', :'token', false);
set role anon;
select set_config('test.uid', '', false);
do $$
declare
    _call  text;
    _calls text[] := array[
        $q$select public.delete_user()$q$,
        $q$select public.is_list_member('22222222-2222-2222-2222-222222222222', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa')$q$,
        $q$select public.is_session_member('11111111-1111-1111-1111-111111111111', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa')$q$,
        $q$select * from public.join_session_by_token(current_setting('test.token')::uuid)$q$,
        $q$select * from public.session_member_ascents('11111111-1111-1111-1111-111111111111')$q$,
        $q$select public.touch_session('11111111-1111-1111-1111-111111111111')$q$,
        $q$select public.session_invite_token('11111111-1111-1111-1111-111111111111')$q$,
        $q$select public.reorder_session_queue('11111111-1111-1111-1111-111111111111', array[]::uuid[])$q$,
        $q$select * from public.list_my_live_sessions()$q$,
        $q$select public.set_session_lit_problem('11111111-1111-1111-1111-111111111111', 'prob-9')$q$
    ];
    _refused int := 0;
begin
    foreach _call in array _calls loop
        begin
            execute _call;
        exception
            when insufficient_privilege then
                -- The refusal is about the function itself, not the schema or a table
                -- behind it.
                if sqlerrm not like 'permission denied for function %' then
                    raise exception 'FAIL: (3) refused, but not for the function (%): %', sqlerrm, _call;
                end if;
                _refused := _refused + 1;
                continue;
            when others then
                -- Reached the function's own body: the privilege did not stop it.
                raise exception 'FAIL: (3) a signed-out client ran (%): %', sqlerrm, _call;
        end;
        raise exception 'FAIL: (3) a signed-out client ran: %', _call;
    end loop;
    assert _refused = 10, 'FAIL: (3) ' || _refused || ' of the ten calls were refused';
    raise notice 'PASS: (3) a signed-out direct call to each of the ten functions is refused';
end $$;

-- (4) Signed out, the tables behind the policies: no rows, and no refusal. A policy written
-- `to authenticated` is not checked for a signed-out read, so the membership functions are
-- never reached. (The harness gives anon the table privileges a hosted project gives.)
do $$
begin
    assert (select count(*) from public.sessions) = 0
       and (select count(*) from public.session_members) = 0
       and (select count(*) from public.session_queue) = 0
       and (select count(*) from public.lists) = 0
       and (select count(*) from public.list_members) = 0
       and (select count(*) from public.list_problems) = 0,
        'FAIL: (4) a signed-out client reads a session or a list';
    -- The session's channel, with the topic still set to it from (2c).
    assert current_setting('realtime.topic') = 'session:11111111-1111-1111-1111-111111111111',
        'FAIL: (4) the channel topic is not set, so the next line would prove nothing';
    assert (select count(*) from realtime.messages) = 0,
        'FAIL: (4) a signed-out client receives on a session''s channel';
    raise notice 'PASS: (4) a signed-out read of the session and list tables and of the session''s channel finds no rows and is not refused';
end $$;
reset role;

-- ─────────────────────────────────────────────────────────────────────────────
-- (5) What 0022 closed is still closed: nobody but the owner on either helper.
do $$
declare _left text;
begin
    select string_agg(p.oid::regprocedure::text || ' to '
                      || case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end, ', ')
    into _left
    from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    where p.oid in ('public.emit_ascent_activity(uuid, int)'::regprocedure,
                    'public.emit_session_membership_change(uuid, uuid, text)'::regprocedure)
      and a.grantee <> p.proowner;
    assert _left is null, 'FAIL: (5) a session nudge helper is granted again: ' || _left;
    raise notice 'PASS: (5) the two session nudge helpers of 0022 are still for their owner only';
end $$;

\echo 'ALL 0023 SIGNED-IN-ONLY FUNCTION ASSERTIONS PASSED'
