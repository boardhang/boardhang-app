# Social accounts — login/profile: manual setup

The login + profile feature (branch `feat/social-accounts-login`) is code-complete but
**will not build or run until you finish the manual steps below** — creating the backend,
adding the SDK, and wiring up config that can't be scripted. Do them in order.

Scope of this milestone: **email code + Google sign-in + a `@handle` profile.**
Sign in with Apple, cloud logbook sync, friends, and shared lists are later plans.

---

## 1. Create the Supabase project

1. Sign in at <https://supabase.com> → **New project**. Pick a name/region, set a strong
   database password (save it in your password manager).
2. When it finishes provisioning, go to **Project Settings → API** and copy:
   - **Project URL** — you only need the host, e.g. `abcdefghijklmno.supabase.co`.
   - **anon / public** key (a long `eyJ…` JWT). This is public-safe (RLS-protected).

## 2. Run the database migrations

Run these **in order** (0001 before 0002).

**`0001_profiles.sql`** — creates the `profiles` table, RLS policies, the handle
format/uniqueness constraint, and the `delete_user()` account-deletion RPC.

**`0002_logbook_sync.sql`** — cloud logbook sync (later milestone): creates the
`ascents` and `user_problems` tables, owner-scoped RLS, the server-authoritative
`updated_at` trigger, soft-delete tombstones, and the ascent→problem FK. Needs no
`delete_user()` change — both tables cascade off `auth.users`, so the existing RPC
sweeps them on account deletion. Apply this once the app build includes the logbook
sync feature (branch `feat/cloud-logbook-sync`); it's harmless to apply earlier.

**`0007_collaboration_sessions.sql`** — collaboration sessions (cross-member
ascent-status filtering): creates the `sessions` and `session_members` tables, the
`is_session_member()` membership helper, the owner-seat trigger, membership-gated RLS
(no member-facing INSERT — joins go through the RPC), and the four RPCs
(`join_session_by_token`, `session_member_ascents`, `session_invite_token`,
`touch_session`). Cross-member reads go through the status-only `session_member_ascents`
projection; `ascents` RLS (0002) is left owner-only. Needs no `delete_user()` change —
both tables cascade off `auth.users`. **This is a cross-user data path: apply and verify
it in the target project _before_ deploying the client build that calls its RPCs**
(branch `feat/web-collab-sessions`).

**`0008_logbook_imports.sql`** — MoonBoard import sample-collection: creates the project's
**first Storage bucket** (`logbook-imports`, **private**, 25 MB limit), the
`logbook_imports` envelope table, owner-scoped RLS on **both** the table and
`storage.objects` (folder-per-user, `WITH CHECK` on writes — the load-bearing
folder-spoofing guard), and extends `delete_user()` to sweep the user's uploaded objects
(GDPR erasure — storage objects don't cascade on their own). **This handles personal data
behind Storage RLS: apply and verify it in the target project _before_ deploying the
client build that uploads** (branch `feat/web-logbook-import-request`). The file's
`insert into storage.buckets` creates the bucket; alternatively create it in **Storage →
New bucket** (`logbook-imports`, **Private**, 25 MB) and the insert is a no-op. The RLS is
verified locally by `supabase/migrations/tests/run_rls_test.sh` (throwaway docker Postgres);
re-verify cross-user denial in the dashboard after applying.

**`0024_logbook_import_jobs.sql`** — MoonBoard logbook import, the requests: a signed-in,
invited person asks for an import with a MoonBoard login that the app locks in the browser;
an import service picks up the request and reports back. Creates the one-row switch
(`logbook_import_config`, **created switched off**), the invite list, the requests, the
sealed logins, the table of climbs that wait for a problem the catalog lacks, the functions
for a person and for the import service, a sweep on a 5-minute schedule, the owner ping, the
live nudge on a private per-person topic, and the `imported` mark on `ascents`. **Three
things must be on in the dashboard first: `pg_net`, `pg_cron` (Database → Extensions) and
Realtime authorization for private topics.** Without `pg_cron` nothing is scheduled and the
import stays unavailable whatever the switch says: switch it on and run the file again.
Applying it leaves the import off; nothing else needs setting. **Apply 0025 straight after
it, and verify both in the target project _before_ deploying a client build that calls
their functions.** The checks to run after applying are the "Manual steps" block at the end
of the file.

**`0025_logbook_import_save.sql`** — MoonBoard logbook import, the logbook side: the save
that adds imported climbs to a person's logbook (a climb logged by hand is never changed),
the release of waiting climbs on a 5-minute schedule once the catalog has their problem, and
`remove_imported_climbs()`, by which a person takes every imported climb out again. Also
creates the `uuid-ossp` extension, the pin that keeps a client from setting the `imported`
mark, and an index on the catalog's hold fingerprint (building it takes a few seconds;
catalog writes wait meanwhile). Refuses to run unless 0024 has been applied. Needs `pg_cron` like 0024. **This file adds a trigger to `ascents` and replaces
the session-activity function of 0012: after applying, log a climb by hand, change it and
delete it, and run the other checks in the file's "Manual steps" block.** If a logbook
write misbehaves afterwards, that block ends with the back-out statements that restore the
old behaviour. Both files are verified locally by
`supabase/migrations/tests/run_rls_test.sh`.

**`0028_logbook_import_open.sql`** — MoonBoard logbook import, for every signed-in account:
adds the switch `open_to_all` (**created off**: until it is turned on the import stays with the
invited accounts), a limit on the requests of all people together (`daily_limit`, 30 in 24
hours; invited accounts are never refused for it), two failures that are one person's own
matter and stop the line only when two different people in a row have the same one, and
`logbook_import_is_open()`, which a signed-out visitor may call and which says only whether the
import is open. Refuses to run unless 0024 and 0025 have been applied. The pickup also passes over a
person who is busy, so that nobody can hold up the line. **Running 0024 again puts the older
functions back, and while the import is open the first call then cancels the waiting requests of
everybody who is not invited: run 0024 and 0028 together as one transaction, or turn
`open_to_all` off first.** Release the app that knows
the new answers before turning `open_to_all` on. The checks and the statements to open, close
and change the limit are in the file's "Manual steps" block.

- **Easiest:** open **SQL Editor** in the dashboard, paste the entire contents of
  [`supabase/migrations/0001_profiles.sql`](../supabase/migrations/0001_profiles.sql)
  and **Run**, then do the same with
  [`supabase/migrations/0002_logbook_sync.sql`](../supabase/migrations/0002_logbook_sync.sql)
  and
  [`supabase/migrations/0007_collaboration_sessions.sql`](../supabase/migrations/0007_collaboration_sessions.sql),
  and
  [`supabase/migrations/0008_logbook_imports.sql`](../supabase/migrations/0008_logbook_imports.sql),
  and
  [`supabase/migrations/0024_logbook_import_jobs.sql`](../supabase/migrations/0024_logbook_import_jobs.sql)
  followed by
  [`supabase/migrations/0025_logbook_import_save.sql`](../supabase/migrations/0025_logbook_import_save.sql)
  and
  [`supabase/migrations/0028_logbook_import_open.sql`](../supabase/migrations/0028_logbook_import_open.sql).
- **Or with the CLI:** `supabase link --project-ref <ref>` then `supabase db push`
  (applies every migration in `supabase/migrations/` in order).

## 3. Enable auth providers

**Authentication → Providers:**

- **Email** — enable. The app signs in with a **6-digit code** (not a tappable magic
  link — a link relies on Safari redirecting into the app's custom URL scheme, which
  mobile Safari blocks/lands on about:blank without Universal Links). For the code to
  appear in the email, edit the **Magic Link** template under **Authentication → Email
  templates** to include the token, e.g. add a line:
  `Your code is {{ .Token }}` (keep or drop the `{{ .ConfirmationURL }}` link — the app
  ignores it). Without `{{ .Token }}` in the template, no code is emailed.
- **Google** — enable, then paste a Google OAuth **Client ID** and **Client secret**
  (created in step 4). Leave it enabled but unconfigured until you have those.
- **Apple** — leave **disabled** (deferred until paid Apple Developer enrollment).

## 4. Create the Google OAuth client

1. In the [Google Cloud Console](https://console.cloud.google.com) create (or pick) a
   project → **APIs & Services → Credentials → Create credentials → OAuth client ID**.
2. Configure the **OAuth consent screen** first if prompted (External; add your email as
   a test user while unpublished).
3. Application type: **Web application** (Supabase brokers the OAuth exchange, so it's a
   web client, not iOS).
4. Under **Authorized redirect URIs** add your Supabase callback:
   `https://<your-project-ref>.supabase.co/auth/v1/callback`
5. Copy the generated **Client ID** + **Client secret** back into Supabase's Google
   provider (step 3).

## 5. Allow-list the app redirect + enable account linking

**Authentication → URL Configuration:**

- Add to **Redirect URLs**: `com.boardhang://auth-callback`
  (this is the app's custom scheme; it must match exactly — see step 8).

**Authentication → (Sign In / Providers settings):**

- Turn **ON** account linking ("Link a new identity to an existing user" / "Allow manual
  linking"), so Google + magic link at the **same verified email** resolve to one user
  and one profile. (Not settable from SQL.)

## 5b. Grant the admin claim (owner only, optional)

The web PWA shows owner-only debug surfaces (today: the **BLE lab** card in Settings,
see [ble-hardware.md](ble-hardware.md)) when the signed-in user's token carries the
custom claim `app_metadata.role = "admin"`. `app_metadata` can only be written
server-side, so no user can grant it from the client; `user_metadata` (user-writable)
never counts. The app reads the claim client-side, so it gates UI only; a future
server-side admin operation must check the claim itself (in RLS:
`auth.jwt() -> 'app_metadata' ->> 'role'`). There is no migration — grant it once in
the Supabase dashboard's
**SQL editor**, merging into the existing JSON so Supabase's own `provider`/`providers`
keys survive:

```sql
update auth.users
set raw_app_meta_data = coalesce(raw_app_meta_data, '{}'::jsonb) || '{"role":"admin"}'::jsonb
where email = 'you@example.com';
```

Check that exactly **one** row was updated. The claim lands on the next access token:
sign out and back in on the device (a token refresh within the hour also picks it up,
but signing out is the deterministic way). To revoke:

```sql
update auth.users
set raw_app_meta_data = raw_app_meta_data - 'role'
where email = 'you@example.com';
```

## 6. Add the `supabase-swift` Swift package (in Xcode)

1. Open `ios/MoonBoardLED.xcodeproj`.
2. **File → Add Package Dependencies…**
3. Package URL: `https://github.com/supabase/supabase-swift`
4. Dependency rule: **Up to Next Major Version**, starting at `2.0.0`.
5. Add it to the **MoonBoardLED** target. When prompted for products, add **`Supabase`**
   (the umbrella product — pulls in Auth, PostgREST, etc.).
6. Build once so SPM resolves it. `Package.resolved` is gitignored, which is fine.

## 7. Fill in the Supabase credentials (xcconfig)

1. Copy the template:
   `cp ios/MoonBoardLED/Supabase.xcconfig.example ios/MoonBoardLED/Supabase.xcconfig`
   (the real `Supabase.xcconfig` is gitignored — it never gets committed).
2. Edit `Supabase.xcconfig` and set:
   - `SUPABASE_HOST` = your project host **without** the scheme, e.g.
     `abcdefghijklmno.supabase.co`
   - `SUPABASE_ANON_KEY` = the `eyJ…` anon key
3. **Wire the xcconfig into the target's build configurations:**
   - Select the **project** (top of the navigator) → **Info** tab → **Configurations**.
   - For **both Debug and Release**, set the **MoonBoardLED** target's configuration file
     to `Supabase.xcconfig`.
4. **Surface the values into Info.plist so the app can read them at runtime.** Select the
   **MoonBoardLED target → Info** tab → under **Custom iOS Target Properties** add two
   rows (type String):
   - Key `SUPABASE_HOST`, value `$(SUPABASE_HOST)`
   - Key `SUPABASE_ANON_KEY`, value `$(SUPABASE_ANON_KEY)`
   (`SupabaseClientProvider` reads these via `Bundle.main` and rebuilds the URL. If
   they're missing the app crashes on first Supabase use with a pointer back here — the
   app is otherwise fully usable signed-out.)

## 8. Register the custom URL scheme

So magic-link / OAuth redirects return to the app.

- **MoonBoardLED target → Info** tab → **URL Types** → **+**:
  - **Identifier:** `com.boardhang` (any unique string)
  - **URL Schemes:** `com.boardhang`
- This must match `SupabaseConfig.redirectURL`
  (`com.boardhang://auth-callback`) and the redirect URL you allow-listed in
  step 5.

## 9. Build & verify

`⌘R` onto a real device (BLE needs hardware; auth works in the Simulator too). Then run
through the plan's verification checklist:

- Sign in via **email code** and **Google**; confirm a `profiles` row appears
  (Supabase → Table editor → `profiles`) and that a second account can't claim a taken
  handle (case-insensitively).
- Google, then magic link at the **same email** → one account, one profile.
- Quit during profile setup (no handle) → relaunch re-offers setup; app still usable; no
  null-handle row in the DB.
- Kill/relaunch → session restores without re-auth; **Sign out** clears it; **Delete
  account** removes the auth user + `profiles` row.
- Confirm the app still works fully **signed-out** (BLE, catalog, local logbook).

---

## Later (do NOT do now)

- **Sign in with Apple:** requires the paid Apple Developer Program. On enrolling: add
  the Sign-in-with-Apple entitlement + an Apple Services ID, enable the Apple provider in
  Supabase, and implement `AuthManager.signInWithApple()`. ⚠️ **App Store Guideline
  4.8** requires offering Sign in with Apple once you ship Google/email login — add it
  before any TestFlight/App Store release.
- **Environments:** dev/prod are split across two Supabase projects; local hits dev, prod
  hits the live project. See CONTEXT.md → "Two Supabase projects — dev vs prod".
