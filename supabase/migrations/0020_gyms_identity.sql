-- 0020_gyms_identity.sql
-- The gyms table becomes the only place gym data lives, so it takes over the checks the gym
-- file used to run (docs/plans/2026-12-17-002-feat-gym-directory-site-release-plan.md, U2,
-- KTD6; docs/gym-directory.md).
--
-- Until now gym-data/gyms.json was master of a gym's identity, place and pin, and
-- scripts/gym_lib.py validate() refused a bad value before it was pushed here. From now on
-- names, addresses, pins, websites and Instagram handles are edited in the table, in the
-- Supabase table editor or by the owner's scripts. The table editor goes around every script,
-- so only the database can keep a bad value out. This migration adds:
--
--   • six checks, the rules of validate() for one row:
--       gyms_id_valid       id is gym- and four or more digits (gym-0001, gym-10000)
--       gyms_slugs_valid    slug, country_slug and city_slug are plain lower-case ASCII slugs:
--                           letters and digits in groups joined by single hyphens
--       gyms_pin_valid      lat in [-90, 90], lng in [-180, 180], and not both 0 (the pin a
--                           failed geocode leaves); NaN and infinities fail the ranges
--       gyms_names_valid    name, country and city each hold something other than spaces and
--                           question marks ("?" is what the file used for "not known")
--       gyms_address_valid  address is null, or not blank
--       gyms_website_valid  website is null, or http:// or https:// and no spaces; the site and
--                           the app link it as it is, so nothing else may reach them
--   • one unique constraint, gyms_address_path_key: two gyms never share a page address
--     /gyms/<country_slug>/<city_slug>/<slug>.
--   • gyms_keep_identity: a gym's id and three slugs never change once it exists. The id is
--     what every report, flag and photo points at, and the slugs are its public address:
--     a page address that moved would break every link to it. Writing the SAME value back is
--     not a change (the scripts' compare-and-set writes whole rows).
--   • gyms_refuse_delete and gyms_refuse_truncate: no gym is ever deleted. Closing a gym
--     (state 'closed', boards []) is how one is retired: its page says so, and its id stays
--     taken. The site's build also relies on this: it refuses a read that holds fewer gyms
--     than a fixed floor, which is only sound if the count never falls.
--
-- Not here, on purpose (KTD7): the seven-decimal rule for pins. It kept the file and the table
-- comparing cleanly; it now only keeps the nightly export stable, and the export rounds. The
-- scripts that write pins still enforce it.
--
-- Who these bind: everyone who writes, the service role and the table owner included. Row
-- level security does not apply to the service role, and a check or a trigger is the only
-- thing that does. The one way around the triggers is a deliberate act by the table owner in
-- the SQL editor (`alter table public.gyms disable trigger ...`), which is the escape hatch for
-- a genuine mistake and should be put back at once. Client roles cannot write gyms at all
-- (0019's privileges, unchanged here).
--
-- The climber functions of 0019 write only `state` and `boards`, so nothing here stands in
-- their way.
--
-- Applying it: the opening block checks every gym already in the table against the new rules
-- FIRST, and stops before anything is changed if one fails, naming each gym and what is wrong
-- with it. Fix those gyms in the table editor and apply again. Safe to run twice: every
-- constraint and trigger is dropped if it exists and added again, and the functions are
-- replaced.
--
-- Statement order: the guard and the pre-check → the checks and the unique address (one DO
-- block, so the rules are written once and the pre-check reads the same text the checks are
-- made from) → the two trigger functions → the triggers → privileges → the table comment.

do $$
declare
    -- The characters that count as space: exactly the ones Python's str.isspace() knows, so
    -- the table and gym_lib.validate() (which the owner's scripts and the nightly export run)
    -- agree on what is blank. Spelled out, not [:space:], whose reach depends on the server's
    -- locale and misses the no-break space a paste from a web page brings along.
    v_space constant text :=
        '\u0009-\u000d\u001c-\u0020\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000';
    -- Each rule: the constraint's name, what the owner is told when a gym fails it, and the
    -- condition a row must meet (SPACE stands for v_space). A condition that is null passes,
    -- in the check and in the pre-check alike (all columns tested here but address and
    -- website are not null).
    v_rules constant text[][] := array[
        array['gyms_id_valid',
              'id is not gym- and four or more digits',
              $c$id ~ '^gym-[0-9]{4,}$'$c$],
        array['gyms_slugs_valid',
              'slug, country_slug or city_slug is not a plain lower-case slug (a-z, 0-9, single hyphens)',
              $c$slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'
                 and country_slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'
                 and city_slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'$c$],
        array['gyms_pin_valid',
              'pin is off the map or at 0, 0',
              $c$lat between -90 and 90 and lng between -180 and 180 and not (lat = 0 and lng = 0)$c$],
        array['gyms_names_valid',
              'name, country or city is blank or ?',
              $c$name ~ '[^SPACE?]' and country ~ '[^SPACE?]' and city ~ '[^SPACE?]'$c$],
        array['gyms_address_valid',
              'address is blank (it must be null or text)',
              $c$address is null or address ~ '[^SPACE]'$c$],
        array['gyms_website_valid',
              'website is not an http:// or https:// link without spaces',
              $c$website is null or website ~ '^https?://[^SPACE]+$'$c$]
    ];
    v_gyms     regclass := to_regclass('public.gyms');
    v_problems text[]   := '{}';
    v_found    text[];
    i          int;
begin
    -- The guard: 0019's gyms table, with its list of boards, must be there.
    if v_gyms is null or not exists (
        select 1 from pg_catalog.pg_attribute a
        where a.attrelid = v_gyms and a.attname = 'boards' and a.attnum > 0 and not a.attisdropped
    ) then
        raise exception 'public.gyms does not exist in the shape 0019_gyms.sql makes: apply 0019 first'
            using errcode = 'object_not_in_prerequisite_state',
                  hint = 'Nothing was changed.';
    end if;

    -- The pre-check: every gym against every rule, and no two at one address.
    for i in 1 .. array_length(v_rules, 1) loop
        execute format('select array_agg(id || %L order by id) from public.gyms where not (%s)',
                       ': ' || v_rules[i][2], replace(v_rules[i][3], 'SPACE', v_space))
            into v_found;
        v_problems := v_problems || coalesce(v_found, '{}');
    end loop;
    select array_agg(g.id || ': shares its address ' || g.country_slug || '/' || g.city_slug || '/' || g.slug
                     || ' with ' || d.others order by g.id)
      into v_found
      from public.gyms g
      join (select country_slug, city_slug, slug, string_agg(id, ', ' order by id) as others
              from public.gyms group by 1, 2, 3 having count(*) > 1) d
        using (country_slug, city_slug, slug);
    v_problems := v_problems || coalesce(v_found, '{}');

    if cardinality(v_problems) > 0 then
        raise exception E'% of the gyms fail the checks 0020 adds; nothing was changed:\n%',
                        cardinality(v_problems), array_to_string(v_problems, E'\n')
            using errcode = 'check_violation',
                  hint = 'Fix each gym named above in the table editor, then apply 0020 again.';
    end if;

    -- The checks, from the same text the pre-check just ran.
    for i in 1 .. array_length(v_rules, 1) loop
        execute format('alter table public.gyms drop constraint if exists %I', v_rules[i][1]);
        execute format('alter table public.gyms add constraint %I check (%s)',
                       v_rules[i][1], replace(v_rules[i][3], 'SPACE', v_space));
    end loop;

    alter table public.gyms drop constraint if exists gyms_address_path_key;
    alter table public.gyms add constraint gyms_address_path_key unique (country_slug, city_slug, slug);
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- gyms_keep_identity: refuses an update that changes id, slug, country_slug or city_slug. It
-- names the gym and the first column that changed, so the table editor's error says what to
-- undo. SECURITY INVOKER (the default) with an empty search_path, like every function of the
-- schema; it reads nothing.
create or replace function public.gyms_keep_identity()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_column text;
begin
    v_column := case
        when new.id is distinct from old.id                     then 'id'
        when new.slug is distinct from old.slug                 then 'slug'
        when new.country_slug is distinct from old.country_slug then 'country_slug'
        when new.city_slug is distinct from old.city_slug       then 'city_slug'
    end;
    if v_column is not null then
        raise exception 'gym %: % never changes once a gym exists', old.id, v_column
            using errcode = 'restrict_violation',
                  hint = 'A gym''s id and slugs are its public address. To move a gym, close it and add it again as a new gym.';
    end if;
    return new;
end;
$$;

-- gyms_refuse_delete: refuses every delete of a gym, row by row (a DELETE) and of the whole
-- table at once (a TRUNCATE, which skips row triggers).
create or replace function public.gyms_refuse_delete()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if tg_level = 'ROW' then
        raise exception 'gym % is never deleted', old.id
            using errcode = 'restrict_violation',
                  hint = 'To retire a gym, close it: set state to closed and boards to [].';
    end if;
    raise exception 'the gyms table is never emptied'
        using errcode = 'restrict_violation',
              hint = 'To retire a gym, close it: set state to closed and boards to [].';
end;
$$;

drop trigger if exists gyms_keep_identity on public.gyms;
create trigger gyms_keep_identity
    before update on public.gyms
    for each row execute function public.gyms_keep_identity();

drop trigger if exists gyms_refuse_delete on public.gyms;
create trigger gyms_refuse_delete
    before delete on public.gyms
    for each row execute function public.gyms_refuse_delete();

drop trigger if exists gyms_refuse_truncate on public.gyms;
create trigger gyms_refuse_truncate
    before truncate on public.gyms
    for each statement execute function public.gyms_refuse_delete();

-- A trigger function runs as a trigger whatever the grants say, and cannot be called any other
-- way. Reset anyway, like every function of the schema (0019's header): no client role holds
-- EXECUTE on anything it was not meant to.
revoke all on function public.gyms_keep_identity(), public.gyms_refuse_delete()
    from public, anon, authenticated;

comment on table public.gyms is
    'Gym directory, and the only place gym data lives: identity, place, pin, website and Instagram are edited here (table editor or the owner''s scripts), state and boards change only by report_gym_setup() and the owner''s scripts. Ids and slugs never change and no gym is deleted (0020); close a gym instead. Public read of rows that are not closed; no client write. A nightly export to the gym-data-backup branch keeps the history.';
