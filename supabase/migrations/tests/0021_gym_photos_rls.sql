-- Assertions for 0021_gym_photos.sql: the list of gym photos and the bucket their files live in
-- (docs/plans/2026-12-21-001-feat-gym-photos-in-database-plan.md, U1, KTD1 to KTD4).
--
-- Chain (run_rls_test.sh): stub_default_privileges → 0002 → 0008 → 0009 → 0019 → 0020 → 0021 →
-- 0021. The migration is applied twice, so everything below runs on what two applications
-- leave. 0008 and 0009 are in the chain for their storage.objects policies and their two
-- per-user cap triggers: the bucket assertions run against the real ones. The runner's
-- post-migration grant block does NOT name gym_photos: the table is created with Supabase's
-- default grants (the stub), and the migration's own REVOKEs and GRANTs are what is tested.
--
-- Behaviours under test:
--   (0)  The harness has Supabase's default privileges in force.
--   (A)  What the migration put in place, exactly once after two applications.
--   (B)  anon and authenticated cannot read or write gym_photos, use its sequence or execute
--        its trigger function.
--   (C)  The service role adds, reads, edits and removes a photo.
--   (D)  Each bad row is refused: an unknown gym, a missing value, a path that is not the
--        gym's own folder and a stored name, a repeated path, a blank description or credit.
--   (E)  A photo's gym and path never change, for the service role and the table owner.
--   (F)  The bucket: public, JPEG only, 3 MB. No client can list, add, change or remove an
--        object in it, and the two older buckets' caps do not count its objects.
--   (G)  A gym with photos still closes and reopens, and is still never deleted.
--   (M)  Row level security is a second layer: with the table privileges handed back, a
--        client still reads and writes nothing.
-- The guard at the top of the migration, and a bucket that was made by hand beforehand, are
-- exercised by run_rls_test.sh on a database of its own.
-- Every negative case RAISEs if the denied thing was allowed; psql runs with ON_ERROR_STOP,
-- so any raise fails the whole run.
\set ON_ERROR_STOP on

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
       and has_table_privilege('authenticated', 'public._default_privilege_probe', 'delete')
       and has_sequence_privilege('anon', 'public._default_privilege_probe_seq', 'usage')
       and has_sequence_privilege('authenticated', 'public._default_privilege_probe_seq', 'usage'),
        'FAIL: no default grants to anon/authenticated in this chain (is stub_default_privileges.sql '
        'first in it?): the migration''s REVOKEs would go untested';
    assert (select count(*) from pg_proc p, aclexplode(p.proacl) a
            where p.oid = 'public._default_privilege_probe_fn()'::regprocedure
              and a.grantee in ('anon'::regrole, 'authenticated'::regrole)) = 2,
        'FAIL: no default function grants to anon/authenticated: the function REVOKE would go untested';
    assert not has_table_privilege('service_role', 'public._default_privilege_probe', 'select')
       and not has_sequence_privilege('service_role', 'public._default_privilege_probe_seq', 'usage'),
        'FAIL: service_role has default grants here: the migration''s GRANTs to it would go untested';
    raise notice 'PASS: the harness grants new public objects to anon/authenticated by default, and nothing to service_role';
end $$;
drop function public._default_privilege_probe_fn();
drop sequence public._default_privilege_probe_seq;
drop table public._default_privilege_probe;

-- ─────────────────────────────────────────────────────────────────────────────
-- Fixtures, as the superuser: three gyms in the shape the production rows have, and one
-- signed-in account for the bucket assertions.
insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng,
                         address, website, instagram, led, state, boards)
values
    ('gym-0089', 'the-kfum-board', 'sweden', 'umea', 'KFUM', 'Sweden', 'Umeå', 63.8281098, 20.2709391,
     'Järnvägsallén 20, 903 28 Umeå', 'https://umea.kfum.se', 'kfumumea', true, 'confirmed',
     '[{"layout_id": 4, "angle": 40, "hold_sets": null, "state": "confirmed"}]'),
    ('gym-0100', 'plain-gym', 'sweden', 'umea', 'Plain gym', 'Sweden', 'Umeå', 63.82, 20.26,
     null, null, null, null, 'unconfirmed', '[]'),
    ('gym-10000', 'five-digits', 'sweden', 'umea', 'Five digits', 'Sweden', 'Umeå', 63.83, 20.27,
     null, null, null, null, 'unconfirmed', '[]');
insert into auth.users (id) values ('11111111-1111-1111-1111-111111111111');

-- ─────────────────────────────────────────────────────────────────────────────
-- (A) What the migration put in place, exactly once after two applications.
do $$
begin
    assert (select array_agg(attname::text || ' ' || format_type(atttypid, atttypmod)
                             || case when attnotnull then ' not null' else '' end order by attnum)
            from pg_attribute
            where attrelid = 'public.gym_photos'::regclass and attnum > 0 and not attisdropped)
           = array['id bigint not null', 'gym_id text not null', 'path text not null',
                   'alt text not null', 'credit text', 'position integer not null',
                   'created_at timestamp with time zone not null'],
        'FAIL: the columns of gym_photos are not id, gym_id, path, alt, credit, position, created_at, '
        'all but credit not null';
    assert (select attidentity = 'a' from pg_attribute
            where attrelid = 'public.gym_photos'::regclass and attname = 'id'),
        'FAIL: gym_photos.id is not a generated-always identity';
    assert (select array_agg(conname::text || ' ' || contype::text order by conname) from pg_constraint
            where conrelid = 'public.gym_photos'::regclass)
           = array['gym_photos_alt_valid c', 'gym_photos_credit_valid c', 'gym_photos_gym_id_fkey f',
                   'gym_photos_path_key u', 'gym_photos_path_valid c', 'gym_photos_pkey p'],
        'FAIL: the constraints on gym_photos are not the primary key, the gym reference, the unique '
        'path and the three checks, once each';
    -- No ON DELETE action: a gym with photos cannot be deleted by a cascade from here.
    assert (select confdeltype = 'a' and confupdtype = 'a' and confrelid = 'public.gyms'::regclass
            from pg_constraint where conname = 'gym_photos_gym_id_fkey'),
        'FAIL: the gym reference carries a delete or update action';
    assert (select array_agg(tgname::text order by tgname) from pg_trigger
            where tgrelid = 'public.gym_photos'::regclass and not tgisinternal)
           = array['gym_photos_keep_identity'],
        'FAIL: the triggers on gym_photos are not exactly gym_photos_keep_identity';
    assert (select count(*) from pg_proc p
            where p.oid = 'public.gym_photos_keep_identity()'::regprocedure
              and p.proconfig = array['search_path=""'] and not p.prosecdef) = 1,
        'FAIL: the trigger function is SECURITY DEFINER or has no empty search_path';
    assert (select relrowsecurity from pg_class where oid = 'public.gym_photos'::regclass),
        'FAIL: row level security is off on gym_photos';
    assert not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'gym_photos'),
        'FAIL: gym_photos has a policy; it is meant to have none';
    assert (select count(*) from pg_indexes
            where schemaname = 'public' and tablename = 'gym_photos') = 3,
        'FAIL: gym_photos does not have exactly three indexes (primary key, unique path, gym and position)';
    assert (select count(*) from storage.buckets where id = 'gym-photos') = 1,
        'FAIL: there is not exactly one gym-photos bucket';
    -- No storage policy names the bucket: a policy is the only thing that could let a client in.
    assert not exists (select 1 from pg_policies
                       where schemaname = 'storage' and tablename = 'objects'
                         and (coalesce(qual, '') || coalesce(with_check, '')) like '%gym-photos%'),
        'FAIL: a storage.objects policy names the gym-photos bucket';
    raise notice 'PASS: one table with seven columns, six constraints, one trigger, three indexes, no policy; one bucket';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (B) Clients hold nothing: every verb is refused by the table privilege.
insert into public.gym_photos (gym_id, path, alt, position)
values ('gym-0089', 'gym-0089/00000000000000b0.jpg', 'A photo for section B', 0);
do $$
declare
    r text;
    v_sql text;
begin
    foreach r in array array['anon', 'authenticated'] loop
        assert not has_table_privilege(r, 'public.gym_photos',
                                       'select, insert, update, delete, truncate, references, trigger'),
            format('FAIL: %s holds a privilege on gym_photos', r);
        assert not has_sequence_privilege(r, 'public.gym_photos_id_seq', 'usage, select, update'),
            format('FAIL: %s holds a privilege on the id sequence of gym_photos', r);
        assert not has_function_privilege(r, 'public.gym_photos_keep_identity()', 'execute'),
            format('FAIL: %s may execute gym_photos_keep_identity()', r);

        execute format('set local role %I', r);
        foreach v_sql in array array[
            $q$select 1 from public.gym_photos$q$,
            $q$insert into public.gym_photos (gym_id, path, alt, position)
               values ('gym-0100', 'gym-0100/0000000000000bad.jpg', 'Forged', 0)$q$,
            $q$update public.gym_photos set alt = 'Hacked'$q$,
            $q$delete from public.gym_photos$q$,
            $q$select nextval('public.gym_photos_id_seq')$q$
        ] loop
            begin
                execute v_sql;
                raise exception 'FAIL: % was allowed: %', r, v_sql;
            exception when insufficient_privilege then null;
            end;
        end loop;
        reset role;
    end loop;
    assert not has_function_privilege('public', 'public.gym_photos_keep_identity()', 'execute'),
        'FAIL: PUBLIC may execute gym_photos_keep_identity()';
    assert (select count(*) = 1 and bool_and(alt = 'A photo for section B') from public.gym_photos),
        'FAIL: a refused client statement changed gym_photos';
    raise notice 'PASS: anon and authenticated cannot select, insert, update or delete gym_photos, use its sequence or execute its trigger function';
end $$;
delete from public.gym_photos;

-- ─────────────────────────────────────────────────────────────────────────────
-- (C) The service role does the owner's work. It gets nothing from the harness's defaults, so
-- this passes only on the migration's own GRANTs.
do $$
declare
    v_id bigint;
    v_first bigint;
begin
    set local role service_role;
    insert into public.gym_photos (gym_id, path, alt, credit, position)
    values ('gym-0089', 'gym-0089/0123456789abcdef.jpg', 'The MoonBoard at KFUM', null, 0)
    returning id into v_first;
    assert v_first is not null, 'FAIL: the insert returned no id';
    assert (select gym_id = 'gym-0089' and path = 'gym-0089/0123456789abcdef.jpg'
                   and alt = 'The MoonBoard at KFUM' and credit is null and position = 0
                   and created_at is not null
            from public.gym_photos where id = v_first),
        'FAIL: the inserted photo does not read back as written';

    -- a second photo of the gym, before the first (--lead), with a credit; a five-digit gym;
    -- the same file at another gym is another path
    insert into public.gym_photos (gym_id, path, alt, credit, position)
    values ('gym-0089', 'gym-0089/fedcba9876543210.jpg', 'Both boards', 'Photo: KFUM Umeå', -1),
           ('gym-10000', 'gym-10000/0123456789abcdef.jpg', 'A board', null, 0),
           ('gym-0100', 'gym-0100/0123456789abcdef.jpg', 'The same file, another gym', null, 0);
    -- two photos of one gym may share a position (ties are broken by id when shown)
    insert into public.gym_photos (gym_id, path, alt, position)
    values ('gym-0089', 'gym-0089/aaaaaaaaaaaaaaaa.jpg', 'A third', 0)
    returning id into v_id;

    update public.gym_photos
       set alt = 'The MoonBoard Masters 2017 at KFUM', credit = 'Photo: a friend', position = 7
     where id = v_first;
    assert (select alt = 'The MoonBoard Masters 2017 at KFUM' and credit = 'Photo: a friend' and position = 7
            from public.gym_photos where id = v_first),
        'FAIL: an edit of alt, credit and position did not stick';
    update public.gym_photos set credit = null where id = v_first;
    assert (select credit is null from public.gym_photos where id = v_first),
        'FAIL: a credit could not be cleared';
    -- a whole row written back with the same gym and path is not a change
    update public.gym_photos set gym_id = gym_id, path = path, alt = alt where id = v_first;

    delete from public.gym_photos where id = v_id;
    assert (select count(*) from public.gym_photos) = 4, 'FAIL: the delete did not remove one photo';
    reset role;
    assert has_table_privilege('service_role', 'public.gym_photos', 'select')
       and has_table_privilege('service_role', 'public.gym_photos', 'insert')
       and has_table_privilege('service_role', 'public.gym_photos', 'update')
       and has_table_privilege('service_role', 'public.gym_photos', 'delete')
       and has_sequence_privilege('service_role', 'public.gym_photos_id_seq', 'usage'),
        'FAIL: the service role does not hold the table and its id sequence';
    raise notice 'PASS: the service role adds, reads, edits and removes a photo';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (D) Each bad row is refused, by the rule named for it, on insert and on update.
do $$
declare
    c record;
    v_state text;
    v_name text;
begin
    set local role service_role;
    for c in select * from (values
        -- a gym the table lacks: the path is well formed, the reference fails
        ('23503', 'gym_photos_gym_id_fkey',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-9999', 'gym-9999/0123456789abcdef.jpg', 'X', 0)$q$),
        -- a missing value (a check passes on a null, so each is NOT NULL)
        ('23502', null, $q$insert into public.gym_photos (gym_id, path, alt, position)
                           values (null, 'gym-0100/1111111111111111.jpg', 'X', 0)$q$),
        ('23502', null, $q$insert into public.gym_photos (gym_id, path, alt, position)
                           values ('gym-0100', null, 'X', 0)$q$),
        ('23502', null, $q$insert into public.gym_photos (gym_id, path, alt, position)
                           values ('gym-0100', 'gym-0100/1111111111111111.jpg', null, 0)$q$),
        ('23502', null, $q$insert into public.gym_photos (gym_id, path, alt, position)
                           values ('gym-0100', 'gym-0100/1111111111111111.jpg', 'X', null)$q$),
        ('23502', null, $q$update public.gym_photos set alt = null where gym_id = 'gym-0100'$q$),
        ('23502', null, $q$update public.gym_photos set position = null where gym_id = 'gym-0100'$q$),
        -- the path: another gym's folder
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-0089/1111111111111111.jpg', 'X', 0)$q$),
        -- a gym whose id begins with this gym's id is another gym
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-01000/1111111111111111.jpg', 'X', 0)$q$),
        -- the stored name: upper-case hex, 15 and 17 characters, a letter past f, another type
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-0100/0123456789ABCDEF.jpg', 'X', 0)$q$),
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-0100/0123456789abcde.jpg', 'X', 0)$q$),
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-0100/0123456789abcdef0.jpg', 'X', 0)$q$),
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-0100/0123456789abcdeg.jpg', 'X', 0)$q$),
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-0100/0123456789abcdef.png', 'X', 0)$q$),
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-0100/0123456789abcdef.JPG', 'X', 0)$q$),
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-0100/0123456789abcdefxjpg', 'X', 0)$q$),
        -- no folder, a deeper folder, a leading slash, a full address, a trailing line break
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', '0123456789abcdef.jpg', 'X', 0)$q$),
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-0100/x/0123456789abcdef.jpg', 'X', 0)$q$),
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', '/gym-0100/0123456789abcdef.jpg', 'X', 0)$q$),
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'https://evil.example/gym-0100/0123456789abcdef.jpg', 'X', 0)$q$),
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', E'gym-0100/0123456789abcdef.jpg\n', 'X', 0)$q$),
        ('23514', 'gym_photos_path_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', '', 'X', 0)$q$),
        -- the same photo twice at one gym
        ('23505', 'gym_photos_path_key',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0089', 'gym-0089/0123456789abcdef.jpg', 'Again', 5)$q$),
        -- the description: empty, spaces, and the spaces Python counts but [:space:] misses
        ('23514', 'gym_photos_alt_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-0100/1111111111111111.jpg', '', 0)$q$),
        ('23514', 'gym_photos_alt_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-0100/1111111111111111.jpg', E' \t\n ', 0)$q$),
        ('23514', 'gym_photos_alt_valid',
         $q$update public.gym_photos set alt = '   ' where gym_id = 'gym-0100'$q$),
        ('23514', 'gym_photos_alt_valid',
         $q$update public.gym_photos set alt = E'\u00a0\u3000\u2009' where gym_id = 'gym-0100'$q$),
        -- the credit: null or text
        ('23514', 'gym_photos_credit_valid',
         $q$insert into public.gym_photos (gym_id, path, alt, credit, position)
            values ('gym-0100', 'gym-0100/1111111111111111.jpg', 'X', '', 0)$q$),
        ('23514', 'gym_photos_credit_valid',
         $q$update public.gym_photos set credit = '  ' where gym_id = 'gym-0100'$q$),
        ('23514', 'gym_photos_credit_valid',
         $q$update public.gym_photos set credit = E'\u00a0' where gym_id = 'gym-0100'$q$)
    ) as t(state, rule, sql) loop
        begin
            execute c.sql;
            raise exception 'FAIL: a bad photo row was accepted: %', c.sql;
        exception when foreign_key_violation or not_null_violation or check_violation or unique_violation then
            get stacked diagnostics v_state = returned_sqlstate, v_name = constraint_name;
            assert v_state = c.state and (c.rule is null or v_name = c.rule),
                format('FAIL: %s was refused with %s by %s, expected %s by %s',
                       c.sql, v_state, v_name, c.state, coalesce(c.rule, 'a NOT NULL column'));
        end;
    end loop;
    reset role;
    assert (select count(*) from public.gym_photos) = 4
       and (select alt = 'The same file, another gym' and credit is null and position = 0
            from public.gym_photos where gym_id = 'gym-0100'),
        'FAIL: a refused statement left a row behind or changed one';
    raise notice 'PASS: an unknown gym, a missing value, a malformed or repeated path and a blank description or credit are each refused by their own rule';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (E) A photo's gym and path never change: as the service role, and as the table owner. The
-- trigger answers before the path check would (a changed gym_id alone also breaks that check).
do $$
declare
    c record;
    r record;
    v_msg text;
begin
    for r in select * from (values ('service_role'), ('postgres')) as t(role_name) loop
        execute format('set local role %I', r.role_name);
        for c in select * from (values
            ('gym_id', $q$update public.gym_photos set gym_id = 'gym-0100'
                          where path = 'gym-0089/0123456789abcdef.jpg'$q$),
            ('path',   $q$update public.gym_photos set path = 'gym-0089/2222222222222222.jpg'
                          where path = 'gym-0089/0123456789abcdef.jpg'$q$),
            -- a move to another gym with a path that fits it: still a refusal
            ('gym_id', $q$update public.gym_photos set gym_id = 'gym-0100', path = 'gym-0100/2222222222222222.jpg'
                          where path = 'gym-0089/0123456789abcdef.jpg'$q$),
            -- one frozen column among editable ones is a refusal of the whole row
            ('path',   $q$update public.gym_photos set alt = 'New words', path = 'gym-0089/3333333333333333.jpg'
                          where path = 'gym-0089/0123456789abcdef.jpg'$q$)
        ) as t(col, sql) loop
            begin
                execute c.sql;
                raise exception 'FAIL: as %, a change of % was accepted: %', r.role_name, c.col, c.sql;
            exception when restrict_violation then
                get stacked diagnostics v_msg = message_text;
                assert v_msg like '%' || c.col || '%' and v_msg like '%gym-0089/0123456789abcdef.jpg%',
                    format('FAIL: the refusal does not name the column %s and the photo: %s', c.col, v_msg);
            end;
        end loop;
        reset role;
    end loop;
    assert (select gym_id = 'gym-0089' and alt = 'The MoonBoard Masters 2017 at KFUM'
            from public.gym_photos where path = 'gym-0089/0123456789abcdef.jpg'),
        'FAIL: a refused change left a trace on the photo';
    raise notice 'PASS: a change of gym_id or path is refused, as the service role and as the table owner';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (F) The bucket. Public, so a known address can be fetched. JPEG only and 3 MB, which
-- scripts/gym_photo_lib.py repeats (a script test pins the two to each other).
do $$
begin
    assert (select public and name = 'gym-photos' and file_size_limit = 3145728
                   and allowed_mime_types = array['image/jpeg']
            from storage.buckets where id = 'gym-photos'),
        'FAIL: the gym-photos bucket is not public, 3 MB and JPEG only';
    -- the two older buckets are as their migrations left them
    assert (select not public from storage.buckets where id = 'logbook-imports')
       and (select public and file_size_limit = 2097152 from storage.buckets where id = 'avatars'),
        'FAIL: 0021 changed another bucket';
    raise notice 'PASS: the gym-photos bucket is public, JPEG only and 3 MB; the other buckets are untouched';
end $$;

-- A privileged insert (what the Storage service does for the service role) passes both older
-- cap triggers: they count their own bucket only, so a gym's folder may hold more than two.
insert into storage.objects (bucket_id, name)
values ('gym-photos', 'gym-0089/0123456789abcdef.jpg'),
       ('gym-photos', 'gym-0089/fedcba9876543210.jpg'),
       ('gym-photos', 'gym-0089/aaaaaaaaaaaaaaaa.jpg'),
       ('gym-photos', 'gym-0100/0123456789abcdef.jpg');

-- A client holds every verb on storage.objects (the runner's grant block, as on the hosted
-- project), so row level security is what answers here: no policy names this bucket. A folder
-- named for the caller's own id is tried too, since that is what the other buckets' policies
-- allow in theirs.
do $$
declare
    r text;
    v_sql text;
    v_msg text;
    n int;
begin
    perform set_config('test.uid', '11111111-1111-1111-1111-111111111111', true);
    foreach r in array array['anon', 'authenticated'] loop
        execute format('set local role %I', r);
        assert (select count(*) from storage.objects where bucket_id = 'gym-photos') = 0,
            format('FAIL: %s can list objects in the gym-photos bucket', r);
        foreach v_sql in array array[
            $q$insert into storage.objects (bucket_id, name)
               values ('gym-photos', 'gym-0089/4444444444444444.jpg')$q$,
            $q$insert into storage.objects (bucket_id, name, owner)
               values ('gym-photos', '11111111-1111-1111-1111-111111111111/4444444444444444.jpg',
                       '11111111-1111-1111-1111-111111111111')$q$
        ] loop
            begin
                execute v_sql;
                raise exception 'FAIL: % added an object to the gym-photos bucket: %', r, v_sql;
            exception when insufficient_privilege then
                get stacked diagnostics v_msg = message_text;
                assert v_msg like 'new row violates row-level security policy%',
                    'FAIL: unexpected refusal: ' || v_msg;
            end;
        end loop;
        update storage.objects set name = 'gym-0089/5555555555555555.jpg' where bucket_id = 'gym-photos';
        get diagnostics n = row_count;
        assert n = 0, format('FAIL: %s changed %s objects in the gym-photos bucket', r, n);
        -- moving an object out of the bucket, or into it, is an update too
        update storage.objects set bucket_id = 'avatars' where bucket_id = 'gym-photos';
        get diagnostics n = row_count;
        assert n = 0, format('FAIL: %s moved %s objects out of the gym-photos bucket', r, n);
        -- As the Storage API does it, so that the row policy answers and not Supabase's trigger.
        perform set_config('storage.allow_delete_query', 'true', true);
        delete from storage.objects where bucket_id = 'gym-photos';
        get diagnostics n = row_count;
        assert n = 0, format('FAIL: %s deleted %s objects from the gym-photos bucket', r, n);
        reset role;
    end loop;
    assert (select array_agg(name order by name) from storage.objects where bucket_id = 'gym-photos')
           = array['gym-0089/0123456789abcdef.jpg', 'gym-0089/aaaaaaaaaaaaaaaa.jpg',
                   'gym-0089/fedcba9876543210.jpg', 'gym-0100/0123456789abcdef.jpg'],
        'FAIL: the objects in the gym-photos bucket are not the four that were put there';
    raise notice 'PASS: three objects in one gym folder pass the older cap triggers; anon and authenticated cannot list, add, change, move or delete an object in the bucket';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (G) A gym with photos still closes and reopens, keeping its photos, and is still never
-- deleted: 0020's refusal answers, and the photos stay.
do $$
declare
    v_msg text;
begin
    set local role service_role;
    update public.gyms set state = 'closed', boards = '[]' where id = 'gym-0089';
    assert (select state = 'closed' from public.gyms where id = 'gym-0089'),
        'FAIL: a gym with photos could not be closed';
    assert (select count(*) from public.gym_photos where gym_id = 'gym-0089') = 2,
        'FAIL: closing a gym removed its photos';
    update public.gyms set state = 'unconfirmed' where id = 'gym-0089';
    assert (select state = 'unconfirmed' from public.gyms where id = 'gym-0089'),
        'FAIL: a gym with photos could not be reopened';
    begin
        delete from public.gyms where id = 'gym-0089';
        raise exception 'FAIL: a gym with photos was deleted';
    exception when restrict_violation then
        get stacked diagnostics v_msg = message_text;
        assert v_msg like '%gym-0089%', 'FAIL: the delete refusal does not name the gym: ' || v_msg;
    end;
    reset role;
    assert (select count(*) from public.gym_photos where gym_id = 'gym-0089') = 2
       and (select count(*) from public.gyms) = 3,
        'FAIL: a gym or one of its photos is gone';
    raise notice 'PASS: a gym with photos closes and reopens with its photos, and is never deleted';
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- (M) Row level security as the second layer
-- Hand the table privileges back, as a stray GRANT or a dashboard toggle one day might. With no
-- policy on gym_photos, clients still read and write nothing. This is the last section: it
-- changes grants, and puts them back.
grant select, insert, update, delete on public.gym_photos to anon, authenticated;
do $$
declare
    r text;
    v_msg text;
    n int;
begin
    foreach r in array array['anon', 'authenticated'] loop
        execute format('set local role %I', r);
        assert (select count(*) from public.gym_photos) = 0,
            format('FAIL: with the privilege handed back, %s reads gym_photos', r);
        begin
            insert into public.gym_photos (gym_id, path, alt, position)
            values ('gym-0100', 'gym-0100/6666666666666666.jpg', 'Forged', 0);
            raise exception 'FAIL: with the privilege handed back, % inserted a photo', r;
        exception when insufficient_privilege then
            get stacked diagnostics v_msg = message_text;
            assert v_msg like 'new row violates row-level security policy%',
                'FAIL: unexpected refusal: ' || v_msg;
        end;
        update public.gym_photos set alt = 'Hacked';
        get diagnostics n = row_count;
        assert n = 0, format('FAIL: with the privilege handed back, %s updated %s photos', r, n);
        delete from public.gym_photos;
        get diagnostics n = row_count;
        assert n = 0, format('FAIL: with the privilege handed back, %s deleted %s photos', r, n);
        reset role;
    end loop;
    assert (select count(*) = 4 and bool_and(alt <> 'Hacked') from public.gym_photos),
        'FAIL: a client changed gym_photos through row level security';
    raise notice 'PASS: with the table privileges handed back, row level security still shows and takes nothing';
end $$;
revoke all on table public.gym_photos from anon, authenticated;
