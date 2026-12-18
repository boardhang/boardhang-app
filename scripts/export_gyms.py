#!/usr/bin/env python3
"""
Export the Supabase `gyms` table to one file, for the nightly backup branch.

    python3 scripts/export_gyms.py --out PATH

The table is the record of every gym (docs/gym-directory.md); this export is its history. The
workflow `.github/workflows/gym-backup.yml` runs it every night into a checkout of the orphan
branch `gym-data-backup` and commits the file when it changed. Nobody edits that branch.

Every gym is read, closed ones included, and written one per line, sorted by the number in
its id, with the keys in `gym_lib.GYM_KEYS` order and each board as a `gym_lib.board_entry`
(with its name). Pins are rounded to `gym_lib.COORD_DECIMALS`, so a pin typed with more
decimals in the table editor does not change the file every night. Two runs over the same
table write the same bytes, so a day's diff shows exactly the gyms that changed.

Nothing is written, the file already there is left as it was, and the exit is non-zero, when:
  * the read fails,
  * it holds fewer than `gym_lib.MIN_GYMS` gyms, or fewer than the export already in the file
    (the table refuses a delete, so its count only grows and a short read is a broken one),
  * `gym_lib.validate` refuses a gym as exported, or
  * a gym id in site/lib/gym-photos.ts is not in the table (the site's own photo test checks
    only the ids' shape; it cannot see the table).

It prints `unchanged` when the file already holds this export and `wrote N gyms` when it wrote
one. Needs SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY: closed gyms are invisible to any other
key. Writes nothing but the one file.
"""
import argparse
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import catalog_lib as rest  # noqa: E402
import gym_lib as lib  # noqa: E402
from gym_lib import safe  # noqa: E402

GYMS = "gyms"
WHY_SERVICE_KEY = "closed gyms are visible only to the service-role key, and the backup keeps them"
# The table's columns that make a gym record, in record order: every column but `updated_at`.
COLUMNS = ("id", "slug", "country_slug", "city_slug", "name", "country", "city", "lat", "lng",
           "address", "website", "instagram", "led", "state", "boards")
# A record key -> the table column it comes from, where the two differ.
COLUMN_OF = {"countrySlug": "country_slug", "citySlug": "city_slug"}
PHOTOS_PATH = os.path.join(lib.REPO_ROOT, "site", "lib", "gym-photos.ts")
# A key of GYM_PHOTOS: a quoted gym id followed by a colon. A gym id mentioned in a comment
# is not a key and is not checked.
_PHOTO_KEY_RE = re.compile(r"""['"](gym-\d{4,})['"]\s*:""")


class Refusal(Exception):
    """The export would not be a faithful backup; `args[0]` lists why, as sentences."""


def photo_ids(path):
    """The gym ids that have photos on the site: the keys of GYM_PHOTOS in `path`."""
    with open(path, encoding="utf-8") as f:
        return set(_PHOTO_KEY_RE.findall(f.read()))


def _is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def pin(value):
    """A `lat` or `lng` rounded to COORD_DECIMALS. Anything but a number is left for
    `validate` to refuse."""
    return round(value, lib.COORD_DECIMALS) if _is_number(value) else value


def entry_from_row(entry):
    """One board of a row as a record's entry: its name added, and its hold sets without any
    id its board does not have, as the site shows them (a climber's report checks ids by range
    only). An entry the app could not show is passed on as near as it is, for `validate` to
    name what is wrong with it."""
    if not (isinstance(entry, dict) and set(entry) == set(lib.ROW_BOARD_KEYS)):
        return entry
    layout_id, angle, hold_sets, state = (entry[k] for k in lib.ROW_BOARD_KEYS)
    if lib.board_by_layout_id(layout_id) is None:
        return {"layoutId": layout_id, "angle": angle, "boardName": None, "holdSets": hold_sets, "state": state}
    if lib.is_int_list(hold_sets):
        hold_sets = lib.known_hold_sets(layout_id, hold_sets)
    return lib.board_entry(layout_id, angle, hold_sets, state)


def record_from_row(row):
    """A `gyms` row as a gym record, keys in GYM_KEYS order."""
    record = {key: row.get(COLUMN_OF.get(key, key)) for key in lib.GYM_KEYS}
    record["lat"], record["lng"] = pin(record["lat"]), pin(record["lng"])
    boards = record["boards"]
    if isinstance(boards, list):
        record["boards"] = [entry_from_row(entry) for entry in boards]
    return record


def export_text(rows, photo_gym_ids):
    """(the export's text, the number of gyms) for these rows. Raises Refusal, saying why,
    when they are not a whole, valid table, or a photo names a gym they lack."""
    if len(rows) < lib.MIN_GYMS:
        raise Refusal([f"read {len(rows)} gyms, fewer than the {lib.MIN_GYMS} a whole table holds "
                       "(the table refuses a delete, so a short read is a broken one)"])
    records = sorted((record_from_row(row) for row in rows), key=lib.id_number)
    errors = lib.validate(records)
    ids = {r["id"] for r in records}
    errors += [f"site/lib/gym-photos.ts has photos of {safe(i)}, which is not in the table"
               for i in sorted(photo_gym_ids - ids, key=lambda i: lib.id_number({"id": i}))]
    if errors:
        raise Refusal(errors)
    return lib.render_lines(records), len(records)


def current_text(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except FileNotFoundError:
        return None


def gym_count(text):
    """How many gyms an earlier export holds, or None for no file or one that is not an
    export (it is then replaced, not compared)."""
    if text is None:
        return None
    try:
        records = json.loads(text)
    except ValueError:
        return None
    return len(records) if isinstance(records, list) else None


def refuse(errors, out):
    for error in errors:
        print(f"REFUSING: {error}", file=sys.stderr)
    sys.exit(f"REFUSING: {len(errors)} problem(s); nothing written, {out} left as it was.")


def main():
    ap = argparse.ArgumentParser(description="Export the gyms table to one file, for the backup branch.")
    ap.add_argument("--out", required=True, help="the file to write (the backup branch's export)")
    args = ap.parse_args()
    out = args.out
    if not os.path.isdir(os.path.dirname(os.path.abspath(out))):
        sys.exit(f"REFUSING: the folder of {out} does not exist. Nothing read, nothing written.")
    base_url, key = rest.read_service_credentials(WHY_SERVICE_KEY)
    try:
        photos = photo_ids(PHOTOS_PATH)
    except OSError as err:
        refuse([f"cannot read the photo list to check its gym ids ({err})"], out)

    rows = rest.table_rows(base_url, key, GYMS, columns=COLUMNS)
    try:
        text, count = export_text(rows, photos)
    except Refusal as refusal:
        refuse(refusal.args[0], out)

    current = current_text(out)
    if current == text:
        print(f"unchanged: {out} already holds this export of {count} gyms")
        return
    before = gym_count(current)
    if before is not None and count < before:
        refuse([f"read {count} gyms, fewer than the {before} the last export holds "
                "(the table refuses a delete, so a short read is a broken one)"], out)
    lib.write_text_atomic(out, text)
    print(f"wrote {count} gyms to {out}")


if __name__ == "__main__":
    main()
