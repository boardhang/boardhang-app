"""Tests for scripts/gym_admin.py, the owner's tool for gym states, boards, reports and flags.
No network, no DB: `ClampingServer` stands in for hosted PostgREST.

Run:  python3 scripts/tests/test_gym_admin.py
"""
import contextlib
import datetime
import importlib.util
import io
import os
import pathlib
import re
import sys
import unittest
import urllib.parse
from unittest import mock

from catalog_fakes import GYMS_COLUMNS, ClampingServer, http_error

_SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
if str(_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS))
_spec = importlib.util.spec_from_file_location("gym_admin", _SCRIPTS / "gym_admin.py")
mod = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(mod)
lib = mod.lib    # gym_lib, as the script imported it
rest = mod.rest  # catalog_lib, as the script imported it

BASE = "https://x.supabase.co"
SERVICE_ENV = {"SUPABASE_URL": BASE, "SUPABASE_SERVICE_ROLE_KEY": "service", "SUPABASE_ANON_KEY": "anon"}
ANON_ENV = {"SUPABASE_URL": BASE, "SUPABASE_SERVICE_ROLE_KEY": "", "SUPABASE_ANON_KEY": "anon"}

NOW = datetime.datetime(2026, 12, 14, 12, 0, tzinfo=datetime.timezone.utc)
DEV_A = "aaaaaaaa-0000-4000-8000-000000000001"
DEV_B = "bbbbbbbb-0000-4000-8000-000000000002"
DEV_C = "cccccccc-0000-4000-8000-000000000003"
USER_A = "a1a1a1a1-0000-4000-8000-00000000000a"
USER_B = "b2b2b2b2-0000-4000-8000-00000000000b"
R, C = lib.REPORTED, lib.CONFIRMED
DOCS = _SCRIPTS.parent / "docs" / "gym-directory.md"
RLO = chr(0x202e)  # RIGHT-TO-LEFT OVERRIDE, never typed literally in this file
BS = chr(92)      # one backslash


def at(hours_ago):
    """A timestamp `hours_ago` before NOW, as PostgREST returns one."""
    return (NOW - datetime.timedelta(hours=hours_ago)).isoformat()


def board(layout_id=3, angle=40, hold_sets=None, state=C):
    """One entry of a `gyms` row's `boards`, as the table holds it."""
    return {"layout_id": layout_id, "angle": angle, "hold_sets": hold_sets, "state": state}


def gym(n, state=lib.UNCONFIRMED, layout_id=3, angle=40, hold_sets=None, boards=None):
    """A `gyms` row. `boards` gives its list; without it a reported or confirmed gym lists the
    one board the other arguments describe, in the gym's state."""
    if boards is None:
        boards = [board(layout_id, angle, hold_sets, state)] if state in lib.BOARD_STATES else []
    return {"id": lib.format_id(n), "slug": f"gym-{n}", "country_slug": "sweden", "city_slug": "stockholm",
            "name": f"Gym {n}", "country": "Sweden", "city": "Stockholm", "lat": 59.3, "lng": 18.0,
            "address": None, "website": None, "led": None, "state": state, "boards": boards,
            "updated_at": at(100)}


def report(report_id, n, device=DEV_A, hours_ago=5, applied=True, voided=False, layout_id=3, angle=40,
           hold_sets=None, user=None, further=False):
    return {"id": report_id, "gym_id": lib.format_id(n), "device_id": device, "user_id": user,
            "layout_id": layout_id, "angle": angle, "hold_sets": hold_sets, "applied": applied,
            "voided": voided, "further": further, "created_at": at(hours_ago)}


def flag(flag_id, n, device=DEV_B, hours_ago=3, suggested=(None, None, None), note=None, resolved=False,
         listed=None, about=(None, None), user=None):
    return {"id": flag_id, "gym_id": lib.format_id(n), "device_id": device, "user_id": user,
            "listed_boards": [board(state=R)] if listed is None else listed,
            "about_layout_id": about[0], "about_angle": about[1],
            "suggested_layout_id": suggested[0], "suggested_angle": suggested[1],
            "suggested_hold_sets": suggested[2], "note": note, "resolved": resolved, "created_at": at(hours_ago)}


SETTINGS_OPEN = {"id": True, "reports_open": True, "flags_open": True}


class AdminCase(unittest.TestCase):
    def server(self, gyms=(), reports=(), flags=(), settings=SETTINGS_OPEN, **kw):
        """A project whose `gyms` table behaves like the real one: its columns and no other,
        and an `updated_at` that every write changes."""
        return ClampingServer([], tables={"gyms": gyms, "gym_reports": reports, "gym_flags": flags,
                                          "gym_report_settings": [settings] if settings else []},
                              stamped=("gyms",), columns={"gyms": GYMS_COLUMNS}, **kw)

    def run_cli(self, argv, server, env=SERVICE_ENV, urlopen=None):
        """Run the script; (stdout + stderr + exit message, exit code)."""
        out = io.StringIO()
        code = 0
        with mock.patch.object(sys, "argv", ["gym_admin.py", *argv]), mock.patch.dict(os.environ, env), \
                mock.patch.object(rest, "urlopen", urlopen or server), mock.patch.object(mod, "now", lambda: NOW), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            try:
                mod.main()
            except SystemExit as e:
                code = e.code
        if isinstance(code, str):
            return out.getvalue() + code, 1
        return out.getvalue(), code or 0

    def run_racing(self, argv, server, before=None, after=None):
        """Run the script with something else happening around its write to `gyms`: `before`
        runs just before that write reaches the table, `after` just after it has."""
        def racing(req, timeout=None):
            is_gym_update = req.get_method() == "PATCH" and "/rest/v1/gyms?" in req.full_url
            if is_gym_update and before:
                before()
            answer = server(req, timeout)
            if is_gym_update and after:
                after()
            return answer
        return self.run_cli(argv, server, urlopen=racing)

    def listed(self, server, n):
        """A gym's state and its boards, each as (layout id, angle, hold sets, state)."""
        row = server.row(lib.format_id(n), "gyms")
        return row["state"], [(b["layout_id"], b["angle"], b["hold_sets"], b["state"]) for b in row["boards"]]

    def state(self, server, n):
        return server.row(lib.format_id(n), "gyms")["state"]

    def voided(self, server):
        return {r["id"]: r["voided"] for r in server.tables["gym_reports"]}

    def gym_writes(self, server):
        return [(url, body) for method, url, body in server.writes if "/rest/v1/gyms?" in url]


class FlagsTests(AdminCase):
    def test_flags_groups_a_gyms_flags_and_shows_each_suggestion(self):
        server = self.server(
            gyms=[gym(1, R, hold_sets=[5, 6]), gym(2, C, layout_id=2, angle=25)],
            flags=[flag(1, 1, suggested=(2, 40, None), note="it is the 2016 board", hours_ago=2),
                   flag(2, 1, DEV_C, suggested=(3, 25, [5, 6, 7]), hours_ago=30),
                   flag(3, 1, DEV_A, hours_ago=1),
                   flag(4, 2, suggested=(5, 25, None), listed=[board(2, 25)])])
        out, code = self.run_cli(["flags"], server)
        self.assertEqual(code, 0, out)
        self.assertIn("4 open flags on 2 gyms", out)
        first, second = out.index("gym-0001 (Gym 1, Stockholm)"), out.index("gym-0002 (Gym 2, Stockholm)")
        self.assertLess(first, second)  # the gym with the most flags first
        block = out[first:second]
        self.assertIn("3 open flags", block)
        self.assertIn("now reported: MoonBoard 2024 at 40°, Hold Set D (5), Hold Set E (6)", block)
        self.assertIn("suggests MoonBoard 2016 at 40°, hold sets not known", block)
        self.assertIn("suggests MoonBoard 2024 at 25°, Hold Set D (5), Hold Set E (6), Hold Set F (7)", block)
        self.assertIn("no suggestion", block)
        self.assertIn('note: "it is the 2016 board"', block)
        self.assertIn("2 h ago", block)
        self.assertIn("1 d ago", block)
        self.assertIn("suggests MoonBoard Masters 2019 at 25°", out[second:])
        self.assertEqual(server.writes, [])

    def test_a_flag_shows_every_board_the_gym_lists_and_the_one_it_is_about(self):
        two = [board(4, 25, [11, 12], R), board(5, 40)]
        server = self.server(gyms=[gym(1, C, boards=two)],
                             flags=[flag(1, 1, listed=two, about=(4, 25), suggested=(4, 40, None), note="steeper")])
        out, code = self.run_cli(["flags"], server)
        self.assertEqual(code, 0, out)
        self.assertIn("now confirmed: MoonBoard Masters 2017 at 25°, Hold Set A (11), Hold Set B (12) "
                      "(reported); MoonBoard Masters 2019 at 40°, hold sets not known", out)
        self.assertIn("about MoonBoard Masters 2017 at 25°: suggests MoonBoard Masters 2017 at 40°", out)
        self.assertNotIn("listed then", out)  # the gym lists what the flag saw

    def test_an_addition_is_listed_under_its_own_heading_and_a_correction_under_the_other(self):
        listed = [board(2, 40)]
        server = self.server(
            gyms=[gym(1, C, layout_id=2), gym(2, C, layout_id=2)],
            flags=[flag(1, 1, listed=listed, suggested=(2, 25, None), about=(2, 40), note="the angle is wrong"),
                   flag(2, 2, listed=listed, suggested=(2, 25, None), about=(2, 40),
                        note=mod.ADDITION_PREFIX + " It tilts."),
                   flag(3, 2, DEV_C, listed=listed, suggested=(5, 40, [17]), note=mod.ADDITION_PREFIX, user=USER_A)])
        out, code = self.run_cli(["flags"], server)
        self.assertEqual(code, 0, out)
        corrections, additions = out.index("SOMETHING LISTED IS NOT RIGHT (1)"), out.index("A BOARD TO ADD (2)")
        self.assertLess(corrections, additions)
        first, second = out[corrections:additions], out[additions:]
        self.assertIn("gym-0001", first)
        self.assertNotIn("gym-0002", first)
        self.assertIn("about MoonBoard 2016 at 40°: suggests MoonBoard 2016 at 25°", first)
        self.assertIn("gym-0002 (Gym 2, Stockholm): 2 open flags", second)
        self.assertNotIn("gym-0001", second)
        self.assertIn("about MoonBoard 2016 at 40°: add MoonBoard 2016 at 25°, hold sets not known", second)
        self.assertIn("#3  3 h ago  add MoonBoard Masters 2019 at 40°, Hold Set A (17)", second)
        self.assertIn(f"device {DEV_C}  (signed in)", second)
        self.assertIn("add-board", second)

    def test_only_corrections_or_only_additions_print_one_heading(self):
        server = self.server(gyms=[gym(1, C)], flags=[flag(1, 1, note=mod.ADDITION_PREFIX, suggested=(2, 40, None))])
        out, _ = self.run_cli(["flags"], server)
        self.assertIn("A BOARD TO ADD (1)", out)
        self.assertNotIn("SOMETHING LISTED IS NOT RIGHT", out)
        server = self.server(gyms=[gym(1, C)], flags=[flag(1, 1, note="wrong angle")])
        out, _ = self.run_cli(["flags"], server)
        self.assertIn("SOMETHING LISTED IS NOT RIGHT (1)", out)
        self.assertNotIn("A BOARD TO ADD", out)

    def test_a_resolved_flag_is_not_listed(self):
        server = self.server(gyms=[gym(1, R), gym(2, R)],
                             flags=[flag(1, 1, note="open one"), flag(2, 2, note="an old complaint", resolved=True)])
        out, _ = self.run_cli(["flags"], server)
        self.assertIn("open one", out)
        self.assertNotIn("an old complaint", out)
        self.assertNotIn("gym-0002", out)
        self.assertIn("1 open flag on 1 gym", out)

    def test_a_note_with_control_characters_prints_escaped(self):
        note = "wrong\x1b[2J\x1b[31m board\nsecond line" + RLO + "evil\\"
        server = self.server(gyms=[gym(1, R)], flags=[flag(1, 1, note=note)])
        out, _ = self.run_cli(["flags"], server)
        self.assertNotIn("\x1b", out)
        self.assertNotIn(RLO, out)
        self.assertIn(r'note: "wrong\x1b[2J\x1b[31m board\nsecond line' + BS + r'u202eevil\\"', out)

    def test_the_flag_shows_what_was_listed_when_it_differs_from_now(self):
        server = self.server(gyms=[gym(1, C, layout_id=2, angle=40)],
                             flags=[flag(1, 1, listed=[board(3, 40, state=R)]), flag(2, 1, DEV_C, listed=[])])
        out, _ = self.run_cli(["flags"], server)
        self.assertIn("listed then: MoonBoard 2024 at 40°", out)
        self.assertIn("listed then: no board", out)

    def test_a_snapshot_this_script_cannot_read_is_printed_and_does_not_stop_the_list(self):
        server = self.server(gyms=[gym(1, C)], flags=[flag(1, 1, listed=[{"layout_id": 99}, "x" + RLO], note="odd")])
        out, code = self.run_cli(["flags"], server)
        self.assertEqual(code, 0, out)
        self.assertIn("listed then: layout 99 (not a board the app has)", out)
        self.assertIn("; board x" + BS + "u202e", out)
        self.assertNotIn(RLO, out)
        self.assertIn('note: "odd"', out)

    def test_no_open_flags_says_so(self):
        out, code = self.run_cli(["flags"], self.server(gyms=[gym(1)]))
        self.assertEqual(code, 0)
        self.assertIn("No open flags.", out)

    def test_a_flag_on_a_gym_the_table_lacks_is_still_listed(self):
        out, _ = self.run_cli(["flags"], self.server(flags=[flag(1, 9, note="orphan")]))
        self.assertIn("gym-0009 (not in the gyms table)", out)
        self.assertIn("orphan", out)


class ReportsTests(AdminCase):
    def test_reports_prints_the_24_hour_counts_beside_their_limits(self):
        reports = [report(1, 1, hours_ago=30), report(2, 2, hours_ago=23), report(3, 2, DEV_B, 2, applied=False),
                   report(4, 3, DEV_C, 1, voided=True), report(5, 2, DEV_C, 3, layout_id=5, user=USER_A, further=True),
                   report(6, 1, DEV_B, 40, layout_id=5, user=USER_B, further=True),
                   report(7, 1, DEV_C, 4, layout_id=4, user=USER_B, further=True, voided=True)]
        flags = [flag(1, 1, hours_ago=25), flag(2, 2, hours_ago=1, resolved=True)]
        server = self.server(gyms=[gym(1, R), gym(2, R), gym(3)], reports=reports, flags=flags)
        out, code = self.run_cli(["reports"], server)
        self.assertEqual(code, 0, out)
        self.assertIn("Last 24 hours: 5 of 200 reports, 1 of 200 flags.", out)
        # an undone further board still counts, as it does in the function
        self.assertIn("Boards added to a gym that already listed one: 2 of 20.", out)
        self.assertIn("Reports are open, flags are open.", out)
        self.assertEqual(server.writes, [])

    def test_reports_lists_recent_reports_newest_first_applied_or_not(self):
        reports = [report(1, 1, hours_ago=30, hold_sets=[5]), report(2, 2, DEV_B, 2, applied=False, layout_id=2),
                   report(3, 3, DEV_C, 1, voided=True)]
        server = self.server(gyms=[gym(1, R), gym(2, C), gym(3)], reports=reports)
        out, _ = self.run_cli(["reports"], server)
        lines = [line for line in out.splitlines() if "gym-000" in line]
        self.assertEqual([line.split()[0] for line in lines], ["#3", "#2", "#1"])
        self.assertIn("applied, undone since", lines[0])
        self.assertIn("not applied", lines[1])
        self.assertIn("MoonBoard 2016 at 40°", lines[1])
        self.assertIn(DEV_B, lines[1])
        self.assertIn("applied", lines[2])
        self.assertIn("Hold Set D (5)", lines[2])
        self.assertIn("1 d ago", lines[2])

    def test_a_report_says_whether_its_sender_was_signed_in_and_whether_it_added_a_further_board(self):
        reports = [report(1, 1), report(2, 1, DEV_B, 2, layout_id=5, user=USER_A, further=True),
                   report(3, 1, DEV_C, 1, layout_id=5, angle=25, applied=False, user=USER_B)]
        server = self.server(gyms=[gym(1, C, boards=[board(3, 40), board(5, 40, state=R)])], reports=reports)
        out, _ = self.run_cli(["reports"], server)
        third, second, first = [line for line in out.splitlines() if "gym-0001" in line]
        self.assertIn("MoonBoard 2024 at 40°", first)
        self.assertIn("[applied]", first)
        self.assertIn("(not signed in)", first)
        self.assertIn("MoonBoard Masters 2019 at 40°", second)
        self.assertIn("[applied, added to a gym that listed a board]", second)
        self.assertIn(f"(signed in, account {USER_A})", second)
        self.assertIn("MoonBoard Masters 2019 at 25°", third)
        self.assertIn("[not applied (the gym already listed that board type)]", third)
        self.assertIn(f"(signed in, account {USER_B})", third)

    def test_limit_cuts_the_list_but_not_the_counts(self):
        reports = [report(i, i, hours_ago=i) for i in range(1, 6)]
        out, _ = self.run_cli(["reports", "--limit", "2"], self.server(reports=reports))
        self.assertEqual(len([line for line in out.splitlines() if line.strip().startswith("#")]), 2)
        self.assertIn("5 of 200 reports", out)

    def test_a_reached_limit_is_called_out(self):
        reports = [report(i, 1, hours_ago=1) for i in range(1, 201)]
        out, _ = self.run_cli(["reports", "--limit", "1"], self.server(gyms=[gym(1)], reports=reports))
        self.assertIn("200 of 200 reports", out)
        self.assertIn("LIMIT REACHED: further reports are refused", out)
        self.assertNotIn("boards for a gym that lists one are refused", out)
        # an undone report still counts, so the advice must not promise that undoing frees the limit
        self.assertIn("Undoing reports does not free the limit", out)

    def test_the_reached_limit_for_further_boards_is_called_out(self):
        reports = [report(i, i, hours_ago=1, layout_id=5, user=USER_A, further=True) for i in range(1, 21)]
        out, _ = self.run_cli(["reports", "--limit", "1"], self.server(reports=reports))
        self.assertIn("already listed one: 20 of 20.", out)
        self.assertIn("LIMIT REACHED: further boards for a gym that lists one are refused", out)

    def test_a_paused_switch_shows(self):
        server = self.server(settings={"id": True, "reports_open": False, "flags_open": True})
        out, _ = self.run_cli(["reports"], server)
        self.assertIn("Reports are PAUSED, flags are open.", out)


class AddBoardTests(AdminCase):
    def add(self, server, gym_id="gym-0001", board_name="2024", angle="40", *more):
        return self.run_cli(["add-board", gym_id, "--board", board_name, "--angle", angle, *more, "--apply"], server)

    def test_add_board_on_a_gym_with_no_board_confirms_it_with_that_board(self):
        server = self.server(gyms=[gym(1)])
        out, code = self.add(server, "gym-0001", "Masters 2019", "25")
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(5, 25, None, "confirmed")]))
        self.assertIn("adds MoonBoard Masters 2019 at 25°, hold sets not known, confirmed", out)
        self.assertIn("was unconfirmed", out)
        self.assertIn("now confirmed: MoonBoard Masters 2019 at 25°", out)
        self.assertIn("1 board added", out)

    def test_add_board_on_a_gym_with_another_board_lists_both_in_order(self):
        server = self.server(gyms=[gym(1, C, layout_id=5, angle=40, hold_sets=[17])])
        out, code = self.add(server, "gym-0001", "2016", "40")
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1),
                         ("confirmed", [(2, 40, None, "confirmed"), (5, 40, [17], "confirmed")]))
        self.assertEqual(len(self.gym_writes(server)), 1)

    def test_ae12_a_wall_that_tilts_lists_the_same_board_type_at_both_angles(self):
        """AE12. A gym listing a 2016 at 40°; the owner adds a 2016 at 25°: the gym lists both."""
        server = self.server(gyms=[gym(1, C, layout_id=2, angle=40, hold_sets=[2, 3])])
        out, code = self.add(server, "gym-0001", "2016", "25")
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1),
                         ("confirmed", [(2, 40, [2, 3], "confirmed"), (2, 25, None, "confirmed")]))  # 40° first

    def test_add_board_of_a_listed_reported_board_confirms_it_and_keeps_its_hold_sets(self):
        server = self.server(gyms=[gym(1, R, hold_sets=[5, 6])], reports=[report(1, 1)])
        out, code = self.add(server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, [5, 6], "confirmed")]))
        self.assertIn("confirms MoonBoard 2024 at 40°, Hold Set D (5), Hold Set E (6), which a climber reported", out)
        self.assertEqual(self.voided(server), {1: False})  # the report stays on the record

    def test_add_board_with_hold_sets_replaces_those_of_a_listed_board(self):
        server = self.server(gyms=[gym(1, C, boards=[board(3, 40, [5, 6]), board(5, 40, [17], R)])])
        out, code = self.add(server, "gym-0001", "2024", "40", "--hold-sets", "7, 5,5")
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1),
                         ("confirmed", [(3, 40, [5, 7], "confirmed"), (5, 40, [17], "reported")]))
        self.assertIn("corrects the hold sets of MoonBoard 2024 at 40°", out)
        out, code = self.add(server, "gym-0001", "2024", "40", "--hold-sets", "unknown")
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1)[1][0], (3, 40, None, "confirmed"))

    def test_add_board_with_hold_sets_stores_them_sorted_and_without_duplicates(self):
        server = self.server(gyms=[gym(1)])
        self.add(server, "gym-0001", "2024", "40", "--hold-sets", "7, 5,5,6")
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, [5, 6, 7], "confirmed")]))

    def test_add_board_refuses_a_closed_gym_and_names_reopen(self):
        server = self.server(gyms=[gym(1, lib.CLOSED)])
        out, code = self.add(server)
        self.assertEqual(code, 1)
        self.assertIn("is closed", out)
        self.assertIn("reopen", out)
        self.assertEqual(server.writes, [])

    def test_add_board_refuses_a_board_and_angle_the_app_lacks(self):
        server = self.server(gyms=[gym(1)])
        for name, angle, said in (("Mini 2025", "25", "Mini MoonBoard 2025 has no 25° catalog"),
                                  ("2010", "40", "unknown board '2010'"), ("2024", "steep", "not a number")):
            out, code = self.add(server, "gym-0001", name, angle)
            self.assertEqual(code, 1, name)
            self.assertIn(said, out)
        self.assertEqual(server.requests, [])
        self.assertEqual(self.state(server, 1), "unconfirmed")

    def test_add_board_takes_the_same_board_keys_as_the_sheet(self):
        for cell, layout in (("2016", 2), ("MoonBoard 2024", 3), ("masters  2017", 4), ("Mini 2020", 6)):
            server = self.server(gyms=[gym(1)])
            self.add(server, "gym-0001", cell, "40°")
            self.assertEqual(self.listed(server, 1)[1][0][0], layout, cell)

    def test_add_board_refuses_hold_sets_the_board_does_not_have(self):
        server = self.server(gyms=[gym(1)])
        out, code = self.add(server, "gym-0001", "2024", "40", "--hold-sets", "5,2")
        self.assertEqual(code, 1)
        self.assertIn("hold set 2 is not one of MoonBoard 2024's", out)
        out, code = self.add(server, "gym-0001", "2024", "40", "--hold-sets", "A,B")
        self.assertEqual(code, 1)
        self.assertEqual(server.requests, [])

    def test_add_board_the_same_way_again_writes_nothing(self):
        server = self.server(gyms=[gym(1, C, hold_sets=[5])])
        for more in ((), ("--hold-sets", "5")):
            out, code = self.add(server, "gym-0001", "2024", "40", *more)
            self.assertEqual(code, 0)
            self.assertIn("nothing to do", out)
        self.assertEqual(server.writes, [])

    def test_changing_an_angle_by_add_then_remove_keeps_the_gym_confirmed_after_each_write(self):
        server = self.server(gyms=[gym(1, C, layout_id=3, angle=40, hold_sets=[5, 6])])
        out, code = self.add(server, "gym-0001", "2024", "25", "--hold-sets", "5,6")
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1),
                         ("confirmed", [(3, 40, [5, 6], "confirmed"), (3, 25, [5, 6], "confirmed")]))
        out, code = self.run_cli(["remove-board", "gym-0001", "--board", "2024", "--angle", "40", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 25, [5, 6], "confirmed")]))

    def test_add_board_is_conditional_on_the_gym_as_it_was_read(self):
        """A climber's report lands between the read and the write: the list this script would
        send lacks that board, so the write must not land."""
        server = self.server(gyms=[gym(1, C)])
        theirs = [board(3, 40), board(5, 40, state=R)]
        out, code = self.run_racing(["add-board", "gym-0001", "--board", "2016", "--angle", "40", "--apply"], server,
                                    before=lambda: server.change_row("gym-0001", "gyms", boards=theirs))
        self.assertEqual(code, 1)
        self.assertIn("gym-0001 changed while this ran", out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, None, "confirmed"), (5, 40, None, "reported")]))

    def test_a_gym_whose_boards_this_script_cannot_read_is_never_rewritten(self):
        for junk in ("oops", [board(99, 40)], [board(3, 40, state="maybe")], [{"layout_id": 3, "angle": 40}],
                     [board(3, 40, [5, 5])], [board(3, 40, [100])], [board(3, 40, "5")]):
            server = self.server(gyms=[gym(1, C, boards=junk)])
            for argv in (["add-board", "gym-0001", "--board", "2016", "--angle", "40"],
                         ["remove-board", "gym-0001", "--board", "2024", "--angle", "40"],
                         ["promote", "gym-0001"], ["undo", "gym-0001"]):
                out, code = self.run_cli([*argv, "--apply"], server)
                self.assertEqual(code, 1, (junk, argv))
                self.assertIn("cannot read", out)
            self.assertEqual(server.writes, [], junk)

    def test_a_board_with_a_hold_set_id_its_board_lacks_is_one_every_command_works_on(self):
        """The database checks a report's hold-set ids by their range only, so a reported
        board can carry one its board does not have (MoonBoard 2024 has 5 to 10). The owner
        must still be able to take that board off, confirm it, and change the gym's others."""
        foreign = board(3, 40, [1, 5], state=R)
        cases = (
            (["undo", "gym-0001"], ("unconfirmed", [])),
            (["remove-board", "gym-0001", "--board", "2024", "--angle", "40"], ("unconfirmed", [])),
            (["promote", "gym-0001"], ("confirmed", [(3, 40, [5], "confirmed")])),
            (["add-board", "gym-0001", "--board", "2024", "--angle", "40"], ("confirmed", [(3, 40, [5], "confirmed")])),
            (["add-board", "gym-0001", "--board", "2016", "--angle", "40"],
             ("confirmed", [(2, 40, None, "confirmed"), (3, 40, [1, 5], "reported")])),
            (["close", "gym-0001"], ("closed", [])),
        )
        for argv, after in cases:
            server = self.server(gyms=[gym(1, R, boards=[foreign])], reports=[report(1, 1)])
            out, code = self.run_cli([*argv, "--apply"], server)
            self.assertEqual(code, 0, (argv, out))
            self.assertEqual(self.listed(server, 1), after, argv)

    def test_confirming_a_board_leaves_out_the_hold_set_ids_its_board_lacks(self):
        """What the owner confirms is shown as checked, so an id the board does not have goes;
        when none of the ids is the board's, its hold sets are not known."""
        for sent, kept in (([1], None), ([1, 5, 99], [5]), ([5, 6], [5, 6]), (None, None), ([], [])):
            for argv in (["promote", "gym-0001"], ["add-board", "gym-0001", "--board", "2024", "--angle", "40"]):
                server = self.server(gyms=[gym(1, R, boards=[board(3, 40, sent, state=R)])])
                out, code = self.run_cli([*argv, "--apply"], server)
                self.assertEqual(code, 0, (sent, argv, out))
                self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, kept, "confirmed")]), (sent, argv))

    def test_promote_says_when_it_leaves_hold_set_ids_out(self):
        server = self.server(gyms=[gym(1, R, boards=[board(3, 40, [1, 5], state=R)])])
        out, _ = self.run_cli(["promote", "gym-0001"], server)
        self.assertIn("without the hold-set ids that board does not have", out)
        out, _ = self.run_cli(["promote", "gym-0001"], self.server(gyms=[gym(1, R, hold_sets=[5])]))
        self.assertNotIn("without the hold-set ids", out)

    def test_a_gym_write_that_landed_but_whose_answer_was_lost_counts_as_written(self):
        """A request whose answer is lost is sent again. The first attempt changed
        `updated_at`, so the second matches no row: the gym is read once more, and a gym that
        holds what was sent is written. The undo then goes on to void its log rows."""
        server = self.server(gyms=[gym(1, R)], reports=[report(1, 1)])
        lost = []

        def flaky(req, timeout=None):
            answer = server(req, timeout)
            if req.get_method() == "PATCH" and "/rest/v1/gyms?" in req.full_url and not lost:
                lost.append(req)
                raise http_error(502)
            return answer

        with mock.patch.object(rest.time, "sleep"):
            out, code = self.run_cli(["undo", "gym-0001", "--apply"], server, urlopen=flaky)
        self.assertEqual(code, 0, out)
        self.assertEqual(len(lost), 1)
        self.assertNotIn("changed while this ran", out)
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        self.assertEqual(self.voided(server), {1: True})

    def test_a_gym_write_that_matched_no_row_and_left_something_else_is_not_written(self):
        """The other half: no row came back and the gym does not hold what was sent."""
        server = self.server(gyms=[gym(1, R)], reports=[report(1, 1)])
        theirs = [board(3, 40, state=R), board(5, 40, state=R)]
        out, code = self.run_racing(["undo", "gym-0001", "--apply"], server,
                                    before=lambda: server.change_row("gym-0001", "gyms", boards=theirs))
        self.assertEqual(code, 1)
        self.assertIn("gym-0001 changed while this ran", out)
        self.assertEqual(self.voided(server), {1: False})


class RemoveBoardTests(AdminCase):
    def remove(self, server, name, angle, gym_id="gym-0001"):
        return self.run_cli(["remove-board", gym_id, "--board", name, "--angle", angle, "--apply"], server)

    def test_remove_board_takes_one_board_off_and_leaves_the_log_alone(self):
        server = self.server(gyms=[gym(1, C, boards=[board(3, 40), board(5, 40, [17], R)])],
                             reports=[report(1, 1, layout_id=5, further=True, user=USER_A)])
        out, code = self.remove(server, "Masters 2019", "40")
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, None, "confirmed")]))
        self.assertEqual(self.voided(server), {1: False})
        self.assertIn("takes off MoonBoard Masters 2019 at 40°, Hold Set A (17), which was reported", out)
        self.assertIn("`undo`", out)  # the way to take back the report itself
        self.assertEqual(len(server.writes), 1)

    def test_remove_board_of_the_last_board_leaves_the_gym_unconfirmed(self):
        server = self.server(gyms=[gym(1, C)])
        out, code = self.remove(server, "2024", "40")
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        self.assertIn("now unconfirmed", out)

    def test_ae11_remove_then_undo(self):
        """AE11. A gym listing a confirmed 2019 at 40° and a reported 2017 at 25°: removing the
        2019 leaves it reported, and undoing the 2017 then leaves it not confirmed."""
        server = self.server(gyms=[gym(1, C, boards=[board(4, 25, state=R), board(5, 40)])],
                             reports=[report(1, 1, layout_id=4, angle=25, further=True, user=USER_A)])
        out, code = self.remove(server, "Masters 2019", "40")
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("reported", [(4, 25, None, "reported")]))
        self.assertIn("now reported: MoonBoard Masters 2017 at 25°", out)
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        self.assertEqual(self.voided(server), {1: True})

    def test_remove_board_refuses_a_board_the_gym_does_not_list(self):
        server = self.server(gyms=[gym(1, C)])
        for name, angle in (("2016", "40"), ("2024", "25")):
            out, code = self.remove(server, name, angle)
            self.assertEqual(code, 1)
            self.assertIn("does not list", out)
            self.assertIn("MoonBoard 2024 at 40°", out)  # what it does list
        self.assertEqual(server.writes, [])

    def test_remove_board_needs_a_board_and_an_angle(self):
        server = self.server(gyms=[gym(1, C)])
        out, code = self.run_cli(["remove-board", "gym-0001", "--apply"], server)
        self.assertEqual(code, 2)  # argparse: both are required
        self.assertEqual(server.requests, [])


class PromoteTests(AdminCase):
    def test_promote_confirms_the_one_reported_board(self):
        server = self.server(gyms=[gym(1, R, hold_sets=[5, 6])], reports=[report(1, 1)])
        out, code = self.run_cli(["promote", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, [5, 6], "confirmed")]))
        self.assertEqual(self.voided(server), {1: False})  # the report stays on the record as it is
        self.assertIn("was reported", out)
        self.assertIn("now confirmed", out)

    def test_promote_takes_the_one_reported_board_of_a_confirmed_gym_without_being_told_which(self):
        server = self.server(gyms=[gym(1, C, boards=[board(3, 40, [5]), board(5, 40, [17], R)])])
        out, code = self.run_cli(["promote", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, [5], "confirmed"), (5, 40, [17], "confirmed")]))

    def test_promote_with_a_board_named_changes_that_board_only(self):
        server = self.server(gyms=[gym(1, R, boards=[board(3, 40, state=R), board(5, 40, state=R)])])
        out, code = self.run_cli(["promote", "gym-0001", "--board", "Masters 2019", "--angle", "40", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, None, "reported"), (5, 40, None, "confirmed")]))

    def test_promote_with_two_reported_boards_and_none_named_is_refused_naming_both(self):
        server = self.server(gyms=[gym(1, R, boards=[board(3, 40, state=R), board(5, 40, state=R)])])
        out, code = self.run_cli(["promote", "gym-0001", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("2 reported boards", out)
        self.assertIn("MoonBoard 2024 at 40°", out)
        self.assertIn("MoonBoard Masters 2019 at 40°", out)
        self.assertEqual(server.writes, [])

    def test_promote_of_a_board_the_gym_does_not_list_is_refused(self):
        server = self.server(gyms=[gym(1, R)])
        out, code = self.run_cli(["promote", "gym-0001", "--board", "2016", "--angle", "40", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("does not list MoonBoard 2016 at 40°", out)
        self.assertIn("add-board", out)
        self.assertEqual(server.writes, [])

    def test_promote_with_half_a_board_is_refused_before_any_request(self):
        server = self.server(gyms=[gym(1, R)])
        for argv in (["promote", "gym-0001", "--board", "2024"], ["undo", "gym-0001", "--angle", "40"]):
            out, code = self.run_cli([*argv, "--apply"], server)
            self.assertEqual(code, 1, argv)
            self.assertIn("needs both a board and an angle", out)
        self.assertEqual(server.requests, [])

    def test_promote_refuses_an_unconfirmed_gym(self):
        server = self.server(gyms=[gym(1)])
        out, code = self.run_cli(["promote", "gym-0001", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("is unconfirmed", out)
        self.assertIn("add-board", out)
        self.assertEqual(server.writes, [])

    def test_promote_refuses_a_closed_gym_and_leaves_a_confirmed_one(self):
        server = self.server(gyms=[gym(1, lib.CLOSED), gym(2, C)])
        out, code = self.run_cli(["promote", "gym-0001", "--apply"], server)
        self.assertEqual(code, 1)
        for argv in (["promote", "gym-0002"], ["promote", "gym-0002", "--board", "2024", "--angle", "40"]):
            out, code = self.run_cli([*argv, "--apply"], server)
            self.assertEqual(code, 0)
            self.assertIn("nothing to do", out)
        self.assertEqual(server.writes, [])

    def test_promote_names_a_gym_that_does_not_exist(self):
        out, code = self.run_cli(["promote", "gym-0099", "--apply"], self.server(gyms=[gym(1)]))
        self.assertEqual(code, 1)
        self.assertIn("gym-0099", out)

    def test_a_malformed_gym_id_is_refused_before_any_request(self):
        server = self.server(gyms=[gym(1)])
        out, code = self.run_cli(["promote", "gym-0001&state=eq.closed", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertEqual(server.requests, [])

    def test_promote_is_conditional_on_the_gym_as_it_was_read(self):
        """A report undone and replaced between the read and the write must not be confirmed."""
        server = self.server(gyms=[gym(1, R)])
        out, code = self.run_racing(
            ["promote", "gym-0001", "--apply"], server,
            before=lambda: server.change_row("gym-0001", "gyms", boards=[board(2, 40, state=R)]))
        self.assertEqual(code, 1)
        self.assertIn("changed while this ran", out)
        self.assertEqual(self.listed(server, 1), ("reported", [(2, 40, None, "reported")]))

    def test_any_write_in_between_stops_it_a_push_of_a_new_name_too(self):
        """The compare-and-set is the row's `updated_at`, which every write to the row moves:
        the state and the boards are as they were read, and the write still must not land."""
        server = self.server(gyms=[gym(1, R)])
        out, code = self.run_racing(["promote", "gym-0001", "--apply"], server,
                                    before=lambda: server.change_row("gym-0001", "gyms", name="Renamed"))
        self.assertEqual(code, 1)
        self.assertIn("changed while this ran", out)
        self.assertEqual(self.listed(server, 1), ("reported", [(3, 40, None, "reported")]))

    def test_promote_mentions_the_gyms_open_flags(self):
        server = self.server(gyms=[gym(1, R)], flags=[flag(1, 1), flag(2, 1, DEV_C)])
        out, _ = self.run_cli(["promote", "gym-0001", "--apply"], server)
        self.assertIn("2 open flags", out)
        self.assertIn("resolve gym-0001", out)


class SetTests(AdminCase):
    def test_set_writes_nothing_reads_nothing_and_exits_non_zero(self):
        server = self.server(gyms=[gym(1), gym(2, C)])
        for argv in (["set", "gym-0001", "--board", "Masters 2019", "--angle", "25", "--apply"],
                     ["set", "gym-0002", "--board", "2024", "--angle", "40", "--hold-sets", "5,6"],
                     ["set"], ["set", "--help"]):
            out, code = self.run_cli(argv, server)
            self.assertEqual(code, 1, argv)
            self.assertIn("`set` is retired", out)
            self.assertIn("add-board GYM --board B --angle A", out)
            self.assertIn("remove-board GYM --board B --angle A", out)
        self.assertEqual(server.requests, [])
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))

    def test_set_says_so_without_credentials_too(self):
        out, code = self.run_cli(["set", "gym-0001", "--board", "2024", "--angle", "40"], self.server(), env=ANON_ENV)
        self.assertEqual(code, 1)
        self.assertIn("`set` is retired", out)


class UndoTests(AdminCase):
    def test_undo_on_a_reported_gym_empties_it_and_voids_its_log_rows(self):
        server = self.server(
            gyms=[gym(1, R, hold_sets=[5, 6]), gym(2, R)],
            reports=[report(1, 1), report(2, 1, DEV_B, 4, applied=False), report(3, 2, DEV_A, 4)])
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: False})
        self.assertEqual(self.state(server, 2), "reported")
        self.assertIn("2 log rows", out)
        self.assertIn("1 board taken off", out)

    def test_ae6_undo_frees_the_board_type(self):
        """AE6. A gym whose only board is a reported Masters 2019 at 40°, and a device whose
        report of a Masters 2019 at 25° was answered "already listed": after the owner undoes
        the 2019 at 40°, that device has no live row for the gym and the type, so it can report
        the 2019 at 25° and that becomes the gym's first board."""
        server = self.server(
            gyms=[gym(1, R, layout_id=5, angle=40)],
            reports=[report(1, 1, DEV_A, layout_id=5, angle=40),
                     report(2, 1, DEV_B, 4, applied=False, layout_id=5, angle=25)])
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        live = [r for r in server.tables["gym_reports"] if not r["voided"]]
        self.assertEqual([r for r in live if r["gym_id"] == "gym-0001" and r["layout_id"] == 5], [])
        self.assertEqual(self.voided(server), {1: True, 2: True})

    def test_ae6_a_live_row_of_another_board_type_of_the_gym_stays_live(self):
        """AE6, the other half: the undo voids the undone board's type only."""
        server = self.server(
            gyms=[gym(1, C, boards=[board(3, 40), board(5, 40, state=R)])],
            reports=[report(1, 1, DEV_A, layout_id=5, angle=40, further=True, user=USER_A),
                     report(2, 1, DEV_B, 4, applied=False, layout_id=5, angle=25),
                     report(3, 1, DEV_C, 3, applied=False, layout_id=3, angle=40),
                     report(4, 1, DEV_B, 2, applied=False, layout_id=3, angle=25)])
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, None, "confirmed")]))
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: False, 4: False})
        self.assertIn("2 log rows voided", out)

    def test_undo_with_a_board_named_takes_that_board_only(self):
        server = self.server(
            gyms=[gym(1, R, boards=[board(3, 40, state=R), board(5, 40, state=R)])],
            reports=[report(1, 1, DEV_A, layout_id=3), report(2, 1, DEV_B, layout_id=5, further=True, user=USER_A)])
        out, code = self.run_cli(["undo", "gym-0001", "--board", "2024", "--angle", "40", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("reported", [(5, 40, None, "reported")]))
        self.assertEqual(self.voided(server), {1: True, 2: False})

    def test_undo_with_two_reported_boards_and_none_named_is_refused_naming_both(self):
        server = self.server(gyms=[gym(1, R, boards=[board(3, 40, state=R), board(5, 40, state=R)])],
                             reports=[report(1, 1), report(2, 1, DEV_B, layout_id=5, further=True)])
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("2 reported boards", out)
        self.assertIn("MoonBoard 2024 at 40°", out)
        self.assertIn("MoonBoard Masters 2019 at 40°", out)
        self.assertEqual(server.writes, [])

    def test_undo_of_a_confirmed_board_is_refused_naming_remove_board_and_close(self):
        server = self.server(gyms=[gym(1, C)], reports=[report(1, 1)])
        for argv in (["undo", "gym-0001"], ["undo", "gym-0001", "--board", "2024", "--angle", "40"]):
            out, code = self.run_cli([*argv, "--apply"], server)
            self.assertEqual(code, 1, argv)
            self.assertIn("`remove-board`", out)
            self.assertIn("`close`", out)
        self.assertIn("is confirmed, not reported", out)
        self.assertEqual(server.writes, [])

    def test_undo_of_a_board_listed_at_another_angle_is_refused_naming_what_is_listed(self):
        server = self.server(gyms=[gym(1, R, layout_id=5, angle=40)], reports=[report(1, 1, layout_id=5)])
        out, code = self.run_cli(["undo", "gym-0001", "--board", "Masters 2019", "--angle", "25", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("does not list MoonBoard Masters 2019 at 25°", out)
        self.assertIn("MoonBoard Masters 2019 at 40°", out)
        self.assertEqual(server.writes, [])

    def test_undo_on_a_closed_gym_is_refused(self):
        server = self.server(gyms=[gym(1, lib.CLOSED)])
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertEqual(server.writes, [])

    def test_undo_on_an_unconfirmed_gym_finishes_a_half_done_undo(self):
        """The board came off but the run stopped before the log rows were voided."""
        server = self.server(gyms=[gym(1)], reports=[report(1, 1)])
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.voided(server), {1: True})
        self.assertEqual(self.gym_writes(server), [])
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0)
        self.assertIn("nothing to undo", out)

    def test_a_half_done_undo_of_one_board_of_a_gym_that_lists_others_is_finished_by_naming_it(self):
        """A further board came off a confirmed gym and its log rows stayed live."""
        server = self.server(gyms=[gym(1, C)],
                             reports=[report(1, 1, DEV_A, layout_id=5, further=True, user=USER_A),
                                      report(2, 1, DEV_B, applied=False, layout_id=5, angle=25),
                                      report(3, 1, DEV_C, applied=False, layout_id=3)])
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("has no reported board", out)
        self.assertIn("still holds live rows for MoonBoard Masters 2019", out)
        self.assertEqual(server.writes, [])
        out, code = self.run_cli(["undo", "gym-0001", "--board", "Masters 2019", "--angle", "40", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: False})
        self.assertEqual(self.gym_writes(server), [])
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, None, "confirmed")]))
        out, code = self.run_cli(["undo", "gym-0001", "--board", "Masters 2019", "--angle", "40", "--apply"], server)
        self.assertEqual(code, 0)
        self.assertIn("nothing to undo", out)

    def test_undo_needs_a_gym_or_a_window_and_not_both(self):
        server = self.server(gyms=[gym(1, R)], reports=[report(1, 1)])
        for argv in (["undo", "--apply"], ["undo", "gym-0001", "--since", "2h", "--apply"],
                     ["undo", "gym-0001", "--device", DEV_A, "--apply"],
                     ["undo", "gym-0001", "--user", USER_A, "--apply"], ["undo", "gym-0001", "--further", "--apply"],
                     ["undo", "--further", "--apply"],
                     ["undo", "--since", "2h", "--board", "2024", "--angle", "40", "--apply"]):
            out, code = self.run_cli(argv, server)
            self.assertNotEqual(code, 0, argv)
        self.assertEqual(server.requests, [])

    def test_a_report_made_during_the_undo_is_not_voided(self):
        """Another device reports the gym the moment its board is off: its row must stay live."""
        server = self.server(gyms=[gym(1, R)], reports=[report(1, 1)])

        def reported_again():
            server.tables["gym_reports"].append(report(2, 1, DEV_B, 0, layout_id=2))
            server.change_row("gym-0001", "gyms", state="reported", boards=[board(2, 40, state=R)])

        out, code = self.run_racing(["undo", "gym-0001", "--apply"], server, after=reported_again)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.voided(server), {1: True, 2: False})
        self.assertEqual(self.listed(server, 1), ("reported", [(2, 40, None, "reported")]))

    def test_a_gym_changed_between_the_read_and_the_write_is_not_written_and_keeps_its_log_rows(self):
        server = self.server(gyms=[gym(1, R)], reports=[report(1, 1)])
        out, code = self.run_racing(["undo", "gym-0001", "--apply"], server,
                                    before=lambda: server.change_row("gym-0001", "gyms", state="confirmed",
                                                                     boards=[board(3, 40)]))
        self.assertEqual(code, 1)
        self.assertIn("gym-0001 changed while this ran", out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, None, "confirmed")]))
        self.assertEqual(self.voided(server), {1: False})

    def racing_undo(self, server, before=(), after=()):
        """`undo gym-0001 --apply` with report log rows landing around the gym update: `before`
        it is written (after this script read the log), `after` it has been."""
        out, code = self.run_racing(
            ["undo", "gym-0001", "--apply"], server,
            before=lambda: server.tables["gym_reports"].extend(dict(r) for r in before),
            after=lambda: server.tables["gym_reports"].extend(dict(r) for r in after))
        self.assertEqual(code, 0, out)
        return out

    def test_a_losing_report_that_lands_before_the_board_is_off_is_voided_too(self):
        """Device B reports the still-listed board type after this script read the log: the row
        is not applied. Left live, device B would be told "already sent" for a board the gym
        no longer lists."""
        server = self.server(gyms=[gym(1, R)], reports=[report(1, 1)])
        out = self.racing_undo(server, before=[report(2, 1, DEV_B, 0, applied=False, angle=25)])
        self.assertEqual(self.state(server, 1), "unconfirmed")
        self.assertEqual(self.voided(server), {1: True, 2: True})
        self.assertIn("2 log rows voided", out)

    def test_a_new_report_and_the_ones_that_lose_to_it_stay_live(self):
        """After the board is off device B reports the type (applied) and device C loses to
        that report: both rows belong to the new report. Only the straggler from before is
        voided."""
        server = self.server(gyms=[gym(1, R)], reports=[report(1, 1)])
        self.racing_undo(server, before=[report(2, 1, DEV_C, 0.02, applied=False)],
                         after=[report(3, 1, DEV_B, 0.01), report(4, 1, DEV_C, 0, applied=False)])
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: False, 4: False})

    def test_a_straggler_of_another_board_type_is_left_alone(self):
        server = self.server(gyms=[gym(1, C, boards=[board(3, 40), board(5, 40, state=R)])],
                             reports=[report(1, 1, layout_id=5, further=True, user=USER_A)])
        self.racing_undo(server, before=[report(2, 1, DEV_B, 0, applied=False, layout_id=3),
                                         report(3, 1, DEV_C, 0, applied=False, layout_id=5, angle=25)])
        self.assertEqual(self.voided(server), {1: True, 2: False, 3: True})


class BulkUndoTests(AdminCase):
    def burst(self):
        """Three reported gyms: 1 and 2 reported inside the last 6 hours, 3 a day ago. Gym 4 was
        reported inside the window too, and the owner has promoted it since."""
        gyms = [gym(1, R), gym(2, R), gym(3, R), gym(4, C), gym(5)]
        reports = [report(1, 1, DEV_A, 2), report(2, 2, DEV_B, 3), report(3, 3, DEV_A, 24),
                   report(4, 4, DEV_A, 1), report(5, 1, DEV_C, 1, applied=False),
                   report(6, 5, DEV_A, 2, voided=True)]
        return self.server(gyms=gyms, reports=reports)

    def test_undo_since_undoes_the_boards_reported_inside_the_window(self):
        server = self.burst()
        out, code = self.run_cli(["undo", "--since", at(6), "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual([self.state(server, n) for n in (1, 2, 3, 4, 5)],
                         ["unconfirmed", "unconfirmed", "reported", "confirmed", "unconfirmed"])
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: False, 4: False, 5: True, 6: True})
        self.assertIn("gym-0004 (Gym 4, Stockholm): MoonBoard 2024 at 40°, hold sets not known is confirmed, "
                      "left alone", out)
        self.assertIn("2 boards taken off", out)

    def test_adding_a_device_narrows_it_to_that_devices_boards(self):
        server = self.burst()
        out, code = self.run_cli(["undo", "--since", at(6), "--device", DEV_A, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual([self.state(server, n) for n in (1, 2, 3, 4)],
                         ["unconfirmed", "reported", "reported", "confirmed"])
        # every live row of an undone board's type is voided, the other device's losing report included
        self.assertEqual(self.voided(server), {1: True, 2: False, 3: False, 4: False, 5: True, 6: True})

    def test_a_device_alone_undoes_all_of_its_reported_boards(self):
        server = self.burst()
        out, code = self.run_cli(["undo", "--device", DEV_A, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual([self.state(server, n) for n in (1, 2, 3, 4)],
                         ["unconfirmed", "reported", "unconfirmed", "confirmed"])

    def test_a_report_that_lost_to_an_earlier_one_undoes_nothing(self):
        """Device C reported gym 1 after device A had: its row was not applied, so undoing
        device C's reports must not take back device A's."""
        server = self.burst()
        out, code = self.run_cli(["undo", "--device", DEV_C, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertIn("No applied report", out)
        self.assertEqual(self.state(server, 1), "reported")
        self.assertEqual(server.writes, [])

    def further(self):
        """Gym 1 is confirmed and a signed-in climber added a Masters 2019 to it (a further
        board). Gym 2 got its first board from the same account, signed in. Gym 3 is confirmed
        with a further board from another account, which the owner has promoted since. Gym 4
        got a first board from a device that was not signed in."""
        gyms = [gym(1, C, boards=[board(3, 40, [5, 6]), board(5, 40, state=R)]),
                gym(2, R, layout_id=2),
                gym(3, C, boards=[board(3, 40), board(4, 25)]),
                gym(4, R)]
        reports = [report(1, 1, DEV_A, 2, layout_id=5, user=USER_A, further=True),
                   report(2, 1, DEV_C, 1, applied=False, layout_id=5, angle=25),
                   report(3, 1, DEV_C, 1, applied=False, layout_id=3),
                   report(4, 2, DEV_A, 3, layout_id=2, user=USER_A),
                   report(5, 3, DEV_B, 2, layout_id=4, angle=25, user=USER_B, further=True),
                   report(6, 4, DEV_C, 2)]
        return self.server(gyms=gyms, reports=reports)

    def test_further_since_takes_a_reported_further_board_and_leaves_the_gym_confirmed(self):
        server = self.further()
        out, code = self.run_cli(["undo", "--further", "--since", at(6), "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, [5, 6], "confirmed")]))
        self.assertEqual(self.listed(server, 2), ("reported", [(2, 40, None, "reported")]))  # a first board
        self.assertEqual(self.listed(server, 3),
                         ("confirmed", [(3, 40, None, "confirmed"), (4, 25, None, "confirmed")]))
        self.assertEqual(self.state(server, 4), "reported")
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: False, 4: False, 5: False, 6: False})
        self.assertIn("undo  gym-0001 (Gym 1, Stockholm): MoonBoard Masters 2019 at 40°, hold sets not known, "
                      "reported 2 h ago; the gym is then confirmed", out)
        self.assertIn("gym-0003 (Gym 3, Stockholm): MoonBoard Masters 2017 at 25°, hold sets not known is confirmed, "
                      "left alone", out)
        self.assertIn("1 board taken off, 2 log rows voided", out)

    def test_user_takes_only_the_boards_whose_newest_applied_report_is_that_accounts(self):
        server = self.further()
        out, code = self.run_cli(["undo", "--user", USER_A, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, [5, 6], "confirmed")]))
        self.assertEqual(self.listed(server, 2), ("unconfirmed", []))
        self.assertEqual(self.state(server, 3), "confirmed")
        self.assertEqual(self.state(server, 4), "reported")
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: False, 4: True, 5: False, 6: False})

    def test_user_leaves_a_board_promoted_since(self):
        server = self.further()
        out, code = self.run_cli(["undo", "--user", USER_B, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 3),
                         ("confirmed", [(3, 40, None, "confirmed"), (4, 25, None, "confirmed")]))
        self.assertEqual(self.voided(server)[5], False)
        self.assertIn("left alone", out)
        self.assertEqual(server.writes, [])

    def test_the_options_combine(self):
        server = self.further()
        out, code = self.run_cli(["undo", "--user", USER_A, "--further", "--since", at(6), "--device", DEV_A,
                                  "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.state(server, 2), "reported")  # the same account's first board is not a further one
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, [5, 6], "confirmed")]))
        server = self.further()
        out, code = self.run_cli(["undo", "--user", USER_A, "--further", "--device", DEV_B, "--apply"], server)
        self.assertIn("No applied report", out)
        self.assertEqual(server.writes, [])
        server = self.further()
        out, code = self.run_cli(["undo", "--user", USER_A, "--since", "150m", "--apply"], server)
        self.assertEqual([self.state(server, n) for n in (1, 2)], ["confirmed", "reported"])
        self.assertEqual(len(self.listed(server, 1)[1]), 1)

    def test_two_boards_of_one_gym_come_off_in_one_write(self):
        server = self.server(
            gyms=[gym(1, R, boards=[board(3, 40, state=R), board(5, 40, state=R)])],
            reports=[report(1, 1, DEV_A, 3), report(2, 1, DEV_B, 2, layout_id=5, user=USER_A, further=True),
                     report(3, 1, DEV_C, 1, applied=False, layout_id=5, angle=25)])
        out, code = self.run_cli(["undo", "--since", at(6), "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        self.assertEqual(len(self.gym_writes(server)), 1)
        self.assertEqual(self.gym_writes(server)[0][1], {"state": "unconfirmed", "boards": []})
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: True})
        self.assertEqual(out.count("the gym is then unconfirmed"), 2)  # what both leave, not what each would
        self.assertIn("2 boards taken off, 3 log rows voided", out)

    def test_a_gym_changed_between_the_read_and_the_write_is_named_and_the_others_are_written(self):
        server = self.burst()
        seen = []

        def promote_gym_1_first():
            if not seen:
                seen.append(1)
                server.change_row("gym-0001", "gyms", state="confirmed", boards=[board(3, 40)])

        out, code = self.run_racing(["undo", "--since", at(6), "--apply"], server, before=promote_gym_1_first)
        self.assertEqual(code, 1)
        self.assertIn("gym-0001 changed while this ran", out)
        self.assertNotIn("gym-0002 changed", out)
        self.assertEqual([self.state(server, n) for n in (1, 2)], ["confirmed", "unconfirmed"])
        self.assertEqual(self.voided(server), {1: False, 2: True, 3: False, 4: False, 5: False, 6: True})
        self.assertIn("1 board taken off", out)

    def reported_again(self):
        """Gym 1 after an undo that stopped halfway and a later report: device A's applied row
        (#1) was never voided, and device B's newer one (#2) is the gym's board now. Device C's
        row (#3) lost to device B's."""
        return self.server(gyms=[gym(1, R, angle=25)],
                           reports=[report(1, 1, DEV_A, 5), report(2, 1, DEV_B, 1, angle=25),
                                    report(3, 1, DEV_C, 0.5, applied=False)])

    def test_a_stale_applied_row_does_not_undo_a_later_devices_report(self):
        server = self.reported_again()
        out, code = self.run_cli(["undo", "--device", DEV_A, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("reported", [(3, 25, None, "reported")]))
        self.assertEqual(self.voided(server), {1: True, 2: False, 3: False})
        self.assertIn("gym-0001 (Gym 1, Stockholm): log row #1; the gym keeps MoonBoard 2024 at 25°", out)
        self.assertIn("0 boards taken off, 1 log row voided", out)
        self.assertEqual(self.gym_writes(server), [])

    def test_the_dry_run_says_a_stale_row_would_be_voided_and_the_board_left(self):
        server = self.reported_again()
        out, code = self.run_cli(["undo", "--since", at(6), "--device", DEV_A], server)
        self.assertEqual(code, 0, out)
        self.assertIn("board left alone", out)
        self.assertIn("0 boards would be taken off, 1 log row would be voided", out)
        self.assertEqual(server.writes, [])

    def test_the_newest_applied_row_still_undoes_the_board(self):
        server = self.reported_again()
        out, code = self.run_cli(["undo", "--device", DEV_B, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: True})  # the stale row goes with it
        self.assertIn("1 board taken off, 3 log rows voided", out)

    def test_a_window_holding_both_rows_undoes_the_board(self):
        server = self.reported_again()
        self.run_cli(["undo", "--since", at(6), "--apply"], server)
        self.assertEqual(self.state(server, 1), "unconfirmed")
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: True})

    def test_a_half_done_undo_is_finished_per_board(self):
        """Gym 1's further board came off and its rows stayed live; the gym lists its confirmed
        board, of another type, whose rows are not this undo's business. Gym 2 lost its only
        board the same way."""
        server = self.server(
            gyms=[gym(1, C), gym(2)],
            reports=[report(1, 1, DEV_A, 2, layout_id=5, user=USER_A, further=True),
                     report(2, 1, DEV_B, 1, applied=False, layout_id=5, angle=25),
                     report(3, 1, DEV_C, 1, applied=False, layout_id=3),
                     report(4, 2, DEV_A, 2)])
        out, code = self.run_cli(["undo", "--since", at(6), "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: False, 4: True})
        self.assertEqual(self.gym_writes(server), [])
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 40, None, "confirmed")]))
        self.assertIn("Already off the gym, log rows still to void (2)", out)
        self.assertIn("0 boards taken off, 3 log rows voided", out)

    def test_every_live_row_of_a_board_type_that_is_off_the_gym_is_a_leftover(self):
        """Two undos of one board type stopped halfway, so two applied rows are live and the
        gym lists nothing. A window that holds only the older one still voids both: with the
        board off, neither is a report in force."""
        server = self.server(gyms=[gym(1)], reports=[report(1, 1, DEV_A, 5), report(2, 1, DEV_B, 1, angle=25)])
        out, code = self.run_cli(["undo", "--device", DEV_A, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.voided(server), {1: True, 2: True})
        self.assertIn("Already off the gym, log rows still to void (1)", out)
        self.assertNotIn("Reported again since", out)

    def test_a_reported_board_the_owner_took_off_and_listed_at_another_angle_is_not_taken_off_again(self):
        """The owner changed a reported board's angle: add-board at 25°, remove-board at 40°.
        The report of the 40° is still live; undoing it voids the type's rows and leaves the
        owner's board."""
        server = self.server(gyms=[gym(1, C, angle=25)], reports=[report(1, 1, DEV_A, 2, angle=40)])
        out, code = self.run_cli(["undo", "--device", DEV_A, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("confirmed", [(3, 25, None, "confirmed")]))
        self.assertEqual(self.voided(server), {1: True})
        self.assertEqual(self.gym_writes(server), [])
        self.assertIn("MoonBoard 2024 at 40° (the gym lists MoonBoard 2024 at 25°, hold sets not known now", out)

    def test_a_reported_board_with_a_hold_set_id_its_board_lacks_is_undone_in_bulk(self):
        """The emergency path must reach every board a report can put on a gym."""
        server = self.server(gyms=[gym(1, R, boards=[board(3, 40, [1, 99], state=R)])],
                             reports=[report(1, 1, DEV_A, 2, hold_sets=[1, 99])])
        for argv in (["undo", "--device", DEV_A], ["undo", "--since", "3h"]):
            out, code = self.run_cli(argv, server)
            self.assertIn("1 board would be taken off", out, argv)
        out, code = self.run_cli(["undo", "--since", "3h", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        self.assertEqual(self.voided(server), {1: True})

    def test_a_bulk_undo_that_stops_while_voiding_is_finished_by_running_it_again(self):
        """The applied report is voided last. Until then it is live, and a live applied report
        whose board is off its gym is what the same command, run again, picks up. A report
        that lost to it after the log was read (row 9) is voided with it."""
        server = self.server(gyms=[gym(1, R)], reports=[report(1, 1, DEV_A, 2)])
        late = report(9, 1, DEV_B, 0, applied=False, angle=25)
        seen = {"gym": False, "stopped": False}

        def stopping(req, timeout=None):
            is_patch = req.get_method() == "PATCH"
            if is_patch and "/rest/v1/gym_reports?" in req.full_url and "(9)" in urllib.parse.unquote(req.full_url) \
                    and not seen["stopped"]:
                seen["stopped"] = True
                raise http_error(400, b"boom")
            answer = server(req, timeout)
            if is_patch and "/rest/v1/gyms?" in req.full_url and not seen["gym"]:
                seen["gym"] = True
                server.tables["gym_reports"].append(late)
            return answer

        out, code = self.run_cli(["undo", "--device", DEV_A, "--apply"], server, urlopen=stopping)
        self.assertEqual(code, 1, out)
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        self.assertEqual(self.voided(server)[1], False)   # the applied row is still live

        out, code = self.run_cli(["undo", "--device", DEV_A, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.voided(server), {1: True, 9: True})

    def test_a_closed_gym_and_a_gym_with_unreadable_boards_are_left_alone(self):
        server = self.server(gyms=[gym(1, lib.CLOSED), gym(2, R, boards=[board(99, 40, state=R)])],
                             reports=[report(1, 1, DEV_A, 2), report(2, 2, DEV_A, 2)])
        out, code = self.run_cli(["undo", "--device", DEV_A, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertIn("gym-0001 (Gym 1, Stockholm): closed, left alone", out)
        self.assertIn("gym-0002 (Gym 2, Stockholm): holds boards this script cannot read, left alone", out)
        self.assertEqual(server.writes, [])

    def test_a_relative_window_counts_back_from_now(self):
        server = self.burst()
        self.run_cli(["undo", "--since", "150m", "--apply"], server)
        self.assertEqual([self.state(server, n) for n in (1, 2, 3)], ["unconfirmed", "reported", "reported"])
        server = self.burst()
        self.run_cli(["undo", "--since", "2d", "--apply"], server)
        self.assertEqual([self.state(server, n) for n in (1, 2, 3)], ["unconfirmed"] * 3)

    def test_the_dry_run_lists_the_boards_and_writes_nothing(self):
        server = self.burst()
        out, code = self.run_cli(["undo", "--since", at(6)], server)
        self.assertEqual(code, 0, out)
        self.assertIn("DRY RUN", out)
        self.assertIn("undo  gym-0001 (Gym 1, Stockholm): MoonBoard 2024 at 40°", out)
        self.assertIn("undo  gym-0002 (Gym 2, Stockholm)", out)
        self.assertNotIn("gym-0003", out)
        self.assertIn("2 boards would be taken off", out)
        self.assertEqual(server.writes, [])

    def test_nothing_in_the_window_says_so(self):
        server = self.burst()
        out, code = self.run_cli(["undo", "--since", "10m", "--apply"], server)
        self.assertEqual(code, 0)
        self.assertIn("No applied report", out)
        self.assertEqual(server.writes, [])

    def test_a_bad_time_device_or_account_is_refused_before_any_request(self):
        server = self.burst()
        for argv in (["undo", "--since", "yesterday-ish"], ["undo", "--since", "2h", "--device", "not-a-uuid"],
                     ["undo", "--user", "someone@example.com"]):
            out, code = self.run_cli([*argv, "--apply"], server)
            self.assertEqual(code, 1, argv)
        self.assertEqual(server.requests, [])


class AddGymTests(AdminCase):
    """`add-gym`: the table is the only place a gym is added (KTD8)."""
    NEW = ["add-gym", "--name", "Klätterverket Nacka", "--country", "Sweden", "--city", "Nacka",
           "--lat", "59.3105432", "--lng", "18.1638812"]

    def many(self, highest_closed=1100):
        """Gyms 1 to `highest_closed`, the last closed: more rows than one answer holds."""
        return [gym(n) for n in range(1, highest_closed)] + [gym(highest_closed, lib.CLOSED)]

    def test_dry_run_mints_the_id_after_the_highest_a_closed_gym_included_and_writes_nothing(self):
        server = self.server(gyms=self.many())
        out, code = self.run_cli(self.NEW, server)
        self.assertEqual(code, 0, out)
        self.assertIn("DRY RUN", out)
        self.assertIn("gym-1101", out)  # gym-1100 is closed, past the first 1000 rows, and still counts
        self.assertIn("/gyms/sweden/nacka/klatterverket-nacka", out)
        self.assertIn("Dry run: 1 gym would be added.", out)
        self.assertEqual(server.writes, [])

    def test_apply_inserts_that_row_unconfirmed_with_no_board(self):
        server = self.server(gyms=self.many())
        out, code = self.run_cli([*self.NEW, "--address", "Augustendalsvägen 7, 131 52 Nacka",
                                  "--website", "https://klatterverket.se/", "--instagram", "klatterverket",
                                  "--led", "yes", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertNotIn("DRY RUN", out)
        (write,) = server.writes
        method, url, body = write
        self.assertEqual(method, "POST")
        self.assertEqual(body, [{"id": "gym-1101", "slug": "klatterverket-nacka", "country_slug": "sweden",
                                 "city_slug": "nacka", "name": "Klätterverket Nacka", "country": "Sweden",
                                 "city": "Nacka", "lat": 59.3105432, "lng": 18.1638812,
                                 "address": "Augustendalsvägen 7, 131 52 Nacka",
                                 "website": "https://klatterverket.se/", "instagram": "klatterverket",
                                 "led": True, "state": "unconfirmed", "boards": []}])
        row = server.row("gym-1101", "gyms")
        self.assertEqual((row["state"], row["boards"]), ("unconfirmed", []))
        self.assertIn("gym-1101", out)
        self.assertNotIn("sync_gyms", out)
        self.assertNotIn("publish_gym_data", out)

    def test_optional_fields_left_out_are_null(self):
        server = self.server(gyms=[gym(1)])
        out, code = self.run_cli([*self.NEW, "--apply"], server)
        self.assertEqual(code, 0, out)
        row = server.row("gym-0002", "gyms")
        self.assertEqual((row["address"], row["website"], row["instagram"], row["led"]), (None, None, None, None))

    def test_a_name_that_slugs_to_a_listed_address_in_the_same_city_gets_a_2(self):
        # gym(1) is "Gym 1" at /gyms/sweden/stockholm/gym-1
        server = self.server(gyms=[gym(1), gym(2)])
        argv = ["add-gym", "--name", "Gym 1", "--country", "Sweden", "--city", "Stockholm",
                "--lat", "59.31", "--lng", "18.07"]
        out, code = self.run_cli(argv, server)
        self.assertEqual(code, 0, out)
        self.assertIn("/gyms/sweden/stockholm/gym-1-2", out)
        out, code = self.run_cli([*argv, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(server.row("gym-0003", "gyms")["slug"], "gym-1-2")

    def test_the_same_name_in_another_city_keeps_the_plain_slug(self):
        server = self.server(gyms=[gym(1)])
        out, code = self.run_cli(["add-gym", "--name", "Gym 1", "--country", "Sweden", "--city", "Uppsala",
                                  "--lat", "59.86", "--lng", "17.64", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(server.row("gym-0002", "gyms")["slug"], "gym-1")

    def test_bad_values_are_refused_before_any_request(self):
        def with_(flag, value):
            argv = list(self.NEW)
            argv[argv.index(flag) + 1] = value
            return argv
        for argv, said in ((with_("--lat", "59.31054321"), "more than 7 decimals"),
                           (with_("--lng", "18.163881234"), "more than 7 decimals"),
                           (with_("--name", "   "), "empty name"),
                           ([*self.NEW, "--website", "www.klatterverket.se"], "website must start with http"),
                           (with_("--lat", "91"), "out of range"),
                           (with_("--lat", "0"), None),
                           (with_("--lat", "59,31"), "is not a number"),
                           (with_("--city", "?"), "unknown city"),
                           ([*self.NEW, "--instagram", "@Klatterverket"], "instagram"),
                           ([*self.NEW, "--address", " "], "address")):
            server = self.server(gyms=[gym(1)])
            out, code = self.run_cli([*argv, "--apply"], server)
            if said is None:  # (0, 18.16) is a real place: only (0, 0) is refused
                self.assertEqual(code, 0, out)
                continue
            self.assertEqual(code, 1, f"{argv}: {out}")
            self.assertIn("REFUSING", out, argv)
            self.assertIn(said, out, argv)
            self.assertIn("Nothing read, nothing written", out, argv)
            self.assertEqual(server.requests, [], argv)

    def test_a_pin_at_0_0_is_refused(self):
        server = self.server(gyms=[gym(1)])
        argv = list(self.NEW)
        argv[argv.index("--lat") + 1], argv[argv.index("--lng") + 1] = "0", "0"
        out, code = self.run_cli([*argv, "--apply"], server)
        self.assertEqual(code, 1, out)
        self.assertIn("0, 0", out)
        self.assertEqual(server.requests, [])

    def test_a_new_city_or_country_is_named_so_a_typo_shows(self):
        server = self.server(gyms=[gym(1)])
        out, code = self.run_cli(["add-gym", "--name", "Bloc", "--country", "Sverige", "--city", "Stockholm",
                                  "--lat", "59.31", "--lng", "18.07"], server)
        self.assertEqual(code, 0, out)
        self.assertIn("first gym in the country sverige", out)
        out, code = self.run_cli(["add-gym", "--name", "Bloc", "--country", "Sweden", "--city", "Solna",
                                  "--lat", "59.36", "--lng", "18.0"], server)
        self.assertIn("first gym in the city sweden/solna", out)
        self.assertNotIn("first gym in the country", out)

    def test_it_needs_the_service_role_key(self):
        server = self.server(gyms=[gym(1)])
        out, code = self.run_cli(self.NEW, server, env=ANON_ENV)
        self.assertEqual(code, 1)
        self.assertIn("SUPABASE_SERVICE_ROLE_KEY", out)
        self.assertEqual(server.requests, [])


class CloseReopenResolveTests(AdminCase):
    def test_close_empties_the_list_and_sets_closed(self):
        for row in (gym(1, R, hold_sets=[5]), gym(1, C, boards=[board(3, 40, [5]), board(5, 40, state=R)]), gym(1)):
            server = self.server(gyms=[row])
            out, code = self.run_cli(["close", "gym-0001", "--apply"], server)
            self.assertEqual(code, 0, out)
            self.assertEqual(self.listed(server, 1), ("closed", []), row["state"])
            self.assertEqual(self.gym_writes(server)[0][1], {"state": "closed", "boards": []})

    def test_close_on_a_closed_gym_writes_nothing(self):
        server = self.server(gyms=[gym(1, lib.CLOSED)])
        out, code = self.run_cli(["close", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0)
        self.assertIn("already closed", out)
        self.assertEqual(server.writes, [])

    def test_reopen_returns_a_closed_gym_to_unconfirmed(self):
        server = self.server(gyms=[gym(1, lib.CLOSED)], reports=[report(1, 1), report(2, 1, DEV_B, voided=True),
                                                                 report(3, 1, DEV_C, layout_id=5, applied=False)])
        out, code = self.run_cli(["reopen", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        # so the devices that reported it before it closed can report it again, whatever the board
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: True})

    def test_reopen_that_stops_between_its_writes_is_finished_by_running_it_again(self):
        """reopen voids the log first and writes the gym last, so a run that stops in between
        leaves a closed gym, which reopen takes again."""
        server = self.server(gyms=[gym(1, lib.CLOSED)],
                             reports=[report(1, 1), report(3, 1, DEV_C, layout_id=5, applied=False)])

        def stopping(req, timeout=None):
            if req.get_method() == "PATCH" and len(server.writes) == 1:
                raise http_error(400, b"boom")
            return server(req, timeout)

        out, code = self.run_cli(["reopen", "gym-0001", "--apply"], server, urlopen=stopping)
        self.assertEqual(code, 1, out)
        self.assertEqual(self.state(server, 1), "closed")

        out, code = self.run_cli(["reopen", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.listed(server, 1), ("unconfirmed", []))
        self.assertEqual(self.voided(server), {1: True, 3: True})

    def test_reopen_refuses_a_gym_that_is_not_closed(self):
        server = self.server(gyms=[gym(1, C)])
        out, code = self.run_cli(["reopen", "gym-0001", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("is not closed", out)
        self.assertEqual(server.writes, [])

    def test_resolve_marks_only_that_gyms_open_flags(self):
        server = self.server(gyms=[gym(1, R), gym(2, R)],
                             flags=[flag(1, 1), flag(2, 1, DEV_C), flag(3, 2), flag(4, 1, DEV_A, resolved=True)])
        out, code = self.run_cli(["resolve", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual({f["id"]: f["resolved"] for f in server.tables["gym_flags"]},
                         {1: True, 2: True, 3: False, 4: True})
        self.assertIn("2 flags", out)
        self.assertEqual(len(server.writes), 1)
        self.assertEqual(self.state(server, 1), "reported")  # resolving changes no gym

    def test_resolve_with_no_open_flags_writes_nothing(self):
        server = self.server(gyms=[gym(1)], flags=[flag(1, 1, resolved=True)])
        out, code = self.run_cli(["resolve", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0)
        self.assertIn("no open flags", out)
        self.assertEqual(server.writes, [])


class PauseResumeTests(AdminCase):
    def settings(self, server):
        row = server.tables["gym_report_settings"][0]
        return row["reports_open"], row["flags_open"]

    def test_pause_reports_closes_reports_and_leaves_flags_open(self):
        server = self.server()
        out, code = self.run_cli(["pause", "--reports", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.settings(server), (False, True))
        self.assertEqual(server.writes[0][2], {"reports_open": False})  # only that column is sent

    def test_resume_restores_both(self):
        server = self.server(settings={"id": True, "reports_open": False, "flags_open": False})
        out, code = self.run_cli(["resume", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.settings(server), (True, True))
        self.assertIn("Reports are open, flags are open.", out)

    def test_pause_with_neither_flag_pauses_both_and_with_both_flags_too(self):
        for argv in (["pause"], ["pause", "--reports", "--flags"]):
            server = self.server()
            self.run_cli([*argv, "--apply"], server)
            self.assertEqual(self.settings(server), (False, False), argv)

    def test_pause_flags_alone(self):
        server = self.server()
        self.run_cli(["pause", "--flags", "--apply"], server)
        self.assertEqual(self.settings(server), (True, False))

    def test_pausing_what_is_paused_writes_nothing(self):
        server = self.server(settings={"id": True, "reports_open": False, "flags_open": True})
        out, code = self.run_cli(["pause", "--reports", "--apply"], server)
        self.assertEqual(code, 0)
        self.assertIn("already", out)
        self.assertEqual(server.writes, [])

    def test_a_missing_settings_row_is_an_error(self):
        out, code = self.run_cli(["pause", "--apply"], self.server(settings=None))
        self.assertEqual(code, 1)
        self.assertIn("gym_report_settings", out)


class DryRunAndKeyTests(AdminCase):
    WRITES = (["promote", "gym-0001"], ["add-board", "gym-0002", "--board", "2024", "--angle", "40"],
              ["add-board", "gym-0001", "--board", "2024", "--angle", "40"],
              ["remove-board", "gym-0004", "--board", "Masters 2019", "--angle", "40"],
              ["promote", "gym-0004", "--board", "Masters 2019", "--angle", "40"],
              ["undo", "gym-0001"], ["undo", "gym-0004", "--board", "Masters 2019", "--angle", "40"],
              ["undo", "--since", "2d"], ["undo", "--device", DEV_A], ["undo", "--user", USER_A],
              ["undo", "--since", "2d", "--further"],
              ["close", "gym-0001"], ["reopen", "gym-0003"], ["resolve", "gym-0001"],
              ["pause"], ["pause", "--reports"], ["resume", "--flags"],
              ["add-gym", "--name", "New Gym", "--country", "Sweden", "--city", "Stockholm",
               "--lat", "59.31", "--lng", "18.07"])
    READS = (["flags"], ["reports"])
    # The commands that update a listed gym (add-gym inserts one).
    GYM_WRITES = tuple(argv for argv in WRITES if argv[0] not in ("resolve", "pause", "resume", "add-gym"))

    def full(self, **kw):
        return self.server(gyms=[gym(1, R), gym(2), gym(3, lib.CLOSED),
                                 gym(4, C, boards=[board(3, 40, [5, 6]), board(5, 40, state=R)])],
                           reports=[report(1, 1), report(2, 3, DEV_B),
                                    report(3, 4, DEV_C, layout_id=5, user=USER_A, further=True)],
                           flags=[flag(1, 1)],
                           settings={"id": True, "reports_open": True, "flags_open": False}, **kw)

    def test_every_subcommand_without_apply_writes_nothing(self):
        for argv in self.WRITES + self.READS:
            server = self.full()
            before = {name: [dict(r) for r in rows] for name, rows in server.tables.items()}
            out, code = self.run_cli(argv, server)
            self.assertEqual(code, 0, f"{argv}: {out}")
            self.assertEqual(server.writes, [], argv)
            self.assertEqual(server.tables, before, argv)
            self.assertTrue(server.gets(), argv)  # the dry run reads the real state
            if argv in self.WRITES:
                self.assertIn("DRY RUN", out, argv)

    def test_every_subcommand_with_apply_says_so_and_changes_something(self):
        for argv in self.WRITES:
            server = self.full()
            out, code = self.run_cli([*argv, "--apply"], server)
            self.assertEqual(code, 0, f"{argv}: {out}")
            self.assertNotIn("DRY RUN", out, argv)
            self.assertTrue(server.writes, argv)

    def test_every_subcommand_needs_the_service_role_key_the_dry_run_too(self):
        for argv in self.WRITES + self.READS:
            server = self.full()
            out, code = self.run_cli(argv, server, env=ANON_ENV)
            self.assertEqual(code, 1, argv)
            self.assertIn("SUPABASE_SERVICE_ROLE_KEY", out)
            self.assertEqual(server.requests, [], argv)

    def test_every_request_carries_the_service_role_key(self):
        server = self.full()
        self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertTrue(server.requests)
        for req in server.requests:
            self.assertEqual(req.get_header("Apikey"), "service")

    def test_gym_updates_send_the_state_and_the_whole_list_and_nothing_else(self):
        for argv in self.GYM_WRITES:
            server = self.full()
            before = {g["id"]: g["updated_at"] for g in server.tables["gyms"]}
            self.run_cli([*argv, "--apply"], server)
            self.assertTrue(self.gym_writes(server), argv)
            for method, url, body in server.writes:
                self.assertEqual(method, "PATCH", argv)
            for url, body in self.gym_writes(server):
                self.assertEqual(set(body), {"state", "boards"}, argv)
                # conditional on the row exactly as it was read: its id and its `updated_at`
                gym_id = re.search(r"[?&]id=eq\.(gym-\d+)", url).group(1)
                self.assertIn("updated_at=eq." + rest.quote(before[gym_id], safe=""), url, argv)
                self.assertNotIn("state=eq.", url, argv)
                for entry in body["boards"]:
                    self.assertEqual(set(entry), {"layout_id", "angle", "hold_sets", "state"}, argv)
                self.assertEqual(body["boards"], mod.in_order(body["boards"]), argv)
                self.assertEqual(body["state"], "closed" if argv[0] == "close" else mod.state_of(body["boards"]), argv)

    def test_no_command_writes_a_gym_twice(self):
        for argv in self.GYM_WRITES:
            server = self.full()
            self.run_cli([*argv, "--apply"], server)
            ids = [re.search(r"[?&]id=eq\.(gym-\d+)", url).group(1) for url, _ in self.gym_writes(server)]
            self.assertEqual(len(ids), len(set(ids)), argv)


class CommandListTests(unittest.TestCase):
    """The runbook in docs/gym-directory.md and the tool list the same commands."""

    def commands(self):
        (sub,) = [a for a in mod.build_parser()._actions if a.dest == "command"]
        return set(sub.choices)

    def test_the_runbook_names_every_command_and_no_other(self):
        named = set(re.findall(r"scripts/gym_admin\.py ([a-z][a-z-]*)", DOCS.read_text(encoding="utf-8")))
        self.assertEqual(named, self.commands() - {"set"})

    def test_the_help_text_lists_set_as_retired(self):
        text = mod.build_parser().format_help()
        self.assertIn("retired: use add-board and remove-board", text)
        self.assertEqual(self.commands(), {"flags", "reports", "add-gym", "add-board", "remove-board", "promote",
                                           "undo", "set", "close", "reopen", "resolve", "pause", "resume"})

    def test_the_file_header_names_every_command(self):
        for name in self.commands():
            self.assertIn(f"gym_admin.py {name}" if name != "set" else "`set` is retired", mod.__doc__, name)


class SharedConstantTests(unittest.TestCase):
    """Values this script holds a copy of: a slip in either copy must fail here."""
    REPO = _SCRIPTS.parent

    def test_the_addition_prefix_is_the_note_the_app_sends(self):
        source = self.REPO / "web" / "src" / "gyms" / "gymReports.ts"
        if not source.exists():
            # The app's gym code lands with release 4 (gyms in the app); this runs again then.
            self.skipTest("web/src/gyms/gymReports.ts is not on this branch yet: it lands with release 4")
        app = source.read_text(encoding="utf-8")
        sent = re.search(r"export const ADDITION_NOTE = '([^']*)'", app)
        self.assertIsNotNone(sent, "ADDITION_NOTE not found in gymReports.ts")
        self.assertEqual(sent.group(1), mod.ADDITION_PREFIX)

    def test_the_limits_are_the_ones_the_functions_enforce(self):
        sql = (self.REPO / "supabase" / "migrations" / "0019_gyms.sql").read_text(encoding="utf-8")
        report_fn, flag_fn = sql.split("create or replace function public.flag_gym_setup(")
        report_fn = report_fn.split("create or replace function public.report_gym_setup(")[1]
        limits = lambda body: [int(n) for n in re.findall(r"if v_recent >= (\d+) then", body)]  # noqa: E731
        # a device, all devices, an account's further boards, all accounts' further boards
        self.assertEqual(limits(report_fn), [5, mod.REPORT_LIMIT, 1, mod.FURTHER_LIMIT])
        self.assertEqual(limits(flag_fn), [5, mod.FLAG_LIMIT])


class HelperTests(unittest.TestCase):
    def test_since_reads_dates_times_and_spans(self):
        utc = datetime.timezone.utc
        self.assertEqual(mod.parse_since("2026-12-14", NOW), datetime.datetime(2026, 12, 14, tzinfo=utc))
        self.assertEqual(mod.parse_since("2026-12-14T09:30", NOW), datetime.datetime(2026, 12, 14, 9, 30, tzinfo=utc))
        self.assertEqual(mod.parse_since("2026-12-14 09:30Z", NOW), datetime.datetime(2026, 12, 14, 9, 30, tzinfo=utc))
        self.assertEqual(mod.parse_since("2026-12-14T10:30+01:00", NOW),
                         datetime.datetime(2026, 12, 14, 9, 30, tzinfo=utc))
        self.assertEqual(mod.parse_since("90m", NOW), NOW - datetime.timedelta(minutes=90))
        self.assertEqual(mod.parse_since("3 h", NOW), NOW - datetime.timedelta(hours=3))
        self.assertEqual(mod.parse_since("2d", NOW), NOW - datetime.timedelta(days=2))
        for bad in ("", "soon", "2w", "-3h", "2026-13-40"):
            with self.assertRaises(ValueError, msg=bad):
                mod.parse_since(bad, NOW)

    def test_escaping_leaves_ordinary_text_alone(self):
        self.assertEqual(mod.safe("Klättercentret Åre, 40°"), "Klättercentret Åre, 40°")
        self.assertEqual(mod.safe("a\tb\r\n\x00\x7f" + chr(0x200b) + chr(0x2028)),
                         r"a\tb\r\n\x00\x7f" + BS + "u200b" + BS + "u2028")
        self.assertEqual(mod.safe(None), "")

    def test_ages(self):
        self.assertEqual(mod.age(at(0), NOW), "just now")
        self.assertEqual(mod.age(at(0.5), NOW), "30 min ago")
        self.assertEqual(mod.age(at(5), NOW), "5 h ago")
        self.assertEqual(mod.age(at(50), NOW), "2 d ago")
        self.assertEqual(mod.age("2026-12-14T11:00:00.12345+00:00", NOW), "59 min ago")
        self.assertEqual(mod.age(None, NOW), "time not known")


    def test_a_gym_write_sends_the_list_in_order_whatever_order_it_was_given(self):
        row = gym(1, C, boards=[board(2, 40)])
        server = ClampingServer([], tables={"gyms": [row]}, stamped=("gyms",), columns={"gyms": GYMS_COLUMNS})
        with mock.patch.object(rest, "urlopen", server):
            written = mod.update_gym(BASE, "service", dict(row),
                                     [board(5, 25), board(2, 25, state=R), board(5, 40), board(2, 40)])
        self.assertEqual([(b["layout_id"], b["angle"]) for b in written["boards"]],
                         [(2, 40), (2, 25), (5, 40), (5, 25)])
        self.assertEqual(written["state"], "confirmed")
        self.assertNotEqual(written["updated_at"], row["updated_at"])  # the token for a further write

    def test_state_of_follows_from_the_boards(self):
        self.assertEqual(mod.state_of([]), "unconfirmed")
        self.assertEqual(mod.state_of([board(state=R)]), "reported")
        self.assertEqual(mod.state_of([board(state=R), board(5, 40)]), "confirmed")

    def test_with_board_keeps_the_order_and_the_list_it_was_given(self):
        before = [board(2, 40), board(5, 40, [17], R)]
        after = mod.with_board(before, 2, 25)
        self.assertEqual([(b["layout_id"], b["angle"]) for b in after], [(2, 40), (2, 25), (5, 40)])
        self.assertEqual(before, [board(2, 40), board(5, 40, [17], R)])
        self.assertEqual(mod.with_board(before, 5, 40)[1], board(5, 40, [17]))       # hold sets kept
        self.assertEqual(mod.with_board(before, 5, 40, None)[1], board(5, 40, None))  # `unknown` clears them
        self.assertEqual(mod.with_board([], 4, 25, [11]), [board(4, 25, [11])])

    def test_describe_boards(self):
        cli = sys.modules["gym_cli"]
        self.assertEqual(cli.describe_boards([]), "no board")
        self.assertEqual(cli.describe_boards([board(state=R)]), "MoonBoard 2024 at 40°, hold sets not known")
        self.assertEqual(cli.describe_boards([board(3, 40, [5]), board(5, 40, state=R)]),
                         "MoonBoard 2024 at 40°, Hold Set D (5); MoonBoard Masters 2019 at 40°, hold sets not known "
                         "(reported)")
        self.assertEqual(cli.describe_boards(None), "boards ")
        self.assertNotIn(RLO, cli.describe_boards("x" + RLO))


if __name__ == "__main__":
    unittest.main()
