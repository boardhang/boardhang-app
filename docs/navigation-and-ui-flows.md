# Navigation & UI Flows

The app's navigation shell, the "active board" concept that drives every screen, and the main UI
flows (add/edit board, filter catalog, recently-viewed). Read this before changing tab wiring,
Home board management, or catalog filter state — these are cross-cutting and easy to break.

**Key files:** `MoonBoardApp.swift`, `RootTabView.swift`, `HomeView.swift`, `AddBoardFlow.swift`,
`HoldSetEditorView.swift`, `CatalogListView.swift`, `CatalogProblemDetailView.swift`,
`HoldFilterPickerView.swift`, `SettingsView.swift`.

## Navigation shell

`MoonBoardApp` creates the single `MoonBoardBLEManager` (`@StateObject` → `.environmentObject`),
attaches the SwiftData `.modelContainer`, and shows `RootTabView` in a `WindowGroup`.

`RootTabView` is a **three-tab** bottom nav (native `Tab` on iOS 18+, fallback below):
- **Home** — board management + logbook.
- **Settings** — global display & LED config.
- **Search** — the active board's problem catalog (`CatalogListView` inside a `NavigationStack`).

### TabRouter (cross-tab navigation)

```swift
@Observable final class TabRouter {
    var selection: RootTab = .home
    var listResetToken = 0   // bump to pop the Search catalog back to its list
}
```

Injected via `.environment(router)` so any descendant can switch tabs programmatically (e.g. Home
activating a board jumps to Search). It's **session-only** — never persisted, so the app always
launches on Home. `listResetToken` is incremented when a board is tapped while already active,
signaling `CatalogListView` to dismiss any open problem and return to the list.

The `SearchTab` is **keyed by the active board's id** (`.id(activeBoard.id)`), so switching the
active board fully rebuilds it. Each board's angle comes from `@AppStorage(board.angleKey)`.

## The active-board concept

*Which board Search browses and Home marks "Active".* Stored globally at
`@AppStorage("activeBoardId")` (`ActiveBoard.storageKey`, default Mini 2025 = 7). Resolved in
`RootTabView.activeBoard`: match it within the added-boards list, else fall back to the first added
board (so deleting the active board degrades gracefully). See
[multi-board-model.md](multi-board-model.md) for `AddedBoards` and how boards are registered.

- **Read by**: Home (green "Active" marker), Search (which catalog to show), Logbook/pyramid
  (indirectly, via board filter).
- **Written by**: Home only — on activate, and reassigned to the MRU front when the active board is
  deleted; the first board added becomes active, later adds don't change it.

## Key flows

### Add board (`AddBoardFlow`) — two steps

Triggered by Home's "Add board". Sheet shows available boards → tap one → `ConfigureStep` (which
reuses `BoardConfigForm`) → "Add board" fires `onAdd(board)`. Home then: sets it active if it's the
first, promotes it to the MRU front of `addedBoards`, dismisses. Note angle/hold-set choices in
`BoardConfigForm` are written to `@AppStorage` **live**; only the board's *membership* in
`AddedBoards` is committed on confirm.

### Edit board config (`HoldSetEditorView` → `BoardConfigForm`)

Triggered by swipe-to-edit on a Home board row. `BoardConfigForm` (shared with the add flow) mutates
`@AppStorage(board.activeHoldSetsKey)` and `@AppStorage(board.angleKey)` with a live board preview.
Changes save immediately; "Done" just dismisses. Deactivating a hold set makes the catalog re-filter
(problems needing that set disappear), and the catalog **prunes** any hold-filter positions that no
longer sit on an active set so the filter can't reference orphaned holds.

### Filter the catalog (`CatalogListView`)

A floating **FAB** (bottom-right): **tap** opens the full filter sheet; **long-press** fans the
status/attribute filters out in a radial menu. The sheet covers grade range (two-thumb slider),
min stars, status/attribute toggles (benchmarks, my ascents, not completed, not logged, favorites),
method, sort order, and a full-screen `HoldFilterPickerView` for the holds filter. Active filters
render as dismissible chips above the list. Changing the filter "signature" resets pagination.
Hold-set filtering itself is driven by the board config (above), via
`HoldSetMembership.isClimbable`.

### Recently-viewed (`CatalogListView` + `CatalogProblemPager`)

Swiping to a problem **in the catalog** (not the logbook) records it via `recordRecent`: move-to-
front, dedup, capped at 5, stored per board+angle. `CatalogProblemPager.Source` distinguishes
`.catalog(angle:)` (records recents) from `.logbook` (recentKey nil → never records). A pinned
"Recently viewed" section sits above the list (2 shown by default, expandable, with Clear) and
**ignores all filters** — it resolves stored ids against the full catalog.

## Settings (`SettingsView`)

Global-only config: appearance (System/Light/Dark), "show beta" (all 5 hold types vs. 3),
auto-light-on-swipe, show climb previews, and LED connection status (which opens `ConnectionView`;
calibration lives there now, not in Settings — see [ble-hardware.md](ble-hardware.md)).

## `@AppStorage` state key catalog

**Global:**

| Key | Type | Purpose |
| --- | --- | --- |
| `activeBoardId` | Int | active board (Search / Home marker) |
| `addedBoards` | CSV(Int), MRU | boards the user has added |
| `logbookBoardFilter` | CSV(Int) | which boards' ascents to show (empty = all added) |
| `appAppearance` | enum | theme |
| `showBeta` | Bool | show all 5 hold types |
| `autoLightOnSwipe` | Bool | auto-light while swiping catalog |
| `showClimbPreviews` | Bool | board thumbnail in list rows |
| `catalogMinStars` | Int | min rating filter |
| `catalogFilters` | CSV | status/attribute filters |
| `catalogMethods` | CSV | method filters |
| `catalogSortOrder` | enum | sort order |

**Per board (`_<boardId>`):** `activeHoldSets_<id>`, `flipped_<id>`, `angle_<id>`,
`catalogHoldFilter_<id>` (CSV of `"col-row"`, angle-independent).

**Per board+angle (`_<boardId>_<angle>`):** `catalogLowerGrade_…`, `catalogUpperGrade_…`,
`catalogRecentProblems_…` (CSV of problem ids, max 5, MRU).

## Web PWA routing

The `web/` PWA uses **TanStack Router** (`web/src/router.tsx`, code-based route tree, history
mode). Unlike iOS's session-only `TabRouter`, **the URL is the sole source of truth** for what the
catalog shows — browser back/forward works and every meaningful view is deep-linkable.

**Route tree:**

```
/                        → HomeScreen (the Home tab); no added boards → redirect to /boards
/boards                  → FirstBoard (first-run page); with a board added → redirect to /
/boards/add              → AddBoardPick  (add a board, step 1: which board)
/boards/add/$layoutId    → AddBoardSetup (step 2: angle and hold sets)
/boards/$layoutId/edit   → EditBoard     (angle, hold sets, remove)
/logbook                 → LogbookScreen
/settings                → SettingsScreen (global; appearance/theme, climb previews,
                           catalog data (per added board and angle: count, CSV
                           export, rebuild), logbook export/import, site links; plus the
                           admin-only BLE lab card)
/board/$layoutId/catalog → CatalogScreen  (search params below)
```

The bottom bar (`web/src/shell/Navigation.tsx`) has four tabs clustered left (`Home`,
`Logbook`, `Lists`, `Settings`) and `Search` pinned rightmost —
`[Home] [Logbook] [Lists] [Settings] … [Search]`. On the catalog the bar collapses to the one
tab you came from plus the live search field, which takes the rest of the width:
`[origin] [search…]`. The origin is the last of Home, Logbook, Lists and Settings visited, and
Home until one has been. Boards have no tab. Home is the current tab on `/` and on the
first-run page; a screen that belongs to no tab (the add and edit pages, the join route, the
logbook import) highlights none.

**Home (`web/src/home/HomeScreen.tsx`)** is where the app opens once a board is added. Top to
bottom:

- **Join a session:** one row (`sessions/JoinSessionRow.tsx`) that opens the join dialog (scan a
  friend's QR code, or paste their link). Hidden while a session is active; shown signed out too.
- **The active board's card:** its picture (installed hold sets, the same height on every
  board), full name, the setup line the add page uses (`40° · all hold sets` or
  `25° · 3 of 7 hold sets`, `setupSummary`), a "Browse problems" line and an arrow. The
  whole card opens its catalog (via `catalogNavTarget`).
- **Resume session:** the drawer's list (`useResumableSessions`), hidden while a session is
  active or when there is nothing to resume. As in the drawer, a tapped row stays up reading
  "Resuming…" while the server checks it, and a session that has ended gives way to "That
  session has ended." Each row carries its members' avatars, fetched
  for the listed sessions in one batch (`sessions/sessionRosters.ts`). Up to three members
  it reads "Anna, Leo and you" over the
  board name; past three, the session's name over "7 climbers · <board>" with three avatars
  and "+4" (`home/resumeRowText.ts`). No start time.
- **MoonBoard import** (`home/HomeImport.tsx`): a banner for people the import by login is open
  to (`available` in the overview, in a build with a key) who have not imported yet. Its Import
  button opens the login form in a drawer on Home (`LoginImportSheet`). While a request is open
  the import screen's status (`ImportStatusRow`: spinner, stage, cancel while it waits) takes the
  banner's place; an ending not yet seen shows the Logbook's card (`ImportNoticeCard`), which
  leads to `/logbook/import`. A refused send says why, for that visit. The banner's X hides only
  the banner, for good on this device, separately from the Logbook's own import banner. While the
  limit for all people together is reached (`full` in the overview) the banner says so and its
  button is off. The first-run page shows the same place under "Join a session".
- **Benchmarks** (`home/BenchmarksSection.tsx`): one card in two halves, hidden when both are
  empty. On top, how many of the board's benchmarks the climber has sent, with the grades behind a
  chevron ([data-model-and-logging.md](data-model-and-logging.md)). It needs a signed-in climber
  with something logged on this board, a logbook that has loaded, and the board's catalog on the
  device; the new ones wait
  for it, so nothing moves down as it arrives. While the logbook first loads, a skeleton
  (`home/HomeSkeletons.tsx`) holds the place, with room for as many new ones as the section last
  showed on this device for the board and angle (`home/newBenchmarksShown.ts`). The room for the new ones stays, under the progress once that
  is there, until they have first answered or failed. The skeleton goes away if there turns out to be
  nothing to show, or if the loads fail. Below it, the new benchmarks:
- **New benchmarks** (`home/NewBenchmarks.tsx`): the active board's new benchmarks at its
  angle, in the catalog's rows (`CatalogRow`), at most three.
  - **With grades picked** in the progress half, the ones in other grades are folded away under a
    row that counts them ("3 more in other grades"), which unfolds all of them. When
    more than three are in the picked grades, the rest of those get a row of their own above it
    ("4 more in 7A"). The strip keeps
    counting every new one, "Show all 5" opens them all and "Mark as seen" clears them all.
  - **How long one stays:** 30 days from the first visit to Home that could show it (a visit
    that cannot reach the server does not count). Opened
    often, that is 30 days from the day it became a benchmark in our catalog. After a long
    time away, everything added since the last visit is listed, for 30 days from the
    return. A device new to the board and angle starts with the last 30 days.
  - **Which ones:** the ones climbable on the installed hold sets that the climber has not
    sent. Signed in, the list waits for the logbook, so a sent one never shows and then
    goes; signed out, nothing counts as sent.
  - **Order** (`home/newBenchmarkOrder.ts`): around the climber's hardest send on the board
    first (one grade step below it to one above), then down to three steps below, then the
    rest, nearest first; inside each, newest first, then most repeats. With no sends: newest
    first, then most repeats.
  - **A row** opens that problem inside the catalog's `?newSince` view of the listed ones.
    The section stays.
  - **"Show all 4"** under the rows, only with more than three, opens that view. It also
    advances the slab's watermark, so the catalog banner does not announce the same
    benchmarks above them. `newUnsent=1` in its URL makes the view leave out the sent ones,
    as the section does, and wait for the logbook like it; the banner's view lists them too. The view starts from the
    benchmarks Home holds, and keeps them when the server cannot be reached. Opening it
    resets the catalog's filters, the status chips of a session on this board included.
  - **"Mark as seen"** in the "4 new" strip above the rows clears the list, folded ones included:
    only a benchmark added later brings it back. The progress above stays. It advances the
    watermark too. A message says how many were marked, with an **Undo** for five seconds that
    puts the list and the watermark back, also offline (unseen events that were never loaded
    are fetched then), and keeps a benchmark that arrived in the meantime. The button is not there while a listed
    event's problem is still being fetched, as it would clear that one unseen. Seen is kept per
    device, not in the account.
  - In a session on this board a row can be swiped to the queue, and shows its in-queue
    marker, as in the catalog.
  - The section is fetched again when the app comes back to the front, when the connection
    returns and when the account changes. A logbook that failed to load is loaded again at
    the first two as well, on every screen that uses it (`useEnsureAscentsLoaded`); the
    section stays up meanwhile.
  - A visit goes on record, and so starts the 30 days, in one place: when Home is in front
    of the climber and the section has settled, with something to list or not. Settled means
    that the server has answered this visit, the logbook is known, and the catalog cache
    holds every listed event's problem or the server has answered for them. A hidden tab fetches and records nothing.
  - With nothing to list this half is hidden.
  - The rows come from the device's catalog cache. Each time the benchmarks are fetched, Home
    also fetches those problems by id (`pullCatalogProblems`, not a sync of the slab) and
    updates the cache with them, unless the slab was never synced: an unsynced slab stays
    empty, as the benchmark progress and the catalog's first load rely on. That brings one the cache lacks, and leaves out one that
    was retired or is no longer a benchmark.
- **Last session:** the newest logbook day on this board at its angle ("today", "yesterday" or the date),
  up to three climbs, in the Logbook's own rows (`AscentRow`, without the edit pencil and
  without the board thumbnail, whatever the Logbook's preview setting); a row opens its problem in the Logbook (`/logbook?problem=…`) when this
  device's catalog cache holds it (the Logbook can only open those), else the plain Logbook. A
  "View more" link under the rows opens the Logbook. When the board's other angle has climbs from
  that day or later, a line says so ("2 more at 25° · today"). With
  nothing logged there it shows the Logbook tab's empty state (`NoAscents` in
  `web/src/logbook/EmptyState.tsx`, "No logged ascents yet", or "No ascents on <board> at <angle>" when
  there are climbs at the other angle or on other boards) and its Import from MoonBoard button. That appears
  only once the logbook has loaded, and stays up while Home reloads it; while it first
  loads, or the climbs' angles are looked up, the section is a skeleton; if the load fails, it shows nothing (unless climbs from an earlier load are at the
  other angle: then it says so). The empty state also stays away while the
  MoonBoard import above shows a banner, a status or an ending (or its first read is on its way),
  so that Home never offers the import twice; with climbs at the other angle it stays, to say so,
  without its import button.

Signed out, a **skeleton Last session** takes its place: three static skeleton rows shaped like
Last session's, under "Your climbs show up here. Sign in to start a logbook." and a Sign in
button that opens the sign-in dialog.

While the import by login is open to every account (`logbook_import_is_open()`, asked signed out;
the last answer is kept on the device), a **"Your logbook" card** takes that place instead: "Sign
in to import", and "Start a new logbook" under it. The first-run page has a row for it. Both live
on `logbook/loginImport/importTeaser.tsx`: the tap is remembered through the sign-in and the
profile, then the login form opens by itself. Closing the sign-in or leaving the page forgets it.
Where nothing can be sent and Home does not say why, it leads to `/logbook/import`.

**Boards (`web/src/boards/`).** The active board's full name sits at the left of the header on
every screen (`BoardsDrawer`, mounted in `AppLayout`), and is the one place to switch, add and
manage boards. It renders nothing while no board is added.

- **The drawer** slides up from the bottom over any screen. It is shell state, not a route, so
  it never changes the URL and adds no history entry (browser Back leaves the screen behind
  it). Top to bottom: the "That session has ended." notice, "Resume session" rows, the added
  boards as picture tiles three per row (`BoardTile`: picture with the board's hold sets, short
  name, angle), and a dashed "Add a board" tile (hidden once every registry board is added).
- **Tiles.** Tapping an inactive tile makes that board active and keeps the drawer open;
  tapping the active tile (outlined, "Browse") closes the drawer and opens its catalog, or,
  on that catalog already, only closes the drawer, so the search stays and no entry is added. The
  pencil in a tile's corner opens that board's edit page. A tile shows an amber
  sparkle in its top-left corner when its board has unseen new benchmarks, the active one included. Tile order is frozen while the drawer is open
  (activating a board moves it to the front of the stored order) and re-read on the next open.
- **Closing.** The drawer closes on a route change to anything that is not a catalog, on the
  active tile, and once a tapped session to resume turns out to be live. A catalog-to-catalog
  change keeps it open. While the tap is being checked the row reads "Resuming…"; a session
  that has ended keeps the drawer open, the row gone and "That session has ended." on top.
- **Back reopens it.** The drawer remembers the history entry it was on when its add tile or
  a pencil sent the user away. Coming Back to that entry reopens the drawer. The memory is
  dropped once the user lands anywhere outside `/boards/…` (a board was added or removed, a
  tab was tapped), so a later Back onto that entry shows the bare screen.
- **The catalog follows the active board, and the other way round**
  (`useFollowActiveBoard`). When the active board changes while another board's catalog is
  showing, the shell replaces the route with the new active board's catalog. When a catalog
  route shows an added board that is not active (browser Back onto an older entry, a shared
  problem link, "Add this board" on a preview), that board becomes active. So the header never
  names a different board than the catalog shows. Two cases are left alone: the preview of a
  board that is not added never becomes active by being shown (the header keeps naming the
  active board), and nothing happens on a route that is not a catalog. The active board is one
  value per browser profile, so a switch made in another tab also moves this tab's catalog. When the routed board already is the active one nothing happens, which
  leaves `?problem`, `?q` and the filters untouched.
- **Adding** is two full pages. `/boards/add` ("Which board?") lists every registry board;
  one that is already added says "You have this one" and opens its edit page.
  `/boards/add/$layoutId` ("How is it set up?") holds the angle and hold sets as a draft,
  starting from the store's values for that board, with an "Add board" bar docked in the
  shell's bottom slot. Nothing is stored until that button is pressed; it then adds the
  board, stores the setup, makes the board active and replaces the step with its catalog.
  The whole flow is one history entry: step 2 opens in step 1's place, and its back arrow
  puts step 1 back there. So Back from the new catalog leaves the flow, to wherever it was
  opened from, and browser Back from step 2 leaves it too.
- **Editing** is `/boards/$layoutId/edit`: the same angle and hold-set controls
  (`BoardSetupFields`), each change written to `boardStore` at once, with no Save. Editing
  does not make a board active. "Remove board" asks first on the page itself; confirming
  removes the board and goes to `/` (Home for the next board, or the first-run page).
- **First run.** With no board added, `/` lands on `/boards`: any session to resume from
  another device, one card with one "Add a board" button, and the "Join a session" row. Home also moves there if the last board goes while it is
  showing (removed in another tab). With a board added, `/boards` redirects to `/`.

**Climb previews:** `web/src/catalog/previewsStore.ts` holds four independent per-surface
toggles (`showClimbPreviews.catalog|logbook|lists|lastOpened` localStorage keys, all default on;
the legacy global `showClimbPreviews` key is ignored). Settings renders a switch per surface;
the catalog list header keeps its inline shortcut button, which flips only the `catalog` toggle.
The recents sheet follows `catalog`; `lastOpened` hides just the thumbnail inside the
last-opened bar, not the bar itself.

**Appearance / theme:** `web/src/shell/themeStore.ts` is a module store (mirrors `previewsStore`)
under the `theme` localStorage key (`light` | `dark` | `system`, default `system`, matching iOS's
appearance setting). It owns the imperative side-effects — toggling `.dark` on `<html>` and
rewriting the `theme-color` meta — resolving `system` via `matchMedia` and re-applying live when the
OS flips. A pre-paint inline script in `web/index.html` applies the saved theme before the bundle
loads so there's no flash of the wrong theme (it duplicates the resolve logic — keep the two in
sync). The light/dark token values live in `web/src/index.css` (`:root` / `.dark`).

**BLE lab (admin only):** `web/src/shell/BleLabSection.tsx` renders at the bottom of Settings
only when `useAuth().isAdmin` (the Supabase `app_metadata.role = "admin"` claim — see
[social-accounts-login-SETUP.md](social-accounts-login-SETUP.md) §5b). It drives two device-local
stores: the lab settings (`ble.lab.v1`: experimental path on/off, device picker, write mode) and
the Bluetooth diagnostics log (`ble.diag.v1`, written only while the lab is on). Changing a
setting disconnects the board first. What the lab changes in the Bluetooth client is in
[ble-hardware.md](ble-hardware.md); nothing else in the app reads these keys.

Guards (route `beforeLoad`): on the catalog, an unknown `layoutId` (not in the board registry)
bounces to `/boards`, which lands on Home or the first-run page; a
registry-valid but **un-added** board renders a read-only preview with an "Add this board" CTA
(it does *not* bounce). `/boards/add/$layoutId` sends an unknown id to `/boards/add` and an
already-added board to its edit page; `/boards/$layoutId/edit` sends a board that is not added
to `/boards/add/$layoutId`. Auth stays a header modal, not a route.

**Catalog search params** (`web/src/catalog/catalogSearch.ts`) — the whole catalog view state:
`q` (search), `grade` (ordinal `min-max` into `FONT_GRADES`, both bounds floored at 6A+ —
`GRADE_FILTER_FLOOR` — so stray sub-6A+ catalog grades never surface in the filter; the range
predicate treats them as 6A+; picked with a row of grade buttons (it scrolls sideways on touch, wraps when there is a mouse), `web/src/board/GradeRangeButtons.tsx`:
one tap is a single grade, a second tap fills in the range), `bench`/`fav` (`1`), `stars`,
`method`/`holds`/`status`/`list` (comma-joined), `setter` (comma-joined, each name
percent-encoded because setter names contain commas), `sort`, `angle`, `problem` (open problem
id), `newSince` (ISO timestamp — see below).
`list` is a CSV of saved-list ids the catalog is filtered by (OR'd — a problem passes if it's in
any); its membership is resolved from the offline lists store and the ids are pruned against the
board's live lists once loaded (a stale/foreign id self-heals out of the URL, but only after the
lists load so a valid deep-link survives a cold launch).
`setter` is the setter facet: an OR over exact (whitespace-trimmed, case-kept) setter names, picked
in a searchable sheet whose per-setter counts are *faceted* — each is the number of that setter's
problems that pass every other active filter, so zero-count setters stay listed but dimmed. The
sheet shows the top 100 by count until you type (`web/src/catalog/SetterFilterSheet.tsx`,
`setterOptions` in `filters.ts`). Each name is percent-encoded before the comma join, so a
hand-written link must encode it too: `?setter=Sev-Ron%2010%2C000` (the address bar shows it
encoded once more by the router). A name that sets nothing on the slab stays selected — captioned
"No problems match" and removable — rather than self-healing out of the URL like `list`.
Every param is **omitted at its default**
via a `stripSearchParams` middleware so URLs stay clean; `validateSearch` re-fills defaults on read.
`sortSecondary` is deliberately *not* in the URL (fixed tie-breaker).

**Load-bearing rules:**

- **URL, not localStorage, is truth for explicit routes.** Per-`(board,angle)` filters live in
  localStorage only as a **cold-launch seed** (`web/src/catalog/filterSeed.ts`) — read only by
  `catalogNavTarget`, which builds the catalog URL that Home, the boards drawer and the Search tab
  open. `CatalogScreen` writes the seed through on every filter change but never
  renders from it. There is no `searchStore`; the transient search query rides `?q`.
- **`AppLayout`** (`web/src/shell/AppLayout.tsx`) is the router-aware shell that owns the persistent
  search field: a debounced (`replace`) `?q` writer, the URL→input resync (Back/deep-link/board
  switch), and dropping a pending write on board switch. `Navigation` is fully prop-driven.
  Every route renders in its one `.app-scroll` container, so it resets that container to the top
  when the pathname changes (a search-only change such as `?q` or `?problem` keeps the offset).
  There is no scroll restoration: Back also lands at the top.
- **Sticky header**: the account chrome is a frosted `position: sticky` bar (first child of the
  `.app-scroll` container, so content scrolls under it and blurs through — `bg-background/50` +
  `backdrop-blur`, with an opaque `@supports` fallback where blur is unsupported; a hairline border
  plus a shadow that lifts once scrolled). It's a three-slot stack: a **top slot** for the
  environment banners (below), the **navbar** (right-aligned `AccountMenu`), and a **bottom slot**
  for the `SessionPill` (shown when a session is active, except on the catalog where `SessionBar`
  owns it), then two portal slots the catalog fills: the **filter-pill slot** (`headerFilterSlot`)
  and the **session-bar slot** (`headerSessionSlot` — `SessionBar` portals in while a session for
  the routed board is active, so the crew controls stay reachable as the list scrolls, issue #98.
  Past ~120px of scroll the full bar folds away and a floating `SessionBarPill` (docked
  centered below the header) takes over — lit problem + Queue/Share + a chevron that
  re-expands the bar in place; see `catalog/useScrollCollapse.ts` for the hysteresis and
  gesture rules, and [collaboration-sessions.md](collaboration-sessions.md) for the pill's
  behavior).
  Empty slots collapse (`.app-header-slot:empty`). As an iPhone Home Screen app the page
  starts below the status bar; `index.html` sets no status-bar style, because drawing under the
  bar gets the header blurred by iOS 26+. The bottom `Navigation` stays a solid
  grid-row bar. Stacking convention: the header (and everything hanging off it, like the
  session pill) sits at `z-40` — above in-page floating chrome such as the catalog's
  sticky FAB cluster (`z-30`), below portaled overlays (drawers/dialogs/popovers, `z-50`).
- **Angle** comes from `?angle` (never a fresh `getAngle()` in render); `CatalogScreen` mirrors the
  resolved angle back into `boardStore` so the boards drawer and the edit page stay coherent
  with a deep link. One exception: an angle the user just set, on the board's edit page or by
  adding the board, beats the URL. Browser Back from the edit page, or after adding a board
  whose catalog was shown earlier at another angle (its preview, say), lands on a catalog
  entry that still carries the older `?angle`, and mirroring it would undo that choice. So the
  edit page and the add flow mark the board in memory (`web/src/boards/angleEdited.ts`) and
  the catalog, finding the mark with a differing URL angle, replaces its URL with the stored
  angle instead. The mark lasts for the page load, so
  every older catalog entry for that board is corrected as Back reaches it; a pasted or shared
  link is a fresh page load and its `?angle` still wins. The catalog route remounts when its
  board or angle changes (`remountDeps`), so a switch never renders one slab's problems under
  another.
- **Problem drawer**: opening pushes history (Back closes it), paging/swiping `replace`s (URL tracks
  the current problem). A deep-linked problem resolves against the **full slab**, so it opens even
  when the active filters exclude it (prev/next then disable). The drawer's beta strip caps at 4
  cards — more clips collapse into a "+N View all" tile opening a grid sheet of all of them
  (`web/src/beta/BetaGridSheet.tsx`). Sheets stacked over the drawer (the beta player, and the
  grid sheet it can sit on) each push their own history entry via
  `web/src/beta/useHistoryBackClose.ts`, so Back unwinds player → grid → drawer instead of
  popping `?problem=`.
- **Share button** (drawer header, top-right, the same `Share2` glyph as the session share):
  hands a friend the canonical deep link `/board/{layout}/catalog?angle={angle}&problem={id}`,
  built by `web/src/catalog/problemShareUrl.ts` from the problem **row** (`layout_id`, `angle`,
  `source_catalog_id`) with `window.location.origin` — never from the address bar, which
  carries the sharer's filters and, on the logbook/list hosts, isn't a catalog URL at all.
  `shareProblem` calls `navigator.share` synchronously in the tap (Safari revokes the gesture
  across an `await`) with the link as `url` and "Name Grade" as `title` only — no `text`, which
  chat apps would post as a second bubble beside the link card; cancel is silent, any other rejection or a
  missing share API copies the link and toasts "Link copied", and with no clipboard either an
  error toast carries the link. These, and a failed Light up from the drawer, show at the top of
  the screen: on a phone the bottom edge is where the drawer's buttons are. The button dims
  while a share is in flight. Because
  `ProblemDetail` is shared, the button exists on the catalog, logbook and list-detail drawers.
  The recipient lands on the ordinary deep-link path (spinner until the slab syncs, "Add this
  board" banner if needed, angle mirrored into `boardStore`). Chat apps unfurl these URLs with a
  per-problem card served by Vercel functions on www — see
  [content-site.md](content-site.md#link-previews-for-shared-problem-urls-www).
- **Logbook problem drawer**: `/logbook` reuses the same `ProblemDetail` in its own `?problem`
  drawer (`web/src/logbook/logbookSearch.ts` — one param, same `stripSearchParams` + push-on-open /
  `router.history.back()` close as the catalog). It's history-integrated precisely *because*
  `/logbook` is a tab root (a pure-local-state drawer would make Back leave the tab). The pager
  **domain is the tapped row's day-session** — its resolvable problems, deduped by
  `source_catalog_id` in on-screen order — so prev/next stays within that date and never crosses
  into another day. Like CatalogScreen's recents `pagerStack`, the session is a state snapshot
  captured at tap time (the id in `?problem` can't name the session, since a problem logged on two
  days shares one id); a cold deep-link/refresh has no snapshot and falls back to the single open
  problem (prev/next off). Rows whose ascent has no resolvable catalog entry (user-created or
  uncached) aren't tappable.
- **PWA**: `vite.config.ts` sets `navigateFallback: '/index.html'` (+ `/assets/` denylist) so deep
  links and the OAuth return survive a hard load. `AppLayout` also mounts two iOS-only, environment-
  gated shell banners (`web/src/shell/{BleBrowserBanner,InstallBanner}.tsx`), driven by the detection
  helpers in `web/src/lib/pwa.ts`. Three mutually-exclusive banners:
    - **`BleBrowserBanner`** — non-dismissable, shown on any browser **without** Web Bluetooth (the
      board can't connect). Recommendation branches on `isIosLike()`: **Bluefy** on iOS, **Chrome**
      elsewhere (Android Firefox, desktop Safari/Firefox).
    - **`InstallBanner`** — real one-tap PWA install driven by `beforeinstallprompt` (Chrome/Edge/
      Samsung on Android + desktop Chromium). iOS never fires the event, so it's absent there.
    - **`FullscreenTipBanner`** — iOS-only (has Web Bluetooth, i.e. Bluefy): a dismissable tip to hide
      the browser bars via Bluefy's **☰ → Enter fullscreen** (Bluefy has no "Add to Home Screen";
      that's Safari-only and would lose Web Bluetooth). Auto-hides if the page reports fullscreen.
  Exclusivity: `BleBrowserBanner` needs no BLE; the other two need BLE. `InstallBanner`
  (`beforeinstallprompt`) never fires on iOS, where `FullscreenTipBanner` lives. All suppress once
  `isStandalone()`.
- **New-benchmark surfaces** (`web/src/catalog/benchmarkNewsStore.ts`) — a public-read events
  table (`benchmark_events`, migration 0018) drives four UI surfaces off the same source:
  the catalog banner ("N new benchmarks — view/dismiss") on the active slab, Home's "New
  benchmarks" section for the active slab, an amber sparkle on
  each such board's tile in the boards drawer, and the `?newSince=<iso>` deep-link view that
  renders only problems promoted after that timestamp. The device-local watermark (one per
  slab, `benchmarkSeen_${layoutId}_${angle}` localStorage) defaults to now-on-first-touch so
  a fresh install / first-ever sync never presents pre-existing benchmarks as new. "View",
  "Dismiss", and the R3 silent-advance (every unseen event on the slab is filtered out by
  uninstalled hold sets or is no longer a benchmark; not after a failed catalog sync, and an open
  catalog whose copy disagrees with the news syncs first) all advance the watermark, which drops the banner + tile mark in the same
  frame. Home's section does not go by the watermark. The device keeps the last visit to
  Home of each day per slab, and the date of a clear, in
  `benchmarkHome_${userId or 'anon'}_${layoutId}_${angle}`: per account, so another account
  starts as a new device, and not wiped on sign-out as the watermarks are.
  `newBenchmarksSince` turns those into the one date the section lists from: the
  newest visit that is 30 days old, or the clear if that is later. Its "Show all N" and
  "Mark as seen" advance the watermark like the banner's "View".
  `newSince` lives OUTSIDE `FilterState` — `filtersToSearch` and `filterSeed` skip it
  — so a filter tweak inside the deep-link view doesn't rewrite the URL and the seed never
  re-opens a stale `?newSince` on cold launch. When the
  slab lacks some of the events' problems as benchmarks, the catalog runs one delta sync per
  view. It re-pulls the whole slab only for a problem still absent after that which the
  server has (`pullCatalogProblems`). When that fails it is tried again once the
  connection returns or the app comes back to the front.
  When the view is empty its strip says why: still loading, the catalog could not be reached,
  hold sets not on the wall, other filters, or none left (`NewViewEmpty`).
- **Deferred**: scroll restoration (accepts jump-to-top on Back for now); the `holds` param is
  reserved but its picker UI is not built yet.

## Gotchas summary

- `TabRouter` is session-only; app always starts on Home. Use it (not global state) for cross-tab jumps.
- `SearchTab` is keyed by board id — changing the active board rebuilds it entirely.
- Active board is written by Home only; everything else reads it. Deleting it falls back to MRU front.
- Deleting/editing a board cascades: clears/updates its per-board keys and prunes the catalog hold filter.
- Recently-viewed is recorded only from the catalog source and ignores filters when displayed.
- Grade range is clamped to the board's actual grade list; catalogs load async off the main thread.
