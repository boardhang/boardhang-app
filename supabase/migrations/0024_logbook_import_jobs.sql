-- 0024_logbook_import_jobs.sql
-- Logbook import from a MoonBoard login, the first of two files: who may ask for an import, the
-- switches, the import request with its sealed login, what a signed-in person may call, what
-- the import service may call, the scheduled sweep, the owner ping and the live nudge.
--
-- What it is for. Boardhang asks an invited person for their MoonBoard login, seals it in the
-- browser with a public key, and queues an import request. An import service picks up the
-- request and reports back, and the person follows the request's status. The database never
-- holds the login in a form it could read, and it holds the sealed form only while the request
-- waits.
--
-- Five tables, one column, twenty-four functions, two triggers, one policy on
-- realtime.messages and one scheduled job:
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
--   For a signed-in person, four functions:
--   • logbook_import_overview()   — everything the screen needs to know, in one answer.
--   • request_logbook_import()    — queues a request together with its sealed login.
--   • cancel_logbook_import()     — cancels the caller's waiting request and deletes its login.
--   • logbook_import_mark_seen()  — the caller has seen how a request ended.
--   For the import service, seven functions that raise for every other caller:
--   • logbook_import_peek()            — the switch, the stop mark, how many requests wait,
--                                        the running request, the current key id.
--   • logbook_import_claim()           — the pickup: hands over the oldest waiting request
--                                        with its sealed login, and deletes the login.
--   • logbook_import_stage()           — where the running request has got to; its sign of
--                                        life.
--   • logbook_import_fail()            — the running request has failed, with a code.
--   • logbook_import_stop_line(),      — nothing more is picked up; and the line is open
--     logbook_import_resume_line()       again.
--   • logbook_import_emergency_stop()  — every sealed login deleted, every waiting request
--                                        canceled, the master switch off.
--   For the scheduler, and executable by no API role:
--   • logbook_import_sweep()      — the tidy and the stamp in last_sweep_at. Scheduled by this
--                                   file every 5 minutes, as the job `logbook_import_sweep`.
--   Private, executable by no client role:
--   • logbook_import_lock_person(), logbook_import_try_lock_person(), logbook_import_tidy(),
--     logbook_import_is_on(), logbook_import_limits(), logbook_import_ping_owner(),
--     logbook_import_job_json(), logbook_import_assert_service(), logbook_import_line(),
--     logbook_import_nudge_person()
--                                 — ten helpers.
--   • logbook_import_jobs_ping(), logbook_import_jobs_nudge()
--                                 — the functions of the two triggers on the request rows:
--                                   the owner ping and the live nudge.
--   • "People receive their own logbook import nudges" — the policy on realtime.messages that
--                                   lets a signed-in person listen on their own topic.
--
-- A REQUEST'S LIFE
--   status  queued     waiting to be picked up. Its sealed login exists.
--           running    picked up. `stage` is signing_in, reading or saving.
--           succeeded  the climbs are saved; `counts` says how many.
--           failed     `code` is login_rejected, login_unclear or service_error.
--           canceled   by the person (`code` is null, and the row is stored as already seen),
--                      or by the service (`code` is canceled_by_service): the invite was taken
--                      away, or the emergency stop ended everything that waited.
--           expired    not picked up within 24 hours.
--   Who writes what: queued (the request), running (the pickup), the stage (the pickup, then
--   the import service), succeeded (the save, in the second file), failed (the import service;
--   and the tidy, with service_error, for a running request that gave no sign of life for 10
--   minutes, which also stops the line with the reason silent_job), canceled (the cancel, the
--   tidy when the invite is gone, the emergency stop), expired (the tidy).
--
-- THE LINE. Requests are picked up one at a time, oldest first: nothing is handed over while a
-- request is running. Two things hold the line back, and they are different. The MASTER SWITCH
-- (`enabled`) is the owner's: off means no new request comes in and nothing is picked up. (A
-- sweep that has gone stale also keeps new requests out, but it does not hold a pickup back: a
-- pickup takes a login OUT of the database.) The STOP MARK (`line_stopped`, with
-- `stop_reason`) is set when something went wrong that the next request would most likely meet
-- too: requests are still accepted and wait, nothing is picked up, and the request that is
-- running goes on. The reasons:
--     login_unclear, service_error   a request failed with that code
--     silent_job                     a running request gave no sign of life for 10 minutes
--     service_not_ready, login_left_behind, source_changed, test
--                                    the import service stopped the line itself (see
--                                    logbook_import_stop_line)
--   The import service opens the line again; only the owner turns the master switch on.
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
--   Everything but `available` is read at one moment, so the parts of one answer never
--   disagree about a request: it is not open in one key and ended in another.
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
--   THE LIVE NUDGE. When a request row is added, and whenever a request's status or stage
--   changes, one broadcast goes out on the private Realtime topic
--       logbook-import:<the person's user id>
--   with the event `import-changed` and an empty payload. It says only "read the overview
--   again". A signed-in person may listen on the topic that carries their own id and on no
--   other. The screen must not lean on it: it also reads when it opens and when it comes back
--   to the front.
--
-- THE IMPORT SERVICE'S ANSWERS. The import service is written against these.
--
--   All seven functions raise SQLSTATE 42501 ("not the import service") unless the caller is
--   the account logbook_import_config.service_user_id names. They are called with POST: every
--   one of them writes or tidies.
--
--   logbook_import_peek() returns jsonb, always an object with these six keys:
--     enabled       boolean       the master switch as the owner set it (the age of the sweep
--                                 is not in it)
--     line_stopped  boolean       the stop mark
--     stop_reason   text or null  why the line is stopped
--     waiting       integer       the requests a pickup could hand over: waiting, less than 24
--                                 hours old, their person still invited, their sealed login
--                                 there
--     running_job   uuid or null  the request that is running, when there is one
--     key_id        text          the id of the public key requests are sealed under now
--   It tidies before it answers.
--
--   logbook_import_claim() returns rows of (job_id uuid, user_id uuid, key_id text,
--   sealed text): one row or none.
--     one row   the oldest request in the line. It is running now, at the stage signing_in,
--               and its sealed login has been deleted: this row is the only copy. key_id is
--               the id of the key THIS login was sealed under.
--     no row    nothing is handed over: the master switch is off, the line is stopped, a
--               request is running, nothing waits, or the person whose request is next is in
--               the middle of a call of their own (ask again).
--   It tidies first. The age of the sweep plays no part.
--
--   logbook_import_stage(p_job uuid, p_stage text) returns jsonb. p_stage is signing_in,
--   reading or saving; anything else raises SQLSTATE 22023.
--     {"result": "ok"}    the request is running: its stage is set and its sign of life
--                         stamped. Sending the stage it is already at is the way to say "still
--                         at it"; a running request silent for 10 minutes is failed.
--     {"result": "gone"}  the request is not running: not there (its account may have been
--                         deleted), still waiting, or ended. Nothing changed. Not an error:
--                         the work on that request is over.
--
--   logbook_import_fail(p_job uuid, p_code text) returns jsonb. p_code is login_rejected,
--   login_unclear or service_error; anything else raises SQLSTATE 22023.
--     {"result": "ok"}    the request was running and has failed with that code. login_unclear
--                         and service_error also stop the line, with the code as the reason;
--                         login_rejected leaves the line open.
--     {"result": "gone"}  as for the stage. Nothing changed, and the line is left as it is.
--
--   logbook_import_stop_line(p_reason text) returns nothing. p_reason is login_unclear,
--   service_error, silent_job, service_not_ready, login_left_behind, source_changed or test;
--   anything else raises SQLSTATE 22023. The line is stopped with that reason and the owner is
--   told, once: a second call with the same reason changes nothing.
--
--   logbook_import_resume_line() returns nothing. The stop mark and its reason are cleared.
--
--   logbook_import_emergency_stop() returns jsonb: {"logins_deleted": n, "canceled": n}, how
--   many sealed logins were deleted and how many waiting requests canceled. After it no sealed
--   login is left and the master switch is off. A second call answers two zeros.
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
--   3. The login arrives sealed and is never opened here. The browser seals it with a public
--      key before it is sent; nothing in the database can open it. logbook_import_secrets has
--      row level security on with no policy, and every privilege on it is revoked from anon,
--      from authenticated and from the service role, so no caller of the API reads the table:
--      not the person the login belongs to, not the account the import service signs in as,
--      not the holder of the project's service key. request_logbook_import() writes the row.
--      ONE function reads the sealed text: the pickup, which hands it to the import service's
--      account, once, and deletes the row in the same step. No other function in this file
--      selects it or returns it.
--   4. A sealed login exists only while its request waits. It is deleted when the request is
--      picked up (handed over and deleted in one step), when the person cancels (by the cancel
--      itself), with the account (by cascade), by the emergency stop, when the invite is taken
--      away and when the request expires after 24 hours. logbook_import_tidy() enforces the
--      last two. It runs in the scheduled sweep, at the start of every peek and every pickup
--      by the import service, and at the start of every overview and every request, so the 24
--      hours hold as long as ANY ONE of the scheduler, the import service or a signed-in
--      person makes one call. It also deletes any sealed login it finds beside a request that
--      is not waiting, and any that is itself 24 hours old. And a pickup never hands over a
--      request, or a login, that is 24 hours old, tidied or not.
--   5. The four functions are the only client write path for a person. The import service's
--      account has its seven on top of them and, in this file, nothing else. A signed-in
--      person may SELECT their own rows of logbook_import_jobs and nothing else in the five
--      tables; every other privilege is revoked, and row level security is on for all five as
--      a second layer. The import service's account is an ordinary signed-in one with exactly
--      those table privileges and no more.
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
--      functions for a person raise only for a fault in the setup (a transaction above READ
--      COMMITTED) and for a collision they do not recognise. The import service's functions
--      also raise for a caller who is not the import service and for a stage, a code or a
--      reason outside their lists; a request that is no longer running is the returned value
--      `gone`.
--  10. The form of 0019: SECURITY DEFINER with `search_path = ''`, every object
--      schema-qualified, execute revoked from PUBLIC, anon and authenticated before the grant
--      to authenticated. A signed-out caller is refused at the grant. And every DELETE and
--      UPDATE inside a function has a WHERE clause, also where every row is meant: a hosted
--      project refuses one without it on the connections the API uses, inside a function too.
--  11. The owner ping posts to the address in the config row, which no client can read or
--      write, so no caller can aim it. The messages are fixed sentences with no id and no name
--      in them, one event sends one post, and a post that fails is swallowed: it never undoes
--      what the caller did.
--  12. The import service is an ordinary account that the config row names by id. No database
--      role, no key and no password stand behind it in this file. Each of its seven functions
--      checks the caller against that id before anything else and raises for everyone else,
--      also while the row names nobody: the grant to `authenticated` lets a signed-in caller
--      reach the function, and the function lets one account in.
--  13. The import service decides very little. It is handed the OLDEST waiting request and
--      cannot choose another. It gets a sealed login once and cannot read one a second time.
--      It can report a stage, end the running request with one of three codes, stop and open
--      the line and run the emergency stop. It cannot switch the import on, cannot touch the
--      invite list, the key id or the owner's address, and nothing in this file lets it write
--      a climb.
--  14. The emergency stop leaves nothing behind: one call deletes every sealed login, cancels
--      every waiting request and switches the import off, and no request slips in behind it
--      (a request and the emergency stop take one lock between them).
--  15. The live nudge says nothing. It is an empty message on a private topic that only the
--      person may listen on; what there is to know is read through the overview. Nobody can
--      publish on that topic, and a nudge that cannot be sent is swallowed like a post.
--
-- Privileges are stated in full for anon, authenticated and PUBLIC: for every object below,
-- first REVOKE whatever the project's defaults handed out, then GRANT exactly what is meant.
-- The service role is left as the project has it, with TWO exceptions: every privilege on
-- logbook_import_secrets is revoked from it too, and so is the right to run the sweep. Nothing
-- in the import uses that role: the owner's part is done by hand in the dashboard, and the
-- import service signs in as an ordinary account. The first exception keeps the sealed logins
-- out of anything that reads tables with the service key. It does not make that key harmless:
-- its holder can still write the config row, which names the account a pickup hands logins to.
-- What protects a login from everyone is that it is sealed.
--
-- Safe to run twice: tables, indexes and the column are created only if missing, the config
-- row is inserted only if missing (so a switch that is on stays on), the two policies and the
-- two triggers are dropped and made again, the functions are replaced, and scheduling the
-- sweep under the name it already has replaces that job. That holds for THIS version of the
-- file run on top of itself, and for nothing else: `create table if not exists` keeps whatever
-- shape a table of the same name already has. One older shape is brought forward all the
-- same: a logbook_import_waiting whose fingerprint had to be there and which had no check
-- (see the table).
--
-- THREE PROJECT PREREQUISITES, each switched on once in the dashboard and none created here:
--   • pg_net (as for 0011). Without it the owner ping does nothing and everything else works.
--   • pg_cron. Without it nothing is scheduled, no sweep stamps last_sweep_at, and the import
--     is available to nobody, whatever the switch says. Switch it on and run this file again.
--   • Realtime, with authorization for private topics (as for 0012). The policy below needs
--     realtime.messages to exist.
--
-- Statement order: tables and indexes → row level security and privileges → seven helpers → the
-- four functions for a signed-in person → the import service's seven functions, behind their
-- two helpers → the sweep and its schedule → the owner ping's trigger → the nudge: its helper,
-- its trigger and the policy for listening → the column on ascents.
-- The column comes LAST on purpose. Adding it locks ascents against every read and write
-- until the transaction ends, and the file is one transaction when it is run whole (pasted
-- into the SQL Editor, or by `supabase db push`). As the last statement it holds that lock
-- for a moment. Placed with the tables, it would hold it through everything else, the
-- schedule and the policy on realtime.messages included, and the logbook would wait.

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
-- its holds when that is known, its name, its foot rule), the start of the person's day the
-- climb belongs to, and the climb itself. Bare here: nothing in this file reads or writes it
-- but the overview's count.
-- A waiting climb finds its problem by the catalog id or by the fingerprint (`hold_key`). It
-- may lack one of the two, never both: the fingerprint may be empty (null) only where there
-- is a catalog id. The check says so, and takes an empty text for none.
create table if not exists public.logbook_import_waiting (
    id                uuid        primary key,
    user_id           uuid        not null references auth.users (id) on delete cascade,
    source_catalog_id text,
    layout_id         int         not null,
    angle             int         not null,
    hold_key          text,
    problem_name      text        not null default '',
    foot_rule         text,
    day_start         timestamptz,
    climb             jsonb       not null,
    created_at        timestamptz not null default now(),
    constraint logbook_import_waiting_id_or_fingerprint
        check (coalesce(hold_key, '') <> '' or coalesce(source_catalog_id, '') <> '')
);
-- An earlier version of this file made the table with a fingerprint that had to be there
-- (hold_key NOT NULL) and without the check, and `create table if not exists` leaves a table
-- of that name as it finds it. So the two differences are made good here. Each statement runs
-- only where it is needed: on a table that has today's shape, made above or brought to it by
-- an earlier run, the block changes nothing and takes no lock on the table.
-- Adding the check reads every waiting row. A row with neither a catalog id nor a fingerprint
-- makes it fail, and this file stop: look at that row before anything else.
do $$
begin
    if exists (select 1 from pg_attribute a
               where a.attrelid = 'public.logbook_import_waiting'::regclass
                 and a.attname = 'hold_key' and a.attnotnull and not a.attisdropped) then
        alter table public.logbook_import_waiting alter column hold_key drop not null;
    end if;
    if not exists (select 1 from pg_constraint c
                   where c.conrelid = 'public.logbook_import_waiting'::regclass
                     and c.conname = 'logbook_import_waiting_id_or_fingerprint') then
        alter table public.logbook_import_waiting
            add constraint logbook_import_waiting_id_or_fingerprint
            check (coalesce(hold_key, '') <> '' or coalesce(source_catalog_id, '') <> '');
    end if;
end $$;
create index if not exists logbook_import_waiting_user_idx
    on public.logbook_import_waiting (user_id);

-- (ascents.imported is added at the very end of the file: see the statement order above.)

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

-- The service role, on the sealed logins only: everything is revoked. A hosted project grants
-- that role every privilege on each new table, and it passes row level security, so without
-- this line whoever holds the project's service key could read every sealed login through the
-- API. No API role reads that table, that one included. Inside a guard, because the role is
-- the hosted project's: where there is no such role there is nothing to revoke.
do $$
begin
    if exists (select 1 from pg_roles where rolname = 'service_role') then
        revoke all on table public.logbook_import_secrets from service_role;
    end if;
end $$;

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

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_lock_person: ONE lock per person, and the first thing a function takes.
--
-- Every function a person calls takes this lock before it touches a request row, and holds it
-- to the end of its transaction. Two calls for the same person then run one after the other:
-- the second sees what the first committed, so it cannot count room that is gone, and the same
-- request sent twice is recognised the second time. Because it is always taken first, two
-- callers can never hold it and a row in opposite order.
--
-- The pickup takes the same lock for the person whose request it is about to hand over, but
-- it only tries: it never waits for a person (see logbook_import_claim, and the helper for it
-- below, logbook_import_try_lock_person). What changes a request row WITHOUT this lock does
-- it in one statement that carries its own condition and decides on nothing it read earlier:
-- the tidy (which skips a row someone else holds), the stage and the fail (one conditional
-- update of a running request) and the emergency stop.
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
-- logbook_import_try_lock_person: the same lock, TRIED and never waited for.
--
-- It answers whether the lock was had. True: the caller holds the person's lock to the end of
-- its transaction, exactly as after logbook_import_lock_person(). False: the person is in the
-- middle of a call of their own, or something else is at work on them, and the caller leaves
-- them alone this time. It is for what works through many people and must not stand still for
-- one of them: the pickup (logbook_import_claim), and the release of waiting climbs in
-- 0025_logbook_import_save.sql.
--
-- The key of the lock is written in this function and in the one above, side by side, and
-- nowhere else. A third copy could come apart from these two, and a lock under another key
-- locks nothing.
--
-- It refuses what the function above refuses. No person: there is no lock to try, and an
-- answer that is neither true nor false would read as "not refused" to a caller that asks
-- `if not ...`. And anything above READ COMMITTED.
--
-- Private, like the function above: executable by no client role.
create or replace function public.logbook_import_try_lock_person(p_user_id uuid)
    returns boolean
    language plpgsql
    set search_path = ''
as $$
begin
    if p_user_id is null then
        raise exception 'logbook_import_try_lock_person needs a person'
            using errcode = 'null_value_not_allowed';
    end if;
    if current_setting('transaction_isolation') not in ('read committed', 'read uncommitted') then
        raise exception 'the logbook import must run at READ COMMITTED isolation, not %',
            current_setting('transaction_isolation')
            using errcode = 'invalid_transaction_state';
    end if;
    return pg_try_advisory_xact_lock(hashtextextended('logbook_import:person:' || p_user_id::text, 0));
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
-- The events, and who sends each (ONE event, ONE post: a failure that also stops the line is
-- the failure's post, and that sentence says the line is stopped):
--   sweep_stale       logbook_import_is_on(), once per stale spell
--   new_request       the trigger on the request rows: a waiting request was added
--   expired           the same trigger: a request expired, one post per request
--   login_unclear     the same trigger: a request failed with that code
--   service_error     the same trigger: a request failed with that code
--   silent_job        the same trigger, when it was the tidy that failed a request for giving
--                     no sign of life (it then posts this instead of service_error)
--   stopped_<reason>  logbook_import_stop_line(), for each of its seven reasons: a stop by the
--                     import service that is not a request failing
-- Nothing is posted when a request succeeds, is canceled or fails with login_rejected, when
-- the line is opened again, or for the emergency stop.
--
-- Private: runs as whoever calls it, which is one of the functions of this file (as their
-- owner), the trigger, the scheduler or the owner. Executable by no client role.
create or replace function public.logbook_import_ping_owner(p_event text)
    returns void
    language plpgsql
    set search_path = ''
as $$
declare
    v_message text;
    v_url     text;
begin
    v_message := case
        when p_event = 'sweep_stale' then
            'Boardhang: the logbook import is switched on, but its sweep has not run for more than 15 minutes. New import requests are refused until it runs again.'
        when p_event = 'new_request' then
            'Boardhang: a new logbook import request is waiting.'
        when p_event = 'expired' then
            'Boardhang: a logbook import request waited 24 hours without being picked up and has expired.'
        when p_event = 'login_unclear' then
            'Boardhang: a logbook import failed because the sign-in gave no clear answer (login_unclear). The line of waiting requests is stopped.'
        when p_event = 'service_error' then
            'Boardhang: a logbook import failed on our side (service_error). The line of waiting requests is stopped.'
        when p_event = 'silent_job' then
            'Boardhang: a running logbook import gave no sign of life for 10 minutes and was failed (silent_job). The line of waiting requests is stopped.'
        when p_event in ('stopped_login_unclear', 'stopped_service_error', 'stopped_silent_job',
                         'stopped_service_not_ready', 'stopped_login_left_behind',
                         'stopped_source_changed', 'stopped_test') then
            'Boardhang: the import service stopped the line of waiting logbook import requests ('
            || substr(p_event, 9) || ').'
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
-- picked up, and the scheduler it runs under is switched on by hand. Where it is not running,
-- no new login may come in.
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
-- It runs in the scheduled sweep, at the start of every peek and every pickup by the import
-- service, and at the start of every overview and every request, so the rules hold as long as
-- any one of them is called. It answers with how many rows each rule touched.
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
            -- The mark tells the trigger on the request rows that this service_error is a
            -- request gone silent, so the owner is sent that sentence. It is the id of this
            -- transaction, in a setting that ends with the transaction, and it is taken out
            -- again right after the one statement it is for: logbook_import_jobs_ping() says
            -- why it has this form. (The transaction has an id by now: it has just taken the
            -- config row.)
            perform set_config('logbook_import.silent_job', pg_current_xact_id()::text, true);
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
            perform set_config('logbook_import.silent_job', '', true);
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
                       public.logbook_import_try_lock_person(uuid),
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
--
-- ONE MOMENT. Everything the answer says about the caller's requests and climbs (the open
-- request, the last ending, the unseen one, the past imports, the two limits and the two
-- counts) is read in ONE statement. A request can end at any time while this function runs:
-- the import service's report, and a tidy that somebody else's call runs, do not wait for
-- this person's lock. Every statement here sees what is committed when it starts, so two
-- statements can fall on either side of such an ending. Read one after the other, the parts
-- would then disagree: the same request shown as open and as ended, or a pause shown beside
-- the request that causes it while that request still reads as running. Read in one
-- statement, the answer is one moment, whole. It can be a moment old, as any answer can; the
-- live nudge that goes out with the ending brings the screen back for the next one.
-- (`available` is worked out just before, apart: it is about the switch and the invite, not
-- about a request, and logbook_import_is_on() may write.)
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

    -- ONE statement, down to the semicolon, on purpose (see ONE MOMENT above). Do not split it.
    select
        -- The open request: at most one, by the unique index.
        (select public.logbook_import_job_json(j)
         from public.logbook_import_jobs j
         where j.user_id = v_uid and j.status in ('queued', 'running')),
        -- The request that ended last, and the one that ended last among those not seen.
        -- "Last" is by when it ended; logbook_import_mark_seen() uses the same order.
        (select public.logbook_import_job_json(j)
         from public.logbook_import_jobs j
         where j.user_id = v_uid and j.status not in ('queued', 'running')
         order by coalesce(j.finished_at, j.created_at) desc, j.created_at desc, j.id desc
         limit 1),
        (select public.logbook_import_job_json(j)
         from public.logbook_import_jobs j
         where j.user_id = v_uid and j.status not in ('queued', 'running') and not j.seen
         order by coalesce(j.finished_at, j.created_at) desc, j.created_at desc, j.id desc
         limit 1),
        -- The imports that succeeded, newest first. A removed one stays in the list, with its
        -- removed_at.
        (select coalesce(jsonb_agg(p.job order by p.ended_at desc, p.created_at desc, p.id desc), '[]'::jsonb)
         from (
             select public.logbook_import_job_json(j) as job,
                    coalesce(j.finished_at, j.created_at) as ended_at, j.created_at, j.id
             from public.logbook_import_jobs j
             where j.user_id = v_uid and j.status = 'succeeded'
             order by coalesce(j.finished_at, j.created_at) desc, j.created_at desc, j.id desc
             limit 50
         ) p),
        -- The two limits (their function is STABLE, so it reads as of this statement's moment).
        l.paused_until,
        l.too_many_until,
        -- The caller's imported climbs that are not deleted, and their waiting climbs.
        (select count(*)
         from public.ascents a
         where a.user_id = v_uid and a.imported and not a.deleted),
        (select count(*)
         from public.logbook_import_waiting w
         where w.user_id = v_uid)
    into v_open, v_latest, v_unseen, v_past, v_paused_until, v_too_many_until, v_imported, v_waiting
    from public.logbook_import_limits(v_uid) l;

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
-- The order is fixed: the person's lock, the lock shared with the emergency stop, the tidy,
-- and then the checks one after the other. The first check that applies is the answer, and
-- nothing is written before the last one has passed.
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
    -- The lock every request shares and the emergency stop takes alone. Requests do not wait
    -- for one another on it. A request waits only while an emergency stop is under way, and
    -- then finds the import switched off in step 3.
    perform pg_advisory_xact_lock_shared(hashtextextended('logbook_import:intake', 0));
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
-- THE IMPORT SERVICE'S FUNCTIONS
--
-- The import service signs in as an ordinary account and works through the seven functions
-- below and nothing else: it has no table privilege a person lacks. Each function begins with
-- logbook_import_assert_service(), so for every other caller it raises before it reads a row.

-- logbook_import_assert_service: the caller must be the import service.
--
-- The config row names the account the import service signs in as. This raises (SQLSTATE
-- 42501) for every other caller: a signed-in person, a caller with no user id, and everyone
-- while the config row names nobody or is not there. No database role, no key and no password
-- stand behind it, only that one id, which no client can read or write.
--
-- It also refuses a transaction above READ COMMITTED, as the person's lock does and for the
-- same reason: these functions take a lock and then decide on what they read, which is sound
-- only when a statement sees what was committed while it waited.
--
-- Private: called by the service's functions as their owner. Executable by no client role.
create or replace function public.logbook_import_assert_service()
    returns void
    language plpgsql
    set search_path = ''
as $$
declare
    v_uid uuid := auth.uid();
begin
    if v_uid is null
       or v_uid is distinct from (select c.service_user_id from public.logbook_import_config c where c.id) then
        raise exception 'not the import service' using errcode = '42501';
    end if;
    if current_setting('transaction_isolation') not in ('read committed', 'read uncommitted') then
        raise exception 'the logbook import must run at READ COMMITTED isolation, not %',
            current_setting('transaction_isolation')
            using errcode = 'invalid_transaction_state';
    end if;
end;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_line: the requests a pickup may hand over. In ONE place for the peek (which
-- counts them) and the pickup (which takes the oldest), so the two cannot drift.
--
-- A request is in the line when it is waiting, was made less than 24 hours ago, its person is
-- still on the invite list, and its sealed login is there and is itself less than 24 hours
-- old. So a pickup never hands over a request that should have expired or been canceled, even
-- when no tidy has got to it yet (a tidy leaves a row alone while someone else holds it), and
-- never one that has no login to hand over.
--
-- Private: runs as whoever calls it. Executable by no client role.
create or replace function public.logbook_import_line()
    returns table (job_id uuid, user_id uuid, created_at timestamptz)
    language sql
    stable
    set search_path = ''
as $$
    select j.id, j.user_id, j.created_at
    from public.logbook_import_jobs j
    where j.status = 'queued'
      and j.created_at > now() - interval '24 hours'
      and exists (select 1 from public.logbook_import_access a where a.user_id = j.user_id)
      and exists (
          select 1 from public.logbook_import_secrets s
          where s.job_id = j.id and s.created_at > now() - interval '24 hours'
      );
$$;

revoke all on function public.logbook_import_assert_service(),
                       public.logbook_import_line()
    from public, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_peek: what the import service looks at before it picks anything up (the
-- answer is in the header). It tidies first, so what it counts is what is really there; apart
-- from that it only reads.
create or replace function public.logbook_import_peek()
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_enabled boolean;
    v_stopped boolean;
    v_reason  text;
    v_key_id  text;
    v_waiting bigint;
    v_running uuid;
begin
    perform public.logbook_import_assert_service();
    perform public.logbook_import_tidy();

    select c.enabled, c.line_stopped, c.stop_reason, c.key_id
    into v_enabled, v_stopped, v_reason, v_key_id
    from public.logbook_import_config c
    where c.id;

    select count(*) into v_waiting from public.logbook_import_line();

    -- At most one request runs at a time. Should there ever be two, the one picked up first.
    select j.id into v_running
    from public.logbook_import_jobs j
    where j.status = 'running'
    order by j.claimed_at nulls last, j.id
    limit 1;

    return jsonb_build_object(
        'enabled',      v_enabled,
        'line_stopped', v_stopped,
        'stop_reason',  v_reason,
        'waiting',      v_waiting,
        'running_job',  v_running,
        'key_id',       v_key_id
    );
end;
$$;

revoke all on function public.logbook_import_peek() from public, anon, authenticated;
grant execute on function public.logbook_import_peek() to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_claim: the pickup. The oldest request in the line is handed to the import
-- service together with its sealed login, and the login is deleted in the same step: this is
-- the one place a sealed login is read, it is read once, and from then on the database does not
-- hold it. The answer is one row, or none when nothing is handed over.
--
-- In this order:
--   1. The config row is locked, and held to the end. Pickups therefore run one after the
--      other, and the switch and the stop mark cannot change under one.
--   2. The tidy runs. A request that should have expired or been canceled is gone from the
--      line before it is looked at, and a running request that went silent is failed (which
--      stops the line, so this very call then hands nothing over).
--   3. Nothing is handed over while the master switch is off, the line is stopped, or another
--      request is running. Only the master switch counts here, not the age of the last sweep:
--      a stale sweep keeps NEW logins out, and a pickup takes a login out.
--   4. The oldest request of the line is chosen (by id when two were made at the same moment).
--   5. Its person's lock is taken, the one their own calls take first, but WITHOUT waiting.
--      When that person is in the middle of a call of their own (a cancel, say), nothing is
--      handed over this time and the next pickup tries again. So a pickup never waits for a
--      person, and the two can never wait for each other.
--   6. The request row and the sealed login are taken, again without waiting, and only if the
--      request is still waiting. Only then is the login deleted and the request set running,
--      at the stage signing_in. If any of it cannot be had, nothing is handed over and the
--      request stays exactly as it was: a request is never set running without its login
--      having been handed over, and a login is never handed over without being deleted.
--
-- A pickup whose answer is lost on the way leaves a running request that gives no sign of
-- life; the tidy fails it after 10 minutes.
create or replace function public.logbook_import_claim()
    returns table (job_id uuid, user_id uuid, key_id text, sealed text)
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_enabled boolean;
    v_stopped boolean;
    v_job     uuid;
    v_user    uuid;
    v_key_id  text;
    v_sealed  text;
begin
    perform public.logbook_import_assert_service();

    -- 1 and 2. The lock comes before the tidy: a caller that held rows from a tidy while it
    --    waited for this row could be waited on by whoever holds this row.
    perform 1 from public.logbook_import_config c where c.id for update;
    perform public.logbook_import_tidy();

    -- 3. Read after the tidy, which may just have stopped the line.
    select c.enabled, c.line_stopped into v_enabled, v_stopped
    from public.logbook_import_config c
    where c.id;
    if v_enabled is not true or v_stopped is not false then
        return;
    end if;
    if exists (select 1 from public.logbook_import_jobs j where j.status = 'running') then
        return;
    end if;

    -- 4.
    select l.job_id, l.user_id into v_job, v_user
    from public.logbook_import_line() l
    order by l.created_at, l.job_id
    limit 1;
    if v_job is null then
        return;
    end if;

    -- 5. The lock of logbook_import_lock_person(), tried and not waited for.
    if not public.logbook_import_try_lock_person(v_user) then
        return;
    end if;

    -- 6. Under the person's lock the request is looked at again: a cancel may have ended it
    --    since step 4.
    perform 1
    from public.logbook_import_jobs j
    where j.id = v_job and j.status = 'queued'
    for update skip locked;
    if not found then
        return;
    end if;
    select s.key_id, s.sealed into v_key_id, v_sealed
    from public.logbook_import_secrets s
    where s.job_id = v_job
    for update skip locked;
    if not found then
        return;
    end if;

    delete from public.logbook_import_secrets s where s.job_id = v_job;
    update public.logbook_import_jobs j
    set status = 'running', stage = 'signing_in', claimed_at = now(), heartbeat_at = now()
    where j.id = v_job;

    return query select v_job, v_user, v_key_id, v_sealed;
end;
$$;

revoke all on function public.logbook_import_claim() from public, anon, authenticated;
grant execute on function public.logbook_import_claim() to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_stage: where the running request has got to, and its sign of life.
--
-- The stage is one of signing_in, reading and saving; anything else raises (SQLSTATE 22023).
-- Every call stamps the sign of life, so sending the stage the request is already at is how
-- the import service says "still at it". The order of the stages is not enforced here.
--
-- For a request that is not running the answer is `gone` and nothing changes: there is no
-- such request, it still waits, it has ended, or its account was deleted and the row went with
-- it. That is not an error; the import service takes `gone` as the end of its work on that
-- request.
--
-- The switch and the stop mark play no part: they are about what is picked up next, and this
-- is about the request already picked up. One conditional update of one row, so it holds
-- nothing while it waits and takes no other lock.
create or replace function public.logbook_import_stage(p_job uuid, p_stage text)
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
as $$
begin
    perform public.logbook_import_assert_service();
    if p_stage is null or p_stage not in ('signing_in', 'reading', 'saving') then
        raise exception 'unknown stage' using errcode = '22023';
    end if;

    update public.logbook_import_jobs j
    set stage = p_stage, heartbeat_at = now()
    where j.id = p_job and j.status = 'running';
    if not found then
        return jsonb_build_object('result', 'gone');
    end if;
    return jsonb_build_object('result', 'ok');
end;
$$;

revoke all on function public.logbook_import_stage(uuid, text) from public, anon, authenticated;
grant execute on function public.logbook_import_stage(uuid, text) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_fail: the running request ends as failed, with one of three codes; anything
-- else raises (SQLSTATE 22023).
--
--   login_rejected  MoonBoard said no to the login. The person's own matter: the line stays
--                   open and the next request is picked up.
--   login_unclear   The sign-in gave no clear answer. The line is stopped with this reason.
--   service_error   The fault is ours. The line is stopped with this reason.
--
-- A failure the import service cannot explain stops the line because the next request would
-- most likely meet the same fault, and each attempt spends a person's login.
--
-- For a request that is not running the answer is `gone`, as for the stage, and then nothing
-- changes: the request is ended first and the line stopped second, so a `gone` never stops the
-- line. The request is not marked seen: the person is told. The master switch plays no part,
-- so a request that was running when the import was switched off can still be ended properly.
create or replace function public.logbook_import_fail(p_job uuid, p_code text)
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
as $$
begin
    perform public.logbook_import_assert_service();
    if p_code is null or p_code not in ('login_rejected', 'login_unclear', 'service_error') then
        raise exception 'unknown failure code' using errcode = '22023';
    end if;

    update public.logbook_import_jobs j
    set status = 'failed', stage = null, code = p_code, finished_at = now()
    where j.id = p_job and j.status = 'running';
    if not found then
        return jsonb_build_object('result', 'gone');
    end if;

    if p_code <> 'login_rejected' then
        update public.logbook_import_config c
        set line_stopped = true, stop_reason = p_code
        where c.id;
    end if;
    return jsonb_build_object('result', 'ok');
end;
$$;

revoke all on function public.logbook_import_fail(uuid, text) from public, anon, authenticated;
grant execute on function public.logbook_import_fail(uuid, text) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_stop_line: the import service stops the line itself, with a reason. While
-- the line is stopped no request is picked up; requests are still accepted and wait, and the
-- request that is running goes on.
--
-- The reason is one of a fixed list, and anything else raises (SQLSTATE 22023):
--   login_unclear      a sign-in gave no clear answer
--   service_error      a fault on our side
--   silent_job         a running request gave no sign of life
--   service_not_ready  the import service is not ready to take a request
--   login_left_behind  the import service could not confirm that nothing of a login it used
--                      is left behind
--   source_changed     the source of the logbooks has changed in a way the import service
--                      does not know
--   test               the import service's set-up check, which stops the line once to show
--                      that the owner hears of it
-- The first three are also written by a failure and by the tidy; the import service may use
-- them for a stop of its own.
--
-- The newest reason is the one shown. The owner is sent one sentence that names the reason. A
-- stop with the reason the line is already stopped for changes nothing and sends nothing, so
-- a call that is sent twice tells the owner once.
create or replace function public.logbook_import_stop_line(p_reason text)
    returns void
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_stopped boolean;
    v_reason  text;
begin
    perform public.logbook_import_assert_service();
    if p_reason is null
       or p_reason not in ('login_unclear', 'service_error', 'silent_job', 'service_not_ready',
                           'login_left_behind', 'source_changed', 'test') then
        raise exception 'unknown stop reason' using errcode = '22023';
    end if;

    select c.line_stopped, c.stop_reason into v_stopped, v_reason
    from public.logbook_import_config c
    where c.id
    for update;
    if v_stopped and v_reason is not distinct from p_reason then
        return;
    end if;

    update public.logbook_import_config c
    set line_stopped = true, stop_reason = p_reason
    where c.id;
    perform public.logbook_import_ping_owner('stopped_' || p_reason);
end;
$$;

revoke all on function public.logbook_import_stop_line(text) from public, anon, authenticated;
grant execute on function public.logbook_import_stop_line(text) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_resume_line: the line is open again. The stop mark and its reason are
-- cleared, and the next pickup hands over the oldest waiting request. Nothing else changes:
-- the master switch is the owner's, and no function of the import service turns it on.
create or replace function public.logbook_import_resume_line()
    returns void
    language plpgsql
    security definer
    set search_path = ''
as $$
begin
    perform public.logbook_import_assert_service();

    update public.logbook_import_config c
    set line_stopped = false, stop_reason = null
    where c.id
      and (c.line_stopped or c.stop_reason is not null);
end;
$$;

revoke all on function public.logbook_import_resume_line() from public, anon, authenticated;
grant execute on function public.logbook_import_resume_line() to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_emergency_stop: everything that waits is ended and the import is switched
-- off, in one step.
--   1. Every sealed login is deleted: those of the waiting requests, and any other there
--      might be.
--   2. Every waiting request is canceled, with the code canceled_by_service. It is not marked
--      seen: the person did not do it, so they are told.
--   3. The master switch is turned off. Only the owner turns it on again.
-- A request that is running is left alone: its login was handed over at the pickup and is not
-- in the database, and the import service still reports its stage and its ending. The stop
-- mark of the line is left as it is. A second call finds nothing to do and changes nothing.
-- The answer is how many logins were deleted and how many requests were canceled.
--
-- No login slips in behind it. Before anything else it takes, alone, the lock that every
-- request_logbook_import() call shares: it waits for the requests that are on their way in
-- and then ends them with the rest, and a request that comes after it waits and then finds
-- the import switched off.
--
-- The locks, in the order that cannot tangle with anyone: that lock, then the config row (a
-- pickup holds it from start to end, so the two run one after the other), then the waiting
-- request rows, and the sealed logins last. A cancel also takes its request row before the
-- login, so a cancel in progress is waited for and never met half-way.
create or replace function public.logbook_import_emergency_stop()
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_logins   int := 0;
    v_canceled int := 0;
begin
    perform public.logbook_import_assert_service();

    perform pg_advisory_xact_lock(hashtextextended('logbook_import:intake', 0));
    perform 1 from public.logbook_import_config c where c.id for update;
    perform 1 from public.logbook_import_jobs j where j.status = 'queued' for update;

    -- 1. Every row is meant, and `where true` says so. The clause is not decoration: a hosted
    -- project refuses a DELETE that has no WHERE clause on the connections the API uses, and
    -- that reaches a statement inside a function called over the API, as this one is. Without
    -- the clause the call would raise instead of stopping anything.
    delete from public.logbook_import_secrets s where true;
    get diagnostics v_logins = row_count;

    -- 2.
    update public.logbook_import_jobs j
    set status = 'canceled', code = 'canceled_by_service', finished_at = now()
    where j.status = 'queued';
    get diagnostics v_canceled = row_count;

    -- 3.
    update public.logbook_import_config c set enabled = false where c.id and c.enabled;

    return jsonb_build_object('logins_deleted', v_logins, 'canceled', v_canceled);
end;
$$;

revoke all on function public.logbook_import_emergency_stop() from public, anon, authenticated;
grant execute on function public.logbook_import_emergency_stop() to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_sweep: what the scheduler runs. The stamp that says the sweep is alive, and
-- the tidy. It answers what the tidy answers.
--
-- The stamp is what logbook_import_is_on() reads: no stamp in the last 15 minutes and the
-- import is off for everyone. The stamp and the tidy stand or fall together, so a sweep whose
-- tidy fails leaves no stamp and the import closes. The stamp is written first, because the
-- config row is the one thing here that is waited for, and nothing is held while it is.
--
-- It calls nothing outside this file.
--
-- Private: run by the scheduler, or by the owner by hand. Executable by no API role: not by
-- anon or authenticated, and not by the service role either.
create or replace function public.logbook_import_sweep()
    returns jsonb
    language plpgsql
    set search_path = ''
as $$
begin
    update public.logbook_import_config c set last_sweep_at = now() where c.id;
    return public.logbook_import_tidy();
end;
$$;

revoke all on function public.logbook_import_sweep() from public, anon, authenticated;

-- The service role as well. A hosted project grants that role EXECUTE on every new function.
-- Inside a guard, as for the sealed logins: where there is no such role there is nothing to
-- revoke.
do $$
begin
    if exists (select 1 from pg_roles where rolname = 'service_role') then
        revoke all on function public.logbook_import_sweep() from service_role;
    end if;
end $$;

-- The schedule: the sweep, every 5 minutes, under one fixed name. Scheduling a name that is
-- already there replaces that job, so running this file twice leaves one job.
--
-- pg_cron is switched on in the dashboard and is not created here (as pg_net is not, for the
-- owner ping). Where it is not switched on there is no `cron` schema and nothing is scheduled:
-- the file still applies, and the import stays off for everyone until a sweep runs, because a
-- sweep that never ran reads as stale.
do $$
begin
    if to_regnamespace('cron') is null then
        raise notice 'logbook import: there is no cron schema, so the sweep is not scheduled. Switch pg_cron on and run this file again.';
        return;
    end if;
    perform cron.schedule('logbook_import_sweep', '*/5 * * * *', 'select public.logbook_import_sweep()');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- THE OWNER PING, from the request rows.
--
-- Whoever changes a request row (a function of this file, the scheduler, the owner by hand),
-- the owner hears of three things: a waiting request was added, a request expired, and a
-- request failed with login_unclear or service_error. Everything else is silent here: a pickup,
-- a stage, a success, a cancel, a rejected login. The sentences are logbook_import_ping_owner()'s.
--
-- An AFTER trigger: by then the row is written, and the post sits inside the helper's handler,
-- so a post that cannot be sent never undoes the change that caused it.
--
-- A service_error has two sentences: the import service reported it, or the tidy failed a
-- request that went silent. The tidy says which by a mark, the custom setting
-- `logbook_import.silent_job`, and the mark has the form of the quiet flag in the second
-- file: its value is the id of the transaction that is failing the silent request, set for
-- that transaction only, and it counts only while it names the transaction this trigger runs
-- in. A plain `on` would not do. A setting can outlive the call that made it (the API serves
-- one caller after another on the same connections, and a signed-in caller can set a custom
-- setting for themselves), and a failure reported later on such a connection would be sent to
-- the owner as a request gone silent. An id left behind names a transaction that is over and
-- marks nothing. The tidy also empties the setting right after its statement, so a failure
-- reported later in the SAME transaction is sent as what it is. Unset, empty, or anything
-- else: service_error. (A row change always has a transaction id by the time an AFTER trigger
-- runs.)
--
-- Private, like the helper: it has no rights of its own and runs as whoever changed the row,
-- which is always the owner of the tables (no client role can write a request row).
create or replace function public.logbook_import_jobs_ping()
    returns trigger
    language plpgsql
    set search_path = ''
as $$
begin
    if tg_op = 'INSERT' then
        if new.status = 'queued' then
            perform public.logbook_import_ping_owner('new_request');
        end if;
    elsif new.status is distinct from old.status then
        if new.status = 'expired' then
            perform public.logbook_import_ping_owner('expired');
        elsif new.status = 'failed' and new.code = 'login_unclear' then
            perform public.logbook_import_ping_owner('login_unclear');
        elsif new.status = 'failed' and new.code = 'service_error' then
            perform public.logbook_import_ping_owner(
                case when current_setting('logbook_import.silent_job', true) = pg_current_xact_id_if_assigned()::text
                     then 'silent_job' else 'service_error' end
            );
        end if;
    end if;
    return null;
end;
$$;

revoke all on function public.logbook_import_jobs_ping() from public, anon, authenticated;

drop trigger if exists logbook_import_jobs_ping on public.logbook_import_jobs;
create trigger logbook_import_jobs_ping
    after insert or update of status on public.logbook_import_jobs
    for each row execute function public.logbook_import_jobs_ping();

-- ─────────────────────────────────────────────────────────────────────────────
-- THE LIVE NUDGE, to the person's own screen. The form of 0012.
--
-- logbook_import_nudge_person: one private broadcast to one person, saying only "something
-- about your import changed". The topic is logbook-import:<the person's id>, the event is
-- import-changed and the payload is empty: the screen answers by reading the overview again,
-- which is the only place anything is told. A nudge that is lost costs nothing (the screen also
-- reads when it is opened and when it comes back to the front), and a nudge that cannot be
-- sent never undoes what the caller did: the send sits inside a handler that swallows every
-- error. Handed no person, it sends nothing.
--
-- Private: runs as whoever calls it. Executable by no client role (with it, a caller could
-- nudge anyone).
create or replace function public.logbook_import_nudge_person(p_user_id uuid)
    returns void
    language plpgsql
    set search_path = ''
as $$
begin
    if p_user_id is null then
        return;
    end if;
    begin
        perform realtime.send(
            payload => '{}'::jsonb,
            event   => 'import-changed',
            topic   => 'logbook-import:' || p_user_id::text,
            private => true
        );
    exception when others then
        null;  -- a nudge that cannot be sent never undoes what the caller did
    end;
end;
$$;

-- The trigger on the request rows: every new row, and every change of a row's status or stage,
-- nudges the person the row belongs to, whoever made the change. A row that is written without
-- either of the two changing (a sign of life, the seen mark) sends nothing.
--
-- Private, like the helper: no rights of its own.
create or replace function public.logbook_import_jobs_nudge()
    returns trigger
    language plpgsql
    set search_path = ''
as $$
begin
    if tg_op = 'UPDATE'
       and new.status is not distinct from old.status
       and new.stage is not distinct from old.stage then
        return null;
    end if;
    perform public.logbook_import_nudge_person(new.user_id);
    return null;
end;
$$;

revoke all on function public.logbook_import_nudge_person(uuid),
                       public.logbook_import_jobs_nudge()
    from public, anon, authenticated;

drop trigger if exists logbook_import_jobs_nudge on public.logbook_import_jobs;
create trigger logbook_import_jobs_nudge
    after insert or update of status, stage on public.logbook_import_jobs
    for each row execute function public.logbook_import_jobs_nudge();

-- Who may listen. Realtime decides whether a signed-in person may join a private topic by
-- reading realtime.messages under row level security, with realtime.topic() set to the topic
-- asked for. A person may receive on logbook-import:<their own id> and on no other topic of
-- this form. There is no policy for writing: nobody publishes here but the trigger above.
--
-- The topic is whatever the client typed, so the uuid cast must be out of reach for anything
-- that is not a uuid. A CASE is evaluated in order: only a topic that matches the whole
-- pattern is cast, and every other topic is answered with false instead of an error. (The
-- same form as "Members receive session broadcasts" in 0012, which stays as it is: the two
-- policies answer for different topics.)
drop policy if exists "People receive their own logbook import nudges" on realtime.messages;
create policy "People receive their own logbook import nudges"
    on realtime.messages for select to authenticated
    using (
        realtime.messages.extension = 'broadcast'
        and case
            when realtime.topic() ~
                 '^logbook-import:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
            then substring(realtime.topic() from 'logbook-import:(.*)')::uuid = (select auth.uid())
            else false
        end
    );

-- ─────────────────────────────────────────────────────────────────────────────
-- ascents.imported: the hidden mark. It is added LAST in the file on purpose.
--
-- Adding a column takes the strongest lock there is on the logbook's table: while it is held
-- nobody reads a climb and nobody writes one. A lock is kept until its transaction ends, and
-- the file is one transaction when it is run whole. Added last, the lock is let go the moment
-- it is taken. Anywhere earlier, every logbook read and write would wait for the rest of the
-- file. (A second run takes the same lock, for as short a time, and adds nothing.)
--
-- The default is a constant, so adding the column rewrites nothing and every climb already
-- logged reads false. Nothing above needs the column while the file runs: the overview reads
-- it, and its body is looked at when it is called, not when it is created.
alter table public.ascents add column if not exists imported boolean not null default false;
comment on column public.ascents.imported is
    'True when the climb came from a logbook import.';

-- ─────────────────────────────────────────────────────────────────────────────
-- Account deletion: no change needed. public.delete_user() deletes the caller's row in
-- auth.users. Requests and waiting climbs cascade from it, a sealed login cascades from its
-- request, and the invite cascades from the profile, which cascades from the account. The
-- config row names the import service's account by a plain id and is never touched.
--
-- Manual steps (no SQL equivalent), in this order:
--   1. In the dashboard, check that pg_net and pg_cron are switched on (Database → Extensions)
--      and that Realtime authorization for private topics is on (as for 0012).
--   2. Apply this migration to the Supabase project (SQL Editor → paste + Run, or
--      `supabase db push`), and 0025_logbook_import_save.sql straight after it.
--   3. Check the schedule, in the SQL Editor:
--          select jobname, schedule, command from cron.job where jobname = 'logbook_import_sweep';
--      One row, `*/5 * * * *`. Within 5 minutes logbook_import_config.last_sweep_at is stamped,
--      and it moves every 5 minutes from then on. No row means pg_cron was off when the file
--      ran: switch it on and run the file again.
--   4. Check with the PUBLIC key, before any app that calls these functions ships.
--      Signed out: each of the four functions for a person and each of the import service's
--      seven is refused, and so is a select on each of the five tables.
--      Signed in as an account that is not invited: the overview answers with available false,
--      a request answers "not_invited", a cancel answers "not_waiting", a select on
--      logbook_import_jobs returns no row, and a select on the other four tables is refused.
--      Each of the import service's seven functions raises "not the import service".
--      The request and the overview run the lock and the tidy on the hosted project and write
--      nothing.
--   5. Check that the service role holds nothing on the sealed logins and may not run the
--      sweep, in the SQL Editor:
--          select has_table_privilege('service_role', 'public.logbook_import_secrets', 'select'),
--                 has_function_privilege('service_role', 'public.logbook_import_sweep()', 'execute');
--      Both answers are false.
--   6. Nothing else is needed to leave the import off: the switch is created off.
--
-- To switch the import on later, by hand in the dashboard (Table Editor), in this order:
--   a. logbook_import_config: set service_user_id (the account the import service signs in
--      as), key_id (the id of the public key the app is built with) and webhook_url (the
--      owner's incoming webhook; never commit it).
--   b. logbook_import_access: one row per invited account.
--   c. logbook_import_config: set enabled to true. The import becomes available only while
--      last_sweep_at is fresh.
--
-- To stop new requests and pickups at once, in the SQL Editor:
--     update public.logbook_import_config set enabled = false where id;
-- (The table has one row. `where id` names it, and keeps the statement one that is accepted
-- wherever an UPDATE without a WHERE clause is refused.)
-- Waiting requests stay as they are: their people still see them and can cancel them, and the
-- tidy still expires them, and deletes their sealed logins, after 24 hours. (The import
-- service's emergency stop does more in one step: it also deletes every sealed login and
-- cancels every waiting request.) Turning the switch on again is done here, by hand, and
-- nowhere else.
-- ─────────────────────────────────────────────────────────────────────────────
