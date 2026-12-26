#!/usr/bin/env bash
# Exercise migration RLS on a throwaway Postgres (docker) — no local Supabase stack
# needed. For each test case: stub the Supabase auth+storage+profiles schema
# (stub_supabase.sql), apply the migration chain in order, grant public-table access to
# anon/authenticated exactly as Supabase's defaults do (RLS then gates rows), and run the
# case's cross-user assertions on its own fresh database (so cases can't collide on the
# fixed user UUIDs they seed).
#
# One exception to "grant after the migrations": a case whose migration REVOKEs privileges
# (0019, 0020, 0021, 0022, 0023, and the logbook import's 0024, 0025 and 0028) gets Supabase's defaults
# BEFORE the migration instead, from stub_default_privileges.sql at the head of its chain, and
# its tables are left out of the grant block. See that file.
#
# Usage:  supabase/migrations/tests/run_rls_test.sh
#         RLS_ONLY=0020 supabase/migrations/tests/run_rls_test.sh   # only the cases whose label
#                                                                   # contains 0020 (while iterating;
#                                                                   # the full run is the gate)
#         RLS_ONLY=logbook_import_ supabase/migrations/tests/run_rls_test.sh   # the logbook import's
#                                                                   # cases (without the last
#                                                                   # underscore: 0008 too)
# Exit 0 = every case passed.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
IMAGE="postgres:16-alpine"

# selected <label>: true when RLS_ONLY is unset or the label contains it.
selected() { [[ -z "${RLS_ONLY:-}" || "$1" == *"$RLS_ONLY"* ]]; }

# run_case [--label <label>] <assertion-file> <migration.sql> [<migration.sql> …]
# Applies the listed migrations (in order) on a fresh container, then runs the assertions.
# The label defaults to the assertion file's name; give one when a file runs on two chains.
run_case() {
  local label=""
  if [[ "$1" == "--label" ]]; then label="$2"; shift 2; fi
  local assertions="$1"; shift
  local migrations=("$@")
  label="${label:-$(basename "$assertions" .sql)}"
  selected "$label" || return 0
  local container="mb-rls-test-$$-$label"

  # -v: the image declares its data directory as a volume, so every container gets an anonymous
  # one (about 50 MB). Without -v it outlives the container, and the runs add up on the disk.
  cleanup() { docker rm -f -v "$container" >/dev/null 2>&1 || true; }
  trap cleanup RETURN
  # RETURN does not run when the script ends inside this function (an `exit`, or a command
  # that fails under `set -e`); EXIT does. The name is put into the trap now, while it is set.
  trap "docker rm -f -v '$container' >/dev/null 2>&1 || true" EXIT

  echo "── case: $label"
  echo "→ starting throwaway postgres ($IMAGE)…"
  docker run -d --name "$container" -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=app "$IMAGE" >/dev/null

  # Wait for Postgres to accept a real query, not just pg_isready — the readiness probe returns
  # yes a beat before the socket is fully bound (a real race we hit intermittently when running
  # 12+ cases back-to-back).
  for _ in $(seq 1 60); do
    if docker exec "$container" psql -U postgres -d app -tAc 'select 1' >/dev/null 2>&1; then
      break
    fi
    sleep 0.5
  done

  local psql_in=(docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres -d app)

  echo "→ loading Supabase schema stub…"
  "${psql_in[@]}" < "$HERE/stub_supabase.sql"

  local mig
  for mig in "${migrations[@]}"; do
    echo "→ applying $(basename "$mig")…"
    "${psql_in[@]}" < "$mig"
  done

  echo "→ granting public-table access to anon/authenticated (mirrors Supabase defaults)…"
  "${psql_in[@]}" <<'SQL'
grant select, insert, update, delete on public.profiles to anon, authenticated;
grant select, insert, update, delete on storage.objects to anon, authenticated;
grant select on storage.buckets to anon, authenticated;
-- Grant migration-created public tables only when the applied chain created them, so a
-- single-migration case (e.g. 0010 alone) doesn't fail granting a table it never made.
do $$
begin
  if to_regclass('public.logbook_imports') is not null then
    execute 'grant select, insert, update, delete on public.logbook_imports to anon, authenticated';
  end if;
  if to_regclass('public.problem_beta_videos') is not null then
    execute 'grant select, insert, update, delete on public.problem_beta_videos to anon, authenticated';
  end if;
  -- 0002 case: the two-person assertions read and write ascents and user_problems as
  -- `authenticated`, as real Supabase lets them. Row security, not a missing grant, is then
  -- what refuses a write to another person's row.
  if to_regclass('public.ascents') is not null then
    execute 'grant select, insert, update, delete on public.ascents, public.user_problems to authenticated';
  end if;
  -- 0012 chain (0002 → 0007): the receive-auth assertions query realtime.messages as
  -- `authenticated`, and is_session_member reads session_members. RLS still gates rows.
  if to_regclass('public.session_members') is not null then
    execute 'grant select on public.sessions, public.session_members to anon, authenticated';
  end if;
  -- 0015 chain: the queue RLS assertions insert/select/update session_queue as `authenticated`.
  if to_regclass('public.session_queue') is not null then
    execute 'grant select, insert, update, delete on public.session_queue to anon, authenticated';
  end if;
  -- 0017 chain (keyed on its column, so earlier session chains keep their narrower grants):
  -- the direct-UPDATE assertion needs the table-level UPDATE grant real Supabase gives
  -- `authenticated`, so the owner-only RLS policy — not a missing grant — is what denies it.
  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'sessions'
               and column_name = 'lit_problem_id') then
    execute 'grant update on public.sessions to authenticated';
  end if;
  -- 0018 chain: benchmark_events public-read + notification_interests / push_subscriptions
  -- owner-only. Grant the verbs the assertions attempt so RLS — not a missing grant — is
  -- what denies (grant-the-verb pattern, per docs/solutions/.../testing-supabase-rls-rpc-migrations-locally.md).
  if to_regclass('public.benchmark_events') is not null then
    execute 'grant select, insert, update, delete on public.benchmark_events to anon, authenticated';
    execute 'grant select, insert, update, delete on public.notification_interests to anon, authenticated';
    execute 'grant select, insert, update, delete on public.push_subscriptions to anon, authenticated';
  end if;
  -- 0019 chain: gyms, gym_reports, gym_flags and gym_report_settings are deliberately NOT
  -- granted here. 0019 REVOKEs table privileges from anon/authenticated, and a grant issued
  -- after the migration would undo that revoke and leave nothing to test. The 0019 chain loads
  -- stub_default_privileges.sql before the migration instead, so the tables are created with
  -- Supabase's default grants and the migration's own REVOKEs are what the assertions exercise.
  -- 0021 chain: gym_photos is left out for the same reason.
  -- 0024 and 0025 chains: the logbook import's tables (logbook_import_config, _access, _jobs,
  -- _secrets and _waiting) are NOT granted here either, for the same reason: 0024 REVOKEs, and
  -- its chains load stub_default_privileges.sql first.
end $$;
SQL

  echo "→ running RLS assertions…"
  "${psql_in[@]}" < "$assertions"

  echo "✅ $label passed"
  echo
  cleanup
  trap - RETURN EXIT
}

# 0008: logbook-imports bucket (applied alone — its delete_user() sweeps only logbook).
run_case "$HERE/0008_logbook_imports_rls.sql" "$HERE/../0008_logbook_imports.sql"

# 0009: avatars bucket + avatar_url CHECK + extended delete_user(). Needs the 0008 → 0009
# chain so the final delete_user() (both sweeps) and both buckets exist.
run_case "$HERE/0009_avatars_rls.sql" "$HERE/../0008_logbook_imports.sql" "$HERE/../0009_avatars.sql"

# 0010: beta videos — public approved-only read + Phase-1 write-closed + partial dedupe index.
# Independent of the logbook/avatars chain, so it applies alone.
run_case "$HERE/0010_problem_beta_videos_rls.sql" "$HERE/../0010_problem_beta_videos.sql"

# 0011: beta USER submissions — the authenticated INSERT clamp, video_id CHECK, per-user pending
# cap, and the source-filtered notification trigger. Alters the 0010 table, so it applies the
# 0010 → 0011 chain.
run_case "$HERE/0011_beta_user_submissions_rls.sql" \
  "$HERE/../0010_problem_beta_videos.sql" "$HERE/../0011_beta_user_submissions.sql"

# 0002: the logbook's `ascents` rules, as two people — owner-only policies, the clash when two
# people write under one id (issue #231), and the one-live-unsent-row-per-problem-and-UTC-day
# index. The file has no migration of its own: it covers 0002, which had no test. It runs on the
# 0012 chain below, so the one trigger a later migration puts on ascents (0012's
# ascents_emit_activity) is live for every write the assertions make.
run_case "$HERE/0002_logbook_sync_rls.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql"

# 0012: session realtime — the ascents→broadcast fan-out trigger + private-channel receive
# authorization. Needs ascents (0002) + sessions/session_members/is_session_member (0007), and
# the realtime-schema stub applied before 0012 so realtime.messages exists for its policy.
run_case "$HERE/0012_session_realtime_rls.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql"

# 0013: session membership realtime — the session_members join/leave trigger that broadcasts
# member-joined / member-left on the session:<id> channel. Same chain as 0012 (needs the
# realtime stub); reuses 0012's receive policy, so 0012 is in the chain too.
run_case "$HERE/0013_session_membership_realtime_rls.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql" \
  "$HERE/../0013_session_membership_realtime.sql"

# 0014: session end realtime — the sessions soft-delete trigger that broadcasts session-ended.
# Needs sessions (0007) + the realtime stub; independent of 0012/0013 (emit-only test).
run_case "$HERE/0014_session_end_realtime_rls.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0014_session_end_realtime.sql"

# 0015: session queue — the queue table + membership RLS + attribution pinning + the
# session-scoped reorder RPC + the queue-changed broadcast trigger. Needs sessions /
# session_members / is_session_member (0007), set_updated_at (0002), and the realtime stub
# (realtime.send) applied before 0015.
run_case "$HERE/0015_session_queue_rls.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0015_session_queue.sql"

# 0016: cross-device session resume — list_my_live_sessions(), the membership-scoped, live-only,
# pure-read RPC that lets a second device discover the caller's resumable sessions. Needs sessions /
# session_members / is_session_member (0007); 0002 seeds the auth/profile substrate the chain
# assumes. No realtime stub (pure read, no broadcast).
run_case "$HERE/0016_session_resume_rls.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/../0016_session_resume.sql"

# 0017: session lit problem ("now on the wall") — the three sessions columns, the member-gated
# setter RPC (attribution pinning, no expiry bump, liveness guard), and the lit-changed broadcast
# trigger. Needs sessions / session_members / is_session_member (0007) + the realtime stub.
run_case "$HERE/0017_session_lit_problem_rls.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0017_session_lit_problem.sql"

# 0018: benchmark notifications — the capture trigger on catalog_problems (rising-edge only +
# ON CONFLICT re-arm) and RLS across benchmark_events (public read, no client write),
# notification_interests (owner scope + WITH CHECK on UPDATE for PostgREST upserts), and
# push_subscriptions (owner scope for SELECT too — endpoint is a capability). Needs 0002 for
# set_updated_at and 0006 for catalog_problems.
run_case "$HERE/0018_benchmark_notifications_rls.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0006_catalog_problems.sql" \
  "$HERE/../0018_benchmark_notifications.sql"

# 0019: the gym directory tables and climber reports — public read of gyms that are not closed,
# no client privilege on the two logs or the settings row, the row checks that keep a gym's list
# of boards valid and its state in agreement with it, and the two SECURITY DEFINER functions a
# signed-out caller may execute (report_gym_setup, flag_gym_setup) with their limits. Needs 0002
# for set_updated_at. stub_default_privileges.sql comes FIRST so the four tables are created with
# Supabase's default grants and the migration's REVOKEs are what is tested (see that file, and
# the note in the grant block above: those tables are not granted after the migration).
# The migration is in the chain TWICE: it says it is safe to run on top of itself, and the
# assertions then run on what two applications leave.
run_case "$HERE/0019_gyms_rls.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0019_gyms.sql" \
  "$HERE/../0019_gyms.sql"

# 0019's guard. An earlier version of 0019 gave a gym one board, in columns on the gym's own
# row. This version must not run on top of that: `create table if not exists` would keep the old
# shape and `create or replace` would leave the old flag_gym_setup() next to the new one. So the
# file opens with a guard that raises when `gyms` exists without a `boards` column. Here such a
# table is in place first, and the migration is EXPECTED TO FAIL, at the guard and nowhere else,
# leaving nothing behind and the table as it was.
run_0019_guard_case() {
  selected "0019_guard" || return 0
  local container="mb-rls-test-$$-0019_guard"

  cleanup() { docker rm -f -v "$container" >/dev/null 2>&1 || true; }
  trap cleanup RETURN
  # RETURN does not run when the script ends inside this function (an `exit`, or a command
  # that fails under `set -e`); EXIT does. The name is put into the trap now, while it is set.
  trap "docker rm -f -v '$container' >/dev/null 2>&1 || true" EXIT

  echo "── case: 0019 guard (a gyms table in the one-board shape is already there)"
  echo "→ starting throwaway postgres ($IMAGE)…"
  docker run -d --name "$container" -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=app "$IMAGE" >/dev/null
  for _ in $(seq 1 60); do
    if docker exec "$container" psql -U postgres -d app -tAc 'select 1' >/dev/null 2>&1; then
      break
    fi
    sleep 0.5
  done

  local psql_in=(docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres -d app)

  echo "→ loading the stubs and 0002…"
  "${psql_in[@]}" < "$HERE/stub_supabase.sql"
  "${psql_in[@]}" < "$HERE/stub_default_privileges.sql"
  "${psql_in[@]}" < "$HERE/../0002_logbook_sync.sql"

  echo "→ creating public.gyms in the one-board shape, with one gym in it…"
  "${psql_in[@]}" <<'SQL'
create table public.gyms (
    id           text             primary key,
    slug         text             not null,
    country_slug text             not null,
    city_slug    text             not null,
    name         text             not null,
    country      text             not null,
    city         text             not null,
    lat          double precision not null,
    lng          double precision not null,
    address      text,
    website      text,
    led          boolean,
    state        text             not null default 'unconfirmed',
    layout_id    int,
    angle        int,
    hold_sets    int[],
    updated_at   timestamptz      not null default now()
);
insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng, state, layout_id, angle)
values ('gym-0001', 'old-gym', 'sweden', 'umea', 'Old gym', 'Sweden', 'Umeå', 63.82, 20.26, 'confirmed', 5, 40);
SQL

  echo "→ applying 0019_gyms.sql, which must stop at its guard…"
  local out
  if out="$("${psql_in[@]}" < "$HERE/../0019_gyms.sql" 2>&1)"; then
    echo "❌ FAIL: 0019_gyms.sql ran on top of a gyms table in the one-board shape"
    exit 1
  fi
  if ! grep -q 'public.gyms exists without a "boards" column' <<<"$out"; then
    echo "❌ FAIL: 0019_gyms.sql stopped, but not at its guard:"
    echo "$out"
    exit 1
  fi

  echo "→ checking that nothing was created or changed…"
  "${psql_in[@]}" <<'SQL'
do $$
begin
    assert to_regclass('public.gym_reports') is null
       and to_regclass('public.gym_flags') is null
       and to_regclass('public.gym_report_settings') is null,
        'FAIL: the stopped migration left one of gym_reports, gym_flags, gym_report_settings behind';
    assert not exists (select 1 from pg_proc
                       where pronamespace = 'public'::regnamespace
                         and proname ~ '^(report_gym|flag_gym|gym_)'),
        'FAIL: the stopped migration left a function behind';
    assert (select array_agg(attname::text order by attnum) from pg_attribute
            where attrelid = 'public.gyms'::regclass and attnum > 0 and not attisdropped)
           = array['id', 'slug', 'country_slug', 'city_slug', 'name', 'country', 'city', 'lat', 'lng',
                   'address', 'website', 'led', 'state', 'layout_id', 'angle', 'hold_sets', 'updated_at'],
        'FAIL: the stopped migration changed the columns of gyms';
    assert not exists (select 1 from pg_trigger where tgrelid = 'public.gyms'::regclass and not tgisinternal)
       and not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'gyms')
       and not (select relrowsecurity from pg_class where oid = 'public.gyms'::regclass),
        'FAIL: the stopped migration put a trigger, a policy or row level security on gyms';
    assert (select state = 'confirmed' and layout_id = 5 and angle = 40 from public.gyms where id = 'gym-0001'),
        'FAIL: the stopped migration changed the gym that was there';
    raise notice 'PASS: on a gyms table without a boards column the migration stops at its guard, creates nothing and changes nothing';
end $$;
SQL

  echo "✅ 0019 guard passed"
  echo
  cleanup
  trap - RETURN EXIT
}
run_0019_guard_case

# 0020: the gym file's checks move into the table — format checks on id and slugs, one gym per
# address, a pin on the map, names that are not blank, a website that is a web link — and a gym's
# id and slugs never change and no gym is deleted (KTD6 of
# docs/plans/2026-12-17-002-feat-gym-directory-site-release-plan.md). Same chain as 0019 (whose
# REVOKEs need the default-privileges stub first), then 0020 twice: it says it is safe to run
# on top of itself.
run_case "$HERE/0020_gyms_identity.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0019_gyms.sql" \
  "$HERE/../0020_gyms_identity.sql" \
  "$HERE/../0020_gyms_identity.sql"

# 0019's whole suite again, on the table 0020 leaves: the climber functions, the row checks and
# the privileges behave as they did. (0019's own exact-checks assertion knows 0020's six.)
run_case --label "0019_gyms_rls_after_0020" "$HERE/0019_gyms_rls.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0019_gyms.sql" \
  "$HERE/../0020_gyms_identity.sql"

# run_0020_stop_case <label> <description> <setup-sql> <expected-error-pattern> <extended-regex>
# 0020 is EXPECTED TO FAIL here, at its opening check and nowhere else, leaving nothing behind:
# on a database without 0019's gyms table (the guard), and on a gyms table holding a row that a
# new check would refuse (the pre-check, which names every such gym, so the owner can fix them
# in the table editor and apply again). <extended-regex> lines must ALL appear in the error;
# lines starting with ! must NOT.
run_0020_stop_case() {
  local label="$1" description="$2" setup_sql="$3" expected="$4" patterns="$5"
  selected "$label" || return 0
  local container="mb-rls-test-$$-$label"

  cleanup() { docker rm -f -v "$container" >/dev/null 2>&1 || true; }
  trap cleanup RETURN
  trap "docker rm -f -v '$container' >/dev/null 2>&1 || true" EXIT

  echo "── case: $label ($description)"
  echo "→ starting throwaway postgres ($IMAGE)…"
  docker run -d --name "$container" -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=app "$IMAGE" >/dev/null
  for _ in $(seq 1 60); do
    if docker exec "$container" psql -U postgres -d app -tAc 'select 1' >/dev/null 2>&1; then
      break
    fi
    sleep 0.5
  done

  local psql_in=(docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres -d app)

  echo "→ loading the stubs, 0002 and the case's setup…"
  "${psql_in[@]}" < "$HERE/stub_supabase.sql"
  "${psql_in[@]}" < "$HERE/stub_default_privileges.sql"
  "${psql_in[@]}" < "$HERE/../0002_logbook_sync.sql"
  "${psql_in[@]}" <<<"$setup_sql"

  echo "→ applying 0020_gyms_identity.sql, which must stop at its opening check…"
  local out
  if out="$("${psql_in[@]}" < "$HERE/../0020_gyms_identity.sql" 2>&1)"; then
    echo "❌ FAIL: 0020_gyms_identity.sql applied ($description)"
    exit 1
  fi
  if ! grep -q -- "$expected" <<<"$out"; then
    echo "❌ FAIL: 0020_gyms_identity.sql stopped, but not at its opening check:"
    echo "$out"
    exit 1
  fi
  local p
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    if [[ "$p" == !* ]]; then
      if grep -qE -- "${p:1}" <<<"$out"; then
        echo "❌ FAIL: the error names what it must not (${p:1}):"; echo "$out"; exit 1
      fi
    elif ! grep -qE -- "$p" <<<"$out"; then
      echo "❌ FAIL: the error does not name ($p):"; echo "$out"; exit 1
    fi
  done <<<"$patterns"

  echo "→ checking that nothing was created or changed…"
  "${psql_in[@]}" <<'SQL'
do $$
begin
    assert not exists (select 1 from pg_proc
                       where pronamespace = 'public'::regnamespace
                         and proname in ('gyms_keep_identity', 'gyms_refuse_delete')),
        'FAIL: the stopped migration left a function behind';
    if to_regclass('public.gyms') is not null then
        assert (select array_agg(conname::text order by conname) from pg_constraint
                where conrelid = 'public.gyms'::regclass and contype in ('c', 'u'))
               = array['gyms_boards_valid', 'gyms_instagram_valid', 'gyms_state_fits_boards'],
            'FAIL: the stopped migration added a constraint to gyms';
        assert (select array_agg(tgname::text) from pg_trigger
                where tgrelid = 'public.gyms'::regclass and not tgisinternal)
               = array['gyms_set_updated_at'],
            'FAIL: the stopped migration added a trigger to gyms';
        assert obj_description('public.gyms'::regclass, 'pg_class') like '%gym-data/gyms.json%',
            'FAIL: the stopped migration changed the table comment';
    end if;
    raise notice 'PASS: the stopped migration created nothing and changed nothing';
end $$;
SQL

  echo "✅ $label passed"
  echo
  cleanup
  trap - RETURN EXIT
}

run_0020_stop_case "0020_guard" "no gyms table: 0019 was never applied" \
  "select 1;" \
  'public.gyms does not exist' \
  ''

# One gym per rule, a pair at one address, and one good gym that must not be named. The rows
# pass 0019's own checks (state and boards are left at their defaults).
run_0020_stop_case "0020_precheck" "gyms that a new check would refuse are already in the table" \
  "$(cat "$HERE/../0019_gyms.sql")
insert into public.gyms (id, slug, country_slug, city_slug, name, country, city, lat, lng, address, website)
values ('gym-0001', 'good',      'sweden', 'umea', 'Good',  'Sweden', 'Umeå', 63.8, 20.2, 'Storgatan 1', 'https://good.test'),
       ('gym-12',   'short-id',  'sweden', 'umea', 'Short', 'Sweden', 'Umeå', 63.8, 20.2, null, null),
       ('gym-0002', 'Bad Slug',  'sweden', 'umea', 'Slug',  'Sweden', 'Umeå', 63.8, 20.2, null, null),
       ('gym-0003', 'twin',      'sweden', 'umea', 'Twin',  'Sweden', 'Umeå', 63.8, 20.2, null, null),
       ('gym-0004', 'twin',      'sweden', 'umea', 'Twin',  'Sweden', 'Umeå', 63.9, 20.3, null, null),
       ('gym-0005', 'far-north', 'sweden', 'umea', 'North', 'Sweden', 'Umeå', 91,   20.2, null, null),
       ('gym-0006', 'null-isle', 'sweden', 'umea', 'Null',  'Sweden', 'Umeå', 0,    0,    null, null),
       ('gym-0007', 'unnamed',   'sweden', 'umea', '?',     'Sweden', 'Umeå', 63.8, 20.2, null, null),
       ('gym-0008', 'no-city',   'sweden', 'umea', 'City',  'Sweden', '',     63.8, 20.2, null, null),
       ('gym-0009', 'blank-addr','sweden', 'umea', 'Addr',  'Sweden', 'Umeå', 63.8, 20.2, '   ', null),
       ('gym-0010', 'bare-site', 'sweden', 'umea', 'Site',  'Sweden', 'Umeå', 63.8, 20.2, null, 'www.x.com');" \
  'gyms fail the checks 0020 adds' \
  'gym-12: id
gym-0002: slug
gym-0003: .*address
gym-0004: .*address
gym-0005: pin
gym-0006: pin
gym-0007: name
gym-0008: name
gym-0009: address
gym-0010: website
!gym-0001'

# 0021: the list of gym photos and the bucket their files live in — no client privilege on the
# table, its sequence or its trigger function, the row checks that tie a photo to its gym's
# folder and a stored name, a gym and path that never change, and a public bucket no client can
# list or write (docs/plans/2026-12-21-001-feat-gym-photos-in-database-plan.md, U1). The chain is
# 0020's with 0008 and 0009 added, so the bucket assertions run against the real storage
# policies and the two per-user cap triggers. stub_default_privileges.sql comes FIRST, as for
# 0019, and gym_photos is not granted after the migration. 0021 is in the chain twice: it says
# it is safe to run on top of itself.
run_case "$HERE/0021_gym_photos_rls.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0008_logbook_imports.sql" \
  "$HERE/../0009_avatars.sql" \
  "$HERE/../0019_gyms.sql" \
  "$HERE/../0020_gyms_identity.sql" \
  "$HERE/../0021_gym_photos.sql" \
  "$HERE/../0021_gym_photos.sql"

# 0021's guard, and a bucket that was there first. The path check of gym_photos relies on the
# shape 0020 gives a gym id, and a photo's gym is never deleted only because 0020 refuses it.
# So 0021 is EXPECTED TO FAIL on a database that has 0019's gyms table without 0020, at its
# guard and nowhere else, leaving nothing behind. Then 0020 is applied, a `gym-photos` bucket
# is made the way a hand in the dashboard might make one (private, no limits), and 0021 must
# apply and leave that bucket public with its limits.
run_0021_guard_case() {
  selected "0021_guard" || return 0
  local container="mb-rls-test-$$-0021_guard"

  cleanup() { docker rm -f -v "$container" >/dev/null 2>&1 || true; }
  trap cleanup RETURN
  trap "docker rm -f -v '$container' >/dev/null 2>&1 || true" EXIT

  echo "── case: 0021 guard (0020 was never applied), then a bucket made by hand"
  echo "→ starting throwaway postgres ($IMAGE)…"
  docker run -d --name "$container" -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=app "$IMAGE" >/dev/null
  for _ in $(seq 1 60); do
    if docker exec "$container" psql -U postgres -d app -tAc 'select 1' >/dev/null 2>&1; then
      break
    fi
    sleep 0.5
  done

  local psql_in=(docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres -d app)

  echo "→ loading the stubs, 0002 and 0019…"
  "${psql_in[@]}" < "$HERE/stub_supabase.sql"
  "${psql_in[@]}" < "$HERE/stub_default_privileges.sql"
  "${psql_in[@]}" < "$HERE/../0002_logbook_sync.sql"
  "${psql_in[@]}" < "$HERE/../0019_gyms.sql"

  echo "→ applying 0021_gym_photos.sql, which must stop at its guard…"
  local out
  if out="$("${psql_in[@]}" < "$HERE/../0021_gym_photos.sql" 2>&1)"; then
    echo "❌ FAIL: 0021_gym_photos.sql applied on a gyms table without 0020's rules"
    exit 1
  fi
  if ! grep -q 'public.gyms is not in the shape 0020_gyms_identity.sql leaves' <<<"$out"; then
    echo "❌ FAIL: 0021_gym_photos.sql stopped, but not at its guard:"
    echo "$out"
    exit 1
  fi

  echo "→ checking that nothing was created…"
  "${psql_in[@]}" <<'SQL'
do $$
begin
    assert to_regclass('public.gym_photos') is null,
        'FAIL: the stopped migration left gym_photos behind';
    assert not exists (select 1 from pg_proc
                       where pronamespace = 'public'::regnamespace and proname like 'gym_photos%'),
        'FAIL: the stopped migration left a function behind';
    assert not exists (select 1 from storage.buckets where id = 'gym-photos'),
        'FAIL: the stopped migration left the bucket behind';
    raise notice 'PASS: without 0020 the migration stops at its guard and creates nothing';
end $$;
SQL

  echo "→ applying 0020, making a private gym-photos bucket without limits, then applying 0021…"
  "${psql_in[@]}" < "$HERE/../0020_gyms_identity.sql"
  "${psql_in[@]}" <<'SQL'
insert into storage.buckets (id, name, public) values ('gym-photos', 'gym-photos', false);
SQL
  "${psql_in[@]}" < "$HERE/../0021_gym_photos.sql"
  "${psql_in[@]}" <<'SQL'
do $$
begin
    assert (select count(*) from storage.buckets where id = 'gym-photos') = 1
       and (select public and file_size_limit = 3145728 and allowed_mime_types = array['image/jpeg']
            from storage.buckets where id = 'gym-photos'),
        'FAIL: a gym-photos bucket that was private and unlimited did not end public, 3 MB and JPEG only';
    assert to_regclass('public.gym_photos') is not null,
        'FAIL: 0021 did not create gym_photos once 0020 was in place';
    raise notice 'PASS: a bucket made by hand as private and unlimited ends public with its limits';
end $$;
SQL

  echo "✅ 0021 guard passed"
  echo
  cleanup
  trap - RETURN EXIT
}
run_0021_guard_case

# 0022: the two session nudge helpers (0012, 0013) are for the triggers only. The chain is
# 0013's, with stub_default_privileges.sql FIRST so the helpers are created executable by anon
# and authenticated, as on a hosted project, and 0022's REVOKE is what takes that away. 0022 is
# applied twice: a second run must change nothing.
run_case "$HERE/0022_session_nudge_helpers_private_rls.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql" \
  "$HERE/../0013_session_membership_realtime.sql" \
  "$HERE/../0022_session_nudge_helpers_private.sql" \
  "$HERE/../0022_session_nudge_helpers_private.sql"

# 0022's guard. The revoke is safe only where each trigger function runs as the owner of its
# helper: a trigger function that runs as the person writing the row would need the very
# right 0022 takes away, and every logbook write (or every join and leave) by a signed-in
# person would be refused. So 0022 is EXPECTED TO FAIL, at its guard and nowhere else and
# with nothing revoked, on a database where a trigger function is not SECURITY DEFINER, where
# a helper has another owner than its trigger function, or where a function is missing. With
# the functions as 0012 and 0013 make them it must apply.
run_0022_guard_case() {
  selected "0022_session_nudge_guard" || return 0
  local container="mb-rls-test-$$-0022_session_nudge_guard"

  cleanup() { docker rm -f -v "$container" >/dev/null 2>&1 || true; }
  trap cleanup RETURN
  trap "docker rm -f -v '$container' >/dev/null 2>&1 || true" EXIT

  echo "── case: 0022 guard (a trigger function that does not run as its helper's owner)"
  echo "→ starting throwaway postgres ($IMAGE)…"
  docker run -d --name "$container" -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=app "$IMAGE" >/dev/null
  for _ in $(seq 1 60); do
    if docker exec "$container" psql -U postgres -d app -tAc 'select 1' >/dev/null 2>&1; then
      break
    fi
    sleep 0.5
  done

  local psql_in=(docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres -d app)

  echo "→ loading the stubs and the chain up to 0013…"
  "${psql_in[@]}" < "$HERE/stub_supabase.sql"
  "${psql_in[@]}" < "$HERE/stub_default_privileges.sql"
  "${psql_in[@]}" < "$HERE/../0002_logbook_sync.sql"
  "${psql_in[@]}" < "$HERE/../0007_collaboration_sessions.sql"
  "${psql_in[@]}" < "$HERE/stub_realtime.sql"
  "${psql_in[@]}" < "$HERE/../0012_session_realtime.sql"
  "${psql_in[@]}" < "$HERE/../0013_session_membership_realtime.sql"
  "${psql_in[@]}" -c "create role _other_owner nologin" >/dev/null

  # expect_stop <what is wrong> <sql that makes it so> <sql that puts it right again>
  expect_stop() {
    local what="$1" setup="$2" undo="$3" out
    echo "→ $what: 0022 must stop at its guard…"
    "${psql_in[@]}" -c "$setup" >/dev/null
    if out="$("${psql_in[@]}" < "$HERE/../0022_session_nudge_helpers_private.sql" 2>&1)"; then
      echo "❌ FAIL: 0022 applied although $what"
      exit 1
    fi
    if ! grep -q '0022 stops here' <<<"$out"; then
      echo "❌ FAIL: 0022 stopped, but not at its guard:"
      echo "$out"
      exit 1
    fi
    "${psql_in[@]}" <<'SQL'
do $$
declare _fn regprocedure;
begin
    foreach _fn in array array[
        to_regprocedure('public.emit_ascent_activity(uuid, int)'),
        to_regprocedure('public.emit_session_membership_change(uuid, uuid, text)')
    ] loop
        continue when _fn is null;
        assert (select count(*) from pg_proc p, aclexplode(p.proacl) a
                where p.oid = _fn and a.privilege_type = 'EXECUTE'
                  and a.grantee in ('anon'::regrole, 'authenticated'::regrole)) = 2,
            'FAIL: the stopped migration revoked something on ' || _fn::text;
    end loop;
    raise notice 'PASS: the migration stopped at its guard and revoked nothing';
end $$;
SQL
    "${psql_in[@]}" -c "$undo" >/dev/null
  }

  expect_stop "the trigger function on ascents runs as the person writing" \
    "alter function public.ascents_emit_activity() security invoker" \
    "alter function public.ascents_emit_activity() security definer"
  expect_stop "the trigger function on session_members runs as the person writing" \
    "alter function public.session_members_emit_membership() security invoker" \
    "alter function public.session_members_emit_membership() security definer"
  expect_stop "a helper has another owner than its trigger function" \
    "alter function public.emit_ascent_activity(uuid, int) owner to _other_owner" \
    "alter function public.emit_ascent_activity(uuid, int) owner to postgres"
  expect_stop "a trigger function has another owner than its helper" \
    "alter function public.session_members_emit_membership() owner to _other_owner" \
    "alter function public.session_members_emit_membership() owner to postgres"

  expect_stop "0013's functions are not there" \
    "drop trigger session_members_emit_membership on public.session_members; drop function public.session_members_emit_membership(); drop function public.emit_session_membership_change(uuid, uuid, text)" \
    "select 1"

  echo "→ putting 0013 back…"
  "${psql_in[@]}" < "$HERE/../0013_session_membership_realtime.sql" >/dev/null

  echo "→ with the four functions as 0012 and 0013 make them, 0022 must apply…"
  "${psql_in[@]}" < "$HERE/../0022_session_nudge_helpers_private.sql"
  "${psql_in[@]}" <<'SQL'
do $$
begin
    assert not exists (
        select 1 from pg_proc p, aclexplode(p.proacl) a
        where p.oid in ('public.emit_ascent_activity(uuid, int)'::regprocedure,
                        'public.emit_session_membership_change(uuid, uuid, text)'::regprocedure)
          and a.grantee <> p.proowner),
        'FAIL: 0022 applied but a helper is still granted to somebody other than its owner';
    raise notice 'PASS: with the functions as 0012 and 0013 make them the migration applies and revokes';
end $$;
SQL

  echo "✅ 0022 guard passed"
  echo
  cleanup
  trap - RETURN EXIT
}
run_0022_guard_case

# 0023: the ten functions for signed-in people are no longer executable by a signed-out caller.
# The chain has every migration that makes one of the ten (0003, 0007, 0008 and 0009 for the
# last delete_user(), 0015, 0016, 0017) and 0012, 0013 and 0022 for the two helpers 0023's
# guard looks at. stub_default_privileges.sql comes FIRST so the ten are created executable by
# anon, as on a hosted project, and 0023's REVOKE is what takes that away. 0023 is applied
# twice: a second run must change nothing.
run_case "$HERE/0023_signed_in_only_functions_rls.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0003_collaborative_lists.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/../0008_logbook_imports.sql" \
  "$HERE/../0009_avatars.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql" \
  "$HERE/../0013_session_membership_realtime.sql" \
  "$HERE/../0015_session_queue.sql" \
  "$HERE/../0016_session_resume.sql" \
  "$HERE/../0017_session_lit_problem.sql" \
  "$HERE/../0022_session_nudge_helpers_private.sql" \
  "$HERE/../0023_signed_in_only_functions.sql" \
  "$HERE/../0023_signed_in_only_functions.sql"

# 0023's guards and its check. 0023 is EXPECTED TO FAIL, with nothing revoked, where one of the
# ten functions is missing, where a helper 0022 closed is open again, where a row policy that
# a signed-out read is checked against calls one of the ten (that read would be refused from
# then on), where a view uses one, and where the file is run by a role whose REVOKE takes
# nothing away (Postgres answers that with a warning; the file's check turns it into an
# error), also when that role's REVOKE does work on one of the ten: the block is undone as a
# whole. Run by the functions' owner it must apply, and leave the ten closed to PUBLIC and
# open to authenticated whatever stood there before.
run_0023_guard_case() {
  selected "0023_signed_in_only_guard" || return 0
  local container="mb-rls-test-$$-0023_signed_in_only_guard"

  cleanup() { docker rm -f -v "$container" >/dev/null 2>&1 || true; }
  trap cleanup RETURN
  trap "docker rm -f -v '$container' >/dev/null 2>&1 || true" EXIT

  echo "── case: 0023 guard (a database 0023 must not change) and its check after the revoke"
  echo "→ starting throwaway postgres ($IMAGE)…"
  docker run -d --name "$container" -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=app "$IMAGE" >/dev/null
  for _ in $(seq 1 60); do
    if docker exec "$container" psql -U postgres -d app -tAc 'select 1' >/dev/null 2>&1; then
      break
    fi
    sleep 0.5
  done

  local psql_in=(docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres -d app)
  # The same, as a role that is not the functions' owner and not a superuser.
  local psql_as_applier=(docker exec -i -e "PGOPTIONS=-c role=_applier" "$container"
                         psql -v ON_ERROR_STOP=1 -U postgres -d app)

  echo "→ loading the stubs and the chain up to 0022…"
  "${psql_in[@]}" < "$HERE/stub_supabase.sql"
  "${psql_in[@]}" < "$HERE/stub_default_privileges.sql"
  "${psql_in[@]}" < "$HERE/../0002_logbook_sync.sql"
  "${psql_in[@]}" < "$HERE/../0003_collaborative_lists.sql"
  "${psql_in[@]}" < "$HERE/../0007_collaboration_sessions.sql"
  "${psql_in[@]}" < "$HERE/../0008_logbook_imports.sql"
  "${psql_in[@]}" < "$HERE/../0009_avatars.sql"
  "${psql_in[@]}" < "$HERE/stub_realtime.sql"
  "${psql_in[@]}" < "$HERE/../0012_session_realtime.sql"
  "${psql_in[@]}" < "$HERE/../0013_session_membership_realtime.sql"
  "${psql_in[@]}" < "$HERE/../0015_session_queue.sql"
  "${psql_in[@]}" < "$HERE/../0016_session_resume.sql"
  "${psql_in[@]}" < "$HERE/../0017_session_lit_problem.sql"
  "${psql_in[@]}" < "$HERE/../0022_session_nudge_helpers_private.sql"
  # _applier may run the ten (through authenticated) and gave none of their grants: the role
  # whose REVOKE Postgres answers with a warning.
  "${psql_in[@]}" -c "create role _applier nologin; grant authenticated to _applier" >/dev/null

  # Nothing was revoked: each of the ten that is there is still granted to anon and to
  # authenticated by name, as stub_default_privileges.sql made it.
  nothing_changed() {
    "${psql_in[@]}" <<'SQL'
do $$
declare _name text; _fn regprocedure;
begin
    foreach _name in array array[
        'public.delete_user()', 'public.is_list_member(uuid, uuid)',
        'public.is_session_member(uuid, uuid)', 'public.join_session_by_token(uuid)',
        'public.session_member_ascents(uuid)', 'public.touch_session(uuid)',
        'public.session_invite_token(uuid)', 'public.reorder_session_queue(uuid, uuid[])',
        'public.list_my_live_sessions()', 'public.set_session_lit_problem(uuid, text)'
    ] loop
        _fn := to_regprocedure(_name);
        continue when _fn is null;
        assert (select count(*) from pg_proc p, aclexplode(p.proacl) a
                where p.oid = _fn and a.privilege_type = 'EXECUTE'
                  and a.grantee in ('anon'::regrole, 'authenticated'::regrole)) = 2,
            'FAIL: the stopped migration changed the privileges of ' || _fn::text;
    end loop;
    raise notice 'PASS: the migration stopped and changed nothing';
end $$;
SQL
  }

  # expect_stop <what is wrong> <sql that makes it so> <sql that puts it right again>
  expect_stop() {
    local what="$1" setup="$2" undo="$3" out
    echo "→ $what: 0023 must stop at its guard…"
    "${psql_in[@]}" -c "$setup" >/dev/null
    if out="$("${psql_in[@]}" < "$HERE/../0023_signed_in_only_functions.sql" 2>&1)"; then
      echo "❌ FAIL: 0023 applied although $what"
      exit 1
    fi
    if ! grep -q '0023 stops here' <<<"$out"; then
      echo "❌ FAIL: 0023 stopped, but not at its guard:"
      echo "$out"
      exit 1
    fi
    nothing_changed
    "${psql_in[@]}" -c "$undo" >/dev/null
  }

  expect_stop "one of the ten functions is not there" \
    "drop function public.list_my_live_sessions()" \
    "select 1"
  echo "→ putting 0016 back…"
  "${psql_in[@]}" < "$HERE/../0016_session_resume.sql" >/dev/null

  expect_stop "a helper 0022 closed is granted to anon again" \
    "grant execute on function public.emit_ascent_activity(uuid, int) to anon" \
    "revoke execute on function public.emit_ascent_activity(uuid, int) from anon"
  expect_stop "a helper 0022 closed is granted to authenticated again" \
    "grant execute on function public.emit_session_membership_change(uuid, uuid, text) to authenticated" \
    "revoke execute on function public.emit_session_membership_change(uuid, uuid, text) from authenticated"
  expect_stop "a helper 0022 closed is granted to PUBLIC again" \
    "grant execute on function public.emit_session_membership_change(uuid, uuid, text) to public" \
    "revoke execute on function public.emit_session_membership_change(uuid, uuid, text) from public"

  expect_stop "a row policy for anon calls is_session_member" \
    "create policy _signed_out_reads on public.sessions for select to anon using (public.is_session_member(id, auth.uid()))" \
    "drop policy _signed_out_reads on public.sessions"
  expect_stop "a row policy for everybody calls is_list_member in its check" \
    "create policy _anybody_adds on public.list_problems for insert with check (public.is_list_member(list_id, auth.uid()))" \
    "drop policy _anybody_adds on public.list_problems"

  expect_stop "a view uses is_session_member" \
    "create view public._my_sessions as select s.id from public.sessions s where public.is_session_member(s.id, auth.uid())" \
    "drop view public._my_sessions"

  echo "→ run by a role that did not give the grants: 0023 must stop at its check…"
  local out
  if out="$("${psql_as_applier[@]}" < "$HERE/../0023_signed_in_only_functions.sql" 2>&1)"; then
    echo "❌ FAIL: 0023 finished although its revoke took nothing away"
    exit 1
  fi
  if ! grep -q '0023 did not take hold' <<<"$out"; then
    echo "❌ FAIL: 0023 stopped, but not at its check:"
    echo "$out"
    exit 1
  fi
  if ! grep -q 'no privileges could be revoked' <<<"$out"; then
    echo "❌ FAIL: the revoke was not the no-op with a warning that this step is about:"
    echo "$out"
    exit 1
  fi
  nothing_changed

  # The same role now owns one of the ten, so its REVOKE works on that one and on no other.
  # The check must still stop the file, and the one revoke that worked must be undone with it.
  echo "→ run by a role that owns one of the ten: 0023 must stop and undo the one revoke that worked…"
  "${psql_in[@]}" -c "grant create on schema public to _applier; alter function public.touch_session(uuid) owner to _applier" >/dev/null
  if out="$("${psql_as_applier[@]}" < "$HERE/../0023_signed_in_only_functions.sql" 2>&1)"; then
    echo "❌ FAIL: 0023 finished although its revoke took away one function's right only"
    exit 1
  fi
  if ! grep -q '0023 did not take hold' <<<"$out"; then
    echo "❌ FAIL: 0023 stopped, but not at its check:"
    echo "$out"
    exit 1
  fi
  # The check names what is still granted. touch_session is not among it: inside the block
  # its revoke had worked. That is what makes the next assertion a test of the undoing.
  if grep '0023 did not take hold' <<<"$out" | grep -q 'touch_session'; then
    echo "❌ FAIL: the revoke on the function the role owns did not work, so this step proves nothing:"
    echo "$out"
    exit 1
  fi
  nothing_changed
  "${psql_in[@]}" -c "alter function public.touch_session(uuid) owner to postgres; revoke create on schema public from _applier" >/dev/null

  # Two rights the earlier migrations and the harness defaults would hide: PUBLIC on one of the
  # ten (0007 took it away), and authenticated missing on another (the defaults gave it).
  # 0023 must take the first away and give the second, by its own statements.
  echo "→ with PUBLIC on one function and authenticated missing on another, run by the owner, 0023 must apply…"
  "${psql_in[@]}" -c "grant execute on function public.is_session_member(uuid, uuid) to public; revoke execute on function public.touch_session(uuid) from authenticated" >/dev/null
  "${psql_in[@]}" < "$HERE/../0023_signed_in_only_functions.sql"
  "${psql_in[@]}" <<'SQL'
do $$
begin
    assert (select count(*) from pg_proc p
            where p.pronamespace = 'public'::regnamespace
              and p.proname in ('delete_user', 'is_list_member', 'is_session_member',
                                'join_session_by_token', 'session_member_ascents',
                                'touch_session', 'session_invite_token',
                                'reorder_session_queue', 'list_my_live_sessions',
                                'set_session_lit_problem')
              and not exists (select 1 from aclexplode(p.proacl) a
                              where a.grantee = 0 or a.grantee = 'anon'::regrole)
              and exists (select 1 from aclexplode(p.proacl) a
                          where a.grantee = 'authenticated'::regrole
                            and a.privilege_type = 'EXECUTE')) = 10,
        'FAIL: 0023 applied but one of the ten is still open to PUBLIC or anon, or closed to authenticated';
    raise notice 'PASS: run by the owner the migration applies, takes PUBLIC and anon away and gives authenticated the right';
end $$;
SQL

  # The second half of the check: authenticated is missing and the role running the file
  # cannot give it. The ten are closed to PUBLIC and anon by now, so the first half passes.
  echo "→ authenticated missing on one function, run by a role that cannot grant: 0023 must stop at its check…"
  "${psql_in[@]}" -c "revoke execute on function public.touch_session(uuid) from authenticated; grant execute on function public.touch_session(uuid) to _applier" >/dev/null
  if out="$("${psql_as_applier[@]}" < "$HERE/../0023_signed_in_only_functions.sql" 2>&1)"; then
    echo "❌ FAIL: 0023 finished although a signed-in person may not run touch_session"
    exit 1
  fi
  if ! grep -q '0023 did not take hold: a signed-in person may not run: touch_session(uuid)' <<<"$out"; then
    echo "❌ FAIL: 0023 stopped, but not at the second half of its check:"
    echo "$out"
    exit 1
  fi
  echo "PASS: the migration stopped at the second half of its check"

  # The first half of the check, for PUBLIC: PUBLIC is back on one function and the role
  # running the file cannot take it away. authenticated is put right first, so the second
  # half has nothing to say.
  echo "→ PUBLIC on one function, run by a role that cannot revoke: 0023 must stop at its check…"
  "${psql_in[@]}" -c "grant execute on function public.touch_session(uuid) to authenticated; grant execute on function public.is_list_member(uuid, uuid) to public" >/dev/null
  if out="$("${psql_as_applier[@]}" < "$HERE/../0023_signed_in_only_functions.sql" 2>&1)"; then
    echo "❌ FAIL: 0023 finished although PUBLIC may run is_list_member"
    exit 1
  fi
  if ! grep -q '0023 did not take hold: still granted after the revoke: is_list_member(uuid,uuid) to PUBLIC\.' <<<"$out"; then
    echo "❌ FAIL: 0023 stopped, but not at the first half of its check, for PUBLIC alone:"
    echo "$out"
    exit 1
  fi
  echo "PASS: the migration stopped at the first half of its check, for PUBLIC"

  echo "✅ 0023 guard passed"
  echo
  cleanup
  trap - RETURN EXIT
}
run_0023_guard_case

# 0024: logbook import requests — the invite list, the switches, a person's import request with
# its sealed login, and the functions a signed-in person may call. The migration REVOKEs, so
# stub_default_privileges.sql comes FIRST and its tables stay out of the grant block (see that
# file, and the note in the grant block above). Needs ascents (0002), the catalog (0006),
# sessions (0007) and the realtime stub with 0012; stub_extensions.sql and stub_cron.sql stand in
# for what the hosted project has switched on. 0024 is in the chain TWICE: it says it is safe to
# run on top of itself. Between the two, 0024_logbook_import_jobs_between_runs.sql (not a
# migration) checks what the first application left and puts the database in use, so the second
# application runs on a switched-on import with a waiting request, and the assertions start by
# comparing. 0025 is NOT in this chain: nothing in 0024 may need it.
run_case "$HERE/0024_logbook_import_jobs_rls.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0006_catalog_problems.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql" \
  "$HERE/stub_extensions.sql" \
  "$HERE/stub_cron.sql" \
  "$HERE/../0024_logbook_import_jobs.sql" \
  "$HERE/0024_logbook_import_jobs_between_runs.sql" \
  "$HERE/../0024_logbook_import_jobs.sql"

# 0025: the part of the logbook import that writes climbs. Same chain, then 0024, 0025, 0024,
# 0025: 0025 needs 0024, and both say they are safe to run on top of themselves and each other.
# Between the two rounds, 0025_logbook_import_save_between_runs.sql (not a migration) saves one
# import and keeps a picture of it and of the config row's id secret, so that the second round
# runs on a database in use, and the assertions start by comparing.
run_case "$HERE/0025_logbook_import_save_rls.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0006_catalog_problems.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql" \
  "$HERE/stub_extensions.sql" \
  "$HERE/stub_cron.sql" \
  "$HERE/../0024_logbook_import_jobs.sql" \
  "$HERE/../0025_logbook_import_save.sql" \
  "$HERE/0025_logbook_import_save_between_runs.sql" \
  "$HERE/../0024_logbook_import_jobs.sql" \
  "$HERE/../0025_logbook_import_save.sql"

# 0024 and 0025 on a database with no pg_cron: the chain of the case above WITHOUT stub_cron.sql.
# pg_cron is switched on by hand in the dashboard, so both files must apply (and apply again)
# where that has not been done, and schedule nothing there.
run_case "$HERE/0025_logbook_import_without_cron.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0006_catalog_problems.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql" \
  "$HERE/stub_extensions.sql" \
  "$HERE/../0024_logbook_import_jobs.sql" \
  "$HERE/../0025_logbook_import_save.sql" \
  "$HERE/../0024_logbook_import_jobs.sql" \
  "$HERE/../0025_logbook_import_save.sql"

# 0012's whole suite again, on what 0024 and 0025 leave: the two files add a column to ascents
# and work on the tables the session nudge reads, so the nudge and its receive policy must
# behave as they did. The 0012 chain, with the catalog (0006) and stub_extensions.sql, which the
# two files need, and then both of them.
run_case --label "0012_session_realtime_rls_after_logbook_import_save" "$HERE/0012_session_realtime_rls.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0006_catalog_problems.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql" \
  "$HERE/stub_extensions.sql" \
  "$HERE/../0024_logbook_import_jobs.sql" \
  "$HERE/../0025_logbook_import_save.sql"

# 0024 on a database that has logbook_import_waiting already, in the shape an earlier version of
# 0024 gave it (the fingerprint NOT NULL, and no check). `create table if not exists` keeps such
# a table, so 0024 has to bring it to today's shape itself. The chain of the 0024 case, with
# 0024_logbook_import_waiting_older_shape_before.sql (not a migration) making the older table
# first, then 0024 and 0025 once. The assertions save a climb that waits under its catalog id
# alone, which the older table refused.
run_case "$HERE/0024_logbook_import_waiting_older_shape.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0006_catalog_problems.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql" \
  "$HERE/stub_extensions.sql" \
  "$HERE/stub_cron.sql" \
  "$HERE/0024_logbook_import_waiting_older_shape_before.sql" \
  "$HERE/../0024_logbook_import_jobs.sql" \
  "$HERE/../0025_logbook_import_save.sql"

# 0025's guard. 0025 needs 0024: its pin trigger reads ascents.imported, and on a database
# without that column every logbook write would fail from the moment the trigger is there. So
# the file runs a guard straight after the extension. Here 0024 has NOT been applied, and 0025
# is EXPECTED TO FAIL, at its guard and nowhere else, leaving a logbook that writes as before.
run_0025_guard_case() {
  selected "0025_logbook_import_guard" || return 0
  local container="mb-rls-test-$$-0025_logbook_import_guard"

  cleanup() { docker rm -f -v "$container" >/dev/null 2>&1 || true; }
  trap cleanup RETURN
  trap "docker rm -f -v '$container' >/dev/null 2>&1 || true" EXIT

  echo "── case: 0025 guard (0024 has not been applied)"
  echo "→ starting throwaway postgres ($IMAGE)…"
  docker run -d --name "$container" -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=app "$IMAGE" >/dev/null
  for _ in $(seq 1 60); do
    if docker exec "$container" psql -U postgres -d app -tAc 'select 1' >/dev/null 2>&1; then
      break
    fi
    sleep 0.5
  done

  local psql_in=(docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres -d app)

  echo "→ loading the stubs and everything 0024 needs, but not 0024…"
  "${psql_in[@]}" < "$HERE/stub_supabase.sql"
  "${psql_in[@]}" < "$HERE/stub_default_privileges.sql"
  "${psql_in[@]}" < "$HERE/../0002_logbook_sync.sql"
  "${psql_in[@]}" < "$HERE/../0006_catalog_problems.sql"
  "${psql_in[@]}" < "$HERE/../0007_collaboration_sessions.sql"
  "${psql_in[@]}" < "$HERE/stub_realtime.sql"
  "${psql_in[@]}" < "$HERE/../0012_session_realtime.sql"
  "${psql_in[@]}" < "$HERE/stub_extensions.sql"

  echo "→ applying 0025_logbook_import_save.sql, which must stop at its guard…"
  local out
  if out="$("${psql_in[@]}" < "$HERE/../0025_logbook_import_save.sql" 2>&1)"; then
    echo "❌ FAIL: 0025_logbook_import_save.sql applied on a database without 0024"
    exit 1
  fi
  if ! grep -q 'apply 0024_logbook_import_jobs.sql first' <<<"$out"; then
    echo "❌ FAIL: 0025_logbook_import_save.sql stopped, but not at its guard:"
    echo "$out"
    exit 1
  fi

  echo "→ checking that nothing was made and a logbook still writes…"
  "${psql_in[@]}" <<'SQL'
grant select, insert, update, delete on public.ascents to authenticated;
do $$
declare
    v_p uuid := gen_random_uuid();
begin
    assert (select array_agg(t.tgname::text order by t.tgname) from pg_trigger t
            where t.tgrelid = 'public.ascents'::regclass and not t.tgisinternal)
           = array['ascents_emit_activity', 'ascents_set_updated_at'],
        'FAIL: the stopped migration left a trigger on ascents';
    assert not exists (select 1 from pg_proc
                       where pronamespace = 'public'::regnamespace
                         and proname in ('ascents_pin_imported', 'logbook_import_quiet_nudges', 'catalog_hold_key')),
        'FAIL: the stopped migration left a function behind';
    assert (select prosrc !~ 'logbook_import' from pg_proc
            where oid = 'public.ascents_emit_activity()'::regprocedure),
        'FAIL: the stopped migration replaced 0012''s function';
    assert to_regclass('public.catalog_problems_hold_key_idx') is null
       and to_regclass('public.logbook_import_most_waited') is null,
        'FAIL: the stopped migration left its index or its view behind';

    insert into auth.users (id) values (v_p);
    perform set_config('test.uid', v_p::text, true);
    set local role authenticated;
    insert into public.ascents (id, user_id, date, source_catalog_id) values (gen_random_uuid(), v_p, now(), 'guard');
    update public.ascents set stars = 4 where user_id = v_p;
    reset role;
    assert (select count(*) from public.ascents where user_id = v_p and stars = 4) = 1,
        'FAIL: after the stopped migration a person''s logbook write was not stored';
    raise notice 'PASS: without 0024 the migration stops at its guard, makes nothing that touches a logbook or the catalog, and a logbook writes as before';
end $$;
SQL

  echo "✅ 0025 guard passed"
  echo
  cleanup
  trap - RETURN EXIT
}
run_0025_guard_case

# 0028: the logbook import open to every signed-in account — the switch (created off), who is let
# in, the limit for all people together, the two failures that are one person's own matter, and
# the one question a signed-out caller may ask. 0025's chain, then 0028 twice: it says it is safe
# to run on top of itself.
run_case "$HERE/0028_logbook_import_open_rls.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0006_catalog_problems.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql" \
  "$HERE/stub_extensions.sql" \
  "$HERE/stub_cron.sql" \
  "$HERE/../0024_logbook_import_jobs.sql" \
  "$HERE/../0025_logbook_import_save.sql" \
  "$HERE/../0028_logbook_import_open.sql" \
  "$HERE/../0028_logbook_import_open.sql"

# 0024's and 0025's whole suites again, on what 0028 leaves with its switch off: 0028 replaces
# eight of 0024's functions, and everything they did for invited accounts must hold as before.
# The chains are those of the two cases above, with 0028 at the end.
run_case --label "0024_logbook_import_jobs_rls_after_0028" "$HERE/0024_logbook_import_jobs_rls.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0006_catalog_problems.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql" \
  "$HERE/stub_extensions.sql" \
  "$HERE/stub_cron.sql" \
  "$HERE/../0024_logbook_import_jobs.sql" \
  "$HERE/0024_logbook_import_jobs_between_runs.sql" \
  "$HERE/../0024_logbook_import_jobs.sql" \
  "$HERE/../0025_logbook_import_save.sql" \
  "$HERE/../0028_logbook_import_open.sql"
run_case --label "0025_logbook_import_save_rls_after_0028" "$HERE/0025_logbook_import_save_rls.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0006_catalog_problems.sql" \
  "$HERE/../0007_collaboration_sessions.sql" \
  "$HERE/stub_realtime.sql" \
  "$HERE/../0012_session_realtime.sql" \
  "$HERE/stub_extensions.sql" \
  "$HERE/stub_cron.sql" \
  "$HERE/../0024_logbook_import_jobs.sql" \
  "$HERE/../0025_logbook_import_save.sql" \
  "$HERE/0025_logbook_import_save_between_runs.sql" \
  "$HERE/../0024_logbook_import_jobs.sql" \
  "$HERE/../0025_logbook_import_save.sql" \
  "$HERE/../0028_logbook_import_open.sql"

echo "✅ ALL RLS CASES PASSED"
