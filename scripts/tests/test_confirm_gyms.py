"""Tests for scripts/confirm_gyms.py: confirming gyms in the `gyms` table from a filled-in
sheet. No network, no DB: `ClampingServer` stands in for hosted PostgREST.

Run:  python3 scripts/tests/test_confirm_gyms.py
"""
import contextlib
import importlib.util
import io
import os
import pathlib
import sys
import tempfile
import unittest
from unittest import mock

from catalog_fakes import ClampingServer

_SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
if str(_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS))  # confirm_gyms imports gym_lib and gym_admin as siblings

_spec = importlib.util.spec_from_file_location("confirm_gyms", _SCRIPTS / "confirm_gyms.py")
confirm = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(confirm)
lib = confirm.lib    # the one gym_lib the script itself imported
rest = confirm.rest  # catalog_lib, as the script imported it

BASE = "https://x.supabase.co"
SERVICE_ENV = {"SUPABASE_URL": BASE, "SUPABASE_SERVICE_ROLE_KEY": "service", "SUPABASE_ANON_KEY": "anon"}
ANON_ENV = {"SUPABASE_URL": BASE, "SUPABASE_SERVICE_ROLE_KEY": "", "SUPABASE_ANON_KEY": "anon"}
STAMP = "2026-12-14T07:00:00+00:00"


def gym(n, state=lib.UNCONFIRMED, layout_id=3, angle=40, hold_sets=None):
    """A `gyms` row as PostgREST returns it."""
    has_board = state in lib.BOARD_STATES
    return {"id": lib.format_id(n), "slug": f"gym-{n}", "country_slug": "sweden", "city_slug": "stockholm",
            "name": f"Gym {n}", "country": "Sweden", "city": "Stockholm", "lat": 59.3, "lng": 18.0,
            "address": None, "website": None, "led": None, "state": state,
            "layout_id": layout_id if has_board else None, "angle": angle if has_board else None,
            "hold_sets": hold_sets if has_board else None,
            "reported_at": STAMP if state == lib.REPORTED else None, "updated_at": STAMP}


def row(n, confirm_cell="yes", board="2024", angle="40"):
    return {"id": lib.format_id(n), "name": f"Gym {n}", "confirm": confirm_cell, "board": board, "angle": angle}


class PlanTests(unittest.TestCase):
    def setUp(self):
        self.table = [gym(1), gym(2), gym(3), gym(4, lib.CLOSED)]

    def test_a_yes_row_confirms_the_gym_with_the_registry_s_board(self):
        plans, log, problems = confirm.plan_rows([row(1, board="Masters 2019", angle="25°")], self.table)
        self.assertEqual(problems, [])
        self.assertEqual([(g["id"], changes) for g, changes in plans],
                         [("gym-0001", {"state": "confirmed", "layout_id": 5, "angle": 25})])
        self.assertEqual(log, ["confirm  gym-0001  Gym 1, Stockholm: MoonBoard Masters 2019 at 25°"])

    def test_rows_not_marked_yes_are_left_alone_whatever_they_say(self):
        plans, log, problems = confirm.plan_rows(
            [row(1, ""), row(2, "no"), row(3, "maybe", board="nonsense", angle="x"), row(4, "")], self.table)
        self.assertEqual((plans, log, problems), ([], [], []))

    def test_the_inputs_are_not_changed_in_place(self):
        before = [dict(g) for g in self.table]
        confirm.plan_rows([row(1)], self.table)
        self.assertEqual(self.table, before)

    def test_board_names_are_read_loosely(self):
        for cell, layout in (("2016", 2), ("MoonBoard 2024", 3), ("masters  2017", 4), ("Mini 2025", 7)):
            plans, _, problems = confirm.plan_rows([row(1, board=cell)], self.table)
            self.assertEqual((problems, plans[0][1]["layout_id"]), ([], layout), cell)

    def test_bad_rows_are_problems_and_name_the_gym(self):
        _, _, problems = confirm.plan_rows([
            row(1, board=""), row(2, board="2018"), row(3, angle="steep"), row(4), row(99),
            row(1, board="Mini 2025", angle="25"),
        ], self.table)
        text = "\n".join(problems)
        self.assertIn("gym-0001 (Gym 1): needs both a board and an angle", text)
        self.assertIn("unknown board '2018'", text)
        self.assertIn("angle 'steep' is not a number", text)
        self.assertIn("gym-0004 (Gym 4): the gym is closed", text)
        self.assertIn("gym_admin.py reopen gym-0004", text)
        self.assertIn("gym-0099 (Gym 99): no such gym", text)
        self.assertIn("Mini MoonBoard 2025 has no 25° catalog", text)

    def test_a_gym_already_confirmed_that_way_is_not_written_again(self):
        plans, log, problems = confirm.plan_rows([row(1)], [gym(1, lib.CONFIRMED, hold_sets=[5, 6])])
        self.assertEqual((plans, log, problems), ([], [], []))

    def test_the_sheet_wins_over_a_climbers_report_of_another_setup(self):
        plans, log, problems = confirm.plan_rows([row(1, board="2016", angle="25")],
                                                 [gym(1, lib.REPORTED, hold_sets=[5, 6])])
        self.assertEqual(problems, [])
        self.assertEqual(plans[0][1], {"state": "confirmed", "layout_id": 2, "angle": 25, "hold_sets": None})
        self.assertEqual(log, ["confirm  gym-0001  Gym 1, Stockholm: MoonBoard 2016 at 25°"
                               "  (was reported: MoonBoard 2024 at 40°, Hold Set D (5), Hold Set E (6))"])

    def test_a_report_of_the_same_board_keeps_its_hold_sets(self):
        plans, log, problems = confirm.plan_rows([row(1)], [gym(1, lib.REPORTED, hold_sets=[5, 6])])
        self.assertEqual((problems, plans[0][1]), ([], {"state": "confirmed"}))
        self.assertIn("(was reported: the same board)", log[0])

    def test_a_gym_marked_yes_twice_with_different_boards_is_a_problem(self):
        plans, _, problems = confirm.plan_rows([row(1), row(1)], self.table)
        self.assertEqual((len(plans), problems), (1, []))
        _, _, problems = confirm.plan_rows([row(1), row(1, board="2016")], self.table)
        self.assertIn("gym-0001 (Gym 1): marked yes twice, with different boards", "\n".join(problems))

    def test_every_board_offered_is_one_of_the_six_layouts(self):
        self.assertEqual(sorted(layout for layout, _, _ in confirm.BOARDS.values()), [2, 3, 4, 5, 6, 7])

    def test_the_sheet_s_boards_come_from_the_shared_table(self):
        self.assertEqual(set(confirm.BOARDS), {"2016", "masters 2017", "masters 2019", "2024", "mini 2020", "mini 2025"})
        for layout_id, name, angles in confirm.BOARDS.values():
            board = lib.BOARDS[layout_id]
            self.assertEqual((name, angles), (board.name, board.angles))


class CliTests(unittest.TestCase):
    HEADER = "id;name;what the gym wrote;CONFIRM? (yes / leave empty);board (2016, 2024);angle (25 / 40)\n"

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = tmp.name
        self.sheet = os.path.join(tmp.name, "sheet.csv")

    def write_sheet(self, *lines):
        pathlib.Path(self.sheet).write_text(self.HEADER + "".join(f"{line}\n" for line in lines),
                                            encoding="utf-8-sig")

    def server(self, gyms, **kw):
        return ClampingServer([], tables={"gyms": gyms, "gym_reports": [], "gym_flags": []}, **kw)

    def run_cli(self, argv, server, env=SERVICE_ENV):
        out = io.StringIO()
        code = 0
        with mock.patch.object(sys, "argv", ["confirm_gyms.py", self.sheet, *argv]), \
                mock.patch.dict(os.environ, env), mock.patch.object(rest, "urlopen", server), \
                contextlib.redirect_stdout(out):
            try:
                confirm.main()
            except SystemExit as e:
                code = e.code
        if isinstance(code, str):
            return out.getvalue() + code, 1
        return out.getvalue(), code or 0

    def setup_of(self, server, n):
        r = server.row(lib.format_id(n), "gyms")
        return r["state"], r["layout_id"], r["angle"], r["hold_sets"]

    def test_a_sheet_reads_back_by_the_first_words_of_its_headers(self):
        self.write_sheet("gym-0002;Gym 2;40 degree board;yes;2016;40")
        (read,) = confirm.read_sheet(self.sheet)
        self.assertEqual((read["id"], read["confirm"], read["board"], read["angle"]), ("gym-0002", "yes", "2016", "40"))

    def test_a_row_marked_yes_updates_the_table_row(self):
        self.write_sheet("gym-0001;Gym 1;;;;", "gym-0002;Gym 2;40 degree board;yes;2016;40",
                         "gym-0003;Gym 3;;no;2024;25")
        server = self.server([gym(1), gym(2), gym(3)])
        out, code = self.run_cli(["--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.setup_of(server, 2), ("confirmed", 2, 40, None))
        self.assertEqual(self.setup_of(server, 1)[0], "unconfirmed")
        self.assertEqual(self.setup_of(server, 3)[0], "unconfirmed")
        self.assertEqual(len(server.writes), 1)
        method, url, body = server.writes[0]
        self.assertEqual((method, body), ("PATCH", {"state": "confirmed", "layout_id": 2, "angle": 40}))
        self.assertIn("id=eq.gym-0002", url)
        self.assertIn("state=eq.unconfirmed", url)  # conditional on the state that was read
        self.assertIn("confirm  gym-0002  Gym 2, Stockholm: MoonBoard 2016 at 40°", out)
        self.assertIn("sync_gyms.py pull", out)

    def test_it_no_longer_writes_the_gym_file(self):
        self.write_sheet("gym-0001;Gym 1;;yes;2024;40")
        before = pathlib.Path(lib.GYMS_PATH).read_bytes() if os.path.exists(lib.GYMS_PATH) else None
        with mock.patch.object(lib, "write_gyms", side_effect=AssertionError("the file must not be written")), \
                mock.patch.object(lib, "write_text_atomic", side_effect=AssertionError("no file write")):
            out, code = self.run_cli(["--apply"], self.server([gym(1)]))
        self.assertEqual(code, 0, out)
        after = pathlib.Path(lib.GYMS_PATH).read_bytes() if os.path.exists(lib.GYMS_PATH) else None
        self.assertEqual(before, after)
        self.assertEqual(os.listdir(self.dir), ["sheet.csv"])

    def test_without_apply_it_writes_nothing(self):
        self.write_sheet("gym-0001;Gym 1;;yes;2024;40")
        server = self.server([gym(1)])
        out, code = self.run_cli([], server)
        self.assertEqual(code, 0, out)
        self.assertIn("DRY RUN", out)
        self.assertIn("confirm  gym-0001", out)
        self.assertEqual(server.writes, [])
        self.assertTrue(server.gets())

    def test_a_bad_row_stops_the_whole_load(self):
        self.write_sheet("gym-0001;Gym 1;;yes;2024;40", "gym-0002;Gym 2;;yes;2018;40")
        server = self.server([gym(1), gym(2)])
        out, code = self.run_cli(["--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("Nothing written", out)
        self.assertIn("unknown board '2018'", out)
        self.assertEqual(server.writes, [])
        self.assertEqual(self.setup_of(server, 1)[0], "unconfirmed")

    def test_a_row_for_a_closed_gym_stops_the_whole_load(self):
        self.write_sheet("gym-0001;Gym 1;;yes;2024;40", "gym-0002;Gym 2;;yes;2024;40")
        server = self.server([gym(1), gym(2, lib.CLOSED)])
        out, code = self.run_cli(["--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("gym-0002 (Gym 2): the gym is closed", out)
        self.assertEqual(server.writes, [])

    def test_the_sheet_wins_over_a_report_and_says_what_was_there(self):
        self.write_sheet("gym-0001;Gym 1;;yes;2016;25")
        server = self.server([gym(1, lib.REPORTED, hold_sets=[5])])
        out, code = self.run_cli(["--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.setup_of(server, 1), ("confirmed", 2, 25, None))
        self.assertIn("was reported: MoonBoard 2024 at 40°", out)

    def test_running_the_same_sheet_again_writes_nothing(self):
        self.write_sheet("gym-0001;Gym 1;;yes;2024;40")
        server = self.server([gym(1)])
        self.run_cli(["--apply"], server)
        del server.writes[:]
        out, code = self.run_cli(["--apply"], server)
        self.assertEqual(code, 0)
        self.assertEqual(server.writes, [])
        self.assertIn("no row is marked yes", out)

    def test_it_needs_the_service_role_key_the_dry_run_too(self):
        self.write_sheet("gym-0001;Gym 1;;yes;2024;40")
        server = self.server([gym(1)])
        out, code = self.run_cli([], server, env=ANON_ENV)
        self.assertEqual(code, 1)
        self.assertIn("SUPABASE_SERVICE_ROLE_KEY", out)
        self.assertEqual(server.requests, [])

    def test_a_gym_that_changed_underneath_is_reported_and_the_rest_are_written(self):
        """A climber's report lands between the read and the write: that row is not overwritten
        blind, the others go through, and the exit says to run again."""
        self.write_sheet("gym-0001;Gym 1;;yes;2024;40", "gym-0002;Gym 2;;yes;2024;40")
        server = self.server([gym(1), gym(2)])
        real = server.__call__

        def racing(req, timeout=None):
            if req.get_method() == "PATCH" and "gym-0001" in req.full_url:
                server.row("gym-0001", "gyms").update(state="reported", layout_id=2, angle=40, reported_at=STAMP)
            return real(req, timeout)

        out, code = self.run_cli(["--apply"], racing)
        self.assertEqual(code, 1)
        self.assertIn("gym-0001", out)
        self.assertIn("changed while this ran", out)
        self.assertEqual(self.setup_of(server, 1), ("reported", 2, 40, None))
        self.assertEqual(self.setup_of(server, 2), ("confirmed", 3, 40, None))


if __name__ == "__main__":
    unittest.main()
