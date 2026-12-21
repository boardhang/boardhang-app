# Boardhang gym photos: backup

This repository is a nightly, machine-written copy of the gym photos shown on
[boardhang.app](https://boardhang.app/gyms). **Never edit it by hand.** It is private on
purpose: a photo that is taken down from the site must not stay readable in a public history.

- **The record is in Supabase:** the `gym_photos` table (which gym, which file, the
  description, the credit, the order) and the files of the `gym-photos` bucket. Photos are
  added and removed there with `scripts/gym_admin.py` in the `boardhang-app` repository
  (runbook: `docs/gym-directory.md` there). Nothing reads this repository.
- **`gym-photos.json`** is the whole table as the last nightly run read it, one photo per
  line, sorted by gym, then by the photo's place in the gym's order.
- **`photos/<gym id>/<name>.jpg`** are the files, byte for byte as the bucket holds them. A
  file's name is the first 16 characters of its SHA-256, so a file can be checked against its
  name: `shasum -a 256 photos/gym-0089/0123456789abcdef.jpg` starts with `0123456789abcdef`.
- The workflow `.github/workflows/gym-backup.yml` in `boardhang-app` writes both with
  `scripts/export_gym_photos.py` and commits only when something changed. A run that finds
  the table and the bucket out of step (a listed file that is missing, or a file nothing
  lists) writes nothing and fails, so it shows as a failed run there.
- This README is copied from `.github/gym-photo-backup/` in `boardhang-app` on every run.
  Change it there.

## Restore photos

A restore puts files back into the bucket and rows back into the table with the same
command that added them. The steps are in `docs/gym-directory.md` in `boardhang-app`, under
"The nightly backup". In short, for each line of `gym-photos.json`, in the file's order:

    python3 scripts/gym_admin.py add-photo GYM photos/GYM/NAME.jpg --alt "ALT" [--credit "CREDIT"] --apply

The stored name comes out the same, because it is made from the file's content.

## Take a photo out of this history

Removing a photo with `scripts/gym_admin.py remove-photo` takes it out of the next night's
copy, but earlier commits here still hold the file. When a photo has to be gone for good,
follow "Take a photo down" in `docs/gym-directory.md` in `boardhang-app`, which ends with
the step that replaces this repository's history.
