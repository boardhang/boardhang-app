#!/usr/bin/env python3
"""
Confirm many gyms at once from a filled-in sheet (docs/gym-directory.md).

    python3 scripts/confirm_gyms.py SHEET.csv            # show what would change
    python3 scripts/confirm_gyms.py SHEET.csv --apply    # write the Supabase `gyms` table

The table is the master of a gym's state and setup (scripts/sync_gyms.py says who owns what),
so this writes there and never to gym-data/gyms.json. Each row marked yes is what
`gym_admin.py set` does for one gym. After --apply, `scripts/sync_gyms.py pull --apply` copies
the result into the file and scripts/publish_gym_data.py carries it to the site.

THE SHEET
---------
A CSV with a header row. Only these columns are read, by the first words of their header:

    id          the gym's id, gym-0001
    CONFIRM?    yes to confirm this row; anything else leaves the gym alone
    board       2016, Masters 2017, Masters 2019, 2024, Mini 2020 or Mini 2025
    angle       25 or 40 (a Mini has 40 only)

A confirmed row needs both a board and an angle the app has a catalog for. One bad row stops
the whole load before anything is written.

WHAT A YES ROW DOES TO A GYM THAT IS
------------------------------------
    not confirmed   confirms it with the sheet's board and angle, hold sets not known
    reported        the sheet wins: the gym is confirmed with the sheet's board and angle. The
                    climber's hold sets are kept when the board is the same one and dropped
                    when it is not. The line says what was reported.
    confirmed       corrected to the sheet's board and angle; untouched when it already matches
    closed          a bad row: the load stops. Reopen it (gym_admin.py reopen) or clear the yes.

Each write holds only if the gym is still as it was read, so a report that lands while this
runs is not overwritten: that gym is named, the others are written, and you run it again.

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
import gym_lib as lib  # noqa: E402

# What the sheet's board column may say -> (layoutId, the board's name, its angles), from
# the one board table in gym_lib.
BOARDS = {key: (layout_id, lib.BOARDS[layout_id].name, lib.BOARDS[layout_id].angles)
          for key, layout_id in lib.BOARD_KEYS.items()}

WHY_SERVICE_KEY = "closed gyms are visible only to the service-role key, so the dry run needs it too"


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
    (plans, log lines, problems): each plan is (the gym's row as read, {column: new value}).
    Nothing is changed in place, and any problem means the caller must not write."""
    by_id = {g["id"]: g for g in table}
    plans, log, problems, chosen = [], [], [], {}
    for row in rows:
        if row.get("confirm", "").lower() not in ("yes", "y"):
            continue
        gym_id = row.get("id", "")
        gym = by_id.get(gym_id)
        who = f"{admin.safe(gym_id)} ({admin.safe(row.get('name', ''))})"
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
        if gym_id in chosen:
            if chosen[gym_id] != (layout_id, angle):
                problems.append(f"{who}: marked yes twice, with different boards")
            continue
        chosen[gym_id] = (layout_id, angle)
        changes = admin.set_changes(gym, layout_id, angle)
        if not changes:
            continue
        plans.append((gym, changes))
        line = f"confirm  {gym_id}  {admin.safe(gym.get('name'))}, {admin.safe(gym.get('city'))}: {name} at {angle}°"
        if gym["state"] in lib.BOARD_STATES:
            same = (gym.get("layout_id"), gym.get("angle")) == (layout_id, angle)
            line += f"  (was {gym['state']}: {'the same board' if same else admin.describe_row(gym)})"
        log.append(line)
    return plans, log, problems


def main():
    ap = argparse.ArgumentParser(description="Confirm gyms in the Supabase gyms table from a filled-in sheet.")
    ap.add_argument("sheet")
    ap.add_argument("--apply", action="store_true", help="write the gyms table (default: dry run)")
    args = ap.parse_args()

    base_url, key = rest.read_service_credentials(WHY_SERVICE_KEY)
    rows = read_sheet(args.sheet)
    table = rest.table_rows(base_url, key, admin.GYMS, columns=admin.GYM_COLUMNS)
    plans, log, problems = plan_rows(rows, table)

    print("DRY RUN: nothing will be written (pass --apply to write)." if not args.apply
          else "APPLY: writing to the gyms table.")
    for line in log:
        print(line)
    if problems:
        raise SystemExit("Nothing written:\n  " + "\n  ".join(problems))
    if not log:
        print("no row is marked yes (or every marked gym is already confirmed that way)")
        return
    if not args.apply:
        print(f"\nDry run: {admin.count(len(plans), 'gym')} would be confirmed.")
        return

    lost = [gym for gym, changes in plans if not admin.update_gym(base_url, key, gym, changes)]
    print(f"\nDone: {admin.count(len(plans) - len(lost), 'gym')} confirmed.")
    print(admin.NEXT)
    if lost:
        raise SystemExit("\n" + "\n".join(admin.changed_underneath(gym) for gym in lost)
                         + "\nRun the same command again: gyms already confirmed are skipped.")


if __name__ == "__main__":
    main()
