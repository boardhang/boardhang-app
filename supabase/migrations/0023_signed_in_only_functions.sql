-- 0023_signed_in_only_functions.sql
-- Ten functions are for a signed-in person. This file takes away the right to run them from
-- a caller who is not signed in.
--
-- WHAT WAS LEFT OPEN
--   public.delete_user()                          (0001, replaced in 0008 and 0009)
--   public.is_list_member(uuid, uuid)             (0003)
--   public.is_session_member(uuid, uuid)          (0007)
--   public.join_session_by_token(uuid)            (0007)
--   public.session_member_ascents(uuid)           (0007)
--   public.touch_session(uuid)                    (0007)
--   public.session_invite_token(uuid)             (0007)
--   public.reorder_session_queue(uuid, uuid[])    (0015)
--   public.list_my_live_sessions()                (0016)
--   public.set_session_lit_problem(uuid, text)    (0017)
-- Each of those files wrote `revoke all ... from public`, then `grant execute ... to
-- authenticated`. This is the trap 0022 describes: the revoke takes away the right every role
-- has by default and leaves a right given to a role by name, and a hosted project gives every
-- new function in `public` to `anon` by name at the moment it is created. So all ten stayed
-- callable through the API by a caller who is not signed in.
--
-- What a signed-out caller could do with that:
--   • with is_session_member and is_list_member, which answer for whatever pair of ids they
--     are given: learn whether an account is in a session, or on a list. That takes the id
--     of the session (or list), a random UUID shown only to its members, and an account id.
--     Account ids are not secret: every signed-in person can read them from profiles. So in
--     practice the caller is somebody who is, or was, in the session.
--   • with join_session_by_token: learn whether an invite they already hold is still live,
--     and for a live one the id of its session, from the error. Nothing is written: a member
--     with no account is refused by the table.
--   • with the other seven: nothing. Each works from auth.uid(), which is null for a
--     signed-out caller. Five raise an error and leave nothing behind, and delete_user()
--     and list_my_live_sessions() find nothing to act on.
-- Nothing could be written, and nothing read but those answers.
--
-- THE CHANGE
-- One block: four guards, the revoke from PUBLIC and anon by name, the grant to authenticated
-- said again, and a check of the result. The grant is repeated so that the end state is the
-- same whatever the project's defaults handed out (the form 0019 uses: revoke, then grant).
-- The block is one statement, so it holds or fails as a whole: where a guard or the check
-- raises, nothing has changed, however the file was run.
--
-- WHAT THE GUARDS AND THE CHECK ARE FOR
--   • A function runs with the rights of whoever reaches it. A row policy runs its functions
--     as the person reading, and so does a view, a column default or a check constraint. If
--     a signed-out person reaches one of the ten that way, their read or write would be
--     refused with "permission denied for function" from then on, where today it goes
--     through. So the file stops, with nothing revoked, where a row policy that a signed-out
--     read is checked against calls one of the ten, and where anything that is not a row
--     policy is recorded as using one. Every policy 0003 to 0017 make with these functions is
--     written `to authenticated`, and nothing else in this folder uses them outside a
--     SECURITY DEFINER function, so on a database built from this folder both guards pass.
--     They are here for a database that was changed by hand.
--   • The file also stops where either helper of 0022 is open again to PUBLIC, anon or
--     authenticated. 0022 itself only shows that in a manual step; this makes it a gate.
--   • The check after the revoke raises if PUBLIC or anon is still on the privilege list of
--     any of the ten, or authenticated is not. A REVOKE takes away only what the role running
--     it gave: run by another role it can finish with a warning and change nothing. The
--     check turns that into an error.
--
-- WHY NOTHING ELSE CHANGES
--   • A signed-in person keeps every right: `authenticated` is granted all ten, as before.
--   • The row policies still work. They call the two membership functions as the signed-in
--     person reading, who keeps the right. A signed-out read is not checked against them.
--   • Six of the other eight call is_session_member themselves (all but delete_user and
--     join_session_by_token). They are SECURITY DEFINER, so they call it as their owner, who
--     keeps the right.
--   • No client calls any of the ten while signed out: the web app and the iOS app reach
--     them from signed-in screens only.
--   • The service role keeps what the project gave it. It is not a client.
--   • Trigger functions are not touched. Postgres refuses to run one outside its trigger.
--
-- NOT CLOSED HERE
-- A signed-in person can still ask is_session_member and is_list_member about any pair of
-- ids, and signing up is open to anybody. Account ids are readable by every signed-in
-- person, so that takes only the session or list id: somebody who left a session can still
-- check who is in it. The row policies call the two functions as the person reading, so the
-- right cannot be taken from `authenticated` without rewriting those policies. That is its
-- own change.
--
-- Safe to run twice: a revoke of a right that is not there does nothing, and neither does a
-- grant of a right that is.
--
-- FOR A LATER MIGRATION: `create or replace` keeps a function's privileges, so replacing one
-- of the ten keeps this revoke. Dropping one and creating it anew does not: the project gives
-- the new function to anon again. Any new function for signed-in people only: revoke from
-- public and anon by name, then grant to authenticated. Never from public alone.

do $$
declare
    v_names constant text[] := array[
        'public.delete_user()',
        'public.is_list_member(uuid, uuid)',
        'public.is_session_member(uuid, uuid)',
        'public.join_session_by_token(uuid)',
        'public.session_member_ascents(uuid)',
        'public.touch_session(uuid)',
        'public.session_invite_token(uuid)',
        'public.reorder_session_queue(uuid, uuid[])',
        'public.list_my_live_sessions()',
        'public.set_session_lit_problem(uuid, text)'
    ];
    v_name  text;
    v_fns   oid[] := '{}';
    v_found text;
begin
    -- ── Guard 1: the ten are there.
    foreach v_name in array v_names loop
        if to_regprocedure(v_name) is null then
            raise exception '0023 stops here: % does not exist. Apply the migrations up to 0017_session_lit_problem.sql first. Nothing was revoked.',
                v_name;
        end if;
        v_fns := v_fns || to_regprocedure(v_name)::oid;
    end loop;

    -- ── Guard 2: what 0022 closed is still closed. A list that is null means the built-in
    -- default, which includes PUBLIC, so it is read as that default. A helper that is not
    -- there at all passes: there is nothing to run.
    select string_agg(p.oid::regprocedure::text || ' to '
                      || case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end,
                      ', ' order by p.oid::regprocedure::text, a.grantee)
    into v_found
    from pg_proc p,
         aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    where p.oid in (to_regprocedure('public.emit_ascent_activity(uuid, int)'),
                    to_regprocedure('public.emit_session_membership_change(uuid, uuid, text)'))
      and a.privilege_type = 'EXECUTE'
      and (a.grantee = 0 or a.grantee in ('anon'::regrole, 'authenticated'::regrole));
    if v_found is not null then
        raise exception '0023 stops here: a session nudge helper is open to a client (%). Apply 0022_session_nudge_helpers_private.sql first, as the role that owns the helpers. Nothing was revoked.',
            v_found;
    end if;

    -- ── Guard 3: no row policy that a signed-out read is checked against calls one of the
    -- ten. Postgres records which functions a policy's expressions use (pg_depend), so this
    -- reads the record and not the policy's text. A policy for PUBLIC has the role 0.
    select string_agg(distinct format('%I on %s', pol.polname, pol.polrelid::regclass), ', ')
    into v_found
    from pg_policy pol
    join pg_depend d
      on d.classid = 'pg_policy'::regclass and d.objid = pol.oid
     and d.refclassid = 'pg_proc'::regclass
    where d.refobjid = any (v_fns)
      and (0 = any (pol.polroles) or 'anon'::regrole = any (pol.polroles));
    if v_found is not null then
        raise exception '0023 stops here: a row policy that a signed-out read is checked against calls one of the ten functions (%). Once this file is applied such a read would be refused with "permission denied for function" where today it finds no rows. Nothing was revoked.',
            v_found;
    end if;

    -- ── Guard 4: nothing but row policies is recorded as using one of the ten: no view, no
    -- column default, no check constraint. This file cannot tell who reaches such a thing, so
    -- it stops for any. (A function written as text records nothing and is not seen here:
    -- the manual steps and the back-out at the end of this file are for that.)
    select string_agg(distinct pg_describe_object(d.classid, d.objid, d.objsubid), ', ')
    into v_found
    from pg_depend d
    where d.refclassid = 'pg_proc'::regclass
      and d.refobjid = any (v_fns)
      and d.classid <> 'pg_policy'::regclass;
    if v_found is not null then
        raise exception '0023 stops here: something that is not a row policy uses one of the ten functions (%). If a signed-out person reaches it, it would be refused with "permission denied for function" once this file is applied. Look at it first. Nothing was revoked.',
            v_found;
    end if;

    -- ── The change.
    foreach v_name in array v_names loop
        execute format('revoke all on function %s from public, anon', v_name);
        execute format('grant execute on function %s to authenticated', v_name);
    end loop;

    -- ── The check. Raising here undoes the loop above with the rest of the block.
    select string_agg(p.oid::regprocedure::text || ' to '
                      || case when a.grantee = 0 then 'PUBLIC' else 'anon' end,
                      ', ' order by p.oid::regprocedure::text, a.grantee)
    into v_found
    from pg_proc p,
         aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    where p.oid = any (v_fns)
      and a.privilege_type = 'EXECUTE'
      and (a.grantee = 0 or a.grantee = 'anon'::regrole);
    if v_found is not null then
        raise exception '0023 did not take hold: still granted after the revoke: %. A revoke takes away only what the role running it gave. Apply this file as the role that owns the functions; if it was run as that role, another role gave the right and has to take it back. The query in the manual steps at the end of this file shows the owner. Nothing was changed.',
            v_found;
    end if;

    select string_agg(p.oid::regprocedure::text, ', ' order by p.oid::regprocedure::text)
    into v_found
    from pg_proc p
    where p.oid = any (v_fns)
      and not exists (
          select 1
          from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
          where a.privilege_type = 'EXECUTE' and a.grantee = 'authenticated'::regrole);
    if v_found is not null then
        raise exception '0023 did not take hold: a signed-in person may not run: %. Apply this file as the role that owns the functions. The query in the manual steps at the end of this file shows the owner. Nothing was changed.',
            v_found;
    end if;
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- Manual steps (no SQL equivalent), in this order:
--   0. Before applying, two looks at the project as it is. Neither changes anything.
--      a. The ten functions, in the SQL Editor:
--          select p.oid::regprocedure as fn, p.proowner::regrole as owner,
--                 (select string_agg(case when a.grantee = 0 then 'PUBLIC'
--                                         else a.grantee::regrole::text end, ', ')
--                  from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
--                 ) as may_run
--            from pg_proc p
--           where p.pronamespace = 'public'::regnamespace
--             and p.proname in ('delete_user', 'is_list_member', 'is_session_member',
--                               'join_session_by_token', 'session_member_ascents',
--                               'touch_session', 'session_invite_token',
--                               'reorder_session_queue', 'list_my_live_sessions',
--                               'set_session_lit_problem')
--           order by 1;
--         Ten rows with one owner, and `anon` in may_run on each: that is what this file
--         takes away. The owner is the role to apply the file as.
--      b. The call of step 3, from outside. It is answered now (`false`). If it is refused
--         already, the call itself is wrong (the key, the address), and step 3 would prove
--         nothing: put the call right first.
--   1. Apply this migration to the Supabase project (SQL Editor → paste + Run, or
--      `supabase db push`), as that role. It takes no lock a person would notice. If it
--      stops with "0023 stops here" or "0023 did not take hold", nothing was changed: the
--      message says what to put right.
--   2. Two looks at the result, in the SQL Editor.
--      a. The query of step 0a again. `anon` and `PUBLIC` are gone from may_run on all ten
--         rows; `authenticated`, the owner and `service_role` are on each.
--      b. Every function in `public` that a signed-out caller may run, whatever its name:
--          select p.oid::regprocedure as fn
--            from pg_proc p
--           where p.pronamespace = 'public'::regnamespace
--             and p.prorettype <> 'trigger'::regtype
--             and exists (select 1
--                         from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
--                         where a.privilege_type = 'EXECUTE'
--                           and (a.grantee = 0 or a.grantee = 'anon'::regrole))
--           order by 1;
--         On a database built from this folder: report_gym_setup and flag_gym_setup, which
--         0019 opens to signed-out people on purpose, and nothing else. Any other name is a
--         function somebody without an account can run. It does not undo this file: write
--         the name down, and close it in a migration of its own once it is known who calls it.
--   3. Check from outside, signed out, with the project's public key in the `apikey` header.
--      This call was answered in step 0b; it must now be refused (HTTP 401) with "permission
--      denied for function is_session_member" (both ids are made up, so the old answer was
--      `false`):
--          POST <project url>/rest/v1/rpc/is_session_member
--          Content-Type: application/json
--          {"s": "00000000-0000-0000-0000-000000000000", "u": "00000000-0000-0000-0000-000000000000"}
--   4. Check that signed-in people notice nothing, in the app with two signed-in accounts:
--      one opens a session, the other joins by the invite link, both see the roster and the
--      queue, one lights a problem on the wall, and a second device signed in to one of the
--      accounts is offered the session to resume.
--
-- BACK-OUT. Only if something a signed-out person does is refused with "permission denied
-- for function" and one of the ten names. This file takes nothing from `authenticated`, so a
-- signed-in person keeps every right. The statement gives anon the right back on the one
-- function named in the error, which is how it stood before. Run it in the SQL Editor
-- without the "-- ", with that function's name and argument types (as in the list at the
-- top of this file) in place of the dots:
--     grant execute on function public.…(…) to anon;
-- That is a stopgap: find what calls the function for a signed-out person, put it right, and
-- apply this file again.
-- ─────────────────────────────────────────────────────────────────────────────
