-- Assertions for 0019_gyms.sql. Run after stub_supabase.sql + stub_default_privileges.sql +
-- 0002 + 0019 (see run_rls_test.sh). The runner's post-migration grant block deliberately does
-- NOT name the four gym tables: they are created with Supabase's default grants (the stub), and
-- the migration's own REVOKEs and GRANTs are what these assertions exercise.
--
-- Behaviours under test (plan docs/plans/2026-12-14-002-feat-gym-setup-reports-plan.md, U1):
--   (0)  The harness has Supabase's default privileges in force, so (B) and (C) prove the
--        migration's statements and not an empty starting point.
--   (S)  Table shape, defaults and check constraints are the fixed contract.
--   (A)  anon and authenticated read gyms that are not closed, and no closed gym.
--   (B)  anon and authenticated cannot write gyms, and cannot read or write the two logs or
--        the settings row. Denied by the table privilege, with the row unchanged.
--   (C)  PUBLIC cannot execute either function; anon and authenticated can. The validation
--        helper is not callable by any client role.
--   (D)  A signed-out report on an unconfirmed gym applies. Hold sets are stored sorted and
--        without duplicates. First report wins; the same device cannot report a gym twice;
--        a listed gym never changes; a closed or unknown gym is refused without a log row.
--        Both functions take their arguments by name from a JSON body, as the API sends them.
--   (E)  Invalid input returns "invalid" and writes nothing. The board and angle matrix.
--   (F)  Limits on reports: 5 per device and 200 for all devices per 24 hours. Unapplied and
--        voided rows count. The pause switch. The order of the answers: invalid, paused,
--        already sent, limit, then the gym.
--   (G)  The caller's user id is logged when signed in. Deleting the account keeps the row and
--        drops the link, and a token whose account is gone still reports. A voided row no
--        longer blocks its device.
--   (H)  Flags: stored open with the listed setup, the suggestion and the cleaned note; the gym
--        never changes; no setup, already sent, invalid, unknown gym.
--   (I)  Limits on flags, counted apart from reports. The flag pause switch.
--   (J)  The unique-index path: a row that appears between the check and the write ends as
--        "already_sent", not as an error, and leaves the gym as it was. Any other collision
--        stays an error. Both functions refuse to run above READ COMMITTED.
--   (K)  The service role does the owner's work.
--   (L)  Races, over two real connections: two devices on one gym, one device twice, the last
--        slot under each limit, and the owner changing a gym while a report is in flight.
--   (M)  Row level security is a second layer: with the table privileges handed back, the
--        three private tables still show and take nothing.
-- Every negative case RAISEs if the denied thing was allowed; psql runs with ON_ERROR_STOP,
-- so any raise fails the whole run. A block that needs both the caller's role and the owner's
-- view switches with `set local role` and `reset role` inside the block.
\set ON_ERROR_STOP on

-- Users: U exists; 99999999-… never does (a token that outlived its account).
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
insert into auth.users (id) values (:'U');

-- gym-0001 … gym-0060: unconfirmed, inserted with the required columns only.
insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
select 'gym-' || lpad(n::text, 4, '0'), 'gym-' || n, 'sweden', 'umea', 'Gym ' || n,
       'Sweden', 'Umeå', 63.8258, 20.263
from generate_series(1, 60) as n;

-- One gym of each other state, with every optional column filled in on the first.
insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng,
                         address, website, led, state, layout_id, angle, hold_sets, reported_at)
values
    ('gym-0901', 'confirmed-gym', 'sweden', 'umea', 'Confirmed gym', 'Sweden', 'Umeå', 63.82, 20.26,
     'Storgatan 1', 'https://example.test', true, 'confirmed', 5, 40, null, null),
    ('gym-0902', 'closed-gym', 'sweden', 'umea', 'Closed gym', 'Sweden', 'Umeå', 63.83, 20.27,
     null, null, null, 'closed', null, null, null, null),
    ('gym-0903', 'reported-gym', 'sweden', 'umea', 'Reported gym', 'Sweden', 'Umeå', 63.84, 20.28,
     null, null, false, 'reported', 3, 25, '{5,6}', now() - interval '3 days');

-- gym-0911 … gym-0919: confirmed, for the flag limits.
insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng,
                         state, layout_id, angle)
select 'gym-0' || (910 + n)::text, 'listed-' || n, 'sweden', 'lulea', 'Listed ' || n,
       'Sweden', 'Luleå', 65.58, 22.15, 'confirmed', 2, 40
from generate_series(1, 9) as n;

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
        ('gyms', 'led', 'boolean', false),
        ('gyms', 'state', 'text', true),
        ('gyms', 'layout_id', 'integer', false),
        ('gyms', 'angle', 'integer', false),
        ('gyms', 'hold_sets', 'integer[]', false),
        ('gyms', 'reported_at', 'timestamp with time zone', false),
        ('gyms', 'updated_at', 'timestamp with time zone', true),
        ('gym_reports', 'id', 'bigint', true),
        ('gym_reports', 'gym_id', 'text', true),
        ('gym_reports', 'device_id', 'uuid', true),
        ('gym_reports', 'user_id', 'uuid', false),
        ('gym_reports', 'layout_id', 'integer', true),
        ('gym_reports', 'angle', 'integer', true),
        ('gym_reports', 'hold_sets', 'integer[]', false),
        ('gym_reports', 'applied', 'boolean', true),
        ('gym_reports', 'voided', 'boolean', true),
        ('gym_reports', 'created_at', 'timestamp with time zone', true),
        ('gym_flags', 'id', 'bigint', true),
        ('gym_flags', 'gym_id', 'text', true),
        ('gym_flags', 'device_id', 'uuid', true),
        ('gym_flags', 'user_id', 'uuid', false),
        ('gym_flags', 'listed_layout_id', 'integer', true),
        ('gym_flags', 'listed_angle', 'integer', true),
        ('gym_flags', 'listed_hold_sets', 'integer[]', false),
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
    -- A gym inserted with the required columns only is unconfirmed with no setup.
    select * into g from public.gyms where id = 'gym-0001';
    assert g.state = 'unconfirmed' and g.layout_id is null and g.angle is null and g.hold_sets is null
       and g.address is null and g.website is null and g.led is null and g.reported_at is null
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

-- State and setup checks. Each statement is one broken row and must be refused.
do $$
declare v_sql text;
begin
    foreach v_sql in array array[
        -- a state outside the four
        $q$update public.gyms set state = 'verified' where id = 'gym-0050'$q$,
        -- reported or confirmed without a layout or without an angle
        $q$update public.gyms set state = 'reported' where id = 'gym-0050'$q$,
        $q$update public.gyms set state = 'reported', layout_id = 5 where id = 'gym-0050'$q$,
        $q$update public.gyms set state = 'confirmed', angle = 40 where id = 'gym-0050'$q$,
        $q$update public.gyms set angle = null where id = 'gym-0901'$q$,
        $q$update public.gyms set layout_id = null where id = 'gym-0903'$q$,
        -- unconfirmed or closed with any part of a setup left
        $q$update public.gyms set layout_id = 5 where id = 'gym-0050'$q$,
        $q$update public.gyms set angle = 40 where id = 'gym-0050'$q$,
        $q$update public.gyms set hold_sets = '{17}' where id = 'gym-0050'$q$,
        $q$update public.gyms set state = 'closed' where id = 'gym-0901'$q$,
        $q$update public.gyms set state = 'unconfirmed' where id = 'gym-0903'$q$,
        $q$update public.gyms set state = 'unconfirmed', layout_id = null, angle = null where id = 'gym-0903'$q$,
        $q$update public.gyms set hold_sets = '{17}' where id = 'gym-0902'$q$
    ] loop
        begin
            execute v_sql;
            raise exception 'FAIL: a broken gym row was accepted: %', v_sql;
        exception when check_violation then null;
        end;
    end loop;
    raise notice 'PASS: state is one of four; a listed gym has a layout and an angle; an unlisted gym has no setup at all';
end $$;

-- The moves the owner makes are all allowed by the checks, and updated_at follows each one.
do $$
declare t0 timestamptz; t1 timestamptz;
begin
    select updated_at into t0 from public.gyms where id = 'gym-0051';
    update public.gyms set state = 'confirmed', layout_id = 4, angle = 25, hold_sets = '{11,12}' where id = 'gym-0051';
    select updated_at into t1 from public.gyms where id = 'gym-0051';
    assert t1 > t0, 'FAIL: updated_at did not move on an update';
    update public.gyms set state = 'closed', layout_id = null, angle = null, hold_sets = null where id = 'gym-0051';
    update public.gyms set state = 'unconfirmed' where id = 'gym-0051';
    -- updated_at is the server's: a value a writer sends is replaced.
    update public.gyms set name = 'Gym 51', updated_at = '2001-01-01' where id = 'gym-0051';
    assert (select updated_at from public.gyms where id = 'gym-0051') > '2020-01-01',
        'FAIL: a writer could set updated_at';
    raise notice 'PASS: confirm, close and reopen pass the checks; updated_at is stamped by the server';
end $$;

-- The log's own rules: one live row per gym and device, any number of voided ones; one flag
-- per gym and device; both logs point at a real gym and keep it from being deleted.
do $$
declare d constant uuid := '00000000-0000-4000-8000-00000000f001';
begin
    insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied) values ('gym-0052', d, 5, 40, false);
    begin
        insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied) values ('gym-0052', d, 3, 40, false);
        raise exception 'FAIL: two live reports for one gym and device';
    exception when unique_violation then null;
    end;
    update public.gym_reports set voided = true where gym_id = 'gym-0052' and device_id = d;
    insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied) values ('gym-0052', d, 3, 40, false);
    update public.gym_reports set voided = true where gym_id = 'gym-0052' and device_id = d;
    insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied) values ('gym-0052', d, 2, 40, false);

    insert into public.gym_flags (gym_id, device_id, listed_layout_id, listed_angle) values ('gym-0052', d, 5, 40);
    begin
        insert into public.gym_flags (gym_id, device_id, listed_layout_id, listed_angle) values ('gym-0052', d, 5, 40);
        raise exception 'FAIL: two flags for one gym and device';
    exception when unique_violation then null;
    end;
    update public.gym_flags set resolved = true where gym_id = 'gym-0052' and device_id = d;
    begin
        insert into public.gym_flags (gym_id, device_id, listed_layout_id, listed_angle) values ('gym-0052', d, 5, 40);
        raise exception 'FAIL: a resolved flag let the same device flag the gym again';
    exception when unique_violation then null;
    end;

    begin
        insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied) values ('gym-nope', d, 5, 40, false);
        raise exception 'FAIL: a report for a gym that does not exist';
    exception when foreign_key_violation then null;
    end;
    begin
        insert into public.gym_flags (gym_id, device_id, listed_layout_id, listed_angle) values ('gym-nope', d, 5, 40);
        raise exception 'FAIL: a flag for a gym that does not exist';
    exception when foreign_key_violation then null;
    end;
    begin
        delete from public.gyms where id = 'gym-0052';
        raise exception 'FAIL: a gym with log rows was deleted';
    exception when foreign_key_violation then null;
    end;

    -- Leave no trace: later sections count rows.
    delete from public.gym_reports where gym_id = 'gym-0052';
    delete from public.gym_flags where gym_id = 'gym-0052';
    raise notice 'PASS: one live report and one flag per gym and device; voided reports stack; logs reference a gym and pin it';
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
        perform id, slug, country_slug, city_slug, name, country, city, lat, lng, address, website, led,
                state, layout_id, angle, hold_sets, reported_at, updated_at
        from public.gyms where id = 'gym-0901';
        reset role;
    end loop;
    raise notice 'PASS: anon and authenticated read unconfirmed, reported and confirmed gyms and no closed gym';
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
            $q$update public.gyms set state = 'confirmed', layout_id = 5, angle = 40 where id = 'gym-0001'$q$,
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
            $q$insert into public.gym_flags (gym_id, device_id, listed_layout_id, listed_angle)
               values ('gym-0901', gen_random_uuid(), 5, 40)$q$,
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
       and not exists (select 1 from public.gyms where id = 'gym-9001')
       and (select count(*) from public.gyms) = 72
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
        'public.flag_gym_setup(text, uuid, int, int, int[], text)'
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

    -- The validation helper is for the two functions only.
    assert not has_function_privilege('public', 'public.gym_setup_is_valid(int, int, int[])', 'execute')
       and not has_function_privilege('anon', 'public.gym_setup_is_valid(int, int, int[])', 'execute')
       and not has_function_privilege('authenticated', 'public.gym_setup_is_valid(int, int, int[])', 'execute'),
        'FAIL: a client role can execute the validation helper';

    -- Nothing else of this migration is callable: exactly these three functions exist.
    assert (select count(*) from pg_proc
            where pronamespace = 'public'::regnamespace and proname ~ '^(report_gym|flag_gym|gym_)') = 3,
        'FAIL: unexpected gym functions (an overload would make the API call ambiguous)';
    raise notice 'PASS: PUBLIC cannot execute either function, anon and authenticated can; the helper is private; no overloads';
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

    set local role anon;
    begin
        perform public.gym_setup_is_valid(5, 40, null);
        raise exception 'FAIL: anon executed the validation helper';
    exception when insufficient_privilege then null;
    end;
    reset role;
    assert (select count(*) from public.gym_reports) = 0 and (select count(*) from public.gym_flags) = 0,
        'FAIL: a refused call wrote a row';
    raise notice 'PASS: a role with only PUBLIC''s rights is refused both functions; anon is refused the helper';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (D) Reporting
-- Devices in this section: …0001 and …0002 report gym-0001; …0003 tries the listed, closed and
-- unknown gyms.

-- A signed-out report on an unconfirmed gym applies: the answer carries the gym's new setup,
-- the gym is reported with that layout and angle and a report time, and the log has one row
-- with applied true. Hold sets sent as null stay null (not known).
do $$
declare
    d1 constant uuid := '00000000-0000-4000-8000-000000000001';
    v jsonb; g0 public.gyms; g1 public.gyms; l public.gym_reports; n int;
begin
    select * into g0 from public.gyms where id = 'gym-0001';
    set local role anon;
    v := public.report_gym_setup('gym-0001', d1, 5, 40, null);
    reset role;
    assert v = '{"result": "applied", "state": "reported", "layout_id": 5, "angle": 40, "hold_sets": null}'::jsonb,
        'FAIL: a first report did not answer applied with the setup: ' || v::text;
    select * into g1 from public.gyms where id = 'gym-0001';
    assert g1.state = 'reported' and g1.layout_id = 5 and g1.angle = 40 and g1.hold_sets is null,
        'FAIL: the gym is not reported with the sent layout and angle and null hold sets';
    assert g1.reported_at = now(), 'FAIL: the gym has no report time';
    assert g1.updated_at > g0.updated_at, 'FAIL: the gym''s updated_at did not move';
    assert (g1.id, g1.slug, g1.country_slug, g1.city_slug, g1.name, g1.country, g1.city, g1.lat, g1.lng,
            g1.address, g1.website, g1.led)
           is not distinct from
           (g0.id, g0.slug, g0.country_slug, g0.city_slug, g0.name, g0.country, g0.city, g0.lat, g0.lng,
            g0.address, g0.website, g0.led),
        'FAIL: a report changed a column the gym file owns';
    select count(*) into n from public.gym_reports;
    assert n = 1, 'FAIL: expected one log row, got ' || n;
    select * into l from public.gym_reports;
    assert l.gym_id = 'gym-0001' and l.device_id = d1 and l.user_id is null and l.layout_id = 5
       and l.angle = 40 and l.hold_sets is null and l.applied and not l.voided and l.created_at = now(),
        'FAIL: the log row does not record the applied report';
    raise notice 'PASS: a signed-out report on an unconfirmed gym applies, with null hold sets left null and one applied log row';
end $$;

-- The reported gym is what everyone now reads.
do $$
begin
    set local role anon;
    assert (select state = 'reported' and layout_id = 5 and angle = 40 from public.gyms where id = 'gym-0001'),
        'FAIL: anon does not read the reported setup';
    reset role;
    raise notice 'PASS: the reported setup is in the public read at once';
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
    assert v = '{"result": "applied", "state": "reported", "layout_id": 5, "angle": 25, "hold_sets": [17, 18]}'::jsonb,
        'FAIL: hold sets [18,17,17] did not come back as [17,18]: ' || v::text;
    assert (select hold_sets from public.gyms where id = 'gym-0002') = array[17, 18],
        'FAIL: the gym''s hold sets are not stored sorted and without duplicates';
    assert (select hold_sets from public.gym_reports where gym_id = 'gym-0002') = array[17, 18],
        'FAIL: the log''s hold sets are not stored sorted and without duplicates';

    set local role anon;
    v := public.report_gym_setup('gym-0004', d1, 7, 40, '{}');
    reset role;
    assert v = '{"result": "applied", "state": "reported", "layout_id": 7, "angle": 40, "hold_sets": null}'::jsonb,
        'FAIL: an empty hold-set list was not taken as not known: ' || v::text;
    assert (select hold_sets is null from public.gyms where id = 'gym-0004')
       and (select hold_sets is null from public.gym_reports where gym_id = 'gym-0004'),
        'FAIL: an empty hold-set list was stored as a list';
    raise notice 'PASS: hold sets are stored sorted and de-duplicated; an empty list is stored as not known';
end $$;

-- A second device with a different setup: "already_known" with the FIRST setup, the gym
-- unchanged, and a second log row with applied false that keeps what the second device sent.
do $$
declare
    d1 constant uuid := '00000000-0000-4000-8000-000000000001';
    d2 constant uuid := '00000000-0000-4000-8000-000000000002';
    v jsonb; g0 public.gyms; g1 public.gyms; l public.gym_reports; n int;
begin
    select * into g0 from public.gyms where id = 'gym-0001';
    set local role anon;
    v := public.report_gym_setup('gym-0001', d2, 3, 25, array[6, 5]);
    reset role;
    assert v = '{"result": "already_known", "state": "reported", "layout_id": 5, "angle": 40, "hold_sets": null}'::jsonb,
        'FAIL: a second device did not get already_known with the first setup: ' || v::text;
    select * into g1 from public.gyms where id = 'gym-0001';
    assert g1 is not distinct from g0, 'FAIL: a second report changed the gym (first report must win)';
    select count(*) into n from public.gym_reports where gym_id = 'gym-0001';
    assert n = 2, 'FAIL: expected two log rows for the gym, got ' || n;
    select * into l from public.gym_reports where gym_id = 'gym-0001' and device_id = d2;
    assert not l.applied and not l.voided and l.layout_id = 3 and l.angle = 25 and l.hold_sets = array[5, 6],
        'FAIL: the losing report is not logged as unapplied with what it sent';
    assert (select applied from public.gym_reports where gym_id = 'gym-0001' and device_id = d1),
        'FAIL: the first report''s log row lost its applied mark';
    raise notice 'PASS: a second device gets already_known with the first setup; the gym is unchanged; its row is logged unapplied';
end $$;

-- The same device reporting the same gym again, whatever it sends: "already_sent", no row.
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
    v := public.report_gym_setup('gym-0001', d1, 2, 25, array[2]);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: the same device with another setup: ' || v::text;
    v := public.report_gym_setup('gym-0001', d2, 5, 40, null);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: the losing device again: ' || v::text;
    reset role;
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: an already_sent report added a log row';
    assert (select g from public.gyms g where id = 'gym-0001') is not distinct from g0,
        'FAIL: an already_sent report changed the gym';
    raise notice 'PASS: one device reports one gym once: again is already_sent and adds no row';
end $$;

-- A report on a confirmed gym and on a reported gym leaves it unchanged, also when it sends
-- the very setup that is listed.
do $$
declare
    d3 constant uuid := '00000000-0000-4000-8000-000000000003';
    v jsonb; c0 public.gyms; r0 public.gyms; n0 int;
begin
    select * into c0 from public.gyms where id = 'gym-0901';
    select * into r0 from public.gyms where id = 'gym-0903';
    select count(*) into n0 from public.gym_reports;
    set local role anon;
    v := public.report_gym_setup('gym-0901', d3, 2, 40, array[2, 3]);
    assert v = '{"result": "already_known", "state": "confirmed", "layout_id": 5, "angle": 40, "hold_sets": null}'::jsonb,
        'FAIL: a report on a confirmed gym: ' || v::text;
    v := public.report_gym_setup('gym-0903', d3, 3, 25, array[5, 6]);
    assert v = '{"result": "already_known", "state": "reported", "layout_id": 3, "angle": 25, "hold_sets": [5, 6]}'::jsonb,
        'FAIL: a report on a reported gym: ' || v::text;
    reset role;
    assert (select g from public.gyms g where id = 'gym-0901') is not distinct from c0,
        'FAIL: a report changed a confirmed gym';
    assert (select g from public.gyms g where id = 'gym-0903') is not distinct from r0,
        'FAIL: a report changed a reported gym';
    assert (select count(*) from public.gym_reports where device_id = d3 and not applied) = 2
       and (select count(*) from public.gym_reports) = n0 + 2,
        'FAIL: reports on listed gyms are not logged as two unapplied rows';
    raise notice 'PASS: a report never changes a confirmed or a reported gym; it is logged unapplied';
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
    assert v = '{"result": "applied", "state": "reported", "layout_id": 3, "angle": 25, "hold_sets": [5, 7]}'::jsonb,
        'FAIL: a report from a JSON body: ' || v::text;

    select public.report_gym_setup(p_gym_id := b.p_gym_id, p_device_id := b.p_device_id,
               p_layout_id := b.p_layout_id, p_angle := b.p_angle, p_hold_sets := b.p_hold_sets)
    into v
    from json_to_record('{"p_gym_id": "gym-0007", "p_device_id": "00000000-0000-4000-8000-000000000005",
                          "p_layout_id": 6, "p_angle": 40, "p_hold_sets": null}')
         as b(p_gym_id text, p_device_id uuid, p_layout_id int, p_angle int, p_hold_sets int[]);
    assert v = '{"result": "applied", "state": "reported", "layout_id": 6, "angle": 40, "hold_sets": null}'::jsonb,
        'FAIL: a report with JSON null hold sets: ' || v::text;

    v := public.report_gym_setup(p_angle := 40, p_layout_id := 2, p_device_id := d, p_gym_id := 'gym-0008');
    assert v = '{"result": "applied", "state": "reported", "layout_id": 2, "angle": 40, "hold_sets": null}'::jsonb,
        'FAIL: a report with the hold sets left out: ' || v::text;

    v := public.flag_gym_setup(p_gym_id := 'gym-0006', p_device_id := d);
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag with every optional argument left out: ' || v::text;
    v := public.flag_gym_setup(p_note := 'only a note', p_device_id := d, p_gym_id := 'gym-0007');
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag with only a note: ' || v::text;
    select public.flag_gym_setup(p_gym_id := b.p_gym_id, p_device_id := b.p_device_id, p_layout_id := b.p_layout_id,
               p_angle := b.p_angle, p_hold_sets := b.p_hold_sets, p_note := b.p_note)
    into v
    from json_to_record('{"p_gym_id": "gym-0008", "p_device_id": "00000000-0000-4000-8000-000000000005",
                          "p_layout_id": null, "p_angle": null, "p_hold_sets": null, "p_note": null}')
         as b(p_gym_id text, p_device_id uuid, p_layout_id int, p_angle int, p_hold_sets int[], p_note text);
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag with every optional argument JSON null: ' || v::text;
    reset role;
    assert (select note from public.gym_flags where gym_id = 'gym-0007' and device_id = d) = 'only a note'
       and (select count(*) from public.gym_flags where device_id = d and suggested_layout_id is null
                                                    and suggested_angle is null and suggested_hold_sets is null) = 3,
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
-- Minis and offer 40 only. Tried on a confirmed gym with a fresh device each time, so an
-- accepted call answers already_known and changes nothing.
do $$
declare
    v_layout int; v_angle int; v jsonb; v_want text; n0 int; n_ok int := 0;
begin
    select count(*) into n0 from public.gym_reports;
    set local role anon;
    for v_layout in -1 .. 10 loop
        foreach v_angle in array array[-40, 0, 20, 24, 25, 26, 30, 39, 40, 41, 45, 70] loop
            v := public.report_gym_setup('gym-0901', gen_random_uuid(), v_layout, v_angle);
            v_want := case
                when v_layout in (2, 3, 4, 5) and v_angle in (40, 25) then 'already_known'
                when v_layout in (6, 7) and v_angle = 40 then 'already_known'
                else 'invalid'
            end;
            assert v ->> 'result' = v_want,
                format('FAIL: layout %s at %s answered %s, expected %s', v_layout, v_angle, v ->> 'result', v_want);
            if v_want <> 'invalid' then n_ok := n_ok + 1; end if;
        end loop;
    end loop;
    reset role;
    assert n_ok = 10, 'FAIL: expected exactly 10 supported board and angle pairs, got ' || n_ok;
    assert (select count(*) from public.gym_reports) = n0 + 10, 'FAIL: the matrix logged something other than its 10 valid calls';
    raise notice 'PASS: exactly the 10 board and angle pairs of the app are accepted (2-5 at 40 and 25, 6-7 at 40)';
end $$;

-- Twelve hold sets, and the ids 1 and 99, are within the limits.
do $$
declare v jsonb;
begin
    set local role anon;
    v := public.report_gym_setup('gym-0005', gen_random_uuid(), 5, 40, array[99, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 1]);
    reset role;
    assert v = '{"result": "applied", "state": "reported", "layout_id": 5, "angle": 40,
                 "hold_sets": [1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 99]}'::jsonb,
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
    for i in 10 .. 14 loop   -- all reported by now: every one of these is already_known
        v := public.report_gym_setup('gym-00' || i, d, 2, 25);
        assert v ->> 'result' = 'already_known', format('FAIL: expected already_known on gym-00%s: %s', i, v);
    end loop;
    v := public.report_gym_setup('gym-0016', d, 2, 25);
    reset role;
    assert v = '{"result": "limit"}'::jsonb, 'FAIL: five unapplied reports did not use up the device''s limit: ' || v::text;

    update public.gym_reports set voided = true where device_id = d;
    set local role anon;
    v := public.report_gym_setup('gym-0016', d, 2, 25);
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

-- A token outlives its account by up to an hour. A report or a flag sent with such a token is
-- taken, without a user id, instead of failing on the reference to auth.users.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000022';
    v jsonb;
begin
    set local role authenticated;
    perform set_config('test.uid', '99999999-9999-9999-9999-999999999999', true);
    v := public.report_gym_setup('gym-0026', d, 2, 40);
    assert v = '{"result": "applied", "state": "reported", "layout_id": 2, "angle": 40, "hold_sets": null}'::jsonb,
        'FAIL: a report with a token whose account is gone: ' || v::text;
    v := public.report_gym_setup('gym-0901', d, 2, 40);
    assert v ->> 'result' = 'already_known', 'FAIL: an unapplied report with such a token: ' || v::text;
    v := public.flag_gym_setup('gym-0901', d, 2, 40, null, 'my account is gone');
    assert v = '{"result": "sent"}'::jsonb, 'FAIL: a flag with a token whose account is gone: ' || v::text;
    reset role;
    perform set_config('test.uid', '', true);
    assert (select count(*) from public.gym_reports where device_id = d and user_id is null) = 2
       and (select count(*) from public.gym_flags where device_id = d and user_id is null) = 1,
        'FAIL: the rows were not kept with a null user id';
    assert (select state = 'reported' and layout_id = 2 and reported_at is not null from public.gyms where id = 'gym-0026'),
        'FAIL: the report did not apply';
    raise notice 'PASS: a token whose account no longer exists still reports and flags, logged without a user id';
end $$;

-- The owner undoes a report: the gym returns to unconfirmed and its log rows are voided. A
-- voided row no longer blocks its device, so the same device can report the gym again.
do $$
declare
    d constant uuid := '00000000-0000-4000-8000-000000000023';
    v jsonb;
begin
    set local role anon;
    v := public.report_gym_setup('gym-0027', d, 5, 40);
    assert v ->> 'result' = 'applied', 'FAIL: setup for the undo case: ' || v::text;
    v := public.report_gym_setup('gym-0027', d, 5, 25);
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: setup for the undo case: ' || v::text;
    reset role;

    -- what `gym_admin.py undo` does, as the service-role equivalent
    update public.gyms set state = 'unconfirmed', layout_id = null, angle = null, hold_sets = null, reported_at = null
        where id = 'gym-0027';
    update public.gym_reports set voided = true where gym_id = 'gym-0027';

    set local role anon;
    v := public.report_gym_setup('gym-0027', d, 5, 25, array[18, 17]);
    reset role;
    assert v = '{"result": "applied", "state": "reported", "layout_id": 5, "angle": 25, "hold_sets": [17, 18]}'::jsonb,
        'FAIL: after the undo the same device could not report the gym again: ' || v::text;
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
    update public.gyms set state = 'closed', layout_id = null, angle = null, hold_sets = null where id = 'gym-0049';
    select count(*) into n0 from public.gym_reports;

    set local role anon;
    assert public.report_gym_setup('gym-0049', d, 5, 40) = '{"result": "already_sent"}'::jsonb,
        'FAIL: the reporting device, after the gym was closed, should still get already_sent';
    assert public.report_gym_setup('gym-0049', gen_random_uuid(), 5, 40) = '{"result": "unknown_gym"}'::jsonb,
        'FAIL: another device, after the gym was closed, should get unknown_gym';
    reset role;
    assert (select count(*) from public.gym_reports) = n0
       and (select state = 'closed' and layout_id is null from public.gyms where id = 'gym-0049'),
        'FAIL: a report on a gym closed later wrote something';
    raise notice 'PASS: already_sent comes before the gym is looked at, also for a gym closed since';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (H) Flagging
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';

-- A flag on a reported gym is stored open with the setup listed at that moment, the suggested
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
    assert f.listed_layout_id = 3 and f.listed_angle = 25 and f.listed_hold_sets = array[5, 6],
        'FAIL: the flag does not record the setup that was listed';
    assert f.suggested_layout_id = 4 and f.suggested_angle = 40 and f.suggested_hold_sets = array[11, 13],
        'FAIL: the flag does not record the suggested setup, hold sets sorted and de-duplicated';
    assert f.note = 'Moved to the Masters 2017 last spring.', 'FAIL: the note was not stored as sent';
    assert not f.resolved and f.user_id is null and f.created_at = now(), 'FAIL: the flag is not stored open and anonymous';
    assert (select g from public.gyms g where id = 'gym-0903') is not distinct from g0, 'FAIL: a flag changed the gym';
    assert (select count(*) from public.gym_reports) = r0, 'FAIL: a flag wrote to the report log';
    raise notice 'PASS: a flag is stored open with the listed setup, the suggestion and the note, and changes nothing anyone sees';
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
    assert f.listed_layout_id = 5 and f.listed_angle = 40 and f.listed_hold_sets is null
       and f.suggested_layout_id is null and f.suggested_angle is null and f.suggested_hold_sets is null
       and f.note is null and not f.resolved,
        'FAIL: a bare flag is not stored with the listed setup and nothing else';
    assert (select g from public.gyms g where id = 'gym-0901') is not distinct from g0, 'FAIL: a flag changed the gym';
    raise notice 'PASS: a flag needs no suggestion and no note';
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

    -- characters that turn the text around when it is shown are dropped too; letters with
    -- accents, emoji and a zero-width joiner inside one are not
    set local role anon;
    v := public.flag_gym_setup('gym-0903', d5, null, null, null,
        'Umeå' || chr(8238) || ' klätterhall ' || chr(8294) || chr(8297) || chr(128104) || chr(8205) || chr(128105) || chr(8232) || 'ok');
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
    raise notice 'PASS: a flag''s suggestion follows the report''s rule; half a suggestion and hold sets without a board are invalid; closed and unknown gyms are unknown_gym';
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
-- The "already sent" check and the write are two statements. A live row for the same gym and
-- device can only appear between them from outside the two functions (the owner un-voiding a
-- row by hand), so it is injected here with a test-only trigger. The function must answer
-- "already_sent", not raise, and a report must leave the gym exactly as it was.
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';

create function public._test_inject_report() returns trigger language plpgsql as $f$
begin
    insert into public.gym_reports (gym_id, device_id, layout_id, angle, applied)
    values (current_setting('test.inject_gym'), '00000000-0000-4000-8000-000000000050', 2, 40, false);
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
    set local role anon;
    v := public.report_gym_setup('gym-0038', d, 5, 40, array[17]);
    reset role;
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: a collision on the unique index (unconfirmed gym): ' || v::text;
    assert (select g from public.gyms g where id = 'gym-0038') is not distinct from g0,
        'FAIL: the gym kept a setup whose log row was never written';
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: a row was left behind';

    -- on a listed gym: nothing to undo, the same answer
    perform set_config('test.inject_gym', 'gym-0901', true);
    set local role anon;
    v := public.report_gym_setup('gym-0901', d, 5, 40);
    reset role;
    assert v = '{"result": "already_sent"}'::jsonb, 'FAIL: a collision on the unique index (listed gym): ' || v::text;
    assert (select count(*) from public.gym_reports) = n0, 'FAIL: a row was left behind';
    raise notice 'PASS: a report that collides on the unique index answers already_sent and leaves the gym as it was';
end $$;
drop trigger zz_test_inject_report on public.gyms;
drop function public._test_inject_report();

create function public._test_inject_flag() returns trigger language plpgsql as $f$
begin
    if pg_trigger_depth() = 1 then
        insert into public.gym_flags (gym_id, device_id, listed_layout_id, listed_angle)
        values ('gym-0901', '00000000-0000-4000-8000-000000000051', 5, 40);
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
    raise notice 'PASS: a unique violation that is not the gym-and-device one stays an error and leaves nothing behind';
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

    -- sets, promotes, undoes, closes and reopens (gym_admin.py)
    update public.gyms set state = 'confirmed', layout_id = 3, angle = 40, hold_sets = '{5,6}' where id = 'gym-9500';
    update public.gyms set state = 'confirmed' where id = 'gym-0903';
    update public.gyms set state = 'reported' where id = 'gym-0903';
    update public.gyms set state = 'closed', layout_id = null, angle = null, hold_sets = null where id = 'gym-9500';
    update public.gyms set state = 'unconfirmed' where id = 'gym-9500';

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
-- plain local ones. TWO is always `anon`; ONE is `anon` or, for the last three, the owner.
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';

create extension if not exists dblink;

-- _test_race(first role, first statement, second statement): runs the first statement on ONE
-- inside a transaction and leaves it open, sends the second on TWO, waits until TWO is queued
-- behind a lock (and fails if it never is: a call that does not wait was not serialized), commits
-- ONE and hands back both answers. Each statement returns one jsonb value.
create function public._test_race(p_first_role text, p_first text, p_second text,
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
        perform dblink_exec('two', 'set role anon');
    end if;
    perform dblink_exec('one', case p_first_role when 'owner' then 'reset role' else format('set role %I', p_first_role) end);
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

-- (L1) Two devices report the same unconfirmed gym at once: exactly one applies.
do $$
declare r record;
begin
    select * into r from public._test_race('anon',
        $q$select public.report_gym_setup('gym-0040', '00000000-0000-4000-8000-0000000000a1', 5, 40)$q$,
        $q$select public.report_gym_setup('gym-0040', '00000000-0000-4000-8000-0000000000b1', 3, 25)$q$);
    assert r.first_answer ->> 'result' = 'applied', 'FAIL: (L1) the first report: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "already_known", "state": "reported", "layout_id": 5, "angle": 40, "hold_sets": null}'::jsonb,
        'FAIL: (L1) the second of two simultaneous reports: ' || r.second_answer::text;
    assert (select layout_id = 5 and angle = 40 from public.gyms where id = 'gym-0040'),
        'FAIL: (L1) the gym does not have the first report''s setup';
    assert (select count(*) from public.gym_reports where gym_id = 'gym-0040' and applied) = 1
       and (select count(*) from public.gym_reports where gym_id = 'gym-0040' and not applied) = 1,
        'FAIL: (L1) expected one applied and one unapplied log row';
    raise notice 'PASS: (L1) of two simultaneous reports on one gym exactly one applies; the other waits and gets already_known';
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
insert into public.gym_flags (gym_id, device_id, listed_layout_id, listed_angle)
select 'gym-091' || n, '00000000-0000-4000-8000-0000000000c5', 2, 40 from generate_series(1, 4) as n;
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
insert into public.gym_flags (gym_id, device_id, listed_layout_id, listed_angle)
select 'gym-0901', gen_random_uuid(), 5, 40 from generate_series(1, 199);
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

-- (L8) The owner confirms a gym while a report on it is in flight. The report must see the
-- owner's committed setup and answer already_known with it. It must not apply over it, and it
-- must not answer from what the gym was when the call began.
update public.gym_reports set created_at = created_at - interval '3 days';
update public.gym_flags   set created_at = created_at - interval '3 days';
do $$
declare r record;
begin
    select * into r from public._test_race('owner',
        $q$update public.gyms set state = 'confirmed', layout_id = 2, angle = 25, hold_sets = '{2,3}'
           where id = 'gym-0046' returning to_jsonb(state)$q$,
        $q$select public.report_gym_setup('gym-0046', '00000000-0000-4000-8000-0000000000b8', 5, 40)$q$);
    assert r.first_answer = '"confirmed"'::jsonb, 'FAIL: (L8) the owner''s update: ' || r.first_answer::text;
    assert r.second_answer = '{"result": "already_known", "state": "confirmed", "layout_id": 2, "angle": 25, "hold_sets": [2, 3]}'::jsonb,
        'FAIL: (L8) a report in flight while the owner confirmed the gym: ' || r.second_answer::text;
    assert (select state = 'confirmed' and layout_id = 2 and angle = 25 and hold_sets = array[2, 3] and reported_at is null
            from public.gyms where id = 'gym-0046'),
        'FAIL: (L8) the report overwrote the owner''s setup';
    assert (select not applied from public.gym_reports where gym_id = 'gym-0046'), 'FAIL: (L8) the report is logged as applied';
    raise notice 'PASS: (L8) a report in flight while the owner confirms the gym waits, then answers already_known with the owner''s setup';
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
    assert (select state = 'closed' and layout_id is null from public.gyms where id = 'gym-0047'),
        'FAIL: (L9) the report reopened or changed the closed gym';
    assert not exists (select 1 from public.gym_reports where gym_id = 'gym-0047'), 'FAIL: (L9) a log row was written';
    raise notice 'PASS: (L9) a report in flight while the owner closes the gym answers unknown_gym and writes nothing';
end $$;

-- (L10) The owner undoes a reported gym while a flag on it is in flight: the flag finds no setup.
do $$
declare r record;
begin
    select * into r from public._test_race('owner',
        $q$update public.gyms set state = 'unconfirmed', layout_id = null, angle = null, hold_sets = null, reported_at = null
           where id = 'gym-0040' returning to_jsonb(state)$q$,
        $q$select public.flag_gym_setup('gym-0040', '00000000-0000-4000-8000-0000000000ba', 3, 40, null, 'wrong board')$q$);
    assert r.second_answer = '{"result": "no_setup"}'::jsonb,
        'FAIL: (L10) a flag in flight while the owner undid the report: ' || r.second_answer::text;
    assert not exists (select 1 from public.gym_flags where gym_id = 'gym-0040'), 'FAIL: (L10) a flag was stored';
    raise notice 'PASS: (L10) a flag in flight while the owner undoes the report answers no_setup and stores nothing';
end $$;

do $$ begin perform dblink_disconnect('one'); perform dblink_disconnect('two'); end $$;
drop function public._test_race(text, text, text);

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
            $q$insert into public.gym_flags (gym_id, device_id, listed_layout_id, listed_angle)
               values ('gym-0901', gen_random_uuid(), 5, 40)$q$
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
