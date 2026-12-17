"""Tests for scripts/publish_gym_data.py: the two generated copies of the gym list.

The first class fails when a committed copy is stale. Fix: python3 scripts/publish_gym_data.py

Run:  python3 scripts/tests/test_publish_gym_data.py
"""
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import unittest

_SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(_SCRIPTS))  # publish_gym_data imports gym_lib as a sibling


def _load(name):
    spec = importlib.util.spec_from_file_location(name, _SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


pub = _load("publish_gym_data")
lib = pub.lib  # the one gym_lib the script itself imported


def gym(n, state=lib.UNCONFIRMED, hold_sets=None, **over):
    """A gym in the file's shape. A reported or confirmed one has one board, a MoonBoard 2024
    at 25° with that status and these hold sets, unless `boards` is given."""
    g = lib.new_gym(lib.format_id(n), f"Gym {n}", 59.3, 18.0 + n / 100, "Sweden", "Stockholm")
    g["state"] = state
    if state in (lib.CONFIRMED, lib.REPORTED):
        g["boards"] = [lib.board_entry(3, 25, hold_sets, state)]
    g.update(over)
    return lib.assign_slugs([g])[0]


# The keys of a board in the site copy, in order: the entry's own, then the names.
SITE_BOARD_KEYS = list(lib.BOARD_ENTRY_KEYS) + ["holdSetNames"]


class CommittedCopiesTests(unittest.TestCase):
    def test_canonical_list_is_valid_and_in_canonical_form(self):
        gyms = lib.load_gyms()
        self.assertEqual(lib.validate(gyms), [])
        committed = pathlib.Path(lib.GYMS_PATH).read_text(encoding="utf-8")
        self.assertEqual(committed, lib.render_gyms(gyms),
                         "gym-data/gyms.json is not in canonical form (sorted by id, one gym per line)")

    def test_committed_copies_match_a_fresh_build(self):
        stale = pub.stale_copies(pub.build_outputs(lib.load_gyms()))
        self.assertEqual(stale, [], f"stale: {', '.join(stale)}. Run python3 scripts/publish_gym_data.py")


class BuildTests(unittest.TestCase):
    def setUp(self):
        self.gyms = [gym(1, led=False), gym(2, lib.CONFIRMED, website="https://example.com/", led=True),
                     gym(3, lib.CLOSED)]
        self.outputs = pub.build_outputs(self.gyms)

    def test_closed_gym_is_in_the_site_copy_and_absent_from_the_app_copy(self):
        site = json.loads(self.outputs[pub.SITE_COPY])
        web = json.loads(self.outputs[pub.WEB_COPY])
        self.assertEqual([g["id"] for g in site], ["gym-0001", "gym-0002", "gym-0003"])
        self.assertEqual(site[2]["state"], "closed")
        self.assertEqual([g["id"] for g in web], ["gym-0001", "gym-0002"])

    def test_app_copy_carries_only_what_the_map_needs(self):
        web = json.loads(self.outputs[pub.WEB_COPY])
        self.assertEqual(web[0], {"id": "gym-0001", "name": "Gym 1", "city": "Stockholm",
                                  "country": "Sweden", "lat": 59.3, "lng": 18.01, "led": False})
        self.assertEqual(web[1], {"id": "gym-0002", "name": "Gym 2", "city": "Stockholm",
                                  "country": "Sweden", "lat": 59.3, "lng": 18.02,
                                  "website": "https://example.com/", "led": True,
                                  "boards": [{"layoutId": 3, "angle": 25, "boardName": "MoonBoard 2024"}]})
        self.assertEqual([list(g) for g in web],
                         [["id", "name", "city", "country", "lat", "lng", "led"],
                          ["id", "name", "city", "country", "lat", "lng", "website", "led", "boards"]])

    def test_app_copy_has_instagram_only_on_a_gym_that_has_one(self):
        """After `website`, where the app's own mapping of a live row puts it; a closed gym is
        left out with or without one."""
        gyms = [gym(1), gym(2, instagram="blocschmiede"),
                gym(3, lib.CONFIRMED, website="https://example.com/", instagram="karbin.sthlm", led=True),
                gym(4, lib.CLOSED, instagram="gone_gym")]
        web = json.loads(pub.web_text(gyms))
        self.assertEqual([g["id"] for g in web], ["gym-0001", "gym-0002", "gym-0003"])
        self.assertEqual([g.get("instagram", "absent") for g in web], ["absent", "blocschmiede", "karbin.sthlm"])
        self.assertEqual([list(g) for g in web],
                         [["id", "name", "city", "country", "lat", "lng"],
                          ["id", "name", "city", "country", "lat", "lng", "instagram"],
                          ["id", "name", "city", "country", "lat", "lng", "website", "instagram", "led", "boards"]])
        # The site copy holds every key of every gym, the closed one's too.
        site = json.loads(pub.site_text(gyms))
        self.assertEqual([g["instagram"] for g in site], [None, "blocschmiede", "karbin.sthlm", "gone_gym"])

    def test_app_copy_keeps_every_board_and_marks_only_the_reported_ones(self):
        """A confirmed gym's reported board is in the app copy with its mark; its confirmed
        board carries none, and neither does the gym."""
        mixed = gym(4, lib.CONFIRMED, boards=[lib.board_entry(4, 25, [11, 12], lib.REPORTED),
                                              lib.board_entry(5, 40, None, lib.CONFIRMED)])
        both = gym(5, lib.REPORTED, boards=[lib.board_entry(2, 40, None, lib.REPORTED),
                                            lib.board_entry(2, 25, [], lib.REPORTED)])
        web = json.loads(pub.web_text([gym(1), mixed, both, gym(6, lib.CLOSED)]))
        self.assertEqual([g["id"] for g in web], ["gym-0001", "gym-0004", "gym-0005"])
        self.assertNotIn("boards", web[0])   # an empty list is dropped
        self.assertNotIn("state", web[1])
        self.assertEqual(web[1]["boards"], [
            {"layoutId": 4, "angle": 25, "boardName": "MoonBoard Masters 2017", "holdSets": [11, 12],
             "state": "reported"},
            {"layoutId": 5, "angle": 40, "boardName": "MoonBoard Masters 2019"}])  # hold sets not known: dropped
        self.assertEqual(web[2]["state"], "reported")
        self.assertEqual(web[2]["boards"], [
            {"layoutId": 2, "angle": 40, "boardName": "MoonBoard 2016", "state": "reported"},
            {"layoutId": 2, "angle": 25, "boardName": "MoonBoard 2016", "holdSets": [], "state": "reported"}])

    def test_site_copy_is_every_gym_whole_with_hold_set_names_on_each_board(self):
        site = json.loads(self.outputs[pub.SITE_COPY])
        self.assertEqual([list(g) for g in site], [list(lib.GYM_KEYS)] * 3)
        canonical = json.loads(lib.render_gyms(self.gyms))
        own = [k for k in lib.GYM_KEYS if k != "boards"]
        self.assertEqual([{k: g[k] for k in own} for g in site], [{k: g[k] for k in own} for g in canonical])
        self.assertEqual([g["boards"] for g in site], [
            [],
            [{"layoutId": 3, "angle": 25, "boardName": "MoonBoard 2024", "holdSets": None,
              "state": "confirmed", "holdSetNames": None}],
            []])  # a gym with no board, and a closed one, keep an empty list
        self.assertEqual(list(site[1]["boards"][0]), SITE_BOARD_KEYS)
        # No one-board field is left on the gym.
        self.assertTrue(all(k not in g for g in site for k in ("layoutId", "angle", "boardName", "holdSets",
                                                               "holdSetNames")))

    def test_site_copy_holds_every_board_of_a_gym_whose_boards_are_all_confirmed_or_all_reported(self):
        confirmed = gym(4, lib.CONFIRMED, boards=[lib.board_entry(4, 25, [11, 12], lib.CONFIRMED),
                                                  lib.board_entry(5, 40, None, lib.CONFIRMED)])
        reported = gym(5, lib.REPORTED, boards=[lib.board_entry(2, 40, None, lib.REPORTED),
                                                lib.board_entry(2, 25, [], lib.REPORTED)])
        site = json.loads(pub.site_text([confirmed, reported]))
        self.assertEqual([(b["boardName"], b["angle"], b["state"]) for b in site[0]["boards"]],
                         [("MoonBoard Masters 2017", 25, "confirmed"), ("MoonBoard Masters 2019", 40, "confirmed")])
        self.assertEqual([(b["boardName"], b["angle"], b["state"]) for b in site[1]["boards"]],
                         [("MoonBoard 2016", 40, "reported"), ("MoonBoard 2016", 25, "reported")])
        self.assertEqual([len(b["holdSetNames"]) if b["holdSetNames"] is not None else None
                          for g in site for b in g["boards"]], [2, None, None, 0])

    def test_site_copy_leaves_out_a_board_a_climber_reported_for_a_confirmed_gym(self):
        """AE10. The gym's page is indexed, so the site holds its confirmed board only; the app
        copy holds both. Once the owner confirms the second board, the site holds both."""
        boards = [lib.board_entry(4, 25, [11, 12], lib.REPORTED), lib.board_entry(5, 40, None, lib.CONFIRMED)]
        mixed = gym(4, lib.CONFIRMED, boards=boards)
        site = json.loads(pub.site_text([mixed]))
        self.assertEqual(site[0]["state"], "confirmed")
        self.assertEqual([(b["layoutId"], b["angle"], b["state"]) for b in site[0]["boards"]], [(5, 40, "confirmed")])
        self.assertEqual(len(json.loads(pub.web_text([mixed]))[0]["boards"]), 2)

        promoted = gym(4, lib.CONFIRMED, boards=[{**boards[0], "state": lib.CONFIRMED}, boards[1]])
        site = json.loads(pub.site_text([promoted]))
        self.assertEqual([(b["layoutId"], b["angle"], b["state"]) for b in site[0]["boards"]],
                         [(4, 25, "confirmed"), (5, 40, "confirmed")])

    def test_reported_gym_carries_its_state_in_the_app_copy_and_a_confirmed_one_does_not(self):
        web = json.loads(pub.web_text([gym(1), gym(2, lib.CONFIRMED), gym(3, lib.REPORTED)]))
        self.assertEqual(["state" in g for g in web], [False, False, True])
        self.assertEqual(web[2], {"id": "gym-0003", "name": "Gym 3", "city": "Stockholm", "country": "Sweden",
                                  "lat": 59.3, "lng": 18.03, "state": "reported",
                                  "boards": [{"layoutId": 3, "angle": 25, "boardName": "MoonBoard 2024",
                                              "state": "reported"}]})
        site = json.loads(pub.site_text([gym(3, lib.REPORTED)]))
        self.assertEqual(site[0]["state"], "reported")

    def test_hold_sets_reach_both_copies_and_their_names_only_the_site_copy(self):
        gyms = [gym(1, lib.REPORTED, hold_sets=[6, 9]), gym(2, lib.CONFIRMED, hold_sets=[]), gym(3, lib.CONFIRMED)]
        web = json.loads(pub.web_text(gyms))
        site = json.loads(pub.site_text(gyms))
        self.assertEqual([g["boards"][0].get("holdSets", "absent") for g in web], [[6, 9], [], "absent"])
        self.assertTrue(all("holdSetNames" not in g and "holdSetNames" not in g["boards"][0] for g in web))
        self.assertTrue(all("holdSets" not in g and "layoutId" not in g for g in web))  # on the board, not the gym
        self.assertEqual([g["boards"][0]["holdSets"] for g in site], [[6, 9], [], None])
        self.assertEqual([g["boards"][0]["holdSetNames"] for g in site], [["Hold Set E", "Wooden Holds B"], [], None])

    def test_board_table_copy_is_the_python_table(self):
        boards = json.loads(self.outputs[pub.BOARDS_COPY])
        self.assertEqual([b["layoutId"] for b in boards], list(lib.BOARDS))
        self.assertEqual(boards[0], {"layoutId": 2, "name": "MoonBoard 2016", "angles": [40, 25],
                                     "holdSets": [{"id": 2, "name": "Hold Set A"}, {"id": 3, "name": "Hold Set B"},
                                                  {"id": 4, "name": "Original School Holds"}]})

    def test_build_is_deterministic(self):
        self.assertEqual(pub.build_outputs(list(reversed(self.gyms))), self.outputs)

    def test_invalid_list_builds_nothing(self):
        with self.assertRaises(lib.InvalidGyms):
            pub.build_outputs([gym(1), gym(1)])
        for text in (pub.web_text, pub.site_text):
            with self.assertRaises(lib.InvalidGyms):
                text([gym(1), gym(1)])

    def test_a_copy_that_differs_is_named_as_stale(self):
        with tempfile.TemporaryDirectory() as root:
            for rel, text in self.outputs.items():
                os.makedirs(os.path.dirname(os.path.join(root, rel)), exist_ok=True)
                pathlib.Path(root, rel).write_text(text, encoding="utf-8")
            self.assertEqual(pub.stale_copies(self.outputs, root), [])
            pathlib.Path(root, pub.WEB_COPY).write_text("[]\n", encoding="utf-8")
            self.assertEqual(pub.stale_copies(self.outputs, root), [pub.WEB_COPY])
            os.remove(os.path.join(root, pub.SITE_COPY))
            self.assertEqual(pub.stale_copies(self.outputs, root), [pub.SITE_COPY, pub.WEB_COPY])
            os.remove(os.path.join(root, pub.BOARDS_COPY))
            self.assertEqual(pub.stale_copies(self.outputs, root), [pub.SITE_COPY, pub.WEB_COPY, pub.BOARDS_COPY])


if __name__ == "__main__":
    unittest.main()
