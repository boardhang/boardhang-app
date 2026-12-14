# gym-data

`gyms.json` is the canonical list behind the gym directory: gyms with a MoonBoard, one per
line, sorted by id. How it is used, and the runbook for confirming, correcting and closing
a gym, are in [`docs/gym-directory.md`](../docs/gym-directory.md).

- **Edited by hand.** The list was imported once (`scripts/import_gyms.py`, which refuses to
  run again). From then on this file is the source, and git is the record of every change.
- **Nothing is ever deleted.** A gym that has closed, or whose board is gone, gets
  `"state": "closed"`. Its id is never reused.
- **`id`, `slug`, `countrySlug` and `citySlug` are frozen.** They are the gym's address on
  the content site. Change `name`, `city` or `country` freely; never change these four.
- **After every edit**, run `python3 scripts/publish_gym_data.py` and commit the two copies
  it writes (`site/lib/gyms.generated.json`, `web/public/gyms.json`).

## Where the data comes from

Gym names, positions and the `led` flag were copied once from a public list of MoonBoard
locations as it stood in May 2026. Home boards on that list were left out. Nothing refreshes it.

A few ids are missing from the sequence: twelve entries that were the same gym as another
entry were taken out before the list was first published. Those ids are not reused either.

The `city` and `country` fields were looked up from each gym's position with
[Photon](https://photon.komoot.io), which serves OpenStreetMap data. They are
© [OpenStreetMap contributors](https://www.openstreetmap.org/copyright) and are made
available here under the [Open Database License (ODbL)](https://opendatacommons.org/licenses/odbl/1-0/).
Names corrected by hand afterwards are part of the same file.
