-- Assertions for 0020_gyms_identity.sql: the table refuses what the gym file's checks used to
-- refuse, ids and slugs never change, and no gym is ever deleted
-- (docs/plans/2026-12-17-002-feat-gym-directory-site-release-plan.md, U2, KTD6).
--
-- Chain (run_rls_test.sh): stub_default_privileges → 0002 → 0019 → 0020 → 0020. The migration
-- is applied twice, so everything below runs on what two applications leave.
--
-- Writes are made as `service_role`, the owner's scripts' role, unless a block says otherwise:
-- it bypasses row level security, so only a check or a trigger can stop it. `postgres` (the
-- table owner and a superuser here) is tried where the plan names the table owner.

-- ─────────────────────────────────────────────────────────────────────────────
-- Fixtures: gyms in the shape the production rows have (gym-0089 is a real seeded gym).
insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng,
                         address, website, instagram, led, state, boards)
values
    ('gym-0089', 'the-kfum-board', 'sweden', 'umea', 'KFUM', 'Sweden', 'Umeå', 63.8281098, 20.2709391,
     'Järnvägsallén 20, 903 28 Umeå', 'https://umea.kfum.se', 'kfumumea', true, 'confirmed',
     '[{"layout_id": 4, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
    ('gym-0100', 'plain-gym', 'sweden', 'umea', 'Plain gym', 'Sweden', 'Umeå', 63.82, 20.26,
     null, null, null, null, 'unconfirmed', '[]'),
    ('gym-0101', 'to-close', 'sweden', 'umea', 'To close', 'Sweden', 'Umeå', 63.83, 20.27,
     null, 'http://example.test/', null, null, 'unconfirmed', '[]');

-- ─────────────────────────────────────────────────────────────────────────────
-- (A) What the migration put on the table, exactly once after two applications.
do $$
begin
    assert (select array_agg(conname::text order by conname) from pg_constraint
            where conrelid = 'public.gyms'::regclass and contype = 'c')
           = array['gyms_address_valid', 'gyms_boards_valid', 'gyms_id_valid', 'gyms_instagram_valid',
                   'gyms_names_valid', 'gyms_pin_valid', 'gyms_slugs_valid', 'gyms_state_fits_boards',
                   'gyms_website_valid'],
        'FAIL: the check constraints on gyms are not 0019''s three plus 0020''s six, once each';
    assert (select count(*) from pg_constraint
            where conrelid = 'public.gyms'::regclass and contype = 'u'
              and conname = 'gyms_address_path_key'
              and pg_get_constraintdef(oid) = 'UNIQUE (country_slug, city_slug, slug)') = 1,
        'FAIL: gyms has no single unique constraint on (country_slug, city_slug, slug)';
    assert (select array_agg(tgname::text order by tgname) from pg_trigger
            where tgrelid = 'public.gyms'::regclass and not tgisinternal)
           = array['gyms_keep_identity', 'gyms_refuse_delete', 'gyms_refuse_truncate', 'gyms_set_updated_at'],
        'FAIL: the triggers on gyms are not exactly keep_identity, refuse_delete, refuse_truncate and set_updated_at';
    -- The two trigger functions are nobody's to call (a trigger function cannot be called
    -- directly anyway; the grants are reset like every other function of the schema).
    assert not has_function_privilege('anon', 'public.gyms_keep_identity()', 'execute')
       and not has_function_privilege('authenticated', 'public.gyms_keep_identity()', 'execute')
       and not has_function_privilege('anon', 'public.gyms_refuse_delete()', 'execute')
       and not has_function_privilege('authenticated', 'public.gyms_refuse_delete()', 'execute'),
        'FAIL: a client role may execute one of 0020''s trigger functions';
    assert (select count(*) from pg_proc p
            where p.oid in ('public.gyms_keep_identity()'::regprocedure, 'public.gyms_refuse_delete()'::regprocedure)
              and p.proconfig = array['search_path=""'] and not p.prosecdef) = 2,
        'FAIL: a trigger function of 0020 is SECURITY DEFINER or has no empty search_path';
    -- The table's privileges are 0019's, untouched.
    assert has_table_privilege('anon', 'public.gyms', 'select')
       and not has_table_privilege('anon', 'public.gyms', 'insert, update, delete, truncate')
       and not has_table_privilege('authenticated', 'public.gyms', 'insert, update, delete, truncate')
       and has_table_privilege('service_role', 'public.gyms', 'select, insert, update, delete'),
        'FAIL: 0020 changed who may read or write gyms';
    assert obj_description('public.gyms'::regclass, 'pg_class') not like '%gyms.json%',
        'FAIL: the table comment still names gyms.json';
    raise notice 'PASS: six checks, one unique address path and three triggers, once each; privileges as 0019 left them';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (B) A real gym's shape, and the edges of the rules, are accepted.
do $$
begin
    set local role service_role;
    insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng,
                             address, website, instagram, led, state, boards)
    values ('gym-0683', 'boulderbar-wien', 'austria', 'vienna', 'Boulderbar', 'Austria', 'Vienna',
            48.2081743, 16.3738189, 'Hauptstraße 1', 'https://boulderbar.net/wien?x=1', 'boulderbar',
            false, 'reported', '[{"layout_id": 5, "angle": 40, "hold_sets": [17, 18], "state": "reported"}]');
    -- five-digit ids, one-letter slugs, slugs with digits and single hyphens
    insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
    values ('gym-10000', 'a', 'x1', 'new-york-2', 'A', 'United States', 'New York', 40.7, -74.0);
    -- the corners of the map, and a pin on the equator or the prime meridian alone
    insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
    values ('gym-0700', 'north', 'edge', 'edge', 'North', 'Edge', 'Edge', 90, 180),
           ('gym-0701', 'south', 'edge', 'edge', 'South', 'Edge', 'Edge', -90, -180),
           ('gym-0702', 'equator', 'edge', 'edge', 'Equator', 'Edge', 'Edge', 0, 9.5),
           ('gym-0703', 'meridian', 'edge', 'edge', 'Meridian', 'Edge', 'Edge', 51.5, 0);
    -- the same gym slug in another city, and in another country
    insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
    values ('gym-0704', 'plain-gym', 'sweden', 'lulea', 'Plain gym', 'Sweden', 'Luleå', 65.58, 22.15),
           ('gym-0705', 'plain-gym', 'norway', 'umea', 'Plain gym', 'Norway', 'Umeå', 60.0, 10.0);
    raise notice 'PASS: a real gym''s row, five-digit ids, the map''s corners and a repeated slug elsewhere are accepted';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (C) Each bad value is refused, by the check named for it, on insert and on update.
do $$
declare
    c record;
    v_name text;
begin
    set local role service_role;
    for c in select * from (values
        -- id
        ('gyms_id_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                             values ('gym-12', 'x', 'sweden', 'umea', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        ('gyms_id_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                             values ('gym-abcd', 'x', 'sweden', 'umea', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        ('gyms_id_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                             values ('GYM-0999', 'x', 'sweden', 'umea', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        ('gyms_id_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                             values (E'gym-0999\n', 'x', 'sweden', 'umea', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        ('gyms_id_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                             values ('gym-٠٩٩٩', 'x', 'sweden', 'umea', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        -- slugs, each of the three
        ('gyms_slugs_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                                values ('gym-0999', 'Foo Bar', 'sweden', 'umea', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        ('gyms_slugs_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                                values ('gym-0999', 'foo--bar', 'sweden', 'umea', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        ('gyms_slugs_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                                values ('gym-0999', '-foo', 'sweden', 'umea', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        ('gyms_slugs_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                                values ('gym-0999', 'foo-', 'sweden', 'umea', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        ('gyms_slugs_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                                values ('gym-0999', '', 'sweden', 'umea', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        ('gyms_slugs_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                                values ('gym-0999', 'x', 'sweden', 'umeå', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        ('gyms_slugs_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                                values ('gym-0999', 'x', 'Sweden', 'umea', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        ('gyms_slugs_valid', $q$insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
                                values ('gym-0999', 'x', 'sweden', 'umea/x', 'X', 'Sweden', 'Umeå', 1, 1)$q$),
        -- the pin
        ('gyms_pin_valid', $q$update public.gyms set lat = 91 where id = 'gym-0100'$q$),
        ('gyms_pin_valid', $q$update public.gyms set lat = -90.0000001 where id = 'gym-0100'$q$),
        ('gyms_pin_valid', $q$update public.gyms set lng = -181 where id = 'gym-0100'$q$),
        ('gyms_pin_valid', $q$update public.gyms set lng = 180.5 where id = 'gym-0100'$q$),
        ('gyms_pin_valid', $q$update public.gyms set lat = 0, lng = 0 where id = 'gym-0100'$q$),
        ('gyms_pin_valid', $q$update public.gyms set lat = 'NaN' where id = 'gym-0100'$q$),
        ('gyms_pin_valid', $q$update public.gyms set lng = '-Infinity' where id = 'gym-0100'$q$),
        -- names of the gym and its place
        ('gyms_names_valid', $q$update public.gyms set name = '?' where id = 'gym-0100'$q$),
        ('gyms_names_valid', $q$update public.gyms set name = '' where id = 'gym-0100'$q$),
        ('gyms_names_valid', $q$update public.gyms set name = E' \t\n' where id = 'gym-0100'$q$),
        ('gyms_names_valid', $q$update public.gyms set city = '' where id = 'gym-0100'$q$),
        ('gyms_names_valid', $q$update public.gyms set city = '?' where id = 'gym-0100'$q$),
        ('gyms_names_valid', $q$update public.gyms set country = ' ? ' where id = 'gym-0100'$q$),
        ('gyms_names_valid', $q$update public.gyms set country = '  ' where id = 'gym-0100'$q$),
        -- spaces Python counts but [:space:] misses: a no-break space, an ideographic space
        ('gyms_names_valid', $q$update public.gyms set name = E'\u00a0' where id = 'gym-0100'$q$),
        ('gyms_names_valid', $q$update public.gyms set city = E'\u3000\u2009' where id = 'gym-0100'$q$),
        -- the address: null or text
        ('gyms_address_valid', $q$update public.gyms set address = '' where id = 'gym-0100'$q$),
        ('gyms_address_valid', $q$update public.gyms set address = '   ' where id = 'gym-0100'$q$),
        ('gyms_address_valid', $q$update public.gyms set address = E'\u00a0\u202f' where id = 'gym-0100'$q$),
        -- the website: null or a web link, the site links it as it is
        ('gyms_website_valid', $q$update public.gyms set website = 'www.x.com' where id = 'gym-0100'$q$),
        ('gyms_website_valid', $q$update public.gyms set website = 'javascript:alert(1)' where id = 'gym-0100'$q$),
        ('gyms_website_valid', $q$update public.gyms set website = 'https://' where id = 'gym-0100'$q$),
        ('gyms_website_valid', $q$update public.gyms set website = 'https://a b.com' where id = 'gym-0100'$q$),
        ('gyms_website_valid', $q$update public.gyms set website = E'https://a.com\n' where id = 'gym-0100'$q$),
        ('gyms_website_valid', $q$update public.gyms set website = 'HTTPS://a.com' where id = 'gym-0100'$q$),
        ('gyms_website_valid', $q$update public.gyms set website = 'ftp://a.com' where id = 'gym-0100'$q$),
        ('gyms_website_valid', $q$update public.gyms set website = '' where id = 'gym-0100'$q$),
        ('gyms_website_valid', $q$update public.gyms set website = E'https://a.com\u00a0' where id = 'gym-0100'$q$)
    ) as t(check_name, sql) loop
        begin
            execute c.sql;
            raise exception 'FAIL: a bad gym row was accepted: %', c.sql;
        exception when check_violation then
            get stacked diagnostics v_name = constraint_name;
            assert v_name = c.check_name,
                format('FAIL: %s was refused by %s, expected %s', c.sql, v_name, c.check_name);
        end;
    end loop;
    assert (select lat = 63.82 and lng = 20.26 and name = 'Plain gym' and city = 'Umeå' and country = 'Sweden'
                   and address is null and website is null
            from public.gyms where id = 'gym-0100'),
        'FAIL: a refused update changed gym-0100';
    assert not exists (select 1 from public.gyms where id = 'gym-0999' or id !~ '^gym-'),
        'FAIL: a refused insert left a row';
    raise notice 'PASS: malformed ids, slugs, pins, names, addresses and websites are each refused by their own check';
end $$;

-- (D) Two gyms at one address are refused, on insert and when an insert would collide.
do $$
declare v_name text;
begin
    set local role service_role;
    begin
        insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng)
        values ('gym-0998', 'plain-gym', 'sweden', 'umea', 'Another plain gym', 'Sweden', 'Umeå', 63.9, 20.3);
        raise exception 'FAIL: a second gym at sweden/umea/plain-gym was accepted';
    exception when unique_violation then
        get stacked diagnostics v_name = constraint_name;
        assert v_name = 'gyms_address_path_key',
            format('FAIL: the second gym was refused by %s, expected gyms_address_path_key', v_name);
    end;
    raise notice 'PASS: a second gym at the same country, city and gym slug is refused';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (E) The editable columns change, and updated_at follows. Each statement below is its own
-- transaction (psql autocommit), so now() moves between them.
create temp table e_before as select id, updated_at from public.gyms where id = 'gym-0100';
set role service_role;
update public.gyms set name = 'Plain gym (new hall)', address = 'Storgatan 2', lat = 63.8201234,
                       lng = 20.2612345, website = 'https://plain.test', instagram = 'plaingym', led = true
where id = 'gym-0100';
-- the scripts' compare-and-set writes a whole row back, the frozen columns included: writing
-- the SAME id and slugs is not a change, and must pass
update public.gyms set id = id, slug = slug, country_slug = country_slug, city_slug = city_slug,
                       country = 'Sweden', city = 'Umeå'
where id = 'gym-0100';
-- closing a gym stays the way to retire one
update public.gyms set state = 'closed', boards = '[]' where id = 'gym-0101';
reset role;
do $$
begin
    assert (select g.name = 'Plain gym (new hall)' and g.address = 'Storgatan 2' and g.lat = 63.8201234
                   and g.lng = 20.2612345 and g.website = 'https://plain.test' and g.instagram = 'plaingym'
                   and g.led and g.updated_at > b.updated_at
            from public.gyms g join e_before b using (id)),
        'FAIL: an edit of name, address, pin, website, Instagram or LED did not stick, or updated_at did not move';
    assert (select state = 'closed' from public.gyms where id = 'gym-0101'),
        'FAIL: closing a gym was refused';
    raise notice 'PASS: name, address, pin, website, Instagram and LED change and move updated_at; rewriting the same id and slugs passes; a gym closes';
end $$;
drop table e_before;

-- ─────────────────────────────────────────────────────────────────────────────
-- (F) A gym's id and slugs never change: as the service role, and as the table owner.
do $$
declare
    c record;
    r record;
    v_msg text;
begin
    for r in select * from (values ('service_role'), ('postgres')) as t(role_name) loop
        execute format('set local role %I', r.role_name);
        for c in select * from (values
            ('id',           $q$update public.gyms set id = 'gym-1089' where id = 'gym-0089'$q$),
            ('slug',         $q$update public.gyms set slug = 'kfum' where id = 'gym-0089'$q$),
            ('country_slug', $q$update public.gyms set country_slug = 'sverige' where id = 'gym-0089'$q$),
            ('city_slug',    $q$update public.gyms set city_slug = 'umea-city' where id = 'gym-0089'$q$),
            -- one frozen column among editable ones is still a refusal of the whole row
            ('slug',         $q$update public.gyms set name = 'KFUM Umeå', slug = 'kfum-umea' where id = 'gym-0089'$q$)
        ) as t(col, sql) loop
            begin
                execute c.sql;
                raise exception 'FAIL: as %, a change of % was accepted: %', r.role_name, c.col, c.sql;
            exception when restrict_violation then
                get stacked diagnostics v_msg = message_text;
                assert v_msg like '%' || c.col || '%' and v_msg like '%gym-0089%',
                    format('FAIL: the refusal does not name the column %s and the gym: %s', c.col, v_msg);
            end;
        end loop;
        reset role;
    end loop;
    assert (select id = 'gym-0089' and slug = 'the-kfum-board' and country_slug = 'sweden'
                   and city_slug = 'umea' and name = 'KFUM'
            from public.gyms where id = 'gym-0089'),
        'FAIL: a refused change left a trace on gym-0089';
    raise notice 'PASS: a change of id, slug, country_slug or city_slug is refused, as the service role and as the table owner';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (G) No gym is ever deleted: not one row, not all of them, by nobody.
do $$
declare
    r record;
    v_msg text;
begin
    for r in select * from (values ('service_role'), ('postgres')) as t(role_name) loop
        execute format('set local role %I', r.role_name);
        begin
            delete from public.gyms where id = 'gym-0100';
            raise exception 'FAIL: as %, a gym was deleted', r.role_name;
        exception when restrict_violation then
            get stacked diagnostics v_msg = message_text;
            assert v_msg like '%gym-0100%', 'FAIL: the delete refusal does not name the gym: ' || v_msg;
        end;
        begin
            delete from public.gyms;
            raise exception 'FAIL: as %, every gym was deleted', r.role_name;
        exception when restrict_violation then null;
        end;
        reset role;
    end loop;
    -- TRUNCATE skips row triggers; the statement trigger stops it. Only the owner holds the
    -- privilege here (0019 granted service_role "all", which includes it, so try both).
    for r in select * from (values ('service_role'), ('postgres')) as t(role_name) loop
        execute format('set local role %I', r.role_name);
        begin
            truncate public.gyms cascade;
            raise exception 'FAIL: as %, gyms was truncated', r.role_name;
        exception when restrict_violation then null;
        end;
        reset role;
    end loop;
    assert (select count(*) from public.gyms) = 11, 'FAIL: a gym is gone';
    raise notice 'PASS: delete and truncate are refused, as the service role and as the table owner';
end $$;

-- A client still cannot write at all (0019's privileges), so it never reaches the triggers.
do $$
begin
    set local role anon;
    begin
        delete from public.gyms where id = 'gym-0100';
        raise exception 'FAIL: anon could delete from gyms';
    exception when insufficient_privilege then null;
    end;
    raise notice 'PASS: anon still holds no delete privilege on gyms';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (H) The climber functions still write a gym after 0020: a first report applies, and the
-- report's own update of state and boards passes the identity trigger.
do $$
declare v jsonb;
begin
    set local role anon;
    v := public.report_gym_setup('gym-0704', gen_random_uuid(), 5, 40, array[17, 18]);
    reset role;
    assert v->>'result' = 'applied', 'FAIL: a first report after 0020 answered ' || v::text;
    assert (select state = 'reported'
                   and boards = '[{"layout_id": 5, "angle": 40, "hold_sets": [17, 18], "state": "reported"}]'::jsonb
                   and slug = 'plain-gym' and city_slug = 'lulea'
            from public.gyms where id = 'gym-0704'),
        'FAIL: the report did not land on gym-0704 as expected';
    raise notice 'PASS: report_gym_setup still applies a first board after 0020';
end $$;
