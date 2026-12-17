"""Tests for scripts/sync_gyms.py (push the gym file to the `gyms` table, pull state and boards
back) and for the table-generic REST helpers in catalog_lib it is built on. No network, no DB:
`ClampingServer` stands in for hosted PostgREST.

Run:  python3 scripts/tests/test_sync_gyms.py
"""
import contextlib
import importlib.util
import io
import json
import os
import pathlib
import sys
import tempfile
import unittest
from unittest import mock
from urllib.error import HTTPError

from catalog_fakes import GYMS_COLUMNS, ClampingServer, http_error

_SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
if str(_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS))
_spec = importlib.util.spec_from_file_location("sync_gyms", _SCRIPTS / "sync_gyms.py")
mod = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(mod)
lib = mod.lib    # gym_lib, as the script imported it
rest = mod.rest  # catalog_lib, as the script imported it

BASE = "https://x.supabase.co"
SERVICE_ENV = {"SUPABASE_URL": BASE, "SUPABASE_SERVICE_ROLE_KEY": "service", "SUPABASE_ANON_KEY": "anon"}
ANON_ENV = {"SUPABASE_URL": BASE, "SUPABASE_SERVICE_ROLE_KEY": "", "SUPABASE_ANON_KEY": "anon"}


def board(layout_id=3, angle=25, hold_sets=None, state=lib.CONFIRMED):
    """One board as the file holds it."""
    return lib.board_entry(layout_id, angle, hold_sets, state)


def gym(n, state=lib.UNCONFIRMED, hold_sets=None, **over):
    """A gym in the file's shape. A reported or confirmed one has one board, a MoonBoard 2024
    at 25° with that status and these hold sets, unless `boards` is given."""
    g = lib.new_gym(lib.format_id(n), f"Gym {n}", 59.3, round(18.0 + n / 1000, 3), "Sweden", "Stockholm")
    g["state"] = state
    if state in lib.BOARD_STATES:
        g["boards"] = [board(hold_sets=hold_sets, state=state)]
    lib.assign_slugs([g])  # the slugs come from "Gym n"; a renamed gym keeps them, as in the file
    g.update(over)
    return g


def row_board(layout_id=3, angle=25, hold_sets=None, state=lib.CONFIRMED):
    """One board as the table holds it."""
    return {"layout_id": layout_id, "angle": angle, "hold_sets": hold_sets, "state": state}


def table_row(g, board=None, **over):
    """The `gyms` row a push of `g` inserts, as PostgREST returns it. `board` replaces keys of
    the row's first board, to build what the file could not hold."""
    row = dict(mod.row_from_gym(g), updated_at="2026-12-14T00:00:00+00:00")
    if board:
        row["boards"] = [dict(row["boards"][0], **board)] + row["boards"][1:]
    row.update(over)
    return row


def owned(row):
    return {k: row[k] for k in ("state", "boards")}


class SyncCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = os.path.join(tmp.name, "gyms.json")

    def write(self, gyms):
        lib.write_gyms(self.path, gyms)

    def file(self):
        return {g["id"]: g for g in lib.load_gyms(self.path)}

    def text(self):
        return pathlib.Path(self.path).read_text(encoding="utf-8")

    def server(self, rows=(), **kw):
        """A project whose `gyms` table behaves like the real one: its columns and no other,
        and an `updated_at` that every write changes."""
        return ClampingServer([], tables={"gyms": rows}, stamped=("gyms",), columns={"gyms": GYMS_COLUMNS}, **kw)

    def run_cli(self, argv, server, env=SERVICE_ENV, path=None):
        """Run the script; (stdout + exit message, exit code)."""
        out = io.StringIO()
        code = 0
        with mock.patch.object(sys, "argv", ["sync_gyms.py", *argv, "--file", path or self.path]), \
                mock.patch.dict(os.environ, env), mock.patch.object(rest, "urlopen", server), \
                contextlib.redirect_stdout(out):
            try:
                mod.main()
            except SystemExit as e:
                code = e.code
        if isinstance(code, str):
            return out.getvalue() + code, 1
        return out.getvalue(), code or 0


class PushTests(SyncCase):
    def test_push_into_an_empty_table_inserts_every_gym_with_the_files_state_and_boards(self):
        two = [board(4, 25, [11, 12], lib.REPORTED), board(5, 40)]
        gyms = [gym(1), gym(2, lib.CONFIRMED, hold_sets=[5, 6]), gym(3, lib.REPORTED), gym(4, lib.CLOSED),
                gym(5, lib.CONFIRMED, boards=two)]
        self.write(gyms)
        server = self.server()
        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertIn("5 inserted", out)
        rows = {r["id"]: r for r in server.tables["gyms"]}
        self.assertEqual(sorted(rows), ["gym-0001", "gym-0002", "gym-0003", "gym-0004", "gym-0005"])
        self.assertEqual(owned(rows["gym-0002"]), {"state": "confirmed", "boards": [row_board(hold_sets=[5, 6])]})
        self.assertEqual(owned(rows["gym-0001"]), {"state": "unconfirmed", "boards": []})
        self.assertEqual(owned(rows["gym-0003"]), {"state": "reported", "boards": [row_board(state="reported")]})
        self.assertEqual(owned(rows["gym-0004"]), {"state": "closed", "boards": []})
        # a gym with two boards: both, in the file's order, each with its own status
        self.assertEqual(owned(rows["gym-0005"]),
                         {"state": "confirmed", "boards": [row_board(4, 25, [11, 12], "reported"), row_board(5, 40)]})
        self.assertEqual([list(b) for b in rows["gym-0005"]["boards"]], [list(lib.ROW_BOARD_KEYS)] * 2)
        self.assertEqual({k: rows["gym-0001"][k] for k in ("slug", "country_slug", "city_slug", "name", "country",
                                                           "city", "lat", "lng", "address", "website", "instagram",
                                                           "led")},
                         {"slug": "gym-1", "country_slug": "sweden", "city_slug": "stockholm", "name": "Gym 1",
                          "country": "Sweden", "city": "Stockholm", "lat": 59.3, "lng": 18.001, "address": None,
                          "website": None, "instagram": None, "led": None})

    def test_an_inserted_row_never_carries_the_board_name_or_a_server_owned_column(self):
        self.write([gym(1, lib.CONFIRMED)])
        server = self.server()
        self.run_cli(["push", "--apply"], server)
        (_, _, body), = server.writes
        self.assertEqual(set(body[0]), {"id", "slug", "country_slug", "city_slug", "name", "country", "city", "lat",
                                        "lng", "address", "website", "instagram", "led", "state", "boards"})
        self.assertEqual([set(b) for b in body[0]["boards"]], [{"layout_id", "angle", "hold_sets", "state"}])

    def test_a_second_push_changes_nothing(self):
        self.write([gym(1), gym(2, lib.CONFIRMED)])
        server = self.server()
        self.run_cli(["push", "--apply"], server)
        writes = len(server.writes)
        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(len(server.writes), writes)
        self.assertIn("0 inserted, 0 updated", out)

    def test_inserts_are_plain_inserts_never_the_merge_upsert(self):
        self.write([gym(1)])
        server = self.server()
        self.run_cli(["push", "--apply"], server)
        posts = [r for r in server.requests if r.get_method() == "POST"]
        self.assertEqual(len(posts), 1)
        self.assertNotIn("merge-duplicates", posts[0].get_header("Prefer") or "")

    def test_a_dry_run_writes_nothing_and_says_what_it_would_do(self):
        self.write([gym(1), gym(2)])
        server = self.server([table_row(gym(1, name="Old name"))])
        out, code = self.run_cli(["push"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(server.writes, [])
        self.assertIn("DRY RUN", out)
        self.assertIn("1 to insert, 1 to update", out)
        self.assertIn("gym-0002", out)
        self.assertIn("'Old name' -> 'Gym 1'", out)

    def test_a_rename_updates_that_rows_name_and_nothing_else(self):
        self.write([gym(1), gym(2), gym(3)])
        server = self.server()
        self.run_cli(["push", "--apply"], server)
        before = json.loads(json.dumps(server.tables["gyms"]))
        del server.writes[:]

        self.write([gym(1), gym(2, name="Renamed"), gym(3)])  # the slug stays frozen

        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(code, 0, out)
        (method, url, body), = server.writes
        self.assertEqual(method, "PATCH")
        self.assertTrue(url.endswith("/rest/v1/gyms?id=eq.gym-0002"), url)
        self.assertEqual(body, {"name": "Renamed"})
        before[1]["name"] = "Renamed"
        self.assertNotEqual(server.tables["gyms"][1]["updated_at"], before[1]["updated_at"])  # the table's trigger
        before[1]["updated_at"] = server.tables["gyms"][1]["updated_at"]
        self.assertEqual(server.tables["gyms"], before)
        self.assertIn("0 inserted, 1 updated", out)

    def test_every_file_owned_field_is_pushed_when_it_differs(self):
        g = gym(1, address="1 Road", website="https://gym.example", instagram="blocschmiede", led=True)
        self.write([g])
        server = self.server([table_row(gym(1), lat=1.0, lng=2.0)])
        self.run_cli(["push", "--apply"], server)
        (_, _, body), = server.writes
        self.assertEqual(body, {"lat": 59.3, "lng": 18.001, "address": "1 Road", "website": "https://gym.example",
                                "instagram": "blocschmiede", "led": True})

    def test_an_instagram_handle_is_inserted_changed_and_cleared_by_the_file(self):
        self.write([gym(1, instagram="blocschmiede"), gym(2), gym(3, instagram=None)])
        server = self.server([table_row(gym(2), instagram="old_handle"), table_row(gym(3), instagram="gone")])
        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(server.row("gym-0001", "gyms")["instagram"], "blocschmiede")  # inserted with it
        self.assertEqual(server.row("gym-0002", "gyms")["instagram"], None)
        self.assertEqual(server.row("gym-0003", "gyms")["instagram"], None)
        patches = sorted((url.rsplit("id=eq.", 1)[1], body) for method, url, body in server.writes if method == "PATCH")
        self.assertEqual(patches, [("gym-0002", {"instagram": None}), ("gym-0003", {"instagram": None})])
        self.assertIn("1 inserted, 2 updated", out)

        self.write([gym(1, instagram="bloc.schmiede"), gym(2), gym(3)])
        del server.writes[:]
        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(code, 0, out)
        (method, url, body), = server.writes
        self.assertEqual((method, body), ("PATCH", {"instagram": "bloc.schmiede"}))
        self.assertTrue(url.endswith("id=eq.gym-0001"), url)

    def test_a_reported_row_is_not_touched_when_the_file_says_unconfirmed(self):
        self.write([gym(1, name="New name"), gym(2)])
        reported = table_row(gym(1, lib.REPORTED, hold_sets=[5]))
        server = self.server([reported, table_row(gym(2))])
        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(code, 0, out)
        # the rename still goes through, by column name; state and boards stay the table's
        (method, url, body), = server.writes
        self.assertEqual((method, body), ("PATCH", {"name": "New name"}))
        self.assertEqual(owned(server.row("gym-0001", "gyms")),
                         {"state": "reported", "boards": [row_board(hold_sets=[5], state="reported")]})
        self.assertIn("not pushed, use gym_admin.py", out)
        listed = [line for line in out.splitlines() if "gym-0001" in line and "unconfirmed" in line]
        self.assertTrue(listed, out)
        self.assertIn("reported", listed[0])
        self.assertNotIn("gym-0002", out)
        self.assertIn("1 not pushed", out)

    def test_no_write_ever_names_state_or_boards_on_an_existing_row(self):
        file_gyms = [gym(1, lib.CONFIRMED, boards=[board(2, 40)]),
                     gym(2, lib.CLOSED), gym(3, lib.CONFIRMED, hold_sets=[5, 6]), gym(4, name="Renamed"),
                     gym(5, lib.CONFIRMED, boards=[board(4, 25), board(5, 40)], name="Two boards")]
        self.write(file_gyms)
        server = self.server([table_row(gym(1, lib.REPORTED)), table_row(gym(2, lib.REPORTED)),
                              table_row(gym(3, lib.CONFIRMED, hold_sets=[5])), table_row(gym(4)),
                              table_row(gym(5, lib.CONFIRMED, boards=[board(5, 40)]))])
        before = {r["id"]: owned(r) for r in server.tables["gyms"]}
        out, _ = self.run_cli(["push", "--apply"], server)
        self.assertEqual(len(server.writes), 2)  # the two renames
        for method, _, body in server.writes:
            self.assertEqual(method, "PATCH")
            self.assertFalse({"state", "boards", "updated_at", "id"} & set(body))
        after = {r["id"]: owned(r) for r in server.tables["gyms"]}
        self.assertEqual(after, before)
        self.assertIn("4 not pushed", out)
        for gym_id in ("gym-0001", "gym-0002", "gym-0003", "gym-0005"):
            self.assertIn(gym_id, out)

    def test_a_gym_whose_boards_differ_is_listed_as_not_pushed_with_both_lists(self):
        # the same state on both sides: only the boards differ
        self.write([gym(1, lib.CONFIRMED, boards=[board(5, 40)]), gym(2, lib.CONFIRMED)])
        theirs = gym(1, lib.CONFIRMED, boards=[board(4, 25, [11, 12], lib.REPORTED), board(5, 40)])
        server = self.server([table_row(theirs), table_row(gym(2, lib.CONFIRMED))])
        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(server.writes, [])
        self.assertIn("State or boards differ: not pushed, use gym_admin.py (1):", out)
        self.assertIn("gym-0001 (Gym 1): the file says confirmed, MoonBoard Masters 2019 at 40°, hold sets not known; "
                      "the table says confirmed, MoonBoard Masters 2017 at 25° (reported), hold sets 11, 12; "
                      "MoonBoard Masters 2019 at 40°, hold sets not known", out)
        self.assertNotIn("gym-0002", out)
        self.assertEqual(owned(server.row("gym-0001", "gyms")), owned(table_row(theirs)))

    def test_a_hold_set_the_board_does_not_have_is_not_a_difference(self):
        # the pull drops such an id, so the file can never carry it
        self.write([gym(1, lib.REPORTED, hold_sets=[5, 6])])
        server = self.server([table_row(gym(1, lib.REPORTED), board={"hold_sets": [6, 5, 99]})])
        out, _ = self.run_cli(["push"], server)
        self.assertIn("0 not pushed", out)

    def test_a_gym_added_to_the_file_is_inserted(self):
        self.write([gym(1), gym(2)])
        server = self.server([table_row(gym(1))])
        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(code, 0, out)
        (method, _, body), = server.writes
        self.assertEqual(method, "POST")
        self.assertEqual([r["id"] for r in body], ["gym-0002"])
        self.assertEqual(len(server.tables["gyms"]), 2)

    def test_a_gym_removed_from_the_file_is_reported_and_not_deleted(self):
        self.write([gym(1)])
        server = self.server([table_row(gym(1)), table_row(gym(2))])
        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(server.writes, [])
        self.assertEqual([r.get_method() for r in server.requests], ["GET"])
        self.assertEqual(len(server.tables["gyms"]), 2)
        self.assertIn("1 in the table but not in the file", out)
        self.assertTrue(any("gym-0002" in line and "Gym 2" in line for line in out.splitlines()), out)

    def test_a_name_with_control_characters_prints_escaped(self):
        """A gym's name, from the file or from the table, never reaches the terminal raw."""
        esc, rlo = chr(27), chr(0x202e)
        self.write([gym(1), gym(3, name=f"Bad{esc}[2J name")])
        odd = row_board(None, f"4{esc}0", f"5{esc}", f"new{esc}")
        server = self.server([table_row(gym(1)), table_row(gym(2), name=f"Evil{esc}[31m{rlo}gym\nsecond line",
                                                           state=f"odd{esc}", boards=[odd, f"junk{esc}"])])
        out, code = self.run_cli(["push"], server)
        self.assertEqual(code, 0, out)
        self.assertNotIn(esc, out)
        self.assertNotIn(rlo, out)
        self.assertIn(r"insert  gym-0003 (Bad\x1b[2J name): unconfirmed", out)
        self.assertIn(r"gym-0002 (Evil\x1b[31m" + chr(92) + r"u202egym\nsecond line)", out)
        self.write([gym(1), gym(2)])
        out, code = self.run_cli(["push"], server)  # the odd state and boards, in a "not pushed" line
        self.assertNotIn(esc, out)
        self.assertIn(r"the table says odd\x1b, layout None at 4\x1b0° (new\x1b), hold sets '5\\x1b'; "
                      r"board 'junk\\x1b'", out)
        out, code = self.run_cli(["pull"], server)  # and in the pull's refusal
        self.assertEqual(code, 1)
        self.assertNotIn(esc, out)

    def test_push_reads_a_table_past_the_clamp_and_inserts_in_batches(self):
        gyms = [gym(n) for n in range(1, 1301)]
        self.write(gyms)
        server = self.server()
        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual([len(body) for _, _, body in server.writes], [500, 500, 300])
        del server.writes[:]
        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(server.writes, [])  # all 1,300 were read back, past the 1,000-row clamp
        self.assertIn("0 inserted, 0 updated", out)

    def test_push_refuses_a_file_that_does_not_validate(self):
        pathlib.Path(self.path).write_text(lib.render_lines([dict(gym(1), state="confirmed")]), encoding="utf-8")
        server = self.server()
        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("gym-0001", out)
        self.assertEqual(server.requests, [])

    def test_push_stops_on_an_http_error(self):
        self.write([gym(1)])
        server = self.server(failures=[http_error(403, b"permission denied for table gyms")])
        out, code = self.run_cli(["push", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("403", out)

    def test_push_against_a_project_without_the_table_fails_loudly(self):
        self.write([gym(1)])
        server = ClampingServer([])  # no gyms table
        out, code = self.run_cli(["push"], server)
        self.assertEqual(code, 1)
        self.assertIn("404", out)

    def test_a_dry_run_push_of_the_committed_list_lists_every_gym_as_an_insert(self):
        committed = lib.load_gyms()
        server = self.server()
        out, code = self.run_cli(["push"], server, path=lib.GYMS_PATH)
        self.assertEqual(code, 0, out)
        self.assertEqual(server.writes, [])
        self.assertGreaterEqual(len(committed), 600)
        self.assertIn(f"{len(committed)} to insert, 0 to update", out)
        inserts = [line for line in out.splitlines() if line.startswith("  insert  gym-")]
        self.assertEqual(len(inserts), len(committed))


class PullTests(SyncCase):
    def test_hold_set_ids_a_board_lacks_are_left_out_and_none_left_is_not_known(self):
        """A report can carry ids its board does not have. The file never holds them, and it
        does not say "no hold sets" for a list that was only such ids."""
        for sent, kept in (([1], None), ([1, 5], [5]), ([5, 6], [5, 6]), (None, None), ([], [])):
            row = {"state": "reported", "boards": [row_board(hold_sets=sent, state="reported")]}
            self.assertEqual(mod.setup_from_row(row), ("reported", [board(hold_sets=kept, state="reported")]), sent)

    def test_pull_writes_a_reported_board_and_leaves_the_file_owned_fields_alone(self):
        mine = gym(1, name="File name", address="1 Road", website="https://gym.example", instagram="blocschmiede",
                   led=True)
        self.write([mine, gym(2)])
        # the table's copy of the file-owned fields is stale on purpose: a pull must not take them
        row = table_row(gym(1), state="reported", boards=[row_board(2, 40, [3, 2], "reported")], name="Table name",
                        slug="other", country_slug="x", city_slug="y", lat=1.0, lng=2.0, address=None,
                        website=None, instagram="table_handle", led=None, country="Norway", city="Oslo")
        server = self.server([row, table_row(gym(2))])
        out, code = self.run_cli(["pull", "--apply"], server)
        self.assertEqual(code, 0, out)
        got = self.file()
        self.assertEqual(got["gym-0001"], dict(mine, state="reported", boards=[board(2, 40, [2, 3], lib.REPORTED)]))
        self.assertEqual(got["gym-0001"]["boards"][0]["boardName"], "MoonBoard 2016")
        self.assertEqual(got["gym-0002"], gym(2))
        self.assertEqual(server.writes, [])
        self.assertIn("1 changed", out)

    def test_pull_writes_a_two_board_gym_with_names_derived_and_order_kept(self):
        self.write([gym(1, lib.CONFIRMED, boards=[board(5, 40)]), gym(2), gym(3, lib.REPORTED)])
        server = self.server([
            # a climber added a second board to a confirmed gym
            table_row(gym(1), state="confirmed", boards=[row_board(4, 25, [12, 11], "reported"), row_board(5, 40)]),
            # one wall that tilts: the same board type at both angles, 40 first
            table_row(gym(2), state="confirmed", boards=[row_board(2, 40), row_board(2, 25, [2])]),
            table_row(gym(3, lib.REPORTED))])
        out, code = self.run_cli(["pull", "--apply"], server)
        self.assertEqual(code, 0, out)
        got = self.file()
        self.assertEqual(got["gym-0001"]["state"], "confirmed")
        self.assertEqual(got["gym-0001"]["boards"], [
            {"layoutId": 4, "angle": 25, "boardName": "MoonBoard Masters 2017", "holdSets": [11, 12],
             "state": "reported"},
            {"layoutId": 5, "angle": 40, "boardName": "MoonBoard Masters 2019", "holdSets": None,
             "state": "confirmed"}])
        self.assertEqual([list(b) for b in got["gym-0001"]["boards"]], [list(lib.BOARD_ENTRY_KEYS)] * 2)
        self.assertEqual(got["gym-0002"]["boards"], [board(2, 40), board(2, 25, [2])])
        self.assertEqual(got["gym-0003"], gym(3, lib.REPORTED))
        self.assertIn("2 changed", out)
        self.assertEqual(lib.validate(lib.load_gyms(self.path)), [])
        # and the next pull of the same table changes nothing
        before = self.text()
        out, code = self.run_cli(["pull", "--apply"], server)
        self.assertEqual((code, self.text()), (0, before))
        self.assertIn("0 changed", out)

    def test_pull_drops_a_hold_set_the_board_does_not_have_and_keeps_not_known_as_null(self):
        self.write([gym(1), gym(2), gym(3)])
        server = self.server([table_row(gym(1, lib.REPORTED), board={"hold_sets": [99, 6, 5, 5]}),
                              table_row(gym(2, lib.CONFIRMED)),
                              # each board is filtered by its own sets: 11 is a Masters 2017 set
                              table_row(gym(3), state="confirmed",
                                        boards=[row_board(4, 25, [11, 17]), row_board(5, 40, [11, 17])])])
        self.run_cli(["pull", "--apply"], server)
        got = self.file()
        self.assertEqual(got["gym-0001"]["boards"][0]["holdSets"], [5, 6])
        self.assertIsNone(got["gym-0002"]["boards"][0]["holdSets"])
        self.assertEqual(got["gym-0002"]["boards"][0]["boardName"], "MoonBoard 2024")
        self.assertEqual([b["holdSets"] for b in got["gym-0003"]["boards"]], [[11], [17]])

    def test_pull_of_an_undone_report_returns_the_gym_to_unconfirmed_with_no_board(self):
        self.write([gym(1, lib.REPORTED, hold_sets=[5, 6])])
        server = self.server([table_row(gym(1))])
        out, code = self.run_cli(["pull", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.file()["gym-0001"], gym(1))

    def test_pull_writes_a_gym_closed_in_the_table_as_closed_with_no_board(self):
        self.write([gym(1, lib.CONFIRMED, hold_sets=[5])])
        server = self.server([table_row(gym(1, lib.CLOSED))])
        out, code = self.run_cli(["pull", "--apply"], server)
        self.assertEqual(code, 0, out)
        got = self.file()["gym-0001"]
        self.assertEqual((got["state"], got["boards"]), ("closed", []))

    def test_pull_reads_a_table_of_1200_rows_past_the_clamp(self):
        gyms = [gym(n) for n in range(1, 1201)]
        self.write(gyms)
        rows = [table_row(g) for g in gyms]
        rows[-1] = table_row(gym(1200, lib.REPORTED))  # beyond the first 1,000
        server = self.server(rows)
        out, code = self.run_cli(["pull", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.file()["gym-1200"]["state"], "reported")
        self.assertIn("1200 gyms in the table", out)
        gets = server.gets()
        self.assertEqual(len(gets), 2)
        self.assertIn("order=id.asc", gets[0].full_url)
        self.assertIn("id=gt.gym-1000", gets[1].full_url)

    def test_pull_output_is_canonical_and_validates(self):
        self.write([gym(n) for n in (1, 2, 3)])
        server = self.server([table_row(gym(3), state="confirmed", boards=[row_board(7, 40, [31, 28])]),
                              table_row(gym(1, lib.REPORTED)), table_row(gym(2, lib.CLOSED))])
        self.run_cli(["pull", "--apply"], server)
        gyms = lib.load_gyms(self.path)
        self.assertEqual(lib.validate(gyms), [])
        self.assertEqual(self.text(), lib.render_gyms(gyms))
        self.assertEqual([g["id"] for g in gyms], ["gym-0001", "gym-0002", "gym-0003"])
        self.assertEqual([list(g) for g in gyms], [list(lib.GYM_KEYS)] * 3)

    def test_a_pull_that_changes_nothing_leaves_the_file_byte_identical(self):
        self.write([gym(1), gym(2, lib.CONFIRMED, hold_sets=[5])])
        before = self.text()
        server = self.server([table_row(gym(1)), table_row(gym(2, lib.CONFIRMED, hold_sets=[5]))])
        out, code = self.run_cli(["pull", "--apply"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.text(), before)
        self.assertIn("0 changed", out)

    def test_an_unknown_layout_id_stops_the_write_and_names_the_gym(self):
        self.write([gym(1), gym(2)])
        before = self.text()
        server = self.server([table_row(gym(1, lib.REPORTED)),
                              table_row(gym(2, lib.REPORTED), board={"layout_id": 99})])
        out, code = self.run_cli(["pull", "--apply"], server)
        self.assertEqual(code, 1)
        self.assertIn("gym-0002 (Gym 2)", out)
        self.assertIn("99", out)
        self.assertEqual(self.text(), before)  # not even the good gym is written

    def test_other_rows_that_break_the_contract_stop_the_write_too(self):
        r, c = row_board(state="reported"), row_board()
        cases = {
            "an angle the board has no catalog for":
                (table_row(gym(1, lib.REPORTED), board={"layout_id": 6, "angle": 25}), "has no catalog at angle 25"),
            "a reported row with no board": (table_row(gym(1), state="reported"), "reported gym with no board"),
            "an unknown state": (table_row(gym(1), state="verified"), "state 'verified' is not one of"),
            "an unconfirmed row that carries a board":
                (table_row(gym(1), boards=[r]), "unconfirmed gym still has a board"),
            "a closed row that carries a board": (table_row(gym(1), state="closed", boards=[c]),
                                                  "closed gym still has a board"),
            "hold sets that are not a list of integers":
                (table_row(gym(1, lib.REPORTED), board={"hold_sets": "5,6"}), "is not a list of integers"),
            "boards that is null": (table_row(gym(1), boards=None), "boards None is not a list"),
            "boards that is one board, not a list": (table_row(gym(1), state="reported", boards=r), "is not a list"),
            "an entry that is not a record": (table_row(gym(1), state="reported", boards=[3]), "does not have exactly"),
            "an entry with an unknown key":
                (table_row(gym(1, lib.REPORTED), board={"board_name": "MoonBoard 2024"}), "does not have exactly"),
            "an entry with a key missing":
                (table_row(gym(1), state="reported", boards=[{"layout_id": 3, "angle": 25, "state": "reported"}]),
                 "does not have exactly"),
            "an entry in the file's spelling":
                (table_row(gym(1), state="reported", boards=[board(state=lib.REPORTED)]), "does not have exactly"),
            "a board with a status the list does not have":
                (table_row(gym(1, lib.REPORTED), board={"state": "unconfirmed"}), "is not one of reported, confirmed"),
            "a list out of order":
                (table_row(gym(1), state="confirmed", boards=[row_board(5, 40), row_board(4, 25)]),
                 "boards out of order"),
            "one board type with 25 before 40":
                (table_row(gym(1), state="confirmed", boards=[row_board(2, 25), row_board(2, 40)]),
                 "boards out of order"),
            "the same board and angle twice":
                (table_row(gym(1), state="confirmed", boards=[row_board(5, 40), row_board(5, 40, [17])]),
                 "is listed twice"),
            "a confirmed row with only reported boards":
                (table_row(gym(1), state="confirmed", boards=[r]), "confirmed gym with no confirmed board"),
            "a reported row with a confirmed board":
                (table_row(gym(1), state="reported", boards=[c]), "reported gym with a confirmed board"),
            "an unknown layout in a second board":
                (table_row(gym(1), state="confirmed", boards=[row_board(3, 40), row_board(99, 40)]),
                 "layout_id 99 is not a board the app has"),
        }
        for name, (row, said) in cases.items():
            with self.subTest(name):
                self.write([gym(1)])
                before = self.text()
                out, code = self.run_cli(["pull", "--apply"], self.server([row]))
                self.assertEqual(code, 1, out)
                self.assertIn("gym-0001", out)
                self.assertIn(said, out)
                self.assertEqual(self.text(), before)
                # the same row is a difference, never an error, for a push
                out, code = self.run_cli(["push"], self.server([row]))
                self.assertEqual(code, 0, out)
                self.assertIn("1 not pushed", out)

    def test_a_gym_in_the_table_and_missing_from_the_file_is_an_error(self):
        self.write([gym(1)])
        before = self.text()
        server = self.server([table_row(gym(1, lib.REPORTED)), table_row(gym(2, lib.REPORTED))])
        for argv in (["pull"], ["pull", "--apply"]):
            out, code = self.run_cli(argv, server)
            self.assertEqual(code, 1, out)
            self.assertIn("gym-0002", out)
            self.assertIn("not in the file", out)
            self.assertEqual(self.text(), before)

    def test_a_gym_in_the_file_and_missing_from_the_table_is_left_alone(self):
        self.write([gym(1), gym(2, lib.CONFIRMED)])
        server = self.server([table_row(gym(1, lib.REPORTED))])
        out, code = self.run_cli(["pull", "--apply"], server)
        self.assertEqual(code, 0, out)
        got = self.file()
        self.assertEqual(got["gym-0001"]["state"], "reported")
        self.assertEqual(got["gym-0002"], gym(2, lib.CONFIRMED))
        self.assertIn("1 in the file but not in the table", out)
        self.assertIn("gym-0002", out)

    def test_the_dry_run_lists_what_it_would_overwrite_and_writes_nothing(self):
        self.write([gym(1), gym(2, lib.CONFIRMED, hold_sets=[5]), gym(3), gym(4, lib.REPORTED),
                    gym(5, lib.CONFIRMED, boards=[board(5, 40, [17, 18])])])
        before = self.text()
        server = self.server([table_row(gym(1), state="reported", boards=[row_board(2, 40, [2, 3], "reported")]),
                              table_row(gym(2, lib.CONFIRMED, hold_sets=[5, 6])),
                              table_row(gym(3)),
                              table_row(gym(4, lib.CLOSED)),
                              table_row(gym(5), state="confirmed",
                                        boards=[row_board(4, 25, None, "reported"), row_board(5, 40, [17, 18])])])
        out, code = self.run_cli(["pull"], server)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.text(), before)
        self.assertEqual(server.writes, [])
        self.assertIn("DRY RUN", out)
        lines = {gym_id: [l for l in out.splitlines() if l.strip().startswith(gym_id)] for gym_id in
                 ("gym-0001", "gym-0002", "gym-0003", "gym-0004", "gym-0005")}
        self.assertEqual([len(v) for v in lines.values()], [1, 1, 0, 1, 1], out)
        self.assertIn("unconfirmed -> reported, MoonBoard 2016 at 40°, hold sets 2, 3", lines["gym-0001"][0])
        self.assertIn("hold sets 5 -> confirmed, MoonBoard 2024 at 25°, hold sets 5, 6", lines["gym-0002"][0])
        self.assertIn("-> closed", lines["gym-0004"][0])
        self.assertIn("confirmed, MoonBoard Masters 2019 at 40°, hold sets 17, 18 -> "
                      "confirmed, MoonBoard Masters 2017 at 25° (reported), hold sets not known; "
                      "MoonBoard Masters 2019 at 40°, hold sets 17, 18", lines["gym-0005"][0])
        self.assertIn("4 would change", out)

    def test_pull_never_writes_to_the_table(self):
        self.write([gym(1)])
        server = self.server([table_row(gym(1, lib.REPORTED))])
        self.run_cli(["pull", "--apply"], server)
        self.assertEqual([r.get_method() for r in server.requests], ["GET"])


class CredentialTests(SyncCase):
    def test_both_commands_refuse_without_the_service_role_key_dry_run_included(self):
        self.write([gym(1)])
        before = self.text()
        no_url = dict(SERVICE_ENV, SUPABASE_URL="")
        for env in (ANON_ENV, no_url):
            for argv in (["push"], ["push", "--apply"], ["pull"], ["pull", "--apply"]):
                with self.subTest(argv=argv, env=env):
                    server = self.server([table_row(gym(1, lib.REPORTED))])
                    out, code = self.run_cli(argv, server, env=env)
                    self.assertEqual(code, 1)
                    self.assertIn("SUPABASE_SERVICE_ROLE_KEY", out)
                    self.assertEqual(server.requests, [])
                    self.assertEqual(self.text(), before)

    def test_requests_carry_the_service_role_key_never_the_anon_key(self):
        self.write([gym(1)])
        server = self.server()
        self.run_cli(["push", "--apply"], server)
        self.assertEqual({r.get_header("Apikey") for r in server.requests}, {"service"})


class FakeTableTests(unittest.TestCase):
    """The two behaviours of a real table that the gym suites switch on in the fake: a write
    changes the row's `updated_at`, and a column the table lacks is an error."""
    ROWS = [{"id": "gym-0001", "name": "A", "state": "unconfirmed", "boards": [],
             "updated_at": "2026-12-14T00:00:00+00:00"},
            {"id": "gym-0002", "name": "B", "state": "unconfirmed", "boards": [],
             "updated_at": "2026-12-14T00:00:00+00:00"}]

    def like_the_table(self):
        return ClampingServer([], tables={"gyms": self.ROWS, "gym_reports": []}, stamped=("gyms",),
                              columns={"gyms": GYMS_COLUMNS})

    def call(self, server, fn, *args, **kw):
        with mock.patch.object(rest, "urlopen", server):
            return fn(BASE, "k", *args, **kw)

    def test_a_write_changes_updated_at_and_a_second_write_with_the_first_token_changes_nothing(self):
        server = self.like_the_table()
        (read,) = self.call(server, rest.table_rows, "gyms", filters=[("id", "eq", "gym-0001")])
        token = read["updated_at"]
        as_read = [("id", "eq", "gym-0001"), ("updated_at", "eq", token)]
        first = self.call(server, rest.sb_patch, "gyms", as_read, {"name": "First"}, returning=True)
        self.assertEqual([r["name"] for r in first], ["First"])
        self.assertNotEqual(first[0]["updated_at"], token)
        self.assertGreater(first[0]["updated_at"], token)
        # the same token again: the row is no longer as it was read
        second = self.call(server, rest.sb_patch, "gyms", as_read, {"name": "Second"}, returning=True)
        self.assertEqual(second, [])
        self.assertEqual(server.row("gym-0001", "gyms")["name"], "First")
        # with the token of the first write the next one lands, and moves it again
        again = [("id", "eq", "gym-0001"), ("updated_at", "eq", first[0]["updated_at"])]
        third = self.call(server, rest.sb_patch, "gyms", again, {"name": "Third"}, returning=True)
        self.assertEqual([r["name"] for r in third], ["Third"])
        self.assertGreater(third[0]["updated_at"], first[0]["updated_at"])
        self.assertEqual(server.row("gym-0002", "gyms")["updated_at"], token)  # only the row written

    def test_an_insert_is_stamped_too_and_change_row_moves_the_stamp(self):
        server = self.like_the_table()
        got = self.call(server, rest.sb_insert, "gyms", [{"id": "gym-0003", "name": "C"}], returning=True)
        self.assertTrue(got[0]["updated_at"].startswith("2030-01-01T"))
        before = server.row("gym-0001", "gyms")["updated_at"]
        row = server.change_row("gym-0001", "gyms", state="closed")
        self.assertEqual(row["state"], "closed")
        self.assertGreater(row["updated_at"], before)
        self.assertGreater(row["updated_at"], got[0]["updated_at"])  # every stamp is later than the last

    def test_a_filter_on_a_column_the_table_lacks_is_an_error(self):
        server = self.like_the_table()
        with self.assertRaises(SystemExit) as ctx:
            self.call(server, rest.sb_patch, "gyms", [("id", "eq", "gym-0001"), ("opened_at", "is", None)],
                      {"name": "X"}, returning=True)
        self.assertIn("400", str(ctx.exception))
        self.assertIn("gyms.opened_at does not exist", str(ctx.exception))
        self.assertEqual(server.row("gym-0001", "gyms")["name"], "A")
        with self.assertRaises(SystemExit):
            self.call(server, rest.table_rows, "gyms", filters=[("layout_id", "eq", 3)])

    def test_a_selected_or_written_column_the_table_lacks_is_an_error_too(self):
        server = self.like_the_table()
        with self.assertRaises(SystemExit) as ctx:
            self.call(server, rest.table_rows, "gyms", columns=("id", "hold_sets"))
        self.assertIn("gyms.hold_sets does not exist", str(ctx.exception))
        with self.assertRaises(SystemExit) as ctx:
            self.call(server, rest.sb_patch, "gyms", [("id", "eq", "gym-0001")], {"angle": 40})
        self.assertIn("Could not find the 'angle' column of 'gyms'", str(ctx.exception))
        with self.assertRaises(SystemExit):
            self.call(server, rest.sb_insert, "gyms", [{"id": "gym-0009", "layout_id": 3}])
        with self.assertRaises(HTTPError):  # a test's own stand-in for another writer is held to the columns too
            server.change_row("gym-0001", "gyms", opened_at=None)
        self.assertEqual([r["id"] for r in server.tables["gyms"]], ["gym-0001", "gym-0002"])
        self.assertEqual(set(server.row("gym-0001", "gyms")), set(self.ROWS[0]))
        # a table the suite declared nothing for takes anything, as before
        self.call(server, rest.sb_insert, "gym_reports", [{"gym_id": "gym-0001", "anything": 1}])

    def test_a_suite_that_did_not_switch_them_on_behaves_as_before(self):
        server = ClampingServer([], tables={"gyms": self.ROWS})
        token = self.ROWS[0]["updated_at"]
        as_read = [("id", "eq", "gym-0001"), ("updated_at", "eq", token)]
        for name in ("First", "Second"):  # nothing moves updated_at, so the same token works twice
            got = self.call(server, rest.sb_patch, "gyms", as_read, {"name": name}, returning=True)
            self.assertEqual([(r["name"], r["updated_at"]) for r in got], [(name, token)])
        # a column no row has is not an error: it reads as null
        self.assertEqual(self.call(server, rest.table_rows, "gyms", filters=[("opened_at", "eq", "x")]), [])
        self.assertEqual(len(self.call(server, rest.table_rows, "gyms", filters=[("opened_at", "is", None)])), 2)
        self.call(server, rest.sb_patch, "gyms", [("id", "eq", "gym-0002")], {"layout_id": 3})
        self.assertEqual(server.row("gym-0002", "gyms")["layout_id"], 3)
        self.assertEqual(server.row("gym-0002", "gyms")["updated_at"], token)
        self.assertEqual(server.change_row("gym-0001", "gyms", state="closed")["updated_at"], token)


class RestHelperTests(unittest.TestCase):
    """The table-generic helpers in catalog_lib, against the fake's second and third tables."""

    def call(self, server, fn, *args, **kw):
        with mock.patch.object(rest, "urlopen", server):
            return fn(BASE, "k", *args, **kw)

    def reports(self, n):
        return [{"id": i, "gym_id": f"gym-{i % 7:04d}", "applied": i % 2 == 0, "device_id": f"d{i % 3}",
                 "created_at": f"2026-12-{1 + i % 28:02d}T00:00:00+00:00", "voided_at": None}
                for i in range(1, n + 1)]

    def test_table_rows_pages_an_integer_key_past_the_clamp_in_number_order(self):
        server = ClampingServer([], tables={"gym_reports": self.reports(2300)})
        got = self.call(server, rest.table_rows, "gym_reports")
        self.assertEqual([r["id"] for r in got], list(range(1, 2301)))
        self.assertEqual(len(server.requests), 3)
        self.assertEqual(server.requests[0].get_header("Prefer"), "count=exact")
        self.assertIn("id=gt.1000", server.requests[1].full_url)

    def test_table_rows_filters_and_selects(self):
        server = ClampingServer([], tables={"gym_reports": self.reports(40)})
        got = self.call(server, rest.table_rows, "gym_reports", columns=("id", "applied"),
                        filters=[("applied", "is", True), ("device_id", "in", ["d0", "d1"]),
                                 ("created_at", "gte", "2026-12-10T00:00:00+00:00"), ("id", "lt", 30),
                                 ("voided_at", "is", None)])
        want = [r["id"] for r in self.reports(40) if r["applied"] and r["device_id"] in ("d0", "d1")
                and r["created_at"] >= "2026-12-10T00:00:00+00:00" and r["id"] < 30]
        self.assertTrue(want)
        self.assertEqual([r["id"] for r in got], want)
        self.assertEqual(set(got[0]), {"id", "applied"})

    def test_table_rows_always_reads_the_key_column_it_pages_on(self):
        server = ClampingServer([], tables={"gym_reports": self.reports(5)}, clamp=2)
        got = self.call(server, rest.table_rows, "gym_reports", columns=("gym_id",))
        self.assertEqual(len(got), 5)
        self.assertIn("select=gym_id,id", server.requests[0].full_url)

    def test_table_rows_pages_to_an_empty_page_without_a_count(self):
        server = ClampingServer([], tables={"gym_reports": self.reports(2000)}, honour_count=False)
        self.assertEqual(len(self.call(server, rest.table_rows, "gym_reports")), 2000)
        self.assertEqual(len(server.requests), 3)

    def test_table_rows_refuses_to_page_past_an_unsafe_key(self):
        rows = [{"id": f"g{i:04d}"} for i in range(3)]
        rows[1]["id"] = "g0001,x)"
        server = ClampingServer([], tables={"gyms": rows}, clamp=2)
        with self.assertRaises(SystemExit):
            self.call(server, rest.table_rows, "gyms")

    def test_a_filter_value_is_escaped(self):
        self.assertEqual(rest.rest_filter("created_at", "gte", "2026-12-14T00:00:00+00:00"),
                         "created_at=gte.2026-12-14T00%3A00%3A00%2B00%3A00")
        self.assertEqual(rest.rest_filter("id", "eq", "gym-0001"), "id=eq.gym-0001")
        self.assertEqual(rest.rest_filter("voided_at", "is", None), "voided_at=is.null")
        self.assertEqual(rest.rest_filter("voided_at", "not.is", None), "voided_at=not.is.null")
        self.assertEqual(rest.rest_filter("applied", "eq", False), "applied=eq.false")
        self.assertEqual(rest.rest_filter("id", "in", [1, 2]), "id=in.(1,2)")
        self.assertEqual(rest.rest_filter("name", "in", ["a b", 'c"d']), 'name=in.(%22a%20b%22,%22c%5C%22d%22)')
        for column, op in (("id;drop", "eq"), ("id", "like"), ("id", "eq.x")):
            with self.assertRaises(ValueError):
                rest.rest_filter(column, op, "x")
        with self.assertRaises(ValueError):
            rest.rest_filter("id", "in", "gym-0001")  # a bare string is not a list

    def test_insert_is_a_plain_insert_and_a_duplicate_key_stops_it(self):
        server = ClampingServer([], tables={"gyms": [{"id": "gym-0001", "name": "A"}]})
        self.call(server, rest.sb_insert, "gyms", [{"id": "gym-0002", "name": "B"}])
        self.assertEqual(server.requests[0].get_header("Prefer"), "return=minimal")
        self.assertEqual(len(server.tables["gyms"]), 2)
        with self.assertRaises(SystemExit) as ctx:
            self.call(server, rest.sb_insert, "gyms", [{"id": "gym-0003", "name": "C"}, {"id": "gym-0001", "name": "X"}])
        self.assertIn("409", str(ctx.exception))
        self.assertEqual(len(server.tables["gyms"]), 2)  # nothing of the refused request landed
        self.assertEqual(server.row("gym-0001", "gyms")["name"], "A")

    def test_insert_can_return_the_rows_with_the_servers_defaults(self):
        server = ClampingServer([], tables={"gym_flags": [{"id": 7, "gym_id": "gym-0001", "resolved_at": None}]},
                                defaults={"gym_flags": {"resolved_at": None}})
        got = self.call(server, rest.sb_insert, "gym_flags", [{"gym_id": "gym-0002"}], returning=True)
        self.assertEqual(got, [{"resolved_at": None, "id": 8, "gym_id": "gym-0002"}])

    def test_patch_updates_only_the_selected_rows_and_only_the_named_columns(self):
        rows = [{"id": "gym-0001", "state": "unconfirmed", "name": "A"},
                {"id": "gym-0002", "state": "reported", "name": "B"}]
        server = ClampingServer([], tables={"gyms": rows})
        got = self.call(server, rest.sb_patch, "gyms", [("id", "eq", "gym-0002")], {"state": "confirmed"})
        self.assertIsNone(got)
        self.assertEqual(server.tables["gyms"], [rows[0], {"id": "gym-0002", "state": "confirmed", "name": "B"}])
        self.assertTrue(server.requests[0].full_url.endswith("/rest/v1/gyms?id=eq.gym-0002"))

    def test_patch_can_return_the_rows_it_changed_so_a_conditional_update_can_be_checked(self):
        rows = [{"id": "gym-0001", "state": "unconfirmed"}, {"id": "gym-0002", "state": "reported"}]
        server = ClampingServer([], tables={"gyms": rows})
        where = [("id", "eq", "gym-0001"), ("state", "eq", "reported")]
        self.assertEqual(self.call(server, rest.sb_patch, "gyms", where, {"state": "confirmed"}, returning=True), [])
        where = [("id", "eq", "gym-0002"), ("state", "eq", "reported")]
        self.assertEqual(self.call(server, rest.sb_patch, "gyms", where, {"state": "confirmed"}, returning=True),
                         [{"id": "gym-0002", "state": "confirmed"}])

    def test_patch_refuses_to_run_without_a_filter_or_without_changes(self):
        server = ClampingServer([], tables={"gyms": [{"id": "gym-0001", "state": "reported"}]})
        for filters, changes in (([], {"state": "closed"}), ([("id", "eq", "gym-0001")], {})):
            with self.assertRaises(ValueError):
                self.call(server, rest.sb_patch, "gyms", filters, changes)
        self.assertEqual(server.requests, [])

    def test_the_fake_refuses_an_unfiltered_patch_and_an_unknown_table(self):
        server = ClampingServer([], tables={"gyms": [{"id": "gym-0001"}]})
        with mock.patch.object(rest, "urlopen", server):
            with self.assertRaises(SystemExit):
                rest.sb_request(f"{BASE}/rest/v1/gyms", "k", method="PATCH", body={"name": "x"})
            with self.assertRaises(SystemExit):
                rest.sb_request(f"{BASE}/rest/v1/gym_reports?select=id", "k")
        self.assertEqual(server.tables["gyms"], [{"id": "gym-0001"}])

    def test_a_table_name_is_checked_before_it_reaches_a_url(self):
        server = ClampingServer([], tables={"gyms": []})
        with self.assertRaises(ValueError):
            self.call(server, rest.table_rows, "gyms?select=*")
        self.assertEqual(server.requests, [])

    def test_read_service_credentials_refuses_the_anon_key(self):
        with mock.patch.dict(os.environ, ANON_ENV), self.assertRaises(SystemExit) as ctx:
            rest.read_service_credentials("closed gyms are invisible to any other key")
        self.assertIn("closed gyms are invisible to any other key", str(ctx.exception))
        with mock.patch.dict(os.environ, SERVICE_ENV):
            self.assertEqual(rest.read_service_credentials("why"), (BASE, "service"))


if __name__ == "__main__":
    unittest.main()
