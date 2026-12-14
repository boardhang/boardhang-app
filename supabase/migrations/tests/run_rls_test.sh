#!/usr/bin/env bash
# Exercise migration RLS on a throwaway Postgres (docker) — no local Supabase stack
# needed. For each test case: stub the Supabase auth+storage+profiles schema
# (stub_supabase.sql), apply the migration chain in order, grant public-table access to
# anon/authenticated exactly as Supabase's defaults do (RLS then gates rows), and run the
# case's cross-user assertions on its own fresh database (so cases can't collide on the
# fixed user UUIDs they seed).
#
# One exception to "grant after the migrations": a case whose migration REVOKEs privileges
# (0019) gets Supabase's defaults BEFORE the migration instead, from stub_default_privileges.sql
# at the head of its chain, and its tables are left out of the grant block. See that file.
#
# Usage:  supabase/migrations/tests/run_rls_test.sh
# Exit 0 = every case passed.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
IMAGE="postgres:16-alpine"

# run_case <assertion-file> <migration.sql> [<migration.sql> …]
# Applies the listed migrations (in order) on a fresh container, then runs the assertions.
run_case() {
  local assertions="$1"; shift
  local migrations=("$@")
  local container="mb-rls-test-$$-$(basename "$assertions" .sql)"

  # -v: the image declares its data directory as a volume, so every container gets an anonymous
  # one (about 50 MB). Without -v it outlives the container, and the runs add up on the disk.
  cleanup() { docker rm -f -v "$container" >/dev/null 2>&1 || true; }
  trap cleanup RETURN

  echo "── case: $(basename "$assertions")"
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
end $$;
SQL

  echo "→ running RLS assertions…"
  "${psql_in[@]}" < "$assertions"

  echo "✅ $(basename "$assertions") passed"
  echo
  cleanup
  trap - RETURN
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
# no client privilege on the two logs or the settings row, and the two SECURITY DEFINER functions
# a signed-out caller may execute (report_gym_setup, flag_gym_setup) with their limits. Needs 0002
# for set_updated_at. stub_default_privileges.sql comes FIRST so the four tables are created with
# Supabase's default grants and the migration's REVOKEs are what is tested (see that file, and
# the note in the grant block above: those tables are not granted after the migration).
run_case "$HERE/0019_gyms_rls.sql" \
  "$HERE/stub_default_privileges.sql" \
  "$HERE/../0002_logbook_sync.sql" \
  "$HERE/../0019_gyms.sql"

echo "✅ ALL RLS CASES PASSED"
