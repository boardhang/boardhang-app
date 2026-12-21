-- 0021_logbook_import_jobs.sql
-- Logbook import from a MoonBoard login, the first of two files: who may ask for an import, the
-- switches, the import request with its sealed login, and what a signed-in person may call.
--
-- What it is for. Boardhang asks an invited person for their MoonBoard login, seals it in the
-- browser with a public key, and queues an import request. An import service picks up the
-- request and reports back, and the person follows the request's status. The database never
-- holds the login in a form it could read, and it holds the sealed form only while the request
-- waits.
--
-- Five tables, one column and ten functions:
--   • logbook_import_config  — one row.
--       enabled          the master switch. Created OFF.
--       line_stopped,    while set, nothing is picked up from the line of waiting requests.
--       stop_reason      Requests are still accepted, and wait.
--       service_user_id  the account the import service signs in as. A plain id and NOT a
--                        foreign key, so deleting that account can never delete this row.
--       webhook_url      where the owner is pinged. Empty means no ping.
--       last_sweep_at    when the scheduled sweep last ran. The import counts as switched off
--                        when that is more than 15 minutes ago, or never.
--       stale_ping_at    when the owner was last told that the sweep is not running.
--       key_id           the id of the public key a request must be sealed under.
--   • logbook_import_access  — the invite list. One row per invited account, keyed on
--                              profiles (id) so the dashboard's row picker finds a person by
--                              handle. The owner adds and removes rows by hand.
--   • logbook_import_jobs    — one row per import request: who asked, when, its status, stage
--                              and code, the counts of a finished import, its timestamps, the
--                              seen mark and a removed-at time. Never the login, never the
--                              MoonBoard username, never a climb. Kept until the account is
--                              deleted.
--   • logbook_import_secrets — the sealed login of a waiting request and nothing else. A row
--                              exists only while its request waits.
--   • logbook_import_waiting — imported climbs on problems the catalog does not have yet.
--                              Created here as a bare table; the second file fills and empties
--                              it.
--   • ascents.imported       — the hidden mark "this climb came from an import". Created here
--                              as a bare column, false on every row; the second file holds the
--                              rule for who may set it. Apply the second file straight after
--                              this one: between the two, a person could set the mark on their
--                              own climbs through the API.
--   • logbook_import_overview()   — everything the screen needs to know, in one answer.
--   • request_logbook_import()    — queues a request together with its sealed login.
--   • cancel_logbook_import()     — cancels the caller's waiting request and deletes its login.
--   • logbook_import_mark_seen()  — the caller has seen how a request ended.
--   • logbook_import_lock_person(), logbook_import_tidy(), logbook_import_is_on(),
--     logbook_import_limits(), logbook_import_ping_owner(), logbook_import_job_json()
--                                 — six private helpers. No client role may execute them.
--
-- NOT YET IN THIS FILE: the functions the import service calls, the scheduled sweep (which runs
-- logbook_import_tidy() and stamps last_sweep_at), the owner pings for a new request, a failure
-- and an expiry, and the live nudge to the person's screen. Until the sweep is here nothing
-- stamps last_sweep_at, so the import is available to nobody, whatever the switch says.
--
-- A REQUEST'S LIFE
--   status  queued     waiting to be picked up. Its sealed login exists.
--           running    picked up. `stage` is signing_in, reading or saving.
--           succeeded  the climbs are saved; `counts` says how many.
--           failed     `code` is login_rejected, login_unclear or service_error.
--           canceled   by the person (`code` is null, and the row is stored as already seen),
--                      or because the invite was taken away (`code` is canceled_by_service).
--           expired    not picked up within 24 hours.
--   Written by this file as it stands: queued (the request), canceled (the cancel, and the tidy
--   when the invite is gone), expired (the tidy), and failed with service_error for a running
--   request that gave no sign of life for 10 minutes (the tidy, which also stops the line with
--   the reason silent_job).
--
-- THE ANSWERS. The app is written against these; change them only together with it.
--
--   logbook_import_overview() returns jsonb, always an object with these nine keys:
--     available       boolean      the caller is invited AND the import is on: the master
--                                  switch is on and the sweep ran in the last 15 minutes
--     open_job        JOB or null  the caller's request that is waiting or running
--     latest_ending   JOB or null  the caller's request that ended last, seen or not
--     paused_until    time or null set while two failed sign-ins pause the caller's requests
--     too_many_until  time or null set while the caller has used up the 5 requests of 24 hours
--     imported_count  integer      the caller's imported climbs that are not deleted
--     waiting_count   integer      the caller's climbs waiting for a problem to be added
--     past_imports    [JOB, …]     the caller's succeeded requests, newest first, at most 50
--     unseen          JOB or null  the caller's request that ended last among those not yet
--                                  marked seen
--   A JOB is an object with the keys id, status, stage, code, counts, created_at, finished_at,
--   removed_at and seen: the columns of those names of the caller's own row. Times are ISO 8601
--   strings. open_job, latest_ending, unseen, past_imports and both counts are returned whatever
--   `available` says, so an open request stays in sight when the switch goes off or the invite
--   goes. A caller with no user id gets available false, both counts 0, an empty list and null
--   for the rest. The function tidies before it answers, so it writes: call it with POST.
--
--   request_logbook_import(p_job_id uuid, p_key_id text, p_sealed text) returns jsonb.
--   The app makes up p_job_id (a random UUID) and sends the same one again when it does not
--   know whether the first call arrived. Checked in exactly this order; the first that applies
--   is the answer:
--     {"result": "ok"}            the caller already has a request with this id. Nothing is
--                                 written and nothing else is looked at.
--     {"result": "not_invited"}   the caller is not on the invite list (or has no user id)
--     {"result": "switched_off"}  the import is not on (see `available`)
--     {"result": "update_app"}    an argument is missing; p_key_id is not the config row's
--                                 key_id; or p_sealed is not what sealing produces, the base64
--                                 text of 512 bytes: 683 characters of A-Z a-z 0-9 + / and one
--                                 closing =
--     {"result": "open_request"}  the caller has a request that is waiting or running
--     {"result": "paused", "until": time}
--                                 two of the caller's requests ended with login_rejected or
--                                 login_unclear within 24 hours of each other; until is 24
--                                 hours after the second
--     {"result": "too_many", "until": time}
--                                 the caller made 5 requests in the last 24 hours; until is
--                                 when there is room for one again
--     {"result": "ok"}            accepted: the request is queued and its sealed login stored
--   One more case answers "update_app": p_job_id is the id of ANOTHER account's request. That is
--   found only at the insert, after every check above. Nothing is written, and the answer is the
--   one a malformed request gets: it does not say whose request the id belongs to.
--
--   cancel_logbook_import(p_job_id uuid) returns jsonb:
--     {"result": "ok"}            the caller's request was waiting; it is canceled now and its
--                                 sealed login is deleted
--     {"result": "not_waiting"}   anything else: running, ended, not the caller's, not there
--
--   logbook_import_mark_seen(p_job_id uuid) returns nothing. When p_job_id is a request of the
--   caller's that has ended, it and every request of the caller's that ended before it are
--   marked seen. Otherwise nothing happens.
--
-- ⚠️ THIS FILE TAKES IN A LOGIN TO ANOTHER SERVICE. What keeps that safe:
--   1. Off until switched on, and off again when unattended. The switch is created off. The
--      promise that a sealed login is gone after 24 hours leans on a scheduled sweep, and the
--      scheduler is switched on by hand, so a sweep that has not run for 15 minutes counts as
--      the switch being off: no new login comes in while nobody is sweeping. The first call
--      that finds this pings the owner, once.
--   2. Invited accounts only, and the invite is the owner's alone. logbook_import_access has
--      row level security on with no policy and every privilege revoked from anon and
--      authenticated, and no function in this file writes it. A person cannot read it, cannot
--      invite themselves and cannot invite anyone else.
--   3. The login arrives sealed and is never read here. The browser seals it with a public key
--      before it is sent; nothing in the database can open it. logbook_import_secrets has row
--      level security on with no policy and every privilege revoked from anon and
--      authenticated, so no caller of the API reads it: not the person it belongs to, not the
--      account the import service signs in as. request_logbook_import() writes the row; no
--      function in this file selects the sealed text or returns it.
--   4. A sealed login exists only while its request waits. It is deleted when the person
--      cancels (by the cancel itself), with the account (by cascade), when the invite is taken
--      away and when the request expires after 24 hours. logbook_import_tidy() enforces the
--      last two and runs at the start of every overview and every request, so the 24 hours
--      hold without the scheduler as long as one signed-in person opens the screen. It also
--      deletes any sealed login it finds beside a request that is not waiting, and any that is
--      itself older than 24 hours.
--   5. The four functions are the only client write path. A signed-in person may SELECT their
--      own rows of logbook_import_jobs and nothing else in the five tables; every other
--      privilege is revoked, and row level security is on for all five as a second layer.
--   6. A caller decides very little. The request id is a `uuid`. The key id must equal the one
--      in the config row. The sealed text must have the one form sealing produces. Nothing else
--      is taken from the caller, no free text is stored, and there is no dynamic SQL.
--   7. Volume is bounded per person: one open request (a unique index under the checks), 5
--      requests in 24 hours whatever their ending, and a pause of 24 hours after two failed
--      sign-ins. The checks run under one lock per person, so two calls at once cannot each
--      see room.
--   8. The answers carry the caller's own request rows and counts and nothing else: never
--      another account's, never the config row's contents, never a sealed login. Cancelling
--      another account's request, or marking it seen, answers exactly like an id that does not
--      exist. Asking under another account's request id is refused with the answer a malformed
--      request gets, and writes nothing.
--   9. Every outcome the app must tell apart is a returned value, never a raised error. The
--      functions raise only for a fault in the setup (a transaction above READ COMMITTED) and
--      for a collision they do not recognise.
--  10. The form of 0019: SECURITY DEFINER with `search_path = ''`, every object
--      schema-qualified, execute revoked from PUBLIC, anon and authenticated before the grant
--      to authenticated. A signed-out caller is refused at the grant.
--  11. The owner ping posts to the address in the config row, which no client can read or
--      write, so no caller can aim it. The messages are fixed sentences with no id and no name
--      in them, and a post that fails is swallowed: it never undoes what the caller did.
--
-- Privileges are stated in full for anon, authenticated and PUBLIC: for every object below,
-- first REVOKE whatever the project's defaults handed out, then GRANT exactly what is meant.
-- The service role is left as the project has it. Nothing in the import uses that role: the
-- owner's part is done by hand in the dashboard, and the import service signs in as an ordinary
-- account.
--
-- Safe to run twice: tables, indexes and the column are created only if missing, the config
-- row is inserted only if missing (so a switch that is on stays on), the policy is dropped and
-- made again, and the functions are replaced. That holds for THIS version of the file run on
-- top of itself, and for nothing else: `create table if not exists` keeps whatever shape a
-- table of the same name already has.
--
-- pg_net is a PROJECT PREREQUISITE, enabled once in the dashboard and not created here (as for
-- 0011). Without it the owner ping does nothing and everything else works.
--
-- Statement order: tables, indexes and the column → row level security and privileges → the six
-- helpers → the four functions for a signed-in person.

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_config: one row, enforced by the primary key and its check. The switch is
-- created OFF, and every other column empty: the owner fills them in by hand (see the manual
-- steps at the end). On a second run the insert does nothing, so it never turns a switch off
-- or on.
create table if not exists public.logbook_import_config (
    id              boolean     primary key default true check (id),
    enabled         boolean     not null default false,
    line_stopped    boolean     not null default false,
    stop_reason     text,
    service_user_id uuid,
    webhook_url     text        not null default '',
    last_sweep_at   timestamptz,
    stale_ping_at   timestamptz,
    key_id          text        not null default ''
);
insert into public.logbook_import_config (id) values (true) on conflict (id) do nothing;

-- logbook_import_access: the invite list. The foreign key is to profiles, not auth.users: the
-- dashboard then offers the profile (and its handle) when the owner adds a row, and the invite
-- goes with the profile, which goes with the account.
create table if not exists public.logbook_import_access (
    user_id    uuid        primary key references public.profiles (id) on delete cascade,
    created_at timestamptz not null default now()
);

-- logbook_import_jobs: one row per request. `id` is made up by the app, which is what lets it
-- ask again safely. `code` has no check: the functions that write it decide what it may be.
create table if not exists public.logbook_import_jobs (
    id           uuid        primary key,
    user_id      uuid        not null references auth.users (id) on delete cascade,
    status       text        not null default 'queued'
                 check (status in ('queued', 'running', 'succeeded', 'failed', 'canceled', 'expired')),
    stage        text        check (stage in ('signing_in', 'reading', 'saving')),
    code         text,
    counts       jsonb,
    created_at   timestamptz not null default now(),
    claimed_at   timestamptz,
    heartbeat_at timestamptz,
    finished_at  timestamptz,
    removed_at   timestamptz,
    seen         boolean     not null default false
);
-- One open request per person, whatever else goes wrong: the checks in
-- request_logbook_import() come first, and this is the floor under them. It is also the index
-- that finds the open requests, which are few.
create unique index if not exists logbook_import_jobs_one_open
    on public.logbook_import_jobs (user_id) where status in ('queued', 'running');
-- A person's requests in order of time: the 24-hour count, the pause and the overview.
create index if not exists logbook_import_jobs_user_created_idx
    on public.logbook_import_jobs (user_id, created_at);

-- logbook_import_secrets: the sealed login. It goes with its request row, which goes with the
-- account.
create table if not exists public.logbook_import_secrets (
    job_id     uuid        primary key references public.logbook_import_jobs (id) on delete cascade,
    key_id     text        not null,
    sealed     text        not null,
    created_at timestamptz not null default now()
);

-- logbook_import_waiting: a climb whose problem the catalog does not have yet. What is known
-- of the problem (the catalog id when there was one, the board, the angle, the fingerprint of
-- its holds, its name, its foot rule), the start of the person's day the climb belongs to, and
-- the climb itself. Bare here: nothing in this file reads or writes it but the overview's
-- count.
create table if not exists public.logbook_import_waiting (
    id                uuid        primary key,
    user_id           uuid        not null references auth.users (id) on delete cascade,
    source_catalog_id text,
    layout_id         int         not null,
    angle             int         not null,
    hold_key          text        not null,
    problem_name      text        not null default '',
    foot_rule         text,
    day_start         timestamptz,
    climb             jsonb       not null,
    created_at        timestamptz not null default now()
);
create index if not exists logbook_import_waiting_user_idx
    on public.logbook_import_waiting (user_id);

-- ascents.imported: the hidden mark. A constant default, so adding it rewrites nothing and
-- every climb already logged reads false.
alter table public.ascents add column if not exists imported boolean not null default false;

-- ─────────────────────────────────────────────────────────────────────────────
-- Row level security and privileges.
--
-- RLS is on for all five tables. There is ONE policy: a signed-in person reads their own
-- request rows. The other four tables have none, so they stay closed to a client even if a
-- privilege were granted back by mistake.
--
-- Privileges: everything is revoked from PUBLIC, anon and authenticated on all five, then
-- authenticated gets SELECT on the request rows back. (None of the five has a sequence.) The
-- functions below reach the tables as their owner.
alter table public.logbook_import_config  enable row level security;
alter table public.logbook_import_access  enable row level security;
alter table public.logbook_import_jobs    enable row level security;
alter table public.logbook_import_secrets enable row level security;
alter table public.logbook_import_waiting enable row level security;

drop policy if exists "Users read their own import jobs" on public.logbook_import_jobs;
create policy "Users read their own import jobs"
    on public.logbook_import_jobs for select to authenticated
    using (user_id = auth.uid());

revoke all on table public.logbook_import_config, public.logbook_import_access,
                    public.logbook_import_jobs, public.logbook_import_secrets,
                    public.logbook_import_waiting
    from public, anon, authenticated;
grant select on table public.logbook_import_jobs to authenticated;

comment on table public.logbook_import_config is
    'Logbook import: the one row of switches and settings. Edited by hand by the owner. No client access.';
comment on table public.logbook_import_access is
    'Logbook import: the invite list. One row per invited account, added and removed by hand by the owner. No client access.';
comment on table public.logbook_import_jobs is
    'Logbook import: one row per import request, kept until the account is deleted. A person reads their own rows; only the import functions write.';
comment on table public.logbook_import_secrets is
    'Logbook import: the sealed login of a waiting request. Exists only while the request waits. No client access.';
comment on table public.logbook_import_waiting is
    'Logbook import: imported climbs waiting for a problem the catalog does not have yet. No client access.';
comment on column public.ascents.imported is
    'True when the climb came from a logbook import.';

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_lock_person: ONE lock per person, and the first thing a function takes.
--
-- Every function that reads or changes a person's requests takes this lock before it touches a
-- request row, and holds it to the end of its transaction. Two calls for the same person then
-- run one after the other: the second sees what the first committed, so it cannot count room
-- that is gone, and the same request sent twice is recognised the second time. Because it is
-- always taken first, two callers can never hold it and a row in opposite order.
--
-- A lock only helps if the reads after it see what the previous holder committed, which is
-- READ COMMITTED. Under a frozen snapshot the checks would run on stale rows, so that is
-- refused outright, as the fault in the setup that it would be.
--
-- Private: called by the functions below as their owner. Executable by no client role (with it,
-- a caller could hold another person's lock).
create or replace function public.logbook_import_lock_person(p_user_id uuid)
    returns void
    language plpgsql
    set search_path = ''
as $$
begin
    if p_user_id is null then
        raise exception 'logbook_import_lock_person needs a person'
            using errcode = 'null_value_not_allowed';
    end if;
    if current_setting('transaction_isolation') not in ('read committed', 'read uncommitted') then
        raise exception 'the logbook import must run at READ COMMITTED isolation, not %',
            current_setting('transaction_isolation')
            using errcode = 'invalid_transaction_state';
    end if;
    perform pg_advisory_xact_lock(hashtextextended('logbook_import:person:' || p_user_id::text, 0));
end;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_ping_owner: one fixed sentence to the owner, for one named event.
--
-- The form of 0011: the address is read from the config row (no client can read or write it, so
-- no caller chooses where the database posts), the post sits inside a handler that swallows
-- every error, the sentence goes out as both `content` and `text` so that the usual incoming
-- webhooks take it, and an empty address means nothing is sent. The sentences are fixed: no id,
-- no name, nothing a caller sent. An event this function does not know sends nothing.
--
-- Events: sweep_stale.
--
-- Private: runs as whoever calls it, which is one of the functions below (as their owner) or
-- the owner. Executable by no client role.
create or replace function public.logbook_import_ping_owner(p_event text)
    returns void
    language plpgsql
    set search_path = ''
as $$
declare
    v_message text;
    v_url     text;
begin
    v_message := case p_event
        when 'sweep_stale' then
            'Boardhang: the logbook import is switched on, but its sweep has not run for more than 15 minutes. New import requests are refused until it runs again.'
    end;
    if v_message is null then
        return;
    end if;

    select c.webhook_url into v_url from public.logbook_import_config c where c.id;
    if v_url is null or btrim(v_url) = '' then
        return;
    end if;

    begin
        perform net.http_post(
            url     := v_url,
            body    := jsonb_build_object(
                'content', v_message,
                'text',    v_message,
                'event',   'logbook_import_' || p_event
            ),
            headers := jsonb_build_object('Content-Type', 'application/json')
        );
    exception when others then
        null;  -- a ping that cannot be sent never undoes what the caller did
    end;
end;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_is_on: is the import on, for anyone? True when the master switch is on AND
-- the sweep ran in the last 15 minutes. A missing config row, a switch that is off, a sweep
-- that never ran and a sweep that is stale all read as off: closed is the safe answer.
--
-- Why a stale sweep switches the import off: the sweep is what deletes a sealed login nobody
-- picked up, and it is scheduled by hand. Where it is not running, no new login may come in.
--
-- The first call that finds the switch on and the sweep stale tells the owner, once per stale
-- spell: `stale_ping_at` is stamped, and a later call pings again only when a sweep has run
-- since that stamp and has gone stale again. The stamp is written whether or not there is an
-- address to post to. The row is taken with SKIP LOCKED, so this never waits: when someone
-- else holds the row, the next call tells the owner instead.
--
-- Private: runs as whoever calls it. Executable by no client role.
create or replace function public.logbook_import_is_on()
    returns boolean
    language plpgsql
    set search_path = ''
as $$
declare
    v_enabled    boolean;
    v_last_sweep timestamptz;
begin
    select c.enabled, c.last_sweep_at into v_enabled, v_last_sweep
    from public.logbook_import_config c
    where c.id;
    if v_enabled is not true then
        return false;
    end if;
    if v_last_sweep is not null and v_last_sweep >= now() - interval '15 minutes' then
        return true;
    end if;

    -- On, and stale. The conditions are repeated on the locked row, so of two calls at once
    -- only one stamps and pings.
    perform 1
    from public.logbook_import_config c
    where c.id
      and c.enabled
      and (c.last_sweep_at is null or c.last_sweep_at < now() - interval '15 minutes')
      and (c.stale_ping_at is null or c.stale_ping_at < c.last_sweep_at)
    for update skip locked;
    if found then
        update public.logbook_import_config c set stale_ping_at = now() where c.id;
        perform public.logbook_import_ping_owner('sweep_stale');
    end if;
    return false;
end;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_tidy: what must not be left lying around, put right. Four rules, in order:
--   1. A request still waiting 24 hours after it was made expires.
--   2. A waiting request whose person is no longer on the invite list is canceled, with the
--      code canceled_by_service. It is not marked seen: the person did not do it, so they are
--      told.
--   3. A sealed login is deleted when its request is not waiting (whatever became of it), and
--      when the login itself is 24 hours old. Rules 1 and 2 ran first, so this takes the
--      logins of the requests they just ended.
--   4. A running request that gave no sign of life for 10 minutes fails with service_error,
--      and the line is stopped with the reason silent_job. (A missing sign of life counts
--      from the pickup.)
--
-- It runs at the start of every overview and every request, so the rules hold as long as one
-- signed-in person opens the screen. It answers with how many rows each rule touched.
--
-- IT NEVER WAITS. Every row it changes is first taken with SKIP LOCKED, so a row another
-- caller holds is left for the next run, and two callers never wait on each other. Rule 4
-- takes the config row the same way BEFORE it fails a request, and does nothing at all when
-- it cannot have it: a request is never failed without the line being stopped with it.
--
-- Private: runs as whoever calls it. Executable by no client role.
create or replace function public.logbook_import_tidy()
    returns jsonb
    language plpgsql
    set search_path = ''
as $$
declare
    v_expired  int := 0;
    v_canceled int := 0;
    v_logins   int := 0;
    v_silent   int := 0;
begin
    -- 1. Waiting for 24 hours: expired.
    with due as (
        select j.id
        from public.logbook_import_jobs j
        where j.status = 'queued'
          and j.created_at <= now() - interval '24 hours'
        for update skip locked
    )
    update public.logbook_import_jobs j
    set status = 'expired', finished_at = now()
    from due
    where j.id = due.id;
    get diagnostics v_expired = row_count;

    -- 2. Waiting, and the invite is gone: canceled by the service.
    with due as (
        select j.id
        from public.logbook_import_jobs j
        where j.status = 'queued'
          and not exists (
              select 1 from public.logbook_import_access a where a.user_id = j.user_id
          )
        for update of j skip locked
    )
    update public.logbook_import_jobs j
    set status = 'canceled', code = 'canceled_by_service', finished_at = now()
    from due
    where j.id = due.id;
    get diagnostics v_canceled = row_count;

    -- 3. A sealed login without a waiting request, or 24 hours old: deleted.
    with due as (
        select s.job_id
        from public.logbook_import_secrets s
        left join public.logbook_import_jobs j on j.id = s.job_id
        where j.status is distinct from 'queued'
           or s.created_at <= now() - interval '24 hours'
        for update of s skip locked
    )
    delete from public.logbook_import_secrets s
    using due
    where s.job_id = due.job_id;
    get diagnostics v_logins = row_count;

    -- 4. Running and silent for 10 minutes: failed, and the line stops. Looked for first
    --    without a lock, so the usual run (nothing silent) takes none.
    if exists (
        select 1 from public.logbook_import_jobs j
        where j.status = 'running'
          and coalesce(j.heartbeat_at, j.claimed_at, j.created_at) <= now() - interval '10 minutes'
    ) then
        perform 1 from public.logbook_import_config c where c.id for update skip locked;
        if found then
            with due as (
                select j.id
                from public.logbook_import_jobs j
                where j.status = 'running'
                  and coalesce(j.heartbeat_at, j.claimed_at, j.created_at) <= now() - interval '10 minutes'
                for update skip locked
            )
            update public.logbook_import_jobs j
            set status = 'failed', stage = null, code = 'service_error', finished_at = now()
            from due
            where j.id = due.id;
            get diagnostics v_silent = row_count;
            if v_silent > 0 then
                update public.logbook_import_config c
                set line_stopped = true, stop_reason = 'silent_job'
                where c.id;
            end if;
        end if;
    end if;

    return jsonb_build_object(
        'expired', v_expired,
        'canceled', v_canceled,
        'logins_deleted', v_logins,
        'silent', v_silent
    );
end;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_limits: the two limits on how often a person may ask, in ONE place for the
-- overview (which shows them) and the request (which enforces them), so the two cannot drift.
-- Both answers are null when the limit does not apply now.
--
--   paused_until    Two of the person's requests ended as failed with login_rejected or
--                   login_unclear within 24 hours of each other: no new request until 24 hours
--                   after the second. A failure with service_error is ours and does not count.
--                   What counts is when the sign-in failed, not when the request was made.
--   too_many_until  The person made 5 requests in the last 24 hours. Every request counts,
--                   whatever became of it: canceling one does not hand the allowance back. The
--                   answer is when there is room again, which is 24 hours after the fifth
--                   newest was made (with exactly 5 in the window, the oldest).
--
-- Private: runs as whoever calls it. Executable by no client role.
create or replace function public.logbook_import_limits(
    p_user_id          uuid,
    out paused_until   timestamptz,
    out too_many_until timestamptz
)
    language plpgsql
    stable
    set search_path = ''
as $$
begin
    -- The latest failed sign-in of the last 24 hours that has another one in the 24 hours
    -- before it. Only the last 48 hours can matter.
    select max(e.ended_at) + interval '24 hours' into paused_until
    from (
        select coalesce(j.finished_at, j.created_at) as ended_at,
               lag(coalesce(j.finished_at, j.created_at))
                   over (order by coalesce(j.finished_at, j.created_at)) as previous_ended_at
        from public.logbook_import_jobs j
        where j.user_id = p_user_id
          and j.status = 'failed'
          and j.code in ('login_rejected', 'login_unclear')
          and coalesce(j.finished_at, j.created_at) > now() - interval '48 hours'
    ) e
    where e.ended_at > now() - interval '24 hours'
      and e.previous_ended_at > e.ended_at - interval '24 hours';

    -- The fifth newest request of the last 24 hours, when there is one.
    select j.created_at + interval '24 hours' into too_many_until
    from public.logbook_import_jobs j
    where j.user_id = p_user_id
      and j.created_at > now() - interval '24 hours'
    order by j.created_at desc
    offset 4
    limit 1;
end;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_job_json: a request as the overview shows it. Nine of the row's columns, under
-- their own names. Not the account id, and not the times the import service left its marks.
--
-- Private: called by the overview as its owner. Executable by no client role.
create or replace function public.logbook_import_job_json(p_job public.logbook_import_jobs)
    returns jsonb
    language sql
    stable
    set search_path = ''
as $$
    select jsonb_build_object(
        'id',          (p_job).id,
        'status',      (p_job).status,
        'stage',       (p_job).stage,
        'code',        (p_job).code,
        'counts',      (p_job).counts,
        'created_at',  (p_job).created_at,
        'finished_at', (p_job).finished_at,
        'removed_at',  (p_job).removed_at,
        'seen',        (p_job).seen
    );
$$;

revoke all on function public.logbook_import_lock_person(uuid),
                       public.logbook_import_ping_owner(text),
                       public.logbook_import_is_on(),
                       public.logbook_import_tidy(),
                       public.logbook_import_limits(uuid),
                       public.logbook_import_job_json(public.logbook_import_jobs)
    from public, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_overview: everything the screen needs, in one answer (the shape is in the
-- header). The app works out no gate, no pause and no count itself.
--
-- For a caller with a user id it takes the person's lock, tidies, and then reads: so a request
-- that should have expired, or whose invite is gone, is already shown as ended. The switch is
-- looked at for every signed-in caller, invited or not, which is what lets the first person to
-- open the screen tell the owner about a stale sweep.
--
-- Everything it returns is the caller's own: every read below is filtered on auth.uid().
create or replace function public.logbook_import_overview()
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_uid            uuid := auth.uid();
    v_available      boolean;
    v_open           jsonb;
    v_latest         jsonb;
    v_unseen         jsonb;
    v_past           jsonb;
    v_paused_until   timestamptz;
    v_too_many_until timestamptz;
    v_imported       bigint;
    v_waiting        bigint;
begin
    -- No user id: not available, and nothing is read or tidied. (anon never gets here: it is
    -- refused at the grant. This is the second layer.)
    if v_uid is null then
        return jsonb_build_object(
            'available',      false,
            'open_job',       null,
            'latest_ending',  null,
            'paused_until',   null,
            'too_many_until', null,
            'imported_count', 0,
            'waiting_count',  0,
            'past_imports',   jsonb_build_array(),
            'unseen',         null
        );
    end if;

    perform public.logbook_import_lock_person(v_uid);
    perform public.logbook_import_tidy();

    v_available := public.logbook_import_is_on();
    v_available := v_available and exists (
        select 1 from public.logbook_import_access a where a.user_id = v_uid
    );

    -- The open request: at most one, by the unique index.
    select public.logbook_import_job_json(j) into v_open
    from public.logbook_import_jobs j
    where j.user_id = v_uid and j.status in ('queued', 'running');

    -- The request that ended last, and the one that ended last among those not seen. "Last" is
    -- by when it ended; logbook_import_mark_seen() uses the same order.
    select public.logbook_import_job_json(j) into v_latest
    from public.logbook_import_jobs j
    where j.user_id = v_uid and j.status not in ('queued', 'running')
    order by coalesce(j.finished_at, j.created_at) desc, j.created_at desc, j.id desc
    limit 1;

    select public.logbook_import_job_json(j) into v_unseen
    from public.logbook_import_jobs j
    where j.user_id = v_uid and j.status not in ('queued', 'running') and not j.seen
    order by coalesce(j.finished_at, j.created_at) desc, j.created_at desc, j.id desc
    limit 1;

    -- The imports that succeeded, newest first. A removed one stays in the list, with its
    -- removed_at.
    select coalesce(jsonb_agg(p.job order by p.ended_at desc, p.created_at desc, p.id desc), '[]'::jsonb)
    into v_past
    from (
        select public.logbook_import_job_json(j) as job,
               coalesce(j.finished_at, j.created_at) as ended_at, j.created_at, j.id
        from public.logbook_import_jobs j
        where j.user_id = v_uid and j.status = 'succeeded'
        order by coalesce(j.finished_at, j.created_at) desc, j.created_at desc, j.id desc
        limit 50
    ) p;

    select l.paused_until, l.too_many_until into v_paused_until, v_too_many_until
    from public.logbook_import_limits(v_uid) l;

    select count(*) into v_imported
    from public.ascents a
    where a.user_id = v_uid and a.imported and not a.deleted;

    select count(*) into v_waiting
    from public.logbook_import_waiting w
    where w.user_id = v_uid;

    return jsonb_build_object(
        'available',      v_available,
        'open_job',       v_open,
        'latest_ending',  v_latest,
        'paused_until',   v_paused_until,
        'too_many_until', v_too_many_until,
        'imported_count', v_imported,
        'waiting_count',  v_waiting,
        'past_imports',   v_past,
        'unseen',         v_unseen
    );
end;
$$;

revoke all on function public.logbook_import_overview() from public, anon, authenticated;
grant execute on function public.logbook_import_overview() to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- request_logbook_import: queue a request, with its sealed login beside it (the answers are in
-- the header).
--
-- The order is fixed: the person's lock, the tidy, and then the checks one after the other.
-- The first check that applies is the answer, and nothing is written before the last one has
-- passed.
create or replace function public.request_logbook_import(
    p_job_id uuid,
    p_key_id text,
    p_sealed text
)
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_uid            uuid := auth.uid();
    v_key_id         text;
    v_paused_until   timestamptz;
    v_too_many_until timestamptz;
    v_violated       text;
begin
    -- No user id: refused, and nothing is read or tidied. (anon never gets here: it is refused
    -- at the grant. This is the second layer.)
    if v_uid is null then
        return jsonb_build_object('result', 'not_invited');
    end if;

    perform public.logbook_import_lock_person(v_uid);
    perform public.logbook_import_tidy();

    -- 1. Sent before? A request of the caller's own with this id is there already: that is the
    --    answer to "did my request arrive", whatever has become of it and whatever the invite
    --    and the switch say now. What this call carries is not looked at.
    if exists (
        select 1 from public.logbook_import_jobs j
        where j.id = p_job_id and j.user_id = v_uid
    ) then
        return jsonb_build_object('result', 'ok');
    end if;

    -- 2. Invited? Before the switch is looked at, so an account that is not invited learns
    --    nothing about it.
    if not exists (
        select 1 from public.logbook_import_access a where a.user_id = v_uid
    ) then
        return jsonb_build_object('result', 'not_invited');
    end if;

    -- 3. On? (`is not true`, so that a null could never read as "on".)
    if public.logbook_import_is_on() is not true then
        return jsonb_build_object('result', 'switched_off');
    end if;

    -- 4. The arguments. The key id must be the one the config row names: a login sealed under
    --    any other could not be opened. A config row with no key id accepts nothing. The sealed
    --    text must be exactly what sealing produces: 684 characters, of which 683 from the
    --    base64 alphabet and one closing =. That is all of it that can be checked here, and it
    --    keeps everything else out of the table.
    select c.key_id into v_key_id from public.logbook_import_config c where c.id;
    if p_job_id is null or p_key_id is null or p_sealed is null
       or v_key_id is null or v_key_id = ''
       or p_key_id <> v_key_id
       or char_length(p_sealed) <> 684
       or p_sealed !~ '^[A-Za-z0-9+/]+=$' then
        return jsonb_build_object('result', 'update_app');
    end if;

    -- 5. One open request per person.
    if exists (
        select 1 from public.logbook_import_jobs j
        where j.user_id = v_uid and j.status in ('queued', 'running')
    ) then
        return jsonb_build_object('result', 'open_request');
    end if;

    -- 6 and 7. The pause, then the 5 in 24 hours.
    select l.paused_until, l.too_many_until into v_paused_until, v_too_many_until
    from public.logbook_import_limits(v_uid) l;
    if v_paused_until is not null then
        return jsonb_build_object('result', 'paused', 'until', v_paused_until);
    end if;
    if v_too_many_until is not null then
        return jsonb_build_object('result', 'too_many', 'until', v_too_many_until);
    end if;

    -- 8. Accepted. The request and its sealed login stand or fall together: the block is a
    --    savepoint. Three collisions are told apart by the name of what was violated, and
    --    answered instead of raised; anything else stays an error.
    --      • the one-open index: a waiting request for this person appeared by another path
    --        while this call ran;
    --      • the primary key: the id belongs to ANOTHER account's request (the caller's own
    --        was caught in step 1). Answered like a malformed request: it does not say whose
    --        request the id belongs to;
    --      • the account foreign key: the account was deleted while this call ran.
    begin
        insert into public.logbook_import_jobs (id, user_id, status)
        values (p_job_id, v_uid, 'queued');
        insert into public.logbook_import_secrets (job_id, key_id, sealed)
        values (p_job_id, p_key_id, p_sealed);
    exception
        when unique_violation then
            get stacked diagnostics v_violated = constraint_name;
            if v_violated = 'logbook_import_jobs_one_open' then
                return jsonb_build_object('result', 'open_request');
            elsif v_violated = 'logbook_import_jobs_pkey' then
                return jsonb_build_object('result', 'update_app');
            end if;
            raise;
        when foreign_key_violation then
            get stacked diagnostics v_violated = constraint_name;
            if v_violated = 'logbook_import_jobs_user_id_fkey' then
                return jsonb_build_object('result', 'not_invited');
            end if;
            raise;
    end;

    -- A new request is the person looking: how the earlier ones ended counts as seen.
    update public.logbook_import_jobs j
    set seen = true
    where j.user_id = v_uid and j.id <> p_job_id and not j.seen;

    return jsonb_build_object('result', 'ok');
end;
$$;

revoke all on function public.request_logbook_import(uuid, text, text) from public, anon, authenticated;
grant execute on function public.request_logbook_import(uuid, text, text) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- cancel_logbook_import: the caller's waiting request is canceled and its sealed login deleted
-- at once.
--
-- ONE conditional update decides: it matches the row only when it is this id, the caller's,
-- and still waiting. Whether it changed a row is the answer, so there is no read-then-write
-- for a pickup to slip into. A request that is running, has ended, belongs to someone else or
-- does not exist all answer not_waiting, and nothing is changed.
--
-- The row is stored as already seen: the person did this themselves and needs no telling. No
-- look at the invite or the switch, and no tidy: a waiting request can be canceled whatever
-- they say.
create or replace function public.cancel_logbook_import(p_job_id uuid)
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_uid uuid := auth.uid();
begin
    if v_uid is null or p_job_id is null then
        return jsonb_build_object('result', 'not_waiting');
    end if;

    perform public.logbook_import_lock_person(v_uid);

    update public.logbook_import_jobs j
    set status = 'canceled', finished_at = now(), seen = true
    where j.id = p_job_id and j.user_id = v_uid and j.status = 'queued';
    if not found then
        return jsonb_build_object('result', 'not_waiting');
    end if;

    delete from public.logbook_import_secrets s where s.job_id = p_job_id;

    return jsonb_build_object('result', 'ok');
end;
$$;

revoke all on function public.cancel_logbook_import(uuid) from public, anon, authenticated;
grant execute on function public.cancel_logbook_import(uuid) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_mark_seen: the caller has seen how a request ended. The named request, when it
-- is the caller's and has ended, and every request of the caller's that ended before it, are
-- marked seen. Anything else (an open request, another account's, an id that does not exist)
-- changes nothing and says nothing.
--
-- Only the seen mark is written, and only on rows where user_id is the caller.
create or replace function public.logbook_import_mark_seen(p_job_id uuid)
    returns void
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_uid uuid := auth.uid();
begin
    if v_uid is null or p_job_id is null then
        return;
    end if;

    perform public.logbook_import_lock_person(v_uid);

    update public.logbook_import_jobs j
    set seen = true
    from public.logbook_import_jobs t
    where t.id = p_job_id
      and t.user_id = v_uid
      and t.status not in ('queued', 'running')
      and j.user_id = v_uid
      and j.status not in ('queued', 'running')
      and not j.seen
      and (coalesce(j.finished_at, j.created_at), j.created_at, j.id)
          <= (coalesce(t.finished_at, t.created_at), t.created_at, t.id);
end;
$$;

revoke all on function public.logbook_import_mark_seen(uuid) from public, anon, authenticated;
grant execute on function public.logbook_import_mark_seen(uuid) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- Account deletion: no change needed. public.delete_user() deletes the caller's row in
-- auth.users. Requests and waiting climbs cascade from it, a sealed login cascades from its
-- request, and the invite cascades from the profile, which cascades from the account. The
-- config row names the import service's account by a plain id and is never touched.
--
-- Manual steps (no SQL equivalent), in this order:
--   1. Apply this migration to the Supabase project (SQL Editor → paste + Run, or
--      `supabase db push`), and 0022_logbook_import_save.sql straight after it.
--   2. Check with the PUBLIC key, before any app that calls these functions ships.
--      Signed out: each of the four functions is refused, and so is a select on each of the
--      five tables.
--      Signed in as an account that is not invited: the overview answers with available false,
--      a request answers "not_invited", a cancel answers "not_waiting", a select on
--      logbook_import_jobs returns no row, and a select on the other four tables is refused.
--      The request and the overview run the lock and the tidy on the hosted project and write
--      nothing.
--   3. Nothing else is needed to leave the import off: the switch is created off.
--
-- To switch the import on later, by hand in the dashboard (Table Editor), in this order:
--   a. logbook_import_config: set service_user_id (the account the import service signs in
--      as), key_id (the id of the public key the app is built with) and webhook_url (the
--      owner's incoming webhook; never commit it).
--   b. logbook_import_access: one row per invited account.
--   c. logbook_import_config: set enabled to true. The import becomes available only while
--      last_sweep_at is fresh.
--
-- To stop new requests at once, in the SQL Editor:
--     update public.logbook_import_config set enabled = false;
-- Waiting requests stay as they are: their people still see them and can cancel them, and the
-- tidy still expires them after 24 hours.
-- ─────────────────────────────────────────────────────────────────────────────
