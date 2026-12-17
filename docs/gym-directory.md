# Gym Directory

A directory of climbing gyms with a MoonBoard, shown as pages on the content site
(`https://boardhang.app/gyms`) and as a map page in the app
(`https://www.boardhang.app/boards/find`). The list of gyms is kept by hand in git. Which
board each gym has is kept in the database: a climber adding a board in the app can say which
gym it is at, and the first such report becomes that gym's listed setup at once, labelled
"Reported by a climber". Anyone can flag a listed setup as wrong. The app admin reviews
flags, confirms or undoes reports, and can pause intake. No account is needed for any of it,
and nobody but the app admin can add a gym.

**Key files:** `gym-data/gyms.json` (the list) + `gym-data/README.md` (data credit) ·
`supabase/migrations/0019_gyms.sql` (the four tables and two functions) ·
`scripts/gym_lib.py` (record shape, board table, slugs, ids, validation, writer, the
escaping of printed names and notes) · `scripts/gym_cli.py` (what the table scripts print the
same way) ·
`scripts/sync_gyms.py` (file to table and back) · `scripts/gym_admin.py` (the owner's tool) ·
`scripts/confirm_gyms.py` (confirms gyms from a filled-in sheet) ·
`scripts/find_gym_addresses.py` (finds and checks addresses, takes a reviewed sheet of them) ·
`scripts/publish_gym_data.py` (copies the list into both apps) · `scripts/import_gyms.py`
(the one-off import) · `site/lib/gyms.ts` (look-ups and links) · `site/lib/gym-indexing.ts`
(the two switches and the indexing rule) · `site/app/gyms/**` (the four page kinds) ·
`site/components/gym-parts.tsx`, `gym-map.tsx`, `gym-map-canvas.ts` (shared pieces, the map)
· `web/src/gyms/**` (the app's map page, `gymsStore.ts` the list, `gymReports.ts` reports and
flags) · `web/src/boards/AddBoardSetup.tsx`, `GymPicker.tsx` (the gym step of the add flow).
Tests: `supabase/migrations/tests/0019_gyms_rls.sql` (run by `run_rls_test.sh`),
`scripts/tests/test_gym_lib.py`, `test_sync_gyms.py`, `test_gym_admin.py`,
`test_confirm_gyms.py`, `test_find_gym_addresses.py`, `test_publish_gym_data.py`,
`site/lib/*.test.ts(x)`,
`web/src/gyms/*.test.ts(x)`, `web/src/boards/*.test.tsx`.

## Who is master of what

Each field has one master, so neither side can undo the other.

| Master | Fields | Changed by |
| --- | --- | --- |
| The file, `gym-data/gyms.json` | `id`, `slug`, `countrySlug`, `citySlug`, `name`, `country`, `city`, `lat`, `lng`, `address`, `website`, `instagram`, `led` | An edit in git, then `sync_gyms.py push` |
| The database, table `gyms` | `state`, `boards` | A climber's report, and the owner's scripts (`gym_admin.py`, `confirm_gyms.py`) |

The file also holds `state` and `boards`, as a copy that `sync_gyms.py pull` refreshes from
the table. Editing them in the file changes nothing: a push never sends state or boards for
a gym the table already has, and the next pull overwrites the edit. A board's `boardName`
and hold-set names are not in the database; the scripts and the app derive them from their
board tables.

## Data flow

```
public list (local file, not committed) ──► scripts/import_gyms.py   run once, refuses to run again
Photon place lookup (cached locally) ─────►        │
                                                   ▼
app admin edits identity, place, pin ─► gym-data/gyms.json ◄──────────────────────────────┐
                                           │            │                                  │
                  sync_gyms.py push        │            │  publish_gym_data.py             │ sync_gyms.py pull
                  (new gyms, file-owned    │            │                                  │ (state and boards)
                   fields only)            ▼            │                                  │
 add-board flow ── report_gym_setup ──► gyms table ─────┼──────────────────────────────────┘
 gym sheet, add flow ── flag_gym_setup ─► gym_flags     │
 gym_admin.py, confirm_gyms.py ───────► gyms, the two logs, gym_report_settings
 (service-role key)                        │            │
                                           │     ┌──────┴───────────────────────┐
                                           │     ▼                              ▼
                                           │   site/lib/gyms.generated.json   web/public/gyms.json
                                           │   every gym, closed included,    not closed, every board,
                                           │   plus holdSetNames              empty fields dropped
                                           │     │                              │
                                           │     ▼                              ▼
                                           │   site pages, sitemap, robots    www.boardhang.app/gyms.json
                                           │   (manual deploy)                (the app's last fallback)
                                           │     │ links with a gym id          │
                                           ▼     ▼                              ▼
                         live read ──► app map page /boards/find ◄── last good copy, then /gyms.json
```

The site's deploy uploads only `site/` and the app bundles only `web/`, so neither can read
`gym-data/` at build time. That is why both copies are committed. Nothing runs the publish
script automatically; a script test fails when a committed copy is stale.

The app copy holds every board of a gym in `boards`, each entry with `layoutId`, `angle`
and `boardName`. It drops what says nothing: `null` fields, `boards` for a gym with no
board, `holdSets` when they are not known, an entry's `state` unless it is `reported`, and
the gym's `state` unless it is `reported` (a gym with boards and no `state` has a confirmed
one). It has no hold-set names: the app takes them from its registry.

The site copy holds every gym whole, with `boards` as a list that is empty for a gym with
no board. Each entry adds `holdSetNames` (the names of its `holdSets` in the same order, or
`null`), since the site has no board registry. One thing is left out: a board a climber
reported for a confirmed gym. That gym's page is indexed, so the site holds its confirmed
boards only, and the reported one reaches the site when the owner confirms it and the
copies are published again. The app copy holds it meanwhile.

The scripts keep one board table, `BOARDS` in `scripts/gym_lib.py`: each board's layout id,
name, angles and the hold sets a climber can switch on and off (a set that owns no hold,
Screw-on Feet, is left out). The publish script also writes it to
`gym-data/boards.generated.json`, which nothing ships: `web/src/gyms/gymData.test.ts` reads
it and fails when the table and `web/src/board/boards.ts` differ. The database has its own
copy of the boards and angles, written into the SQL function `gym_setup_is_valid`:
`scripts/tests/test_gym_lib.py` reads the newest migration that defines the function and
fails when its pairs and `BOARDS` differ, or when it can no longer read them.

## The record

One gym per line in `gym-data/gyms.json`, keys in this order:

| Field | Meaning |
| --- | --- |
| `id` | `gym-0001` upward. Minted once, never reused, never changed. |
| `slug`, `countrySlug`, `citySlug` | The gym's address on the site: `/gyms/{countrySlug}/{citySlug}/{slug}`. **Frozen.** |
| `name`, `country`, `city` | What the pages show. Free to correct. |
| `lat`, `lng` | The pin. |
| `address`, `website` | Optional, `null` when unknown. A page hides the row. `website` starts with `http://` or `https://`. |
| `instagram` | Optional, `null` when unknown. The gym's Instagram account as the bare name in lower case, with no "@" and no URL: `blocschmiede`, not `@blocschmiede` or a link to the profile. Letters, digits, `_` and `.`, at most 30 characters, no dot at either end. |
| `led` | Whether the board has LED lights, as the public list had it: `true`, `false` or `null`. Not checked by us. A site page shows it only when `true` and the gym has no known board, worded as the list's claim; the app's gym sheet shows a badge for `true` and for `false`. |
| `state` | `unconfirmed`, `reported`, `confirmed` or `closed`. It always agrees with `boards`. |
| `boards` | Every board the gym has, as a list. Empty for a gym without one. |

An entry of `boards` is one board at one angle, keys in this order:

| Field | Meaning |
| --- | --- |
| `layoutId`, `angle`, `boardName` | The board. Validation rejects a board or angle the app lacks and a name that is not that board's. |
| `holdSets` | The board's hold sets that are on the wall: a sorted list of that board's hold-set ids, or `null` when not known. |
| `state` | `reported` (a climber sent the board in from the app) or `confirmed` (the owner checked it). |

```json
"state": "confirmed", "boards": [
  {"layoutId": 4, "angle": 25, "boardName": "MoonBoard Masters 2017", "holdSets": null, "state": "reported"},
  {"layoutId": 5, "angle": 40, "boardName": "MoonBoard Masters 2019", "holdSets": [17, 18], "state": "confirmed"}]
```

- The same board type at two angles is two entries. That is how a wall that tilts is listed.
- The entries are in one order: layout id rising, then angle falling. No board and angle is
  in the list twice. The writer does not sort a list; validation refuses one out of order,
  so two equal lists are always the same text.
- `state` follows from the boards: no board is `unconfirmed` (or `closed`), boards with
  none confirmed is `reported`, at least one confirmed board is `confirmed`. Validation
  refuses a gym whose state says otherwise.

The `gyms` table mirrors this in snake_case, without `boardName`, plus `updated_at`; its
checks hold the same rules (see [A gym's boards](#a-gyms-boards)). When a board was
reported is in the report log, not on the gym.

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

Migration `supabase/migrations/0019_gyms.sql`. Its header carries the reasoning; this is
the contract.

| Table | Holds | Client access |
| --- | --- | --- |
| `gyms` | One row per gym, with its `state` and `boards`, the list of every board it has. | `anon` and `authenticated` may select rows that are not closed. No write. |
| `gym_reports` | Append-only log of every accepted report: what was sent, `applied` (it became one of the gym's boards), `further` (it was added to a gym that already listed a board), `voided` (the owner undid it). | None. |
| `gym_flags` | One row per flag: every board listed at that moment (`listed_boards`), the board the flag is about (`about_layout_id`, `about_angle`), the suggested setup, the note, `resolved`. | None. |
| `gym_report_settings` | One row: `reports_open`, `flags_open`. | None. |

The `instagram` column has its own row check, `gyms_instagram_valid`: null, or a bare handle
in the shape the record allows (lower case, Instagram's characters, 1 to 30, no dot at either
end), the same pattern `scripts/gym_lib.py` checks. The app and the site build a link from it,
so the table refuses any other value whoever writes.

Rows in the two logs are never deleted. Their `user_id` is set to null when the account is
deleted, so the record stays and the link goes. Row level security is on for all four
tables, with one policy in total (the public read of `gyms`). The owner's scripts use the
service-role key; no policy or function reads an admin claim.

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

## Runbook

The scripts that touch the database need `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` in
the environment, the dry runs and the listings too: closed gyms, the logs and the switch
are invisible to any other key. Every command that changes something is a dry run until
`--apply` is added.

### Change a gym's name, place or pin, or add a gym

Edit `gym-data/gyms.json`, then:

```bash
python3 scripts/sync_gyms.py push            # what the file would add or change in the table
python3 scripts/sync_gyms.py push --apply
python3 scripts/publish_gym_data.py          # writes the two copies
python3 -m unittest discover -s scripts/tests -p 'test_*.py'      # list valid, copies fresh
(cd web && npm run test -- src/gyms)                               # board exists in the app
```

- **Correct a gym.** Change `name`, `city`, `country`, `lat`, `lng`, `address`, `website` or
  `led`. Leave `id` and the three slugs alone.
- **Add a gym.** Append a line with the next unused id (one past the highest in the file,
  closed gyms included), slugs made from its names (lower case, ASCII, hyphens) and
  `"state": "unconfirmed"` with `"boards": []`. The address path must be unique. Validation
  rejects a duplicate id or path. The push inserts it; give it a board afterwards with
  `gym_admin.py add-board`.
- **Never delete a line.** The push lists a gym that is in the table and not in the file
  and leaves it alone.

A push inserts a missing gym with the file's state and boards, and for a gym the table has
updates only the file-owned fields that differ. A gym whose state or boards differ between
the file and the table is listed as "not pushed, use gym_admin.py".

### Fill in addresses

The public list had no addresses. `scripts/find_gym_addresses.py` proposes them, and the
owner decides:

```bash
python3 scripts/find_gym_addresses.py find --cache DIR --sheet SHEET.csv   # about 40 minutes
# go through SHEET.csv: clear or add a yes in IMPORT?
python3 scripts/find_gym_addresses.py take SHEET.csv            # what would change
python3 scripts/find_gym_addresses.py take SHEET.csv --apply    # writes gym-data/gyms.json
```

`find` writes nothing in the repository. For every gym with no address it looks for a place
of the gym's name in OpenStreetMap within 15 km of the pin, reads that place's address and
website, and then reads the gym's own website. The sheet's `confidence` column says what
agreed:

| `confidence` | What it means | IMPORT? |
| --- | --- | --- |
| `verified` | A sports place of the gym's name is within 300 m of the pin, and the gym's own site shows that street and house number. | yes |
| `verified, pin far` | The same, but the pin is further away, and it is the only place of that name within 15 km. The address is right for the named gym; the pin is not on it. `place lat` and `place lng` are where the place is. | empty |
| `osm only` | The place has an address and something is short: no website, a site that did not answer, the address is not on the pages read, the site shows the street and number but another postcode or none, the house number wants tidying, or the place is not a sports place. The `note` column says which. | empty |
| `ambiguous` | Several places of the name, or several nearby addresses on the site. | empty |
| `no address in osm`, `not found in osm` | Nothing to propose. | empty |

`take` puts the address and website of every yes row on a gym that has none, and stops
without writing when a yes row names a gym that already has another address. Afterwards push
and publish as above. The addresses and websites are OpenStreetMap data, credited in
`gym-data/README.md`.

### Fill in Instagram handles

`scripts/find_gym_instagram.py` proposes a handle for every gym that is not closed and has a
`website` and no `instagram`. It reads the gym's own site, never the old `gym-data/address-review.csv`. Give it a
cache folder of its own, outside the repository. It refuses the address run's cache, which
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

It stops without writing anything when a yes row names a gym that is not in the list, has an
empty handle or one that is not a plain handle, is marked yes twice, or names a gym that
already has another handle. A handle set by hand is never overwritten: change it by hand or
clear the yes. When the dry run is clean:

    python3 scripts/find_gym_instagram.py take ig-review.csv --apply

Then push and publish as after any edit of the list: `scripts/sync_gyms.py push --apply`,
then `scripts/publish_gym_data.py`.

### Add photos of a gym

Photos are kept by hand and shown by the content site only. They are not in
`gym-data/gyms.json`, the database or the app, so no script or deploy other than the site's
is involved.

1. Use only a photo we took ourselves, or one whose owner has said we may show it. Never
   take one from a gym's website, a map service or social media. Leave out photos in which
   a person can be recognised unless they have agreed.
2. Save it at `site/public/gym-photos/{gym id}/{name}.jpg` (`.jpeg`, `.png`, `.webp` and
   `.avif` also work), about 2000 pixels on its long side at most.
3. Add the gym to `GYM_PHOTOS` in `site/lib/gym-photos.ts`: its id, then one entry per
   photo with `file`, `alt` (what the photo shows) and, for a photo that is not ours,
   `credit`. The first photo leads the strip.
4. Run `npm run test` in `site/` (`gym-photos.test.ts` fails on an unknown gym id, a missing
   file or an empty `alt`), commit and deploy the site.

To take a photo down, remove its entry and its file, and deploy.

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
  they confirm it, and say so; with none left the hold sets are not known. A pull leaves
  them out of the file in the same way.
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

### Refresh the file and the site

The app shows a change in the table on its next load of the list. The site and the app's
static fallback show it only after this, at whatever rhythm suits:

```bash
python3 scripts/sync_gyms.py pull            # which states and setups the table would overwrite in the file
python3 scripts/sync_gyms.py pull --apply
python3 scripts/publish_gym_data.py
python3 -m unittest discover -s scripts/tests -p 'test_*.py'
(cd web && npm run test -- src/gyms)
```

Commit the list and the copies together and open a PR. **Merging ships the app's static
copy** (`www.boardhang.app/gyms.json`). **The site does not deploy on merge:** run the
manual deploy in [`site/CLAUDE.md`](../site/CLAUDE.md) afterwards, or the gym pages keep
the old data.

A pull stops and writes nothing when the table has a gym the file lacks, or a row the app
could not show (an unknown layout id, an angle the board lacks). A gym in the file that the
table lacks is listed and left as it is: push first.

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
row on the indexed city and country pages once the list is pulled, published and deployed.
The pull is by hand, so undo the burst before pulling.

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
#     an empty page. The offset is the number of gyms in the file, so it is past the end
#     before the seed and after it. Prints [] and then 200.
N=$(python3 -c "import json; print(len(json.load(open('gym-data/gyms.json'))))")
curl -s -w '\n%{http_code}\n' "${H[@]}" "$SUPABASE_URL/rest/v1/gyms?select=id&order=id&offset=$N"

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

The signed-in half is checked by hand, from the owner's own account on a preview build of
the PR branch with the developer flag on (`localStorage.setItem('gymReportsDev', '1')`): on
the sheet of one gym that lists a board, "Another board here? Add it" adds a board of
another type, the sheet shows it as reported by a climber, and `gym_admin.py reports` shows
the report as signed in and as a further board. Then undo it with the `undo` command above.

### Rollout

Merging ships the app at once, and the database and the site are changed by hand, so steps
1 to 5 come before step 6.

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
   the PR branch or a later one. The file of that name on `feat/gym-setup-reports` holds
   one board for a gym and is never applied. This version is safe to run twice on top of
   itself. Then check what it made:

   ```sql
   -- Fifteen columns, id first and state, boards, updated_at last. A gym's boards are in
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
3. Seed the table: `python3 scripts/sync_gyms.py push --apply`. A row that fails one of
   the table's checks stops the push, so a finished push means every row passed them.
   Check the result twice:
   - A second `push` dry run: the file and the table hold the same number of gyms, with
     nothing to insert, to update or "not pushed".
   - The counts by state. In the SQL Editor (the public key cannot see closed gyms):

     ```sql
     select state, count(*) from public.gyms group by 1 order by 1;
     ```

     The rows must equal the file's, state for state, and so must their sum:

     ```bash
     python3 -c "import json, collections; c = collections.Counter(g['state'] for g in json.load(open('gym-data/gyms.json'))); print(sorted(c.items()), sum(c.values()))"
     ```

   Then run check 1b of the smoke test again, now against the seeded table, and its
   step 5. Last, read one gym back by its id and its `updated_at`, the two filters every
   owner command sends with a write. It must come back as one row; none would mean that no
   owner command could change a gym:

   ```bash
   S=(-H "apikey: $SUPABASE_SERVICE_ROLE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY")
   AT=$(curl -s "${S[@]}" "$SUPABASE_URL/rest/v1/gyms?select=updated_at&id=eq.gym-0001" \
     | python3 -c "import json, sys; print(json.load(sys.stdin)[0]['updated_at'])")
   curl -s -G "${S[@]}" "$SUPABASE_URL/rest/v1/gyms" --data-urlencode "select=id" \
     --data-urlencode "id=eq.gym-0001" --data-urlencode "updated_at=eq.$AT"; echo   # [{"id":"gym-0001"}]
   ```
4. Deploy the site from the PR branch, so the privacy page that describes reports and
   flags is live before the app can send one.
5. On a preview build of the PR branch, run the signed-in half of the smoke test.
6. Merge the PR, after the PRs it is stacked on, in their order. The production app starts
   reading the table and sending reports.
7. From then on, the refresh above (pull, publish, commit, deploy the site).

Merging before steps 1 to 4 breaks nothing in the app: with no table or an empty one the
map shows the static file, and a report ends as "not sent". It would put the app ahead of
the privacy page, which is why the order is fixed.

**To undo the migration**, pause intake first (`gym_admin.py pause --apply`), so no call
is running. Once a report or a flag has come in, save the two logs before anything else:
dropping them loses who reported what. Then, in the SQL Editor, in this order, because the
tables' checks use the helpers:

```sql
drop function if exists public.report_gym_setup(text, uuid, int, int, int[]);
drop function if exists public.flag_gym_setup(text, uuid, int, int, int[], text, int, int);
drop table if exists public.gym_flags, public.gym_reports, public.gym_report_settings, public.gyms;
drop function if exists public.gym_state_fits_boards(text, jsonb);
drop function if exists public.gym_boards_are_valid(jsonb);
drop function if exists public.gym_setup_is_valid(int, int, int[]);
```

`public.set_updated_at()` stays: other tables use it. With the tables gone the app shows
the static file and a report ends as "not sent", as it does before step 2.

Before the PR leaves draft, check `main` for another migration numbered `0019`. If one has
landed, rename this migration, its test file (`tests/0019_gyms_rls.sql`) and its
`run_case` line in `run_rls_test.sh` to the next free number.

### Mail

Messages arrive at the site's contact address from the "Tell us" link on every gym page
and gym sheet. The subject starts with the gym's id, which is what the scripts take.

## Indexing and the two switches

`site/lib/gym-indexing.ts` holds one rule and two constants. Every directory page takes
its robots value from `robotsFor`, and `site/app/sitemap.ts` takes its entries from
`gymSitemapPaths`, so a page and the sitemap cannot disagree.

- **The rule.** The front page, and a country or city page that lists at least one gym, may
  be indexed. A gym's own page may be indexed only once it is confirmed, that is, once at
  least one of its boards is: a reported gym's page stays out until the owner promotes a
  board. Everything else is `noindex, follow` and absent from the sitemap. An indexed gym
  page never shows a climber's word about that gym: the site copy leaves a reported board
  out of a confirmed gym, and `shownBoards` in `site/lib/gyms.ts`, which every page reads a
  gym's boards through, leaves it out again. A list of gyms is another matter: a city or
  country page, and the list of other gyms on a gym page, name a reported gym's boards with
  "Reported by a climber", and those pages are indexed.
- **`GYM_PAGES_INDEXABLE`** is the switch. Set it to `false` and deploy the site: every
  directory page, the front page included, becomes noindex and leaves the sitemap in that
  one deploy. Set it back to `true` and deploy to undo it.
- **`APP_MAP_LIVE`** is `true`: every directory page links to the map in the app, opened on
  that gym (`?gym={id}`), city or country (`?ll={lat},{lng}&z={zoom}`, worked out from the
  gyms' positions), or plain from the front page. A closed gym's page has no such link. Set
  it to `false` and deploy the site to take the links away. `site/next.config.ts` redirects
  `/boards/:path*` from the apex to www, so a link typed on the wrong host still lands.

## The pages

`/gyms`, `/gyms/{country}`, `/gyms/{country}/{city}` and `/gyms/{country}/{city}/{gym}` are
statically generated from the site copy (`generateStaticParams`, `dynamicParams = false`),
so an address that is not in the file is a 404. They show the table's states and setups as
of the last pull, publish and deploy.

- A gym with photos (`site/lib/gym-photos.ts`, added by hand, see the runbook) shows them
  under its board box, as a strip to swipe through, each photo a link to the full file,
  with the credits underneath; a lone photo is as wide as the page. A gym without photos,
  and a closed gym, shows none. A list of gyms shows no photos.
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
  unconfirmed gym says nothing about which board it has. What is about the gym is said once,
  under the list: one line on what opening a board does, and the "Tell us" link. The one
  board fact shown without our checking or a climber's word, "LED lights: yes, according to
  the public list", is shown only on an unconfirmed gym whose `led` is `true`; a gym with a
  known board shows the board instead. A list row does not show it. The pictures are
  `site/public/board-thumbs/{layoutId}.webp`, made from the app's board art by
  `site/scripts/generate-board-thumbs.mjs` (run it again when that art changes); they are
  not under `/boards/`, which `next.config.ts` redirects to the app. With several board
  types the line under the gym's name
  says how many ("2 MoonBoards in Trier, Germany"); a wall that tilts, one type at two
  angles, is one MoonBoard there. The page's description names each board type with its
  angles.
  No page suggests that a gym or Moon Climbing endorses Boardhang.
- Lists and counts treat reported and confirmed alike as "board known": a
  filled pin, each board and its angle in the list row (with "Reported by a climber" once
  on a reported gym) and "board known for N" counts. A gym with several boards has one pin and
  counts once. A list puts the gyms with a known board
  first. On a city's own page the rest follow a panel that asks for their boards ("Help
  finish the map of Berlin": they are on a public list but nobody has told us the board;
  adding it takes a minute and no account) with a bar of the city's progress ("Board known
  for 1 of 3 gyms"); the city's intro then only says how many are known. Under a gym's
  page, the other gyms of its city follow the plain label "Board not known yet (N)". The site keeps every gym, unlike the
  app's map: a city or country page is indexable only when it lists a gym, and most have
  none with a known board yet.
- A gym's row in a list (`GymRow` in `site/components/gym-parts.tsx`) is a card, and the
  whole card is the link to the gym's page, where its boards open and its directions are.
  Under the name and address each board is a small chip with its angle ("Masters 2017 ·
  25°"; only "MoonBoard Masters" is shortened, a bare "2024" would not say which board).
  A gym whose board is not known says "Board not known yet" inside a dashed border, and has
  the card's one link of its own, "Add its board" (the add-board flow with the gym
  chosen).
- The front page lists every country as a plain link with its number of gyms, grouped by
  continent and largest first, so the page stays short and every country page is one link
  from it. The grouping is a hand-kept table, `site/lib/continents.ts`; a country it does
  not name is shown under "Elsewhere", and `continents.test.ts` fails until it is added.
- A country page lists its towns and cities A to Z, each with its number of gyms and their
  names. Not largest first: few cities have more than one gym, so that order looked random,
  and a visitor looks for their own town; the map above the list shows where gyms cluster.
- Links into the app follow what the app shows. A gym with a known board links to itself
  on the app's map, and a city or country to the region of its gyms with a known board
  (no link when it has none). An unconfirmed gym links to the app's add-board flow with the
  gym chosen (`/boards/add?gym={id}`), under "Do you climb here?" on its page and as "Add
  its board" in its list row. All of them wait for `APP_MAP_LIVE`.
- "Open this board" on a board of a reported or confirmed gym is the app's canonical board link,
  `/board/{layoutId}/catalog`, with `?angle=` only when the angle is not 40° (see
  [content-site.md](content-site.md#canonical-urls-and-the-deep-link-mapping)). 40° is the
  default of every board in the app's registry; `web/src/gyms/gymData.test.ts` fails if
  that changes, because `DEFAULT_BOARD_ANGLE` in `site/lib/gyms.ts` would then be wrong.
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
The map is an enhancement: the list beside
it carries the same facts, and with scripting off or the tile host unreachable the page
reads the same.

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

## The app: "Find a gym"

`/boards/find` in the PWA (`web/src/gyms/`), opened from the "Find a gym" row in the boards
drawer and from a link on the first-run page. It works with no board added and signed out.
How it sits in the app's navigation (the sheets, the URL, Back, links in) is in
[navigation-and-ui-flows.md](navigation-and-ui-flows.md#web-pwa-routing).

- **The list is read in three steps** (`gymsStore.ts`): live from the `gyms` table, else
  the last good live list kept on the device (localStorage `gymsLastGood`), else the static
  file `/gyms.json`. The saved copy, or the static file when there is none, is shown at
  once, and the live list replaces it when it arrives. So a climber's report shows on the
  next load of the list, with no app update and no deploy. The live read is paged, 1,000
  rows at a time in id order, because the API caps a response at 1,000 rows.
- **The saved copy has a version** (`{ v, gyms }`), and a copy of another version is
  dropped, not shown. The version goes up when the shape of a gym changes in a way the
  shape check cannot see: a copy from when a gym held one board in fields of its own would
  read as a list of gyms with no board. The static file is checked for that old shape too,
  because the service worker can hand out its old copy once after an update; such a file
  counts as a failed load.
- **Time limits.** The live read gives up after 15 seconds and the static file after 10. The
  store does not retry a failed read itself: the Supabase client already retries a read
  three times. A report or flag call gives up after 15 seconds and counts as not sent.
- **The half-count rule.** A live read is good only when it returns at least one gym and at
  least half as many gyms as the list on show. Anything less is a failed read: it is neither
  shown nor saved. A missing table, an empty or half-seeded one, no Supabase configuration
  and no connection all end at a working map.
- **The static file** is served stale-while-revalidate by the service worker
  (`web/vite.config.ts`), so the page works offline after one visit. The app host answers an
  unknown path with the app's HTML, so a response that is not a JSON list of gyms counts as
  a failed load. With no list from any of the three steps the page shows a retry button.
- **A gym holds a list of boards** (`boards`, absent for a gym with none), in the table's
  order. A board this version of the app lacks is left out and the gym keeps its other
  boards; with none left it is shown as a gym with no known board. A hold-set id the board
  lacks is left out.
- **Only gyms that list a board are on the page.** A gym with no board has no pin and no
  card, and search and "Near me" do not find it. It stays in the list for the add-board
  flow's gym picker, and a link with its id (`?gym=`) still opens its sheet.
- **The cards** are the gyms on the part of the map in view, nearest first: from the
  user's position after "Near me", else from the middle of the map. They follow every move
  of the map. With no gym in view the strip says so and offers "Go to the nearest". A
  search matches gym name, city and country without case or accents; it shows every match,
  wherever the map is, narrows the pins and fits the map to them. With no map the cards
  are every gym, as a plain list. The cards are the keyboard and screen-reader route to
  the gyms, because the pins are canvas. A card names every board of its gym, each on a
  line of its own, with "Reported by a climber" under a board that is one. The gym picker
  of the add flow lists a gym's boards the same way.
- **Scrolling the cards marks a pin.** When the user scrolls the strip and it comes to
  rest, the card in the middle is marked, with its pin. The map moves only if it must: to
  a gym outside the view, or closer in, just far enough, when the pin is inside a cluster.
  Such a move does not change the cards. A pin the user picks stays marked after its sheet
  closes.
- **Filters** sit under the search box: one per board that at least one gym has
  ("MoonBoard 2019", without "Masters"). Each shows how many gyms in view (or in the
  search) have that board, 0 included, and keeps its place. They narrow the pins and the
  cards and combine with each other and with the search. A gym passes a filter when any of
  its boards is that board, and counts once under each board type it has, also when it has
  the type at two angles.
- **The map** (`GymMap.tsx`) is MapLibre GL with OpenFreeMap tiles, as on the site: one
  clustered GeoJSON source, a filled circle for a gym that lists a board (the hollow layer
  for one without is unused on this page), a ring on the selected gym. The user's position is an orange dot in a halo. The style follows the app theme. `mapLibre.ts` is the
  only import of the library and it is dynamic. The build names its chunk, stylesheet and
  worker `maplibre-gl-*`; those are kept out of the service worker's precache
  (`globIgnores`) and nothing caches them at runtime. Tiles are never cached either: the
  tile host's terms forbid it.
- **No connection, or the map cannot load:** the page says "The map needs a connection",
  the map area goes away and the cards become a plain list. Search still works.
- **The sheet** (`GymSheet.tsx`) shows the gym's name and place, the website when there
  is one, and under it "@handle" linking to the gym's Instagram profile when it has a
  handle. The link is built only by `instagramUrl` (`gymLinks.ts`), which gives nothing for a
  handle of any other shape, so a bad value from the table, the file or a saved list shows
  no link and the rest of the sheet as usual. A gym that lists boards shows, for each board, a box with the board's
  picture, name, angle, known hold sets and "Reported by a climber" when it is one, and
  under the box its own "Open this board", which opens that board at that angle (it
  behaves like any board link, `gymLinks.ts`). Two things are the gym's and show once: the
  badge for the list's `led` flag ("LED lights" for `true`, "No LED lights listed" for
  `false`, nothing for unknown), in the box of a gym's one board and above the boxes of a
  gym with several, and the link "Something not right? Tell us", which opens the flag
  sheet. A gym with no board, reachable only by a link, shows the "Not confirmed" note,
  "I climb here" and the "Tell us" mail link with the address as text.
- **"Another board here? Add it"** is on the sheet of a gym that lists a board and lacks at
  least one board type, between the boards and "Tell us". It opens a second sheet
  (`GymAddBoardSheet.tsx`) with the board types the gym does not list as pictures to tap
  and, for the one picked, its angles (a Mini has one, 40°, and takes it). "Add to this
  gym" sends the same report as the add-board flow, with hold sets not known, and waits
  for the answer. Nothing is added on the device: the action is for a board the climber
  already has in the app, or does not want there. It takes an account, because the
  database adds a further board only for a signed-in climber. Signed out, the tap opens
  the sign-in dialog first and the sheet opens when the session lands; a sign-in that is
  dismissed opens nothing. A tap while the session is still being restored waits for it.
  The answers: added closes the sheet with a thank-you, and the gym's sheet shows the new
  board, as reported by a climber, without a reload; anything else shows a line and keeps
  the sheet open ("This gym already lists a …", "Not added today. Try again tomorrow.",
  "This account cannot add boards to gyms.", "You have already sent this board for this
  gym.", "Not sent. Check your connection and try again."). A sheet closed while the call
  runs opens again ready to send; the answer of the earlier visit still shows its
  thank-you and updates the gym, and changes nothing else in the sheet. A board type the
  gym lists at another angle, or with other hold sets, is not on offer here: that is what
  "Tell us" is for.
- **"Near me"** (`useNearMe.ts`) asks for the location only when tapped, never on load. On
  success it centres the map, shows a dot and puts distances on the cards; when the nearest
  gym is more than about 200 km away it shows the user and that gym together. Denied,
  unavailable, timed out and unsupported each get one plain message on the page. The
  position is not stored and not sent anywhere.

## Reporting and flagging from the app

`web/src/gyms/gymReports.ts` owns the device id, the two calls, the rule for whether a
climber's board is among the boards a gym lists and the messages. Its functions never throw: a network error, a missing
client, an unexpected answer and `unknown_gym` all end as "unavailable".

- **Where sending is on.** Only on the production host, `www.boardhang.app`. A preview or a
  local build sends nothing, because previews talk to the production database. A developer
  switches it on for one browser with `localStorage.setItem('gymReportsDev', '1')`.
- **What a request carries.** The gym id, the device id, a board, an angle, hold sets and,
  for a flag, a note and the listed board the flag is about (its type and angle, as the
  device's list has it). The account id is taken from the session by the database when the
  caller is signed in. A request never carries a position, and no step asks for one.
- **Hold sets** are sent only when the climber changed the hold-set selection on the setup
  page: the board's filterable hold-set ids in the selection, sorted. An untouched
  selection is sent as not known.
- **Whether the climber's board is listed** (`setupsMatch`). The climber's board is
  compared with one entry of the gym's list: the one of its board type at its angle, or
  failing that the one of its board type. No such entry: the type is not listed. An entry
  at another angle differs, and so does one whose hold sets contradict the climber's; hold
  sets are compared as sets, and only when both sides know them. A gym that has the type
  at both angles matches either.
- **The gym step of the add flow** (`AddBoardSetup.tsx`, `GymPicker.tsx`). Step 2 has an
  optional row, "Is this board at a gym?", that opens a search over the gym list, as a list
  or on a map of every gym (a tapped pin shows a card with "Choose"; no position is asked
  for, and the map loads only when that view is opened). Only a gym on the list can be
  chosen. The row is hidden when the list cannot be loaded. Under the chosen gym the row
  names the boards it lists, one line each. On "Add board" the board is added on the device
  first, exactly as with no gym chosen, and then something is sent, or nothing, without
  being waited for. What the row offers and what is sent follow from where the climber's
  board is among the gym's boards:

  | The chosen gym | Signed in | The row shows | "Add board" sends |
  | --- | --- | --- | --- |
  | lists no board | either | "No board is listed for this gym yet" | a report |
  | lists this type at this angle, hold sets agree or are not known | either | nothing more | nothing |
  | lists this type at this angle with other hold sets | either | a box, "the listed hold sets are wrong" | a flag about that board, when ticked |
  | lists this type at another angle | either | two boxes, "the listed angle is wrong" and "this gym has it at both angles", of which one can be ticked | a flag about that board, when one is ticked; the second marks it as an addition |
  | lists boards, none of this type | yes | "Your board will be added to this gym" | a report |
  | lists boards, none of this type | no | a "Sign in to add yours" button and a box, "this gym also has this board" | a flag marked as an addition, when ticked |

  Every box is off by default, and a box ticked in one case does not count in another. A
  flag carries the climber's setup as the suggestion. A flag marked as an addition has a
  note that starts "This gym also has this board." (`ADDITION_NOTE`, the same sentence as
  `ADDITION_PREFIX` in `scripts/gym_admin.py`, which is how the owner's `flags` command
  tells additions from corrections; the two are kept in step by hand). If the server
  answers `no_setup` to a flag, because the device's list was old, the same setup is sent
  as a report instead.
- **Signing in from the gym step.** "Sign in to add yours" opens the sign-in dialog over
  step 2, which stays mounted with its angle, hold sets and gym. When the session lands the
  dialog closes and the row reads "Your board will be added to this gym". Signed in is any
  status but signed out. While the session is still being restored at launch the row shows
  the gym's boards and neither the sign-in button nor the promise; "Add board" pressed in
  that moment adds the board at once, and the report is sent once the session is there, or
  not at all when there is none (`sendReportOnceSignedIn`).
- **"I climb here"** on the sheet of a gym with no board opens the add flow with that gym
  chosen. The tap sends nothing. A board the climber has already added opens its edit page,
  and nothing is reported from there.
- **"Another board here? Add it"** on the sheet of a gym that lists a board sends a report
  without adding a board on the device; see
  [The app: "Find a gym"](#the-app-find-a-gym). It is the way to report a board the
  climber already has in the app.
- **"Something not right? Tell us"** on the sheet of a gym that lists a board opens the
  flag sheet (`GymFlagSheet.tsx`). It opens on one question, "What is wrong?", with three
  answers, and each answer shows only what it needs, with "Back" one step at a time:
  - **The board or the angle is wrong:** the boards as pictures to tap, the listed ones
    marked, and the angle under them. The board the flag is about starts chosen when it has
    more than one angle. A chosen board needs an angle before "Send" is enabled; a board
    with one angle takes it. A board at an angle the gym lists cannot be sent.
  - **The board is gone or the gym is closed:** a note that starts "Board gone or gym
    closed. ". A flag has no reason field, so this text is how the owner tells such a flag
    apart; the climber can edit it.
  - **Something else:** a note.

  When the gym lists more than one board, the first two answers ask **"Which board?"**
  before their form: the gym's boards, one row each, and for "gone" one more row, "The
  whole gym". The chosen board is sent as what the flag is about. "The whole gym" and
  "Something else" name no board. With one board listed nothing is asked: "The board or the
  angle is wrong" is about that board, and "gone" names none, as it can mean the gym.

  A note is at most 280 characters and optional beside a board. A flag with neither a board
  nor a note cannot be sent. After a flag is sent, or found already sent, the action reads
  "Thanks, sent" until the next page load. Any other answer shows a line in the sheet and
  keeps it open. A sheet closed while the call runs opens again on the question, ready to
  send; the answer of the earlier visit is still thanked for and remembered.
- **The server's answer is the truth.** Every answer the database gives after it has read
  the gym (`applied`, `already_known`, `sign_in_needed` and the limit on further boards)
  carries the gym's state and its whole list of boards, and the gym's boards in the loaded
  list and in the saved copy are replaced with them, so the map is right without a reload.
  An answer without a list leaves the device's copy alone. A live read that was already
  under way when the answer came does not undo it: the store lays such boards over every
  list it shows until a read that started later completes. A `limit` answer with a list is
  the limit on further boards; one without is the device's or the day's.
- **Messages after adding a board.** Applied, for a first board and a further one alike: a
  thank-you that other climbers can now find the board at the gym. Already known: the
  board of that type the gym lists, and its angle. Both carry a "See it" button that opens
  the gym on the map (the app shell hands `gymReports.ts` the way in with
  `setOpenGymOnMap`). `sign_in_needed` to a signed-out climber, whose list was old: the gym
  lists other boards, sign in to add yours, with "See it". The same answer to a signed-in
  climber means the database does not accept the account (its email is not confirmed, or
  it is closed): the board was not added and this account cannot add boards to gyms, with
  no button. The message asks the client for the session (`hasSession`) to tell the two
  apart. The limit on further boards: the board was not added today, try again tomorrow.
  A stored flag: "Thanks. We'll check {gym}." Anything else that was not sent (the device's
  limit, no connection, sending off, already sent, invalid) says nothing: the board was
  added, and a message offers no retry. They are raised from `gymReports.ts`, because the
  add flow has moved on to the catalog by then.

## The import (already run)

`scripts/import_gyms.py` made the first `gyms.json` and refuses to run while that file
exists. It kept the commercial MoonBoard entries of the public list that have a real
position, looked up each pin's city and country against Photon (English names, at most one
request per second, every answer cached in a local file), applied a local file of reviewed
corrections, minted ids in list order and made the slugs from the corrected names. The
source file, the cache and the corrections are not in the repository. The looked-up names
are OpenStreetMap data under the ODbL; the credit is in `gym-data/README.md` and on every
directory page.
