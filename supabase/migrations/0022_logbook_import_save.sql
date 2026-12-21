-- 0022_logbook_import_save.sql
-- Logbook import, the second of two files: the part that writes climbs into a logbook.
-- 0021_logbook_import_jobs.sql is the first. It holds every table and column of the import;
-- this file needs it, and nothing in 0021 needs this file.
--
-- One object:
--   • the uuid-ossp extension, in the `extensions` schema. An imported climb gets a computed id
--     (a UUIDv5), so that importing the same logbook again adds only what is new.
--
-- What makes it safe: it creates no table, grants nothing and changes no row. A hosted Supabase
-- project already has uuid-ossp in `extensions`, and the statement below then does nothing.
--
-- Safe to run twice.

create extension if not exists "uuid-ossp" with schema extensions;

-- ─────────────────────────────────────────────────────────────────────────────
-- Manual step (no SQL equivalent): apply 0021_logbook_import_jobs.sql first, then this file
-- (SQL Editor → paste + Run, or `supabase db push`).
-- ─────────────────────────────────────────────────────────────────────────────
