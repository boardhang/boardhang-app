# Data Model & Ascent Logging Lifecycle

The SwiftData persistence layer and how tries/ascents get logged, merged, and rolled up into the
logbook and grade pyramid.

**Key files:** `MoonBoardLED/Models/Ascent.swift`, `Problem.swift`, `HoldType.swift`,
`AppAppearance.swift`, `MoonBoardApp.swift` (container), and the logging UI in
`ProblemDetailView.swift`, `CatalogProblemDetailView.swift` (`CatalogProblemPager`),
`LogAscentSheet.swift`, `TryStepper.swift`, plus `LogbookView.swift` / `GradePyramidView.swift`.

## SwiftData models

The `ModelContainer` (in `MoonBoardApp.swift`) is created with **three** `@Model` types and **no
explicit `ModelConfiguration` and no migration plan**:

```swift
.modelContainer(for: [Problem.self, Ascent.self, FavoriteProblem.self])
```

### `Ascent`

One logged tick or attempt. Fields:

| Field | Notes |
| --- | --- |
| `id: UUID` | unique |
| `date: Date` | when it happened; day-of drives same-day merge & session grouping |
| `sourceCatalogID: String?` | catalog problem id, or **nil** for user-created problems |
| `problemName: String` | denormalized snapshot — survives deletion of the source problem |
| `problemGrade: String` | consensus grade at log time |
| `votedGrade: String` | climber's grade vote (defaults to `problemGrade`) |
| `tries: Int` | ≥1; `tries == 1` is a flash |
| `stars: Int` | 0–5; 0 = unrated |
| `comment: String` | defaults to `""`, never nil |
| `sent: Bool = true` | **send vs. attempts-only** (see below) |
| `boardLayoutId: Int = 7` | board layout id; default 7 (Mini 2025) backfills legacy ascents |

The model is deliberately **denormalized** — name/grade/catalog id are snapshots so an ascent
stays meaningful after the source problem changes or is deleted.

`sent` semantics:
- `sent == true` → counts as a completion, appears in the grade pyramid, `votedGrade` is meaningful.
- `sent == false` → attempts-only; shows in the logbook but excluded from the pyramid and completion
  credit, and `votedGrade` is forced to `problemGrade`.

### `Problem` (user-created)

`{ name, grade, createdAt, holds: [HoldAssignment] }`. `holds` is a `Codable` array persisted
inline. User-created problems live only on the Mini 2025 board, so there's no `boardLayoutId` here.

### `FavoriteProblem`

`{ catalogID: String (unique) }` — bookmarks a read-only catalog problem.

### Supporting Codable types (not `@Model`)

- `HoldAssignment` = `{ col, row, type }` (see [board-geometry.md](board-geometry.md)).
- `HoldType` enum (`start/left/right/match/end`), stored as its **String raw value**. Maps to BLE
  protocol letters and marker colors. `displayed(showBeta:)` collapses non-primary roles for display.
- `AppAppearance` enum, stored as a String raw value in `@AppStorage`.

## The logging lifecycle

There are two entry points that share the same shape: a **pending try counter** (`TryStepper`) that
gets flushed to an attempts-only `Ascent`, plus an explicit **"Log ascent"** path via
`LogAscentSheet` that writes a `sent == true` ascent.

### Pending tries + same-day merge

`TryStepper` mutates a `pendingTries` `@State` (no persistence yet). On the view leaving / problem
change, `flushPending()` runs:

1. Look for **today's un-sent attempt** for the same problem — `todaysAttempt()` matches on
   (`sent == false`) AND same calendar day AND same identity:
   - user problems: same `problemName`;
   - catalog problems: same `sourceCatalogID`.
2. If found → **increment** its `tries` (merge). Else → **insert** a new `Ascent` with
   `sent = false` and the resolved `boardLayoutId`.

This is why tapping the stepper across a session produces **one merged attempts row per day**, not
a pile of duplicates. Explicit sends (`sent == true`) are **never** merged — each is a new row.

- `ProblemDetailView` (user problems): flushes `onDisappear`; new ascents get `sourceCatalogID = nil`,
  `boardLayoutId = board.id` (7).
- `CatalogProblemPager` (catalog problems): flushes on swipe-to-next-problem and `onDisappear`; new
  ascents get `sourceCatalogID = problem.id`, `boardLayoutId = board.id`.

### Explicit "Log ascent" (`LogAscentSheet`)

Opens prefilled with `tries: max(pending, 1)` and `sent: true`; captures `votedGrade`, `stars`,
`comment`, `date`. Supports both create (nil ascent) and edit (mutate existing) modes. When
`sent == false`, it forces `votedGrade = problemGrade`.

### Web: a send absorbs the day's attempt row

The web client (`web/src/logbook/LogAscentSheet.tsx` + `catalog/ProblemDetail.tsx`) folds the
day's tries into an explicit send instead of leaving two rows for the day:

- "Log ascent" seeds the sheet's tries with *(today's unsent-attempt tries) + (pending stepper
  tries) + 1* — the stepper counts **failed** goes; the `+1` is the successful one. The sheet
  shows the breakdown ("N tries from earlier today **+ this send**" / "Tried on N earlier days"),
  so the auto-added send is explicit and the seeded total never reads as a silent off-by-one.
- On save, the send row carries the total and today's unsent attempt row is **soft-deleted**
  (`LogTarget.absorb`), so a day of tries + a send lands as **one** logbook entry.
- **Only while the send stays dated today.** Re-dating the send off today unfolds the absorb:
  the day's earlier tries belong to *today*, not the backdated send, so the send drops back to
  its own tries (`tries − earlierTriesToday`) and today's persisted attempt row is left in place.
  The never-persisted inline-stepper tries aren't written by the sheet — instead it returns
  `onSaved({ keptTodayTries: true })` so the caller (`ProblemDetail`) *keeps* its pending stepper,
  and its own deferred leave-flush persists them onto today's attempt row reliably (no fragile
  best-effort write that could silently drop them). The sheet reflects the unfold live — the
  count and Flash label update, the "+ this send" line hides, and a note says "Today's N tries
  stay as a separate entry". This is what keeps a backdated send from double-counting the day.
- Attempt rows from earlier days are untouched history — a send never rewrites a past day.
  Tries logged *after* a send start a new attempt row for that day under a random id, which
  then shows as its own entry. The tombstone of the absorbed row is never brought back.
- A problem **already sent today** (local day) asks before logging more — both "Log
  ascent" and the *first* tap of the inline try stepper open a confirm dialog ("Already
  sent today …"), so a duplicate same-day send or a post-send attempt row is always
  deliberate, never a mis-tap. Once confirmed, further stepper taps flow freely.

### Web: how the day's attempt row is found

The flush (`addAttemptTries` in `web/src/logbook/ascents.ts`) finds the row by **person,
problem and UTC day**, never by its id. It reads the signed-in person's live unsent row
(`sent = false`, `deleted = false`) for the problem, dated within that UTC day. The problem is
`source_catalog_id` for a catalog problem, and `user_problem_id` with no `source_catalog_id`
for a user problem. This mirrors the unique index `ascents_unsent_attempt_key` field for field,
so at most one row matches, whatever id it was saved under.

- **Found** → its `tries` and `date` are updated, nothing else, and only while the row is still
  live and unsent. The server row's `tries` is what gets added to; the local store's copy
  stands in only when the read fails.
- **Not found** → a new row is inserted under a **random id**. A send and a tombstone are not
  "found": neither is ever written to, and a tombstone is never brought back.
- **The insert loses a race** (another tab or device created the row first; the index refuses
  the second with `23505`) → one more lookup, and the tries are added to the row that won. If
  that round fails too, the save fails and the store is left as it was.

`ascents.id` is one primary key across everyone and the policies are owner-only, so the id of
an attempt row carries no meaning: two people logging tries on the same problem the same day
each get their own row. `supabase/migrations/tests/0002_logbook_sync_rls.sql` acts as two
people and pins the rules this rests on. Nothing is upserted on the tries path, and the absorb
delete only fires while the row still holds the folded tries (`absorbAttemptRow`).

One gap remains: two tabs that add tries to the same existing row in the same moment can lose
one tab's count (each reads, then writes).

The iOS app is **on hold** and does not absorb — it writes the send alongside the day's
attempt row, and its accumulate-flush trusts its local row copy. It also still finds the
attempt row by an id computed from problem and UTC day (`AscentSyncID`), which is the same
for every person. If iOS development resumes, it must adopt the web's lookup and mirror its
guards before anyone signs in on it: as it stands it stops syncing on a device that logs
tries after the web did the same day, and two people on iOS would clash on one id.

### Flash vs Session flash (web)

"Flash" is reserved for problems with **no logged history at all**. A one-try send on a problem
with any earlier-dated row (attempts *or* sends) is labeled **"Session flash"** — both in the
log sheet's tries stepper and on the logbook row badge (`triesLabel` in `tryBucket.ts`, history
derived in `problemHistory.ts`). A lone unsent attempt still reads "1 try", never a flash. The
grade pyramid is unchanged: it buckets by the row's tries count, so a session flash still lands
in the flash bucket.

## Logbook & grade pyramid

- **Logbook** (`LogbookView`) filters ascents by `effectiveBoardLayoutId` (not the raw
  `boardLayoutId`) against the `BoardFilter` CSV — see [multi-board-model.md](multi-board-model.md).
- **Web: the active board at its angle.** The Logbook tab (list and pyramid) and Home's Last session
  show the active board's climbs at the angle it is set to (`web/src/logbook/problemAngles.ts`).
  `ascents` stores no angle; each catalog problem has exactly one, so it is looked up by
  `source_catalog_id`: in the catalog cache, else on the server (including rows with `deleted` set),
  whose answers are kept in localStorage (`problemAngles`). A climb whose angle can't be found shows
  at every angle; after a failed request the server is asked again, every 15 s and when the
  connection returns. Neither screen shows any climbs until the board's first lookup is done, or
  while the angles of several newly loaded problems (an import) are looked up. The
  Logbook says how many climbs are logged at the other angle, above the list or in the empty state.
- **Grade pyramid** (`GradePyramidView`) includes only `sent == true` ascents, de-dupes to one
  ascent per distinct problem (earliest send kept, keyed by `sourceCatalogID` or `problemName`),
  groups by `problemGrade` (consensus, not the vote), and stacks by try bucket (flash / 2nd / 3rd /
  4+, see `TryBadge.swift`).
- **Benchmark progress** (web only, `web/src/logbook/BenchmarkProgressRows.tsx`) is the upper half
  of Home's Benchmarks section: a ring and count of sent / total benchmarks on the active board at
  its current angle, and how many are left.
  A chevron expands a two-way switch and one bar per grade. "All grades" (default): the ring and
  count cover every benchmark, while the bars stop at the user's hardest send (a grade with no
  sends below it keeps its bar). "Custom": the catalog filter's grade buttons set a
  range, and the ring, count and bars all follow it, as do the new benchmarks below; a pill with the
  filter icon names the range, and opens the grades like the chevron. The mode (`logbookBenchmarkRange`) and the
  expanded state (`logbookBenchmarkExpanded`) are remembered per device, the custom range per
  board (`logbookBenchmarkGrades_<layoutId>`), all in localStorage. Totals come from the cached
  catalog slab (no download is started; no cache → no progress) and count only benchmarks climbable
  with the installed hold sets. Tapping a grade opens the catalog on that grade's benchmarks not
  yet sent. The count waits for a logbook load that succeeded: after a failed one, a climb logged
  since would pass for the whole logbook. The slab is read again when Home has fetched new
  benchmarks into it. Every grade picked in Custom is remembered as the whole scale, so a harder
  benchmark added later is not left out.

## Settings live in `@AppStorage`, not SwiftData

All preferences use `@AppStorage`/UserDefaults, several as `"|"`-joined CSV. The full key catalog is
in [navigation-and-ui-flows.md](navigation-and-ui-flows.md); board-scoped keys are in
[multi-board-model.md](multi-board-model.md).

## Gotchas summary

- **No migration plan.** Renaming a `HoldType` case (or any stored enum raw value / model field)
  can cause a fatal `DecodingError` on launch — a migration shim was deliberately removed. Treat
  stored raw values as a wire format.
- `boardLayoutId` defaults to 7 to backfill pre-multi-board ascents; resolve board via
  `effectiveBoardLayoutId`.
- `sent == false` rows are attempts-only: excluded from the pyramid, `votedGrade` ignored.
- Same-day merge only applies to un-sent attempts; explicit sends always create a new row —
  but on **web** a send also absorbs (soft-deletes) today's attempt row after folding its
  tries in (see "Web: a send absorbs the day's attempt row").
- Ascents are denormalized on purpose — don't "normalize" by joining to `Problem`.
