"""Tests for scripts/find_gym_addresses.py: the name match, the address-on-a-page check, the
address layout and the rule for what counts as verified. No network: the stages that ask
Photon, OpenStreetMap or a website are not run here.

    python3 -m unittest discover -s scripts/tests -p 'test_*.py'
"""
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import find_gym_addresses as find  # noqa: E402
import gym_lib as lib  # noqa: E402
from catalog_fakes import GYMS_COLUMNS, ClampingServer  # noqa: E402


def gym(name="Eifelblock Trier", city="Trier", country="Germany", lat=49.75, lng=6.64):
    return {"id": "gym-0001", "name": name, "city": city, "country": country, "lat": lat, "lng": lng}


def place(name, lat=49.75, lng=6.64, **tags):
    tags = {"name": name, "sport": "climbing", "leisure": "sports_centre", **tags}
    return {"id": "node/1", "lat": lat, "lng": lng, "tags": {k: v for k, v in tags.items() if v is not None}}


ADDRESS = {"addr:street": "Niederkircher Straße", "addr:housenumber": "10",
           "addr:postcode": "54294", "addr:city": "Trier"}


class NameMatch(unittest.TestCase):
    def test_same_name_in_another_case_or_with_other_punctuation_is_exact(self):
        self.assertEqual(find.name_match("BlOKatowice", "Katowice", "BLOKatowice"), "exact")
        self.assertEqual(find.name_match("Crimper's Climbing Gym", "Christiansburg", "Crimpers Climbing Gym"), "exact")

    def test_the_city_and_the_generic_words_do_not_count(self):
        self.assertEqual(find.name_match("Beta Boulders Amsterdam", "Amsterdam", "Beta Boulders"), "exact")
        self.assertEqual(find.name_match("Moonboard 2016 Rocklands St Wendel", "Sankt Wendel", "Rocklands"), "words")

    def test_a_name_inside_a_longer_one_matches_by_words(self):
        self.assertEqual(find.name_match("Vertigo Moon Board", "Bra", "ASD Vertigo Climbing Village"), "words")
        self.assertEqual(find.name_match("Murikka ry", "Seinäjoki", "Murikka"), "words")

    def test_a_small_difference_in_spelling_is_close(self):
        self.assertEqual(find.name_match("Boulderwelt Frankfurt", "Offenbach", "Boulderwelt Frankfort"), "close")

    def test_a_shared_generic_word_or_the_city_alone_is_no_match(self):
        self.assertIsNone(find.name_match("The Dunkeld Gym", "Dunkeld", "The Dunkeld Vet"))
        self.assertIsNone(find.name_match("Kletter- und Boulderzentrum München", "Gilching", "DAV Kletter- und Boulderzentrum"))
        self.assertIsNone(find.name_match("Klättercentret Malmö", "Malmö", "Malmö Klätterklubb"))

    def test_names_that_share_only_a_generic_word_do_not_match(self):
        self.assertIsNone(find.name_match("Rock & Board", "Sevilla", "Rock & Wall Climbing"))
        self.assertIsNone(find.name_match("Up Climbing", "Lyon", "Up Escalade"))

    def test_one_short_shared_word_is_too_flimsy(self):
        self.assertIsNone(find.name_match("Up Climbing", "Lyon", "Up and Down Escalade"))
        self.assertIsNone(find.name_match("K2 ŽILINA", "Žilina", "Lezecká stena K2 Žilina"))


class PageShows(unittest.TestCase):
    def tokens(self, markup):
        return find.page_tokens(markup)

    def test_street_and_number_together(self):
        page = self.tokens("<p>Eifelblock GmbH<br>Niederkircher Straße 10<br>54294 Trier</p>")
        self.assertIsNotNone(find.page_shows(page, "Niederkircher Straße", "10"))

    def test_a_shortened_or_glued_street_word_still_matches(self):
        self.assertIsNotNone(find.page_shows(self.tokens("Niederkircher Str. 10"), "Niederkircher Straße", "10"))
        self.assertIsNotNone(find.page_shows(self.tokens("Hauptstr. 5, 12345 Ort"), "Hauptstraße", "5"))
        self.assertIsNotNone(find.page_shows(self.tokens("2220 S Tryon St, Charlotte"), "South Tryon Street", "2220"))

    def test_number_before_or_after_the_street(self):
        self.assertIsNotNone(find.page_shows(self.tokens("199 Ferry Road, Waltham"), "Ferry Road", "199"))
        self.assertIsNotNone(find.page_shows(self.tokens("ul. Fabryczna 10, 53-609 Wrocław"), "Fabryczna", "10"))

    def test_a_json_ld_block_and_entities_are_read(self):
        page = self.tokens('<script type="application/ld+json">{"streetAddress":"Tom-Mutters-Stra\\u00dfe 8"}</script>')
        self.assertIsNotNone(find.page_shows(page, "Tom-Mutters-Straße", "8"))
        self.assertIsNotNone(find.page_shows(self.tokens("J&auml;rnv&auml;gsall&eacute;n 20"), "Järnvägsallén", "20"))

    def test_the_street_with_another_number_is_not_shown(self):
        self.assertIsNone(find.page_shows(self.tokens("Stadionplein 18, Amsterdam"), "Stadionplein", "10"))
        self.assertIsNone(find.page_shows(self.tokens("Stadionplein in Amsterdam. Open 10 to 22."), "Stadionplein", "10"))

    def test_the_number_far_from_the_street_is_not_shown(self):
        page = self.tokens("Ferry Road is where we are. Come by any day of the week, we have 199 problems.")
        self.assertIsNone(find.page_shows(page, "Ferry Road", "199"))

    def test_a_number_with_a_letter_or_a_range(self):
        self.assertIsNotNone(find.page_shows(self.tokens("R. Conde Carvalhal 26 E"), "Rua Conde Carvalhal", "26E"))
        self.assertIsNotNone(find.page_shows(self.tokens("Veselá 172/6"), "Veselá", "172/6"))

    def test_a_short_street_word_needs_the_postcode_too(self):
        page = "4923 E 32nd St S, Tulsa"
        self.assertIsNone(find.page_shows(self.tokens(page), "East 32nd Street South", "4923", "74135"))
        self.assertIsNotNone(find.page_shows(self.tokens(page + ", OK 74135"), "East 32nd Street South", "4923", "74135"))

    def test_no_street_or_no_number_shows_nothing(self):
        self.assertIsNone(find.page_shows(self.tokens("Avenida 5"), "Avenida", "5"))
        self.assertIsNone(find.page_shows(self.tokens("Ferry Road"), "Ferry Road", ""))


class FormatAddress(unittest.TestCase):
    def test_the_number_follows_the_street_by_default(self):
        self.assertEqual(find.format_address(ADDRESS, "Germany", "Trier"), "Niederkircher Straße 10, 54294 Trier")

    def test_countries_that_put_the_number_first(self):
        tags = {"addr:street": "South Tryon Street", "addr:housenumber": "2220", "addr:city": "Charlotte",
                "addr:state": "NC", "addr:postcode": "28203"}
        self.assertEqual(find.format_address(tags, "United States", "Charlotte"),
                         "2220 South Tryon Street, Charlotte, NC 28203")
        tags = {"addr:street": "Ferry Road", "addr:housenumber": "199", "addr:postcode": "8011"}
        self.assertEqual(find.format_address(tags, "New Zealand", "Christchurch"), "199 Ferry Road, Christchurch 8011")

    def test_our_city_stands_in_for_a_missing_one(self):
        tags = {"addr:street": "Fabryczna", "addr:housenumber": "10"}
        self.assertEqual(find.format_address(tags, "Poland", "Wrocław"), "Fabryczna 10, Wrocław")

    def test_a_postcode_is_spaced_as_its_country_writes_it(self):
        for code, country, want in (("1014AK", "Netherlands", "1014 AK"), ("41703", "Sweden", "417 03"),
                                    ("973 34", "Sweden", "973 34"), ("n1e6t9", "Canada", "N1E 6T9"),
                                    ("40186", "Poland", "40-186"), ("70800", "Czechia", "708 00"),
                                    ("54294", "Germany", "54294"), ("", "Sweden", "")):
            self.assertEqual(find.tidy_postcode(code, country), want)
        tags = {"addr:street": "Transformatorweg", "addr:housenumber": "32", "addr:postcode": "1014AK"}
        self.assertEqual(find.format_address(tags, "Netherlands", "Amsterdam"),
                         "Transformatorweg 32, 1014 AK Amsterdam")

    def test_no_house_number_or_a_country_not_laid_out_gives_nothing(self):
        self.assertIsNone(find.format_address({"addr:street": "Ferry Road"}, "New Zealand", "Christchurch"))
        self.assertIsNone(find.format_address(ADDRESS, "Japan", "Tokyo"))


class InstagramHandle(unittest.TestCase):
    def test_a_handle_a_link_and_a_page(self):
        self.assertEqual(find.instagram_handle("@eifelblock"), "eifelblock")
        self.assertEqual(find.instagram_handle("https://www.instagram.com/eifelblock/"), "eifelblock")
        self.assertEqual(find.instagram_handle('<a href="https://instagram.com/p/abc">x</a> '
                                               '<a href="https://instagram.com/eifel.block">y</a>'), "eifel.block")

    def test_nothing_usable(self):
        self.assertIsNone(find.instagram_handle(""))
        self.assertIsNone(find.instagram_handle("https://www.instagram.com/explore/"))


class ChoosePlace(unittest.TestCase):
    def test_a_match_at_the_pin_is_the_gym_whatever_is_further_out(self):
        matches = find.match_places(gym(), [place("Eifelblock"), place("Eifelblock", lat=49.80)])
        chosen, pin_far, why_not = find.choose_place(matches)
        self.assertEqual([round(m["distance"]) for m in chosen], [0])
        self.assertFalse(pin_far)
        self.assertIsNone(why_not)

    def test_one_place_further_out_is_the_gym_with_the_pin_far(self):
        chosen, pin_far, why_not = find.choose_place(find.match_places(gym(), [place("Eifelblock", lat=49.77)]))
        self.assertEqual(len(chosen), 1)
        self.assertTrue(pin_far)
        self.assertIsNone(why_not)

    def test_two_places_of_the_name_further_out_are_not_chosen_between(self):
        matches = find.match_places(gym(), [place("Eifelblock", lat=49.77), place("Eifelblock", lat=49.79)])
        chosen, _, why_not = find.choose_place(matches)
        self.assertEqual(chosen, [])
        self.assertIn("places of this name", why_not)

    def test_away_from_the_pin_only_a_sports_place_matches(self):
        shop = place("Eifelblock", lat=49.77, sport=None, leisure=None, shop="outdoor")
        self.assertEqual(find.match_places(gym(), [shop]), [])

    def test_another_branch_of_the_same_chain_does_not_match(self):
        harlem = gym(name="Movement Harlem Moonboard", city="New York")
        lic = place("Movement LIC", lat=49.77, brand="Movement", operator="Movement Climbing")
        self.assertEqual(find.match_places(harlem, [lic]), [])

    def test_a_former_name_still_matches(self):
        cliffs = gym(name="The Cliffs in LIC/Moonboard", city="New York")
        self.assertEqual(len(find.match_places(cliffs, [place("Movement LIC", old_name="The Cliffs at LIC")])), 1)

    def test_beyond_the_search_radius_nothing_matches(self):
        self.assertEqual(find.match_places(gym(), [place("Eifelblock", lat=50.0)]), [])


class Judge(unittest.TestCase):
    SITE = [("https://eifelblock.example/kontakt", "<p>Niederkircher Str. 10, 54294 Trier</p>"
             '<a href="https://instagram.com/eifelblock">ig</a>')]

    def judge(self, places, pages, nearby=None, g=None):
        g = g or gym()
        return find.judge(g, *find.choose_place(find.match_places(g, places)), nearby, pages)

    def test_verified_when_the_place_is_at_the_pin_and_the_site_shows_the_address(self):
        row = self.judge([place("Eifelblock", website="https://eifelblock.example", **ADDRESS)], self.SITE)
        self.assertEqual(row["confidence"], find.VERIFIED)
        self.assertEqual(row["import"], "yes")
        self.assertEqual(row["address"], "Niederkircher Straße 10, 54294 Trier")
        self.assertEqual(row["website"], "https://eifelblock.example")
        self.assertEqual(row["instagram"], "eifelblock")
        self.assertIn("https://eifelblock.example/kontakt", row["evidence"])

    def test_no_yes_when_the_pin_is_far(self):
        row = self.judge([place("Eifelblock", lat=49.77, website="https://eifelblock.example", **ADDRESS)], self.SITE)
        self.assertEqual(row["confidence"], find.VERIFIED_PIN_FAR)
        self.assertEqual(row["import"], "")
        self.assertIn("km from this place", row["note"])

    def test_no_yes_when_the_site_does_not_show_the_address(self):
        other = [("https://eifelblock.example", "<p>Come and climb. Open 10 to 22.</p>")]
        row = self.judge([place("Eifelblock", website="https://eifelblock.example", **ADDRESS)], other)
        self.assertEqual(row["confidence"], find.OSM_ONLY)
        self.assertEqual(row["import"], "")
        self.assertEqual(row["address"], "Niederkircher Straße 10, 54294 Trier")

    def test_no_yes_without_a_website(self):
        row = self.judge([place("Eifelblock", **ADDRESS)], [])
        self.assertEqual(row["confidence"], find.OSM_ONLY)
        self.assertIn("no website", row["note"])

    def test_no_yes_for_a_place_that_is_not_a_sports_place(self):
        school = place("Eifelblock", sport=None, leisure=None, amenity="university",
                       website="https://eifelblock.example", **ADDRESS)
        row = self.judge([school], self.SITE)
        self.assertEqual(row["confidence"], find.OSM_ONLY)
        self.assertEqual(row["import"], "")

    def test_no_yes_when_the_site_shows_another_postcode(self):
        tags = {**ADDRESS, "addr:postcode": "54290"}
        row = self.judge([place("Eifelblock", website="https://eifelblock.example", **tags)], self.SITE)
        self.assertEqual(row["confidence"], find.OSM_ONLY)
        self.assertEqual(row["import"], "")
        self.assertIn("postcode", row["note"])

    def test_no_yes_for_a_house_number_that_holds_more_than_a_number(self):
        tags = {**ADDRESS, "addr:housenumber": "10 Tor 4/2. HH"}
        row = self.judge([place("Eifelblock", website="https://eifelblock.example", **tags)], self.SITE)
        self.assertEqual(row["import"], "")
        self.assertIn("house number", row["note"])
        for good in ("8", "26E", "172/6", "22-24", "1737 B", "2b"):
            self.assertTrue(find.plain_number(good), good)

    def test_a_nearby_address_counts_only_when_the_site_shows_it(self):
        bare = place("Eifelblock", website="https://eifelblock.example")
        nearby = [{"id": "", "lat": 49.75, "lng": 6.64, "tags": dict(ADDRESS)},
                  {"id": "", "lat": 49.75, "lng": 6.64,
                   "tags": {**ADDRESS, "addr:housenumber": "12"}}]
        row = self.judge([bare], self.SITE, nearby)
        self.assertEqual(row["confidence"], find.VERIFIED)
        self.assertEqual(row["address"], "Niederkircher Straße 10, 54294 Trier")
        self.assertIn("within 60 m", row["note"])
        self.assertEqual(self.judge([bare], [], nearby)["confidence"], find.NO_ADDRESS)

    def test_two_addresses_shown_on_the_site_are_ambiguous(self):
        bare = place("Eifelblock", website="https://eifelblock.example")
        nearby = [{"id": "", "lat": 49.75, "lng": 6.64, "tags": dict(ADDRESS)},
                  {"id": "", "lat": 49.75, "lng": 6.64, "tags": {**ADDRESS, "addr:housenumber": "12"}}]
        pages = [("https://eifelblock.example", "Niederkircher Str. 10 and Niederkircher Str. 12")]
        self.assertEqual(self.judge([bare], pages, nearby)["confidence"], find.AMBIGUOUS)

    def test_a_gym_with_no_place_of_its_name_is_not_found(self):
        row = self.judge([place("Kletterhalle Trier")], self.SITE)
        self.assertEqual(row["confidence"], find.NOT_FOUND)
        self.assertEqual(row["address"], "")


class ContactLinks(unittest.TestCase):
    def test_contact_pages_of_the_same_site_only(self):
        markup = ('<a href="/kontakt">Kontakt</a> <a href="https://other.example/contact">x</a> '
                  '<a href="/preise">Preise</a> <a href="impressum.html">Impressum</a> <a href="/flyer.pdf">Info</a>')
        self.assertEqual(find.contact_links("https://www.eifelblock.example/", markup),
                         ["https://www.eifelblock.example/kontakt", "https://www.eifelblock.example/impressum.html"])


BASE = "https://x.supabase.co"
STAMP = "2026-12-01T10:00:00.123456+00:00"


def row(n, name=None, **over):
    """A `gyms` row as the service-role key reads it."""
    return {"id": lib.format_id(n), "slug": f"gym-{n}", "country_slug": "germany", "city_slug": "trier",
            "name": name or f"Gym {n}", "country": "Germany", "city": "Trier", "lat": 49.75, "lng": 6.64,
            "address": None, "website": None, "instagram": None, "led": None, "state": lib.UNCONFIRMED,
            "boards": [], "updated_at": STAMP, **over}


def server(rows):
    """A project whose `gyms` table has its real columns and a stamped `updated_at`."""
    return ClampingServer([], tables={"gyms": rows}, stamped=("gyms",), columns={"gyms": GYMS_COLUMNS})


class TableCase(unittest.TestCase):
    """Every request goes to a fake: nothing here can reach a real project."""

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        env = mock.patch.dict(os.environ, {"SUPABASE_URL": "", "SUPABASE_SERVICE_ROLE_KEY": "",
                                           "SUPABASE_ANON_KEY": ""})
        env.start()
        self.addCleanup(env.stop)

    def serve(self, fake, before_patch=None):
        """Route the script's requests to `fake`; `before_patch` runs just before a write lands."""
        def answer(req, timeout=None):
            if before_patch and req.get_method() == "PATCH":
                before_patch()
            return fake(req, timeout)
        patcher = mock.patch.object(find.rest, "urlopen", answer)
        patcher.start()
        self.addCleanup(patcher.stop)
        return fake


class Take(TableCase):
    def setUp(self):
        super().setUp()
        self.server = self.serve(server([row(1, "Eifelblock Trier"),
                                         row(2, "Gaia Boulderhalle", address="Tom-Mutters-Straße 8, 35041 Marburg")]))

    def sheet(self, *rows):
        """A sheet as `find` writes it, from (id, yes or "", address, website) rows."""
        path = os.path.join(self.dir.name, "sheet.csv")
        find.write_sheet(path, [{**{key: "" for key, _ in find.SHEET_COLUMNS}, "id": gid, "import": mark,
                                 "address": address, "website": site, "confidence": find.VERIFIED,
                                 "country": "Germany", "city": "x", "name": gid}
                                for gid, mark, address, site in rows])
        return path

    def take(self, sheet, apply=False):
        return find.take(sheet, BASE, "service", apply=apply, log=lambda *_: None)

    def gym(self, n):
        return self.server.row(lib.format_id(n), "gyms")

    def test_a_dry_run_reads_the_table_and_writes_nothing(self):
        sheet = self.sheet(("gym-0001", "yes", "Niederkircher Straße 10, 54294 Trier", "https://eifelblock.example"))
        changes = self.take(sheet)
        self.assertEqual(changes, {"gym-0001": {"address": "Niederkircher Straße 10, 54294 Trier",
                                                "website": "https://eifelblock.example"}})
        self.assertTrue(self.server.gets())
        self.assertEqual(self.server.writes, [])

    def test_apply_writes_the_yes_rows_with_the_updated_at_read_and_only_those(self):
        sheet = self.sheet(("gym-0001", "yes", "Niederkircher Straße 10, 54294 Trier", "https://eifelblock.example"),
                           ("gym-0002", "", "Somewhere Else 1", "https://gaia.example"))
        self.take(sheet, apply=True)
        ((method, url, body),) = self.server.writes
        self.assertEqual(method, "PATCH")
        self.assertIn("id=eq.gym-0001", url)
        self.assertIn("updated_at=eq." + find.rest.quote(STAMP, safe=""), url)  # compare-and-set
        self.assertEqual(body, {"address": "Niederkircher Straße 10, 54294 Trier",
                                "website": "https://eifelblock.example"})
        self.assertEqual(self.gym(1)["address"], "Niederkircher Straße 10, 54294 Trier")
        self.assertEqual(self.gym(1)["website"], "https://eifelblock.example")
        self.assertEqual(self.gym(2)["address"], "Tom-Mutters-Straße 8, 35041 Marburg")
        self.assertIsNone(self.gym(2)["website"])

    def test_an_address_written_by_hand_is_never_overwritten(self):
        sheet = self.sheet(("gym-0001", "yes", "Niederkircher Straße 10, 54294 Trier", ""),
                           ("gym-0002", "yes", "Somewhere Else 1", ""))
        with self.assertRaises(SystemExit) as stop:
            self.take(sheet, apply=True)
        self.assertIn("already has another address", str(stop.exception))
        self.assertEqual(self.server.writes, [])

    def test_bad_rows_stop_the_whole_load(self):
        for sheet_row, why in ((("gym-9999", "yes", "A 1", ""), "no such gym"),
                               (("gym-0001", "yes", "", ""), "no address"),
                               (("gym-0001", "yes", "A 1", "eifelblock.example"), "must start with http")):
            with self.assertRaises(SystemExit) as stop:
                self.take(self.sheet(sheet_row), apply=True)
            self.assertIn(why, str(stop.exception))
        self.assertEqual(self.server.writes, [])
        self.assertIsNone(self.gym(1)["address"])

    def test_a_gym_that_changed_but_already_holds_the_value_counts_as_written(self):
        new = "Niederkircher Straße 10, 54294 Trier"
        self.serve(self.server, before_patch=lambda: self.server.change_row("gym-0001", "gyms", address=new))
        lines = []
        changes = find.take(self.sheet(("gym-0001", "yes", new, "")), BASE, "service", apply=True, log=lines.append)
        self.assertEqual(changes, {"gym-0001": {"address": new}})
        self.assertIn("1 gym(s) written", "\n".join(lines))
        self.assertEqual(self.gym(1)["address"], new)

    def test_a_gym_that_changed_underneath_is_named_and_the_load_stops(self):
        sheet = self.sheet(("gym-0001", "yes", "Niederkircher Straße 10, 54294 Trier", ""),
                           ("gym-0002", "yes", "Tom-Mutters-Straße 8, 35041 Marburg", "https://gaia.example"))
        changed = []

        def someone_else():
            if not changed:  # the first write: gym-0001, in id order
                changed.append(self.server.change_row("gym-0001", "gyms", address="Somewhere Else 1"))
        self.serve(self.server, before_patch=someone_else)
        with self.assertRaises(SystemExit) as stop:
            self.take(sheet, apply=True)
        self.assertIn("gym-0001", str(stop.exception))
        self.assertIn("changed while this ran", str(stop.exception))
        self.assertIn("0 gym(s) written", str(stop.exception))
        self.assertEqual(self.gym(1)["address"], "Somewhere Else 1")  # the other change stands
        self.assertIsNone(self.gym(2)["website"])                      # and nothing after it is written

    def test_take_reads_past_the_1000_row_clamp(self):
        fake = self.serve(server([row(n) for n in range(1, 1201)]))
        changes = self.take(self.sheet(("gym-1150", "yes", "Hauptstraße 5, 54290 Trier", "")), apply=True)
        self.assertEqual(changes, {"gym-1150": {"address": "Hauptstraße 5, 54290 Trier"}})
        self.assertEqual(fake.row("gym-1150", "gyms")["address"], "Hauptstraße 5, 54290 Trier")


class Run(TableCase):
    def test_find_reads_past_the_1000_row_clamp_and_skips_closed_gyms_and_gyms_with_an_address(self):
        rows = [row(n, address="Somewhere 1") for n in range(1, 1201)]
        rows[1149] = row(1150, "Eifelblock Trier")                      # past the first answer
        rows[1159] = row(1160, "Closed Gym", state=lib.CLOSED)
        fake = self.serve(server(rows))
        asked = []
        with mock.patch.object(find, "photon_places", side_effect=lambda g: asked.append(g["id"]) or []):
            sheet = os.path.join(self.dir.name, "sheet.csv")
            out = find.run(BASE, "service", os.path.join(self.dir.name, "cache"), sheet, log=lambda *_: None)
        self.assertEqual(asked, ["gym-1150"])
        self.assertEqual([r["id"] for r in out], ["gym-1150"])
        self.assertEqual([r["id"] for r in find.read_sheet(sheet)], ["gym-1150"])
        self.assertEqual(fake.writes, [])
        self.assertGreater(len(fake.gets()), 1)  # paged


if __name__ == "__main__":
    unittest.main()
