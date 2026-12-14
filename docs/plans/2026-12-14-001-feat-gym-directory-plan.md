---
title: Gym Directory (Phase 1b) - Plan
type: feat
date: 2026-12-14
artifact_contract: ce-unified-plan/v1
artifact_readiness: implementation-ready
product_contract_source: ce-plan-bootstrap
execution: code
---

# Gym Directory (Phase 1b) - Plan

## Goal Capsule

- **Objective:** Ship a read-only directory of gyms with a MoonBoard: pages on the content site that search engines can read, and a map page in the web app. It starts from a list the app admin enters and keeps by hand.
- **Authority:** GitHub map issue 197 and the resolution of decision ticket 218 win over this plan. The mockup verdict in `web/src/prototype/GYM-DIRECTORY-NOTES.md` on the local `prototype/gym-directory` branch settles the look. Where both are silent, this plan decides.
- **Hard limits:** No database change, no `supabase/migrations/**`, no accounts, no submitting, no maintainers, no gym boards in My boards. No BLE or board-geometry change. iOS is out of scope. The name of the list's source and its raw file stay out of the repository.
- **Tier:** Standard (`AGENTS.md`): plan, work in a worktree, review, PR. Docs updated in the same PR.
- **Two parts, two PRs:** Part 1 (the list and the content site) builds from `main` now. Part 2 (the app) starts once the boards drawer PR 214 is merged.
- **Stop and ask when:** a requirement can only be met with a database, an account, or a change to how a board link sets the angle; or the place lookup cannot give a usable city for a large share of the list.
- **Tail:** the implementer opens each PR. Merging to `main` deploys the app. The content site deploys by hand (`site/CLAUDE.md`), so the owner runs that deploy after Part 1 merges, after Part 2 merges (it switches the map links on), and after every confirmed gym.

### Amendment, 2026-12-14 (owner decision, recorded on issue 197)

Decided after Part 1 was first built. Where this block and the text below disagree, this block wins.

- **Only gyms the app admin has checked are published.** The directory does not start with the whole list shown as unconfirmed. It starts empty and grows country by country, Sweden first. This replaces R1's "about 770 gyms" as the starting content and the Summary's first sentences.
- **The unchecked gyms stay in the repository, unpublished.** `gym-data/unchecked.json` holds the 757 leads with their ids and looked-up places. Nothing reads it but the review script. `gym-data/gyms.json` holds only checked gyms. Slugs are made when a gym is checked, not at import (changes KTD1 and KTD3 for leads).
- **Checking is done on a review sheet per country.** `scripts/gym_review.py sheet <country>` writes a CSV; the admin marks each row valid, not valid or a duplicate, and may fill in the board and angle; `scripts/gym_review.py apply` loads it. A lead turned down stays in `unchecked.json` with the reason.
- **"Not confirmed" now means "checked, board not known yet".** A gym the admin has checked but whose board is unknown is published with a hollow pin and the note "Board not known yet". R7's sentence about a public list that nobody has checked is dropped. The indexing rule is unchanged: such a gym's own page is not indexed.
- **The front page is not indexed while no gym is listed.**
- **Nothing reaches production until the owner says so.** PR 219 stays a draft; merging and the site deploy are the owner's steps.

---

## Product Contract

### Summary

Boardhang gets a public gym directory before anyone can submit a gym. About 770 gyms with a MoonBoard, worldwide, are copied once from a public list and kept as a file in the repository. The content site gets a front page, country pages, city pages and a page per gym, each with a small map. The app gets a "Find a gym" map page opened from the boards drawer. A gym is "Not confirmed" until the app admin fills in its board and angle by hand.

### Problem Frame

A climber who is travelling wants to know where the nearest MoonBoard is, and the map (issue 197) only planned for that in its last phase, after accounts, submissions and approval. The directory has two jobs: get Boardhang found through search ("moonboard in stockholm"), and be the place in the app to see where boards are. No outside evidence has been collected, so the first version is read-only and updated by hand.

### Requirements

**The starting list**

- R1. The list holds MoonBoard gyms only, worldwide, copied once from a public list as it stood in May 2026. Home boards on that list are left out. Nothing refreshes it automatically.
- R2. Every gym has a lasting Boardhang id that is never reused, a name, a position, a country and a city. Address and website are optional.
- R3. A gym is in one of three states: **not confirmed**, **confirmed** (the app admin has filled in its board type and angle), or **closed** (the gym or its board is gone).
- R4. The app admin changes the list by editing the file. Nothing is ever deleted from it; a gym that goes away becomes closed.

**Content site**

- R5. The site has a directory front page, a page per country, a page per city (every city, including a city with one gym) and a page per gym.
- R6. Each of those pages shows a small map of its gyms, with a filled pin for a confirmed gym and a hollow pin for one that is not confirmed. Every fact on the page is readable without the map.
- R7. A gym page that is not confirmed carries a clear note: "Not confirmed", this gym comes from a public list from May 2026 and nobody has checked which board it has or that it is still there.
- R8. A gym page that is not confirmed has a button that opens Boardhang with no board chosen. A confirmed gym page shows the board and angle and a button that opens that board at that angle in the app.
- R9. Every gym page has the link "Been here? Tell us which board it has". It starts an email to the site's contact address with the gym's name and id filled in. The same link takes corrections, and on a confirmed gym it reads "Something wrong? Tell us". The address is also shown as text beside it, for a device with no mail app.
- R10. A closed gym keeps its page at the same address. The page says it is closed, shows no board and no "open" button, and the gym leaves the maps and the lists.
- R11. Every directory page links to the map in the app, opened on that gym, city or country. The links appear once the app's map page has shipped.
- R12. Search engines may index the front page, country pages and city pages from the start, and a gym's own page only once it is confirmed. Closed gym pages are not indexed.
- R13. One switch takes every directory page out of search engines and out of the sitemap in a single deploy.
- R14. A gym's address never changes when it is renamed, confirmed, closed, or moved to a corrected city.

**App**

- R15. The boards drawer has a "Find a gym" row. The "Add your first board" page has a "Find a gym" link. Both open the map page, which works with no board added and signed out.
- R16. The map page shows a pin per gym (hollow or filled), a search box, a strip of gym cards that follows the map, and a "Near me" button. The app's header and bottom bar stay.
- R17. Location is asked only when "Near me" is tapped, never on load. Denied, unavailable and timed out each get a plain message on the page.
- R18. Tapping a pin or a card opens a sheet over the map with the gym: name, place, state, the board if confirmed, the "Tell us" link and the website. Back closes the sheet.
- R19. A confirmed gym's sheet has "Open this board". It opens the board at the gym's angle exactly as an existing board link does: an un-added board shows the ordinary preview, and an added board opens and takes that angle as its saved angle.
- R20. Search matches gym name, city and country. No match gets a plain message.
- R21. With no connection, or when the map cannot load, the search box and the gym cards still work and a message says the map needs a connection.
- R22. A link from the site opens the map page on a named gym (sheet open) or on a region. An unknown gym id opens the plain map.

**Privacy and wording**

- R23. The privacy page says: the map tiles come from a third party that sees the visitor's IP address and the area viewed, on both the site and the app; location from "Near me" stays on the device; what happens to a "Tell us" email; and that gym entries come from a public list.
- R24. Directory pages do not suggest that a gym or Moon Climbing endorses Boardhang, and say nothing about a board for a gym that is not confirmed.

### Gym states

| State | Pin | Gym page | In lists and maps | Indexed | In sitemap | Button |
| --- | --- | --- | --- | --- | --- | --- |
| Not confirmed | Hollow | "Not confirmed" note | Yes | No | No | Open Boardhang |
| Confirmed | Filled | Board and angle | Yes | Yes | Yes | Open this board |
| Closed | None | "Closed" note | No | No | No | None |

### Scope Boundaries

- Accounts, submitting a gym, approval, maintainers, "Ask to maintain": phase 4 of map issue 197.
- Adding a gym's board to My boards, and a board that follows the gym's setup: phase 2.
- Kilter and Tension gyms.
- Refreshing the list from any source, or a live link to where it came from.
- A separate map site or subdomain.
- Opening a gym's board without changing the saved angle. Gym links behave like today's board links.
- Photos and opening hours.
- Counting page views on the content site. Success is read from Search Console and from opens of the app's map page.

#### Deferred to Follow-Up Work

- A form in place of the email link, once messages by hand stop being enough.
- Structured data (JSON-LD) on gym pages, once gyms are confirmed and rich results are wanted.
- A static map image on site pages in place of the live map, if page weight or tile load becomes a problem.
- The Cloudflare managed robots and "Block AI bots" settings: re-check them after the first deploy (`docs/content-site.md`).

---

## Planning Contract

### Key Technical Decisions

- KTD1. **The list is a file in git, in the catalog's style.** The canonical file is `gym-data/gyms.json`, one gym per line, sorted by id, with frozen `id`, `slug`, `citySlug` and `countrySlug` stored on each record. Ids are minted once (`gym-0001` upward) and never reused. This mirrors `docs/catalog-data-pipeline.md`: git is canonical, we own identity, nothing is deleted.
- KTD2. **A publish script copies the list into both apps.** The site deploy uploads only `site/` and the app bundles only `web/`, so neither can read `gym-data/` at build. `scripts/publish_gym_data.py` writes `site/lib/gyms.generated.json` and `web/public/gyms.json`, both committed. A test fails when either copy is stale; nothing runs it automatically, so the runbook names the command. Precedent: `scripts/derive_holdset_membership.py` writes one JSON to two places.
- KTD3. **City and country come from a one-off place lookup, then hand review.** The source labels country by a rough box and has no city for most gyms. The import script runs once. It looks up each pin against Photon, asking for English names, at no more than one request per second, and caches every answer in a local file so a retry is cheap. Wrong or non-Latin place names are corrected by editing the output before the first commit; after that the committed file is canonical and git is the record of every correction. Nominatim is not used.
- KTD4. **Looked-up place names are OpenStreetMap data.** A bulk set of looked-up names is a derivative database under the ODbL. `gym-data/README.md` states that the city and country fields are © OpenStreetMap contributors under the ODbL, and every directory page credits OpenStreetMap. The repository is public, which meets the "offer it" duty.
- KTD5. **Site addresses are `/gyms`, `/gyms/{country}`, `/gyms/{country}/{city}`, `/gyms/{country}/{city}/{gym}`.** Slugs are frozen in the file, so a rename or a corrected city changes the text on the page and not the address (R14). A gym moved to a corrected city keeps its old `citySlug`.
- KTD6. **The app's map route is `/boards/find`.** It sits under `/boards/`, so the boards drawer's existing "reopen on Back" rule covers it with no change, and it cannot collide with the site's `/gyms`. `site/next.config.ts` gets `/boards/:path*` in its app-path redirect list.
- KTD7. **The indexing switch is one constant, `GYM_PAGES_INDEXABLE`, in `site/lib/gym-indexing.ts`.** One pure function decides robots and sitemap membership for every directory page from the gym state and that constant. Off means every directory page, the front page included, is noindex and absent from the sitemap. A constant needs the same deploy an environment variable would, and it is reviewed in git. A second constant beside it, `APP_MAP_LIVE`, is off in Part 1 and hides the R11 map links until Part 2 has shipped, so no indexed page links to an app route that does not exist yet.
- KTD8. **The map is MapLibre GL with OpenFreeMap tiles, as a pinned dependency in both apps, loaded lazily.** The mockup loads it from a CDN; production bundles it. In the app it is a dynamic import with a failure path, as the QR decoder is in `web/src/sessions/ScanToJoin.tsx`. Unlike that precedent, which only keeps a `.wasm` file out of the precache, the build gives the MapLibre chunk and its stylesheet a fixed name prefix and `globIgnores` in `web/vite.config.ts` gains a pattern for that prefix. No runtime cache rule is added for it, so offline the map falls back to the R21 message. Tiles are never precached, because OpenFreeMap's terms forbid it.
- KTD9. **Pins are a clustered GeoJSON source with circle layers, not DOM markers.** About 770 DOM markers at world zoom is slow and stacked pins cannot be tapped. Clusters split on zoom, confirmed gyms draw above unconfirmed ones, and hollow and filled are two paint styles of one layer.
- KTD10. **On the site the map is an enhancement.** `docs/content-site.md` asks for server components and pages readable in raw HTML. The map is the site's first client component. It mounts when it scrolls into view, the page reserves its space, and the gym list, the note and the buttons are server-rendered beside it.
- KTD11. **The app reads `/gyms.json` at runtime, not from the bundle.** The file is fetched when the map page opens and the service worker keeps a copy (stale-while-revalidate), so the page works offline after one visit, and a confirmed gym shows up on the second open after a deploy without waiting for an app update. The app host answers an unknown path with the app's HTML, so a response that is not valid JSON counts as a failed load.
- KTD12. **The sheet's gym lives in the URL as `?gym={id}`.** Back closes the sheet, a site link can open one, and a region link carries `?ll={lat},{lng}&z={zoom}`. A link with `?gym` centres on that gym at a fixed close zoom and ignores `?ll`. Analytics drops query strings already, so no redaction line is needed (`web/src/analytics.ts`).
- KTD13. **Board names and valid angles come from the app's registry.** A confirmed gym stores `layoutId`, `angle` and the board's display name, typed by hand when it is confirmed. A web test checks all three for every confirmed gym against `BOARDS` in `web/src/board/boards.ts`, so a wrong angle or name cannot ship.
- KTD14. **The site gets a test runner.** `site/` has none today. Vitest, pinned to the version `web/` uses, runs the pure functions in `site/lib/`. Pages are proved by `next build`.

### High-Level Technical Design

```mermaid
flowchart TB
  SRC[Public list, local file, not committed] --> IMP[scripts/import_gyms.py, run once]
  PH[Photon place lookup, cached] --> IMP
  IMP --> CAN[gym-data/gyms.json, canonical]
  HAND[App admin edits: confirm, close, correct] --> CAN
  CAN --> PUB[scripts/publish_gym_data.py]
  PUB --> SITEJ[site/lib/gyms.generated.json]
  PUB --> WEBJ[web/public/gyms.json]
  SITEJ --> PAGES[Site pages, sitemap, robots]
  WEBJ --> MAP[App map page /boards/find]
  PAGES -->|link with gym id or region| MAP
  MAP -->|Open this board| CAT[Catalog route, ordinary preview]
```

Confirming a gym is: edit `gym-data/gyms.json`, run the publish script and the script tests, merge (the app ships), deploy the site by hand.

### Sequencing

Part 1 is U1 to U6 and needs nothing from PR 214. Part 2 is U7 to U11 and needs PR 214 merged, because U7 edits `web/src/boards/BoardsDrawer.tsx` and `web/src/boards/FirstBoard.tsx`. U2's web copy and its registry test land in Part 1 so the data is already in place; from then on the app host serves `/gyms.json` publicly, before any app page uses it. U11 switches `APP_MAP_LIVE` on, and the site deploy after the Part 2 merge makes the map links appear.

### Risks & Dependencies

| Risk | Mitigation |
| --- | --- |
| City pages with one unconfirmed gym are thin, and they are indexed from day one (decided in ticket 218). | The switch in KTD7 removes them in one deploy. Watch Search Console after launch. |
| The list is a copy of someone else's public list. | Entries are shown as unconfirmed leads, the switch exists, and a closed or wrong entry is corrected by hand. |
| OpenFreeMap has no service guarantee and may stop without notice. | R21's no-map state on the app; on the site the facts never depend on the map. The style URL is one constant per app. |
| The place lookup returns a district or the wrong town for some pins. | A review pass over the output before the first commit (U1). Slugs freeze only when the reviewed list is committed. |
| The site and the app show different data for a while after a confirm, because the site deploys by hand. | The runbook in `docs/gym-directory.md` lists both steps. |
| MapLibre adds about 300 kB gzip. | Lazy chunk in the app, mounted on scroll on the site. |
| A link from the site opens a browser tab, not the installed app, so the user looks board-less. | Accepted. The map page and the board preview both work with no board. |

### Open Questions

- Deferred to implementation: the MapLibre GL version to pin (the current stable release when U5 starts), and whether `next build` needs any setting to generate about 1,000 static pages in reasonable time.
- Deferred to implementation: whether OpenFreeMap's own dark style suits both themes; if not, the map stays light in both.
- Deferred to implementation: the exact wording of the privacy sentences, drafted in U6 and U11 for the owner to read in the PR.

---

## Implementation Units

### U1. The canonical gym list and its import script

- **Goal:** Produce `gym-data/gyms.json` from the public list, with lasting ids, looked-up and reviewed places, and frozen slugs.
- **Requirements:** R1, R2, R3, R4, R14. KTD1, KTD3, KTD4.
- **Dependencies:** none. The owner supplies the local copy of the public list.
- **Files:** `scripts/gym_lib.py`, `scripts/import_gyms.py`, `scripts/tests/test_gym_lib.py`, `gym-data/gyms.json`, `gym-data/README.md`.
- **Approach:** `gym_lib` owns the record shape, slug making, id minting, validation and the one-record-per-line writer. `import_gyms` takes the list as a path argument, keeps commercial MoonBoard entries, looks up each pin with a cache and a delay flag, and refuses to run when `gyms.json` already exists. The README states the ODbL credit, the "never delete" rule and that the file is edited by hand from then on. Before committing, review the country and city spread and fix districts and non-Latin names in the output; slugs are made from the corrected English names.
- **Patterns to follow:** `scripts/catalog_lib.py` (`write_snapshot`), `scripts/fetch_boardsesh.py` (`--delay`), `docs/catalog-data-pipeline.md`.
- **Test scenarios:**
  - Slug making: accented names give ASCII slugs; a gym name with no Latin letters falls back to the gym's id.
  - A city or country name with no Latin letters gives an empty slug, and validation stops the write and names the gym.
  - Two gyms with the same name in one city get distinct slugs, and the first keeps the plain one.
  - The import refuses to run when `gym-data/gyms.json` exists.
  - A home board entry is left out; a non-MoonBoard entry is left out.
  - A failed lookup leaves the gym with a marked unknown city, and the validation step reports it and stops the write.
  - Validation rejects: a duplicate id, a duplicate address path, a confirmed gym with no `layoutId` or `angle`, a closed gym that still has a board, coordinates out of range, an empty or non-ASCII slug.
  - The writer's output is byte-identical when run twice.
- **Verification:** the unit tests pass, and `gym-data/gyms.json` holds about 770 records that pass validation with no unknown city.

### U2. Publish the list to both apps

- **Goal:** One command writes the site copy and the app copy, and a test catches a stale copy or a board the app does not have.
- **Requirements:** R3, R8, R19. KTD2, KTD13.
- **Dependencies:** U1.
- **Files:** `scripts/publish_gym_data.py`, `scripts/tests/test_publish_gym_data.py`, `site/lib/gyms.generated.json`, `web/public/gyms.json`, `web/src/gyms/gymData.test.ts`.
- **Approach:** The site copy carries everything the pages need, including closed gyms. The app copy carries only what the map needs and leaves closed gyms out. Both are written deterministically. The Python test rebuilds both in memory and compares them with the committed files. The web test reads `web/public/gyms.json` from disk, as `web/src/board/boardArt.test.ts` reads its files, and checks it against `BOARDS`.
- **Patterns to follow:** `scripts/derive_holdset_membership.py`, `web/src/board/boardArt.test.ts`.
- **Test scenarios:**
  - A committed copy that differs from a fresh build fails the test with the name of the stale file.
  - A closed gym is in the site copy and absent from the app copy.
  - Web test: every confirmed gym's `layoutId` exists in `BOARDS`, its `angle` is one of that board's angles, and its board name equals the registry's name.
- **Verification:** both generated files exist, and both tests pass.

### U3. Site data layer, indexing rule and sitemap

- **Goal:** Pure functions the pages share: look-ups by country, city and gym, the robots decision, the sitemap entries, the app links and the "Tell us" link.
- **Requirements:** R9, R11, R12, R13, R14, R22. KTD5, KTD7, KTD12, KTD14.
- **Dependencies:** U2.
- **Files:** `site/lib/gyms.ts`, `site/lib/gym-indexing.ts`, `site/lib/gyms.test.ts`, `site/lib/gym-indexing.test.ts`, `site/app/sitemap.ts`, `site/package.json`, `site/package-lock.json`, `site/vitest.config.ts`.
- **Approach:** `gym-indexing` exports the two constants (`GYM_PAGES_INDEXABLE`, `APP_MAP_LIVE`) and one function from page kind and gym state to "index or not". `sitemap.ts` keeps its hand-written entries and appends the directory entries that function allows. The app links are built from `APP_URL` in `site/lib/urls.ts`: the map on a gym, the map on a region (centre and zoom worked out from the gyms' positions), and the board link in the canonical form `docs/content-site.md` describes, with `angle` only when it is not the board's default.
- **Execution note:** write the indexing tests first; this rule is the part a mistake would make public.
- **Test scenarios:**
  - Switch on: front, country and city pages index; a confirmed gym indexes; an unconfirmed gym and a closed gym do not.
  - Switch off: nothing indexes, and the sitemap has no directory entry at all.
  - The sitemap lists every country, every city with at least one gym that is not closed, and every confirmed gym, and no unconfirmed or closed gym.
  - A city whose gyms are all closed has no sitemap entry and is not indexed.
  - The "Tell us" link encodes a gym name containing `&` and non-Latin characters, and its subject is the gym id followed by the name.
  - With `APP_MAP_LIVE` off, the map-link helpers return nothing.
  - The board link omits `angle` for the default angle and includes it otherwise.
  - Look-up by address path finds a gym through its frozen slugs after its display city has been corrected.
- **Verification:** the site's tests pass and `next build` succeeds with the generated sitemap.

### U4. Site pages: front, country, city and gym

- **Goal:** The four page kinds, server-rendered, matching mockup variant B without the map (U5 adds it).
- **Requirements:** R5, R7, R8, R9, R10, R11, R12, R24. KTD5, KTD10.
- **Dependencies:** U3.
- **Files:** `site/app/gyms/page.tsx`, `site/app/gyms/[country]/page.tsx`, `site/app/gyms/[country]/[city]/page.tsx`, `site/app/gyms/[country]/[city]/[gym]/page.tsx`, `site/components/gym-parts.tsx`, `site/app/layout.tsx`.
- **Approach:** Every page is statically generated from the data file (`generateStaticParams`, no other params allowed) and exports metadata with title, description, canonical, `og()` and the robots value from U3. Titles follow "MoonBoards in {city}". Lists and counts leave closed gyms out. A city or country whose gyms are all closed still has its page, with a sentence saying no gym is listed there now, noindex and out of the sitemap. The gym page has three renderings, one per state in the Gym states table. A row with no address or website is hidden. The map links of R11 render only when `APP_MAP_LIVE` is on, and never on a closed gym's page. The footer in `site/app/layout.tsx` gets a "Gyms" link. Each page credits OpenStreetMap for place names.
- **Patterns to follow:** `site/app/privacy/page.tsx` (metadata shape), `site/lib/og.ts`, the prototype pages under `site/app/prototype/gyms/` on the `prototype/gym-directory` branch for layout and wording.
- **Test scenarios:** Test expectation: none beyond U3 for logic; the pages are composition. Proof is the build plus these checks on the built site:
  - An unconfirmed gym page has the note, the "Tell us" link with the visible address, "Open Boardhang", and a noindex robots tag.
  - A confirmed gym page has the board and angle, "Open this board" pointing at the canonical board address, and no noindex tag.
  - A closed gym page says closed, has no board and no open button, and is noindex.
  - A city page with one gym renders, and its count sentence reads correctly for one gym and for zero confirmed.
  - An address that is not in the data file returns not found.
  - With `APP_MAP_LIVE` off, no page links to the app's map; "Open Boardhang" and "Open this board" are still there.
- **Verification:** `next build` generates every directory page, and the checks above hold in the built HTML for one gym of each state.

### U5. The small map on site pages

- **Goal:** Each directory page shows a live map of its gyms, loaded only when it scrolls into view.
- **Requirements:** R6. KTD8, KTD9, KTD10.
- **Dependencies:** U4.
- **Files:** `site/components/gym-map.tsx`, `site/package.json`, `site/package-lock.json`, and the four page files from U4.
- **Approach:** One client component takes a list of pins (position, filled or hollow, link) and fits the map to them; a single pin gets a fixed zoom. MapLibre is imported dynamically inside the component when it becomes visible. The container has a fixed height so nothing shifts. A tapped pin goes to that gym's page. The map style follows the visitor's colour scheme. The attribution control stays visible in its compact form. On touch, one finger scrolls the page and two fingers move the map (MapLibre's cooperative gestures). The container is labelled as a map of the gyms listed below, and the list beside it carries the same facts. When the library or the tiles fail, the container shows nothing and the page reads the same.
- **Patterns to follow:** `site/app/prototype/gyms/client.tsx` on the prototype branch (pin drawing, bounds fitting).
- **Test scenarios:** Test expectation: none automated; MapLibre needs WebGL. Checked by hand at phone and desktop width:
  - The front page, a country, a city with several gyms and a single gym each show the right pins, hollow and filled.
  - With scripting off, every fact and link on the page is still there.
  - With the tile host blocked, the page still reads correctly and nothing overlaps.
  - Dark colour scheme uses the dark map style.
  - On a phone, a one-finger drag that starts on the map scrolls the page.
  - Tabbing through the page does not get stuck in the map.
- **Verification:** the hand checks pass, and a production build's gym page loads no map script until the map is scrolled into view.

### U6. Part 1 paperwork: privacy, redirect list, docs

- **Goal:** The privacy page, the redirect list and the docs match what Part 1 ships.
- **Requirements:** R23, R24. KTD4, KTD6.
- **Dependencies:** U5.
- **Files:** `site/app/privacy/page.tsx`, `site/app/sitemap.ts`, `site/next.config.ts`, `docs/gym-directory.md`, `docs/content-site.md`, `docs/README.md`, `CONTEXT.md`.
- **Approach:** The privacy page gains the tile-host sentence, the "Tell us" email sentence and the public-list sentence, and names OpenFreeMap under "Who processes it"; its "Last updated" date changes in both places that carry it (the page and `site/app/sitemap.ts`). `site/next.config.ts` gets `/boards/:path*`, which also covers the existing `/boards` entry. `docs/gym-directory.md` is the new owner doc: the record shape, the states, the import and publish scripts, the runbook for confirming, correcting and closing a gym (the publish command, the script test command, both deploys), the indexing rule and how to flip the switch. `docs/content-site.md` records the first client component, the first programmatic layer and the switch, and links to the new doc.
- **Test scenarios:** Test expectation: none; documentation and one config line. Check that `/boards/find` on the apex redirects to the app host with its query string kept.
- **Verification:** the site builds, the redirect works on a local production build, and each doc states current behaviour once.

### U7. App: the map route without the map

- **Goal:** `/boards/find` exists, loads the gym list, and offers search and gym cards. It is reachable from the drawer and the first-run page.
- **Requirements:** R15, R16, R20, R21. KTD6, KTD11.
- **Dependencies:** U2, and PR 214 merged.
- **Files:** `web/src/gyms/FindGym.tsx`, `web/src/gyms/gymsStore.ts`, `web/src/gyms/gymSearch.ts`, `web/src/gyms/findGymSearch.ts` (URL search validation), `web/src/gyms/FindGym.test.tsx`, `web/src/gyms/gymSearch.test.ts`, `web/src/router.tsx`, `web/src/router.test.tsx`, `web/src/boards/BoardsDrawer.tsx`, `web/src/boards/BoardsDrawer.test.tsx`, `web/src/boards/FirstBoard.tsx`, `web/src/boards/FirstBoard.test.tsx`, `web/vite.config.ts`.
- **Approach:** The route is its own static route with no `beforeLoad`, so the `/` and `/boards` redirects never run for it and it renders with zero boards. `gymsStore` fetches `/gyms.json` once and exposes loading, loaded and failed. The service worker gets a stale-while-revalidate rule for that file. The strip shows the 20 gyms nearest a centre point that U8 will drive; until then, a default. Each card is a button whose name includes the gym, its city and its state. Search filters by name, city and country without case or accents; with a query the strip shows the matches, nearest first, and clearing it restores the nearest 20. While the file loads the strip shows placeholders and the search box is disabled. The no-match message has a "Clear search" button. The page keeps the shell's header and bottom bar; no tab is highlighted. The drawer row calls the drawer's existing remember-and-close steps before navigating.
- **Patterns to follow:** route and search validation in `web/src/logbook/logbookSearch.ts`; `web/src/test/renderWithRouter.tsx`; the input size idiom `text-base md:text-sm`.
- **Test scenarios:**
  - With no board added, `/boards/find` renders and is not redirected to the first-run page.
  - The drawer's "Find a gym" row navigates to the route and closes the drawer; Back reopens the drawer.
  - The first-run page's link navigates to the route.
  - Search "stockholm" lists Stockholm gyms; search with different case and without accents ("umea") still matches "Umeå".
  - Search with no match shows the no-match message and no cards.
  - The gym file fails to load, or the response is HTML and not JSON: the page says so and offers a retry.
  - While loading, the search box is disabled and placeholders show.
  - Cards show "Not confirmed" for an unconfirmed gym and the board and angle for a confirmed one.
- **Verification:** the web tests pass and the page works in a browser with the network off after one earlier visit.

### U8. App: the map

- **Goal:** The map fills the page under the search box, with clustered hollow and filled pins that drive the card strip.
- **Requirements:** R16, R21. KTD8, KTD9.
- **Dependencies:** U7.
- **Files:** `web/src/gyms/GymMap.tsx`, `web/src/gyms/mapLibre.ts`, `web/src/gyms/FindGym.tsx`, `web/src/gyms/FindGym.test.tsx`, `web/package.json`, `web/package-lock.json`, `web/vite.config.ts`.
- **Approach:** `mapLibre.ts` is the one dynamic import of the library and its stylesheet. The map chunk and stylesheet carry the fixed name prefix from KTD8 and are excluded from the precache. When the map stops moving, and the user is not touching the strip, the strip re-sorts to the 20 gyms nearest its centre. A search fits the map to the matches and filters the pins as well as the cards. Selecting a card flies the map to the gym and keeps that card first until the user next pans; selecting a pin scrolls its card into view. Tapping a cluster zooms to its bounds. The selected gym's pin gets a ring while its sheet is open. The pins are canvas, so the card strip is the keyboard and screen-reader route to every gym: the map container has a label, and hollow or filled is always paired with the words "Not confirmed" or the board's name. The style follows the app theme and changes when the theme does. `?ll` and `?z` set the starting view. When the import or the style fails, the page shows the R21 message above the cards and the map area collapses.
- **Patterns to follow:** `web/src/sessions/ScanToJoin.tsx` (dynamic import with a failure path), `globIgnores` and the runtime caching block in `web/vite.config.ts`, `web/src/prototype/GymMapPrototype.tsx` on the prototype branch (layout, legend, card strip).
- **Test scenarios:** MapLibre is mocked in jsdom.
  - The mocked map receives one source with a feature per gym that is not closed, each marked confirmed or not.
  - A rejected library import shows the "map needs a connection" message, and search and cards still work.
  - A map move-end event re-sorts the strip to the gyms nearest the new centre; it does not re-sort while the strip is being touched.
  - A search query narrows the map's source to the matching gyms.
  - `?ll=59.33,18.06&z=10` starts the map at that view.
  - Selecting a card asks the map to fly to that gym.
  - By hand: clusters split on zoom, stacked pins in one city can each be reached, a theme toggle swaps the style, and the strip does not collide with the bottom bar or the install banner.
- **Verification:** tests pass, the hand checks pass at phone width, and the production build shows the map library in its own chunk outside the precache list.

### U9. App: the gym sheet and links in

- **Goal:** A tapped gym opens a sheet with its details, held in the URL, and site links land on it.
- **Requirements:** R18, R19, R22. KTD12.
- **Dependencies:** U8.
- **Files:** `web/src/gyms/GymSheet.tsx`, `web/src/gyms/GymSheet.test.tsx`, `web/src/gyms/FindGym.tsx`, `web/src/gyms/findGymSearch.ts`, `web/src/boards/angleEdited.ts`.
- **Approach:** Selecting a gym pushes `?gym={id}`; closing the sheet goes back when the entry is its own, otherwise replaces the search. "Open this board" navigates with `catalogNavTarget`-style parameters for the gym's `layoutId` and `angle`. For a board the user has added it first writes the gym's angle to the board store, because `web/src/catalog/CatalogScreen.tsx` otherwise restores the stored angle after an angle edit in the same page load; the comment in `web/src/boards/angleEdited.ts` that says no in-app link carries another angle is updated. The "Tell us" link follows R9, with the same subject format as the site's and the contact address as a constant in the app, shown as text beside the link. Opening the sheet moves focus into it, and closing it returns focus to the card it came from. A gym with no website shows no website row.
- **Patterns to follow:** `web/src/components/ui/drawer.tsx`; `web/src/beta/useHistoryBackClose.ts` and `docs/solutions/design-patterns/stacked-sheets-share-one-history-entry-protocol.md`; `web/src/catalog/catalogNav.ts`.
- **Test scenarios:**
  - Opening `/boards/find?gym={id}` cold shows the sheet for that gym; closing it leaves the plain map and does not leave the app.
  - Tapping a card opens the sheet and Back closes it, staying on the map page.
  - `?gym=` with an unknown id shows the plain map with no sheet and no error.
  - Unconfirmed gym: the note and "Been here? Tell us which board it has"; no "Open this board".
  - Confirmed gym at a non-default angle: "Open this board" navigates to that board's catalog with that angle.
  - Confirmed gym at the default angle: the link carries no angle parameter.
  - After an angle edit on an added board in the same page load, "Open this board" for a gym at another angle opens the catalog at the gym's angle.
  - `?gym={id}` together with `?ll` centres on the gym.
  - Closing the sheet returns focus to the gym's card.
  - The mail link encodes a name with `&` and carries the gym id.
- **Verification:** tests pass, and a link copied from a built site gym page opens the app on that gym's sheet.

### U10. App: "Near me"

- **Goal:** One tap centres the map on the user, with a plain message for every way that can fail.
- **Requirements:** R17.
- **Dependencies:** U8.
- **Files:** `web/src/gyms/useNearMe.ts`, `web/src/gyms/useNearMe.test.ts`, `web/src/gyms/FindGym.tsx`.
- **Approach:** The location request is made only in the button's handler. While waiting, the button is disabled and says it is locating. Success shows a dot, centres the map, sorts cards by distance from the user and shows that distance on each card. When the nearest gym is more than about 200 km away, the map fits the user and that gym together. Failures are classified into denied, unavailable, timed out and unsupported, each with one sentence shown on the page; denied also says the browser will not ask again and points at search. Nothing is stored and nothing is sent.
- **Patterns to follow:** `web/src/sessions/cameraError.ts` (`classifyCameraError`, `describeCameraIssue`) and the persistent issue panel in `web/src/sessions/ScanToJoin.tsx`.
- **Test scenarios:**
  - Loading the page never calls the location API.
  - Success: the map is asked to centre on the returned position and the nearest gym's card is first.
  - Permission denied, position unavailable and timeout each produce their own message.
  - No location API (insecure context): the unsupported message.
  - A second tap after a denial shows the message again without throwing.
  - While the request is pending the button is disabled.
  - A position far from every gym fits the map to the user and the nearest gym.
- **Verification:** tests pass, and a hand check on a phone shows the browser's own question only after the tap.

### U11. Part 2 paperwork and mockup clean-up

- **Goal:** Docs and the privacy page match the app half, and the throwaway mockup is gone.
- **Requirements:** R23.
- **Dependencies:** U9, U10.
- **Files:** `site/app/privacy/page.tsx`, `site/app/sitemap.ts`, `site/lib/gym-indexing.ts`, `docs/navigation-and-ui-flows.md`, `docs/gym-directory.md`, `web/src/router.tsx`.
- **Approach:** The privacy page gains the "Near me" sentence and says the tile host applies to the app too; its date changes in both places. `APP_MAP_LIVE` is switched on, and the PR says the site must be deployed after the merge. `docs/navigation-and-ui-flows.md` gets the new route, the drawer row, the first-run link and the sheet's Back behaviour. `docs/gym-directory.md` gets the app half. The route list in the header comment of `web/src/router.tsx` gains the route. The local `prototype/gym-directory` branch is deleted once this PR is open; none of its files are copied in unchanged.
- **Test scenarios:** Test expectation: none; documentation.
- **Verification:** each doc states current behaviour once, and no file marked `PROTOTYPE` exists on the feature branch.

---

## Verification Contract

| Area | Command (from the area's folder) | Applies to |
| --- | --- | --- |
| Scripts | `python3 -m unittest discover -s scripts/tests -p 'test_*.py'` (repo root) | U1, U2 |
| App types and build | `npm run build` in `web/` | U2, U7 to U11 |
| App lint | `npm run lint` in `web/` | U2, U7 to U11 |
| App tests | `npm run test` in `web/` | U2, U7 to U10 |
| Site lint | `npm run lint` in `site/` | U3 to U6, U11 |
| Site tests | `npm run test` in `site/` (added in U3) | U3 |
| Site build | `npm run build` in `site/` | U3 to U6, U11 |

- Never run Prettier in `web/` or `site/`.
- A fresh worktree needs `web/.env` copied from the main checkout before the app tests run.
- Browser checks: Part 1 on a local production build of the site at phone and desktop width; Part 2 with the web browser test flow at phone width, including one pass with the network off.
- Every dependency added is pinned to the exact version the lockfile resolved.

---

## Definition of Done

**Part 1**

- `gym-data/gyms.json` is committed with about 770 validated gyms, reviewed places and frozen slugs.
- Both generated copies are committed and the stale-copy test passes.
- The site builds every directory page; one gym of each state reads as the Gym states table says.
- The indexing tests pass with the switch on and off, and the sitemap matches.
- The privacy page, the redirect list and the docs are updated in the same PR.
- The owner has read the privacy wording in the PR.

**Part 2**

- `/boards/find` works with no board, signed out, and with the network off after one visit.
- The drawer row, the first-run link, the sheet, "Open this board", "Near me" and a link from a site page each work on a phone.
- Every gym can be reached and its sheet opened and closed with a keyboard alone.
- `APP_MAP_LIVE` is on and the site has been deployed, so directory pages link to the map.
- The map library is a lazy chunk outside the precache.
- Docs and the privacy page are updated in the same PR.
- No prototype file, CDN script tag or fake "confirmed" mark remains.

**Both**

- Every command in the Verification Contract passes.
- Code from approaches that were tried and dropped is removed from the diff.
