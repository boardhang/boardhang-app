# gym-data

`gyms.json` is the list behind the gym directory: gyms with a MoonBoard, one per line,
sorted by id. How it is used, and the runbook for correcting, confirming and closing a gym,
are in [`docs/gym-directory.md`](../docs/gym-directory.md).

- **Identity, place and pin are edited here by hand.** `id`, the slugs, `name`, `country`,
  `city`, `lat`, `lng`, `address`, `website`, `instagram` and `led` have this file as their
  master, and git is the record of every change. `python3 scripts/sync_gyms.py push` carries
  them to the database. `lat` and `lng` have at most seven decimals, about a centimetre: the
  database reads a longer number back changed, and every push would then list the gym as
  to update. The list was imported once (`scripts/import_gyms.py`, which refuses to run
  again).
- **State and boards are mastered in the database.** `state` and `boards` in this file are
  a copy, refreshed by `python3 scripts/sync_gyms.py pull`. Do not edit them here: a push
  does not send them for a gym the database already has, and the next pull overwrites them.
  Change them with `scripts/gym_admin.py`.
- **`boards` is the list of every board a gym has**, empty for a gym without one. An entry
  is one board at one angle, with its hold sets when known and its own status (`reported` by
  a climber, or `confirmed`). The entries are ordered by layout id, then by angle from steep
  to shallow.
- **Nothing is ever deleted.** A gym that has closed, or whose board is gone, is closed
  with `gym_admin.py close`. Its line stays and its id is never reused.
- **`id`, `slug`, `countrySlug` and `citySlug` are frozen.** They are the gym's address on
  the content site. Change `name`, `city` or `country` freely; never change these four.
- **After every edit or pull**, run `python3 scripts/publish_gym_data.py` and commit the
  two copies it writes (`site/lib/gyms.generated.json`, `web/public/gyms.json`).
- **`boards.generated.json`** is the scripts' board table (`BOARDS` in
  `scripts/gym_lib.py`) as JSON, written by the publish script. Nothing ships it: a web test,
  which lands with the app's gym code, reads it to check that table against the app's
  board registry.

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
Names corrected by hand afterwards are part of the same file.

Most `address` and `website` values were read from OpenStreetMap in December 2026 with
`scripts/find_gym_addresses.py`, each one checked against the gym's own website before it
was taken, and are under the same credit and licence. The rest were written by hand.

The `instagram` handles were found in December 2026 with `scripts/find_gym_instagram.py`,
which takes a handle only from the gym's own website, when that page links exactly one
Instagram account and its name resembles the gym's. Every one was looked over before it was
written. A few were added by hand from the gym's own site. The handles in the address run's
sheet were not used.
