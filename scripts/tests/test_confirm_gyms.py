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

from catalog_fakes import GYMS_COLUMNS, ClampingServer, http_error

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
R, C = lib.REPORTED, lib.CONFIRMED


def board(layout_id=3, angle=40, hold_sets=None, state=C):
    """One entry of a `gyms` row's `boards`, as the table holds it."""
    return {"layout_id": layout_id, "angle": angle, "hold_sets": hold_sets, "state": state}


def gym(n, state=lib.UNCONFIRMED, layout_id=3, angle=40, hold_sets=None, boards=None):
    """A `gyms` row as PostgREST returns it. `boards` gives its list; without it a reported or
    confirmed gym lists the one board the other arguments describe, in the gym's state."""
    if boards is None:
        boards = [board(layout_id, angle, hold_sets, state)] if state in lib.BOARD_STATES else []
    return {"id": lib.format_id(n), "slug": f"gym-{n}", "country_slug": "sweden", "city_slug": "stockholm",
            "name": f"Gym {n}", "country": "Sweden", "city": "Stockholm", "lat": 59.3, "lng": 18.0,
            "address": None, "website": None, "led": None, "state": state, "boards": boards, "updated_at": STAMP}


def row(n, confirm_cell="yes", board="2024", angle="40"):
    return {"id": lib.format_id(n), "name": f"Gym {n}", "confirm": confirm_cell, "board": board, "angle": angle}


def pairs(boards):
    """Boards as (layout id, angle, hold sets, state), to compare."""
    return [(b["layout_id"], b["angle"], b["hold_sets"], b["state"]) for b in boards]


class PlanTests(unittest.TestCase):
    def setUp(self):
        self.table = [gym(1), gym(2), gym(3), gym(4, lib.CLOSED)]

    def test_a_yes_row_confirms_the_gym_with_the_registry_s_board(self):
        plans, log, problems = confirm.plan_rows([row(1, board="Masters 2019", angle="25°")], self.table)
        self.assertEqual(problems, [])
        self.assertEqual([(g["id"], pairs(boards)) for g, boards in plans],
                         [("gym-0001", [(5, 25, None, "confirmed")])])
        self.assertEqual(log, ["confirm  gym-0001  Gym 1, Stockholm: MoonBoard Masters 2019 at 25°, "
                               "hold sets not known"])

    def test_rows_not_marked_yes_are_left_alone_whatever_they_say(self):
        plans, log, problems = confirm.plan_rows(
            [row(1, ""), row(2, "no"), row(3, "maybe", board="nonsense", angle="x"), row(4, "")], self.table)
        self.assertEqual((plans, log, problems), ([], [], []))

    def test_the_inputs_are_not_changed_in_place(self):
        table = [gym(1, R, hold_sets=[5]), gym(2)]
        before = [dict(g, boards=[dict(b) for b in g["boards"]]) for g in table]
        confirm.plan_rows([row(1), row(1, board="2016"), row(2)], table)
        self.assertEqual(table, before)

    def test_board_names_are_read_loosely(self):
        for cell, layout in (("2016", 2), ("MoonBoard 2024", 3), ("masters  2017", 4), ("Mini 2025", 7)):
            plans, _, problems = confirm.plan_rows([row(1, board=cell)], self.table)
            self.assertEqual((problems, plans[0][1][0]["layout_id"]), ([], layout), cell)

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

    def test_a_board_already_confirmed_is_not_written_again(self):
        plans, log, problems = confirm.plan_rows([row(1)], [gym(1, C, hold_sets=[5, 6])])
        self.assertEqual((plans, log, problems), ([], [], []))

    def test_a_board_a_climber_reported_is_confirmed_with_its_hold_sets(self):
        plans, log, problems = confirm.plan_rows([row(1)], [gym(1, R, hold_sets=[5, 6])])
        self.assertEqual(problems, [])
        self.assertEqual(pairs(plans[0][1]), [(3, 40, [5, 6], "confirmed")])
        self.assertEqual(log, ["confirm  gym-0001  Gym 1, Stockholm: MoonBoard 2024 at 40°, Hold Set D (5), "
                               "Hold Set E (6)  (a climber reported it)"])

    def test_another_board_is_added_and_the_line_names_what_the_gym_also_lists(self):
        """The sheet no longer replaces what a climber reported: the gym lists both, and the
        line says so, so a wrong one can be taken off."""
        plans, log, problems = confirm.plan_rows([row(1, board="2016", angle="25")], [gym(1, R, hold_sets=[5, 6])])
        self.assertEqual(problems, [])
        self.assertEqual(pairs(plans[0][1]), [(2, 25, None, "confirmed"), (3, 40, [5, 6], "reported")])
        self.assertEqual(log, ["confirm  gym-0001  Gym 1, Stockholm: MoonBoard 2016 at 25°, hold sets not known"
                               "  (the gym also lists MoonBoard 2024 at 40°, Hold Set D (5), Hold Set E (6) "
                               "(reported))"])

    def test_two_rows_for_one_gym_with_different_boards_add_both_in_one_plan(self):
        plans, log, problems = confirm.plan_rows(
            [row(1, board="Masters 2019"), row(2), row(1, board="2016", angle="25"), row(1, board="2016")],
            self.table)
        self.assertEqual(problems, [])
        self.assertEqual([g["id"] for g, _ in plans], ["gym-0001", "gym-0002"])
        self.assertEqual(pairs(plans[0][1]),
                         [(2, 40, None, "confirmed"), (2, 25, None, "confirmed"), (5, 40, None, "confirmed")])
        self.assertEqual(len(log), 4)
        self.assertNotIn("also lists", "\n".join(log))  # every board of the gym is on the sheet

    def test_one_row_already_confirmed_and_one_new_writes_the_new_one(self):
        plans, log, problems = confirm.plan_rows([row(1), row(1, board="Masters 2017", angle="25")],
                                                 [gym(1, C, hold_sets=[5])])
        self.assertEqual(problems, [])
        self.assertEqual(pairs(plans[0][1]), [(3, 40, [5], "confirmed"), (4, 25, None, "confirmed")])
        self.assertEqual(len(log), 1)
        self.assertIn("MoonBoard Masters 2017 at 25°", log[0])

    def test_two_rows_for_one_gym_with_the_same_board_and_angle_are_a_problem(self):
        plans, _, problems = confirm.plan_rows([row(1), row(2), row(1, board="MoonBoard 2024", angle="40°")],
                                               self.table)
        self.assertEqual(problems, ["gym-0001 (Gym 1): marked yes twice with MoonBoard 2024 at 40°; "
                                    "keep one row for a board"])

    def test_a_reported_board_with_hold_set_ids_its_board_lacks_is_confirmed_without_them(self):
        plans, log, problems = confirm.plan_rows([row(1)], [gym(1, R, hold_sets=[1, 5])])
        self.assertEqual(problems, [])
        self.assertEqual(pairs(plans[0][1]), [(3, 40, [5], "confirmed")])

    def test_another_gym_s_board_with_such_ids_does_not_stop_the_load(self):
        """A board the sheet does not name stays exactly as it is."""
        table = [gym(1, R, boards=[board(3, 40, [1], state=R)])]
        plans, log, problems = confirm.plan_rows([row(1, board="2016")], table)
        self.assertEqual(problems, [])
        self.assertEqual(pairs(plans[0][1]), [(2, 40, None, "confirmed"), (3, 40, [1], "reported")])

    def test_a_gym_whose_boards_cannot_be_read_is_a_problem(self):
        _, _, problems = confirm.plan_rows([row(1)], [gym(1, C, boards=[board(99, 40)])])
        self.assertIn("gym-0001 (Gym 1): the gym holds boards this script cannot read", "\n".join(problems))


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
        """A project whose `gyms` table behaves like the real one: its columns and no other,
        and an `updated_at` that every write changes."""
        return ClampingServer([], tables={"gyms": gyms, "gym_reports": [], "gym_flags": []},
                              stamped=("gyms",), columns={"gyms": GYMS_COLUMNS}, **kw)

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

    def listed(self, server, n):
        r = server.row(lib.format_id(n), "gyms")
        return r["state"], pairs(r["boards"])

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
        self.assertEqual(self.listed(server, 2), ("confirmed", [(2, 40, None, "confirmed")]))
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        self.assertEqual(self.listed(server, 3), ("unconfirmed", []))
        self.assertEqual(len(server.writes), 1)
        method, url, body = server.writes[0]
        self.assertEqual((method, body), ("PATCH", {"state": "confirmed", "boards": [
            {"layout_id": 2, "angle": 40, "hold_sets": None, "state": "confirmed"}]}))
        self.assertIn("id=eq.gym-0002", url)
        # conditional on the row exactly as it was read
        self.assertIn("updated_at=eq." + rest.quote(STAMP, safe=""), url)
        self.assertIn("confirm  gym-0002  Gym 2, Stockholm: MoonBoard 2016 at 40°", out)
        self.assertIn("sync_gyms.py pull", out)

    def test_two_rows_for_one_gym_with_different_boards_add_both_in_one_write(self):
        self.write_sheet("gym-0001;Gym 1;;yes;Masters 2019;40", "gym-0001;Gym 1;;yes;Masters 2017;25",
                         "gym-0002;Gym 2;;yes;2024;40")
        server = self.server([gym(1), gym(2)])
        out, code = self.run_cli(["--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1),
                         ("confirmed", [(4, 25, None, "confirmed"), (5, 40, None, "confirmed")]))
        self.assertEqual([url.count("gym-0001") for _, url, _ in server.writes], [1, 0])  # one write per gym
        self.assertIn("2 gyms written", out)

    def test_a_repeated_board_an_unknown_gym_or_a_closed_gym_marked_yes_stops_the_load(self):
        for lines, said in ((["gym-0001;Gym 1;;yes;2024;40", "gym-0002;Gym 2;;yes;2016;40",
                              "gym-0002;Gym 2;;yes;2016;40"],
                             "gym-0002 (Gym 2): marked yes twice with MoonBoard 2016 at 40°"),
                            (["gym-0001;Gym 1;;yes;2024;40", "gym-0077;Gym 77;;yes;2024;40"],
                             "gym-0077 (Gym 77): no such gym"),
                            (["gym-0001;Gym 1;;yes;2024;40", "gym-0003;Gym 3;;yes;2024;40"],
                             "gym-0003 (Gym 3): the gym is closed")):
            self.write_sheet(*lines)
            server = self.server([gym(1), gym(2), gym(3, lib.CLOSED)])
            out, code = self.run_cli(["--apply"], server)
            self.assertEqual(code, 1, said)
            self.assertIn("Nothing written", out)
            self.assertIn(said, out)
            self.assertEqual(server.writes, [])
            self.assertEqual(self.listed(server, 1), ("unconfirmed", []))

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
        self.write_sheet("gym-0001;Gym 1;;yes;2024;40", "gym-0001;Gym 1;;yes;2016;40")
        server = self.server([gym(1)])
        out, code = self.run_cli([], server)
        self.assertEqual(code, 0, out)
        self.assertIn("DRY RUN", out)
        self.assertIn("confirm  gym-0001", out)
        self.assertIn("2 boards on 1 gym would be confirmed", out)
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
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))

    def test_a_reported_gym_keeps_the_climbers_board_beside_the_sheets_and_says_so(self):
        self.write_sheet("gym-0001;Gym 1;;yes;2016;25")
        server = self.server([gym(1, R, hold_sets=[5])])
        out, code = self.run_cli(["--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(2, 25, None, "confirmed"), (3, 40, [5], "reported")]))
        self.assertIn("the gym also lists MoonBoard 2024 at 40°, Hold Set D (5) (reported)", out)

    def test_running_the_same_sheet_again_writes_nothing(self):
        self.write_sheet("gym-0001;Gym 1;;yes;2024;40", "gym-0001;Gym 1;;yes;2024;25")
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
                server.change_row("gym-0001", "gyms", state="reported", boards=[board(2, 40, state=R)])
            return real(req, timeout)

        out, code = self.run_cli(["--apply"], racing)
        self.assertEqual(code, 1)
        self.assertIn("gym-0001", out)
        self.assertIn("changed while this ran", out)
        self.assertEqual(self.listed(server, 1), ("reported", [(2, 40, None, "reported")]))
        self.assertEqual(self.listed(server, 2), ("confirmed", [(3, 40, None, "confirmed")]))
        self.assertIn("1 gym written", out)

    def test_a_write_that_fails_names_the_gym_it_stopped_at(self):
        self.write_sheet("gym-0001;Gym 1;;yes;2024;40", "gym-0002;Gym 2;;yes;2024;40", "gym-0003;Gym 3;;yes;2024;40")
        server = self.server([gym(1), gym(2), gym(3)])
        real = server.__call__

        def failing(req, timeout=None):
            if req.get_method() == "PATCH" and "gym-0002" in req.full_url:
                raise http_error(400, b"boom")
            return real(req, timeout)

        out, code = self.run_cli(["--apply"], failing)
        self.assertEqual(code, 1)
        self.assertIn("PATCH failed (400)", out)
        self.assertIn("Stopped at gym-0002 after 1 gym written", out)
        self.assertIn("Run the same command again", out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, None, "confirmed")]))
        self.assertEqual(self.listed(server, 3), ("unconfirmed", []))


if __name__ == "__main__":
    unittest.main()
