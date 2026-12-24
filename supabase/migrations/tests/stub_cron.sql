-- Minimal pg_cron stub, so a migration that schedules a job can be exercised on a throwaway
-- vanilla Postgres (no local Supabase stack — see stub_supabase.sql).
--
-- pg_cron is a PROJECT PREREQUISITE, switched on once in the Supabase dashboard and never
-- created by a migration (as pg_net is for 0011). A migration that schedules a job therefore
-- does it inside a guard that does nothing when the `cron` schema is absent. A chain that loads
-- this file exercises the scheduling; a chain that leaves it out exercises the guard.
--
-- Reproduces just what such a migration touches:
--   • cron.job — one row per scheduled job. A job's name is unique.
--   • cron.schedule(job_name, schedule, command) — adds the job, or, when a job of that name
--     exists, replaces its schedule and command. Returns the job's id. Scheduling the same name
--     twice leaves ONE job, which is what makes a migration that schedules safe to run twice.
--   • cron.unschedule(job_name) — removes the job and returns true. Raises when no job has
--     that name, as pg_cron does, so a migration must not unschedule blindly.
-- Every call is also recorded in cron._test_calls, so an assertion can tell what a migration
-- asked for from what is left.
--
-- Nothing here ever RUNS a job: a test calls the scheduled function itself. And, as on the
-- hosted project, no client role is given anything in this schema.

create schema if not exists cron;

create table if not exists cron.job (
    jobid    bigint  generated always as identity primary key,
    jobname  text    unique,
    schedule text    not null,
    command  text    not null,
    active   boolean not null default true
);

create table if not exists cron._test_calls (
    id        bigint      generated always as identity primary key,
    fn        text        not null,   -- 'schedule' or 'unschedule'
    job_name  text,
    schedule  text,
    command   text,
    called_at timestamptz not null default now()
);

create or replace function cron.schedule(job_name text, schedule text, command text)
    returns bigint
    language plpgsql
as $$
declare
    v_id bigint;
begin
    insert into cron._test_calls (fn, job_name, schedule, command)
    values ('schedule', job_name, schedule, command);

    insert into cron.job as j (jobname, schedule, command)
    values (job_name, schedule, command)
    on conflict (jobname) do update
        set schedule = excluded.schedule, command = excluded.command
    returning j.jobid into v_id;
    return v_id;
end $$;

create or replace function cron.unschedule(job_name text)
    returns boolean
    language plpgsql
as $$
begin
    insert into cron._test_calls (fn, job_name) values ('unschedule', job_name);

    delete from cron.job j where j.jobname = job_name;
    if not found then
        raise exception 'could not find valid entry for job ''%''', job_name;
    end if;
    return true;
end $$;
