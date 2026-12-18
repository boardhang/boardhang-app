"""Tests for scripts/publish_board_table.py: the two generated copies of the board table.

The first class fails when a committed copy is stale. Fix: python3 scripts/publish_board_table.py

Run:  python3 scripts/tests/test_publish_board_table.py
"""
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import unittest
from unittest import mock

_SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(_SCRIPTS))  # publish_board_table imports gym_lib as a sibling


def _load(name):
    spec = importlib.util.spec_from_file_location(name, _SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


pub = _load("publish_board_table")
lib = pub.lib  # the one gym_lib the script itself imported


def _with_board(board):
    """BOARDS with `board` put in, replacing the one of its layout id."""
    return mock.patch.dict(lib.BOARDS, {board.layout_id: board})


class CommittedCopiesTests(unittest.TestCase):
    def test_committed_copies_match_a_fresh_build(self):
        stale = pub.stale_copies(pub.build_outputs())
        self.assertEqual(stale, [], f"stale: {', '.join(stale)}. Run python3 scripts/publish_board_table.py")

    def test_a_changed_board_table_makes_both_committed_copies_stale(self):
        renamed = lib.BOARDS[3]._replace(name="MoonBoard 2024 (renamed)")
        with _with_board(renamed):
            self.assertEqual(pub.stale_copies(pub.build_outputs()), [pub.BOARDS_COPY, pub.SITE_COPY])
        more = lib.BOARDS[6]._replace(hold_sets=lib.BOARDS[6].hold_sets + ((99, "Hold Set Z"),))
        with _with_board(more):
            self.assertEqual(pub.stale_copies(pub.build_outputs()), [pub.BOARDS_COPY, pub.SITE_COPY])


class BuildTests(unittest.TestCase):
    def setUp(self):
        self.outputs = pub.build_outputs()

    def test_writes_the_two_board_copies_and_no_gym_copy(self):
        self.assertEqual(list(self.outputs), [pub.BOARDS_COPY, pub.SITE_COPY])
        self.assertEqual(pub.BOARDS_COPY, os.path.join("gym-data", "boards.generated.json"))
        self.assertEqual(pub.SITE_COPY, os.path.join("site", "lib", "boards.generated.json"))

    def test_board_table_copy_is_the_python_table(self):
        boards = json.loads(self.outputs[pub.BOARDS_COPY])
        self.assertEqual([b["layoutId"] for b in boards], list(lib.BOARDS))
        self.assertEqual(boards[0], {"layoutId": 2, "name": "MoonBoard 2016", "angles": [40, 25],
                                     "holdSets": [{"id": 2, "name": "Hold Set A"}, {"id": 3, "name": "Hold Set B"},
                                                  {"id": 4, "name": "Original School Holds"}]})
        self.assertEqual(self.outputs[pub.BOARDS_COPY], lib.render_lines(lib.boards_table()))

    def test_site_copy_is_keyed_by_layout_id_in_rising_order(self):
        site = json.loads(self.outputs[pub.SITE_COPY])
        self.assertEqual(list(site), [str(i) for i in sorted(lib.BOARDS)])
        self.assertEqual(site["3"], {"name": "MoonBoard 2024", "angles": [40, 25],
                                     "holdSets": {"5": "Hold Set D", "6": "Hold Set E", "7": "Hold Set F",
                                                  "8": "Wooden Holds", "9": "Wooden Holds B",
                                                  "10": "Wooden Holds C"}})
        self.assertTrue(all(list(b) == ["name", "angles", "holdSets"] for b in site.values()))

    def test_site_copy_names_every_hold_set_the_table_lists(self):
        site = json.loads(self.outputs[pub.SITE_COPY])
        for layout_id, board in lib.BOARDS.items():
            entry = site[str(layout_id)]
            self.assertEqual(entry["name"], board.name)
            self.assertEqual(entry["angles"], list(board.angles))
            self.assertEqual(entry["holdSets"], {str(i): n for i, n in board.hold_sets})
            self.assertEqual(lib.hold_set_names(layout_id, [i for i, _ in board.hold_sets]),
                             [entry["holdSets"][str(i)] for i, _ in board.hold_sets])

    def test_site_copy_leaves_out_screw_on_feet_as_the_table_does(self):
        table_names = {n for b in lib.BOARDS.values() for _, n in b.hold_sets}
        self.assertNotIn("Screw-on Feet", table_names)
        site = json.loads(self.outputs[pub.SITE_COPY])
        site_names = {n for b in site.values() for n in b["holdSets"].values()}
        self.assertEqual(site_names, table_names)
        self.assertNotIn("Screw-on Feet", self.outputs[pub.SITE_COPY])

    def test_site_copy_is_one_board_per_line_with_a_trailing_newline(self):
        lines = self.outputs[pub.SITE_COPY].split("\n")
        self.assertEqual(lines[0], "{")
        self.assertEqual(lines[-2:], ["}", ""])
        self.assertEqual(len(lines), len(lib.BOARDS) + 3)
        self.assertTrue(lines[1].startswith('"2": {"name": "MoonBoard 2016"'))

    def test_build_is_deterministic(self):
        self.assertEqual(pub.build_outputs(), self.outputs)

    def test_a_copy_that_differs_is_named_as_stale(self):
        with tempfile.TemporaryDirectory() as root:
            for rel, text in self.outputs.items():
                os.makedirs(os.path.dirname(os.path.join(root, rel)), exist_ok=True)
                pathlib.Path(root, rel).write_text(text, encoding="utf-8")
            self.assertEqual(pub.stale_copies(self.outputs, root), [])
            pathlib.Path(root, pub.SITE_COPY).write_text("{}\n", encoding="utf-8")
            self.assertEqual(pub.stale_copies(self.outputs, root), [pub.SITE_COPY])
            os.remove(os.path.join(root, pub.BOARDS_COPY))
            self.assertEqual(pub.stale_copies(self.outputs, root), [pub.BOARDS_COPY, pub.SITE_COPY])


if __name__ == "__main__":
    unittest.main()
