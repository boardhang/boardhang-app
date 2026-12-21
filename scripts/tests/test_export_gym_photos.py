"""Tests for scripts/export_gym_photos.py, the nightly backup of the gym photos (no network).

The `gym_photos` table and the `gym-photos` bucket are a `ClampingServer`. Every run goes
through `main`, as the workflow runs it, into a folder that stands for a clone of the private
backup repository."""
import contextlib
import importlib.util
import io
import json
import os
import pathlib
import shutil
import sys
import tempfile
import unittest
from unittest import mock

from catalog_fakes import GYM_PHOTOS_COLUMNS, ClampingServer, http_error

_SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
if str(_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS))
_spec = importlib.util.spec_from_file_location("export_gym_photos", _SCRIPTS / "export_gym_photos.py")
mod = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(mod)
rest = mod.rest    # catalog_lib, as the script imported it
photo = mod.photo  # gym_photo_lib, as the script imported it

BASE = "https://x.supabase.co"
SERVICE_ENV = {"SUPABASE_URL": BASE, "SUPABASE_SERVICE_ROLE_KEY": "service", "SUPABASE_ANON_KEY": "anon"}
ANON_ENV = {"SUPABASE_URL": BASE, "SUPABASE_SERVICE_ROLE_KEY": "", "SUPABASE_ANON_KEY": "anon"}
BUCKET = photo.BUCKET
README = "# the private repository's README\n"


def content(n):
    """The bytes of photo number `n`. The export checks a file against its name and does not
    look inside it, so any bytes do."""
    return b"photo number %d" % n


def path_of(gym, n):
    return f"gym-{gym:04d}/{photo.stored_name(content(n))}"


def row(n, gym=1, position=0, alt=None, credit=None, **changes):
    """A `gym_photos` row as the service key reads it: photo number `n`, of gym `gym`."""
    made = {"id": n, "gym_id": f"gym-{gym:04d}", "path": path_of(gym, n), "alt": alt or f"Photo {n}",
            "credit": credit, "position": position, "created_at": "2026-12-21T00:00:00+00:00"}
    made.update(changes)
    return made


def objects(rows):
    """The bucket as it should be for these rows: one file per row, at its path."""
    return {r["path"]: content(r["id"]) for r in rows}


class ExportCase(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.out = pathlib.Path(self.dir.name, "clone")
        self.out.mkdir()
        (self.out / "README.md").write_text(README, encoding="utf-8")
        (self.out / ".git").mkdir()
        (self.out / ".git" / "HEAD").write_text("ref: refs/heads/main\n", encoding="utf-8")

    def server(self, rows, stored=None, **kw):
        """A project with these photo rows and, unless `stored` gives the bucket, their files."""
        return ClampingServer([], tables={"gym_photos": [dict(r) for r in rows]},
                              columns={"gym_photos": GYM_PHOTOS_COLUMNS},
                              buckets={BUCKET: objects(rows) if stored is None else dict(stored)}, **kw)

    def run_cli(self, server, argv=None, env=SERVICE_ENV):
        """Run the script; (stdout + stderr + exit message, exit code)."""
        argv = ["--out", str(self.out)] if argv is None else argv
        out = io.StringIO()
        code = 0
        with mock.patch.object(sys, "argv", ["export_gym_photos.py", *argv]), mock.patch.dict(os.environ, env), \
                mock.patch.object(rest, "urlopen", server), mock.patch.object(rest.time, "sleep"), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            try:
                mod.main()
            except SystemExit as e:
                code = e.code
        if isinstance(code, str):
            return out.getvalue() + code, 1
        return out.getvalue(), code or 0

    def tree(self):
        """Everything in the folder: each file's bytes by its path, and each empty folder."""
        found = {}
        for folder, folders, files in os.walk(self.out):
            here = pathlib.Path(folder)
            if not folders and not files:
                found[str(here.relative_to(self.out)) + "/"] = None
            for name in files:
                found[str((here / name).relative_to(self.out))] = (here / name).read_bytes()
        return found

    def listed(self):
        """The records of the written list."""
        return json.loads((self.out / "gym-photos.json").read_text(encoding="utf-8"))

    def photo_files(self):
        return {name: data for name, data in self.tree().items() if name.startswith("photos/")}

    def fetches(self, server):
        """The requests that fetched a file from the bucket."""
        return [r for r in server.requests
                if r.get_method() == "GET" and f"/storage/v1/object/authenticated/{BUCKET}/" in r.full_url]

    def assert_names_no_gym_or_file(self, out, rows):
        """The workflow's log is public: a fault says which row, by its number alone."""
        for r in rows:
            self.assertNotIn(r["path"].rsplit("/", 1)[-1], out)
            self.assertNotIn(r["gym_id"], out)

    def assert_refused(self, server, *words):
        """The run exits non-zero, says each of `words`, and leaves the folder as it was."""
        before = self.tree()
        out, code = self.run_cli(server)
        self.assertEqual(code, 1, out)
        self.assertIn("REFUSING", out)
        for word in words:
            self.assertIn(word, out)
        self.assertEqual(self.tree(), before)
        return out


class ExportTests(ExportCase):
    def test_a_first_run_writes_the_list_and_every_file(self):
        rows = [row(1, gym=2, position=0), row(2, gym=1, position=5, credit="Photo: Gym 1"), row(3, gym=1, position=-1)]
        server = self.server(rows)
        out, code = self.run_cli(server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.photo_files(), {f"photos/{r['path']}": content(r["id"]) for r in rows})
        for name, data in self.photo_files().items():
            self.assertEqual(photo.stored_name(data), name.rsplit("/", 1)[-1])
        # sorted by gym, then by the place in the gym's order; the columns a restore needs
        self.assertEqual(self.listed(), [
            {"gym_id": "gym-0001", "path": path_of(1, 3), "alt": "Photo 3", "credit": None, "position": -1},
            {"gym_id": "gym-0001", "path": path_of(1, 2), "alt": "Photo 2", "credit": "Photo: Gym 1", "position": 5},
            {"gym_id": "gym-0002", "path": path_of(2, 1), "alt": "Photo 1", "credit": None, "position": 0},
        ])
        self.assertIn("3 photos of 2 gyms", out)
        self.assertIn("3 files fetched", out)
        self.assertEqual(server.writes, [])

    def test_the_list_is_one_photo_per_line(self):
        self.run_cli(self.server([row(1), row(2, position=1)]))
        text = (self.out / "gym-photos.json").read_text(encoding="utf-8")
        self.assertEqual(len(text.splitlines()), 4)  # [, two photos, ]
        self.assertTrue(text.endswith("]\n"))

    def test_photos_with_the_same_position_are_ordered_by_id(self):
        self.run_cli(self.server([row(9, position=1), row(4, position=1), row(6, position=0)]))
        self.assertEqual([r["path"] for r in self.listed()], [path_of(1, 6), path_of(1, 4), path_of(1, 9)])

    def test_gyms_are_ordered_by_number(self):
        self.run_cli(self.server([row(1, gym=10000), row(2, gym=9999)]))
        self.assertEqual([r["gym_id"] for r in self.listed()], ["gym-9999", "gym-10000"])

    def test_zero_rows_is_an_empty_list_and_no_file(self):
        out, code = self.run_cli(self.server([]))
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(), [])
        self.assertEqual(self.photo_files(), {})
        self.assertIn("0 photos", out)

    def test_nothing_else_in_the_folder_is_touched(self):
        self.run_cli(self.server([row(1)]))
        tree = self.tree()
        self.assertEqual(tree["README.md"], README.encode())
        self.assertEqual(tree[".git/HEAD"], b"ref: refs/heads/main\n")
        self.assertEqual(sorted(tree), [".git/HEAD", "README.md", "gym-photos.json", f"photos/{path_of(1, 1)}"])

    def test_a_second_run_with_nothing_changed_fetches_nothing_and_changes_nothing(self):
        rows = [row(1), row(2, gym=2)]
        self.run_cli(self.server(rows))
        before = self.tree()
        server = self.server(rows)
        out, code = self.run_cli(server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.fetches(server), [])
        self.assertEqual(self.tree(), before)
        self.assertIn("unchanged", out)

    def test_a_new_photo_fetches_only_that_file(self):
        self.run_cli(self.server([row(1)]))
        server = self.server([row(1), row(2, position=1)])
        out, code = self.run_cli(server)
        self.assertEqual(code, 0, out)
        self.assertEqual(len(self.fetches(server)), 1)
        self.assertEqual(len(self.photo_files()), 2)
        self.assertIn("1 file fetched", out)

    def test_a_removed_row_takes_its_file_and_its_line_away(self):
        self.run_cli(self.server([row(1), row(2, gym=2)]))
        server = self.server([row(1)])
        out, code = self.run_cli(server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.photo_files(), {f"photos/{path_of(1, 1)}": content(1)})  # and no empty gym-0002 folder
        self.assertEqual([r["path"] for r in self.listed()], [path_of(1, 1)])
        self.assertIn("1 file removed", out)
        self.assertEqual(self.fetches(server), [])

    def test_the_last_photo_removed_leaves_an_empty_list(self):
        self.run_cli(self.server([row(1)]))
        out, code = self.run_cli(self.server([]))
        self.assertEqual(code, 0, out)
        self.assertEqual((self.listed(), self.photo_files()), ([], {}))

    def test_a_changed_description_rewrites_the_list_and_fetches_nothing(self):
        self.run_cli(self.server([row(1)]))
        server = self.server([row(1, alt="The board, seen from the door")])
        out, code = self.run_cli(server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed()[0]["alt"], "The board, seen from the door")
        self.assertEqual(self.fetches(server), [])

    def test_more_rows_than_one_page_are_all_exported(self):
        # past the 1000-row page of a table read and the 100-entry page of a bucket listing,
        # for the gym folders and for the files of one gym
        per_gym = rest.STORAGE_PAGE + 7
        rows = [row(n, gym=1 + n // per_gym, position=n) for n in range(1, 1003)]
        rows += [row(2000 + g, gym=100 + g) for g in range(rest.STORAGE_PAGE + 3)]
        server = self.server(rows)
        out, code = self.run_cli(server)
        self.assertEqual(code, 0, out)
        self.assertEqual(len(self.listed()), len(rows))
        self.assertEqual(self.photo_files(), {f"photos/{r['path']}": content(r["id"]) for r in rows})

    def test_a_file_in_the_folder_that_is_not_what_its_name_says_is_fetched_again(self):
        self.run_cli(self.server([row(1)]))
        (self.out / "photos" / path_of(1, 1)).write_bytes(b"half a file")
        server = self.server([row(1)])
        out, code = self.run_cli(server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.photo_files(), {f"photos/{path_of(1, 1)}": content(1)})
        self.assertEqual(len(self.fetches(server)), 1)

    def test_a_file_in_the_photos_folder_that_no_row_lists_is_removed(self):
        self.run_cli(self.server([row(1)]))
        (self.out / "photos" / "gym-0001" / "0123456789abcdef.jpg").write_bytes(b"x")
        (self.out / "photos" / "gym-0500").mkdir()
        (self.out / "photos" / "gym-0500" / "0123456789abcdef.jpg").write_bytes(b"x")
        out, code = self.run_cli(self.server([row(1)]))
        self.assertEqual(code, 0, out)
        self.assertEqual(sorted(self.photo_files()), [f"photos/{path_of(1, 1)}"])
        self.assertIn("2 files removed", out)

    def test_the_output_gives_counts_and_no_file_name(self):
        rows = [row(1), row(2, gym=2)]
        for server in (self.server(rows), self.server(rows), self.server(rows[:1])):
            out, code = self.run_cli(server)
            self.assertEqual(code, 0, out)
            for r in rows:
                self.assertNotIn(r["path"].rsplit("/", 1)[-1], out)
                self.assertNotIn(r["gym_id"], out)


class RefusalTests(ExportCase):
    def test_a_row_whose_file_is_missing_from_the_bucket(self):
        rows = [row(1), row(2, gym=2)]
        out = self.assert_refused(self.server(rows, stored=objects(rows[:1])), "row 2: its file is not in the bucket",
                                  "1 problem")
        self.assert_names_no_gym_or_file(out, rows)

    def test_a_row_whose_file_the_folder_holds_but_the_bucket_has_lost(self):
        rows = [row(1), row(2, gym=2)]
        self.run_cli(self.server(rows))
        server = self.server(rows, stored=objects(rows[:1]))
        self.assert_refused(server, "row 2: its file is not in the bucket")
        self.assertEqual(self.fetches(server), [])

    def test_a_file_in_the_bucket_that_no_row_lists(self):
        rows = [row(1)]
        stray = path_of(1, 77)
        out = self.assert_refused(self.server(rows, stored={**objects(rows), stray: content(77)}),
                                  "1 file in the bucket that no row lists", "photos --orphans")
        # it may be a photo that is being taken down: the public log does not give its address
        self.assertNotIn(stray.rsplit("/", 1)[-1], out)

    def test_a_stray_file_at_the_buckets_top_or_deeper_is_a_fault_too(self):
        for stray in ("notes.txt", "gym-0001/deeper/x.jpg"):
            with self.subTest(stray):
                self.assert_refused(self.server([row(1)], stored={**objects([row(1)]), stray: b"x"}),
                                    "1 file in the bucket that no row lists")

    def test_a_file_whose_content_does_not_match_its_name(self):
        rows = [row(1), row(2, gym=2)]
        out = self.assert_refused(self.server(rows, stored={**objects(rows), path_of(2, 2): b"another picture"}),
                                  "row 2: the content of its file does not match its name")
        self.assert_names_no_gym_or_file(out, rows)

    def test_every_fault_is_reported_in_one_run(self):
        rows = [row(1), row(2, gym=2), row(3, gym=3)]
        stored = {path_of(2, 2): b"another picture", path_of(3, 3): content(3), "stray.jpg": b"x"}
        self.assert_refused(self.server(rows, stored=stored), "row 1: its file is not in the bucket",
                            "row 2: the content of its file does not match its name",
                            "1 file in the bucket that no row lists", "3 problems")

    def test_a_row_that_breaks_a_rule_is_refused_before_any_file_is_fetched(self):
        bad = {
            "a path outside the gym's folder": row(1, path="gym-0002/" + photo.stored_name(content(1))),
            "a path that climbs out": row(1, path="gym-0001/../../../etc/x.jpg"),
            "a name of another shape": row(1, path="gym-0001/board.jpg"),
            "an absolute path": row(1, path="/etc/passwd"),
            "a gym id of another shape": row(1, gym_id="../..", path="../../" + photo.stored_name(content(1))),
            "a blank description": row(1, alt="  "),
            "a blank credit": row(1, credit=""),
            "a position that is not a number": row(1, position="1"),
        }
        for why, bad_row in bad.items():
            with self.subTest(why):
                server = self.server([bad_row, row(2, gym=2)], stored=objects([row(1), row(2, gym=2)]))
                self.assert_refused(server, "row 1")
                self.assertEqual(self.fetches(server), [])

    def test_two_rows_with_one_path(self):
        rows = [row(1), row(2, path=path_of(1, 1))]
        self.assert_refused(self.server(rows, stored=objects(rows[:1])), "more than one row")

    def test_a_failed_table_read_writes_nothing(self):
        self.run_cli(self.server([row(1)]))
        before = self.tree()
        server = self.server([row(1), row(2)])
        server.fail_once("GET", "", http_error(400, b'{"message":"boom"}'))
        out, code = self.run_cli(server)
        self.assertEqual(code, 1, out)
        self.assertEqual(self.tree(), before)

    def test_a_failed_listing_or_fetch_writes_nothing(self):
        for method, ending in (("POST", f"/storage/v1/object/list/{BUCKET}"), ("GET", path_of(2, 2))):
            with self.subTest(ending):
                before = self.tree()
                server = self.server([row(1), row(2, gym=2)])
                server.fail_once(method, ending, http_error(400, b'{"statusCode":"403","error":"Unauthorized"}'))
                out, code = self.run_cli(server)
                self.assertEqual(code, 1, out)
                self.assertEqual(self.tree(), before)

    def test_the_folder_must_exist(self):
        server = self.server([row(1)])
        out, code = self.run_cli(server, argv=["--out", str(self.out / "missing")])
        self.assertEqual(code, 1)
        self.assertIn("does not exist", out)
        self.assertEqual(server.requests, [])

    def test_it_needs_the_service_role_key(self):
        server = self.server([row(1)])
        before = self.tree()
        out, code = self.run_cli(server, env=ANON_ENV)
        self.assertEqual(code, 1)
        self.assertIn("SUPABASE_SERVICE_ROLE_KEY", out)
        self.assertEqual(server.requests, [])
        self.assertEqual(self.tree(), before)

    def test_a_photos_folder_that_holds_anything_but_stored_photos_is_refused(self):
        """The export removes the files no row lists, so it only works in a folder an export
        wrote: a hand run with --out at a folder with a `photos` folder of its own deletes
        nothing there."""
        strays = ("holiday.png", "gym-0001/notes.txt", "gym-0001/deeper/0123456789abcdef.jpg",
                  "albums/0123456789abcdef.jpg", "gym-1/0123456789abcdef.jpg", "gym-0001/0123456789ABCDEF.jpg")
        for stray in strays:
            with self.subTest(stray):
                file = self.out / "photos" / stray
                file.parent.mkdir(parents=True)
                file.write_bytes(b"mine")
                self.assert_refused(self.server([row(1)]), "not a folder an export wrote")
                self.assertEqual(file.read_bytes(), b"mine")
                shutil.rmtree(self.out / "photos")

    def test_a_link_in_place_of_a_folder_is_refused(self):
        """A link under `photos/` would send a write or a delete somewhere else."""
        elsewhere = pathlib.Path(self.dir.name, "elsewhere")
        elsewhere.mkdir()
        (elsewhere / "keep.txt").write_text("keep")
        for make in (lambda: (self.out / "photos").symlink_to(elsewhere, target_is_directory=True),
                     lambda: ((self.out / "photos").mkdir(),
                              (self.out / "photos" / "gym-0001").symlink_to(elsewhere, target_is_directory=True))):
            with self.subTest():
                make()
                self.assert_refused(self.server([row(1)]), "through no link")
                self.assertEqual(os.listdir(elsewhere), ["keep.txt"])
                for link in (self.out / "photos" / "gym-0001", self.out / "photos"):
                    if link.is_symlink():
                        link.unlink()
                if (self.out / "photos").exists():
                    (self.out / "photos").rmdir()


if __name__ == "__main__":
    unittest.main()
