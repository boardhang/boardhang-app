# Gym Directory

A directory of climbing gyms with a MoonBoard, shown as pages on the content site
(`https://boardhang.app/gyms`) and as a map page in the app
(`https://www.boardhang.app/boards/find`). Every gym lives in one place, the `gyms` table in
Supabase: its name, place, pin and links, and which board it has. The owner edits a gym
there, in the table editor or with the owner's scripts. A climber adding a board in the app
can say which gym it is at, and the first such report becomes that gym's listed setup at
once, labelled "Reported by a climber". Anyone can flag a listed setup as wrong. The app
admin reviews flags, confirms or undoes reports, and can pause intake. No account is needed
for any of it, and nobody but the app admin can add a gym.

**What is on `main` so far:** the database, the owner's scripts, the nightly backup, and the
site's `/gyms` pages, which read the table. Gym photos have their table, their bucket, their
commands and their own backup, and the pages show them from there. The app's gym map, gym step, reporting and
flagging are not on `main` yet: the pages do not link to them (`APP_MAP_LIVE` is off, see
[Indexing and the two switches](#indexing-and-the-two-switches)). Where this doc says what
the app shows or sends, it describes what the data and the two functions are built for. The
sections on the app's screens return with the code they describe.

**Key files:** `supabase/migrations/0019_gyms.sql` (the four tables and two functions) ·
`supabase/migrations/0020_gyms_identity.sql` (what the `gyms` table refuses) ·
`supabase/migrations/0021_gym_photos.sql` (the photo table and the photo bucket) ·
`gym-data/README.md` (where the data comes from, and its credit) ·
`scripts/gym_lib.py` (record shape, board table, slugs, ids, validation, the escaping of
printed names and notes) · `scripts/gym_cli.py` (what the table scripts print the same
way) · `scripts/gym_admin.py` (the owner's tool) · `scripts/confirm_gyms.py` (confirms gyms
from a filled-in sheet) · `scripts/find_gym_addresses.py` (finds and checks addresses, takes
a reviewed sheet of them) · `scripts/find_gym_instagram.py` (the same for Instagram handles)
· `scripts/publish_board_table.py` (copies the board table into `gym-data/` and `site/`) ·
`scripts/gym_photo_lib.py` (what a photo file may hold, the cut that removes the rest, the
stored name) · `scripts/gym_photo_prepare.swift` (re-makes a photo the cut cannot clean, on
a Mac) · `scripts/catalog_lib.py` (the calls to the table and to Storage) ·
`scripts/export_gyms.py`, `scripts/export_gym_photos.py` and
`.github/workflows/gym-backup.yml` (the two nightly backups) ·
`site/lib/gyms-source.ts` (the site's read of the table) · `site/lib/boards.generated.json`
(the site's copy of the board table) · `site/app/gyms/**` (the pages) ·
`site/components/gym-*.tsx` (their shared parts and the map) · `site/lib/gyms.ts` (the
directory over the gyms read, and every link a page makes) · `site/lib/gym-indexing.ts` (the
indexing rule and the two switches) · `site/lib/gym-photos.ts` (a photo's address, and the image host the site allows) ·
`site/lib/continents.ts` (the front page's grouping).
Tests: `supabase/migrations/tests/0019_gyms_rls.sql`, `0020_gyms_identity.sql` and
`0021_gym_photos_rls.sql` (run by `run_rls_test.sh`), `scripts/tests/test_gym_lib.py`,
`test_gym_admin.py`, `test_confirm_gyms.py`, `test_find_gym_addresses.py`,
`test_find_gym_instagram.py`, `test_publish_board_table.py`, `test_export_gyms.py`,
`test_gym_photo_lib.py`, `test_catalog_lib_storage.py`, `test_export_gym_photos.py`;
`site/lib/gyms-source.test.ts` (the
read, over a fake table), `gym-pages.test.tsx` (the pages over a fixture), `gyms.test.ts`,
`gym-indexing.test.ts`, `gym-photos.test.ts`, `continents.test.ts`.

## Who is master of what

| Master | Fields | Changed by |
| --- | --- | --- |
| The table `gyms` in Supabase | Every field of a gym | The table editor and the owner's scripts (`gym_admin.py`, `confirm_gyms.py`, the address and Instagram sheets); a climber's report changes `state` and `boards` only |

| The table `gym_photos` and the bucket `gym-photos` in Supabase | A gym's photos: the files, their descriptions, credits and order | `gym_admin.py add-photo` and `remove-photo`; the table editor for a description, a credit or the order |

There is no gym list file. The nightly backup branch and the private photo backup are
copies for history, and nothing reads them. A board's `boardName` and hold-set names are not in the database; the scripts,
the site and the app take them from their board tables.

## Data flow

```
 Supabase table editor ──── name, place, pin, links ─────────────┐
 gym_admin.py, confirm_gyms.py, address and Instagram sheets ─────┤
   (service-role key, compare-and-set on updated_at)              │
 app's add-board flow ── report_gym_setup ── state, boards ───────┤
                                                                  ▼
                              gyms table (checks and triggers of 0019 and 0020)
                                   │                    │
     service-role read, paged,     │                    └─► nightly GitHub Action,
     cached for a day              ▼                        export_gyms.py ──► gym-data-backup branch
                         site/lib/gyms-source.ts ◄── board names from site/lib/boards.generated.json
                                   │
                                   ▼
                site pages and sitemap, refreshed daily
                                   │ links with a gym id
                                   ▼
            app map page /boards/find (reads the table)

 BOARDS in scripts/gym_lib.py ── publish_board_table.py ──┬─► site/lib/boards.generated.json
                                                          └─► gym-data/boards.generated.json

 app's gym sheet, add flow ── flag_gym_setup ──► gym_flags
 gym_admin.py ──► gym_reports, gym_flags, gym_report_settings

 gym_admin.py add-photo, remove-photo ──► gym_photos table and gym-photos bucket (0021)
   (the file is prepared on the owner's Mac first)        │
                                                          ├─► site: read with the gyms, shown on a gym's page
                                                          └─► nightly GitHub Action,
                                                              export_gym_photos.py ──► private repository
```

The site reads the table when it is built and again once a day, so a change made in the
table reaches the site without a deploy, usually within a day and at most two (see
[The pages](#the-pages)). It reads
with the service-role key, the only one that sees closed gyms, because a closed gym keeps
its page. One thing is left out of what the site reads: a board a climber reported for a
confirmed gym. That gym's page is indexed, so the site shows its confirmed boards only, and
the reported one reaches the site when the owner confirms it.

The scripts keep one board table, `BOARDS` in `scripts/gym_lib.py`: each board's layout id,
name, angles and the hold sets a climber can switch on and off (a set that owns no hold,
Screw-on Feet, is left out). `scripts/publish_board_table.py` writes it twice:
`site/lib/boards.generated.json`, keyed by layout id, from which the site takes board and
hold-set names (the site's deploy uploads only `site/`, so the copy is committed), and
`gym-data/boards.generated.json`, which nothing ships: it is there for an app test that
fails when the table and `web/src/board/boards.ts` differ, and that test lands with the
app's gym code. The database has its own copy of the boards and angles, written into the
SQL function `gym_setup_is_valid`: `scripts/tests/test_gym_lib.py` reads the newest
migration that defines the function and fails when its pairs and `BOARDS` differ, or when it
can no longer read them.

## The record

A gym is one row of the `gyms` table, columns in this order:

| Column | Meaning |
| --- | --- |
| `id` | `gym-0001` upward. Minted once by `gym_admin.py add-gym`, never reused, never changed. |
| `slug`, `country_slug`, `city_slug` | The gym's address on the site: `/gyms/{country_slug}/{city_slug}/{slug}`. **Frozen:** the table refuses a change. |
| `name`, `country`, `city` | What the pages show. Free to correct. |
| `lat`, `lng` | The pin. The owner's scripts write at most seven decimals (about a centimetre) and refuse more; the backup rounds to seven, so a pin typed with more in the table editor does no harm. |
| `address`, `website` | Optional, `null` when unknown. A page hides the row. `website` starts with `http://` or `https://`. |
| `instagram` | Optional, `null` when unknown. The gym's Instagram account as the bare name in lower case, with no "@" and no URL: `blocschmiede`, not `@blocschmiede` or a link to the profile. Letters, digits, `_` and `.`, at most 30 characters, no dot at either end. |
| `led` | Whether the board has LED lights, as the public list had it: `true`, `false` or `null`. Not checked by us. The site does not show it; the app's gym sheet shows a badge for `true` and for `false`. |
| `state` | `unconfirmed`, `reported`, `confirmed` or `closed`. It always agrees with `boards`. |
| `boards` | Every board the gym has, as a list. Empty for a gym without one. See [A gym's boards](#a-gyms-boards). |
| `updated_at` | Changed by every write to the row. |

What the table refuses is under [What the table refuses](#what-the-table-refuses). The
scripts, the site and the backup name the same fields in camelCase (`countrySlug`,
`citySlug`, and in a board `layoutId` and `holdSets`) and add each board's `boardName`. When
a board was reported is in the report log, not on the gym.

Because the slugs are frozen, renaming a gym or moving it to a corrected city changes the
text on its page and not its address. A gym moved to another city keeps its old `citySlug`
and stays on the old city's page; the page is named after what most of its gyms say.

### States

| State | Means | Pin | Sheet and gym page | Board filters, "Open this board" | Indexed, in sitemap |
| --- | --- | --- | --- | --- | --- |
| Not confirmed | On the list, board unknown | Hollow | "Not confirmed" note; "I climb here" in the app | No | No |
| Reported by a climber | The first climber's report | Filled | Setup, "Reported by a climber"; "Something not right? Tell us" in the app | Yes | No |
| Confirmed | Set or checked by the owner | Filled | Setup; "Something not right? Tell us" in the app | Yes | Yes |
| Closed | Gym or board gone | None | "Closed" note, on the site only | No | No |

```
not confirmed ── first climber report ──► reported ── promote ──► confirmed
not confirmed ◄── undo ────────────────── reported
not confirmed ── add-board ─────────────────────────────────────► confirmed
any state ── close ──► closed ── reopen ──► not confirmed
```

The state follows from the gym's boards, so the arrows are what the owner's commands do
to a gym with one board. With several, a command changes one board and the state follows:
`add-board` and `promote` leave the gym confirmed; `undo` and `remove-board` leave it
confirmed while a confirmed board is left, reported while only reported boards are left,
and not confirmed when the last board is gone. A climber's report of a further board never
changes the state. A flag never moves a gym between states.

A closed gym is invisible to every key but the service role's, so it is absent from the
app. A city or country whose gyms are all closed keeps its page on the site, with a sentence
saying no gym is listed there now. That page is noindex and out of the sitemap.

## The database

Migrations `supabase/migrations/0019_gyms.sql` (the four tables and the two functions),
`0020_gyms_identity.sql` (what a gym's own fields must be) and `0021_gym_photos.sql` (the
photo table and bucket, see [Gym photos](#gym-photos)). Their headers carry the reasoning;
this is the contract.

| Table | Holds | Client access |
| --- | --- | --- |
| `gyms` | One row per gym, with its `state` and `boards`, the list of every board it has. | `anon` and `authenticated` may select rows that are not closed. No write. |
| `gym_reports` | Append-only log of every accepted report: what was sent, `applied` (it became one of the gym's boards), `further` (it was added to a gym that already listed a board), `voided` (the owner undid it). | None. |
| `gym_flags` | One row per flag: every board listed at that moment (`listed_boards`), the board the flag is about (`about_layout_id`, `about_angle`), the suggested setup, the note, `resolved`. | None. |
| `gym_report_settings` | One row: `reports_open`, `flags_open`. | None. |
| `gym_photos` | One row per photo of a gym: the gym, the file's path in the bucket, the description, the credit, the place in the gym's order. | None. |

Rows in the two logs are never deleted. Their `user_id` is set to null when the account is
deleted, so the record stays and the link goes. Row level security is on for all five
tables, with one policy in total (the public read of `gyms`). The owner's scripts use the
service-role key; no policy or function reads an admin claim.

### What the table refuses

The table editor goes around every script, so the table itself holds a gym to these rules,
whoever writes: the table editor, the owner's scripts, the service role and the table
owner. A write that breaks one fails with the rule's name, and nothing changes.

| Rule | Refuses |
| --- | --- |
| `gyms_id_valid` | An `id` that is not `gym-` and four or more digits (`gym-12`). |
| `gyms_slugs_valid` | A `slug`, `country_slug` or `city_slug` that is not a plain lower-case ASCII slug: letters and digits in groups joined by single hyphens (`Foo Bar`, `foo--bar`). |
| `gyms_pin_valid` | A `lat` outside -90 to 90, a `lng` outside -180 to 180, or a pin at 0, 0 (where a failed place lookup leaves one). |
| `gyms_names_valid` | A `name`, `country` or `city` that is blank or only `?`. |
| `gyms_address_valid` | A blank `address`: it is `null` or text. |
| `gyms_website_valid` | A `website` that is not an `http://` or `https://` link without spaces (`www.x.com`). |
| `gyms_instagram_valid` | An `instagram` that is not `null` or a bare handle in the shape [the record](#the-record) allows, the same pattern `scripts/gym_lib.py` checks. The app and the site build a link from it. |
| `gyms_address_path_key` | A second gym at the same `country_slug`, `city_slug` and `slug`: two gyms never share a page. |
| `gyms_keep_identity` | A change of `id`, `slug`, `country_slug` or `city_slug`. Writing the same value back is not a change. The error names the gym and the column. |
| `gyms_refuse_delete`, `gyms_refuse_truncate` | Deleting a gym, or emptying the table. |

`gyms_instagram_valid` comes from `0019`, the rest from `0020`. The table does not limit a
pin's decimals (see [the record](#the-record)).

No gym is ever deleted. A gym that has gone is closed (`gym_admin.py close`): its page says
so, and its id stays taken. The site relies on this: it refuses a read of fewer than 600
gyms, which is sound only while the count never falls. A gym's id and slugs are its public
address, so a gym that moved to another city keeps them (see the record). To give a gym a
new address after all, close it and add it again as a new gym.

The one way around the rules is a deliberate act by the table owner in the SQL Editor:
switch the trigger off, make the one change and switch it on again at once. It is for a
genuine mistake only, such as a city misspelt when the gym was added: a changed slug
breaks every link to the old page.

```sql
alter table public.gyms disable trigger gyms_keep_identity;   -- or gyms_refuse_delete
-- the one change
alter table public.gyms enable trigger gyms_keep_identity;
```

### A gym's boards

`gyms.boards` is one JSON list on the gym's row, empty for a gym without a board. An entry
is one board at one angle:

```json
{"layout_id": 4, "angle": 25, "hold_sets": [11, 12], "state": "reported"}
```

- `state` is `reported` (a climber sent it in) or `confirmed` (the owner checked it).
- `hold_sets` is a sorted list of ids, or `null` when not known.
- The same board type at two angles is two entries. That is how a wall that tilts is listed.
- The entries are in one order: layout id rising, then angle falling. No board and angle is
  in the list twice.

Two row checks hold for every writer, the owner's scripts included:

| Check | Refuses |
| --- | --- |
| `gyms_boards_valid` | A value that is not such a list: an entry with a missing or extra key, a board or angle the app lacks, hold sets that are not sorted ids, a status other than the two, entries out of order or repeated. |
| `gyms_state_fits_boards` | A `state` that disagrees with the list, or is none of the four. |

| `state` | `boards` |
| --- | --- |
| `unconfirmed` | Empty. |
| `reported` | At least one board, none confirmed. |
| `confirmed` | At least one confirmed board. A reported one may stand next to it. |
| `closed` | Empty. |

The checks call three private functions: `gym_boards_are_valid`, `gym_state_fits_boards`
and `gym_setup_is_valid`, which holds the board and angle pairs. No client role may execute
them. A later migration replaces one only with the same arguments and only to accept more:
Postgres checks a row again on its next write, not when a function changes, so a function
that began to refuse a stored board would make that gym's next write fail.

`updated_at` changes on every write to the row, a climber's report included. A writer that
replaces the list sends the `updated_at` it read as an equality filter, so a write that
crossed another one changes no row.

### The two functions

Two `security definer` functions are the only way a client writes, and both are granted to
`anon` as well as `authenticated`. They answer with one JSON object and raise nothing a
client must tell apart.

`report_gym_setup(p_gym_id, p_device_id, p_layout_id, p_angle, p_hold_sets)`:

| `result` | Means |
| --- | --- |
| `applied` | The board is one of the gym's boards now. A gym that listed none is reported with this one. A gym that listed others keeps its state and every board it had. |
| `already_known` | The gym lists this board type, at this or another angle. Nothing changed. A log row is written with `applied` false. |
| `sign_in_needed` | The gym lists boards, none of this type, and the caller is not signed in. Nothing is written. |
| `already_sent` | This device has reported this board for this gym. |
| `limit` | Over a limit, or reports are paused. |
| `invalid` | An argument is missing or is not a board, angle or hold-set list the app supports. |
| `unknown_gym` | No such gym, or it is closed. |

`applied`, `already_known` and `sign_in_needed` carry `state` and `boards`: the gym's state
and its full list as the call ends. So does a `limit` that is about further boards. A
`limit` without a list is a general limit or a pause and says nothing about the gym.

Once the arguments, the pause switch, "already sent" and the general limits have passed,
what the gym lists decides:

| The gym | The caller | Answer |
| --- | --- | --- |
| Does not exist, or is closed | Anyone | `unknown_gym` |
| Lists no board | Anyone | `applied` |
| Lists this board type, at any angle | Anyone | `already_known` |
| Lists boards, none of this type | Not signed in | `sign_in_needed` |
| Lists boards, none of this type | Signed in, over a further-board limit | `limit` |
| Lists boards, none of this type | Signed in | `applied` |

`flag_gym_setup(p_gym_id, p_device_id, p_layout_id, p_angle, p_hold_sets, p_note,
p_about_layout_id, p_about_angle)`, where everything after the device id is optional:

| `result` | Means |
| --- | --- |
| `sent` | Stored, open, with every board the gym lists. The gym is not changed. |
| `already_sent` | This device has flagged this gym. |
| `limit` | Over a limit, or flags are paused. |
| `invalid` | As for a report. A suggested board needs its angle; hold sets without a board are refused. The board the flag is about is a board and an angle the app has, or neither. |
| `unknown_gym` | No such gym, or it is closed. |
| `no_setup` | The gym lists no board to flag. |

The board a flag is about is not checked against the gym's list. The list on a climber's
device can be older than the gym's row, and the stored list shows what the gym had.

The checks run in this order: arguments, paused, already sent, the general limits, then the
gym, and for a report only then who the caller is and the limits on further boards. Only
`applied`, `already_known` and `sent` write a row.

- **What is accepted.** Layout ids 2 to 7; angle 40 on every board and 25 on the four
  full-size boards; a device id that is a UUID; at most 12 hold-set ids from 1 to 99. Hold
  sets are stored sorted and without duplicates. A note has control characters removed, is
  made one line and is cut to 280 characters. The board and angle pairs live in
  `gym_setup_is_valid` and mirror `web/src/board/boards.ts`; a board or angle added to the
  app needs a migration that replaces that function.
- **What a report can do.** Give a gym that lists no board its first one: anyone, signed in
  or not, and the first report wins. Add one board of a type the gym does not list: a
  signed-in climber only. The new board is stored as reported, in its place in the list. A
  report never changes or removes a board a gym lists, its hold sets included, and never
  adds a second angle of a listed board type: that is the owner's to do. Each of these is
  one conditional update of the gym's row.
- **Signed in** is looked up in `auth.users` at the moment of the call, not read from the
  token: the account exists and is not anonymous, not banned, not deleted and has a
  confirmed email. A further board is never stored without the account that added it. A
  first board is kept without one.
- **Limits.** One device reports a given board of a given gym once and flags a given gym
  once. One device sends at most 5 reports and 5 flags in 24 hours. All devices together
  send at most 200 reports and 200 flags in 24 hours. Reports and flags are counted apart.
  Further boards have two limits of their own: one account adds at most 1 in 24 hours, and
  all accounts together at most 20.
- **What counts.** Every row written in the last 24 hours: a report that was not applied
  counts, and so does one the owner has voided, so an undo does not hand out a fresh
  allowance. The further-board limits count the rows marked `further`, voided ones
  included. A refused call writes nothing and uses nothing; `sign_in_needed` and the
  further-board `limit` are refusals. Voiding a report lets its device report that board of
  that gym again; resolving a flag does not let its device flag that gym again.
- **The device id** is a random UUID the app makes on first use and keeps in localStorage
  under `gymReportsDeviceId`. It is not a secret and a determined sender can rotate it: the
  all-devices limit, the pause switch and bulk undo are the backstop. When the id cannot be
  kept (storage blocked or full) nothing is sent.

### Gym photos

A photo is a file in the Storage bucket `gym-photos` and a row of `gym_photos` that names
it. Both are written only with the service-role key, by `gym_admin.py`.

| Column | Holds |
| --- | --- |
| `id` | A number the table gives the row. |
| `gym_id` | The gym, which must be in `gyms`. A gym is never deleted, so a photo never loses its gym. |
| `path` | Where the file is in the bucket: the gym's id, a slash, the stored name. No two rows share a path. |
| `alt` | What the photo shows, for a visitor who cannot see it. |
| `credit` | Whose photo it is, shown under it. Null for a photo of our own. |
| `position` | The place in the gym's order: lowest first, and the lower `id` first when two are equal. Any whole number. |
| `created_at` | When the row was added. |

- **The stored name** is the first 16 hex characters of the SHA-256 of the file's bytes,
  then `.jpg`: `gym-0089/0123456789abcdef.jpg`. The same file always gets the same name, a
  name never comes to hold another picture, and any copy can be checked against its name.
- **The table refuses** a `path` of another shape or outside the gym's own folder, a blank
  `alt`, a blank `credit` (null means none), and any change of `gym_id` or `path` once the
  row exists. Each refusal names its rule, such as `gym_photos_path_valid`.
- **No client can read or write the table.** Row level security is on with no policy, and
  `anon` and `authenticated` hold no privilege on it. The site reads it with the
  service-role key.
- **The bucket is public**, which means one thing only: anyone who has a file's address can
  fetch that file. Nobody without the service-role key can list the bucket, upload, replace
  or delete, because the bucket has no Storage policy.
- **The bucket takes JPEG files of at most 3 MB**, and that binds the service-role key too.
  `gym_photo_lib.py` holds the same two limits, and a test keeps them equal to the
  migration.
- **A file is uploaded with a cache lifetime of one hour.** A deleted file's address can
  keep answering from a cache for that long; on the dev project it stopped within a minute.
- **A closed gym keeps its photos** in the table and the bucket. The pages show none for a
  closed gym.

What Supabase Storage does that the scripts are written around
(`scripts/catalog_lib.py`, and the stand-in server in `scripts/tests/catalog_fakes.py`):

- **Most refusals arrive as HTTP 400** with the status they mean in the answer's body: 409
  for a name that is taken, 404 for a file that is not there, 413 and 415 for a file over
  the bucket's size or of another type.
- **A listing covers one folder level**, a page at a time. `storage_list` walks the bucket's
  top level and every gym's folder.
- **A cache sits in front of every address of a file**, the one read with a key included.
  After a file was deleted and another uploaded under the same name, that address answered
  the old bytes. A request with a query string it has not seen before is answered from the
  bucket, so `storage_fetch` adds one to every read.
- **A read that embeds a gym's photos** (`gyms?select=…,gym_photos(…)`) carries each gym's
  photos in full up to 1,000 photos for one gym. The limit is for each gym, not for the
  whole answer.

## Runbook

The scripts that touch the database need `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` in
the environment, the dry runs, the listings and the address and Instagram finders too:
closed gyms, the logs and the switch are invisible to any other key. In the owner's shell
these point at production. Every command that changes something is a dry run until
`--apply` is added.

A change in the table reaches the site at its next daily refresh, with no deploy (see [The
pages](#the-pages)), and the nightly backup records the value it replaced.

### Correct a gym

Open the `gyms` table in the Supabase table editor and edit the gym's row. Free to change:
`name`, `country`, `city`, `lat`, `lng`, `address`, `website`, `instagram` and `led`.

- The table refuses a malformed value (see [What the table refuses](#what-the-table-refuses)):
  a blank name, a pin off the map, a website without `https://`, a handle with an "@".
- `id` and the three slugs never change, and a gym is never deleted: close it with
  `gym_admin.py close`.
- Leave `state`, `boards` and `updated_at` to the commands under [Change a gym's state or
  boards](#change-a-gyms-state-or-boards).

### Add a gym

```bash
python3 scripts/gym_admin.py add-gym --name "Bloc Shop" --country Sweden --city Stockholm \
  --lat 59.3105432 --lng 18.1638812 [--address TEXT] [--website URL] [--instagram HANDLE] [--led yes|no]
python3 scripts/gym_admin.py add-gym ... --apply      # the same arguments, then --apply
```

- The id is the one after the highest the table holds, closed gyms included, so no id is
  used twice.
- The page address, `/gyms/{country}/{city}/{name}`, is made from the country, city and
  name as typed, and is frozen from then on. A second gym with that address in the same
  city gets `-2`, `-3` and so on.
- Every value is checked before anything is read: a blank name, country or city, a pin out
  of range, at 0, 0 or with more than seven decimals, a website that is not `http://` or
  `https://`, a handle that is not the bare account name in lower case.
- The dry run shows the id and the address, and says when the gym is the first in its city
  or country. That is how a misspelt place shows: check it against the gyms near it before
  `--apply`.
- `--apply` adds the gym unconfirmed and with no board. Give it one with `gym_admin.py
  add-board`.

### Fill in addresses

The public list had no addresses. `scripts/find_gym_addresses.py` proposes them, and the
owner decides:

```bash
python3 scripts/find_gym_addresses.py find --cache DIR --sheet SHEET.csv   # about 40 minutes
# go through SHEET.csv: clear or add a yes in IMPORT?
python3 scripts/find_gym_addresses.py take SHEET.csv            # what would change
python3 scripts/find_gym_addresses.py take SHEET.csv --apply    # writes the gyms table
```

`find` reads the table and writes nothing to it. For every gym that is not closed and has
no address it looks for a place of the gym's name in OpenStreetMap within 15 km of the pin,
reads that place's address and website, and then reads the gym's own website. The sheet's `confidence` column says what
agreed:

| `confidence` | What it means | IMPORT? |
| --- | --- | --- |
| `verified` | A sports place of the gym's name is within 300 m of the pin, and the gym's own site shows that street and house number. | yes |
| `verified, pin far` | The same, but the pin is further away, and it is the only place of that name within 15 km. The address is right for the named gym; the pin is not on it. `place lat` and `place lng` are where the place is. | empty |
| `osm only` | The place has an address and something is short: no website, a site that did not answer, the address is not on the pages read, the site shows the street and number but another postcode or none, the house number wants tidying, or the place is not a sports place. The `note` column says which. | empty |
| `ambiguous` | Several places of the name, or several nearby addresses on the site. | empty |
| `no address in osm`, `not found in osm` | Nothing to propose. | empty |

`take` puts the address and website of every yes row on a gym that has none, and stops
without writing when a yes row names a gym that is not in the table or already has another
address. Each gym is written only if it is still as `take` read it (its `updated_at`), so an
edit made in the table editor meanwhile is not overwritten: a gym changed in between that
does not already hold the sheet's value stops the load there, named. Run it again; gyms
already written are skipped. The addresses and websites are OpenStreetMap data, credited in
`gym-data/README.md`.

### Fill in Instagram handles

`scripts/find_gym_instagram.py` proposes a handle for every gym that is not closed and has a
`website` and no `instagram`. It reads the gym's own site, never the old address sheet.
Give it a cache folder of its own, outside the repository. It refuses the address run's cache, which
holds many pages kept empty from that run:

    python3 scripts/find_gym_instagram.py find --cache ~/gym-ig-cache --sheet ig-review.csv

Add `--limit 20` for a trial run on the first twenty gyms.

#### How the sheet reads

One row per gym looked at: id, IMPORT?, name, city, country, website, the proposed handle,
every profile found with the page or pages it is on, and a note. Yes rows come first, then
rows where one handle was found but did not earn a yes, then the rest.

A yes means all of these held: the website is the gym's own site, not a social network or a
link hub; the listed page answered from the listed host (with or without `www.`); that page
itself links the profile, and no other profile is on it or on the contact pages read with it;
and the handle resembles the gym's name once words like "climbing", "boulder" and "gym" are
set aside. The site's domain may stand in for the name only when the domain resembles the
name. The note then says "handle resembles the domain, and the domain the name".

Every other row says why it has no yes:

- "website is not the gym's own site": the website is on Facebook, Instagram, Linktree or the like.
- "site did not answer": the listed page came back empty.
- "website redirects to another site (host)": the page ended up on another host.
- "no Instagram profile linked": no profile link in the page text read.
- "N profiles on the pages read": several accounts, all listed in "found".
- "found on another page, not the listed one": often another location's page of a chain.
- "handle does not resemble the name": often the web designer's or a host institution's account.

Check each yes row's gym, city and the page the handle was found on. For an unmarked row you
agree with, put the handle in the handle column (lower case, no @, no link) and type yes. To
refuse a yes, clear it.

#### What "no profile linked" can hide

It means only that the page text that was fetched held no profile link. A footer built in
JavaScript after the page loads, a cookie wall or a bot check can hide one. Open the site in a
browser before ruling a gym out.

A page that came back empty (a timeout, a refusal, a site that was down) is kept in the cache
as empty and fetched again on the next `find`. Running again with the same cache fetches only
those pages again. Pages that answered are read from the cache.

#### Taking the sheet

Take the reviewed sheet dry first. It prints every handle it would write and writes nothing:

    python3 scripts/find_gym_instagram.py take ig-review.csv

It stops without writing anything when a yes row names a gym that is not in the table, has an
empty handle or one that is not a plain handle, is marked yes twice, or names a gym that
already has another handle. A handle set by hand is never overwritten: change it by hand or
clear the yes. When the dry run is clean:

    python3 scripts/find_gym_instagram.py take ig-review.csv --apply

Each gym is written as `take` writes an address: only if it is still as it was read, and a
gym changed in between stops the load there, named, unless it already holds the handle. Run
it again; gyms already written are skipped.

### Add photos of a gym

A photo is added with a command, with no pull request and no deploy. The gym's page shows
it at its next rebuild, which can take two days and two visits
([The pages](#the-pages)).

1. Use only a photo we took ourselves, or one whose owner has said we may show it. Never
   take one from a gym's website, a map service or social media. Leave out photos in which
   a person can be recognised unless they have agreed. A photo that is not ours carries a
   credit.
2. Run the dry run. Any picture file a Mac can open will do, of any size:

   ```bash
   python3 scripts/gym_admin.py add-photo GYM FILE --alt "What the photo shows" [--credit "Whose it is"]
   ```

   It prepares a copy with nothing in it but the picture, at most 2000 pixels on its long
   side, and prints where the copy is and the command that uploads it.
3. Open the copy and look at it: the right picture, the right way up, nobody who can be
   recognised.
4. Run the printed command. The photo goes after the gym's last one; add `--lead` to both
   runs to put it first.
5. Check with `python3 scripts/gym_admin.py photos GYM`, which prints the photo's address.

To take a photo down, see [Take a photo down](#take-a-photo-down). The commands are
described one by one below.

### The photo commands

These work on the photo list in the database (`gym_photos`) and on the files in the
`gym-photos` bucket ([Gym photos](#gym-photos)). The site reads them with the gyms, so an
applied add or remove shows on the gym's page at its next rebuild
([The pages](#the-pages)).

```bash
python3 scripts/gym_admin.py photos [GYM]             # a gym's photos, or every gym's, in the order shown
python3 scripts/gym_admin.py photos --orphans         # files no row lists, and rows whose file is missing
python3 scripts/gym_admin.py add-photo GYM FILE --alt TEXT [--credit TEXT] [--lead]
python3 scripts/gym_admin.py remove-photo GYM NAME
```

Each is a dry run until `--apply`, and each says in its first line which Supabase project
it is pointed at. `NAME` is a photo's stored name, such as `0123456789abcdef.jpg`, which
`photos` prints.

- **`add-photo` without `--apply` prepares the file and uploads nothing.** The picture is
  turned upright and made at most 2000 pixels on its long side, and everything that is not
  the picture is taken out: where and when it was taken, the camera, previews, captions.
  The command writes the prepared copy to a folder of its own under the system's temporary
  folder, and prints the copy's path, its stored name and sizes, and the command that
  uploads exactly that copy. **Open the copy and look at it**, then run the printed
  command. A photo that only carries extra data is cut without being re-encoded, so it
  loses no quality. One that needs turning or shrinking, or is not a JPEG, is re-made by
  `scripts/gym_photo_prepare.swift`, which needs a Mac with Xcode's command line tools.
- **`add-photo --apply` uploads the file as it is**, then adds its row. It refuses a file
  that would still need preparing, so what was looked at is what is uploaded. `--alt` says
  what the photo shows. `--credit` is whose photo it is, and is left out for our own. The
  photo goes after the gym's last one, or before its first with `--lead`. It is refused for
  a gym the table lacks and for a closed gym. A photo the gym already has is reported and
  nothing is written.
- **A listed photo whose file the bucket has lost** gets its file back from the same
  `add-photo`: only the file is stored, the row keeps its description, credit and place,
  and this works for a closed gym too.
- **The rules for a photo** are those of the section above: only a photo we took or one
  whose owner has said we may show it, a credit on a photo that is not ours, and no person
  who can be recognised unless they have agreed. The dry run prints them.
- **`remove-photo`** deletes the photo's row and then its file. It is allowed for a closed
  gym. It works by the gym and the stored name alone, so it also clears a row whose file is
  gone and a file no row lists. It takes stored names only: a file someone put in the
  bucket by hand under another name is deleted in the Supabase dashboard (Storage,
  `gym-photos`).
- **A command that stops halfway is run again.** `add-photo` uploads before it adds the
  row, and `remove-photo` deletes the row before the file, so a stop in between leaves a
  file no row lists, which nothing shows. The same command finishes the work: `add-photo`
  finds the file in the bucket, checks its content against its name and adds the row.
- **`photos --orphans`** compares the whole bucket with the whole list, names every file no
  row lists and every row whose file is missing, and says how to clear each. Its exit
  status is 1 when it found any. Run it after a command that failed, and after a restore.
- **`close` and `reopen`** say how many photos the gym has. A closed gym keeps its photos
  in the list and the bucket.
- **To correct a description, a credit or the order**, edit `alt`, `credit` or `position`
  in the Supabase table editor, as a gym's name is corrected. Photos are shown lowest
  `position` first. The table refuses a changed `gym_id` or `path`: remove the photo and
  add it again.

### Take a photo down

`remove-photo --apply` deletes the photo's row and its file at once, for one gym. The same
picture added to another gym is a photo of its own with the same stored name: `photos`
lists every gym's, so look for the name there and remove each. These copies can outlive a
removal:

| Copy | How long it lasts | To clear it sooner |
| --- | --- | --- |
| The file's own address, answered from a cache | Up to an hour. On the dev project it stopped within a minute. | Nothing to do but wait. Fetch the address `photos` printed to see that it has stopped. |
| The gym's page on the site | Until the page's next rebuild: up to two days, and it needs two visits. | Delete the site's cached gym list and pages, below. |
| Resized copies the site made of the photo, at addresses nothing links to once the page is rebuilt | Up to seven days. | Delete the photo's resized copies, below. |
| The private backup repository | The next nightly run removes the file and its line. Earlier commits there still hold it, out of public view. | Replace that repository's history, below. |

Ten photos are also in this public repository's history, under
`site/public/gym-photos/`, and in the site's deployments from before the photos were read
from the table. Taking one of those out means rewriting this repository's history and
deleting those deployments in the Vercel dashboard, which the owner decides case by case.

To clear the site's copies sooner, in this order. The order matters: a resized address
that is asked for while the file's own address still answers is made again and kept for
another seven days.

1. Before the removal, note the file's address (`photos GYM` prints it) and the address of
   one resized copy, from the page's source (it starts `/_next/image?url=`).
2. Run `remove-photo --apply`.
3. Delete the cached gym list and every gym page, from the repository root. Check first
   that `site/.vercel/project.json` names `boardhang-site`, and that the site's log shows
   no error that starts `gyms:`: with the cached pages gone, a read that fails has no
   earlier page to fall back on.

   ```bash
   npx vercel@latest cache dangerously-delete --cwd site --tag gyms
   ```

   The command shows what it will delete and asks before it does. Open the gym's page: it
   is built from the table and the photo is gone.
4. Fetch the file's address until it no longer answers with the photo. That can take up to
   an hour. Do not open a resized address before it has stopped.
5. Delete the photo's resized copies. `ADDRESS` is the file's address from step 1:

   ```bash
   npx vercel@latest cache dangerously-delete --cwd site --srcimg "ADDRESS"
   ```

6. Only now fetch the resized address from step 1: it must not answer with the photo. If
   it does, the file was still answering somewhere: wait out the hour since the removal
   and run step 5 again.

To replace the private repository's history, so that no commit holds the file:

1. Wait for the nightly backup after the removal, or run it by hand (Actions → "Gym data
   backup" → Run workflow, on `main`). Its photo job must be green.
2. Clone the private repository and check that the file is gone from `photos/` and from
   `gym-photos.json`.
3. In the clone, make one new commit that holds the files as they are now and has no parent,
   and put it in place of the branch:

   ```bash
   git checkout --orphan fresh
   git commit -q -m "Backup of the gym photos, history replaced"
   git push --force origin fresh:main
   ```

4. The old commits are now reachable from no branch. GitHub can keep them for a while,
   readable only by someone who has access to the private repository and knows a commit's
   id. When that is not enough, delete the private repository and set it up again as in
   [Rollout](#rollout), part four, step 3. The next nightly run makes its first commit.

### Change a gym's state or boards

```bash
python3 scripts/gym_admin.py flags                    # open flags by gym, and the 24-hour use of the limits
python3 scripts/gym_admin.py reports [--limit N]      # recent reports with their device ids, and the same use
python3 scripts/gym_admin.py add-board GYM --board 2024 --angle 40 [--hold-sets 5,6,7]
python3 scripts/gym_admin.py remove-board GYM --board 2024 --angle 40
python3 scripts/gym_admin.py promote GYM [--board 2024 --angle 40]   # a reported board -> confirmed
python3 scripts/gym_admin.py undo GYM [--board 2024 --angle 40]      # a reported board comes off
python3 scripts/gym_admin.py close GYM
python3 scripts/gym_admin.py reopen GYM               # closed -> not confirmed
python3 scripts/gym_admin.py resolve GYM              # mark the gym's open flags as dealt with
```

`GYM` is an id such as `gym-0042`. `--board` is one of `2016`, `Masters 2017`,
`Masters 2019`, `2024`, `Mini 2020`, `Mini 2025`. A board is a board type at an angle, so a
command that names one takes both.

- **`add-board`** adds a confirmed board. When the gym lists that board at that angle
  already, it confirms that entry instead. `--hold-sets` takes the board's hold-set ids or
  `unknown`; left out, a listed board keeps its hold sets and a new one has them not known.
  So the same command adds a board, confirms a reported one and corrects hold sets. It is
  refused for a closed gym.
- **`remove-board`** takes one board off, reported or confirmed, and leaves the report log
  as it is.
- **To change a board's type or angle**, `add-board` the right one, then `remove-board`
  the wrong one. In that order the gym is never without a board in between.
- **`promote`** confirms a reported board as the climber sent it. **`undo`** takes a
  reported board off. Both may leave out `--board` and `--angle` when the gym has exactly
  one reported board; with several they are refused and name them.
- **Hold-set ids a board does not have.** A report's hold-set ids are checked by their
  range only, so a reported board can carry an id of another board. Every command works on
  such a board. `promote`, and `add-board` without `--hold-sets`, leave those ids out when
  they confirm it, and say so; with none left the hold sets are not known. The site and the
  backup leave them out in the same way.
- **`undo`** also marks voided the gym's live report log rows of that board type, at any
  angle and applied or not, so any device can report it again. A report of a listed type
  at another angle is answered "already listed" and logged, which is why the angle does not
  narrow it. Rows of the gym's other board types stay. After the board is off it reads the
  log once more and voids a report that lost to the undone one in the meantime; a new
  report of that type, and the reports that lose to that one, stay. It is refused for a
  confirmed board: take that off with `remove-board`, or `close` the gym.
- **`close`** empties the list. **`reopen`** also voids the gym's report log rows, and
  does that first: a run that stops before the gym is written leaves it closed, and
  `reopen` is run again.
- **`resolve`** changes no gym: act on a flag with `add-board`, `remove-board`, `promote`,
  `undo` or `close` first.
- **`flags`** lists the flags that say something listed is wrong apart from those that say
  the gym has a board it does not list. Each flag shows what the gym listed when it was
  sent (when that differs from now), the board it is about, the board it suggests or asks
  to add, and the note. **`reports`** shows each report's board, whether its sender was
  signed in, and whether it added a board to a gym that already listed one.
- **Confirm many at once.** `python3 scripts/confirm_gyms.py SHEET.csv` reads a CSV with
  the columns `id`, `CONFIRM?`, `board` and `angle`, and does what `add-board` does for
  every row marked `yes`. A gym with several boards has one row for each, and is written
  once. A board the sheet does not name stays as it is, and the output names it. One bad
  row stops the whole load: a closed gym marked `yes`, an id the table lacks, or two rows
  for one gym with the same board and angle. A write that fails stops the run and names
  the gym it stopped at; the same command, run again, skips the boards that are confirmed.

A change to a gym writes its whole list of boards, and only if the gym is still as the
script read it: the update is sent with the `updated_at` that was read, which every write
to the row changes. A report that lands in between is not overwritten: the script names the
gym, and the command is run again. When no row comes back the script reads the gym once
more, and a gym that holds what was sent counts as written: that is a request whose answer
was lost and which was sent a second time.

### Change the board table

After an edit of `BOARDS` in `scripts/gym_lib.py`:

```bash
python3 scripts/publish_board_table.py           # writes the two board copies
python3 scripts/publish_board_table.py --check   # writes nothing; exits 1 when a copy is stale
python3 -m unittest discover -s scripts/tests -p 'test_*.py'   # fails while a copy is stale
```

Commit the copies with the edit. A board or angle new to the app also needs a migration
that replaces `gym_setup_is_valid` (see [The two functions](#the-two-functions)). The site
takes the new copy only when it is deployed by hand ([`site/CLAUDE.md`](../site/CLAUDE.md));
until then a gym that shows the new board stops the site's read: no table change reaches
the site, and a build fails, naming the gym. Deploy the site soon after the edit.

### The backup

`.github/workflows/gym-backup.yml` ("Gym data backup") runs `scripts/export_gyms.py` every
night at 03:23 UTC, and by hand from the Actions tab (Run workflow, on `main`). It writes
every gym, closed ones included, one per line and sorted by id, to `gyms.json` on the branch
`gym-data-backup`, and commits only when something changed, so each commit is one day's
changes. The branch shares no history with `main`, and nobody edits it by hand. For gyms
the table is the record and git is only its history, the other way round from the problem
catalog.

```bash
python3 scripts/export_gyms.py --out FILE    # the same export, to a file of your choice
```

- **A run fails and writes nothing** when the read fails, when it holds fewer than 600 gyms,
  or when a gym fails the scripts' validation (for example a board the board table lacks).
  A failed scheduled run emails the owner. Fix the cause and run it by hand.
- **The branch also holds** a README and `web/vercel.json`, which switches Vercel deployments
  off for the branch. Both are copied from `.github/gym-backup/` on `main` on every run:
  change them there.
- **The secrets** are the repository's Actions secrets `SUPABASE_URL` and
  `SUPABASE_SERVICE_ROLE_KEY`, shared with the beta-videos job. Without them the run skips
  with a warning.
- **To put an old value back**, find the gym's old line in the branch's history and set the
  value again in the table editor. The branch's README
  ([`.github/gym-backup/README.md`](../.github/gym-backup/README.md)) has the `git log -p -G`
  command and the differences between a line and a row.

#### The photo backup

The same workflow has a second job, `photos`, that copies the photo list and every photo
file into the private repository `boardhang/boardhang-gym-photos-backup`. The copy is
private because a photo that is taken down must not stay readable in a public history. The
two jobs do not depend on each other: one can fail and the other still runs.

```bash
python3 scripts/export_gym_photos.py --out FOLDER   # the same export, into an empty folder or an earlier export's
```

- **It writes** `gym-photos.json`, one photo per line, sorted by gym and then by the photo's
  place in the gym's order, and `photos/<gym id>/<name>.jpg`, each file byte for byte as
  the bucket holds it. A file the folder already holds is not fetched again, and a file no
  row lists any more is removed. Because it removes files, it refuses a folder whose
  `photos` folder holds anything but gyms' folders of stored photos. It commits only when
  something changed.
- **Every run compares the whole bucket with the whole table.** It fails and writes nothing
  when a read fails, when a row breaks one of the table's rules, when a row's file is not
  in the bucket, when the bucket holds a file that no row lists, or when a file's content
  does not match its name. Run `python3 scripts/gym_admin.py photos --orphans` to see what
  is out of step, clear it as that command says, and run the workflow by hand. An
  `add-photo` or `remove-photo` that is halfway through at that minute fails the run in
  the same way; the next night's run passes.
- **The log gives counts and names no gym and no file**, because the workflow's log is
  public. A fault says which row it is about by the row's number, and only counts the
  files that no row lists.
- **It pushes with a deploy key** that can write to the private repository and to nothing
  else. Its private half is the Actions secret `GYM_PHOTO_BACKUP_DEPLOY_KEY` of this
  repository. Without it the photo job fails. The job has read-only access to this
  repository, checks GitHub's host keys against
  [`.github/gym-photo-backup/known_hosts`](../.github/gym-photo-backup/known_hosts), and
  holds the deploy key only in the steps that clone and push, and the service-role key
  only in the step that exports.
- **The private repository also holds** a README, copied from `.github/gym-photo-backup/` on
  `main` on every run: change it there.

**To restore photos**, add each one again with the command that added it. The stored name
comes out the same, because it is made from the file's content.

1. Clone the private repository. To restore an earlier state, check out that commit.
2. When only files are lost and their rows are still in the table, skip to step 4: each
   command stores the file again and leaves the row as it is, for a closed gym too.
   When a closed gym's rows are gone, `reopen` it first and `close` it again afterwards:
   `add-photo` adds no row to a closed gym. Between the two the gym is listed as not
   confirmed, and `reopen` voids the reports the gym had.
3. If the gym still has some of its photos and the order matters, take those down first
   with `remove-photo`: a restored photo goes after the gym's last one.
4. From this repository's root, print one command for each photo in the list, in the list's
   order (`CLONE` is the path of the clone):

   ```bash
   python3 - CLONE <<'EOF'
   import json, shlex, sys
   clone = sys.argv[1]
   for r in json.load(open(clone + "/gym-photos.json", encoding="utf-8")):
       credit = ["--credit", r["credit"]] if r["credit"] else []
       print(shlex.join(["python3", "scripts/gym_admin.py", "add-photo", r["gym_id"],
                         f"{clone}/photos/{r['path']}", "--alt", r["alt"], *credit, "--apply"]))
   EOF
   ```

5. Run the printed commands for the gyms to restore, in the order printed. Each says in its
   first line which project it is pointed at. A photo the gym already has, row and file,
   is reported and skipped.
6. Check with `python3 scripts/gym_admin.py photos GYM` and `photos --orphans`. The stored
   names, descriptions, credits and order are those of the list. The `position` numbers can
   differ, since each restored photo takes the next free place.

### Fetch the Kilter gyms

`scripts/kilter-gyms/` downloads every gym and wall the Kilter app syncs and writes them to
one raw JSON file. Nothing is imported yet: the file is for the later import into the
`gyms` table, and the script touches no database, site or app.

Kilter's gym list sits behind a login since Kilter left Aurora in March 2026, so the script
logs in to the Kilter app's own backend. Use only the dedicated, empty Kilter account made
for this, never a personal one: the sync also carries the logged-in user's own logs and
ratings, and a ban then costs nothing. Kilter's Terms of Use (effective 2026-03-09) forbid
this kind of access, in their words "extensively or automatically copy any content from the
Services (in other words, no scraping)"
([app.kiltergrips.com/terms](https://app.kiltergrips.com/terms)). The owner accepted that on
2026-12-20; run it by hand and rarely.

It needs Node 22.13 or newer. Set the password without typing it inline, so it stays out of
the shell history:

```bash
cd scripts/kilter-gyms
npm ci                                   # once
export KILTER_USERNAME=...               # the dedicated account
read -rs KILTER_PASSWORD; export KILTER_PASSWORD
npm run fetch                            # writes out/kilter-gyms-YYYY-MM-DD.json
npm run fetch -- --out FILE              # or to a file of your choice
unset KILTER_PASSWORD                    # when done
```

- **One login, then the sync.** A refused login stops the run after one attempt, before any
  sync, and prints only the HTTP status and Keycloak's error code. A wrong password never
  turns into repeated attempts: a run logs in at most three times, the renewals of an
  expiring token included.
- **The sync** goes into a fresh owner-only temp folder, deleted after every run, Ctrl-C
  included. It reads only the `gyms` and `walls` tables, each row as the server's whole JSON
  record. It stops after two minutes without a finished sync.
- **A run fails and writes nothing** when the list has fewer than 1,000 gyms (1,169 on
  2026-12-20), a `gym_uuid` is missing or repeated, a name is blank, a latitude is missing
  or outside −90…90, a longitude is missing or outside −180…180, a wall has no
  `product_name`, or no walls arrived at all. Every failure is listed, a gym by its
  `gym_uuid` (its row id when that is missing), a wall by its `wall_uuid`.
- **The file** keeps every key the server sends, under its own names. Gyms are sorted by
  `gym_uuid` with their walls nested and sorted by `wall_uuid`, so two runs diff cleanly.
  Walls whose gym is not in the list are kept apart, under `orphan_walls`. It appears whole
  or not at all: a run stopped while writing leaves no half-written file.
- **The summary** prints the number of gyms, walls and orphan walls, gyms per `country`
  (Kilter fills `country`, not `countryCode`), walls per board model, and every key seen on
  gym and wall records.
- **The output folder** `scripts/kilter-gyms/out/` is git-ignored: gym locations are never
  committed. The password and the access token never appear in output or in the file.
- **`@powersync/node` is pinned** with its lockfile. The login and sync follow
  [hangtime's Kilter client](https://github.com/Stevie-Ray/hangtime-climbing-boards/blob/main/api/kilter.client.ts),
  which shows the working recipe if Kilter changes its backend again.

### Emergency: junk reports

```bash
python3 scripts/gym_admin.py pause --apply                    # refuse reports and flags; --reports or --flags for one
python3 scripts/gym_admin.py reports --limit 200              # what came in, with device and account ids
python3 scripts/gym_admin.py undo --since 3h --apply          # every report since then
python3 scripts/gym_admin.py undo --since 3h --further --apply   # only boards added to gyms that listed one
python3 scripts/gym_admin.py undo --device DEVICE-ID --apply  # every report from one device
python3 scripts/gym_admin.py undo --user ACCOUNT-ID --apply   # every report from one account
python3 scripts/gym_admin.py resume --apply
```

- While paused, the functions answer `limit`. A pause holds for calls that start after it.
- `--since` takes a date or a date and time, read as UTC unless it carries an offset
  (`2026-12-14`, `2026-12-14T09:30`), or a span back from now (`90m`, `3h`, `2d`).
  `--since`, `--device`, `--user` and `--further` combine; `--further` needs one of the
  other three.
- Bulk undo works board by board, whatever the gym's state. It takes every board that is
  still reported and whose applied report matches, and undoes it as `undo GYM` does: a
  further board comes off a confirmed gym and the gym stays confirmed. A board promoted
  since is left alone. Several boards of one gym come off in one write. Run it without
  `--apply` first to see the list.
- A board is undone only when the matching report is the newest applied one of that gym
  and board type that is not voided. An older matching row is a leftover of an undo that
  stopped halfway, and the board type has been reported again since: that row alone is
  voided, the gym keeps the board, and the output lists it under "Reported again since".
- A matching report whose board is already off the gym has its board type's rows voided
  and changes no gym: that finishes an undo that stopped halfway. The applied report is
  the last row an undo voids, so a run that stopped is finished by running the same
  command again.
- `--user` finds nothing for an account that has been deleted, because deleting an account
  takes its id off its reports. `--since` with `--further` does not need the account.
- Undone reports still count toward the 24-hour limits, so undoing does not open intake
  that a reached limit has closed. `reports` and `flags` say when one is reached; it opens
  again as the rows pass 24 hours.
- Without the script, the pause is one statement, run as the service role or in the
  Supabase SQL Editor:

  ```sql
  update public.gym_report_settings set reports_open = false, flags_open = false;
  ```

  Setting both to `true` resumes.

Reported gym pages are not indexed, and a board reported for a confirmed gym is left out
of the site, whose page for that gym is indexed: it shows in the app only, until the owner
promotes it. What a burst can reach is the lists: a reported gym's boards are named in its
row on the indexed city and country pages from the pages' next refresh, which can come at
any time within a day. Undo a burst at once; the pages drop it at their next refresh.

### The signed-out smoke test

Run it with the PUBLIC (anon) key after the migration is applied to the hosted project and
before the app that calls the functions ships. It is the one check of the path through the
hosted API; the migration test proves the rest on a throwaway Postgres.

```bash
H=(-H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $SUPABASE_ANON_KEY" -H "Content-Type: application/json")
DEVICE=00000000-0000-4000-8000-000000000001

# 1. Reading gyms works: a JSON list (empty before the seed).
curl -s "${H[@]}" "$SUPABASE_URL/rest/v1/gyms?select=id,state&limit=3"

# 1b. A page past the end answers 200 with an empty list, not an error: the app pages until
#     an empty page. The offset is far past any number of gyms the table holds. Prints []
#     and then 200.
curl -s -w '\n%{http_code}\n' "${H[@]}" "$SUPABASE_URL/rest/v1/gyms?select=id&order=id&offset=100000"

# 2. Reading the logs and the settings row is refused: each answers an error object
#    with "code":"42501" (permission denied), not a list.
for t in gym_reports gym_flags gym_report_settings; do
  curl -s "${H[@]}" "$SUPABASE_URL/rest/v1/$t?select=*&limit=1"; echo
done

# 2b. Writing a gym is refused, and so is calling a helper that only the two functions and
#     the service role may run: each answers an error object with "code":"42501", and the
#     second never answers true.
curl -s "${H[@]}" "$SUPABASE_URL/rest/v1/gyms" \
  -d '{"id":"gym-none","slug":"x","country_slug":"x","city_slug":"x","name":"x","country":"x","city":"x","lat":0,"lng":0}'; echo
curl -s "${H[@]}" "$SUPABASE_URL/rest/v1/rpc/gym_setup_is_valid" \
  -d '{"p_layout_id":7,"p_angle":40,"p_hold_sets":null}'; echo

# 3. A board that does not exist (layout 1): both answer {"result":"invalid"}.
curl -s "${H[@]}" "$SUPABASE_URL/rest/v1/rpc/report_gym_setup" \
  -d "{\"p_gym_id\":\"gym-0001\",\"p_device_id\":\"$DEVICE\",\"p_layout_id\":1,\"p_angle\":40}"; echo
curl -s "${H[@]}" "$SUPABASE_URL/rest/v1/rpc/flag_gym_setup" \
  -d "{\"p_gym_id\":\"gym-0001\",\"p_device_id\":\"$DEVICE\",\"p_layout_id\":1,\"p_angle\":40}"; echo

# 4. A valid board with a gym id that does not exist: both answer {"result":"unknown_gym"}.
#    This runs every check and both locks, which "invalid" (the first check) does not.
curl -s "${H[@]}" "$SUPABASE_URL/rest/v1/rpc/report_gym_setup" \
  -d "{\"p_gym_id\":\"gym-none\",\"p_device_id\":\"$DEVICE\",\"p_layout_id\":7,\"p_angle\":40}"; echo
curl -s "${H[@]}" "$SUPABASE_URL/rest/v1/rpc/flag_gym_setup" \
  -d "{\"p_gym_id\":\"gym-none\",\"p_device_id\":\"$DEVICE\",\"p_layout_id\":7,\"p_angle\":40}"; echo
```

Then, with the service-role key, check that nothing was written:

```bash
python3 scripts/gym_admin.py reports     # "No reports yet." and "0 of 200 reports, 0 of 200 flags"
python3 scripts/gym_admin.py flags       # "No open flags."
```

Never send a valid board with a real gym id as a test: after the seed that is a real report.
If a call answers "not found", or that a table is not in the schema cache, right after the
migration, the API has not picked up the new tables and functions yet; run
`notify pgrst, 'reload schema';` in the SQL Editor and try again.

There is one exception to that rule, run once after the seed. It checks that a signed-out
caller cannot add a board to a gym that lists one. It must be sent for a gym that lists a
board, with a board type that gym does not list: sent for a gym with no board it would be a
real first report.

```bash
# 5. A board type the gym does not list, signed out. GYM must list a board and no Mini 2025
#    (layout 7). The gym is read first, and the report is sent only when that holds: for a
#    gym with no board it would be a real first report.
GYM=gym-0347
LISTED=$(curl -s "${H[@]}" "$SUPABASE_URL/rest/v1/gyms?select=boards&id=eq.$GYM"); echo "$LISTED"
python3 -c "import json, sys; b = json.loads(sys.argv[1])[0]['boards']; sys.exit(0 if b and all(x['layout_id'] != 7 for x in b) else 'STOP: pick a gym that lists a board and no Mini 2025')" "$LISTED" \
  && curl -s "${H[@]}" "$SUPABASE_URL/rest/v1/rpc/report_gym_setup" \
    -d "{\"p_gym_id\":\"$GYM\",\"p_device_id\":\"$DEVICE\",\"p_layout_id\":7,\"p_angle\":40}"; echo
#    The answer: {"result":"sign_in_needed", ...} with the gym's state and boards.
python3 scripts/gym_admin.py reports     # still "No reports yet."
```

A refusal writes nothing, so the report list stays empty. If the call answers `applied`,
the bar is not holding: take the board off again (`gym_admin.py undo $GYM --board "Mini
2025" --angle 40 --apply`), pause intake (`gym_admin.py pause --apply`) and stop the rollout.

The signed-in half needs the app's gym screens, which are not on `main` yet, so it waits
for them. It is checked by hand, from the owner's own account on a preview build of
that branch with the developer flag on (`localStorage.setItem('gymReportsDev', '1')`): on
the sheet of one gym that lists a board, "Another board here? Add it" adds a board of
another type, the sheet shows it as reported by a climber, and `gym_admin.py reports` shows
the report as signed in and as a further board. Then undo it with the `undo` command above.

### Rollout

The database is changed by hand. The rollout comes in four parts, in this order:

- **The gym tables (`0019`)** are on production, seeded, with intake paused: steps 1 to 3b
  of part one have run. They stay here as the checks for a project set up anew.
- **The table as the only source (`0020`, the site reading the table, the backup)** is part
  two, next.
- **The app's gym screens** are part three and wait for their code. Their order matters,
  because merging the app's gym code ships it at once.
- **Gym photos in the database (`0021`)** are part four. It does not wait for part three.

#### Part one: the gym tables

1. Before applying anything, check the hosted project. In the SQL Editor:

   ```sql
   -- Must return no rows: none of the gym tables and functions exists yet.
   select 'table' as kind, c.relname as name
     from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname in ('gyms', 'gym_reports', 'gym_flags', 'gym_report_settings')
   union all
   select 'function', p.proname
     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in ('report_gym_setup', 'flag_gym_setup', 'gym_setup_is_valid',
                        'gym_boards_are_valid', 'gym_state_fits_boards');

   -- Must return four rows: the columns the sign-in check for further boards reads.
   select column_name from information_schema.columns
    where table_schema = 'auth' and table_name = 'users'
      and column_name in ('is_anonymous', 'banned_until', 'deleted_at', 'email_confirmed_at');

   -- Must not be null: the trigger on gyms calls this function of migration 0002.
   select to_regprocedure('public.set_updated_at()');

   select version();   -- note the major version; the migration test runs on Postgres 16
   ```

   A table or function that is already there, or a missing column, is a stop: the
   migration is written for a project that has none of them (columns added since, such as
   `instagram`, went into `0019_gyms.sql` itself, not a later migration), and its guard catches only
   the commonest case (a `gyms` table without `boards`). In the project's sign-in settings,
   "Confirm email" must be on. That is a stop too when it is off: an account counts as
   signed in for a further board only with a confirmed email, and with the setting off
   every new account is marked confirmed as it is created. Turning it off later, for any
   reason, removes that bar. Anonymous sign-ins are expected to be off; the function
   refuses such accounts either way.
2. Apply `0019_gyms.sql` to the hosted project (SQL Editor, or `supabase db push`), from
   `main`. The file of that name on `feat/gym-setup-reports` holds
   one board for a gym and is never applied. This version is safe to run twice on top of
   itself. Then check what it made:

   ```sql
   -- Sixteen columns, id first and state, boards, updated_at last. A gym's boards are in
   -- boards and in no other column.
   select column_name from information_schema.columns
    where table_schema = 'public' and table_name = 'gyms' order by ordinal_position;

   -- One row per function: each has one signature.
   select p.proname, pg_get_function_identity_arguments(p.oid)
     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in ('report_gym_setup', 'flag_gym_setup', 'gym_setup_is_valid',
                        'gym_boards_are_valid', 'gym_state_fits_boards')
    order by 1;

   -- Four rows, each true: row level security is on for every table.
   select relname, relrowsecurity from pg_class
    where relnamespace = 'public'::regnamespace
      and relname in ('gyms', 'gym_reports', 'gym_flags', 'gym_report_settings') order by 1;

   -- One row: the public read of gyms that are not closed. The other three have no policy.
   select tablename, policyname, cmd, roles from pg_policies
    where schemaname = 'public' and tablename like 'gym%' order by 1;

   -- Two rows, SELECT on gyms for anon and for authenticated, and nothing else.
   select grantee, table_name, privilege_type from information_schema.role_table_grants
    where table_schema = 'public' and table_name like 'gym%'
      and grantee in ('anon', 'authenticated', 'PUBLIC') order by 1, 2, 3;

   -- Five rows. anon and authenticated may run the two functions and none of the helpers.
   select p.proname, has_function_privilege('anon', p.oid, 'execute') as anon,
          has_function_privilege('authenticated', p.oid, 'execute') as authenticated
     from pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and p.proname in ('report_gym_setup', 'flag_gym_setup', 'gym_setup_is_valid',
                        'gym_boards_are_valid', 'gym_state_fits_boards')
    order by 1;

   -- One row: the trigger that changes updated_at on every write to a gym.
   select tgname from pg_trigger
    where tgrelid = 'public.gyms'::regclass and tgname = 'gyms_set_updated_at';

   -- Six rows: the row checks of gyms, and the checks and the unique key of the two logs.
   select conrelid::regclass, conname from pg_constraint
    where conname in ('gyms_boards_valid', 'gyms_state_fits_boards',
                      'gym_reports_further_is_applied', 'gym_flags_gym_device_key',
                      'gym_flags_listed_is_a_list', 'gym_flags_about_is_a_pair')
    order by 1, 2;
   ```

   Then run the smoke test above, steps 1 to 4, which proves the grants from outside.
3. Seed the table. Production was seeded from the gym list file of the time, which has
   since left the repository: the table is the list now. There is no seed command for a new
   project. Against the seeded table, run check 1b of the smoke test again, and its step 5.
   Last, read one gym back by its id and its `updated_at`, the two filters every owner
   command sends with a write. It must come back as one row; none would mean that no owner
   command could change a gym:

   ```bash
   S=(-H "apikey: $SUPABASE_SERVICE_ROLE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY")
   AT=$(curl -s "${S[@]}" "$SUPABASE_URL/rest/v1/gyms?select=updated_at&id=eq.gym-0001" \
     | python3 -c "import json, sys; print(json.load(sys.stdin)[0]['updated_at'])")
   curl -s -G "${S[@]}" "$SUPABASE_URL/rest/v1/gyms" --data-urlencode "select=id" \
     --data-urlencode "id=eq.gym-0001" --data-urlencode "updated_at=eq.$AT"; echo   # [{"id":"gym-0001"}]
   ```
3b. Pause intake: `python3 scripts/gym_admin.py pause --apply`. From step 2 on, the two
   functions answer anyone who has the public key, and no screen sends a report until the
   app's gym code ships. Left open, a stranger could give up to 200 unconfirmed gyms a day
   a board of their choosing. Pause only after the smoke test: while paused its steps 4
   and 5 answer `limit`. Intake stays paused until step 2 of part three.

#### Part two: the table as the only source

Merging this part redeploys the app without `/gyms.json`, which nothing reads; the site
deploys only by hand.

1. Check that the table holds everything the list file does, since the merge removes the
   file. From latest `main`, before the merge, run `python3 scripts/sync_gyms.py push` (a dry
   run; it reads the table with the shell's production key). It must list nothing to insert
   or update. Gyms listed as "not pushed, use gym_admin.py" are fine: those are reports the
   table holds and the file lacks. If it lists anything to insert or update, run
   `python3 scripts/sync_gyms.py push --apply` and run the dry run again.
2. Keep a copy of the table as it is, from the release's branch:
   `python3 scripts/export_gyms.py --out ~/gyms-before-0020.json`. It only reads, and it
   prints how many gyms it wrote. Keep the file until the first backup (step 7) has run.
3. Apply `supabase/migrations/0020_gyms_identity.sql` in the SQL Editor, from the release's
   branch. It first checks every gym against the new rules. If one fails it stops, lists
   each gym and what is wrong with it, and changes nothing: fix each named gym in the table
   editor and apply it again. Once it has applied, check its rules. Run this in the SQL
   Editor: every write ends in `rollback`, so it changes nothing even if a rule were missing.

   ```sql
   -- the seven new rules and three new triggers are there
   select count(*) from pg_constraint where conrelid = 'public.gyms'::regclass
     and conname in ('gyms_id_valid', 'gyms_slugs_valid', 'gyms_pin_valid', 'gyms_names_valid',
                     'gyms_address_valid', 'gyms_website_valid', 'gyms_address_path_key');  -- 7
   select count(*) from pg_trigger where tgrelid = 'public.gyms'::regclass
     and tgname in ('gyms_keep_identity', 'gyms_refuse_delete', 'gyms_refuse_truncate');  -- 3
   select count(*) from public.gyms;            -- the number step 2 printed

   begin;
   update public.gyms set slug = slug where id = 'gym-0001';           -- must pass: same value
   rollback;
   begin;
   update public.gyms set slug = slug || '-x' where id = 'gym-0001';  -- must fail: slug never changes
   rollback;
   begin;
   update public.gyms set lat = 0, lng = 0 where id = 'gym-0001';     -- must fail: pin at 0, 0
   rollback;
   begin;
   delete from public.gyms where id = 'gym-0001';                      -- must fail: gym is never deleted
   rollback;
   begin;
   truncate public.gyms;                                               -- must fail: never emptied
   rollback;
   ```

   The first `begin … rollback` must pass. Each of the others must stop with an error naming
   its rule ("slug never changes once a gym exists", `gyms_pin_valid`, "gym gym-0001 is never
   deleted", "the gyms table is never emptied").
4. Add `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` to the `boardhang-site` Vercel project
   for Production, the key as a sensitive variable (see [`site/CLAUDE.md`](../site/CLAUDE.md)).
5. Merge the PR.
6. Deploy the site by hand from latest `production` with `npx vercel deploy --cwd site --prod --yes`
   from the repo root (see [`site/CLAUDE.md`](../site/CLAUDE.md)). Check a confirmed gym's
   page, a closed gym's page and `/sitemap.xml`.
7. Check that the repository has the secrets `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY`
   (Settings → Secrets and variables → Actions): without them the backup only warns and
   still shows green. Then run the first backup: Actions → "Gym data backup" → Run workflow,
   on `main`. Check that the `gym-data-backup` branch exists with three files (`gyms.json`,
   `README.md`, `web/vercel.json`) and that the run's log says it wrote as many gyms as
   step 2 did. Check that the `boardly` Vercel project started no deployment for that
   branch; if one started and cannot be switched off, stop. A second run by hand must say
   that nothing changed.

#### Part three: the app's gym screens

1. Put back the privacy page's paragraphs on the app's gym map, "Near me", reports and
   flags: `site/app/privacy/page.tsx` leaves them out while the app has none of these, and
   their text is in commit `47e164e`. Deploy the site with them, so the privacy page that
   describes reports and flags is live before the app can send one.
2. Check that nothing came in while intake was paused (`python3 scripts/gym_admin.py
   reports` prints "No reports yet."), then open intake again: `python3
   scripts/gym_admin.py resume --apply`. On a preview build of the branch with the app's
   gym screens, run the signed-in half of the smoke test.
3. Merge that branch. The production app starts reading the table and sending reports.

Merging the app's gym code before step 1 would put the app ahead of the privacy page,
which is why the order is fixed.

**To undo `0020` alone**, in the SQL Editor:

```sql
drop trigger if exists gyms_keep_identity on public.gyms;
drop trigger if exists gyms_refuse_delete on public.gyms;
drop trigger if exists gyms_refuse_truncate on public.gyms;
drop function if exists public.gyms_keep_identity();
drop function if exists public.gyms_refuse_delete();
alter table public.gyms
  drop constraint if exists gyms_id_valid, drop constraint if exists gyms_slugs_valid,
  drop constraint if exists gyms_pin_valid, drop constraint if exists gyms_names_valid,
  drop constraint if exists gyms_address_valid, drop constraint if exists gyms_website_valid,
  drop constraint if exists gyms_address_path_key;
```

**To undo `0019`**, pause intake first (`gym_admin.py pause --apply`), so no call is
running. Save everything before anything else: the table is the only place the gyms are
kept. Run the backup by hand and check that it committed, and save the two logs once a
report or a flag has come in: dropping them loses who reported what. Then, in the SQL
Editor, in this order, because the tables' checks use the helpers:

```sql
drop function if exists public.report_gym_setup(text, uuid, int, int, int[]);
drop function if exists public.flag_gym_setup(text, uuid, int, int, int[], text, int, int);
drop table if exists public.gym_flags, public.gym_reports, public.gym_report_settings, public.gyms;
drop function if exists public.gyms_keep_identity();
drop function if exists public.gyms_refuse_delete();
drop function if exists public.gym_state_fits_boards(text, jsonb);
drop function if exists public.gym_boards_are_valid(jsonb);
drop function if exists public.gym_setup_is_valid(int, int, int[]);
```

`public.set_updated_at()` stays: other tables use it. With the tables gone the site's next
build or refresh fails its read, and the site keeps the pages it has.

`0019` and `0020` are taken on `main`. A branch that carries another migration with either
number (open PR #134 has `0019_user_problems_public.sql`) takes the next free number before
it merges.

#### Part four: gym photos in the database

Photos are in the `gym_photos` table and the `gym-photos` bucket, and the site reads them
from there. The order matters for a project set up anew: the table and the bucket first,
then the backup, and only then a site that reads the table.

Every photo command says in its first line which Supabase project it is pointed at. The
owner's shell points at production: check that line before any `--apply`.

1. Before applying anything, check the hosted project. In the SQL Editor:

   ```sql
   -- Must return no rows: neither the table nor the bucket exists yet.
   select 'table' as kind, c.relname as name
     from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname = 'gym_photos'
   union all
   select 'bucket', id from storage.buckets where id = 'gym-photos';

   select count(*) from public.gyms;   -- note the number
   ```

2. Apply `supabase/migrations/0021_gym_photos.sql` in the SQL Editor, the file as it is at
   the reviewed commit. It stops and changes nothing when `0020` is not applied. Then check:

   ```sql
   select relrowsecurity from pg_class where oid = 'public.gym_photos'::regclass;              -- true
   select count(*) from pg_policies where schemaname = 'public' and tablename = 'gym_photos';  -- 0
   -- every Storage policy is tied to a bucket of its own, and none to this one
   select count(*) from pg_policies where schemaname = 'storage' and tablename = 'objects'
      and (coalesce(qual, '') || coalesce(with_check, '') not like '%bucket_id = %'
           or coalesce(qual, '') || coalesce(with_check, '') like '%gym-photos%');              -- 0
   -- the trigger that keeps a photo's gym and path is there and on, and so are the three checks
   select tgname, tgenabled from pg_trigger
    where tgrelid = 'public.gym_photos'::regclass and not tgisinternal;    -- gym_photos_keep_identity, O
   select count(*) from pg_constraint
    where conrelid = 'public.gym_photos'::regclass and contype = 'c';      -- 3
   -- false, false, true: only the service role holds any right on the table
   select r, has_table_privilege(r, 'public.gym_photos', 'select, insert, update, delete')
     from unnest(array['anon', 'authenticated', 'service_role']) as r;
   select public, file_size_limit, allowed_mime_types
     from storage.buckets where id = 'gym-photos';        -- true, 3145728, {image/jpeg}
   select count(*) from public.gyms;                      -- the number of step 1
   ```

   And through the hosted API:

   ```bash
   A=(-H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $SUPABASE_ANON_KEY")
   S=(-H "apikey: $SUPABASE_SERVICE_ROLE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY")

   # The public key can neither read nor write the table: both answer "code":"42501".
   curl -s "${A[@]}" "$SUPABASE_URL/rest/v1/gym_photos?select=id"
   curl -s "${A[@]}" -H "Content-Type: application/json" -X POST "$SUPABASE_URL/rest/v1/gym_photos" \
     -d '{"gym_id":"gym-0001","path":"gym-0001/0000000000000000.jpg","alt":"x","position":0}'

   # The read the site makes answers: one gym with "gym_photos":[].
   curl -s "${S[@]}" "$SUPABASE_URL/rest/v1/gyms?select=id,gym_photos(path)&limit=1"

   # The commands see an empty list and an empty bucket.
   python3 scripts/gym_admin.py photos
   python3 scripts/gym_admin.py photos --orphans
   ```

3. Make the private repository and its deploy key. The key's private half is written to a
   file, stored as a secret from that file and deleted. It is never printed.

   ```bash
   gh repo create boardhang/boardhang-gym-photos-backup --private \
     --description "Nightly machine-written copy of the gym photos. Never edit by hand."
   D=$(mktemp -d)
   ssh-keygen -q -t ed25519 -N '' -C 'gym photo backup' -f "$D/key"
   gh repo deploy-key add "$D/key.pub" --repo boardhang/boardhang-gym-photos-backup \
     --allow-write --title 'gym-backup workflow'
   gh secret set GYM_PHOTO_BACKUP_DEPLOY_KEY --repo boardhang/boardhang-app < "$D/key"
   rm -rf "$D"
   ```

   The repository starts with no commit and no README: the first run makes both.
4. Prove the workflow before the merge: Actions → "Gym data backup" → Run workflow, on the
   pull request's branch. Both jobs must be green. The private repository then holds one
   commit with `README.md` and a `gym-photos.json` that lists nothing. The gym list's job
   ran from the branch too, and its only change on `gym-data-backup` is the README.
5. Merge the pull request with the table's commands and the backup job. The app deploys
   on the merge and uses no photos.
6. Check that the table holds the photos the site is to show, and that the public key sees
   no file and can upload none. `photos` must list every photo the live site shows at
   that moment, gym by gym and in order: the site shows the table's photos and no other
   from step 7 on, so a missing one stops the rollout here.

   ```bash
   python3 scripts/gym_admin.py photos
   python3 scripts/gym_admin.py photos --orphans       # No orphans

   # [] and then "statusCode":"403".
   curl -s "${A[@]}" -H "Content-Type: application/json" -X POST \
     "$SUPABASE_URL/storage/v1/object/list/gym-photos" -d '{"prefix":"","limit":100,"offset":0}'
   curl -s "${A[@]}" -H "Content-Type: image/jpeg" -X POST \
     "$SUPABASE_URL/storage/v1/object/gym-photos/gym-0001/0000000000000000.jpg" \
     --data-binary @scripts/tests/fixtures/base.jpg
   ```

   Run the workflow by hand on `main`, and check that the private repository holds one file
   under `photos/` for each photo.
7. Deploy the site in two steps, from latest `production` at the repository root. Check first
   that `site/.vercel/project.json` names `boardhang-site`.

   ```bash
   npx vercel@latest deploy --cwd site --prod --skip-domain --yes   # builds; the domain stays where it is
   ```

   On the address it prints, open the page of each gym that has photos and check that the
   photos load, and that the address of one resized photo (from the page's source) answers.
   Then move the domain to it:

   ```bash
   npx vercel@latest promote DEPLOYMENT_ADDRESS --cwd site
   ```

8. Rehearse a take-down on the live site: add a throwaway photo of our own to one gym,
   wait until its live page shows it, and follow [Take a photo down](#take-a-photo-down)
   step by step, in its order. The page, the file's address and a resized address must
   stop serving it.
9. In the first days, look at the site's logs for errors that start `gyms:`, at the next
   two scheduled runs of the backup workflow, and after a week at the project's count of
   image transformations in the Vercel dashboard.

**Going back from the site switch**: promote the deployment from before it
(`npx vercel@latest promote` with that deployment's address), or revert the site's change
and deploy. Both are clean only while the table holds exactly the photos that deployment
has in its own code. After a `remove-photo`, going back would publish the removed file
again from that code, and after an `add-photo` the new photo would vanish from the site.
From the first add or remove onward, fix forward.

**Going back on the table and the bucket** is possible only while no site reads the table:
revert the pull request that added the commands and the photo job. The table and the bucket
can stay. To remove them:

1. Empty the bucket: with `remove-photo` before the revert, or in the Supabase dashboard
   (Storage, `gym-photos`).
2. Delete the bucket in the dashboard. Supabase refuses a `delete` on its Storage tables
   from the SQL Editor.
3. In the SQL Editor:

   ```sql
   drop table public.gym_photos;
   drop function public.gym_photos_keep_identity();
   ```

The private repository, its deploy key and the secret are removed by hand.

### Mail

Messages arrive at the site's contact address from a gym page's "Tell us" link, and once
the app's gym sheet is on `main`, from its link too. The subject starts with the gym's id, which is what the scripts take.

## Indexing and the two switches

`site/lib/gym-indexing.ts` holds one rule and two constants. Every directory page takes
its robots value from `robotsFor`, and `site/app/sitemap.ts` takes its entries from
`gymSitemapPaths`, so a page and the sitemap cannot disagree.

- **The rule.** The front page, and a country or city page that lists at least one gym, may
  be indexed. A gym's own page may be indexed only once it is confirmed, that is, once at
  least one of its boards is: a reported gym's page stays out until the owner promotes a
  board. Everything else is `noindex, follow` and absent from the sitemap. An indexed gym
  page never shows a climber's word about that gym: the site's read of the table
  (`site/lib/gyms-source.ts`) leaves a reported board out of a confirmed gym, and
  `shownBoards` in `site/lib/gyms.ts`, which every page reads a gym's boards through, leaves
  it out again. A list of gyms is another matter: a city or
  country page, and the list of other gyms on a gym page, name a reported gym's boards with
  "Reported by a climber", and those pages are indexed.
- **`GYM_PAGES_INDEXABLE`** is the switch. Set it to `false` and deploy the site: every
  directory page, the front page included, becomes noindex and leaves the sitemap in that
  one deploy. Set it back to `true` and deploy to undo it.
- **`APP_MAP_LIVE`** is `false`: the app's map page (`/boards/find`) and its add-board flow
  with a gym chosen (`/boards/add?gym={id}`) are not on `main` yet, so no page links to
  them, and nothing on the site asks a climber to add a board. Turn it on only after the app
  with those routes is live, then deploy the site. With it on, every directory page links to
  the map in the app, opened on that gym (`?gym={id}`), city or country
  (`?ll={lat},{lng}&z={zoom}`, worked out from the gyms' positions), or plain from the front
  page; a closed gym's page has no such link. `site/next.config.ts` redirects
  `/boards/:path*` from the apex to www, so a link typed on the wrong host still lands.

## The pages

`/gyms`, `/gyms/{country}`, `/gyms/{country}/{city}` and `/gyms/{country}/{city}/{gym}`, and
the sitemap, are built from the `gyms` table and refresh from it once a day
(`revalidate = 86400`), so a change in the table shows within a day without a deploy. A code
change in `site/` still needs the manual deploy.

- **One read feeds every page.** `site/lib/gyms-source.ts` reads every gym, closed ones
  included, with the server-only service-role key, 1000 rows at a time past the hosted API's
  row limit, and checks the count against the table's exact total. The answer is cached for
  a day under the tag `gyms`, so a build reads the table a handful of times, not once per
  page. The two Production variables the build needs are in
  [`site/CLAUDE.md`](../site/CLAUDE.md).
- **A bad read never replaces good pages.** The read throws on an answer that is not OK, on
  a count that does not add up, and on fewer than 600 gyms. A build then fails, and a daily
  refresh keeps the last good page and tries again later.
- **A new gym gets its page within a day.** The cached read is a day old at most, and a
  gym's page renders on its first visit after a read that holds it. An address that is not
  in the read is a 404, and that 404 is kept for a day too: a new gym's address opened
  before the read held it can take up to two days to show its page. A gym that should be
  seen sooner needs `npx vercel@latest cache invalidate --cwd site --tag gyms` from the repo
  root, not a deploy: Vercel keeps the cached read and the cached 404 across deploys, region
  by region. The invalidation marks every gym page stale, and each region's next visit still
  gets the old copy while it reads the table again, so open the page twice, or run Search
  Console's live test twice, before trusting the answer.
- **A gym whose board or angle is not in `site/lib/boards.generated.json`** fails the read,
  naming the gym, rather than showing it without its board or leaving it out. A build then
  fails, and the daily refreshes keep the last good pages, so no change in the table reaches
  the site until the board copy is deployed. That happens only while the site's board copy
  is behind the database: see [Change the board table](#change-the-board-table). A board a
  confirmed gym's page would not show (one a climber reported) is never looked up.

- A gym with photos shows them under its board box, as a strip to swipe through, each
  photo a link to the full file, with the credits underneath; a lone photo is as wide as
  the page. A gym without photos, and a closed gym, shows none. A list of gyms shows no
  photos.
- **The photos come with the gyms.** The gyms read embeds each gym's rows of `gym_photos`
  (`site/lib/gyms-source.ts`), sorts them by `position` and then `id`, and gives each its
  public address in the bucket. So a photo added or removed with the commands shows like
  any other change to a gym: with the page's next rebuild, no deploy. A rebuild starts
  with the first visit after the page's day ends and can read a gym list up to a day old,
  so a change can take two days and two visits to show. A read whose rows lack their
  photos fails like any other bad read.
- **The site resizes photos from one place only**: the `gym-photos` bucket of the project
  in `SUPABASE_URL` (`photoRemotePatterns` in `site/lib/gym-photos.ts`, used by
  `site/next.config.ts`). Another bucket, another host and an address with a query string
  are refused. A build whose `SUPABASE_URL` is not a plain `https://` host, such as a
  local stand-in, shows no photo; on Vercel's production such a build fails. A resized
  copy is kept for seven days.
- Under its map, a gym that is not closed has one "Get directions" button
  (`site/components/gym-directions.tsx`, a client component). It is a link to directions to
  the gym's pin in Google Maps (`directionsUrls` in `site/lib/gyms.ts`), so it works with
  scripting off. On an iPhone, iPad or Mac a tap opens a chooser between Apple Maps and
  Google Maps instead; other devices go straight to Google Maps. A gym's row in a list has
  no directions of its own: it links to the gym's page.
- A gym page has four renderings, one per state. A confirmed gym lists the boards the site
  holds for it, a row each in one bordered list: a small picture of the board with every
  hold set on, the board, its angle, its hold sets when known, and a quiet "Open ›". The
  whole row is the link into the app, named for a screen reader after the board it opens
  ("Open this board in Boardhang: MoonBoard Masters 2017 at 25°"). A reported gym shows the
  same with "Reported by a climber. We have not checked it ourselves yet." in each row. An
  unconfirmed gym says nothing about which board it has, and not the public list's LED
  flag either. What is about the gym is said once, under the list: one line on what
  opening a board does, and the "Tell us" link. The pictures are
  `site/public/board-thumbs/{layoutId}.webp`, made from the app's board art by
  `site/scripts/generate-board-thumbs.mjs` (run it again when that art changes); they are
  not under `/boards/`, which `next.config.ts` redirects to the app. With several board
  types the line under the gym's name says how many ("2 MoonBoards in Trier, Germany"); a
  wall that tilts, one type at two angles, is one MoonBoard there. The page's description
  names each board type with its angles. No page suggests that a gym or Moon Climbing
  endorses Boardhang.
- Lists treat reported and confirmed alike as "board known": a filled pin, and each board
  and its angle in the list row (with "Reported by a climber" once on a reported gym). A gym
  with several boards has one pin and counts once. A list puts the gyms with a known board
  first, and the rest follow the plain label "Board not known yet (N)". A city or country
  page's intro counts its gyms (and a country's towns), not how many have a known board.
  The site keeps every gym, unlike the app's map: a city or country page is indexable only
  when it lists a gym, and most have none with a known board yet.
- With `APP_MAP_LIVE` on, a city's own page asks for the missing boards instead of the
  plain label: a panel ("Help finish the map of Berlin": they are on a public list but
  nobody has told us the board; adding it takes a minute and no account) with a bar of the
  city's progress ("Board known for 1 of 3 gyms"), and the label under a gym page's list
  adds "If you climb at one, add its board in Boardhang." While it is off, neither shows.
- A gym's row in a list (`GymRow` in `site/components/gym-parts.tsx`) is a card, and the
  whole card is the link to the gym's page, where its boards open and its directions are.
  Under the name and address each board is a small chip with its angle ("Masters 2017 ·
  25°"; only "MoonBoard Masters" is shortened, a bare "2024" would not say which board).
  A gym whose board is not known says "Board not known yet" inside a dashed border; with
  `APP_MAP_LIVE` on it also has the card's one link of its own, "Add its board" (the
  add-board flow with the gym chosen).
- The front page lists every country as a plain link with its number of gyms, grouped by
  continent and largest first, so the page stays short and every country page is one link
  from it. The grouping is a hand-kept table, `site/lib/continents.ts`; a country it does
  not name is shown under "Elsewhere", and `continents.test.ts` fails until it is added.
- A country page lists its towns and cities A to Z, each with its number of gyms and their
  names. Not largest first: few cities have more than one gym, so that order looked random,
  and a visitor looks for their own town; the map above the list shows where gyms cluster.
- Links into the app's map and add-board flow follow what the app shows, and all of them
  wait for `APP_MAP_LIVE`. A gym with a known board links to itself on the app's map, and a
  city or country to the region of its gyms with a known board (no link when it has none).
  An unconfirmed gym links to the add-board flow with the gym chosen, under "Do you climb
  here?" on its page and as "Add its board" in its list row; while the switch is off its
  page has a plain "Open Boardhang" button instead.
- "Open this board" on a board of a reported or confirmed gym is the app's canonical board
  link, `/board/{layoutId}/catalog`, with `?angle=` only when the angle is not 40° (see
  [content-site.md](content-site.md#canonical-urls-and-the-deep-link-mapping)). These links
  exist today and do not wait for the switch. 40° is the default of every board in the
  app's registry; if that changes, `DEFAULT_BOARD_ANGLE` in `site/lib/gyms.ts` must change
  with it.
- The "Tell us" link is a `mailto:` to the contact address with the gym's id and name as
  the subject. The address is also shown as text, for a device with no mail app. The site
  has no report or flag form: those are in the app.
- A gym page lists the gym's details when it has any: "Address", "Website" and
  "Instagram", each row only when known. The Instagram row links "@handle" to the profile
  with `rel="nofollow noopener"`, built only by `instagramUrl` (`site/lib/gyms.ts`), which
  gives nothing for a handle of another shape.
- Every page credits OpenStreetMap for place names.

### The map

Each page shows a small map of its gyms (`site/components/gym-map.tsx`), filled pin for a
gym whose board is known, hollow for not confirmed. The map has no legend, and a list row
has no dot: the row says the board in words, and has a dashed border when it is not known.
The map is an enhancement: the list beside it carries the same facts, and with scripting
off or the tile host unreachable the page reads the same.

- MapLibre GL, a pinned dependency, with OpenFreeMap vector tiles (no key, no service
  guarantee). The style URLs are two constants in `site/components/gym-map-canvas.ts`.
- The library and its stylesheet are a separate chunk, imported when the map's box scrolls
  into view. The box has a fixed height, so nothing shifts.
- Pins are one clustered GeoJSON source with circle layers, not DOM markers. A tap on a pin
  goes to the gym's page; a tap on a cluster zooms in. Some gyms share a pin (the list
  placed several at their city's centre): a tap on such a stack goes to the city's page.
- Cooperative gestures: one finger scrolls the page, two move the map.
- The style follows the visitor's colour scheme.
- MapLibre's worker ships as a separate file; `setWorkerUrl` points at the bundled copy.

## Where the data comes from

The first list was imported once from a public list of MoonBoard locations as it stood in
May 2026, with city and country looked up in OpenStreetMap.
[`gym-data/README.md`](../gym-data/README.md) tells where each field comes from and holds
the OpenStreetMap credit, which every directory page also carries.
