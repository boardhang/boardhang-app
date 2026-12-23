-- The `extensions` schema with uuid-ossp in it, so a migration that says
-- `create extension if not exists "uuid-ossp" with schema extensions` and then calls
-- extensions.uuid_generate_v5() can be exercised on a throwaway vanilla Postgres (no local
-- Supabase stack — see stub_supabase.sql).
--
-- A hosted Supabase project ships this schema, keeps its extensions in it (0001 installs citext
-- there) and lets every client role use it. The throwaway Postgres has no such schema, and
-- `create extension ... with schema extensions` fails without one. uuid-ossp itself is part of
-- Postgres' contrib, which the image carries (dblink, which the race tests use, comes from the
-- same place).
--
-- Load it before the first migration in a chain that needs the schema.

create schema if not exists extensions;
grant usage on schema extensions to anon, authenticated;

create extension if not exists "uuid-ossp" with schema extensions;
