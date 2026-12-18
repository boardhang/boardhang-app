-- Assertions for 0019_gyms.sql. Run after stub_supabase.sql + stub_default_privileges.sql +
-- 0002 + 0019 (see run_rls_test.sh). The runner's post-migration grant block deliberately does
-- NOT name the four gym tables: they are created with Supabase's default grants (the stub), and
-- the migration's own REVOKEs and GRANTs are what these assertions exercise.
--
-- Behaviours under test (plans docs/plans/2026-12-14-002-feat-gym-setup-reports-plan.md, U1, and
-- docs/plans/2026-12-16-001-feat-gym-several-boards-plan.md, U1; AE1 to AE9 are that plan's
-- acceptance examples):
--   (0)  The harness has Supabase's default privileges in force, so (B) and (C) prove the
--        migration's statements and not an empty starting point.
--   (S)  Table shape, defaults and check constraints are the fixed contract. The two helpers
--        behind the row checks answer true or false for any input, and never null or an error.
--        A gym's state always agrees with its list of boards.
--   (A)  anon and authenticated read gyms that are not closed, and no closed gym.
--   (B)  anon and authenticated cannot write gyms, and cannot read or write the two logs or
--        the settings row. Denied by the table privilege, with the row unchanged.
--   (C)  PUBLIC cannot execute either function; anon and authenticated can. The three
--        validation helpers are callable by no client role, and by the service role.
--   (D)  A signed-out report on a gym with no board applies (AE1). Hold sets are stored sorted
--        and without duplicates. First report wins; a device reports one board of a gym once;
--        a listed board never changes (AE4, AE5); a closed or unknown gym is refused without a
--        log row. Both functions take their arguments by name from a JSON body.
--   (E)  Invalid input returns "invalid" and writes nothing. The board and angle matrix.
--   (F)  Limits on reports: 5 per device and 200 for all devices per 24 hours. Unapplied and
--        voided rows count. The pause switch. The order of the answers: invalid, paused,
--        already sent, limit, then the gym.
--   (G)  The caller's user id is logged when signed in. Deleting the account keeps the row and
--        drops the link, and a token whose account is gone still reports a FIRST board. A
--        voided row no longer blocks its device.
--   (N)  A further board: signed out changes nothing and leaves no record (AE3); signed in it
--        is added as reported, in order, with the gym's state and other boards as they were
--        (AE2); two boards from one device (AE7); one a day per account and 20 for all (AE8);
--        an account that is missing, anonymous, banned, soft-deleted or unconfirmed is not
--        signed in (AE9); where these answers come in the order of the checks.
--   (H)  Flags: stored open with every listed board, the suggestion, the board it is about and
--        the cleaned note; the gym never changes; no setup, already sent, invalid, unknown gym.
--   (I)  Limits on flags, counted apart from reports. The flag pause switch.
--   (J)  The unique-index path: a row that appears between the check and the write ends as
--        "already_sent", not as an error, and leaves the gym as it was. Any other collision
--        stays an error. Both functions refuse to run above READ COMMITTED.
--   (K)  The service role does the owner's work, the row checks included.
--   (L)  Races, over two real connections: two devices on one gym, one device twice, the last
--        slot under each limit, two further boards at once, and the owner changing a gym while
--        a report or a flag is in flight.
--   (T)  The owner's compare-and-set: `updated_at` read as text and sent back as a filter
--        matches the row, stops matching after any write, and does not depend on the time zone.
--   (M)  Row level security is a second layer: with the table privileges handed back, the
--        three private tables still show and take nothing.
-- The guard at the top of the migration (it stops on a `gyms` table in the one-board shape) is
-- exercised by run_rls_test.sh, on a database of its own.
-- Every negative case RAISEs if the denied thing was allowed; psql runs with ON_ERROR_STOP,
-- so any raise fails the whole run. A block that needs both the caller's role and the owner's
-- view switches with `set local role` and `reset role` inside the block.
\set ON_ERROR_STOP on

-- Users: U exists until (G) deletes it; 99999999-… never does (a token that outlived its
-- account). The 2222… accounts are for further boards, and each of the four after A, B and C
-- fails exactly one part of "signed in".
\set U '11111111-1111-1111-1111-111111111111'

-- ─────────────────────────────────────────────────────────────────────────────
-- (0) The harness: Supabase's default privileges are in force
-- A table, sequence and function created now, as the migration's were, are granted to anon and
-- authenticated in full and to service_role not at all. Without this the "permission denied"
-- assertions below would pass on a migration that revoked nothing.
create table public._default_privilege_probe (x int);
create sequence public._default_privilege_probe_seq;
create function public._default_privilege_probe_fn() returns int language sql as 'select 1';
do $$
begin
    assert has_table_privilege('anon', 'public._default_privilege_probe', 'insert')
       and has_table_privilege('anon', 'public._default_privilege_probe', 'truncate')
       and has_table_privilege('authenticated', 'public._default_privilege_probe', 'delete')
       and has_sequence_privilege('anon', 'public._default_privilege_probe_seq', 'usage')
       and has_sequence_privilege('authenticated', 'public._default_privilege_probe_seq', 'usage'),
        'FAIL: no default grants to anon/authenticated in this chain (is stub_default_privileges.sql '
        'first in it?): the migration''s REVOKEs would go untested';
    assert (select count(*) from pg_proc p, aclexplode(p.proacl) a
            where p.oid = 'public._default_privilege_probe_fn()'::regprocedure
              and a.grantee in ('anon'::regrole, 'authenticated'::regrole)) = 2,
        'FAIL: no default function grants to anon/authenticated: the function REVOKEs would go untested';
    assert not has_table_privilege('service_role', 'public._default_privilege_probe', 'select'),
        'FAIL: service_role has default grants here: the migration''s GRANT to it would go untested';
    raise notice 'PASS: the harness grants new public objects to anon/authenticated by default, and nothing to service_role';
end $$;
drop function public._default_privilege_probe_fn();
drop sequence public._default_privilege_probe_seq;
drop table public._default_privilege_probe;

-- ─────────────────────────────────────────────────────────────────────────────
-- Seed, as the superuser (the service-role equivalent: bypasses RLS).
insert into auth.users (id, email_confirmed_at) values (:'U', now() - interval '30 days');
insert into auth.users (id, is_anonymous, banned_until, deleted_at, email_confirmed_at) values
    -- A, B and C: signed in, in every sense of the word
    ('22222222-2222-2222-2222-00000000000a', false, null, null, now() - interval '30 days'),
    ('22222222-2222-2222-2222-00000000000b', false, null, null, now() - interval '30 days'),
    -- a ban that has run out is no ban
    ('22222222-2222-2222-2222-00000000000c', false, now() - interval '1 day', null, now() - interval '30 days'),
    -- an anonymous sign-in, a banned account, a soft-deleted one, and one whose email is not confirmed
    ('22222222-2222-2222-2222-0000000000a1', true,  null, null, now() - interval '30 days'),
    ('22222222-2222-2222-2222-0000000000b1', false, now() + interval '1 day', null, now() - interval '30 days'),
    ('22222222-2222-2222-2222-0000000000d1', false, null, now() - interval '1 minute', now() - interval '30 days'),
    ('22222222-2222-2222-2222-0000000000e1', false, null, null, null);
-- 33333333-…-0001 to -0030: thirty more real accounts, for the 20 a day of all accounts.
insert into auth.users (id, email_confirmed_at)
select ('33333333-3333-3333-3333-' || lpad(n::text, 12, '0'))::uuid, now() - interval '30 days'
from generate_series(1, 30) as n;

-- gym-0001 … gym-0060: unconfirmed, inserted with the required columns only.
insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
select 'gym-' || lpad(n::text, 4, '0'), 'gym-' || n, 'sweden', 'umea', 'Gym ' || n,
       'Sweden', 'Umeå', 63.8258, 20.263
from generate_series(1, 60) as n;

-- One gym of each other state, with every optional column filled in on the first.
insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng,
                         address, website, instagram, led, state, boards)
values
    ('gym-0901', 'confirmed-gym', 'sweden', 'umea', 'Confirmed gym', 'Sweden', 'Umeå', 63.82, 20.26,
     'Storgatan 1', 'https://example.test', 'blocschmiede', true, 'confirmed',
     '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
    ('gym-0902', 'closed-gym', 'sweden', 'umea', 'Closed gym', 'Sweden', 'Umeå', 63.83, 20.27,
     null, null, null, null, 'closed', '[]'),
    ('gym-0903', 'reported-gym', 'sweden', 'umea', 'Reported gym', 'Sweden', 'Umeå', 63.84, 20.28,
     null, null, null, false, 'reported',
     '[{"layout_id": 3, "angle": 25, "hold_sets": [5, 6], "state": "reported"}]');

-- gym-0911 … gym-0919: confirmed, for the flag limits.
insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng,
                         state, boards)
select 'gym-0' || (910 + n)::text, 'listed-' || n, 'sweden', 'lulea', 'Listed ' || n,
       'Sweden', 'Luleå', 65.58, 22.15, 'confirmed',
       '[{"layout_id": 2, "angle": 40, "hold_sets": null, "state": "confirmed"}]'::jsonb
from generate_series(1, 9) as n;

-- gym-0921 … gym-0980: confirmed with a Masters 2019 at 40°, the gym of AE2 sixty times over,
-- for the further-board cases of (N) and the races of (L).
insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng,
                         state, boards)
select 'gym-0' || (920 + n)::text, 'further-' || n, 'sweden', 'kiruna', 'Further ' || n,
       'Sweden', 'Kiruna', 67.86, 20.23, 'confirmed',
       '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'::jsonb
from generate_series(1, 60) as n;

-- ─────────────────────────────────────────────────────────────────────────────
-- (S) Shape, defaults and checks
do $$
declare v_diff text;
begin
    with expected(tbl, col, typ, required) as (values
        ('gyms', 'id', 'text', true),
        ('gyms', 'slug', 'text', true),
        ('gyms', 'country_slug', 'text', true),
        ('gyms', 'city_slug', 'text', true),
        ('gyms', 'name', 'text', true),
        ('gyms', 'country', 'text', true),
        ('gyms', 'city', 'text', true),
        ('gyms', 'lat', 'double precision', true),
        ('gyms', 'lng', 'double precision', true),
        ('gyms', 'address', 'text', false),
        ('gyms', 'website', 'text', false),
        ('gyms', 'instagram', 'text', false),
        ('gyms', 'led', 'boolean', false),
        ('gyms', 'state', 'text', true),
        ('gyms', 'boards', 'jsonb', true),
        ('gyms', 'updated_at', 'timestamp with time zone', true),
        ('gym_reports', 'id', 'bigint', true),
        ('gym_reports', 'gym_id', 'text', true),
        ('gym_reports', 'device_id', 'uuid', true),
        ('gym_reports', 'user_id', 'uuid', false),
        ('gym_reports', 'layout_id', 'integer', true),
        ('gym_reports', 'angle', 'integer', true),
        ('gym_reports', 'hold_sets', 'integer[]', false),
        ('gym_reports', 'applied', 'boolean', true),
        ('gym_reports', 'further', 'boolean', true),
        ('gym_reports', 'voided', 'boolean', true),
        ('gym_reports', 'created_at', 'timestamp with time zone', true),
        ('gym_flags', 'id', 'bigint', true),
        ('gym_flags', 'gym_id', 'text', true),
        ('gym_flags', 'device_id', 'uuid', true),
        ('gym_flags', 'user_id', 'uuid', false),
        ('gym_flags', 'listed_boards', 'jsonb', true),
        ('gym_flags', 'about_layout_id', 'integer', false),
        ('gym_flags', 'about_angle', 'integer', false),
        ('gym_flags', 'suggested_layout_id', 'integer', false),
        ('gym_flags', 'suggested_angle', 'integer', false),
        ('gym_flags', 'suggested_hold_sets', 'integer[]', false),
        ('gym_flags', 'note', 'text', false),
        ('gym_flags', 'resolved', 'boolean', true),
        ('gym_flags', 'created_at', 'timestamp with time zone', true),
        ('gym_report_settings', 'id', 'boolean', true),
        ('gym_report_settings', 'reports_open', 'boolean', true),
        ('gym_report_settings', 'flags_open', 'boolean', true)
    ),
    actual as (
        select c.relname::text as tbl, a.attname::text as col,
               format_type(a.atttypid, a.atttypmod) as typ, a.attnotnull as required
        from pg_attribute a
        join pg_class c on c.oid = a.attrelid
        where c.relnamespace = 'public'::regnamespace
          and c.relname in ('gyms', 'gym_reports', 'gym_flags', 'gym_report_settings')
          and a.attnum > 0 and not a.attisdropped
    ),
    diff as (
        (select 'missing or different: ' as what, e.* from (select * from expected except select * from actual) e)
        union all
        (select 'not in the contract: ', x.* from (select * from actual except select * from expected) x)
    )
    select string_agg(what || tbl || '.' || col || ' ' || typ || case when required then ' not null' else '' end, '; ')
    into v_diff from diff;
    assert v_diff is null, 'FAIL: the tables differ from the contract. ' || v_diff;
    raise notice 'PASS: all four tables have exactly the contract''s columns, types and nullability';
end $$;

do $$
declare g public.gyms; s public.gym_report_settings; n int;
begin
    -- A gym inserted with the required columns only is unconfirmed with an empty list of boards.
    select * into g from public.gyms where id = 'gym-0001';
    assert g.state = 'unconfirmed' and g.boards = '[]'::jsonb
       and g.address is null and g.website is null and g.instagram is null and g.led is null
       and g.updated_at is not null,
        'FAIL: a gym inserted with the required columns only is not a plain unconfirmed gym';

    -- The settings row exists, is the only one, and both switches start open.
    select count(*) into n from public.gym_report_settings;
    assert n = 1, 'FAIL: expected exactly one settings row, got ' || n;
    select * into s from public.gym_report_settings;
    assert s.id and s.reports_open and s.flags_open, 'FAIL: the settings row does not start open';
    begin
        insert into public.gym_report_settings (id) values (true);
        raise exception 'FAIL: a second settings row was accepted';
    exception when unique_violation then null;
    end;
    begin
        insert into public.gym_report_settings (id) values (false);
        raise exception 'FAIL: a settings row with id false was accepted';
    exception when check_violation then null;
    end;
    raise notice 'PASS: column defaults; one settings row, open, and no second row possible';
end $$;

-- The two helpers behind the row checks (KTD3). A check constraint passes on null, so each
-- helper must answer true or false for ANY value: never null, and never an error, which would
-- turn a refused row into a failed statement of another kind.
do $$
declare c record; v boolean; v_state text;
begin
    -- Lists that are valid.
    for c in select * from (values
        ('an empty list', '[]'),
        ('one board, hold sets not known',
         '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('one board with hold sets',
         '[{"layout_id": 4, "angle": 25, "hold_sets": [11, 12], "state": "reported"}]'),
        ('one board with an empty hold-set list',
         '[{"layout_id": 4, "angle": 25, "hold_sets": [], "state": "reported"}]'),
        ('twelve hold sets from 1 to 99',
         '[{"layout_id": 5, "angle": 40, "hold_sets": [1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 99], "state": "reported"}]'),
        ('two board types in order',
         '[{"layout_id": 4, "angle": 25, "hold_sets": [11, 12], "state": "reported"},
           {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('one board type at both angles, 40 before 25 (a wall that tilts)',
         '[{"layout_id": 2, "angle": 40, "hold_sets": null, "state": "confirmed"},
           {"layout_id": 2, "angle": 25, "hold_sets": null, "state": "confirmed"}]'),
        ('the keys of an entry in any order',
         '[{"state": "confirmed", "hold_sets": null, "angle": 40, "layout_id": 7}]'),
        ('every board and angle the app has',
         '[{"layout_id": 2, "angle": 40, "hold_sets": null, "state": "confirmed"},
           {"layout_id": 2, "angle": 25, "hold_sets": null, "state": "reported"},
           {"layout_id": 3, "angle": 40, "hold_sets": null, "state": "confirmed"},
           {"layout_id": 3, "angle": 25, "hold_sets": null, "state": "reported"},
           {"layout_id": 4, "angle": 40, "hold_sets": null, "state": "confirmed"},
           {"layout_id": 4, "angle": 25, "hold_sets": null, "state": "reported"},
           {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"},
           {"layout_id": 5, "angle": 25, "hold_sets": null, "state": "reported"},
           {"layout_id": 6, "angle": 40, "hold_sets": null, "state": "confirmed"},
           {"layout_id": 7, "angle": 40, "hold_sets": null, "state": "reported"}]')
    ) as t(what, boards) loop
        v := public.gym_boards_are_valid(c.boards::jsonb);
        assert v is true, format('FAIL: gym_boards_are_valid refused %s (%s)', c.what, v);
    end loop;

    -- Values that are not a valid list. Each is one valid board with ONE thing wrong, or not
    -- a list at all. Every one must answer false: not null, and not an error.
    for c in select * from (values
        ('JSON null in place of the list', 'null'),
        ('an object in place of the list', '{}'),
        ('one board, not in a list', '{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}'),
        ('a string in place of the list', '"boards"'),
        ('a number in place of the list', '5'),
        ('true in place of the list', 'true'),
        ('an entry that is a number', '[5]'),
        ('an entry that is a string', '["MoonBoard 2016"]'),
        ('an entry that is null', '[null]'),
        ('an entry that is a list', '[[]]'),
        ('an entry that is a list of the four key names', '[["layout_id", "angle", "hold_sets", "state"]]'),
        ('an entry with no keys', '[{}]'),
        ('a valid entry followed by one that is not an object',
         '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}, 5]'),
        ('a layout that is text', '[{"layout_id": "5", "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('a layout that is a fraction', '[{"layout_id": 5.5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('a layout written as 5.0', '[{"layout_id": 5.0, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('a layout that is null', '[{"layout_id": null, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('a layout that is true', '[{"layout_id": true, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('a layout past the integer range',
         '[{"layout_id": 99999999999999999999, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('a layout of 1e30', '[{"layout_id": 1e30, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('a negative layout', '[{"layout_id": -5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('a layout the app does not have', '[{"layout_id": 8, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('an angle that is text', '[{"layout_id": 5, "angle": "40", "hold_sets": null, "state": "confirmed"}]'),
        ('an angle that is a fraction', '[{"layout_id": 5, "angle": 40.5, "hold_sets": null, "state": "confirmed"}]'),
        ('an angle written as 40.0', '[{"layout_id": 5, "angle": 40.0, "hold_sets": null, "state": "confirmed"}]'),
        ('an angle that is null', '[{"layout_id": 5, "angle": null, "hold_sets": null, "state": "confirmed"}]'),
        ('an angle past the integer range',
         '[{"layout_id": 5, "angle": 3000000000, "hold_sets": null, "state": "confirmed"}]'),
        ('an angle the board does not have', '[{"layout_id": 5, "angle": 30, "hold_sets": null, "state": "confirmed"}]'),
        ('a Mini at 25', '[{"layout_id": 6, "angle": 25, "hold_sets": null, "state": "confirmed"}]'),
        ('hold sets that are an object', '[{"layout_id": 5, "angle": 40, "hold_sets": {}, "state": "confirmed"}]'),
        ('hold sets that are a number', '[{"layout_id": 5, "angle": 40, "hold_sets": 17, "state": "confirmed"}]'),
        ('hold sets that are text', '[{"layout_id": 5, "angle": 40, "hold_sets": "17,18", "state": "confirmed"}]'),
        ('hold sets that hold a string', '[{"layout_id": 5, "angle": 40, "hold_sets": [17, "18"], "state": "confirmed"}]'),
        ('hold sets that hold null', '[{"layout_id": 5, "angle": 40, "hold_sets": [17, null], "state": "confirmed"}]'),
        ('hold sets that hold a fraction', '[{"layout_id": 5, "angle": 40, "hold_sets": [17.5], "state": "confirmed"}]'),
        ('hold sets that hold true', '[{"layout_id": 5, "angle": 40, "hold_sets": [true], "state": "confirmed"}]'),
        ('nested hold sets', '[{"layout_id": 5, "angle": 40, "hold_sets": [[17, 18]], "state": "confirmed"}]'),
        ('unsorted hold sets', '[{"layout_id": 5, "angle": 40, "hold_sets": [18, 17], "state": "confirmed"}]'),
        ('a repeated hold set', '[{"layout_id": 5, "angle": 40, "hold_sets": [17, 17], "state": "confirmed"}]'),
        ('a hold-set id of 0', '[{"layout_id": 5, "angle": 40, "hold_sets": [0, 17], "state": "confirmed"}]'),
        ('a hold-set id of 100', '[{"layout_id": 5, "angle": 40, "hold_sets": [17, 100], "state": "confirmed"}]'),
        ('a hold-set id past the integer range',
         '[{"layout_id": 5, "angle": 40, "hold_sets": [99999999999999999999], "state": "confirmed"}]'),
        ('13 hold sets',
         '[{"layout_id": 5, "angle": 40, "hold_sets": [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13], "state": "confirmed"}]'),
        ('an unknown key',
         '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed", "board_name": "MoonBoard Masters 2019"}]'),
        ('a key in the file''s spelling', '[{"layoutId": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('no layout_id', '[{"angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('no angle', '[{"layout_id": 5, "hold_sets": null, "state": "confirmed"}]'),
        ('no hold_sets', '[{"layout_id": 5, "angle": 40, "state": "confirmed"}]'),
        ('no state', '[{"layout_id": 5, "angle": 40, "hold_sets": null}]'),
        ('a misspelt layout_id key', '[{"layout": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('a misspelt angle key', '[{"layout_id": 5, "degrees": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('a misspelt hold_sets key', '[{"layout_id": 5, "angle": 40, "holdSets": null, "state": "confirmed"}]'),
        ('a misspelt state key', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "status": "confirmed"}]'),
        ('a status of unconfirmed', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "unconfirmed"}]'),
        ('a status of closed', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "closed"}]'),
        ('a status of Confirmed', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "Confirmed"}]'),
        ('a status that is null', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": null}]'),
        ('a status that is a number', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": 1}]'),
        ('a repeated board and angle',
         '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"},
           {"layout_id": 5, "angle": 40, "hold_sets": [17], "state": "reported"}]'),
        ('boards out of order by layout',
         '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"},
           {"layout_id": 4, "angle": 25, "hold_sets": null, "state": "reported"}]'),
        ('one board type with 25 before 40',
         '[{"layout_id": 2, "angle": 25, "hold_sets": null, "state": "confirmed"},
           {"layout_id": 2, "angle": 40, "hold_sets": null, "state": "confirmed"}]')
    ) as t(what, boards) loop
        v := public.gym_boards_are_valid(c.boards::jsonb);
        assert v is false, format('FAIL: gym_boards_are_valid answered %s for %s', coalesce(v::text, 'null'), c.what);
        -- the other helper must stand the same junk, whatever it answers
        foreach v_state in array array['unconfirmed', 'reported', 'confirmed', 'closed', 'verified', ''] loop
            v := public.gym_state_fits_boards(v_state, c.boards::jsonb);
            assert v is not null, format('FAIL: gym_state_fits_boards(%L, …) answered null for %s', v_state, c.what);
        end loop;
        v := public.gym_state_fits_boards(null, c.boards::jsonb);
        assert v is false, format('FAIL: gym_state_fits_boards(null, …) answered %s for %s', coalesce(v::text, 'null'), c.what);
    end loop;
    v := public.gym_boards_are_valid(null);
    assert v is false, 'FAIL: gym_boards_are_valid answered ' || coalesce(v::text, 'null') || ' for an SQL null';

    -- A state and a list that agree (R4) …
    for c in select * from (values
        ('unconfirmed', '[]'),
        ('closed', '[]'),
        ('reported', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]'),
        ('reported', '[{"layout_id": 4, "angle": 25, "hold_sets": null, "state": "reported"},
                       {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]'),
        ('confirmed', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('confirmed', '[{"layout_id": 4, "angle": 25, "hold_sets": null, "state": "reported"},
                        {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('confirmed', '[{"layout_id": 4, "angle": 25, "hold_sets": null, "state": "confirmed"},
                        {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]')
    ) as t(state, boards) loop
        v := public.gym_state_fits_boards(c.state, c.boards::jsonb);
        assert v is true, format('FAIL: gym_state_fits_boards refused %s with %s (%s)', c.state, c.boards, v);
    end loop;
    -- … and ones that do not.
    for c in select * from (values
        ('unconfirmed', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]'),
        ('closed', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('reported', '[]'),
        ('reported', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('reported', '[{"layout_id": 4, "angle": 25, "hold_sets": null, "state": "reported"},
                       {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('confirmed', '[]'),
        ('confirmed', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]'),
        ('confirmed', '[5]'),
        ('confirmed', '[null]'),
        ('confirmed', '["confirmed"]'),
        ('verified', '[]'),
        ('verified', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('', '[]'),
        ('Confirmed', '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
        ('unconfirmed', 'null'),
        ('unconfirmed', '{}'),
        ('closed', '""'),
        ('reported', 'null'),
        ('reported', '{"state": "reported"}'),
        ('confirmed', '{"state": "confirmed"}'),
        ('confirmed', '"confirmed"'),
        ('confirmed', '5')
    ) as t(state, boards) loop
        v := public.gym_state_fits_boards(c.state, c.boards::jsonb);
        assert v is false,
            format('FAIL: gym_state_fits_boards answered %s for %s with %s', coalesce(v::text, 'null'), c.state, c.boards);
    end loop;
    assert public.gym_state_fits_boards('unconfirmed', null) is false
       and public.gym_state_fits_boards('confirmed', null) is false
       and public.gym_state_fits_boards(null, '[]'::jsonb) is false
       and public.gym_state_fits_boards(null, null) is false,
        'FAIL: gym_state_fits_boards answered something other than false for an SQL null';
    raise notice 'PASS: the two helpers answer true for every valid list and agreeing state, and false, never null and never an error, for everything else';
end $$;

-- The row checks, as the service role: the role the owner's scripts write as, and one with no
-- default grants in this harness, so this also proves the migration's grants on the helpers (a
-- check runs with the writer's privileges). Each statement is one broken row, and must be
-- refused by the named check.
set role service_role;
do $$
declare c record; v_name text;
begin
    for c in select * from (values
        -- a state outside the four
        ('gyms_state_fits_boards', $q$update public.gyms set state = 'verified' where id = 'gym-0050'$q$),
        -- R4: reported or confirmed with no board
        ('gyms_state_fits_boards', $q$update public.gyms set state = 'reported' where id = 'gym-0050'$q$),
        ('gyms_state_fits_boards', $q$update public.gyms set state = 'confirmed' where id = 'gym-0050'$q$),
        ('gyms_state_fits_boards', $q$update public.gyms set boards = '[]' where id = 'gym-0901'$q$),
        ('gyms_state_fits_boards', $q$update public.gyms set boards = '[]' where id = 'gym-0903'$q$),
        -- R4: confirmed with no confirmed board
        ('gyms_state_fits_boards',
         $q$update public.gyms set state = 'confirmed',
                boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]'
            where id = 'gym-0050'$q$),
        ('gyms_state_fits_boards', $q$update public.gyms set state = 'confirmed' where id = 'gym-0903'$q$),
        -- R4: reported with a confirmed board
        ('gyms_state_fits_boards',
         $q$update public.gyms set state = 'reported',
                boards = '[{"layout_id": 4, "angle": 25, "hold_sets": null, "state": "reported"},
                           {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'
            where id = 'gym-0050'$q$),
        ('gyms_state_fits_boards', $q$update public.gyms set state = 'reported' where id = 'gym-0901'$q$),
        -- R4: unconfirmed or closed with a board
        ('gyms_state_fits_boards',
         $q$update public.gyms set boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]'
            where id = 'gym-0050'$q$),
        ('gyms_state_fits_boards', $q$update public.gyms set state = 'closed' where id = 'gym-0901'$q$),
        ('gyms_state_fits_boards', $q$update public.gyms set state = 'unconfirmed' where id = 'gym-0903'$q$),
        ('gyms_state_fits_boards',
         $q$update public.gyms set boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'
            where id = 'gym-0902'$q$),
        -- R3: the same board and angle twice
        ('gyms_boards_valid',
         $q$update public.gyms set state = 'confirmed',
                boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"},
                           {"layout_id": 5, "angle": 40, "hold_sets": [17], "state": "reported"}]'
            where id = 'gym-0050'$q$),
        -- KTD2: out of order, by layout and by angle
        ('gyms_boards_valid',
         $q$update public.gyms set state = 'confirmed',
                boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"},
                           {"layout_id": 4, "angle": 25, "hold_sets": null, "state": "reported"}]'
            where id = 'gym-0050'$q$),
        ('gyms_boards_valid',
         $q$update public.gyms set state = 'confirmed',
                boards = '[{"layout_id": 2, "angle": 25, "hold_sets": null, "state": "confirmed"},
                           {"layout_id": 2, "angle": 40, "hold_sets": null, "state": "confirmed"}]'
            where id = 'gym-0050'$q$),
        -- a board the app does not have at that angle
        ('gyms_boards_valid',
         $q$update public.gyms set state = 'confirmed',
                boards = '[{"layout_id": 6, "angle": 25, "hold_sets": null, "state": "confirmed"}]'
            where id = 'gym-0050'$q$),
        -- an entry with a key too many, and hold sets out of order
        ('gyms_boards_valid',
         $q$update public.gyms set state = 'confirmed',
                boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed", "photo": "wall.jpg"}]'
            where id = 'gym-0050'$q$),
        ('gyms_boards_valid',
         $q$update public.gyms set boards = '[{"layout_id": 5, "angle": 40, "hold_sets": [18, 17], "state": "confirmed"}]'
            where id = 'gym-0901'$q$),
        -- not a list
        ('gyms_boards_valid', $q$update public.gyms set boards = 'null' where id = 'gym-0050'$q$),
        ('gyms_boards_valid', $q$update public.gyms set boards = '{}' where id = 'gym-0050'$q$),
        ('gyms_boards_valid',
         $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng, boards)
            values ('gym-9100', 'broken', 'sweden', 'umea', 'Broken', 'Sweden', 'Umeå', 1, 1, '"none"')$q$),
        -- an Instagram handle that is not a plain handle (KTD1): the app and the site build a
        -- link from it, so only Instagram's characters, lower case, 1 to 30, no dot at an end
        ('gyms_instagram_valid', $q$update public.gyms set instagram = '@blocschmiede' where id = 'gym-0050'$q$),
        ('gyms_instagram_valid',
         $q$update public.gyms set instagram = 'https://www.instagram.com/blocschmiede/' where id = 'gym-0050'$q$),
        ('gyms_instagram_valid', $q$update public.gyms set instagram = 'BlocSchmiede' where id = 'gym-0050'$q$),
        ('gyms_instagram_valid', $q$update public.gyms set instagram = '..' where id = 'gym-0050'$q$),
        ('gyms_instagram_valid', $q$update public.gyms set instagram = '.name' where id = 'gym-0050'$q$),
        ('gyms_instagram_valid', $q$update public.gyms set instagram = 'name.' where id = 'gym-0050'$q$),
        ('gyms_instagram_valid', $q$update public.gyms set instagram = '' where id = 'gym-0050'$q$),
        ('gyms_instagram_valid', $q$update public.gyms set instagram = 'x/../evil' where id = 'gym-0050'$q$),
        ('gyms_instagram_valid', $q$update public.gyms set instagram = 'two words' where id = 'gym-0050'$q$),
        ('gyms_instagram_valid', $q$update public.gyms set instagram = E'name\n' where id = 'gym-0050'$q$),
        ('gyms_instagram_valid', $q$update public.gyms set instagram = repeat('a', 31) where id = 'gym-0050'$q$),
        ('gyms_instagram_valid',
         $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng, instagram)
            values ('gym-9101', 'broken', 'sweden', 'umea', 'Broken', 'Sweden', 'Umeå', 1, 1, 'näme')$q$)
    ) as t(check_name, sql) loop
        begin
            execute c.sql;
            raise exception 'FAIL: a broken gym row was accepted: %', c.sql;
        exception when check_violation then
            get stacked diagnostics v_name = constraint_name;
            assert v_name = c.check_name,
                format('FAIL: refused by %s, expected %s: %s', v_name, c.check_name, c.sql);
        end;
    end loop;

    -- An SQL null in place of the list is refused by the column itself.
    begin
        update public.gyms set boards = null where id = 'gym-0050';
        raise exception 'FAIL: a gym with a null list of boards was accepted';
    exception when not_null_violation then null;
    end;

    -- And a valid gym with two boards is written: two board types, then one type at both angles.
    update public.gyms set state = 'confirmed',
        boards = '[{"layout_id": 4, "angle": 25, "hold_sets": [11, 12], "state": "reported"},
                   {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'
    where id = 'gym-0050';
    assert (select jsonb_array_length(boards) = 2 and state = 'confirmed' from public.gyms where id = 'gym-0050'),
        'FAIL: a valid gym with two boards was not written';
    update public.gyms set state = 'reported',
        boards = '[{"layout_id": 2, "angle": 40, "hold_sets": null, "state": "reported"},
                   {"layout_id": 2, "angle": 25, "hold_sets": [], "state": "reported"}]'
    where id = 'gym-0050';
    update public.gyms set state = 'unconfirmed', boards = '[]' where id = 'gym-0050';

    -- Plain handles are written, from one character to thirty, and null clears one.
    foreach v_name in array array['blocschmiede', '_bloc.schmiede_', 'a', '7', repeat('a', 30), 'karbin.sthlm_2'] loop
        update public.gyms set instagram = v_name where id = 'gym-0050';
        assert (select instagram = v_name from public.gyms where id = 'gym-0050'),
            'FAIL: a plain Instagram handle was not written: ' || v_name;
    end loop;
    update public.gyms set instagram = null where id = 'gym-0050';
    raise notice 'PASS: the row checks keep the list valid and the state in agreement with it, and the Instagram handle plain, for the service role; a valid two-board gym and plain handles are written';
end $$;
reset role;

-- Exactly three checks on gyms, and they are the three above. run_rls_test.sh also runs this
-- file on the 0019 → 0020 chain, to show 0020 leaves 0019's behaviour as it was; there the
-- table carries 0020's six identity checks too (tests/0020_gyms_identity.sql pins those), and
-- still nothing else.
do $$
declare
    v_expected text[] := array['gyms_boards_valid', 'gyms_instagram_valid', 'gyms_state_fits_boards'];
begin
    if exists (select 1 from pg_trigger
               where tgrelid = 'public.gyms'::regclass and tgname = 'gyms_keep_identity') then
        v_expected := array['gyms_address_valid', 'gyms_boards_valid', 'gyms_id_valid', 'gyms_instagram_valid',
                            'gyms_names_valid', 'gyms_pin_valid', 'gyms_slugs_valid', 'gyms_state_fits_boards',
                            'gyms_website_valid'];
    end if;
    assert (select array_agg(conname::text order by conname) from pg_constraint
            where conrelid = 'public.gyms'::regclass and contype = 'c')
           = v_expected,
        'FAIL: the check constraints on gyms are not exactly ' || array_to_string(v_expected, ', ');
    raise notice 'PASS: gyms has exactly its three checks (and 0020''s six, when 0020 is applied)';
end $$;

-- The moves the owner makes are all allowed by the checks, and updated_at follows each one.
do $$
declare t0 timestamptz; t1 timestamptz;
begin
    select updated_at into t0 from public.gyms where id = 'gym-0051';
    update public.gyms set state = 'confirmed',
        boards = '[{"layout_id": 4, "angle": 25, "hold_sets": [11, 12], "state": "confirmed"}]'
    where id = 'gym-0051';
    select updated_at into t1 from public.gyms where id = 'gym-0051';
    assert t1 > t0, 'FAIL: updated_at did not move on an update';
    -- a further board next to it, then that one confirmed too, then the first removed (AE11)
    update public.gyms set
        boards = '[{"layout_id": 4, "angle": 25, "hold_sets": [11, 12], "state": "confirmed"},
                   {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]'
    where id = 'gym-0051';
    update public.gyms set state = 'reported',
        boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]'
    where id = 'gym-0051';
    update public.gyms set state = 'closed', boards = '[]' where id = 'gym-0051';
    update public.gyms set state = 'unconfirmed' where id = 'gym-0051';
    -- updated_at is the server's: a value a writer sends is replaced.
    update public.gyms set name = 'Gym 51', updated_at = '2001-01-01' where id = 'gym-0051';
    assert (select updated_at from public.gyms where id = 'gym-0051') > '2020-01-01',
        'FAIL: a writer could set updated_at';
    raise notice 'PASS: confirm, close and reopen pass the checks; updated_at is stamped by the server';
end $$;

-- The log's own rules: one live row per gym, device and board, any number of voided ones (R12);
-- a row marked `further` is an applied one; one flag per gym and device, with a list as its
-- snapshot and a whole pair or none as the board it is about; both logs point at a real gym
-- and keep it from being deleted.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-00000000f001';
    v_name text;
    one_board constant jsonb := '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]';
begin
    insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied) values ('gym-0052', d, 5, 40, false);
    begin
        insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied) values ('gym-0052', d, 5, 40, true);
        raise exception 'FAIL: two live reports of one board for one gym and device';
    exception when unique_violation then
        get stacked diagnostics v_name = constraint_name;
        assert v_name = 'gym_reports_live_gym_device_board_key', 'FAIL: unexpected constraint ' || v_name;
    end;
    -- another board type, and the same type at the other angle, are other boards
    insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied) values ('gym-0052', d, 3, 40, false);
    insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied) values ('gym-0052', d, 5, 25, false);
    -- a voided row frees its board, and voided rows stack
    update public.gym_reports set voided = true where gym_id = 'gym-0052' and device_id = d;
    insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied) values ('gym-0052', d, 5, 40, false);
    update public.gym_reports set voided = true where gym_id = 'gym-0052' and device_id = d;
    insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied) values ('gym-0052', d, 5, 40, false);
    assert (select count(*) from public.gym_reports where gym_id = 'gym-0052' and device_id = d) = 5,
        'FAIL: expected five rows, four of them voided';
    -- the old index, over gym and device alone, is gone
    assert to_regclass('public.gym_reports_live_gym_device_key') is null,
        'FAIL: the one-report-per-gym index is still there';

    -- `further` starts false, and a row that did not apply cannot carry it
    assert (select bool_and(not further) from public.gym_reports where gym_id = 'gym-0052'),
        'FAIL: further does not default to false';
    begin
        insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied, further)
        values ('gym-0052', gen_random_uuid(), 4, 40, false, true);
        raise exception 'FAIL: a report that did not apply was stored as a further board';
    exception when check_violation then null;
    end;

    insert into public.gym_flags (gym_id, device_id, listed_boards) values ('gym-0052', d, one_board);
    begin
        insert into public.gym_flags (gym_id, device_id, listed_boards) values ('gym-0052', d, one_board);
        raise exception 'FAIL: two flags for one gym and device';
    exception when unique_violation then null;
    end;
    update public.gym_flags set resolved = true where gym_id = 'gym-0052' and device_id = d;
    begin
        insert into public.gym_flags (gym_id, device_id, listed_boards) values ('gym-0052', d, one_board);
        raise exception 'FAIL: a resolved flag let the same device flag the gym again';
    exception when unique_violation then null;
    end;
    -- the snapshot is a list (its shape is all the check looks at, KTD11) …
    begin
        insert into public.gym_flags (gym_id, device_id, listed_boards) values ('gym-0052', gen_random_uuid(), '{}');
        raise exception 'FAIL: a flag whose snapshot is not a list was stored';
    exception when check_violation then null;
    end;
    begin
        insert into public.gym_flags (gym_id, device_id, listed_boards) values ('gym-0052', gen_random_uuid(), 'null');
        raise exception 'FAIL: a flag whose snapshot is JSON null was stored';
    exception when check_violation then null;
    end;
    begin
        insert into public.gym_flags (gym_id, device_id, listed_boards) values ('gym-0052', gen_random_uuid(), null);
        raise exception 'FAIL: a flag with no snapshot was stored';
    exception when not_null_violation then null;
    end;
    -- … and "about" is a board and an angle, or neither
    begin
        insert into public.gym_flags (gym_id, device_id, listed_boards, about_layout_id)
        values ('gym-0052', gen_random_uuid(), one_board, 5);
        raise exception 'FAIL: a flag about a board with no angle was stored';
    exception when check_violation then null;
    end;
    begin
        insert into public.gym_flags (gym_id, device_id, listed_boards, about_angle)
        values ('gym-0052', gen_random_uuid(), one_board, 40);
        raise exception 'FAIL: a flag about an angle with no board was stored';
    exception when check_violation then null;
    end;
    -- a snapshot that today's rules would refuse can still be resolved: the row's check does not
    -- look inside the list
    insert into public.gym_flags (gym_id, device_id, listed_boards, about_layout_id, about_angle)
    values ('gym-0052', '00000000-0000-4000-8000-00000000f002',
            '[{"layout_id": 99, "angle": 10, "hold_sets": null, "state": "confirmed"}]', 5, 40);
    update public.gym_flags set resolved = true
    where gym_id = 'gym-0052' and device_id = '00000000-0000-4000-8000-00000000f002';

    begin
        insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied) values ('gym-nope', d, 5, 40, false);
        raise exception 'FAIL: a report for a gym that does not exist';
    exception when foreign_key_violation then null;
    end;
    begin
        insert into public.gym_flags (gym_id, device_id, listed_boards) values ('gym-nope', d, one_board);
        raise exception 'FAIL: a flag for a gym that does not exist';
    exception when foreign_key_violation then null;
    end;
    begin
        delete from public.gyms where id = 'gym-0052';
        raise exception 'FAIL: a gym with log rows was deleted';
    exception
        when foreign_key_violation then null;
        -- On the 0019 → 0020 chain, 0020's trigger refuses every delete before the foreign key
        -- is reached. Accepted there only.
        when restrict_violation then
            assert exists (select 1 from pg_trigger
                           where tgrelid = 'public.gyms'::regclass and tgname = 'gyms_refuse_delete'),
                'FAIL: a gym delete was refused by something other than its foreign key, without 0020';
    end;

    -- Leave no trace: later sections count rows.
    delete from public.gym_reports where gym_id = 'gym-0052';
    delete from public.gym_flags where gym_id = 'gym-0052';
    raise notice 'PASS: one live report per gym, device and board and one flag per gym and device; voided reports stack; a further row is an applied one; logs reference a gym and pin it';
end $$;

-- The indexes the functions count on are the ones the contract names.
do $$
begin
    assert (select indexdef from pg_indexes where schemaname = 'public' and indexname = 'gym_reports_live_gym_device_board_key')
           ~ 'UNIQUE INDEX .* \(gym_id, device_id, layout_id, angle\) WHERE \(NOT voided\)',
        'FAIL: the live-row index is not unique over gym, device, board and angle where not voided';
    assert (select indexdef from pg_indexes where schemaname = 'public' and indexname = 'gym_reports_further_created_idx')
           ~ '\(created_at\) WHERE further',
        'FAIL: there is no index over the further rows by time';
    raise notice 'PASS: the unique index over live rows is by gym, device, board and angle; the further rows have their index';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (A) Public read: every gym that is not closed, and no closed gym
do $$
declare r text; n int; v_total int;
begin
    select count(*) into v_total from public.gyms;   -- as the owner: closed included
    foreach r in array array['anon', 'authenticated'] loop
        execute format('set local role %I', r);
        if r = 'authenticated' then
            perform set_config('test.uid', '11111111-1111-1111-1111-111111111111', true);
        end if;
        select count(*) into n from public.gyms where id in ('gym-0001', 'gym-0903', 'gym-0901');
        assert n = 3, format('FAIL: %s does not read an unconfirmed, a reported and a confirmed gym (%s of 3)', r, n);
        select count(*) into n from public.gyms where id = 'gym-0902' or state = 'closed';
        assert n = 0, format('FAIL: %s reads a closed gym', r);
        select count(*) into n from public.gyms;
        assert n = v_total - 1, format('FAIL: %s reads %s gyms, expected all %s but the closed one', r, n, v_total);
        -- every column is readable: this is the public list
        perform id, slug, country_slug, city_slug, name, country, city, lat, lng, address, website,
                instagram, led, state, boards, updated_at
        from public.gyms where id = 'gym-0901';
        assert (select instagram from public.gyms where id = 'gym-0901') = 'blocschmiede',
            format('FAIL: %s does not read the Instagram handle of a gym', r);
        assert (select boards from public.gyms where id = 'gym-0903')
               = '[{"layout_id": 3, "angle": 25, "hold_sets": [5, 6], "state": "reported"}]'::jsonb,
            format('FAIL: %s does not read the boards of a gym', r);
        reset role;
    end loop;
    raise notice 'PASS: anon and authenticated read unconfirmed, reported and confirmed gyms with their boards, and no closed gym';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (B) No client write on gyms, no client access at all to the logs and the settings row
-- Every statement must be stopped by the TABLE PRIVILEGE ("permission denied for table …"),
-- which is the migration's REVOKE at work. An RLS refusal has the same SQLSTATE and another
-- message, and would mean the revoke is missing.
do $$
declare r text; v_sql text; v_msg text; v_table text;
begin
    foreach r in array array['anon', 'authenticated'] loop
        foreach v_sql in array array[
            $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
               values ('gym-9001', 'forged', 'sweden', 'umea', 'Forged', 'Sweden', 'Umeå', 1, 1)$q$,
            $q$update public.gyms set name = 'Hacked' where id = 'gym-0001'$q$,
            $q$update public.gyms set instagram = 'forged_handle' where id = 'gym-0901'$q$,
            $q$update public.gyms set state = 'confirmed',
                   boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'
               where id = 'gym-0001'$q$,
            $q$update public.gyms set boards = '[{"layout_id": 5, "angle": 40, "hold_sets": [17, 18], "state": "confirmed"}]'
               where id = 'gym-0901'$q$,
            $q$update public.gyms set boards = boards where id = 'gym-0901'$q$,
            $q$update public.gyms set state = 'unconfirmed' where id = 'gym-0902'$q$,
            $q$delete from public.gyms where id = 'gym-0001'$q$,
            $q$truncate public.gyms cascade$q$,
            $q$select count(*) from public.gym_reports$q$,
            $q$select count(*) from public.gym_flags$q$,
            $q$select count(*) from public.gym_report_settings$q$,
            $q$insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied)
               values ('gym-0001', gen_random_uuid(), 5, 40, true)$q$,
            $q$update public.gym_reports set voided = true$q$,
            $q$delete from public.gym_reports$q$,
            $q$insert into public.gym_flags (gym_id, device_id, listed_boards)
               values ('gym-0901', gen_random_uuid(), '[]')$q$,
            $q$update public.gym_flags set resolved = true$q$,
            $q$delete from public.gym_flags$q$,
            $q$insert into public.gym_report_settings (id) values (true)$q$,
            $q$update public.gym_report_settings set reports_open = false, flags_open = false$q$,
            $q$delete from public.gym_report_settings$q$
        ] loop
            v_table := substring(v_sql from 'public\.(\w+)');
            execute format('set local role %I', r);
            begin
                execute v_sql;
                raise exception 'FAIL: % was allowed to run: %', r, v_sql;
            exception when insufficient_privilege then
                get stacked diagnostics v_msg = message_text;
            end;
            reset role;
            assert v_msg = 'permission denied for table ' || v_table,
                format('FAIL: %s was stopped by something other than the table privilege (%s): %s', r, v_msg, v_sql);
        end loop;
    end loop;

    -- And nothing changed (seen as the owner).
    assert (select name from public.gyms where id = 'gym-0001') = 'Gym 1'
       and (select state from public.gyms where id = 'gym-0001') = 'unconfirmed'
       and (select state from public.gyms where id = 'gym-0902') = 'closed'
       and (select boards from public.gyms where id = 'gym-0901')
           = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'::jsonb
       and not exists (select 1 from public.gyms where id = 'gym-9001')
       and (select count(*) from public.gyms) = 132
       and (select count(*) from public.gym_reports) = 0
       and (select count(*) from public.gym_flags) = 0
       and (select reports_open and flags_open from public.gym_report_settings),
        'FAIL: a denied client statement changed something';
    raise notice 'PASS: anon and authenticated are denied every write on gyms and every statement on the logs and settings, by the table privilege, and nothing changed';
end $$;

-- The same, read from the catalog: the only client privilege on the four tables is SELECT on
-- gyms; none on the logs' id sequences; nothing granted to PUBLIC.
do $$
declare r text; t text; p text; v_want boolean;
begin
    foreach r in array array['anon', 'authenticated', 'public'] loop
        foreach t in array array['gyms', 'gym_reports', 'gym_flags', 'gym_report_settings'] loop
            foreach p in array array['select', 'insert', 'update', 'delete', 'truncate', 'references', 'trigger'] loop
                v_want := (t = 'gyms' and p = 'select' and r <> 'public');
                assert has_table_privilege(r, 'public.' || t, p) = v_want,
                    format('FAIL: %s %s %s on %s', r, case when v_want then 'lacks' else 'has' end, p, t);
            end loop;
            foreach p in array array['select', 'insert', 'update', 'references'] loop
                v_want := (t = 'gyms' and p = 'select' and r <> 'public');
                assert has_any_column_privilege(r, 'public.' || t, p) = v_want,
                    format('FAIL: %s %s a column-level %s on %s', r, case when v_want then 'lacks' else 'has' end, p, t);
            end loop;
        end loop;
        foreach t in array array['gym_reports_id_seq', 'gym_flags_id_seq'] loop
            foreach p in array array['usage', 'select', 'update'] loop
                assert not has_sequence_privilege(r, 'public.' || t, p),
                    format('FAIL: %s has %s on sequence %s', r, p, t);
            end loop;
        end loop;
    end loop;
    raise notice 'PASS: the only client privilege on the four tables is SELECT on gyms; none on the id sequences';
end $$;

-- Row level security is on for all four, and the only policy is the public read of gyms.
do $$
declare n int;
begin
    select count(*) into n from pg_class
    where oid in ('public.gyms'::regclass, 'public.gym_reports'::regclass,
                  'public.gym_flags'::regclass, 'public.gym_report_settings'::regclass)
      and relrowsecurity;
    assert n = 4, 'FAIL: row level security is on for ' || n || ' of the 4 tables';
    select count(*) into n from pg_policies
    where schemaname = 'public' and tablename in ('gyms', 'gym_reports', 'gym_flags', 'gym_report_settings');
    assert n = 1, 'FAIL: expected exactly one policy across the four tables, got ' || n;
    assert (select tablename = 'gyms' and cmd = 'SELECT' and permissive = 'PERMISSIVE'
                   and roles::text[] @> array['anon', 'authenticated'] and cardinality(roles) = 2
            from pg_policies
            where schemaname = 'public' and tablename in ('gyms', 'gym_reports', 'gym_flags', 'gym_report_settings')),
        'FAIL: the one policy is not a SELECT policy on gyms for anon and authenticated';
    raise notice 'PASS: RLS is on for all four tables; the one policy is the public read of gyms';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (C) Who may execute what
do $$
declare f text;
begin
    foreach f in array array[
        'public.report_gym_setup(text, uuid, int, int, int[])',
        'public.flag_gym_setup(text, uuid, int, int, int[], text, int, int)'
    ] loop
        assert not has_function_privilege('public', f, 'execute'), 'FAIL: PUBLIC can execute ' || f;
        assert has_function_privilege('anon', f, 'execute'), 'FAIL: anon cannot execute ' || f;
        assert has_function_privilege('authenticated', f, 'execute'), 'FAIL: authenticated cannot execute ' || f;
        -- the form of 0007 and 0017: definer rights with the search path pinned to nothing
        assert (select p.prosecdef and p.proconfig = array['search_path=""'] and p.provolatile = 'v'
                       and p.prorettype = 'jsonb'::regtype
                from pg_proc p where p.oid = f::regprocedure),
            'FAIL: ' || f || ' is not a volatile SECURITY DEFINER function returning jsonb with search_path = ''''';
    end loop;

    -- The three validation helpers are for the two functions and the row checks only: no client
    -- role may call them. The service role must be able to, because a check runs with the
    -- privileges of the role that writes the row, and the owner's scripts write as that role.
    foreach f in array array[
        'public.gym_setup_is_valid(int, int, int[])',
        'public.gym_boards_are_valid(jsonb)',
        'public.gym_state_fits_boards(text, jsonb)'
    ] loop
        assert not has_function_privilege('public', f, 'execute')
           and not has_function_privilege('anon', f, 'execute')
           and not has_function_privilege('authenticated', f, 'execute'),
            'FAIL: a client role can execute the validation helper ' || f;
        assert has_function_privilege('service_role', f, 'execute'),
            'FAIL: the service role cannot execute ' || f || ', so its writes to gyms would fail on the row checks';
        -- immutable, as a check needs; not strict (a strict function answers null for null);
        -- and with the caller's rights and a pinned search path
        assert (select p.provolatile = 'i' and not p.proisstrict and not p.prosecdef
                       and p.proconfig = array['search_path=""'] and p.prorettype = 'boolean'::regtype
                from pg_proc p where p.oid = f::regprocedure),
            'FAIL: ' || f || ' is not an immutable, non-strict boolean function with search_path = ''''';
    end loop;

    -- Nothing else of this migration is callable: exactly these five functions exist, and each
    -- name has one signature. A second one would make the API call ambiguous, and a constraint
    -- would go on using the old one.
    assert (select array_agg(proname::text order by proname) from pg_proc
            where pronamespace = 'public'::regnamespace and proname ~ '^(report_gym|flag_gym|gym_)')
           = array['flag_gym_setup', 'gym_boards_are_valid', 'gym_setup_is_valid', 'gym_state_fits_boards', 'report_gym_setup'],
        'FAIL: the gym functions are not exactly the five of the contract, each with one signature';
    raise notice 'PASS: PUBLIC cannot execute either function, anon and authenticated can; the three helpers are private to the service role; five functions, one signature each';
end $$;

-- The same, by doing it: a role with no grants of its own has only what PUBLIC has.
create role gym_no_grants nologin;
do $$
declare v_msg text;
begin
    set local role gym_no_grants;
    begin
        perform public.report_gym_setup('gym-0003', gen_random_uuid(), 5, 40);
        raise exception 'FAIL: a role with only PUBLIC''s rights executed report_gym_setup';
    exception when insufficient_privilege then
        get stacked diagnostics v_msg = message_text;
        assert v_msg = 'permission denied for function report_gym_setup', 'FAIL: unexpected refusal: ' || v_msg;
    end;
    begin
        perform public.flag_gym_setup('gym-0901', gen_random_uuid());
        raise exception 'FAIL: a role with only PUBLIC''s rights executed flag_gym_setup';
    exception when insufficient_privilege then
        get stacked diagnostics v_msg = message_text;
        assert v_msg = 'permission denied for function flag_gym_setup', 'FAIL: unexpected refusal: ' || v_msg;
    end;
    reset role;

    foreach v_msg in array array['gym_no_grants', 'anon', 'authenticated'] loop
        execute format('set local role %I', v_msg);
        begin
            perform public.gym_setup_is_valid(5, 40, null);
            raise exception 'FAIL: % executed gym_setup_is_valid', v_msg;
        exception when insufficient_privilege then null;
        end;
        begin
            perform public.gym_boards_are_valid('[]'::jsonb);
            raise exception 'FAIL: % executed gym_boards_are_valid', v_msg;
        exception when insufficient_privilege then null;
        end;
        begin
            perform public.gym_state_fits_boards('unconfirmed', '[]'::jsonb);
            raise exception 'FAIL: % executed gym_state_fits_boards', v_msg;
        exception when insufficient_privilege then null;
        end;
        reset role;
    end loop;

    set local role service_role;
    assert public.gym_setup_is_valid(5, 40, null)
       and public.gym_boards_are_valid('[]'::jsonb)
       and public.gym_state_fits_boards('unconfirmed', '[]'::jsonb),
        'FAIL: the service role does not get an answer from the three helpers';
    reset role;
    assert (select count(*) from public.gym_reports) = 0 and (select count(*) from public.gym_flags) = 0,
        'FAIL: a refused call wrote a row';
    raise notice 'PASS: a role with only PUBLIC''s rights is refused both functions; every client role is refused the three helpers; the service role runs them';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (D) Reporting
-- Devices in this section: …0001 and …0002 report gym-0001; …0003 tries the listed, closed and
-- unknown gyms.

-- Covers AE1. A signed-out report on a gym with no board applies: the answer carries the gym's
-- state and its list, the gym is reported with that one board as reported, and the log has one
-- row with applied true that is not a further board and names no account. Hold sets sent as
-- null stay null (not known).
do $$
declare
    d1 constant uuid := '00000000-0000-4000-8000-000000000001';
    v jsonb; g0 public.gyms; g1 public.gyms; l public.gym_reports; n int;
begin
    select * into g0 from public.gyms where id = 'gym-0001';
    set local role anon;
    v := public.report_gym_setup('gym-0001', d1, 5, 40, null);
    reset role;
    assert v = '{"result": "applied", "state": "reported",
                 "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: (AE1) a first report did not answer applied with the gym''s list: ' || v::text;
    select * into g1 from public.gyms where id = 'gym-0001';
    assert g1.state = 'reported'
       and g1.boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]'::jsonb,
        'FAIL: (AE1) the gym is not reported with the one board, as reported and with hold sets not known';
    assert g1.updated_at > g0.updated_at, 'FAIL: the gym''s updated_at did not move';
    assert (g1.id, g1.slug, g1.country_slug, g1.city_slug, g1.name, g1.country, g1.city, g1.lat, g1.lng,
            g1.address, g1.website, g1.instagram, g1.led)
           is not distinct from
           (g0.id, g0.slug, g0.country_slug, g0.city_slug, g0.name, g0.country, g0.city, g0.lat, g0.lng,
            g0.address, g0.website, g0.instagram, g0.led),
        'FAIL: a report changed a column the gym file owns';
    select count(*) into n from public.gym_reports;
    assert n = 1, 'FAIL: expected one log row, got ' || n;
    select * into l from public.gym_reports;
    assert l.gym_id = 'gym-0001' and l.device_id = d1 and l.user_id is null and l.layout_id = 5
       and l.angle = 40 and l.hold_sets is null and l.applied and not l.further and not l.voided
       and l.created_at = now(),
        'FAIL: (AE1) the log row does not record the applied report, not further and with no account';
    raise notice 'PASS: (AE1) a signed-out report on a gym with no board applies: one reported board, one applied log row that is not further';
end $$;

-- The reported board is what everyone now reads.
do $$
begin
    set local role anon;
    assert (select state = 'reported'
                   and boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]'::jsonb
            from public.gyms where id = 'gym-0001'),
        'FAIL: anon does not read the reported board';
    reset role;
    raise notice 'PASS: the reported board is in the public read at once';
end $$;

-- Hold sets sent as [18, 17, 17] are stored as [17, 18], in the gym and in the log. An empty
-- list says nothing and is stored as null.
do $$
declare
    d1 constant uuid := '00000000-0000-4000-8000-000000000001';
    v jsonb;
begin
    set local role anon;
    v := public.report_gym_setup('gym-0002', d1, 5, 25, array[18, 17, 17]);
    reset role;
    assert v = '{"result": "applied", "state": "reported",
                 "boards": [{"layout_id": 5, "angle": 25, "hold_sets": [17, 18], "state": "reported"}]}'::jsonb,
        'FAIL: hold sets [18,17,17] did not come back as [17,18]: ' || v::text;
    assert (select boards -> 0 -> 'hold_sets' from public.gyms where id = 'gym-0002') = '[17, 18]'::jsonb,
        'FAIL: the board''s hold sets are not stored sorted and without duplicates';
    assert (select hold_sets from public.gym_reports where gym_id = 'gym-0002') = array[17, 18],
        'FAIL: the log''s hold sets are not stored sorted and without duplicates';

    set local role anon;
    v := public.report_gym_setup('gym-0004', d1, 7, 40, '{}');
    reset role;
    assert v = '{"result": "applied", "state": "reported",
                 "boards": [{"layout_id": 7, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: an empty hold-set list was not taken as not known: ' || v::text;
    assert (select boards -> 0 -> 'hold_sets' = 'null'::jsonb from public.gyms where id = 'gym-0004')
       and (select hold_sets is null from public.gym_reports where gym_id = 'gym-0004'),
        'FAIL: an empty hold-set list was stored as a list';
    raise notice 'PASS: hold sets are stored sorted and de-duplicated; an empty list is stored as not known';
end $$;

-- First report wins. A second device with the same board type at another angle and with hold
-- sets: "already_known" with the gym's list, the gym unchanged, and a second log row with
-- applied false that keeps what the second device sent. A second device with ANOTHER board
-- type, signed out, changes nothing either and leaves no row at all (see (N)).
do $$
declare
    d1 constant uuid := '00000000-0000-4000-8000-000000000001';
    d2 constant uuid := '00000000-0000-4000-8000-000000000002';
    v jsonb; g0 public.gyms; g1 public.gyms; l public.gym_reports; n int;
begin
    select * into g0 from public.gyms where id = 'gym-0001';
    set local role anon;
    v := public.report_gym_setup('gym-0001', d2, 5, 25, array[18, 17]);
    reset role;
    assert v = '{"result": "already_known", "state": "reported",
                 "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: a second device did not get already_known with the gym''s list: ' || v::text;
    select * into g1 from public.gyms where id = 'gym-0001';
    assert g1 is not distinct from g0, 'FAIL: a second report changed the gym (first report must win)';
    select count(*) into n from public.gym_reports where gym_id = 'gym-0001';
    assert n = 2, 'FAIL: expected two log rows for the gym, got ' || n;
    select * into l from public.gym_reports where gym_id = 'gym-0001' and device_id = d2;
    assert not l.applied and not l.further and not l.voided and l.layout_id = 5 and l.angle = 25
       and l.hold_sets = array[17, 18],
        'FAIL: the losing report is not logged as unapplied with what it sent';
    assert (select applied from public.gym_reports where gym_id = 'gym-0001' and device_id = d1),
        'FAIL: the first report''s log row lost its applied mark';

    set local role anon;
    v := public.report_gym_setup('gym-0001', d2, 3, 25, array[6, 5]);
    reset role;
    assert v = '{"result": "sign_in_needed", "state": "reported",
                 "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: a signed-out report of another board type on a gym that lists one: ' || v::text;
    assert (select g from public.gyms g where id = 'gym-0001') is not distinct from g0,
        'FAIL: a signed-out report of another board type changed the gym';
    assert (select count(*) from public.gym_reports where gym_id = 'gym-0001') = 2,
        'FAIL: a signed-out report of another board type left a log row';
    raise notice 'PASS: a second device gets already_known with the gym''s list; the gym is unchanged; its row is logged unapplied';
end $$;

-- One device reports one board of a gym once (R12): the same board again is "already_sent" and
-- adds no row. Another board of the same gym is another report, answered on its own terms.
do $$
declare
    d1 constant uuid := '00000000-0000-4000-8000-000000000001';
    d2 constant uuid := '00000000-0000-4000-8000-000000000002';
    v jsonb; g0 public.gyms; n0 int;
begin
    select * into g0 from public.gyms where id = 'gym-0001';
    select count(*) into n0 from public.gym_reports;
    set local role anon;
    v := public.report_gym_setup('gym-0001', d1, 5, 40, null);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: the same report again: ' || v::text;
    v := public.report_gym_setup('gym-0001', d1, 5, 40, array[17]);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: the same board again with other hold sets: ' || v::text;
    v := public.report_gym_setup('gym-0001', d2, 5, 25, null);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: the losing device again: ' || v::text;
    reset role;
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: an already_sent report added a log row';

    -- the first device with the listed type at the OTHER angle: a board it has not sent
    set local role anon;
    v := public.report_gym_setup('gym-0001', d1, 5, 25, null);
    assert v ->> 'result' = 'already_known', 'FAIL: another board from a device that has reported the gym: ' || v::text;
    v := public.report_gym_setup('gym-0001', d1, 5, 25, null);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: that board again: ' || v::text;
    reset role;
    assert (select count(*) from public.gym_reports) = n0 + 1, 'FAIL: expected exactly one more log row';
    assert (select g from public.gyms g where id = 'gym-0001') is not distinct from g0,
        'FAIL: a repeated report changed the gym';
    raise notice 'PASS: one device reports one board of a gym once: again is already_sent and adds no row';
end $$;

-- A report of a board type the gym lists leaves a confirmed gym and a reported gym unchanged:
-- at another angle (R10), and with other hold sets (R11). Signed out here; (N) does both signed in.
do $$
declare
    d3 constant uuid := '00000000-0000-4000-8000-000000000003';
    v jsonb; c0 public.gyms; r0 public.gyms; n0 int;
begin
    select * into c0 from public.gyms where id = 'gym-0901';
    select * into r0 from public.gyms where id = 'gym-0903';
    select count(*) into n0 from public.gym_reports;
    set local role anon;
    v := public.report_gym_setup('gym-0901', d3, 5, 25, array[17, 18]);
    assert v = '{"result": "already_known", "state": "confirmed",
                 "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}'::jsonb,
        'FAIL: a report on a confirmed gym: ' || v::text;
    v := public.report_gym_setup('gym-0903', d3, 3, 25, array[5, 6, 7]);
    assert v = '{"result": "already_known", "state": "reported",
                 "boards": [{"layout_id": 3, "angle": 25, "hold_sets": [5, 6], "state": "reported"}]}'::jsonb,
        'FAIL: a report on a reported gym: ' || v::text;
    reset role;
    assert (select g from public.gyms g where id = 'gym-0901') is not distinct from c0,
        'FAIL: a report changed a confirmed gym';
    assert (select g from public.gyms g where id = 'gym-0903') is not distinct from r0,
        'FAIL: a report changed a reported gym';
    assert (select count(*) from public.gym_reports where device_id = d3 and not applied and not further) = 2
       and (select count(*) from public.gym_reports) = n0 + 2,
        'FAIL: reports on listed gyms are not logged as two unapplied rows';
    raise notice 'PASS: a report of a listed board type never changes a confirmed or a reported gym; it is logged unapplied';
end $$;

-- A closed gym and an id that does not exist: "unknown_gym", no row, and the closed gym stays
-- closed. The two answers are the same, so the function does not tell a closed gym apart.
do $$
declare
    d3 constant uuid := '00000000-0000-4000-8000-000000000003';
    v jsonb; x0 public.gyms; n0 int;
begin
    select * into x0 from public.gyms where id = 'gym-0902';
    select count(*) into n0 from public.gym_reports;
    set local role anon;
    v := public.report_gym_setup('gym-0902', d3, 5, 40);
    assert v = '{"result": "unknown_gym"}'::jsonb, 'FAIL: a report on a closed gym: ' || v::text;
    v := public.report_gym_setup('gym-9999', d3, 5, 40);
    assert v = '{"result": "unknown_gym"}'::jsonb, 'FAIL: a report on an id that does not exist: ' || v::text;
    v := public.report_gym_setup('', d3, 5, 40);
    assert v = '{"result": "unknown_gym"}'::jsonb, 'FAIL: a report on an empty id: ' || v::text;
    reset role;
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: an unknown_gym report added a log row';
    assert (select g from public.gyms g where id = 'gym-0902') is not distinct from x0,
        'FAIL: a report changed a closed gym';
    raise notice 'PASS: a closed gym and an unknown id answer unknown_gym and add no row';
end $$;

-- Called the way the API calls them: arguments by name, taken from a JSON body, with the
-- optional ones left out or sent as JSON null.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000005';
    v jsonb;
begin
    set local role anon;
    select public.report_gym_setup(p_gym_id := b.p_gym_id, p_device_id := b.p_device_id,
               p_layout_id := b.p_layout_id, p_angle := b.p_angle, p_hold_sets := b.p_hold_sets)
    into v
    from json_to_record('{"p_gym_id": "gym-0006", "p_device_id": "00000000-0000-4000-8000-000000000005",
                          "p_layout_id": 3, "p_angle": 25, "p_hold_sets": [7, 5, 5]}')
         as b(p_gym_id text, p_device_id uuid, p_layout_id int, p_angle int, p_hold_sets int[]);
    assert v = '{"result": "applied", "state": "reported",
                 "boards": [{"layout_id": 3, "angle": 25, "hold_sets": [5, 7], "state": "reported"}]}'::jsonb,
        'FAIL: a report from a JSON body: ' || v::text;

    select public.report_gym_setup(p_gym_id := b.p_gym_id, p_device_id := b.p_device_id,
               p_layout_id := b.p_layout_id, p_angle := b.p_angle, p_hold_sets := b.p_hold_sets)
    into v
    from json_to_record('{"p_gym_id": "gym-0007", "p_device_id": "00000000-0000-4000-8000-000000000005",
                          "p_layout_id": 6, "p_angle": 40, "p_hold_sets": null}')
         as b(p_gym_id text, p_device_id uuid, p_layout_id int, p_angle int, p_hold_sets int[]);
    assert v = '{"result": "applied", "state": "reported",
                 "boards": [{"layout_id": 6, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: a report with JSON null hold sets: ' || v::text;

    v := public.report_gym_setup(p_angle := 40, p_layout_id := 2, p_device_id := d, p_gym_id := 'gym-0008');
    assert v = '{"result": "applied", "state": "reported",
                 "boards": [{"layout_id": 2, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: a report with the hold sets left out: ' || v::text;

    v := public.flag_gym_setup(p_gym_id := 'gym-0006', p_device_id := d);
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag with every optional argument left out: ' || v::text;
    v := public.flag_gym_setup(p_note := 'only a note', p_device_id := d, p_gym_id := 'gym-0007');
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag with only a note: ' || v::text;
    select public.flag_gym_setup(p_gym_id := b.p_gym_id, p_device_id := b.p_device_id, p_layout_id := b.p_layout_id,
               p_angle := b.p_angle, p_hold_sets := b.p_hold_sets, p_note := b.p_note,
               p_about_layout_id := b.p_about_layout_id, p_about_angle := b.p_about_angle)
    into v
    from json_to_record('{"p_gym_id": "gym-0008", "p_device_id": "00000000-0000-4000-8000-000000000005",
                          "p_layout_id": null, "p_angle": null, "p_hold_sets": null, "p_note": null,
                          "p_about_layout_id": null, "p_about_angle": null}')
         as b(p_gym_id text, p_device_id uuid, p_layout_id int, p_angle int, p_hold_sets int[], p_note text,
              p_about_layout_id int, p_about_angle int);
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag with every optional argument JSON null: ' || v::text;
    -- the board a flag is about, by name and out of order, with the suggestion left out
    v := public.flag_gym_setup(p_about_angle := 40, p_about_layout_id := 5, p_device_id := d, p_gym_id := 'gym-0002');
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag about a board, called by name: ' || v::text;
    reset role;
    assert (select note from public.gym_flags where gym_id = 'gym-0007' and device_id = d) = 'only a note'
       and (select count(*) from public.gym_flags where device_id = d and suggested_layout_id is null
                                                    and suggested_angle is null and suggested_hold_sets is null) = 4
       and (select count(*) from public.gym_flags where device_id = d and about_layout_id is null and about_angle is null) = 3
       and (select about_layout_id = 5 and about_angle = 40 from public.gym_flags where gym_id = 'gym-0002' and device_id = d),
        'FAIL: the flags called by name were not stored as sent';
    raise notice 'PASS: both functions take their arguments by name from a JSON body, optional ones left out or null';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (E) Invalid input
-- Each call is a valid report on the unconfirmed gym-0003 with ONE thing wrong. All must answer
-- "invalid", write nothing and leave the gym unconfirmed.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000004';
    v jsonb; n0 int; g0 public.gyms; c record;
begin
    select * into g0 from public.gyms where id = 'gym-0003';
    select count(*) into n0 from public.gym_reports;
    set local role anon;

    for c in
        select * from (values
            ('layout 1',                             $q$public.report_gym_setup('gym-0003', $1, 1, 40)$q$),
            ('layout 8',                             $q$public.report_gym_setup('gym-0003', $1, 8, 40)$q$),
            ('layout 0',                             $q$public.report_gym_setup('gym-0003', $1, 0, 40)$q$),
            ('layout -5',                            $q$public.report_gym_setup('gym-0003', $1, -5, 40)$q$),
            ('angle 30',                             $q$public.report_gym_setup('gym-0003', $1, 5, 30)$q$),
            ('angle 25 on Mini 2020 (layout 6)',     $q$public.report_gym_setup('gym-0003', $1, 6, 25)$q$),
            ('angle 25 on Mini 2025 (layout 7)',     $q$public.report_gym_setup('gym-0003', $1, 7, 25)$q$),
            ('13 hold sets',
             $q$public.report_gym_setup('gym-0003', $1, 5, 40, array[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13])$q$),
            ('13 hold sets that are 2 distinct ids',
             $q$public.report_gym_setup('gym-0003', $1, 5, 40, array[17, 18, 17, 18, 17, 18, 17, 18, 17, 18, 17, 18, 17])$q$),
            ('a hold-set id of 0',                   $q$public.report_gym_setup('gym-0003', $1, 5, 40, array[0, 17])$q$),
            ('a hold-set id of 100',                 $q$public.report_gym_setup('gym-0003', $1, 5, 40, array[17, 100])$q$),
            ('a negative hold-set id',               $q$public.report_gym_setup('gym-0003', $1, 5, 40, array[-17])$q$),
            ('a null element in the hold sets',      $q$public.report_gym_setup('gym-0003', $1, 5, 40, array[17, null, 18])$q$),
            ('only a null element in the hold sets', $q$public.report_gym_setup('gym-0003', $1, 5, 40, array[null]::int[])$q$),
            ('hold sets as a list of lists',         $q$public.report_gym_setup('gym-0003', $1, 5, 40, '{{17,18},{19,20}}')$q$),
            ('a null device id',                     $q$public.report_gym_setup('gym-0003', null, 5, 40)$q$),
            ('a null gym id',                        $q$public.report_gym_setup(null, $1, 5, 40)$q$),
            ('a null layout',                        $q$public.report_gym_setup('gym-0003', $1, null, 40)$q$),
            ('a null angle',                         $q$public.report_gym_setup('gym-0003', $1, 5, null)$q$),
            ('everything null',                      $q$public.report_gym_setup(null, null, null, null, null)$q$),
            -- "invalid" comes before every other answer: also for a gym that does not exist or
            -- is closed, and for a device that has already reported the gym
            ('invalid input on an unknown gym',      $q$public.report_gym_setup('gym-9999', $1, 8, 40)$q$),
            ('invalid input on a closed gym',        $q$public.report_gym_setup('gym-0902', $1, 5, 30)$q$),
            ('invalid input from a device that already reported',
             $q$public.report_gym_setup('gym-0001', '00000000-0000-4000-8000-000000000001', 6, 25)$q$)
        ) as t(what, call)
    loop
        execute 'select ' || c.call into v using d;
        assert v = '{"result": "invalid"}'::jsonb, format('FAIL: %s: %s', c.what, v);
    end loop;

    -- A device id that is not a UUID never reaches the function: its type refuses it.
    begin
        execute $q$select public.report_gym_setup('gym-0003', 'not-a-uuid', 5, 40)$q$;
        raise exception 'FAIL: a device id that is not a UUID was accepted';
    exception when invalid_text_representation then null;
    end;
    reset role;

    assert (select count(*) from public.gym_reports) = n0, 'FAIL: an invalid report added a log row';
    assert (select g from public.gyms g where id = 'gym-0003') is not distinct from g0,
        'FAIL: an invalid report changed the gym';
    raise notice 'PASS: every invalid report answers invalid, writes nothing and comes before the other answers; a non-UUID device id is refused by its type';
end $$;

-- The whole board and angle matrix, against the app's registry (web/src/board/boards.ts):
-- layouts 2, 3, 4, 5 are the full-size boards and offer 40 and 25; layouts 6 and 7 are the
-- Minis and offer 40 only. Tried signed out on a confirmed gym that lists a Masters 2019
-- (layout 5), with a fresh device each time, so an accepted call changes nothing: it answers
-- already_known for the two pairs of the listed type, which are logged, and sign_in_needed for
-- the eight of another type, which are not.
do $$
declare
    v_layout int; v_angle int; v jsonb; v_want text; n0 int; n_ok int := 0; g0 public.gyms;
begin
    select count(*) into n0 from public.gym_reports;
    select * into g0 from public.gyms where id = 'gym-0901';
    set local role anon;
    for v_layout in -1 .. 10 loop
        foreach v_angle in array array[-40, 0, 20, 24, 25, 26, 30, 39, 40, 41, 45, 70] loop
            v := public.report_gym_setup('gym-0901', gen_random_uuid(), v_layout, v_angle);
            v_want := case
                when v_layout = 5 and v_angle in (40, 25) then 'already_known'
                when v_layout in (2, 3, 4) and v_angle in (40, 25) then 'sign_in_needed'
                when v_layout in (6, 7) and v_angle = 40 then 'sign_in_needed'
                else 'invalid'
            end;
            assert v ->> 'result' = v_want,
                format('FAIL: layout %s at %s answered %s, expected %s', v_layout, v_angle, v ->> 'result', v_want);
            if v_want <> 'invalid' then n_ok := n_ok + 1; end if;
        end loop;
    end loop;
    reset role;
    assert n_ok = 10, 'FAIL: expected exactly 10 supported board and angle pairs, got ' || n_ok;
    assert (select count(*) from public.gym_reports) = n0 + 2, 'FAIL: the matrix logged something other than its 2 already_known calls';
    assert (select g from public.gyms g where id = 'gym-0901') is not distinct from g0, 'FAIL: the matrix changed the gym';
    raise notice 'PASS: exactly the 10 board and angle pairs of the app are accepted (2-5 at 40 and 25, 6-7 at 40)';
end $$;

-- Twelve hold sets, and the ids 1 and 99, are within the limits.
do $$
declare v jsonb;
begin
    set local role anon;
    v := public.report_gym_setup('gym-0005', gen_random_uuid(), 5, 40, array[99, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 1]);
    reset role;
    assert v = '{"result": "applied", "state": "reported",
                 "boards": [{"layout_id": 5, "angle": 40, "state": "reported",
                             "hold_sets": [1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 99]}]}'::jsonb,
        'FAIL: 12 hold sets between 1 and 99 were not accepted: ' || v::text;
    raise notice 'PASS: 12 hold sets with ids from 1 to 99 are accepted';
end $$;

-- The helper itself, called as its owner: it answers true or false and never null, whatever is
-- null. (Both functions also read it with `is not true`; this is the other half of that.)
do $$
begin
    assert public.gym_setup_is_valid(5, 40, null) is true
       and public.gym_setup_is_valid(5, 40, array[17, 18]) is true
       and public.gym_setup_is_valid(7, 40, '{}') is true,
        'FAIL: the helper refuses a valid setup';
    assert public.gym_setup_is_valid(null, 40, null) is false
       and public.gym_setup_is_valid(5, null, null) is false
       and public.gym_setup_is_valid(null, null, null) is false
       and public.gym_setup_is_valid(null, null, array[17]) is false
       and public.gym_setup_is_valid(null, 40, array[null]::int[]) is false
       and public.gym_setup_is_valid(5, 40, array[null]::int[]) is false
       and public.gym_setup_is_valid(6, 25, null) is false,
        'FAIL: the helper answered something other than false for a setup that is not valid';
    raise notice 'PASS: the validation helper answers true or false, never null';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (F) Limits on reports
-- The 24-hour window is cleared before each count, by ageing every row so far.
update public.gym_reports set created_at = created_at - interval '3 days';

-- A device's sixth report within 24 hours answers "limit" and writes nothing. With the earlier
-- rows aged just short of 24 hours it is still refused; aged just past, it is accepted.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000010';
    v jsonb; i int; n0 int; g0 public.gyms;
begin
    set local role anon;
    for i in 10 .. 14 loop
        v := public.report_gym_setup('gym-00' || i, d, 4, 40);
        assert v ->> 'result' = 'applied', format('FAIL: report %s of 5 was not applied: %s', i - 9, v);
    end loop;
    reset role;
    select count(*) into n0 from public.gym_reports;
    select * into g0 from public.gyms where id = 'gym-0015';

    set local role anon;
    v := public.report_gym_setup('gym-0015', d, 4, 40);
    reset role;
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: a device''s sixth report in 24 hours: ' || v::text;
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: a report over the limit added a log row';
    assert (select g from public.gyms g where id = 'gym-0015') is not distinct from g0,
        'FAIL: a report over the limit changed the gym';

    -- The limit comes before the gym is looked at: an unknown or closed gym is "limit" too.
    set local role anon;
    assert public.report_gym_setup('gym-9999', d, 4, 40) = '{"result": "limit"}'::jsonb
       and public.report_gym_setup('gym-0902', d, 4, 40) = '{"result": "limit"}'::jsonb,
        'FAIL: over the limit, an unknown or closed gym should still answer limit';
    reset role;

    -- The limit is the device's own: another device is not held back. (It reports another gym,
    -- so gym-0015 stays unconfirmed for the checks below.)
    set local role anon;
    v := public.report_gym_setup('gym-0017', '00000000-0000-4000-8000-000000000011', 4, 40);
    reset role;
    assert v ->> 'result' = 'applied', 'FAIL: another device was held back by this device''s limit: ' || v::text;

    -- A gym the device has already reported still answers already_sent, not limit.
    set local role anon;
    v := public.report_gym_setup('gym-0010', d, 4, 40);
    reset role;
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: over the limit, a repeat should still be already_sent: ' || v::text;

    update public.gym_reports set created_at = now() - interval '23 hours 59 minutes' where device_id = d;
    set local role anon;
    v := public.report_gym_setup('gym-0015', d, 4, 40);
    reset role;
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: rows 23h59m old no longer count: ' || v::text;

    -- One of the five passes 24 hours: one slot is free.
    update public.gym_reports set created_at = now() - interval '24 hours 1 minute'
        where device_id = d and gym_id = 'gym-0010';
    set local role anon;
    v := public.report_gym_setup('gym-0015', d, 4, 40);
    reset role;
    assert v ->> 'result' = 'applied', 'FAIL: with one row aged past 24 hours the report should be accepted: ' || v::text;
    assert (select state from public.gyms where id = 'gym-0015') = 'reported', 'FAIL: the accepted report did not apply';

    -- And the slot is used again.
    set local role anon;
    v := public.report_gym_setup('gym-0016', d, 4, 40);
    reset role;
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: the freed slot was not used up: ' || v::text;
    raise notice 'PASS: a device''s sixth report in 24 hours answers limit and writes nothing; the window moves on at 24 hours';
end $$;

-- Reports that did not apply count, and so do voided ones: a burst that is undone does not hand
-- its sender a fresh allowance.
update public.gym_reports set created_at = created_at - interval '3 days';
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000012';
    v jsonb; i int;
begin
    set local role anon;
    for i in 10 .. 14 loop   -- all list a Masters 2017 at 40 by now: each of these is already_known
        v := public.report_gym_setup('gym-00' || i, d, 4, 25);
        assert v ->> 'result' = 'already_known', format('FAIL: expected already_known on gym-00%s: %s', i, v);
    end loop;
    v := public.report_gym_setup('gym-0016', d, 4, 25);
    reset role;
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: five unapplied reports did not use up the device''s limit: ' || v::text;

    update public.gym_reports set voided = true where device_id = d;
    set local role anon;
    v := public.report_gym_setup('gym-0016', d, 4, 25);
    reset role;
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: voiding a device''s rows gave it a fresh allowance: ' || v::text;
    assert (select state from public.gyms where id = 'gym-0016') = 'unconfirmed', 'FAIL: gym-0016 changed';
    raise notice 'PASS: unapplied and voided reports count toward the device''s limit';
end $$;

-- All devices together: with 200 reports in the last 24 hours from other devices, a new
-- device's report answers "limit". Flags are counted apart, so that device can still flag.
update public.gym_reports set created_at = created_at - interval '3 days';
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000013';
    v jsonb; i int; g0 public.gyms; n0 int;
begin
    set local role anon;
    for i in 1 .. 200 loop
        v := public.report_gym_setup('gym-0901', gen_random_uuid(), 5, 40);
        assert v ->> 'result' = 'already_known', format('FAIL: report %s of 200 was refused: %s', i, v);
    end loop;
    reset role;
    assert (select count(*) from public.gym_reports where created_at > now() - interval '24 hours') = 200,
        'FAIL: the window does not hold exactly 200 reports';
    select * into g0 from public.gyms where id = 'gym-0020';
    select count(*) into n0 from public.gym_reports;

    set local role anon;
    v := public.report_gym_setup('gym-0020', d, 5, 40);
    reset role;
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: report 201 of the day from a new device: ' || v::text;
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: a report over the all-devices limit added a row';
    assert (select g from public.gyms g where id = 'gym-0020') is not distinct from g0,
        'FAIL: a report over the all-devices limit changed the gym';

    set local role anon;
    v := public.flag_gym_setup('gym-0901', d);
    reset role;
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: with reports at their limit a flag should still be taken: ' || v::text;

    -- Voided rows count here too: undoing the burst does not reopen the day.
    update public.gym_reports set voided = true where created_at > now() - interval '24 hours';
    set local role anon;
    v := public.report_gym_setup('gym-0020', d, 5, 40);
    reset role;
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: voiding the day''s reports reopened the all-devices limit: ' || v::text;

    -- One row leaves the window: one report fits, and the next does not.
    update public.gym_reports set created_at = now() - interval '24 hours 1 minute'
        where id = (select min(id) from public.gym_reports where created_at > now() - interval '24 hours');
    set local role anon;
    v := public.report_gym_setup('gym-0020', d, 5, 40);
    assert v ->> 'result' = 'applied', 'FAIL: with 199 in the window a report should be accepted: ' || v::text;
    v := public.report_gym_setup('gym-0021', gen_random_uuid(), 5, 40);
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: the freed slot was not used up: ' || v::text;
    reset role;
    raise notice 'PASS: 200 reports a day for all devices, voided ones included; report 201 answers limit; flags are counted apart';
end $$;

-- Paused: a valid report answers "limit" and writes nothing, also for a device that would get
-- another answer. Flags still work. Then the reverse.
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000014';
    v jsonb; n0 int; f0 int; g0 public.gyms;
begin
    update public.gym_report_settings set reports_open = false;
    select count(*) into n0 from public.gym_reports;
    select * into g0 from public.gyms where id = 'gym-0022';

    set local role anon;
    v := public.report_gym_setup('gym-0022', d, 5, 40);
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: a report while reports are paused: ' || v::text;
    v := public.report_gym_setup('gym-0001', '00000000-0000-4000-8000-000000000001', 5, 40);
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: paused should come before already_sent: ' || v::text;
    v := public.report_gym_setup('gym-9999', d, 5, 40);
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: paused should come before unknown_gym: ' || v::text;
    v := public.report_gym_setup('gym-0022', d, 8, 40);
    assert v = '{"result": "invalid"}'::jsonb, 'FAIL: invalid should come before paused: ' || v::text;
    v := public.flag_gym_setup('gym-0901', d, 4, 40, null, 'reports are paused, flags are not');
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag while only reports are paused: ' || v::text;
    reset role;
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: a report while paused added a log row';
    assert (select g from public.gyms g where id = 'gym-0022') is not distinct from g0,
        'FAIL: a report while paused changed the gym';

    -- The reverse: flags paused, reports open.
    update public.gym_report_settings set reports_open = true, flags_open = false;
    select count(*) into f0 from public.gym_flags;
    set local role anon;
    v := public.flag_gym_setup('gym-0903', d, 4, 40, null, 'flags are paused');
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: a flag while flags are paused: ' || v::text;
    v := public.flag_gym_setup('gym-0901', d);
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: paused should come before already_sent for a flag: ' || v::text;
    v := public.flag_gym_setup('gym-0903', d, 6, 25);
    assert v = '{"result": "invalid"}'::jsonb, 'FAIL: invalid should come before paused for a flag: ' || v::text;
    v := public.report_gym_setup('gym-0022', d, 5, 40);
    assert v ->> 'result' = 'applied', 'FAIL: a report while only flags are paused: ' || v::text;
    reset role;
    assert (select count(*) from public.gym_flags) = f0, 'FAIL: a flag while paused added a row';

    -- Both paused, then a settings row that is gone: closed is the safe reading of "no answer".
    update public.gym_report_settings set reports_open = false, flags_open = false;
    set local role anon;
    assert public.report_gym_setup('gym-0023', d, 5, 40) = '{"result": "limit"}'::jsonb
       and public.flag_gym_setup('gym-0903', d) = '{"result": "limit"}'::jsonb,
        'FAIL: with both paused something was taken';
    reset role;
    delete from public.gym_report_settings;
    set local role anon;
    assert public.report_gym_setup('gym-0023', d, 5, 40) = '{"result": "limit"}'::jsonb
       and public.flag_gym_setup('gym-0903', d) = '{"result": "limit"}'::jsonb,
        'FAIL: with no settings row something was taken (a missing row must read as paused)';
    reset role;
    assert (select state from public.gyms where id = 'gym-0023') = 'unconfirmed', 'FAIL: gym-0023 changed while paused';

    insert into public.gym_report_settings (id) values (true);
    set local role anon;
    assert public.report_gym_setup('gym-0023', d, 5, 40) ->> 'result' = 'applied'
       and public.flag_gym_setup('gym-0903', d) = '{"result": "sent"}'::jsonb,
        'FAIL: resumed, a report and a flag should be taken';
    reset role;
    raise notice 'PASS: each pause switch turns its function to limit and writes nothing, leaves the other working, and a missing settings row reads as paused';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (G) Who sent it, and undoing
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';

-- Signed in: the log rows carry the caller's user id. Signed out: null. Deleting the user keeps
-- the rows and drops the link.
do $$
declare
    d1 constant uuid := '00000000-0000-4000-8000-000000000020';
    d2 constant uuid := '00000000-0000-4000-8000-000000000021';
    u  constant uuid := '11111111-1111-1111-1111-111111111111';
    v jsonb;
begin
    set local role authenticated;
    perform set_config('test.uid', u::text, true);
    v := public.report_gym_setup('gym-0024', d1, 3, 40, array[5, 6, 7]);
    assert v ->> 'result' = 'applied', 'FAIL: a signed-in report was not applied: ' || v::text;
    v := public.flag_gym_setup('gym-0901', d1, 3, 40, null, 'signed in');
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a signed-in flag was not taken: ' || v::text;
    reset role;
    perform set_config('test.uid', '', true);

    set local role anon;
    v := public.report_gym_setup('gym-0025', d2, 3, 40);
    assert v ->> 'result' = 'applied', 'FAIL: a signed-out report was not applied: ' || v::text;
    v := public.flag_gym_setup('gym-0901', d2);
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a signed-out flag was not taken: ' || v::text;
    reset role;

    assert (select user_id from public.gym_reports where gym_id = 'gym-0024' and device_id = d1) = u,
        'FAIL: the signed-in report''s log row does not carry the caller''s user id';
    assert (select user_id from public.gym_flags where gym_id = 'gym-0901' and device_id = d1) = u,
        'FAIL: the signed-in flag does not carry the caller''s user id';
    assert (select user_id is null from public.gym_reports where gym_id = 'gym-0025' and device_id = d2)
       and (select user_id is null from public.gym_flags where gym_id = 'gym-0901' and device_id = d2),
        'FAIL: a signed-out row carries a user id';

    delete from auth.users where id = u;
    assert (select count(*) from public.gym_reports where gym_id = 'gym-0024' and device_id = d1 and user_id is null) = 1
       and (select count(*) from public.gym_flags where gym_id = 'gym-0901' and device_id = d1 and user_id is null) = 1,
        'FAIL: deleting the user did not keep the rows with a null user id';
    assert (select state from public.gyms where id = 'gym-0024') = 'reported',
        'FAIL: deleting the user changed the gym they reported';
    raise notice 'PASS: signed-in rows carry the user id, signed-out rows do not, and deleting the user keeps the rows without the link';
end $$;

-- A token outlives its account by up to an hour. A report of a gym's FIRST board, a report of
-- a board type the gym lists, or a flag sent with such a token is taken, without a user id,
-- instead of failing on the reference to auth.users. (A further board is another matter: it is
-- never stored without its account. See (N), AE9.)
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000022';
    v jsonb;
begin
    set local role authenticated;
    perform set_config('test.uid', '99999999-9999-9999-9999-999999999999', true);
    v := public.report_gym_setup('gym-0026', d, 2, 40);
    assert v = '{"result": "applied", "state": "reported",
                 "boards": [{"layout_id": 2, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: a report with a token whose account is gone: ' || v::text;
    v := public.report_gym_setup('gym-0901', d, 5, 25);
    assert v ->> 'result' = 'already_known', 'FAIL: an unapplied report with such a token: ' || v::text;
    v := public.flag_gym_setup('gym-0901', d, 2, 40, null, 'my account is gone');
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag with a token whose account is gone: ' || v::text;
    reset role;
    perform set_config('test.uid', '', true);
    assert (select count(*) from public.gym_reports where device_id = d and user_id is null) = 2
       and (select count(*) from public.gym_flags where device_id = d and user_id is null) = 1,
        'FAIL: the rows were not kept with a null user id';
    assert (select state = 'reported' and boards -> 0 -> 'layout_id' = '2'::jsonb from public.gyms where id = 'gym-0026'),
        'FAIL: the report did not apply';
    assert (select bool_and(not further) from public.gym_reports where device_id = d),
        'FAIL: a first board was logged as a further one';
    raise notice 'PASS: a token whose account no longer exists still reports a first board and flags, logged without a user id';
end $$;

-- The owner undoes a report: the gym returns to unconfirmed and its log rows are voided. A
-- voided row no longer blocks its device, so the same device can report that board again.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000023';
    v jsonb;
begin
    set local role anon;
    v := public.report_gym_setup('gym-0027', d, 5, 40);
    assert v ->> 'result' = 'applied', 'FAIL: setup for the undo case: ' || v::text;
    v := public.report_gym_setup('gym-0027', d, 5, 40);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: setup for the undo case: ' || v::text;
    reset role;

    -- what `gym_admin.py undo` does, as the service-role equivalent
    update public.gyms set state = 'unconfirmed', boards = '[]' where id = 'gym-0027';
    update public.gym_reports set voided = true where gym_id = 'gym-0027';

    set local role anon;
    v := public.report_gym_setup('gym-0027', d, 5, 40, array[18, 17]);
    reset role;
    assert v = '{"result": "applied", "state": "reported",
                 "boards": [{"layout_id": 5, "angle": 40, "hold_sets": [17, 18], "state": "reported"}]}'::jsonb,
        'FAIL: after the undo the same device could not report the board again: ' || v::text;
    assert (select count(*) from public.gym_reports where gym_id = 'gym-0027' and device_id = d and voided) = 1
       and (select count(*) from public.gym_reports where gym_id = 'gym-0027' and device_id = d and not voided and applied) = 1,
        'FAIL: expected the voided row kept and one new applied row';
    set local role anon;
    v := public.report_gym_setup('gym-0027', d, 5, 40);
    reset role;
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: the new live row should block the device again: ' || v::text;
    raise notice 'PASS: a voided log row no longer blocks its device; the record of it is kept';
end $$;

-- "Already sent" comes before the gym is looked at. A gym closed after a device reported it
-- still answers already_sent to that device, and unknown_gym to every other.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000024';
    v jsonb; n0 int;
begin
    set local role anon;
    v := public.report_gym_setup('gym-0049', d, 5, 40);
    assert v ->> 'result' = 'applied', 'FAIL: setup for the closed-later case: ' || v::text;
    reset role;
    update public.gyms set state = 'closed', boards = '[]' where id = 'gym-0049';
    select count(*) into n0 from public.gym_reports;

    set local role anon;
    assert public.report_gym_setup('gym-0049', d, 5, 40) = '{"result": "already_sent"}'::jsonb,
        'FAIL: the reporting device, after the gym was closed, should still get already_sent';
    assert public.report_gym_setup('gym-0049', gen_random_uuid(), 5, 40) = '{"result": "unknown_gym"}'::jsonb,
        'FAIL: another device, after the gym was closed, should get unknown_gym';
    reset role;
    assert (select count(*) from public.gym_reports) = n0
       and (select state = 'closed' and boards = '[]'::jsonb from public.gyms where id = 'gym-0049'),
        'FAIL: a report on a gym closed later wrote something';
    raise notice 'PASS: already_sent comes before the gym is looked at, also for a gym closed since';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (N) A further board: a board of a type the gym does not list, at a gym that lists one
-- gym-0921 … gym-0980 each list a confirmed Masters 2019 (layout 5) at 40°. Accounts: A (…000a),
-- B (…000b) and C (…000c, whose ban has run out) are signed in; …00a1 is anonymous, …00b1 banned,
-- …00d1 soft-deleted, …00e1 has no confirmed email, and 99999999-… is not in auth.users.
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';

-- _test_report(account, gym, device, board, angle, hold sets): the call as that account (role
-- `authenticated`, with that id as auth.uid()), or signed out (role `anon`) when the account is
-- null. Run as dynamic SQL, so that each call is planned and permission-checked on its own.
create function public._test_report(p_uid uuid, p_gym_id text, p_device_id uuid, p_layout_id int,
                                    p_angle int, p_hold_sets int[] default null)
    returns jsonb language plpgsql as $f$
declare v jsonb;
begin
    if p_uid is null then
        perform set_config('test.uid', '', true);
        set local role anon;
    else
        perform set_config('test.uid', p_uid::text, true);
        set local role authenticated;
    end if;
    execute 'select public.report_gym_setup($1, $2, $3, $4, $5)' into v
        using p_gym_id, p_device_id, p_layout_id, p_angle, p_hold_sets;
    reset role;
    perform set_config('test.uid', '', true);
    return v;
end $f$;

-- Covers AE3. Signed out, a gym listing a Masters 2019 at 40°, a report of a Masters 2017 at
-- 25°: "sign_in_needed" with the gym's list. The gym is unchanged, there is no log row, and the
-- device's daily count is unchanged: six such refusals leave the device free to report.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000101';
    v jsonb; g0 public.gyms; n0 int; i int;
begin
    select * into g0 from public.gyms where id = 'gym-0921';
    select count(*) into n0 from public.gym_reports;
    v := public._test_report(null, 'gym-0921', d, 4, 25, array[12, 11]);
    assert v = '{"result": "sign_in_needed", "state": "confirmed",
                 "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}'::jsonb,
        'FAIL: (AE3) a signed-out report of a further board: ' || v::text;
    assert (select g from public.gyms g where id = 'gym-0921') is not distinct from g0,
        'FAIL: (AE3) a signed-out report of a further board changed the gym';
    assert (select count(*) from public.gym_reports) = n0,
        'FAIL: (AE3) a signed-out report of a further board left a log row';

    -- the role `authenticated` with no account behind it is no better
    perform set_config('test.uid', '', true);
    set local role authenticated;
    v := public.report_gym_setup('gym-0921', d, 4, 25);
    reset role;
    assert v ->> 'result' = 'sign_in_needed', 'FAIL: (AE3) the authenticated role with no user id: ' || v::text;

    -- the refusals used none of the device's 5 a day
    for i in 922 .. 926 loop
        v := public._test_report(null, 'gym-0' || i, d, 4, 25);
        assert v ->> 'result' = 'sign_in_needed', format('FAIL: (AE3) refusal on gym-0%s: %s', i, v);
    end loop;
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: (AE3) a refusal left a log row';
    v := public._test_report(null, 'gym-0053', d, 4, 25);
    assert v ->> 'result' = 'applied', 'FAIL: (AE3) seven refusals used up the device''s daily limit: ' || v::text;
    raise notice 'PASS: (AE3) a signed-out report of a further board answers sign_in_needed with the gym''s list and writes nothing, not even to the device''s count';
end $$;

-- Covers AE2. Signed in, the same call: "applied". Both boards are listed, in order (layout 4
-- before layout 5), the new one as reported with its hold sets sorted. The earlier entry and
-- the gym's state are exactly as before, and so is every column the gym file owns. updated_at
-- moved. The log row is applied, further, and carries the account.
do $$
declare
    a constant uuid := '22222222-2222-2222-2222-00000000000a';
    d constant uuid := '00000000-0000-4000-8000-000000000102';
    v jsonb; g0 public.gyms; g1 public.gyms; l public.gym_reports; n0 int;
begin
    select * into g0 from public.gyms where id = 'gym-0921';
    select count(*) into n0 from public.gym_reports;
    v := public._test_report(a, 'gym-0921', d, 4, 25, array[12, 11]);
    assert v = '{"result": "applied", "state": "confirmed",
                 "boards": [{"layout_id": 4, "angle": 25, "hold_sets": [11, 12], "state": "reported"},
                            {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}'::jsonb,
        'FAIL: (AE2) a signed-in report of a further board: ' || v::text;
    select * into g1 from public.gyms where id = 'gym-0921';
    assert g1.boards = (v -> 'boards'), 'FAIL: (AE2) the answer''s list is not the gym''s list';
    assert jsonb_array_length(g1.boards) = 2
       and g1.boards -> 0 = '{"layout_id": 4, "angle": 25, "hold_sets": [11, 12], "state": "reported"}'::jsonb,
        'FAIL: (AE2) the new board is not listed first (layout 4 before 5), as reported';
    assert g1.boards -> 1 = g0.boards -> 0, 'FAIL: (AE2) the board the gym already listed changed';
    assert g1.state = g0.state and g1.state = 'confirmed', 'FAIL: (AE2) the gym''s state changed';
    assert g1.updated_at > g0.updated_at, 'FAIL: (AE2) the gym''s updated_at did not move';
    assert (g1.id, g1.slug, g1.country_slug, g1.city_slug, g1.name, g1.country, g1.city, g1.lat, g1.lng,
            g1.address, g1.website, g1.instagram, g1.led)
           is not distinct from
           (g0.id, g0.slug, g0.country_slug, g0.city_slug, g0.name, g0.country, g0.city, g0.lat, g0.lng,
            g0.address, g0.website, g0.instagram, g0.led),
        'FAIL: (AE2) a further board changed a column the gym file owns';
    assert (select count(*) from public.gym_reports) = n0 + 1, 'FAIL: (AE2) expected one new log row';
    select * into l from public.gym_reports where gym_id = 'gym-0921' and device_id = d;
    assert l.applied and l.further and not l.voided and l.user_id = a and l.layout_id = 4 and l.angle = 25
       and l.hold_sets = array[11, 12],
        'FAIL: (AE2) the log row is not applied, further and with the account';

    -- The public read has both at once.
    set local role anon;
    assert (select jsonb_array_length(boards) = 2 from public.gyms where id = 'gym-0921'),
        'FAIL: (AE2) anon does not read the further board';
    reset role;
    raise notice 'PASS: (AE2) a signed-in report adds a further board as reported, in order, and leaves the listed board and the gym''s state as they were';
end $$;

-- A further board lands in its place in the order whatever is listed: before, between and
-- after, and the gym's state is kept when it is "reported" too.
do $$
declare
    v jsonb;
begin
    update public.gyms set state = 'reported',
        boards = '[{"layout_id": 3, "angle": 25, "hold_sets": null, "state": "reported"},
                   {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"},
                   {"layout_id": 5, "angle": 25, "hold_sets": null, "state": "reported"}]'
    where id = 'gym-0057';
    v := public._test_report(('33333333-3333-3333-3333-' || lpad('27', 12, '0'))::uuid, 'gym-0057', gen_random_uuid(), 4, 40);
    assert v ->> 'result' = 'applied' and v ->> 'state' = 'reported', 'FAIL: a further board between two types: ' || v::text;
    v := public._test_report(('33333333-3333-3333-3333-' || lpad('28', 12, '0'))::uuid, 'gym-0057', gen_random_uuid(), 2, 25);
    assert v ->> 'result' = 'applied', 'FAIL: a further board before every type: ' || v::text;
    v := public._test_report(('33333333-3333-3333-3333-' || lpad('29', 12, '0'))::uuid, 'gym-0057', gen_random_uuid(), 7, 40);
    assert v ->> 'result' = 'applied', 'FAIL: a further board after every type: ' || v::text;
    assert (select state = 'reported' and boards =
                '[{"layout_id": 2, "angle": 25, "hold_sets": null, "state": "reported"},
                  {"layout_id": 3, "angle": 25, "hold_sets": null, "state": "reported"},
                  {"layout_id": 4, "angle": 40, "hold_sets": null, "state": "reported"},
                  {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"},
                  {"layout_id": 5, "angle": 25, "hold_sets": null, "state": "reported"},
                  {"layout_id": 7, "angle": 40, "hold_sets": null, "state": "reported"}]'::jsonb
            from public.gyms where id = 'gym-0057'),
        'FAIL: three further boards did not land in order: ' || (select boards::text from public.gyms where id = 'gym-0057');
    raise notice 'PASS: a further board lands in its place in the order, and a reported gym stays reported';
end $$;
update public.gym_reports set created_at = created_at - interval '3 days';

-- Covers AE4. Signed in, a Masters 2019 at 40° for a gym listing a Masters 2019 at 25°:
-- "already_known". The gym is unchanged, and the log row is not applied and not further. Only
-- the owner adds a second angle of a board type (R10).
do $$
declare
    b constant uuid := '22222222-2222-2222-2222-00000000000b';
    d constant uuid := '00000000-0000-4000-8000-000000000103';
    v jsonb; g0 public.gyms; l public.gym_reports;
begin
    update public.gyms set boards = '[{"layout_id": 5, "angle": 25, "hold_sets": null, "state": "confirmed"}]'
    where id = 'gym-0927';
    select * into g0 from public.gyms where id = 'gym-0927';
    v := public._test_report(b, 'gym-0927', d, 5, 40);
    assert v = '{"result": "already_known", "state": "confirmed",
                 "boards": [{"layout_id": 5, "angle": 25, "hold_sets": null, "state": "confirmed"}]}'::jsonb,
        'FAIL: (AE4) a signed-in report of a listed board type at another angle: ' || v::text;
    assert (select g from public.gyms g where id = 'gym-0927') is not distinct from g0,
        'FAIL: (AE4) a report of a listed board type at another angle changed the gym';
    select * into l from public.gym_reports where gym_id = 'gym-0927' and device_id = d;
    assert not l.applied and not l.further and l.user_id = b and l.layout_id = 5 and l.angle = 40,
        'FAIL: (AE4) the log row is not an unapplied row of what was sent';
    raise notice 'PASS: (AE4) the same board type at another angle is already_known, signed in too: the gym is unchanged and the row is not applied';
end $$;

-- Covers AE5. A gym listing a MoonBoard 2024 at 40° with hold sets D and E (5, 6); a report of
-- the same board with D, E and F (5, 6, 7), signed out and signed in: "already_known", and the
-- listed hold sets are unchanged (R11).
do $$
declare
    b constant uuid := '22222222-2222-2222-2222-00000000000b';
    v jsonb; g0 public.gyms;
begin
    update public.gyms set boards = '[{"layout_id": 3, "angle": 40, "hold_sets": [5, 6], "state": "confirmed"}]'
    where id = 'gym-0928';
    select * into g0 from public.gyms where id = 'gym-0928';
    v := public._test_report(null, 'gym-0928', '00000000-0000-4000-8000-000000000104', 3, 40, array[5, 6, 7]);
    assert v = '{"result": "already_known", "state": "confirmed",
                 "boards": [{"layout_id": 3, "angle": 40, "hold_sets": [5, 6], "state": "confirmed"}]}'::jsonb,
        'FAIL: (AE5) a signed-out report of a listed board with other hold sets: ' || v::text;
    v := public._test_report(b, 'gym-0928', '00000000-0000-4000-8000-000000000105', 3, 40, array[5, 6, 7]);
    assert v = '{"result": "already_known", "state": "confirmed",
                 "boards": [{"layout_id": 3, "angle": 40, "hold_sets": [5, 6], "state": "confirmed"}]}'::jsonb,
        'FAIL: (AE5) a signed-in report of a listed board with other hold sets: ' || v::text;
    assert (select g from public.gyms g where id = 'gym-0928') is not distinct from g0,
        'FAIL: (AE5) a report changed the hold sets of a listed board';
    assert (select count(*) from public.gym_reports
            where gym_id = 'gym-0928' and not applied and not further and hold_sets = array[5, 6, 7]) = 2,
        'FAIL: (AE5) the two reports are not logged as unapplied with what they sent';
    raise notice 'PASS: (AE5) a report of a listed board with other hold sets is already_known, signed in or not, and the listed hold sets stay';
end $$;

-- Covers AE7. One device, two boards at one gym: its report of a Masters 2019 at 40° became the
-- gym's first board; signed in, the same device's Masters 2017 at 25° is added. Each of the two
-- again is "already_sent". After the owner undoes the 2017 and voids its row, the same device
-- can send that board again.
do $$
declare
    b constant uuid := '22222222-2222-2222-2222-00000000000b';
    c constant uuid := '22222222-2222-2222-2222-00000000000c';
    d constant uuid := '00000000-0000-4000-8000-000000000106';
    v jsonb; n0 int;
begin
    v := public._test_report(null, 'gym-0054', d, 5, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (AE7) the device''s first board: ' || v::text;
    v := public._test_report(b, 'gym-0054', d, 4, 25);
    assert v = '{"result": "applied", "state": "reported",
                 "boards": [{"layout_id": 4, "angle": 25, "hold_sets": null, "state": "reported"},
                            {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: (AE7) the same device''s second board, signed in: ' || v::text;
    select count(*) into n0 from public.gym_reports;
    v := public._test_report(b, 'gym-0054', d, 5, 40);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: (AE7) the first board again: ' || v::text;
    v := public._test_report(b, 'gym-0054', d, 4, 25);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: (AE7) the second board again: ' || v::text;
    v := public._test_report(null, 'gym-0054', d, 4, 25);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: (AE7) the second board again, signed out: ' || v::text;
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: (AE7) an already_sent report added a row';
    assert (select count(*) from public.gym_reports where gym_id = 'gym-0054' and device_id = d and applied) = 2
       and (select count(*) from public.gym_reports where gym_id = 'gym-0054' and device_id = d and further) = 1,
        'FAIL: (AE7) expected two applied rows for the device, one of them further';

    -- what `gym_admin.py undo --board` does: the board goes, and the gym's live rows of that
    -- board type are voided
    update public.gyms set boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]'
    where id = 'gym-0054';
    update public.gym_reports set voided = true where gym_id = 'gym-0054' and layout_id = 4 and not voided;

    -- B has had its one further board of the day (the voided row counts), so another account
    -- on the same device shows that the DEVICE is free again. C's ban ran out yesterday.
    v := public._test_report(b, 'gym-0054', d, 4, 25);
    assert v ->> 'result' = 'limit', 'FAIL: (AE7) an undone further board gave its account a fresh allowance: ' || v::text;
    v := public._test_report(c, 'gym-0054', d, 4, 25);
    assert v ->> 'result' = 'applied' and jsonb_array_length(v -> 'boards') = 2,
        'FAIL: (AE7) after its row was voided the same board was not accepted again: ' || v::text;
    v := public._test_report(c, 'gym-0054', d, 4, 25);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: (AE7) the new live row should block the device again: ' || v::text;
    raise notice 'PASS: (AE7) one device reports two boards of one gym; each again is already_sent; a voided row frees its board';
end $$;

-- Covers AE8, one account. An account that added a further board adds no second one within 24
-- hours, from any device and at any gym: "limit" with the gym's list, and no row. The window is
-- 24 hours to the minute. A first board by a signed-in caller is not a further board and does
-- not count.
update public.gym_reports set created_at = created_at - interval '3 days';
do $$
declare
    a  constant uuid := '22222222-2222-2222-2222-00000000000a';
    d1 constant uuid := '00000000-0000-4000-8000-000000000107';
    d2 constant uuid := '00000000-0000-4000-8000-000000000108';
    v jsonb; g0 public.gyms; n0 int;
begin
    -- a first board of an empty gym, signed in: applied, with the account, and not further
    v := public._test_report(a, 'gym-0055', d1, 2, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (AE8) a signed-in first board: ' || v::text;
    assert (select applied and not further and user_id = a from public.gym_reports where gym_id = 'gym-0055'),
        'FAIL: (AE8) a first board by a signed-in caller was logged as further';
    -- so the account's one further board of the day is still to come
    v := public._test_report(a, 'gym-0929', d1, 2, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (AE8) the account''s first further board of the day: ' || v::text;

    -- the second, an hour later in effect, from another device at another gym
    select * into g0 from public.gyms where id = 'gym-0930';
    select count(*) into n0 from public.gym_reports;
    v := public._test_report(a, 'gym-0930', d2, 2, 40);
    assert v = '{"result": "limit", "state": "confirmed",
                 "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}'::jsonb,
        'FAIL: (AE8) an account''s second further board in 24 hours: ' || v::text;
    assert (select g from public.gyms g where id = 'gym-0930') is not distinct from g0,
        'FAIL: (AE8) a further board over the account''s limit changed the gym';
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: (AE8) a further board over the account''s limit left a row';

    -- the refusal is the account's: another account is not held back, and this account can
    -- still report a first board and a listed type
    v := public._test_report('22222222-2222-2222-2222-00000000000b', 'gym-0930', gen_random_uuid(), 2, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (AE8) another account was held back by this account''s limit: ' || v::text;
    v := public._test_report(a, 'gym-0058', d2, 2, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (AE8) an account at its further limit could not report a first board: ' || v::text;
    v := public._test_report(a, 'gym-0931', d2, 5, 25);
    assert v ->> 'result' = 'already_known', 'FAIL: (AE8) an account at its further limit, a listed type: ' || v::text;

    -- 23 hours 59 minutes on, still refused; 24 hours 1 minute on, accepted, and used again
    update public.gym_reports set created_at = now() - interval '23 hours 59 minutes' where user_id = a and further;
    v := public._test_report(a, 'gym-0931', d2, 2, 40);
    assert v ->> 'result' = 'limit', 'FAIL: (AE8) a further board 23h59m old no longer counts: ' || v::text;
    update public.gym_reports set created_at = now() - interval '24 hours 1 minute' where user_id = a and further;
    v := public._test_report(a, 'gym-0931', d2, 2, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (AE8) with its further board aged past 24 hours the account should add one: ' || v::text;
    v := public._test_report(a, 'gym-0932', d2, 2, 40);
    assert v ->> 'result' = 'limit', 'FAIL: (AE8) the account''s new further board did not count: ' || v::text;

    -- a voided further board still counts: an undo does not hand out a fresh allowance
    update public.gyms set boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'
    where id = 'gym-0931';
    update public.gym_reports set voided = true where gym_id = 'gym-0931' and layout_id = 2;
    v := public._test_report(a, 'gym-0932', d2, 2, 40);
    assert v ->> 'result' = 'limit', 'FAIL: (AE8) voiding an account''s further board gave it a fresh allowance: ' || v::text;
    raise notice 'PASS: (AE8) one further board per account in 24 hours, voided ones included; a first board does not count; the refusal carries the gym''s list and writes nothing';
end $$;

-- Covers AE8, all accounts. Twenty further boards in 24 hours, from twenty accounts; the 21st,
-- from an account that has added none, is "limit" with the gym's list and no row. Voided ones
-- count. With one aged past 24 hours one more fits.
update public.gym_reports set created_at = created_at - interval '3 days';
do $$
declare
    v jsonb; i int; g0 public.gyms; n0 int;
    v_21 constant uuid := ('33333333-3333-3333-3333-' || lpad('21', 12, '0'))::uuid;
    v_22 constant uuid := ('33333333-3333-3333-3333-' || lpad('22', 12, '0'))::uuid;
begin
    for i in 1 .. 20 loop
        v := public._test_report(('33333333-3333-3333-3333-' || lpad(i::text, 12, '0'))::uuid,
                                 'gym-0' || (932 + i)::text, gen_random_uuid(), 4, 40);
        assert v ->> 'result' = 'applied', format('FAIL: (AE8) further board %s of 20 was refused: %s', i, v);
    end loop;
    assert (select count(*) from public.gym_reports where further and created_at > now() - interval '24 hours') = 20,
        'FAIL: (AE8) the window does not hold exactly 20 further boards';
    select * into g0 from public.gyms where id = 'gym-0953';
    select count(*) into n0 from public.gym_reports;

    v := public._test_report(v_21, 'gym-0953', gen_random_uuid(), 4, 40);
    assert v = '{"result": "limit", "state": "confirmed",
                 "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}'::jsonb,
        'FAIL: (AE8) the 21st further board of all accounts: ' || v::text;
    assert (select g from public.gyms g where id = 'gym-0953') is not distinct from g0,
        'FAIL: (AE8) the 21st further board changed the gym';
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: (AE8) the 21st further board left a row';

    -- first boards and listed types are not held back by it, signed in or not
    v := public._test_report(v_21, 'gym-0059', gen_random_uuid(), 4, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (AE8) with further boards at their limit a first board should be taken: ' || v::text;
    v := public._test_report(null, 'gym-0953', gen_random_uuid(), 5, 25);
    assert v ->> 'result' = 'already_known', 'FAIL: (AE8) with further boards at their limit, a listed type: ' || v::text;
    -- and a caller who is not signed in is told so, not told to wait
    v := public._test_report(null, 'gym-0953', gen_random_uuid(), 4, 40);
    assert v ->> 'result' = 'sign_in_needed', 'FAIL: (AE8) signed out with further boards at their limit: ' || v::text;

    -- the owner undoes the lot: they still count
    update public.gym_reports set voided = true where further and created_at > now() - interval '24 hours';
    v := public._test_report(v_21, 'gym-0953', gen_random_uuid(), 4, 40);
    assert v ->> 'result' = 'limit', 'FAIL: (AE8) voiding the day''s further boards reopened the limit: ' || v::text;

    -- an account deleted since still counts: the row keeps its mark when it loses its link
    delete from auth.users where id = ('33333333-3333-3333-3333-' || lpad('1', 12, '0'))::uuid;
    assert (select count(*) from public.gym_reports where further and user_id is null) = 1,
        'FAIL: (AE8) deleting an account did not leave its further row without the link';
    v := public._test_report(v_21, 'gym-0953', gen_random_uuid(), 4, 40);
    assert v ->> 'result' = 'limit', 'FAIL: (AE8) deleting an account reopened the limit of all accounts: ' || v::text;

    -- one leaves the window: one fits, and the next does not
    update public.gym_reports set created_at = now() - interval '24 hours 1 minute'
        where id = (select min(id) from public.gym_reports where further and created_at > now() - interval '24 hours');
    v := public._test_report(v_21, 'gym-0953', gen_random_uuid(), 4, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (AE8) with 19 in the window a further board should be added: ' || v::text;
    v := public._test_report(v_22, 'gym-0954', gen_random_uuid(), 4, 40);
    assert v ->> 'result' = 'limit', 'FAIL: (AE8) the freed slot was not used up: ' || v::text;
    raise notice 'PASS: (AE8) 20 further boards a day for all accounts, voided ones and deleted accounts included; the 21st answers limit with the gym''s list and writes nothing';
end $$;

-- Covers AE9. "Signed in" is an account that exists, is not anonymous, is not banned, is not
-- soft-deleted and has a confirmed email (R8). A caller that fails any one of these gets
-- "sign_in_needed" for a further board, with nothing written, whatever its token says. The
-- caller whose account is gone can still report the first board of an empty gym, which is kept
-- without the account, as before.
update public.gym_reports set created_at = created_at - interval '3 days';
do $$
declare
    v jsonb; c record; g0 public.gyms; n0 int;
begin
    select * into g0 from public.gyms where id = 'gym-0955';
    select count(*) into n0 from public.gym_reports;
    for c in select * from (values
        ('an id that is not in auth.users',     '99999999-9999-9999-9999-999999999999'::uuid),
        ('an anonymous account',                '22222222-2222-2222-2222-0000000000a1'::uuid),
        ('a banned account',                    '22222222-2222-2222-2222-0000000000b1'::uuid),
        ('a soft-deleted account',              '22222222-2222-2222-2222-0000000000d1'::uuid),
        ('an account with no confirmed email',  '22222222-2222-2222-2222-0000000000e1'::uuid)
    ) as t(what, uid) loop
        v := public._test_report(c.uid, 'gym-0955', gen_random_uuid(), 4, 25);
        assert v = '{"result": "sign_in_needed", "state": "confirmed",
                     "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}'::jsonb,
            format('FAIL: (AE9) a further board from %s: %s', c.what, v);
    end loop;
    assert (select g from public.gyms g where id = 'gym-0955') is not distinct from g0,
        'FAIL: (AE9) a caller that is not signed in changed the gym';
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: (AE9) a caller that is not signed in left a log row';

    -- each of the four accounts becomes a signed-in one when its one fault is put right
    update auth.users set is_anonymous = false where id = '22222222-2222-2222-2222-0000000000a1';
    update auth.users set banned_until = null where id = '22222222-2222-2222-2222-0000000000b1';
    update auth.users set deleted_at = null where id = '22222222-2222-2222-2222-0000000000d1';
    update auth.users set email_confirmed_at = now() where id = '22222222-2222-2222-2222-0000000000e1';
    v := public._test_report('22222222-2222-2222-2222-0000000000a1', 'gym-0955', gen_random_uuid(), 2, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (AE9) an account that is no longer anonymous: ' || v::text;
    v := public._test_report('22222222-2222-2222-2222-0000000000b1', 'gym-0955', gen_random_uuid(), 3, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (AE9) an account that is no longer banned: ' || v::text;
    v := public._test_report('22222222-2222-2222-2222-0000000000d1', 'gym-0955', gen_random_uuid(), 4, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (AE9) an account that is no longer soft-deleted: ' || v::text;
    v := public._test_report('22222222-2222-2222-2222-0000000000e1', 'gym-0955', gen_random_uuid(), 6, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (AE9) an account whose email is now confirmed: ' || v::text;
    -- every further row there is carries its account: a further board is never stored without one
    assert (select count(*) from public.gym_reports where gym_id = 'gym-0955' and further and user_id is not null) = 4
       and (select count(*) from public.gym_reports where gym_id = 'gym-0955') = 4,
        'FAIL: (AE9) expected exactly four further rows on the gym, each with its account';

    -- the first board of an empty gym from the caller whose account is gone: kept, without the account
    v := public._test_report('99999999-9999-9999-9999-999999999999', 'gym-0056', gen_random_uuid(), 4, 25);
    assert v ->> 'result' = 'applied', 'FAIL: (AE9) a first board from a caller whose account is gone: ' || v::text;
    assert (select applied and not further and user_id is null from public.gym_reports where gym_id = 'gym-0056'),
        'FAIL: (AE9) that first board was not kept without the account';
    raise notice 'PASS: (AE9) a caller that is missing, anonymous, banned, soft-deleted or unconfirmed gets sign_in_needed for a further board and writes nothing; its first board of an empty gym is kept without the account';
end $$;

-- Where the two new answers come in the order of the checks: after invalid, paused, already
-- sent, the device's limit, the all-devices limit and the gym itself. "sign_in_needed" comes
-- before the further-board limits. A general "limit" carries no list; a further-board "limit"
-- does (KTD12).
update public.gym_reports set created_at = created_at - interval '3 days';
do $$
declare
    a constant uuid := '22222222-2222-2222-2222-00000000000a';
    d constant uuid := '00000000-0000-4000-8000-000000000109';
    v jsonb; v_gym text; n0 int;
begin
    -- invalid first, signed in or not
    v := public._test_report(null, 'gym-0956', d, 6, 25);
    assert v = '{"result": "invalid"}'::jsonb, 'FAIL: invalid should come before sign_in_needed: ' || v::text;
    v := public._test_report(a, 'gym-0956', d, 4, 30);
    assert v = '{"result": "invalid"}'::jsonb, 'FAIL: invalid should come first for a signed-in further board: ' || v::text;

    -- paused: a bare limit
    update public.gym_report_settings set reports_open = false;
    v := public._test_report(null, 'gym-0956', d, 4, 25);
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: paused should come before sign_in_needed: ' || v::text;
    v := public._test_report(a, 'gym-0956', d, 4, 25);
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: paused should stop a signed-in further board, with no list: ' || v::text;
    update public.gym_report_settings set reports_open = true;

    -- a closed gym and an unknown one, for a signed-in caller
    v := public._test_report(a, 'gym-0902', d, 4, 25);
    assert v = '{"result": "unknown_gym"}'::jsonb, 'FAIL: a signed-in report on a closed gym: ' || v::text;
    v := public._test_report(a, 'gym-9999', d, 4, 25);
    assert v = '{"result": "unknown_gym"}'::jsonb, 'FAIL: a signed-in report on an unknown gym: ' || v::text;

    -- the device's 5 a day come before the gym is looked at: a bare limit, not sign_in_needed
    foreach v_gym in array array['gym-0009', 'gym-0018', 'gym-0019', 'gym-0028', 'gym-0029'] loop
        v := public._test_report(null, v_gym, d, 4, 25);
        assert v ->> 'result' = 'applied', format('FAIL: filling the device''s day on %s: %s', v_gym, v);
    end loop;
    select count(*) into n0 from public.gym_reports;
    v := public._test_report(null, 'gym-0956', d, 4, 25);
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: the device''s limit should come before sign_in_needed: ' || v::text;
    v := public._test_report(a, 'gym-0956', d, 4, 25);
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: the device''s limit should stop a signed-in further board, with no list: ' || v::text;
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: a refused further board left a row';
    assert (select jsonb_array_length(boards) = 1 from public.gyms where id = 'gym-0956'), 'FAIL: a refused further board was added';

    -- from a fresh device the same account adds it
    v := public._test_report(a, 'gym-0956', gen_random_uuid(), 4, 25);
    assert v ->> 'result' = 'applied', 'FAIL: the same further board from a device with room: ' || v::text;
    raise notice 'PASS: invalid, paused, the device''s limit and the gym come before sign_in_needed and before a further board is added; a general limit carries no list';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (H) Flagging
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';

-- A flag on a reported gym is stored open with the boards listed at that moment, the suggested
-- setup (hold sets sorted and de-duplicated) and the note. The gym does not change.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000030';
    v jsonb; g0 public.gyms; f public.gym_flags; n0 int; r0 int;
begin
    select * into g0 from public.gyms where id = 'gym-0903';
    select count(*) into n0 from public.gym_flags where gym_id = 'gym-0903';
    select count(*) into r0 from public.gym_reports;
    set local role anon;
    v := public.flag_gym_setup('gym-0903', d, 4, 40, array[13, 11, 11], 'Moved to the Masters 2017 last spring.');
    reset role;
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag on a reported gym: ' || v::text;
    assert (select count(*) from public.gym_flags where gym_id = 'gym-0903') = n0 + 1, 'FAIL: the flag was not stored';
    select * into f from public.gym_flags where gym_id = 'gym-0903' and device_id = d;
    assert f.listed_boards = '[{"layout_id": 3, "angle": 25, "hold_sets": [5, 6], "state": "reported"}]'::jsonb,
        'FAIL: the flag does not record the boards that were listed';
    assert f.about_layout_id is null and f.about_angle is null,
        'FAIL: a flag that names no board is stored as being about one';
    assert f.suggested_layout_id = 4 and f.suggested_angle = 40 and f.suggested_hold_sets = array[11, 13],
        'FAIL: the flag does not record the suggested setup, hold sets sorted and de-duplicated';
    assert f.note = 'Moved to the Masters 2017 last spring.', 'FAIL: the note was not stored as sent';
    assert not f.resolved and f.user_id is null and f.created_at = now(), 'FAIL: the flag is not stored open and anonymous';
    assert (select g from public.gyms g where id = 'gym-0903') is not distinct from g0, 'FAIL: a flag changed the gym';
    assert (select count(*) from public.gym_reports) = r0, 'FAIL: a flag wrote to the report log';
    raise notice 'PASS: a flag is stored open with the listed boards, the suggestion and the note, and changes nothing anyone sees';
end $$;

-- A flag with nothing but the gym: no suggestion, no note. On a confirmed gym.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000031';
    v jsonb; f public.gym_flags; g0 public.gyms;
begin
    select * into g0 from public.gyms where id = 'gym-0901';
    set local role anon;
    v := public.flag_gym_setup('gym-0901', d);
    reset role;
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a bare flag on a confirmed gym: ' || v::text;
    select * into f from public.gym_flags where gym_id = 'gym-0901' and device_id = d;
    assert f.listed_boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'::jsonb
       and f.about_layout_id is null and f.about_angle is null
       and f.suggested_layout_id is null and f.suggested_angle is null and f.suggested_hold_sets is null
       and f.note is null and not f.resolved,
        'FAIL: a bare flag is not stored with the listed boards and nothing else';
    assert (select g from public.gyms g where id = 'gym-0901') is not distinct from g0, 'FAIL: a flag changed the gym';
    raise notice 'PASS: a flag needs no suggestion and no note';
end $$;

-- R16, KTD11. A gym with two boards (gym-0921, since AE2: a reported Masters 2017 at 25° next to
-- a confirmed Masters 2019 at 40°). The snapshot holds every listed board, in the stored order,
-- and is built from the gym's row: nothing the caller sends reaches it. The flag can say which
-- board it is about. That pair is checked as a board the app has and NOT against the gym's
-- list, because the caller's copy of the list may be old. No flag changes the gym.
do $$
declare
    d1 constant uuid := '00000000-0000-4000-8000-000000000039';
    d2 constant uuid := '00000000-0000-4000-8000-00000000003a';
    d3 constant uuid := '00000000-0000-4000-8000-00000000003b';
    v jsonb; g0 public.gyms; f public.gym_flags;
    v_listed constant jsonb := '[{"layout_id": 4, "angle": 25, "hold_sets": [11, 12], "state": "reported"},
                                 {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]';
begin
    select * into g0 from public.gyms where id = 'gym-0921';
    assert g0.boards = v_listed, 'FAIL: gym-0921 is not the two-board gym this case expects: ' || g0.boards::text;
    set local role anon;
    -- about the 2017, with a suggestion and a note
    v := public.flag_gym_setup('gym-0921', d1, 4, 40, array[13, 11], 'It is at 40 now.', 4, 25);
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag about one of two boards: ' || v::text;
    -- about the 2019, with nothing else
    v := public.flag_gym_setup(p_gym_id := 'gym-0921', p_device_id := d2, p_about_layout_id := 5, p_about_angle := 40);
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag about a board, with no suggestion: ' || v::text;
    -- about a board the gym does not list (the caller's list was old): taken as sent
    v := public.flag_gym_setup(p_gym_id := 'gym-0921', p_device_id := d3, p_about_layout_id := 2, p_about_angle := 25,
                               p_note := 'Board gone or gym closed.');
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag about a board the gym does not list: ' || v::text;
    reset role;

    select * into f from public.gym_flags where gym_id = 'gym-0921' and device_id = d1;
    assert f.listed_boards = v_listed, 'FAIL: the snapshot is not every listed board in order: ' || f.listed_boards::text;
    assert f.about_layout_id = 4 and f.about_angle = 25, 'FAIL: the board the flag is about was not stored';
    assert f.suggested_layout_id = 4 and f.suggested_angle = 40 and f.suggested_hold_sets = array[11, 13]
       and f.note = 'It is at 40 now.' and not f.resolved,
        'FAIL: the suggestion and note of a flag about a board were not stored';
    select * into f from public.gym_flags where gym_id = 'gym-0921' and device_id = d2;
    assert f.listed_boards = v_listed and f.about_layout_id = 5 and f.about_angle = 40
       and f.suggested_layout_id is null and f.note is null,
        'FAIL: a flag about a board with nothing else is not stored as that';
    select * into f from public.gym_flags where gym_id = 'gym-0921' and device_id = d3;
    assert f.listed_boards = v_listed and f.about_layout_id = 2 and f.about_angle = 25,
        'FAIL: a flag about a board the gym does not list was not stored with the gym''s own list';
    assert (select g from public.gyms g where id = 'gym-0921') is not distinct from g0, 'FAIL: a flag changed the gym';

    -- the owner resolves a flag later, after the gym has changed: the row's check must let that be
    update public.gyms set boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'
    where id = 'gym-0921';
    update public.gym_flags set resolved = true where gym_id = 'gym-0921' and device_id = d1;
    assert (select listed_boards = v_listed from public.gym_flags where gym_id = 'gym-0921' and device_id = d1),
        'FAIL: the snapshot followed the gym';
    update public.gyms set boards = v_listed where id = 'gym-0921';
    raise notice 'PASS: a flag stores every listed board in order and the board it is about; that pair is not checked against the gym''s list; no flag changes a gym';
end $$;

-- No setup to flag; one flag per device and gym; the note is cleaned and cut.
do $$
declare
    d   constant uuid := '00000000-0000-4000-8000-000000000030';
    d2  constant uuid := '00000000-0000-4000-8000-000000000032';
    d3  constant uuid := '00000000-0000-4000-8000-000000000033';
    d4  constant uuid := '00000000-0000-4000-8000-000000000034';
    d5  constant uuid := '00000000-0000-4000-8000-000000000035';
    d6  constant uuid := '00000000-0000-4000-8000-000000000036';
    d7  constant uuid := '00000000-0000-4000-8000-000000000038';
    v jsonb; n0 int; v_note text;
begin
    select count(*) into n0 from public.gym_flags;
    set local role anon;
    -- an unconfirmed gym has nothing to flag
    v := public.flag_gym_setup('gym-0003', d, 5, 40, null, 'there is a board here');
    assert v = '{"result": "no_setup"}'::jsonb, 'FAIL: a flag on an unconfirmed gym: ' || v::text;
    -- the same device on the same gym again
    v := public.flag_gym_setup('gym-0903', d, 2, 25, null, 'again');
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: a second flag from one device on one gym: ' || v::text;
    reset role;
    assert (select count(*) from public.gym_flags) = n0, 'FAIL: a no_setup or already_sent flag added a row';
    assert (select note from public.gym_flags where gym_id = 'gym-0903' and device_id = d) = 'Moved to the Masters 2017 last spring.',
        'FAIL: a second flag overwrote the first';

    -- a 400-character note is stored as its first 280 characters
    set local role anon;
    v := public.flag_gym_setup('gym-0903', d2, null, null, null, repeat('0123456789', 40));
    reset role;
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag with a 400-character note: ' || v::text;
    select note into v_note from public.gym_flags where gym_id = 'gym-0903' and device_id = d2;
    assert char_length(v_note) = 280 and v_note = repeat('0123456789', 28),
        'FAIL: a 400-character note was not cut to its first 280 characters (got ' || char_length(v_note) || ')';

    -- 280 characters that are not ASCII are 280 characters, not 280 bytes
    set local role anon;
    v := public.flag_gym_setup('gym-0903', d3, null, null, null, repeat('å', 300));
    reset role;
    select note into v_note from public.gym_flags where gym_id = 'gym-0903' and device_id = d3;
    assert v_note = repeat('å', 280), 'FAIL: the cut counts something other than characters';

    -- a cut that lands on a space does not leave it at the end
    set local role anon;
    v := public.flag_gym_setup('gym-0903', d7, null, null, null, repeat('x', 279) || ' and more');
    reset role;
    select note into v_note from public.gym_flags where gym_id = 'gym-0903' and device_id = d7;
    assert v_note = repeat('x', 279), 'FAIL: the cut note ends in a space (' || char_length(v_note) || ' characters)';

    -- an escape character and a newline are not stored: escape sequences lose their escape,
    -- and a line break becomes one space so the words on either side stay apart
    set local role anon;
    v := public.flag_gym_setup('gym-0903', d4, null, null, null,
        E'  Board \x1b[31mgone\x1b[0m.\r\n\tNow a 2019\x07 \x7f' || chr(133) || chr(155) || E'Masters.\n ');
    reset role;
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag with control characters in its note: ' || v::text;
    select note into v_note from public.gym_flags where gym_id = 'gym-0903' and device_id = d4;
    assert v_note = 'Board [31mgone[0m. Now a 2019 Masters.',
        'FAIL: control characters were not stripped as expected: ' || quote_literal(v_note);
    assert v_note !~ '[\u0001-\u001f\u007f-\u009f]', 'FAIL: a control character is left in the note';

    -- characters that turn the text around when it is shown are dropped too, every one of
    -- them (U+202A to U+202E, U+2066 to U+2069), and the two line and paragraph separators
    -- (U+2028, U+2029) count as white space; letters with accents, emoji and a zero-width
    -- joiner inside one are kept
    set local role anon;
    v := public.flag_gym_setup('gym-0903', d5, null, null, null,
        'Umeå' || chr(8234) || chr(8235) || chr(8236) || chr(8237) || chr(8238) || ' klätterhall '
        || chr(8294) || chr(8295) || chr(8296) || chr(8297) || chr(128104) || chr(8205) || chr(128105)
        || chr(8232) || chr(8233) || 'ok');
    reset role;
    select note into v_note from public.gym_flags where gym_id = 'gym-0903' and device_id = d5;
    assert v_note = 'Umeå klätterhall ' || chr(128104) || chr(8205) || chr(128105) || ' ok',
        'FAIL: the note was not cleaned as expected: ' || quote_literal(v_note);

    -- a note with nothing left after cleaning is stored as no note
    set local role anon;
    v := public.flag_gym_setup('gym-0903', d6, null, null, null, E' \x1b\n\t \r ');
    reset role;
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag whose note is only control characters: ' || v::text;
    assert (select note is null from public.gym_flags where gym_id = 'gym-0903' and device_id = d6),
        'FAIL: an empty note was stored as text';

    -- an oversized note is refused before anything is read or locked, and stores nothing:
    -- 4001 bytes and 1 MB, from a device that has flagged nothing
    select count(*) into n0 from public.gym_flags;
    set local role anon;
    v := public.flag_gym_setup('gym-0903', '00000000-0000-4000-8000-00000000f0a1', null, null, null, repeat('x', 4001));
    assert v = '{"result": "invalid"}'::jsonb, 'FAIL: a flag with a 4001-byte note: ' || v::text;
    v := public.flag_gym_setup('gym-0903', '00000000-0000-4000-8000-00000000f0a1', null, null, null, repeat('x', 1048576));
    assert v = '{"result": "invalid"}'::jsonb, 'FAIL: a flag with a 1 MB note: ' || v::text;
    -- the limit is in bytes: 2001 two-byte characters are over it
    v := public.flag_gym_setup('gym-0903', '00000000-0000-4000-8000-00000000f0a1', null, null, null, repeat('å', 2001));
    assert v = '{"result": "invalid"}'::jsonb, 'FAIL: a flag with a note of 2001 two-byte characters: ' || v::text;
    reset role;
    assert (select count(*) from public.gym_flags) = n0, 'FAIL: a flag with an oversized note added a row';
    raise notice 'PASS: no_setup for an unconfirmed gym; one flag per device and gym; the note is stripped of control characters, cut to 280 and null when empty; an oversized note is invalid';
end $$;

-- Invalid flags. A suggestion is optional, but given, it follows the same rule as a report.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000037';
    v jsonb; n0 int; c record;
begin
    select count(*) into n0 from public.gym_flags;
    set local role anon;
    for c in
        select * from (values
            ('layout 6 at 25',                  $q$public.flag_gym_setup('gym-0901', $1, 6, 25)$q$),
            ('layout 7 at 25',                  $q$public.flag_gym_setup('gym-0901', $1, 7, 25)$q$),
            ('layout 1',                        $q$public.flag_gym_setup('gym-0901', $1, 1, 40)$q$),
            ('layout 8',                        $q$public.flag_gym_setup('gym-0901', $1, 8, 40)$q$),
            ('angle 30',                        $q$public.flag_gym_setup('gym-0901', $1, 5, 30)$q$),
            ('a layout without an angle',       $q$public.flag_gym_setup('gym-0901', $1, 5, null)$q$),
            ('an angle without a layout',       $q$public.flag_gym_setup('gym-0901', $1, null, 40)$q$),
            ('hold sets without a board',       $q$public.flag_gym_setup('gym-0901', $1, null, null, array[17, 18])$q$),
            ('a null hold set without a board', $q$public.flag_gym_setup('gym-0901', $1, null, null, array[null]::int[])$q$),
            ('13 hold sets',
             $q$public.flag_gym_setup('gym-0901', $1, 5, 40, array[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13])$q$),
            ('a hold-set id of 0',              $q$public.flag_gym_setup('gym-0901', $1, 5, 40, array[0])$q$),
            ('a hold-set id of 100',            $q$public.flag_gym_setup('gym-0901', $1, 5, 40, array[100])$q$),
            ('a null element in the hold sets', $q$public.flag_gym_setup('gym-0901', $1, 5, 40, array[17, null])$q$),
            ('hold sets as a list of lists',    $q$public.flag_gym_setup('gym-0901', $1, 5, 40, '{{17,18},{19,20}}')$q$),
            -- the board the flag is about: a pair the app has, whole or not at all
            ('about a board with no angle',     $q$public.flag_gym_setup('gym-0901', $1, null, null, null, null, 5, null)$q$),
            ('about an angle with no board',    $q$public.flag_gym_setup('gym-0901', $1, null, null, null, null, null, 40)$q$),
            ('about a board the app lacks',     $q$public.flag_gym_setup('gym-0901', $1, null, null, null, null, 8, 40)$q$),
            ('about layout 1',                  $q$public.flag_gym_setup('gym-0901', $1, null, null, null, null, 1, 40)$q$),
            ('about an angle the board lacks',  $q$public.flag_gym_setup('gym-0901', $1, null, null, null, null, 5, 30)$q$),
            ('about a Mini at 25',              $q$public.flag_gym_setup('gym-0901', $1, null, null, null, null, 7, 25)$q$),
            ('a valid suggestion, about half a pair',
             $q$public.flag_gym_setup('gym-0901', $1, 5, 40, null, 'the angle is wrong', 5, null)$q$),
            ('a null device id',                $q$public.flag_gym_setup('gym-0901', null, 5, 40)$q$),
            ('a null gym id',                   $q$public.flag_gym_setup(null, $1, 5, 40)$q$),
            ('everything null',                 $q$public.flag_gym_setup(null, null)$q$),
            -- "invalid" comes before the gym is looked at
            ('an invalid flag on an unconfirmed gym', $q$public.flag_gym_setup('gym-0003', $1, 6, 25)$q$),
            ('an invalid flag on an unknown gym',     $q$public.flag_gym_setup('gym-9999', $1, 6, 25)$q$)
        ) as t(what, call)
    loop
        execute 'select ' || c.call into v using d;
        assert v = '{"result": "invalid"}'::jsonb, format('FAIL: %s: %s', c.what, v);
    end loop;

    -- a closed gym and an id that does not exist
    v := public.flag_gym_setup('gym-0902', d, 5, 40, null, 'it is open again');
    assert v = '{"result": "unknown_gym"}'::jsonb, 'FAIL: a flag on a closed gym: ' || v::text;
    v := public.flag_gym_setup('gym-9999', d);
    assert v = '{"result": "unknown_gym"}'::jsonb, 'FAIL: a flag on an id that does not exist: ' || v::text;

    begin
        execute $q$select public.flag_gym_setup('gym-0901', 'not-a-uuid')$q$;
        raise exception 'FAIL: a device id that is not a UUID was accepted';
    exception when invalid_text_representation then null;
    end;
    reset role;
    assert (select count(*) from public.gym_flags) = n0, 'FAIL: an invalid or unknown_gym flag added a row';

    -- An empty hold-set list is no hold sets: allowed without a board, stored as null with one.
    set local role anon;
    v := public.flag_gym_setup('gym-0911', d, null, null, '{}');
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: an empty hold-set list without a board: ' || v::text;
    v := public.flag_gym_setup('gym-0912', d, 5, 25, '{}');
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: an empty hold-set list with a board: ' || v::text;
    reset role;
    assert (select suggested_hold_sets is null and suggested_layout_id is null from public.gym_flags where gym_id = 'gym-0911' and device_id = d)
       and (select suggested_hold_sets is null and suggested_layout_id = 5 and suggested_angle = 25 from public.gym_flags where gym_id = 'gym-0912' and device_id = d),
        'FAIL: an empty hold-set list was stored as a list';
    raise notice 'PASS: a flag''s suggestion follows the report''s rule; half a suggestion, hold sets without a board, and an "about" that is half a pair or not a board of the app are invalid; closed and unknown gyms are unknown_gym';
end $$;

-- The same matrix as for reports, on the suggestion. A fresh device each time, on a confirmed gym.
do $$
declare
    v_layout int; v_angle int; v jsonb; v_want text; n0 int; n_ok int := 0;
begin
    update public.gym_flags set created_at = created_at - interval '3 days';
    select count(*) into n0 from public.gym_flags;
    set local role anon;
    for v_layout in -1 .. 10 loop
        foreach v_angle in array array[-40, 0, 20, 24, 25, 26, 30, 39, 40, 41, 45, 70] loop
            v := public.flag_gym_setup('gym-0919', gen_random_uuid(), v_layout, v_angle);
            v_want := case
                when v_layout in (2, 3, 4, 5) and v_angle in (40, 25) then 'sent'
                when v_layout in (6, 7) and v_angle = 40 then 'sent'
                else 'invalid'
            end;
            assert v ->> 'result' = v_want,
                format('FAIL: a flag suggesting layout %s at %s answered %s, expected %s', v_layout, v_angle, v ->> 'result', v_want);
            if v_want = 'sent' then n_ok := n_ok + 1; end if;
        end loop;
    end loop;
    reset role;
    assert n_ok = 10 and (select count(*) from public.gym_flags) = n0 + 10,
        'FAIL: the flag matrix stored something other than its 10 valid suggestions';
    raise notice 'PASS: a flag''s suggested setup accepts exactly the same 10 board and angle pairs as a report';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (I) Limits on flags, counted apart from reports
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';

-- Per device: five flags, the sixth answers "limit". The same device's reports are not held
-- back by it, and a device at its report limit can still flag.
do $$
declare
    d  constant uuid := '00000000-0000-4000-8000-000000000040';
    dr constant uuid := '00000000-0000-4000-8000-000000000041';
    v jsonb; i int; n0 int;
begin
    set local role anon;
    for i in 1 .. 5 loop
        v := public.flag_gym_setup('gym-091' || i, d, 3, 40);
        assert v = '{"result": "sent"}'::jsonb, format('FAIL: flag %s of 5 was not taken: %s', i, v);
    end loop;
    reset role;
    select count(*) into n0 from public.gym_flags;

    set local role anon;
    v := public.flag_gym_setup('gym-0916', d, 3, 40);
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: a device''s sixth flag in 24 hours: ' || v::text;
    -- a gym this device already flagged still answers already_sent
    v := public.flag_gym_setup('gym-0911', d, 3, 40);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: over the limit, a repeat should still be already_sent: ' || v::text;
    -- the limit comes before the gym is looked at: unknown, closed and unconfirmed gyms too
    assert public.flag_gym_setup('gym-9999', d) = '{"result": "limit"}'::jsonb
       and public.flag_gym_setup('gym-0902', d) = '{"result": "limit"}'::jsonb
       and public.flag_gym_setup('gym-0003', d) = '{"result": "limit"}'::jsonb,
        'FAIL: over the limit, a gym that cannot be flagged should still answer limit';
    -- reports are counted apart: this device has sent none
    v := public.report_gym_setup('gym-0030', d, 3, 40);
    assert v ->> 'result' = 'applied', 'FAIL: a device at its flag limit could not report: ' || v::text;
    -- another device is not held back
    v := public.flag_gym_setup('gym-0916', gen_random_uuid(), 3, 40);
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: another device was held back by this device''s flag limit: ' || v::text;
    reset role;
    assert (select count(*) from public.gym_flags) = n0 + 1, 'FAIL: a flag over the limit added a row';

    -- resolved flags count: dealing with a burst does not hand its sender a fresh allowance
    update public.gym_flags set resolved = true where device_id = d;
    set local role anon;
    v := public.flag_gym_setup('gym-0916', d, 3, 40);
    reset role;
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: resolving a device''s flags gave it a fresh allowance: ' || v::text;

    update public.gym_flags set created_at = now() - interval '23 hours 59 minutes' where device_id = d;
    set local role anon;
    v := public.flag_gym_setup('gym-0916', d, 3, 40);
    reset role;
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: flags 23h59m old no longer count: ' || v::text;
    update public.gym_flags set created_at = now() - interval '24 hours 1 minute' where device_id = d and gym_id = 'gym-0911';
    set local role anon;
    v := public.flag_gym_setup('gym-0916', d, 3, 40);
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: with one flag aged past 24 hours the flag should be taken: ' || v::text;
    v := public.flag_gym_setup('gym-0917', d, 3, 40);
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: the freed slot was not used up: ' || v::text;
    reset role;

    -- The other way round: five reports, then a sixth is refused and a flag is taken.
    set local role anon;
    for i in 31 .. 35 loop
        v := public.report_gym_setup('gym-00' || i, dr, 3, 40);
        assert v ->> 'result' = 'applied', format('FAIL: report on gym-00%s was not applied: %s', i, v);
    end loop;
    v := public.report_gym_setup('gym-0036', dr, 3, 40);
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: expected the report limit: ' || v::text;
    v := public.flag_gym_setup('gym-0901', dr, 3, 40);
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a device at its report limit could not flag: ' || v::text;
    reset role;
    raise notice 'PASS: five flags a device a day, resolved ones included; the sixth answers limit; reports and flags are counted apart';
end $$;

-- All devices together: 200 flags a day.
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000042';
    v jsonb; i int; n0 int;
begin
    set local role anon;
    for i in 1 .. 200 loop
        v := public.flag_gym_setup('gym-0918', gen_random_uuid());
        assert v = '{"result": "sent"}'::jsonb, format('FAIL: flag %s of 200 was refused: %s', i, v);
    end loop;
    reset role;
    assert (select count(*) from public.gym_flags where created_at > now() - interval '24 hours') = 200,
        'FAIL: the window does not hold exactly 200 flags';
    select count(*) into n0 from public.gym_flags;

    set local role anon;
    v := public.flag_gym_setup('gym-0918', d, 2, 40, null, 'number 201');
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: flag 201 of the day from a new device: ' || v::text;
    -- reports are counted apart
    v := public.report_gym_setup('gym-0037', d, 2, 40);
    assert v ->> 'result' = 'applied', 'FAIL: with flags at their limit a report should still be taken: ' || v::text;
    reset role;
    assert (select count(*) from public.gym_flags) = n0, 'FAIL: a flag over the all-devices limit added a row';

    update public.gym_flags set resolved = true where created_at > now() - interval '24 hours';
    set local role anon;
    v := public.flag_gym_setup('gym-0918', d);
    reset role;
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: resolving the day''s flags reopened the all-devices limit: ' || v::text;

    update public.gym_flags set created_at = now() - interval '24 hours 1 minute'
        where id = (select min(id) from public.gym_flags where created_at > now() - interval '24 hours');
    set local role anon;
    v := public.flag_gym_setup('gym-0918', d);
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: with 199 in the window a flag should be taken: ' || v::text;
    v := public.flag_gym_setup('gym-0918', gen_random_uuid());
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: the freed slot was not used up: ' || v::text;
    reset role;
    raise notice 'PASS: 200 flags a day for all devices, resolved ones included; flag 201 answers limit; reports are counted apart';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (J) The unique-index path
-- The "already sent" check and the write are two statements. A live row for the same gym,
-- device and board can only appear between them from outside the two functions (the owner
-- un-voiding a row by hand), so it is injected here with a test-only trigger. The function must
-- answer "already_sent", not raise, and a report must leave the gym exactly as it was.
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';

create function public._test_inject_report() returns trigger language plpgsql as $f$
begin
    insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied)
    values (current_setting('test.inject_gym'), '00000000-0000-4000-8000-000000000050',
            current_setting('test.inject_layout')::int, 40, false);
    return null;
end $f$;
create trigger zz_test_inject_report after update on public.gyms
    for each statement execute function public._test_inject_report();
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000050';
    v jsonb; g0 public.gyms; n0 int;
begin
    select count(*) into n0 from public.gym_reports;

    -- on an unconfirmed gym: the update of the gym has already happened when the insert collides
    select * into g0 from public.gyms where id = 'gym-0038';
    perform set_config('test.inject_gym', 'gym-0038', true);
    perform set_config('test.inject_layout', '5', true);
    set local role anon;
    v := public.report_gym_setup('gym-0038', d, 5, 40, array[17]);
    reset role;
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: a collision on the unique index (unconfirmed gym): ' || v::text;
    assert (select g from public.gyms g where id = 'gym-0038') is not distinct from g0,
        'FAIL: the gym kept a setup whose log row was never written';
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: a row was left behind';

    -- on a gym that lists the board type: nothing to undo, the same answer
    perform set_config('test.inject_gym', 'gym-0901', true);
    set local role anon;
    v := public.report_gym_setup('gym-0901', d, 5, 40);
    reset role;
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: a collision on the unique index (listed gym): ' || v::text;
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: a row was left behind';

    -- on a further board, signed in: the board that was just added is taken out again
    select * into g0 from public.gyms where id = 'gym-0957';
    perform set_config('test.inject_gym', 'gym-0957', true);
    perform set_config('test.inject_layout', '4', true);
    v := public._test_report('22222222-2222-2222-2222-00000000000a', 'gym-0957', d, 4, 40);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: a collision on the unique index (further board): ' || v::text;
    assert (select g from public.gyms g where id = 'gym-0957') is not distinct from g0,
        'FAIL: the gym kept a further board whose log row was never written';
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: a row was left behind';
    raise notice 'PASS: a report that collides on the unique index answers already_sent and leaves the gym as it was';
end $$;
drop trigger zz_test_inject_report on public.gyms;
drop function public._test_inject_report();

-- A further board is never stored without its account (KTD6). The account is looked up before
-- the write, so it can only vanish in between when its deletion commits in that instant. That is
-- injected here: the trigger deletes the caller's account as the gym is updated, and the log row
-- then fails on its reference. A first board would be kept without the link. A further board is
-- not kept at all: "sign_in_needed", the gym as it was, and no row.
create function public._test_delete_caller() returns trigger language plpgsql security definer as $f$
begin
    delete from auth.users where id = current_setting('test.delete_user')::uuid;
    return null;
end $f$;
create trigger zz_test_delete_caller after update on public.gyms
    for each statement execute function public._test_delete_caller();
do $$
declare
    u constant uuid := '33333333-3333-3333-3333-000000000030';
    v jsonb; g0 public.gyms; n0 int;
begin
    select count(*) into n0 from public.gym_reports;
    select * into g0 from public.gyms where id = 'gym-0957';
    perform set_config('test.delete_user', u::text, true);
    v := public._test_report(u, 'gym-0957', '00000000-0000-4000-8000-000000000053', 4, 40);
    assert v = '{"result": "sign_in_needed", "state": "confirmed",
                 "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}'::jsonb,
        'FAIL: a further board whose account vanished before the log row: ' || v::text;
    assert (select g from public.gyms g where id = 'gym-0957') is not distinct from g0,
        'FAIL: a further board was kept without its account';
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: a further board without its account left a log row';

    -- the same on an empty gym is a first board: kept, without the link, as before
    v := public._test_report(u, 'gym-0060', '00000000-0000-4000-8000-000000000053', 4, 40);
    assert v ->> 'result' = 'applied', 'FAIL: a first board whose account vanished before the log row: ' || v::text;
    assert (select applied and not further and user_id is null from public.gym_reports where gym_id = 'gym-0060'),
        'FAIL: that first board was not kept without the link';
    raise notice 'PASS: a further board whose account vanishes before the log row is written is not kept: sign_in_needed, the gym as it was';
end $$;
drop trigger zz_test_delete_caller on public.gyms;
drop function public._test_delete_caller();

create function public._test_inject_flag() returns trigger language plpgsql as $f$
begin
    if pg_trigger_depth() = 1 then
        insert into public.gym_flags (gym_id, device_id, listed_boards)
        values ('gym-0901', '00000000-0000-4000-8000-000000000051', '[]');
    end if;
    return null;
end $f$;
create trigger zz_test_inject_flag before insert on public.gym_flags
    for each statement execute function public._test_inject_flag();
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000051';
    v jsonb; n0 int;
begin
    select count(*) into n0 from public.gym_flags;
    set local role anon;
    v := public.flag_gym_setup('gym-0901', d, 3, 40, null, 'collides');
    reset role;
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: a flag that collides on the unique constraint: ' || v::text;
    assert (select count(*) from public.gym_flags) = n0, 'FAIL: a row was left behind';
    raise notice 'PASS: a flag that collides on the unique constraint answers already_sent';
end $$;
drop trigger zz_test_inject_flag on public.gym_flags;
drop function public._test_inject_flag();

-- Only THAT collision means "already sent". Any other unique violation is a fault and must stay
-- an error: "already_sent" is an answer the app shows nothing for, so a broken log would fail in
-- silence. Here each log's id sequence is set back, so the next row collides on the primary key.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000052';
    v jsonb; n0 int; f0 int; v_name text;
begin
    select count(*) into n0 from public.gym_reports;
    select count(*) into f0 from public.gym_flags;
    perform setval(pg_get_serial_sequence('public.gym_reports', 'id')::regclass,
                   (select min(id) from public.gym_reports), false);
    perform setval(pg_get_serial_sequence('public.gym_flags', 'id')::regclass,
                   (select min(id) from public.gym_flags), false);

    set local role anon;
    begin
        v := public.report_gym_setup('gym-0039', d, 5, 40);
        raise exception 'FAIL: a collision on the report log''s primary key was answered with %', v;
    exception when unique_violation then
        get stacked diagnostics v_name = constraint_name;
        assert v_name = 'gym_reports_pkey', 'FAIL: unexpected constraint ' || v_name;
    end;
    begin
        v := public.flag_gym_setup('gym-0901', d);
        raise exception 'FAIL: a collision on the flags'' primary key was answered with %', v;
    exception when unique_violation then
        get stacked diagnostics v_name = constraint_name;
        assert v_name = 'gym_flags_pkey', 'FAIL: unexpected constraint ' || v_name;
    end;
    reset role;

    perform setval(pg_get_serial_sequence('public.gym_reports', 'id')::regclass,
                   (select max(id) from public.gym_reports), true);
    perform setval(pg_get_serial_sequence('public.gym_flags', 'id')::regclass,
                   (select max(id) from public.gym_flags), true);
    assert (select state from public.gyms where id = 'gym-0039') = 'unconfirmed'
       and (select count(*) from public.gym_reports) = n0
       and (select count(*) from public.gym_flags) = f0,
        'FAIL: a call that failed left something behind';

    -- and with the sequences put right, both work again
    set local role anon;
    v := public.report_gym_setup('gym-0039', d, 5, 40);
    assert v ->> 'result' = 'applied', 'FAIL: after the sequence was put right: ' || v::text;
    v := public.flag_gym_setup('gym-0901', d);
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: after the sequence was put right: ' || v::text;
    reset role;
    raise notice 'PASS: a unique violation that is not the gym, device and board one stays an error and leaves nothing behind';
end $$;

-- Both functions take a lock and then count. That is sound only when a statement sees what was
-- committed while it waited, which is READ COMMITTED. Under a frozen snapshot they raise instead
-- of counting stale rows. The answers that need no lock still come back.
begin isolation level repeatable read;
do $$
declare v jsonb;
begin
    set local role anon;
    assert public.report_gym_setup('gym-0048', gen_random_uuid(), 8, 40) = '{"result": "invalid"}'::jsonb
       and public.flag_gym_setup('gym-0901', gen_random_uuid(), 6, 25) = '{"result": "invalid"}'::jsonb,
        'FAIL: an invalid call at REPEATABLE READ did not answer invalid';
    begin
        v := public.report_gym_setup('gym-0048', gen_random_uuid(), 5, 40);
        raise exception 'FAIL: a report ran at REPEATABLE READ: %', v;
    exception when invalid_transaction_state then null;
    end;
    begin
        v := public.flag_gym_setup('gym-0901', gen_random_uuid());
        raise exception 'FAIL: a flag ran at REPEATABLE READ: %', v;
    exception when invalid_transaction_state then null;
    end;
    reset role;
    raise notice 'PASS: above READ COMMITTED both functions raise instead of counting on a frozen snapshot';
end $$;
rollback;

-- ─────────────────────────────────────────────────────────────────────────────
-- (K) The service role does the owner's work
-- It has no default grants in this harness, so everything below rests on the migration's GRANT.
set role service_role;
do $$
declare n int; v_id bigint;
begin
    -- sees everything, closed gyms and both logs included
    assert exists (select 1 from public.gyms where id = 'gym-0902' and state = 'closed'),
        'FAIL: the service role does not read a closed gym';
    select count(*) into n from public.gym_reports;
    assert n > 0, 'FAIL: the service role does not read the report log';
    select count(*) into n from public.gym_flags;
    assert n > 0, 'FAIL: the service role does not read the flags';
    assert (select reports_open and flags_open from public.gym_report_settings), 'FAIL: the service role does not read the settings';

    -- seeds and corrects gyms (sync_gyms.py push)
    insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
    values ('gym-9500', 'pushed', 'norway', 'oslo', 'Pushed', 'Norway', 'Oslo', 59.91, 10.75);
    update public.gyms set name = 'Pushed gym' where id = 'gym-9500';

    -- adds a board, adds another, promotes, removes, undoes, closes and reopens (gym_admin.py).
    -- Every one of these runs the two row checks, and so the three helpers, as this role.
    update public.gyms set state = 'confirmed',
        boards = '[{"layout_id": 3, "angle": 40, "hold_sets": [5, 6], "state": "confirmed"}]'
    where id = 'gym-9500';
    update public.gyms set
        boards = '[{"layout_id": 3, "angle": 40, "hold_sets": [5, 6], "state": "confirmed"},
                   {"layout_id": 3, "angle": 25, "hold_sets": null, "state": "confirmed"}]'
    where id = 'gym-9500';
    update public.gyms set state = 'confirmed',
        boards = '[{"layout_id": 3, "angle": 25, "hold_sets": [5, 6], "state": "confirmed"}]'
    where id = 'gym-0903';
    update public.gyms set state = 'reported',
        boards = '[{"layout_id": 3, "angle": 25, "hold_sets": [5, 6], "state": "reported"}]'
    where id = 'gym-0903';
    update public.gyms set state = 'closed', boards = '[]' where id = 'gym-9500';
    update public.gyms set state = 'unconfirmed' where id = 'gym-9500';
    -- inserts a new gym with its boards (sync_gyms.py push of a gym the table lacks)
    insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng, state, boards)
    values ('gym-9501', 'pushed-with-boards', 'norway', 'oslo', 'Pushed with boards', 'Norway', 'Oslo', 59.92, 10.76,
            'confirmed', '[{"layout_id": 4, "angle": 25, "hold_sets": null, "state": "confirmed"},
                           {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]');

    -- voids reports, resolves flags, pauses and resumes
    select min(id) into v_id from public.gym_reports where not voided;
    update public.gym_reports set voided = true where id = v_id;
    update public.gym_reports set voided = false where id = v_id;
    update public.gym_flags set resolved = true where gym_id = 'gym-0903';
    update public.gym_report_settings set reports_open = false, flags_open = false;
    update public.gym_report_settings set reports_open = true, flags_open = true;
    raise notice 'PASS: the service role reads all four tables past RLS and makes every owner change';
end $$;
reset role;

-- ─────────────────────────────────────────────────────────────────────────────
-- (L) Races, over two real connections
-- Everything above ran one call at a time. Here connection ONE stops in the middle of a call (an
-- open transaction) while connection TWO makes a competing call, TWO is seen to WAIT, ONE
-- commits, and TWO's answer is read. dblink ships with Postgres (contrib); the connections are
-- plain local ones. ONE is `anon`, `authenticated` or the owner; TWO is always a client.
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';

create extension if not exists dblink;

-- _test_race(first role, first statement, second statement, first account, second account):
-- runs the first statement on ONE inside a transaction and leaves it open, sends the second on
-- TWO, waits until TWO is queued behind a lock (and fails if it never is: a call that does not
-- wait was not serialized), commits ONE and hands back both answers. Each statement returns one
-- jsonb value. The first role is `anon`, `authenticated` or `owner`; an account makes its
-- connection that signed-in user, and TWO is `authenticated` when it has one and `anon` when not.
create function public._test_race(p_first_role text, p_first text, p_second text,
                                  p_first_uid uuid default null, p_second_uid uuid default null,
                                  out first_answer jsonb, out second_answer jsonb)
    language plpgsql
as $f$
declare
    v_conninfo constant text := format('host=%s port=%s dbname=%s user=%s',
        split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'),
        current_database(), session_user);
    i int;
begin
    if not ('one' = any (coalesce(dblink_get_connections(), '{}'))) then
        perform dblink_connect('one', v_conninfo);
        perform dblink_connect('two', v_conninfo);
    end if;
    perform dblink_exec('one', case p_first_role when 'owner' then 'reset role' else format('set role %I', p_first_role) end);
    perform dblink_exec('one', format('set test.uid = %L', coalesce(p_first_uid::text, '')));
    perform dblink_exec('two', format('set role %I', case when p_second_uid is null then 'anon' else 'authenticated' end));
    perform dblink_exec('two', format('set test.uid = %L', coalesce(p_second_uid::text, '')));
    perform dblink_exec('one', 'begin');
    select t.v into first_answer from dblink('one', p_first) as t(v jsonb);
    perform dblink_send_query('two', p_second);
    for i in 1 .. 400 loop
        exit when exists (select 1 from pg_locks
                          where not granted and locktype in ('advisory', 'transactionid', 'tuple'));
        if i = 400 then
            perform dblink_exec('one', 'rollback');
            raise exception 'FAIL: the competing call did not wait (it ran alongside the open one)';
        end if;
        perform pg_sleep(0.025);
    end loop;
    perform dblink_exec('one', 'commit');
    select t.v into second_answer from dblink_get_result('two') as t(v jsonb);
    perform * from dblink_get_result('two') as t(v jsonb);   -- drained, so TWO can be used again
end $f$;

-- (L1) Two devices report the same board type for the same empty gym at once: exactly one applies.
do $$
declare r record;
begin
    select * into r from public._test_race('anon',
        $q$select public.report_gym_setup('gym-0040', '00000000-0000-4000-8000-0000000000a1', 5, 40)$q$,
        $q$select public.report_gym_setup('gym-0040', '00000000-0000-4000-8000-0000000000b1', 5, 25)$q$);
    assert r.first_answer ->> 'result' = 'applied', 'FAIL: (L1) the first report: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "already_known", "state": "reported",
                               "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: (L1) the second of two simultaneous reports: ' || r.second_answer::text;
    assert (select boards = '[{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]'::jsonb
            from public.gyms where id = 'gym-0040'),
        'FAIL: (L1) the gym does not list the first report''s board, alone';
    assert (select count(*) from public.gym_reports where gym_id = 'gym-0040' and applied) = 1
       and (select count(*) from public.gym_reports where gym_id = 'gym-0040' and not applied) = 1,
        'FAIL: (L1) expected one applied and one unapplied log row';
    raise notice 'PASS: (L1) of two simultaneous first reports on one gym exactly one applies; the other waits and gets already_known';
end $$;

-- (L1b) The same with two board types, both signed out: the second finds a gym that lists a
-- board and is not signed in, so it changes nothing and leaves no row.
do $$
declare r record;
begin
    select * into r from public._test_race('anon',
        $q$select public.report_gym_setup('gym-0048', '00000000-0000-4000-8000-0000000000a1', 5, 40)$q$,
        $q$select public.report_gym_setup('gym-0048', '00000000-0000-4000-8000-0000000000b1', 3, 25)$q$);
    assert r.first_answer ->> 'result' = 'applied', 'FAIL: (L1b) the first report: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "sign_in_needed", "state": "reported",
                               "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: (L1b) the second of two simultaneous first reports, of another board type: ' || r.second_answer::text;
    assert (select jsonb_array_length(boards) = 1 from public.gyms where id = 'gym-0048')
       and (select count(*) from public.gym_reports where gym_id = 'gym-0048') = 1,
        'FAIL: (L1b) the second report wrote something';
    raise notice 'PASS: (L1b) a signed-out first report that loses the race to another board type gets sign_in_needed and writes nothing';
end $$;

-- (L2) One device sends the same report twice at once: one row, the second is already_sent.
do $$
declare r record;
begin
    select * into r from public._test_race('anon',
        $q$select public.report_gym_setup('gym-0041', '00000000-0000-4000-8000-0000000000a2', 5, 40)$q$,
        $q$select public.report_gym_setup('gym-0041', '00000000-0000-4000-8000-0000000000a2', 5, 40)$q$);
    assert r.first_answer ->> 'result' = 'applied', 'FAIL: (L2) the first report: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "already_sent"}'::jsonb,
        'FAIL: (L2) the same report sent twice at once: ' || r.second_answer::text;
    assert (select count(*) from public.gym_reports where gym_id = 'gym-0041') = 1, 'FAIL: (L2) expected one log row';
    raise notice 'PASS: (L2) one device sending the same report twice at once gets one row and already_sent';
end $$;

-- (L3) The same for a flag.
do $$
declare r record;
begin
    select * into r from public._test_race('anon',
        $q$select public.flag_gym_setup('gym-0901', '00000000-0000-4000-8000-0000000000a3', 2, 40)$q$,
        $q$select public.flag_gym_setup('gym-0901', '00000000-0000-4000-8000-0000000000a3', 3, 40)$q$);
    assert r.first_answer ->> 'result' = 'sent', 'FAIL: (L3) the first flag: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "already_sent"}'::jsonb,
        'FAIL: (L3) the same flag sent twice at once: ' || r.second_answer::text;
    assert (select count(*) from public.gym_flags
            where gym_id = 'gym-0901' and device_id = '00000000-0000-4000-8000-0000000000a3') = 1,
        'FAIL: (L3) expected one flag';
    raise notice 'PASS: (L3) one device sending the same flag twice at once gets one row and already_sent';
end $$;

-- (L4) The last slot of a device's day: with four reports in the window, two reports of different
-- gyms sent at once use it once.
insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied)
select 'gym-091' || n, '00000000-0000-4000-8000-0000000000a4', 5, 40, false from generate_series(1, 4) as n;
do $$
declare r record;
begin
    select * into r from public._test_race('anon',
        $q$select public.report_gym_setup('gym-0042', '00000000-0000-4000-8000-0000000000a4', 5, 40)$q$,
        $q$select public.report_gym_setup('gym-0043', '00000000-0000-4000-8000-0000000000a4', 5, 40)$q$);
    assert r.first_answer ->> 'result' = 'applied', 'FAIL: (L4) the fifth report: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "limit"}'::jsonb,
        'FAIL: (L4) two reports at once both took the device''s last slot: ' || r.second_answer::text;
    assert (select state from public.gyms where id = 'gym-0043') = 'unconfirmed', 'FAIL: (L4) the refused report applied';
    assert (select count(*) from public.gym_reports
            where device_id = '00000000-0000-4000-8000-0000000000a4' and created_at > now() - interval '24 hours') = 5,
        'FAIL: (L4) the device has other than 5 reports in the window';
    raise notice 'PASS: (L4) two simultaneous reports cannot both take a device''s last slot';
end $$;

-- (L5) The same for flags: four in the window, two flags of different gyms at once.
insert into public.gym_flags (gym_id, device_id, listed_boards)
select 'gym-091' || n, '00000000-0000-4000-8000-0000000000c5', '[]' from generate_series(1, 4) as n;
do $$
declare r record;
begin
    select * into r from public._test_race('anon',
        $q$select public.flag_gym_setup('gym-0915', '00000000-0000-4000-8000-0000000000c5')$q$,
        $q$select public.flag_gym_setup('gym-0916', '00000000-0000-4000-8000-0000000000c5')$q$);
    assert r.first_answer ->> 'result' = 'sent', 'FAIL: (L5) the fifth flag: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "limit"}'::jsonb,
        'FAIL: (L5) two flags at once both took the device''s last slot: ' || r.second_answer::text;
    assert (select count(*) from public.gym_flags
            where device_id = '00000000-0000-4000-8000-0000000000c5' and created_at > now() - interval '24 hours') = 5,
        'FAIL: (L5) the device has other than 5 flags in the window';
    raise notice 'PASS: (L5) two simultaneous flags cannot both take a device''s last slot';
end $$;

-- (L6) The last slot of the all-devices day: with 199 reports in the window, two devices at once
-- use it once.
update public.gym_reports set created_at = created_at - interval '3 days';
insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied)
select 'gym-0901', gen_random_uuid(), 5, 40, false from generate_series(1, 199);
do $$
declare r record;
begin
    select * into r from public._test_race('anon',
        $q$select public.report_gym_setup('gym-0044', '00000000-0000-4000-8000-0000000000a6', 5, 40)$q$,
        $q$select public.report_gym_setup('gym-0045', '00000000-0000-4000-8000-0000000000b6', 5, 40)$q$);
    assert r.first_answer ->> 'result' = 'applied', 'FAIL: (L6) report 200: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "limit"}'::jsonb,
        'FAIL: (L6) two devices at once both took the day''s last slot: ' || r.second_answer::text;
    assert (select state from public.gyms where id = 'gym-0045') = 'unconfirmed', 'FAIL: (L6) the refused report applied';
    assert (select count(*) from public.gym_reports where created_at > now() - interval '24 hours') = 200,
        'FAIL: (L6) the window holds other than 200 reports';
    raise notice 'PASS: (L6) two simultaneous reports cannot both take the last of the 200 slots';
end $$;

-- (L7) The same for flags: 199 in the window, two devices at once.
update public.gym_flags set created_at = created_at - interval '3 days';
insert into public.gym_flags (gym_id, device_id, listed_boards)
select 'gym-0901', gen_random_uuid(), '[]' from generate_series(1, 199);
do $$
declare r record;
begin
    select * into r from public._test_race('anon',
        $q$select public.flag_gym_setup('gym-0901', '00000000-0000-4000-8000-0000000000a7')$q$,
        $q$select public.flag_gym_setup('gym-0901', '00000000-0000-4000-8000-0000000000b7')$q$);
    assert r.first_answer ->> 'result' = 'sent', 'FAIL: (L7) flag 200: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "limit"}'::jsonb,
        'FAIL: (L7) two devices at once both took the day''s last flag slot: ' || r.second_answer::text;
    assert (select count(*) from public.gym_flags where created_at > now() - interval '24 hours') = 200,
        'FAIL: (L7) the window holds other than 200 flags';
    raise notice 'PASS: (L7) two simultaneous flags cannot both take the last of the 200 slots';
end $$;

-- (L8) The owner confirms a gym while a first report on it is in flight. The report must see the
-- owner's committed board and answer from it. It must not apply over it, and it must not answer
-- from what the gym was when the call began. Signed out, with the owner's board type at another
-- angle: already_known with the owner's list.
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';
do $$
declare r record;
begin
    select * into r from public._test_race('owner',
        $q$update public.gyms set state = 'confirmed',
               boards = '[{"layout_id": 2, "angle": 25, "hold_sets": [2, 3], "state": "confirmed"}]'
           where id = 'gym-0046' returning to_jsonb(state)$q$,
        $q$select public.report_gym_setup('gym-0046', '00000000-0000-4000-8000-0000000000b8', 2, 40)$q$);
    assert r.first_answer = '"confirmed"'::jsonb, 'FAIL: (L8) the owner''s update: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "already_known", "state": "confirmed",
                               "boards": [{"layout_id": 2, "angle": 25, "hold_sets": [2, 3], "state": "confirmed"}]}'::jsonb,
        'FAIL: (L8) a report in flight while the owner confirmed the gym: ' || r.second_answer::text;
    assert (select state = 'confirmed'
                   and boards = '[{"layout_id": 2, "angle": 25, "hold_sets": [2, 3], "state": "confirmed"}]'::jsonb
            from public.gyms where id = 'gym-0046'),
        'FAIL: (L8) the report overwrote the owner''s board';
    assert (select not applied from public.gym_reports where gym_id = 'gym-0046'), 'FAIL: (L8) the report is logged as applied';
    raise notice 'PASS: (L8) a report in flight while the owner confirms the gym waits, then answers already_known with the owner''s list';
end $$;

-- (L8b) The same with a signed-in caller and another board type. What began as a first report is
-- a further board by the time it runs: it is added next to the owner's board, which stands.
do $$
declare r record;
begin
    select * into r from public._test_race('owner',
        $q$update public.gyms set state = 'confirmed',
               boards = '[{"layout_id": 2, "angle": 25, "hold_sets": [2, 3], "state": "confirmed"}]'
           where id = 'gym-0045' returning to_jsonb(state)$q$,
        $q$select public.report_gym_setup('gym-0045', '00000000-0000-4000-8000-0000000000b8', 5, 40)$q$,
        null, '22222222-2222-2222-2222-00000000000b');
    assert r.second_answer = '{"result": "applied", "state": "confirmed",
                               "boards": [{"layout_id": 2, "angle": 25, "hold_sets": [2, 3], "state": "confirmed"},
                                          {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: (L8b) a signed-in report in flight while the owner confirmed the gym with another board: ' || r.second_answer::text;
    assert (select applied and further and user_id = '22222222-2222-2222-2222-00000000000b'
            from public.gym_reports where gym_id = 'gym-0045'),
        'FAIL: (L8b) the report is not logged as a further board with its account';
    raise notice 'PASS: (L8b) a signed-in report in flight while the owner confirms the gym with another board is added next to it, as a further board';
end $$;

-- (L9) The owner closes a gym while a report on it is in flight: unknown_gym, and no log row.
do $$
declare r record;
begin
    select * into r from public._test_race('owner',
        $q$update public.gyms set state = 'closed' where id = 'gym-0047' returning to_jsonb(state)$q$,
        $q$select public.report_gym_setup('gym-0047', '00000000-0000-4000-8000-0000000000b9', 5, 40)$q$);
    assert r.second_answer = '{"result": "unknown_gym"}'::jsonb,
        'FAIL: (L9) a report in flight while the owner closed the gym: ' || r.second_answer::text;
    assert (select state = 'closed' and boards = '[]'::jsonb from public.gyms where id = 'gym-0047'),
        'FAIL: (L9) the report reopened or changed the closed gym';
    assert not exists (select 1 from public.gym_reports where gym_id = 'gym-0047'), 'FAIL: (L9) a log row was written';
    raise notice 'PASS: (L9) a report in flight while the owner closes the gym answers unknown_gym and writes nothing';
end $$;

-- (L10) The owner undoes a reported gym while a flag on it is in flight: the flag finds no setup.
do $$
declare r record;
begin
    select * into r from public._test_race('owner',
        $q$update public.gyms set state = 'unconfirmed', boards = '[]'
           where id = 'gym-0040' returning to_jsonb(state)$q$,
        $q$select public.flag_gym_setup('gym-0040', '00000000-0000-4000-8000-0000000000ba', 3, 40, null, 'wrong board')$q$);
    assert r.second_answer = '{"result": "no_setup"}'::jsonb,
        'FAIL: (L10) a flag in flight while the owner undid the report: ' || r.second_answer::text;
    assert not exists (select 1 from public.gym_flags where gym_id = 'gym-0040'), 'FAIL: (L10) a flag was stored';
    raise notice 'PASS: (L10) a flag in flight while the owner undoes the report answers no_setup and stores nothing';
end $$;

-- (L11) Two signed-in climbers add different board types to one gym at once: both are added, and
-- the list holds both in order, whichever came first. The second one's place is BEFORE the
-- boards that are there, so an append that only ever added at the end would fail here.
update public.gym_reports set created_at = created_at - interval '3 days';
do $$
declare r record;
begin
    select * into r from public._test_race('authenticated',
        $q$select public.report_gym_setup('gym-0958', '00000000-0000-4000-8000-0000000000ab', 6, 40)$q$,
        $q$select public.report_gym_setup('gym-0958', '00000000-0000-4000-8000-0000000000bb', 2, 25)$q$,
        '22222222-2222-2222-2222-00000000000a', '22222222-2222-2222-2222-00000000000b');
    assert r.first_answer = '{"result": "applied", "state": "confirmed",
                              "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"},
                                         {"layout_id": 6, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: (L11) the first further board: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "applied", "state": "confirmed",
                               "boards": [{"layout_id": 2, "angle": 25, "hold_sets": null, "state": "reported"},
                                          {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"},
                                          {"layout_id": 6, "angle": 40, "hold_sets": null, "state": "reported"}]}'::jsonb,
        'FAIL: (L11) the second of two simultaneous further boards of different types: ' || r.second_answer::text;
    assert (select boards from public.gyms where id = 'gym-0958') = (r.second_answer -> 'boards'),
        'FAIL: (L11) the gym does not list both further boards in order';
    assert (select count(*) from public.gym_reports where gym_id = 'gym-0958' and applied and further and user_id is not null) = 2,
        'FAIL: (L11) expected two applied further rows, each with its account';
    raise notice 'PASS: (L11) two simultaneous further boards of different types are both added, in order';
end $$;

-- (L12) Two signed-in climbers add the same board type at once, at different angles: one is
-- added, the other finds the type listed.
update public.gym_reports set created_at = created_at - interval '3 days';
do $$
declare r record;
begin
    select * into r from public._test_race('authenticated',
        $q$select public.report_gym_setup('gym-0959', '00000000-0000-4000-8000-0000000000ac', 4, 40)$q$,
        $q$select public.report_gym_setup('gym-0959', '00000000-0000-4000-8000-0000000000bc', 4, 25)$q$,
        '22222222-2222-2222-2222-00000000000a', '22222222-2222-2222-2222-00000000000b');
    assert r.first_answer ->> 'result' = 'applied', 'FAIL: (L12) the first further board: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "already_known", "state": "confirmed",
                               "boards": [{"layout_id": 4, "angle": 40, "hold_sets": null, "state": "reported"},
                                          {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}'::jsonb,
        'FAIL: (L12) the second of two simultaneous further boards of one type: ' || r.second_answer::text;
    assert (select jsonb_array_length(boards) = 2 from public.gyms where id = 'gym-0959'),
        'FAIL: (L12) the gym lists the board type twice';
    assert (select count(*) from public.gym_reports where gym_id = 'gym-0959' and applied and further) = 1
       and (select count(*) from public.gym_reports where gym_id = 'gym-0959' and not applied and not further) = 1,
        'FAIL: (L12) expected one further row and one unapplied row';
    raise notice 'PASS: (L12) of two simultaneous further boards of one type one is added; the other waits and gets already_known';
end $$;

-- (L13) One account on two devices at once, at two gyms: its one further board of the day is
-- used once.
update public.gym_reports set created_at = created_at - interval '3 days';
do $$
declare r record;
begin
    select * into r from public._test_race('authenticated',
        $q$select public.report_gym_setup('gym-0960', '00000000-0000-4000-8000-0000000000ad', 3, 40)$q$,
        $q$select public.report_gym_setup('gym-0961', '00000000-0000-4000-8000-0000000000bd', 3, 40)$q$,
        '22222222-2222-2222-2222-00000000000a', '22222222-2222-2222-2222-00000000000a');
    assert r.first_answer ->> 'result' = 'applied', 'FAIL: (L13) the account''s further board: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "limit", "state": "confirmed",
                               "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}'::jsonb,
        'FAIL: (L13) one account on two devices at once added two further boards: ' || r.second_answer::text;
    assert (select jsonb_array_length(boards) = 1 from public.gyms where id = 'gym-0961'), 'FAIL: (L13) the refused board was added';
    assert (select count(*) from public.gym_reports
            where user_id = '22222222-2222-2222-2222-00000000000a' and further and created_at > now() - interval '24 hours') = 1,
        'FAIL: (L13) the account has other than one further board in the window';
    raise notice 'PASS: (L13) one account on two devices at once cannot add two further boards';
end $$;

-- (L14) The last of the 20 for all accounts: with 19 further boards in the window, two accounts
-- at once use it once.
update public.gym_reports set created_at = created_at - interval '3 days';
insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied, further)
select 'gym-0901', gen_random_uuid(), 4, 40, true, true from generate_series(1, 19);
do $$
declare r record;
begin
    select * into r from public._test_race('authenticated',
        $q$select public.report_gym_setup('gym-0962', '00000000-0000-4000-8000-0000000000ae', 3, 40)$q$,
        $q$select public.report_gym_setup('gym-0963', '00000000-0000-4000-8000-0000000000be', 3, 40)$q$,
        '22222222-2222-2222-2222-00000000000a', '22222222-2222-2222-2222-00000000000b');
    assert r.first_answer ->> 'result' = 'applied', 'FAIL: (L14) further board 20: ' || r.first_answer::text;
    assert r.second_answer ->> 'result' = 'limit' and r.second_answer ? 'boards',
        'FAIL: (L14) two accounts at once both took the day''s last further board: ' || r.second_answer::text;
    assert (select jsonb_array_length(boards) = 1 from public.gyms where id = 'gym-0963'), 'FAIL: (L14) the refused board was added';
    assert (select count(*) from public.gym_reports where further and created_at > now() - interval '24 hours') = 20,
        'FAIL: (L14) the window holds other than 20 further boards';
    raise notice 'PASS: (L14) two simultaneous further boards cannot both take the last of the 20';
end $$;

-- (L15) The owner adds a board type while a climber's further board of that type waits: the
-- climber's report then finds the type listed, and the owner's write stands as written.
update public.gym_reports set created_at = created_at - interval '3 days';
do $$
declare r record;
begin
    select * into r from public._test_race('owner',
        $q$update public.gyms set
               boards = '[{"layout_id": 4, "angle": 40, "hold_sets": [11], "state": "confirmed"},
                          {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]'
           where id = 'gym-0964' returning to_jsonb(state)$q$,
        $q$select public.report_gym_setup('gym-0964', '00000000-0000-4000-8000-0000000000bf', 4, 25, '{12}')$q$,
        null, '22222222-2222-2222-2222-00000000000b');
    assert r.second_answer = '{"result": "already_known", "state": "confirmed",
                               "boards": [{"layout_id": 4, "angle": 40, "hold_sets": [11], "state": "confirmed"},
                                          {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}'::jsonb,
        'FAIL: (L15) a further board in flight while the owner added that board type: ' || r.second_answer::text;
    assert (select boards from public.gyms where id = 'gym-0964') = (r.second_answer -> 'boards'),
        'FAIL: (L15) the climber''s report changed the owner''s list';
    assert (select not applied and not further from public.gym_reports where gym_id = 'gym-0964'),
        'FAIL: (L15) the report is not logged as unapplied';
    raise notice 'PASS: (L15) a further board in flight while the owner adds that board type answers already_known; the owner''s write stands';
end $$;

-- (L16) The owner closes the gym while a further board waits: unknown_gym, nothing written.
do $$
declare r record;
begin
    select * into r from public._test_race('owner',
        $q$update public.gyms set state = 'closed', boards = '[]' where id = 'gym-0965' returning to_jsonb(state)$q$,
        $q$select public.report_gym_setup('gym-0965', '00000000-0000-4000-8000-0000000000c0', 4, 25)$q$,
        null, '22222222-2222-2222-2222-00000000000b');
    assert r.second_answer = '{"result": "unknown_gym"}'::jsonb,
        'FAIL: (L16) a further board in flight while the owner closed the gym: ' || r.second_answer::text;
    assert (select state = 'closed' and boards = '[]'::jsonb from public.gyms where id = 'gym-0965'),
        'FAIL: (L16) the report reopened or changed the closed gym';
    assert not exists (select 1 from public.gym_reports where gym_id = 'gym-0965'), 'FAIL: (L16) a log row was written';
    raise notice 'PASS: (L16) a further board in flight while the owner closes the gym answers unknown_gym and writes nothing';
end $$;

-- (L17) The owner changes a gym's boards while a flag on it is in flight: the flag's snapshot is
-- the list as it stands when the flag commits, not the one the gym had when the call began.
do $$
declare r record;
begin
    select * into r from public._test_race('owner',
        $q$update public.gyms set
               boards = '[{"layout_id": 3, "angle": 25, "hold_sets": null, "state": "confirmed"},
                          {"layout_id": 5, "angle": 40, "hold_sets": [17, 18], "state": "confirmed"}]'
           where id = 'gym-0966' returning to_jsonb(state)$q$,
        $q$select public.flag_gym_setup('gym-0966', '00000000-0000-4000-8000-0000000000c1', null, null, null, null, 5, 40)$q$);
    assert r.second_answer = '{"result": "sent"}'::jsonb,
        'FAIL: (L17) a flag in flight while the owner changed the gym''s boards: ' || r.second_answer::text;
    assert (select listed_boards = '[{"layout_id": 3, "angle": 25, "hold_sets": null, "state": "confirmed"},
                                     {"layout_id": 5, "angle": 40, "hold_sets": [17, 18], "state": "confirmed"}]'::jsonb
                   and about_layout_id = 5 and about_angle = 40
            from public.gym_flags where gym_id = 'gym-0966'),
        'FAIL: (L17) the flag''s snapshot is not the gym''s list at commit';
    raise notice 'PASS: (L17) a flag in flight while the owner changes the boards stores the list as it is at commit';
end $$;

do $$ begin perform dblink_disconnect('one'); perform dblink_disconnect('two'); end $$;
drop function public._test_race(text, text, text, uuid, uuid);

-- ─────────────────────────────────────────────────────────────────────────────
-- (T) The owner's compare-and-set (KTD10)
-- The owner's scripts change a gym with one UPDATE filtered on its id AND on `updated_at`
-- exactly as they read it, so a write that crossed another one changes no row. They read the
-- value as JSON text and send it back as text, in a filter the API casts to timestamptz. What
-- must hold: the text finds the row again, to the microsecond; it stops finding it after any
-- write, a climber's report included; and it does not depend on the time zone of either session.
-- Each block below is its own transaction, because the trigger stamps `updated_at` with now(),
-- which is the START of the transaction: two writes in one transaction leave the same value.
update public.gym_reports set created_at = created_at - interval '3 days';
do $$
declare v_json text; v_text text;
begin
    -- as the API hands it out (JSON), and as a plain cast to text
    select to_jsonb(g.updated_at) #>> '{}', g.updated_at::text into v_json, v_text
    from public.gyms g where g.id = 'gym-0967';
    assert v_json ~ '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,6})?[+-]\d\d:\d\d$',
        'FAIL: (T) the JSON form of updated_at is not what the scripts are written for: ' || v_json;
    perform set_config('test.cas_json', v_json, false);
    perform set_config('test.cas_text', v_text, false);
    assert (select count(*) from public.gyms g
            where g.id = 'gym-0967' and g.updated_at = current_setting('test.cas_json')::timestamptz) = 1
       and (select count(*) from public.gyms g
            where g.id = 'gym-0967' and g.updated_at = current_setting('test.cas_text')::timestamptz) = 1,
        'FAIL: (T) updated_at read as text does not find its row again';
    raise notice 'PASS: (T) updated_at read as text and sent back as a filter matches its one row';
end $$;

-- Another session time zone, on either side: the token read under one zone matches under another.
do $$
declare v_other text; v_zone text;
begin
    foreach v_zone in array array['Asia/Kolkata', 'America/St_Johns', 'Pacific/Chatham', 'UTC'] loop
        perform set_config('timezone', v_zone, true);
        assert (select count(*) from public.gyms g
                where g.id = 'gym-0967' and g.updated_at = current_setting('test.cas_json')::timestamptz) = 1
           and (select count(*) from public.gyms g
                where g.id = 'gym-0967' and g.updated_at = current_setting('test.cas_text')::timestamptz) = 1,
            'FAIL: (T) a token read under one time zone does not match under ' || v_zone;
        -- and one read under THIS zone names the same instant
        select to_jsonb(g.updated_at) #>> '{}' into v_other from public.gyms g where g.id = 'gym-0967';
        assert v_other::timestamptz = current_setting('test.cas_json')::timestamptz,
            'FAIL: (T) the token read under ' || v_zone || ' is another instant: ' || v_other;
    end loop;
    raise notice 'PASS: (T) the token matches its row under any session time zone';
end $$;

-- A climber's further board on that gym, in its own transaction: the old token finds nothing.
do $$
declare v jsonb;
begin
    v := public._test_report('22222222-2222-2222-2222-00000000000b', 'gym-0967', gen_random_uuid(), 2, 40);
    assert v ->> 'result' = 'applied', 'FAIL: (T) setting up the report: ' || v::text;
end $$;
do $$
declare v_json text;
begin
    assert (select count(*) from public.gyms g
            where g.id = 'gym-0967' and g.updated_at = current_setting('test.cas_json')::timestamptz) = 0
       and (select count(*) from public.gyms g
            where g.id = 'gym-0967' and g.updated_at = current_setting('test.cas_text')::timestamptz) = 0,
        'FAIL: (T) a token read before a climber''s report still matches after it: an owner write would overwrite the report';
    -- the token for the next write is the one the row has now
    select to_jsonb(g.updated_at) #>> '{}' into v_json from public.gyms g where g.id = 'gym-0967';
    perform set_config('test.cas_json', v_json, false);
    raise notice 'PASS: (T) a token read before a report on the gym matches no row after it';
end $$;

-- An owner write that touches nothing but a file-owned field (a push) moves it too …
update public.gyms set name = 'Further 47, renamed' where id = 'gym-0967';
do $$
begin
    assert (select count(*) from public.gyms g
            where g.id = 'gym-0967' and g.updated_at = current_setting('test.cas_json')::timestamptz) = 0,
        'FAIL: (T) a token read before a push still matches after it';
    raise notice 'PASS: (T) a token read before any write to the gym, a push included, matches no row after it';
end $$;

-- … and two writes in ONE transaction leave one value, which is why a script writes a gym once,
-- or takes its next token from the row its write returned (KTD10).
do $$
declare t1 timestamptz; t2 timestamptz;
begin
    update public.gyms set name = 'Further 47, once' where id = 'gym-0967' returning updated_at into t1;
    update public.gyms set name = 'Further 47, twice' where id = 'gym-0967' returning updated_at into t2;
    assert t1 = t2, 'FAIL: (T) two writes in one transaction were expected to leave one updated_at';
    raise notice 'PASS: (T) updated_at is the start of the writing transaction: an equality is the only sound filter';
end $$;

drop function public._test_report(uuid, text, uuid, int, int, int[]);

-- ─────────────────────────────────────────────────────────────────────────────

-- (M) Row level security as the second layer
-- Hand the table privileges back, as a stray GRANT or a dashboard toggle one day might. With no
-- policy on the three private tables and only a SELECT policy on gyms, clients still read and
-- write nothing. This is the last section: it changes grants, and puts them back.
grant select, insert, update, delete on public.gym_reports, public.gym_flags, public.gym_report_settings
    to anon, authenticated;
grant insert, update, delete on public.gyms to anon, authenticated;
do $$
declare r text; v_sql text; n int; v_msg text; n_gyms int; n_reports int; n_flags int;
begin
    select count(*) into n_gyms from public.gyms;
    select count(*) into n_reports from public.gym_reports;
    select count(*) into n_flags from public.gym_flags;
    foreach r in array array['anon', 'authenticated'] loop
        execute format('set local role %I', r);
        assert (select count(*) from public.gym_reports) = 0
           and (select count(*) from public.gym_flags) = 0
           and (select count(*) from public.gym_report_settings) = 0,
            format('FAIL: with the privilege handed back, %s reads a private table', r);
        assert (select count(*) from public.gyms where state = 'closed') = 0,
            format('FAIL: with the privilege handed back, %s reads a closed gym', r);

        foreach v_sql in array array[
            $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
               values ('gym-9002', 'forged', 'sweden', 'umea', 'Forged', 'Sweden', 'Umeå', 1, 1)$q$,
            $q$insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied)
               values ('gym-0001', gen_random_uuid(), 5, 40, true)$q$,
            $q$insert into public.gym_flags (gym_id, device_id, listed_boards)
               values ('gym-0901', gen_random_uuid(), '[]')$q$
        ] loop
            begin
                execute v_sql;
                raise exception 'FAIL: with the privilege handed back, % inserted: %', r, v_sql;
            exception when insufficient_privilege then
                get stacked diagnostics v_msg = message_text;
                assert v_msg like 'new row violates row-level security policy%',
                    'FAIL: unexpected refusal: ' || v_msg;
            end;
        end loop;

        foreach v_sql in array array[
            $q$update public.gyms set name = 'Hacked'$q$,
            $q$delete from public.gyms$q$,
            $q$update public.gym_reports set voided = true$q$,
            $q$delete from public.gym_reports$q$,
            $q$update public.gym_flags set resolved = true$q$,
            $q$delete from public.gym_flags$q$,
            $q$update public.gym_report_settings set reports_open = false, flags_open = false$q$,
            $q$delete from public.gym_report_settings$q$
        ] loop
            execute v_sql;
            get diagnostics n = row_count;
            assert n = 0, format('FAIL: with the privilege handed back, %s changed %s row(s): %s', r, n, v_sql);
        end loop;
        reset role;
    end loop;
    assert (select count(*) from public.gyms) = n_gyms
       and not exists (select 1 from public.gyms where name = 'Hacked')
       and (select count(*) from public.gym_reports) = n_reports
       and (select count(*) from public.gym_flags) = n_flags
       and (select reports_open and flags_open from public.gym_report_settings),
        'FAIL: with the privilege handed back, a client statement changed something';
    raise notice 'PASS: with the table privileges handed back, RLS alone still shows and takes nothing';
end $$;
revoke all on public.gyms, public.gym_reports, public.gym_flags, public.gym_report_settings from anon, authenticated;
grant select on public.gyms to anon, authenticated;

\echo 'ALL 0019 GYM ASSERTIONS PASSED'
