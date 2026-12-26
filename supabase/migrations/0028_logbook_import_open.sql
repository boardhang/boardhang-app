-- 0028_logbook_import_open.sql: the logbook import can be opened to every signed-in account.
-- Needs 0024 and 0025. Safe to run on top of itself. Applying it changes nothing for anyone:
-- the import stays with the invited accounts until the owner turns `open_to_all` on.
--
-- ⚠️ 0024 makes six of the functions below in their older form. Whoever runs 0024 again has to
-- run this file again straight after it, or the import is for invited accounts only.
--
-- WHAT IS NEW
--   logbook_import_config gets three columns:
--     open_to_all    the switch of this file. Created OFF. On: every real signed-in account may
--                    use the import (logbook_import_may_use). Off again: only invited accounts
--                    may, and the next tidy cancels the waiting requests of everybody else and
--                    deletes their sealed logins, as when an invite is taken away.
--     daily_limit    how many requests all people together may make in 24 hours. 30 to begin
--                    with; empty means no limit; 0 means invited accounts only. Canceled
--                    requests do not count. An invited account is never refused for it, but its
--                    requests count.
--     full_ping_at   when the owner was last told that the limit was reached.
--
--   logbook_import_overview() has a tenth key:
--     full           boolean   the import is available to the caller, and the limit for all people
--                              together is reached: a request would answer "full" now
--   request_logbook_import() has one more answer, looked for after all the others:
--     {"result": "full"}       that limit is reached. Nothing is written.
--     "not_invited" now means: the import is not open to this account.
--   logbook_import_is_open() returns boolean, for signed-out people too: the import is on, swept
--     in the last 15 minutes and open to all. It is what a teaser asks. It says nothing else,
--     and it only reads.
--
--   logbook_import_fail() takes two more codes. Each is about one person's request, so the line
--   goes on, and neither counts as a failed sign-in for the pause:
--     logbook_empty       the logbook looked empty
--     login_not_entered   the login could not be entered, and no sign-in was tried
--   Two different people IN A ROW with the same one of these stop the line with it as the
--   reason, and the owner is told: then the fault is more likely ours. A success, or a failure
--   of another kind, in between ends the row. A rejected login does not, because it says
--   nothing about either.
--
-- WHAT KEEPS IT SAFE, beside what 0024 lists
--   1. Who may use the import is decided in ONE function, called by the tidy, the overview, the
--      request and the line, so the four cannot drift apart.
--   2. A real account: not an anonymous one, not deleted, not banned, with a confirmed address.
--      Looked up as the account is now, not as the token describes it.
--   3. The columns are the owner's: the table has no client privilege, and no function here
--      writes the first two.
--   4. The limit is counted under one lock, so requests at the same moment cannot pass it.
--   5. The only thing a signed-out caller may run is logbook_import_is_open(), which writes
--      nothing and takes no argument.

-- ─────────────────────────────────────────────────────────────────────────────
-- The guard: before anything is made.
do $$
begin
    if to_regprocedure('public.logbook_import_save(uuid, jsonb, int)') is null then
        raise exception '0028 stops here: apply 0024_logbook_import_jobs.sql and 0025_logbook_import_save.sql first';
    end if;
end $$;

alter table public.logbook_import_config
    add column if not exists open_to_all  boolean not null default false,
    add column if not exists daily_limit  int default 30
        constraint logbook_import_config_daily_limit check (daily_limit >= 0),
    add column if not exists full_ping_at timestamptz;
comment on column public.logbook_import_config.open_to_all is
    'Logbook import: on = every signed-in account may use it, off = invited accounts only.';
comment on column public.logbook_import_config.daily_limit is
    'Logbook import: requests of all people together in 24 hours. Empty = no limit. Invited accounts are never refused for it.';

-- The day's requests are counted by when they were made.
create index if not exists logbook_import_jobs_created_idx
    on public.logbook_import_jobs (created_at);

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_is_invited: is there a row on the invite list? Private.
create or replace function public.logbook_import_is_invited(p_user_id uuid)
    returns boolean
    language sql
    stable
    set search_path = ''
as $$
    select exists (select 1 from public.logbook_import_access a where a.user_id = p_user_id);
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_may_use: may this account use the import? Never null: no account, or a column
-- of the account that says nothing, reads as no. Private.
create or replace function public.logbook_import_may_use(p_user_id uuid)
    returns boolean
    language sql
    stable
    set search_path = ''
as $$
    select public.logbook_import_is_invited(p_user_id)
        or (exists (select 1 from public.logbook_import_config c where c.id and c.open_to_all)
            and exists (
                select 1 from auth.users u
                where u.id = p_user_id
                  and u.is_anonymous is false
                  and u.deleted_at is null
                  and (u.banned_until is null or u.banned_until <= now())
                  and u.email_confirmed_at is not null
            ));
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_day_is_full: is the limit for all people together reached? Private.
create or replace function public.logbook_import_day_is_full()
    returns boolean
    language sql
    stable
    set search_path = ''
as $$
    select coalesce((
        select (select count(*) from public.logbook_import_jobs j
                where j.created_at > now() - interval '24 hours' and j.status <> 'canceled') >= c.daily_limit
        from public.logbook_import_config c where c.id
    ), false);
$$;

revoke all on function public.logbook_import_is_invited(uuid),
                       public.logbook_import_may_use(uuid),
                       public.logbook_import_day_is_full()
    from public, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_is_open: what a teaser for signed-out people asks (see the header).
create or replace function public.logbook_import_is_open()
    returns boolean
    language sql
    stable
    security definer
    set search_path = ''
as $$
    select coalesce((
        select c.enabled and c.open_to_all and c.last_sweep_at >= now() - interval '15 minutes'
        from public.logbook_import_config c where c.id
    ), false);
$$;

revoke all on function public.logbook_import_is_open() from public, anon, authenticated;
grant execute on function public.logbook_import_is_open() to anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- The six functions of 0024 that change. Each is 0024's, whole, with the changed lines only;
-- what it does and why is written there. `create or replace` keeps the privileges 0024 gave.

-- The owner ping: three more events (daily_full, logbook_empty, login_not_entered).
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
        when p_event = 'daily_full' then
            'Boardhang: the logbook import has reached its limit for all people together (daily_limit). Until requests are more than 24 hours old, new ones are refused, except from invited accounts.'
        when p_event = 'logbook_empty' then
            'Boardhang: the logbooks of two different people in a row looked empty to the logbook import (logbook_empty). The line of waiting requests is stopped.'
        when p_event = 'login_not_entered' then
            'Boardhang: the logins of two different people in a row could not be entered by the logbook import (login_not_entered). The line of waiting requests is stopped.'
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

-- The tidy: rule 2 asks logbook_import_may_use().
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

    -- 2. Waiting, and the import is no longer open to the person: canceled by the service.
    with due as (
        select j.id
        from public.logbook_import_jobs j
        where j.status = 'queued'
          and not public.logbook_import_may_use(j.user_id)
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

-- The overview: `available` asks logbook_import_may_use(), and `full` is new.
create or replace function public.logbook_import_overview()
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_uid            uuid := auth.uid();
    v_available      boolean;
    v_full           boolean;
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
            'unseen',         null,
            'full',           false
        );
    end if;

    perform public.logbook_import_lock_person(v_uid);
    perform public.logbook_import_tidy();

    v_available := public.logbook_import_is_on();
    v_available := v_available and public.logbook_import_may_use(v_uid);
    v_full := v_available and not public.logbook_import_is_invited(v_uid) and public.logbook_import_day_is_full();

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
        'unseen',         v_unseen,
        'full',           v_full
    );
end;
$$;

-- The request: step 2 asks logbook_import_may_use(), and step 8 is new.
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

    -- 2. Open to this account? Before the switch is looked at, so an account it is not open to
    --    learns nothing about it.
    if not public.logbook_import_may_use(v_uid) then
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

    -- 8. Room for one more today? Not asked of an invited account. The lock is held to the end of
    --    the transaction, so of two people after the last place one waits here and then finds it
    --    taken. It is taken after the person's and the intake lock, always in that order.
    if not public.logbook_import_is_invited(v_uid) then
        perform pg_advisory_xact_lock(hashtextextended('logbook_import:day', 0));
        if public.logbook_import_day_is_full() then
            return jsonb_build_object('result', 'full');
        end if;
    end if;

    -- 9. Accepted. The request and its sealed login stand or fall together: the block is a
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

    -- The last place was just taken: the owner hears of it, at most once in 24 hours. The row is
    -- not waited for: when someone else holds it, the next request that fills the day tells them.
    if public.logbook_import_day_is_full() then
        perform 1 from public.logbook_import_config c
        where c.id and (c.full_ping_at is null or c.full_ping_at <= now() - interval '24 hours')
        for update skip locked;
        if found then
            update public.logbook_import_config c set full_ping_at = now() where c.id;
            perform public.logbook_import_ping_owner('daily_full');
        end if;
    end if;

    return jsonb_build_object('result', 'ok');
end;
$$;

-- The line: it asks logbook_import_may_use().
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
      and public.logbook_import_may_use(j.user_id)
      and exists (
          select 1 from public.logbook_import_secrets s
          where s.job_id = j.id and s.created_at > now() - interval '24 hours'
      );
$$;

-- A failure: two more codes, and when they stop the line.
create or replace function public.logbook_import_fail(p_job uuid, p_code text)
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_user      uuid;
    v_last_user uuid;
    v_last_code text;
begin
    perform public.logbook_import_assert_service();
    if p_code is null or p_code not in ('login_rejected', 'login_unclear', 'service_error',
                                             'logbook_empty', 'login_not_entered') then
        raise exception 'unknown failure code' using errcode = '22023';
    end if;

    update public.logbook_import_jobs j
    set status = 'failed', stage = null, code = p_code, finished_at = now()
    where j.id = p_job and j.status = 'running'
    returning j.user_id into v_user;
    if not found then
        return jsonb_build_object('result', 'gone');
    end if;

    if p_code in ('logbook_empty', 'login_not_entered') then
        -- One person's own matter, unless the request before it was another person's and ended
        -- the same way.
        select j.user_id, j.code into v_last_user, v_last_code
        from public.logbook_import_jobs j
        where j.id <> p_job
          and (j.status = 'succeeded' or (j.status = 'failed' and j.code is distinct from 'login_rejected'))
        order by j.finished_at desc nulls last, j.created_at desc, j.id desc
        limit 1;
        if v_last_code = p_code and v_last_user <> v_user then
            update public.logbook_import_config c
            set line_stopped = true, stop_reason = p_code
            where c.id;
            perform public.logbook_import_ping_owner(p_code);
        end if;
    elsif p_code <> 'login_rejected' then
        update public.logbook_import_config c
        set line_stopped = true, stop_reason = p_code
        where c.id;
    end if;
    return jsonb_build_object('result', 'ok');
end;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- Manual steps (no SQL equivalent):
--   1. Apply this file (SQL Editor, paste and Run, or `supabase db push`).
--   2. Check with the PUBLIC key, signed out: logbook_import_is_open() answers false, and the
--      overview and the request are refused.
--   3. Signed in as an account that is not invited: the overview answers available false and
--      full false, and a request answers "not_invited".
--   4. Release the app that knows "full", logbook_empty and login_not_entered BEFORE opening.
--
-- To open the import, in the SQL Editor:
--     update public.logbook_import_config set open_to_all = true where id;
-- To go back to invited accounts only (waiting requests of others are canceled within 5 minutes):
--     update public.logbook_import_config set open_to_all = false where id;
-- To change the limit (null for none):
--     update public.logbook_import_config set daily_limit = 100 where id;
