# gym-data-backup

This branch is a nightly, machine-written history of the gym directory's data. **Never edit
it by hand**, and never merge it into another branch: it shares no history with `main`.

- **The record is the `gyms` table in Supabase.** Every change to a gym is made there, in the
  table editor or with the owner's scripts on `main` (runbook: `docs/gym-directory.md` on
  `main`). Nothing reads this branch.
- **`gyms.json`** is the whole table as the last nightly run read it: every gym, closed ones
  included, one per line, sorted by id, with pins rounded to seven decimals. The workflow
  `.github/workflows/gym-backup.yml` on `main` writes it with `scripts/export_gyms.py` and
  commits only when it changed, so each commit holds one day's changes and its diff shows
  exactly the gyms that changed.
- **Gym photos are not here.** Their list and files are backed up by the same workflow to a
  private repository, so a photo that is taken down does not stay in a public history.
- **`web/vercel.json`** switches Vercel deployments off for this branch: the app's Vercel
  project builds every pushed branch from `web/`, and this branch has no app.
- This README and `web/vercel.json` are copied from `.github/gym-backup/` on `main` on every
  run. Change them there.

## Restore an old value

1. Find the gym's history. On GitHub, open the history of `gyms.json` on this branch; or, in
   a clone, run `git log -p -G '"id": "gym-0042"' origin/gym-data-backup -- gyms.json` (with
   the gym's id). Each commit that changed the gym shows its old line (`-`) and its new one
   (`+`).
2. Read the value you want back off the old line.
3. Set it back in the Supabase table editor, on the `gyms` row with that id. The next nightly
   run records the restore as a change of its own.

Editing `gyms.json` here restores nothing: the next run writes the table over it.

A line is not a row exactly as the table holds it. `countrySlug` and `citySlug` are the
columns `country_slug` and `city_slug` (the table refuses a change to those and to `id` and
`slug`). In `boards`, `layoutId` and `holdSets` are `layout_id` and `hold_sets`, and
`boardName` is not stored: leave it out when you copy a list of boards back. A hold-set id
its board does not have is left out of the line, as the site leaves it out.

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
written. A few were added by hand from the gym's own site.
