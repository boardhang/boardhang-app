---
title: Climber-Reported Gym Setups - Plan
type: feat
date: 2026-12-14
artifact_contract: ce-unified-plan/v1
artifact_readiness: implementation-ready
product_contract_source: ce-plan-bootstrap
execution: code
---

# Climber-Reported Gym Setups - Plan

## Goal Capsule

- **Objective:** Let any climber tell Boardhang which MoonBoard a gym has while they add that board in the app, show the first such report to everyone at once as "Reported by a climber", and let others flag it as wrong for the owner to review.
- **Authority:** The owner's decisions of 2026-12-14, recorded in the Product Contract below, win over this plan's technical choices. Where both are silent, this plan decides. It builds on `docs/plans/2026-12-14-001-feat-gym-directory-plan.md` and on the code in draft PRs 219 and 220 (`docs/gym-directory.md` on branch `feat/gym-directory-app` describes what exists).
- **Tier:** Safety-critical (`AGENTS.md`): it adds a migration under `supabase/migrations/` with the schema's first write that a signed-out visitor can make. Plan test-first, review is mandatory, run at maximum effort, write a `docs/solutions/` entry afterwards.
- **Hard limits:** No change to BLE or board geometry. No accounts, gym maintainers or sign-in requirement. No new gym can be added by a user. iOS is out of scope. Nothing is merged, applied to the hosted database or deployed without the owner's say.
- **Stop and ask when:** a requirement can only be met by letting a report overwrite an existing setup; the anonymous limits cannot be enforced inside Postgres; or the hosted database turns out to differ from what the migrations describe.
- **Branch and PR:** a new branch `feat/gym-setup-reports` cut from `feat/gym-directory-app`, one draft PR, fourth in the stack after 214, 219 and 220.
- **Tail:** the implementer opens the draft PR. The owner applies the migration to the hosted project by hand, runs the smoke test and the seed, deploys the site, then merges. The order is in the Rollout section.

---

## Product Contract

### Summary

Boardhang's gym directory knows the board of 91 of its 745 gyms, from text the gyms wrote years ago.
This plan asks the people who know: a climber adding a board in the app can say which gym it is at, and their board and angle become that gym's listed setup at once.
A setup that came from a climber is labelled "Reported by a climber", and anyone can flag it as not correct.
The owner reviews flags, promotes reports to "Confirmed", can undo bad reports one by one or in bulk, and can pause reporting.

### Problem Frame

The public list gave names and pins but no boards.
Confirming gyms by email and by hand does not scale past the 91 whose own text named a board, and that text can be years out of date.
The app's add-board flow already collects the facts the directory lacks (board, angle, hold sets) from people standing in front of the wall.

### Requirements

**Reporting a gym's setup**

- R1. The add-board setup page has an optional "Is this board at a gym?" step with a gym search. Skipping it, or choosing nothing, adds the board exactly as today.
- R2. A climber can report whether signed in or not.
- R3. When the chosen gym has no known setup, the climber's board and angle become that gym's setup when they press "Add board", and every user sees it from then on.
- R4. Hold sets are part of the report only when the climber changed the hold-set selection on that page. An untouched selection is sent as "not known".
- R5. A report never changes a gym that already has a setup, whether reported or confirmed. The first report wins.
- R6. Adding the board on the device never waits for, or fails because of, the report. A report that cannot be sent is dropped with a short message; the board is still added.
- R7. An unconfirmed gym's sheet on the map has an "I climb here" action that starts the add-board flow with that gym already chosen.
- R8. When the chosen gym already has a setup, the step shows that setup. If it differs from what the climber set up, the step offers a checkbox, off by default: "Tell Boardhang this gym's listed setup is wrong". Only when it is ticked does "Add board" send a flag, carrying the climber's setup as the suggested correction.

**What everyone sees**

- R9. A gym is in one of four states: not confirmed, reported by a climber, confirmed, closed.
- R10. A reported gym shows its board, angle and known hold sets with the words "Reported by a climber". It has a filled pin, counts in the board filters and has "Open this board", like a confirmed gym.
- R11. A confirmed gym shows its hold sets too, when they are known.
- R12. The app's map shows a new report without an app update or a site deploy: on the next load of the gym list.
- R13. The map page still works offline after one visit, and still works when the database cannot be reached or answers with no gyms.

**Flagging**

- R14. The sheet of a reported or confirmed gym has a "This is not correct" action. It can carry the board and angle the climber believes is right, and a short note. Both are optional.
- R15. A flag changes nothing that users see. It is stored for the owner.

**Limits on anonymous use**

- R16. One device can report a given gym once and flag a given gym once.
- R17. One device can send at most 5 reports and 5 flags in 24 hours.
- R18. All devices together can send at most 200 reports and 200 flags in 24 hours. Past that, sending is refused until the window moves on.
- R19. Only a board and angle the app supports is accepted, and a flag's suggested setup follows the same rule.
- R20. Reports and flags are sent only from the production app. A preview or local build sends nothing unless a developer switches it on.

**The owner**

- R21. The owner can list open flags grouped by gym, with each flag's suggested setup and note, and can see how many reports and flags the last 24 hours used of the limits.
- R22. The owner can promote a reported gym to confirmed, set or correct a gym's setup, undo a report (the gym returns to not confirmed and can be reported again by anyone), close a gym, reopen a closed gym, and mark flags as dealt with.
- R23. The owner can undo every report since a given time, or from a given device, in one command.
- R24. The owner can pause and resume reports, flags or both, in one command.
- R25. Every report and flag is kept as a record, including reports that lost to an earlier one and reports that were undone.

**The content site**

- R26. The site stays pre-built. One command copies the current setups from the database into the gym file; the owner then publishes and deploys as today.
- R27. A reported gym's page shows the setup with "Reported by a climber". It is not indexed and not in the sitemap until the owner confirms it.

**Privacy and wording**

- R28. The privacy page says what a report and a flag send (the gym, the board setup, an optional note, a random id kept in the browser, and the account id when signed in), that these records are kept, that no name or location is sent, and that this is the one case where adding a board sends anything.
- R29. A report or flag never includes the climber's position, and the gym step never asks for location.
- R30. The new privacy wording is live on the site before the app can send a report.

### Gym states

| State | Means | Pin | Sheet and gym page | Board filters | "Open this board" | Indexed |
| --- | --- | --- | --- | --- | --- | --- |
| Not confirmed | On the list, board unknown | Hollow | "Not confirmed" note, "I climb here" | No | No | No |
| Reported by a climber | First climber's setup | Filled | Setup, "Reported by a climber", "This is not correct" | Yes | Yes | No |
| Confirmed | Owner-checked setup | Filled | Setup, "This is not correct" | Yes | Yes | Yes |
| Closed | Gym or board gone | None | "Closed" note, site only | No | No | No |

```mermaid
stateDiagram-v2
  [*] --> NotConfirmed: seeded from the list
  NotConfirmed --> Reported: first climber report
  Reported --> Confirmed: owner promotes
  Reported --> NotConfirmed: owner undoes the report
  NotConfirmed --> Confirmed: owner sets the setup
  NotConfirmed --> Closed: owner closes
  Reported --> Closed: owner closes
  Confirmed --> Closed: owner closes
  Closed --> NotConfirmed: owner reopens
```

The owner can also correct the setup of a reported or confirmed gym without changing its state. A flag never moves a gym between states.

### Scope Boundaries

- A user adding a gym that is not on the list.
- Accounts, gym maintainers, "Ask to maintain", approval queues inside the app.
- A gym's board appearing in "My boards" on its own, or following the gym's setup.
- Reporting from the edit-board page, or for a board that is already added. "I climb here" for a board the climber already has opens that board's edit page and sends nothing.
- More than one board per gym. A second, different board at the same gym is what the R8 checkbox is off by default for.
- Showing flags, flag counts or who reported to users.
- A different pin or filter for reported gyms than for confirmed ones. The label is in the card, the sheet and the gym page.
- Kilter and Tension gyms. iOS.
- A captcha, sign-in wall or limit by network address.

#### Deferred to Follow-Up Work

- A message to the owner when a flag arrives. Until then the owner runs the flag list.
- Confirming a gym automatically after several matching reports.
- The site reading setups live.
- A limit by network address, if device limits prove too weak.
- Asking a climber to confirm the hold sets on the wall, so more reports carry them.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **The database is the master copy of a gym's state and setup; the git file stays master of everything else.** `state`, `layout_id`, `angle`, `hold_sets` and the report time live in a new `gyms` table and are changed only by the two functions below and by the owner's scripts. `id`, slugs, name, place, pin, address, website and `led` stay edited in `gym-data/gyms.json` and are pushed to the table. Each field has one master, so a re-run of the push cannot overwrite a climber's report.
- KTD2. **Four tables in one migration.** `gyms` (one row per gym, public read of rows that are not closed), `gym_reports` (append-only log of every accepted call to the report function, with whether it was applied and whether it was later voided by an undo), `gym_flags` (one row per flag, open or resolved), `gym_report_settings` (one row: are reports open, are flags open). The migration revokes every table privilege on the two logs and the settings table from `anon` and `authenticated`, and everything but `select` on `gyms`. Row level security is on for all four. `user_id` in the logs references `auth.users (id) on delete set null`, so deleting an account keeps the record and drops the link.
- KTD3. **Two `security definer` functions are the only client write path, granted to `anon` and `authenticated`.** `report_gym_setup` and `flag_gym_setup` validate their arguments, read the settings row, enforce R16 to R19 and write. This is the schema's first function a signed-out caller may execute; the migration header says so. They follow the form of `0007` and `0017`: `set search_path = ''` with every object schema-qualified, `p_` parameters, `revoke all ... from public` before the grants. Every outcome a client must tell apart is a returned value, not a raised error.
- KTD4. **First report wins by one conditional update.** The report function sets the setup with a single `update ... where id = p_gym_id and state = 'unconfirmed'` and reads whether a row changed. Two simultaneous reports cannot both apply. The log row records `applied` true or false.
- KTD5. **Limits are counted in the log tables under advisory locks.** The per-gym-once rule is a unique index on `(gym_id, device_id)` over rows that are not voided. The per-device and all-devices daily limits are counts over the last 24 hours, taken after `pg_advisory_xact_lock` on the device id and then on one fixed key, always in that order, as `enforce_beta_pending_cap()` in `0011` does for its cap. The device id is a random UUID the browser makes and keeps; it is not a secret, and a determined sender can rotate it. The all-devices limit, the pause switch and bulk undo are the backstop. That trade was accepted with "no captcha, no sign-in".
- KTD6. **Hold sets are a sorted list of the board's filterable hold-set ids, or not known.** The client sends the list only when the climber changed the selection on the setup page; otherwise it sends null. The list is the ids `holdSetContext().active` yields, sorted. The functions store it sorted and without duplicates. `null` means not known, which is what the 91 confirmed gyms have today.
- KTD7. **Two setups match when board and angle are equal and the hold sets do not contradict.** Hold sets are compared as sets, and only when both sides know them. This one rule decides the R8 checkbox, and the client and the tests share one function for it.
- KTD8. **What the app supports is checked in the functions and mirrored in one Python table.** The functions accept layout ids 2 to 7, angle 40 for every board and 25 for the four full-size boards, a `uuid` device id, up to 12 hold-set ids between 1 and 99 with no nulls, and a note with control characters stripped and cut to 280 characters. The board table lives once in `scripts/gym_lib.py` (moved from `scripts/confirm_gyms.py`) and gains each board's hold-set ids and names. `web/src/gyms/gymData.test.ts` checks the published file against `web/src/board/boards.ts`, hold-set ids and names included; an id the board does not have is ignored on display.
- KTD9. **Board and hold-set names are not stored in the database.** The app derives them from its registry. The export derives `boardName` into the file as today, and the publish step writes `holdSetNames` into the site copy only, so the site needs no registry of its own.
- KTD10. **The app reads the list in three steps: live, then the last good copy, then the static file.** `web/src/gyms/gymsStore.ts` pages through the `gyms` table in a stable order, keeps the last good list on the device, and falls back to that and then to `/gyms.json`. A live read counts as good only when it returns at least half as many gyms as the copy it would replace, and never zero; anything less is a failed read that is neither shown nor saved. A missing table, an empty or half-seeded table, an unset Supabase configuration and no connection all end at a working map. The `loading | loaded | failed` contract `FindGym` consumes does not change.
- KTD11. **The server's answer is the truth, not the device's list.** The device's list can be old. A report that comes back "already known" updates the device's copy of that gym and tells the climber what is listed. A flag refused because the gym has no setup is followed by a report of the same setup.
- KTD12. **The gym step lives inside step 2, not as a third step.** `AddBoardSetup` gains a "Where is this board?" row that opens a gym picker sheet. The add flow stays "step 1 of 2, step 2 of 2", `commit()` stays the single commit point, and the report is sent after the local add, not awaited.
- KTD13. **The chosen gym rides in the URL as `?gym={id}` on the add routes.** "I climb here" on a gym sheet navigates to `/boards/add?gym={id}`, step 1 carries it to step 2, and the picker starts on that gym.
- KTD14. **The file gains a state and a field; the export writes them.** `scripts/gym_lib.py` accepts `state: "reported"` and a `holdSets` list. `scripts/sync_gyms.py pull` writes state and setup from the database into `gym-data/gyms.json`. `scripts/publish_gym_data.py` carries the new keys; its stale-copy test keeps working as it is.
- KTD15. **Owner changes to state and setup go to the database.** `scripts/gym_admin.py` is the owner's tool, and `scripts/confirm_gyms.py` gains the same target, so there is one master. Both are dry runs by default with `--apply` to write. They and `sync_gyms.py` always read with the service-role key, dry run included, because closed gyms and the logs are invisible to any other key.
- KTD16. **No admin check in SQL.** Owner actions use the service-role key from a script, as catalog and beta moderation do. No policy or function reads the admin claim, so the test harness needs no `auth.jwt()` stub.

### High-Level Technical Design

```mermaid
flowchart TB
  FILE[gym-data/gyms.json: identity, place, pin, led] -->|sync_gyms.py push, diff-only| DB[(gyms table)]
  ADD[Add-board flow, gym picker] -->|report_gym_setup| DB
  SHEET[Gym sheet, This is not correct] -->|flag_gym_setup| FLAGS[(gym_flags)]
  ADD -->|checkbox ticked| FLAGS
  DB --- LOG[(gym_reports log)]
  SET[(gym_report_settings)] -.->|read by both functions| DB
  OWNER[gym_admin.py, confirm_gyms.py] -->|service role| DB
  OWNER --> FLAGS
  OWNER --> SET
  DB -->|live read, paged| MAP[App map page]
  MAP -. offline, no database, or too few rows .-> CACHE[last good copy, then /gyms.json]
  DB -->|sync_gyms.py pull| FILE
  FILE -->|publish_gym_data.py| SITE[site copy] --> PAGES[Static site, manual deploy]
  FILE -->|publish_gym_data.py| WEBJ[/gyms.json fallback/]
```

What the report function does, in order:

```mermaid
flowchart TB
  A[report_gym_setup called] --> B{arguments valid?}
  B -- no --> X1[return: invalid]
  B -- yes --> P{reports open?}
  P -- no --> X3[return: limit]
  P -- yes --> C[lock on device id, then on the global key]
  C --> D{this device already reported this gym?}
  D -- yes --> X2[return: already sent]
  D -- no --> E{device over 5 or all devices over 200 in 24 h?}
  E -- yes --> X3
  E -- no --> F{gym exists and is not closed?}
  F -- no --> X4[return: unknown gym]
  F -- yes --> G[update gym where state is unconfirmed]
  G --> H[insert log row, applied = row changed]
  H --> I[return: applied, or already known with the listed setup]
```

### Rollout

Steps 1 to 3 come before step 4, because merging ships the app at once and the site and the database are changed by hand.

1. Apply the migration to the hosted project. Run the signed-out smoke test from `docs/gym-directory.md`: with the public key, a select on `gyms` works, a select on each log is refused, and both functions return "invalid" for a board that does not exist and write nothing.
2. Run `scripts/sync_gyms.py push --apply` to seed 745 gyms, and check the counts: 745 rows, 91 confirmed.
3. Deploy the site from the PR branch, so the new privacy wording is live.
4. Merge the PR. The production app starts reading live and sending reports.
5. From then on: `scripts/sync_gyms.py pull`, publish, commit, deploy the site, at whatever rhythm the owner wants.

Merging earlier than planned does no harm: with no table or an empty one the app shows the static file, and a report fails with the short message of R6. It would breach R30, so it is not the plan.

Before the PR leaves draft, check `main` for another migration numbered 0019. Branch `fix/web-add-problems` carries one. If it has landed, renumber this migration, its test file and its runner line to the next free number.

### Risks & Dependencies

| Risk | Mitigation |
| --- | --- |
| Junk reports from rotated device ids, up to 200 gyms a day, each public at once. | `gym_admin.py pause` stops intake in one command, `undo --since` or `--device` clears a burst in one command, and `reports` shows use against the ceilings. Reported pages are not indexed. A limit by network address is the named follow-up. |
| A wrong first report sits until someone flags it. | Accepted by the owner: first report wins, flags are reviewed by hand. The label says who it came from. |
| A second, different board at the same gym reads as a dispute. | The flag from the add flow is a checkbox that is off by default. |
| The gym table is empty, half seeded or wrongly granted, and the live read "succeeds" with too few rows. | KTD10: such a read is a failed read. A test covers an empty table and a short page. |
| The gym table passes 1,000 rows and reads silently truncate. | Paged reads in the app and in every script from the start, tested against the clamping fake server. |
| A push of the file overwrites a climber's report. | KTD1: the push never writes state or setup for an existing row, and uses insert and column-named updates, never the merge-upsert helper. A test proves it. |
| Someone still confirms or closes a gym by editing the file. | The push lists every row whose state or setup differs from the table as "not pushed, use gym_admin.py". The pull's dry run lists what it would overwrite. |
| The first real call through the hosted API happens in production. | The owner's smoke test in Rollout step 1 runs both functions signed out before the merge. |
| Vercel previews talk to the production database. | R20: only the production host sends reports and flags. |
| The privacy page promises "added boards are not sent anywhere". | R30 and Rollout step 3: the site with the new wording deploys before the merge. |
| Depends on PRs 214, 219 and 220, all open drafts. | Built on top of `feat/gym-directory-app`; lands after them. |

### Open Questions

- Deferred to implementation: where the last good gym list is kept on the device (the catalog's IndexedDB helper or a single cached value), chosen by which is simpler to test.
- Deferred to implementation: the exact wording of the gym step, the toasts and the privacy sentences, drafted for the owner to read in the PR.
- Deferred to implementation: whether the hosted project's default grants match the test harness's grant block. The explicit revokes in KTD2 make the answer not matter for safety; the smoke test confirms it.

---

## Implementation Units

### U1. The migration: tables, policies and the two functions

- **Goal:** The four tables exist with their privileges and policies, and `report_gym_setup` and `flag_gym_setup` enforce every rule in R3 to R5 and R14 to R19.
- **Requirements:** R2 to R5, R9, R14 to R19, R24, R25, R29. KTD2 to KTD6, KTD8, KTD16.
- **Dependencies:** none.
- **Files:** `supabase/migrations/0019_gyms.sql`, `supabase/migrations/tests/0019_gyms_rls.sql`, `supabase/migrations/tests/run_rls_test.sh`.
- **Approach:** Write the assertion file first. `gyms` carries the file's fields plus `state`, `layout_id`, `angle`, `hold_sets`, `reported_at` and `updated_at`, with check constraints: `state` is one of four values; a reported or confirmed gym has a layout and an angle; an unconfirmed or closed gym has none. Public `select` for `anon` and `authenticated` on rows that are not closed. Each function returns one small result the client can branch on: applied, already known (with the listed setup), already sent, limit, invalid, unknown gym, and for a flag also no setup. A paused function returns limit. The flag function accepts only a reported or confirmed gym and stores the setup that was listed at that moment, the suggested setup when given, and the cleaned note. `auth.uid()` is stored when present. Add the four tables to the runner's default-grants block, so the revokes are tested against Supabase's defaults, and a `run_case` line.
- **Execution note:** test-first. Each scenario below is a failing assertion before the SQL that satisfies it.
- **Patterns to follow:** `supabase/migrations/0006_catalog_problems.sql` (public read, service-role writes), `0011_beta_user_submissions.sql` (checks added `not valid` then validated, the cap with `pg_advisory_xact_lock`), `0007` and `0017` (function form), `supabase/migrations/tests/0010_*_rls.sql` and `0018_*_rls.sql` (`set role anon` cases), `docs/solutions/developer-experience/testing-supabase-rls-rpc-migrations-locally.md`.
- **Test scenarios:**
  - As `anon` and as `authenticated`: selecting from `gyms` returns unconfirmed, reported and confirmed rows and no closed row.
  - As `anon` and as `authenticated`: insert, update and delete on `gyms` raise permission denied and the row is unchanged; select on `gym_reports`, `gym_flags` and `gym_report_settings` raises permission denied.
  - As `anon`: a valid report on an unconfirmed gym returns applied; the gym is reported with that layout, angle and hold sets and a report time; one log row has applied true.
  - A report with null hold sets applies and leaves the gym's hold sets null. Hold sets sent as `[18, 17, 17]` are stored as `[17, 18]`.
  - A second device reporting the same gym with a different setup returns already known with the first setup; the gym is unchanged; the log has a second row with applied false.
  - The same device reporting the same gym again returns already sent and adds no row.
  - A report on a confirmed gym, and on a reported gym, leaves it unchanged.
  - A report on a closed gym and on an id that does not exist returns unknown gym and adds no row.
  - Invalid input returns invalid with no row written: layout 1, layout 8, angle 30, angle 25 on a Mini, 13 hold sets, a hold-set id of 0, a null element in the hold sets, a null device id. A device id that is not a UUID is refused by its type.
  - A device's sixth report within 24 hours returns limit; the same call with the earlier rows aged past 24 hours is accepted.
  - With 200 reports in the last 24 hours from other devices, a new device's report returns limit.
  - With reports paused in the settings row, a valid report returns limit and writes nothing; flags still work. The reverse holds with flags paused.
  - As `authenticated`: the log row carries the caller's user id; as `anon` it is null. Deleting that user keeps the row with a null user id.
  - A log row marked voided no longer blocks its device from reporting that gym.
  - A flag on a reported gym is stored open with the listed setup, the suggestion and the note; the gym does not change.
  - A flag on an unconfirmed gym returns no setup. A second flag from the same device on the same gym returns already sent. A 400-character note is stored as 280. A note with an escape character and a newline is stored without them.
  - A flag whose suggested setup is layout 6 at 25 returns invalid.
  - Flags have the same per-device and all-devices limits, counted apart from reports.
  - `public` cannot execute either function; `anon` and `authenticated` can.
- **Verification:** `run_rls_test.sh` passes with the new case, and the earlier cases still pass.

### U2. The record shape: a fourth state and hold sets

- **Goal:** The gym file, its validation and both published copies can carry `reported` and `holdSets`, and the site copy carries hold-set names.
- **Requirements:** R9, R10, R11, R19. KTD6, KTD8, KTD9, KTD14.
- **Dependencies:** none.
- **Files:** `scripts/gym_lib.py`, `scripts/confirm_gyms.py`, `scripts/publish_gym_data.py`, `scripts/tests/test_gym_lib.py`, `scripts/tests/test_publish_gym_data.py`, `scripts/tests/test_confirm_gyms.py`, `gym-data/gyms.json`, `site/lib/gyms.generated.json`, `web/public/gyms.json`, `web/src/gyms/gymData.test.ts`.
- **Approach:** Add `holdSets` to the record (a sorted list of ids, or `null`) and `reported` to the states. A reported gym needs a layout, an angle and a board name, as a confirmed one does. Move the board table from `confirm_gyms.py` into `gym_lib.py` with each board's angles, hold-set ids and names, so validation rejects a board and angle pair the app lacks. The app copy carries `state` only when it is `reported`, so a confirmed gym stays "has a board, no state". The site copy gains `holdSetNames`, derived at publish time. Rewrite the three data files once in the new shape, with `holdSets: null` everywhere.
- **Test scenarios:**
  - Validation accepts a reported gym with a setup and rejects one without a layout or angle.
  - Validation rejects `holdSets` that is not a sorted list of distinct positive integers, and accepts `null` and such a list.
  - Validation rejects layout 6 at 25°.
  - The app copy of a reported gym has `state: "reported"`; of a confirmed gym has no `state`; `holdSets` is dropped when `null`.
  - The site copy of a gym with hold sets has their names in the same order; the app copy has no names.
  - Web test: every hold-set id in the published file belongs to that gym's board in `BOARDS`, and every board's hold-set ids and names in the Python table equal the registry's.
  - The committed list is still valid and in canonical form, and both copies are fresh.
- **Verification:** the script tests and `web/src/gyms/gymData.test.ts` pass on the rewritten files.

### U3. Push and pull between the file and the database

- **Goal:** One script seeds and updates the `gyms` table from the file, and copies state and setup back.
- **Requirements:** R25, R26. KTD1, KTD9, KTD14, KTD15.
- **Dependencies:** U1, U2.
- **Files:** `scripts/sync_gyms.py`, `scripts/tests/test_sync_gyms.py`, `scripts/catalog_lib.py`, `scripts/tests/catalog_fakes.py`.
- **Approach:** `push` reads the file and the table, inserts missing gyms with their file state and setup, and for existing rows updates only the file-owned fields that differ, naming the columns. It never deletes, never writes state or setup to an existing row, and lists every existing row whose state or setup in the file differs from the table as "not pushed, use gym_admin.py". `pull` reads every row, closed ones included, writes state, layout, angle, hold sets and the derived board name into the file, and reports a gym that is in the table and missing from the file as an error. Its dry run lists each state or setup it would overwrite. Both page their reads, print a summary, are dry runs without `--apply`, and refuse to run without the service-role key. The catalog helpers and the fake server are tied to the catalog table today; generalise them or add gym-specific ones, and teach the fake a second table with updates by `id`.
- **Patterns to follow:** `scripts/import_catalog.py` (diff-only deploy, dry-run default), `scripts/catalog_lib.py` (`read_credentials`, `live_rows`), `scripts/tests/catalog_fakes.py` (`ClampingServer`), `docs/solutions/developer-experience/paginate-supabase-rest-reads-past-the-1000-row-clamp.md`.
- **Test scenarios:**
  - Push into an empty table inserts every gym with the file's state and setup; a second push changes nothing.
  - Push after a rename in the file updates that row's name and nothing else.
  - Push does not touch a row whose state in the table is reported while the file says unconfirmed, and its summary names that gym as not pushed.
  - Push inserts a gym added to the file; a gym removed from the file is reported and not deleted.
  - Pull writes a reported gym's state, setup, hold sets and board name into the file and leaves name, slugs and pin alone.
  - Pull of an undone report returns the gym to unconfirmed with no setup.
  - Pull writes a gym closed in the table as closed with no setup in the file.
  - Pull against a table of 1,200 rows on the clamping server reads them all.
  - Pull output is in canonical form and passes validation; an unknown layout id in the table stops the write and names the gym.
  - Pull's dry run lists the gyms whose state or setup it would overwrite and writes nothing.
  - Without the service-role key both commands refuse, dry run included.
- **Verification:** the script tests pass, and a dry-run push against the fake server lists 745 inserts.

### U4. The owner's tools

- **Goal:** The owner can review flags and reports, change any gym's state and setup, clear a burst of junk and pause intake, from the command line.
- **Requirements:** R21 to R25. KTD15, KTD16.
- **Dependencies:** U1, U3.
- **Files:** `scripts/gym_admin.py`, `scripts/tests/test_gym_admin.py`, `scripts/confirm_gyms.py`, `scripts/tests/test_confirm_gyms.py`.
- **Approach:** Subcommands: `flags` (open flags grouped by gym, with listed setup, suggested setup, note printed with control characters escaped, age), `reports` (recent reports, applied or not, and the last 24 hours' counts against the 200 ceilings), `promote GYM`, `set GYM --board --angle [--hold-sets]`, `undo GYM`, `undo --since TIME [--device ID]`, `close GYM`, `reopen GYM`, `resolve GYM`, `pause` and `resume` with `--reports`, `--flags` or both. `undo` returns a reported gym to unconfirmed, clears its setup and marks that gym's log rows voided, so any device can report it again. The bulk form lists the still-reported gyms set by matching log rows and undoes them all. `reopen` returns a closed gym to unconfirmed. `confirm_gyms.py` writes to the table and no longer to the file.
- **Test scenarios:**
  - `flags` groups three flags on one gym and shows each suggestion; a resolved flag is not listed; a note containing an escape character prints escaped.
  - `reports` prints the 24-hour report and flag counts beside 200.
  - `promote` moves a reported gym to confirmed and refuses an unconfirmed one.
  - `set` on an unconfirmed gym confirms it with that setup; `set` with a board and angle the app lacks is refused.
  - `undo` on a reported gym clears it and voids its log rows; `undo` on a confirmed gym is refused with a message naming `set` and `close`.
  - `undo --since` with three reported gyms, two inside the window, undoes those two; adding `--device` narrows it to that device's gyms. A gym the owner has since promoted is left alone.
  - `close` clears the setup and sets closed; `reopen` returns it to unconfirmed; `resolve` marks only that gym's open flags.
  - `pause --reports` sets reports closed and leaves flags open; `resume` restores both.
  - Every subcommand without `--apply` writes nothing.
  - `confirm_gyms.py` with a sheet row marked yes updates the table row; a bad row stops the whole load.
- **Verification:** the script tests pass against the fake server.

### U5. The app reads the list live

- **Goal:** The map page shows the database's current gyms, with the last good copy and the static file behind it.
- **Requirements:** R10 to R13. KTD10.
- **Dependencies:** U1, U2.
- **Files:** `web/src/gyms/gymsStore.ts`, `web/src/gyms/gymsStore.test.ts`, `web/src/gyms/gymLinks.ts`, `web/src/gyms/gymSearch.ts`, `web/src/gyms/gymSearch.test.ts`, `web/src/gyms/FindGym.tsx`, `web/src/gyms/FindGym.test.tsx`, `web/src/gyms/GymSheet.tsx`, `web/src/gyms/GymSheet.test.tsx`, `web/src/gyms/GymMap.tsx`.
- **Approach:** The store maps table rows to the `Gym` shape, which gains `state` and `holdSets`. "Has a setup" replaces "is confirmed" for the pin, the filters and "Open this board"; "is confirmed" stays for the label. Cards and the sheet say "Reported by a climber" for a reported gym. Hold sets show as their names from the registry. Keep expiry and merging out of the store's snapshot function.
- **Patterns to follow:** `web/src/catalog/catalogSync.ts` (paged anonymous read, retries), `web/src/catalog/benchmarkNewsStore.ts` (best-effort read with guarded storage), `docs/solutions/architecture-patterns/notify-when-getsnapshot-mutates-the-store.md`.
- **Test scenarios:**
  - A live read of two pages (1,000 and 200 rows) loads 1,200 gyms.
  - A live read that fails with a saved copy on the device shows the saved copy; with none, the static file; with neither, the failed state with its retry.
  - A live read that returns no rows, or fewer than half the saved copy's count, is treated as failed: the saved copy shows and is not replaced.
  - Supabase not configured: the static file loads and nothing throws.
  - A table error ("relation does not exist") is treated as a failed live read, not a crash.
  - A good live read replaces the saved copy.
  - A reported gym has a filled pin feature, counts under its board filter, has "Open this board", and its card and sheet read "Reported by a climber".
  - A gym with hold sets shows their names; an id the board lacks is left out.
  - A mounted subscriber re-renders once when the live list arrives after the saved copy.
- **Verification:** the web tests pass, and in a browser the map loads with the network off after one visit.

### U6. Sending a report or a flag from the app

- **Goal:** One module owns the device id, the setup comparison and the two calls, and turns each outcome into something the UI can show.
- **Requirements:** R2, R4, R6, R16 to R20, R29. KTD3, KTD5, KTD6, KTD7, KTD11.
- **Dependencies:** U1.
- **Files:** `web/src/gyms/gymReports.ts`, `web/src/gyms/gymReports.test.ts`.
- **Approach:** The device id is a random UUID made on first use and kept in local storage; when storage is unavailable, sending is skipped. `reportGymSetup` and `flagGymSetup` call the function and return one of: applied, already known, already sent, limit, invalid, no setup, unavailable. An unknown-gym result, a network error and a null client all map to unavailable. They never throw. Sending is on only when the page's host is the production app or a developer flag is set. After an applied report, and after an already-known answer, the store's copy of that gym is updated in place so the map is right without a reload. `setupsMatch` implements KTD7. Result messages are raised from this module, so they outlive the add flow's navigation.
- **Patterns to follow:** `web/src/sessions/sessionsStore.ts` (`supabase.rpc` and error handling), `web/src/supabase/client.ts` (the null client).
- **Test scenarios:**
  - The device id is created once and reused; with storage blocked no call is made and the result is unavailable.
  - Hold sets are sent as the sorted filterable ids when the caller says the selection was changed, and as null when it was not.
  - Each function result maps to its outcome; unknown gym, a network error and a null client map to unavailable.
  - On a host that is not production, with no developer flag, no call is made.
  - An applied report updates that gym in the store to reported with the sent setup; an already-known answer updates it to the listed setup.
  - `setupsMatch`: same board and angle with one side's hold sets unknown matches; the same ids in another order match; a different angle does not; different known hold sets do not.
  - Nothing in the request carries a position.
- **Verification:** the web tests pass.

### U7. The gym step in the add-board flow

- **Goal:** A climber adding a board can say which gym it is at, and that sends the report of R3 or, when they tick the box, the flag of R8.
- **Requirements:** R1, R3 to R8. KTD11, KTD12, KTD13.
- **Dependencies:** U5, U6.
- **Files:** `web/src/boards/AddBoardSetup.tsx`, `web/src/boards/AddBoardSetup.test.tsx`, `web/src/boards/AddBoardPick.tsx`, `web/src/boards/AddBoardPick.test.tsx`, `web/src/boards/GymPicker.tsx`, `web/src/boards/GymPicker.test.tsx`, `web/src/boards/addBoardSearch.ts`, `web/src/router.tsx`, `web/src/router.test.tsx`, `web/src/gyms/GymSheet.tsx`, `web/src/gyms/GymSheet.test.tsx`.
- **Approach:** Step 2 gains a row under the setup fields: "Is this board at a gym? (optional)". It opens a sheet with a search over the gym list, reusing `searchGyms`. The sheet opens on a prompt to type a gym or a city, with no list; shows matches as the climber types, each with its listed setup when it has one; says "No gym matches. Only gyms on the list can be chosen" when there is none; and shows placeholders while the list loads. The row then shows the chosen gym with a clear control. For a gym with a setup, the row shows that setup, and when it does not match the draft, the R8 checkbox. The page tracks whether the climber changed the hold-set selection. On "Add board": the local add runs as today, then, with a gym chosen, a report is sent for a gym with no setup, a flag for a ticked checkbox, and nothing otherwise. Per KTD11, a flag that comes back "no setup" is followed by a report. Messages: applied says the gym now shows on the map as reported by a climber; already known says what the gym is listed as; already sent and invalid say nothing; limit and unavailable say the board was added and the report was not sent. The sheet uses `useHistoryBackClose` with its own key, moves focus to its search field on open and back to the row on close, gives its controls accessible names, and its input uses `text-base md:text-sm`. The row is hidden when the gym list cannot be loaded at all; `?gym` is then ignored.
- **Patterns to follow:** `web/src/boards/AddBoardSetup.tsx` (`commit()`), `web/src/beta/useHistoryBackClose.ts`, `web/src/beta/BetaSubmitDialog.tsx` (toasts), `web/src/logbook/logbookSearch.ts` (route search validation).
- **Test scenarios:**
  - With no gym chosen, "Add board" stores exactly what it stores today and makes no call.
  - Choosing an unconfirmed gym and pressing "Add board" adds the board and calls the report with that gym and the draft's board and angle.
  - With the hold-set selection untouched the report carries no hold sets; after the climber changes it, the report carries the selection.
  - The page still reads "step 2 of 2" and saves nothing until "Add board" is pressed.
  - A report that returns unavailable shows the short message; the board is added and the catalog opens, and the message is still shown there.
  - Choosing a gym whose listed setup matches the draft shows the setup, no checkbox, and sends nothing.
  - Choosing a confirmed gym with unknown hold sets and the same board and angle shows no checkbox.
  - Choosing a gym whose setup differs shows the checkbox, unticked; "Add board" sends nothing. Ticked, it sends a flag with the draft as the suggestion.
  - A flag that returns no setup is followed by a report of the draft.
  - The picker opens with the prompt and no list; "umea" finds the Umeå gyms; a query with no match shows the no-match line; a loading list shows placeholders.
  - `/boards/add?gym=gym-0295` carries the gym to step 2 and the row shows that gym; an unknown id shows none.
  - "I climb here" on an unconfirmed gym's sheet navigates to `/boards/add?gym={id}`; a reported or confirmed gym's sheet has no such action.
  - Back closes the picker sheet and stays on step 2; closing it returns focus to the row.
  - With the gym list failed, the row is not shown and the add flow works.
- **Verification:** the web tests pass. In a browser with the database calls intercepted (see the Verification Contract), a board added with a gym chosen shows on the map as "Reported by a climber" without a reload.

### U8. "This is not correct" on the gym sheet

- **Goal:** Anyone can flag a listed setup, with an optional correction and note.
- **Requirements:** R14 to R17.
- **Dependencies:** U5, U6.
- **Files:** `web/src/gyms/GymFlagSheet.tsx`, `web/src/gyms/GymFlagSheet.test.tsx`, `web/src/gyms/GymSheet.tsx`, `web/src/gyms/GymSheet.test.tsx`.
- **Approach:** A reported or confirmed gym's sheet gets a "This is not correct" action that opens a small sheet over it: an optional board picker, an angle picker that is disabled until a board is chosen and then offers that board's angles, an optional note of at most 280 characters, and "Send". Both pickers start empty. "Send" is disabled and shows progress while the call runs. On sent, the flag sheet closes and a message confirms. On already sent, the sheet closes with that line. After either, the action on the gym sheet reads "Sent" and is disabled for the rest of the page load. Limit and unavailable show their line and keep the sheet open. The sheet stacks over the gym sheet with `useHistoryBackClose` and its own key, moves focus in on open and back to the action on close, names its controls, and its note input uses `text-base md:text-sm`.
- **Patterns to follow:** `docs/solutions/design-patterns/stacked-sheets-share-one-history-entry-protocol.md`, `web/src/boards/BoardSetupFields.tsx` (angle and board controls).
- **Test scenarios:**
  - A reported and a confirmed gym's sheet has the action; an unconfirmed gym's sheet does not.
  - "Send" with nothing filled in sends a flag with no suggestion and no note.
  - A chosen board and angle and a note are sent; a 300-character note cannot be typed past 280.
  - The angle picker is disabled with no board; for a Mini it offers only 40; for a full-size board it offers 40 and 25.
  - While the call is pending "Send" is disabled.
  - Sent closes the flag sheet, shows the confirmation and turns the action into a disabled "Sent"; already sent does the same with its own line.
  - Limit reached shows its line and leaves the flag sheet open.
  - Back closes the flag sheet and leaves the gym sheet open; a second Back closes the gym sheet.
  - The gym's shown setup does not change after a flag.
- **Verification:** the web tests pass. In a browser with the database calls intercepted, sending a flag makes one call to the flag function with the chosen values.

### U9. The site: the reported state

- **Goal:** A reported gym's page and lists show its setup with the right label, unindexed.
- **Requirements:** R9, R10, R11, R27. KTD9.
- **Dependencies:** U2.
- **Files:** `site/lib/gyms.ts`, `site/lib/gyms.test.ts`, `site/lib/gym-indexing.ts`, `site/lib/gym-indexing.test.ts`, `site/app/gyms/[country]/[city]/[gym]/page.tsx`, `site/components/gym-parts.tsx`, `site/app/gyms/page.tsx`, `site/app/gyms/[country]/page.tsx`, `site/app/gyms/[country]/[city]/page.tsx`.
- **Approach:** `GymState` gains `reported`, and `Gym` gains `holdSets` and `holdSetNames`. The gym page gets a fourth rendering: board, angle, hold-set names, "Reported by a climber", "Open this board", the "Tell us" link. The pin is filled. Counts read "board known for N", counting reported and confirmed. The indexing rule is unchanged: only a confirmed gym's page is indexable.
- **Execution note:** write the indexing tests first, as in the first plan; this rule is what a mistake would make public.
- **Test scenarios:**
  - `isIndexable` is false for a reported gym with the switch on, and its path is absent from the sitemap paths.
  - A city whose only listed gym is reported is still indexable as a city page.
  - `boardUrl` returns the board link for a reported gym.
  - Built HTML of a reported gym page: the setup, "Reported by a climber", "Open this board", a noindex tag.
  - A confirmed gym with hold sets shows their names; with `null` shows none.
- **Verification:** the site's tests pass and `next build` succeeds; the checks above hold in the built HTML for a fixture with one gym of each state.

### U10. Privacy page, docs and the runbook

- **Goal:** Every public and developer-facing statement matches what ships.
- **Requirements:** R28, R30. KTD1, KTD15.
- **Dependencies:** U1 to U9.
- **Files:** `site/app/privacy/page.tsx`, `site/app/sitemap.ts`, `docs/gym-directory.md`, `docs/navigation-and-ui-flows.md`, `docs/README.md`, `gym-data/README.md`, `docs/solutions/` (one new entry).
- **Approach:** The privacy page's "Browsing needs no account" paragraph and its gym section are rewritten for R28, and the date changes in both places. `docs/gym-directory.md` drops "There is no database" and gains: which side is master of which field, the tables and the two functions, the limits, the owner's commands, the signed-out smoke test, the emergency steps (`pause`, bulk `undo`), and the rollout and refresh runbook. `docs/navigation-and-ui-flows.md` gains the gym row, the picker, `?gym` on the add routes and the flag sheet. The `docs/solutions/` entry records the anonymous-write pattern and how it was tested.
- **Test scenarios:** Test expectation: none; documentation and copy.
- **Verification:** each doc states current behaviour once, and the owner has read the privacy wording in the PR.

---

## Verification Contract

| Area | Command (from the area's folder) | Applies to |
| --- | --- | --- |
| Migration | `supabase/migrations/tests/run_rls_test.sh` (repo root; needs Docker, or the `initdb` fallback in the solutions doc) | U1 |
| Scripts | `python3 -m unittest discover -s scripts/tests -p 'test_*.py'` (repo root) | U2, U3, U4 |
| App types and build | `npm run build` in `web/` | U2, U5 to U8 |
| App lint | `npm run lint` in `web/` | U5 to U8 |
| App tests | `npm run test` in `web/` | U2, U5 to U8 |
| Site lint | `npm run lint` in `site/` | U9, U10 |
| Site tests | `npm run test` in `site/` | U9 |
| Site build | `npm run build` in `site/` | U9, U10 |

- Never run Prettier in `web/` or `site/`.
- A fresh worktree needs `web/.env` copied from the main checkout before the app tests run.
- Browser checks run at phone width on a local build with the developer flag on and the database's REST calls intercepted by the browser test tool: the `gyms` read answers from a fixture and the two functions answer with chosen results. There is no local Supabase. Checks: add a board with a gym chosen and see it on the map; flag it; network off after one visit.
- The path from a real browser through the hosted API to the functions is proven by the owner's smoke test in Rollout step 1, not by the implementer.
- Review is mandatory before the PR leaves draft: a correctness review of the diff and a security review of the migration.

---

## Definition of Done

- `run_rls_test.sh` passes with the new case, and every scenario in U1 is an assertion in it.
- A signed-out report on an unconfirmed gym applies, a second report does not, and a flag stores and changes nothing. All three are proven in the migration test.
- The app's map loads live, from the saved copy, and from the static file, and treats an empty or short live read as failed. Each is proven by a test.
- Adding a board with no gym chosen behaves exactly as before, proven by the unchanged existing tests.
- The owner can list flags and usage, promote, set, undo one or many, close, reopen, resolve, pause and resume from the command line, each as a dry run and with `--apply`.
- `sync_gyms.py push` and `pull` are idempotent and paged, a push cannot change a reported gym's setup, and both say what they did not carry.
- A reported gym's site page is not indexable and not in the sitemap.
- The privacy page and the docs are updated in the same PR, the smoke test and the emergency steps are in `docs/gym-directory.md`, and the owner has read the privacy wording.
- Every command in the Verification Contract passes.
- The mandatory reviews are done and their findings resolved or recorded.
- Code from approaches that were tried and dropped is removed from the diff.
- The draft PR is open; nothing has been applied to the hosted database, merged or deployed by the implementer.
