#!/usr/bin/env python3
"""
Export the gym photos, the Supabase `gym_photos` table and the files of the `gym-photos`
bucket, into a folder, for the nightly backup.

    python3 scripts/export_gym_photos.py --out FOLDER

The table and the bucket are the record of every gym photo (docs/gym-directory.md); this
export is their copy. The workflow `.github/workflows/gym-backup.yml` runs it every night into
a clone of a private repository and commits what changed. The copy is private because a photo
that is taken down must not stay readable in a public history. The gym list has a backup of
its own (`export_gyms.py`).

In FOLDER it writes, and touches nothing else there:

  gym-photos.json                 every row, one photo per line, sorted by the number in the
                                  gym's id, then by the photo's place in the gym's order
                                  (`position`, ties by the row's id). Each line holds
                                  `gym_id`, `path`, `alt`, `credit` and `position`: what
                                  `gym_admin.py add-photo` needs to put the photo back.
  photos/<gym id>/<name>.jpg      every file, byte for byte as the bucket holds it.

A file's name is made from its content, so a file the folder already holds, and whose
content matches its name, is not fetched again. A file no row lists any more is removed, and
so is its line. Two runs over the same table and bucket leave the same bytes.

Every run compares the whole bucket with the whole table, whatever the folder holds. Nothing
is written, the folder is left as it was, and the exit is non-zero, when:
  * a read fails,
  * a row breaks one of the table's own rules (`gym_photo_lib.check_row`), or two rows name
    one file,
  * a row's file is not in the bucket,
  * the bucket holds a file that no row lists,
  * a fetched file's content does not match its name, or
  * FOLDER/photos holds anything but gyms' folders of stored photos: the export removes the
    files no row lists there, so it only works in a folder an export wrote.
There is no "fewer than last time" rule: photos are removed, so the count can fall. Zero
photos is a whole, valid export.

It prints counts and no file name: the workflow's log is public. A fault names the row it is
about by the row's number, never by its gym or file, and a file that no row lists is only
counted, since that may be a photo on its way down; `gym_admin.py photos --orphans` names
them all.

Needs SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY: no other key can read the table or list the
bucket. It writes nothing to Supabase.
"""
import argparse
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import catalog_lib as rest  # noqa: E402
import gym_lib as lib  # noqa: E402
import gym_photo_lib as photo  # noqa: E402
from gym_cli import count  # noqa: E402

PHOTOS = "gym_photos"
WHY_SERVICE_KEY = "the photo list and the bucket's listing are readable only with the service-role key"
LIST_NAME = "gym-photos.json"
FILES_NAME = "photos"
# A row's columns as the list keeps them, in this order.
LISTED = ("gym_id", "path", "alt", "credit", "position")


def in_order(rows):
    """The rows sorted by the number in the gym's id, then as a gym's page shows them."""
    return sorted(rows, key=lambda row: (lib.id_number({"id": row["gym_id"]}), row["position"], row["id"]))


def check_rows(rows):
    """The problems with the rows as a whole: each row against the table's rules, and no file
    named twice. Only a row that passes may be turned into a path on this computer."""
    problems, seen = [], set()
    for row in rows:
        for problem in photo.check_row(row):
            problems.append(f"row {lib.safe(row.get('id'))}: {lib.safe(problem)}")
        path = row.get("path")
        if isinstance(path, str):
            if path in seen:
                problems.append(f"more than one row names the file {lib.safe(path)}")
            seen.add(path)
    return problems


def compare(rows, stored):
    """The problems between the rows and the bucket's listing: a row whose file is not in the
    bucket (named), and files in the bucket that no row lists (counted, not named)."""
    listed = {row["path"] for row in rows}
    in_bucket = set(stored)
    problems = [f"row {row['id']}: its file is not in the bucket" for row in rows
                if row["path"] not in in_bucket]
    unlisted = len(in_bucket - listed)
    if unlisted:
        problems.append(f"{count(unlisted, 'file')} in the bucket that no row lists "
                        "(`python3 scripts/gym_admin.py photos --orphans` names them)")
    return problems


def read_file(path):
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError:
        return None


def not_the_backups_own(files_dir):
    """The entries at or under `files_dir` that an export did not write: a symbolic link, a
    file that is not at `<gym id>/<stored name>`, a folder that is not a gym's. The export
    removes files no row lists, and a link would send a write or a delete to wherever it
    points, so it refuses a folder that holds anything of another shape: it only ever
    deletes a file an export could have put there."""
    if os.path.islink(files_dir):
        return [files_dir]
    found = []
    for folder, folders, files in os.walk(files_dir):
        at_top = folder == files_dir
        for name in folders:
            full = os.path.join(folder, name)
            if os.path.islink(full) or not (at_top and photo.GYM_ID_RE.fullmatch(name)):
                found.append(full)
        for name in files:
            full = os.path.join(folder, name)
            if os.path.islink(full) or at_top or not photo.NAME_RE.fullmatch(name):
                found.append(full)
    return found


def write_atomic(path, data):
    """Write via a sibling temp file and rename, so an interrupted write never leaves half a
    file behind."""
    tmp = f"{path}.tmp"
    try:
        with open(tmp, "wb") as f:
            f.write(data)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def remove_unlisted(files_dir, keep):
    """Remove every file under `files_dir` whose path is not in `keep`, then every folder
    that is left empty. Returns how many files went."""
    removed = 0
    for folder, _, files in os.walk(files_dir, topdown=False):
        for name in files:
            full = os.path.join(folder, name)
            if full not in keep:
                os.remove(full)
                removed += 1
        if not os.listdir(folder):
            os.rmdir(folder)
    return removed


def refuse(errors, out):
    for error in errors:
        print(f"REFUSING: {error}", file=sys.stderr)
    sys.exit(f"REFUSING: {count(len(errors), 'problem')}; nothing written, {out} left as it was.")


def main():
    ap = argparse.ArgumentParser(description="Export the gym photo list and files to a folder, for the backup.")
    ap.add_argument("--out", required=True, help="the folder to write into (a clone of the private backup repository)")
    args = ap.parse_args()
    out = args.out
    if not os.path.isdir(out):
        sys.exit(f"REFUSING: the folder {out} does not exist. Nothing read, nothing written.")
    list_path, files_dir = os.path.join(out, LIST_NAME), os.path.join(out, FILES_NAME)
    base_url, key = rest.read_service_credentials(WHY_SERVICE_KEY)

    # Everything is read and checked first. Only then is the folder written.
    rows = rest.table_rows(base_url, key, PHOTOS, columns=("id",) + LISTED)
    problems = check_rows(rows)
    if problems:
        refuse(problems, out)
    stored = rest.storage_list(base_url, key, photo.BUCKET)
    foreign = not_the_backups_own(files_dir)
    if foreign:
        refuse([f"{len(foreign)} of the entries at or under {files_dir} {'is' if len(foreign) == 1 else 'are'} "
                "not a gym's folder or a stored photo, so this is not a folder an export wrote: the export "
                "removes the files no row lists there, and reads and writes through no link"], out)
    # Both faults of the comparison and every file's own fault are found before the run
    # stops, so one failed night names everything that is wrong.
    problems = compare(rows, stored)
    in_bucket = set(stored)

    rows = in_order(rows)
    place = {row["path"]: os.path.join(files_dir, *row["path"].split("/")) for row in rows}
    with tempfile.TemporaryDirectory(prefix="gym-photo-export-") as staging:
        fetched = {}  # a path -> where its fetched file waits, until every file has passed
        for n, row in enumerate(rows):
            path = row["path"]
            if path not in in_bucket:
                continue  # named by the comparison
            held = read_file(place[path])
            if held is not None and photo.matches_name(held, path):
                continue
            data = rest.storage_fetch(base_url, key, photo.BUCKET, path)
            if data is None:
                problems.append(f"row {row['id']}: its file is not in the bucket")
            elif not photo.matches_name(data, path):
                problems.append(f"row {row['id']}: the content of its file does not match its name")
            else:
                fetched[path] = os.path.join(staging, str(n))
                write_atomic(fetched[path], data)
        if problems:
            refuse(problems, out)

        for path, waiting in fetched.items():
            os.makedirs(os.path.dirname(place[path]), exist_ok=True)
            write_atomic(place[path], read_file(waiting))
    text = lib.render_lines([{name: row[name] for name in LISTED} for row in rows])
    list_changed = read_file(list_path) != text.encode("utf-8")
    if list_changed:
        lib.write_text_atomic(list_path, text)
    removed = remove_unlisted(files_dir, set(place.values())) if os.path.isdir(files_dir) else 0

    total = f"{count(len(rows), 'photo')} of {count(len({row['gym_id'] for row in rows}), 'gym')}"
    if not (fetched or removed or list_changed):
        print(f"unchanged: {out} already holds this export of {total}")
        return
    print(f"wrote {total} to {out}: {count(len(fetched), 'file')} fetched, {count(removed, 'file')} removed, "
          f"the list {'rewritten' if list_changed else 'as it was'}")


if __name__ == "__main__":
    main()
