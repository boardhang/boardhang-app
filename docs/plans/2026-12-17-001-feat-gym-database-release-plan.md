---
title: Gym Database and Data, Release 1 - Plan
type: feat
date: 2026-12-17
artifact_contract: ce-unified-plan/v1
artifact_readiness: implementation-ready
product_contract_source: ce-plan-bootstrap
execution: code
---

# Gym Database and Data, Release 1 - Plan

## Goal Capsule

- **Objective:** Put the gym database (migration `0019`), the gym list and the owner's gym scripts on `main`, unchanged from PR #222, with nothing a climber can see.
- **Source of truth:** Commit `47e164e`, the tip of `origin/feat/gym-several-boards` (PR #222). This plan only says which files to take and the two small changes they need.
- **Execution profile:** Safety-critical tier (`supabase/migrations/**`): code review is mandatory before merge. The migration itself is not edited.
- **Stop conditions:** Stop and ask the owner when (a) `origin/main` has gained a migration numbered `0019` or higher, (b) a test fails for a reason other than the one named in U2, (c) making a test pass would need an edit to `0019_gyms.sql`.
- **Tail ownership:** The owner applies the migration to production and pushes the list. The executor never touches production.

---

## Product Contract

### Summary

Release 1 of four. The gym work sits in four stacked draft PRs (#219 to #222) that mix database, site and app, so nothing can ship alone. This release takes the database, the data and the scripts by path from the #222 tip onto a fresh branch from `origin/main`. The gym list stays in this repo and the database stays readable as #222 has it: the owner decided on 2026-12-17 not to hide the data.

### Requirements

- R1. The release branch is cut from `origin/main` and takes files by path from `47e164e`; PRs #219 to #222 are not merged.
- R2. The release contains no app or site code, and merging it changes nothing a climber sees.
- R3. `supabase/migrations/0019_gyms.sql` and its tests are byte-identical to `47e164e`.
- R4. `gym-data/gyms.json` and its three generated copies are the ones at `47e164e`, and the stale-copy test passes.
- R5. The script tests and the migration tests pass on the release branch.
- R6. `docs/gym-directory.md` describes what is on `main` after this release; the site and app sections return with releases 2 and 4.

### Scope Boundaries

- Release 2 is the directory pages (`site/**`, with `APP_MAP_LIVE = false`). Release 3 is the boards drawer (PR #214). Release 4 is gyms in the app.
- No change to who can read the `gyms` table, and no private repo for the list.

#### Deferred to Follow-Up Work

- Release 4: remove the skip added in U2 once `web/src/gyms/gymReports.ts` is on `main`.
- After release 4: close PRs #219 to #222 and delete their branches.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **Both generated gym copies ship now.** `scripts/tests/test_publish_gym_data.py` fails unless `site/lib/gyms.generated.json`, `web/public/gyms.json` and `gym-data/boards.generated.json` match the list. Taking all three keeps the test as it is. The site copy is inert until a site deploy; the app copy becomes a static file at `/gyms.json` that nothing in the app reads yet.
- KTD2. **The migration keeps its number and is not edited.** `origin/main` has nothing above `0018`, and the #222 runbook is written for a production database with no gym object.
- KTD3. **One test skips until release 4.** `test_gym_admin.py::SharedConstantTests.test_the_addition_prefix_is_the_note_the_app_sends` reads `web/src/gyms/gymReports.ts`, which is not on `main`. It skips with a reason when the file is absent, so it runs again by itself once release 4 lands.
- KTD4. **Docs are trimmed, not rewritten.** The data, database, scripts and runbook sections of `docs/gym-directory.md` come over as they are. Only the sections about site pages and the app are removed.

### Assumptions

- `0019` has never been applied to production. The owner's pre-check in the rollout confirms it.
- A trial run of the script suite on `origin/main` plus these files (368 tests) failed only in the tests that need the list, its copies and `gymReports.ts`. With the data and copies included, only the `gymReports.ts` test remains.

---

## Implementation Units

### U1. Cut the release branch and take the files

- **Goal:** A branch `feat/gym-database` from `origin/main` holding the database, data, script and doc files from `47e164e`.
- **Requirements:** R1, R2, R3, R4
- **Dependencies:** none
- **Files:**
  - `supabase/migrations/0019_gyms.sql`, `supabase/migrations/tests/0019_gyms_rls.sql`, `supabase/migrations/tests/run_rls_test.sh`, `supabase/migrations/tests/stub_supabase.sql`, `supabase/migrations/tests/stub_default_privileges.sql`
  - `scripts/gym_lib.py`, `scripts/gym_cli.py`, `scripts/sync_gyms.py`, `scripts/gym_admin.py`, `scripts/confirm_gyms.py`, `scripts/find_gym_addresses.py`, `scripts/find_gym_instagram.py`, `scripts/publish_gym_data.py`, `scripts/import_gyms.py`, `scripts/catalog_lib.py`
  - `scripts/tests/test_gym_lib.py`, `test_sync_gyms.py`, `test_gym_admin.py`, `test_confirm_gyms.py`, `test_find_gym_addresses.py`, `test_find_gym_instagram.py`, `test_publish_gym_data.py`, `catalog_fakes.py`
  - `gym-data/gyms.json`, `gym-data/README.md`, `gym-data/boards.generated.json`, `site/lib/gyms.generated.json`, `web/public/gyms.json`
  - `docs/gym-directory.md`, `docs/solutions/architecture-patterns/anonymous-writes-through-security-definer-functions.md`, `docs/solutions/design-patterns/admin-scripts-read-every-row-the-table-can-hold.md`, `docs/solutions/developer-experience/testing-supabase-rls-rpc-migrations-locally.md`
  - `docs/plans/2026-12-14-001-feat-gym-directory-plan.md`, `2026-12-14-002-feat-gym-setup-reports-plan.md`, `2026-12-16-001-feat-gym-several-boards-plan.md`, `2026-12-16-002-feat-gym-instagram-handles-plan.md`, and this plan
- **Approach:** Take each path from the pinned commit. Leave behind everything else under `web/` and `site/`, plus `docs/content-site.md`, `docs/collaboration-sessions.md`, `docs/multi-board-model.md`, `docs/navigation-and-ui-flows.md` and the boards-drawer plan, which describe code not on `main` yet. Confirm first that `origin/main` has no migration above `0018`.
- **Test scenarios:** Test expectation: none -- this unit moves files.
- **Verification:** The diff against `origin/main` has only two paths under `web/` and `site/`, the two gym copies. The migration and its tests are identical to `47e164e`.

### U2. Let the one cross-release test skip

- **Goal:** The script suite passes without the app code.
- **Requirements:** R5
- **Dependencies:** U1
- **Files:** `scripts/tests/test_gym_admin.py`
- **Approach:** KTD3. The skip reason names the missing file and release 4.
- **Test scenarios:**
  - With `web/src/gyms/gymReports.ts` absent, the test reports as skipped and the suite passes.
  - With a stand-in file at that path holding the expected note prefix, the test runs and passes; with a different prefix it fails.
- **Verification:** The full script suite passes with exactly one skip added by this release.

### U3. Trim the docs to what is on main

- **Goal:** No doc on the branch describes site pages or app screens that are not there.
- **Requirements:** R6
- **Dependencies:** U1
- **Files:** `docs/gym-directory.md`, `CONTEXT.md`, `docs/README.md`
- **Approach:** Remove the site-pages and app sections from `docs/gym-directory.md` and the key-file entries that point into `site/app`, `site/components` and `web/src`. Keep the data flow, with the site and app copies described as written but not yet used. Add the gym rows to `CONTEXT.md` and `docs/README.md`.
- **Test scenarios:** Test expectation: none new. `test_gym_admin.CommandListTests` pins this doc to the `gym_admin.py` command list, so run the script suite after the trim.
- **Verification:** Every file the doc links to exists on the branch, and the script suite still passes.

---

## Verification Contract

| Gate | Command | Applies to |
| --- | --- | --- |
| Script tests | `python3 -m unittest discover -s scripts/tests -p 'test_*.py'` | U1, U2, U3 |
| Migration tests | `supabase/migrations/tests/run_rls_test.sh` (needs Docker; remove the container with its volume afterwards) | U1 |
| Nothing visible ships | The diff against `origin/main` has no path under `web/` or `site/` other than the two gym copies | U1 |
| Code review | `/ce-code-review` on the branch, mandatory | whole release |

## Definition of Done

- All gates pass.
- `0019_gyms.sql` and its tests are identical to `47e164e`.
- `docs/gym-directory.md` matches the branch.
- Code review is done and its findings are settled.

## Operational Notes

Owner's rollout after merge, as the #222 runbook in `docs/gym-directory.md` has it. Merging deploys the app with one new static file and no behaviour change.

1. Production pre-check: no gym table or function exists; "Confirm email" is on. Either one failing is a stop.
2. Apply `0019_gyms.sql` and run the runbook's checks.
3. `sync_gyms.py push`, dry run first, then for real.
4. Run the signed-out smoke test.
