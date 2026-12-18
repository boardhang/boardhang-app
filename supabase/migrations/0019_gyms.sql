-- 0019_gyms.sql
-- The gym directory's state moves into the database, a climber can say which board a gym has,
-- and a gym lists every board it has (docs/plans/2026-12-14-002-feat-gym-setup-reports-plan.md,
-- U1; docs/plans/2026-12-16-001-feat-gym-several-boards-plan.md, U1; docs/gym-directory.md).
-- Plan references below (R, KTD) are the second plan's unless they say otherwise.
--
-- Four tables and five functions:
--   • gyms                — one row per gym. The gym file (gym-data/gyms.json) stays master of
--                           identity, place and pin; THIS table is master of `state` and
--                           `boards`, the list of every board the gym has (KTD1). Public read of
--                           every gym that is not closed.
--   • gym_reports         — append-only log of every accepted call to report_gym_setup(): what
--                           was sent, whether it became one of the gym's boards (`applied`),
--                           whether that was a board added to a gym that already listed one
--                           (`further`), and whether the owner later undid it (`voided`).
--   • gym_flags           — one row per "this is not correct": every board that was listed, the
--                           one the flag is about, the suggested setup, a short note, open or
--                           resolved.
--   • gym_report_settings — one row, two switches: are reports open, are flags open.
--   • report_gym_setup()  — a climber's board becomes the first board of a gym that lists none,
--                           or, for a signed-in climber, a further board of a type the gym does
--                           not list yet.
--   • flag_gym_setup()    — a climber says a listed board is wrong. Changes nothing anyone sees.
--   • gym_setup_is_valid(), gym_boards_are_valid(), gym_state_fits_boards() — three private
--                           helpers: what the app supports, and the two row checks on gyms.
--
-- ⚠️ THE SCHEMA'S FIRST FUNCTIONS A SIGNED-OUT CALLER MAY EXECUTE, and its first write path for
-- one. Every earlier function is granted to `authenticated` only. These two are granted to
-- `anon` as well, on purpose: a climber reports a gym's first board without an account (R6).
-- What makes that safe:
--   1. The functions are the ONLY client write path. This migration revokes every table
--      privilege on the two logs and the settings row from anon and authenticated, and
--      everything but SELECT on gyms. RLS is on for all four as a second layer, with a single
--      policy (the public read). No client can insert, update or delete a row directly.
--   2. A caller decides very little, and what it may decide depends on who it is.
--      ANYONE, signed in or not, can turn a gym that lists NO board into a reported one, with
--      one board and angle the app supports (first report wins, by one conditional UPDATE).
--      A SIGNED-IN caller can also add ONE board to a gym that lists boards, when none of them
--      is of that board type. Signed in means an account that exists in auth.users and is not
--      anonymous, not banned, not soft-deleted and has a confirmed email, looked up at the
--      moment of the call (KTD6): a token alone is not enough. The new board is stored as
--      "reported", in its place in the list, and the gym's state and every board it already
--      listed stay exactly as they were. It is never stored without the account that added it.
--      NO caller can change or remove a board a gym lists, its hold sets included; add a board
--      of a type the gym lists, at any angle; touch a name, place or pin; or confirm, close or
--      add a gym. A flag changes nothing but its own row.
--   3. Every argument is checked before anything is read or written: the board and angle
--      against the app's registry and the hold sets by count and range (gym_setup_is_valid).
--      The device id is a `uuid`, so anything else is refused by the type. The note is the one
--      free text, and it is cleaned instead of trusted: control characters out, 280 characters
--      at most. Nothing a caller sends reaches a query as text: there is no dynamic SQL. And
--      whoever writes a gym's row, the two row checks keep its list of boards well-formed and
--      its state in agreement with the list (KTD3).
--   4. Volume is bounded inside Postgres, counted under advisory locks so simultaneous calls
--      cannot each see room.
--      Reports and flags: one report per device, gym and board, one flag per device and gym,
--      5 of each per device per 24 hours, 200 of each for all devices per 24 hours. The device
--      id is a random UUID the browser keeps. It is NOT a secret and a determined sender can
--      rotate it, so the all-devices limit is the real ceiling for FIRST boards: at worst 200
--      gyms a day that listed nothing show a wrong board, labelled "Reported by a climber" and
--      never on an indexed page, until the owner pauses intake (one UPDATE of
--      gym_report_settings) and undoes the burst. No captcha and no sign-in for those: that
--      trade is the owner's decision (first plan, KTD5).
--      Further boards: one per account per 24 hours and 20 for all accounts per 24 hours
--      (R13). An account costs one confirmed email address, so the 20 is the real ceiling
--      here. The worst case is 20 further boards a day, each one of the app's ten board and
--      angle pairs, with no text and no link in it. A further board shows at once in the app,
--      labelled "Reported by a climber", also on a gym the owner confirmed, and never on such a
--      gym's web page before the owner confirms it (R29). It never replaces or hides a listed
--      board. The owner undoes them in one command, by time, device or account, and that undo
--      can be limited to further boards (the `further` mark names no one, so it still works
--      after an account is deleted).
--   5. The functions answer with what is already public and nothing else: a gym's state and
--      its listed boards. Never a log row, a device id or a user id, and a closed gym answers
--      exactly like one that does not exist.
--   6. The form of 0007 and 0017: SECURITY DEFINER with `search_path = ''`, every object
--      schema-qualified, execute revoked from PUBLIC before the grants.
--   7. Every outcome a client must tell apart is a returned value, never a raised error, so a
--      client cannot be made to mistake a refusal for an outage or the other way round.
--
-- The owner's work (add, confirm, remove, undo, close, reopen, resolve, pause) is done from
-- scripts with the service-role key, as catalog and beta moderation are (first plan, KTD16).
-- No policy or function here reads an admin claim.
--
-- Privileges are stated in full instead of being left to the project's defaults: for every
-- object below, first REVOKE whatever the defaults handed out, then GRANT exactly what is
-- meant. The end state is the same on a project whose defaults grant everything to anon and
-- authenticated (Supabase's long-standing behaviour) and on one whose defaults grant nothing.
--
-- Reuses public.set_updated_at() from 0002 (do NOT redefine it here).
--
-- NOTE on statement order: the guard → the three validation helpers → tables → RLS and
-- privileges → the two functions. The helpers come before the tables because the row checks on
-- gyms call two of them, and those two call the third.

-- ─────────────────────────────────────────────────────────────────────────────
-- The guard (KTD13). An earlier version of this file gave a gym ONE board, in columns of the
-- gym's own row (a layout id, an angle, hold sets and a report time). It was never applied to
-- the hosted project. If it was applied anywhere after all, this version must not run on top of it:
-- `create table if not exists` would keep the old shape, and `create or replace` would leave
-- the old flag_gym_setup() beside the new one. So this stops, before anything is created,
-- when `gyms` exists without a `boards` column. That is a stop for a person, not something to
-- work around: see "Rollout" in docs/gym-directory.md.
--
-- "Safe to run twice" holds for THIS version of the file run on top of itself, and for nothing
-- else.
do $$
declare
    v_gyms regclass := to_regclass('public.gyms');
begin
    if v_gyms is not null then
        if not exists (
            select 1 from pg_catalog.pg_attribute a
            where a.attrelid = v_gyms and a.attname = 'boards'
              and a.attnum > 0 and not a.attisdropped
        ) then
            raise exception 'public.gyms exists without a "boards" column: an earlier version of 0019_gyms.sql was applied here'
                using errcode = 'object_not_in_prerequisite_state',
                      hint = 'Nothing was changed. This file does not convert that shape. Stop and see "Rollout" in docs/gym-directory.md.';
        end if;
    end if;
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- gym_setup_is_valid: what the app supports (first plan KTD8, R19), in ONE place for both
-- functions and for the row check on gyms, so a flag's suggested setup and a stored board
-- cannot drift from a report's. True when the board and angle are a pair the app has and the
-- hold sets are null or a plain list of at most 12 ids from 1 to 99 with no null in it. Any
-- null board or angle is false.
--
-- The pairs mirror web/src/board/boards.ts (`BOARDS[].angles`) and `BOARDS` in
-- scripts/gym_lib.py:
--   layout 2  MoonBoard 2016           40°, 25°
--   layout 3  MoonBoard 2024           40°, 25°
--   layout 4  MoonBoard Masters 2017   40°, 25°
--   layout 5  MoonBoard Masters 2019   40°, 25°
--   layout 6  Mini MoonBoard 2020      40°
--   layout 7  Mini MoonBoard 2025      40°
-- When the app gains a board or an angle, a new migration replaces this one function, with the
-- SAME signature and only to accept MORE (KTD4): it now also stands behind a row check, and
-- Postgres re-checks a row on its next update, not when a function is replaced. A version that
-- started refusing a stored board would make that gym's next write fail, which could be a
-- climber's report. Narrowing needs a migration that fixes the rows first.
--
-- Hold-set ids are not checked against the board: the app shows only the ids its registry has
-- for that board and ignores the rest (first plan, KTD8). The count is taken before duplicates
-- are dropped, which also bounds the work a caller can ask for.
--
-- Private: called by the two functions as their owner, and by the row checks on gyms as
-- whoever writes the row. Executable by no client role.
create or replace function public.gym_setup_is_valid(p_layout_id int, p_angle int, p_hold_sets int[])
    returns boolean
    language sql
    immutable
    set search_path = ''
as $$
    select coalesce(
        case
            when p_layout_id in (2, 3, 4, 5) then p_angle in (40, 25)   -- the full-size boards
            when p_layout_id in (6, 7)       then p_angle = 40          -- the Minis
            else false
        end
        and (
            p_hold_sets is null
            or (
                coalesce(array_ndims(p_hold_sets), 1) = 1               -- a list, not a list of lists
                and cardinality(p_hold_sets) <= 12
                and not exists (
                    select 1 from unnest(p_hold_sets) as s(id)
                    where s.id is null or s.id not between 1 and 99
                )
            )
        ),
        false
    );
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- gym_boards_are_valid: whether a value is a valid list of boards (KTD3). The first of the two
-- row checks on gyms. True for a JSON array, empty or not, in which every entry
--   • is an object with the keys `layout_id`, `angle`, `hold_sets`, `state` and no other;
--   • has a board and angle that are whole numbers and a pair gym_setup_is_valid accepts;
--   • has hold sets that are JSON null (not known) or a list of whole numbers in rising order
--     with none twice, which gym_setup_is_valid accepts too (at most 12, each from 1 to 99);
--   • has a status of "reported" (a climber sent it in) or "confirmed" (the owner checked it);
-- and in which the entries are in ONE order, layout id rising and then angle falling, with no
-- board and angle twice (KTD2, R3). One order means two equal lists are always the same value,
-- so a list can be compared and replaced whole.
--
-- The columns of a table have types; the entries of a jsonb list do not, so this function is
-- what stands in for them. It must answer true or false for ANY input: a check constraint
-- passes on null, and an error here would turn "this row is refused" into a failed statement
-- of some other kind. So it is NOT strict, every cast is guarded by a test in an earlier
-- statement (never by the other side of an AND or OR, whose order SQL does not promise), and a
-- number is read through its text: `5.0`, `5.5`, `-5` and anything past four digits are not
-- board ids.
--
-- Replaced only with the same signature and only to accept more, for the reason given at
-- gym_setup_is_valid (KTD4). Reads no table. Private, as that function is.
create or replace function public.gym_boards_are_valid(p_boards jsonb)
    returns boolean
    language plpgsql
    immutable
    set search_path = ''
as $$
declare
    v_entry       jsonb;
    v_hold_sets   jsonb;
    v_ids         int[];
    v_layout      int;
    v_angle       int;
    v_prev_layout int;
    v_prev_angle  int;
begin
    if p_boards is null then
        return false;
    end if;
    if jsonb_typeof(p_boards) <> 'array' then
        return false;
    end if;

    for v_entry in
        select t.e from jsonb_array_elements(p_boards) with ordinality as t(e, n) order by t.n
    loop
        -- An object with exactly the four keys. (A jsonb object cannot hold one key twice, so
        -- four keys that include these four are these four.)
        if jsonb_typeof(v_entry) <> 'object' then
            return false;
        end if;
        if not (v_entry ?& array['layout_id', 'angle', 'hold_sets', 'state']) then
            return false;
        end if;
        if (select count(*) from jsonb_object_keys(v_entry)) <> 4 then
            return false;
        end if;

        -- Board and angle: JSON numbers written as one to four digits. Only then are they cast.
        if jsonb_typeof(v_entry -> 'layout_id') <> 'number' or jsonb_typeof(v_entry -> 'angle') <> 'number' then
            return false;
        end if;
        if (v_entry ->> 'layout_id') !~ '^[0-9]{1,4}$' or (v_entry ->> 'angle') !~ '^[0-9]{1,4}$' then
            return false;
        end if;
        v_layout := (v_entry ->> 'layout_id')::int;
        v_angle  := (v_entry ->> 'angle')::int;

        -- Status: one of the two a board can have. A gym's "unconfirmed" and "closed" are not.
        if jsonb_typeof(v_entry -> 'state') <> 'string' then
            return false;
        end if;
        if (v_entry ->> 'state') not in ('reported', 'confirmed') then
            return false;
        end if;

        -- Hold sets: JSON null, or a list of numbers written as one or two digits, rising.
        v_hold_sets := v_entry -> 'hold_sets';
        if jsonb_typeof(v_hold_sets) = 'null' then
            v_ids := null;
        elsif jsonb_typeof(v_hold_sets) = 'array' then
            if exists (
                select 1 from jsonb_array_elements(v_hold_sets) as t(e)
                where jsonb_typeof(t.e) <> 'number' or (t.e #>> '{}') !~ '^[0-9]{1,2}$'
            ) then
                return false;
            end if;
            select coalesce(array_agg((t.e #>> '{}')::int order by t.n), '{}'::int[]) into v_ids
            from jsonb_array_elements(v_hold_sets) with ordinality as t(e, n);
            if exists (
                select 1 from generate_subscripts(v_ids, 1) as s(i)
                where s.i > 1 and v_ids[s.i] <= v_ids[s.i - 1]
            ) then
                return false;
            end if;
        else
            return false;
        end if;

        -- A board, an angle and hold sets the app supports.
        if public.gym_setup_is_valid(v_layout, v_angle, v_ids) is not true then
            return false;
        end if;

        -- The one order, which also rules out the same board and angle twice.
        if v_prev_layout is not null then
            if not (v_layout > v_prev_layout
                    or (v_layout = v_prev_layout and v_angle < v_prev_angle)) then
                return false;
            end if;
        end if;
        v_prev_layout := v_layout;
        v_prev_angle  := v_angle;
    end loop;

    return true;
end;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- gym_state_fits_boards: whether a gym's state agrees with its list of boards (R4, KTD3). The
-- second row check on gyms:
--   unconfirmed  no board
--   reported     at least one board, none confirmed
--   confirmed    at least one confirmed board (a reported one may stand next to it)
--   closed       no board
-- Any other state is false, which is what keeps `state` to these four. `state` stays a stored
-- column, because the public read policy, the app's paging and the owner's scripts filter on
-- it; this check is what makes it impossible for the column and the list to disagree.
--
-- Like gym_boards_are_valid it answers true or false for any input and never raises: an entry
-- that is not an object simply has no status. Same rules for replacing it (KTD4). Private.
create or replace function public.gym_state_fits_boards(p_state text, p_boards jsonb)
    returns boolean
    language plpgsql
    immutable
    set search_path = ''
as $$
declare
    v_count     int;
    v_confirmed int;
begin
    if p_state is null or p_boards is null then
        return false;
    end if;
    if jsonb_typeof(p_boards) <> 'array' then
        return false;
    end if;

    select count(*), count(*) filter (where t.e ->> 'state' = 'confirmed')
    into v_count, v_confirmed
    from jsonb_array_elements(p_boards) as t(e);

    if p_state in ('unconfirmed', 'closed') then
        return v_count = 0;
    elsif p_state = 'reported' then
        return v_count > 0 and v_confirmed = 0;
    elsif p_state = 'confirmed' then
        return v_confirmed > 0;
    end if;
    return false;
end;
$$;

-- The three helpers: reset, then grant (see the header). No client role may call them. The
-- service role must be able to: a check constraint runs its functions with the privileges of
-- the role that writes the row, and the owner's scripts write gyms as the service role. (The
-- two functions below write as their owner, which owns the helpers.) gym_boards_are_valid
-- calls gym_setup_is_valid as that same writer, so all three are granted.
revoke all on function public.gym_setup_is_valid(int, int, int[]),
                       public.gym_boards_are_valid(jsonb),
                       public.gym_state_fits_boards(text, jsonb)
    from public, anon, authenticated;
grant execute on function public.gym_setup_is_valid(int, int, int[]),
                          public.gym_boards_are_valid(jsonb),
                          public.gym_state_fits_boards(text, jsonb)
    to service_role;

-- ─────────────────────────────────────────────────────────────────────────────
-- gyms: mirrors the record of gym-data/gyms.json in snake_case (scripts/gym_lib.py). `id` is
-- the file's frozen id (gym-0001 upward); nothing here mints one.
--
-- `boards` is the list of every board the gym has (R1): one jsonb value on the gym's row, not
-- a second table (KTD1). A row check can keep `state` and the boards in step only when both
-- sit on one row; "first report wins" stays one conditional update of one row; and the public
-- read, the app's paging and the owner's scripts stay on one table. Each entry is
--     {"layout_id": 4, "angle": 25, "hold_sets": [11, 12], "state": "reported"}
-- without the board's name and hold-set names, which the app and the scripts derive from their
-- registries (first plan, KTD9). `hold_sets` is the ids of the board's hold sets that are on the
-- wall, sorted, or null for "not known" (first plan, KTD6). The same board type at two angles
-- is two entries, which is how a wall that tilts is listed (R2). The LED flag is the gym's (R5).
--
-- The two checks keep the list well-formed and `state` in agreement with it, whoever writes.
-- What the list gives up for sitting in one value: an owner's write replaces the whole list.
-- That is why the owner's scripts write a gym with a compare-and-set on `updated_at`, exactly
-- as they read it (KTD10): the trigger below changes it on every write, a climber's report
-- included, so a write that crossed another one changes no row. The filter is an equality
-- because now() is the start of a transaction, not a clock that always moves forward.
create table if not exists public.gyms (
    id           text             primary key,
    slug         text             not null,
    country_slug text             not null,
    city_slug    text             not null,
    name         text             not null,
    country      text             not null,
    city         text             not null,
    lat          double precision not null,
    lng          double precision not null,
    address      text,
    website      text,
    instagram    text,
    led          boolean,
    state        text             not null default 'unconfirmed',
    boards       jsonb            not null default '[]'::jsonb,
    updated_at   timestamptz      not null default now(),

    constraint gyms_boards_valid
        check (public.gym_boards_are_valid(boards)),
    -- The gym's Instagram handle, bare: Instagram's characters in lower case, 1 to 30 of
    -- them, no dot at either end. The app and the site build the profile link from it, so a
    -- value of any other shape must never reach them. The same pattern as scripts/gym_lib.py;
    -- `$` here is the end of the text, so a trailing line break is refused too.
    constraint gyms_instagram_valid
        check (instagram ~ '^[a-z0-9_]([a-z0-9._]{0,28}[a-z0-9_])?$'),
    constraint gyms_state_fits_boards
        check (public.gym_state_fits_boards(state, boards))
);

comment on table public.gyms is
    'Gym directory. Identity, place and pin are pushed from gym-data/gyms.json; state and boards (the list of every board the gym has) are mastered here and changed only by report_gym_setup() and the owner''s scripts. Public read of rows that are not closed; no client write.';

-- Server-authoritative updated_at, as on every synced table since 0002. Also the token of the
-- owner's compare-and-set (see above).
drop trigger if exists gyms_set_updated_at on public.gyms;
create trigger gyms_set_updated_at
    before insert or update on public.gyms
    for each row execute function public.set_updated_at();

-- ─────────────────────────────────────────────────────────────────────────────
-- gym_reports: the log. One row for every call to report_gym_setup() that got as far as being
-- decided on its board, whether or not the board was added. Rows are never deleted (first
-- plan, R25): an undo sets `voided`, which is what lets the device report that board again.
-- The log is also what records WHEN a board was reported; the gym's row does not (KTD10).
--
-- `further` is true on a row that added a board to a gym that already listed one (KTD9). The
-- two limits on further boards count these rows, and the owner can undo further boards alone.
-- The mark names no one, so both keep working after an account is deleted.
--
-- `user_id` is SET NULL on account deletion: the record stays, the link goes (first plan,
-- KTD2). `gym_id` has no ON DELETE action on purpose: a gym with a log cannot be deleted.
create table if not exists public.gym_reports (
    id         bigint      generated always as identity primary key,
    gym_id     text        not null references public.gyms (id),
    device_id  uuid        not null,
    user_id    uuid        references auth.users (id) on delete set null,
    layout_id  int         not null,
    angle      int         not null,
    hold_sets  int[],
    applied    boolean     not null,
    further    boolean     not null default false,
    voided     boolean     not null default false,
    created_at timestamptz not null default now(),

    constraint gym_reports_further_is_applied
        check (applied or not further)
);

comment on table public.gym_reports is
    'Append-only log of climber reports of a gym''s board. applied = it became one of the gym''s boards; further = it was added to a gym that already listed a board; voided = the owner undid it. Written only by report_gym_setup(); no client access.';

-- R12: one device reports one board of a gym once, so a climber with two boards at one gym can
-- report both. Over live rows only, so an undone report frees its device for that board. Also
-- what the "already sent" check in report_gym_setup() reads, and the name its handler matches.
create unique index if not exists gym_reports_live_gym_device_board_key
    on public.gym_reports (gym_id, device_id, layout_id, angle)
    where not voided;
-- The two 24-hour counts in report_gym_setup(): one device's rows, and everyone's.
create index if not exists gym_reports_device_created_idx
    on public.gym_reports (device_id, created_at);
create index if not exists gym_reports_created_idx
    on public.gym_reports (created_at);
-- The two 24-hour counts of further boards (R13): one account's, and everyone's.
create index if not exists gym_reports_further_created_idx
    on public.gym_reports (created_at)
    where further;

-- ─────────────────────────────────────────────────────────────────────────────
-- gym_flags: "this is not correct". `listed_boards` is every board the gym listed when the flag
-- was taken, in the stored order, so a flag still reads right after the owner has corrected
-- the gym (R16, KTD11). flag_gym_setup() builds it from the gym's row, never from what the
-- caller sends. Its check looks at its SHAPE only (a list): resolving a flag updates this row
-- long after it was written, and a row is re-checked on every update, so a check that looked
-- inside would one day refuse an old snapshot. `about_*` is the listed board the flag is about,
-- when it is about one: a board and an angle, or neither. `suggested_*` and `note` are
-- optional. A flag is open until the owner sets `resolved`. One per device and gym, for good
-- (R17): resolving a flag does not let its device send another.
create table if not exists public.gym_flags (
    id                  bigint      generated always as identity primary key,
    gym_id              text        not null references public.gyms (id),
    device_id           uuid        not null,
    user_id             uuid        references auth.users (id) on delete set null,
    listed_boards       jsonb       not null,
    about_layout_id     int,
    about_angle         int,
    suggested_layout_id int,
    suggested_angle     int,
    suggested_hold_sets int[],
    note                text,
    resolved            boolean     not null default false,
    created_at          timestamptz not null default now(),

    constraint gym_flags_gym_device_key unique (gym_id, device_id),
    constraint gym_flags_listed_is_a_list
        check (jsonb_typeof(listed_boards) = 'array'),
    constraint gym_flags_about_is_a_pair
        check ((about_layout_id is null) = (about_angle is null))
);

comment on table public.gym_flags is
    'Climber flags on a gym''s listed boards, for the owner to review. listed_boards = every board the gym listed at that moment; about_* = the one the flag is about. Written only by flag_gym_setup(); no client access. A flag never changes a gym.';

-- The two 24-hour counts in flag_gym_setup().
create index if not exists gym_flags_device_created_idx
    on public.gym_flags (device_id, created_at);
create index if not exists gym_flags_created_idx
    on public.gym_flags (created_at);

-- ─────────────────────────────────────────────────────────────────────────────
-- gym_report_settings: the pause switches (first plan, R24), in a table only the service role
-- can write, not a custom GUC a session could set for itself (the lesson of 0011's webhook
-- config). The boolean primary key with `check (id)` allows exactly one row.
create table if not exists public.gym_report_settings (
    id           boolean primary key default true check (id),
    reports_open boolean not null default true,
    flags_open   boolean not null default true
);

comment on table public.gym_report_settings is
    'Single row. reports_open / flags_open = false pauses report_gym_setup() / flag_gym_setup(), which then answer "limit". Written by the owner''s scripts with the service-role key.';

insert into public.gym_report_settings (id) values (true)
    on conflict (id) do nothing;

-- ─────────────────────────────────────────────────────────────────────────────
-- Row level security: on for all four. One policy in total, the public read of gyms that are
-- not closed (`to anon, authenticated`, like the catalog in 0006: the map works signed out).
-- The logs and the settings row have NO policy: deny-all for clients even if a table privilege
-- were ever granted back by mistake. The two functions and the service role bypass RLS.
alter table public.gyms                enable row level security;
alter table public.gym_reports         enable row level security;
alter table public.gym_flags           enable row level security;
alter table public.gym_report_settings enable row level security;

drop policy if exists "Anyone reads gyms that are not closed" on public.gyms;
create policy "Anyone reads gyms that are not closed"
    on public.gyms for select to anon, authenticated
    using (state <> 'closed');

-- ─────────────────────────────────────────────────────────────────────────────
-- Table privileges: reset, then grant (see the header). After this block a client role holds
-- SELECT on gyms and nothing else on anything this migration creates. The id sequences of the
-- two logs are reset too, although an identity column needs no sequence privilege from the
-- role that inserts.
revoke all on table public.gyms, public.gym_reports, public.gym_flags, public.gym_report_settings
    from public, anon, authenticated;
revoke all on sequence public.gym_reports_id_seq, public.gym_flags_id_seq
    from public, anon, authenticated;

grant select on table public.gyms to anon, authenticated;

-- The owner's scripts (sync_gyms.py, gym_admin.py, confirm_gyms.py) use the service-role key.
-- Supabase's defaults grant it every new table already; said here so it does not rest on them.
grant all on table public.gyms, public.gym_reports, public.gym_flags, public.gym_report_settings
    to service_role;

-- ─────────────────────────────────────────────────────────────────────────────
-- report_gym_setup: "this gym has this board". Returns one jsonb object:
--   {"result": "applied"       , "state", "boards"}  the board is one of the gym's boards now
--   {"result": "already_known" , "state", "boards"}  the gym lists this board type, at this or
--                                                    another angle; nothing changed (KTD8)
--   {"result": "sign_in_needed", "state", "boards"}  the gym lists boards, none of this type,
--                                                    and the caller is not signed in; nothing
--                                                    was written at all
--   {"result": "limit"         , "state", "boards"}  the same gym, a signed-in caller, and a
--                                                    limit on further boards is reached;
--                                                    nothing was written at all
--   {"result": "already_sent"}   this device has reported this board for this gym
--   {"result": "limit"}          over a general limit, or reports are paused
--   {"result": "invalid"}        an argument is missing or is not something the app supports
--   {"result": "unknown_gym"}    no such gym, or it is closed
-- `state` and `boards` in the first four are the gym's state and its FULL list of boards as
-- they stand when the call ends, which is public. Every answer given after the gym is read
-- carries them (KTD12), so the app can replace its copy of that gym; an answer without a list
-- says nothing about the gym. Nothing is raised for any of these; only a device id that is not
-- a UUID is, by its type, before the function runs.
--
-- The order of the checks is the plan's flowchart and is part of the contract: invalid, then
-- paused, then already sent, then the device's and all devices' limits, then the gym, then
-- what the gym lists, and only then who the caller is and the limits on further boards. So a
-- call that will be refused costs as little as possible, and an unknown gym uses none of the
-- limit.
--
-- What the gym lists decides the rest:
--   • no board: the board becomes the gym's first, for anyone (R6). First report wins.
--   • this board type, at this or another angle: nothing changes (R10, R11). Only the owner
--     adds a second angle of a type, and nobody's report changes a listed board's hold sets.
--   • boards, none of this type: a signed-in caller's board is added as "reported" (R7). The
--     caller is looked up in auth.users at this moment (KTD6): the account must exist and be
--     not anonymous, not banned, not soft-deleted and have a confirmed email. That makes the
--     rule independent of the anonymous sign-in setting and holds for a token that outlived
--     its account or its ban. It does NOT stand in for email confirmation: with "Confirm
--     email" switched off in the project, a new account is marked confirmed as it is created,
--     so that setting being on is a precondition of this migration's rollout.
--
-- What counts toward the two general 24-hour limits is every row in gym_reports from that
-- window:
--   • a report that did NOT apply counts (it was accepted and logged, and the limits bound the
--     log's growth, not only what the map shows);
--   • a VOIDED report counts (an undo must not hand a junk burst a fresh allowance; the row
--     only stops blocking its device from reporting that one board again).
-- The two limits on further boards (R13: one per account, 20 for all accounts) count the rows
-- marked `further` from that window, voided ones included, for the same reason.
-- A refused call writes no row and so uses nothing. That includes "sign_in_needed" and the
-- further-board "limit" (KTD7): a refusal that left a row would block the same device from
-- adding that board once it could, and counting refusals would let a signed-out caller use up
-- the 200 everyone shares.
--
-- Concurrency. The counts and the "already sent" check are plain reads, so each is taken under
-- a transaction-level advisory lock, as enforce_beta_pending_cap() in 0011 takes its one:
--   • the DEVICE's lock, before the device's own checks (already sent, its 5 a day). One
--     device's calls then run one at a time, and each sees what the one before it committed;
--   • the lock for ALL devices (one fixed key), before the all-devices count. From there to
--     commit, one report or flag runs at a time, which also settles "first report wins"
--     between devices, and is what the two further-board counts rely on: they are taken under
--     it, so two calls cannot both see room. Only a call that passed the device's own checks
--     takes it, so a device that repeats a report it has sent, or is over its limit, never
--     queues the others. A call that is then refused without a row (no such gym, sign in
--     needed, a further-board limit, a flag for a gym with no board) does hold it for the
--     moment it runs, and uses up no limit.
-- ALWAYS in that order, and flag_gym_setup() takes the same two keys the same way. A call
-- waiting for the second lock holds only its own device's lock, which no other device's call
-- asks for, so they cannot deadlock. All of this relies on READ COMMITTED, the default, where
-- every statement in a volatile function takes a fresh snapshot; both functions check for it
-- and raise at any other level (a fault in the setup, not an answer for a client).
-- The owner's scripts do not take these locks, so the gym row is read FOR UPDATE: an owner
-- change to that gym either committed before and is what this call sees, or waits for it. That
-- is also what makes adding to the list atomic against an owner's write of the whole list.
-- A pause takes effect for calls that start after it commits; it does not stop one in flight.
create or replace function public.report_gym_setup(
    p_gym_id    text,
    p_device_id uuid,
    p_layout_id int,
    p_angle     int,
    p_hold_sets int[] default null
)
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_hold_sets int[];
    v_open      boolean;
    v_recent    int;
    v_gym       record;
    v_user_id   uuid;
    v_further   boolean := false;
    v_entry     jsonb;
    v_applied   boolean;
    v_state     text;
    v_boards    jsonb;
    v_violated  text;
begin
    -- 1. Arguments. Before anything is read. (`is not true`, so that a null from the check
    --    could never read as "valid".)
    if p_gym_id is null or p_device_id is null
       or public.gym_setup_is_valid(p_layout_id, p_angle, p_hold_sets) is not true then
        return jsonb_build_object('result', 'invalid');
    end if;
    -- Stored sorted and without duplicates (first plan, KTD6). An empty list says nothing: null.
    select array_agg(distinct s.id order by s.id) into v_hold_sets
    from unnest(p_hold_sets) as s(id);

    -- 2. Paused? A missing settings row reads as paused: closed is the safe answer to "unknown".
    select s.reports_open into v_open from public.gym_report_settings s where s.id;
    if v_open is not true then
        return jsonb_build_object('result', 'limit');
    end if;

    -- 3. This device's lock. From here to commit, this device's calls run one at a time.
    --    A lock only helps if the reads after it see what the previous holder committed, which
    --    is READ COMMITTED. Under a frozen snapshot the limits would be counted on stale rows,
    --    so that is refused outright, as the fault in the setup that it would be.
    if current_setting('transaction_isolation') not in ('read committed', 'read uncommitted') then
        raise exception 'report_gym_setup must run at READ COMMITTED isolation, not %',
            current_setting('transaction_isolation')
            using errcode = 'invalid_transaction_state';
    end if;
    perform pg_advisory_xact_lock(hashtextextended('gym_reports:device:' || p_device_id::text, 0));

    -- 4. One device reports one board of a gym once (R12). Live rows only: an undone report
    --    does not block.
    if exists (
        select 1 from public.gym_reports r
        where r.gym_id = p_gym_id and r.device_id = p_device_id
          and r.layout_id = p_layout_id and r.angle = p_angle and not r.voided
    ) then
        return jsonb_build_object('result', 'already_sent');
    end if;

    -- 5. The general limits (R12): 5 for this device and 200 for all devices in the last 24
    --    hours. The same numbers and window are in flag_gym_setup(); keep them identical.
    select count(*) into v_recent
    from public.gym_reports r
    where r.device_id = p_device_id and r.created_at > now() - interval '24 hours';
    if v_recent >= 5 then
        return jsonb_build_object('result', 'limit');
    end if;
    --    The lock for all devices, second and last. From here to commit, one report or flag
    --    runs at a time.
    perform pg_advisory_xact_lock(hashtextextended('gym_reports:all', 0));
    select count(*) into v_recent
    from public.gym_reports r
    where r.created_at > now() - interval '24 hours';
    if v_recent >= 200 then
        return jsonb_build_object('result', 'limit');
    end if;

    -- 6. The gym, locked until commit. A closed gym answers like one that does not exist, and
    --    neither is logged.
    select g.state, g.boards into v_gym
    from public.gyms g
    where g.id = p_gym_id
    for update;
    if not found or v_gym.state = 'closed' then
        return jsonb_build_object('result', 'unknown_gym');
    end if;

    -- 7. A further board? That is: the gym lists boards (it is reported or confirmed, which
    --    the row check ties to a list that is not empty) and none of them is of this board
    --    type. Then, and only then, it matters who the caller is and how many have been added.
    --    (The casts are safe: the row check lets no entry in without a whole-number board id.)
    v_user_id := auth.uid();
    if v_gym.state in ('reported', 'confirmed')
       and not exists (
           select 1 from jsonb_array_elements(v_gym.boards) as t(e)
           where (t.e ->> 'layout_id')::int = p_layout_id
       ) then
        -- Signed in (R8, KTD6): the account as it is NOW, not as the token describes it. Each
        -- test refuses on null, so a column that says nothing never reads as "allowed".
        if v_user_id is null or not exists (
            select 1 from auth.users u
            where u.id = v_user_id
              and u.is_anonymous is false
              and u.deleted_at is null
              and (u.banned_until is null or u.banned_until <= now())
              and u.email_confirmed_at is not null
        ) then
            return jsonb_build_object('result', 'sign_in_needed',
                                      'state', v_gym.state, 'boards', v_gym.boards);
        end if;
        -- The limits on further boards (R13): 1 for this account and 20 for all accounts in
        -- the last 24 hours, counted under the all-devices lock taken in step 5.
        select count(*) into v_recent
        from public.gym_reports r
        where r.further and r.user_id = v_user_id and r.created_at > now() - interval '24 hours';
        if v_recent >= 1 then
            return jsonb_build_object('result', 'limit',
                                      'state', v_gym.state, 'boards', v_gym.boards);
        end if;
        select count(*) into v_recent
        from public.gym_reports r
        where r.further and r.created_at > now() - interval '24 hours';
        if v_recent >= 20 then
            return jsonb_build_object('result', 'limit',
                                      'state', v_gym.state, 'boards', v_gym.boards);
        end if;
        v_further := true;
    end if;

    -- 8. ONE conditional update decides (KTD5), and whether it changed a row is what the log
    --    records. It changes the gym in exactly two cases:
    --      • the gym is unconfirmed: it becomes reported, with this board as its list;
    --      • this is a further board (step 7 passed) and the gym is reported or confirmed with
    --        no entry of this board type: the board is added, and the state stays.
    --    In every other case, a gym that lists this board type above all, it matches no row.
    --    The new list is built from the row's own value in the same statement, with the new
    --    entry put in its place in the one order of the list (KTD2).
    --    Then the log row. The two stand or fall together: the block is a savepoint, so if the
    --    insert fails the update is undone with it.
    v_entry := jsonb_build_object('layout_id', p_layout_id, 'angle', p_angle,
                                  'hold_sets', v_hold_sets, 'state', 'reported');
    loop
        begin
            update public.gyms g
            set state  = case when g.state = 'unconfirmed' then 'reported' else g.state end,
                boards = (
                    select jsonb_agg(t.e order by (t.e ->> 'layout_id')::int, (t.e ->> 'angle')::int desc)
                    from jsonb_array_elements(g.boards || jsonb_build_array(v_entry)) as t(e)
                )
            where g.id = p_gym_id
              and (g.state = 'unconfirmed'
                   or (v_further
                       and g.state in ('reported', 'confirmed')
                       and not exists (
                           select 1 from jsonb_array_elements(g.boards) as t(e)
                           where (t.e ->> 'layout_id')::int = p_layout_id
                       )))
            returning g.state, g.boards into v_state, v_boards;
            v_applied := found;

            insert into public.gym_reports
                (gym_id, device_id, user_id, layout_id, angle, hold_sets, applied, further)
            values
                (p_gym_id, p_device_id, v_user_id, p_layout_id, p_angle, v_hold_sets,
                 v_applied, v_applied and v_further);
            exit;
        exception
            when unique_violation then
                -- A live row for this gym, device and board appeared after check 4. Under the
                -- locks that takes a writer outside these functions (the owner un-voiding a row
                -- by hand). Answer as check 4 would have; the gym is as it was. Any OTHER unique
                -- violation is a fault and stays an error, so it cannot pass for "already sent".
                get stacked diagnostics v_violated = constraint_name;
                if v_violated = 'gym_reports_live_gym_device_board_key' then
                    return jsonb_build_object('result', 'already_sent');
                end if;
                raise;
            when foreign_key_violation then
                -- The caller's user id is not in auth.users: a token outlives a deleted
                -- account by up to an hour. The gym row is locked, so the only reference that
                -- can fail is the user's: once, not twice.
                if v_user_id is null then
                    raise;
                end if;
                -- A further board is never stored without the account that added it (KTD6).
                -- Step 7 found the account, so it was deleted in the instant since; the board
                -- just added is gone again with the savepoint.
                if v_further then
                    return jsonb_build_object('result', 'sign_in_needed',
                                              'state', v_gym.state, 'boards', v_gym.boards);
                end if;
                -- A first board, or a report that changes nothing: keep the report, drop the
                -- link, as before.
                v_user_id := null;
        end;
    end loop;

    if v_applied then
        return jsonb_build_object('result', 'applied', 'state', v_state, 'boards', v_boards);
    end if;
    return jsonb_build_object('result', 'already_known', 'state', v_gym.state, 'boards', v_gym.boards);
end;
$$;

-- Reset, then grant (see the header). `anon` is deliberate: reporting a gym's first board needs
-- no account (R6). What a caller without one cannot do is decided inside the function.
revoke all on function public.report_gym_setup(text, uuid, int, int, int[])
    from public, anon, authenticated;
grant execute on function public.report_gym_setup(text, uuid, int, int, int[])
    to anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- flag_gym_setup: "what this gym lists is not correct". Stores one row for the owner and
-- changes nothing anyone sees (R17). Returns one jsonb object:
--   {"result": "sent"}           stored
--   {"result": "already_sent"}   this device has flagged this gym (for good: also once resolved)
--   {"result": "limit"}          over a limit, or flags are paused
--   {"result": "invalid"}        an argument is missing or is not something the app supports
--   {"result": "unknown_gym"}    no such gym, or it is closed
--   {"result": "no_setup"}       the gym lists no board to flag (the caller then reports instead)
--
-- The row keeps every board the gym lists as the call commits (`listed_boards`), built here
-- from the gym's row and never from an argument (KTD11).
--
-- A suggested setup is optional. With no board and no angle the flag carries none, and hold
-- sets on their own are refused: they belong to no board. With either a board or an angle, the
-- two and the hold sets follow exactly the rule of a report (gym_setup_is_valid).
--
-- The board the flag is about (`p_about_layout_id`, `p_about_angle`) is optional too: both or
-- neither. Given, it must be a board and angle the app supports. It is NOT checked against the
-- gym's list: the list on the caller's device may be older than the gym's row, and a flag
-- about a board the owner removed this morning is still worth reading next to the snapshot.
--
-- The note is free text from anyone, read by the owner in a terminal. It is made one plain
-- line: characters that drive a terminal or reorder a line (C0 and C1 controls, DEL, the
-- bidirectional embedding, override and isolate marks) are removed, every run of white space,
-- line breaks included, becomes one space, the ends are trimmed, and what is left is cut to 280
-- characters. Nothing left means no note. Letters, accents, emoji and the joiners inside them
-- are kept. A note of more than 4000 bytes is not cleaned at all: the call answers "invalid".
-- The app's field stops at 280 characters, so only a caller that is not the app can send one.
-- The app starts the note of some flags with a fixed sentence ("Board gone or gym closed.", or
-- one that marks the flag as reporting a board the gym lacks); that is the app's wording and
-- nothing here reads it.
--
-- Same order of checks, same two locks and same limits as report_gym_setup(), counted over
-- gym_flags, so reports and flags each have their own 5 and 200. Every stored flag counts,
-- resolved or not. The gym row is read FOR SHARE: the list stored as "listed" is the one the
-- gym has when this call commits.
create or replace function public.flag_gym_setup(
    p_gym_id          text,
    p_device_id       uuid,
    p_layout_id       int   default null,
    p_angle           int   default null,
    p_hold_sets       int[] default null,
    p_note            text  default null,
    p_about_layout_id int   default null,
    p_about_angle     int   default null
)
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_hold_sets int[];
    v_note      text;
    v_open      boolean;
    v_recent    int;
    v_gym       record;
    v_user_id   uuid;
    v_violated  text;
begin
    -- 1. Arguments. Before anything is read.
    if p_gym_id is null or p_device_id is null then
        return jsonb_build_object('result', 'invalid');
    end if;
    if p_layout_id is null and p_angle is null then
        if coalesce(cardinality(p_hold_sets), 0) > 0 then
            return jsonb_build_object('result', 'invalid');
        end if;
    elsif public.gym_setup_is_valid(p_layout_id, p_angle, p_hold_sets) is not true then
        return jsonb_build_object('result', 'invalid');
    end if;
    -- The board the flag is about: a board and angle the app supports, or neither. Half a pair
    -- fails here, because the helper answers false for a null board or angle.
    if p_about_layout_id is not null or p_about_angle is not null then
        if public.gym_setup_is_valid(p_about_layout_id, p_about_angle, null) is not true then
            return jsonb_build_object('result', 'invalid');
        end if;
    end if;
    -- The note is the one argument whose size the caller chooses. An oversized one is refused
    -- by its byte length, which costs nothing to read, and the cleaning runs here: nothing
    -- that grows with what a caller sends may run under the locks below, where it would hold
    -- up every other report and flag. 4000 bytes is far above 280 characters of any script.
    if octet_length(p_note) > 4000 then
        return jsonb_build_object('result', 'invalid');
    end if;
    select array_agg(distinct s.id order by s.id) into v_hold_sets
    from unnest(p_hold_sets) as s(id);
    -- The note, as one plain line (see above). Controls first, so that white space on either
    -- side of a removed character collapses to one space.
    v_note := regexp_replace(
        p_note, '[\u0001-\u0008\u000e-\u001f\u007f-\u0084\u0086-\u009f\u202a-\u202e\u2066-\u2069]', '', 'g');
    v_note := regexp_replace(v_note, '[ \u0009-\u000d\u0085\u2028\u2029]+', ' ', 'g');
    v_note := nullif(btrim(left(btrim(v_note), 280)), '');

    -- 2. Paused? A missing settings row reads as paused.
    select s.flags_open into v_open from public.gym_report_settings s where s.id;
    if v_open is not true then
        return jsonb_build_object('result', 'limit');
    end if;

    -- 3. This device's lock: the same key as in report_gym_setup(), under the same condition.
    if current_setting('transaction_isolation') not in ('read committed', 'read uncommitted') then
        raise exception 'flag_gym_setup must run at READ COMMITTED isolation, not %',
            current_setting('transaction_isolation')
            using errcode = 'invalid_transaction_state';
    end if;
    perform pg_advisory_xact_lock(hashtextextended('gym_reports:device:' || p_device_id::text, 0));

    -- 4. One device flags one gym once (R17).
    if exists (
        select 1 from public.gym_flags f
        where f.gym_id = p_gym_id and f.device_id = p_device_id
    ) then
        return jsonb_build_object('result', 'already_sent');
    end if;

    -- 5. The limits, over flags only. Identical to report_gym_setup()'s general limits, and the
    --    lock for all devices is the same key, taken at the same point.
    select count(*) into v_recent
    from public.gym_flags f
    where f.device_id = p_device_id and f.created_at > now() - interval '24 hours';
    if v_recent >= 5 then
        return jsonb_build_object('result', 'limit');
    end if;
    perform pg_advisory_xact_lock(hashtextextended('gym_reports:all', 0));
    select count(*) into v_recent
    from public.gym_flags f
    where f.created_at > now() - interval '24 hours';
    if v_recent >= 200 then
        return jsonb_build_object('result', 'limit');
    end if;

    -- 6. The gym. Only a gym that lists a board has something to flag. (`boards` is always a
    --    list: the row check sees to that.)
    select g.state, g.boards into v_gym
    from public.gyms g
    where g.id = p_gym_id
    for share;
    if not found or v_gym.state = 'closed' then
        return jsonb_build_object('result', 'unknown_gym');
    end if;
    if jsonb_array_length(v_gym.boards) = 0 then
        return jsonb_build_object('result', 'no_setup');
    end if;

    -- 7. The flag, with the gym's whole list as it stands. The unique constraint and the user
    --    reference are handled as in report_gym_setup(): a flag is kept without its account.
    v_user_id := auth.uid();
    loop
        begin
            insert into public.gym_flags
                (gym_id, device_id, user_id, listed_boards, about_layout_id, about_angle,
                 suggested_layout_id, suggested_angle, suggested_hold_sets, note)
            values
                (p_gym_id, p_device_id, v_user_id, v_gym.boards, p_about_layout_id, p_about_angle,
                 p_layout_id, p_angle, v_hold_sets, v_note);
            exit;
        exception
            when unique_violation then
                get stacked diagnostics v_violated = constraint_name;
                if v_violated = 'gym_flags_gym_device_key' then
                    return jsonb_build_object('result', 'already_sent');
                end if;
                raise;
            when foreign_key_violation then
                if v_user_id is null then
                    raise;
                end if;
                v_user_id := null;
        end;
    end loop;

    return jsonb_build_object('result', 'sent');
end;
$$;

revoke all on function public.flag_gym_setup(text, uuid, int, int, int[], text, int, int)
    from public, anon, authenticated;
grant execute on function public.flag_gym_setup(text, uuid, int, int, int[], text, int, int)
    to anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- Account deletion: no change needed. public.delete_user() deletes auth.users for the caller;
-- `user_id` in both logs is SET NULL, so the records stay and the link goes. A further board
-- such an account added stays listed, and its log row keeps the `further` mark.
--
-- Manual steps (no SQL equivalent), in this order ("Rollout" in docs/gym-directory.md has them
-- in full):
--   0. BEFORE applying, in the SQL Editor: the tables gyms, gym_reports, gym_flags and
--      gym_report_settings do not exist, and no function is named report_gym_setup,
--      flag_gym_setup, gym_setup_is_valid, gym_boards_are_valid or gym_state_fits_boards. Any
--      of them present is a stop (the guard at the top catches the commonest case, not every
--      one). auth.users has the columns is_anonymous, banned_until, deleted_at and
--      email_confirmed_at. "Confirm email" is ON in the project's sign-in settings: the bar
--      for further boards rests on it.
--   1. Apply this migration to the Supabase project (SQL Editor → paste + Run, or
--      `supabase db push`), from a branch that has THIS version of the file.
--   2. Run the signed-out smoke test in docs/gym-directory.md with the PUBLIC key BEFORE the app
--      that calls these functions ships: a select on gyms works, a select on gym_reports,
--      gym_flags and gym_report_settings is refused, and both functions answer "invalid" for a
--      board that does not exist and write nothing. A valid board with a gym id that does not
--      exist answers "unknown_gym": that call runs every check and both locks on the hosted
--      project and still writes nothing, which "invalid" (the first check) does not.
--   3. Seed the table: `scripts/sync_gyms.py push --apply`.
--
-- To stop intake at once (what `gym_admin.py pause` does), as the service role or in the SQL
-- Editor:
--     update public.gym_report_settings set reports_open = false, flags_open = false;
-- ─────────────────────────────────────────────────────────────────────────────
