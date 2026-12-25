# site/ — content site (apex `https://boardhang.app`)

Next.js App Router site — the marketing/content surface on the apex domain. Most pages
are static; the gym directory (`/gyms/**`) and the sitemap are built from the Supabase
`gyms` table and refresh from it once a day (see
[`../docs/gym-directory.md`](../docs/gym-directory.md#the-pages)). The PWA lives in `web/`
and serves `https://www.boardhang.app`; see [`../web/CLAUDE.md`](../web/CLAUDE.md) for its
**boardly** deploy runbook.

House rules match `web/`: 2-space indent, no semicolons, single quotes, **never run
prettier** (lint with `npm run lint` = oxlint), and every dependency **exact-pinned**
to the lockfile-resolved version (no `^`/`~` — see the pinning rules in
`../web/CLAUDE.md`).

## Deploying to Vercel

This directory deploys as its **own** Vercel project, **`boardhang-site`** (org
`skepparpaulbertil-1035s-projects`), serving the apex `https://boardhang.app`.
It is deliberately **not** the `boardly` project linked at the repo root — that link
(`/.vercel`) belongs to the PWA and must not be touched. `boardhang-site` keeps its
Root Directory setting **unset** and is linked/deployed with `--cwd site`, which
writes the link to `site/.vercel` (gitignored).

Deploys are **manual via the Vercel CLI** — no git-integration auto-deploy, so merging
to `main` or `production` does not ship. A change to a gym in the `gyms` table needs no deploy: the gym
pages pick it up at their daily refresh. A code change in `site/` still needs the deploy
below. Deploy **from latest `production`**, as part of a release
([`../docs/releases.md`](../docs/releases.md)), at the repo root with a clean working tree:

```bash
git fetch origin && git status --porcelain   # working tree should be empty
git checkout production && git pull           # deploy latest production
```

Then, from the repo root:

```bash
# One-time per machine: authenticate and link site/ to the project.
npx vercel login                                        # you run this — interactive
npx vercel link --cwd site --project boardhang-site     # writes site/.vercel (gitignored)

# Deploy it:
npx vercel deploy --cwd site --prod --yes
```

Verify with `npx vercel inspect <url>` or `npx vercel logs <url>`.

The project exists and owns the apex as of **2026-07-26**, so `link` now resolves an
existing project instead of creating one. Answer **no** to "Customize settings?" — the
detected Next.js defaults are right, and setting a Root Directory here fights
`--cwd site` and resolves to `site/site`.

### Production environment variables

The build reads the `gyms` table, so `boardhang-site` needs two variables in its
**Production** environment:

- `SUPABASE_URL` — the production project's URL. `next.config.ts` also builds from it the one
  place `next/image` may fetch from, the project's `gym-photos` bucket; a production build
  whose value is not a plain `https://` host fails.
- `SUPABASE_SERVICE_ROLE_KEY` — the service-role key, added as a **sensitive** variable.
  Never give it a `NEXT_PUBLIC_` name: it is read only in the server-only module
  `lib/gyms-source.ts` and must never reach a browser.

A build without them fails, by design: the gym pages never build from an empty list. A
local `npm run build` needs them too, and the shell's `SUPABASE_*` variables are
**production** — never build with them. A local build needs a project with at least 600 gyms
and its service-role key set inline (`env -u SUPABASE_URL -u SUPABASE_SERVICE_ROLE_KEY
SUPABASE_URL=… SUPABASE_SERVICE_ROLE_KEY=… npm run build`), or a local stand-in that answers
`/rest/v1/gyms` like PostgREST, each row with a `gym_photos` list. Leave those lists empty: the
site loads photos from a plain `https://` project only, and `next dev` fails a page whose
photo is from anywhere else. `npm test` needs neither: it runs on fixtures.

### If you ever re-add the apex domain in the dashboard

**Untick "Redirect apex domains to www (recommended)".** It is checked by default, and
Vercel's recommendation assumes apex and www are one site picking a canonical. Here www
is a *different project* — the PWA — so accepting it redirects the apex into the app and
the content site becomes unreachable. Add `boardhang.app` to `boardhang-site` as
**Connect to an environment → Production**, and remove it from `boardly` first; two
projects cannot hold the same domain.
