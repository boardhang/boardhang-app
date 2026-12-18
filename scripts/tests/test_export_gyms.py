"""Tests for scripts/export_gyms.py, the nightly backup of the `gyms` table (no network).

The table is a `ClampingServer`; the photo list is a small file in a temp folder unless a test
reads the real one. Every run goes through `main`, as the workflow runs it."""
import contextlib
import importlib.util
import io
import json
import os
import pathlib
import random
import sys
import tempfile
import unittest
from unittest import mock

from catalog_fakes import GYMS_COLUMNS, ClampingServer, http_error

_SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
if str(_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS))
_spec = importlib.util.spec_from_file_location("export_gyms", _SCRIPTS / "export_gyms.py")
mod = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(mod)
lib = mod.lib    # gym_lib, as the script imported it
rest = mod.rest  # catalog_lib, as the script imported it

BASE = "https://x.supabase.co"
SERVICE_ENV = {"SUPABASE_URL": BASE, "SUPABASE_SERVICE_ROLE_KEY": "service", "SUPABASE_ANON_KEY": "anon"}
OLD = "the export as it stood\n"


def board(layout_id=3, angle=40, hold_sets=None, state=lib.CONFIRMED):
    """One entry of a `gyms` row's `boards`, as the table holds it."""
    return {"layout_id": layout_id, "angle": angle, "hold_sets": hold_sets, "state": state}


def gym(n, state=lib.UNCONFIRMED, boards=None, **changes):
    """A `gyms` row as the service key reads it, every column included."""
    if boards is None:
        boards = [board(state=state)] if state in lib.BOARD_STATES else []
    row = {"id": lib.format_id(n), "slug": f"gym-{n}", "country_slug": "sweden", "city_slug": "stockholm",
           "name": f"Gym {n}", "country": "Sweden", "city": "Stockholm", "lat": 59.3, "lng": 18.0,
           "address": None, "website": None, "instagram": None, "led": None, "state": state,
           "boards": boards, "updated_at": "2026-12-01T00:00:00+00:00"}
    row.update(changes)
    return row


def gyms(count=lib.MIN_GYMS, start=1):
    return [gym(n) for n in range(start, start + count)]


class ExportCase(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.out = os.path.join(self.dir.name, "export")
        self.photos = os.path.join(self.dir.name, "gym-photos.ts")
        self.write_photos("gym-0001")

    def write_photos(self, *ids):
        entries = "\n".join(f"  '{i}': [{{ file: 'board.jpg', alt: 'A board' }}]," for i in ids)
        with open(self.photos, "w", encoding="utf-8") as f:
            f.write("// Photos of the gyms (gym-photos.test.ts checks the files).\n"
                    f"export const GYM_PHOTOS: Record<string, GymPhoto[]> = {{\n{entries}\n}}\n")

    def server(self, rows, **kw):
        return ClampingServer([], tables={"gyms": rows}, columns={"gyms": GYMS_COLUMNS}, **kw)

    def run_cli(self, server, argv=None, env=SERVICE_ENV):
        """Run the script; (stdout + stderr + exit message, exit code)."""
        argv = ["--out", self.out] if argv is None else argv
        out = io.StringIO()
        code = 0
        with mock.patch.object(sys, "argv", ["export_gyms.py", *argv]), mock.patch.dict(os.environ, env), \
                mock.patch.object(rest, "urlopen", server), mock.patch.object(rest.time, "sleep"), \
                mock.patch.object(mod, "PHOTOS_PATH", self.photos), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            try:
                mod.main()
            except SystemExit as e:
                code = e.code
        if isinstance(code, str):
            return out.getvalue() + code, 1
        return out.getvalue(), code or 0

    def written(self):
        with open(self.out, encoding="utf-8") as f:
            return f.read()

    def records(self):
        return json.loads(self.written())

    def write_old(self):
        with open(self.out, "w", encoding="utf-8") as f:
            f.write(OLD)

    def assert_refused(self, output, code, *words):
        self.assertNotEqual(code, 0, output)
        self.assertEqual(self.written(), OLD, "the existing export must be left as it was")
        self.assertEqual(sorted(os.listdir(self.dir.name)), ["export", "gym-photos.ts"], "no temp file left")
        for word in words:
            self.assertIn(word, output)


class ShapeTests(ExportCase):
    def test_two_exports_of_the_same_rows_are_byte_identical(self):
        rows = gyms()
        output, code = self.run_cli(self.server(rows))
        self.assertEqual(code, 0, output)
        first = self.written()
        os.rename(self.out, self.out + ".first")
        output, code = self.run_cli(self.server(list(reversed(rows))))
        self.assertEqual(code, 0, output)
        self.assertEqual(self.written(), first)

    def test_one_gym_per_line_in_the_old_shape(self):
        output, code = self.run_cli(self.server(gyms()))
        self.assertEqual(code, 0, output)
        lines = self.written().split("\n")
        self.assertEqual(lines[0], "[")
        self.assertEqual(lines[-2:], ["]", ""])
        self.assertEqual(len(lines), lib.MIN_GYMS + 3)
        self.assertEqual(lines[1], json.dumps({
            "id": "gym-0001", "slug": "gym-1", "countrySlug": "sweden", "citySlug": "stockholm",
            "name": "Gym 1", "country": "Sweden", "city": "Stockholm", "lat": 59.3, "lng": 18.0,
            "address": None, "website": None, "instagram": None, "led": None, "state": "unconfirmed",
            "boards": []}) + ",")
        self.assertNotIn("updated_at", self.written())

    def test_a_pin_is_written_with_seven_decimals(self):
        rows = gyms(start=2) + [gym(1, lat=52.268090600000001, lng=13.404950012345678)]
        output, code = self.run_cli(self.server(rows))
        self.assertEqual(code, 0, output)
        line = self.written().split("\n")[1]
        self.assertIn('"lat": 52.2680906, "lng": 13.40495,', line)

    def test_board_entries_carry_the_board_name_and_the_keys_are_in_the_old_order(self):
        rows = gyms(start=2) + [gym(1, state=lib.CONFIRMED, boards=[
            board(3, 40, [5, 6]), board(3, 25, None, lib.REPORTED), board(5, 40, [17])])]
        output, code = self.run_cli(self.server(rows))
        self.assertEqual(code, 0, output)
        first = json.loads(self.written().split("\n")[1].rstrip(","))
        self.assertEqual(list(first), list(lib.GYM_KEYS))
        self.assertEqual([list(b) for b in first["boards"]], [list(lib.BOARD_ENTRY_KEYS)] * 3)
        self.assertEqual(first["boards"], [
            {"layoutId": 3, "angle": 40, "boardName": "MoonBoard 2024", "holdSets": [5, 6], "state": "confirmed"},
            {"layoutId": 3, "angle": 25, "boardName": "MoonBoard 2024", "holdSets": None, "state": "reported"},
            {"layoutId": 5, "angle": 40, "boardName": "MoonBoard Masters 2019", "holdSets": [17],
             "state": "confirmed"}])

    def test_a_hold_set_its_board_lacks_is_left_out_as_the_site_does(self):
        # A climber's report is checked by range only, so a listed board can carry one.
        rows = gyms(start=2) + [gym(1, state=lib.REPORTED, boards=[board(3, 40, [5, 99], lib.REPORTED)])]
        output, code = self.run_cli(self.server(rows))
        self.assertEqual(code, 0, output)
        self.assertEqual(self.records()[0]["boards"][0]["holdSets"], [5])

    def test_closed_gyms_are_exported_and_the_service_key_is_used(self):
        server = self.server(gyms(start=2) + [gym(1, state=lib.CLOSED)])
        output, code = self.run_cli(server)
        self.assertEqual(code, 0, output)
        self.assertEqual(self.records()[0]["state"], "closed")
        self.assertTrue(server.gets())
        self.assertTrue(all(r.get_header("Apikey") == "service" for r in server.requests))


class OrderTests(ExportCase):
    def test_rows_come_out_in_id_number_order_whatever_order_they_are_served_in(self):
        rows = gyms() + [gym(9999), gym(10000), gym(10001)]
        random.Random(7).shuffle(rows)
        server = self.server(rows)
        # Serve every page in a shuffled order, as a table that ignores `order` would.
        real_get = server._get

        def shuffled(req, table):
            response = real_get(req, table)
            page = json.loads(response.read())
            random.Random(len(page)).shuffle(page)
            response._body = json.dumps(page).encode()
            return response
        server._get = shuffled
        output, code = self.run_cli(server)
        self.assertEqual(code, 0, output)
        ids = [r["id"] for r in self.records()]
        self.assertEqual(ids, sorted(ids, key=lambda i: int(i[4:])))
        self.assertEqual(ids[-3:], ["gym-9999", "gym-10000", "gym-10001"])
        self.assertEqual(len(ids), lib.MIN_GYMS + 3)

    def test_reads_past_the_1000_row_clamp(self):
        server = self.server(gyms(1205))
        output, code = self.run_cli(server)
        self.assertEqual(code, 0, output)
        self.assertEqual(len(self.records()), 1205)
        self.assertGreaterEqual(len(server.gets()), 2)
        self.assertIn("wrote 1205 gyms", output)


class ChangeTests(ExportCase):
    def test_says_unchanged_and_leaves_the_file_alone_when_nothing_changed(self):
        self.run_cli(self.server(gyms()))
        before = os.stat(self.out).st_mtime_ns
        os.utime(self.out, ns=(before - 10**9, before - 10**9))
        output, code = self.run_cli(self.server(gyms()))
        self.assertEqual(code, 0, output)
        self.assertIn("unchanged", output)
        self.assertNotIn("wrote", output)
        self.assertEqual(os.stat(self.out).st_mtime_ns, before - 10**9)

    def test_one_changed_gym_is_one_changed_line(self):
        self.run_cli(self.server(gyms()))
        first = self.written().split("\n")
        rows = gyms()
        rows[41]["name"] = "Renamed"
        output, code = self.run_cli(self.server(rows))
        self.assertEqual(code, 0, output)
        self.assertIn(f"wrote {lib.MIN_GYMS} gyms", output)
        second = self.written().split("\n")
        self.assertEqual(len(first), len(second))
        self.assertEqual([n for n, (a, b) in enumerate(zip(first, second)) if a != b], [42])


class ShortReadTests(ExportCase):
    """The table refuses a delete, so its count only grows: a read with fewer gyms than the
    backup already holds is a broken one, however far above MIN_GYMS it is."""

    def test_fewer_gyms_than_the_last_export_writes_nothing(self):
        self.run_cli(self.server(gyms(lib.MIN_GYMS + 50)))
        before = self.written()
        output, code = self.run_cli(self.server(gyms(lib.MIN_GYMS + 49)))
        self.assertNotEqual(code, 0, output)
        self.assertEqual(self.written(), before, "the last export must be left as it was")
        self.assertIn(str(lib.MIN_GYMS + 49), output)
        self.assertIn(str(lib.MIN_GYMS + 50), output)

    def test_more_gyms_than_the_last_export_is_written(self):
        self.run_cli(self.server(gyms()))
        output, code = self.run_cli(self.server(gyms(lib.MIN_GYMS + 1)))
        self.assertEqual(code, 0, output)
        self.assertIn(f"wrote {lib.MIN_GYMS + 1} gyms", output)


class RefusalTests(ExportCase):
    def setUp(self):
        super().setUp()
        self.write_old()

    def test_a_failed_read_writes_nothing(self):
        server = self.server(gyms(), failures=[http_error(500)] * 4)
        output, code = self.run_cli(server)
        self.assert_refused(output, code, "500")

    def test_a_refused_request_writes_nothing(self):
        server = self.server(gyms(), failures=[http_error(401, b'{"message":"Invalid API key"}')])
        output, code = self.run_cli(server)
        self.assert_refused(output, code, "401")

    def test_fewer_than_min_gyms_writes_nothing(self):
        output, code = self.run_cli(self.server(gyms(lib.MIN_GYMS - 1)))
        self.assert_refused(output, code, "REFUSING", str(lib.MIN_GYMS - 1), str(lib.MIN_GYMS))

    def test_an_empty_table_writes_nothing(self):
        output, code = self.run_cli(self.server([]))
        self.assert_refused(output, code, "REFUSING")

    def test_a_row_validate_refuses_writes_nothing(self):
        bad = {
            "empty name": gym(1, name=" "),
            "board the app lacks": gym(1, state=lib.CONFIRMED, boards=[board(99, 40)]),
            "angle the app lacks": gym(1, state=lib.CONFIRMED, boards=[board(3, 30)]),
            "closed gym with a board": gym(1, state=lib.CLOSED, boards=[board()]),
            "board with the wrong keys": gym(1, state=lib.CONFIRMED, boards=[{"layout_id": 3}]),
            "board that is not a record": gym(1, state=lib.CONFIRMED, boards=["MoonBoard 2024"]),
            "boards that are not a list": gym(1, state=lib.CONFIRMED, boards={"layout_id": 3}),
            "pin at 0, 0": gym(1, lat=0, lng=0),
            "pin that is not a number": gym(1, lat="52.1"),
            "duplicate address": gym(1, slug="gym-2"),
            "unknown state": gym(1, state="gone"),
        }
        for why, row in bad.items():
            with self.subTest(why):
                server = ClampingServer([], tables={"gyms": gyms(start=2) + [row]})
                output, code = self.run_cli(server)
                self.assert_refused(output, code, "REFUSING", "gym-0001")

    def test_a_photo_id_the_table_lacks_writes_nothing(self):
        self.write_photos("gym-0001", "gym-0700")
        output, code = self.run_cli(self.server(gyms()))
        self.assert_refused(output, code, "REFUSING", "gym-0700")

    def test_a_missing_photo_list_writes_nothing(self):
        os.remove(self.photos)
        output, code = self.run_cli(self.server(gyms()))
        self.assertNotEqual(code, 0, output)
        self.assertEqual(self.written(), OLD)
        self.assertIn("REFUSING", output)

    def test_missing_address_or_key_exits_before_any_request(self):
        for env in ({**SERVICE_ENV, "SUPABASE_URL": ""}, {**SERVICE_ENV, "SUPABASE_SERVICE_ROLE_KEY": ""}):
            with self.subTest(env=env):
                server = self.server(gyms())
                output, code = self.run_cli(server, env=env)
                self.assertNotEqual(code, 0, output)
                self.assertIn("SUPABASE_SERVICE_ROLE_KEY", output)
                self.assertEqual(server.requests, [])
                self.assertEqual(self.written(), OLD)

    def test_the_output_path_is_required(self):
        server = self.server(gyms())
        output, code = self.run_cli(server, argv=[])
        self.assertNotEqual(code, 0, output)
        self.assertIn("--out", output)
        self.assertEqual(server.requests, [])

    def test_an_output_folder_that_does_not_exist_writes_nothing(self):
        server = self.server(gyms())
        output, code = self.run_cli(server, argv=["--out", os.path.join(self.dir.name, "nowhere", "export")])
        self.assertNotEqual(code, 0, output)
        self.assertEqual(server.requests, [])
        self.assertFalse(os.path.exists(os.path.join(self.dir.name, "nowhere")))


class PhotoIdTests(unittest.TestCase):
    def test_the_real_photo_list_yields_its_gym_ids(self):
        ids = mod.photo_ids(mod.PHOTOS_PATH)
        self.assertTrue(ids, "no gym id found in site/lib/gym-photos.ts: has its shape changed?")
        self.assertIn("gym-0758", ids)
        self.assertTrue(all(lib.format_id(int(i[4:])) == i for i in ids), ids)

    def test_only_the_keys_of_the_list_count(self):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "photos.ts")
            with open(path, "w", encoding="utf-8") as f:
                f.write("// Each file lives at site/public/gym-photos/<gym id>/<file>.\n"
                        "export const GYM_PHOTOS = {\n"
                        "  'gym-0012': [{ file: 'a.jpg', alt: 'x' }],\n"
                        '  "gym-10003": [{ file: \'b.jpg\', alt: \'y\' }],\n'
                        "}\n")
            self.assertEqual(mod.photo_ids(path), {"gym-0012", "gym-10003"})


if __name__ == "__main__":
    unittest.main()
