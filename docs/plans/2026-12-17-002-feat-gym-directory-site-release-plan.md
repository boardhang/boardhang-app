---
title: Gym Directory Site from the Database, Release 2 - Plan
type: feat
date: 2026-12-17
artifact_contract: ce-unified-plan/v1
artifact_readiness: implementation-ready
product_contract_source: ce-plan-bootstrap
execution: code
---

# Gym Directory Site from the Database, Release 2 - Plan

## Goal Capsule

- **Objective:** Put the gym directory pages on `boardhang.app`, reading every gym straight from the `gyms` table, and make that table the only place gym data lives.
- **Shipped in two PRs (owner's call, 2026-12-18):** **2a** is U1 alone: the pages, reading the committed `site/lib/gyms.generated.json`, plus the site-page sections of `docs/gym-directory.md` (moved forward from U9). It needs no production change and ships first. **2b** is U2–U9 on a new branch from `main` after 2a merges; its rollout is the one under Operational Notes.
- **Source of truth:** This plan for the data change. Commit `47e164e` (tip of `feat/gym-several-boards`, PR #222) for the site pages, components and site tests, which come over by path.
- **Execution profile:** Safety-critical tier, because U2 adds a migration (`supabase/migrations/**`). Run it at maximum reasoning effort, write the migration test first, and code review is mandatory before merge.
- **Stop conditions:** Stop and ask the owner when (a) `origin/main` has gained a migration numbered `0020` or higher, (b) a live gym row fails one of U2's checks (the migration would refuse to apply), (c) the site build cannot fetch gyms with the owner's key, (d) a push to the backup branch starts a Vercel deployment that cannot be switched off as U7 describes.
- **Tail ownership:** The owner applies `0020` to production, sets the site's environment variables, merges, deploys the site and runs the first backup. The executor never writes to production; its local runs override the shell's `SUPABASE_*` variables, which point at production.

---

## Product Contract

### Summary

Release 2 of four. The gym directory pages from PR #222 come to `main`, with the app's map link switched off (`APP_MAP_LIVE = false`) until release 4. The pages read the `gyms` table when they are built and refresh themselves from it once a day, so a board confirmed in the database reaches the site without a deploy. `gym-data/gyms.json` and its two published copies leave the repo: names, places and pins are edited in the database, and a nightly export to a separate branch keeps a history.

### Problem Frame

After release 1 the gym data has two homes. The file is master of name, place and pin; the table is master of state and boards; scripts copy between them. A board a climber reports, or one the owner adds, reaches the site only after a pull, a publish, a PR, a merge and a manual site deploy. The owner found the split confusing and rejected it on 2026-12-17: the table should hold everything, and the site should build from it.

### Requirements

**Site**

- R1. The site's gym pages, city and country pages, gym index and sitemap read gyms from the `gyms` table, closed gyms included.
- R2. Pages refresh from the table once a day without a deploy; a gym added to the table gets its page on first visit.
- R3. A failed or implausible read never replaces good pages: a deploy fails loudly, a background refresh keeps the last good page.
- R4. The key that reads closed gyms stays on the server and never reaches a browser.
- R5. The site ships with `APP_MAP_LIVE = false`; nothing links to the app's gym map yet.

**One source**

- R6. `gym-data/gyms.json`, `site/lib/gyms.generated.json` and `web/public/gyms.json` are removed from the repo, and no script reads or writes a gym list file.
- R7. Name, address, pin, website and Instagram are edited in the table, by the Supabase table editor or by the owner's scripts; adding a gym is a script command.
- R8. The table refuses what the file's checks used to refuse: malformed ids and slugs, two gyms at one address, impossible pins, blank names, malformed websites, a changed id or slug, and a deleted gym.
- R9. A nightly export of the table to a separate git branch keeps a history of every change, and is never edited by hand.

**Kept as they are**

- R10. Gym data stays public; the `gyms` table's public read is unchanged.
- R11. The OpenStreetMap data credit stays on the pages and in the repo.

### Scope Boundaries

- The app's gym screens, map page, reporting and flagging stay out (release 4). So does the boards drawer (release 3, PR #214).
- No change to the two climber functions, the report logs, or intake, which stays paused.
- The "Confirm email" decision waits for release 4.

#### Deferred to Follow-Up Work

- On-demand refresh: a secret-guarded route that refreshes the `gyms` cache tag when a gym changes. The tag is set now, so this is additive.
- Moving the site and scripts to Supabase's new `sb_secret_…` keys before the legacy `service_role` key is retired in early 2027.
- Release 4 decides whether the app needs a static fallback list again; the app's `gymData.test.ts` reads `gym-data/boards.generated.json`, which this release keeps.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **Pages refresh daily with the previous caching model, not Cache Components.** Gym, city and country pages and the sitemap export `revalidate = 86400`, keep `generateStaticParams`, and drop `dynamicParams = false` so a new gym renders on first visit. Cache Components is opt-in in Next 16 and would remove these segment options; the site does not need it. Source: Next 16.2 docs, "Caching without Cache Components" and the ISR guide.
- KTD2. **One cached fetch feeds every page.** `site/lib/gyms-source.ts` fetches the table with `next: { revalidate: 86400, tags: ['gyms'] }`, so ~700 pages share one Data Cache entry; React `cache()` dedupes within a render. No module-level copy: a reused Vercel instance would keep stale data.
- KTD3. **A bad read throws; nothing falls back.** The fetch throws on a non-OK answer, on a row count that differs from the exact total the API reports, and on fewer gyms than a fixed floor (`MIN_GYMS`, set below today's 682). A throw fails `next build` and makes Vercel keep the stale page on refresh. Turning a failed read into an empty list would refresh every page to a 404. The floor is sound because U2 forbids deleting a gym, so the count only grows.
- KTD4. **The site reads closed gyms with the server-only service-role key** (owner's choice). It lives in `boardhang-site`'s Production environment as a sensitive variable, is read only in a `server-only` module, and is never `NEXT_PUBLIC_`. The narrower alternative, an anon-readable function returning closed gyms, is recorded under Alternatives.
- KTD5. **The board table reaches the site as a generated file from the scripts.** The table stores only layout id, angle, hold-set ids and state; the site needs board names and hold-set names. `scripts/publish_board_table.py` (the board-table half of today's `publish_gym_data.py`) writes `site/lib/boards.generated.json` and keeps `gym-data/boards.generated.json`. The board table is code, not gym data, so a committed copy is not a second source; the existing stale-copy test guards it.
- KTD6. **The database takes over the file's checks** in a new migration `0020_gyms_identity.sql`: format checks on id and slugs, a unique address path, coordinate ranges and not (0, 0), non-blank text, a website pattern, a trigger that refuses a change to `id`, `slug`, `country_slug` or `city_slug`, and a trigger that refuses a delete. The table editor bypasses the scripts, so only the database can enforce these. Closing a gym stays the way to retire one.
- KTD7. **The seven-decimal pin rule stays in the scripts that write pins, not in the database.** It existed so file and table compared cleanly; it now only keeps the export stable. A pin typed in the table editor with more decimals is harmless, and the export rounds to seven.
- KTD8. **Adding a gym is `gym_admin.py add-gym`.** It mints the next id (highest plus one, closed gyms included) and the slugs with `gym_lib`'s existing rules, checked against the table, then inserts. One-off edits to name, address, pin, website or Instagram happen in the table editor; the address finder and Instagram sheet write through the same compare-and-set on `updated_at` that `gym_admin.py` uses.
- KTD9. **The nightly backup lives on an orphan branch `gym-data-backup`, not on `main`.** Vercel builds `main` into production and every other branch into a preview, so a nightly commit to `main` would redeploy the app. A GitHub Actions workflow runs `scripts/export_gyms.py` and commits only when the export changed. The branch carries a README with the data credit. This reverses the catalog's "git is canonical" posture for gyms: here git is the history, the table is the record.
- KTD10. **The site's real-data tests become fixture tests.** Tests that read the committed list (`gyms.test.ts` "the committed list", `continents.test.ts`, `gym-photos.test.ts`) check fixtures through a mocked getter; the plausibility checks on real data move to `export_gyms.py`, which refuses to write an export that fails them.

### High-Level Technical Design

Where gym data lives and flows after this release:

```mermaid
flowchart TB
  editor[Supabase table editor] -->|name, place, pin, website, Instagram| table[(gyms table)]
  scripts[gym_admin.py, confirm_gyms.py, address and Instagram sheets] -->|compare-and-set on updated_at| table
  table -->|checks and triggers from 0020| table
  table -->|service-role read, paged, once a day| source[site/lib/gyms-source.ts]
  boards[gym_lib.BOARDS] -->|publish_board_table.py| boardfile[site/lib/boards.generated.json]
  boardfile --> source
  source --> pages[gym, city, country pages and sitemap]
  table -->|nightly GitHub Action| backup[gym-data-backup branch]
```

What a page does on a refresh:

```mermaid
flowchart TB
  start[Refresh due, or deploy build] --> fetch[Fetch all gyms, paged by id]
  fetch --> ok{Answer OK, count matches total, at least MIN_GYMS?}
  ok -->|no| throw[Throw: deploy fails, or Vercel keeps the stale page and retries]
  ok -->|yes| found{Gym in the list?}
  found -->|yes| render[Render and cache for a day]
  found -->|no| notfound[404, cached until the next refresh]
```

### Alternative Approaches Considered

- **Build once at deploy, plus a scheduled redeploy.** The site has no git integration to hook a scheduled deploy to, and daily refresh gives the same freshness with no deploy machinery.
- **An anon-readable function that returns closed gyms.** The site would hold no key that bypasses row security. Rejected by the owner in scoping in favour of the server-only key; worth revisiting with the 2027 key change.
- **Commit the nightly export to `main`.** Every export would redeploy the app, and a gym file back on `main` would look like a second source again.

### Assumptions

- Every one of the 682 production rows passes U2's checks; `gym_lib.validate()` enforced the same rules on the file they were pushed from. The rollout's pre-check confirms it before `0020` is applied.
- The existing repository secrets `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` (used by `beta-videos-maintenance.yml`) are production and serve the backup workflow.

---

## Implementation Units

### U1. Cut the release branch and take the site

- **Goal:** A branch from `origin/main` holding the gym directory pages from `47e164e`, with the app map link off.
- **Requirements:** R5
- **Dependencies:** none
- **Files:** from `47e164e`: `site/app/gyms/**`, `site/app/sitemap.ts`, `site/app/robots.txt/route.ts`, `site/app/privacy/page.tsx`, `site/app/layout.tsx`, `site/components/gym-*.tsx`, `site/components/gym-map-canvas.ts`, `site/components/json-ld.tsx`, `site/lib/{continents,gym-indexing,gym-photos,gyms,og,urls}.ts` and their tests, `site/lib/gym-pages.test.tsx`, `site/package.json`, `site/package-lock.json`, `site/vitest.config.ts`, `site/next.config.ts`, `site/scripts/generate-board-thumbs.mjs`, `site/public/**` assets the gym pages use, `site/CLAUDE.md`, `docs/content-site.md`. Modify `site/lib/gym-indexing.ts`.
- **Approach:** Take each path from the pinned commit; diff every file that also exists on `main` before taking it, and keep `main`'s changes where the two differ. Leave `site/tsconfig.tsbuildinfo` and everything under `web/`. Set `APP_MAP_LIVE = false`.
- **Test scenarios:** Test expectation: none new -- the site suite from `47e164e` runs unchanged against the still-present `site/lib/gyms.generated.json` until U5, proving the pages came over intact.
- **Verification:** `npm test`, `npm run lint` and `npm run build` pass in `site/`; no rendered page links to `/boards/find`.
- **As done (2a):** `main`'s `site/lib/gyms.generated.json` kept (release 1's newer copy, same shape). The four tests that assumed the switch on turn it on for themselves; a new test checks no page links into the app or asks for a board while it is off. Owner changes after seeing the pages: the city and country intros drop "Board known for N so far." (as `9192dbe` on `feat/gym-setup-reports`); the "Help finish the map" panel and the "add its board in Boardhang" line show only with `APP_MAP_LIVE` on; a gym page no longer shows the public list's LED flag. `docs/gym-directory.md` gains the photos runbook and the indexing, pages and map sections, written for the switch off; `CONTEXT.md` and `docs/README.md` name the pages.

### U2. The database checks what the file used to

- **Goal:** Migration `0020_gyms_identity.sql` enforces the identity rules in the table, freezes ids and slugs, and refuses deletes.
- **Requirements:** R8
- **Dependencies:** none
- **Files:** `supabase/migrations/0020_gyms_identity.sql`, `supabase/migrations/tests/0020_gyms_identity.sql`, `supabase/migrations/tests/run_rls_test.sh`
- **Approach:** KTD6. Checks mirror `gym_lib.validate()`: id `^gym-\d{4,}$`; the three slugs `^[a-z0-9]+(-[a-z0-9]+)*$`; unique `(country_slug, city_slug, slug)`; lat in [-90, 90], lng in [-180, 180], not both zero; name, country and city not blank and not `?`; address and website null or not blank; website `^https?://\S+$`. One `before update` trigger refuses a change to the four frozen columns; one `before delete` trigger refuses every delete. Update the table comment so it no longer names `gyms.json`. Idempotent like `0019`.
- **Execution note:** Write the migration test first, against a throwaway Postgres per `docs/solutions/developer-experience/testing-supabase-rls-rpc-migrations-locally.md`; remove each container with its volume.
- **Patterns to follow:** `supabase/migrations/0019_gyms.sql` (guards, idempotency, comments), `supabase/migrations/tests/0019_gyms_rls.sql`.
- **Test scenarios:**
  - A row shaped like a real seeded gym inserts.
  - Each bad value is refused with a check violation: id `gym-12`, slug `Foo Bar`, lat 91, lng -181, pin (0, 0), name `?`, blank city, website `www.x.com`.
  - A second gym at the same country, city and gym slug is refused.
  - Updating `name`, `address`, `lat` or `website` succeeds and changes `updated_at`.
  - Updating `id`, `slug`, `country_slug` or `city_slug` is refused, also as the service role.
  - Deleting a gym is refused, as the service role and as the table owner.
  - `0020` applied twice succeeds; `0019`'s tests still pass after it.
  - The climber functions still apply a report to a gym after `0020`.
- **Verification:** The migration test suite passes, `0019`'s included.

### U3. The board table for the site

- **Goal:** The site gets board names and hold-set names from a generated copy of `gym_lib.BOARDS`.
- **Requirements:** R1, R6
- **Dependencies:** none
- **Files:** `scripts/publish_board_table.py` (replaces `scripts/publish_gym_data.py`), `scripts/tests/test_publish_board_table.py` (replaces `test_publish_gym_data.py`), `site/lib/boards.generated.json`, `gym-data/boards.generated.json`
- **Approach:** KTD5. Keep only the board-table output of the publish script; add the site copy, shaped for lookups by layout id (name, angles, hold-set id to name). The gym copies are not written.
- **Test scenarios:**
  - Both committed board copies equal what the script writes from `BOARDS`; a changed `BOARDS` makes the test fail.
  - The site copy names every hold set `BOARDS` lists, and leaves out Screw-on Feet as `BOARDS` does.
- **Verification:** The script suite passes and the script reports no change on a clean tree.

### U4. Read the gyms from the table

- **Goal:** `site/lib/gyms-source.ts` returns the directory's `Gym[]` from the table, cached for a day, or throws.
- **Requirements:** R1, R2, R3, R4
- **Dependencies:** U3
- **Files:** `site/lib/gyms-source.ts`, `site/lib/gyms-source.test.ts`, `site/lib/gyms.ts`, `site/package.json` (`server-only`)
- **Approach:** KTD2, KTD3, KTD4. Page through `/rest/v1/gyms` ordered by id, 1000 rows at a time, with an exact count, until the total is read. Map each row: snake_case to the existing camelCase `Gym`; add `boardName` and `holdSetNames` from `boards.generated.json`; drop hold-set ids the board lacks; drop a reported board from a confirmed gym (the rule `publish_gym_data._site_boards` applied). A row with an unknown layout or angle is left out with a build log line, not a throw. `gyms.ts` keeps its pure functions and gains an async `getDirectory()` wrapped in React `cache()`; the module-level `directory` goes. Env vars `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY`; a missing one throws.
- **Patterns to follow:** `scripts/catalog_lib.py` `table_rows` (keyset paging past the 1000-row clamp), `docs/solutions/developer-experience/paginate-supabase-rest-reads-past-the-1000-row-clamp.md`.
- **Test scenarios:**
  - 1,200 rows served 1000 at a time come back as 1,200 gyms in id order.
  - A row maps to the `Gym` shape with board and hold-set names; an unknown hold-set id is dropped.
  - A confirmed gym's reported board is left out; an unconfirmed gym's reported board stays.
  - A closed gym is in the result.
  - A row with an unknown layout id is left out and the rest return.
  - A 500, a 401, a short page that leaves the count below the total, and fewer than `MIN_GYMS` rows each throw.
  - A missing `SUPABASE_URL` or key throws before any request.
  - Importing `gyms-source.ts` from a client component fails the build (`server-only`).
- **Verification:** Site tests pass with `fetch` mocked; no test reaches the network.

### U5. Pages and sitemap read the table and refresh daily

- **Goal:** Every gym page, the index and the sitemap read `getDirectory()` and refresh daily; the committed site copy is gone.
- **Requirements:** R1, R2, R3, R6
- **Dependencies:** U1, U4
- **Files:** `site/app/gyms/page.tsx`, `site/app/gyms/[country]/page.tsx`, `site/app/gyms/[country]/[city]/page.tsx`, `site/app/gyms/[country]/[city]/[gym]/page.tsx`, `site/app/sitemap.ts`, `site/components/gym-parts.tsx`, `site/lib/gym-pages.test.tsx`, `site/lib/gyms.test.ts`, `site/lib/continents.test.ts`, `site/lib/gym-photos.test.ts`; delete `site/lib/gyms.generated.json`
- **Approach:** KTD1, KTD10. Each page and the sitemap export `revalidate = 86400` as a literal; drop `dynamicParams = false`; an unknown slug calls `notFound()`. Move `app/gyms/page.tsx`'s module-level constants into the page and `generateMetadata`. Components receive plain gym objects, never the fetcher. Tests mock `getDirectory()` with fixtures in place of the committed list.
- **Patterns to follow:** the fixture mock in `site/lib/gym-pages.test.tsx` on `47e164e`.
- **Test scenarios:**
  - A fixture gym's page renders its name, boards and hold-set names.
  - A slug not in the fixture renders the not-found page.
  - A closed fixture gym's page says it is closed and is not listed on its city page.
  - A gym added to the fixture renders without being in `generateStaticParams`' earlier result.
  - The sitemap lists confirmed gyms' pages and leaves out what `gym-indexing.ts` keeps out of the index.
  - Every country in the fixture has a continent (the `continents.test.ts` check, now on fixtures).
  - Photo ids in `gym-photos.ts` are checked for shape only; their existence in the live table moves to `export_gyms.py`'s checks.
- **Verification:** `npm test`, `npm run lint`, and `npm run build` with the dev project's keys pass; the build log shows a handful of gym fetches, not hundreds.

### U6. The owner's scripts work on the table alone

- **Goal:** No script reads or writes a gym list file; adding a gym and the sheet tools write the table.
- **Requirements:** R6, R7
- **Dependencies:** U2
- **Files:** `scripts/gym_lib.py`, `scripts/gym_admin.py`, `scripts/find_gym_addresses.py`, `scripts/find_gym_instagram.py`, `scripts/confirm_gyms.py`; delete `scripts/sync_gyms.py`, `scripts/import_gyms.py`, `scripts/tests/test_sync_gyms.py`; tests `scripts/tests/test_gym_lib.py`, `test_gym_admin.py`, `test_find_gym_addresses.py`, `test_find_gym_instagram.py`, `test_confirm_gyms.py`
- **Approach:** KTD7, KTD8. `gym_lib` loses `GYMS_PATH`, `load_gyms`, `write_gyms` and `render_gyms`, and keeps its validation as the check on values a script is about to write. The two find scripts read gyms with `table_rows` and write each taken value with a compare-and-set patch, keeping `plan_take`'s refusal to overwrite a different value. `gym_admin.py add-gym` takes name, country, city, lat, lng and the optional fields, mints id and slugs against the table, prints a dry run, and inserts with `--apply`. Remove the "added in gym-data/gyms.json" texts.
- **Patterns to follow:** `gym_admin.py`'s compare-and-set writes and dry-run/`--apply` convention; `docs/solutions/design-patterns/admin-scripts-read-every-row-the-table-can-hold.md`; `ClampingServer` in `scripts/tests/catalog_fakes.py`.
- **Test scenarios:**
  - `add-gym` dry run prints the id after the highest in the table (a closed gym's id counts) and slugs that avoid an existing address; `--apply` inserts that row.
  - `add-gym` refuses a pin with more than seven decimals, a blank name and a malformed website before any request.
  - `add-gym` for a name that slugs to an existing address in the same city gets a `-2` slug.
  - The address sheet's take writes a new address with the gym's `updated_at` and refuses one that would overwrite a different address.
  - A take whose compare-and-set matches nothing reads the gym back, counts it written when it already holds the value, and otherwise names the gym and stops.
  - Both find scripts read past 1000 rows from a clamping fake.
  - No script under `scripts/` references `gyms.json` (a test greps for it).
- **Verification:** The script suite passes with no file under `gym-data/` read.

### U7. Nightly backup to its own branch

- **Goal:** A nightly job commits the table's export to `gym-data-backup` when it changed.
- **Requirements:** R9, R11
- **Dependencies:** U6
- **Files:** `scripts/export_gyms.py`, `scripts/tests/test_export_gyms.py`, `.github/workflows/gym-backup.yml`
- **Approach:** KTD9. The export reads every gym with the service key, rounds pins to seven decimals, sorts by id and writes one gym per line in the shape `gyms.json` had, so the diff of a day is readable. It refuses to write when the read fails or holds fewer than `MIN_GYMS`, or when photo ids in `site/lib/gym-photos.ts` name a gym the table lacks. The workflow mirrors `beta-videos-maintenance.yml` (cron plus manual run, concurrency group, no-op when secrets are missing), checks out the orphan branch, commits only on a change, and needs `permissions: contents: write`. The branch's README holds the OpenStreetMap credit and says the table is the record. Confirm that a push to the branch starts no Vercel deployment; if it does, the branch carries a `web/vercel.json` with `git.deploymentEnabled: false`.
- **Test scenarios:**
  - Two exports of the same rows are byte-identical; a pin read back as `52.268090600000001` writes as `52.2680906`.
  - Rows come out sorted by id regardless of the order served.
  - A failed read, or fewer than `MIN_GYMS` rows, writes nothing and exits non-zero.
- **Verification:** A manual workflow run on the dev project's secrets, or a local run against dev, produces the export; a second run with no change commits nothing.

### U8. The gym list file leaves the repo

- **Goal:** `main` holds no gym list file and no test expects one.
- **Requirements:** R6, R11
- **Dependencies:** U5, U6, U7
- **Files:** delete `gym-data/gyms.json`, `web/public/gyms.json`; rewrite `gym-data/README.md`
- **Approach:** The README keeps the OpenStreetMap credit and the source history, and says where the list lives (the table), how it is backed up (the branch), and that `boards.generated.json` is the board table's copy. Before deleting, confirm the table is ahead of or equal to the file, so nothing is lost (the table already holds gym-0283's board the file lacks).
- **Test scenarios:** Test expectation: none new -- U3, U5 and U6 retired every test that read these files; the full script and site suites prove it.
- **Verification:** No file in the repo references `gym-data/gyms.json`, `site/lib/gyms.generated.json` or `web/public/gyms.json` except the plan history.

### U9. Docs describe one source

- **Goal:** The gym docs describe the table as the only source, and the runbook matches the new commands.
- **Requirements:** R6, R7, R9, R11
- **Dependencies:** U2, U5, U6, U7
- **Files:** `docs/gym-directory.md`, `CONTEXT.md`, `docs/README.md`, `site/CLAUDE.md`, `docs/content-site.md`
- **Approach:** In `docs/gym-directory.md`: the "Who is master of what" table becomes one row; redraw the data flow; replace "Change a gym's name, place or pin", "Fill in addresses", "Fill in Instagram handles" and "Refresh the file and the site" with table-editor edits, `add-gym`, the sheet tools, and the backup; drop the smoke test's file-based count; update the site-page sections 2a added (pages now read the table and refresh daily, a new gym renders on first visit); add the release-2 rollout. `site/CLAUDE.md` names the two Production variables the build needs. `test_gym_admin.CommandListTests` pins the command list to this doc.
- **Test scenarios:** Test expectation: none new -- `CommandListTests` fails if the doc and `gym_admin.py`'s commands disagree.
- **Verification:** Every path the docs name exists; the script suite passes.

---

## Verification Contract

| Gate | Command | Applies to |
| --- | --- | --- |
| Migration tests | `supabase/migrations/tests/run_rls_test.sh` (Docker; remove each container with its volume) | U2 |
| Script tests | `python3 -m unittest discover -s scripts/tests -p 'test_*.py'` | U3, U6, U7, U9 |
| Site tests | `npm test` in `site/` (Node 22 first on `PATH`) | U1, U4, U5 |
| Site lint | `npm run lint` in `site/` (oxlint; never prettier) | U1, U4, U5 |
| Site build | `npm run build` in `site/` with `SUPABASE_URL` and the key set inline to the dev project | U4, U5 |
| No gym file | `git grep -nE "gyms(\.generated)?\.json"` finds only plan history | U8 |
| Code review | `/ce-code-review` on the branch, mandatory (safety-critical) | whole release |

## Definition of Done

- Every gate passes.
- `0020` and its tests pass on a throwaway Postgres, and `0019`'s tests still pass.
- No script, page or test reads a gym list file.
- `APP_MAP_LIVE` is `false`.
- The docs describe the table as the only source, with the rollout below.
- Code review is done and its findings are settled.
- No leftover code from abandoned approaches is in the diff.

## Operational Notes

**2a's rollout:** merge the PR (the app redeploys with no change), then deploy the site from latest `main` with `npx vercel deploy --cwd site --prod --yes` from the repo root and check `/gyms`, a country, a city and a gym page.

**2b's rollout**, in this order. Merging redeploys the app (`boardly`) without `/gyms.json`, which nothing reads; the site deploys only by hand.

1. **Pre-check:** in the SQL Editor, run `0020`'s checks as a select against the live table; every row must pass.
2. **Apply `0020`** in the SQL Editor; in the table editor, try deleting a gym and changing a slug, and confirm both are refused.
3. **Site variables:** add `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` to `boardhang-site` for Production, the key as sensitive.
4. **Merge** the PR.
5. **Deploy the site** from latest `main` with `npx vercel deploy --cwd site --prod --yes` from the repo root (see `site/CLAUDE.md`); check a confirmed gym's page, a closed gym's page and the sitemap.
6. **First backup:** run the backup workflow by hand; check the branch holds the export and no Vercel deployment started.

### Risks

| Risk | Mitigation |
| --- | --- |
| A refresh during a Supabase outage turns pages into errors | KTD3: a throw keeps the stale page; Vercel retries after 30 seconds |
| The service-role key leaks into a browser bundle | `server-only` import, no `NEXT_PUBLIC_` name, components get plain objects (U4 test) |
| The legacy `service_role` key stops working in early 2027 | Deferred: move site, scripts and workflow to an `sb_secret_…` key before then |
| A typo in the table editor reaches the site within a day | U2's checks refuse malformed values; the nightly backup shows and restores the old value |
| The backup branch triggers Vercel builds nightly | U7 confirms on the first push and switches deployments off for that branch |
