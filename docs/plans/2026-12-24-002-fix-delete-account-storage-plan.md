# fix: deleting an account fails for everyone

Tier: safety-critical (`supabase/migrations/**`), test-first, review before merge.

## Problem

"Delete account" always ends in "Couldn't delete your account". `delete_user()` (0009) deletes
the caller's files with SQL from `storage.objects`. Supabase has since added a statement-level
trigger there, `protect_objects_delete`, which refuses every SQL delete unless the session sets
`storage.allow_delete_query`. It fires even when no row matches, so an account with no files
fails too, and the whole call is undone.

Found in review: behind that, 0015's attribution trigger undoes the `ON DELETE SET NULL` of
`session_queue.added_by` / `done_by`, so an account that used the queue in another person's
session could not be deleted either.

## Decisions

1. **The app removes the files, through the Storage API, before it calls `delete_user()`.** Only
   that API removes the stored file as well as its row. The owner-scoped policies of 0008 and
   0009 already let a person list and delete their own files.
2. **`delete_user()` no longer deletes files. It refuses while the caller still has any** in
   `avatars` or `logbook-imports`. An older client then gets an error, as today, and personal
   files are never left behind without an owner.
3. **The bypass setting is not used.** It would delete the row and leave the file in the bucket.

4. **The attribution trigger lets a non-client write clear the two names.** Clients still cannot.

## Units

- **U1, tests first:** the harness stub gets Supabase's trigger, so the 0008 and 0009 cases fail
  as the hosted project does. Their `delete_user()` assertions move to a new 0026 case.
- **U2:** `0026_delete_user_without_storage_sql.sql`.
  Also replaces `session_queue_pin_attribution()`. A second case seeds a row behind every
  foreign key to an account and deletes it.
- **U3:** `web/src/auth/accountFiles.ts`, called from `deleteAccount()`; tests for order, paging
  and failure. A failed removal stops the deletion.
- **U4:** setup doc, and a `docs/solutions/` entry.

## Rollout

Migration first, then the web app. With the migration alone, accounts without files can be
deleted at once. The web app alone would remove a person's files and then still fail.

## Out of scope

iOS (on hold): the migration unblocks accounts without files there; the file removal is not ported.
