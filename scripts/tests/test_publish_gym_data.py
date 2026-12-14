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


def gym(n, state=lib.UNCONFIRMED, **over):
    g = lib.new_gym(lib.format_id(n), f"Gym {n}", 59.3, 18.0 + n / 100, "Sweden", "Stockholm")
    g["state"] = state
    if state == lib.CONFIRMED:
        g.update(layoutId=3, angle=25, boardName="MoonBoard 2024")
    g.update(over)
    return lib.assign_slugs([g])[0]


class CommittedCopiesTests(unittest.TestCase):
    def test_canonical_list_is_valid_and_in_canonical_form(self):
        gyms = lib.load_gyms()
        self.assertEqual(lib.validate(gyms), [])
        committed = pathlib.Path(lib.GYMS_PATH).read_text(encoding="utf-8")
        self.assertEqual(committed, lib.render_gyms(gyms),
                         "gym-data/gyms.json is not in canonical form (sorted by id, one gym per line)")

    def test_unchecked_list_is_valid_canonical_and_shares_no_id_with_the_published_list(self):
        leads = lib.load_unchecked()
        self.assertEqual(lib.validate_unchecked(leads), [])
        committed = pathlib.Path(lib.UNCHECKED_PATH).read_text(encoding="utf-8")
        self.assertEqual(committed, lib.render_unchecked(leads),
                         "gym-data/unchecked.json is not in canonical form")
        self.assertEqual(lib.shared_ids(lib.load_gyms(), leads), [])

    def test_committed_copies_match_a_fresh_build(self):
        stale = pub.stale_copies(pub.build_outputs(lib.load_gyms()))
        self.assertEqual(stale, [], f"stale: {', '.join(stale)}. Run python3 scripts/publish_gym_data.py")


class BuildTests(unittest.TestCase):
    def setUp(self):
        self.gyms = [gym(1), gym(2, lib.CONFIRMED, website="https://example.com/"), gym(3, lib.CLOSED)]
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
                                  "country": "Sweden", "lat": 59.3, "lng": 18.01})
        self.assertEqual(web[1], {"id": "gym-0002", "name": "Gym 2", "city": "Stockholm",
                                  "country": "Sweden", "lat": 59.3, "lng": 18.02,
                                  "website": "https://example.com/", "layoutId": 3, "angle": 25,
                                  "boardName": "MoonBoard 2024"})

    def test_site_copy_is_the_canonical_text(self):
        self.assertEqual(self.outputs[pub.SITE_COPY], lib.render_gyms(self.gyms))

    def test_build_is_deterministic(self):
        self.assertEqual(pub.build_outputs(list(reversed(self.gyms))), self.outputs)

    def test_invalid_list_builds_nothing(self):
        with self.assertRaises(lib.InvalidGyms):
            pub.build_outputs([gym(1), gym(1)])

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


if __name__ == "__main__":
    unittest.main()
