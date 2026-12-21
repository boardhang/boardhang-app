---
module: "Cloud logbook sync (iOS)"
date: 2026-07-03
problem_type: architecture_pattern
component: database
severity: high
applies_when:
  - "Syncing a local SwiftData (or Core Data) store to Supabase/Postgres, offline-first"
  - "Converging the same account's data across multiple devices"
  - "Choosing a conflict-resolution strategy for a single-user-per-account dataset"
related_components:
  - authentication
tags:
  - offline-first
  - sync
  - last-write-wins
  - tombstones
  - swiftdata
  - supabase
  - postgrest
  - conflict-resolution
---

# Offline-first sync between SwiftData and Supabase

## Context

An iOS app with a local-only SwiftData logbook needed to sync per-user data (ascents +
user-created problems) to Supabase so it converges across a user's devices — offline-first,
cloud as the convergent source of truth, signed-out users completely unaffected. The design
was straightforward on paper; the value of this note is the **handful of specific traps that
broke sync in ways a compile and a signed-out smoke test do not catch**, found only in
adversarial review. Delivered on branch `feat/cloud-logbook-sync` (PR #8).

Key files: `ios/MoonBoardLED/Services/Supabase/LogbookSyncManager.swift`,
`LogbookDTO.swift`, `AscentSyncID.swift`, `supabase/migrations/0002_logbook_sync.sql`.

## Guidance

**The sync spine that worked: server-authoritative `updated_at` high-water mark.**
Every synced row carries an `updated_at` stamped by Postgres (a `before insert or update`
trigger) and a `deleted` tombstone flag. Each device stores a per-table cursor and pulls
`WHERE updated_at > cursor`, pushes its own dirty rows, and resolves conflicts by uniform
last-write-wins on `updated_at`. Deletes are tombstones kept **forever** (never GC'd) so a
long-offline device loses to the tombstone instead of resurrecting the row. Cadence is
push-on-write + pull-on-foreground — no background daemon, no realtime.

**Five decisions worth reusing:**

1. **LWW is fine for single-user-per-account data.** "Last write" means last to reach the
   server, not last human action; for a personal dataset where the same row is virtually
   never edited on two devices at once, that anomaly is acceptable and vastly simpler than
   CRDTs or vector clocks.
2. **A mergeable aggregate row is found by its natural key, not named by it.** A same-day
   "attempt counter" row is a mutable aggregate, not an immutable event — two devices would
   each create one. A partial unique index on the natural key (person, problem, UTC day) lets
   one live row exist; the client looks the row up by that key, adds to it when found, and
   inserts under a random id otherwise. Do not derive the primary key from the natural key
   (Trap 2). Immutable events (individual sends) keep random UUIDs too.
3. **Sign-in collision → binary "which side wins" modal, no merge.** Fires only when both the
   device and the cloud already hold data; otherwise seed silently. Trades the ability to union
   two partial histories for a hard guarantee of no duplicates — the right trade when the merge
   key isn't reliable.
4. **Reversibility-based lifecycle asymmetry.** Sign-out *clears* the local cache (the cloud
   re-downloads it); delete-account *keeps* it (no cloud copy survives to restore from). The
   rule that unifies them: clear the local cache only when a cloud copy survives.
5. **Tag the local cache with an owner user-id.** Guards the cross-account leak below.

## Why This Matters

Two of these traps made sync **silently not work at all** while the app compiled cleanly and
launched fine signed-out. Neither is reachable without a real Postgres backend and a second
device, so they survive every check short of adversarial review + on-backend testing. Budget
for that testing explicitly; "it builds and launches" is not evidence a sync engine works.

## When to Apply

Any offline-first sync between a local object store and a PostgREST/Supabase backend,
especially with multi-device convergence and mergeable counter-like rows. The specific
gotchas apply to **any Swift code decoding Postgres timestamps** and **any row id derived from
a natural key**.

## Examples — the traps (each is the reusable payload)

### Trap 1: Postgres microsecond timestamps break `ISO8601DateFormatter(.withFractionalSeconds)`

Postgres `timestamptz` serializes with up to **6** fractional digits (`...30.123456+00:00`).
`ISO8601DateFormatter` with `.withFractionalSeconds` accepts **only 3** and returns `nil` for
anything else. Effect: every server `updated_at` parsed to `nil` → the pull cursor never
advanced (re-pulled the whole table forever) and `incoming ?? .distantPast` meant remote rows
**never won LWW and never applied**. Sync was dead on arrival, silently.

```swift
// BROKEN — nil for 6-digit fractions (i.e. most real server values)
let f = ISO8601DateFormatter()
f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
return f.date(from: serverString)   // nil for "2026-07-03T10:20:30.123456+00:00"

// FIXED — normalize the fractional group to exactly 3 digits, then parse
// (pad or truncate the run of digits after the dot before handing to the formatter)
```

Test with a real 6-digit `+00:00` PostgREST value, not a hand-written 3-digit one.

### Trap 2: an id derived from a natural key collides on a shared primary key

A same-day attempt row is a mergeable counter, so it is tempting to derive its primary key from
its natural key (a UUIDv5 over problem and UTC day) and upsert on it: every device names the
row identically and it converges with no reconciliation. The scheme fails with the person in
the id and without:

- **Without the person in the id**, two people who try the same problem the same day compute
  the same id. `ascents.id` is one primary key across everyone, and row security hides the
  first person's row from the second. The second person's read by id finds nothing, and their
  upsert on `id` becomes an update of a row they do not own, which the owner-only policy
  refuses (`42501`). Their tries are lost. A tombstone holding the id blocks the same way.
- **With the person in the id**, the same problem and day gets a different id across the
  signed-out→signed-in boundary (a `"local"` sentinel stands in for the person). Two ids then
  compete for one slot in the partial unique index `(user_id, problem, utc_day) WHERE sent =
  false`. The upsert's conflict target is the primary key, which does not cover that index, so
  the whole INSERT aborts with `23505`; with the error swallowed, rows stay dirty and all sync
  is stuck. The id is also guessable: anyone who knows an account id can compute the id of that
  person's row for a problem and day, try to insert under it, and learn from the refusal that
  the person logged tries there.
- **Either way, an upsert on the id writes over whatever holds it.** A tries row the person
  edited into a send is turned back into an attempt, with its stars and comment blanked.

Fix: **find the row by its natural key and let the id be random.** Read the person's live
unsent row by person, problem and UTC day, mirroring the unique index field for field. Update
`tries` and `date` on it when found, and only while it is still live and unsent; insert under a
random id otherwise. When the insert is refused with `23505` (another tab or device created the
row first), look once more and add to the row that won. The unique index is what keeps it to
one row; the id carries no meaning. The web does this in `addAttemptTries`
(`web/src/logbook/ascents.ts`), and `supabase/migrations/tests/0002_logbook_sync_rls.sql` acts
as two people to pin the policies and the index it rests on. The iOS app is on hold and still
computes the id (`AscentSyncID.swift`); it must adopt the lookup before anyone signs in on it.

General rule: **a primary key shared by every user must not be derived from data two users can
have in common. Put the natural key in a unique index and find the row through it.**

### Trap 3 (design risk, not a bug): cross-account cache leak on implicit sign-out

Wiring cache-clear only to the explicit "Sign out" button misses implicit sign-outs (token
expiry). User A's cache then lingers; if user B signs in, the sync engine pushes A's rows up
under B's `user_id` (RLS can't stop it — the rows *are* written as B). Fix: tag the local cache
with an owner user-id and, on sign-in, wipe a foreign owner's cache before syncing; gate the
sync entry points on cache ownership + a per-user "reconciled" flag so a launch-race can't push
the wrong user's data.

### Prevention checklist

- Decode DB timestamps with a parser tolerant of 0–6 fractional digits; unit-test with a real
  server value.
- Do not derive a primary key from a natural key. Enforce the natural key with a unique index
  and find the row through it; test the signed-out→signed-in and two-device paths, and act as
  **two accounts** against the real policies, not just one.
- Bind cache-clear to the auth-state *transition*, not a UI button; tag cached data with its
  owner so it can never be attributed to a different account.
- Adding a non-optional stored property (e.g. `Problem.id: UUID`) to an existing SwiftData
  `@Model` with **no migration plan** is the riskiest change — lightweight migration may assign
  a shared default. Treat an on-device launch over a *populated* store as a hard release gate,
  and keep a runtime backfill that repairs duplicate ids as a safety net.
- A sync engine that "builds and launches signed-out" is unverified. The real gates need the
  live backend + a second device.
