-- Loaded BEFORE 0024_logbook_import_jobs.sql in the case
-- 0024_logbook_import_waiting_older_shape (see run_rls_test.sh). Not an assertion file of its
-- own: it has no case and no label.
--
-- An earlier version of 0024 made logbook_import_waiting with a fingerprint that had to be
-- there (hold_key NOT NULL) and with no check. `create table if not exists` keeps a table of
-- that name as it finds it, so on a database that has the older table, 0024 has to bring it
-- to today's shape itself. This file makes such a database: the table as the earlier version
-- made it, column for column, with one climb waiting in it. The climb is made up.
\set ON_ERROR_STOP on

insert into auth.users (id) values ('0d000000-0000-4000-8000-000000000001');   -- a person

create table public.logbook_import_waiting (
    id                uuid        primary key,
    user_id           uuid        not null references auth.users (id) on delete cascade,
    source_catalog_id text,
    layout_id         int         not null,
    angle             int         not null,
    hold_key          text        not null,
    problem_name      text        not null default '',
    foot_rule         text,
    day_start         timestamptz,
    climb             jsonb       not null,
    created_at        timestamptz not null default now()
);

insert into public.logbook_import_waiting (id, user_id, layout_id, angle, hold_key, problem_name, climb, created_at)
values ('0d000000-0000-4000-8000-0000000000e1', '0d000000-0000-4000-8000-000000000001', 5, 25,
        repeat('1', 64), 'Waited before',
        '{"kind": "send", "date": "2026-10-10T15:00:00+00:00", "tries": 1, "stars": 3, "voted_grade": "", "comment": ""}',
        '2026-10-10 18:00:00+00');
