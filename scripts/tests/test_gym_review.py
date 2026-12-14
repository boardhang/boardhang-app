"""Tests for scripts/gym_review.py: the review sheet and loading a filled-in one.

Run:  python3 scripts/tests/test_gym_review.py
"""
import importlib.util
import os
import pathlib
import sys
import tempfile
import unittest

_SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(_SCRIPTS))  # gym_review imports gym_lib as a sibling

_spec = importlib.util.spec_from_file_location("gym_review", _SCRIPTS / "gym_review.py")
review = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(review)
lib = review.lib  # the one gym_lib the script itself imported


def lead(n, name=None, city="Stockholm", country="Sweden", lat=59.3, lng=None, review_note=None):
    g = lib.new_lead(lib.format_id(n), name or f"Lead {n}", lat, 18.0 + n / 100 if lng is None else lng,
                     country, city)
    g["review"] = review_note
    return g


def row(n, valid="", **cells):
    return {"id": lib.format_id(n), "name": f"Lead {n}", "valid": valid, **cells}


class SheetTests(unittest.TestCase):
    def test_sheet_lists_the_waiting_leads_of_one_country(self):
        leads = [lead(1, "Zeta"), lead(2, "Alpha", city="Umeå"), lead(3, country="Norway", city="Oslo"),
                 lead(4, review_note="not valid"), lead(5, "Beta")]
        rows = review.sheet_rows(leads, "Sweden")
        self.assertEqual(rows[0], list(review.COLUMNS))
        self.assertEqual([r[0] for r in rows[1:]], ["gym-0005", "gym-0001", "gym-0002"])
        self.assertEqual(len(rows[1]), len(review.COLUMNS))
        self.assertIn("query=59.3,18.05", rows[1][5])

    def test_sheet_says_which_leads_share_a_pin(self):
        rows = review.sheet_rows([lead(1, lng=18.0), lead(2, lng=18.0), lead(3, lng=19.0)], "Sweden")
        shares = {r[0]: r[6] for r in rows[1:]}
        self.assertEqual(shares, {"gym-0001": "gym-0002", "gym-0002": "gym-0001", "gym-0003": ""})

    def test_a_written_sheet_reads_back_with_short_keys(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "sweden.csv")
            rows = review.sheet_rows([lead(1, "Klättercentret")], "Sweden")
            rows[1][7], rows[1][10], rows[1][11] = "yes", "2024", "40"
            review.write_sheet(path, rows)
            (read,) = review.read_sheet(path)
        self.assertEqual((read["id"], read["name"], read["valid"], read["board"], read["angle"]),
                         ("gym-0001", "Klättercentret", "yes", "2024", "40"))

    def test_a_sheet_saved_with_semicolons_reads_too(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "sweden.csv")
            pathlib.Path(path).write_text("id;name;VALID? (yes / no);notes\ngym-0001;Östersund;no;closed 2025\n",
                                          encoding="utf-8-sig")
            (read,) = review.read_sheet(path)
        self.assertEqual(read, {"id": "gym-0001", "name": "Östersund", "valid": "no", "notes": "closed 2025"})


class ApplyTests(unittest.TestCase):
    def setUp(self):
        self.leads = [lead(1, "Klättercentret"), lead(2, "Karbin"), lead(3, "Old Wall"), lead(4, "Karbins"),
                      lead(5, "Untouched")]

    def apply(self, rows, gyms=()):
        return review.apply_rows(rows, list(gyms), self.leads)

    def test_yes_without_a_board_publishes_the_gym_as_checked_board_not_known(self):
        gyms, leads, log, problems = self.apply([row(1, "yes")])
        self.assertEqual(problems, [])
        (gym,) = gyms
        self.assertEqual((gym["id"], gym["state"], gym["layoutId"], gym["slug"], gym["citySlug"]),
                         ("gym-0001", "unconfirmed", None, "klattercentret", "stockholm"))
        self.assertNotIn("gym-0001", [g["id"] for g in leads])
        self.assertEqual(len(leads), 4)
        self.assertIn("board not known", log[0])

    def test_yes_with_board_and_angle_publishes_it_confirmed(self):
        gyms, _, _, problems = self.apply([row(2, "Yes", board="Masters 2019", angle="25°",
                                                address="Storgatan 1", website="https://example.com/")])
        self.assertEqual(problems, [])
        (gym,) = gyms
        self.assertEqual((gym["state"], gym["layoutId"], gym["angle"], gym["boardName"]),
                         ("confirmed", 5, 25, "MoonBoard Masters 2019"))
        self.assertEqual((gym["address"], gym["website"]), ("Storgatan 1", "https://example.com/"))

    def test_corrected_name_and_city_are_used_and_the_slugs_come_from_them(self):
        gyms, _, _, problems = self.apply([row(1, "yes", **{"correct name": "Klättercentret Telefonplan",
                                                            "correct city": "Hägersten"})])
        self.assertEqual(problems, [])
        self.assertEqual((gyms[0]["name"], gyms[0]["city"], gyms[0]["slug"], gyms[0]["citySlug"]),
                         ("Klättercentret Telefonplan", "Hägersten", "klattercentret-telefonplan", "hagersten"))

    def test_no_and_duplicate_keep_the_lead_with_the_reason_and_publish_nothing(self):
        gyms, leads, _, problems = self.apply([row(3, "no", notes="closed in 2025"),
                                               row(4, "duplicate of GYM-0002"), row(5, "duplicate")])
        self.assertEqual((gyms, problems), ([], []))
        notes = {g["id"]: g["review"] for g in leads}
        self.assertEqual(notes["gym-0003"], "not valid: closed in 2025")
        self.assertEqual(notes["gym-0004"], "duplicate of gym-0002")
        self.assertEqual(notes["gym-0005"], "duplicate")
        self.assertIsNone(notes["gym-0001"])
        self.assertEqual(review.waiting(leads), [g for g in leads if g["id"] in ("gym-0001", "gym-0002")])

    def test_an_empty_verdict_leaves_the_lead_waiting(self):
        gyms, leads, log, problems = self.apply([row(1), row(2, "")])
        self.assertEqual((gyms, log, problems), ([], [], []))
        self.assertEqual(len(leads), 5)

    def test_a_board_without_an_angle_or_an_unknown_board_is_a_problem(self):
        _, _, _, problems = self.apply([row(1, "yes", board="2024"), row(2, "yes", board="2018", angle="40"),
                                        row(4, "yes", board="2016", angle="steep")])
        text = "\n".join(problems)
        self.assertIn("gym-0001 (Lead 1): needs both a board and an angle", text)
        self.assertIn("unknown board '2018'", text)
        self.assertIn("angle 'steep' is not a number", text)

    def test_an_unknown_verdict_an_unknown_id_and_a_published_gym_are_problems(self):
        already = lib.assign_slugs([lib.new_gym("gym-0009", "Published", 59.3, 18.2, "Sweden", "Stockholm")])
        _, _, _, problems = self.apply([row(1, "maybe"), row(77, "yes"), row(9, "yes")], gyms=already)
        text = "\n".join(problems)
        self.assertIn("VALID? is 'maybe'", text)
        self.assertIn("gym-0077 (Lead 77): no such lead", text)
        self.assertIn("gym-0009 (Lead 9): already published", text)

    def test_a_new_gym_takes_the_next_free_slug_beside_a_published_one(self):
        already = lib.assign_slugs([lib.new_gym("gym-0009", "Karbin", 59.3, 18.2, "Sweden", "Stockholm")])
        gyms, _, _, problems = self.apply([row(2, "yes")], gyms=already)
        self.assertEqual(problems, [])
        self.assertEqual({g["id"]: g["slug"] for g in gyms}, {"gym-0009": "karbin", "gym-0002": "karbin-2"})

    def test_inputs_are_not_changed_in_place(self):
        before = [dict(g) for g in self.leads]
        self.apply([row(3, "no"), row(1, "yes")])
        self.assertEqual(self.leads, before)

    def test_every_board_the_sheet_offers_has_a_layout_and_a_name(self):
        self.assertEqual(sorted(layout for layout, _ in review.BOARDS.values()), [2, 3, 4, 5, 6, 7])


if __name__ == "__main__":
    unittest.main()
