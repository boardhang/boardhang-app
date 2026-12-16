#!/usr/bin/env python3
"""
Confirm many gyms at once from a filled-in sheet (docs/gym-directory.md).

    python3 scripts/confirm_gyms.py SHEET.csv            # show what would change
    python3 scripts/confirm_gyms.py SHEET.csv --apply    # write the Supabase `gyms` table

The table is the master of a gym's state and boards (scripts/sync_gyms.py says who owns what),
so this writes there and never to gym-data/gyms.json. Each row marked yes is what
`gym_admin.py add-board` does for one board of one gym. After --apply,
`scripts/sync_gyms.py pull --apply` copies the result into the file and
scripts/publish_gym_data.py carries it to the site.

THE SHEET
---------
A CSV with a header row. Only these columns are read, by the first words of their header:

    id          the gym's id, gym-0001
    CONFIRM?    yes to confirm this row; anything else leaves the gym alone
    board       2016, Masters 2017, Masters 2019, 2024, Mini 2020 or Mini 2025
    angle       25 or 40 (a Mini has 40 only)

A confirmed row needs both a board and an angle the app has a catalog for. A gym with several
boards has one row for each: the same id, another board or another angle. One bad row stops
the whole load before anything is written.

WHAT A YES ROW DOES
-------------------
    the gym lists no board              the gym is confirmed with the sheet's board and angle,
                                        hold sets not known
    the gym lists that board and angle  that board is confirmed, with the hold sets it has;
                                        untouched when it already is
    the gym lists other boards          the sheet's board is added, confirmed. The others stay
                                        as they are, and the line names them: take a wrong one
                                        off with gym_admin.py remove-board
    the gym is closed                   a bad row: the load stops. Reopen it (gym_admin.py
                                        reopen) or clear the yes.
    a second row for that gym with the  a bad row: the load stops. Keep one row for a board.
    same board and angle

A gym is written once, with every board its rows add. Each write holds only if the gym is
still as it was read, so a report that lands while this runs is not overwritten: that gym is
named, the others are written, and you run it again.

Needs SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY, the dry run too: closed gyms are invisible
to any other key.
"""
import argparse
import csv
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import catalog_lib as rest  # noqa: E402
import gym_admin as admin  # noqa: E402
import gym_cli as cli  # noqa: E402
import gym_lib as lib  # noqa: E402


def read_sheet(path):
    """Rows as dicts keyed by the first word(s) of each header, lower case ("id",
    "confirm", "board", "angle"), so the hints in the headers may change."""
    with open(path, newline="", encoding="utf-8-sig") as f:
        sample = f.read(4096)
        f.seek(0)
        dialect = csv.Sniffer().sniff(sample, delimiters=",;\t") if sample.strip() else csv.excel
        rows = list(csv.reader(f, dialect))
    if not rows:
        return []
    keys = [re.split(r"[?(]", h)[0].strip().lower() for h in rows[0]]
    return [{k: (v or "").strip() for k, v in zip(keys, row)} for row in rows[1:] if any(c.strip() for c in row)]


def plan_rows(rows, table):
    """What the rows marked yes change in `table`, the `gyms` rows as read. Returns
    (plans, log lines, problems): each plan is (the gym's row as read, its whole new list of
    boards), one per gym however many of its rows are marked. Nothing is changed in place,
    and any problem means the caller must not write."""
    by_id = {g["id"]: g for g in table}
    log, problems, wanted = [], [], {}    # wanted: gym id -> [(layout id, angle)], in sheet order
    for row in rows:
        if row.get("confirm", "").lower() not in ("yes", "y"):
            continue
        gym_id = row.get("id", "")
        gym = by_id.get(gym_id)
        who = lib.label({"id": gym_id, "name": row.get("name", "")})
        if gym is None:
            problems.append(f"{who}: no such gym in the gyms table")
            continue
        if gym["state"] == lib.CLOSED:
            problems.append(f"{who}: the gym is closed; reopen it first (gym_admin.py reopen {gym_id} --apply) "
                            f"or clear the yes")
            continue
        try:
            layout_id, angle, name = lib.parse_setup(row.get("board", ""), row.get("angle", ""))
        except ValueError as err:
            problems.append(f"{who}: {err}")
            continue
        if admin.readable_boards(gym) is None:
            problems.append(f"{who}: the gym holds boards this script cannot read "
                            f"({lib.safe(gym.get('boards'))})")
            continue
        if (layout_id, angle) in wanted.setdefault(gym_id, []):
            problems.append(f"{who}: marked yes twice with {name} at {angle}°; keep one row for a board")
            continue
        wanted[gym_id].append((layout_id, angle))

    plans = []
    for gym_id, pairs in wanted.items():
        gym = by_id[gym_id]
        before = after = admin.readable_boards(gym)
        for layout_id, angle in pairs:
            listed = admin.find_board(after, layout_id, angle)
            if listed is not None and listed["state"] == lib.CONFIRMED:
                continue
            after = admin.with_board(after, layout_id, angle)
            notes = ["a climber reported it"] if listed else []
            others = [b for b in before if (b["layout_id"], b["angle"]) not in pairs]
            if others:
                notes.append("the gym also lists " + "; ".join(
                    cli.describe_row(b) + (" (reported)" if b["state"] == lib.REPORTED else "") for b in others))
            log.append(f"confirm  {gym_id}  {lib.safe(gym.get('name'))}, {lib.safe(gym.get('city'))}: "
                       f"{cli.describe_row(admin.find_board(after, layout_id, angle))}"
                       + (f"  ({'; '.join(notes)})" if notes else ""))
        if after != before:
            plans.append((gym, after))
    return plans, log, problems


def main():
    ap = argparse.ArgumentParser(description="Confirm gyms in the Supabase gyms table from a filled-in sheet.")
    ap.add_argument("sheet")
    ap.add_argument("--apply", action="store_true", help="write the gyms table (default: dry run)")
    args = ap.parse_args()

    base_url, key = rest.read_service_credentials(cli.WHY_SERVICE_KEY)
    rows = read_sheet(args.sheet)
    table = rest.table_rows(base_url, key, admin.GYMS, columns=admin.GYM_COLUMNS)
    plans, log, problems = plan_rows(rows, table)

    cli.banner(args.apply, "writing to the gyms table")
    for line in log:
        print(line)
    if problems:
        raise SystemExit("Nothing written:\n  " + "\n  ".join(problems))
    if not log:
        print("no row is marked yes (or every marked board is already confirmed)")
        return
    if not args.apply:
        print(f"\nDry run: {cli.count(len(log), 'board')} on {cli.count(len(plans), 'gym')} would be confirmed.")
        return

    lost, written = [], 0
    for gym, boards in plans:
        try:
            landed = admin.update_gym(base_url, key, gym, boards)
        except SystemExit as stop:
            # A failed request ends the run. Say where, so the owner knows what is in.
            raise SystemExit(f"{stop.code}\nStopped at {gym['id']} after {cli.count(written, 'gym')} written. "
                             f"Run the same command again: boards already confirmed are skipped.") from None
        if landed is None:
            lost.append(gym)
        else:
            written += 1
    print(f"\nDone: {cli.count(written, 'gym')} written.")
    print(admin.NEXT)
    if lost:
        raise SystemExit("\n" + "\n".join(admin.changed_underneath(gym) for gym in lost)
                         + "\nRun the same command again: gyms already confirmed are skipped.")


if __name__ == "__main__":
    main()
