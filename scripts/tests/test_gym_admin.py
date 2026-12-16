"""Tests for scripts/gym_admin.py, the owner's tool for gym states, setups, reports and flags.
No network, no DB: `ClampingServer` stands in for hosted PostgREST.

Run:  python3 scripts/tests/test_gym_admin.py
"""
import contextlib
import datetime
import importlib.util
import io
import os
import pathlib
import sys
import unittest
from unittest import mock

from catalog_fakes import ClampingServer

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
RLO = chr(0x202e)  # RIGHT-TO-LEFT OVERRIDE, never typed literally in this file
BS = chr(92)      # one backslash


def at(hours_ago):
    """A timestamp `hours_ago` before NOW, as PostgREST returns one."""
    return (NOW - datetime.timedelta(hours=hours_ago)).isoformat()


def gym(n, state=lib.UNCONFIRMED, layout_id=3, angle=40, hold_sets=None, reported_at=None):
    has_board = state in lib.BOARD_STATES
    return {"id": lib.format_id(n), "slug": f"gym-{n}", "country_slug": "sweden", "city_slug": "stockholm",
            "name": f"Gym {n}", "country": "Sweden", "city": "Stockholm", "lat": 59.3, "lng": 18.0,
            "address": None, "website": None, "led": None, "state": state,
            "layout_id": layout_id if has_board else None, "angle": angle if has_board else None,
            "hold_sets": hold_sets if has_board else None,
            "reported_at": reported_at if reported_at is not None or state != lib.REPORTED else at(5),
            "updated_at": at(100)}


def report(report_id, n, device=DEV_A, hours_ago=5, applied=True, voided=False, layout_id=3, angle=40,
           hold_sets=None):
    return {"id": report_id, "gym_id": lib.format_id(n), "device_id": device, "user_id": None,
            "layout_id": layout_id, "angle": angle, "hold_sets": hold_sets, "applied": applied,
            "voided": voided, "created_at": at(hours_ago)}


def flag(flag_id, n, device=DEV_B, hours_ago=3, suggested=(None, None, None), note=None, resolved=False,
         listed=(3, 40, None)):
    return {"id": flag_id, "gym_id": lib.format_id(n), "device_id": device, "user_id": None,
            "listed_layout_id": listed[0], "listed_angle": listed[1], "listed_hold_sets": listed[2],
            "suggested_layout_id": suggested[0], "suggested_angle": suggested[1],
            "suggested_hold_sets": suggested[2], "note": note, "resolved": resolved, "created_at": at(hours_ago)}


SETTINGS_OPEN = {"id": True, "reports_open": True, "flags_open": True}


class AdminCase(unittest.TestCase):
    def server(self, gyms=(), reports=(), flags=(), settings=SETTINGS_OPEN, **kw):
        """A project whose `gyms` table behaves like the real one: the columns of `gym()` and
        no other, and an `updated_at` that every write changes."""
        return ClampingServer([], tables={"gyms": gyms, "gym_reports": reports, "gym_flags": flags,
                                          "gym_report_settings": [settings] if settings else []},
                              stamped=("gyms",), columns={"gyms": tuple(gym(1))}, **kw)

    def run_cli(self, argv, server, env=SERVICE_ENV):
        """Run the script; (stdout + stderr + exit message, exit code)."""
        out = io.StringIO()
        code = 0
        with mock.patch.object(sys, "argv", ["gym_admin.py", *argv]), mock.patch.dict(os.environ, env), \
                mock.patch.object(rest, "urlopen", server), mock.patch.object(mod, "now", lambda: NOW), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            try:
                mod.main()
            except SystemExit as e:
                code = e.code
        if isinstance(code, str):
            return out.getvalue() + code, 1
        return out.getvalue(), code or 0

    def setup_of(self, server, n):
        row = server.row(lib.format_id(n), "gyms")
        return row["state"], row["layout_id"], row["angle"], row["hold_sets"], row["reported_at"]

    def voided(self, server):
        return {r["id"]: r["voided"] for r in server.tables["gym_reports"]}


class FlagsTests(AdminCase):
    def test_flags_groups_a_gyms_flags_and_shows_each_suggestion(self):
        server = self.server(
            gyms=[gym(1, lib.REPORTED, hold_sets=[5, 6]), gym(2, lib.CONFIRMED, layout_id=2, angle=25)],
            flags=[flag(1, 1, suggested=(2, 40, None), note="it is the 2016 board", hours_ago=2),
                   flag(2, 1, DEV_C, suggested=(3, 25, [5, 6, 7]), hours_ago=30),
                   flag(3, 1, DEV_A, hours_ago=1),
                   flag(4, 2, suggested=(5, 25, None), listed=(2, 25, None))])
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

    def test_a_resolved_flag_is_not_listed(self):
        server = self.server(gyms=[gym(1, lib.REPORTED), gym(2, lib.REPORTED)],
                             flags=[flag(1, 1, note="open one"), flag(2, 2, note="an old complaint", resolved=True)])
        out, _ = self.run_cli(["flags"], server)
        self.assertIn("open one", out)
        self.assertNotIn("an old complaint", out)
        self.assertNotIn("gym-0002", out)
        self.assertIn("1 open flag on 1 gym", out)

    def test_a_note_with_control_characters_prints_escaped(self):
        note = "wrong\x1b[2J\x1b[31m board\nsecond line" + RLO + "evil\\"
        server = self.server(gyms=[gym(1, lib.REPORTED)], flags=[flag(1, 1, note=note)])
        out, _ = self.run_cli(["flags"], server)
        self.assertNotIn("\x1b", out)
        self.assertNotIn(RLO, out)
        self.assertIn(r'note: "wrong\x1b[2J\x1b[31m board\nsecond line' + BS + r'u202eevil\\"', out)

    def test_the_flag_shows_what_was_listed_when_it_differs_from_now(self):
        server = self.server(gyms=[gym(1, lib.CONFIRMED, layout_id=2, angle=40)],
                             flags=[flag(1, 1, listed=(3, 40, None))])
        out, _ = self.run_cli(["flags"], server)
        self.assertIn("listed then: MoonBoard 2024 at 40°", out)

    def test_no_open_flags_says_so(self):
        out, code = self.run_cli(["flags"], self.server(gyms=[gym(1)]))
        self.assertEqual(code, 0)
        self.assertIn("No open flags.", out)

    def test_a_flag_on_a_gym_the_table_lacks_is_still_listed(self):
        out, _ = self.run_cli(["flags"], self.server(flags=[flag(1, 9, note="orphan")]))
        self.assertIn("gym-0009 (not in the gyms table)", out)
        self.assertIn("orphan", out)


class ReportsTests(AdminCase):
    def test_reports_prints_the_24_hour_counts_beside_200(self):
        reports = [report(1, 1, hours_ago=30), report(2, 2, hours_ago=23), report(3, 2, DEV_B, 2, applied=False),
                   report(4, 3, DEV_C, 1, voided=True)]
        flags = [flag(1, 1, hours_ago=25), flag(2, 2, hours_ago=1, resolved=True)]
        server = self.server(gyms=[gym(1, lib.REPORTED), gym(2, lib.REPORTED), gym(3)], reports=reports, flags=flags)
        out, code = self.run_cli(["reports"], server)
        self.assertEqual(code, 0, out)
        self.assertIn("Last 24 hours: 3 of 200 reports, 1 of 200 flags.", out)
        self.assertIn("Reports are open, flags are open.", out)
        self.assertEqual(server.writes, [])

    def test_reports_lists_recent_reports_newest_first_applied_or_not(self):
        reports = [report(1, 1, hours_ago=30, hold_sets=[5]), report(2, 2, DEV_B, 2, applied=False, layout_id=2),
                   report(3, 3, DEV_C, 1, voided=True)]
        server = self.server(gyms=[gym(1, lib.REPORTED), gym(2, lib.CONFIRMED), gym(3)], reports=reports)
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

    def test_limit_cuts_the_list_but_not_the_counts(self):
        reports = [report(i, i, hours_ago=i) for i in range(1, 6)]
        out, _ = self.run_cli(["reports", "--limit", "2"], self.server(reports=reports))
        self.assertEqual(len([line for line in out.splitlines() if line.strip().startswith("#")]), 2)
        self.assertIn("5 of 200 reports", out)

    def test_a_reached_limit_is_called_out(self):
        reports = [report(i, 1, hours_ago=1) for i in range(1, 201)]
        out, _ = self.run_cli(["reports", "--limit", "1"], self.server(gyms=[gym(1)], reports=reports))
        self.assertIn("200 of 200 reports", out)
        self.assertIn("LIMIT REACHED", out)

    def test_a_paused_switch_shows(self):
        server = self.server(settings={"id": True, "reports_open": False, "flags_open": True})
        out, _ = self.run_cli(["reports"], server)
        self.assertIn("Reports are PAUSED, flags are open.", out)


class PromoteTests(AdminCase):
    def test_promote_moves_a_reported_gym_to_confirmed(self):
        server = self.server(gyms=[gym(1, lib.REPORTED, hold_sets=[5, 6])], reports=[report(1, 1)])
        out, code = self.run_cli(["promote", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.setup_of(server, 1), ("confirmed", 3, 40, [5, 6], at(5)))
        self.assertEqual(self.voided(server), {1: False})  # the report stays on the record as it is
        self.assertIn("reported -> confirmed", out)

    def test_promote_refuses_an_unconfirmed_gym(self):
        server = self.server(gyms=[gym(1)])
        out, code = self.run_cli(["promote", "gym-0001", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("is unconfirmed", out)
        self.assertIn("set", out)
        self.assertEqual(server.writes, [])

    def test_promote_refuses_a_closed_gym_and_leaves_a_confirmed_one(self):
        server = self.server(gyms=[gym(1, lib.CLOSED), gym(2, lib.CONFIRMED)])
        out, code = self.run_cli(["promote", "gym-0001", "--apply"], server)
        self.assertEqual(code, 1)
        out, code = self.run_cli(["promote", "gym-0002", "--apply"], server)
        self.assertEqual(code, 0)
        self.assertIn("already confirmed", out)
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

    def test_promote_is_conditional_on_the_state_it_read(self):
        """A report undone and replaced between the read and the write must not be confirmed."""
        server = self.server(gyms=[gym(1, lib.REPORTED)])
        real = server.__call__

        def racing(req, timeout=None):
            if req.get_method() == "PATCH":
                server.change_row("gym-0001", "gyms", layout_id=2, reported_at=at(0))
            return real(req, timeout)

        out = io.StringIO()
        with mock.patch.object(sys, "argv", ["gym_admin.py", "promote", "gym-0001", "--apply"]), \
                mock.patch.dict(os.environ, SERVICE_ENV), mock.patch.object(rest, "urlopen", racing), \
                mock.patch.object(mod, "now", lambda: NOW), contextlib.redirect_stdout(out):
            with self.assertRaises(SystemExit) as caught:
                mod.main()
        self.assertIn("changed while this ran", str(caught.exception.code))
        self.assertEqual(server.row("gym-0001", "gyms")["state"], "reported")

    def test_promote_mentions_the_gyms_open_flags(self):
        server = self.server(gyms=[gym(1, lib.REPORTED)], flags=[flag(1, 1), flag(2, 1, DEV_C)])
        out, _ = self.run_cli(["promote", "gym-0001", "--apply"], server)
        self.assertIn("2 open flags", out)
        self.assertIn("resolve gym-0001", out)


class SetTests(AdminCase):
    def test_set_on_an_unconfirmed_gym_confirms_it_with_that_setup(self):
        server = self.server(gyms=[gym(1)])
        out, code = self.run_cli(["set", "gym-0001", "--board", "Masters 2019", "--angle", "25", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.setup_of(server, 1), ("confirmed", 5, 25, None, None))
        self.assertIn("MoonBoard Masters 2019 at 25°", out)

    def test_set_refuses_a_board_and_angle_the_app_lacks(self):
        server = self.server(gyms=[gym(1)])
        for board, angle, said in (("Mini 2025", "25", "Mini MoonBoard 2025 has no 25° catalog"),
                                   ("2010", "40", "unknown board '2010'"), ("2024", "steep", "not a number")):
            out, code = self.run_cli(["set", "gym-0001", "--board", board, "--angle", angle, "--apply"], server)
            self.assertEqual(code, 1, board)
            self.assertIn(said, out)
        self.assertEqual(server.writes, [])
        self.assertEqual(self.setup_of(server, 1)[0], "unconfirmed")

    def test_set_takes_the_same_board_keys_as_the_sheet(self):
        for cell, layout in (("2016", 2), ("MoonBoard 2024", 3), ("masters  2017", 4), ("Mini 2020", 6)):
            server = self.server(gyms=[gym(1)])
            self.run_cli(["set", "gym-0001", "--board", cell, "--angle", "40°", "--apply"], server)
            self.assertEqual(self.setup_of(server, 1)[1], layout, cell)

    def test_set_with_hold_sets_stores_them_sorted_and_without_duplicates(self):
        server = self.server(gyms=[gym(1)])
        self.run_cli(["set", "gym-0001", "--board", "2024", "--angle", "40", "--hold-sets", "7, 5,5,6", "--apply"],
                     server)
        self.assertEqual(self.setup_of(server, 1), ("confirmed", 3, 40, [5, 6, 7], None))

    def test_set_refuses_hold_sets_the_board_does_not_have(self):
        server = self.server(gyms=[gym(1)])
        out, code = self.run_cli(["set", "gym-0001", "--board", "2024", "--angle", "40", "--hold-sets", "5,2",
                                  "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("hold set 2 is not one of MoonBoard 2024's", out)
        out, code = self.run_cli(["set", "gym-0001", "--board", "2024", "--angle", "40", "--hold-sets", "A,B",
                                  "--apply"], server)
        self.assertEqual(code, 1)
        self.assertEqual(server.writes, [])

    def test_set_corrects_a_reported_gym_and_confirms_it(self):
        server = self.server(gyms=[gym(1, lib.REPORTED, hold_sets=[5])], reports=[report(1, 1)])
        out, code = self.run_cli(["set", "gym-0001", "--board", "2016", "--angle", "25", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.setup_of(server, 1)[:4], ("confirmed", 2, 25, None))  # another board: sets not known
        self.assertIn("was reported: MoonBoard 2024 at 40°", out)

    def test_set_without_hold_sets_keeps_them_when_the_board_stays(self):
        server = self.server(gyms=[gym(1, lib.REPORTED, hold_sets=[5, 6])])
        self.run_cli(["set", "gym-0001", "--board", "2024", "--angle", "25", "--apply"], server)
        self.assertEqual(self.setup_of(server, 1)[:4], ("confirmed", 3, 25, [5, 6]))
        self.run_cli(["set", "gym-0001", "--board", "2024", "--angle", "25", "--hold-sets", "unknown", "--apply"],
                     server)
        self.assertEqual(self.setup_of(server, 1)[:4], ("confirmed", 3, 25, None))

    def test_set_the_same_way_again_writes_nothing(self):
        server = self.server(gyms=[gym(1, lib.CONFIRMED)])
        out, code = self.run_cli(["set", "gym-0001", "--board", "2024", "--angle", "40", "--apply"], server)
        self.assertEqual(code, 0)
        self.assertIn("nothing to do", out)
        self.assertEqual(server.writes, [])

    def test_set_refuses_a_closed_gym_and_names_reopen(self):
        server = self.server(gyms=[gym(1, lib.CLOSED)])
        out, code = self.run_cli(["set", "gym-0001", "--board", "2024", "--angle", "40", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("reopen", out)
        self.assertEqual(server.writes, [])


class UndoTests(AdminCase):
    def test_undo_on_a_reported_gym_clears_it_and_voids_its_log_rows(self):
        server = self.server(
            gyms=[gym(1, lib.REPORTED, hold_sets=[5, 6]), gym(2, lib.REPORTED)],
            reports=[report(1, 1), report(2, 1, DEV_B, 4, applied=False), report(3, 2, DEV_A, 4)])
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.setup_of(server, 1), ("unconfirmed", None, None, None, None))
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: False})
        self.assertEqual(self.setup_of(server, 2)[0], "reported")
        self.assertIn("2 log rows", out)

    def test_undo_on_a_confirmed_gym_is_refused_naming_set_and_close(self):
        server = self.server(gyms=[gym(1, lib.CONFIRMED)], reports=[report(1, 1)])
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("is confirmed", out)
        self.assertIn("`set`", out)
        self.assertIn("`close`", out)
        self.assertEqual(server.writes, [])

    def test_undo_on_a_closed_gym_is_refused(self):
        server = self.server(gyms=[gym(1, lib.CLOSED)])
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertEqual(server.writes, [])

    def test_undo_on_an_unconfirmed_gym_finishes_a_half_done_undo(self):
        """The gym was cleared but the run stopped before the log rows were voided."""
        server = self.server(gyms=[gym(1)], reports=[report(1, 1)])
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.voided(server), {1: True})
        out, code = self.run_cli(["undo", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0)
        self.assertIn("nothing to undo", out)

    def test_undo_needs_a_gym_or_a_window_and_not_both(self):
        server = self.server(gyms=[gym(1, lib.REPORTED)], reports=[report(1, 1)])
        for argv in (["undo", "--apply"], ["undo", "gym-0001", "--since", "2h", "--apply"],
                     ["undo", "gym-0001", "--device", DEV_A, "--apply"]):
            out, code = self.run_cli(argv, server)
            self.assertNotEqual(code, 0, argv)
        self.assertEqual(server.requests, [])

    def test_a_report_made_during_the_undo_is_not_voided(self):
        """Another device reports the gym the moment it is cleared: its row must stay live."""
        server = self.server(gyms=[gym(1, lib.REPORTED)], reports=[report(1, 1)])
        real = server.__call__

        def racing(req, timeout=None):
            answer = real(req, timeout)
            if req.get_method() == "PATCH" and "/gyms" in req.full_url:
                server.tables["gym_reports"].append(report(2, 1, DEV_B, 0))
                server.change_row("gym-0001", "gyms", state="reported", layout_id=2, angle=40, reported_at=at(0))
            return answer

        out = io.StringIO()
        with mock.patch.object(sys, "argv", ["gym_admin.py", "undo", "gym-0001", "--apply"]), \
                mock.patch.dict(os.environ, SERVICE_ENV), mock.patch.object(rest, "urlopen", racing), \
                mock.patch.object(mod, "now", lambda: NOW), contextlib.redirect_stdout(out):
            mod.main()
        self.assertEqual(self.voided(server), {1: True, 2: False})
        self.assertEqual(server.row("gym-0001", "gyms")["state"], "reported")

    def racing_undo(self, server, before=(), after=()):
        """`undo gym-0001 --apply` with report log rows landing around the gym update: `before`
        it is written (after this script read the log), `after` it has been."""
        real = server.__call__

        def racing(req, timeout=None):
            is_gym_update = req.get_method() == "PATCH" and "/gyms" in req.full_url
            if is_gym_update:
                server.tables["gym_reports"].extend(dict(r) for r in before)
            answer = real(req, timeout)
            if is_gym_update:
                server.tables["gym_reports"].extend(dict(r) for r in after)
            return answer

        out = io.StringIO()
        with mock.patch.object(sys, "argv", ["gym_admin.py", "undo", "gym-0001", "--apply"]), \
                mock.patch.dict(os.environ, SERVICE_ENV), mock.patch.object(rest, "urlopen", racing), \
                mock.patch.object(mod, "now", lambda: NOW), contextlib.redirect_stdout(out):
            mod.main()
        return out.getvalue()

    def test_a_losing_report_that_lands_before_the_gym_is_cleared_is_voided_too(self):
        """Device B reports the still-reported gym after this script read the log: the row is
        not applied. Left live, device B would be told "already sent" for a gym that has no
        setup again."""
        server = self.server(gyms=[gym(1, lib.REPORTED)], reports=[report(1, 1)])
        out = self.racing_undo(server, before=[report(2, 1, DEV_B, 0, applied=False)])
        self.assertEqual(self.setup_of(server, 1)[0], "unconfirmed")
        self.assertEqual(self.voided(server), {1: True, 2: True})
        self.assertIn("2 log rows voided", out)

    def test_a_new_report_and_the_ones_that_lose_to_it_stay_live(self):
        """After the gym is cleared device B reports it (applied) and device C loses to that
        report: both rows belong to the new report. Only the straggler from before is voided."""
        server = self.server(gyms=[gym(1, lib.REPORTED)], reports=[report(1, 1)])
        self.racing_undo(server, before=[report(2, 1, DEV_C, 0.02, applied=False)],
                         after=[report(3, 1, DEV_B, 0.01), report(4, 1, DEV_C, 0, applied=False)])
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: False, 4: False})


class BulkUndoTests(AdminCase):
    def burst(self):
        """Three reported gyms: 1 and 2 reported inside the last 6 hours, 3 a day ago. Gym 4 was
        reported inside the window too, and the owner has promoted it since."""
        gyms = [gym(1, lib.REPORTED), gym(2, lib.REPORTED), gym(3, lib.REPORTED), gym(4, lib.CONFIRMED), gym(5)]
        reports = [report(1, 1, DEV_A, 2), report(2, 2, DEV_B, 3), report(3, 3, DEV_A, 24),
                   report(4, 4, DEV_A, 1), report(5, 1, DEV_C, 1, applied=False),
                   report(6, 5, DEV_A, 2, voided=True)]
        return self.server(gyms=gyms, reports=reports)

    def test_undo_since_undoes_the_gyms_reported_inside_the_window(self):
        server = self.burst()
        out, code = self.run_cli(["undo", "--since", at(6), "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual([self.setup_of(server, n)[0] for n in (1, 2, 3, 4, 5)],
                         ["unconfirmed", "unconfirmed", "reported", "confirmed", "unconfirmed"])
        self.assertEqual(self.setup_of(server, 1), ("unconfirmed", None, None, None, None))
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: False, 4: False, 5: True, 6: True})
        self.assertIn("gym-0004 (Gym 4, Stockholm): confirmed, left alone", out)
        self.assertIn("2 gyms returned to unconfirmed", out)

    def test_adding_a_device_narrows_it_to_that_devices_gyms(self):
        server = self.burst()
        out, code = self.run_cli(["undo", "--since", at(6), "--device", DEV_A, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual([self.setup_of(server, n)[0] for n in (1, 2, 3, 4)],
                         ["unconfirmed", "reported", "reported", "confirmed"])
        # every live row of an undone gym is voided, the other device's losing report included
        self.assertEqual(self.voided(server), {1: True, 2: False, 3: False, 4: False, 5: True, 6: True})

    def test_a_device_alone_undoes_all_of_its_reported_gyms(self):
        server = self.burst()
        out, code = self.run_cli(["undo", "--device", DEV_A, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual([self.setup_of(server, n)[0] for n in (1, 2, 3, 4)],
                         ["unconfirmed", "reported", "unconfirmed", "confirmed"])

    def test_a_report_that_lost_to_an_earlier_one_undoes_nothing(self):
        """Device C reported gym 1 after device A had: its row was not applied, so undoing
        device C's reports must not take back device A's."""
        server = self.burst()
        out, code = self.run_cli(["undo", "--device", DEV_C, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertIn("No applied report", out)
        self.assertEqual(self.setup_of(server, 1)[0], "reported")
        self.assertEqual(server.writes, [])

    def reported_again(self):
        """Gym 1 after an undo that stopped halfway and a later report: device A's applied row
        (#1) was never voided, and device B's newer one (#2) is the gym's setup now. Device C's
        row (#3) lost to device B's."""
        return self.server(gyms=[gym(1, lib.REPORTED, layout_id=2, reported_at=at(1))],
                           reports=[report(1, 1, DEV_A, 5), report(2, 1, DEV_B, 1, layout_id=2),
                                    report(3, 1, DEV_C, 0.5, applied=False)])

    def test_a_stale_applied_row_does_not_undo_a_later_devices_report(self):
        server = self.reported_again()
        out, code = self.run_cli(["undo", "--device", DEV_A, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.setup_of(server, 1), ("reported", 2, 40, None, at(1)))
        self.assertEqual(self.voided(server), {1: True, 2: False, 3: False})
        self.assertIn("gym-0001 (Gym 1, Stockholm): log row #1; the gym keeps MoonBoard 2016 at 40°", out)
        self.assertIn("0 gyms returned to unconfirmed, 1 log row voided", out)
        for method, url, _ in server.writes:
            self.assertNotIn("/rest/v1/gyms?", url)

    def test_the_dry_run_says_a_stale_row_would_be_voided_and_the_gym_left(self):
        server = self.reported_again()
        out, code = self.run_cli(["undo", "--since", at(6), "--device", DEV_A], server)
        self.assertEqual(code, 0, out)
        self.assertIn("gym left alone", out)
        self.assertIn("0 gyms would return to unconfirmed, 1 log row would be voided", out)
        self.assertEqual(server.writes, [])

    def test_the_newest_applied_row_still_undoes_the_gym(self):
        server = self.reported_again()
        out, code = self.run_cli(["undo", "--device", DEV_B, "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.setup_of(server, 1), ("unconfirmed", None, None, None, None))
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: True})  # the stale row goes with it
        self.assertIn("1 gym returned to unconfirmed, 3 log rows voided", out)

    def test_a_window_holding_both_rows_undoes_the_gym(self):
        server = self.reported_again()
        self.run_cli(["undo", "--since", at(6), "--apply"], server)
        self.assertEqual(self.setup_of(server, 1)[0], "unconfirmed")
        self.assertEqual(self.voided(server), {1: True, 2: True, 3: True})

    def test_a_relative_window_counts_back_from_now(self):
        server = self.burst()
        self.run_cli(["undo", "--since", "150m", "--apply"], server)
        self.assertEqual([self.setup_of(server, n)[0] for n in (1, 2, 3)], ["unconfirmed", "reported", "reported"])
        server = self.burst()
        self.run_cli(["undo", "--since", "2d", "--apply"], server)
        self.assertEqual([self.setup_of(server, n)[0] for n in (1, 2, 3)], ["unconfirmed"] * 3)

    def test_the_dry_run_lists_the_gyms_and_writes_nothing(self):
        server = self.burst()
        out, code = self.run_cli(["undo", "--since", at(6)], server)
        self.assertEqual(code, 0, out)
        self.assertIn("DRY RUN", out)
        self.assertIn("gym-0001 (Gym 1, Stockholm)", out)
        self.assertIn("gym-0002 (Gym 2, Stockholm)", out)
        self.assertNotIn("gym-0003", out)
        self.assertIn("2 gyms would return to unconfirmed", out)
        self.assertEqual(server.writes, [])

    def test_nothing_in_the_window_says_so(self):
        server = self.burst()
        out, code = self.run_cli(["undo", "--since", "10m", "--apply"], server)
        self.assertEqual(code, 0)
        self.assertIn("No applied report", out)
        self.assertEqual(server.writes, [])

    def test_a_bad_time_or_device_is_refused_before_any_request(self):
        server = self.burst()
        for argv in (["undo", "--since", "yesterday-ish"], ["undo", "--since", "2h", "--device", "not-a-uuid"]):
            out, code = self.run_cli([*argv, "--apply"], server)
            self.assertEqual(code, 1, argv)
        self.assertEqual(server.requests, [])


class CloseReopenResolveTests(AdminCase):
    def test_close_clears_the_setup_and_sets_closed(self):
        for state in (lib.REPORTED, lib.CONFIRMED, lib.UNCONFIRMED):
            server = self.server(gyms=[gym(1, state, hold_sets=[5])])
            out, code = self.run_cli(["close", "gym-0001", "--apply"], server)
            self.assertEqual(code, 0, out)
            self.assertEqual(self.setup_of(server, 1), ("closed", None, None, None, None), state)

    def test_close_on_a_closed_gym_writes_nothing(self):
        server = self.server(gyms=[gym(1, lib.CLOSED)])
        out, code = self.run_cli(["close", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0)
        self.assertIn("already closed", out)
        self.assertEqual(server.writes, [])

    def test_reopen_returns_a_closed_gym_to_unconfirmed(self):
        server = self.server(gyms=[gym(1, lib.CLOSED)], reports=[report(1, 1), report(2, 1, DEV_B, voided=True)])
        out, code = self.run_cli(["reopen", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.setup_of(server, 1), ("unconfirmed", None, None, None, None))
        # so the device that reported it before it closed can report it again
        self.assertEqual(self.voided(server), {1: True, 2: True})

    def test_reopen_refuses_a_gym_that_is_not_closed(self):
        server = self.server(gyms=[gym(1, lib.CONFIRMED)])
        out, code = self.run_cli(["reopen", "gym-0001", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("is not closed", out)
        self.assertEqual(server.writes, [])

    def test_resolve_marks_only_that_gyms_open_flags(self):
        server = self.server(gyms=[gym(1, lib.REPORTED), gym(2, lib.REPORTED)],
                             flags=[flag(1, 1), flag(2, 1, DEV_C), flag(3, 2), flag(4, 1, DEV_A, resolved=True)])
        out, code = self.run_cli(["resolve", "gym-0001", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual({f["id"]: f["resolved"] for f in server.tables["gym_flags"]},
                         {1: True, 2: True, 3: False, 4: True})
        self.assertIn("2 flags", out)
        self.assertEqual(len(server.writes), 1)
        self.assertEqual(self.setup_of(server, 1)[0], "reported")  # resolving changes no gym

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
    WRITES = (["promote", "gym-0001"], ["set", "gym-0002", "--board", "2024", "--angle", "40"],
              ["undo", "gym-0001"], ["undo", "--since", "2d"], ["undo", "--device", DEV_A],
              ["close", "gym-0001"], ["reopen", "gym-0003"], ["resolve", "gym-0001"],
              ["pause"], ["pause", "--reports"], ["resume", "--flags"])
    READS = (["flags"], ["reports"])

    def full(self, **kw):
        return self.server(gyms=[gym(1, lib.REPORTED), gym(2), gym(3, lib.CLOSED)],
                           reports=[report(1, 1), report(2, 3, DEV_B)], flags=[flag(1, 1)],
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

    def test_gym_updates_never_send_the_file_owned_fields(self):
        for argv in (["promote", "gym-0001"], ["set", "gym-0002", "--board", "2024", "--angle", "40"],
                     ["undo", "gym-0001"], ["close", "gym-0001"], ["reopen", "gym-0003"]):
            server = self.full()
            self.run_cli([*argv, "--apply"], server)
            for method, url, body in server.writes:
                self.assertEqual(method, "PATCH", argv)
                if "/rest/v1/gyms?" in url:
                    self.assertLessEqual(set(body), {"state", "layout_id", "angle", "hold_sets", "reported_at"}, argv)
                    self.assertIn("state=eq.", url, argv)  # conditional on the state that was read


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


if __name__ == "__main__":
    unittest.main()
