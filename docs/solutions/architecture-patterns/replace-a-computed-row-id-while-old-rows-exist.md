---
title: Replace a computed row id without touching the rows that already have one
date: 2026-12-21
category: docs/solutions/architecture-patterns
module: web logbook (the day's unsent attempt row)
problem_type: architecture_pattern
component: database
severity: high
applies_when:
  - A row's primary key is derived from its natural key and that formula has to go
  - Rows saved under the old formula are already in the database
  - A unique index on the natural key exists, or can be relied on, to allow one live row
  - Clients on an older build may keep writing under the old formula for a while
tags:
  - computed-id
  - natural-key
  - unique-index
  - upsert
  - row-level-security
  - supabase
  - rollout
  - logbook
---

# Replace a computed row id without touching the rows that already have one

## Context

The web app named a day's unsent attempt row by an id computed from the problem and the UTC
day. The formula was wrong (two people computed the same id, see "Trap 2" in
[offline-first-sync-swiftdata-supabase.md](offline-first-sync-swiftdata-supabase.md)), and it
had to be replaced while rows saved under it were live in the database (issue #231, PR #250).

The obvious replacement plans all involve the old rows: rewrite their ids in a migration, keep
a second code path that still computes the old id "for old rows", or put the person into the
formula and backfill. None of that was needed. The replacement shipped with no migration, no
backfill and no branch on how a row's id was made.

## Guidance

**Stop asking the id anything. Find the row by its natural key, and let the id be whatever it
is.** Once every reader and writer finds the row by the natural key, an old computed id and a
new random id are the same thing: an opaque value read off the row that was found.

1. **Make the lookup mirror the unique index field for field.** The index is
   `ascents_unsent_attempt_key`: person, problem, UTC day, `sent = false`, `deleted = false`.
   The lookup filters on exactly those, so it can return at most one row, and it returns the
   old-id row and a new-id row alike.

   ```ts
   const query = client.from('ascents').select('*')
     .eq('user_id', userId).eq('sent', false).eq('deleted', false)
     .gte('date', dayStart).lt('date', nextDayStart)   // 00:00 UTC up to the next 00:00 UTC
   // catalog problem: .eq('source_catalog_id', id)
   // user problem:    .eq('user_problem_id', id).is('source_catalog_id', null)
   ```

2. **Find, then update or insert. Do not upsert.** An upsert needs a conflict target, and the
   only one available was the id that is being retired. A found row is updated by the id read
   from it; a miss inserts under `crypto.randomUUID()`.

3. **Make the update conditional and ask for the row back.** The id the lookup returned can
   stop being an attempt row between the read and the write (the person sends, or deletes).
   The update carries the same conditions as the lookup and returns the changed row, so "zero
   rows changed" is visible and is treated as a miss, not as success.

   ```ts
   const { data } = await client.from('ascents').update({ tries, date })
     .eq('id', id).eq('sent', false).eq('deleted', false).select()
   return data[0] ?? null   // null: the row is no longer a live attempt row
   ```

4. **Let the unique index catch the insert that loses a race, and retry once.** A computed id
   made two devices converge on one row by construction. With random ids the index does that
   job: the second insert is refused with `23505`, and one more round of the lookup adds the
   tries to the row that won. One round is enough; a second failure fails the save.

5. **Delete the formula, do not leave it for old rows.** With the lookup in place nothing
   reads a row by a computed id, so the function and its test are removed. Search for every
   consumer first: here one was a create branch that could not be reached, and one already
   took the id from the loaded row.

6. **Update the local store by the natural key as well.** After a save, drop every live unsent
   store row for the same problem and UTC day and put the server's row in. Matching by id
   would leave a stale row behind when the store held the row under another id, or never
   loaded it.

## Why This Matters

- **No migration means no risk to existing rows.** Rewriting primary keys changes the identity
  of rows that tombstones, caches and other devices may already refer to. Here every old row
  keeps its id for life, and nothing can tell.
- **The two id schemes never have to be told apart.** A dual path ("old rows by formula, new
  rows by lookup") keeps the broken formula alive and needs a rule for which path a row is on.
  The lookup has one path.
- **The rollout has one bad order, and it is on the old build's side.** New build after an old
  row works: the lookup finds the old row and adds to it. Old build after a new row does not:
  the old build upserts under its computed id, the unique index refuses a second live row for
  the day, and the old build drops those tries without a message. This cannot be fixed from
  the new build. It lasts until the cached PWA updates itself and was accepted as a named
  limit. Know which order is the bad one before shipping, and say so in the PR.
- **Every other client that still computes the id is in the old build's position.** The iOS
  app (on hold) still does. `docs/data-model-and-logging.md` states that it must adopt the
  lookup before anyone signs in on it.

## When to Apply

- A primary key derived from a natural key has to be replaced and rows already exist under it.
- The table has, or can be given, a unique index on that natural key. Without one, the insert
  path has no guard against two live rows and this approach is not safe.
- Reads of the row can afford one lookup before the write. The tries path already waited for
  the save before reading the store, so it lost nothing by dropping its optimistic step.

It does not close the read-then-write gap on an existing row: two tabs that add to the same
row in the same moment can still lose one tab's count. That needs the addition done in the
database (a function), which is a separate change.

## Examples

**Prove the database rules before changing the app.** The two-person case
`supabase/migrations/tests/0002_logbook_sync_rls.sql` was written first and passed against the
schema as it was. It pins what the replacement relies on:

- a second person's upsert on the first person's id is refused (`42501`) and changes nothing;
- two people hold a live unsent row for the same problem and day under different ids, and
  each lookup returns only the caller's row;
- a second live unsent row for one person, problem and UTC day is refused (`23505`,
  `ascents_unsent_attempt_key`), while a send the same day, a row the next UTC day and a new
  row after a tombstone are allowed;
- the conditional update changes one row on a live attempt row and zero rows on a send or a
  tombstone.

**Check the old row with the old build, not with a fixture.** A hand-made row under the old id
only proves the test author can compute the formula. The check that counts runs the build that
is being replaced:

1. Serve the `main` build locally against the dev project and log tries. The row is saved
   under the computed id.
2. Serve the branch build on the same origin and port, so the sign-in carries over, and add
   tries the same UTC day.
3. Read the rows back from the database: one row, the same id, the tries summed.

Run on dev for PR #250: 2 tries from the `main` build, 3 added by the branch build, one row
with the original id and 5 tries. The `main` build refused a second person's try on that
problem; the branch build gave them their own row under a random id.

**What was not done, and why:**

- *Rewrite the old ids in a migration.* No reader needs it, and it changes ids that other
  devices already hold.
- *Put the person into the formula.* It moves the collision instead of removing it, and makes
  the id of a private row computable by anyone who knows an account id ("Trap 2").
- *Keep the formula for rows that already have it.* The lookup finds those rows without it.

## Related

- [offline-first-sync-swiftdata-supabase.md](offline-first-sync-swiftdata-supabase.md), "Trap
  2": why an id derived from a natural key collides on a shared primary key.
- [testing-supabase-rls-rpc-migrations-locally.md](../developer-experience/testing-supabase-rls-rpc-migrations-locally.md):
  the throwaway-Postgres harness the two-person case runs in.
- `docs/data-model-and-logging.md`, "Web: how the day's attempt row is found".
- `addProblem` in `web/src/lists/listsStore.ts`: the same find-then-write shape with one retry
  on `23505`.
- Issue #231, PR #250.
