-- 0019_gyms.sql
-- The gym directory's state moves into the database, and a climber can say which board a gym
-- has (docs/plans/2026-12-14-002-feat-gym-setup-reports-plan.md, U1; docs/gym-directory.md).
--
-- Four tables and two functions:
--   • gyms                — one row per gym. The gym file (gym-data/gyms.json) stays master of
--                           identity, place and pin; THIS table is master of `state`, the setup
--                           (`layout_id`, `angle`, `hold_sets`) and `reported_at` (KTD1). Public
--                           read of every gym that is not closed.
--   • gym_reports         — append-only log of every accepted call to report_gym_setup(): what
--                           was sent, whether it became the gym's setup (`applied`), and whether
--                           the owner later undid it (`voided`).
--   • gym_flags           — one row per "this is not correct": the setup that was listed, the
--                           suggested one, a short note, open or resolved.
--   • gym_report_settings — one row, two switches: are reports open, are flags open.
--   • report_gym_setup()  — a climber's board becomes the setup of a gym that has none.
--   • flag_gym_setup()    — a climber says a listed setup is wrong. Changes nothing anyone sees.
--
-- ⚠️ THE SCHEMA'S FIRST FUNCTIONS A SIGNED-OUT CALLER MAY EXECUTE, and its first write path for
-- one. Every earlier function is granted to `authenticated` only. These two are granted to
-- `anon` as well, on purpose: a climber reports without an account (R2). What makes that safe:
--   1. The functions are the ONLY client write path. This migration revokes every table
--      privilege on the two logs and the settings row from anon and authenticated, and
--      everything but SELECT on gyms. RLS is on for all four as a second layer, with a single
--      policy (the public read). No client can insert, update or delete a row directly.
--   2. A caller decides very little. A report can only turn an UNCONFIRMED gym into a REPORTED
--      one, with a board and angle the app supports. It can never change a gym that already has
--      a setup (first report wins, by one conditional UPDATE), never touch a name, place or
--      pin, and never confirm, close or add a gym. A flag changes nothing but its own row.
--   3. Every argument is checked before anything is read or written: the board and angle
--      against the app's registry and the hold sets by count and range (gym_setup_is_valid).
--      The device id is a `uuid`, so anything else is refused by the type. The note is the one
--      free text, and it is cleaned instead of trusted: control characters out, 280 characters
--      at most. Nothing a caller sends reaches a query as text: there is no dynamic SQL.
--   4. Volume is bounded inside Postgres: one report and one flag per device and gym, 5 of
--      each per device per 24 hours, 200 of each for all devices per 24 hours, counted under
--      advisory locks so simultaneous calls cannot each see room. The device id is a random
--      UUID the browser keeps. It is NOT a secret and a determined sender can rotate it, so
--      the all-devices limit is the real ceiling: at worst 200 unconfirmed gyms a day show a
--      wrong board, labelled "Reported by a climber", until the owner pauses intake (one UPDATE
--      of gym_report_settings) and undoes the burst. No captcha and no sign-in: that trade is
--      the owner's decision (KTD5).
--   5. The functions answer with what is already public and nothing else: a gym's listed
--      setup. Never a log row, a device id or a user id, and a closed gym answers exactly like
--      one that does not exist.
--   6. The form of 0007 and 0017: SECURITY DEFINER with `search_path = ''`, every object
--      schema-qualified, execute revoked from PUBLIC before the grants.
--   7. Every outcome a client must tell apart is a returned value, never a raised error, so a
--      client cannot be made to mistake a refusal for an outage or the other way round.
--
-- The owner's work (confirm, correct, undo, close, reopen, resolve, pause) is done from scripts
-- with the service-role key, as catalog and beta moderation are (KTD16). No policy or function
-- here reads an admin claim.
--
-- Privileges are stated in full instead of being left to the project's defaults: for every
-- object below, first REVOKE whatever the defaults handed out, then GRANT exactly what is
-- meant. The end state is the same on a project whose defaults grant everything to anon and
-- authenticated (Supabase's long-standing behaviour) and on one whose defaults grant nothing.
--
-- Reuses public.set_updated_at() from 0002 (do NOT redefine it here).
--
-- NOTE on statement order: tables → RLS and privileges → the validation helper → the two
-- functions. The helper is `language sql`, validated when created, and the functions call it.

-- ─────────────────────────────────────────────────────────────────────────────
-- gyms: mirrors the record of gym-data/gyms.json in snake_case (scripts/gym_lib.py), without
-- `boardName` and hold-set names, which the app and the scripts derive from their registries
-- (KTD9). `id` is the file's frozen id (gym-0001 upward); nothing here mints one.
--
-- The three checks keep `state` and the setup in step, whoever writes:
--   • a reported or confirmed gym has a layout and an angle (hold sets may be unknown);
--   • an unconfirmed or closed gym has no part of a setup left.
-- `hold_sets` is the ids of the board's hold sets that are on the wall, sorted, or null for
-- "not known" (KTD6). report_gym_setup() stores it sorted and without duplicates; the owner's
-- scripts are expected to do the same. `reported_at` is when a climber's report became the setup.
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
    led          boolean,
    state        text             not null default 'unconfirmed',
    layout_id    int,
    angle        int,
    hold_sets    int[],
    reported_at  timestamptz,
    updated_at   timestamptz      not null default now(),

    constraint gyms_state_known
        check (state in ('unconfirmed', 'reported', 'confirmed', 'closed')),
    constraint gyms_listed_has_setup
        check (state not in ('reported', 'confirmed')
               or (layout_id is not null and angle is not null)),
    constraint gyms_unlisted_has_no_setup
        check (state not in ('unconfirmed', 'closed')
               or (layout_id is null and angle is null and hold_sets is null))
);

comment on table public.gyms is
    'Gym directory. Identity, place and pin are pushed from gym-data/gyms.json; state, setup and reported_at are mastered here and changed only by report_gym_setup() and the owner''s scripts. Public read of rows that are not closed; no client write.';

-- Server-authoritative updated_at, as on every synced table since 0002.
drop trigger if exists gyms_set_updated_at on public.gyms;
create trigger gyms_set_updated_at
    before insert or update on public.gyms
    for each row execute function public.set_updated_at();

-- ─────────────────────────────────────────────────────────────────────────────
-- gym_reports: the log. One row for every call to report_gym_setup() that got as far as a gym
-- that exists and is not closed, whether or not it became the gym's setup. Rows are never
-- deleted (R25): an undo sets `voided`, which is what lets the device report that gym again.
--
-- `user_id` is SET NULL on account deletion: the record stays, the link goes (KTD2). `gym_id`
-- has no ON DELETE action on purpose: a gym with a log cannot be deleted.
create table if not exists public.gym_reports (
    id         bigint      generated always as identity primary key,
    gym_id     text        not null references public.gyms (id),
    device_id  uuid        not null,
    user_id    uuid        references auth.users (id) on delete set null,
    layout_id  int         not null,
    angle      int         not null,
    hold_sets  int[],
    applied    boolean     not null,
    voided     boolean     not null default false,
    created_at timestamptz not null default now()
);

comment on table public.gym_reports is
    'Append-only log of climber reports of a gym''s setup. applied = it became the gym''s setup; voided = the owner undid it. Written only by report_gym_setup(); no client access.';

-- R16: one device reports one gym once. Over live rows only, so an undone report frees its
-- device. Also what the "already sent" check in report_gym_setup() reads.
create unique index if not exists gym_reports_live_gym_device_key
    on public.gym_reports (gym_id, device_id)
    where not voided;
-- The two 24-hour counts in report_gym_setup(): one device's rows, and everyone's.
create index if not exists gym_reports_device_created_idx
    on public.gym_reports (device_id, created_at);
create index if not exists gym_reports_created_idx
    on public.gym_reports (created_at);

-- ─────────────────────────────────────────────────────────────────────────────
-- gym_flags: "this is not correct". `listed_*` is the setup the gym showed when the flag was
-- taken, so a flag still reads right after the owner has corrected the gym. `suggested_*` and
-- `note` are optional. A flag is open until the owner sets `resolved`. One per device and gym,
-- for good (R16): resolving a flag does not let its device send another.
create table if not exists public.gym_flags (
    id                  bigint      generated always as identity primary key,
    gym_id              text        not null references public.gyms (id),
    device_id           uuid        not null,
    user_id             uuid        references auth.users (id) on delete set null,
    listed_layout_id    int         not null,
    listed_angle        int         not null,
    listed_hold_sets    int[],
    suggested_layout_id int,
    suggested_angle     int,
    suggested_hold_sets int[],
    note                text,
    resolved            boolean     not null default false,
    created_at          timestamptz not null default now(),

    constraint gym_flags_gym_device_key unique (gym_id, device_id)
);

comment on table public.gym_flags is
    'Climber flags on a gym''s listed setup, for the owner to review. Written only by flag_gym_setup(); no client access. A flag never changes a gym.';

-- The two 24-hour counts in flag_gym_setup().
create index if not exists gym_flags_device_created_idx
    on public.gym_flags (device_id, created_at);
create index if not exists gym_flags_created_idx
    on public.gym_flags (created_at);

-- ─────────────────────────────────────────────────────────────────────────────
-- gym_report_settings: the pause switches (R24), in a table only the service role can write,
-- not a custom GUC a session could set for itself (the lesson of 0011's webhook config). The
-- boolean primary key with `check (id)` allows exactly one row.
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
-- gym_setup_is_valid: what the app supports (KTD8, R19), in ONE place for both functions, so a
-- flag's suggested setup cannot drift from a report's. True when the board and angle are a pair
-- the app has and the hold sets are null or a plain list of at most 12 ids from 1 to 99 with no
-- null in it. Any null board or angle is false.
--
-- The pairs mirror web/src/board/boards.ts (`BOARDS[].angles`) and `BOARDS` in
-- scripts/gym_lib.py:
--   layout 2  MoonBoard 2016           40°, 25°
--   layout 3  MoonBoard 2024           40°, 25°
--   layout 4  MoonBoard Masters 2017   40°, 25°
--   layout 5  MoonBoard Masters 2019   40°, 25°
--   layout 6  Mini MoonBoard 2020      40°
--   layout 7  Mini MoonBoard 2025      40°
-- When the app gains a board or an angle, a new migration replaces this one function.
--
-- Hold-set ids are not checked against the board: the app shows only the ids its registry has
-- for that board and ignores the rest (KTD8). The count is taken before duplicates are dropped,
-- which also bounds the work a caller can ask for.
--
-- Private: called by the two functions as their owner, executable by no client role.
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

revoke all on function public.gym_setup_is_valid(int, int, int[]) from public, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- report_gym_setup: "this gym has this board". Returns one jsonb object:
--   {"result": "applied"       , "state", "layout_id", "angle", "hold_sets"}  it is the gym's setup now
--   {"result": "already_known" , "state", "layout_id", "angle", "hold_sets"}  the gym had one; nothing changed
--   {"result": "already_sent"}   this device has reported this gym
--   {"result": "limit"}          over a limit, or reports are paused
--   {"result": "invalid"}        an argument is missing or is not something the app supports
--   {"result": "unknown_gym"}    no such gym, or it is closed
-- The setup in the first two is the gym's LISTED setup, which is public (`hold_sets` is null or
-- a sorted list). Nothing is raised for any of these; only a device id that is not a UUID is,
-- by its type, before the function runs.
--
-- The order of the checks is the plan's flowchart and is part of the contract: invalid, then
-- paused, then already sent, then the limits, then the gym. So a call that will be refused costs
-- as little as possible, and an unknown gym uses none of the limit.
--
-- What counts toward the two 24-hour limits is every row in gym_reports from that window:
--   • a report that did NOT apply counts (it was accepted and logged, and the limits bound the
--     log's growth, not only what the map shows);
--   • a VOIDED report counts (an undo must not hand a junk burst a fresh allowance; the row
--     only stops blocking its device from reporting that one gym again).
-- A refused call writes no row and so uses nothing.
--
-- Concurrency. The counts and the "already sent" check are plain reads, so each is taken under
-- a transaction-level advisory lock, as enforce_beta_pending_cap() in 0011 takes its one:
--   • the DEVICE's lock, before the device's own checks (already sent, its 5 a day). One
--     device's calls then run one at a time, and each sees what the one before it committed;
--   • the lock for ALL devices (one fixed key), before the all-devices count. From there to
--     commit, one report or flag runs at a time, which also settles "first report wins"
--     between devices. Only a call that passed the device's own checks takes it, so a device
--     that repeats itself or is over its limit never queues the others.
-- ALWAYS in that order, and flag_gym_setup() takes the same two keys the same way. A call
-- waiting for the second lock holds only its own device's lock, which no other device's call
-- asks for, so they cannot deadlock. All of this relies on READ COMMITTED, the default, where
-- every statement in a volatile function takes a fresh snapshot; both functions check for it
-- and raise at any other level (a fault in the setup, not an answer for a client).
-- The owner's scripts do not take these locks, so the gym row is read FOR UPDATE: an owner
-- change to that gym either committed before and is what this call sees, or waits for it.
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
    v_applied   boolean;
    v_violated  text;
begin
    -- 1. Arguments. Before anything is read. (`is not true`, so that a null from the check
    --    could never read as "valid".)
    if p_gym_id is null or p_device_id is null
       or public.gym_setup_is_valid(p_layout_id, p_angle, p_hold_sets) is not true then
        return jsonb_build_object('result', 'invalid');
    end if;
    -- Stored sorted and without duplicates (KTD6). An empty list says nothing: null.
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

    -- 4. One device reports one gym once (R16). Live rows only: an undone report does not block.
    if exists (
        select 1 from public.gym_reports r
        where r.gym_id = p_gym_id and r.device_id = p_device_id and not r.voided
    ) then
        return jsonb_build_object('result', 'already_sent');
    end if;

    -- 5. The limits (R17, R18): 5 for this device and 200 for all devices in the last 24 hours.
    --    The same numbers and window are in flag_gym_setup(); keep them identical.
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
    select g.state, g.layout_id, g.angle, g.hold_sets into v_gym
    from public.gyms g
    where g.id = p_gym_id
    for update;
    if not found or v_gym.state = 'closed' then
        return jsonb_build_object('result', 'unknown_gym');
    end if;

    -- 7. First report wins (KTD4): ONE conditional update decides, and whether it changed a row
    --    is what the log records. Then the log row. The two stand or fall together: the block
    --    is a savepoint, so if the insert fails the update is undone with it.
    v_user_id := auth.uid();
    loop
        begin
            update public.gyms g
            set state       = 'reported',
                layout_id   = p_layout_id,
                angle       = p_angle,
                hold_sets   = v_hold_sets,
                reported_at = now()
            where g.id = p_gym_id
              and g.state = 'unconfirmed';
            v_applied := found;

            insert into public.gym_reports
                (gym_id, device_id, user_id, layout_id, angle, hold_sets, applied)
            values
                (p_gym_id, p_device_id, v_user_id, p_layout_id, p_angle, v_hold_sets, v_applied);
            exit;
        exception
            when unique_violation then
                -- A live row for this gym and device appeared after check 4. Under the locks
                -- that takes a writer outside these functions (the owner un-voiding a row by
                -- hand). Answer as check 4 would have; the gym is as it was. Any OTHER unique
                -- violation is a fault and stays an error, so it cannot pass for "already sent".
                get stacked diagnostics v_violated = constraint_name;
                if v_violated = 'gym_reports_live_gym_device_key' then
                    return jsonb_build_object('result', 'already_sent');
                end if;
                raise;
            when foreign_key_violation then
                -- A token outlives a deleted account by up to an hour, and its user id is no
                -- longer in auth.users. Keep the report, drop the link. The gym row is locked,
                -- so the only reference that can fail is the user's: once, not twice.
                if v_user_id is null then
                    raise;
                end if;
                v_user_id := null;
        end;
    end loop;

    if v_applied then
        return jsonb_build_object(
            'result', 'applied', 'state', 'reported',
            'layout_id', p_layout_id, 'angle', p_angle, 'hold_sets', v_hold_sets);
    end if;
    return jsonb_build_object(
        'result', 'already_known', 'state', v_gym.state,
        'layout_id', v_gym.layout_id, 'angle', v_gym.angle, 'hold_sets', v_gym.hold_sets);
end;
$$;

-- Reset, then grant (see the header). `anon` is deliberate: reporting needs no account (R2).
revoke all on function public.report_gym_setup(text, uuid, int, int, int[])
    from public, anon, authenticated;
grant execute on function public.report_gym_setup(text, uuid, int, int, int[])
    to anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- flag_gym_setup: "this gym's listed setup is not correct". Stores one row for the owner and
-- changes nothing anyone sees (R15). Returns one jsonb object:
--   {"result": "sent"}           stored
--   {"result": "already_sent"}   this device has flagged this gym (for good: also once resolved)
--   {"result": "limit"}          over a limit, or flags are paused
--   {"result": "invalid"}        an argument is missing or is not something the app supports
--   {"result": "unknown_gym"}    no such gym, or it is closed
--   {"result": "no_setup"}       the gym has no setup to flag (the caller then reports instead, KTD11)
--
-- A suggested setup is optional. With no board and no angle the flag carries none, and hold
-- sets on their own are refused: they belong to no board. With either a board or an angle, the
-- two and the hold sets follow exactly the rule of a report (gym_setup_is_valid).
--
-- The note is free text from anyone, read by the owner in a terminal. It is made one plain
-- line: characters that drive a terminal or reorder a line (C0 and C1 controls, DEL, the
-- bidirectional embedding, override and isolate marks) are removed, every run of white space,
-- line breaks included, becomes one space, the ends are trimmed, and what is left is cut to 280
-- characters. Nothing left means no note. Letters, accents, emoji and the joiners inside them
-- are kept. A note of more than 4000 bytes is not cleaned at all: the call answers "invalid".
-- The app's field stops at 280 characters, so only a caller that is not the app can send one.
--
-- Same order of checks, same two locks and same limits as report_gym_setup(), counted over
-- gym_flags, so reports and flags each have their own 5 and 200. Every stored flag counts,
-- resolved or not. The gym row is read FOR SHARE: the setup stored as "listed" is the one the
-- gym has when this call commits.
create or replace function public.flag_gym_setup(
    p_gym_id    text,
    p_device_id uuid,
    p_layout_id int   default null,
    p_angle     int   default null,
    p_hold_sets int[] default null,
    p_note      text  default null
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
        p_note, '[\u0001-\u0008\u000e-\u001f\u007f-\u0084\u0086-\u009f‪-‮⁦-⁩]', '', 'g');
    v_note := regexp_replace(v_note, '[ \u0009-\u000d\u0085  ]+', ' ', 'g');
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

    -- 4. One device flags one gym once (R16).
    if exists (
        select 1 from public.gym_flags f
        where f.gym_id = p_gym_id and f.device_id = p_device_id
    ) then
        return jsonb_build_object('result', 'already_sent');
    end if;

    -- 5. The limits (R17, R18), over flags only. Identical to report_gym_setup(), and the lock
    --    for all devices is the same key, taken at the same point.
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

    -- 6. The gym. Only a reported or confirmed gym has a setup to flag.
    select g.state, g.layout_id, g.angle, g.hold_sets into v_gym
    from public.gyms g
    where g.id = p_gym_id
    for share;
    if not found or v_gym.state = 'closed' then
        return jsonb_build_object('result', 'unknown_gym');
    end if;
    if v_gym.state not in ('reported', 'confirmed') then
        return jsonb_build_object('result', 'no_setup');
    end if;

    -- 7. The flag. The unique constraint and the user reference are handled as in
    --    report_gym_setup().
    v_user_id := auth.uid();
    loop
        begin
            insert into public.gym_flags
                (gym_id, device_id, user_id, listed_layout_id, listed_angle, listed_hold_sets,
                 suggested_layout_id, suggested_angle, suggested_hold_sets, note)
            values
                (p_gym_id, p_device_id, v_user_id, v_gym.layout_id, v_gym.angle, v_gym.hold_sets,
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

revoke all on function public.flag_gym_setup(text, uuid, int, int, int[], text)
    from public, anon, authenticated;
grant execute on function public.flag_gym_setup(text, uuid, int, int, int[], text)
    to anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- Account deletion: no change needed. public.delete_user() deletes auth.users for the caller;
-- `user_id` in both logs is SET NULL, so the records stay and the link goes.
--
-- Manual steps (no SQL equivalent), in this order (the plan's Rollout):
--   1. Apply this migration to the Supabase project (SQL Editor → paste + Run, or
--      `supabase db push`). It is safe to run twice.
--   2. Run the signed-out smoke test in docs/gym-directory.md with the PUBLIC key BEFORE the app
--      that calls these functions ships: a select on gyms works, a select on gym_reports,
--      gym_flags and gym_report_settings is refused, and both functions answer "invalid" for a
--      board that does not exist and write nothing. Worth adding: a valid board with a gym id
--      that does not exist answers "unknown_gym". That call runs every check and both locks on
--      the hosted project and still writes nothing, which "invalid" (the first check) does not.
--   3. Seed the table: `scripts/sync_gyms.py push --apply`.
--
-- To stop intake at once (what `gym_admin.py pause` does), as the service role or in the SQL
-- Editor:
--     update public.gym_report_settings set reports_open = false, flags_open = false;
-- ─────────────────────────────────────────────────────────────────────────────
