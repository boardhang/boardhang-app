#!/usr/bin/env python3
"""
Confirm many gyms at once from a filled-in sheet (docs/gym-directory.md).

    python3 scripts/confirm_gyms.py SHEET.csv            # show what would change
    python3 scripts/confirm_gyms.py SHEET.csv --apply    # write gym-data/gyms.json

THE SHEET
---------
A CSV with a header row. Only these columns are read, by the first words of their header:

    id          the gym's id, gym-0001
    CONFIRM?    yes to confirm this row; anything else leaves the gym alone
    board       2016, Masters 2017, Masters 2019, 2024, Mini 2020 or Mini 2025
    angle       25 or 40 (a Mini has 40 only)

A confirmed row needs both a board and an angle the app has a catalog for. One bad row
stops the whole load, so nothing is half applied. After --apply, run
scripts/publish_gym_data.py and the tests.
"""
import argparse
import csv
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gym_lib as lib  # noqa: E402

# What the sheet's board column may say -> (layoutId, the board's name, its angles), as
# web/src/board/boards.ts has them. web/src/gyms/gymData.test.ts checks every published
# board against that registry, so a slip here cannot ship.
BOARDS = {
    "2016": (2, "MoonBoard 2016", (40, 25)),
    "masters 2017": (4, "MoonBoard Masters 2017", (40, 25)),
    "masters 2019": (5, "MoonBoard Masters 2019", (40, 25)),
    "2024": (3, "MoonBoard 2024", (40, 25)),
    "mini 2020": (6, "Mini MoonBoard 2020", (40,)),
    "mini 2025": (7, "Mini MoonBoard 2025", (40,)),
}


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


def parse_board(board, angle):
    """(layoutId, angle, boardName), or a ValueError that says what is wrong."""
    if not board or not angle:
        raise ValueError("needs both a board and an angle")
    key = re.sub(r"\s+", " ", board.lower().replace("moonboard", "")).strip()
    if key not in BOARDS:
        raise ValueError(f"unknown board {board!r} (use one of: {', '.join(b.title() for b in BOARDS)})")
    digits = angle.replace("°", "").strip()
    if not digits.isdigit():
        raise ValueError(f"angle {angle!r} is not a number")
    layout_id, name, angles = BOARDS[key]
    if int(digits) not in angles:
        raise ValueError(f"{name} has no {digits}° catalog in the app (it has {', '.join(map(str, angles))})")
    return layout_id, int(digits), name


def confirm_rows(rows, gyms):
    """Apply the rows marked yes. Returns (gyms, log lines, problems); nothing is changed in
    place, and any problem means the caller must not write."""
    gyms = [dict(g) for g in gyms]
    by_id = {g["id"]: g for g in gyms}
    log, problems = [], []
    for row in rows:
        if row.get("confirm", "").lower() not in ("yes", "y"):
            continue
        gym = by_id.get(row.get("id", ""))
        who = f"{row.get('id', '')} ({row.get('name', '')})"
        if gym is None:
            problems.append(f"{who}: no such gym")
            continue
        if gym["state"] == lib.CLOSED:
            problems.append(f"{who}: the gym is closed; reopen it by hand first")
            continue
        try:
            layout_id, angle, name = parse_board(row.get("board", ""), row.get("angle", ""))
        except ValueError as err:
            problems.append(f"{who}: {err}")
            continue
        was = (gym["state"], gym["layoutId"], gym["angle"])
        gym.update(state=lib.CONFIRMED, layoutId=layout_id, angle=angle, boardName=name)
        if was != (lib.CONFIRMED, layout_id, angle):
            log.append(f"confirm  {gym['id']}  {gym['name']}, {gym['city']}: {name} at {angle}°")
    problems += lib.validate(gyms)
    return gyms, log, problems


def main():
    ap = argparse.ArgumentParser(description="Confirm gyms from a filled-in sheet")
    ap.add_argument("sheet")
    ap.add_argument("--apply", action="store_true", help="write gym-data/gyms.json (default: dry run)")
    ap.add_argument("--gyms", default=lib.GYMS_PATH, help=argparse.SUPPRESS)
    args = ap.parse_args()
    gyms, log, problems = confirm_rows(read_sheet(args.sheet), lib.load_gyms(args.gyms))
    for line in log:
        print(line)
    if problems:
        raise SystemExit("Nothing written:\n  " + "\n  ".join(problems))
    if not log:
        print("no row is marked yes (or every marked gym is already confirmed that way)")
        return
    print(f"\n{len(log)} gyms")
    if not args.apply:
        print("dry run: add --apply to write")
        return
    lib.write_gyms(args.gyms, gyms)
    print("written. Now run: python3 scripts/publish_gym_data.py")


if __name__ == "__main__":
    main()
