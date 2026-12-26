-- 0029_catalog_app_counts.sql
--
-- Repeat counts and stars, set by the import service once a day from the official app.
--
-- public.catalog_set_app_counts(p_layout_id, p_angle, p_rows) is the one way a caller without
-- the service-role key can write to public.catalog_problems, and it is narrow on purpose:
--   * Only the account logbook_import_config.service_user_id names may call it
--     (logbook_import_assert_service, 0024). Every other caller gets 42501.
--   * It sets `repeats` and `stars` and no other column. It never inserts, never deletes, never
--     brings back a tombstoned row, and writes only rows of the board and angle it is given.
--   * A row whose two numbers are the same already is not written, so its updated_at stands
--     still and no client downloads it again (0006's trigger stamps every row that is written).
--   * One list that is not well formed is refused whole.
-- The benchmark trigger (0018) fires on is_benchmark alone and does not fire here.
--
-- p_rows: [{"id": text, "repeats": int, "stars": int}, …], 500 at most: every row of one call
-- gets one updated_at, and the web client pages through changes 1000 rows at a time. The iOS
-- client does not page: it can miss rows when more than 1000 have changed, and must be fixed
-- before it is used again.
-- Answer: {"changed": rows written, "known": ids that are live rows of this board and angle}.
--
-- Needs 0006 and 0024. Safe to run twice.
-- BACK-OUT: drop function public.catalog_set_app_counts(int, int, jsonb);
-- The daily check then logs that the function is missing and leaves the database alone.

create or replace function public.catalog_set_app_counts(p_layout_id int, p_angle int, p_rows jsonb)
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
as $$
declare
    v_known   int;
    v_changed int;
begin
    perform public.logbook_import_assert_service();

    if p_layout_id is null or p_angle is null or p_rows is null or jsonb_typeof(p_rows) <> 'array' then
        raise exception 'a board, an angle and a list of rows' using errcode = '22023';
    end if;
    if jsonb_array_length(p_rows) > 500 then
        raise exception 'more than 500 rows in one call' using errcode = '22023';
    end if;
    -- The CASE keeps the casts away from anything that is not a short whole number.
    if exists (
        select 1 from jsonb_array_elements(p_rows) as e(r)
        where (case
            when jsonb_typeof(e.r) = 'object'
                 and jsonb_typeof(e.r -> 'id') = 'string'
                 and jsonb_typeof(e.r -> 'repeats') = 'number' and (e.r ->> 'repeats') ~ '^[0-9]{1,8}$'
                 and jsonb_typeof(e.r -> 'stars') = 'number' and (e.r ->> 'stars') ~ '^[0-5]$'
            then true else false end) is not true
    ) then
        raise exception 'a row is not {id, repeats, stars}' using errcode = '22023';
    end if;
    if (select count(distinct e.r ->> 'id') <> count(*) from jsonb_array_elements(p_rows) as e(r)) then
        raise exception 'an id is in the list twice' using errcode = '22023';
    end if;

    select count(*) into v_known
    from jsonb_array_elements(p_rows) as e(r)
    join public.catalog_problems c on c.source_catalog_id = e.r ->> 'id'
    where c.layout_id = p_layout_id and c.angle = p_angle and not c.deleted;

    update public.catalog_problems c
    set repeats = (e.r ->> 'repeats')::int,
        stars   = (e.r ->> 'stars')::int
    from jsonb_array_elements(p_rows) as e(r)
    where c.source_catalog_id = e.r ->> 'id'
      and c.layout_id = p_layout_id and c.angle = p_angle and not c.deleted
      and (c.repeats, c.stars) is distinct from ((e.r ->> 'repeats')::int, (e.r ->> 'stars')::int);
    get diagnostics v_changed = row_count;

    return jsonb_build_object('changed', v_changed, 'known', v_known);
end;
$$;

revoke all on function public.catalog_set_app_counts(int, int, jsonb) from public, anon, authenticated;
grant execute on function public.catalog_set_app_counts(int, int, jsonb) to authenticated;

-- Manual step: apply to the dev project before the pull request is merged, and to production
-- with the next release or before the daily check is installed (SQL Editor, paste, Run).
