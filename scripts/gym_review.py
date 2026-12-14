#!/usr/bin/env python3
"""
Check the gym directory's leads, one country at a time.

Only a gym the app admin has checked is published. The leads wait in gym-data/unchecked.json,
which nothing else reads. This script makes a review sheet for a country and loads the
filled-in sheet back (docs/gym-directory.md).

    python3 scripts/gym_review.py sheet Sweden sweden.csv     # write the sheet
    python3 scripts/gym_review.py apply sweden.csv            # show what would change
    python3 scripts/gym_review.py apply sweden.csv --apply    # write both files
    python3 scripts/gym_review.py countries                   # leads still waiting, by country

THE SHEET
---------
One row per lead that is still waiting. The first columns say what we have; the rest are
filled in by hand:

    VALID?          yes            the gym is real and has a MoonBoard: publish it
                    no             not a gym, gone, or not a MoonBoard: never publish it
                    duplicate of gym-0123
                                   the same gym as another row or a published gym
                    (empty)        not looked at yet: stays waiting
    correct name    only when the name is wrong
    correct city    only when the city is wrong
    board           2016, Masters 2017, Masters 2019, 2024, Mini 2020 or Mini 2025
    angle           25 or 40
    address, website, notes

A "yes" with a board and an angle is published as confirmed. A "yes" without them is
published as checked with the board not known yet. "no" and "duplicate" keep the lead in
unchecked.json with the reason, so it is not asked about again.

After --apply, run scripts/publish_gym_data.py and the script tests.
"""
import argparse
import csv
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gym_lib as lib  # noqa: E402

# What the sheet's board column may say -> the board as web/src/board/boards.ts has it.
# web/src/gyms/gymData.test.ts checks every published board against that registry.
BOARDS = {
    "2016": (2, "MoonBoard 2016"),
    "masters 2017": (4, "MoonBoard Masters 2017"),
    "masters 2019": (5, "MoonBoard Masters 2019"),
    "2024": (3, "MoonBoard 2024"),
    "mini 2020": (6, "Mini MoonBoard 2020"),
    "mini 2025": (7, "Mini MoonBoard 2025"),
}

COLUMNS = ("id", "name", "city", "lat", "lng", "open on map", "shares a pin with",
           "VALID? (yes / no / duplicate of gym-0000)", "correct name", "correct city",
           "board (2016, Masters 2017, Masters 2019, 2024, Mini 2020, Mini 2025)", "angle (25 / 40)",
           "address", "website", "notes")

_DUPLICATE_RE = re.compile(r"^duplicate(?:\s+of)?\s*(gym-\d{4,})?$", re.IGNORECASE)


# ── the sheet ─────────────────────────────────────────────────────────────────────────

def waiting(leads, country=None):
    return [g for g in leads if g["review"] is None and (country is None or g["country"] == country)]


def sheet_rows(leads, country):
    """The sheet for one country as a list of rows, header first."""
    rows = sorted(waiting(leads, country), key=lambda g: (g["city"], g["name"]))
    by_pin = {}
    for g in rows:
        by_pin.setdefault((round(g["lat"], 3), round(g["lng"], 3)), []).append(g["id"])
    out = [list(COLUMNS)]
    for g in rows:
        others = [i for i in by_pin[(round(g["lat"], 3), round(g["lng"], 3))] if i != g["id"]]
        link = f"https://www.google.com/maps/search/?api=1&query={g['lat']},{g['lng']}"
        out.append([g["id"], g["name"], g["city"], g["lat"], g["lng"], link, " ".join(others)] + [""] * 8)
    return out


def write_sheet(path, rows):
    # utf-8-sig so a spreadsheet program reads the accents right.
    with open(path, "w", newline="", encoding="utf-8-sig") as f:
        csv.writer(f).writerows(rows)


def read_sheet(path):
    """Rows as dicts keyed by the first word(s) of each header, lower case: "valid",
    "correct name", "board", ... so the long hints in the headers may change."""
    with open(path, newline="", encoding="utf-8-sig") as f:
        sample = f.read(4096)
        f.seek(0)
        dialect = csv.Sniffer().sniff(sample, delimiters=",;\t") if sample.strip() else csv.excel
        rows = list(csv.reader(f, dialect))
    if not rows:
        return []
    keys = [re.split(r"[?(]", h)[0].strip().lower() for h in rows[0]]
    return [{k: (v or "").strip() for k, v in zip(keys, row)} for row in rows[1:] if any(c.strip() for c in row)]


# ── applying a filled-in sheet ────────────────────────────────────────────────────────

class SheetError(ValueError):
    pass


def parse_board(row):
    """(layoutId, angle, boardName) for a row with a board and an angle, or three Nones for a
    row with neither. One without the other is an error: a board is confirmed with both."""
    board, angle = row.get("board", ""), row.get("angle", "")
    if not board and not angle:
        return None, None, None
    if not board or not angle:
        raise SheetError("needs both a board and an angle, or neither")
    key = re.sub(r"\s+", " ", board.lower().replace("moonboard", "")).strip()
    if key not in BOARDS:
        raise SheetError(f"unknown board {board!r} (use one of: {', '.join(b.title() for b in BOARDS)})")
    digits = angle.replace("°", "").strip()
    if not digits.isdigit():
        raise SheetError(f"angle {angle!r} is not a number")
    layout_id, name = BOARDS[key]
    return layout_id, int(digits), name


def apply_rows(rows, gyms, leads):
    """Apply a filled-in sheet. Returns (gyms, leads, log lines, problems). Nothing is changed
    in place. Any problem means the caller must not write."""
    gyms = [dict(g) for g in gyms]
    leads = [dict(g) for g in leads]
    by_id = {g["id"]: g for g in leads}
    published = {g["id"] for g in gyms}
    log, problems, moved = [], [], set()
    for row in rows:
        gym_id, verdict = row.get("id", ""), row.get("valid", "")
        if not verdict:
            continue
        who = f"{gym_id} ({row.get('name', '')})"
        if gym_id in published:
            problems.append(f"{who}: already published; edit gym-data/gyms.json by hand")
            continue
        lead = by_id.get(gym_id)
        if lead is None:
            problems.append(f"{who}: no such lead in unchecked.json")
            continue
        low = verdict.lower()
        duplicate = _DUPLICATE_RE.match(verdict)
        if low in ("yes", "y"):
            try:
                layout_id, angle, board_name = parse_board(row)
            except SheetError as err:
                problems.append(f"{who}: {err}")
                continue
            gym = lib.new_gym(gym_id, row.get("correct name") or lead["name"], lead["lat"], lead["lng"],
                              lead["country"], row.get("correct city") or lead["city"])
            gym["address"] = row.get("address") or None
            gym["website"] = row.get("website") or None
            if layout_id is not None:
                gym.update(state=lib.CONFIRMED, layoutId=layout_id, angle=angle, boardName=board_name)
            gyms.append(gym)
            moved.add(gym_id)
            what = f"confirmed, {board_name} at {angle}°" if layout_id is not None else "checked, board not known"
            log.append(f"publish  {gym_id}  {gym['name']}, {gym['city']}  ({what})")
        elif low in ("no", "n") or duplicate:
            if duplicate:
                reason = "duplicate" + (f" of {duplicate.group(1).lower()}" if duplicate.group(1) else "")
            else:
                reason = "not valid"
            if row.get("notes"):
                reason += f": {row['notes']}"
            lead["review"] = reason
            log.append(f"turn down  {gym_id}  {lead['name']}, {lead['city']}  ({reason})")
        else:
            problems.append(f"{who}: VALID? is {verdict!r}; use yes, no or \"duplicate of gym-0000\"")
    leads = [g for g in leads if g["id"] not in moved]
    lib.assign_slugs(gyms)
    problems += lib.validate(gyms) + lib.validate_unchecked(leads)
    return gyms, leads, log, problems


# ── commands ──────────────────────────────────────────────────────────────────────────

def cmd_sheet(args):
    rows = sheet_rows(lib.load_unchecked(args.unchecked), args.country)
    if len(rows) == 1:
        raise SystemExit(f"no lead is waiting in {args.country!r} (see: gym_review.py countries)")
    write_sheet(args.out, rows)
    print(f"wrote {len(rows) - 1} leads to {args.out}")


def cmd_countries(args):
    counts = {}
    for g in waiting(lib.load_unchecked(args.unchecked)):
        counts[g["country"]] = counts.get(g["country"], 0) + 1
    for country, n in sorted(counts.items(), key=lambda kv: (-kv[1], kv[0])):
        print(f"{n:4d}  {country}")


def cmd_apply(args):
    gyms, leads, log, problems = apply_rows(read_sheet(args.sheet), lib.load_gyms(args.gyms),
                                            lib.load_unchecked(args.unchecked))
    for line in log:
        print(line)
    if problems:
        raise SystemExit("Nothing written:\n  " + "\n  ".join(problems))
    if not log:
        print("the sheet has no filled-in row")
        return
    if not args.apply:
        print("\ndry run: add --apply to write")
        return
    lib.write_gyms(args.gyms, gyms)
    lib.write_unchecked(args.unchecked, leads)
    print("\nwritten. Now run: python3 scripts/publish_gym_data.py")


def main():
    ap = argparse.ArgumentParser(description="Check the gym directory's leads, a country at a time")
    ap.add_argument("--gyms", default=lib.GYMS_PATH, help=argparse.SUPPRESS)
    ap.add_argument("--unchecked", default=lib.UNCHECKED_PATH, help=argparse.SUPPRESS)
    sub = ap.add_subparsers(dest="command", required=True)
    sheet = sub.add_parser("sheet", help="write a review sheet for one country")
    sheet.add_argument("country")
    sheet.add_argument("out", help="where to write the .csv")
    sheet.set_defaults(run=cmd_sheet)
    apply = sub.add_parser("apply", help="load a filled-in sheet")
    apply.add_argument("sheet")
    apply.add_argument("--apply", action="store_true", help="write the files (default: dry run)")
    apply.set_defaults(run=cmd_apply)
    countries = sub.add_parser("countries", help="leads still waiting, by country")
    countries.set_defaults(run=cmd_countries)
    args = ap.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
