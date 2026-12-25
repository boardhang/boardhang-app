-- Assertions for 0026_delete_user_without_storage_sql.sql. Run after stub_supabase.sql +
-- stub_default_privileges.sql + 0008 + 0009 + 0026 + 0026 (see run_rls_test.sh; 0026 is applied
-- twice, to show a second run changes nothing).
--
--   (0) The harness refuses SQL deletes on storage.objects, as the hosted project does.
--   (1) A person with no files can delete their account; profile and upload records go with it.
--   (2) A person with a file in either bucket is refused, and nothing of theirs is gone.
--   (3) Once the files are removed as the Storage API removes them, the same call works.
--   (4) Nobody else's account or file is touched, and another person's file does not block.
--   (5) A caller who is not signed in may not run it; with no user id it deletes nobody.
\set ON_ERROR_STOP on
\set A '11111111-1111-1111-1111-111111111111'
\set B '22222222-2222-2222-2222-222222222222'
\set C '33333333-3333-3333-3333-333333333333'
\set A_OBJ '11111111-1111-1111-1111-111111111111/aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa.webp'
\set B_OBJ '22222222-2222-2222-2222-222222222222/bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb.webp'

insert into auth.users (id) values (:'A'), (:'B'), (:'C');
insert into storage.objects (bucket_id, name, owner) values
    ('avatars', :'A_OBJ', :'A'),
    ('logbook-imports', :'A' || '/a.csv', :'A'),
    ('avatars', :'B_OBJ', :'B'),
    ('logbook-imports', :'B' || '/b.csv', :'B');
insert into public.profiles (id, display_name, avatar_url) values
    (:'A', 'Ada', :'A_OBJ'), (:'B', 'Bea', :'B_OBJ'), (:'C', 'Cat', null);
insert into public.logbook_imports (user_id, storage_path, original_filename, size) values
    (:'B', :'B' || '/b.csv', 'b.csv', 1), (:'C', :'C' || '/gone.csv', 'gone.csv', 1);

-- (0)
do $$
begin
    begin
        delete from storage.objects where false;
    exception when insufficient_privilege then
        raise notice 'PASS: (0) SQL may not delete from storage.objects, even when no row matches';
        return;
    end;
    raise exception 'FAIL: (0) the harness lets SQL delete from storage.objects';
end $$;

-- (1) C has no files. Others have, which must not matter.
set role authenticated;
select set_config('test.uid', :'C', false);
select public.delete_user();
reset role;
do $$
declare _c uuid := '33333333-3333-3333-3333-333333333333';
begin
    assert not exists (select 1 from auth.users where id = _c), 'FAIL: (1) C account not deleted';
    assert not exists (select 1 from public.profiles where id = _c), 'FAIL: (1) C profile left behind';
    assert not exists (select 1 from public.logbook_imports where user_id = _c),
        'FAIL: (1) C upload record left behind';
    assert (select count(*) from auth.users) = 2, 'FAIL: (1) another account was deleted';
    raise notice 'PASS: (1) an account with no files is deleted, with its profile and records';
end $$;

-- (2) + (3) B has a file in each bucket: refused with both, refused with either one, then deleted.
-- _refused runs as the signed-in person and expects the refusal.
create function public._refused(_what text) returns void language plpgsql as $$
begin
    begin
        perform public.delete_user();
    exception when object_not_in_prerequisite_state then
        assert exists (select 1 from public.profiles where id = auth.uid()),
            'FAIL: (2) refused, but the profile is gone: ' || _what;
        raise notice 'PASS: (2) refused with %', _what;
        return;
    end;
    raise exception 'FAIL: (2) the account was deleted with %', _what;
end $$;
grant execute on function public._refused(text) to authenticated;

set role authenticated;
select set_config('test.uid', :'B', false);
select public._refused('a file in both buckets');

-- As the Storage API does it: as the person, under the row policies, with its own setting on.
begin;
select set_config('storage.allow_delete_query', 'true', true);
delete from storage.objects where bucket_id = 'logbook-imports';
commit;
select public._refused('an avatar left');

reset role;
begin;
select set_config('storage.allow_delete_query', 'true', true);
delete from storage.objects where name = :'B_OBJ';
commit;
insert into storage.objects (bucket_id, name, owner) values ('logbook-imports', :'B' || '/b.csv', :'B');
set role authenticated;
select public._refused('an uploaded logbook left');

begin;
select set_config('storage.allow_delete_query', 'true', true);
delete from storage.objects where bucket_id in ('avatars', 'logbook-imports');
commit;
select public.delete_user();
reset role;
do $$
declare _b uuid := '22222222-2222-2222-2222-222222222222';
begin
    assert not exists (select 1 from auth.users where id = _b), 'FAIL: (3) B account not deleted';
    assert not exists (select 1 from public.profiles where id = _b), 'FAIL: (3) B profile left behind';
    assert not exists (select 1 from public.logbook_imports where user_id = _b),
        'FAIL: (3) B upload record left behind';
    raise notice 'PASS: (3) with the files gone the account is deleted';
    assert (select count(*) from auth.users) = 1 and (select count(*) from public.profiles) = 1,
        'FAIL: (4) A account or profile touched';
    assert (select count(*) from storage.objects) = 2, 'FAIL: (4) A files touched';
    raise notice 'PASS: (4) A keeps account, profile and both files';
end $$;

-- (5)
do $$
begin
    assert not has_function_privilege('anon', 'public.delete_user()', 'execute'),
        'FAIL: (5) anon may run delete_user()';
    assert not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                       where p.oid = 'public.delete_user()'::regprocedure and a.grantee = 0),
        'FAIL: (5) PUBLIC may run delete_user()';
    raise notice 'PASS: (5) a signed-out caller may not run delete_user()';
end $$;
set role authenticated;
select set_config('test.uid', '', false);
select public.delete_user();
reset role;
do $$
begin
    assert (select count(*) from auth.users) = 1, 'FAIL: (5) a call with no user id deleted an account';
    raise notice 'PASS: (5) a call with no user id deletes nobody';
end $$;

\echo 'ALL 0026 ASSERTIONS PASSED'
