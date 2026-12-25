# Releases

Merging to `main` does not reach users. They get a change when `main` is merged into
`production` and the build Vercel makes of it is promoted by hand.

| Branch | What it is | Where it runs | Database |
| --- | --- | --- | --- |
| `main` | Everything finished, waiting for the next release | The test build: <https://boardly-git-main-skepparpaulbertil-1035s-projects.vercel.app> | dev |
| `production`, newest build | The release check: what users get once it is promoted | <https://boardly-skepparpaulbertil-1035s-projects.vercel.app> | production |
| `production`, promoted build | What users have | <https://www.boardhang.app> | production |
| any other branch | One pull request | Its own Vercel preview | dev |

Vercel builds every branch by itself, but does not put a `production` build on the live address:
**Auto-assign Custom Production Domains** is off (`boardly` project → Settings → Environments →
Production → Branch Tracking). In the `boardly` project, `VITE_SUPABASE_URL` and
`VITE_SUPABASE_ANON_KEY` have one value for Preview (dev) and one for Production. Dev has its
own accounts, so sign up there separately.

**Apply a new migration to dev by hand before merging it to `main`**, or earlier if its pull
request's preview needs it. Every preview shares dev, so there too a migration must not break
the code already on `main`. Production gets it at the release.

**Only merge to `main` what could ship tomorrow.** A release takes everything on `main`, so
one unfinished feature holds back the rest. Larger work goes in switched off.

## Making a release

1. Try the test build on a phone.
2. Raise the version, in a pull request to `main`: `npm version <x.y.z> --no-git-tag-version`
   in `web/`. New features raise the middle number, fixes alone raise the last one.
3. Open a pull request from `main` into `production`, titled `release: x.y.z`, listing what
   is new. The `Release` check fails if the number was used before,
   and `production` does not accept the merge until it passes.
4. List the new migrations:
   `git fetch origin && git diff --name-only origin/production origin/main -- supabase/migrations`.
   Apply them to the production project by hand, before merging. The version users have
   keeps running against the changed database, so a migration must not break it: add first,
   and remove what is old in a later release.
5. Merge with a **merge commit** (the only method `production` accepts). Squashing would make
   the branches look unrelated and later releases conflict.
   Vercel builds it, and the `Release` workflow tags the commit and writes the GitHub release.
   Users still have the old version.
6. When the build is ready, do the [release check](#the-release-check).
7. Promote it: `boardly` project → Deployments → the newest `production` deployment → **…** →
   **Promote**. Users get the build you checked; it is not built again. Check the version at the
   foot of Settings on the live app.
8. If `site/` changed, deploy the content site by hand from `production`
   ([../site/CLAUDE.md](../site/CLAUDE.md)).

Catalog imports and changes to gym data go straight to the database, so they are live at
once and are not part of a release.

## The release check

Open the release check address from the table on a phone, and check at the foot of Settings that
it shows the new version. Until the build is ready the address shows the previous one.

- It uses the production database, so sign in with your real account. What you log, change or
  delete there is real.
- It is another address than the live app, so it keeps its own boards and settings. Sign in with
  an email code: passkeys belong to the live address.
- Look at what is new, then at the basics: the logbook loads, a climb can be logged and deleted,
  a problem lights up on the board.

**If something is wrong, don't promote it.** Users keep the version they have. The version number
is used up, so fix it as [an urgent fix](#an-urgent-fix) with the next number, then check and
promote that build.

## An urgent fix

Branch from `production`, raise the last number of the version, and open the pull request
into `production`. Then check and promote the build as for any release. If `production` holds a
release that was never promoted, the fix ships that too. After it ships, merge `production` back
into `main` through a pull request, also with a merge commit, or the next release will conflict.

If a file in `.github/workflows/` differs between the fix and `main`, GitHub does not let the
`Release` workflow create the release, and its run fails. The build is still made and can be
promoted. Create the release by hand, or the version check will accept the same number again:

```sh
gh release create v<x.y.z> --target <merge commit on production> --title v<x.y.z> --generate-notes
```

If GitHub refuses that too, run `gh auth refresh -s workflow` and try again.

## Undoing a release

In Vercel, open the `boardly` project and choose **Instant Rollback**. Migrations are not
undone. Promote the fixed release when it is ready. Undoing a rollback in Vercel can turn
**Auto-assign Custom Production Domains** back on, so check afterwards that it is off.

## How users get a new version

The installed app downloads a new version in the background, then shows a "New version ready"
strip at the top. Tapping it reloads into that version. It has no close button, so it stays
until they update. Someone who ignores it gets the new version the
next time they refresh, or fully close and reopen the app. The app looks for a new version when it
opens, when it returns to the screen after ten minutes or more, and once an hour.

Bluefy on the iPhone cannot store the app, so it loads the newest version whenever the page
loads. For a page that stays open, the app compares itself with `/version.json` on the server
at the same times, and shows the same banner. Update reloads only if the server answers, because
without a signal the reload would lose the running app.

It never reloads unasked, because a reload drops the Bluetooth connection to the board. A
refresh counts as asking: the page then reloads a second time, into the new version. That is
also the way out of a release that crashes before it can show the banner, so the switch on
refresh is a small script in `web/index.html` that does not need the app to load. The rest of
the code is `web/src/shell/appUpdate.ts` and `UpdateBanner.tsx`.
