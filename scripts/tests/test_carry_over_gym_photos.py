"""Tests for scripts/carry_over_gym_photos.py, the one-off move of the site's ten photos into
the `gym_photos` table and the `gym-photos` bucket (no network).

The script reads the real files under site/public/gym-photos/, so these tests do too: they
and the script are deleted together with those files."""
import contextlib
import hashlib
import importlib.util
import io
import os
import pathlib
import re
import sys
import unittest
from unittest import mock

from catalog_fakes import GYM_PHOTOS_COLUMNS, GYMS_COLUMNS, ClampingServer, http_error

_SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
if str(_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS))
_spec = importlib.util.spec_from_file_location("carry_over_gym_photos", _SCRIPTS / "carry_over_gym_photos.py")
mod = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(mod)
rest = mod.rest    # catalog_lib, as the script imported it
photo = mod.photo  # gym_photo_lib, as the script imported it

REPO = _SCRIPTS.parent
SITE_PHOTOS = REPO / "site" / "public" / "gym-photos"
BASE = "https://x.supabase.co"
SERVICE_ENV = {"SUPABASE_URL": BASE, "SUPABASE_SERVICE_ROLE_KEY": "service", "SUPABASE_ANON_KEY": "anon"}
ANON_ENV = {"SUPABASE_URL": BASE, "SUPABASE_SERVICE_ROLE_KEY": "", "SUPABASE_ANON_KEY": "anon"}
BUCKET = photo.BUCKET

# The name each of the ten is stored under, in the list's order. Eight are the start of the
# site file's own SHA-256: those files go up byte for byte. The two marked "cut" lose an Exif
# and a Photoshop segment first, so their names are the start of the cut file's SHA-256.
STORED = (
    ("gym-0758", "board.jpg", "ddb12cff96b5e8df.jpg"),
    ("gym-0758", "boards.jpg", "4f096274985054d4.jpg"),
    ("gym-0454", "board.jpg", "24a8419e9ea712ac.jpg"),
    ("gym-0347", "board.jpg", "c587896840d49ffd.jpg"),
    ("gym-0651", "board.jpg", "469f023cda75c622.jpg"),
    ("gym-0710", "board.jpg", "fb11356a6fac743a.jpg"),
    ("gym-0759", "board.jpg", "cabf63cd84f6065d.jpg"),
    ("gym-0760", "board.jpg", "4151c39ec2ba4839.jpg"),
    ("gym-0334", "boards.jpg", "dcc95145e20d2f9f.jpg"),  # cut
    ("gym-0766", "board.jpg", "4076e331e7b1a3fa.jpg"),   # cut
)
CUT = {("gym-0334", "boards.jpg"), ("gym-0766", "board.jpg")}
PATHS = [f"{gym_id}/{name}" for gym_id, _, name in STORED]
GYM_IDS = sorted({gym_id for gym_id, _, _ in STORED})


def gym(gym_id, state="confirmed"):
    return {"id": gym_id, "slug": gym_id, "country_slug": "spain", "city_slug": "elche", "name": f"Gym {gym_id}",
            "country": "Spain", "city": "Elche", "lat": 38.2, "lng": -0.7, "address": None, "website": None,
            "led": None, "state": state, "boards": [], "updated_at": "2026-12-01T00:00:00+00:00"}


def site_bytes(gym_id, file):
    return (SITE_PHOTOS / gym_id / file).read_bytes()


class CarryOverCase(unittest.TestCase):
    def server(self, closed=(), without=(), photos=(), objects=None):
        gyms = [gym(g, "closed" if g in closed else "confirmed") for g in GYM_IDS if g not in without]
        return ClampingServer([], tables={"gyms": gyms, "gym_photos": [dict(r) for r in photos]},
                              columns={"gyms": GYMS_COLUMNS, "gym_photos": GYM_PHOTOS_COLUMNS},
                              buckets={BUCKET: dict(objects or {})},
                              bucket_limits={BUCKET: (photo.MAX_BYTES, (photo.MIME_TYPE,))})

    def run_cli(self, server, argv=(), env=SERVICE_ENV, urlopen=None):
        """Run the script; (stdout + stderr + exit message, exit code)."""
        out = io.StringIO()
        code = 0
        with mock.patch.object(sys, "argv", ["carry_over_gym_photos.py", *argv]), mock.patch.dict(os.environ, env), \
                mock.patch.object(rest, "urlopen", urlopen or server), mock.patch.object(rest.time, "sleep"), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            try:
                mod.main()
            except SystemExit as e:
                code = e.code
        if isinstance(code, str):
            return out.getvalue() + code, 1
        return out.getvalue(), code or 0

    def rows(self, server):
        return [(r["gym_id"], r["path"], r["alt"], r["credit"], r["position"]) for r in server.tables["gym_photos"]]

    def files(self, server):
        return {path: stored["data"] for path, stored in server.buckets[BUCKET].items()}

    def assert_all_ten(self, server):
        """Ten rows and ten files, none twice, each file what its name says, each gym's
        photos in the list's order."""
        rows = self.rows(server)
        self.assertEqual(sorted(r[1] for r in rows), sorted(PATHS))
        self.assertEqual(sorted(self.files(server)), sorted(PATHS))
        for path, data in self.files(server).items():
            self.assertEqual(photo.stored_name(data), path.rsplit("/", 1)[-1])
        by_gym = {}
        for gym_id, path, _, credit, position in sorted(rows, key=lambda r: (r[0], r[4])):
            by_gym.setdefault(gym_id, []).append(path)
            self.assertIsNone(credit)
        expected = {}
        for path in PATHS:
            expected.setdefault(path.split("/")[0], []).append(path)
        self.assertEqual(by_gym, expected)


class EntryTests(unittest.TestCase):
    def test_the_entries_are_the_sites_list(self):
        """The same gyms, files, descriptions and order as GYM_PHOTOS in site/lib/gym-photos.ts,
        and that list gives no photo a credit."""
        source = (REPO / "site" / "lib" / "gym-photos.ts").read_text(encoding="utf-8")
        listed = source.split("export const GYM_PHOTOS", 1)[1].split("\n}\n", 1)[0]
        self.assertNotIn("credit", listed)
        site = []
        for gym_id, body in re.findall(r"'(gym-\d+)': \[(.*?)\n?\s*\],", listed, flags=re.S):
            for file, alt in re.findall(r"\{ file: '([^']+)', alt: '([^']+)' \}", body):
                site.append((gym_id, file, alt))
        self.assertEqual(len(site), 10)
        self.assertEqual(list(mod.ENTRIES), site)

    def test_every_site_file_is_an_entry(self):
        on_disk = sorted((p.parent.name, p.name) for p in SITE_PHOTOS.glob("*/*") if p.is_file())
        self.assertEqual(sorted((gym_id, file) for gym_id, file, _ in mod.ENTRIES), on_disk)

    def test_the_stored_names_are_pinned(self):
        self.assertEqual([(gym_id, file) for gym_id, file, _ in mod.ENTRIES], [(g, f) for g, f, _ in STORED])
        for gym_id, file, name in STORED:
            data = site_bytes(gym_id, file)
            own = hashlib.sha256(data).hexdigest()[:16] + ".jpg"
            with self.subTest(gym_id=gym_id, file=file):
                self.assertEqual(photo.stored_name(photo.cut(data)), name)
                if (gym_id, file) in CUT:
                    self.assertNotEqual(name, own)
                else:
                    self.assertEqual(name, own, "this file goes up byte for byte")
                    self.assertEqual(photo.cut(data), data)

    def test_the_two_cut_files_lose_only_what_is_not_the_picture(self):
        for gym_id, file in sorted(CUT):
            data = site_bytes(gym_id, file)
            clean = photo.cut(data)
            self.assertEqual(len(data) - len(clean), 136)
            # the image data, from the first table to the end marker, is byte for byte the same
            tail = data[data.index(b"\xff\xdb"):]
            self.assertTrue(clean.endswith(tail))
            photo.check_clean(clean)


class CarryOverTests(CarryOverCase):
    def test_a_dry_run_writes_nothing_and_lists_ten_photos_of_nine_gyms(self):
        server = self.server()
        out, code = self.run_cli(server)
        self.assertEqual(code, 0, out)
        self.assertEqual(out.splitlines()[0], "Supabase project: x.supabase.co (not a project this script knows)")
        self.assertIn("DRY RUN", out)
        self.assertEqual(server.writes, [])
        self.assertEqual((self.rows(server), self.files(server)), ([], {}))
        self.assertIn("10 photos of 9 gyms", out)
        for path in PATHS:
            self.assertIn(path, out)
        self.assertIn("10 photos would be added", out)

    def test_apply_adds_all_ten_with_their_descriptions(self):
        server = self.server()
        out, code = self.run_cli(server, ["--apply"])
        self.assertEqual(code, 0, out)
        self.assert_all_ten(server)
        alts = {(gym_id, file): alt for gym_id, file, alt in mod.ENTRIES}
        for gym_id, file, name in STORED:
            (row,) = [r for r in self.rows(server) if r[1] == f"{gym_id}/{name}"]
            self.assertEqual(row[2], alts[(gym_id, file)])
        self.assertIn("10 photos added", out)
        self.assertIn("10 stored files fetched, and each matches its name", out)

    def test_eight_files_go_up_byte_for_byte_and_two_cut(self):
        server = self.server()
        self.run_cli(server, ["--apply"])
        for gym_id, file, name in STORED:
            stored = self.files(server)[f"{gym_id}/{name}"]
            if (gym_id, file) in CUT:
                self.assertEqual(stored, photo.cut(site_bytes(gym_id, file)))
            else:
                self.assertEqual(stored, site_bytes(gym_id, file))

    def test_palpa_roca_ends_with_board_before_boards(self):
        server = self.server()
        self.run_cli(server, ["--apply"])
        order = [r[1] for r in sorted((r for r in self.rows(server) if r[0] == "gym-0758"), key=lambda r: r[4])]
        self.assertEqual(order, ["gym-0758/ddb12cff96b5e8df.jpg", "gym-0758/4f096274985054d4.jpg"])

    def test_a_run_that_stops_after_four_photos_is_finished_by_a_second_run(self):
        server = self.server()
        uploads = []

        def stopping(req, timeout=None):
            if req.get_method() == "POST" and f"/storage/v1/object/{BUCKET}/" in req.full_url:
                uploads.append(req.full_url)
                if len(uploads) == 5:
                    raise http_error(400, b'{"statusCode":"500","error":"Internal","message":"boom"}')
            return server(req, timeout)

        out, code = self.run_cli(server, ["--apply"], urlopen=stopping)
        self.assertEqual(code, 1, out)
        self.assertEqual(len(self.rows(server)), 4)

        out, code = self.run_cli(server, ["--apply"])
        self.assertEqual(code, 0, out)
        self.assert_all_ten(server)
        self.assertIn("6 photos added", out)
        self.assertIn("4 were already there", out)

    def test_a_stop_between_a_files_upload_and_its_row_is_finished_too(self):
        server = self.server()
        server.fail_once("POST", "/rest/v1/gym_photos", http_error(400, b'{"message":"boom"}'))
        out, code = self.run_cli(server, ["--apply"])
        self.assertEqual(code, 1, out)
        self.assertEqual((len(self.rows(server)), len(self.files(server))), (0, 1))
        out, code = self.run_cli(server, ["--apply"])
        self.assertEqual(code, 0, out)
        self.assert_all_ten(server)

    def test_a_second_full_run_adds_nothing(self):
        server = self.server()
        self.run_cli(server, ["--apply"])
        writes = len(server.writes)
        for argv in ([], ["--apply"]):
            out, code = self.run_cli(server, argv)
            self.assertEqual(code, 0, out)
            self.assertEqual(len(server.writes), writes)
            self.assertIn("10 were already there", out)
        self.assert_all_ten(server)

    def test_a_closed_gym_is_reported_and_carried_over_all_the_same(self):
        server = self.server(closed=("gym-0710",))
        out, code = self.run_cli(server, ["--apply"])
        self.assertEqual(code, 0, out)
        self.assertIn("gym-0710", out)
        self.assertIn("is closed", out)
        self.assert_all_ten(server)

    def test_a_gym_the_table_lacks_stops_the_run_before_anything_is_written(self):
        server = self.server(without=("gym-0766",))
        for argv in ([], ["--apply"]):
            out, code = self.run_cli(server, argv)
            self.assertEqual(code, 1, out)
            self.assertIn("gym-0766", out)
            self.assertEqual(server.writes, [])

    def test_a_stored_file_that_is_not_what_its_name_says_fails_the_final_check(self):
        server = self.server()
        self.run_cli(server, ["--apply"])
        server.buckets[BUCKET][PATHS[3]]["data"] = b"another picture"
        server.cached.clear()
        out, code = self.run_cli(server, ["--apply"])
        self.assertEqual(code, 1, out)
        self.assertIn(PATHS[3], out)
        self.assertIn("does not match its name", out)

    def test_a_listed_photo_whose_file_the_bucket_lost_fails_the_final_check(self):
        server = self.server()
        self.run_cli(server, ["--apply"])
        del server.buckets[BUCKET][PATHS[3]]
        server.cached.clear()
        out, code = self.run_cli(server, ["--apply"])
        self.assertEqual(code, 1, out)
        self.assertIn(f"{PATHS[3]} is listed and the bucket does not hold it", out)

    def test_it_needs_the_service_role_key(self):
        server = self.server()
        out, code = self.run_cli(server, env=ANON_ENV)
        self.assertEqual(code, 1)
        self.assertIn("SUPABASE_SERVICE_ROLE_KEY", out)
        self.assertEqual(server.requests, [])


if __name__ == "__main__":
    unittest.main()
