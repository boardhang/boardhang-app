"""Unit tests for scripts/gym_lib.py and the one-off scripts/import_gyms.py (no network).

Run:  python3 scripts/tests/test_gym_lib.py
"""
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import unittest

_SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(_SCRIPTS))  # import_gyms imports gym_lib as a sibling


def _load(name):
    spec = importlib.util.spec_from_file_location(name, _SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


imp = _load("import_gyms")
lib = imp.lib  # the one gym_lib the script itself imported


def gym(n=1, **over):
    g = lib.new_gym(lib.format_id(n), f"Gym {n}", 59.3, 18.0 + n / 100, "Sweden", "Stockholm")
    g.update(over)
    if "slug" not in over:
        lib.assign_slugs([g])
    return g


def confirmed(n=1, **over):
    return gym(n, **{"state": lib.CONFIRMED, "layoutId": 7, "angle": 40, "boardName": "MoonBoard 2024", **over})


def entry(name="Klätterhallen", lat=59.3, lng=18.0, commercial=True):
    return {"Name": name, "Latitude": lat, "Longitude": lng, "IsCommercial": commercial, "IsLed": True}


def photon(city="Stockholm", country="Sweden", **props):
    return {"features": [{"properties": {"city": city, "country": country, **props}}]}


class SlugTests(unittest.TestCase):
    def test_accented_names_give_ascii_slugs(self):
        self.assertEqual(lib.slugify("Östersunds Klättercenter"), "ostersunds-klattercenter")
        self.assertEqual(lib.slugify("Ørland klatreklubb"), "orland-klatreklubb")
        self.assertEqual(lib.slugify("DAV Kletterzentrum Peißenberg"), "dav-kletterzentrum-peissenberg")
        self.assertEqual(lib.slugify("São Rock"), "sao-rock")
        self.assertEqual(lib.slugify("Łódź"), "lodz")
        self.assertEqual(lib.slugify("  S'Avanzada  Moonboard "), "s-avanzada-moonboard")

    def test_gym_name_without_latin_letters_falls_back_to_the_id(self):
        self.assertEqual(lib.gym_slug("闷头家的月亮板", "gym-0042", set()), "gym-0042")
        self.assertEqual(lib.gym_slug("ΟΑΛΠ", "gym-0007", set()), "gym-0007")

    def test_place_without_latin_letters_gives_an_empty_slug_and_stops_the_write(self):
        g = lib.new_gym("gym-0001", "Climb Lab", 55.75, 37.61, "Россия", "Москва")
        lib.assign_slugs([g])
        self.assertEqual((g["countrySlug"], g["citySlug"]), ("", ""))
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "gyms.json")
            with self.assertRaises(lib.InvalidGyms) as ctx:
                lib.write_gyms(path, [g])
            self.assertFalse(os.path.exists(path))
        self.assertIn("gym-0001 (Climb Lab)", str(ctx.exception))
        self.assertIn("citySlug", str(ctx.exception))

    def test_same_name_in_one_city_gets_distinct_slugs_first_keeps_plain(self):
        a = lib.new_gym("gym-0001", "Vertical World", 47.6, -122.3, "United States", "Seattle")
        b = lib.new_gym("gym-0002", "Vertical World", 47.7, -122.4, "United States", "Seattle")
        c = lib.new_gym("gym-0003", "Vertical World", 47.9, -122.2, "United States", "Everett")
        lib.assign_slugs([b, c, a])
        self.assertEqual(a["slug"], "vertical-world")
        self.assertEqual(b["slug"], "vertical-world-2")
        self.assertEqual(c["slug"], "vertical-world")
        self.assertEqual(lib.validate([a, b, c]), [])

    def test_assign_slugs_leaves_frozen_slugs_alone(self):
        old = gym(1)
        old["city"] = "Solna"  # corrected after the freeze
        new = lib.new_gym("gym-0002", "Gym 1", 59.3, 18.1, "Sweden", "Stockholm")
        lib.assign_slugs([old, new])
        self.assertEqual(old["citySlug"], "stockholm")
        self.assertEqual(new["slug"], "gym-1-2")

    def test_next_id_is_one_past_the_highest_and_never_reuses(self):
        self.assertEqual(lib.next_id([]), "gym-0001")
        self.assertEqual(lib.next_id([gym(1), gym(770, state=lib.CLOSED)]), "gym-0771")


class ValidationTests(unittest.TestCase):
    def assertRejects(self, gyms, fragment):
        errors = lib.validate(gyms)
        self.assertTrue(any(fragment in e for e in errors), f"{fragment!r} not in {errors}")

    def test_valid_list_of_each_state(self):
        gyms = [gym(1), confirmed(2), gym(3, state=lib.CLOSED)]
        self.assertEqual(lib.validate(gyms), [])

    def test_duplicate_id(self):
        self.assertRejects([gym(1), gym(1, slug="other", countrySlug="sweden", citySlug="stockholm")], "duplicate id")

    def test_duplicate_address_path(self):
        a, b = gym(1), gym(2)
        b["slug"] = a["slug"]
        self.assertRejects([a, b], "duplicate address path /gyms/sweden/stockholm/gym-1")

    def test_confirmed_gym_needs_its_board(self):
        self.assertRejects([confirmed(1, layoutId=None)], "confirmed gym with no layoutId")
        self.assertRejects([confirmed(1, angle=None)], "confirmed gym with no angle")
        self.assertRejects([confirmed(1, boardName="")], "confirmed gym with no boardName")

    def test_closed_gym_must_not_keep_a_board(self):
        self.assertRejects([confirmed(1, state=lib.CLOSED)], "closed gym still has a board")

    def test_unconfirmed_gym_must_not_have_a_board(self):
        self.assertRejects([gym(1, angle=40)], "unconfirmed gym still has a board")

    def test_coordinates_out_of_range(self):
        self.assertRejects([gym(1, lat=91)], "coordinates out of range")
        self.assertRejects([gym(1, lng=-181)], "coordinates out of range")
        self.assertRejects([gym(1, lat=0, lng=0)], "0, 0")

    def test_empty_or_non_ascii_slug(self):
        self.assertRejects([gym(1, slug="", countrySlug="sweden", citySlug="stockholm")], "slug ''")
        self.assertRejects([gym(1, slug="klätter", countrySlug="sweden", citySlug="stockholm")], "slug 'klätter'")
        self.assertRejects([gym(1, slug="gym", countrySlug="sweden", citySlug="Stockholm")], "citySlug")

    def test_unknown_state_and_unknown_place(self):
        self.assertRejects([gym(1, state="open")], "state 'open'")
        self.assertRejects([gym(1, city=lib.UNKNOWN_PLACE)], "unknown city")

    def test_wrong_keys(self):
        g = gym(1)
        g["phone"] = "1"
        self.assertRejects([g], "unknown ['phone']")

    def test_website_must_be_a_web_address(self):
        self.assertRejects([gym(1, website="example.com")], "website must start with")
        self.assertEqual(lib.validate([gym(1, website="https://example.com/")]), [])


class WriterTests(unittest.TestCase):
    def test_output_is_sorted_one_per_line_and_byte_identical_twice(self):
        gyms = [gym(3), confirmed(1), gym(2, name="Östersunds Klättercenter")]
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "gym-data", "gyms.json")
            lib.write_gyms(path, gyms)
            first = pathlib.Path(path).read_bytes()
            lib.write_gyms(path, lib.load_gyms(path))
            self.assertEqual(pathlib.Path(path).read_bytes(), first)
        lines = first.decode("utf-8").splitlines()
        self.assertEqual((lines[0], lines[-1]), ("[", "]"))
        self.assertEqual(len(lines), 5)
        self.assertEqual([json.loads(line.rstrip(","))["id"] for line in lines[1:-1]],
                         ["gym-0001", "gym-0002", "gym-0003"])
        self.assertIn("Östersunds", lines[2])
        self.assertEqual(list(json.loads(lines[1].rstrip(","))), list(lib.GYM_KEYS))


    def test_ids_past_9999_sort_by_number(self):
        gyms = [gym(10000), gym(9999), gym(2)]
        ids = [g["id"] for g in json.loads(lib.render_gyms(gyms))]
        self.assertEqual(ids, ["gym-0002", "gym-9999", "gym-10000"])


class UncheckedTests(unittest.TestCase):
    def lead(self, n=1, **over):
        g = lib.new_lead(lib.format_id(n), f"Lead {n}", 59.3, 18.0, "Sweden", "Stockholm")
        g.update(over)
        return g

    def test_valid_leads_write_one_per_line_sorted_by_number(self):
        leads = [self.lead(10000), self.lead(2, review="not a gym"), self.lead(1)]
        self.assertEqual(lib.validate_unchecked(leads), [])
        text = lib.render_unchecked(leads)
        self.assertEqual([g["id"] for g in json.loads(text)], ["gym-0001", "gym-0002", "gym-10000"])
        self.assertEqual(text, lib.render_unchecked(json.loads(text)))

    def test_rejects_a_duplicate_id_a_bad_position_and_an_unknown_place(self):
        errors = lib.validate_unchecked([self.lead(1), self.lead(1), self.lead(2, lat=0, lng=0),
                                         self.lead(3, city=lib.UNKNOWN_PLACE), self.lead(4, review="")])
        text = "\n".join(errors)
        for fragment in ("duplicate id", "0, 0", "gym-0003 (Lead 3): unknown city", "review must be null or text"):
            self.assertIn(fragment, text)

    def test_an_id_may_be_in_one_file_only_and_next_id_counts_both(self):
        published, waiting = [gym(1), gym(3)], [self.lead(3), self.lead(7, review="not a gym")]
        self.assertEqual(lib.shared_ids(published, waiting), ["gym-0003"])
        self.assertEqual(lib.next_id(published + waiting), "gym-0008")


class ImportTests(unittest.TestCase):
    def run_import(self, d, entries, answers, corrections=None):
        source = os.path.join(d, "list.json")
        with open(source, "w", encoding="utf-8") as f:
            json.dump({"gyms": entries}, f)
        corrections_path = None
        if corrections is not None:
            corrections_path = os.path.join(d, "corrections.json")
            with open(corrections_path, "w", encoding="utf-8") as f:
                json.dump(corrections, f)
        self.calls = []

        def fetch(lat, lng):
            self.calls.append((lat, lng))
            answer = answers[(lat, lng)]
            if isinstance(answer, Exception):
                raise answer
            return answer

        out = os.path.join(d, "gym-data", "unchecked.json")
        gyms = imp.run(source, out, os.path.join(d, "cache.json"), corrections_path, delay=0,
                       report_path=os.path.join(d, "report.tsv"), fetch=fetch,
                       sleep=lambda s: None, log=lambda *a: None)
        return out, gyms

    def test_refuses_to_run_when_the_list_exists(self):
        with tempfile.TemporaryDirectory() as d:
            os.makedirs(os.path.join(d, "gym-data"))
            out = os.path.join(d, "gym-data", "unchecked.json")
            pathlib.Path(out).write_text("[]\n")
            with self.assertRaises(SystemExit) as ctx:
                imp.run(os.path.join(d, "missing.json"), out, os.path.join(d, "cache.json"))
            self.assertIn("already exists", str(ctx.exception))
            self.assertEqual(pathlib.Path(out).read_text(), "[]\n")

    def test_home_boards_other_makers_and_unplaced_entries_are_left_out(self):
        entries = [
            entry("Home wall", 1.0, 1.0, commercial=False),
            {"gym_uuid": "abc", "name": "Other maker's gym", "latitude": 2.0, "longitude": 2.0, "walls": []},
            entry("No position", 0, 0),
            entry("  Klättercentret  Telefonplan ", 59.3, 18.0),
        ]
        with tempfile.TemporaryDirectory() as d:
            out, gyms = self.run_import(d, entries, {(59.3, 18.0): photon()})
            self.assertEqual(self.calls, [(59.3, 18.0)])
            written = lib.load_unchecked(out)
        self.assertEqual(written, [{
            "id": "gym-0001", "name": "Klättercentret Telefonplan", "country": "Sweden",
            "city": "Stockholm", "lat": 59.3, "lng": 18.0, "review": None,
        }])

    def test_failed_lookup_marks_the_city_unknown_and_stops_the_write(self):
        entries = [entry("Good", 59.3, 18.0), entry("Lost Gym", 10.0, 10.0), entry("Empty", 20.0, 20.0)]
        answers = {(59.3, 18.0): photon(), (10.0, 10.0): OSError("timed out"), (20.0, 20.0): {"features": []}}
        with tempfile.TemporaryDirectory() as d:
            with self.assertRaises(SystemExit) as ctx:
                self.run_import(d, entries, answers)
            self.assertFalse(os.path.exists(os.path.join(d, "gym-data", "unchecked.json")))
            report = pathlib.Path(d, "report.tsv").read_text()
            cache = json.loads(pathlib.Path(d, "cache.json").read_text())
        message = str(ctx.exception)
        self.assertIn("Nothing written", message)
        self.assertIn("gym-0002 (Lost Gym): unknown city", message)
        self.assertIn("gym-0003 (Empty): unknown city", message)
        self.assertIn(f"gym-0002\t10.0,10.0\t{lib.UNKNOWN_PLACE}\t{lib.UNKNOWN_PLACE}\tnone\tLost Gym", report)
        self.assertNotIn("10.0,10.0", cache)  # a failed request is retried next run
        self.assertIn("59.3,18.0", cache)

    def test_cached_answers_are_not_fetched_again(self):
        entries = [entry("Good", 59.3, 18.0)]
        with tempfile.TemporaryDirectory() as d:
            out, _ = self.run_import(d, entries, {(59.3, 18.0): photon()})
            os.remove(out)
            self.run_import(d, entries, {})
            self.assertEqual(self.calls, [])

    def test_corrections_replace_looked_up_names(self):
        entries = [entry("Climb Lab", 55.75, 37.61), entry("Kletterhalle", 48.1, 11.5)]
        answers = {(55.75, 37.61): photon("Москва", "Россия"), (48.1, 11.5): photon("Sendling", "Germany")}
        corrections = {"55.75,37.61": {"city": "Moscow", "country": "Russia"}, "48.1,11.5": {"city": "Munich"}}
        with tempfile.TemporaryDirectory() as d:
            _, gyms = self.run_import(d, entries, answers, corrections)
        self.assertEqual([(g["country"], g["city"]) for g in gyms],
                         [("Russia", "Moscow"), ("Germany", "Munich")])

    def test_a_place_with_no_latin_letters_stops_the_write_and_names_the_lead(self):
        entries = [entry("Climb Lab", 55.75, 37.61)]
        with tempfile.TemporaryDirectory() as d:
            with self.assertRaises(SystemExit) as ctx:
                self.run_import(d, entries, {(55.75, 37.61): photon("Москва", "Russia")})
            self.assertFalse(os.path.exists(os.path.join(d, "gym-data", "unchecked.json")))
        self.assertIn("gym-0001 (Climb Lab): city 'Москва' has no Latin letters", str(ctx.exception))

    def test_a_skipped_entry_is_left_out_and_takes_no_id(self):
        entries = [entry("Midpoint Pin", 49.8, 6.1), entry("Real Gym", 59.3, 18.0)]
        answers = {(49.8, 6.1): {"features": []}, (59.3, 18.0): photon()}
        with tempfile.TemporaryDirectory() as d:
            _, gyms = self.run_import(d, entries, answers, {"49.8,6.1": {"skip": True}})
        self.assertEqual([(g["id"], g["name"]) for g in gyms], [("gym-0001", "Real Gym")])

    def test_place_from_photon_fallbacks(self):
        self.assertEqual(imp.place_from_photon(photon("Umeå", "Sweden")), ("Umeå", "Sweden", "city"))
        town = {"features": [{"properties": {"type": "city", "name": "Graz", "country": "Austria"}}]}
        self.assertEqual(imp.place_from_photon(town), ("Graz", "Austria", "name"))
        rural = {"features": [{"properties": {"type": "house", "name": "Shed", "county": "Kerry", "country": "Ireland"}}]}
        self.assertEqual(imp.place_from_photon(rural), ("Kerry", "Ireland", "county"))
        self.assertEqual(imp.place_from_photon(None), (lib.UNKNOWN_PLACE, lib.UNKNOWN_PLACE, "none"))


if __name__ == "__main__":
    unittest.main()
