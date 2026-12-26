---
title: Repeat counts and stars set daily by the import service - Plan
type: feat
date: 2026-12-26
execution: code
---

# Repeat counts and stars set daily by the import service - Plan

## Goal

`repeats` and `stars` in `catalog_problems` follow the official app every day, without an import by
hand. New problems and benchmark flags stay reviewed pull requests.

The owner's call (2026-12-26): counts and stars update automatically, on `main` and in production.

## Decisions

- **A function, not the service-role key.** The import service runs unattended, so it gets one call
  that can write two columns: `catalog_set_app_counts(p_layout_id, p_angle, p_rows)`.
- **Caller:** only the import service's account, through 0024's `logbook_import_assert_service`.
- **Reach:** live rows of the given board and angle. No insert, no delete, no un-delete.
- **Unchanged rows are not written,** so `updated_at` stands still and clients download only changes.
- **500 rows a call.** Every row of a call shares one `updated_at`, and the web client reads changes
  in pages of 1000.
- **A malformed list is refused whole.** Counts are whole numbers from 0, stars 0 to 5, no id twice.
- **Git stays canonical.** The check changes the snapshots on `main` first and sends the same numbers
  after. That side lives in the service's own repository, with the stop for a misread list.
- **Number 0029:** 0026 to 0028 are taken by open branches. This needs 0006 and 0024 only.

## Work, tests first

1. `supabase/migrations/tests/0029_catalog_app_counts_rls.sql`: who may call it, no direct table
   write, malformed lists, one changed and one unchanged row, a tombstone, another angle, an unknown
   id, a second call.
2. `supabase/migrations/0029_catalog_app_counts.sql`, applied twice in the test chain.
3. `docs/catalog-data-pipeline.md`.

## Rollout

Review, apply to dev by hand, merge, apply to production by hand, then install the service version
that calls it. Nothing calls it before that.

**Back-out:** `drop function public.catalog_set_app_counts(int, int, jsonb);`. The service then logs
that it is missing and leaves the database alone.
