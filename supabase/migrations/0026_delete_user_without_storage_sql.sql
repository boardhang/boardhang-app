-- 0026_delete_user_without_storage_sql.sql
-- Deleting an account works again.
--
-- WHAT WAS BROKEN
-- delete_user() (0009) deleted the caller's files with `delete from storage.objects`. Supabase
-- has since put a trigger on that table (protect_objects_delete) that refuses every delete made
-- with SQL: "Direct deletion from storage tables is not allowed. Use the Storage API instead."
-- It is a statement trigger, so it refuses a delete that matches no row too. Every call failed,
-- also for a person who never uploaded anything, and nothing was deleted.
--
-- Behind it stood a second fault, which hit anybody who had added or checked off a problem in
-- another person's session. session_queue.added_by and done_by are set to null when their
-- account goes, and that is an UPDATE: 0015's trigger, which keeps clients from changing who
-- did what, put the old id back, and the foreign key then refused the whole deletion.
--
-- THE CHANGE, 1: delete_user()
-- The client removes the caller's files through the Storage API first (web:
-- web/src/auth/accountFiles.ts), under the owner policies of 0008 and 0009. That is also the
-- only way that removes the file itself and not just its row. This function then deletes the
-- account, and what is linked to it goes or loses the link, as each foreign key says.
--
-- It refuses while the caller still has a file in either bucket. Nothing links a file to its
-- account once the account is gone, so a client that skipped the first step would leave
-- personal files behind for good. The refusal undoes nothing, and the call can be made again.
--
-- The trigger's own setting (storage.allow_delete_query) is not used to get past it: that would
-- delete the row and leave the file in the bucket with nothing pointing at it.
--
-- THE CHANGE, 2: session_queue_pin_attribution()
-- The two names may now become null, but only when it is not a client that writes. The foreign
-- key's own update runs as the table's owner; a client is always anon or authenticated (the
-- test 0025 uses too). For a client nothing changes.
--
-- FOR A LATER MIGRATION: a trigger that keeps an account id as it was must let the foreign key
-- set it to null; 0026_delete_user_every_table.sql in tests/ fails otherwise. A new bucket with files in a folder per person goes in the list below
-- and in accountFiles.ts.
--
-- Safe to run twice, and the two changes hold or fail together. `create or replace` keeps the function's privileges; they are said again
-- so the end state is that of 0023 whatever stood there.

begin;

create or replace function public.delete_user()
    returns void
    language plpgsql
    security definer
    set search_path = ''
as $$
begin
    -- SECURITY DEFINER, so this sees the caller's files whatever the row policies say.
    if exists (
        select 1
        from storage.objects
        where bucket_id in ('avatars', 'logbook-imports')
          and (storage.foldername(name))[1] = auth.uid()::text
    ) then
        raise exception 'delete_user: the account still has uploaded files. Remove them through the Storage API first.'
            using errcode = 'object_not_in_prerequisite_state';
    end if;

    delete from auth.users where id = auth.uid();
end;
$$;

revoke all on function public.delete_user() from public, anon;
grant execute on function public.delete_user() to authenticated;

-- 0015's function, with the two marked conditions added. It still runs as the invoking role,
-- which is what current_user reads here.
create or replace function public.session_queue_pin_attribution()
    returns trigger
    language plpgsql
    set search_path = ''
as $$
declare
    _client constant boolean := current_user in ('anon', 'authenticated');
begin
    if _client or new.added_by is not null then  -- else: the account was deleted
        new.added_by := old.added_by;  -- who added is immutable
    end if;
    new.created_at := old.created_at;  -- created_at is immutable
    if new.done_at is not null and old.done_at is null then
        new.done_by := auth.uid();     -- pin the checker at check-off
    elsif new.done_at is null then
        new.done_by := null;           -- un-check clears the checker
    elsif _client or new.done_by is not null then  -- else: the account was deleted
        new.done_by := old.done_by;    -- unchanged while it stays done
    end if;
    return new;
end;
$$;

commit;

-- ─────────────────────────────────────────────────────────────────────────────
-- Manual steps:
--   1. Apply this file (SQL Editor → paste + Run, or `supabase db push`) BEFORE the web build
--      that removes the files goes live. That build on the old function would remove a
--      person's files and then fail to delete the account.
--   2. With a throwaway account that has a profile picture: delete the account in the app.
--      Let it first add a problem to the queue of another account's session: the item stays.
--      Its row is gone from Authentication → Users, and its folder from Storage → avatars.
