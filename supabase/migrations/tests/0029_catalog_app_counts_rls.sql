-- Assertions for 0029_catalog_app_counts.sql. Who may call it, that it writes two columns of
-- live rows of one board and angle and nothing else, and what it refuses.
\set ON_ERROR_STOP on

insert into auth.users (id) values ('11111111-1111-1111-1111-111111111111'), ('22222222-2222-2222-2222-222222222222');
insert into public.logbook_import_config (id) values (true) on conflict do nothing;
update public.logbook_import_config set service_user_id = '11111111-1111-1111-1111-111111111111' where id;
insert into public.catalog_problems (source_catalog_id, layout_id, angle, name, grade, stars, repeats, is_benchmark, deleted) values
    ('a', 3, 40, 'A', '6A', 1, 10, true,  false), ('b', 3, 40, 'B', '6B', 2, 20, false, false),
    ('gone', 3, 40, 'G', '6B', 2, 20, false, true), ('other', 3, 25, 'O', '6B', 2, 20, false, false);
alter table public.catalog_problems disable trigger catalog_problems_set_updated_at;
update public.catalog_problems set updated_at = '2026-01-01';
alter table public.catalog_problems enable trigger catalog_problems_set_updated_at;
create table public.was as select * from public.catalog_problems;

-- (1) nobody but the service: not signed in, signed in as a person, and at the grant
do $$ begin
    if has_function_privilege('anon', 'public.catalog_set_app_counts(int, int, jsonb)', 'execute') then
        raise exception 'FAIL 1a: anon may execute it';
    end if;
end $$;
set role authenticated;
do $$ declare v_uid text; begin
    foreach v_uid in array array['', '22222222-2222-2222-2222-222222222222'] loop
        perform set_config('test.uid', v_uid, false);
        begin
            perform public.catalog_set_app_counts(3, 40, '[{"id":"a","repeats":99,"stars":5}]');
            raise exception 'FAIL 1b: % was let in', v_uid;
        exception when insufficient_privilege then null; end;
    end loop;
end $$;

-- (2) the service still has no way to the table itself
select set_config('test.uid', '11111111-1111-1111-1111-111111111111', false);
do $$ begin
    begin
        update public.catalog_problems set repeats = 99;
        if found then raise exception 'FAIL 2: the service wrote to the table'; end if;
    exception when insufficient_privilege then null; end;
end $$;

-- (3) what is not well formed is refused whole
do $$ declare v_bad text; begin
    foreach v_bad in array array[
        '{}', '"x"', '[1]', '[null]', '[{}]', '[{"id":"a"}]', '[{"id":1,"repeats":1,"stars":1}]',
        '[{"id":"a","repeats":-1,"stars":1}]', '[{"id":"a","repeats":1.5,"stars":1}]', '[{"id":"a","repeats":1,"stars":6}]',
        '[{"id":"a","repeats":"1","stars":1}]', '[{"id":"a","repeats":999999999,"stars":1}]', '[{"id":"a","repeats":null,"stars":1}]',
        '[{"id":"a","repeats":1,"stars":1},{"id":"a","repeats":2,"stars":1}]', '[{"id":"b","repeats":5,"stars":5},{"id":"a"}]'] loop
        begin
            perform public.catalog_set_app_counts(3, 40, v_bad::jsonb);
            raise exception 'FAIL 3: % was taken', v_bad;
        exception when invalid_parameter_value then null; end;
    end loop;
    begin
        perform public.catalog_set_app_counts(3, 40, null);
        raise exception 'FAIL 3b: null was taken';
    exception when invalid_parameter_value then null; end;
    begin
        perform public.catalog_set_app_counts(3, 40, (select jsonb_agg(jsonb_build_object('id', n::text, 'repeats', 1, 'stars', 1))
                                                      from generate_series(1, 501) n));
        raise exception 'FAIL 3c: 501 rows were taken';
    exception when invalid_parameter_value then null; end;
end $$;
reset role;
do $$ begin
    if exists (select * from public.catalog_problems except select * from public.was) then
        raise exception 'FAIL 3d: a refused call wrote something';
    end if;
end $$;

-- (4) one row changes, one is the same, and the tombstone, the other angle and an unknown id stay
set role authenticated;
do $$ declare v jsonb; begin
    v := public.catalog_set_app_counts(3, 40, '[{"id":"a","repeats":12,"stars":3},{"id":"b","repeats":20,"stars":2},
        {"id":"gone","repeats":1,"stars":1},{"id":"other","repeats":1,"stars":1},{"id":"new","repeats":1,"stars":1}]');
    if v <> '{"changed":1,"known":2}' then raise exception 'FAIL 4a: %', v; end if;
end $$;
reset role;
do $$ begin
    if (select (repeats, stars) from public.catalog_problems where source_catalog_id = 'a') is distinct from (12, 3) then
        raise exception 'FAIL 4b: the counts were not set';
    end if;
    if (select updated_at from public.catalog_problems where source_catalog_id = 'a') < now() - interval '1 hour' then
        raise exception 'FAIL 4c: the changed row is not stamped, no client would fetch it';
    end if;
    if exists (select source_catalog_id, layout_id, angle, name, grade, user_grade, setter, is_benchmark, method, holds, deleted
               from public.catalog_problems
               except select source_catalog_id, layout_id, angle, name, grade, user_grade, setter, is_benchmark, method, holds, deleted
               from public.was) then
        raise exception 'FAIL 4d: another column or a new row was written';
    end if;
    if (select count(*) from (select * from public.catalog_problems except select * from public.was) x) <> 1 then
        raise exception 'FAIL 4e: a row that did not change was written';
    end if;
end $$;

-- (5) again: nothing left to change. An empty list is fine.
set role authenticated;
do $$ begin
    if public.catalog_set_app_counts(3, 40, '[{"id":"a","repeats":12,"stars":3}]') <> '{"changed":0,"known":1}'
       or public.catalog_set_app_counts(3, 40, '[]') <> '{"changed":0,"known":0}' then
        raise exception 'FAIL 5';
    end if;
end $$;
reset role;
\echo 'PASS 0029_catalog_app_counts'
