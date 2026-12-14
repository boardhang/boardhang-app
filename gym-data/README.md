# gym-data

The data behind the gym directory. How it is used, and the runbook for checking, confirming,
correcting and closing a gym, are in [`docs/gym-directory.md`](../docs/gym-directory.md).

| File | What | Read by |
| --- | --- | --- |
| `gyms.json` | The published list: gyms with a MoonBoard that the app admin has checked. One per line, sorted by id. | The site and the app, through the copies `scripts/publish_gym_data.py` writes |
| `unchecked.json` | Leads nobody has checked yet, and leads that were turned down (with the reason in `review`). | Only `scripts/gym_review.py` |

- **Only a checked gym is published.** A lead moves from `unchecked.json` to `gyms.json` when
  the admin has checked it (`scripts/gym_review.py`).
- **Nothing is ever deleted from `gyms.json`.** A gym that has closed, or whose board is gone,
  gets `"state": "closed"`. An id is never reused, in either file.
- **`id`, `slug`, `countrySlug` and `citySlug` are frozen in `gyms.json`.** They are the gym's
  address on the content site. Change `name`, `city` or `country` freely; never these four.
- **After every edit of `gyms.json`**, run `python3 scripts/publish_gym_data.py` and commit the
  two copies it writes (`site/lib/gyms.generated.json`, `web/public/gyms.json`).

## Where the data comes from

The leads, a gym's name and position, were copied once from a public list of MoonBoard
locations as it stood in May 2026. Home boards on that list were left out. Nothing refreshes
it.

The `city` and `country` fields were looked up from each position with
[Photon](https://photon.komoot.io), which serves OpenStreetMap data. They are
© [OpenStreetMap contributors](https://www.openstreetmap.org/copyright) and are made
available here under the [Open Database License (ODbL)](https://opendatacommons.org/licenses/odbl/1-0/).
Names corrected by hand afterwards are part of the same files.
