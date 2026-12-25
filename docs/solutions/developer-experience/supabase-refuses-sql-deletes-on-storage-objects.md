---
title: Supabase refuses SQL deletes on storage.objects, so account deletion removes files through the Storage API
date: 2026-12-24
category: docs/solutions/developer-experience
module: Supabase accounts backend / web auth
problem_type: runtime_error
component: database
severity: high
applies_when:
  - "A function or script deletes from storage.objects or storage.buckets with SQL"
  - "A SECURITY DEFINER function fails with 42501 although its owner has every right"
  - "Adding a bucket that holds files per person"
tags: [supabase, storage, delete-user, account-deletion, gdpr, triggers, test-stubs]
---

# Supabase refuses SQL deletes on storage.objects

## Problem

"Delete account" failed for every account, with or without uploaded files. The app showed only
"Couldn't delete your account". The database said:

> 42501 Direct deletion from storage tables is not allowed. Use the Storage API instead.

`delete_user()` emptied the person's folders with `delete from storage.objects`. Supabase had
since added the trigger `protect_objects_delete` to that table. Nothing in this repo changed.
It is a **statement** trigger, so a delete that matches no row is refused too, and
`security definer` does not help.

## What works

1. The client removes the files through the Storage API, under the owner's row policies
   (`web/src/auth/accountFiles.ts`). `remove()` leaves a file the policies keep out of its answer
   **without an error**, so check what came back.
2. `delete_user()` (0026) refuses while any file is left, then deletes the account. The client
   cannot be trusted to have done step 1, and files without an account cannot be traced.

## What was not done

`set storage.allow_delete_query = 'true'` gets past the trigger, but deletes only the row. The
file stays in the bucket with nothing pointing at it.

## Why the tests missed it

The harness runs on a stub of Supabase's schema, and the stub had no such trigger. It has now
(`supabase/migrations/tests/stub_supabase.sql`). A stub shows how the platform was when it was
written: when a hosted project refuses what the harness allows, read the real triggers and copy
them over:

```sql
select tgname, pg_get_triggerdef(oid) from pg_trigger
 where tgrelid = 'storage.objects'::regclass and not tgisinternal;
```

## A second fault behind the first

`ON DELETE SET NULL` is an UPDATE and fires the table's triggers. `session_queue`'s trigger
restored `added_by` / `done_by`, so the foreign key refused the deletion. Such a trigger must let
a non-client write (`current_user not in ('anon', 'authenticated')`) set null.
`supabase/migrations/tests/0026_delete_user_every_table.sql` deletes an account that has a row
behind every foreign key to it, and fails if a key in its chain is not seeded.
