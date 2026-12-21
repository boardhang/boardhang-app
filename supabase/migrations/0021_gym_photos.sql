-- 0021_gym_photos.sql
-- Gym photos move out of the content site's code and into the database: the list of photos is
-- a table tied to each gym, and the files live in a public Storage bucket
-- (docs/plans/2026-12-21-001-feat-gym-photos-in-database-plan.md, U1; docs/gym-directory.md).
-- Plan references below (R, KTD) are that plan's.
--
-- One table, one trigger function and one bucket:
--   • gym_photos                  — one row per photo of a gym: which gym, where the file is in
--                                   the bucket, the words that describe it, an optional credit
--                                   and its place in the gym's order. A child table and not a
--                                   column on gyms (KTD1), so adding a photo never writes the
--                                   gym's own row.
--   • gym_photos_keep_identity()  — a photo's gym and path never change once it is stored.
--   • the `gym-photos` bucket     — public, JPEG only, 3 MB a file (KTD4).
--
-- WHO MAY DO WHAT (KTD2, R2): the owner, and nobody else.
--   • The table has row level security on and NO policy, and every privilege is revoked from
--     anon and authenticated: a client can neither read nor write it. The owner's scripts
--     (scripts/gym_admin.py) and the content site's server read and write it with the
--     service-role key. The app does not read photos.
--   • The bucket has NO storage.objects policy. Row level security on storage.objects is
--     default-deny, so no client can list, upload, replace or delete an object in it; only the
--     service role can. The bucket is public, which means one thing only: anyone who knows a
--     file's address can fetch it. That is what lets the site show the photos.
--
-- WHAT A ROW MUST LOOK LIKE (KTD3, R3):
--   • `path` is the object's name in the bucket, never a full address:
--     `{gym id}/{16 lower-case hex characters}.jpg`, for example
--     `gym-0089/0123456789abcdef.jpg`. The folder must be the row's own gym. The 16 characters
--     are the start of the file's SHA-256, written by the owner's script, so a stored name
--     never comes to hold different content, and the site builds the address from the path.
--     Nothing off the bucket can be stored here.
--   • `path` is unique: the same photo is listed once per gym. The same file at two gyms is
--     two paths, and two objects.
--   • `alt` is the photo's description, named as the site's code names it. It is never blank.
--     `credit` is null (our own photo) or not blank. "Blank" is 0020's: the characters
--     Python's str.isspace() knows, so the table and scripts/gym_photo_lib.py agree.
--   • `position` orders a gym's photos, lowest first, ties by id. Any integer: a photo put
--     before the first one gets a lower number, which may be negative.
--   • `gym_id` has no ON DELETE action. A gym is never deleted (0020), and a closed gym keeps
--     its photos: the site shows none for it.
--
-- Editing by hand: a description, credit or position is corrected in the Supabase table
-- editor, as a gym's name is. A photo is added and removed with the owner's script, which
-- keeps the row and the file in step. The trigger refuses a changed gym or path for everyone,
-- the service role and the table owner included.
--
-- Applying it: the opening guard stops, before anything is created, unless the gyms table has
-- what 0020 added. Safe to run twice: the table and index are created if they do not exist,
-- the function is replaced, the trigger is dropped and created again, and the bucket's
-- settings are written over. A bucket made by hand beforehand ends public with its limits.
--
-- Statement order: the guard → the table and its index → the trigger function and trigger →
-- row level security and privileges → the bucket → the schema reload notice.

-- ─────────────────────────────────────────────────────────────────────────────
-- The guard. The path check below leans on the shape 0020 gives a gym id (gyms_id_valid), and
-- "a photo's gym is never deleted" on 0020's refusal of every delete (gyms_refuse_delete).
do $$
declare
    v_gyms regclass := to_regclass('public.gyms');
begin
    if v_gyms is null
       or not exists (
            select 1 from pg_catalog.pg_constraint c
            where c.conrelid = v_gyms and c.conname = 'gyms_id_valid' and c.contype = 'c')
       or not exists (
            select 1 from pg_catalog.pg_trigger t
            where t.tgrelid = v_gyms and t.tgname = 'gyms_refuse_delete'
              and not t.tgisinternal and t.tgenabled <> 'D')
    then
        raise exception 'public.gyms is not in the shape 0020_gyms_identity.sql leaves: apply 0019 and 0020 first'
            using errcode = 'object_not_in_prerequisite_state',
                  hint = 'Nothing was changed. 0021 needs the gyms_id_valid check and the gyms_refuse_delete trigger, switched on.';
    end if;
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- gym_photos. Every column but `credit` is NOT NULL, since a check passes on a null.
--
-- The space class in the two "not blank" checks is 0020's v_space, character for character.
-- The path check compares the folder with `left()` and matches only the file name against a
-- pattern, so no part of a row's own text is ever used as a pattern. `~` is case-sensitive,
-- and `$` matches at the very end only, so a trailing line break fails.
create table if not exists public.gym_photos (
    id         bigint      generated always as identity,
    gym_id     text        not null,
    path       text        not null,
    alt        text        not null,
    credit     text,
    position   integer     not null,
    created_at timestamptz not null default now(),

    constraint gym_photos_pkey primary key (id),
    constraint gym_photos_gym_id_fkey foreign key (gym_id) references public.gyms (id),
    constraint gym_photos_path_key unique (path),
    constraint gym_photos_path_valid
        check (left(path, length(gym_id) + 1) = gym_id || '/'
               and substr(path, length(gym_id) + 2) ~ '^[0-9a-f]{16}\.jpg$'),
    constraint gym_photos_alt_valid
        check (alt ~ '[^\u0009-\u000d\u001c-\u0020\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]'),
    constraint gym_photos_credit_valid
        check (credit is null
               or credit ~ '[^\u0009-\u000d\u001c-\u0020\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]')
);

comment on table public.gym_photos is
    'Photos of a gym, shown on its page of the content site. path is the object''s name in the public gym-photos bucket ({gym id}/{16 hex}.jpg); gym_id and path never change. Added and removed with scripts/gym_admin.py, which keeps the row and the file in step; alt, credit and position may be edited here. No client access: the site reads with the service-role key.';

-- A gym's photos in the order they are shown.
create index if not exists gym_photos_gym_position_idx
    on public.gym_photos (gym_id, position, id);

-- ─────────────────────────────────────────────────────────────────────────────
-- gym_photos_keep_identity: refuses an update that changes gym_id or path. The path is the
-- file's address, and the file's name is made from its content: a row pointed somewhere else
-- would show another file under this photo's description and credit, or leave a file nothing
-- lists. To move or replace a photo, remove it and add it again. Writing the SAME values back
-- is not a change. SECURITY INVOKER (the default) with an empty search_path, like every
-- function of the schema; it reads nothing.
create or replace function public.gym_photos_keep_identity()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_column text;
begin
    v_column := case
        when new.gym_id is distinct from old.gym_id then 'gym_id'
        when new.path is distinct from old.path     then 'path'
    end;
    if v_column is not null then
        raise exception 'gym photo %: % never changes once a photo is stored', old.path, v_column
            using errcode = 'restrict_violation',
                  hint = 'To move or replace a photo, remove it with scripts/gym_admin.py remove-photo and add it again.';
    end if;
    return new;
end;
$$;

drop trigger if exists gym_photos_keep_identity on public.gym_photos;
create trigger gym_photos_keep_identity
    before update on public.gym_photos
    for each row execute function public.gym_photos_keep_identity();

-- ─────────────────────────────────────────────────────────────────────────────
-- Row level security: on, with NO policy. Deny-all for clients even if a table privilege were
-- ever granted back by mistake. The service role bypasses it.
alter table public.gym_photos enable row level security;

-- Privileges: reset, then grant, stated in full instead of being left to the project's
-- defaults (0019's header). After this block a client role holds nothing on anything this
-- migration creates. The id sequence is reset too, although an identity column needs no
-- sequence privilege from the role that inserts. A trigger function runs as a trigger whatever
-- the grants say; it is reset anyway, like every function of the schema.
revoke all on table public.gym_photos from public, anon, authenticated;
revoke all on sequence public.gym_photos_id_seq from public, anon, authenticated;
revoke all on function public.gym_photos_keep_identity() from public, anon, authenticated;

-- The owner's scripts and the content site's server use the service-role key. Supabase's
-- defaults grant it every new table already; said here so it does not rest on them.
grant all on table public.gym_photos to service_role;
grant all on sequence public.gym_photos_id_seq to service_role;

-- ─────────────────────────────────────────────────────────────────────────────
-- The bucket (KTD4). Public, so a photo renders from
-- `/storage/v1/object/public/gym-photos/{path}` with no signed address. 3 MiB a file and
-- image/jpeg only: scripts/gym_photo_lib.py prepares every photo as a JPEG well under that,
-- and holds the same two limits (a script test pins them to this file). The type limit checks
-- what an upload SAYS it is, not its bytes; the script's own check is what reads the bytes.
--
-- `do update`, unlike 0008 and 0009: a bucket that already exists, made by hand in the
-- dashboard as private or without limits, must not stay that way.
--
-- No storage.objects policy is created for this bucket, on purpose (see the header).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('gym-photos', 'gym-photos', true, 3145728, array['image/jpeg'])
on conflict (id) do update
    set public             = excluded.public,
        file_size_limit    = excluded.file_size_limit,
        allowed_mime_types = excluded.allowed_mime_types;

-- ─────────────────────────────────────────────────────────────────────────────
-- The site reads photos embedded in its gyms request (`gyms?select=…,gym_photos(…)`), which
-- PostgREST can only answer once it has seen the new table and its reference to gyms. Supabase
-- reloads on a schema change by itself; this asks for it outright, so it does not rest on that.
notify pgrst, 'reload schema';
