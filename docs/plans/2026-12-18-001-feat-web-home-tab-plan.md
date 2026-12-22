---
title: "feat(web): a Home tab, shipped with the boards drawer"
type: feat
status: active
date: 2026-12-18
---

# A Home tab, shipped with the boards drawer

## Why

PR #214 (the boards drawer) removes the Boards tab and makes the app open on the
active board's problem list. Before that ships, the owner wants a **Home** tab: a small
page that is the app's starting point. The bigger Home redesign stays a separate, later
effort; this page uses only data the app already has.

Design approved on 2026-12-18 in the mockup canvas
<https://claude.ai/artifact/Kg1UoV4fZknVXj5vUZskcq> (artboard "A · Board first").

## What the page shows

Top to bottom, at `/`:

1. **The active board's card.** Its picture (installed hold sets only, a fixed height),
   its full name, the setup line (`40° · all hold sets` / `25° · 3 of 7 hold sets`), a
   **"Browse problems"** line and an arrow; the whole card opens its catalog (changed
   after the first preview: a separate button left an empty gap beside the picture).
   When the board has unseen new benchmarks at its angle, an **amber chip**
   ("3 new benchmarks", the sparkle icon, the `benchmark` colour) takes the place of the
   "Browse problems" line. Tapping it opens the catalog's new-benchmarks view (`?newSince=<watermark>`)
   and marks them seen, exactly as the catalog banner's "View" does. The count is the
   raw unseen count, as the boards drawer's dot uses (climbability needs the slab).
2. **Resume session.** The same list the boards drawer shows (`useResumableSessions`),
   hidden while a session is active and when there is nothing to resume, with the
   drawer's "That session has ended." notice. Each row shows its members:
   - up to 3 members: their avatars (`MemberAvatar`, overlapping), the title
     "Anna, Leo and you", the board name under it;
   - more than 3: three avatars and a "+N", the session's own name as the title,
     "N climbers · <board>" under it.
   No start time. Members come from one batched fetch for all the listed sessions
   (`session_members` + `profiles`, the same tables `loadRoster` reads for the active
   session; `loadRoster` itself is left as it is).
3. **Last session.** The newest day of the user's logbook on the active board:
   heading "Last session · today / yesterday / Tue 16 Dec", up to three climbs
   (grade, name, "Sent · Flash" / "Sent · 2 tries" / "3 tries"), a "Logbook" link.
   A row opens the problem in the Logbook (`/logbook?problem=<id>`). Hidden when
   signed out or when nothing is logged on this board.

## Navigation

- The bottom bar gains **Home** as its first tab: `Home · Logbook · Lists · Settings … Search`.
- `/` renders Home (it no longer redirects to the catalog). With no board added it still
  redirects to `/boards`, the first-run page, and `/boards` with a board redirects to `/`.
  Home is the current tab on both.
- On the catalog the collapsed bar shows the last tab visited, **Home** to begin with.
- Removing a board (edit page) and the add/edit pages' Back fallback land on Home.
- The boards drawer behaves as on #214; switching boards on Home re-renders Home for the
  new active board.

## Out of scope

The full Home redesign, benchmark progress on Home, what is on the wall in a session.

## Files

- `web/src/home/HomeScreen.tsx` (+ test): the page.
- `web/src/home/resumeRowText.ts` (+ test): the pure title/subtitle/avatars rule.
- `web/src/sessions/sessionRosters.ts`: `fetchSessionRosters` and `useSessionRosters`.
- `web/src/home/lastSessionDay.ts`: "today" / "yesterday" / the date.
- `web/src/router.tsx`, `web/src/shell/Navigation.tsx`, `web/src/shell/AppLayout.tsx`,
  `web/src/boards/useGoBack.ts`: the route and the tab.
- Docs: `docs/collaboration-sessions.md` (one line about where `/boards` lands).
- Tests: `router.test.tsx`, `Navigation.test.tsx` updated for Home.
- Docs: `docs/navigation-and-ui-flows.md`, `CONTEXT.md`'s web row.

## Verification

`npm run build`, oxlint, vitest; then the preview walk-through of #214 again with Home.
