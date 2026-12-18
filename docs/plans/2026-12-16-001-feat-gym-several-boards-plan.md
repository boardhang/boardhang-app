---
title: Several Boards per Gym - Plan
type: feat
date: 2026-12-16
deepened: 2026-12-16
artifact_contract: ce-unified-plan/v1
artifact_readiness: implementation-ready
product_contract_source: ce-plan-bootstrap
execution: code
---

# Several Boards per Gym - Plan

## Goal Capsule

- **Objective:** Let a gym in the gym directory list more than one MoonBoard, each with its own angle, hold sets and status, on every surface: the gym file, the database, the owner's scripts, the content site and the app.
- **Authority:** The owner's decisions of 2026-12-16, recorded in the Product Contract below, win over this plan's technical choices. Where this plan and `docs/plans/2026-12-14-002-feat-gym-setup-reports-plan.md` differ, this plan wins: that plan's "one board per gym" boundary, its "a report never changes a gym that already has a setup" rule and its "no sign-in requirement" limit are replaced by R6 to R18 here. Everything else in that plan stands, its promise included that nothing a climber reports is on an indexed page before the owner confirms it.
- **Tier:** Safety-critical (`AGENTS.md`): it changes `supabase/migrations/0019_gyms.sql` and the two functions a signed-out caller may execute. Plan test-first, review is mandatory, run at maximum effort, write a `docs/solutions/` entry afterwards.
- **Hard limits:** A report never changes or removes a board a gym already lists. The first board of a gym needs no account. A further board is never stored without the account that added it. A board a climber reported is never on a confirmed gym's web page before the owner confirms it. No change to BLE or board geometry. iOS is out of scope. Nothing is merged, applied to the hosted database or deployed without the owner's say.
- **Stop and ask when:** the hosted database has any of the gym tables or functions (KTD13); a requirement can only be met by letting a report change or remove a listed board; or the migration test harness cannot tell a signed-in caller from a signed-out one.
- **Branch and PR:** a new branch `feat/gym-several-boards` cut from `feat/gym-setup-reports`, in its own worktree, one draft PR based on `feat/gym-setup-reports`, fifth in the stack after 214, 219, 220 and 221. The stack rolls out as one, and the version of `0019_gyms.sql` on the base branch is never applied.
- **Tail:** the implementer opens the draft PR. The owner applies the migration, runs the checks and the seed, deploys the site and merges, in the order of "Rollout Notes" below.

---

## Product Contract

### Summary

A gym lists every MoonBoard it has instead of one.
Each board carries its own angle, hold sets and status, so one gym can hold a board the owner confirmed next to one a climber reported.
Anyone can still report the first board of a gym that lists none.
A signed-in climber can add a board of a type the gym does not list yet, from the add-board flow or from the gym's sheet on the map. It shows at once in the app as "Reported by a climber" and reaches the gym's web page when the owner confirms it.
The owner gets commands to add, confirm and remove one board of a gym.

### Problem Frame

Blocschokolade bouldern & backen in Trier (`gym-0334`) has a MoonBoard Masters 2019 at 40° and a MoonBoard Masters 2017 at 25°.
The directory can hold one board per gym, so the gym stays "Not confirmed" rather than show half of what is there.
A wall that tilts has the same problem: one board, two angles, one slot.
Nothing of the gym directory is live yet: pull requests 219, 220 and 221 are open and the hosted database has no `gyms` table.
Changing the shape now costs one rewrite of the gym file; changing it after launch means converting a live table and two published lists under a running app.

### Requirements

**A gym's boards**

- R1. A gym holds a list of boards. Each board has a board type, an angle, hold sets or "not known", and a status: reported by a climber, or confirmed.
- R2. The same board type at two angles is two boards, which is how a wall that tilts is listed.
- R3. The same board type and angle twice at one gym is refused. There is no other limit on the number of boards.
- R4. A gym's state is stored and always agrees with its boards: not confirmed (no board), reported (boards, none confirmed), confirmed (at least one confirmed board), closed (no board, set by the owner).
- R5. The LED flag and the photos stay per gym.

**Reporting a board**

- R6. The first board of a gym that lists none can be reported by anyone, signed in or not, exactly as today. The first report wins.
- R7. When a gym lists boards and none is of the climber's board type, a signed-in climber's board is added at once as "Reported by a climber". The gym's other boards and its state do not change.
- R8. Signed in means an account that exists, is not anonymous, is not banned and has a confirmed email address.
- R9. In the case of R7 a signed-out climber changes nothing. The app shows the listed boards and offers sign-in on the spot.
- R10. When the gym lists the climber's board type, at the same or at another angle, a report changes nothing. Only the owner adds a second angle of a board type.
- R11. A report never changes or removes a listed board, hold sets included.
- R12. One device reports one board of a gym once, so a climber with two boards at one gym can report both. The limits of 5 reports per device and 200 for all devices in 24 hours stay.
- R13. One account adds at most 1 further board in 24 hours, and all accounts together add at most 20. Past either, the report is refused until the window moves on.
- R14. Adding a board on the device never waits for, or fails because of, a report.
- R15. The sheet of a gym that lists a board and lacks at least one board type has an "Another board here? Add it" action. It asks for sign-in when needed, lets the climber pick a board type the gym does not list and its angle, and sends the report without adding a board on the device.

**Flagging**

- R16. A flag records every board the gym listed at that moment and can say which of them it is about. The flag sheet asks for the reason first, and asks "Which board?" only for a reason that is about one board and only when the gym lists more than one.
- R17. A flag changes nothing anyone sees. One device flags one gym once.
- R18. The add flow offers to tell Boardhang, off by default, what a report cannot say. When the gym lists the climber's board type at another angle: that the listed angle is wrong, or that the gym has this board at both angles. When the listed hold sets contradict the climber's: that they are wrong. When the type is not listed and the climber is signed out: that the gym also has this board. Each sends a flag with the climber's setup as the suggestion, and the two "also has" forms are marked as additions.

**What everyone sees**

- R19. The site's gym page shows each board the site holds for the gym: name, angle, known hold sets and its own "Open this board in Boardhang" link. Each board of a reported gym carries "Reported by a climber".
- R20. The site's country and city lists name every board the site holds for a gym. The app's map cards and the gym picker name every board of a gym.
- R21. On the app's map a gym has a filled pin when it lists any board, matches a board filter when any of its boards matches, and counts once under each board type it has.
- R22. The app's gym sheet shows every board with its own "Open this board", and "Reported by a climber" on each reported board. The LED badge and "Something not right? Tell us" appear once.
- R23. A gym's page is indexed and in the sitemap when the gym is confirmed, that is, when at least one of its boards is confirmed.

**The owner**

- R24. The owner can add a confirmed board to a gym, confirm a listed board or correct its hold sets, remove one board, promote one reported board and undo one reported board. To change a board's type or angle the owner adds the right board and then removes the wrong one. Close and reopen work on the whole gym as today.
- R25. The owner can undo, in one command, every report since a given time, from a given device or from a given account, and can limit that to further boards. It takes reported boards whatever the gym's state.
- R26. The flag list shows each flag's listed boards, the board it is about, the suggestion and the note, with additions apart from corrections. The report list shows each report's board, whether its sender was signed in, and whether it added a further board.
- R27. The `set` command is retired. Running it prints the commands that replace it and changes nothing.
- R28. The confirm sheet takes one row per board, so a gym can have several rows.
- R29. For a confirmed gym the site holds its confirmed boards only. A board a climber reported for it stays off the site until the owner confirms it, and confirming it is all it takes.

**Data and wording**

- R30. The gym file, its two published copies, the table, the scripts, the site and the app hold the list. No one-board field remains anywhere.
- R31. Each of the 105 gyms that lists a board today keeps it, as a list of one board with the same status. No other field of any gym changes.
- R32. Blocschokolade (`gym-0334`) lists a MoonBoard Masters 2019 at 40° and a MoonBoard Masters 2017 at 25°, both confirmed.
- R33. The privacy page says that adding a further board to a gym needs a sign-in, that the account id is kept with that report, and that the gym sheet's action sends the same record as the add-board flow.
- R34. `docs/gym-directory.md` and `gym-data/README.md` describe the list, in the same commits that change the behaviour.

### Gym states

| State | Means | Pin | Board filters, "Open this board" | Indexed |
| --- | --- | --- | --- | --- |
| Not confirmed | No board listed | Hollow on the site, none in the app | No | No |
| Reported by a climber | Boards listed, none confirmed | Filled | Yes | No |
| Confirmed | At least one confirmed board. A reported board next to it shows in the app only. | Filled | Yes | Yes |
| Closed | Gym or boards gone, no board listed | None | No | No |

### Acceptance Examples

- AE1. First board, no account.
  - **Covers:** R6.
  - **Given** a gym that lists no board, **when** a signed-out climber reports a Masters 2019 at 40°, **then** the gym is reported and lists that one board as reported.
- AE2. Further board, signed in.
  - **Covers:** R7, R4.
  - **Given** a confirmed gym listing a confirmed Masters 2019 at 40°, **when** a signed-in climber reports a Masters 2017 at 25°, **then** the gym lists both, the new one as reported, and the gym is still confirmed.
- AE3. Further board, signed out.
  - **Covers:** R9.
  - **Given** the gym of AE2 before the report, **when** a signed-out climber reports a Masters 2017 at 25°, **then** nothing changes and no record is kept.
- AE4. Same type, other angle.
  - **Covers:** R10.
  - **Given** a gym listing a Masters 2019 at 25°, **when** a signed-in climber reports a Masters 2019 at 40°, **then** the gym is unchanged.
- AE5. Same board, other hold sets.
  - **Covers:** R11.
  - **Given** a gym listing a 2024 at 40° with hold sets D and E, **when** anyone reports a 2024 at 40° with hold sets D, E and F, **then** the gym is unchanged.
- AE6. Undo frees the board type.
  - **Covers:** R12, R24.
  - **Given** a gym whose only board is a reported Masters 2019 at 40°, and a device whose report of a Masters 2019 at 25° was answered "already listed", **when** the owner undoes the 2019 at 40°, **then** that device can report the 2019 at 25° and it becomes the gym's first board.
- AE7. Two boards, one climber.
  - **Covers:** R12.
  - **Given** a climber whose device reported a 2019 at 40° at a gym, **when** the same device, signed in, reports a 2017 at 25° at that gym, **then** it is added. A second report of the 2019 at 40° is answered "already sent".
- AE8. One a day.
  - **Covers:** R13.
  - **Given** an account that added a further board to one gym an hour ago, **when** it reports a further board at another gym, **then** it is refused and no record is kept. The 21st further board of all accounts within 24 hours is refused the same way.
- AE9. Deleted or banned account.
  - **Covers:** R8.
  - **Given** an account deleted or banned a minute ago whose sign-in still works, **when** it reports a further board, **then** nothing changes and no record is kept.
- AE10. Mixed gym on the site.
  - **Covers:** R19, R23, R29.
  - **Given** the gym of AE2 after the report, **then** its web page is indexed and shows the 2019 only, and the app shows both boards with the label on the 2017. **When** the owner promotes the 2017 and refreshes the site, **then** the page shows both.
- AE11. Undo and remove.
  - **Covers:** R24, R4.
  - **Given** a gym listing a confirmed 2019 at 40° and a reported 2017 at 25°, **when** the owner removes the 2019, **then** the gym is reported. **When** the owner then undoes the 2017, **then** the gym is not confirmed.
- AE12. A wall that tilts.
  - **Covers:** R2, R24.
  - **Given** a gym listing a 2016 at 40°, **when** the owner adds a 2016 at 25°, **then** the gym lists both.
- AE13. Adding from the map.
  - **Covers:** R15.
  - **Given** a signed-in climber who already has a Masters 2017 in the app, **when** they use "Another board here? Add it" on a gym listing only a 2019 and pick the Masters 2017 at 25°, **then** the gym lists both and the climber's own boards are unchanged.

### Scope Boundaries

- A separate LED flag or separate photos per board.
- A climber adding a second angle of a listed board type, or correcting a listed board. Both are flags.
- A user adding a gym that is not on the list.
- Kilter and Tension boards. iOS.
- Confirming a board automatically after several matching reports.

#### Deferred to Follow-Up Work

- Reporting a gym's first board without adding that board on the device. A gym with no board has no pin in the app, so it needs its own way in.
- A "complete" mark the owner can put on a gym so that climbers can add no further board to it.
- A message to the owner when a further board is reported.
- A switch that stops further boards without stopping first boards and flags.
- One flag per board, so a regular can flag two boards of one gym.
- The "add a board" action on the site's gym page.
- A display order other than the stored one (KTD2).

---

## Planning Contract

### Key Technical Decisions

- KTD1. **The boards live in one `jsonb` column on the gym's row, not in a second table.** A row check can keep `state` and the boards in step only when both sit on one row. "First report wins" stays one conditional update of one row, the read policy and the app's paging stay on one table, and the owner's scripts keep writing one row behind a compare-and-set. A second table would work with one service-role function per owner command, but its agreement with `state` would need triggers in place of a check. The list gives up two things a table has: an owner write replaces the whole list, so it rests on KTD10, and the columns lose their types, so the checks rest on KTD3.
- KTD2. **One order: layout id ascending, then angle descending, compared as numbers.** The report function and every script that builds or changes a list write it in that order. The file writer does not reorder what it is given: the row's check and the file's validation refuse an unsorted list, so two equal lists are always the same text.
- KTD3. **`state` stays a stored column, and checks keep it in agreement with the boards.** Two immutable helper functions back the row's checks. `gym_boards_are_valid` says whether a value is a valid board list: an array of objects with the keys `layout_id`, `angle`, `hold_sets`, `state` and no other, a pair `gym_setup_is_valid` accepts, a status of reported or confirmed, no repeated pair, in the order of KTD2. `gym_state_fits_boards` says whether a state agrees with a list, as R4 defines it. Both answer true or false for any input: they never return null, never raise and read no table, because a check passes on null. They are created before the table, revoked from `public`, `anon` and `authenticated`, and granted to `service_role` together with `gym_setup_is_valid`: a check runs with the writer's privileges, and the owner's scripts write as that role.
- KTD4. **A helper is replaced with the same signature and only to accept more.** Postgres re-checks a row on its next update and re-checks nothing when a function is replaced. A helper that started refusing a stored row would make that row's next write fail, which could be a climber's report. Narrowing needs a migration that fixes the rows first. A new signature would be an overload the constraint ignores.
- KTD5. **One conditional update still decides every report.** For a gym with no board it is today's update, guarded by `state = 'unconfirmed'`. For a further board it writes the list with the new entry in place, guarded by: the gym is reported or confirmed and no entry has this layout. The gym row is read `for update` first, as today, which keeps the append atomic against an owner's write. Whether a row changed is what the log records.
- KTD6. **For a further board, signed in is a lookup.** The function reads `auth.uid()` and requires a row in `auth.users` with that id that is not anonymous, not banned, not soft-deleted and has a confirmed email. That makes the rule independent of the anonymous sign-in setting, of deleted accounts and of bans. It does not replace email confirmation: with "Confirm email" off, a new account is marked confirmed when it is created, so that setting being on is a rollout precondition. A further board is never stored without its account: when the lookup fails, the answer is `sign_in_needed` and nothing is written. The first-board path keeps today's fallback of keeping the report and dropping the link.
- KTD7. **`sign_in_needed` and a further-board limit are refusals: no log row, none of the device's limit used.** They are answered where "unknown gym" is, after the general limits and the gym read. A refusal that left a row would block the same device from adding that board once it could, and counting refusals would let a signed-out caller use up the shared 200.
- KTD8. **`already_known` means the gym lists this board type, at this or another angle.** It writes a log row with `applied` false, as today, and carries the gym's list, from which the app tells the two cases apart.
- KTD9. **The log marks a further board, and the once-per-device key gains the board.** `gym_reports` gains a `further` flag, true on a row that added a board to a gym that listed one. The limits of R13 count `further` rows of the last 24 hours, voided ones included, after the all-devices lock where one call runs at a time. The flag names no one, so the count of all accounts and an undo limited to further boards keep working after an account is deleted. The unique index over live rows becomes gym, device, layout and angle; it is renamed, and the handler that matches its name as text changes with it. Because `already_known` goes by board type, an undo voids the gym's live rows of that board type at any angle.
- KTD10. **`reported_at` goes; the owner's compare-and-set is the gym's id plus `updated_at` exactly as read.** The log holds when a report was applied. The trigger changes `updated_at` on every write, so the filter fails after any change, a push included. It is an equality: `now()` is the start of a transaction, so the value is not always later than the one before. A command writes a gym once, or takes the next token from the row its write returned. The script tests' fake server is made to behave like the table for the gym suites: today it neither changes `updated_at` on a write nor refuses a filter on a column the table lacks, so a stale token would pass.
- KTD11. **A flag stores the whole list it saw, and optionally the board it is about.** `gym_flags` replaces its three `listed_*` columns with one `jsonb` snapshot and gains a nullable layout and angle for "about". The snapshot is built by the function from the gym's row, never from what the caller sends, and its check looks at its shape only, because resolving a flag updates that row later. An "about" pair is two integers checked as a board the app supports, not against the gym's list: the caller's list may be old. `flag_gym_setup` gains the two optional arguments. A flag that reports an addition starts its note with a fixed prefix, as "Board gone or gym closed." does today.
- KTD12. **Every answer given after the gym is read carries the gym's full list.** `applied`, `already_known`, `sign_in_needed` and the further-board `limit` each return `state` and `boards`. The app replaces its copy of that gym's boards with the answer. An answer without a list leaves the device's copy alone.
- KTD13. **Migration `0019_gyms.sql` is edited in place, behind a guard.** It has never been applied to the hosted project: on 2026-12-16 the REST API answered PGRST205 for `gyms`, and `main` ends at `0018`. That answer describes the API's cache, so the rollout's precondition is a catalog query: the four tables and the five function names are all absent. The file opens with a guard that raises when `gyms` exists without a `boards` column, because `create table if not exists` would keep the old shape and `create or replace` would leave the old `flag_gym_setup` beside the new one. "Safe to run twice" holds for this version of the file only.
- KTD14. **The file holds `boards` in place of four fields.** Each gym has `state` and `boards`, a list that is empty for a gym with no board. Each entry has `layoutId`, `angle`, `boardName`, `holdSets` and `state`. The site copy adds `holdSetNames` per entry and leaves out a reported board of a confirmed gym. The app copy keeps every board; it drops `boards` when empty, `holdSets` when not known and an entry's `state` unless it is reported, and keeps the gym's `state` only when it is reported, as today.
- KTD15. **Each published copy changes shape in the commit that changes its reader.** The file is converted first, while the publish script still writes both copies in the one-board shape, so that commit changes neither copy by a byte: that is the proof that the conversion lost nothing. The site copy flips with the site (U5) and the app copy with the app (U6). Every commit keeps every suite green, and the bridging code is gone by the end.
- KTD16. **`add-board` and `remove-board` replace `set`.** `set` meant "this is the gym's board" and replaced what was there. With a list, the same word would add a board without saying so. A retired command fails loudly; a command that changed meaning would not.
- KTD17. **The match rule now answers "is my board among the listed ones".** `setupsMatch` stays the one function. The climber's entry is the one of their board type at their angle, or failing that the one of their board type. No such entry means the type is not listed. An entry at another angle, or with contradicting hold sets, means the listed entry differs.
- KTD18. **The app's saved gym list gets a new version.** A saved copy in the one-board shape passes today's shape check, so the saved version number goes up and an older copy is dropped, not shown.
- KTD19. **The migration header's safety argument is rewritten, not patched.** Its point 2 says a report can never change a gym that has a setup, and its point 4 puts the worst case at 200 unconfirmed gyms a day. The new text states what a signed-in caller can add, and the new worst case: 20 further boards a day, each one of ten board and angle pairs with no text and no link, shown at once in the app on gyms the owner confirmed and never on such a gym's web page before the owner confirms it.

### High-Level Technical Design

The shape of a board entry in the database and in the gym file:

```text
gyms.boards   [ { "layout_id": 4, "angle": 25, "hold_sets": [11, 12], "state": "reported" },
                { "layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed" } ]

gyms.json     "state": "confirmed",
              "boards": [ { "layoutId": 4, "angle": 25, "boardName": "MoonBoard Masters 2017", "holdSets": [11, 12], "state": "reported" },
                          { "layoutId": 5, "angle": 40, "boardName": "MoonBoard Masters 2019", "holdSets": null, "state": "confirmed" } ]
```

What `report_gym_setup` decides once the arguments are valid, intake is open, the device has not sent this board for this gym, and the device and all-devices limits have room:

```mermaid
flowchart TB
  G{Gym exists and is not closed?} -->|no| UG[unknown_gym: nothing written]
  G -->|yes| N{Does it list any board?}
  N -->|no| A1[applied: gym becomes reported with this board, log row applied]
  N -->|yes| T{Is this board type listed, at any angle?}
  T -->|yes| AK[already_known: nothing changes, log row not applied]
  T -->|no| S{Account exists, not anonymous, not banned, email confirmed?}
  S -->|no| SI[sign_in_needed: nothing written]
  S -->|yes| Q{This account added none in 24 hours, all accounts fewer than 20?}
  Q -->|no| LI[limit: nothing written]
  Q -->|yes| A2[applied: board added as reported, gym state kept, log row applied and marked further]
```

What the gym step of the add-board flow shows and sends, judged by the device's copy of the gym:

| The chosen gym | Signed in | The step shows | "Add board" sends |
| --- | --- | --- | --- |
| lists no board | either | "No board is listed for this gym yet", as today | a report |
| lists this type at this angle, hold sets agree or are not known | either | the listed boards | nothing |
| lists this type at this angle with other hold sets | either | the listed boards, a checkbox "the listed hold sets are wrong" | a flag about that board, when ticked |
| lists this type at another angle | either | the listed boards, two choices with neither chosen: "the listed angle is wrong", "this gym has it at both angles" | a flag about that board, when one is chosen; the second is marked as an addition |
| lists boards, none of this type | yes | the listed boards, "Your board will be added" | a report |
| lists boards, none of this type | no | the listed boards, "Sign in to add yours" with a sign-in action, a checkbox "this gym also has this board" | a flag marked as an addition, when ticked |

A report and a flag are sent after the board is added on the device and apart from it, as today. Their results show as the short messages the app already uses for them, also after the flow has closed.

### Risks and Dependencies

| Risk | Mitigation |
| --- | --- |
| The migration is applied to a database that already ran the old `0019`. | KTD13: the in-file guard, the catalog precondition and the post-apply check of "Rollout Notes". Presence is a stop. |
| An account costs one email address, so sign-in is a low bar for junk further boards. | R13: one a day per account and 20 a day for all. The pause switch. Bulk undo limited to further boards (R25). A further board never changes a listed one, carries its label, is one of ten fixed pairs and stays off a confirmed gym's web page (R29). |
| "Confirm email" is switched off later for another feature. | KTD6 names what the lookup does not cover. The setting is a rollout precondition, and `docs/gym-directory.md` says that turning it off removes the bar for further boards. |
| Deleting an account takes its id off its reports, so undo by account finds nothing. | Undo by time limited to further boards does not need the account (KTD9). The runbook says so. |
| A helper refuses a row that is already stored. | KTD4. U1 proves the helpers on junk input, and the post-apply check validates every seeded row. |
| The compare-and-set passes in the fake and fails on Postgres. | KTD10: the fake is made to behave like the table, U1 proves the text round trip of `updated_at`, and the rollout reads one gym back with the exact filter. |
| Another session has uncommitted edits to `site/components/gym-parts.tsx`, `site/components/gym-gallery.tsx`, `site/components/gym-directions.tsx`, `site/lib/gym-pages.test.tsx`, `site/lib/gym-photos.ts`, `docs/gym-directory.md` and `docs/content-site.md` in the worktree of `feat/gym-setup-reports`. | Cut the branch from the committed head. Before U5, and before the first edit to `docs/gym-directory.md`, check that this work is committed and rebase onto it. |

### Sequencing

U1 stands alone. U2 converts the file, the scripts' library and the sync script together and leaves both copies byte for byte as they are. U3 needs U2. U4 needs U2 and U3. U5 needs U2 and flips the site copy and the site. U6 needs U5, because both change the publish script; it flips the app copy and makes every app file read a gym through its boards. U7 needs U1 and U6. U8 needs U7. U9 is last. Every unit leaves every suite green.

### Open Questions

All deferred to implementation; none blocks the start.

- How several boards are laid out in a site list row, an app map card and a gym picker row. Keep each surface's current style and give each board its own line.
- Whether the gym sheet's add action and the flag sheet share one board-and-angle picker component or two copies of the same tiles.
- The wording of the new messages: sign in to add yours, not added today, this account cannot add boards.
- Whether the two helpers of KTD3 are written with guarded casts or with an exception block, as long as no input makes them raise.

---

## Implementation Units

### U1. The database holds a list of boards

- **Goal:** `gyms` holds a checked list of boards, a report can add a further board for a signed-in caller within the limits, and a flag records the whole list.
- **Requirements:** R1 to R4, R6 to R13, R16, R17. KTD1 to KTD13, KTD19. AE1 to AE5, AE7 to AE9.
- **Dependencies:** none.
- **Files:** `supabase/migrations/0019_gyms.sql`, `supabase/migrations/tests/0019_gyms_rls.sql`, `supabase/migrations/tests/stub_supabase.sql`, `supabase/migrations/tests/run_rls_test.sh`, `docs/gym-directory.md` ("The record", "The database").
- **Approach:** The file opens with the guard of KTD13. `gyms` loses `layout_id`, `angle`, `hold_sets` and `reported_at` and gains `boards`, never null, empty by default; the three state checks become the two of KTD3. `gym_reports` gains `further`; its unique index and one new index follow KTD9. `gym_flags` follows KTD11. `report_gym_setup` keeps its signature, its order of checks, its two locks and its isolation check, and gains the decision of the flowchart. `flag_gym_setup` gains the two "about" arguments; a gym with an empty list answers `no_setup`. `gym_setup_is_valid` keeps its form, which `scripts/tests/test_gym_lib.py` reads with a pattern. The `auth.users` stub in `stub_supabase.sql` gains the four columns KTD6 reads, in a way that leaves the other migrations' cases as they are. The runner gains a second 0019 chain for the guard: it loads a `gyms` table in the old shape first and expects the migration to stop. The header follows KTD19. The file is reviewed whole, not as a diff.
- **Execution note:** Write the failing cases in the test file first, one group at a time: the helpers, the row checks, the report decisions, the limits, the races, the flag, the privileges.
- **Patterns to follow:** `docs/solutions/architecture-patterns/anonymous-writes-through-security-definer-functions.md`; the existing cases in `supabase/migrations/tests/0019_gyms_rls.sql` (`set local role`, the `auth.uid()` stub, races over two connections).
- **Test scenarios:**
  - Helpers answer false, never null and never an error, for: JSON `null`, an object or a string in place of the list; an entry that is not an object; a layout or angle that is text, a fraction, null or a number past the integer range; hold sets that are an object, hold a string, are nested, unsorted or repeated; an unknown or missing key; a status other than reported or confirmed. An empty list is valid.
  - Row checks, as the service role: a repeated pair, an unsorted list or a Mini at 25° is refused. So is `confirmed` with no confirmed board, `reported` with a confirmed board, `unconfirmed` or `closed` with a board, and a null list. A valid two-board gym is written.
  - Covers AE1. Signed out, a gym with no board: `applied`, the gym is reported with one reported board, the log row is applied, not further, with no account.
  - Covers AE3. Signed out, a gym listing a 2019 at 40°, a report of a 2017 at 25°: `sign_in_needed` with the gym's list, the gym unchanged, no log row, the device's daily count unchanged.
  - Covers AE2. Signed in, the same call: `applied`; both boards listed in order; the earlier entry and the state exactly as before; `updated_at` moved; the log row applied, further, with the account.
  - Covers AE4. Signed in, a 2019 at 40° for a gym listing a 2019 at 25°: `already_known`, the gym unchanged, a log row not applied.
  - Covers AE5. A listed pair with other hold sets, signed in or not: `already_known`, the listed hold sets unchanged.
  - Covers AE7. One device: a board of a second type at the same gym is added; the same board again is `already_sent`; after its row is voided the same board is accepted again.
  - Covers AE8. An account's second further board in 24 hours, from another device, is `limit` with the gym's list and no row. The 21st further board of all accounts is `limit`. A voided further row still counts. A first board by a signed-in caller does not count as further.
  - Covers AE9. A caller whose id is not in `auth.users`, an anonymous account, a banned account, a soft-deleted account and an account without a confirmed email each get `sign_in_needed` for a further board, with nothing written. The same deleted caller's first board of an empty gym is kept without the account, as today.
  - Races, two connections: two signed-in callers add different types to one gym: both `applied`, and the list holds both in order. Two add the same type: one `applied`, one `already_known`. One account's two devices at once: one `applied`, one `limit`. Two first reports of an empty gym: one `applied`, one `already_known`.
  - Races against the owner: the owner adds the same board type or closes the gym while an append waits: the append then answers `already_known` or `unknown_gym`, and the owner's write stands.
  - The order of the checks holds: invalid, then paused, then already sent, then the device and all-devices limits, then the gym. A closed or unknown gym answers `unknown_gym` and writes nothing.
  - Flag: the snapshot holds every listed board in order and is the list at commit when the owner changes it in flight; an "about" pair is stored; an "about" pair the app does not support, or half a pair, is `invalid`; a gym with no board is `no_setup`; no flag changes a gym.
  - Privileges: `anon` and `authenticated` read `boards` on gyms that are not closed and cannot update it. `public`, `anon` and `authenticated` cannot execute the two helpers of KTD3; `service_role` can. Each of the five functions (`report_gym_setup`, `flag_gym_setup`, `gym_setup_is_valid` and the two helpers) has exactly one signature.
  - The compare-and-set text: `updated_at` read as text and sent back as a filter matches one row, matches none after a report on that gym, and still matches one under another session time zone.
  - The guard: with a `gyms` table that has no `boards` column in place, the migration stops and `gym_reports`, `gym_flags` and `gym_report_settings` do not exist afterwards.
- **Verification:** `supabase/migrations/tests/run_rls_test.sh` passes, and the 0019 case fails when any one of the new checks is taken out of the migration.

### U2. The gym file and the sync script hold the list

- **Goal:** `gym-data/gyms.json` holds `boards`, the scripts' library validates it, push and pull carry it, and neither published copy changes yet.
- **Requirements:** R1 to R4, R30, R31, R34. KTD2, KTD14, KTD15.
- **Dependencies:** none.
- **Files:** `scripts/gym_lib.py`, `scripts/gym_cli.py`, `scripts/publish_gym_data.py`, `scripts/import_gyms.py`, `scripts/sync_gyms.py`, `gym-data/gyms.json`, `gym-data/README.md`, `docs/gym-directory.md` ("The record", "Data flow", "Who is master of what"), `scripts/tests/test_gym_lib.py`, `scripts/tests/test_publish_gym_data.py`, `scripts/tests/test_sync_gyms.py`.
- **Approach:** `GYM_KEYS` ends with `state`, `boards`. Validation checks each entry as it checks a gym's board today and adds the list rules of KTD3 and the state rule of R4. The file is rewritten once by a throwaway conversion that turns each gym's four fields into a list of none or one. The publish script reads the new file and, for now, writes both copies in the one-board shape from each gym's only board. In the sync script the table-owned fields become `state` and `boards`: a push inserts a new gym with the file's boards, and a pull writes them back with each entry's `boardName` derived. A pull keeps filtering each entry's hold sets to the ones the board has, and stops, writing nothing, on a row with a board the app cannot show, as it does today for one board.
- **Patterns to follow:** `is_hold_set_list` and `_board_errors` in `scripts/gym_lib.py`: a shape check, then membership, one sentence per error.
- **Test scenarios:**
  - A gym with two valid boards in order is valid; the writer keeps the key order of the gym and of each entry.
  - Each list rule has a failing case: a repeated pair, unsorted, an entry with an unknown or missing key, a `boardName` that is not that layout's, hold sets that are not the board's, a status of `unconfirmed`.
  - Each state rule has a failing case: confirmed with only reported boards, reported with a confirmed board, unconfirmed or closed with a board, `boards` null or missing.
  - The committed copies equal a fresh build.
  - A push inserts a new gym with its boards and never names `state` or `boards` for a gym the table has. A gym whose boards differ between file and table is listed as "not pushed, use gym_admin.py".
  - A pull writes a two-board gym into the file with names derived and order kept; a pull of an unchanged table changes nothing.
  - A pull drops a hold-set id the board does not have and keeps the rest. A pull stops on an unknown layout, an angle the board lacks, or a list the validation refuses.
  - A dry-run push of the committed list lists every gym as an insert.
- **Verification:** the script suite passes. `site/lib/gyms.generated.json` and `web/public/gyms.json` are unchanged by this commit. The new file projected back to its old keys equals the file of the base commit byte for byte, checked once and not kept: 680 gyms, 575 not confirmed, 105 confirmed.

### U3. The script tests' fake server behaves like the table

- **Goal:** A stale compare-and-set fails in the gym script tests as it would on Postgres.
- **Requirements:** KTD10.
- **Dependencies:** U2.
- **Files:** `scripts/tests/catalog_fakes.py`, `scripts/tests/test_sync_gyms.py`, `scripts/tests/test_gym_admin.py`, `scripts/tests/test_confirm_gyms.py`.
- **Approach:** `ClampingServer` gains two behaviours a suite switches on per table: a write changes the row's `updated_at`, and a filter on a column the table lacks is an error. The gym suites switch both on for `gyms`. The catalog and beta-video suites that share the fake are left as they are. A gym test that fakes a change made by someone else moves `updated_at` itself.
- **Test scenarios:**
  - With the behaviours on, a write changes the row's `updated_at`, and a second write with the first token changes nothing.
  - With the behaviours on, a filter on `reported_at` is an error.
  - A suite that did not switch them on behaves as before.
- **Verification:** the whole script suite passes, the suites that share the fake included.

### U4. The owner's commands work on one board

- **Goal:** The owner can add, confirm, remove, promote and undo one board of a gym, and undo in bulk by time, device or account, for further boards only when wanted.
- **Requirements:** R24 to R28. KTD9, KTD10, KTD16. AE6, AE11, AE12.
- **Dependencies:** U2, U3.
- **Files:** `scripts/gym_admin.py`, `scripts/confirm_gyms.py`, `scripts/tests/test_gym_admin.py`, `scripts/tests/test_confirm_gyms.py`, `docs/gym-directory.md` ("Change a gym's state or setup", "Emergency: junk reports").
- **Approach:**
  - `add-board GYM --board B --angle A [--hold-sets IDS]` adds a confirmed board, or confirms the listed entry with that board and angle. Hold sets left out are kept for a listed entry and not known for a new one. It is refused for a closed gym.
  - `remove-board GYM --board B --angle A` takes one board off, whatever its status, and leaves the log alone.
  - `promote GYM` and `undo GYM` take `--board B --angle A`, which may be left out when the gym has exactly one reported board. `undo` removes a reported board; a confirmed board is refused.
  - An undo voids every live log row of that gym with the undone board's layout id, at any angle and applied or not, and keeps today's second read that voids rows logged meanwhile. Rows of the gym's other board types stay live.
  - Bulk `undo` gains `--user ID` and `--further` and works per board whatever the gym's state: a board is undone when it is still reported and the matching report is the newest applied, live one for that gym and board. It keeps today's path that finishes a half-done undo, per board.
  - `close` empties the list; `reopen` is as today. `set` prints the replacement commands and exits with an error.
  - Every write sends the whole new list, sorted, with the state it implies, behind the filter of KTD10. A command that changes several boards of one gym does it in one write.
  - `flags` and `reports` print what R26 asks; a flag whose note starts with the addition prefix is listed under its own heading. `confirm_gyms.py` does what `add-board` does for each row marked yes, one write per gym; two rows for one gym with the same board and angle are an error.
  - The runbook says how to change a board's type or angle: `add-board` the right one, then `remove-board` the wrong one, so the gym is never without a board in between.
- **Patterns to follow:** dry run unless `--apply`, the banner, the "changed while this ran" answer and the `NEXT` hint of the existing commands; `undo_gyms` and `void_stragglers` for the voiding.
- **Test scenarios:**
  - `add-board` on a gym with no board: confirmed with one confirmed board. On a gym with another board: two boards in order. On a listed reported entry: confirmed, hold sets kept. With `--hold-sets`: replaced. On a closed gym: refused, nothing written.
  - Covers AE12. `add-board` of a 2016 at 25° on a gym listing a 2016 at 40°: two entries, 40° first.
  - Changing an angle with `add-board` then `remove-board`: the gym is confirmed after each of the two writes.
  - Covers AE11. `remove-board` of the only confirmed board of a mixed gym leaves it reported. `undo` of the last board leaves the gym not confirmed with an empty list.
  - Covers AE6. After an undo, a device whose report of the same type at another angle was answered `already_known` has no live row for that gym and type. A live row of another board type of that gym stays live.
  - `promote` and `undo` with a board named change that board only. With one reported board and no board named they take it. With two reported boards and no board named they are refused and name both.
  - Bulk `undo --further --since` takes a reported further board on a confirmed gym and leaves the gym confirmed. `--user` takes only boards whose newest applied report is that account's and leaves a board promoted since. The options combine.
  - A half-done undo, where the board is gone and its log rows are live, is finished.
  - A gym changed between the read and the write is not written and is named. Two changes to one gym in one command land in one write.
  - No update ever sends a file-owned field. `set` writes nothing and exits non-zero.
  - The flag list prints an addition under its own heading and a correction under the other.
  - The confirm sheet: two rows for one gym with different boards add both in one write; a repeated pair, an unknown gym or a closed gym marked yes stops the load.
- **Verification:** `test_gym_admin.py` and `test_confirm_gyms.py` pass, and the runbook's command list matches the tool's help text.

### U5. The site shows every board it holds

- **Goal:** The site copy holds `boards`, without a reported board of a confirmed gym, and gym pages, lists and map pins read it.
- **Requirements:** R19, R20, R23, R29, R30. KTD14, KTD15. AE10.
- **Dependencies:** U2. Starts after the other session's site edits are committed (Risks).
- **Files:** `scripts/publish_gym_data.py`, `scripts/tests/test_publish_gym_data.py`, `site/lib/gyms.generated.json`, `site/lib/gyms.ts`, `site/lib/gym-indexing.ts`, `site/app/gyms/[country]/[city]/[gym]/page.tsx`, `site/app/gyms/[country]/[city]/page.tsx`, `site/app/gyms/[country]/page.tsx`, `site/app/gyms/page.tsx`, `site/components/gym-parts.tsx`, `site/lib/gyms.test.ts`, `site/lib/gym-indexing.test.ts`, `site/lib/gym-pages.test.tsx`, `docs/gym-directory.md` ("Indexing and the two switches", "The pages").
- **Approach:** The publish script writes the site copy with `boards` and `holdSetNames` per entry, and for a confirmed gym it writes the confirmed boards only. The `Gym` type holds `boards`; the hold-set line and the board link take a board. The gym page renders one board box per entry and the LED line and "Tell us" once. The label sits on each board of a reported gym. The meta description joins the boards the page shows. `boardKnown`, the counts and the indexing rule keep reading `state`.
- **Test scenarios:**
  - The site copy carries `holdSetNames` on each entry, null when the hold sets are not known, and every gym, closed ones included.
  - Covers AE10. A confirmed gym with a confirmed and a reported board: the site copy holds the confirmed board only; the page shows one box with no label and one link, names one board in its description, and is indexed and in the sitemap. With both boards confirmed the page shows two boxes and two links with the right board and angle.
  - A reported gym with two reported boards: two boxes, two labels, not indexed, not in the sitemap.
  - A one-board gym renders as it does today.
  - A list row and a map card name both boards of a gym with two confirmed boards; the pin is filled; the "board known" count counts the gym once.
  - Unconfirmed and closed gyms render as today.
- **Verification:** the script suite passes, and `npm run test` and `npm run build` pass in `site/`.

### U6. The app reads a gym through its boards

- **Goal:** The app copy holds `boards`, and every app file that reads a gym holds and shows several boards.
- **Requirements:** R20 to R22, R30. KTD12, KTD14, KTD15, KTD17, KTD18.
- **Dependencies:** U2, U5 (both change the publish script).
- **Files:** `scripts/publish_gym_data.py`, `scripts/tests/test_publish_gym_data.py`, `web/public/gyms.json`, `web/src/gyms/gymsStore.ts`, `web/src/gyms/gymSearch.ts`, `web/src/gyms/FindGym.tsx`, `web/src/gyms/GymMap.tsx`, `web/src/gyms/GymSheet.tsx`, `web/src/gyms/gymLinks.ts`, `web/src/gyms/gymReports.ts`, `web/src/gyms/GymFlagSheet.tsx`, `web/src/boards/GymPicker.tsx`, `web/src/boards/AddBoardSetup.tsx`, and their tests `gymsStore.test.ts`, `gymSearch.test.ts`, `FindGym.test.tsx`, `GymSheet.test.tsx`, `GymPicker.test.tsx`, `gymData.test.ts`, `gymReports.test.ts`, `GymFlagSheet.test.tsx`, `AddBoardSetup.test.tsx`, `web/src/router.test.tsx`; `docs/gym-directory.md` ("The app: Find a gym").
- **Approach:** The publish script writes the app copy as KTD14 says, and the bridging code of U2 goes. `Gym` holds an optional `boards` list; an entry has a layout, an angle, a name, optional hold sets and an optional reported mark. The live read asks for `state` and `boards`; an entry the registry does not know is dropped and the gym keeps the rest. `setGymSetup` becomes "set this gym's boards" and replaces the list with the server's. The helpers that asked "has a setup" ask "has any board". The reporting files and the add flow change only as far as the new `Gym` needs: the match rule of KTD17, the answer's `boards` handed to the store, the flag sheet reading the gym's boards, and fixtures in the new shape and saved version. Their new behaviour is U7.
- **Patterns to follow:** `docs/solutions/architecture-patterns/notify-when-getsnapshot-mutates-the-store.md`, already applied in `gymsStore.ts`.
- **Test scenarios:**
  - The app copy drops closed gyms, an empty `boards` and unknown hold sets. A confirmed gym's reported board is in it with its reported mark; its confirmed board carries none.
  - A live row with two boards maps to the same gym as the static file gives.
  - A row whose list holds one unknown layout keeps the known board; a row with only unknown boards is a gym with no board.
  - A saved copy of the old version is dropped and the static file is used.
  - A filter on Masters 2017 shows a gym that has it as its second board. A gym with one board type at two angles counts once under that type.
  - The card of a gym shown under a filter names all its boards.
  - The sheet shows two boards, "Open this board" on each opens that board at that angle, the reported label sits on the reported one, and the LED badge and "Something not right? Tell us" appear once.
  - Setting a gym's boards notifies a mounted subscriber once and survives the next live read that still lacks the new board.
  - The match rule: the type at the same angle matches; the type at another angle or with contradicting hold sets differs; a gym listing the type at both angles matches either; no entry of the type is "not listed".
  - The add flow and the flag sheet behave for a one-board gym as they do today.
  - The published file's boards all exist in the app's registry.
- **Verification:** the script suite passes, `npm run test -- src/gyms src/boards src/router.test.tsx` passes, and `npm run build` type-checks in `web/`.

### U7. Reporting a further board and flagging one board in the add flow and the flag sheet

- **Goal:** The add flow and the flag sheet follow the table in the High-Level Technical Design.
- **Requirements:** R6, R7, R9 to R11, R14, R16, R18. KTD11, KTD12.
- **Dependencies:** U1, U6.
- **Files:** `web/src/gyms/gymReports.ts`, `web/src/boards/AddBoardSetup.tsx`, `web/src/gyms/GymFlagSheet.tsx`, and their tests `gymReports.test.ts`, `AddBoardSetup.test.tsx`, `GymFlagSheet.test.tsx`, `web/src/router.test.tsx`; `docs/gym-directory.md` ("Reporting and flagging from the app").
- **Approach:**
  - The report outcome gains "sign in needed" and the further-board limit, and every outcome that carries a list updates the store.
  - The gym step reads the sign-in status from `useAuth()`; signed in is any status but signed out. While the session is still being restored, the step waits for the status before it shows either row, and a press in that moment waits for it before deciding what to send.
  - The sign-in action opens `SignInDialog` over the step, which stays mounted with its draft, and the step moves to the signed-in row when the session lands.
  - When the server answers `sign_in_needed` to a climber the app holds as signed in, the message says this account cannot add boards and offers no sign-in action, which the dialog would close at once.
  - Results show as the short messages `showReportMessage` already gives, sent apart from the flow and also after it has closed.
  - The two "also has" forms of R18 send a flag whose note starts with the addition prefix of KTD11. A flag about a listed entry carries that entry as "about".
  - The flag sheet asks for the reason first. After "the board or the angle is wrong" it asks "Which board?" when the gym lists more than one. After "the board is gone or the gym is closed" it asks the same with "the whole gym" as one more choice. Other reasons send no "about".
- **Patterns to follow:** the picture tiles and angle toggles of `web/src/gyms/GymFlagSheet.tsx`, with the same roles and labels for the new choices.
- **Test scenarios:**
  - One test per row of the add-flow table: what the step shows and which call leaves, with which arguments.
  - Signing in inside the step keeps the angle, the hold sets and the chosen gym, and "Add board" then sends the report.
  - A press while the session is being restored sends the report once the status is signed in, and nothing once it is signed out.
  - Signed in, the server answers `sign_in_needed`: the account message shows, no sign-in action shows, and the store takes the answer's list.
  - Signed in with an old list: `already_known` and `limit` each end without an error and update the store.
  - `applied` for a further board shows the thanks message with "See it", and the gym then has both boards in the store.
  - An answer without a list leaves the gym's boards in the store as they were.
  - "This gym has it at both angles" sends a flag about the listed entry with the addition prefix; "the listed angle is wrong" sends one without it.
  - A flag answered `no_setup` is followed by a report of the same setup, as today.
  - The flag sheet on a one-board gym is as today. On a two-board gym "the board or the angle is wrong" asks which board and the call carries that pair as "about"; "the whole gym" sends no "about"; "other" asks nothing more.
  - Adding the board finishes when the report never answers, and when sending is off nothing leaves.
  - The answer parser reads the answers the 0019 SQL test asserts for `applied`, `already_known`, `sign_in_needed` and `limit`, copied as they are.
- **Verification:** the listed tests pass. Browser checks run on a local build with the developer flag on and the database's REST calls intercepted by the browser test tool: the `gyms` read answers from a fixture and the two functions answer each result of the table. The first call through the hosted API is the smoke tests of "Rollout Notes".

### U8. "Another board here? Add it" on the gym sheet

- **Goal:** A signed-in climber adds a board of an unlisted type to a gym from its sheet, without adding a board on the device.
- **Requirements:** R13, R15. AE13.
- **Dependencies:** U7.
- **Files:** `web/src/gyms/GymSheet.tsx`, `web/src/gyms/GymAddBoardSheet.tsx` (new), `web/src/gyms/GymAddBoardSheet.test.tsx` (new), `web/src/gyms/GymSheet.test.tsx`, `docs/gym-directory.md` ("The app: Find a gym").
- **Approach:** The action shows on the sheet of a gym that lists a board and lacks at least one board type. Signed out, it opens `SignInDialog` first and goes on when the session lands. The new sheet shows the board types the gym does not list and, for the one picked, its angles. It sends the report with hold sets not known and waits for the answer, as the flag sheet does: added, already listed, not added today, this account cannot add boards, or not sent. It takes one history entry while open. Nothing in `boardStore` changes.
- **Patterns to follow:** `web/src/gyms/GymFlagSheet.tsx`: the picture tiles, the angle toggles with their roles and labels, the "Sending" state, `useHistoryBackClose`. `web/src/lists/useAddToList.tsx`: sign in and then go on, also when a new account's profile dialog opens at the same moment.
- **Test scenarios:**
  - Covers AE13. Signed in, a gym listing a 2019: the sheet offers every type but the 2019; picking Masters 2017 at 25° sends one report with those arguments and null hold sets; on `applied` the gym sheet shows both boards and the device's boards are unchanged.
  - Signed out: the action opens sign-in; after it the picker opens; dismissing sign-in sends nothing.
  - A Mini offers 40° only.
  - `limit` shows "not added today"; `already_known` and `sign_in_needed` each show their line and update the gym from the answer; no answer shows "not sent" and leaves the sheet open.
  - The action is absent on a gym with no board and on a gym with every board type listed.
  - Back closes the picker and leaves the gym sheet open.
- **Verification:** the listed tests pass, and the browser check of U7 covers this sheet: with the functions' answers intercepted, the action adds a board and the map shows it without a reload.

### U9. Blocschokolade, the privacy page and the docs

- **Goal:** The acceptance gym lists its two boards and the wording matches the behaviour.
- **Requirements:** R32 to R34.
- **Dependencies:** U2 to U8.
- **Files:** `gym-data/gyms.json`, `site/lib/gyms.generated.json`, `web/public/gyms.json`, `site/lib/gym-photos.ts`, `site/app/privacy/page.tsx`, `docs/gym-directory.md`, `gym-data/README.md`.
- **Approach:** `gym-0334` becomes confirmed with a Masters 2017 at 25° and a Masters 2019 at 40°, both confirmed, hold sets not known, edited in the file because the table does not exist yet, as the earlier board commits did. The copies are published. The photo's description may name the two boards. The privacy page gains the sentences of R33. `docs/gym-directory.md` gains the rollout steps of "Rollout Notes" and one sentence in "Emergency: junk reports": a board reported for a confirmed gym is left out of the site. The file is read once from top to bottom for any sentence that still says "the gym's board".
- **Test scenarios:**
  - Test expectation: none beyond the suites. The committed copies must equal a fresh build, which `test_publish_gym_data.py` already checks.
- **Verification:** the local page `/gyms/germany/trier/blocschokolade-bouldern-backen` shows both boards with a link each. The file holds 574 gyms not confirmed and 106 confirmed. A search of `docs/gym-directory.md` for `layoutId`, `layout_id` and `reported_at` finds only the entry shape.

---

## Rollout Notes

These join "Rollout" and "The signed-out smoke test" in `docs/gym-directory.md` (U9). The owner runs them.

- **Before applying the migration.** A catalog query in the SQL Editor shows that `gyms`, `gym_reports`, `gym_flags` and `gym_report_settings` do not exist, that no function is named `report_gym_setup`, `flag_gym_setup`, `gym_setup_is_valid`, `gym_boards_are_valid` or `gym_state_fits_boards`, and that `auth.users` has the four columns KTD6 reads. Any of the tables or functions present, or a column missing, is a stop. Note the hosted Postgres major version; the test runner uses 16.
- **Sign-in settings.** "Confirm email" is on in the hosted project. Off is a stop: the bar for further boards rests on it (KTD6). Anonymous sign-ins are expected to be off; the function refuses such accounts either way.
- **Which file.** The migration is applied from this branch or a later one, never from `feat/gym-setup-reports`.
- **After applying it.** `gyms` has `boards` and none of the four old columns. Each of the five functions has one signature. The checks, the trigger, the renamed index and the grants are as the file says.
- **After the seed.** Every row passes its checks. Reading one gym back with the `id` and `updated_at` filter, exactly as the scripts send it, returns one row.
- **Smoke test, with the public key.** As today, plus one stated exception to "never send a valid board with a real gym id": a board type the gym does not list, sent for a gym that lists a board, answers `sign_in_needed`, and the report list shows nothing written. If it answers `applied`, undo it and stop.
- **Smoke test, signed in.** From the owner's own account on a preview build of this branch with the developer flag on, one further board on one gym answers `applied`; the owner then undoes it.

---

## Verification Contract

| Gate | Command | Applies to |
| --- | --- | --- |
| Migration and privileges | `supabase/migrations/tests/run_rls_test.sh` (Docker; each container is removed with its volume) | U1 |
| Scripts, list valid, copies fresh | `python3 scripts/publish_gym_data.py`, then `python3 -m unittest discover -s scripts/tests -p 'test_*.py'` | U2 to U6, U9 |
| Site | `npm run test` and `npm run build` in `site/` | U5, U9 |
| App tests | `npm run test -- src/gyms src/boards src/router.test.tsx` in `web/`, with Node 22 first on the path and `web/.env` copied from the main checkout | U6, U7, U8 |
| App types and lint | `npm run build` (`tsc -b`) and `npx oxlint` in `web/`. Never Prettier in `web/` or `site/`. | U6, U7, U8 |
| App in a browser | A local build with the developer flag on, the database's REST calls intercepted by the browser test tool | U7, U8 |
| Review | `/ce-code-review`, mandatory for this tier | all |

---

## Definition of Done

- Every gate of the Verification Contract passes on the branch head, and passed at each unit's commit.
- AE1 to AE13 each have a passing test that names them.
- No file under `scripts/`, `site/`, `web/src/` or `supabase/` reads `layoutId`, `layout_id`, `angle` or `holdSets` from a gym rather than from a board entry, and `reported_at` appears nowhere.
- `gym-data/gyms.json` holds 680 gyms; the 105 that listed a board list the same one; `gym-0334` lists two.
- The publish script holds no code that writes a one-board copy.
- `docs/gym-directory.md`, `gym-data/README.md` and the privacy page match the behaviour, the rollout steps of "Rollout Notes" included.
- The throwaway conversion script and any abandoned attempt are not in the diff.
- The draft PR is open against `feat/gym-setup-reports` with the test plan and the rollout preconditions in its body.
- Nothing has been applied to the hosted database, deployed or merged.

---

## Sources

- `docs/plans/2026-12-14-002-feat-gym-setup-reports-plan.md`: the requirements and decisions this plan builds on and, where named in the Goal Capsule, replaces; its browser check with intercepted REST calls.
- `docs/gym-directory.md`: the subsystem as it stands, with the runbook, the smoke test and the rollout.
- `supabase/migrations/0019_gyms.sql`: the header's seven safety points, the order of checks, the two locks, the account fallback that KTD6 narrows.
- `supabase/migrations/tests/run_rls_test.sh` and `supabase/migrations/tests/stub_supabase.sql`: a bare Postgres container with stubs, no REST or sign-in service.
- `docs/solutions/architecture-patterns/anonymous-writes-through-security-definer-functions.md` and `docs/solutions/developer-experience/testing-supabase-rls-rpc-migrations-locally.md`: how the functions are built and tested.
- `scripts/gym_admin.py` (`as_read`, `update_gym`, `undo_gyms`, `void_stragglers`) and `scripts/tests/catalog_fakes.py` (`ClampingServer`): the compare-and-set, the voiding and the fake that KTD10 changes.
- `web/src/gyms/gymReports.ts` (`setupsMatch`, `reportGymSetup`, `showReportMessage`), `web/src/boards/AddBoardSetup.tsx` (`commit`) and `web/src/boards/AddBoardPick.tsx`: what the add flow sends today, where its results show, and why a board already on the device needs the action of R15.
- `web/src/auth/SignInDialog.tsx` and `web/src/lists/useAddToList.tsx`: the one sign-in surface, which closes when the session lands, and the existing "sign in, then go on" pattern.
