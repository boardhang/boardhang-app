# Gym Directory

A read-only directory of climbing gyms with a MoonBoard. It is a list kept by hand in git,
shown as pages on the content site (`https://boardhang.app/gyms`) and as a map page in the
app (`https://www.boardhang.app/boards/find`). There is no database,
no account and no way to submit a gym: a visitor who knows a gym's board sends an email,
and the app admin edits the list.

**Key files:** `gym-data/gyms.json` (the canonical list) + `gym-data/README.md` (data
credit) · `scripts/gym_lib.py` (record shape, slugs, ids, validation, writer) ·
`scripts/import_gyms.py` (the one-off import) · `scripts/publish_gym_data.py` (copies the
list into both apps) · `scripts/confirm_gyms.py` (confirms gyms from a filled-in sheet) · `site/lib/gyms.ts` (look-ups and links) · `site/lib/gym-indexing.ts`
(the two switches and the indexing rule) · `site/app/gyms/**` (the four page kinds) ·
`site/components/gym-parts.tsx`, `gym-map.tsx`, `gym-map-canvas.ts` (shared pieces, the map)
· `web/src/gyms/**` (the app's map page). Tests: `scripts/tests/test_gym_lib.py`,
`scripts/tests/test_publish_gym_data.py`, `test_confirm_gyms.py`, `site/lib/*.test.ts`,
`web/src/gyms/*.test.ts(x)`.

## Data flow

```
public list (local file, not committed) ──► scripts/import_gyms.py   run once, refuses to run again
Photon place lookup (cached locally) ─────►        │
                                                   ▼
app admin edits by hand ──────────────► gym-data/gyms.json            CANONICAL, committed
                                                   │
                                                   │  scripts/publish_gym_data.py
                                    ┌──────────────┴──────────────┐
                                    ▼                             ▼
                  site/lib/gyms.generated.json            web/public/gyms.json
                  every gym, closed included,             not closed, null fields dropped,
                  plus holdSetNames                       state only when "reported"
                                    │                             │
                                    ▼                             ▼
                  site pages, sitemap, robots             served at www.boardhang.app/gyms.json
                                    │                             │
                                    │  links with a gym id        ▼
                                    └──────────────────────► app map page /boards/find
```

The site's deploy uploads only `site/` and the app bundles only `web/`, so neither can read
`gym-data/` at build time. That is why both copies are committed. Nothing runs the publish
script automatically; a script test fails when a committed copy is stale.

The site copy is the whole record plus `holdSetNames` (the names of `holdSets` in the same
order, or `null`), since the site has no board registry. The app copy drops `null` fields,
carries `state` only when it is `reported` (a gym with a `layoutId` and no `state` is a
confirmed one) and has no names: the app takes them from its registry.

The scripts keep one board table, `BOARDS` in `scripts/gym_lib.py`: each board's layout id,
name, angles and the hold sets a climber can switch on and off (a set that owns no hold,
Screw-on Feet, is left out). The publish script also writes it to
`gym-data/boards.generated.json`, which nothing ships: `web/src/gyms/gymData.test.ts` reads
it and fails when the table and `web/src/board/boards.ts` differ.

## The record

One gym per line in `gym-data/gyms.json`, keys in this order:

| Field | Meaning |
| --- | --- |
| `id` | `gym-0001` upward. Minted once, never reused, never changed. |
| `slug`, `countrySlug`, `citySlug` | The gym's address on the site: `/gyms/{countrySlug}/{citySlug}/{slug}`. **Frozen.** |
| `name`, `country`, `city` | What the pages show. Free to correct. |
| `lat`, `lng` | The pin. |
| `address`, `website` | Optional, `null` when unknown. A page hides the row. `website` starts with `http://` or `https://`. |
| `led` | Whether the board has LED lights, as the public list had it: `true`, `false` or `null`. Not checked by us. A page shows it only when `true`, worded as the list's claim. |
| `state` | `unconfirmed`, `reported` (a climber sent the board in from the app), `confirmed` or `closed`. |
| `layoutId`, `angle`, `boardName` | The board, for a reported or confirmed gym only; `null` otherwise. Validation rejects a board or angle the app lacks and a name that is not that board's. |
| `holdSets` | The board's hold sets that are on the wall: a sorted list of that board's hold-set ids, or `null` when not known. `null` for a gym without a board. |

Because the slugs are frozen, renaming a gym or moving it to a corrected city changes the
text on its page and not its address. A gym moved to another city keeps its old `citySlug`
and stays on the old city's page; the page is named after what most of its gyms say.

### States

| State | Pin | Gym page | In lists and maps | Indexed | In sitemap | Button |
| --- | --- | --- | --- | --- | --- | --- |
| Not confirmed | Hollow | "Not confirmed" note | Yes | No | No | Open Boardhang |
| Confirmed | Filled | Board and angle | Yes | Yes | Yes | Open this board |
| Closed | None | "Closed" note | No | No | No | None |

A city or country whose gyms are all closed keeps its page, with a sentence saying no gym
is listed there now. That page is noindex and out of the sitemap.

## Runbook

Every change is the same four steps: edit `gym-data/gyms.json`, publish, test, ship.

```bash
python3 scripts/publish_gym_data.py                               # writes the copies
python3 -m unittest discover -s scripts/tests -p 'test_*.py'      # list valid, copies fresh
(cd web && npm run test -- src/gyms)                               # board exists in the app
```

Commit the list and the copies together and open a PR. **Merging ships the app copy**
(`www.boardhang.app/gyms.json`). **The site does not deploy on merge:** run the manual
deploy in [`site/CLAUDE.md`](../site/CLAUDE.md) afterwards, or the gym pages keep the old
data.

- **Confirm a gym.** Set `"state": "confirmed"` and fill in `layoutId`, `angle` and
  `boardName` exactly as the board is written in `web/src/board/boards.ts` (for example
  `"layoutId": 3, "angle": 40, "boardName": "MoonBoard 2024"`). The web test rejects a
  layout the app does not have, an angle that board does not offer, or a name that differs.
- **Confirm many at once.** `python3 scripts/confirm_gyms.py SHEET.csv` reads a CSV with the
  columns `id`, `CONFIRM?`, `board` and `angle`, and confirms every row marked `yes` (dry
  run by default, `--apply` to write). The board is one of `2016`, `Masters 2017`,
  `Masters 2019`, `2024`, `Mini 2020`, `Mini 2025`. One bad row stops the whole load.
- **Correct a gym.** Change `name`, `city`, `country`, `lat`, `lng`, `address` or
  `website`. Leave `id` and the three slugs alone.
- **Close a gym.** Set `"state": "closed"` and set `layoutId`, `angle`, `boardName` and
  `holdSets` to `null`. Never delete the line.
- **Add a gym.** Append a line with the next unused id (one past the highest in the file,
  closed gyms included) and slugs made from its names: lower case, ASCII, hyphens. The
  address path must be unique. Validation rejects a duplicate id or path.

Messages arrive at the site's contact address from the "Tell us" link on every gym page.
The subject starts with the gym's id, which is how to find its line.

## Indexing and the two switches

`site/lib/gym-indexing.ts` holds one rule and two constants. Every directory page takes
its robots value from `robotsFor`, and `site/app/sitemap.ts` takes its entries from
`gymSitemapPaths`, so a page and the sitemap cannot disagree.

- **The rule.** The front page, and a country or city page that lists at least one gym, may
  be indexed. A gym's own page may be indexed only once it is confirmed. Everything else is
  `noindex, follow` and absent from the sitemap.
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
statically generated from the data file (`generateStaticParams`, `dynamicParams = false`),
so an address that is not in the file is a 404.

- A gym page has three renderings, one per state. An unconfirmed gym says nothing about
  which board it has. The one board fact shown without our checking is "LED lights: yes,
  according to the public list", on gyms whose `led` is `true`. No page suggests that a gym or Moon Climbing endorses Boardhang.
- "Open this board" on a confirmed gym is the app's canonical board link,
  `/board/{layoutId}/catalog`, with `?angle=` only when the angle is not 40° (see
  [content-site.md](content-site.md#canonical-urls-and-the-deep-link-mapping)). 40° is the
  default of every board in the app's registry; `web/src/gyms/gymData.test.ts` fails if
  that changes, because `DEFAULT_BOARD_ANGLE` in `site/lib/gyms.ts` would then be wrong.
- The "Tell us" link is a `mailto:` to the contact address with the gym's id and name as
  the subject. The address is also shown as text, for a device with no mail app.
- Every page credits OpenStreetMap for place names.

### The map

Each page shows a small map of its gyms (`site/components/gym-map.tsx`), filled pin for
confirmed, hollow for not confirmed. It is an enhancement: the list beside it carries the
same facts, and with scripting off or the tile host unreachable the page reads the same.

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
How it sits in the app's navigation (the sheet in the URL, Back, links in) is in
[navigation-and-ui-flows.md](navigation-and-ui-flows.md#web-pwa-routing).

- **The list** is fetched from `/gyms.json` when the page opens (`gymsStore.ts`), not
  bundled. The service worker serves it stale-while-revalidate (`web/vite.config.ts`), so
  the page works offline after one visit, and a newly confirmed gym shows up on the second
  open after a deploy without an app update. The app host answers an unknown path with the
  app's HTML, so a response that is not a JSON list of gyms counts as a failed load, with a
  retry button.
- **The cards** are the 20 gyms nearest the middle of the map, re-sorted each time the map
  stops moving (not while a finger is on the strip). A search matches gym name, city and
  country without case or accents; it shows every match, narrows the pins and fits the map
  to them. The cards are the keyboard and screen-reader route to every gym, because the
  pins are canvas.
- **Filters** sit under the search box: "LED lights" (the list's `led` flag) and one per
  board that at least one gym is confirmed to have, with its count. A board filter leaves
  only confirmed gyms, since an unconfirmed gym has no known board. Filters narrow the pins
  and the cards and combine with each other and with the search.
- **The map** (`GymMap.tsx`) is MapLibre GL with OpenFreeMap tiles, as on the site: one
  clustered GeoJSON source, hollow and filled circle layers, a ring on the selected gym. The
  style follows the app theme. `mapLibre.ts` is the only import of the library and it is
  dynamic. The build names its chunk, stylesheet and worker `maplibre-gl-*`; those are kept
  out of the service worker's precache (`globIgnores`) and nothing caches them at runtime.
  Tiles are never cached either: the tile host's terms forbid it.
- **No connection, or the map cannot load:** the page says "The map needs a connection",
  the map area goes away and the cards become a plain list. Search still works.
- **The sheet** (`GymSheet.tsx`) shows the gym's name and place, its state, the board and
  "Open this board" when confirmed, the list's LED line when `led` is `true`, the "Tell us" mail link with the address as text, and
  the website when there is one. "Open this board" behaves like any board link
  (`gymLinks.ts`).
- **"Near me"** (`useNearMe.ts`) asks for the location only when tapped, never on load. On
  success it centres the map, shows a dot and puts distances on the cards; when the nearest
  gym is more than about 200 km away it shows the user and that gym together. Denied,
  unavailable, timed out and unsupported each get one plain message on the page. The
  position is not stored and not sent anywhere.

## The import (already run)

`scripts/import_gyms.py` made the first `gyms.json` and refuses to run while that file
exists. It kept the commercial MoonBoard entries of the public list that have a real
position, looked up each pin's city and country against Photon (English names, at most one
request per second, every answer cached in a local file), applied a local file of reviewed
corrections, minted ids in list order and made the slugs from the corrected names. The
source file, the cache and the corrections are not in the repository. The looked-up names
are OpenStreetMap data under the ODbL; the credit is in `gym-data/README.md` and on every
directory page.
