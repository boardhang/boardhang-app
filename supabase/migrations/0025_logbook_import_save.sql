-- 0025_logbook_import_save.sql
-- Logbook import, the second of two files: the part that writes climbs into a logbook.
-- 0024_logbook_import_jobs.sql is the first. It holds every table and column of the import;
-- this file needs it, and nothing in 0024 needs this file.
--
-- What it is for. An imported climb carries a hidden mark, ascents.imported (0024). This file
-- decides who may write that mark, lets the import write many climbs without nudging a live
-- session once for each, gives a problem's holds the fingerprint by which a waiting climb
-- finds its problem in the catalog, and gives the owner a list of the problems most waited
-- for.
--
-- One extension, four functions, one trigger, one index and one view:
--   • uuid-ossp, in the `extensions` schema. An imported climb gets a computed id (a UUIDv5),
--     so that importing the same logbook again adds only what is new.
--   • ascents_pin_imported()         — a trigger function, and the BEFORE INSERT OR UPDATE
--                                      trigger of the same name on ascents: the pin on the
--                                      mark.
--   • logbook_import_quiet_nudges()  — sets the quiet flag for the rest of the transaction
--                                      that calls it. No client role may execute it.
--   • ascents_emit_activity()        — the function behind 0012's trigger on ascents,
--                                      REPLACED: 0012's body, and an early return while the
--                                      quiet flag is set. The trigger itself is not touched.
--   • catalog_hold_key(jsonb)        — the fingerprint of a problem's holds. No client role
--                                      may execute it.
--   • catalog_problems_hold_key_idx  — an index on the catalog by board, angle and
--                                      fingerprint.
--   • logbook_import_most_waited     — a view for the owner: the problems imported climbs
--                                      wait for, most people first. No client access.
--
-- NOT YET IN THIS FILE: the save, the release of waiting climbs with its schedule, and the
-- removal of imported climbs. Until they are here nothing sets the mark, nothing sets the
-- quiet flag and nothing fills the waiting table.
--
-- THE MARK: WHO MAY WRITE IT
--   A write that arrives as `anon` or `authenticated` cannot change ascents.imported. Those
--   are the two roles a person's request through the API runs as, so this is every write a
--   person makes. On an insert the mark is stored false, whatever was sent. On an update it
--   keeps the value the row had, whatever was sent, with two exceptions, in which the person's
--   write takes the mark OFF (no write of theirs can put it on):
--     a. a deleted climb that still has the mark is brought back (`deleted` goes from true to
--        false), or
--     b. `tries` or `sent` changes on a marked climb that was not a send.
--   The app logs tries on a computed id, one row per problem and day, so a try logged by hand
--   can land on a row an import made. From then on the row holds the person's own numbers, and
--   without (b) a later removal of imported climbs would take it along. A change to anything
--   else (stars, comment, date, grade vote), and any change to an imported send, keeps the
--   mark.
--
--   The trigger knows the writer by `current_user`, which is why its function is NOT
--   SECURITY DEFINER: it has to run as the role that writes. A write as any other role is
--   left as it is: the table owner in the SQL Editor, the service role, and above all a
--   SECURITY DEFINER function made by the role that applies this file, which is what the save,
--   the release and the removal will be. Inside those, `current_user` is that role, so they
--   write the mark as they see fit, and the two exceptions are not applied to them.
--   A setting is not used for this. 0011 records that a signed-in session can set a custom
--   setting for itself; it cannot choose the role it arrives as.
--
-- THE QUIET FLAG
--   0012's trigger nudges a person's live sessions once for every climb written. An import
--   writes hundreds in one go, so the save, the release and the removal will each
--       perform public.logbook_import_quiet_nudges();
--   before they write, and afterwards call 0012's public.emit_ascent_activity(person, board)
--   once for each board they touched. That function is not changed, and the flag does not
--   quiet it.
--   The flag is the custom setting `logbook_import.quiet`, set for the calling transaction
--   only, and its value is that transaction's id. ascents_emit_activity() returns early only
--   when the setting names the transaction that is doing the write. So the flag ends with its
--   transaction twice over: the setting is dropped at commit or rollback, and a value left
--   behind by any other means names a transaction that is over and quiets nothing. (The API
--   serves one person after another on the same connections; a flag that outlived its
--   transaction would silence the next person's nudges.) Unset, empty, or anything else: the
--   nudge goes out as before.
--   Unlike the mark, this may rest on a setting. A session that sets it for itself, to the id
--   of its own transaction, quiets its own nudge for that one transaction and gains nothing:
--   the nudge only tells the person's own crew to read again, and the pin does not look at
--   the setting. A filter on the mark would be wrong here: a hand edit of an imported climb
--   must still nudge the crew.
--
-- THE FINGERPRINT
--   catalog_hold_key(holds) gives the key that hold_key() in scripts/catalog_lib.py gives for
--   the same holds, which is the `hold_key` of the snapshots in catalog-data/: every hold
--   written as "c,r,t", those texts sorted and joined with ";", hashed with SHA-256, in hex.
--   An empty list is the hash of the empty text. No value and JSON null count as an empty
--   list, as in the Python.
--   The sort is `collate "C"`: byte order, which in a UTF-8 database is the code point order
--   Python sorts by. Left to the database's own collation the order can differ (a collation
--   that passes over the commas puts "10,1,right" before "1,10,right"), and the key with it.
--   A value that is not a list of holds has NO key (null), which matches nothing, and the
--   function never raises: it sits in an index on the catalog, where an error would refuse
--   the catalog write. A hold is an object whose `c` and `r` are whole numbers and whose `t`
--   is text. One hold that is not makes the whole value keyless, so that no key is ever made
--   from part of a list. On such values the Python does something else (it raises on some and
--   makes a key from others); the catalog holds none of them. One thing the function cannot
--   see: jsonb does not keep how a number was written, so 1e2 is the whole number 100 here.
--   IMMUTABLE is true of it: the result depends on the argument and on nothing else.
--   (convert_to is marked STABLE because it reads the database's encoding, which a database
--   never changes.) The index keeps each key as it was computed when its row was written. If
--   this function is ever changed to give another result, rebuild the index:
--       reindex index public.catalog_problems_hold_key_idx;
--
--   Why an index on the function and not a stored key: the catalog table holds a problem's
--   holds and no key, and it is written from more than one place (the catalog import, the
--   Table Editor). A stored key would have to be filled in by every one of them, or by a
--   trigger on the catalog, and could then disagree with the holds beside it. The index
--   computes the key inside the database as a row is written, and there is nothing to keep in
--   step. It costs a catalog write some tens of microseconds a row.
--   The index runs the function as whoever writes the catalog row, so that role needs EXECUTE
--   on it. The table owner has it, and the service role, which the catalog import writes as,
--   is granted it below. No client role can write the catalog, and reading it needs no right
--   on the function.
--
-- THE VIEW
--   logbook_import_most_waited has one row for each problem that climbs wait for: the board
--   (layout_id), the angle, the name most of those climbs carry, the fingerprint (hold_key),
--   and how many people and how many climbs wait. Most people first, then most climbs. The
--   owner reads it in the dashboard to see which problems the catalog should get next.
--   It is made with security_invoker: it reads the waiting table with the rights of whoever
--   asks, never with its owner's. Every privilege on it is revoked from PUBLIC, anon and
--   authenticated. Were SELECT on it granted back by mistake, the read would still be refused
--   at the waiting table, which has no client privilege and no policy (0024).
--
-- What makes it safe. It creates no table and changes no row. Two things in it run on every
-- write to a logbook, and one on every write to the catalog:
--   • the pin sets `imported` in the row being written and does nothing else. It reads only
--     that row, raises nothing and refuses no write; every other column is stored as sent.
--   • the nudge function is 0012's with one comparison in front of it. With the flag unset it
--     does what it did, and 0012's own suite runs on it again in the migration test.
--   • the fingerprint function never raises, so it cannot refuse a catalog write.
-- After the extension the file runs a guard, and stops there, before anything else is made,
-- on a database older than Postgres 15 (the view's security_invoker needs it) and on one
-- where 0024 has not been applied (the pin would then fail every logbook write, for want of
-- the column).
--
-- Safe to run twice: the functions, the trigger and the view are replaced in place (the
-- trigger with CREATE OR REPLACE, so that there is no moment without the pin), the extension
-- and the index are made only when missing, and the privilege statements repeat to no effect.
--
-- Statement order: uuid-ossp → the guard → the fingerprint (function, privileges, index) →
-- the pin (function, trigger, privileges) → the quiet flag (the helper, then 0012's function
-- replaced) → the view.
-- The index comes BEFORE the trigger on purpose. Making a trigger locks ascents against
-- writes until the transaction ends, and the file is one transaction when it is run whole
-- (pasted into the SQL Editor, or by `supabase db push`). Building the index is the one slow
-- statement here. With the trigger made after it, logbook writes wait only for the moment
-- the last statements take; the other way round they would wait for as long as the index
-- takes to build.

create extension if not exists "uuid-ossp" with schema extensions;

do $$
begin
    if current_setting('server_version_num')::int < 150000 then
        raise exception '0025_logbook_import_save.sql needs Postgres 15 or newer, and this is %',
            current_setting('server_version');
    end if;
    if to_regclass('public.logbook_import_waiting') is null
       or not exists (select 1 from pg_attribute a
                      where a.attrelid = to_regclass('public.ascents')
                        and a.attname = 'imported'
                        and not a.attisdropped) then
        raise exception 'public.ascents has no "imported" column, or public.logbook_import_waiting is missing: apply 0024_logbook_import_jobs.sql first';
    end if;
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- catalog_hold_key: the fingerprint of a problem's holds (see THE FINGERPRINT above).
--
-- Every hold of the list becomes its "c,r,t" text, or null when it is not a hold. `->` on
-- anything but an object gives null, so a list entry that is not an object fails the first
-- test like any other. One null and the whole value has no key. A hold listed twice counts
-- twice, as in the Python.
create or replace function public.catalog_hold_key(p_holds jsonb)
    returns text
    language plpgsql
    immutable
    set search_path = ''
as $$
declare
    v_joined text;
    v_bad    bigint;
begin
    if p_holds is null or jsonb_typeof(p_holds) = 'null' then
        return encode(sha256(''::bytea), 'hex');
    end if;
    if jsonb_typeof(p_holds) <> 'array' then
        return null;
    end if;

    select coalesce(string_agg(s.hold, ';' order by s.hold collate "C"), ''),
           count(*) filter (where s.hold is null)
    into v_joined, v_bad
    from (
        select case
                   when jsonb_typeof(h -> 'c') = 'number' and (h ->> 'c') ~ '^-?[0-9]+$'
                    and jsonb_typeof(h -> 'r') = 'number' and (h ->> 'r') ~ '^-?[0-9]+$'
                    and jsonb_typeof(h -> 't') = 'string'
                   then (h ->> 'c') || ',' || (h ->> 'r') || ',' || (h ->> 't')
               end as hold
        from jsonb_array_elements(p_holds) as h
    ) s;
    if v_bad > 0 then
        return null;
    end if;
    return encode(sha256(convert_to(v_joined, 'UTF8')), 'hex');
end;
$$;

-- The service role is named only where there is one: it is the role the catalog import writes
-- as, and the index below runs this function as the writer.
revoke all on function public.catalog_hold_key(jsonb) from public, anon, authenticated;

do $$
begin
    if exists (select 1 from pg_roles where rolname = 'service_role') then
        grant execute on function public.catalog_hold_key(jsonb) to service_role;
    end if;
end $$;

-- A waiting climb is matched to the catalog by board, angle and fingerprint. The release looks
-- at every waiting climb each time it runs, and this keeps each look a single index probe.
create index if not exists catalog_problems_hold_key_idx
    on public.catalog_problems (layout_id, angle, public.catalog_hold_key(holds));

-- ─────────────────────────────────────────────────────────────────────────────
-- ascents_pin_imported: the pin on the mark (see THE MARK above).
--
-- Not SECURITY DEFINER, on purpose: `current_user` must be the role that writes. BEFORE, so
-- that it can change the row on its way in; on INSERT and on UPDATE, so that an upsert is
-- covered on both of its paths. It fires before 0002's ascents_set_updated_at (triggers of one
-- kind fire in name order), and neither touches what the other sets.
create or replace function public.ascents_pin_imported()
    returns trigger
    language plpgsql
    set search_path = ''
as $$
begin
    if current_user not in ('anon', 'authenticated') then
        return new;
    end if;

    if tg_op = 'INSERT' then
        new.imported := false;
        return new;
    end if;

    new.imported := old.imported;
    if old.imported then
        if (old.deleted and not new.deleted)
           or (not old.sent and (new.tries is distinct from old.tries
                                 or new.sent is distinct from old.sent)) then
            new.imported := false;
        end if;
    end if;
    return new;
end;
$$;

create or replace trigger ascents_pin_imported
    before insert or update on public.ascents
    for each row execute function public.ascents_pin_imported();

revoke all on function public.ascents_pin_imported() from public, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_quiet_nudges: sets the quiet flag for the rest of the calling transaction
-- (see THE QUIET FLAG above). It gives the transaction an id if it has none yet, which a
-- transaction that is about to write would get anyway.
--
-- Private: for the save, the release and the removal, which call it as their owner.
-- Executable by no client role.
create or replace function public.logbook_import_quiet_nudges()
    returns void
    language plpgsql
    set search_path = ''
as $$
begin
    perform set_config('logbook_import.quiet', pg_current_xact_id()::text, true);
end;
$$;

revoke all on function public.logbook_import_quiet_nudges() from public, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- ascents_emit_activity: the function behind 0012's trigger of the same name, replaced. The
-- body is 0012's with the first three lines added: nothing is sent while the quiet flag names
-- this transaction. A write always has a transaction id by the time an AFTER trigger runs.
-- With the setting unset the comparison is null, and the nudge goes out.
-- Still SECURITY DEFINER with an empty search_path, as in 0012: replacing a function resets
-- whatever is not written out again.
create or replace function public.ascents_emit_activity()
    returns trigger
    language plpgsql
    security definer
    set search_path = ''
as $$
begin
    if current_setting('logbook_import.quiet', true) = pg_current_xact_id_if_assigned()::text then
        return null;
    end if;
    perform public.emit_ascent_activity(new.user_id, new.board_layout_id);
    return null;
end;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_most_waited: the owner's list (see THE VIEW above).
--
-- One row per board, angle and fingerprint. The name is the one most of the waiting climbs
-- carry, spaces at its ends not counted and blank names left out; of two names equally common,
-- the first in sort order. The order ends on board, angle and fingerprint, so that problems
-- with the same counts come in the same order every time.
create or replace view public.logbook_import_most_waited
    with (security_invoker = true)
as
select w.layout_id,
       w.angle,
       coalesce(mode() within group (order by nullif(btrim(w.problem_name), '')), '') as problem_name,
       w.hold_key,
       count(distinct w.user_id) as people,
       count(*) as climbs
from public.logbook_import_waiting w
group by w.layout_id, w.angle, w.hold_key
order by count(distinct w.user_id) desc, count(*) desc, w.layout_id, w.angle, w.hold_key;

revoke all on table public.logbook_import_most_waited from public, anon, authenticated;

comment on view public.logbook_import_most_waited is
    'Logbook import: the problems imported climbs wait for, most people first. For the owner, in the dashboard. No client access.';

-- ─────────────────────────────────────────────────────────────────────────────
-- Manual steps (no SQL equivalent), in this order:
--   1. Apply 0024_logbook_import_jobs.sql, then this file straight after it (SQL Editor →
--      paste + Run, or `supabase db push`). Building the index reads every catalog problem
--      once and takes a few seconds. The catalog can be read meanwhile; writes to it wait.
--      Logbook writes wait only for the moment at the end in which the trigger is made.
--   2. In the SQL Editor, check the fingerprint on this database. The migration test cannot
--      stand in for this: its Postgres sorts text bytewise whatever the collation, and a
--      hosted project does not. Both must answer true. The second is a problem from
--      catalog-data/moonboard2016_40.json whose holds a collation that passes over commas
--      sorts in another order:
--          select public.catalog_hold_key('[]'::jsonb)
--                 = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
--          select public.catalog_hold_key(
--                     '[{"c":6,"r":2,"t":"start"},{"c":1,"r":8,"t":"right"},{"c":5,"r":12,"t":"right"},
--                       {"c":5,"r":14,"t":"right"},{"c":10,"r":18,"t":"end"}]'::jsonb)
--                 = 'bbba53b24257497b31cc62ca156edf3834ddf2f150674446c1c13a2a69a9897a';
--      And this should answer 0. A catalog problem counted here has holds that cannot be read
--      as a list of holds: it has no fingerprint, and a waiting climb can find it by its
--      catalog id only. Look at each one before the import is switched on:
--          select count(*) from public.catalog_problems
--           where public.catalog_hold_key(holds) is null;
--   3. In the app, signed in: log a climb by hand, change it and delete it. Each must go
--      through as it did before.
--   4. Before the import is switched on for the first time, check that no climb carries the
--      mark yet. Between the two files a signed-in person could set it on their own climbs,
--      and the pin leaves a mark that is already there alone. This should answer 0:
--          select count(*) from public.ascents where imported;
--      If it does not, nothing has been imported yet, so every mark is one a person set:
--          update public.ascents set imported = false where imported;
--
-- BACK-OUT. If a logbook write misbehaves after this file is applied, run the two statements
-- between the rules below in the SQL Editor, without the "-- " that starts each line. The
-- first takes the pin away. The second puts the function behind 0012's trigger back as 0012
-- made it.
-- What that gives up: a signed-in person can again set the mark on their own climbs through
-- the API, as between the two files, and the quiet flag quiets nothing. So keep the import
-- switched off meanwhile (0024: update public.logbook_import_config set enabled = false where id;),
-- and apply this file again to put both back.
-- The fingerprint, its index and the view take no part in a logbook write, and stay. If it is
-- a write to the CATALOG that misbehaves, drop the index instead, and apply this file again
-- to build it anew:
--     drop index if exists public.catalog_problems_hold_key_idx;
--
-- ----------------------------------------------------------------------------- back-out
-- drop trigger if exists ascents_pin_imported on public.ascents;
--
-- create or replace function public.ascents_emit_activity()
--     returns trigger
--     language plpgsql
--     security definer
--     set search_path = ''
-- as $$
-- begin
--     perform public.emit_ascent_activity(new.user_id, new.board_layout_id);
--     return null;
-- end;
-- $$;
-- ----------------------------------------------------------------------------- back-out
-- ─────────────────────────────────────────────────────────────────────────────
