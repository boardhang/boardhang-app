-- Supabase's default privileges, for a case that tests a migration's own GRANTs and REVOKEs.
--
-- A hosted Supabase project is set up so that every table, sequence and function `postgres`
-- creates in `public` is granted in full to `anon`, `authenticated` and `service_role` at the
-- moment it is created (`alter default privileges ... grant all ...`). run_rls_test.sh stands in
-- for that with a block of GRANTs issued AFTER the migrations. That is right for a migration
-- that leaves the defaults alone and lets RLS gate rows. It cannot test a migration that
-- REVOKEs: a grant issued after the migration undoes the revoke, and leaving the grant out
-- leaves the table with no privileges whether or not the revoke was written.
--
-- So a case whose migration revokes loads this file FIRST in its chain, the way the realtime
-- cases load stub_realtime.sql, and the runner's grant block does not name that migration's
-- tables. The tables are then created with the default grants, as on the hosted project, and
-- the migration's own REVOKEs are what take them away.
--
-- Two deliberate choices, so that every privilege statement in the migration under test is
-- load-bearing here:
--   * `anon` and `authenticated` get the defaults on tables, sequences and functions. Drop a
--     REVOKE from the migration and an assertion fails.
--   * `service_role` (Supabase's bypass-RLS role for trusted server-side scripts) is created
--     but gets NO defaults. Drop the migration's GRANT to it and an assertion fails.
-- A migration that passes is thereby shown not to lean on the hosted project's defaults in
-- either direction. The assertion file should begin by proving these defaults are in force
-- (0019_gyms_rls.sql creates a probe table and checks its grants), so that a chain which
-- forgets this file fails instead of passing for the wrong reason.

do $$ begin
  if not exists (select from pg_roles where rolname = 'service_role') then
    create role service_role nologin bypassrls;
  end if;
end $$;
grant usage on schema public to service_role;

-- No `for role`: these apply to objects created by the role running this file, which is the
-- role that applies the migrations (`postgres` here, and `postgres` on the hosted project).
alter default privileges in schema public grant all on tables    to anon, authenticated;
alter default privileges in schema public grant all on sequences to anon, authenticated;
alter default privileges in schema public grant all on functions to anon, authenticated;
