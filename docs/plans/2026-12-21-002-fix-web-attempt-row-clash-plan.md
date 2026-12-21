---
title: Unsent attempt rows per person - Plan
type: fix
date: 2026-12-21
artifact_contract: ce-unified-plan/v1
artifact_readiness: implementation-ready
product_contract_source: ce-plan-bootstrap
execution: code
---

# Unsent attempt rows per person - Plan

## Goal Capsule

- **Objective:** fix issue #231. Two signed-in people who log unsent tries on the same problem on the same UTC day each get their own row, and neither write fails. The fix is in the web app, with a new two-person database test and no schema change.
- **Authority:** this plan, then `AGENTS.md` and `CLAUDE.md`. The owner's calls from 2026-12-21 are settled: web only with no database change, rows already in the database keep their ids, no iOS code changes because the iOS app is not in use, and new tries rows take a random id.
- **Stop conditions:** stop and ask if the database test (U1) shows behaviour that differs from the issue's reasoning, for example a second person's upsert on the first person's id succeeds. Stop if the fix turns out to need a migration, or a change to how sends or the absorb work.
- **Execution profile:** run as safety-critical work. It changes how logbook rows are written and adds the first test of `0002`'s policies under `supabase/migrations/tests/`. Test-first, maximum reasoning effort, mandatory review before merge.
- **Tail:** one PR with `Closes #231`. Merging to `main` deploys the web app to production, so the owner merges. A `docs/solutions/` entry follows the merge.

---

## Product Contract

### Summary

The web app stops giving a day's tries row a computed id. It looks for the person's live unsent row for that problem and UTC day, adds tries to it when it exists, and otherwise creates a row under a random id. A new database test acts as two people and pins the rules this depends on.

### Problem Frame

The id of an unsent same-day attempt row is a UUIDv5 over problem and UTC day. It leaves out the person, yet `ascents.id` is the primary key across everyone (`supabase/migrations/0002_logbook_sync.sql`). When person B logs tries on a problem person A already tried that day, B's read by id is hidden by row security, so B starts from zero. B's upsert on `id` then turns into an update of A's row, which the owner-only policy refuses. B's tries are rolled back. A's tombstoned row blocks B the same way after A sends the problem. On a shared gym board this is an ordinary day: two people projecting the same benchmark.

A second fault sits in the same code. The upsert writes over whatever row holds the id. A person who edits their tries row into a send and then logs another try that day has the send turned back into an attempt, with its stars and comment blanked.

Putting the person into the computed id would stop the clash and open a different hole. Anyone who knows a person's account id could compute the id of that person's row for a problem and day, try to insert under it, and learn from the refusal that the person logged tries there. Logbooks are private.

### Requirements

**Saving tries**

- R1. Two signed-in people can each log unsent tries on the same problem on the same UTC day. Neither write fails, and neither changes the other's row.
- R2. Tries land on the person's live unsent row for that problem and UTC day, whatever id that row has. The tries add up.
- R3. When no such row exists, a new row is created under a random id.
- R4. Adding tries never changes or removes any other row: a send, a tombstone, or a row on another day.
- R5. A write that loses a race to another tab or device adds to the row that won. After one retry round the save fails.
- R6. Rows already in the database keep their ids. Nothing is migrated or rewritten.

**The store**

- R8. After a save the logbook store holds one live unsent row for the person's problem and UTC day, the one the server returned. No other store row is changed or removed. A failed save leaves the store as it was.

**Proof and docs**

- R9. A database test acts as two people on `ascents` and pins the owner-only policies, the id clash between people, and the unsent unique index.
- R10. `docs/data-model-and-logging.md` and the "Trap 2" learning describe the new behaviour in the same PR.

### Acceptance Examples

- AE1. **Covers R1.** Given A logged 2 tries on a benchmark today, when B logs 3 tries on it, then B has a row with 3 tries and A's row still has 2.
- AE2. **Covers R2, R6.** Given A has a live tries row for today saved under the old computed id with 3 tries, when A logs 2 more after the fix ships, then that same row has 5 tries and no second row exists.
- AE3. **Covers R4.** Given A edited today's tries row into a send, when A logs 1 more try, then the send is unchanged and a new row holds 1 try.
- AE4. **Covers R4.** Given A's tries row for today was folded into a send and tombstoned, when A logs 2 more tries, then a new live row holds 2 tries and the tombstone stays a tombstone.
- AE5. **Covers R5.** Given two of A's tabs both find no row and both save, then one row exists and it holds both tabs' tries.

### Scope Boundaries

- No migration, no new database function, no change to policies or indexes.
- No iOS code changes. The iOS app is not in use; the doc states what it must adopt before anyone signs in on it again.
- Sends, the absorb and the local-day rules in `web/src/logbook/problemHistory.ts` are unchanged. The absorb already takes the row's id from the store.
- The UTC day stays the bucket for the tries row, matching the unique index.
- Two tabs that add tries to an existing row in the same moment can still lose one tab's count. That read-then-write gap exists today and needs a database function to close.
- Editing a row in the logbook so that it clashes with another unsent row of the same day still shows the raw database error.
- `ProblemDetail`'s flush still swallows a failed save without telling the person. R5's failure reaches that flush and stops there.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **Find the row by person, problem and UTC day, not by id.** The lookup mirrors `ascents_unsent_attempt_key` field for field: the person, the problem column, `sent = false`, `deleted = false`, and `date` from 00:00 UTC of that day up to but not including the next. For a catalog problem the problem column is `source_catalog_id`. For a user problem it is `user_problem_id` together with `source_catalog_id is null`. The index allows at most one match. This finds rows under the old computed id and under any other id.
- KTD2. **Find, then update or insert. No upsert on the tries path.** An upsert on `id` writes over whatever holds the id, which is how a person's own send gets overwritten, and it becomes an update of someone else's row when the id clashes. `addProblem` in `web/src/lists/listsStore.ts` is the house pattern: update by natural key, insert on a miss, and on `23505` re-select and retry once. Its comment also records that a partial unique index cannot be an upsert target.
- KTD3. **New tries rows take a random id, and the computed id is deleted.** With KTD1 nothing looks a row up by its id, so the formula has no job left. A per-person formula would let other signed-in users probe a person's private logbook, as the Problem Frame describes. "Trap 2" in `docs/solutions/` is corrected by this, not reversed: an id derived from a natural key is the trap, with or without the person in it.
- KTD5. **Adding to a found row changes `tries` and `date` only**, and only while the row is still live and unsent. The update carries those two conditions and asks for the changed row back, so a change of zero rows is visible. Today's upsert also blanks the comment and stars of the row it lands on, and that stops. `updateAscent` and `deleteAscent` do not ask for the row back and are not the model here.
- KTD6. **One retry round.** A first-round update that changes no row continues as a miss. A `23505` on insert means a live row appeared, and triggers one new lookup. A row found then is updated; none found means one more insert. In the second round a failed lookup, an update that changes no row, and a refused insert all fail the save.
- KTD8. **The test file has no migration of its own.** `supabase/migrations/tests/0002_logbook_sync_rls.sql` covers a migration that has had no test. No migration number is taken.
- KTD9. **The unsent-create branch in `LogAscentSheet` is removed.** It is unreachable: the only create caller passes `sent: true`, and the Sent toggle shows only when editing. With it gone, a new row from the sheet is a send and always takes a random id.
- KTD10. **The store changes once per save, from the row the server returned, matched by problem and UTC day.** There is no optimistic step on the tries path: the lookup already costs a round trip before anything could show, and `ProblemDetail` waits for the flush before it reads the store. Matching by the day's key and not by id covers a row the store never loaded and a stale store row under another id.
- KTD11. **When the lookup read fails, the store's row stands in.** The store's live unsent row for the same problem and UTC day is treated as the found row, the newest by `date` if there are several. With none in the store the write goes to the insert path. This keeps today's behaviour for a flaky connection.

### High-Level Technical Design

```mermaid
flowchart TB
  A[Add tries for problem and UTC day] --> B{Live unsent row for person, problem, day?}
  B -->|found| C[Update tries and date on it, if still live and unsent]
  C -->|one row changed| Z[Store takes the returned row for that day's key]
  C -->|no row changed| D
  B -->|none| D[Insert under a random id]
  D -->|saved| Z
  D -->|clash 23505| E{Look again}
  E -->|found| F[Update tries and date on it]
  F -->|one row changed| Z
  F -->|no row changed| X
  E -->|none| G[Insert under a random id]
  G -->|saved| Z
  G -->|refused| X[Save fails, store unchanged]
  E -->|lookup fails| X
```

What the database holds when a person adds tries, and what happens:

| The person's rows for that problem and UTC day | Outcome |
| --- | --- |
| A live unsent row, under the old computed id or any other id | tries added to that row |
| No row | new row under a random id |
| Only a tombstone | tombstone untouched, new row under a random id |
| A send that used to be the tries row | send untouched, new row under a random id |
| A live unsent row that appears between lookup and insert | tries added to the row that appeared |
| The found row is sent or tombstoned between lookup and update | new row under a random id |

Another person's rows for the same problem and day are never read and never written.

### Sequencing

U1 comes first and passes against today's schema: it proves the issue's reasoning before any app code changes. U3 is written test-first. U4 follows U3, and the build is green after each of them. U5 is last.

### Risks & Dependencies

| Risk | Handling |
| --- | --- |
| A phone still running the old cached web build logs tries after another device wrote a random-id row the same day. The old build's upsert hits the unique index and its tries are lost without a message. | Accepted. It lasts until the PWA updates itself, and the other order works because the new build finds the old row. |
| PR #233 edits `web/src/logbook/ascents.ts` (the load path and the header comment). | Textual overlap only. Leave the header's "Reads:" sentence alone; either merge order works. |
| A later branch appends cases to `run_rls_test.sh` and may add triggers to `ascents`. | Expect a merge conflict at the tail of the runner. That branch should also run this case on its own chain. |
| Rows saved before the fix keep a computed id without the person in it. | Accepted with R6. Such an id shows at most that somebody logged tries on a problem that day. |
| The iOS app, if revived unchanged, finds the tries row by the old id and stops syncing on a device that logs tries after the web did the same day. | Stated in the doc (U5). Not in use today. |

---

## Implementation Units

### U1. Two-person database test for `ascents`

- **Goal:** prove the clash the issue describes and pin the database rules the fix relies on.
- **Requirements:** R1, R9.
- **Dependencies:** none.
- **Files:** `supabase/migrations/tests/0002_logbook_sync_rls.sql` (new), `supabase/migrations/tests/run_rls_test.sh`.
- **Approach:** register one `run_case` for the new file on the chain the 0012 case uses: `0002_logbook_sync.sql`, `0007_collaboration_sessions.sql`, `stub_realtime.sql`, `0012_session_realtime.sql`. 0012's `ascents_emit_activity` is the only trigger a later migration on `main` puts on `ascents`, so this chain has it live. `0001_profiles.sql` stays out, as in every existing case. Add a guarded grant of select, insert, update and delete on `public.ascents` and `public.user_problems` to `authenticated` in the runner's grant block, so that row security and not a missing grant does the refusing. Seed two users as superuser, act as each through `set role authenticated` and the `test.uid` setting, and read true state after `reset role`.
- **Execution note:** write this unit before any app code. Every scenario passes against the schema as it is; a scenario that fails means the issue's reasoning is wrong, which is a stop condition.
- **Patterns to follow:** `supabase/migrations/tests/0018_benchmark_notifications_rls.sql` (an owner upsert through `on conflict … do update`, expected-failure blocks), `supabase/migrations/tests/0012_session_realtime_rls.sql` (uuids written as literals inside `do` blocks), `docs/solutions/developer-experience/testing-supabase-rls-rpc-migrations-locally.md`.
- **Test scenarios:**
  - As B, a select of A's unsent row by its id returns no row.
  - As B, `insert … on conflict (id) do update` on A's row id is refused with `insufficient_privilege`. A's row is unchanged. This is the failure in the issue.
  - Covers AE1. A and B each insert a live unsent row for the same problem and UTC day under different ids. Both succeed, and each reads only their own.
  - As B, a select by problem, UTC day range, `sent = false` and `deleted = false` returns B's row only.
  - One person, a second live unsent row for the same problem and UTC day under another id: `unique_violation`.
  - Allowed next to a live unsent row: a sent row the same day, a row at 00:30 UTC the next day beside one at 23:30 UTC, and a new unsent row once the first is tombstoned.
  - As B, an update and a delete of A's row by id change no row.
  - As B, an insert with `user_id` set to A is refused with `insufficient_privilege`.
- **Verification:** the full `run_rls_test.sh` run exits 0 with the new case in it.

### U3. Find, then update or insert, in the logbook store

- **Goal:** `addAttemptTries` follows the flow in the design section.
- **Requirements:** R1, R2, R3, R4, R5, R6, R8.
- **Dependencies:** none. U1 is written first.
- **Files:** `web/src/logbook/ascents.ts`, `web/src/logbook/ascents.test.ts`.
- **Approach:** `addAttemptTries` no longer calls `createAscent` or `attemptId`. It resolves the signed-in user first and throws the existing sign-in error without one. It refuses an input with neither a catalog id nor a user-problem id. It then runs the lookup of KTD1. A found row is updated per KTD5 with `tries = found + added`. A miss inserts a full row under a random id, with the same field values the function passes today, and asks for the row back. A `23505` on insert follows KTD6. On success the store changes in one `setState`: every live unsent store row for the same problem and UTC day is removed and the returned row is put in. A failed save does not touch the store. `createAscent` keeps its code and serves sends; its doc comment drops the attempt-id sentence. Leave `getSnapshot` a bare read of the state. The UTC day helper this function needs moves in U4; until then it is imported from where it is.
- **Execution note:** test-first. Widen the Supabase mock in `ascents.test.ts` before changing the store, so every filter returns the builder and the filters are recorded.
- **Patterns to follow:** `addProblem` in `web/src/lists/listsStore.ts` for the flow and for reading `error.code === '23505'`; `makeClient()` in `web/src/catalog/catalogSync.test.ts` for a chained query mock that records filter arguments; `docs/solutions/architecture-patterns/notify-when-getsnapshot-mutates-the-store.md` for the subscriber test.
- **Test scenarios:**
  - Covers AE2. A live row under an old computed id with 3 tries: adding 2 updates that id to 5 and makes no insert.
  - No live row: one insert with `tries` equal to the added count, under an id that is a valid UUID.
  - Two saves for two different problems insert under two different ids.
  - The lookup carries the user, the problem column, `sent = false`, `deleted = false`, and date bounds of the UTC day. An input at `2026-07-04T23:30:00Z` gives bounds of 07-04 and 07-05.
  - An input with `userProblemId` and no catalog id filters on `user_problem_id` and on `source_catalog_id` being null.
  - The update payload holds `tries` and `date` and nothing else, and carries the still-live and still-unsent conditions.
  - The update changes no row: the write continues as a miss and inserts.
  - Covers AE5. The insert is refused with `23505` and the second lookup finds a row with 4 tries: that row is updated to 4 plus the added count.
  - The insert is refused with `23505` and the second lookup finds nothing: one more insert is made, and it succeeds.
  - Second round, each on its own: the lookup fails, the update changes no row, the insert is refused. The call throws and the store equals what it held before the call.
  - A stale local row with 5 tries and a server row with 1: adding 2 writes 3.
  - Covers AE4. A tombstoned server row for the key is not returned by the lookup; a new row starts from the added count and no update targets the tombstone.
  - Covers AE3. The store holds the person's send for the same problem and day; after adding tries the store holds that send unchanged plus one tries row under a different id.
  - A row found on the server that the store did not hold is in the store after the save.
  - A stale store row under a different id than the saved row: after the save the store holds one tries row for the key, the saved one.
  - The lookup read fails: the store's live unsent row for the same problem and UTC day is used, whatever its id. With none in the store the insert path runs.
  - Signed out: the sign-in error is thrown and nothing is written.
  - `addTries` of zero or less: no request is made.
  - An input with neither a catalog id nor a user-problem id is refused.
  - A mounted `useAscents` subscriber sees one tries row for the key after a save that replaces a stale row.
- **Verification:** `ascents.test.ts` passes with the rewritten accumulate tests; the absorb tests in the same file pass unchanged; the build passes.

### U4. Remove the computed id

- **Goal:** no code computes an id for a tries row.
- **Requirements:** R3.
- **Dependencies:** U3.
- **Files:** `web/src/logbook/LogAscentSheet.tsx`, `web/src/logbook/attemptId.ts` (delete), `web/src/logbook/attemptId.test.ts` (delete), `web/src/logbook/sessions.ts`, `web/src/logbook/sessions.test.ts`.
- **Approach:** in `handleSave`'s create path, drop the choice between a random id and `attemptId`; the new row always takes a random id. Move `utcDay` next to `localDayKey` in `sessions.ts` and its bucket test with it, point `ascents.ts` at the new place, then delete `attemptId.ts` and its test. `sessions.ts` imports only a type from `ascents.ts`, so the import adds no cycle.
- **Test scenarios:**
  - `utcDay` buckets by UTC calendar day: 23:30 UTC on the 4th is the 4th, and 00:30 UTC on the 5th is the 5th.
  - Test expectation for the sheet: none -- the removed branch could not be reached from the UI, and `web/src/logbook/LogAscentSheet.test.tsx` already covers the create path for sends.
- **Verification:** `rg attemptId web/src` finds nothing; the build and the existing sheet tests pass.

### U5. Docs

- **Goal:** the docs say what the code now does.
- **Requirements:** R10.
- **Dependencies:** U3, U4.
- **Files:** `docs/data-model-and-logging.md`, `docs/solutions/architecture-patterns/offline-first-sync-swiftdata-supabase.md`.
- **Approach:** in the data-model doc, replace the "deterministic-id semantics" wording near the tries-after-a-send line and the paragraph on the web guarding its half. State the lookup by person, problem and UTC day, the random id for a new row, and that a tombstone is never brought back. In the sentence about iOS development resuming, add that the iOS app still finds the row by the old computed id and must adopt the same lookup before anyone signs in on it. In the learning, correct "Trap 2": an id derived from a natural key collides between people on a shared primary key, and the durable fix is to find the row by its natural key and let the id be random. Describe the present state, not the history. The header comment of `0002_logbook_sync.sql` still describes a computed id; applied migrations are not edited, and the data-model doc is the reference.
- **Test scenarios:** Test expectation: none -- documentation only.
- **Verification:** neither file still describes a computed attempt id as what the web does.

---

## Verification Contract

| Gate | Command or action | Applies to |
| --- | --- | --- |
| Database rules | `supabase/migrations/tests/run_rls_test.sh`, the full run, with Docker running. `RLS_ONLY=0002` while iterating. | U1 |
| Web tests | `cd web && npm test`, on Node 22 and with `web/.env` copied into the worktree | U3, U4 |
| Lint | `cd web && npm run lint` (oxlint; do not run Prettier) | U3, U4 |
| Types and build | `cd web && npm run build` | U3, U4 |
| In a browser | Local `npm run dev` against the dev project, two signed-in accounts in two browser profiles, one benchmark. Both log tries; each sees their own count. One logs more; the count adds up. One sends; the tries fold into the send. One logs a try after the send; a fresh row appears. The second account's sign-in code comes from the owner. | AE1, AE4 |
| Old row | On dev, log tries with the `main` build, then add tries with the branch build the same UTC day. One row, summed. | AE2 |
| Review | Mandatory code review before merge | all |

---

## Definition of Done

- Every gate in the Verification Contract passes, and the browser checks are described in the PR's test plan.
- U1's case is part of the full runner and green.
- No upsert is left on the tries path, and `attemptId.ts` and its test are gone.
- No migration file is added or changed, and no file under `ios/` is changed.
- `docs/data-model-and-logging.md` and the "Trap 2" learning are updated in the same PR.
- The PR body says `Closes #231`, lists the two accepted limits (the old cached build, and two tabs adding in the same moment), and notes that merging deploys to production.
- Code from approaches that were tried and dropped is not in the diff.
- After the merge, a `docs/solutions/` entry records replacing a computed row id while old rows exist.

---

## Sources

- Issue #231.
- `web/src/logbook/ascents.ts` (`createAscent`, `addAttemptTries`, `absorbAttemptRow`), `web/src/logbook/attemptId.ts`, `web/src/catalog/ProblemDetail.tsx` (`flush`, `resolveLogContext`), `web/src/logbook/problemHistory.ts` (`problemLogContext`, `ascentIdentity`).
- `supabase/migrations/0002_logbook_sync.sql`: the `ascents` policies and `ascents_unsent_attempt_key`.
- `web/src/lists/listsStore.ts`, `addProblem`: the find-then-write pattern with one retry on `23505`.
- `docs/solutions/architecture-patterns/offline-first-sync-swiftdata-supabase.md`, "Trap 2".
- `insert … on conflict (id) do update` onto another person's row fails with `42501`, and a clash on `ascents_unsent_attempt_key` fails with `23505`. U1 pins both.
