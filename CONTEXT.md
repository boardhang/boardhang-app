# Boardhang — Handoff / Orientation

**Read this first.** It orients you; the deep dives in [`docs/`](docs/README.md) own the
detail. This doc *summarizes and links* — it does not re-explain subsystems. If a section
here grows into a second copy of a `docs/` file, trim it back to a summary + link.

Pairs with [`README.md`](README.md) (user-facing run guide).

## What this is

A native **SwiftUI + SwiftData iOS app** (plus a companion Web Bluetooth PWA — see the repo
map) for authoring and lighting boulder problems on a **DIY LED-wired MoonBoard**. You build a
problem by tapping holds (auto-cycling taps or per-role brushes, Font grade); the app drives an
**Arduino** running the fixed
[FabianRig/ArduinoMoonBoardLED](https://github.com/FabianRig/ArduinoMoonBoardLED) firmware over
Bluetooth (Nordic UART) to live-preview, light, clear, and calibrate the LEDs.

The reference/physical hardware is a **Mini MoonBoard 2025** (11 cols A–K × 12 rows = 132
holds). LED geometry is row-parameterized (12-row Mini / 18-row full boards) and the lighting
path can drive a full wall too — the Mini is a hardware limit, not a code one; only the
custom-problem editor is Mini-specific.

Beyond authoring it browses read-only **official-problem catalogs** for six layouts (Mini
2025, Mini 2020, 2016, 2024, Masters 2017/2019 — ~75k problems across 40°/25°; Mini 2020 is
web-only, the iOS registry lists five) with search/sort/filter/
favorites, a **multi-board** model (per-board angle + installed hold-set filtering), a local
**logbook** of ascents/attempts with a grade-pyramid view, and **optional accounts** (email
code or Google, `@handle`). The catalog is **server-distributed** (synced from Supabase into a
local per-board cache — see [docs/catalog-data-pipeline.md](docs/catalog-data-pipeline.md)); a
board's first open needs network, then works offline. BLE authoring + the local logbook work
fully offline; sign-in and the first catalog sync need network.

## Repo map (a monorepo)

| Dir | What |
| --- | --- |
| `ios/` | **Primary app** — native SwiftUI + CoreBluetooth + SwiftData. Multi-board catalog, logbook, accounts. The live Xcode project is **`ios/MoonBoardLED.xcodeproj`**. |
| `site/` | **Content site** (Next.js App Router; the gym pages refresh daily from the `gyms` table) on the apex `boardhang.app` — the only *indexable* web surface (landing page, `/guides`, the gym directory at `/gyms`); the PWA on www is deliberately noindexed. See [docs/content-site.md](docs/content-site.md); deploys as its own Vercel project (`boardhang-site`, runbook in `site/CLAUDE.md`). |
| `web/` | Companion **Web Bluetooth PWA** (Vite + React 19 + TS + shadcn/ui). Authoring (connect → build → light/clear) plus a multi-board **catalog browser** (`src/catalog/`, `src/shell/`, `src/boards/`, `src/home/`): a Home tab, a boards drawer with add/edit pages, filter/sort, board render, detail pager + light-up, over the server-distributed catalog (`src/catalog/catalogSync.ts`), a logbook (`src/logbook/`), and Supabase accounts (`src/auth/`). **URL routing** via TanStack Router (`src/router.tsx`): the URL is the source of truth for the catalog — filters, search, angle, and the open problem are all deep-linkable (see [navigation-and-ui-flows.md](docs/navigation-and-ui-flows.md#web-pwa-routing)). |
| `gym-data/` | The gym data's README (source and OpenStreetMap credit) and a copy of the scripts' board table. The gyms themselves live only in the Supabase `gyms` table (`0019_gyms.sql`, `0020_gyms_identity.sql`), edited in the table editor or with the owner's scripts; the `/gyms` pages read it, and a nightly job backs it up to the `gym-data-backup` branch. See [docs/gym-directory.md](docs/gym-directory.md). |
| `shared/spec/` | **Markdown specs only** (BLE, geometry, data model). Not shared code — `web/` reimplements them in TS. |
| `supabase/` | Postgres migrations backing accounts/profiles, the logbook, the **catalog** (`0006_catalog_problems.sql`) and the gym directory (`0019_gyms.sql`, `0020_gyms_identity.sql`, and `0021_gym_photos.sql` for gym photos and their Storage bucket). |
| `docs/` | Subsystem deep dives + index ([docs/README.md](docs/README.md)). |
| `scripts/` | Python catalog pipeline — `fetch_boardsesh.py` → `merge_catalog.py` → `import_catalog.py` (diff-only deploy to Supabase) on the shared `catalog_lib.py`, backup/restore, plus board-art importers. `kilter-gyms/` is the one Node package: a hand-run fetch of the Kilter app's gym list ([runbook](docs/gym-directory.md#fetch-the-kilter-gyms)). |
| `catalog-data/` | The **canonical** problem catalog: one committed snapshot per board+angle (sorted by id, one problem per line) plus `overrides.json` (identity verdicts). Supabase is a deployment of these files; a refresh is a PR whose diff is the review. |

## Build & run

**iOS:** open `ios/MoonBoardLED.xcodeproj` (Swift 5 mode, iOS 17). One SPM dep:
`supabase-swift`. Supabase creds go in `ios/MoonBoardLED/Supabase.xcconfig` (gitignored;
copy from `.example`). Build check (no signing):
```
xcodebuild -project ios/MoonBoardLED.xcodeproj -scheme MoonBoardLED \
  -destination 'generic/platform=iOS Simulator' -configuration Debug build CODE_SIGNING_ALLOWED=NO
```
BLE only works on a real device, not the Simulator. Full run steps: [README.md](README.md).

**Web:** `cd web && npm run dev` (build: `npm run build`, lint: `npm run lint`). Web Bluetooth
needs a secure context — desktop Chrome/Edge, Android Chrome, or iPhone via Bluefy. Details:
[docs/pwa-monorepo-plan.md](docs/pwa-monorepo-plan.md).

## ⚠️ Load-bearing gotchas (things that cost hours if missed)

- **The 20-byte BLE bug** — the firmware's RX characteristic silently truncates writes >20
  bytes, so a naive single write delivers only ~4 holds. Every message must be split into
  **≤20-byte chunks sent with flow control** (`peripheralIsReady(toSendWriteWithoutResponse:)`);
  do **not** size by `maximumWriteValueLength`. This is *why the app exists* (it's the bug that
  broke the official app). Full protocol: [docs/ble-hardware.md](docs/ble-hardware.md).
- **The real Xcode project is `ios/MoonBoardLED.xcodeproj`.** The repo-root
  `MoonBoardLED.xcodeproj/` is a stale empty shell (no `project.pbxproj`) — ignore it.
- **Offline-first invariant.** If `Supabase.xcconfig` is absent, `SupabaseClientProvider.shared
  == nil`, `AuthManager` stays `signedOut`/inert, and Settings shows no auth entry point.
  Preserve "app fully usable signed-out."
- **SwiftData enum-rename crash.** Changing/removing a `HoldType` raw value makes old saved
  problems undecodable → fatal `DecodingError` on launch. There is intentionally no migration
  shim — the app must be deleted from the device to wipe the store. See
  [docs/data-model-and-logging.md](docs/data-model-and-logging.md).
- **Secrets are local-only.** Real Supabase creds live in `web/.env`
  (`VITE_SUPABASE_URL` / `VITE_SUPABASE_ANON_KEY`) and `ios/MoonBoardLED/Supabase.xcconfig` —
  both gitignored. Never commit them; copy from the `.env.example` / `.xcconfig.example`
  templates and fill in your own.
- **Two Supabase projects — dev vs prod.** Local development and production never share a
  database. **Prod** (`wfgabizrlttwgmbavxuh`, the "boardhang app" project, eu-central-1) backs
  the live PWA; its creds live *only* in the Vercel project's env vars. (The app is branded
  **Boardhang**, but the Vercel project slug and its deploy command are still `boardly` — see
  [web/CLAUDE.md](web/CLAUDE.md); don't rename that slug or deploys break.) **Dev**
  (`okrkgbzmdrmsfgctsari`, the "boardhang-dev" project, eu-west-1) is what local `web/.env`
  points at, so `npm run dev` never touches live data. Vercel injects its own
  env at build time and ignores `web/.env`: the live app and pull request previews use prod, and
  the test build of `main` uses dev ([docs/releases.md](docs/releases.md)). To recreate/reseed a dev project: apply every `supabase/migrations/*.sql` in order, then
  deploy the committed snapshots with `scripts/import_catalog.py --all --apply` (every row is an
  insert on an empty table; see [docs/catalog-data-pipeline.md](docs/catalog-data-pipeline.md)).
  The **service_role** key it needs is a full-access secret — pass it inline, never commit it,
  rotate it if leaked.
- **Branch reality:** iOS auth is on `main`; **web auth is only on `feat/pwa-login`**, unmerged.
  Don't hunt for Supabase code in `web/` on `main` — there isn't any.

## Where to read next

| Working on… | Read |
| --- | --- |
| Bluetooth, LED lighting, connection, calibration | [docs/ble-hardware.md](docs/ble-hardware.md) |
| Hold coords, LED index math, board rendering | [docs/board-geometry.md](docs/board-geometry.md) |
| Board registry, adding a board, active/added boards, hold-set filtering | [docs/multi-board-model.md](docs/multi-board-model.md) |
| The catalog pipeline (fetch, merge, import), canonical snapshots, JSON schemas | [docs/catalog-data-pipeline.md](docs/catalog-data-pipeline.md) |
| SwiftData models, logging ascents, logbook & pyramid | [docs/data-model-and-logging.md](docs/data-model-and-logging.md) |
| Tabs, navigation, Home board management, Settings | [docs/navigation-and-ui-flows.md](docs/navigation-and-ui-flows.md) |
| Accounts, Supabase setup, Google/email auth, profiles | [docs/social-accounts-login-SETUP.md](docs/social-accounts-login-SETUP.md) |
| Releasing the web app, versions, rollback | [docs/releases.md](docs/releases.md) |
| The web PWA + monorepo plan | [docs/pwa-monorepo-plan.md](docs/pwa-monorepo-plan.md) |
| The content site, SEO/noindex posture, apex→www redirects | [docs/content-site.md](docs/content-site.md) |
| The gym directory (the `gyms` tables, the report and flag functions, the `/gyms` pages, the owner's scripts and runbook, the nightly backup) | [docs/gym-directory.md](docs/gym-directory.md) |

## Deferred / open

- **Web login** — built on `feat/pwa-login`, not merged.
- **Sign in with Apple** — stubbed; needs paid Apple Developer enrollment (Guideline 4.8
  requires it before any TestFlight/App Store release).
- **Social features** — friends, shared lists, cloud logbook sync are planned, not built
  (logbook is local SwiftData only). Avatar upload deferred (`avatar_url` reserved).
- PWA catalog **UI** (the sync module exists; wiring it into a
  browse view is pending) + logbook + HTTPS hosting; app icon (placeholder).
- Hold→LED mapping not yet hardware-confirmed — LED Test is the tool to confirm/flip it.

## External references

- Firmware: https://github.com/FabianRig/ArduinoMoonBoardLED
- BLE-serial lib: https://github.com/FabianRig/ArduinoMultiUserHardwareBLESerial
