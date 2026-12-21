-- 0022_session_nudge_helpers_private.sql
-- The two helpers that send a session's live nudges are for the triggers only. This file
-- takes away the right to run them from every role a client can be.
--
-- WHAT WAS LEFT OPEN
--   public.emit_ascent_activity(uuid, int)                    (0012)
--   public.emit_session_membership_change(uuid, uuid, text)   (0013)
-- Each was meant to run from its trigger and from nowhere else: 0012 says so beside its
-- revoke ("clients must not be able to fan out arbitrary nudges"). Both files wrote
-- `revoke all ... from public`. That takes away the right every role has by default. It does
-- not take away a right given to a role by name, and a hosted project gives every new
-- function in `public` to `anon` and `authenticated` by name, at the moment it is created.
-- So both helpers stayed callable through the API, signed in and signed out.
--
-- What a caller could do with that, for an account id or a session id they know:
--   • with the first helper, have a content-free "refresh" event sent to the live sessions
--     that account is in;
--   • with the second, have ANY of a session's events sent to its members, because the helper
--     passes on the event name it is given. That includes "the session ended", which makes
--     each member's app put the session away, and "left" with a member's id, which tells
--     that member they were removed. Both happen on the members' devices only: the session
--     itself stays live, and opening it again brings it back.
-- A session's id is a random UUID that its members know, so in practice the caller is
-- somebody who is or was in the session.
-- What they could not do: read anything, or write anything a person keeps. The events carry
-- an account id and nothing else, and only a session's members receive them.
--
-- THE CHANGE
-- One revoke, behind a guard: from PUBLIC, anon and authenticated, by name. This is the form
-- 0019 and 0020 already use.
--
-- WHY NOTHING ELSE CHANGES
--   • The two triggers still send. public.ascents_emit_activity() and
--     public.session_members_emit_membership() are SECURITY DEFINER, so they run the helpers
--     as their owner, whoever wrote the row. The owner keeps its right.
--   • No client calls either helper: not the web app, not the iOS app, not a script.
--   • The service role keeps what the project gave it. It is not a client.
--   • The other functions of 0001 to 0017 are meant to be called by a signed-in person and
--     are granted to `authenticated` on purpose. They are not touched here. (They were
--     left open to signed-out callers the same way: 0023 takes that away.)
--
-- Safe to run twice: a revoke of a right that is not there does nothing.
-- The file opens with a guard that stops it, with nothing revoked, where the revoke would
-- break a write: see the guard below.
--
-- FOR A LATER MIGRATION: `create or replace` keeps a function's privileges, so replacing
-- either helper keeps this revoke. Dropping one and creating it anew does not: the project
-- gives the new function to anon and authenticated again, and that migration must repeat
-- the revoke. The same holds for any new helper that only a trigger should run: revoke from
-- public, anon and authenticated, never from public alone.

-- ─────────────────────────────────────────────────────────────────────────────
-- Guard. The revoke is safe only where each trigger function runs as the owner of its helper.
-- A trigger function that ran as the person writing the row would need the very right taken
-- away below, and every logbook write (or every join and leave) by a signed-in person would
-- be refused from then on. 0012 and 0013 make all four functions SECURITY DEFINER with one
-- owner, so on a database built from this folder the guard passes. It is here for a database
-- that was changed by hand: it stops the file before anything is revoked.
do $$
declare
    v_pair   text[];
    v_helper regprocedure;
    v_caller regprocedure;
begin
    foreach v_pair slice 1 in array array[
        array['public.emit_ascent_activity(uuid, int)',                  'public.ascents_emit_activity()'],
        array['public.emit_session_membership_change(uuid, uuid, text)', 'public.session_members_emit_membership()']
    ] loop
        v_helper := to_regprocedure(v_pair[1]);
        v_caller := to_regprocedure(v_pair[2]);
        if v_helper is null or v_caller is null then
            raise exception '0022 stops here: % or % does not exist. Apply 0012_session_realtime.sql and 0013_session_membership_realtime.sql first.',
                v_pair[1], v_pair[2];
        end if;
        if not (select p.prosecdef from pg_proc p where p.oid = v_caller) then
            raise exception '0022 stops here: % is not SECURITY DEFINER, so it runs % as the person writing the row and needs the right this file takes away. Nothing was revoked.',
                v_pair[2], v_pair[1];
        end if;
        if (select p.proowner from pg_proc p where p.oid = v_caller)
           is distinct from (select p.proowner from pg_proc p where p.oid = v_helper) then
            raise exception '0022 stops here: % and % have different owners, so the trigger function could not run its helper once this file is applied. Nothing was revoked.',
                v_pair[2], v_pair[1];
        end if;
    end loop;
end $$;

revoke all on function public.emit_ascent_activity(uuid, int),
                       public.emit_session_membership_change(uuid, uuid, text)
    from public, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- Manual steps (no SQL equivalent), in this order:
--   0. Before applying, look at the four functions as they are on the project, in the SQL
--      Editor (this reads and changes nothing):
--          select proname, prosecdef, proowner::regrole
--            from pg_proc
--           where pronamespace = 'public'::regnamespace
--             and proname in ('emit_ascent_activity', 'emit_session_membership_change',
--                             'ascents_emit_activity', 'session_members_emit_membership');
--      Four rows, prosecdef true in each, and one owner for all four. The two trigger
--      functions reach the helpers only because they run as that owner. The file's guard
--      checks the same thing and stops if it does not hold; this look tells you beforehand,
--      and shows which role to apply the file as.
--   1. Apply this migration to the Supabase project (SQL Editor → paste + Run, or
--      `supabase db push`), as the role that owns the helpers, which is the role that applied
--      0012 and 0013. A revoke takes away only what the role running it gave. It takes no
--      lock a person would notice.
--   2. Check, in the SQL Editor. All four answers are false (a true means step 1 ran as
--      another role than the helpers' owner):
--          select has_function_privilege('anon',          'public.emit_ascent_activity(uuid, int)', 'execute'),
--                 has_function_privilege('authenticated', 'public.emit_ascent_activity(uuid, int)', 'execute'),
--                 has_function_privilege('anon',          'public.emit_session_membership_change(uuid, uuid, text)', 'execute'),
--                 has_function_privilege('authenticated', 'public.emit_session_membership_change(uuid, uuid, text)', 'execute');
--   3. Check from outside, signed out, with the project's public key. This is the call that
--      was accepted before; it must now be refused with "permission denied for function"
--      (the account id is made up, so nothing is sent either way):
--          POST <project url>/rest/v1/rpc/emit_ascent_activity
--          {"p_user_id": "00000000-0000-0000-0000-000000000000", "p_board_layout_id": 0}
--   4. Check that sessions still work, in the app with two signed-in accounts in one session:
--      one logs a climb and the other's screen shows it without a refresh; one leaves and the
--      other's roster shrinks.
--
-- BACK-OUT. Only if a signed-in write (logging a climb, joining or leaving a session) is
-- refused with "permission denied for function". A climb that saves but does not show on the
-- other screen is not this file: the triggers have no handler around the helper call, so a
-- helper they could not run would refuse the write, not lose the nudge. Try again with both
-- screens on the catalog, and leave the revoke in place.
-- The statement gives signed-in people the right back, which is all a trigger could be
-- missing (a signed-out caller writes neither a climb nor a membership, so anon gets nothing
-- back). Run it in the SQL Editor without the "-- " that starts each line:
--     grant execute on function public.emit_ascent_activity(uuid, int),
--                               public.emit_session_membership_change(uuid, uuid, text)
--         to authenticated;
-- That re-opens both helpers to every signed-in client, so it is a stopgap: find out why
-- step 0's answer was not what it should be, put it right, and apply this file again.
-- ─────────────────────────────────────────────────────────────────────────────
