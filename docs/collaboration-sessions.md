# Collaboration Sessions (web)

A **collaboration session** lets a crew of signed-in climbers filter the catalog against
*each other's* logbooks — "a project none of us has sent", "one Alice can coach me up". It is
an ephemeral, join-by-link grouping scoped to **one board**. Everyone keeps their own device
and catalog view; the session only changes what the *filters* can target. Web PWA only (no
iOS in v1).

Backend: [`supabase/migrations/0007_collaboration_sessions.sql`](../supabase/migrations/0007_collaboration_sessions.sql).
Client: [`web/src/sessions/`](../web/src/sessions/) plus the catalog + shell touch-points below.

## Session model

- **`sessions`** — one row per session: `owner_id`, `name` (≤60 chars), `board_layout_id`,
  `invite_token` (unguessable share secret), `expires_at`, soft-delete `deleted`, plus the
  "now on the wall" pointer `lit_problem_id` / `lit_by` / `lit_at` (0017 — see below).
- **`session_members`** — composite PK `(session_id, user_id)`; membership is the unit of
  sharing. Joining consents to sharing your sent/tried status for that board; leaving (row
  delete) revokes it.
- **Liveness** = `deleted = false AND expires_at > now()`. The **server is the authority**;
  the client's `expires_at` check is only a soft hint with a skew margin.

## The privacy boundary (load-bearing)

`ascents` RLS stays **owner-only** (migration 0002) — it is never relaxed. Cross-member
reads go through one minimal-projection `SECURITY DEFINER` RPC that projects **status only**:

- `session_member_ascents(p_session_id)` → rows `{ user_id, source_catalog_id, status }` with
  `status ∈ {sent, attempted}`, board-scoped, gated on caller membership **and** liveness.
  **Never** returns comments, dates, tries, grade votes, or stars. It is a **pure read** —
  it does not bump `expires_at`.
  - It `LEFT JOIN`s members to their ascents so **every member yields ≥1 row**: a member with
    no matching ascents emits a single marker row `(user_id, NULL, NULL)`. The result
    therefore carries the full, **server-consistent member set** in one call — the client
    seeds per-member Set-pairs from it, and a just-departed member is simply absent.
  - `unlogged` is inferred client-side by *absence* of a problem from a member's rows.

Because filtering is client-side, a member can effectively see another member's whole
sent/tried list for the board (not only aggregate matches). This is accepted — it's what
climbing partners tell each other out loud (R9).

## The session RPCs

The 0007 core is four RPCs; `list_my_live_sessions` (0016) is a later addition for cross-device
resume (see below).

| RPC | Gate | Purpose |
| --- | --- | --- |
| `join_session_by_token(token)` | token is **live** | The only sanctioned membership INSERT. Seats the caller, bumps `expires_at`, returns the session row **without** `invite_token`. |
| `session_member_ascents(p_session_id)` | member **and** live | The status-only cross-member projection (above). Pure read. |
| `touch_session(p_session_id)` | member **and** live | Bumps `expires_at` for manual refresh + rename. Members can't `UPDATE` `sessions` directly (owner-only), so this is their sanctioned expiry-bump path. |
| `session_invite_token(p_session_id)` | member (**no** liveness check) | Re-fetch the share secret on demand — so the token never enters the client cache/pointer. Membership-only so a still-member can retrieve it even for an ended session; harmless because `join_session_by_token` refuses the ended token. |
| `list_my_live_sessions()` (0016) | caller is a member | Enumerate the caller's **live** sessions (`deleted = false AND expires_at > now()`) for cross-device resume. Returns the `SESSION_COLUMNS` shape **without** `invite_token`. **Pure read** — never bumps `expires_at`, so listing on an idle second device can't revive a dying crew. |
| `set_session_lit_problem(p_session_id, p_problem_id)` (0017) | member **and** live | Set (or clear, on `null`) the session's "now on the wall" pointer; pins `lit_by = auth.uid()` / `lit_at = now()` server-side. **Never bumps `expires_at`** — see the lit-problem section below. |

Who may call: signed-in people only. Every RPC here is granted to `authenticated` and to no
signed-out caller (0023; the grant pattern is in
[`docs/solutions/architecture-patterns/anonymous-writes-through-security-definer-functions.md`](solutions/architecture-patterns/anonymous-writes-through-security-definer-functions.md)).

RLS: `session_members` has **no member-facing INSERT policy** (joins go only through the RPC);
the creator is seated by an owner-seat trigger. DELETE is self-leave **or** owner-removes-member.

## Expiry & liveness (KTD-6)

`expires_at` is bumped **only on explicit intent** — `create`/`join` inline, and manual
refresh/rename via `touch_session`. The projection RPC never bumps it, and passive foreground
refetches never bump it. That is deliberate: if passive activity kept the clock alive, the 24h
privacy backstop would never fire. Expiry is **per-session** — any member's explicit activity
keeps it alive for everyone; the 24h backstop only fires once *all* members go quiet.

## Client architecture

- **`sessionsStore.ts`** — the active session (lifecycle: create / join / leave /
  removeMember / rename / refresh), the roster, `selfId`, and per-member chip selections
  (`memberStatus`). The active-session pointer and `memberStatus` persist to `localStorage`
  keyed by session id (survive navigation + reload); `invite_token` **never** persists —
  it lives in volatile memory (creator) or is re-fetched via `session_invite_token`.
  `SESSION_COLUMNS` never selects `invite_token`. Identity-switch clear is wired from
  `AuthProvider.onAuthStateChange` (a shared device never inherits another user's session).
- **Removing the board drops you out of its session.** A session is tied to one physical wall,
  so removing a board on its edit page also calls `exitSessionOnBoard(layoutId)` (`sessionsStore.ts`),
  which reuses the two actions SessionBar offers: an **owner who is alone** ends the session
  (`endSession`), everyone else — a member, or an owner with company — only **leaves**
  (`leaveSession`), and the session lives on for the others. A session on any other board is
  untouched.
  - **Settle identity first.** `initSessions` resolves `selfId` without awaiting it, so a
    cold-launch owner can read as a non-owner; `exitSessionOnBoard` awaits `ensureSelfId()` before
    the ownership test, because an owner who "leaves" a solo session can never get back to it
    (both `list_my_live_sessions` and `session_invite_token` are membership-gated).
  - **Never decide the end branch from the cached roster.** `state.roster` is only written on
    create/join/resume/manual-refresh plus best-effort realtime nudges, so a roster still reading
    `[self]` while someone has since joined would end a session they are using — and ended is
    gone. `exitSessionOnBoard` reloads the roster first and ends only on a server-confirmed
    `length === 1`; `loadRoster` writes a **new array** on success and leaves the old reference
    untouched on failure, so an unchanged reference means "unconfirmed" and falls through to the
    recoverable leave.
  - **The board goes first.** Removal is local state and must not wait on a network call that has
    no timeout, so `handleRemove` in `boards/EditBoard.tsx` removes the board, starts the exit for
    its toast, and leaves the page without waiting. The confirm sentence on that page says that
    removing the board takes the user out of the session when the active session is on it.
    A failed exit retires the session on this device (`endActiveSessionLocally`) and reports which
    exit failed via `SessionExitError.intent` — a failed *end* leaves a session that is still live
    and still joinable through its invite token, which the user must be told; a failed *leave*
    only means the others may still see them until it lands.
  - **A failed exit is queued, not forgotten** (`sessionsPendingExit` in localStorage). Retiring
    locally is not the whole story: the membership row survives, so the crew still sees the user's
    status and the session reappears under "Resume session" — where tapping it re-adds the very
    board they removed (`sessionNav` activates the board deliberately). `leaveSession` /
    `endSession` queue the unfinished write themselves, so **every** Leave affordance inherits the
    guarantee, and `retryPendingExits()` finishes it on app start and on the `online` event.
    The queue is dangerous if it outlives the intent, so: entries carry `queuedAt` and expire with
    the 24h session backstop; `joinSession` / `resumeSession` **cancel** a queued exit for the
    session being re-entered (otherwise a queued `ended` would soft-delete a session the user
    deliberately came back to); entries are shape-checked on read (the key is user-writable); the
    cap of 5 is **per user id**, so neither a global truncation nor another account's retry can
    silently drop a user's revocation; one pass runs at a time and the closing write merges rather
    than overwrites, so an exit queued mid-pass survives. Expiry remains the backstop for anything
    that never lands.
  - Every `await` in `exitSessionOnBoard` re-asserts that the active session is still the one it
    captured — `endSession`/`leaveSession` act on whatever is active *then*, and a cross-tab adopt
    or a resume could otherwise hand the destructive write to a different session.

- **Cross-tab coherence.** `initSessions` wires a `storage` listener (and the `online` retry) —
  `boardStore` already followed the added/active board across tabs, and until sessions did the
  same, one tab could hold a session on a board another tab had removed. Another tab clearing the
  pointer retires here; a different session id is adopted **on the same terms as `initSessions`**
  (local expiry check + `refreshActiveSession`, so an adopt of a dead or unreadable pointer fails
  closed); a same-id rewrite (the lit pointer re-persisting) is ignored, since the in-memory
  session is fresher. Note the passive tab may still show "You were removed from the session"
  first: the realtime member-left broadcast usually beats the local write, and suppressing that
  properly needs a self-exit marker the acting tab writes *before* the DELETE — not done here.
  - The config drawer warns before the fact ("you'll drop out … and end it if you're the only one
    in it") when the live session is on the board being removed.
- **`memberAscentsStore.ts`** — the projection: per-member `{ sentIds, loggedIds }` Set-pairs,
  seeded from the server-consistent snapshot (marker rows → empty Sets, so a zero-ascent
  member is never dropped from the AND-across predicate). Refetched on active-session change, on
  foreground (`visibilitychange`), on realtime reconnect (debounced with the other nudges), on
  manual refresh, and — while the projection is **in use**, meaning the tab is visible AND at
  least one component is subscribed — once the map passes `REFRESH_AFTER_MS`, so it is *replaced*
  rather than dropped. That last trigger exists because a tab held continuously in the foreground
  (the normal way this is used at a gym) never fires `visibilitychange`, so nothing refetched and
  the map died under the user mid-scroll — and an unready projection makes `applyFilters` skip the
  whole per-member clause, widening the list from a filtered handful to every problem. The
  subscriber half of "in use" is load-bearing: the store stays activated for the session's
  lifetime (the hook has no teardown), so a visibility check alone would keep pulling the crew's
  data while the user sits on Settings. Once dropped, it retries at `RETRY_AFTER_MS` so a brief
  outage is not permanent — the pre-expiry branch cannot re-arm itself, since the drop nulls
  `fetchedAt`. Every response is gated on a monotonic `fetchToken`, bumped on each fetch and on
  every invalidation, because a session-id check alone cannot tell a current response from one
  superseded by a newer fetch or by the drop itself — landing a stale response would resurrect a
  purged map *and* stamp it with a fresh deadline.
  A **max-age** (5 min) drops the cached map — enforced by both a timer and an on-read age check,
  the latter scheduling a `notify()` so the drop reaches subscribers that did not trigger it —
  bounding a departed member's residual exposure. The drop is evaluated **before** the refresh on
  every tick, so the bound can never be starved by a refresh that keeps failing.
- **`filters.ts`** (`matchesSessionStatus`) — the predicate: **OR within a member's row, AND
  across member rows, empty row = ignore**. When a session is active it replaces the
  single-user status clause (self is member row #1), gated on the projection's single atomic
  readiness flag so the list is never blanked mid-load.
- **UI** — `catalog/MemberStatusRow.tsx` (the single-user row, solo only) +
  `catalog/SessionStatusRows.tsx` (the per-member rows, shared verbatim by the Filters sheet's
  `FilterControls` and — when the user has **pinned** the Ascent-status facet — the header's nav
  control, so the two surfaces can't drift). A member is **one line**: avatar, visible name, and
  the three statuses welded into a single segmented `ToggleGroup` (`spacing={0}`), fully
  controlled off `row.selected` and still reporting per-key toggles so multi-select survives.
  One line is load-bearing — free-standing chips wrap at popover width, and identical labels in
  every row make the segment boundaries line up into scannable columns. All three status
  PICKERS — these rows, the sheet's single-user row, and the pinned control's solo body — share
  `STATUS_SHORT_LABELS` (Sent / Tried / Not logged) so no two word an option differently; it
  diverges from `STATUS_LABELS` only on Attempted → Tried. `STATUS_LABELS` stays canonical
  wherever a status stands alone (chips, the pinned control's collapsed label, every accessible
  name) and is each option's `title`. The
  pinned control is *not* suppressed in a session: it swaps its single-user chips for the same
  member rows and is labelled by how many **members** are filtered (`Status (2)`). Unpinned, the
  facet still leaves a trace — `describeActiveFilters` emits one collapsed `Status (n)` chip in
  the same slot, with the same label, so pinning changes only the affordance, not the reading.
  Removing that chip, the control's Clear, and the sheet's "Clear filters" all route to
  `clearAllMemberStatus()` (one store write + persist), because per-member status is **not** in
  `FilterState` — no `resetFilters`/`facetClearPatch` result can express it, which is why
  `FilterChip` is a union of `patch` and `onRemove`.
- **Two facts, one selector** — `sessionStatusFacet()` (`useSessionFilterRows.ts`) is the single
  source every header affordance reads, so none can drift from the predicate. It returns
  `members` (how many climbers you picked statuses for) and `applied` (whether the list is
  actually using them, mirroring `applyFilters`' own `ctx.session.ready` gate). They are separate
  because a selection can exist without being applied: with an unready projection the per-member
  clause is skipped and the list is widened — routinely, since the projection has a **5-minute
  max-age**. Collapsing the two produced both of this facet's bugs: count without `applied` and
  the header claims a filter the list isn't running; drop the count when unapplied and a filter
  you set vanishes with no trace.
- **Three states, not two.** Selected **and** applied → the accent-filled control (or chip).
  Selected but **not** applied → `facetPaused()`: same `Status (n)` label, rendered dashed and
  dimmed, with "filtering paused, showing all problems" in the **accessible name** (dimming
  reaches neither a screen reader nor a colour-blind user). Nothing selected → plainly off. The
  FAB badge is the one exception — a bare number cannot express "paused", so it counts only
  applied filters. Clear affordances key off `members > 0` alone, never `applied`: paused
  selections still exist and reapply, so gating Clear on readiness would strand them.
- **The context types are unions, not optional fields** (`FacetContext`, `ChipContext`) — in a
  session, `sessionStatus` is required. As an optional field a new caller could pass
  `inSession: true`, silently get "no status filter", and reintroduce the original bug with no
  compiler complaint.
  `catalog/useMemberSenders.ts` (the **sends pill**: in a session, a row with ≥1 sender
  gains a third row — a neutral pill with a green "sent" check + an `AvatarGroup` of the crew
  who sent it, **self included** and first, capped at 3 + `+K`. The name-line self-check is
  suppressed in a session since the pill is the sole home for send status; solo browsing is
  unchanged. Dimmed when the projection is paused/stale so it never shows crisp "who" the filter
  itself no longer trusts), `catalog/SessionBar.tsx`
  (in-context bar: rename, members, Share, Leave, plus stacked cross-device Resume rows for
  this board above StartBar; a single **`+`** launcher button when solo. While a session for the
  routed board is active, CatalogScreen portals the bar into the shell's sticky-header slot —
  `shell/headerSessionSlot.ts`, issue #98 — so the crew controls stay reachable as the list
  scrolls. To give the viewport back, the full bar only shows near the top of the list: past
  ~120px of scroll it folds away (`catalog/useScrollCollapse.ts` — hysteresis so it never
  flickers at the boundary) and `catalog/SessionBarPill.tsx` takes over — a floating pill
  showing the lit problem (tap opens its detail), Queue/Share, and a chevron that re-expands
  the full bar in place until the next real scroll gesture. The pill docks centered just
  below the header. The start/resume states stay in-flow and never collapse),
  `sessions/ShareSession.tsx` (QR +
  copy/share of the join link), `shell/SessionPill.tsx` (global pill on every non-catalog route,
  with roster + owner remove-member + Leave), `sessions/JoinSession.tsx` (`/session/join/$token`
  — sign-in → consent → join → land in the board catalog).
- **`sessions/joinUrl.ts`** — `buildJoinUrl` / `parseJoinUrl`, the single owner of the join-URL
  shape so the QR writer and the scan/paste readers can't drift. `parseJoinUrl` matches
  `/session/join/:token` on **any** origin (prod/preview/localhost QRs interop) and only ever
  yields the token — the scanned origin is never navigated to.

## Starting or joining: the session launcher

`sessions/ScanToJoin.tsx` is a centered **`Dialog`** titled "Session with friends" that opens on a
**chooser**: scan a friend's QR, paste their link, or start your own. A joiner doesn't need their
phone's camera app. It's a thin **decode → parse → navigate** layer: it lifts the token via
`parseJoinUrl` and navigates to the existing `/session/join/$token` route, which still owns consent
and the join RPC unchanged.

- **Chooser-first, camera on demand.** The camera starts only when the user taps "Scan a QR code",
  so merely opening the launcher never triggers the OS camera-permission prompt (an earlier
  scanner-first variant did, for everyone including would-be hosts). Paste is a first-class peer of
  scanning — always visible on the chooser — which also makes it the natural fallback when the
  camera is denied or the decoder can't load offline (scanning drops back to the chooser, which
  explains what failed). "Start your own session" sits below an "or" divider. `ScanToJoin`
  takes an optional `onStart`/`starting`/`canStart`: the catalog's `+` button passes it; the "Join
  a session" row (`sessions/JoinSessionRow.tsx`, via `ScanToJoinButton`, shown on Home and on the first-run page)
  omits it and is join-only, since there's no board context to host in.
  The row is hidden while a session is active. Joining works signed-out (`JoinSession`
  owns sign-in); only hosting needs an account.
- **`sessions/qrDecoder.ts`** is the dynamic-import boundary: the `@yudiel/react-qr-scanner`
  wrapper and the ~433 kB `zxing-wasm` reader load only when the dialog opens (the app's first
  code-split). iOS Safari still ships `BarcodeDetector` disabled, so a WASM decoder is mandatory.
- The reader WASM is **self-hosted** (bundled via Vite `?url`, never fetched from jsDelivr) and
  **excluded from the SW precache** (`globIgnores` + a CacheFirst runtime route in
  `vite.config.ts`) — it would bloat every install, and scanning needs the network anyway.
- WASM prep is a **retryable** runtime step (`ensureDecoder`), not a top-level await: a failed
  offline fetch clears its memo so a later retry recovers, rather than leaving the module record
  permanently errored. A load failure drops back to the chooser, whose paste field reuses the same
  `parseJoinUrl` — so a camera-less or offline joiner is never stuck.
- **A denied camera is explained, not just reported** (`sessions/cameraError.ts`). The scanner
  normalises `getUserMedia`'s `DOMException`s into an `IScannerError.kind`, so a failure carries its
  reason; `classifyCameraError` collapses that (and a raw `DOMException.name`, for a direct
  rejection) into `denied | no-camera | unsupported | in-use | insecure | unavailable`, and
  `describeCameraIssue` turns it into copy. Two of those are **unrecoverable in-page**, which is the
  whole reason the module exists: once the camera is off for the app (iOS Settings › *browser* ›
  Camera — Bluefy, Safari, …) `getUserMedia` rejects immediately and no prompt can re-ask; and
  `unsupported` means the *browser* has no `getUserMedia` at all — an in-app webview, which is how a
  joiner often arrives from a messaging app. Both get numbered steps naming where to go (the
  Settings app, or "open it in a real browser"); neither may be reported as "no camera found", which
  would be a false claim about hardware that talks the user out of the fix that exists. The denied
  panel is iOS-aware (Settings-app steps, naming *Boardhang* when installed to the home screen, the
  browser otherwise; OS app-settings for an installed non-iOS PWA, address-bar site settings in a
  plain browser) and **persists** in the chooser until the next scan attempt. Every other reason is
  a one-line note pointing at paste. Transient scan hints ("Not a session code") keep their 2.5 s
  fade; camera failures don't. Platform detection is `lib/pwa.ts`'s `isIosLike`/`isStandalone` — the
  same helpers the install banners use, not a second copy.
- The body branches on `phase` (`menu` / `scanning`); the camera mounts only in `scanning`, so
  leaving it (Back, close, or a failure) tears the stream down. Rear camera
  (`facingMode: 'environment'`); re-acquired on foreground (iOS standalone PWAs freeze the stream
  when backgrounded).
- **`attempt` is the scan epoch, and every exit from scanning bumps it** (`leaveScanning`). Neither
  failure source is synchronous: camera acquisition takes seconds and an unanswered permission
  prompt is unbounded, and the scanner library reports through a ref it never clears on unmount — so
  an abandoned attempt still calls back. Errors are stamped with the attempt they came from and
  dropped if stale, or a cancelled scan would paint a persistent panel over a working one, or fire
  after the dialog closed and greet the *next* open with a stale "camera is off". `leaveScanning`
  also clears `paused`: the visibilitychange listener that would release it is only mounted while
  scanning, so a failure that lands while backgrounded would otherwise latch the next attempt into a
  camera that never streams.

## Cross-device resume

The active session is **device-local**: the pointer lives only in the originating device's
`localStorage` (`sessionsStore.ts`), and the client otherwise never enumerates a user's sessions.
So a second device signed into the same account could not see a session created/joined on the
first. **Resume** closes that gap without changing the sharing model — it is discovery, not a new
join.

Backend: [`supabase/migrations/0016_session_resume.sql`](../supabase/migrations/0016_session_resume.sql)
— the `list_my_live_sessions()` RPC (see the RPC table above).

- **`sessionsStore.ts`** — `listMyLiveSessions()` calls the RPC and maps rows to `Session` (returns
  `[]` on error/unconfigured, so an offline fetch just renders nothing). `resumeSession(session)`
  adopts a listed session as this device's active session — the tail of `joinSession` **without**
  the join RPC, consent, or an `expires_at` bump (the caller is already a member; resuming is a pure
  adopt). It **awaits** the server reconcile (`refreshActiveSession`) and returns `{ live }` so the
  caller navigates only when the session is still live; a dead-on-arrival session (ended/expired
  between list and tap) is retired and returns `{ live: false }`.
- **`sessions/useResumableSessions.ts`** — the shared fetch-and-adopt hook consumed by the surfaces
  below and by Home's Resume session list (`home/HomeScreen.tsx`, described in
  [navigation-and-ui-flows.md](navigation-and-ui-flows.md)). Owns the `signedIn && !activeSession` gating (except that the list is kept while a tap is
  being checked, since `resumeSession` adopts before it asks the server; `onResume` resolves
  whether the session turned out live), the `visibilitychange` + `online` self-heal,
  the empty→empty no-op guard, the dead-on-arrival branch, and the post-resume `navigateToSessionBoard`
  call. Optional `boardLayoutId` narrows the list to a single board (used by SessionBar). Explicit
  tap only — the hook never auto-adopts (R1).
- **`sessions/ResumableSessionRow.tsx`** — the presentational one-row button (session name + board
  name + "Resume"/"Resuming…" pill). Accepts a `className` override so callers can skin it for their
  chrome (card in the boards drawer, slim in-bar in SessionBar).
- **`sessions/ResumeSessionsSection.tsx`** — the **"Resume session"** list across ALL boards,
  rendered only when signed-in with no active session (or while a tap on one of its rows is
  being checked, the row reading "Resuming…"). Consumes `useResumableSessions()` with no
  filter and fetches when it mounts. The ended notice is a card-style block shown in place of
  the list, only when nothing is left to resume. It is shown in two places:
  - **`boards/BoardsDrawer.tsx`** — at the top of the boards drawer. The drawer's content
    mounts when it opens, so the list is fetched per open. When the drawer closes is in
    [navigation-and-ui-flows.md](navigation-and-ui-flows.md#web-pwa-routing).
  - **`boards/FirstBoard.tsx`** — above the card on the first-run page. With no board added
    the header has no drawer, so this is where a session started on another device is picked
    up; resuming adds its board (see `sessionNav.ts` below).
- **`catalog/SessionBar.tsx`** — in-context Resume for **this board**: when idle on a catalog and a
  live session exists on the server for that same board (e.g. started on another device), stacks the
  Resume row(s) above the StartBar in the same slim chrome family. Consumes
  `useResumableSessions({ boardLayoutId: board.layoutId })`. Ended notice is a slim in-bar row.
  StartBar (start/join) stays visible below, so a stale/wrong-crew Resume never blocks starting fresh.
- **`sessions/sessionNav.ts`** — `navigateToSessionBoard(navigate, session)`, the single canonical
  "session → board catalog" landing shared by `JoinSession` (post-join), the boards drawer
  (post-resume), and `SessionBar` (post-in-context-resume) so all three can't drift. Resolves the board from the
  static catalog by layout id (no board-add step needed), **activates the board** (promotes it to
  the MRU + persisted `activeBoard` pointer so the device's active board and the URL-scoped catalog
  don't silently disagree), and falls back to `/boards` for a board this build doesn't ship
  (which lands on Home, or the first-run page) — never route a session
  tap through a handler with no fallback.

Non-goals (v1): realtime "you have a new session" push, auto-resume on sign-in (explicit tap only),
iOS, and rejoining an *ended* session (ended = gone).

## Session queue (playlist)

A session also carries a shared, ordered **queue** of problems the crew wants to try — its
short-term memory for "what's next", distinct from the sent-status projection above. Any member
adds, reorders, checks off, and removes; changes push to co-members over the session's existing
private Broadcast channel.

Backend: [`supabase/migrations/0015_session_queue.sql`](../supabase/migrations/0015_session_queue.sql).

- **`session_queue`** — one row per queued problem occurrence: `session_id` (FK, cascade),
  `source_catalog_id`, `board_layout_id`, `added_by`, `position`, lifecycle `done_at` / `done_by`,
  soft-delete `deleted`. Modeled on `list_problems` (0003) plus ordering and a done lifecycle.
- **Lifecycle** — *active* (`done_at` null) / *done* (`done_at` set, kept in a "Done" group for
  the life of the session) / *removed* (`deleted`). A partial unique index on
  `(session_id, source_catalog_id) WHERE deleted = false AND done_at IS NULL` makes a problem
  active at most once, while allowing a checked-off problem to be re-added as a fresh active item.
- **Ordering** — integer `position` among active rows; every read sorts `position, created_at,
  id` (a deterministic tiebreak, so an add racing a reorder still resolves to one identical order
  on every client). Reorder is one `SECURITY DEFINER` RPC
  `reorder_session_queue(p_session_id, p_ordered_ids)` that rewrites positions in a single
  transaction. Because a DEFINER RPC bypasses RLS, it both checks caller membership **and**
  constrains the write to `session_id = p_session_id` — a member of one session cannot reorder
  another's rows.
- **Attribution is server-authoritative** — `added_by` is pinned on INSERT and immutable on
  UPDATE; `done_by` is pinned to the checker at check-off (a `BEFORE UPDATE` trigger). A member
  cannot spoof who added or checked off an item.
  When an account is deleted both names on its items become null and the items stay
  (0026; the trigger lets only a non-client write clear them).
- **RLS** — members-only read/write via `is_session_member`; no DELETE policy (removal is a
  soft-delete UPDATE). Access goes **direct through RLS** (no projection RPC) — the queue has no
  cross-user privacy constraint, unlike `ascents`.
- **Realtime** — a data-free `queue-changed` broadcast on the row's own `session:<id>` channel
  (reusing 0012's `realtime.messages` receive policy — no new policy); clients debounce-refetch.
  Because Broadcast is best-effort, the store also reconciles on foreground, active-session
  change, and reconnect, so a dropped nudge never strands a stale queue.

Client: `sessions/queueStore.ts` (reactive store + optimistic mutations), `sessions/QueueDrawer.tsx`
+ `QueueItemRow.tsx` (the drawer, opened from the catalog `SessionBar`; Edit mode reorders via the
dnd-kit `components/ui/sortable.tsx`, and a row swipes left to remove). Add entry points:
`catalog/ProblemDetailAddToQueue.tsx` (the detail's blue queue icon — tap to add, tap again to
remove) and `catalog/useSwipeToQueue.ts` (swipe a catalog row left to add). Membership is surfaced
on the catalog row as a soft-blue leading rail (`CatalogRow`, driven by a `queuedIds` set), and the
sent-marker on a queue row reuses `useMemberSenders`. Queue confirmations toast **top-center**
(`sessions/queueToast.ts`) so they clear the bottom nav/FAB controls; successful add/remove stay
silent (the rail + count convey them), only failures toast.

### Surfacing on the problem detail — the paging decision (load-bearing)

The problem-detail drawer shows a horizontal **queue strip** above the beta section, and it is a
deliberate two-control model — one we chose over having a single control mean different things by
context. The strip reads the **live** queue (`sessions/useActiveQueueProblems.ts`, the no-prop-drill
idiom), so it is independent of the pager domain and shows whenever the board's session queue is
non-empty — even on a climb that isn't itself queued. It is **catalog-only**: the strip renders only
on the host that wires the queue paging hand-off (`onPageOverQueue`, from `CatalogScreen`), so the
logbook and list-detail drawers — which reuse `ProblemDetail` but don't wire it — show no strip. That
one prop is both the hand-off and the strip's visibility gate; there is no separate flag.

Two navigators, each with one fixed meaning:

- **prev/next chevrons + board-swipe** walk the *pager domain* — the list you opened the drawer from
  (the queue when opened from the queue, else the catalog/recents/list).
- **the strip** always walks the *queue*. Tapping a card **hands paging off to the queue**:
  `useProblemDrawer.pageOver` swaps the pager domain to the queue's order, so from then on the
  chevrons follow the queue too.

This is why there is no `fromQueue`/origin flag on the detail: the strip's visibility keys on the
live queue plus the host's hand-off, not on how the drawer was opened.

```mermaid
flowchart TD
    Open[Open problem detail] --> Host{Host wires onPageOverQueue?<br/>(catalog only)}
    Host -- no logbook/list --> NoStrip1[No strip · chevrons page the source list]
    Host -- yes --> Q{Board session<br/>queue non-empty?}
    Q -- no --> NoStrip2[No strip · chevrons page the source list]
    Q -- yes --> Strip[Show queue strip · chevrons still page the source list]
    Strip --> Tap{User action}
    Tap -- prev/next or board-swipe --> Domain[Page the current pager domain]
    Tap -- tap a strip card --> Handoff[pageOver: swap pager domain → queue<br/>chevrons now follow the queue]
```

**Persistence dependency (load-bearing):** `session_queue.session_id` is `ON DELETE CASCADE`,
which never fires today (sessions are only soft-deleted). If the deferred hard-delete sweep of
expired sessions ever ships, it must preserve or relocate queue rows first — a future sessions
logbook is intended to read queue history, and the cascade would otherwise erase it.

## "Now on the wall" (lit problem)

The answer to the between-burns question *"which one is active?"* (issue #97): a successful BLE
light-up of a catalog problem, while a session for that board is active, records it **on the
session row**, and every member's `SessionBar` shows a slim tappable row — problem name/grade +
who lit it. The next light-up overwrites it (one physical board, one lit problem — no history).

Backend: [`supabase/migrations/0017_session_lit_problem.sql`](../supabase/migrations/0017_session_lit_problem.sql).

- **Three columns on `sessions`** — `lit_problem_id` (≤64 chars, server-checked), `lit_by`
  (SET NULL on user delete), `lit_at`. Not a table: cardinality is one per session.
- **Write path is one member-gated `SECURITY DEFINER` RPC** —
  `set_session_lit_problem(p_session_id, p_problem_id)`. `sessions` UPDATE RLS stays
  **owner-only**; the RPC (like `touch_session`) is the member path. It pins
  `lit_by = auth.uid()` / `lit_at = now()` server-side (not spoofable), refuses a dead session,
  clears all three columns on `null`, and — deliberately — **never bumps `expires_at`** (an
  evening of light-ups must not keep the 24h privacy backstop from firing).
- **Realtime** — an `AFTER UPDATE` trigger on `sessions`, `WHEN` the lit columns actually
  changed, emits a data-free `lit-changed` broadcast on `session:<id>` (reuses 0012's receive
  policy). Renames / expiry bumps / soft-delete ends stay silent on this event.
- **Client** — `useLightUp` fire-and-forgets `reportProblemLit(boardLayoutId, id)` after a
  **confirmed** send (never blocks/fails the BLE path; a stale or failed send never reports).
  `sessionsStore.reportProblemLit` no-ops unless the active session targets that board, sets
  optimistically, then calls the RPC; `refreshLitProblem` is the narrow reconcile (lit columns
  only — no roster reload) used by the `lit-changed` nudge and after a join (the 0007 join RPC's
  return shape predates the columns). `SESSION_COLUMNS` carries the fields, so the full-row
  pulls (activation / foreground / manual refresh) reconcile them for free. The bar row resolves
  id → problem from the offline catalog cache (like the queue strip) and its tap opens problem
  detail — it never re-lights the board.

## Security posture (read before changing)

- **`invite_token` is a bearer capability.** Anyone holding the link/QR can join. v1 revokes
  only by **ending the session** (`deleted = true`, which makes the live-gated RPCs refuse — a
  dead session neither joins, projects, nor lists for resume) or the **owner removing a member**. Token **rotation** (invalidating a leaked link while
  keeping the session) is a deferred follow-up — removing a member does **not** stop them
  rejoining with the same link.
- **Expiry only bumps on explicit intent**, so an active crew must Leave/end to stop sharing;
  the 24h backstop fires only once everyone stops acting.
- **A departed member's residual exposure on peers is bounded** by the projection max-age
  (peers hold a last-good map until their next pull or the max-age drop). Worst case is 5 min
  either way: a pull re-derives from live `session_members`, so a departed member drops out of a
  *successful* refresh exactly as they would from the max-age drop. The drop is the sole
  protection in one case — an **ended or expired** session, where the RPC refuses to serve, so no
  refresh can ever purge the map. Never advance `fetchedAt` on a failed fetch, or that bound
  becomes unbounded under repeated errors.

## v1 / v2 boundary

**v1 (this):** event-driven pull for the status projection (open / foreground / realtime reconnect
/ manual refresh) plus a low-frequency timer refresh — call it what it is: while the tab is
visible AND something is subscribed, the existing 30s staleness tick re-pulls a map that has
passed `REFRESH_AFTER_MS`, so an in-use projection is replaced rather than dropped, recurring for
as long as it stays in use (~one pull per 4 min). It idles to nothing the moment the tab is
hidden or the last consumer unmounts;
realtime `queue-changed` / sent-status nudges; a shared session queue (playlist); static roster;
board-scoped; status-only projection.

**Deferred to v2:** online-now presence; a sessions logbook (post-session history, reading queue
rows); friend graph / standing groups; multi-board sessions; iOS; member avatars; a scheduled
hard-delete sweep of expired sessions (v1 makes them inert via the RPC guards — a sweep must
preserve `session_queue` rows first); `invite_token` rotation.
