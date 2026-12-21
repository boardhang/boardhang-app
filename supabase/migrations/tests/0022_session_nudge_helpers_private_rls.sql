-- Assertions for 0022_session_nudge_helpers_private.sql. Run after stub_supabase.sql +
-- stub_default_privileges.sql + the 0002 → 0007 → stub_realtime → 0012 → 0013 chain + 0022
-- (applied twice, to show a second run changes nothing).
--
-- What is under test:
--   (0) The harness has Supabase's default privileges in force, so (1) and (2) prove the
--       migration's REVOKE and not a privilege that was never there.
--   (1) Neither helper is executable by PUBLIC, anon or authenticated.
--   (2) A direct call by a signed-out or a signed-in client is refused and broadcasts nothing.
--   (3) The real paths still broadcast for a signed-in person: opening a session, joining it,
--       logging a climb, changing it, and leaving. The triggers run the helpers as their
--       owner, so they do not need the privilege the clients lost.
\set ON_ERROR_STOP on

\set A 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
\set B 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
\set S '11111111-1111-1111-1111-111111111111'

-- ─────────────────────────────────────────────────────────────────────────────
-- (0) The harness: a function made now is granted to anon and to authenticated BY NAME, as on
-- a hosted project. Without this the rest would pass on a chain that forgot the stub.
-- The privilege list is read entry by entry, as 0019_gyms_rls.sql does for its probe.
-- has_function_privilege('anon', ...) would not do: every new function is executable by
-- PUBLIC, anon is part of PUBLIC, and so it answers true with or without the stub.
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

-- ─────────────────────────────────────────────────────────────────────────────
-- (1) Who may run the two helpers: their owner, and nobody a client can be.
do $$
declare
    _fn   regprocedure;
    _left text;
begin
    foreach _fn in array array[
        'public.emit_ascent_activity(uuid, int)'::regprocedure,
        'public.emit_session_membership_change(uuid, uuid, text)'::regprocedure
    ] loop
        assert not has_function_privilege('anon', _fn, 'execute'),
            'FAIL: (1) anon may run ' || _fn::text;
        assert not has_function_privilege('authenticated', _fn, 'execute'),
            'FAIL: (1) authenticated may run ' || _fn::text;
        -- Every entry of the function's privilege list other than its owner's. A grantee of 0
        -- is PUBLIC.
        select string_agg(
                   case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end, ', ')
        into _left
        from pg_proc p, aclexplode(p.proacl) a
        where p.oid = _fn and a.grantee <> p.proowner;
        assert _left is null,
            'FAIL: (1) ' || _fn::text || ' is still granted to: ' || _left;
        -- The list is there at all (a null list would mean the built-in default, which
        -- includes PUBLIC), and the owner keeps the right the triggers lean on. The owner's
        -- entry is read from the list: the owner here is a superuser, whom
        -- has_function_privilege() answers true for whatever the list says, and the owner on
        -- a hosted project is not one.
        assert (select p.proacl is not null from pg_proc p where p.oid = _fn),
            'FAIL: (1) ' || _fn::text || ' has no privilege list, so PUBLIC may run it';
        assert exists (select 1
                       from pg_proc p, aclexplode(p.proacl) a
                       where p.oid = _fn and a.grantee = p.proowner
                         and a.privilege_type = 'EXECUTE'),
            'FAIL: (1) the owner of ' || _fn::text || ' has lost its own right to run it';
    end loop;
    raise notice 'PASS: (1) the two helpers are executable by their owner only: not by PUBLIC, anon or authenticated';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- Fixtures for (2) and (3): two accounts. Everything else is made by the accounts themselves,
-- as signed-in clients.
insert into auth.users (id) values (:'A'), (:'B');

-- (3a) A opens a session, signed in. The owner-seat trigger seats A, which is a join.
set role authenticated;
select set_config('test.uid', :'A', false);
insert into public.sessions (id, owner_id, name, board_layout_id, expires_at, deleted)
    values (:'S', :'A', 'evening', 7, now() + interval '1 hour', false);
reset role;
do $$
declare _n int; _event text; _payload jsonb; _topic text;
begin
    select count(*) into _n from realtime.messages;
    assert _n = 1, 'FAIL: (3a) opening a session broadcast ' || _n || ' times (expected 1)';
    select event, payload, topic into _event, _payload, _topic from realtime.messages;
    assert _event = 'member-joined'
       and _payload = jsonb_build_object('user_id', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa')
       and _topic = 'session:11111111-1111-1111-1111-111111111111',
        'FAIL: (3a) wrong broadcast: ' || _event || ' ' || _payload::text || ' ' || _topic;
    raise notice 'PASS: (3a) a signed-in person opening a session still broadcasts their own join';
end $$;
delete from realtime.messages;

-- ─────────────────────────────────────────────────────────────────────────────
-- (2) A direct call is refused, for a session that is live and a member who is real, so the
-- only thing standing in the way is the privilege. Signed in, then signed out.
set role authenticated;
select set_config('test.uid', :'A', false);
do $$
begin
    begin
        perform public.emit_ascent_activity('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 7);
        raise exception 'FAIL: (2) a signed-in client ran emit_ascent_activity';
    exception when insufficient_privilege then null;
    end;
    begin
        perform public.emit_session_membership_change(
            '11111111-1111-1111-1111-111111111111', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'member-joined');
        raise exception 'FAIL: (2) a signed-in client ran emit_session_membership_change';
    exception when insufficient_privilege then null;
    end;
end $$;
reset role;
set role anon;
select set_config('test.uid', '', false);
do $$
begin
    begin
        perform public.emit_ascent_activity('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 7);
        raise exception 'FAIL: (2) a signed-out client ran emit_ascent_activity';
    exception when insufficient_privilege then null;
    end;
    begin
        perform public.emit_session_membership_change(
            '11111111-1111-1111-1111-111111111111', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'member-joined');
        raise exception 'FAIL: (2) a signed-out client ran emit_session_membership_change';
    exception when insufficient_privilege then null;
    end;
end $$;
reset role;
do $$
declare _n int;
begin
    select count(*) into _n from realtime.messages;
    assert _n = 0, 'FAIL: (2) the refused calls broadcast ' || _n || ' times';
    raise notice 'PASS: (2) a direct call to either helper is refused, signed in and signed out, and broadcasts nothing';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (3b) B joins by the invite, signed in.
set role authenticated;
select set_config('test.uid', :'A', false);
select public.session_invite_token(:'S') as token \gset
select set_config('test.uid', :'B', false);
select count(*) as joined from public.join_session_by_token(:'token') \gset
reset role;
do $$
declare _n int; _event text; _payload jsonb;
begin
    select count(*) into _n from realtime.messages;
    assert _n = 1, 'FAIL: (3b) joining broadcast ' || _n || ' times (expected 1)';
    select event, payload into _event, _payload from realtime.messages;
    assert _event = 'member-joined'
       and _payload = jsonb_build_object('user_id', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'),
        'FAIL: (3b) wrong broadcast: ' || _event || ' ' || _payload::text;
    raise notice 'PASS: (3b) a signed-in person joining by the invite still broadcasts member-joined';
end $$;
delete from realtime.messages;

-- (3c) B logs a climb on the session's board, then changes it, signed in.
set role authenticated;
select set_config('test.uid', :'B', false);
insert into public.ascents (id, user_id, date, source_catalog_id, sent, board_layout_id)
    values ('99999999-9999-9999-9999-999999999999', :'B', now(), 'prob-1', true, 7);
update public.ascents set stars = 3 where id = '99999999-9999-9999-9999-999999999999';
reset role;
do $$
declare _n int; _bad int;
begin
    select count(*) into _n from realtime.messages;
    assert _n = 2, 'FAIL: (3c) logging and changing a climb broadcast ' || _n || ' times (expected 2)';
    select count(*) into _bad from realtime.messages
    where event <> 'ascents-changed'
       or payload <> jsonb_build_object('author', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb')
       or topic <> 'session:11111111-1111-1111-1111-111111111111'
       or not private;
    assert _bad = 0, 'FAIL: (3c) ' || _bad || ' of the broadcasts are not the expected nudge';
    raise notice 'PASS: (3c) a signed-in person logging and changing a climb still nudges their session';
end $$;
delete from realtime.messages;

-- (3d) B leaves, signed in.
set role authenticated;
select set_config('test.uid', :'B', false);
delete from public.session_members where session_id = :'S' and user_id = :'B';
reset role;
do $$
declare _n int; _event text; _payload jsonb;
begin
    select count(*) into _n from realtime.messages;
    assert _n = 1, 'FAIL: (3d) leaving broadcast ' || _n || ' times (expected 1)';
    select event, payload into _event, _payload from realtime.messages;
    assert _event = 'member-left'
       and _payload = jsonb_build_object('user_id', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'),
        'FAIL: (3d) wrong broadcast: ' || _event || ' ' || _payload::text;
    raise notice 'PASS: (3d) a signed-in person leaving still broadcasts member-left';
end $$;

\echo 'ALL 0022 SESSION-NUDGE-HELPER ASSERTIONS PASSED'
