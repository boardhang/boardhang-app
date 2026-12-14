"""Tests for scripts/confirm_gyms.py: confirming gyms from a filled-in sheet.

Run:  python3 scripts/tests/test_confirm_gyms.py
"""
import importlib.util
import os
import pathlib
import sys
import tempfile
import unittest

_SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(_SCRIPTS))  # confirm_gyms imports gym_lib as a sibling

_spec = importlib.util.spec_from_file_location("confirm_gyms", _SCRIPTS / "confirm_gyms.py")
confirm = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(confirm)
lib = confirm.lib  # the one gym_lib the script itself imported


def gym(n, **over):
    g = lib.new_gym(lib.format_id(n), f"Gym {n}", 59.3, 18.0 + n / 100, "Sweden", "Stockholm")
    g.update(over)
    return lib.assign_slugs([g])[0]


def row(n, confirm_cell="yes", board="2024", angle="40"):
    return {"id": lib.format_id(n), "name": f"Gym {n}", "confirm": confirm_cell, "board": board, "angle": angle}


class ConfirmTests(unittest.TestCase):
    def setUp(self):
        self.gyms = [gym(1), gym(2), gym(3), gym(4, state=lib.CLOSED)]

    def test_a_yes_row_confirms_the_gym_with_the_registry_s_board(self):
        gyms, log, problems = confirm.confirm_rows([row(1, board="Masters 2019", angle="25°")], self.gyms)
        self.assertEqual(problems, [])
        self.assertEqual((gyms[0]["state"], gyms[0]["layoutId"], gyms[0]["angle"], gyms[0]["boardName"]),
                         ("confirmed", 5, 25, "MoonBoard Masters 2019"))
        self.assertEqual(gyms[0]["slug"], self.gyms[0]["slug"])  # the address does not move
        self.assertEqual(log, ["confirm  gym-0001  Gym 1, Stockholm: MoonBoard Masters 2019 at 25°"])

    def test_rows_not_marked_yes_are_left_alone_whatever_they_say(self):
        gyms, log, problems = confirm.confirm_rows(
            [row(1, ""), row(2, "no"), row(3, "maybe", board="nonsense", angle="x")], self.gyms)
        self.assertEqual((log, problems), ([], []))
        self.assertEqual(gyms, self.gyms)

    def test_the_inputs_are_not_changed_in_place(self):
        before = [dict(g) for g in self.gyms]
        confirm.confirm_rows([row(1)], self.gyms)
        self.assertEqual(self.gyms, before)

    def test_board_names_are_read_loosely(self):
        for cell, layout in (("2016", 2), ("MoonBoard 2024", 3), ("masters  2017", 4), ("Mini 2025", 7)):
            gyms, _, problems = confirm.confirm_rows([row(1, board=cell)], self.gyms)
            self.assertEqual((problems, gyms[0]["layoutId"]), ([], layout), cell)

    def test_bad_rows_are_problems_and_name_the_gym(self):
        _, _, problems = confirm.confirm_rows([
            row(1, board=""), row(2, board="2018"), row(3, angle="steep"), row(4), row(99),
            row(1, board="Mini 2025", angle="25"),
        ], self.gyms)
        text = "\n".join(problems)
        self.assertIn("gym-0001 (Gym 1): needs both a board and an angle", text)
        self.assertIn("unknown board '2018'", text)
        self.assertIn("angle 'steep' is not a number", text)
        self.assertIn("gym-0004 (Gym 4): the gym is closed", text)
        self.assertIn("gym-0099 (Gym 99): no such gym", text)
        self.assertIn("Mini MoonBoard 2025 has no 25° catalog", text)

    def test_confirming_again_the_same_way_logs_nothing(self):
        once, _, _ = confirm.confirm_rows([row(1)], self.gyms)
        _, log, problems = confirm.confirm_rows([row(1)], once)
        self.assertEqual((log, problems), ([], []))

    def test_a_sheet_reads_back_by_the_first_words_of_its_headers(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "hints.csv")
            pathlib.Path(path).write_text(
                "id;name;what the gym wrote;CONFIRM? (yes / leave empty);board (2016, 2024);angle (25 / 40)\n"
                "gym-0002;Gym 2;40 degree board;yes;2016;40\n", encoding="utf-8-sig")
            (read,) = confirm.read_sheet(path)
        self.assertEqual((read["id"], read["confirm"], read["board"], read["angle"]), ("gym-0002", "yes", "2016", "40"))
        gyms, _, problems = confirm.confirm_rows([read], self.gyms)
        self.assertEqual((problems, gyms[1]["boardName"]), ([], "MoonBoard 2016"))

    def test_every_board_offered_is_one_of_the_six_layouts(self):
        self.assertEqual(sorted(layout for layout, _, _ in confirm.BOARDS.values()), [2, 3, 4, 5, 6, 7])


    def test_the_sheet_s_boards_come_from_the_shared_table(self):
        self.assertEqual(set(confirm.BOARDS), {"2016", "masters 2017", "masters 2019", "2024", "mini 2020", "mini 2025"})
        for layout_id, name, angles in confirm.BOARDS.values():
            board = lib.BOARDS[layout_id]
            self.assertEqual((name, angles), (board.name, board.angles))

    def test_a_confirmed_gym_has_hold_sets_not_known(self):
        gyms, _, problems = confirm.confirm_rows([row(1)], self.gyms)
        self.assertEqual((problems, gyms[0]["holdSets"]), ([], None))


if __name__ == "__main__":
    unittest.main()
