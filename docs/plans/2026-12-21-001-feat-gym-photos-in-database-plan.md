---
title: Gym Photos In The Database - Plan
type: feat
date: 2026-12-21
deepened: 2026-12-21
artifact_contract: ce-unified-plan/v1
artifact_readiness: implementation-ready
product_contract_source: ce-plan-bootstrap
execution: code
---

# Gym Photos In The Database - Plan

## Goal Capsule

- **Objective:** Gym photos move out of the content site's code and into Supabase, so the owner adds or removes a photo with one script command and no pull request or site deploy.
- **Authority:** The owner's decisions in the Product Contract come first, then this plan, then the repo's conventions (`AGENTS.md`, `docs/gym-directory.md`). Where the plan and the code disagree on a detail, the code's existing pattern wins and the plan is corrected.
- **Execution profile:** Two pull requests. The database side (U1 to U7) is the safety-critical tier: test-first, maximum care, mandatory review. The site switch (U8, U9) is the standard tier.
- **Stop conditions:** Stop and ask the owner before each of these, every time: applying the migration to a hosted project, running any photo command with `--apply` against production, creating the private backup repository or its access key, merging a pull request, and deploying the site. Stop if the dev project is paused or cannot be given the gym tables, and if the dev proof contradicts a Key Technical Decision.
- **Tail ownership:** The owner applies migrations in the Supabase SQL editor and approves each production step. The implementer prepares every command and checks its result.

---

## Product Contract

### Summary

Gym photo files go into a public Supabase Storage bucket and the list of photos goes into a database table tied to each gym. The owner adds or removes a photo with a command of `scripts/gym_admin.py`, which prepares the file and strips its location data. The site reads the photos together with the gyms and shows a change at the gym page's next daily refresh. A nightly job copies the list and the files to a private GitHub repository. The ten photos the site has today are carried over, and the old files and code list are removed.

### Problem Frame

A gym photo is a file in `site/public/gym-photos/` plus an entry in the hand-kept `GYM_PHOTOS` list in `site/lib/gym-photos.ts`. Adding one photo therefore takes a branch, a pull request, a merge and a manual site deploy, and the file has to be resized and cleaned of location data by hand each time. Everything else about a gym already lives in the `gyms` table and reaches the site without a deploy. Photos are the one part of the gym directory that does not follow the rule that the database is the only source of gym data.

### Requirements

**Where photos live**

- R1. Photo files live in a public Supabase Storage bucket, and the photo list (gym, file, description, credit, order) lives in a database table tied to the gym.
- R2. Only the owner can add, change or remove a photo. Climbers and gym owners cannot upload one from the app or the site.
- R3. A stored file's name never comes to hold different content.

**Adding and removing**

- R4. One command adds a photo to a gym: it prepares the file (upright, at most 2000 pixels on its long side, no place, date or camera data), uploads it, and records its description, optional credit and order. It is a dry run until `--apply`.
- R5. A file that still carries such data, or breaks the size or type limits, is never uploaded.
- R6. One command removes a photo's list entry and its file, and a listing shows a gym's photos and any leftover on either side.
- R7. An add or a remove that stopped halfway finishes when the same command is run again.

**The site**

- R8. A gym page shows the gym's photos from the table with today's look and rules: the order given, credits underneath, a lone photo as wide as the page, none for a closed gym, none in a list of gyms.
- R9. Adding or removing a photo needs no pull request and no deploy. The change shows when the gym page is next rebuilt. A rebuild starts with the first visit after the page's day ends and can read a gym list up to a day old, so a change can take two days and two visits to show.
- R10. The app (the PWA) does not show photos.

**Backup**

- R11. A nightly job copies the photo list and the image files to a private GitHub repository. The public backup branch holds no photos.
- R12. A failed photo backup shows as a failed run and does not stop the backup of the gym list.

**Carry-over**

- R13. The ten photos of nine gyms that the site has today are carried over with their descriptions and order. The old files, the code list and the checks tied to them are then removed.

**Rules that stay**

- R14. Only a photo we took, or one whose owner has said we may show it, is added. A photo that is not ours carries a credit. A photo in which a person can be recognised is left out unless they have agreed.

### Scope Boundaries

- No refresh on demand: a change waits for the page's daily rebuild (the owner's call, 2026-12-20). An urgent removal is the one case that uses a deploy (see Risks).
- No upload by climbers or gym owners, and no photos in the app.
- No separate photos per board: photos stay per gym.
- No command to edit a description, credit or order. Those are corrected in the Supabase table editor, as a gym's name or address is.
- The old addresses under `/gym-photos/` on the site stop answering once the files are removed. They were live for a few days and nothing links to them.

#### Deferred to Follow-Up Work

- A refresh on demand: a protected site route that refreshes the `gyms` cache tag, called by the photo commands.
- Replacing the deprecated `priority` prop in `site/components/gym-gallery.tsx` with `preload`.
- Pinning the existing gym-list backup job's actions to commit ids, as the new photo job is.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **A child table, `gym_photos`, not a column on `gyms`.** Adding a photo then never touches the gym's row, so it cannot collide with the compare-and-set on `gyms.updated_at`, and each photo gets its own checks and foreign key. The foreign key replaces the export's old check that every photo names a gym in the table.
- KTD2. **Service role only.** The table has row-level security on, no policy, and every privilege revoked from `anon` and `authenticated`, as the report and flag logs in `supabase/migrations/0019_gyms.sql` have. The site reads with the service-role key on the server and the app does not read photos. The bucket has no `storage.objects` policy, so only the service role writes or lists, while anyone can fetch a known address.
- KTD3. **The stored name is made from the content.** An object's path is `{gym id}/{first 16 hex characters of the file's SHA-256}.jpg`. The table stores the path and the address is derived from it, as `supabase/migrations/0009_avatars.sql` does. A check requires the part before the slash to equal `gym_id` and the rest to match the name's shape, case-sensitively. A trigger refuses a change to `gym_id` or `path`. The same photo added twice to one gym is refused by the unique path.
- KTD4. **JPEG only, at most 3 MB.** The migration sets the bucket public with both limits, and sets them again when the bucket already exists, so a bucket made by hand cannot stay private or unlimited. The limits live in SQL and in Python, and a test pins them to each other.
- KTD5. **Two writes in an order that a rerun finishes.** Add uploads the object, then inserts the row. Remove deletes the row, then the object. When an upload answers that the object exists, the command fetches it through the authenticated object address, which no cache sits in front of, and checks its hash against the name before it inserts the row. Remove works from the gym and the stored name alone, so it can delete an object whose row is gone and a row whose object is gone.
- KTD6. **No third-party Python package.** The scripts are standard-library only and have no requirements file. The standard library checks a JPEG against a list of what it may contain, and cuts everything else without re-encoding. A file that is not a JPEG, is too large, is rotated by its orientation tag or carries an unknown colour profile is re-made by a small macOS helper built on ImageIO, which the owner's Mac has. Pillow was the alternative: it would be the scripts' first outside dependency, unpinned, and it needs a second package for iPhone HEIC files.
- KTD7. **The site reads photos inside the gyms request.** The request's `select` embeds `gym_photos`, so one read brings gyms and photos together. The paging, the exact-count check, the cache tag and the rule that a bad read throws stay as they are in `site/lib/gyms-source.ts`. The changed request address makes the switch deploy read fresh data. The site trusts the table's checks for a photo row and throws only when a row lacks the embed.
- KTD8. **The image host is allowed by address, from the environment.** `site/next.config.ts` builds one `images.remotePatterns` entry from `SUPABASE_URL`: https, the bare project host, the bucket's public path and no query string. A build against another project then works without a code change. The optimizer cannot be pointed at another bucket, such as `avatars`, which users can write to.
- KTD9. **A one-hour lifetime on the file, seven days on the resized copies.** On Supabase's free plan a deleted file can keep answering until its cache lifetime ends, so objects are uploaded with one hour. The site's `images.minimumCacheTTL` rises from four hours to seven days, because the Hobby plan allows 5,000 image transformations a month and each resized copy is made again when its lifetime ends. The implementer confirms the project's plan and that no other image on the site changes content under a fixed address.
- KTD10. **The photo backup is its own script and its own workflow job.** `scripts/export_gyms.py` keeps its contract of writing one file. A new job in `.github/workflows/gym-backup.yml` clones the private repository with a deploy key, runs the photo export and pushes. A photo fault then fails its own job only, and a missing key fails the job instead of skipping it.
- KTD11. **A removal deletes the row and the file at once.** A cached gym page can show an empty frame until its refresh. The runbook gives the way to refresh sooner. Keeping the file for a day would leave a removed photo fetchable, which is the worse fault.
- KTD12. **Two pull requests.** The database side lands and the photos are carried over and checked before the site reads them. The site switch then deletes the old files in the same pull request that stops using them.
- KTD13. **The dry run prepares, and `--apply` uploads only a clean file.** The dry run writes the prepared copy to a private temporary folder outside the repo and prints the exact command that uploads that copy. `--apply` refuses a file that would still need preparing. The bytes the owner looked at are then the bytes uploaded, and a rerun always produces the same stored name. This rule is the `add-photo` command's; the carry-over cuts its files itself (U6).

### High-Level Technical Design

```mermaid
flowchart TB
  owner[Owner: gym_admin.py add-photo / remove-photo] --> prep[Prepare and check the file]
  prep --> bucket[(Storage bucket gym-photos, public)]
  prep --> table[(Table gym_photos)]
  table --> read[Site: gyms request with gym_photos embedded, cached a day]
  read --> page[Gym page gallery]
  bucket --> opt[Site image optimizer]
  opt --> page
  table --> backup[Nightly job: export_gym_photos.py]
  bucket --> backup
  backup --> private[(Private GitHub repository)]
```

State after each place a command can stop, and what the rerun does:

| Command | Stopped after | State left | Rerun |
| --- | --- | --- | --- |
| `add-photo` | upload | An object with no row. The site does not show it. | The same clean file gives the same name. The object's hash is checked and the row is inserted. |
| `add-photo` | insert | Complete. | Reports the photo is already there. |
| `remove-photo` | row delete | An object with no row, still fetchable by address. | Finds no row, deletes the object. |
| `remove-photo` | object delete | Complete. | Reports there is nothing to remove. |

### Assumptions to prove on dev

These come from documentation that did not state them outright. The first three are observed on the dev project before U2's fake server is written, so the fake encodes real answers. The rest are checked before the first pull request merges.

- What Storage answers to an upload of a name that exists, and to a delete of a missing object: the status code and the body.
- What a listing of the bucket's root and of one gym's folder returns, and its page size. A listing is expected to cover one folder level only.
- The upload's cache lifetime header is accepted in the form sent, and the object's public response carries it.
- A fetched, then deleted, object stops answering within the lifetime of KTD9.
- A gym's embedded photos all arrive, whatever the 1,000-row clamp on the top-level rows.
- PostgREST answers the embed without a manual schema reload. The migration ends with a reload notice either way.
- The bucket's size and type limits also bind a service-role upload.

### Sequencing

U1 first. U2 and U3 are independent of each other. U4 needs U1, U2 and U3. U5 needs U1, U2 and U3. U6 needs U4. U7 closes the first pull request. U8 and U9 form the second, after the carry-over is checked on production.

---

## Implementation Units

### Phase 1: the database side (first pull request)

### U1. The `gym_photos` table and the `gym-photos` bucket

- **Goal:** A migration that creates the table, its checks, its privileges and the bucket, safe to run twice.
- **Requirements:** R1, R2, R3.
- **Dependencies:** none.
- **Files:** `supabase/migrations/0021_gym_photos.sql`, `supabase/migrations/tests/0021_gym_photos_rls.sql`, `supabase/migrations/tests/run_rls_test.sh`.
- **Approach:**
  - A guard block requires what 0020 added (`gyms_id_valid` and `gyms_refuse_delete`), because the path check relies on the shape of a gym id.
  - Columns: an identity id, `gym_id` referencing `public.gyms (id)` with no delete action, `path` unique, `alt`, `credit`, `position`, `created_at`. All but `credit` are not null, since a check passes on a null. `alt` is the photo's description of R4, named as the site's code names it.
  - The migration takes the next free number when it is written, 0021 today.
  - Checks: the path rule of KTD3, a non-blank `alt`, and a `credit` that is null or non-blank. "Blank" uses the same space class as 0020, and the Python row check matches it.
  - A trigger refuses a change to `gym_id` or `path`.
  - Privileges are written out in full: revoke all from `public`, `anon` and `authenticated` on the table, its sequence and the trigger function, grant all on the table and sequence to `service_role`, row-level security on with no policy.
  - The bucket is upserted into `storage.buckets` as public with the limits of KTD4.
  - The file ends with a PostgREST schema reload notice.
- **Execution note:** Write the test file first and watch it fail against a chain without 0021.
- **Patterns to follow:** The header, guard block, `if not exists` style and privilege block of `supabase/migrations/0019_gyms.sql` and `0020_gyms_identity.sql`. The identity trigger `gyms_keep_identity` and its execute revoke in 0020. The test chain of 0020 in `run_rls_test.sh`, with `stub_default_privileges.sql` first and the table kept out of the runner's grant block. The 0021 chain also loads 0008 and 0009, so the storage assertions run against the real policies and cap triggers.
- **Test scenarios:**
  - As `anon` and as `authenticated`: select, insert, update and delete on `gym_photos` each fail with permission denied, with the default-privileges stub loaded. Neither role can use the sequence or execute the trigger function.
  - As `service_role`: a valid row inserts, reads back, takes a changed `alt`, `credit` and `position`, and deletes.
  - A row for a gym id the table lacks is refused by the foreign key.
  - A null `alt`, a null `path` and a null `position` are each refused.
  - A path under another gym's id, a path with upper-case hex, with 15 hex characters, or ending `.png`, is refused. A second row with the same path is refused.
  - A blank or all-space `alt` is refused. A `credit` of the empty string is refused and a null one is accepted.
  - An update of `gym_id` or of `path` is refused, also for `service_role`.
  - The bucket row is public and carries the size and type limits. A bucket that existed beforehand as private and without limits ends public with them.
  - As `anon` and as `authenticated`: an insert, update and delete of an object in the bucket is refused, and a select sees none. A privileged insert into the bucket passes both existing cap triggers.
  - A gym with photos can still be closed and reopened, and still cannot be deleted.
  - 0021 applied without 0020 stops at the guard and creates nothing.
  - The migration applied twice leaves one table, one bucket and the same check and trigger lists.
- **Verification:** The 0021 case passes in `run_rls_test.sh`, and the 0008, 0009, 0019 and 0020 cases still pass.

### U2. Storage and delete calls in the shared script library

- **Goal:** The scripts can upload, fetch, delete and list Storage objects and delete table rows.
- **Requirements:** R4, R6, R7, R11.
- **Dependencies:** none.
- **Files:** `scripts/catalog_lib.py`, `scripts/tests/catalog_fakes.py`, `scripts/tests/test_catalog_lib_storage.py`.
- **Approach:** `sb_request` sends and parses JSON only, so the Storage calls send and return bytes through their own small path. Upload returns "created" or "exists". Delete returns "deleted" or "absent". The listing reads the bucket's root for the gym folders, then pages through each folder until a short page. A row delete returns the rows it removed. The fake server gains the Storage routes and DELETE, and can be told to fail a chosen request once.
- **Execution note:** Observe the three Storage answers on dev first (see Assumptions), and build the fake from what was observed.
- **Patterns to follow:** `table_rows`, `sb_insert` and `sb_patch` in `scripts/catalog_lib.py`. `ClampingServer` in `scripts/tests/catalog_fakes.py`.
- **Test scenarios:**
  - An upload of new bytes returns "created" and sends the content type and cache lifetime headers.
  - An upload to a name that exists returns "exists" and does not overwrite.
  - A delete of a present object returns "deleted", and of a missing one returns "absent".
  - A listing of objects under two gym folders, one of them longer than a page, returns every object.
  - A row delete returns the removed rows, and an empty list when no row matched.
  - Any other error status raises with the status and the first part of the body, and never prints the key.
- **Verification:** The new tests pass with the rest of `scripts/tests`.

### U3. The photo file rules and the macOS helper

- **Goal:** One module that decides whether a file may be uploaded, cuts everything it may not carry without re-encoding, and re-makes a file that needs it.
- **Requirements:** R3, R4, R5.
- **Dependencies:** none.
- **Files:** `scripts/gym_photo_lib.py`, `scripts/gym_photo_prepare.swift`, `scripts/tests/test_gym_photo_lib.py`, `scripts/tests/fixtures/` (small JPEG fixtures).
- **Approach:**
  - **The check works from a list of what is allowed**, not of what is refused. A clean file is a JPEG of at most 2000 pixels on its long side, within the size limit, holding only: the structural segments, a JFIF header without a thumbnail, an Adobe colour segment, and a colour profile whose hash is on a short pinned list. It has no byte after its end marker. The check walks every scan to the end marker.
  - **The cut** removes every other segment and any trailing bytes, and touches nothing else. Eight of today's ten files are already clean and two carry an Exif and a Photoshop segment. The pinned list starts with the one profile those eight share and the profile the helper writes.
  - **Preparing a file** takes one of two paths. An upright JPEG within the limits, with no profile or a pinned one, is cut. Anything else goes to the helper, which decodes the full image, never an embedded thumbnail, and writes upright sRGB pixels at no more than 2000 pixels. Its output is cut too. Every prepared file passes the check last, and a file that fails is refused.
  - **The name** is the first 16 hex characters of the clean bytes' SHA-256.
  - **The helper is launched** by its absolute system path, with an argument list, a timeout and an environment that holds no Supabase variable. Off macOS, or without it, a file that needs the helper is refused with a message that says so.
- **Patterns to follow:** The photo of `gym-0766` was prepared on 2026-12-20 by a one-off ImageIO script that is not in the repo. This sentence is the helper's specification: a thumbnail made from the full image with the transform applied, drawn into an sRGB context, written as JPEG without properties. The test fixtures are hand-built or committed under `scripts/tests/fixtures/`, never borrowed from `site/public/gym-photos/`, which U9 deletes.
- **Test scenarios:**
  - A clean, upright JPEG within the limits passes the check and is returned byte for byte.
  - An upright JPEG with an Exif segment holding a GPS block comes back with identical image data and only allowed segments.
  - One case per carrier, each cut or refused: XMP and extended XMP, IPTC in a Photoshop segment, a comment, a multi-picture segment, a content-credentials segment, a JFIF thumbnail, an unknown vendor segment, and bytes after the end marker.
  - A colour profile on the pinned list is kept. One that is not sends the file to the helper.
  - A JPEG whose long side is 2001 pixels, one over the size limit, a PNG and an empty file each fail the check with a message that names the reason.
  - A JPEG with orientation 6 is sent to the helper, not cut in place.
  - Two files with the same bytes get the same name, and one changed byte gives another name.
  - On macOS: a JPEG with orientation 6, a GPS block and a small embedded thumbnail comes back upright at full size with its width and height swapped, within 2000 pixels, and passes the check. Skipped elsewhere, and the skip is printed.
  - Without the helper available, a file that needs it is refused and nothing is written.
  - The helper's environment holds neither Supabase variable.
- **Verification:** The tests pass on the owner's Mac with the helper test run, not skipped.

### U4. The owner's photo commands

- **Goal:** `add-photo`, `remove-photo` and `photos` in the owner's gym script.
- **Requirements:** R2, R4, R5, R6, R7, R14.
- **Dependencies:** U1, U2, U3.
- **Files:** `scripts/gym_admin.py`, `scripts/gym_cli.py`, `scripts/tests/test_gym_admin.py`.
- **Approach:**
  - `add-photo GYM FILE --alt TEXT [--credit TEXT] [--lead]` follows KTD13. Its dry run prepares the file and prints the gym's name, the stored name, the pixel size, the byte size, the path of the prepared copy and the command that uploads it. It also prints the rules of R14 and whether a credit was given. The owner opens the copy and looks for people before applying. It is refused for a gym the table lacks, a closed gym, a blank description and a file that fails the check. A new photo goes after the gym's last one, or before its first with `--lead`.
  - `remove-photo GYM NAME` takes the stored name that `photos` prints, and refuses a name that does not have the stored name's shape before it calls Storage. It is allowed for a closed gym. It follows the order and rerun rule of KTD5.
  - `photos [GYM]` lists a gym's photos in order with their addresses. `photos --orphans` compares the bucket with the table and lists objects without a row and rows without an object.
  - Each photo command's first line names the Supabase project it is pointed at. `close` and `reopen` say how many photos the gym has and what happens to them.
  - The file docstring and the command list test gain the three commands.
- **Patterns to follow:** `command(name, fn, text, writes=True)`, `gym_cli.banner` and `write_one` with its `NEXT` line in `scripts/gym_admin.py`. `rest.read_service_credentials`. The rerun reasoning of `docs/solutions/design-patterns/admin-scripts-read-every-row-the-table-can-hold.md`.
- **Test scenarios:**
  - A dry run of `add-photo` uploads nothing, inserts nothing, writes the prepared copy outside the repo, and prints the stored name, sizes, the upload command, the rules of R14 and "no credit: our own photo" when `--credit` is absent.
  - `add-photo --apply` with a clean file uploads once, then inserts a row with the path, description, credit and a position after the gym's last photo. `--lead` gives a position before the first.
  - `add-photo --apply` with a file that still needs preparing writes nothing and points to the dry run.
  - `add-photo` for an unknown gym, a closed gym, a blank `--alt` or a file that fails the check writes nothing and says why.
  - The upload succeeds and the insert fails: the command exits non-zero, and a second run inserts the row without a second upload.
  - The upload answers "exists" and the stored object's hash does not match its name: the command stops and inserts nothing.
  - `add-photo` of a photo the gym already has reports it and writes nothing.
  - `remove-photo --apply` deletes the row, then the object. The row delete succeeds and the object delete fails: a second run deletes the object and reports done.
  - `remove-photo` of a row whose object is already gone deletes the row and reports done. For a name with neither, it reports there is nothing to remove.
  - `remove-photo` works for a closed gym.
  - `remove-photo` with a name of another shape, such as one holding a slash, calls nothing and says why.
  - `photos GYM` lists in position order, with ties broken by id. `photos --orphans` lists an object without a row and a row without an object, and reports none when both sides agree.
  - `close` and `reopen` of a gym with photos print the count.
  - The command list test passes with the three new names in the docstring and in `docs/gym-directory.md`.
- **Verification:** The script tests pass, and the dev proof in Operational Notes runs each command against the dev project.

### U5. The nightly photo backup

- **Goal:** A nightly job that copies the photo list and files to the private repository, apart from the gym list's backup.
- **Requirements:** R11, R12.
- **Dependencies:** U1, U2, U3 (the row check and the name rule live in `scripts/gym_photo_lib.py`).
- **Files:** `scripts/export_gym_photos.py`, `scripts/tests/test_export_gym_photos.py`, `scripts/export_gyms.py`, `scripts/tests/test_export_gyms.py`, `.github/workflows/gym-backup.yml`, `.github/gym-photo-backup/README.md`, `.github/gym-photo-backup/known_hosts`, `.github/gym-backup/README.md`.
- **Approach:**
  - **The export** reads every `gym_photos` row with paged reads, checks each row against the table's rules, and fetches every file the output folder does not hold yet. It checks each fetched file's hash against its name. It then writes `gym-photos.json`, sorted, and removes files that are no longer listed. Zero rows is a valid, empty list.
  - **It compares the bucket with the rows on every run.** An object without a row, and a row whose object is not in the bucket, are both faults, also when the backup folder already holds the file.
  - **It writes nothing and exits non-zero** on a failed read, a row that breaks a rule, a missing object, an object without a row or a hash mismatch. It has no "fewer than last time" rule, since photos can be removed.
  - **`scripts/export_gyms.py`** loses its read of `site/lib/gym-photos.ts` and the tests tied to it.
  - **The workflow** gains a second job. It clones the private repository with a deploy key held as a repository secret, copies the README in, runs the export, and commits and pushes when something changed. An empty repository is handled as the first job handles its missing branch. A missing key fails the job.
  - **Hardening of the new job:** permissions are set per job, and the photo job reads the public repository only. Its actions are pinned to commit ids and do not keep credentials. GitHub's host keys are committed and checked strictly. The deploy key is present only in the clone and push steps and the service-role key only in the export step. The log prints counts, not file names. The triggers stay the schedule and the manual run.
- **Patterns to follow:** The whole-or-nothing checks and the tests of `scripts/export_gyms.py`. The first job of `.github/workflows/gym-backup.yml`.
- **Test scenarios:**
  - A first run with three rows writes the list and three files whose hashes match their names.
  - A run with zero rows writes an empty list and no file.
  - A second run with nothing changed fetches no file and leaves the folder identical.
  - A row removed since the last run: its file is removed and the list no longer names it.
  - More rows than one page are all exported.
  - A row whose object is missing, and a file whose hash does not match its name: nothing is written, the exit is non-zero, and the message names the row.
  - An object in the bucket without a row: nothing is written and the exit is non-zero.
  - A row whose file the backup folder already holds, but whose object is gone from the bucket: nothing is written and the exit is non-zero.
  - A failed table read writes nothing.
  - `export_gyms.py` runs without `site/lib/gym-photos.ts` present, and its remaining refusals still hold.
- **Verification:** The tests pass. A manual run of the workflow on the pull request's branch, before the merge, shows both jobs green and a first commit in the private repository. That run also runs the gym list's job from the branch, whose only change on the public backup branch is its README.

### U6. Carry over the ten photos

- **Goal:** A one-off, rerunnable script that adds today's ten photos with their descriptions and order.
- **Requirements:** R13.
- **Dependencies:** U4.
- **Files:** `scripts/carry_over_gym_photos.py`, `scripts/tests/test_carry_over_gym_photos.py`.
- **Approach:** The script holds the ten entries (gym id, file, description) copied from `GYM_PHOTOS`, and writes each photo's position from its place in that list. For each file under `site/public/gym-photos/` it runs the library's cut itself, then calls the shared upload-then-insert step with that position. It is a dry run until `--apply` and skips a photo that is already there. It reports any of the nine gyms that is closed and carries its photos over all the same: the table keeps a closed gym's photos and the site shows none. Eight files are uploaded byte for byte. Two (`gym-0334/boards.jpg`, `gym-0766/board.jpg`) have their Exif and Photoshop segments cut without re-encoding, so no photo loses quality. It ends by fetching each stored file and comparing its hash with its name. Both files are deleted in U9.
- **Test scenarios:**
  - The script's entries equal the gym ids, files, descriptions and order in `site/lib/gym-photos.ts`, and no entry has a credit.
  - The stored names of all ten are pinned in the test, and eight equal the first 16 hex characters of today's files' own SHA-256.
  - A dry run writes nothing and lists ten photos for nine gyms.
  - A run that stops after four photos, then a second run, ends with ten rows and ten objects, no duplicate, and positions that follow the list.
  - `gym-0758` ends with `board.jpg` before `boards.jpg`.
  - A closed gym among the nine is reported, and its photos are carried over like the rest.
- **Verification:** On production, `photos` lists ten photos in the right order, `photos --orphans` reports none, and each fetched file's hash matches its name.

### U7. Documentation for the database side

- **Goal:** The gym directory's documentation describes the table, the bucket, the commands, the photo backup and this rollout.
- **Requirements:** R1, R2, R6, R11, R14.
- **Dependencies:** U1, U4, U5.
- **Files:** `docs/gym-directory.md`, `CONTEXT.md`.
- **Approach:** In `docs/gym-directory.md`: the file list, the database section (the table, its rules, the bucket), the commands, and the backup section with the private repository, its restore steps and the removal of the old photo check. The restore step is `add-photo` on each backed-up file, which gives the same stored name. It takes the description and credit from `gym-photos.json` and adds a gym's photos in the list's order. A closed gym is reopened, restored and closed again. The rollout of Operational Notes is added to the document's "Rollout" section as a new part, as the earlier releases were. `CONTEXT.md` names the new migration. The runbook section "Add photos of a gym" is rewritten in U9, when the site reads the table.
- **Test expectation:** none -- documentation only. The command list test of U4 covers the command names.
- **Verification:** The restore drill of the dev proof passes: a test photo is exported, removed, and restored by the written steps from the export folder alone, and its stored name, description, credit and place in the order match the list.

### Phase 2: the site switch (second pull request)

### U8. The site reads photos from the table

- **Goal:** The gym page shows photos from the embedded read and loads them from the bucket.
- **Requirements:** R8, R9.
- **Dependencies:** U1, and the carry-over of U6 checked on production.
- **Files:** `site/lib/gyms-source.ts`, `site/lib/gyms.ts`, `site/lib/gym-photos.ts`, `site/app/gyms/[country]/[city]/[gym]/page.tsx`, `site/next.config.ts`, `site/lib/gyms-source.test.ts`, `site/lib/gym-pages.test.tsx`, `site/lib/gym-photos.test.ts`.
- **Approach:** The gyms request embeds the photo columns. Each gym gains its photos, sorted by position and then id, each with the address built from `SUPABASE_URL` and the stored path. `site/lib/gym-photos.ts` keeps the shown-photo type, the credit helper and the address builder, and loses `GYM_PHOTOS`, the file type list and the lookup by gym id. The page passes the gym's photos to the gallery and still passes none for a closed gym. `site/next.config.ts` gains the image pattern of KTD8, built by a small function that a test can call, and the cache lifetime of KTD9. The builder tolerates a trailing slash, as `site/lib/gyms-source.ts` does. A production build whose address is set but gives no pattern fails, as a missing address already does. Check what part of a gym crosses to the browser for the map and the lists, and keep photos off those payloads.
- **Patterns to follow:** `gymFromRow` and the fetch fake in `site/lib/gyms-source.test.ts`. The gallery in `site/components/gym-gallery.tsx`, which does not change. The version-matched image documentation shipped with the installed `next` package.
- **Test scenarios:**
  - A row with two embedded photos in reverse position order gives the gym two photos in position order, with addresses under the bucket's public path.
  - Two photos with the same position are ordered by id.
  - A row with an empty embed gives a gym with no photos. A row without the embed key makes the read throw.
  - The gym page of a gym with one photo shows it as wide as the page, linked to its full file at the bucket address. With two it shows a strip and the count.
  - A credited photo shows its credit under the gallery, and a second photo with the same credit does not repeat it.
  - A closed gym's page shows no gallery, though the gym has photos.
  - The image pattern built from a project address allows that host's bucket path. It refuses the `avatars` bucket, a query string, another host and plain http.
  - A project address that is not https, or carries a port, a path, credentials or a wildcard, gives no pattern. So does no address at all. A trailing slash is accepted.
- **Verification:** `npm run test` and `npm run lint` pass in `site/`. A local run against the dev project, which holds enough gyms for the site's floor and one test photo, shows a gym page with its photo at phone and desktop widths. A local stand-in has an http address, so no photo renders against it.

### U9. Remove the old photos and finish the runbook

- **Goal:** The site's code holds no photo files or photo list, and the runbook describes the command.
- **Requirements:** R9, R13, R14.
- **Dependencies:** U8.
- **Files:** `site/public/gym-photos/` (removed), `site/lib/gym-photos.test.ts`, `scripts/carry_over_gym_photos.py` (removed), `scripts/tests/test_carry_over_gym_photos.py` (removed), `docs/gym-directory.md`.
- **Approach:** Delete the ten files and the on-disk checks. Rewrite "Add photos of a gym" around `add-photo`, `remove-photo` and `photos`, keeping the rules of R14. Add a section on taking a photo down: what each copy is, how long it lasts, and the steps for a removal that must be complete (see Risks). Its steps are written from what the take-down rehearsal showed (Rollout step 9). Update "The pages" to say the photos come from the table, and add the site switch to the "Rollout" part that U7 started.
- **Test expectation:** none -- removal and documentation. The tests of U8 cover the behaviour.
- **Verification:** No file under `site/` or `scripts/` names `GYM_PHOTOS` or `public/gym-photos`. After the site deploy, the page of each of the nine gyms that is open shows its photos from the bucket address.

---

## Verification Contract

| Gate | Command or check | Applies to |
| --- | --- | --- |
| Migration tests | `RLS_ONLY=0021 bash supabase/migrations/tests/run_rls_test.sh`, then the full runner | U1 |
| Script tests | `python3 -m unittest discover -s scripts/tests -p 'test_*.py'`, on macOS so the helper test runs | U2 to U6 |
| Site tests and lint | `npm run test` and `npm run lint` in `site/`, on Node 22 | U8, U9 |
| Site build | `npm run build` in `site/` against a stand-in for the table, never with the shell's production variables (`site/CLAUDE.md`). Photos do not render against a stand-in. | U8 |
| Dev proof | The assumptions, each photo command, and a restore drill from an export folder, by hand on the dev project | U1 to U5, U7 |
| Workflow proof | A manual run of the backup workflow on the first pull request's branch, both jobs green | U5 |
| Page check | A gym page with photos at phone and desktop widths, locally against the dev project before the deploy and on the staged and live site after | U8, U9 |
| Take-down rehearsal | After the site switch: a throwaway photo of our own is added, shown, removed and cleared by the runbook's steps | U9 |
| Review | `ce-code-review` on each pull request, mandatory for the first | all |

---

## Definition of Done

- Every requirement R1 to R14 is met and each unit's verification holds.
- The migration is applied to dev and production, and its test case is in the runner.
- Production holds ten photo rows and ten objects, `photos --orphans` reports none, and the page of each of the nine gyms that is open shows its photos from the bucket.
- Two scheduled runs of the backup workflow, not manual ones, are green in both jobs, and the private repository holds the list and ten files.
- One change made after the site switch, an edited description or the next photo, shows on the live gym page with no deploy by the third day, with the page visited once a day.
- The take-down rehearsal has run after the site switch, and the page, the file's address and a resized address no longer serve the throwaway photo.
- `site/public/gym-photos/`, `GYM_PHOTOS` and the carry-over script are gone.
- `docs/gym-directory.md` describes the table, the commands, the backup, the rollout and what a removal leaves behind.
- No abandoned attempt or unused helper is left in either pull request.

---

## Operational Notes

### Rollout order

1. **Dev, made ready.** Check that the dev project answers and has the `gyms` tables. If it does not, apply 0019 and 0020 there and insert at least 600 generated gyms by SQL, the fewest the site accepts in a read. Dev's service-role key is not on the owner's machine: the owner copies it from the dashboard into an untracked file, and the shell loads it into the environment from that file, so it is never typed on a command line. Both the address and the key are overridden for every dev command, and the command's first line must name the dev project before anything is applied.
2. **Dev proof.** Apply 0021 to dev. Check the assumptions, then add, list and remove a test photo, and run the restore drill. One test photo stays on dev for the site's page check in the second pull request.
3. **Production migration.** Before: the first pull request's review is finished, the SQL applied is the file at the reviewed commit, and nothing named `gym_photos` exists. The owner applies 0021 in the SQL editor. After: row-level security is on with no policy, `anon` gets permission denied on a read and on a write, the bucket is public with its limits, the count of `gyms` is unchanged, and the embedded gyms request answers.
4. **Private repository.** With the owner's approval, create the private repository and a deploy key with write access. The private half is written to a file, stored as a secret of the public repository from that file, and deleted. It is never printed.
5. **Prove the workflow, then merge the first pull request.** Run the workflow by hand on the branch: both jobs green, and a first commit with an empty list in the private repository. Then merge. The app deploys on merge and does not use photos.
6. **Carry-over.** Run the carry-over script against production, dry run first, then `--apply`. Check that the list shows ten photos over nine gyms in order, the orphans report is empty, each stored file's hash matches its name, and `anon` can neither list nor upload. Run the workflow by hand and check the private repository holds ten files.
7. **Freeze.** From the carry-over until the site deploy, no photo is added in `site/lib/gym-photos.ts`. The carry-over test fails if one is.
8. **Merge the second pull request and deploy the site in two steps.** Check `site/.vercel/project.json` names `boardhang-site`. Build a production deployment from latest `main` without moving the domain to it. On that deployment, check the nine gym pages and that a resized image answers. Then promote it. The exact CLI flags are checked against the current Vercel documentation at that point.
9. **Take-down rehearsal.** Add a throwaway photo of our own to one gym. Once its live page shows it, remove it with `remove-photo` and follow the take-down steps. Check that the page, the file's address and a resized address no longer serve it, and whether the deploy read a fresh gym list. Write the runbook's steps from what this showed.
10. **First days.** Look at the site's logs for errors that start `gyms:`, at the two next scheduled workflow runs, and after a week at the image transformation count.

### Rolling back

- **Site switch:** the first resort is to promote the previous deployment, and the second is to revert the second pull request and deploy. Both are clean only while the table still holds exactly the ten carried-over photos. After a `remove-photo`, going back would publish the removed file again from the old code. After an `add-photo`, the new photo would vanish from the site. From the first add or remove onward, fix forward.
- **Database side:** reverting the first pull request is valid only before the second merges, since afterwards the site reads the table. It removes the commands and the photo job, and `export_gyms.py` reads the code list again. The table and bucket can stay. To remove them, empty the bucket with the commands or the dashboard first, then drop the bucket and the table. The private repository, its deploy key and the secret are removed by hand.

---

## Risks

| Risk | What limits it |
| --- | --- |
| A photo removed because someone asked stays visible somewhere. | The row and file go at once. The file's address can answer for up to an hour. The gym page shows the photo until its next rebuild, up to two days, and resized copies can answer for up to seven days at addresses nothing links to. The runbook states these times and the way to clear them sooner: purge the site's caches in the Vercel dashboard, then deploy. Those steps are rehearsed on the live path after the site switch (Rollout step 9). The private repository's history keeps the file, out of public view, and the runbook gives the step that removes it from that history. The ten carried-over photos also stay in the public repository's history, where they were committed before this change. Removing one from there means rewriting that history, which the owner decides case by case. Earlier deployments of the site hold the old files too; the rehearsal checks whether their addresses answer the public. |
| A file carries location data in a place the check does not look. | The check allows a short list of contents and cuts the rest (U3), with one test per known carrier. |
| The service-role key in the shell is production's. | Every photo command names the project in its first line and is a dry run until `--apply`. The helper runs without the key in its environment. |
| A row or object is changed by hand in the Supabase dashboard. | The table refuses a changed path or gym and a null or blank description. `photos --orphans` and the nightly job both compare the bucket with the table, and report a row without an object and an object without a row. The runbook says to remove a photo with the command. |
| The image optimizer's monthly allowance runs out as photos grow. | The seven-day lifetime of KTD9. Past the limit, new sizes fail and show the description, while sizes already made keep working. |
| The deploy key or the service-role key leaks from the workflow. | Per-job permissions, pinned actions, keys present only in the steps that need them, and triggers limited to the schedule and manual runs (U5). |
| The dev proof contradicts an assumption. | It runs before the first pull request merges. The embed has a fallback: a second paged read of `gym_photos` under the same cache tag. |

---

## Sources

- The photo list, gallery and page today: `site/lib/gym-photos.ts`, `site/components/gym-gallery.tsx`, `site/app/gyms/[country]/[city]/[gym]/page.tsx`.
- The gyms read: `site/lib/gyms-source.ts`. The backup: `scripts/export_gyms.py`, `.github/workflows/gym-backup.yml`.
- Privilege pattern and its test stub: `docs/solutions/architecture-patterns/anonymous-writes-through-security-definer-functions.md`.
- Testing a migration: `docs/solutions/developer-experience/testing-supabase-rls-rpc-migrations-locally.md`.
- Write order for scripts: `docs/solutions/design-patterns/admin-scripts-read-every-row-the-table-can-hold.md`.
- Paged reads: `docs/solutions/developer-experience/paginate-supabase-rest-reads-past-the-1000-row-clamp.md`.
- Supabase Storage: uploads and the "already exists" answer (https://supabase.com/docs/guides/storage/uploads/standard-uploads, https://supabase.com/docs/guides/storage/debugging/error-codes). Removal from the CDN within about a minute is a Pro plan feature (https://supabase.com/docs/guides/storage/cdn/smart-cdn).
- Next.js images: `remotePatterns`, and the resized copy's lifetime as the longer of `minimumCacheTTL` and the source's own (https://nextjs.org/docs/app/api-reference/components/image).
- Vercel image limits on the Hobby plan: https://vercel.com/docs/image-optimization/limits-and-pricing.
