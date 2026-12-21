#!/usr/bin/env python3
"""
Carry the site's ten gym photos over into the database: the `gym_photos` table and the
`gym-photos` bucket. A one-off for the move of the photos out of the site's code
(docs/gym-directory.md, "Rollout"); it is deleted with the files it reads.

    python3 scripts/carry_over_gym_photos.py            # dry run: what would be added
    python3 scripts/carry_over_gym_photos.py --apply    # add what is not there yet

`ENTRIES` is `GYM_PHOTOS` of site/lib/gym-photos.ts: the gym, the file under
site/public/gym-photos/ and the description, in that list's order. A photo's place in its
gym's order is its place among the gym's entries. None of the ten has a credit: they are our
own.

Each file is cut (`gym_photo_lib.cut`), which removes what is not the picture and never
re-encodes, so no photo loses quality: eight go up byte for byte, and two lose a small Exif
and Photoshop segment. Then the file is uploaded and its row added, by the step
`gym_admin.py add-photo` uses.

It can be run again at any point. A photo whose row is there is skipped, and a file that was
uploaded before its row was added is found, checked against its name and given its row. A
gym the table lacks stops the run before anything is written. A closed gym is reported and
its photos are carried over all the same: the table keeps a closed gym's photos and the site
shows none.

It ends by fetching every stored file whose row is there and comparing its content with its
name, and exits non-zero when one does not match.

The first line names the Supabase project. Needs SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY,
the dry run too.
"""
import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import catalog_lib as rest  # noqa: E402
import gym_admin as admin  # noqa: E402
import gym_lib as lib  # noqa: E402
import gym_photo_lib as photo  # noqa: E402
from gym_cli import banner, count, name_project  # noqa: E402

SITE_PHOTOS = os.path.join(lib.REPO_ROOT, "site", "public", "gym-photos")
# (gym id, file, description), as GYM_PHOTOS in site/lib/gym-photos.ts lists them.
ENTRIES = (
    ("gym-0758", "board.jpg", "The MoonBoard at Palpa Roca, beside the gym’s spray wall"),
    ("gym-0758", "boards.jpg", "The Kilter Board at Palpa Roca, with the MoonBoard to its right"),
    ("gym-0454", "board.jpg", "The MoonBoard Masters 2019 at Moumo Skrapan, beside a Kilter Board"),
    ("gym-0347", "board.jpg", "The MoonBoard 2024 at Blöckle Boulderhalle, seen from the front"),
    ("gym-0651", "board.jpg", "The MoonBoard Masters 2019 at Stuntwerk Senden, seen from the side"),
    ("gym-0710", "board.jpg", "The MoonBoard Masters 2017 at urban apes Lübeck, seen from the front"),
    ("gym-0759", "board.jpg", "The MoonBoard Masters 2019 at Gaia Boulderhalle, seen from the front"),
    ("gym-0760", "board.jpg", "The MoonBoard Masters 2019 at Västerviks Klättercenter"),
    ("gym-0334", "boards.jpg", "The two MoonBoards at Blocschokolade bouldern & backen, side by side"),
    ("gym-0766", "board.jpg", "The MoonBoard 2024 at New York Climbing Elche, with the gym’s spray wall to its right"),
)


def prepared():
    """Each entry as (row, clean bytes, a note on the file): the row holds gym_id, path, alt,
    credit and position. Exits, naming the file, when one cannot be read or cut clean."""
    made, places = [], {}
    for gym_id, file, alt in ENTRIES:
        source = os.path.join(SITE_PHOTOS, gym_id, file)
        try:
            with open(source, "rb") as f:
                data = f.read()
            clean = photo.cut(data)
            info = photo.check_clean(clean)
        except OSError as error:
            sys.exit(f"REFUSING: {source}: it cannot be read ({error.strerror or error}). Nothing written.")
        except photo.PhotoRefused as refused:
            sys.exit(f"REFUSING: {source}: {refused.reason}. Nothing written.")
        position = places.get(gym_id, 0)
        places[gym_id] = position + 1
        row = {"gym_id": gym_id, "path": photo.object_path(gym_id, photo.stored_name(clean)), "alt": alt,
               "credit": None, "position": position}
        problems = photo.check_row(row)
        if problems:
            sys.exit(f"REFUSING: {source}: the table would refuse it: {'; '.join(problems)}. Nothing written.")
        cut = len(data) - len(clean)
        note = f"{info.width} x {info.height} pixels, {info.size:,} bytes, " + (
            f"{cut} bytes that are not the picture cut" if cut else "byte for byte")
        made.append((row, clean, f"{gym_id}/{file}: {note}"))
    return made


def main():
    ap = argparse.ArgumentParser(description="Carry the site's ten gym photos over into the database (one-off).")
    ap.add_argument("--apply", action="store_true", help="upload the files and add the rows (default: dry run)")
    args = ap.parse_args()
    base_url, key = admin.credentials()
    name_project(base_url)
    photos = prepared()
    gym_ids = sorted({row["gym_id"] for row, _, _ in photos})
    gyms = admin.gyms_by_id(base_url, key, gym_ids)
    missing = [gym_id for gym_id in gym_ids if gym_id not in gyms]
    if missing:
        sys.exit(f"REFUSING: the gyms table lacks {', '.join(missing)}. Nothing written.")
    there = {row["path"] for gym_id in gym_ids for row in admin.photos_of(base_url, key, gym_id)}

    banner(args.apply, f"uploading to the {photo.BUCKET} bucket and writing the photo list")
    print(f"{count(len(photos), 'photo')} of {count(len(gym_ids), 'gym')}:")
    for gym_id in gym_ids:
        if gyms[gym_id]["state"] == lib.CLOSED:
            print(f"  NOTE: {admin.label(gyms[gym_id])} is closed. Its photos are carried over all the same: "
                  "the table keeps them and its page shows none.")
    added = 0
    for row, clean, note in photos:
        if row["path"] in there:
            print(f"  already there  {row['path']}  ({note})")
            continue
        print(f"  {'adding' if args.apply else 'to add'}         {row['path']}  ({note})")
        if args.apply:
            admin.store_photo(base_url, key, row, clean)
            there.add(row["path"])
        added += 1

    # Every file whose row is there, fetched and held against its name.
    wrong, checked = [], 0
    for row, _, _ in photos:
        if row["path"] not in there:
            continue
        checked += 1
        stored = rest.storage_fetch(base_url, key, photo.BUCKET, row["path"])
        if stored is None:
            wrong.append(f"{row['path']} is listed and the bucket does not hold it")
        elif photo.stored_name(stored) != row["path"].rsplit("/", 1)[-1]:
            wrong.append(f"the stored file {row['path']} does not match its name")
    for problem in wrong:
        print(f"WRONG: {problem}", file=sys.stderr)

    already = len(photos) - added
    print(f"\n{'Done' if args.apply else 'Dry run'}: {count(added, 'photo')} "
          f"{'added' if args.apply else 'would be added'}, {already} {'was' if already == 1 else 'were'} "
          f"already there.")
    if wrong:
        sys.exit(f"{count(len(wrong), 'stored file')} of {checked} checked {'is' if len(wrong) == 1 else 'are'} "
                 "not right. Remove each with `gym_admin.py remove-photo GYM NAME --apply` and run this again.")
    if checked:
        print(f"Checked: {count(checked, 'stored file')} fetched, and each matches its name.")
    if args.apply:
        print("`python3 scripts/gym_admin.py photos` lists them, and `photos --orphans` should report none.")


if __name__ == "__main__":
    main()
