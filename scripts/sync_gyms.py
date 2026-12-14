#!/usr/bin/env python3
"""
Copy gyms between gym-data/gyms.json and the Supabase table `public.gyms`.

    python3 scripts/sync_gyms.py push            # show what the file would add or change in the table
    python3 scripts/sync_gyms.py push --apply    # write it
    python3 scripts/sync_gyms.py pull            # show which states and setups the table would overwrite
    python3 scripts/sync_gyms.py pull --apply    # write them into gym-data/gyms.json

WHO OWNS WHAT
-------------
Each field has one master, so neither direction can undo the other:

    the file    id, slug, countrySlug, citySlug, name, country, city, lat, lng, address,
                website, led. Edited in git, pushed to the table.
    the table   state, layoutId, angle, holdSets (and the report time). Changed by climbers'
                reports and by the owner through scripts/gym_admin.py, pulled into the file.
                boardName is not stored there: the pull derives it from the layout id.

PUSH (file -> table)
--------------------
  * A gym the table does not have is inserted, with the state and setup the file gives it.
    That is the only time the file's state and setup reach the table.
  * A gym the table has gets only the file-owned fields that differ, each named in the
    update. State and setup are never sent for it, so a push cannot overwrite a climber's
    report. Rows that are the same are not written at all.
  * A gym whose state or setup differs between the file and the table is listed as
    "not pushed, use gym_admin.py". After climbers have reported, that list is simply what a
    pull would bring in; to change a state or a setup yourself, use gym_admin.py, then pull.
  * A gym in the table that the file no longer has is listed and left alone. Nothing is ever
    deleted.

PULL (table -> file)
--------------------
  * Reads every row, closed gyms included, and writes state, layoutId, angle, holdSets and the
    derived boardName into the file. The file-owned fields are left as the file has them.
  * A gym in the table that the file does not have is an error: nothing is written.
  * A row the app could not show (an unknown layout id, an angle the board has no catalog
    for, a setup on an unconfirmed gym) stops the write and names the gym. A hold-set id the
    board does not have is dropped, as it is on display.
  * A gym in the file that the table does not have yet is left alone and listed (push first).
  * After --apply, run scripts/publish_gym_data.py and the tests, then commit.

Both commands are dry runs without --apply, page their reads past the 1,000-row clamp, and
need SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY, the dry run too: closed gyms are invisible to
any other key, and a pull that could not see them would get them wrong.
"""
import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import catalog_lib as rest  # noqa: E402
import gym_lib as lib  # noqa: E402

TABLE = "gyms"
BATCH = 500
SAMPLE = 10

# table column -> file key, for the fields the file owns (KTD1). `id` is the key of both.
FILE_OWNED = (("slug", "slug"), ("country_slug", "countrySlug"), ("city_slug", "citySlug"), ("name", "name"),
              ("country", "country"), ("city", "city"), ("lat", "lat"), ("lng", "lng"), ("address", "address"),
              ("website", "website"), ("led", "led"))
# table column -> file key, for the fields the table owns. boardName is derived (KTD9).
TABLE_OWNED = (("state", "state"), ("layout_id", "layoutId"), ("angle", "angle"), ("hold_sets", "holdSets"))
COLUMNS = ("id",) + tuple(c for c, _ in FILE_OWNED + TABLE_OWNED)

WHY_SERVICE_KEY = "closed gyms are visible only to the service-role key, so the dry run needs it too"


def row_from_gym(gym):
    """A file record as the `gyms` row a push inserts: every column the script ever sends."""
    row = {"id": gym["id"]}
    for column, key in FILE_OWNED + TABLE_OWNED:
        row[column] = gym[key]
    return row


def file_owned_changes(gym, row):
    """The file-owned columns whose value in the table differs from the file, as
    {column: the file's value}."""
    return {column: gym[key] for column, key in FILE_OWNED if row.get(column) != gym[key]}


def _is_int_list(value):
    return isinstance(value, list) and all(isinstance(i, int) and not isinstance(i, bool) for i in value)


def setup_from_row(row):
    """A table row's state and setup as the file holds them: (state, layoutId, angle, holdSets).
    Raises ValueError, saying what is wrong, for a row the app could not show."""
    state, layout_id, angle, hold_sets = (row.get(c) for c, _ in TABLE_OWNED)
    if state not in lib.STATES:
        raise ValueError(f"state {state!r} is not one of {', '.join(lib.STATES)}")
    if hold_sets is not None and not _is_int_list(hold_sets):
        raise ValueError(f"hold_sets {hold_sets!r} is not a list of integers")
    if state not in lib.BOARD_STATES:
        if any(v is not None for v in (layout_id, angle, hold_sets)):
            raise ValueError(f"{state} row still has a board (layout_id {layout_id!r}, angle {angle!r}, "
                             f"hold_sets {hold_sets!r})")
        return state, None, None, None
    board = lib.board_by_layout_id(layout_id)
    if board is None:
        raise ValueError(f"layout_id {layout_id!r} is not a board the app has "
                         f"(it has {', '.join(map(str, sorted(lib.BOARDS)))})")
    if not lib.is_valid_setup(layout_id, angle):
        raise ValueError(f"{board.name} has no catalog at angle {angle!r} in the app "
                         f"(it has {', '.join(map(str, board.angles))})")
    return state, layout_id, angle, lib.known_hold_sets(layout_id, hold_sets)


def setup_of_gym(gym):
    return tuple(gym[key] for _, key in TABLE_OWNED)


def comparable_setup(row):
    """A table row's state and setup for comparing with the file's. Never raises: a row the
    pull would refuse compares as it stands, and so shows as a difference."""
    try:
        return setup_from_row(row)
    except ValueError:
        return tuple(row.get(c) for c, _ in TABLE_OWNED)


def describe(setup):
    """A state and setup as a few words: `reported, MoonBoard 2024 at 40°, hold sets 5, 6`."""
    state, layout_id, angle, hold_sets = setup
    if layout_id is None and angle is None and hold_sets is None:
        return str(state)
    board = lib.board_name(layout_id) or f"layout {layout_id!r}"
    if hold_sets is None:
        sets = "hold sets not known"
    elif _is_int_list(hold_sets):
        sets = f"hold sets {', '.join(map(str, hold_sets))}" if hold_sets else "no hold sets"
    else:
        sets = f"hold sets {hold_sets!r}"
    return f"{state}, {board} at {angle}°, {sets}"


def label(record):
    return f"{record.get('id', '<no id>')} ({record.get('name', '<no name>')})"


def print_sample(lines, limit=None):
    for line in lines if limit is None else lines[:limit]:
        print(f"  {line}")
    if limit is not None and len(lines) > limit:
        print(f"  … and {len(lines) - limit} more")


def load_file(path):
    """The file's gyms, in id order. Exits when the file does not validate."""
    gyms = lib.load_gyms(path)
    errors = lib.validate(gyms)
    if errors:
        sys.exit(f"{path} is not valid; nothing read from or written to the table:\n  " + "\n  ".join(errors))
    return sorted(gyms, key=lib.id_number)


def read_table(base_url, key):
    rows = rest.table_rows(base_url, key, TABLE, columns=COLUMNS)
    return sorted(rows, key=lib.id_number)


# ── push ──────────────────────────────────────────────────────────────────────────────

def push(args):
    base_url, key = rest.read_service_credentials(WHY_SERVICE_KEY)
    gyms = load_file(args.file)
    rows = {r["id"]: r for r in read_table(base_url, key)}
    in_file = {g["id"] for g in gyms}

    inserts = [g for g in gyms if g["id"] not in rows]
    updates = []     # (gym, {column: new value}, table row)
    not_pushed = []  # (gym, the table's state and setup)
    for g in gyms:
        row = rows.get(g["id"])
        if row is None:
            continue
        changes = file_owned_changes(g, row)
        if changes:
            updates.append((g, changes, row))
        theirs = comparable_setup(row)
        if theirs != setup_of_gym(g):
            not_pushed.append((g, theirs))
    missing = [r for gym_id, r in rows.items() if gym_id not in in_file]

    print("DRY RUN: nothing will be written (pass --apply to write)." if not args.apply
          else "APPLY: writing to the gyms table.")
    print(f"{len(gyms)} gyms in the file, {len(rows)} in the table.")

    if inserts:
        print(f"\nInsert, with the file's state and setup ({len(inserts)}):")
        print_sample([f"insert  {label(g)}: {describe(setup_of_gym(g))}" for g in inserts])
    if updates:
        print(f"\nUpdate, only the fields named ({len(updates)}):")
        print_sample([f"update  {label(g)}: " + "; ".join(f"{c} {row.get(c)!r} -> {v!r}" for c, v in changes.items())
                      for g, changes, row in updates])
    if not_pushed:
        print(f"\nState or setup differs: not pushed, use gym_admin.py ({len(not_pushed)}):")
        print_sample([f"{label(g)}: the file says {describe(setup_of_gym(g))}; the table says {describe(theirs)}"
                      for g, theirs in not_pushed])
        print("  The table is the master of state and setup. `sync_gyms.py pull` copies the table's into the\n"
              "  file; to change one yourself, use gym_admin.py and then pull.")
    if missing:
        print(f"\nIn the table but not in the file: left alone, nothing is deleted ({len(missing)}):")
        print_sample([label(r) for r in missing])

    unchanged = len(gyms) - len(inserts) - len(updates)
    tail = (f"{len(not_pushed)} not pushed (state or setup differs), "
            f"{len(missing)} in the table but not in the file, {unchanged} unchanged")
    if not args.apply:
        print(f"\nDry run: {len(inserts)} to insert, {len(updates)} to update, {tail}.")
        return

    insert_rows = [row_from_gym(g) for g in inserts]
    for start in range(0, len(insert_rows), BATCH):
        rest.sb_insert(base_url, key, TABLE, insert_rows[start:start + BATCH])
    for g, changes, _ in updates:
        rest.sb_patch(base_url, key, TABLE, [("id", "eq", g["id"])], changes)
    print(f"\nDone: {len(inserts)} inserted, {len(updates)} updated, {tail}. Nothing was deleted.")
    print("If a run stops partway, run the same command again: rows already written now compare as the same.")


# ── pull ──────────────────────────────────────────────────────────────────────────────

def pull(args):
    base_url, key = rest.read_service_credentials(WHY_SERVICE_KEY)
    gyms = load_file(args.file)
    by_id = {g["id"]: g for g in gyms}
    rows = read_table(base_url, key)

    print("DRY RUN: nothing will be written (pass --apply to write)." if not args.apply
          else f"APPLY: writing {args.file}.")
    print(f"{len(rows)} gyms in the table, {len(gyms)} in the file.")

    errors, changed = [], []
    for row in rows:
        gym = by_id.get(row.get("id"))
        if gym is None:
            errors.append(f"{label(row)}: in the table but not in the file. Gyms are added in the file and "
                          f"pushed; find out where this one came from.")
            continue
        try:
            setup = setup_from_row(row)
        except ValueError as e:
            errors.append(f"{label(gym)}: {e}")
            continue
        before = setup_of_gym(gym)
        name = lib.board_name(setup[1])
        if setup != before or gym["boardName"] != name:
            changed.append(f"{label(gym)}: {describe(before)} -> {describe(setup)}")
        gym["state"], gym["layoutId"], gym["angle"], gym["holdSets"] = setup
        gym["boardName"] = name

    if errors:
        sys.exit("\nREFUSING: nothing written. The table holds rows the file cannot take:\n  "
                 + "\n  ".join(errors))

    seen = {r["id"] for r in rows}
    absent = [label(g) for g in gyms if g["id"] not in seen]
    if changed:
        print(f"\nState or setup the table {'overwrites' if args.apply else 'would overwrite'} "
              f"in the file ({len(changed)}):")
        print_sample(changed)
    if absent:
        print(f"\nIn the file but not in the table: left as the file has them, push first ({len(absent)}):")
        print_sample(absent, SAMPLE)

    try:
        text = lib.render_gyms(gyms)
    except lib.InvalidGyms as e:
        sys.exit(f"\nREFUSING: nothing written. {e}")
    tail = f"{len(absent)} in the file but not in the table"
    if not args.apply:
        print(f"\nDry run: {len(changed)} would change, {tail}.")
        return

    with open(args.file, encoding="utf-8") as f:
        current = f.read()
    if text == current:
        print(f"\nDone: 0 changed, {tail}. The file is already up to date; nothing written.")
        return
    lib.write_text_atomic(args.file, text)
    print(f"\nDone: {len(changed)} changed, {tail}. Wrote {args.file} in canonical form.")
    print("Next: python3 scripts/publish_gym_data.py, run the tests, commit.")


def main():
    ap = argparse.ArgumentParser(description="Copy gyms between gym-data/gyms.json and the Supabase gyms table.",
                                 epilog="See the top of this file for who owns which field.")
    sub = ap.add_subparsers(dest="command", required=True)
    for name, fn, text in (("push", push, "insert new gyms and update the file-owned fields in the table"),
                           ("pull", pull, "write the table's state and setup into the file")):
        p = sub.add_parser(name, help=text)
        p.add_argument("--apply", action="store_true", help="write (default: dry run)")
        p.add_argument("--file", default=lib.GYMS_PATH, help="the gym list (default: gym-data/gyms.json)")
        p.set_defaults(run=fn)
    args = ap.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
