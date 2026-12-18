---
title: Gym Instagram Handles - Plan
type: feat
date: 2026-12-16
artifact_contract: ce-unified-plan/v1
artifact_readiness: implementation-ready
product_contract_source: ce-plan-bootstrap
execution: code
---

# Gym Instagram Handles - Plan

## Goal Capsule

- **Objective:** Give each gym in the directory an optional Instagram handle, show it as a link on the site's gym page and the app's gym sheet, and fill it only for gyms whose own website links to that profile.
- **Authority:** The owner's decisions of 2026-12-16, recorded in the Product Contract, win over this plan's technical choices. Where both are silent, this plan decides.
- **Tier:** Safety-critical (`AGENTS.md`): it edits `supabase/migrations/0019_gyms.sql`. Plan test-first, review is mandatory, run at maximum effort.
- **Hard limits:** No handle is written without the evidence in R5, and none before the owner has seen the list of them. No handle set by hand is overwritten. Nothing is applied to the hosted database, merged or deployed without the owner's say. No history of a pushed branch is rewritten. iOS is out of scope.
- **Stop and ask when:** the hosted database turns out to have a `gyms` table; the merge in U7 cannot keep both branches' behaviour in a file; or a rule in R5 cannot be checked from the pages a site serves.
- **Branch and PR:** `feat/gym-several-boards`, draft PR 222, in its own worktree (`.claude/worktrees/feat-gym-several-boards`). The owner chose this on 2026-12-16: that branch reshaped the gym record, and its version of `0019_gyms.sql` is the one that is applied. This plan file is written on `feat/gym-setup-reports` and reaches that branch through U7.
- **Tail:** the implementer commits per unit and pushes to draft PR 222 when the owner says. The owner scans the proposed handles before they are taken, goes through the rows left unmarked, and applies the migration with the rest of the stack's rollout.

---

## Product Contract

### Summary

A gym gets a nullable `instagram` field beside `website`, holding the bare handle.
The site's gym page and the app's gym sheet show it as an "@handle" link to the profile.
A new finder reads each gym's website from the list and proposes a handle only when the gym's own page links to exactly one Instagram profile that resembles the gym's name.
The work is built on the several-boards branch, which is first brought up to date with the gym data added since it was cut.

### Problem Frame

Climbers look a gym up on Instagram to see the wall, the setting and the opening hours; many small gyms keep Instagram more current than their site.
The address run left 187 handles in a review sheet, but that column cannot be trusted as it stands.
Some came from OpenStreetMap tags, the rest are the first Instagram link on a page, and the page belonged to the matched place, which was the wrong business for several gyms (The Wimbledon Club for The Boardroom Wimbledon).
A chain's site can also link several accounts: 9 Degrees Enoggera in Brisbane got `9degreessydney`.

Two branches now hold gym work.
`feat/gym-several-boards` left `feat/gym-setup-reports` at commit `07577b6` and replaced four fields of every gym with a `boards` list, in the list, the table, the scripts, the app and the site.
`feat/gym-setup-reports` has since gained seven commits: two added gyms, the address finder, 139 addresses, the renames, 64 moved pins and eight closures.

### Requirements

**The field**

- R1. A gym has an optional Instagram handle: null when unknown, otherwise the account name with no "@" and no URL.
- R2. The handle is a file-owned field: edited in `gym-data/gyms.json`, pushed to the `gyms` table, and never edited in the app.
- R3. The list's validation and the table refuse a value that is not a plain handle. The app and the site never build a link from one.

**Where it shows**

- R4. The site's gym page and the app's gym sheet show "@handle" as a link to `https://www.instagram.com/{handle}/`, and show nothing when the handle is null.

**Which handles are taken**

- R5. A handle is proposed with a yes only when all of these hold:
  - the gym has a `website` in the list, and it is not a page on a social network or link hub;
  - the page answers from the listed host, with no redirect to another site;
  - that page links to the profile, and it is the only Instagram profile on the pages read;
  - the handle resembles the gym's name, once the words that only say what a place is are set aside.
- R6. Every other gym with a website and no handle is listed in the finder's sheet with what was found and no yes, for the owner to decide.
- R7. Taking a sheet is a dry run until `--apply`, writes only yes rows, and stops without writing when a yes row names a gym that already has another handle.
- R8. The handles in `gym-data/address-review.csv` are not loaded as they are.
- R9. The owner sees every proposed handle with its gym, city and the page it was found on before any is written to the list.

**Bringing the branches together**

- R10. `feat/gym-several-boards` holds every gym, address, name, pin and closure of `feat/gym-setup-reports`, in the `boards` shape, before the field is added.

### Acceptance Examples

- AE1. A gym whose page links `instagram.com/blocschmiede` in its footer and nothing else: yes, `blocschmiede`.
- AE2. A chain page that links `9degreessydney` and `9degreesbrisbane`: no yes; the row lists both.
- AE3. A gym with a handle in the old sheet and no `website` in the list: not in the finder's sheet at all.
- AE4. A gym whose `website` is a Facebook page: listed, no yes, "website is not the gym's own site".
- AE5. A site whose only Instagram link is its web designer's account, `studio_pixel`: no yes, "handle does not resemble the name".
- AE6. A page that links only to a post (`instagram.com/p/…`), a share button or the embed script: no handle found.
- AE7. A gym named "Granite Climbing" whose page links only `moonclimbing`: no yes; "climbing" alone is not a resemblance.
- AE8. A gym whose listed website redirects to another domain that links one profile: no yes, "website redirects to another site".
- AE9. A gym whose own page links nothing, while another location's page on the same site links one profile: no yes; the row lists the handle and the page.
- AE10. A board inside a host institution, Lindseth Climbing Center on `scl.cornell.edu`, whose page links only `cornellstudents`: no yes.

### Scope Boundaries

- No embedded posts, photos or follower counts; a link only.
- No Instagram field in the app's gym-reporting flow, and no way for a climber to send a handle.
- No `sameAs` structured data on the site's gym page.
- No lookup of handles by searching Instagram or the web: the gym's own page is the only evidence.
- No change to what the several-boards branch does; U7 only brings it the newer data and the address finder.

#### Deferred to Follow-Up Work

- Filling `website` for the 530 or so gyms that have none, which is what limits how many handles can be found.
- A way for the sheet to remember "the owner looked, this gym has no Instagram", so a later run does not list it again.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **Bare handle, one shape everywhere.** Stored lower case, matching `^[a-z0-9_]([a-z0-9._]{0,28}[a-z0-9_])?$`: Instagram's characters, at most 30, no dot at either end. The site and the app build a link from it, so a fixed character set is what keeps a bad row from becoming another URL. Python checks it with a full match, because `$` alone lets a trailing newline through there and the table would then refuse the push.
- KTD2. **The finder reads the list's `website`, not the old sheet.** `scripts/find_gym_addresses.py` filled its `instagram` column from OpenStreetMap tags first and otherwise from the first Instagram link on the matched place's pages. Neither meets R5.
- KTD3. **Every profile on the pages read is collected; only the gym's own page can earn a yes.** A new collector takes a profile from a URL whose host is exactly `instagram.com` or `www.instagram.com`, reads the escaped form `instagram.com\/name` too, and skips `embed.js`, `_u` and the non-profile paths in `_NOT_HANDLES`. The address script's `instagram_handle` returns the first match only and has no host boundary, so it would read `cdninstagram.com/vp/…` as a profile. A yes needs the handle on the listed page and no second profile on that page or the contact pages. The contact-page picker follows links named "locations" and "visit", which on a chain's site are the other locations' pages.
- KTD4. **The column goes into the several-boards `0019_gyms.sql`, not a new migration.** That file is the one applied to the hosted project, and the project has no `gyms` table (checked 2026-12-16: PostgREST answers `PGRST205` for `public.gyms`). U2 repeats the check before editing, and the PR's rollout preconditions name it.
- KTD5. **Its own script and sheet.** `scripts/find_gym_instagram.py` with `find` and `take`, importing the page fetch and the cache from the address script. The address `take` treats a yes with no address as an error, so one sheet for both would bend that rule.
- KTD6. **A chain's shared account is accepted only from the gym's own page.** When a location's page links one profile and it is the brand's, that is the account the gym points to. When the page links the brand's and its own, the row goes to the owner.
- KTD7. **Resemblance is to the name.** Fold the handle and the gym's name to lower-case letters and digits with no spaces, after dropping the address script's `GENERIC_NAME_WORDS` from both. A yes needs a shared run of at least four characters. The site's domain may stand in for the name only when the domain itself resembles the name by the same rule. U6 may change the rule only by adding a U5 test for the case first.
- KTD8. **Merge, not rebase, to bring the branches together.** `feat/gym-several-boards` is pushed and has 14 commits; a rebase would replay the list's every-line conflict several times and need a force push. One merge of `feat/gym-setup-reports` resolves it once.
- KTD9. **The merged list is converted, not hand-merged.** Take the newer branch's `gym-data/gyms.json`, turn each gym's four setup fields into a `boards` list as commit `77f493d` did, then give `gym-0334` its two boards as commit `a05073f` did. Projected back to the old keys, the result must equal the newer branch's file byte for byte, apart from `gym-0334`.
- KTD10. **The app guards the link where it is built.** The helper that makes the profile URL returns nothing for a handle outside KTD1's shape, so a bad value from the published file, a saved list or a live row shows no link. The file check is not tightened: it does not check `website` either, and one bad handle should not cost the whole list.
- KTD11. **A fresh cache, and failed pages are read again.** The address run's cache keeps an empty answer for a site that timed out once. The finder starts its own cache folder and fetches again any page cached empty.

### High-Level Technical Design

```mermaid
flowchart TD
    A[gym in gyms.json, no handle yet] --> B{has a website?}
    B -- no --> X[not in the sheet]
    B -- yes --> C{social network or link hub?}
    C -- yes --> N1[row, no yes: not the gym's own site]
    C -- no --> D[read the listed page and its contact pages]
    D --> R{answered from the listed host?}
    R -- no --> N5[row, no yes: redirects to another site, or did not answer]
    R -- yes --> E{Instagram profiles on the pages read}
    E -- none --> N2[row, no yes: no profile linked]
    E -- several --> N3[row, no yes: lists them all]
    E -- one, not on the listed page --> N6[row, no yes: found on another page]
    E -- one, on the listed page --> F{resembles the gym's name?}
    F -- no --> N4[row, no yes: does not resemble the name]
    F -- yes --> Y[row with yes]
    Y --> O[owner scans the yes rows]
    O --> T[take --apply writes instagram on gyms that have none]
```

The field then travels the road `website` takes: `gym-data/gyms.json` → `scripts/sync_gyms.py push` → the `gyms` table → the app's live read; and `scripts/publish_gym_data.py` → `site/lib/gyms.generated.json` and `web/public/gyms.json`.

### Risks & Dependencies

- **The merge loses a behaviour of one branch.** Both branches changed `docs/gym-directory.md`, `gym-data/README.md` and the three data files, and the address finder's tests build records in the old shape. U7's checks are the conversion proof of KTD9 and every suite green on the merged branch.
- **A gym's own page links one profile that is not the gym's.** The resemblance rule catches a designer's, a sponsor's or a host institution's account; a lookalike name would pass. R9 puts every proposed handle in front of the owner with its source page.
- **The app selects a column the table lacks.** `web/src/gyms/gymsStore.ts` names its columns, and PostgREST rejects an unknown one; the app would then stay on the static file without saying so. The table is created from the edited 0019, so both arrive together; KTD4's check covers the case where they would not.
- **A saved list from before the change.** `instagram` is optional in the app's saved last-good list, so an old one still reads; no version bump.
- **Pages that give nothing.** A site that builds its footer in JavaScript, or answers with a bot check, reads as "no profile linked". Such gyms land in the owner's rows; the runbook says so.
- **Depends on** Docker for `supabase/migrations/tests/run_rls_test.sh`, and Node 22 for the web tests.

---

## Implementation Units

Order: U7 first, then U1, then U2 to U5 in any order, then U6.

### U7. Bring several-boards up to date

**Goal:** `feat/gym-several-boards` holds everything on `feat/gym-setup-reports`, in its own record shape.

**Requirements:** R10.

**Dependencies:** none.

**Files:**
- `gym-data/gyms.json`, `site/lib/gyms.generated.json`, `web/public/gyms.json`
- `scripts/find_gym_addresses.py`, `scripts/tests/test_find_gym_addresses.py`
- `docs/gym-directory.md`, `gym-data/README.md`
- any other file the merge marks

**Approach:** In the several-boards worktree, with a clean tree, merge `feat/gym-setup-reports` (KTD8). Resolve the list by conversion (KTD9) and publish both copies from it. In the two documents keep the several-boards text and add the newer branch's "Fill in addresses" runbook and the OpenStreetMap credit. Move the address finder's test fixtures to the `boards` shape; the script reads and writes through `gym_lib`, so its own code should need no change.

**Execution note:** Write the conversion check first: project the converted list back to the old keys and compare it with the newer branch's file.

**Patterns to follow:** commit `77f493d` for the conversion and its byte-for-byte proof; commit `a05073f` for `gym-0334`.

**Test scenarios:**
- Integration: the converted list projected to the old keys equals `gym-data/gyms.json` of `feat/gym-setup-reports` byte for byte, apart from `gym-0334`.
- Integration: the list has 682 gyms and the same count per state as the newer branch; a closed gym has an empty `boards` list; `gym-0334` has its two boards.
- Happy path: a gym the newer branch confirmed with one board (Boulders Amager) has a list of one confirmed board.
- Regression: the address finder's `take` still puts an address and a website on a gym in the new shape and still refuses to overwrite one.

**Verification:** the script tests, `run_rls_test.sh`, and the web and site suites and builds pass on the merged branch; both copies are fresh per the publish tests.

### U1. The record shape: `instagram` on every gym

**Goal:** The list carries the field, validates it, and every gym has the key with `null`.

**Requirements:** R1, R3.

**Dependencies:** U7.

**Files:**
- `scripts/gym_lib.py` (`GYM_KEYS`, `new_gym`, `validate`)
- `gym-data/gyms.json`, `site/lib/gyms.generated.json`
- `scripts/tests/test_gym_lib.py`
- fixtures that build whole records: `scripts/tests/test_confirm_gyms.py`, `scripts/tests/test_gym_admin.py`, `scripts/tests/test_sync_gyms.py`, `scripts/tests/test_publish_gym_data.py`, `scripts/tests/test_find_gym_addresses.py`
- `docs/gym-directory.md` (the fields table and the file-owned list)

**Approach:** Add `instagram` after `website` in `GYM_KEYS`. Validation: null, or text that fully matches KTD1's pattern. Rewrite the list through `write_gyms` so every line gains `"instagram": null` and nothing else changes, then publish: the site copy carries every key, so it changes in the same commit, and the app copy drops nulls and does not.

**Execution note:** Write the validation tests first; the key list is strict, so every fixture fails until it has the key.

**Patterns to follow:** the `address`/`website` block in `validate`.

**Test scenarios:**
- Happy path: `"blocschmiede"`, `"_bloc.schmiede_"`, a one-character and a 30-character handle validate; so does `null`.
- Error path: `"@blocschmiede"`, `"https://instagram.com/blocschmiede"`, `"Bloc Schmiede"`, `""`, `"BlocSchmiede"`, `"."`, `".."`, `"name."`, `"blocschmiede\n"`, a 31-character name and a number are each rejected with a sentence naming the gym.
- Edge case: a record with no `instagram` key is "wrong keys", as for any missing key.
- Integration: the list validates, and its diff is the new key on every line and no other change.

**Verification:** the script tests pass, including the one that compares the committed copies with a fresh build.

### U2. The table column and the push

**Goal:** The `gyms` table holds the handle and the push carries it.

**Requirements:** R2, R3.

**Dependencies:** U1.

**Files:**
- `supabase/migrations/0019_gyms.sql`
- `supabase/migrations/tests/0019_gyms_rls.sql`
- `scripts/sync_gyms.py` (`FILE_OWNED`)
- `scripts/tests/test_sync_gyms.py`, `scripts/tests/catalog_fakes.py`
- `docs/gym-directory.md` (the database section and the rollout preconditions)

**Approach:** Confirm again that the hosted project has no `gyms` table (KTD4). Add `instagram text` after `website` in `create table public.gyms`, with a named check for KTD1's pattern beside `gyms_boards_valid`. Add the column to `FILE_OWNED` so push inserts and updates it and pull leaves it to the file. The script tests' fake table learns the column. Read is already granted on the whole table.

**Execution note:** Start with the failing assertions in `0019_gyms_rls.sql`: the expected-columns list, and an insert of a bad handle that must be refused.

**Patterns to follow:** the `website` column, the `gyms_boards_valid` check and the test's column list, all in the several-boards versions of those files.

**Test scenarios:**
- Happy path: the table has `instagram`, text, nullable; a row with `blocschmiede` inserts as the service role.
- Error path: a row with `@blocschmiede`, with a URL, with an upper-case handle and with `..` is refused by the check.
- Integration: `anon` selects `instagram` on a gym that is not closed and sees no closed gym, as for `website`; `anon` cannot update it.
- Integration: the file's guard against the one-board shape still stops on a `gyms` table without `boards`.
- Push: a gym whose file handle differs from the table's is listed as a change and updated; a gym missing from the table is inserted with its handle; pull does not write `instagram` into the file.

**Verification:** `run_rls_test.sh` exits 0 and the sync tests pass.

### U3. The app: read it and show it on the gym sheet

**Goal:** The app's copy carries the handle and the gym sheet links to the profile.

**Requirements:** R3, R4.

**Dependencies:** U1.

**Files:**
- `scripts/publish_gym_data.py` (`WEB_KEYS`), `scripts/tests/test_publish_gym_data.py`
- `web/public/gyms.json`
- `web/src/gyms/gymsStore.ts`, `web/src/gyms/gymsStore.test.ts`, `web/src/gyms/gymData.test.ts`
- `web/src/gyms/gymLinks.ts`
- `web/src/gyms/GymSheet.tsx`, `web/src/gyms/GymSheet.test.tsx`
- `docs/gym-directory.md` (the sheet's description)

**Approach:** Add `instagram` to `WEB_KEYS` after `website`. In the store: `instagram?: string` on `Gym`, the column in `COLUMNS`, and in `toGym` the value set between `website` and `led` so a live gym and a file gym serialize alike. A helper in `gymLinks.ts` builds the profile URL and returns nothing for a handle outside KTD1's shape (KTD10). The sheet shows "@handle" under the website link, opening in a new tab with `rel="noreferrer"`, in the website link's style and with no brand icon.

**Patterns to follow:** the `website` handling in `toGym` and in the publish script's app record; the website link in `GymSheet.tsx`.

**Test scenarios:**
- Happy path: a live row with `instagram: "blocschmiede"` maps to a gym with that handle; the sheet shows "@blocschmiede" linking to `https://www.instagram.com/blocschmiede/`.
- Edge case: a row or file record with no handle, null or `""` gives a gym with no Instagram link.
- Error path: a gym whose handle is `"x/../evil"`, `"@name"` or `"Name"`, from a live row, the published file or a saved list, shows no Instagram link, and the rest of the sheet renders.
- Edge case: a saved last-good list without the field still loads.
- Integration: the same gym read from the file and from a live row serializes to the same text.
- Publish: the app copy has `instagram` only on gyms that have one, and a closed gym is still left out.

**Verification:** `npm run test -- src/gyms`, `npm run build` and `npm run lint` pass in `web/`.

### U4. The site: the gym page

**Goal:** The site's gym page shows the handle.

**Requirements:** R4.

**Dependencies:** U1.

**Files:**
- `site/lib/gyms.ts`, `site/lib/gyms.test.ts`, `site/lib/gym-indexing.test.ts`
- `site/app/gyms/[country]/[city]/[gym]/page.tsx`, `site/components/gym-parts.tsx`, `site/lib/gym-pages.test.tsx`
- `docs/gym-directory.md` (the gym page's description)

**Approach:** `instagram: string | null` on the site's `Gym`. The page's details list gains an "Instagram" row after "Website", linking "@handle" with `rel="nofollow noopener"`. The list renders when any of address, website or handle is present. The site builds the link through one helper that applies KTD1's shape.

**Patterns to follow:** the "Website" row, where the several-boards version of the page renders it.

**Test scenarios:**
- Happy path: a gym with a handle renders an "Instagram" row linking to the profile.
- Edge case: a gym with a handle and neither address nor website still renders the list, with that one row.
- Edge case: a gym with no handle renders no "Instagram" row; a gym with none of the three renders no list.
- Error path: a record whose handle is not a plain handle renders no "Instagram" row.

**Verification:** `npm run test`, `npm run build` and `npm run lint` pass in `site/`.

### U5. The finder and its sheet

**Goal:** A script that proposes handles under R5 and takes the reviewed sheet.

**Requirements:** R5, R6, R7, R8; AE1–AE10.

**Dependencies:** U1.

**Files:**
- `scripts/find_gym_instagram.py` (new)
- `scripts/tests/test_find_gym_instagram.py` (new)
- `scripts/find_gym_addresses.py` (only if a helper must be made importable; behaviour unchanged)
- `docs/gym-directory.md` (a "Fill in Instagram handles" runbook section)

**Approach:** `find --cache DIR --sheet SHEET.csv` walks the gyms that have a `website` and no `instagram`, follows the flow in the design above, and writes one row per gym: id, IMPORT?, name, city, country, website, handle, every handle found with its page, and a note. The social and link-hub hosts are a named list in the script, starting with facebook.com, instagram.com, linktr.ee, linkin.bio, beacons.ai and taplink. "The listed host" ignores a leading `www.`. `take SHEET.csv [--apply]` mirrors the address `take`. The network and the cache stay behind the seams the address script uses, so the judging is tested on fixed page text. The runbook says what "no profile linked" can hide (a footer built in JavaScript, a bot check) and that a failed page is read again on the next run.

**Execution note:** Implement the collector and the judging test-first from AE1–AE10, then wire the network.

**Patterns to follow:** `judge`, `read_site`, `Cache`, `write_sheet`, `read_sheet`, `plan_take` and `take` in `scripts/find_gym_addresses.py`, and its tests' way of feeding page text without the network.

**Test scenarios:**
- Covers AE1. One profile link on the listed page, resembling the name: yes with that handle, lower-cased.
- Covers AE2. Two distinct profiles: no yes, both listed.
- Covers AE3. A gym with no website is absent from the sheet; a gym that already has a handle is absent too.
- Covers AE4. A website on a host in the social and link-hub list: no yes, with the note.
- Covers AE5 / AE7 / AE10. One profile that shares no four-character run with the name once the generic words are dropped: no yes. A name and a handle that share only "climbing" or "boulder": no yes.
- Covers AE6. Only `/p/…`, `/reel/…`, `/explore/…`, share links or `embed.js`: no handle found.
- Covers AE8. The fetch ends on another host: no yes, with the note; `www.` against the bare host is the same host.
- Covers AE9. The only profile is on a contact page and not on the listed page: no yes; the row names the handle and the page.
- Edge case: the same profile linked as `Instagram.com/BlocSchmiede/`, with `?hl=en`, with a trailing dot and as `instagram.com\/blocschmiede` counts as one handle.
- Edge case: a page with one profile link, the embed script and a `cdninstagram.com` image URL counts as one handle.
- Edge case: the domain stands in for the name only when the two resemble each other; a gym on a host institution's domain cannot earn a yes through the domain.
- Error path: the site does not answer: a row with no yes and "site did not answer"; a page cached empty is fetched again.
- Take: a yes row sets the handle on a gym that has none; a yes row with an empty or malformed handle is a problem and nothing is written; a yes row for a gym with another handle stops the take; a yes row for an unknown gym id stops it; without `--apply` the file is untouched.

**Verification:** the script tests pass with no network, and a dry `take` of a hand-made sheet prints the changes it would make.

### U6. The first run

**Goal:** The owner has the proposed handles to scan, and after the owner's go the list holds them.

**Requirements:** R5, R6, R8, R9.

**Dependencies:** U3, U4, U5.

**Files:**
- `gym-data/gyms.json`, `site/lib/gyms.generated.json`, `web/public/gyms.json`
- `gym-data/README.md` (where the handles come from)

**Approach:** Run `find` over the list with a fresh cache. For each yes row, open the named page and confirm the link sits in the site's own header, footer or contact block, and not in an embedded feed, a partner list or another location's block; clear the yes where it does not. Hand the owner the yes rows as a list of gym, city, handle and page, and the count of rows left unmarked. After the owner's go, `take --apply` and publish the copies. If the run shows the resemblance rule passing a wrong handle or refusing many right ones, change it under KTD7's condition and run again. The sheet stays out of git, as the address sheet does.

**Test expectation:** none -- a data run; the list's validation and the copies' freshness tests are the proof.

**Verification:** every handle in the list is on a gym with a website and was in the list the owner saw; the script, web and site tests pass on the new data.

---

## Verification Contract

- `python3 -m unittest discover -s scripts/tests -p 'test_*.py'` passes.
- `supabase/migrations/tests/run_rls_test.sh` exits 0. It needs Docker and removes its containers with their volumes.
- In `web/`, on Node 22 with `web/.env` present: `npm run test -- src/gyms`, `npm run build` (the `tsc -b` typecheck) and `npm run lint`. No Prettier.
- In `site/`: `npm run test`, `npm run build` and `npm run lint`.
- By eye: one gym with a handle on the site's gym page and in the app's gym sheet, in a browser, and one gym without.
- Review: `/ce-code-review` on the branch before the PR is marked ready; mandatory for this tier.

## Definition of Done

- R1–R10 hold, and each acceptance example has a passing test.
- `feat/gym-several-boards` contains `feat/gym-setup-reports`, with the conversion proof of KTD9 recorded in the merge commit's message.
- `docs/gym-directory.md` describes the field, the finder and its runbook in the commits that add them.
- No handle in `gym-data/gyms.json` is on a gym without a website, and none was written before the owner saw it.
- The address script's behaviour is unchanged.
- No experimental code or unused helper is left in the diff, and no sheet or cache is committed.
- The hosted database is untouched, and no pushed history was rewritten.
