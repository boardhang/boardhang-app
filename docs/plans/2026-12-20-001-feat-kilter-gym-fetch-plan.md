---
title: Kilter gym fetch script - Plan
type: feat
date: 2026-12-20
artifact_contract: ce-unified-plan/v1
artifact_readiness: implementation-ready
product_contract_source: ce-plan-bootstrap
execution: code
---

# Kilter gym fetch script - Plan

## Goal Capsule

- **Objective:** a hand-run Node script that logs in to the Kilter app with a dedicated account, downloads every Kilter gym with its walls, checks the result, and writes one raw JSON file that a later plan imports into the `gyms` table.
- **Authority:** this plan, then `AGENTS.md` and `CLAUDE.md`. The owner's decisions from the 2026-12-20 grilling session (recorded under Key Technical Decisions) are settled. Do not reopen them.
- **Stop conditions:** stop and ask if Kilter's login or sync no longer matches the recipe in Sources (a different auth flow, a missing `gyms`/`walls` table, or an empty sync), or if the first live run fails a built-in check for a reason other than a bug in this script.
- **Execution profile:** Standard tier: plan, work, review, PR. Not safety-critical: the script touches no database, no BLE and no board geometry.
- **Tail:** the PR is the unit of work. The owner runs the live verification, since it needs their dedicated account's credentials.

---

## Product Contract

### Summary

Add `scripts/kilter-gyms/`, a small Node package whose one command fetches the Kilter app's full gym list (gyms plus walls) and writes it as a raw JSON file outside git. The script refuses to write anything when the result looks broken, and it prints a short summary after a good run.

### Problem Frame

The gym directory lists only MoonBoard gyms. Adding Kilter needs a complete, current list of Kilter gyms. Kilter left Aurora in March 2026, and its old public pin list (`kilterboardapp.com/pins?gyms=1`) is gone. The gym list now comes only from the Kilter app's sync backend, behind a login. A research pass on 2026-12-20 matched 120 of our 677 open gyms to Kilter-app gyms using a third-party copy of that list. The owner wants a fetch of our own, from a dedicated account.

### Requirements

**Fetching**

- R1. One command logs in with `KILTER_USERNAME` / `KILTER_PASSWORD` and downloads every gym and wall the Kilter app syncs.
- R2. When either variable is missing, the script exits non-zero with a message naming the variable, before any network call.
- R3. The password and the access token never appear in output, in error messages or in any file.
- R4. The sync's local database lives in a fresh owner-only temporary directory, which is deleted after every run: success, failed check, error, or Ctrl-C.
- R10. A refused login stops the run after one attempt, before any sync starts. A wrong password must not turn into repeated login attempts.

**Output**

- R5. The output is one JSON file of raw Kilter data: each gym as the server's own JSON record (every key the server sends, under the server's own names), its walls nested inside the same way, and `gym_uuid` as the gym's key. Gyms are sorted by `gym_uuid` and walls by `wall_uuid`, so two runs diff cleanly.
- R6. The file is written to `--out <path>`, or by default to a git-ignored folder inside `scripts/kilter-gyms/`.
- R7. Walls whose `gym_uuid` matches no gym are kept in a separate list in the file and counted in the summary, not dropped.

**Checks**

- R8. The script writes nothing and exits non-zero when any check fails. The checks: fewer than 1,000 gyms; a duplicate `gym_uuid`; a gym with no `gym_uuid` or a blank name; a latitude outside −90…90 or a longitude outside −180…180 (missing counts as outside); a wall with no `product_name`. The error lists every failure: a gym by its `gym_uuid` (or its row id when the `gym_uuid` is missing), a wall by its `wall_uuid`.
- R9. After a good run the script prints the number of gyms, walls and orphan walls, gyms per `country` (Kilter fills `country`, not `countryCode`), walls per board model, and the set of keys seen on gym and wall records.

### Scope Boundaries

- No writes to Supabase, the site or the app. The import into the `gyms` table is a later plan.
- No location data is committed to the repo. Output goes only to the `--out` path or the git-ignored default folder.
- Run by hand only. A daily schedule comes with the import.
- Kilter only. Tension's public pin list is a separate, later step.

### Deferred to Follow-Up Work

- Import into the `gyms` table, including matching Kilter gyms to existing gyms (the 2026-12-20 research CSV at `gym-data/kilter-research-2026-12-20.csv` in the feat-web-boards-drawer worktree feeds that plan).
- A nightly job that fetches and imports, as a step next to `.github/workflows/gym-backup.yml`.
- Tension gyms.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **Node with the official `@powersync/node` client.** The gym list is only reachable through Kilter's PowerSync backend, and PowerSync has no Python client. Copy the recipe hangtime uses in production every day, rather than hand-rolling PowerSync's stream protocol in Python. The later import can be Python reading this script's file.
- KTD2. **A dedicated, empty Kilter account.** The owner creates it. A ban costs nothing, and the sync carries the logged-in user's own logs and ratings, so a personal account would pass personal data through the script.
- KTD3. **Raw data, read from PowerSync's row storage.** The script reads each row's whole JSON record from PowerSync's internal tables (`ps_data__gyms`, `ps_data__walls`, column `data`), not the typed columns of the declared schema. A typed column shows only keys whose declared name matches the server's exactly. Hangtime's camelCase columns (`countryCode`, `gymLogo`, `bannerLogo`, `instagramUsername`, `isListed`) are null for all 1,169 gyms in its 2026-12-20 output, which shows the typed view loses data. Mapping onto our gyms (country names, slugs, board types) belongs to the import. `gym_uuid` is kept as the stable key that survives renames.
- KTD8. **Log in once, before syncing.** The password grant runs once, before `connect`. PowerSync's streaming loop catches and retries credential errors forever, so a grant inside the connector would turn a wrong password into a login attempt every few seconds and risk Keycloak locking the account. The connector returns the token from that one grant, and grants again only when the token is about to expire mid-sync.
- KTD4. **A fixed 1,000-gym floor.** The list had 1,169 gyms on 2026-12-20. A fixed floor needs no previous file to compare with, and a short count almost always means a partial or failed sync.
- KTD5. **Pure logic split from the network.** Shaping, checking and summarising are pure functions over plain rows, tested with a made-up sample. The entry point only does I/O: environment, login, sync, query, write. Tests need no login and no network.
- KTD6. **Plain ES modules and `node:test`.** No build step, no test framework, and the only dependency is the PowerSync client. The database is opened with `implementation: { type: 'node:sqlite' }`, because the client otherwise defaults to `better-sqlite3`, an optional peer dependency we don't install. That path calls `DatabaseSync` with `allowExtension` and `loadExtension`, so it needs Node 22.13 or newer (23.5 or newer on 23.x). The option is marked alpha upstream, which is one more reason to pin (KTD7).
- KTD7. **Pin the client version and commit the lockfile.** Kilter's backend and the client both changed in 2026, and an unpinned bump could break the sync silently.

### High-Level Technical Design

```mermaid
flowchart TB
  A[Read KILTER_USERNAME / KILTER_PASSWORD] -->|missing| X1[Exit 1: name the variable]
  A --> B[Password grant at idp.kiltergrips.com]
  B -->|refused| X2[Exit 1: login failed, status and Keycloak error code only, no sync]
  B --> C[PowerSync sync from sync1.kiltergrips.com into a temp-dir SQLite]
  C -->|timeout| X3[Exit 1: sync did not finish]
  C --> D[Read raw JSON records from ps_data__gyms and ps_data__walls]
  D --> F{Checks pass on raw records?}
  F -->|no| X4[Exit 1: list failures, write nothing]
  F -->|yes| E[Shape: nest walls under gyms, sort, split orphan walls]
  E --> G[Write JSON to --out or the default folder]
  G --> H[Print summary]
  C -.always, also on Ctrl-C.-> Z[Close the database, delete the temp dir]
```

The login and sync follow hangtime's `api/kilter.client.ts` (Sources), with two changes: the grant runs once before `connect` (KTD8), and rows are read raw (KTD3). The grant is a Keycloak password grant with client id `kilter` and scope `openid offline_access`. The access token is handed to PowerSync as its credentials, with endpoint `https://sync1.kiltergrips.com`. The schema declares only the `gyms` and `walls` tables, and no user-scoped table (logs, ratings, profile) is declared or read. Then `waitForFirstSync` runs with a timeout. The upload hook is a no-op, so the script never writes back. The checks run on the raw records, before shaping, so shaping can rely on present, unique `gym_uuid`s.

### Output Structure

```text
scripts/kilter-gyms/
  package.json          # engines node >=22.13, pinned @powersync/node, scripts: fetch, test
  package-lock.json
  fetch-kilter-gyms.mjs # entry point: env, login, sync, query, write, summary
  lib.mjs               # pure: shape, check, summarise
  lib.test.mjs          # node:test over a made-up sample
  out/                  # default output folder, git-ignored
```

### Assumptions

- Every account receives the same public gym list. Hangtime's daily run from one account sees 1,169 gyms and 1,234 walls. A new, empty account getting the same list is unverified until the first live run; the 1,000 floor catches it if not.
- The server's real key names are unknown until the first live run. Hangtime's declared names are partly wrong (KTD3). The summary's key list (R9) shows the true names, and the output keeps them as the server sends them.

---

## Implementation Units

### U1. Pure shaping, checks and summary

- **Goal:** the functions that turn gym and wall rows into the output document, check it, and summarise it.
- **Requirements:** R5, R7, R8, R9.
- **Dependencies:** none.
- **Files:** `scripts/kilter-gyms/lib.mjs`, `scripts/kilter-gyms/lib.test.mjs`, `scripts/kilter-gyms/package.json`.
- **Approach:** a check function takes the raw gym and wall records and returns a list of failures, never throwing. A shape function, called only when the check passes, returns the document: fetch time, counts, `gyms` sorted by `gym_uuid` each with its sorted `walls`, and `orphan_walls`. A summary function returns the counts, tallies per `country` and per `product_name`, and the union of keys seen on gyms and on walls. The 1,000 floor is a named constant, and the check takes it as a parameter so tests can use a small sample. Test samples use the key names seen in hangtime's real records (`country` filled, `countryCode` null).
- **Execution note:** write the tests first. These functions are the whole guarantee that a bad sync never reaches the import.
- **Patterns to follow:** the refusal style of `scripts/gym_lib.py` validation (collect every failure, report them together).
- **Test scenarios:**
  - Happy path: three gyms and four walls, one gym with two walls, shape into gyms sorted by `gym_uuid` with walls nested and sorted; counts are 3 and 4; no orphans.
  - A wall whose `gym_uuid` matches no gym lands in `orphan_walls` and is counted, and the gym list is unchanged.
  - A gym with no walls stays in the output with an empty `walls` list.
  - Check passes on the happy sample with the floor set to 3.
  - Check fails when gyms number one below the floor, naming the count and the floor.
  - Check fails for a duplicate `gym_uuid`, a missing `gym_uuid`, a blank name, latitude 91, longitude −181, a missing latitude, a missing longitude, and a wall with no `product_name`. A gym failure names its `gym_uuid` (its row id when the `gym_uuid` is missing), a wall failure names its `wall_uuid`, and all failures in one sample are reported together.
  - Coordinates exactly on the bounds (90, −180) pass.
  - Summary counts gyms per `country` and walls per `product_name`, and gyms with no `country` fall under one "unknown" bucket. A sample whose `countryCode` is null everywhere still gives real per-country counts.
  - Summary lists the union of keys across gym records, including a key that only one gym has.
- **Verification:** `npm test` in `scripts/kilter-gyms/` passes with no network.

### U2. The fetch command

- **Goal:** the entry point that logs in, syncs, reads the two tables, and writes the file through U1.
- **Requirements:** R1, R2, R3, R4, R6, R8, R10.
- **Dependencies:** U1.
- **Files:** `scripts/kilter-gyms/fetch-kilter-gyms.mjs`, `scripts/kilter-gyms/package.json`, `scripts/kilter-gyms/package-lock.json`.
- **Approach:**
  - Check both environment variables first, and parse `--out`, defaulting to `out/kilter-gyms-<date>.json` next to the script.
  - Run the password grant once (KTD8). On a non-2xx answer, report the HTTP status and Keycloak's `error` code, never the request body, and stop without syncing.
  - Create the temp directory with `mkdtemp`, which makes it owner-only. Open the database there with the `node:sqlite` implementation (KTD6), connect, and wait for the first sync with a two-minute timeout.
  - Read the raw records from `ps_data__gyms` and `ps_data__walls`, parsing the `data` JSON (KTD3).
  - Check, and on failure print the failures. On success, shape, write the file pretty-printed, and print the summary.
  - Failure paths set `process.exitCode = 1` and return. There is no `process.exit()` inside the `try`, so the `finally` that closes the database and removes the temp directory always runs. A SIGINT/SIGTERM handler runs the same cleanup.
  - Errors thrown by the PowerSync client are printed by message only, with any token-shaped string redacted (R3).
- **Execution note:** no unit tests for the network path. Prove it with the live run in the Verification Contract.
- **Patterns to follow:** hangtime `api/kilter.client.ts` for the connector, schema and sync wait (Sources).
- **Test scenarios:**
  - Test expectation: none beyond U1. The network path is proven by the live run, and the environment-variable guard by the manual check in the Verification Contract.
- **Verification:** with the variables unset, the command exits 1 naming them. With the dedicated account, the command writes a file and prints a summary of about 1,169 gyms and 1,234 walls.

### U3. Ignore rule and docs

- **Goal:** keep fetched files out of git, and document how to run the script.
- **Requirements:** R6.
- **Dependencies:** U2.
- **Files:** `.gitignore`, `docs/gym-directory.md`.
- **Approach:** add `scripts/kilter-gyms/out/` to `.gitignore`. Add a "Fetch the Kilter gyms" entry to the Runbook in `docs/gym-directory.md`, covering:
  - what the script does, and that nothing is imported yet;
  - the dedicated-account rule;
  - the two variables, with the password set by `read -rs KILTER_PASSWORD; export KILTER_PASSWORD`, so it isn't typed inline or left in shell history;
  - the Node version (22.13 or newer), the command, and the checks;
  - Kilter's no-scraping clause, quoted in one line with its source URL (`https://app.kiltergrips.com/terms`). The research doc is on a local, unpushed branch, so don't link it.
- **Test expectation:** none, because this unit changes only an ignore rule and docs.
- **Verification:** a file written to the default folder doesn't show in `git status`.

---

## Risks & Dependencies

| Risk | Mitigation |
| --- | --- |
| Kilter's Terms of Use (effective 2026-03-09) forbid automated copying ("no scraping") and access by any method other than their interface. The owner accepted this on 2026-12-20, knowing it. | A dedicated account limits a ban to an empty account. Data reaches the public directory only through the later import plan, where publication is decided. |
| Kilter changes its login or sync (it changed backends once in 2026). | The run fails loudly on login, sync timeout or the gym floor, and never writes a partial file. Hangtime's repo shows the current working recipe when it needs updating. |
| A PowerSync client update breaks the sync. | Version pinned, lockfile committed (KTD7). |
| Credentials leak through logs. | The guard in R3, and error messages built from status and error code only. |
| A wrong password locks the account. | One grant before syncing, stopping on refusal (R10, KTD8). |
| One future Kilter gym with bad coordinates blocks every run. | Intended: the stop condition sends it to the owner, who decides whether to relax a check. |

---

## Sources

- Hangtime's Kilter client, which this script mirrors: `github.com/Stevie-Ray/hangtime-climbing-boards`, `api/kilter.client.ts` (read 2026-12-20). The npm package `@hangtime/climbing-boards` 1.0.164 is the comparison set for the first run.
- Boardsesh: `docs/data/kilter-sync.md` (gym locations come from PowerSync `global_gyms`) and `docs/data/aurora-location-sync.md` (Tension pins, for later).
- Kilter rights and terms: `docs/research/kilter/data-sources.md` on the local branch `research/kilter-data-sources`.
- Gym directory runbook and backup job: `docs/gym-directory.md`, `.github/workflows/gym-backup.yml`.

---

## Verification Contract

| Gate | How | Who |
| --- | --- | --- |
| Unit tests | `npm ci && npm test` in `scripts/kilter-gyms/` (Node 22.13 or newer) | implementer |
| Lint | `npx oxlint scripts/kilter-gyms` | implementer |
| Missing credentials | run `npm run fetch` with the variables unset: exit 1, both names printed, no network call | implementer |
| Wrong password | run with a wrong password: exit 1 after one login attempt, no sync started | owner |
| Live run | the owner exports the dedicated account's variables and runs `npm run fetch`: file written, summary printed with real per-country counts and the key list, temp dir gone | owner |
| Compare with hangtime | match the output's `gym_uuid`s against `@hangtime/climbing-boards` 1.0.164 `geojson/kilterboardapp.geojson`; expect near-total overlap; explain every gym in only one of them | implementer, with the owner's output file |
| Phone spot-check | Palpa Roca and Moumo Skrapan: name, address and board in the output match the Kilter phone app | owner |
| Ignore rule | a file in `scripts/kilter-gyms/out/` doesn't show in `git status` | implementer |

---

## Definition of Done

- U1–U3 merged through one PR with the Standard-tier review done.
- Unit tests and lint pass. The missing-credentials check behaves as specified.
- The owner's live run produced a file that passed every check. The hangtime comparison and phone spot-check results are written in the PR description.
- No output file, credential or temp database is in the diff, and no abandoned experiment code is left behind.
- `docs/gym-directory.md` describes the script in the same commit that adds it.
