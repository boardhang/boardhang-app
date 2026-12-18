# gym-data

The list of gyms with a MoonBoard lives in one place: the `gyms` table in Supabase. Names,
addresses, pins, websites and Instagram handles are edited there, in the table editor or with
the owner's scripts; a new gym is added with `python3 scripts/gym_admin.py add-gym`. The
runbook is in [`docs/gym-directory.md`](../docs/gym-directory.md).

- **The history is the `gym-data-backup` branch.** A nightly job exports the table there, one
  gym per line, and commits only when something changed, so each day's commit shows what
  changed. Nobody edits that branch by hand. To put an old value back, find it in the branch's
  history and set it again in the table editor.
- **The table keeps the rules this folder's list used to enforce** (migration
  `0020_gyms_identity.sql`): ids and slugs have one shape and never change, two gyms never
  share a page address, a pin is on the map, and no gym is ever deleted. A gym that has closed
  is closed with `gym_admin.py close`, and its id is never reused.
- **`boards.generated.json`** is the scripts' board table (`BOARDS` in `scripts/gym_lib.py`)
  as JSON, written by `python3 scripts/publish_board_table.py` together with the site's copy
  (`site/lib/boards.generated.json`). It is code, not gym data: run the script after every
  edit of `BOARDS`, and a test fails while a copy is stale.

## Where the data comes from

Gym names, positions and the `led` flag were copied once from a public list of MoonBoard
locations as it stood in May 2026. Home boards on that list were left out. Nothing refreshes it.

A few ids are missing from the sequence: twelve entries that were the same gym as another
entry were taken out before the list was first published, and 70 entries were taken out
in December 2026 after the owner went through the list: home boards, entries named after a
person or with no gym name, entries whose pin sat on a city centre or on another entry, and
double entries. Those ids are not reused either.

The `city` and `country` fields were looked up from each gym's position with
[Photon](https://photon.komoot.io), which serves OpenStreetMap data. They are
© [OpenStreetMap contributors](https://www.openstreetmap.org/copyright) and are made
available here under the [Open Database License (ODbL)](https://opendatacommons.org/licenses/odbl/1-0/).
Names corrected by hand afterwards are part of the same data.

Most `address` and `website` values were read from OpenStreetMap in December 2026 with
`scripts/find_gym_addresses.py`, each one checked against the gym's own website before it
was taken, and are under the same credit and licence. The rest were written by hand.

The `instagram` handles were found in December 2026 with `scripts/find_gym_instagram.py`,
which takes a handle only from the gym's own website, when that page links exactly one
Instagram account and its name resembles the gym's. Every one was looked over before it was
written. A few were added by hand from the gym's own site. The handles in the address run's
sheet were not used.
