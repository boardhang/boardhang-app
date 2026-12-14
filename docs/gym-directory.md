# Gym Directory

A read-only directory of climbing gyms with a MoonBoard. It is a list kept by hand in git,
shown as pages on the content site (`https://boardhang.app/gyms`). **Only a gym the app
admin has checked is published.** There is no database, no account and no way to submit a
gym: a visitor who knows a gym's board sends an email, and the admin edits the list.

**Key files:** `gym-data/gyms.json` (the published list) + `gym-data/unchecked.json` (leads
waiting to be checked) + `gym-data/README.md` (data credit) · `scripts/gym_lib.py` (record
shapes, slugs, ids, validation, writers) · `scripts/gym_review.py` (review sheets, loading a
filled-in sheet) · `scripts/publish_gym_data.py` (copies the published list into both apps)
· `scripts/import_gyms.py` (the one-off import of the leads) · `site/lib/gyms.ts` (look-ups
and links) · `site/lib/gym-indexing.ts` (the two switches and the indexing rule) ·
`site/app/gyms/**` (the four page kinds) · `site/components/gym-parts.tsx`, `gym-map.tsx`,
`gym-map-canvas.ts` (shared pieces, the map). Tests: `scripts/tests/test_gym_lib.py`,
`test_gym_review.py`, `test_publish_gym_data.py`, `site/lib/*.test.ts`,
`web/src/gyms/gymData.test.ts`.

## Data flow

```
public list (local file, not committed) ──► scripts/import_gyms.py   run once, refuses to run again
Photon place lookup (cached locally) ─────►        │
                                                   ▼
                                        gym-data/unchecked.json       leads, NOT published
                                                   │
                                                   │  scripts/gym_review.py sheet <country>
                                                   ▼
                                        review sheet (.csv)           the admin fills it in
                                                   │
                                                   │  scripts/gym_review.py apply <sheet> --apply
                                                   ▼
app admin edits by hand ──────────────► gym-data/gyms.json            PUBLISHED list, canonical
                                                   │
                                                   │  scripts/publish_gym_data.py
                                    ┌──────────────┴──────────────┐
                                    ▼                             ▼
                  site/lib/gyms.generated.json            web/public/gyms.json
                  every gym, closed included              not closed, null fields dropped
                                    │                             │
                                    ▼                             ▼
                  site pages, sitemap, robots             served at www.boardhang.app/gyms.json
```

The site's deploy uploads only `site/` and the app bundles only `web/`, so neither can read
`gym-data/` at build time. That is why both copies are committed. Nothing runs the publish
script automatically; a script test fails when a committed copy is stale (run the script
tests by hand, no CI runs them). No app screen reads `web/public/gyms.json` yet.

`gym-data/unchecked.json` is read by nothing but `scripts/gym_review.py`.

## The records

**A published gym**, one per line in `gym-data/gyms.json`, keys in this order:

| Field | Meaning |
| --- | --- |
| `id` | `gym-0001` upward. Minted once, never reused, never changed. |
| `slug`, `countrySlug`, `citySlug` | The gym's address on the site: `/gyms/{countrySlug}/{citySlug}/{slug}`. **Frozen.** |
| `name`, `country`, `city` | What the pages show. Free to correct. |
| `lat`, `lng` | The pin. |
| `address`, `website` | Optional, `null` when unknown. A page hides the row. `website` starts with `http://` or `https://`. |
| `state` | `unconfirmed`, `confirmed` or `closed`. |
| `layoutId`, `angle`, `boardName` | The board, for a confirmed gym only; `null` otherwise. |

Because the slugs are frozen, renaming a gym or moving it to a corrected city changes the
text on its page and not its address. A gym moved to another city keeps its old `citySlug`
and stays on the old city's page; the page is named after what most of its gyms say.

**A lead**, one per line in `gym-data/unchecked.json`: `id`, `name`, `country`, `city`,
`lat`, `lng`, `review`. It has no slugs: they are made when it is checked, from the names it
has then. `review` is `null` while it waits, and the reason once it has been turned down
(`"not valid: …"`, `"duplicate of gym-0123"`); a turned-down lead stays in the file so it is
not asked about again. A gym is in exactly one of the two files, and ids are minted across
both.

### States of a published gym

| State | Means | Pin | Gym page | In lists and maps | Indexed | In sitemap | Button |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `unconfirmed` | Checked: it has a MoonBoard. Which board is not known. | Hollow | "Board not known yet" note | Yes | No | No | Open Boardhang |
| `confirmed` | Checked, and the board and angle are filled in. | Filled | Board and angle | Yes | Yes | Yes | Open this board |
| `closed` | The gym or its board is gone. | None | "Closed" note | No | No | No | None |

A city or country whose gyms are all closed keeps its page, with a sentence saying no gym
is listed there now. That page is noindex and out of the sitemap. So is the front page
while no gym is listed at all.

## Runbook

### Check a country's leads

```bash
python3 scripts/gym_review.py countries                  # how many leads wait, by country
python3 scripts/gym_review.py sheet Sweden sweden.csv    # one row per waiting lead
```

Open the sheet in a spreadsheet and fill in the right-hand columns:

| Column | Fill in |
| --- | --- |
| `VALID?` | `yes` (real, has a MoonBoard), `no` (not a gym, gone, not a MoonBoard), `duplicate of gym-0123`, or leave empty to decide later |
| `correct name`, `correct city` | Only when what the sheet shows is wrong |
| `board`, `angle` | Both or neither. Board is one of `2016`, `Masters 2017`, `Masters 2019`, `2024`, `Mini 2020`, `Mini 2025`; angle is `25` or `40` |
| `address`, `website`, `notes` | Optional. Notes are kept as the reason on a `no` |

Save it as CSV and load it:

```bash
python3 scripts/gym_review.py apply sweden.csv           # dry run: prints what would change
python3 scripts/gym_review.py apply sweden.csv --apply   # writes gyms.json and unchecked.json
```

A `yes` with a board and an angle is published as confirmed; a `yes` without is published
as `unconfirmed`. A `no` or a duplicate stays in `unchecked.json` with the reason. An
unknown board, a board without an angle or an unknown id stops the whole load. Then
publish, test and ship as below.

### Every change: publish, test, ship

```bash
python3 scripts/publish_gym_data.py                               # writes both copies
python3 -m unittest discover -s scripts/tests -p 'test_*.py'      # lists valid, copies fresh
(cd web && npm run test -- src/gyms)                               # board exists in the app
```

Commit the lists and both copies together and open a PR. **Merging ships the app copy**
(`www.boardhang.app/gyms.json`). **The site does not deploy on merge:** run the manual
deploy in [`site/CLAUDE.md`](../site/CLAUDE.md) afterwards, or the gym pages keep the old
data.

### Edit a published gym by hand

- **Confirm a gym.** Set `"state": "confirmed"` and fill in `layoutId`, `angle` and
  `boardName` exactly as the board is written in `web/src/board/boards.ts` (for example
  `"layoutId": 3, "angle": 40, "boardName": "MoonBoard 2024"`). The web test rejects a
  layout the app does not have, an angle that board does not offer, or a name that differs.
- **Correct a gym.** Change `name`, `city`, `country`, `lat`, `lng`, `address` or
  `website`. Leave `id` and the three slugs alone.
- **Close a gym.** Set `"state": "closed"` and set `layoutId`, `angle` and `boardName` to
  `null`. Never delete the line.
- **Add a gym that was never a lead.** Append a line with the next unused id (one past the
  highest in both files) and slugs made from its names: lower case, ASCII, hyphens. The
  address path must be unique. Validation rejects a duplicate id or path.

Messages arrive at the site's contact address from the "Tell us" link on every gym page.
The subject starts with the gym's id, which is how to find its line.

## Indexing and the two switches

`site/lib/gym-indexing.ts` holds one rule and two constants. Every directory page takes
its robots value from `robotsFor`, and `site/app/sitemap.ts` takes its entries from
`gymSitemapPaths`, so a page and the sitemap cannot disagree.

- **The rule.** The front page, a country page and a city page may be indexed when they
  list at least one gym. A gym's own page may be indexed only once it is confirmed.
  Everything else is `noindex, follow` and absent from the sitemap.
- **`GYM_PAGES_INDEXABLE`** is the switch. Set it to `false` and deploy the site: every
  directory page, the front page included, becomes noindex and leaves the sitemap in that
  one deploy. Set it back to `true` and deploy to undo it.
- **`APP_MAP_LIVE`** is `false`. While it is, no directory page links to a map in the app.
  The helpers that build those links (`appMapUrl`, `appMapGymUrl`, `appMapRegionUrl`) exist
  and return nothing. The route they point at, `/boards/find` on the app host, is reserved:
  `site/next.config.ts` redirects `/boards/:path*` from the apex to www.

## The pages

`/gyms`, `/gyms/{country}`, `/gyms/{country}/{city}` and `/gyms/{country}/{city}/{gym}` are
statically generated from the published list (`generateStaticParams`,
`dynamicParams = false`), so an address that is not in it is a 404.

- A gym page has three renderings, one per state. A gym whose board is not known says
  nothing about a board. No page suggests that a gym or Moon Climbing endorses Boardhang.
- "Open this board" on a confirmed gym is the app's canonical board link,
  `/board/{layoutId}/catalog`, with `?angle=` only when the angle is not 40° (see
  [content-site.md](content-site.md#canonical-urls-and-the-deep-link-mapping)). 40° is the
  default of every board in the app's registry; `web/src/gyms/gymData.test.ts` fails if
  that changes, because `DEFAULT_BOARD_ANGLE` in `site/lib/gyms.ts` would then be wrong.
- The "Tell us" link is a `mailto:` to the contact address with the gym's id and name as
  the subject. The address is also shown as text, for a device with no mail app.
- Every page credits OpenStreetMap for place names.

### The map

Each page shows a small map of its gyms (`site/components/gym-map.tsx`), filled pin for a
confirmed gym, hollow for one whose board is not known. It is an enhancement: the list
beside it carries the same facts, and with scripting off or the tile host unreachable the
page reads the same.

- MapLibre GL, a pinned dependency, with OpenFreeMap vector tiles (no key, no service
  guarantee). The style URLs are two constants in `site/components/gym-map-canvas.ts`.
- The library and its stylesheet are a separate chunk, imported when the map's box scrolls
  into view. The box has a fixed height, so nothing shifts.
- Pins are one clustered GeoJSON source with circle layers, not DOM markers. A tap on a pin
  goes to the gym's page; a tap on a cluster zooms in; a tap on gyms that share a pin goes
  to their city's page.
- Cooperative gestures: one finger scrolls the page, two move the map.
- The style follows the visitor's colour scheme.
- MapLibre's worker ships as a separate file; `setWorkerUrl` points at the bundled copy.

## The import (already run)

`scripts/import_gyms.py` made `gym-data/unchecked.json` and refuses to run while that file
exists. It kept the commercial MoonBoard entries of the public list that have a real
position, looked up each pin's city and country against Photon (English names, at most one
request per second, every answer cached in a local file), applied a local file of reviewed
corrections and minted ids in list order. The source file, the cache and the corrections
are not in the repository. The looked-up names are OpenStreetMap data under the ODbL; the
credit is in `gym-data/README.md` and on every directory page.
