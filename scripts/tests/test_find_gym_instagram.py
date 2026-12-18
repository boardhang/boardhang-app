"""Tests for scripts/find_gym_instagram.py: which Instagram profiles a page links, whether a
handle resembles the gym's name, the rule for a yes, and taking a reviewed sheet. No network:
pages are given as text, and where the cache is used the page fetch is replaced.

    python3 -m unittest discover -s scripts/tests -p 'test_*.py'
"""
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import find_gym_addresses as addresses  # noqa: E402
import find_gym_instagram as find  # noqa: E402
import gym_lib as lib  # noqa: E402
from catalog_fakes import GYMS_COLUMNS, ClampingServer  # noqa: E402


def gym(name="Blocschmiede", website="https://www.blocschmiede.example/", gym_id="gym-0001",
        city="Karlsruhe", country="Germany", instagram=None):
    g = lib.new_gym(gym_id, name, 49.0, 8.4, country, city)
    g.update(website=website, instagram=instagram)
    return g


def link(handle_url, text="Instagram"):
    return f'<a href="{handle_url}">{text}</a>'


HOME = "https://www.blocschmiede.example/"
FOOTER = "<footer>" + link("https://www.instagram.com/blocschmiede/") + "</footer>"


class Profiles(unittest.TestCase):
    def test_a_profile_link_gives_its_handle(self):
        self.assertEqual(find.profiles(FOOTER), ["blocschmiede"])

    def test_one_profile_written_many_ways_is_one_handle(self):
        markup = (link("https://Instagram.com/BlocSchmiede/") + link("https://www.instagram.com/blocschmiede?hl=en")
                  + "Follow us: instagram.com/blocschmiede. "
                  + '<script>var s = {"ig":"https:\\/\\/www.instagram.com\\/blocschmiede\\/"};</script>')
        self.assertEqual(find.profiles(markup), ["blocschmiede"])

    def test_posts_reels_share_links_and_the_embed_script_are_no_profile(self):
        markup = (link("https://www.instagram.com/p/C0abc123/") + link("https://www.instagram.com/reel/C0xyz/")
                  + link("https://www.instagram.com/explore/tags/bouldering/")
                  + link("https://www.instagram.com/?url=https%3A%2F%2Fblocschmiede.example")
                  + link("https://www.instagram.com/sharer.php?u=x") + link("https://instagram.com/_u/blocschmiede")
                  + '<script async src="//www.instagram.com/embed.js"></script>')
        self.assertEqual(find.profiles(markup), [])

    def test_an_image_on_instagrams_servers_is_no_profile(self):
        markup = ('<img src="https://scontent.cdninstagram.com/vp/abc/photo.jpg">'
                  '<img src="https://cdninstagram.com/somebody/x.jpg">'
                  '<script async src="https://www.instagram.com/embed.js"></script>' + FOOTER)
        self.assertEqual(find.profiles(markup), ["blocschmiede"])

    def test_another_host_that_ends_in_instagram_is_no_profile(self):
        markup = link("https://notinstagram.com/blocschmiede") + link("https://m.instagram.com/blocschmiede")
        self.assertEqual(find.profiles(markup), [])

    def test_two_profiles_in_the_order_they_appear(self):
        markup = link("https://www.instagram.com/9degreessydney/") + link("https://www.instagram.com/9degreesbrisbane/")
        self.assertEqual(find.profiles(markup), ["9degreessydney", "9degreesbrisbane"])

    def test_a_name_too_long_for_instagram_is_no_profile(self):
        self.assertEqual(find.profiles(link("https://www.instagram.com/" + "a" * 31)), [])

    def test_a_full_stop_after_the_link_is_not_part_of_the_handle(self):
        self.assertEqual(find.profiles("Follow us at instagram.com/blocschmiede."), ["blocschmiede"])

    def test_a_name_that_starts_with_a_dot_is_no_profile(self):
        self.assertEqual(find.profiles(link("https://www.instagram.com/.blocschmiede")), [])


class Resembles(unittest.TestCase):
    def test_a_handle_written_like_the_name(self):
        self.assertTrue(find.resembles("blocschmiede", "Blocschmiede"))
        self.assertTrue(find.resembles("boulderwelt_frankfurt", "Boulderwelt Frankfurt"))
        self.assertTrue(find.resembles("crimpers.gym", "Crimper's Climbing Gym"))

    def test_a_shared_generic_word_is_no_resemblance(self):
        self.assertFalse(find.resembles("moonclimbing", "Granite Climbing"))
        self.assertFalse(find.resembles("boulderbar", "Boulder Box"))

    def test_another_account_is_no_resemblance(self):
        self.assertFalse(find.resembles("studio_pixel", "Blocschmiede"))
        self.assertFalse(find.resembles("cornellstudents", "Lindseth Climbing Center"))

    def test_nothing_left_of_a_name_resembles_nothing(self):
        self.assertFalse(find.resembles("climbinggym", "Climbing Gym"))
        self.assertFalse(find.resembles("", "Blocschmiede"))


class OwnSite(unittest.TestCase):
    def test_social_networks_and_link_hubs_are_not_the_gyms_own_site(self):
        for url in ("https://www.facebook.com/blocschmiede", "https://m.facebook.com/blocschmiede",
                    "https://instagram.com/blocschmiede", "https://linktr.ee/blocschmiede",
                    "https://linkin.bio/blocschmiede", "https://beacons.ai/blocschmiede",
                    "https://taplink.cc/blocschmiede"):
            self.assertTrue(find.is_social(url), url)
        self.assertFalse(find.is_social("https://www.blocschmiede.example/"))
        self.assertFalse(find.is_social("https://notfacebook.com/"))

    def test_www_and_the_bare_host_are_one_site(self):
        self.assertTrue(find.same_host("https://www.blocschmiede.example/", "https://blocschmiede.example/de/"))
        self.assertTrue(find.same_host("http://blocschmiede.example", "https://www.blocschmiede.example/x"))
        self.assertFalse(find.same_host("https://blocschmiede.example/", "https://other.example/"))
        self.assertFalse(find.same_host("https://blocschmiede.example/", "https://shop.blocschmiede.example/"))


class Judge(unittest.TestCase):
    def judge(self, g, pages, final=None):
        return find.judge(g, g["website"] if final is None else final, pages)

    def test_ae1_one_profile_on_the_listed_page_that_resembles_the_name_is_a_yes(self):
        row = self.judge(gym(), [(HOME, link("https://www.instagram.com/BlocSchmiede/"))])
        self.assertEqual(row["import"], "yes")
        self.assertEqual(row["handle"], "blocschmiede")
        self.assertIn(HOME, row["found"])
        self.assertEqual((row["id"], row["name"], row["city"], row["website"]),
                         ("gym-0001", "Blocschmiede", "Karlsruhe", HOME))

    def test_ae2_two_profiles_are_no_yes_and_both_are_listed(self):
        g = gym("9 Degrees Sydney", "https://9degrees.example/sydney/", city="Sydney")
        page = link("https://www.instagram.com/9degreessydney/") + link("https://www.instagram.com/9degreesbrisbane/")
        row = self.judge(g, [("https://9degrees.example/sydney/", page)])
        self.assertEqual(row["import"], "")
        self.assertEqual(row["handle"], "")
        self.assertIn("9degreessydney", row["found"])
        self.assertIn("9degreesbrisbane", row["found"])
        self.assertIn("2 profiles", row["note"])

    def test_a_second_profile_on_a_contact_page_is_no_yes(self):
        pages = [(HOME, FOOTER), (HOME + "kontakt", link("https://www.instagram.com/blocschmiede_kids/"))]
        row = self.judge(gym(), pages)
        self.assertEqual(row["import"], "")
        self.assertIn("blocschmiede_kids", row["found"])

    def test_ae4_a_facebook_page_is_not_the_gyms_own_site(self):
        row = self.judge(gym(website="https://www.facebook.com/blocschmiede"), [])
        self.assertEqual(row["import"], "")
        self.assertIn("website is not the gym's own site", row["note"])

    def test_an_instagram_page_as_website_shows_its_handle_but_gets_no_yes(self):
        row = self.judge(gym(website="https://www.instagram.com/blocschmiede/"), [])
        self.assertEqual(row["import"], "")
        self.assertEqual(row["handle"], "blocschmiede")
        self.assertIn("website is not the gym's own site", row["note"])

    def test_ae5_the_web_designers_account_does_not_resemble_the_name(self):
        row = self.judge(gym(), [(HOME, "<footer>Site by " + link("https://instagram.com/studio_pixel") + "</footer>")])
        self.assertEqual(row["import"], "")
        self.assertEqual(row["handle"], "studio_pixel")
        self.assertIn("handle does not resemble the name", row["note"])

    def test_ae6_a_post_a_share_button_or_the_embed_script_is_no_profile(self):
        page = (link("https://www.instagram.com/p/C0abc123/") + link("https://www.instagram.com/?url=x")
                + '<script src="https://www.instagram.com/embed.js"></script>')
        row = self.judge(gym(), [(HOME, page)])
        self.assertEqual(row["import"], "")
        self.assertEqual(row["found"], "")
        self.assertIn("no Instagram profile linked", row["note"])

    def test_ae7_a_shared_climbing_is_no_resemblance(self):
        g = gym("Granite Climbing", "https://granite.example/")
        row = self.judge(g, [("https://granite.example/", link("https://www.instagram.com/moonclimbing/"))])
        self.assertEqual(row["import"], "")
        self.assertIn("handle does not resemble the name", row["note"])

    def test_ae8_a_website_that_redirects_to_another_site_is_no_yes(self):
        row = self.judge(gym(), [("https://blocschmiede-neu.example/", FOOTER)], final="https://blocschmiede-neu.example/")
        self.assertEqual(row["import"], "")
        self.assertEqual(row["handle"], "blocschmiede")
        self.assertIn("website redirects to another site", row["note"])
        self.assertIn("blocschmiede-neu.example", row["note"])

    def test_a_redirect_between_www_and_the_bare_host_is_the_same_site(self):
        row = self.judge(gym(), [("https://blocschmiede.example/de/", FOOTER)], final="https://blocschmiede.example/de/")
        self.assertEqual(row["import"], "yes")

    def test_ae9_a_profile_only_on_another_page_is_no_yes_and_the_row_names_it(self):
        g = gym("Movement Harlem", "https://movement.example/harlem/", city="New York")
        pages = [("https://movement.example/harlem/", "<p>Harlem: come climb</p>"),
                 ("https://movement.example/locations/lic/", link("https://www.instagram.com/movementharlem/"))]
        row = self.judge(g, pages)
        self.assertEqual(row["import"], "")
        self.assertEqual(row["handle"], "movementharlem")
        self.assertIn("https://movement.example/locations/lic/", row["found"])
        self.assertIn("found on another page", row["note"])

    def test_ae10_a_board_inside_a_host_institution_gets_no_yes_through_the_domain(self):
        url = "https://scl.cornell.edu/rec/lindseth"
        g = gym("Lindseth Climbing Center", url, city="Ithaca", country="United States")
        row = self.judge(g, [(url, link("https://www.instagram.com/cornellstudents/"))])
        self.assertEqual(row["import"], "")
        self.assertIn("handle does not resemble the name", row["note"])

    def test_the_domain_stands_in_for_the_name_when_it_resembles_the_name(self):
        # "kw_radolfzell" shares no four letters with "Kletterwerk", but does with the domain,
        # and the domain does with the name.
        url = "https://www.kletterwerk-radolfzell.example/"
        g = gym("Kletterwerk Moonboard", url, city="Radolfzell")
        self.assertFalse(find.resembles("kw_radolfzell", g["name"]))
        row = self.judge(g, [(url, link("https://www.instagram.com/kw_radolfzell/"))])
        self.assertEqual(row["import"], "yes")
        self.assertIn("resembles the domain", row["note"])

    def test_a_domain_unlike_the_name_cannot_stand_in(self):
        url = "https://www.radolfzell-sport.example/"
        g = gym("Kletterwerk Moonboard", url, city="Radolfzell")
        row = self.judge(g, [(url, link("https://www.instagram.com/kw_radolfzell/"))])
        self.assertEqual(row["import"], "")
        self.assertFalse(find.domain_resembles_name("https://scl.cornell.edu/rec/lindseth", "Lindseth Climbing Center"))
        self.assertTrue(find.domain_resembles_name(url.replace("radolfzell-sport", "kletterwerk-radolfzell"),
                                                   "Kletterwerk Moonboard"))
        self.assertTrue(find.domain_resembles_name("https://kletterwerk.co.uk/", "Kletterwerk"))

    def test_the_site_did_not_answer(self):
        row = self.judge(gym(), [], final="")
        self.assertEqual(row["import"], "")
        self.assertIn("site did not answer", row["note"])


class GymsToCheck(unittest.TestCase):
    def test_ae3_only_gyms_with_a_website_and_no_handle(self):
        gyms = [gym(gym_id="gym-0001"), gym(gym_id="gym-0002", website=None),
                gym(gym_id="gym-0003", instagram="blocschmiede")]
        self.assertEqual([g["id"] for g in find.gyms_to_check(gyms)], ["gym-0001"])

    def test_a_closed_gym_is_not_looked_at(self):
        """Neither the app nor the site shows a closed gym, so its handle would be shown nowhere."""
        gyms = [gym(gym_id="gym-0001"), dict(gym(gym_id="gym-0002"), state=lib.CLOSED)]
        self.assertEqual([g["id"] for g in find.gyms_to_check(gyms)], ["gym-0001"])


class FakeCache:
    def __init__(self, pages):
        self.pages = pages
        self.asked = []

    def page(self, url):
        self.asked.append(url)
        return self.pages.get(url, ("", ""))


class ReadSite(unittest.TestCase):
    def test_the_listed_page_and_its_contact_pages(self):
        home = '<a href="/kontakt">Kontakt</a>' + FOOTER
        cache = FakeCache({HOME: (HOME, home), HOME + "kontakt": (HOME + "kontakt", "<p>Hi</p>")})
        final, pages = find.read_site(HOME, cache)
        self.assertEqual(final, HOME)
        self.assertEqual([u for u, _ in pages], [HOME, HOME + "kontakt"])

    def test_a_site_that_does_not_answer_gives_no_pages(self):
        self.assertEqual(find.read_site(HOME, FakeCache({})), ("", []))


class CacheReadsFailedPagesAgain(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def test_a_page_cached_empty_is_fetched_again_and_a_good_one_is_not(self):
        answers = [("", ""), (HOME, FOOTER)]
        with mock.patch.object(addresses, "fetch_page", side_effect=lambda url: answers.pop(0)) as fetch:
            self.assertEqual(find.Cache(self.dir.name).page(HOME), ("", ""))
            self.assertEqual(find.Cache(self.dir.name).page(HOME), (HOME, FOOTER))
            self.assertEqual(find.Cache(self.dir.name).page(HOME), (HOME, FOOTER))
        self.assertEqual(fetch.call_count, 2)

    def test_an_empty_page_is_fetched_again_once_per_run(self):
        with mock.patch.object(addresses, "fetch_page", return_value=("", "")) as fetch:
            cache = find.Cache(self.dir.name)
            cache.page(HOME)
            cache.page(HOME)
        self.assertEqual(fetch.call_count, 1)


BASE = "https://x.supabase.co"
STAMP = "2026-12-01T10:00:00.123456+00:00"


def row(n, name=None, website=None, instagram=None, **over):
    """A `gyms` row as the service-role key reads it."""
    return {"id": lib.format_id(n), "slug": f"gym-{n}", "country_slug": "germany", "city_slug": "karlsruhe",
            "name": name or f"Gym {n}", "country": "Germany", "city": "Karlsruhe", "lat": 49.0, "lng": 8.4,
            "address": None, "website": website, "instagram": instagram, "led": None,
            "state": lib.UNCONFIRMED, "boards": [], "updated_at": STAMP, **over}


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
        patcher = mock.patch.object(addresses.rest, "urlopen", answer)
        patcher.start()
        self.addCleanup(patcher.stop)
        return fake


class Run(TableCase):
    def test_find_writes_one_row_per_gym_with_a_website_and_writes_nothing_to_the_table(self):
        fake = self.serve(server([row(1, "Blocschmiede", HOME), row(2, "Granite Climbing", "https://granite.example/"),
                                  row(3, "No Site")]))
        site = {HOME: (HOME, FOOTER),
                "https://granite.example/": ("https://granite.example/", link("https://instagram.com/moonclimbing"))}
        sheet = os.path.join(self.dir.name, "sheet.csv")
        with mock.patch.object(addresses, "fetch_page", side_effect=lambda url: site.get(url, ("", ""))):
            find.run(BASE, "service", os.path.join(self.dir.name, "cache"), sheet, log=lambda *_: None)
        rows = addresses.read_sheet(sheet)
        self.assertEqual([(r["id"], r["import"], r["handle"]) for r in rows],
                         [("gym-0001", "yes", "blocschmiede"), ("gym-0002", "", "moonclimbing")])
        self.assertEqual(fake.writes, [])

    def test_find_reads_past_the_1000_row_clamp(self):
        rows = [row(n) for n in range(1, 1201)]
        rows[1149] = row(1150, "Blocschmiede", HOME)  # the one gym with a website, past the first answer
        fake = self.serve(server(rows))
        sheet = os.path.join(self.dir.name, "sheet.csv")
        with mock.patch.object(addresses, "fetch_page", side_effect=lambda url: (HOME, FOOTER)):
            out = find.run(BASE, "service", os.path.join(self.dir.name, "cache"), sheet, log=lambda *_: None)
        self.assertEqual([(r["id"], r["handle"]) for r in out], [("gym-1150", "blocschmiede")])
        self.assertGreater(len(fake.gets()), 1)  # paged

    def test_the_address_runs_cache_is_refused_before_the_table_is_read(self):
        fake = self.serve(server([row(1)]))
        open(os.path.join(self.dir.name, "photon.json"), "w").close()
        with self.assertRaises(SystemExit) as stop:
            find.run(BASE, "service", self.dir.name, os.path.join(self.dir.name, "s.csv"), log=lambda *_: None)
        self.assertIn("folder of its own", str(stop.exception))
        self.assertEqual(fake.requests, [])


class Take(TableCase):
    def setUp(self):
        super().setUp()
        self.server = self.serve(server([row(1, "Blocschmiede", HOME),
                                         row(2, "Granite Climbing", "https://granite.example/",
                                             instagram="granite_climbing")]))

    def sheet(self, *rows):
        """A sheet as `find` writes it, from (id, yes or "", handle) rows."""
        path = os.path.join(self.dir.name, "sheet.csv")
        find.write_sheet(path, [{**{key: "" for key, _ in find.SHEET_COLUMNS}, "id": gid, "import": mark,
                                 "handle": handle, "name": gid, "city": "x", "country": "Germany"}
                                for gid, mark, handle in rows])
        return path

    def quiet(self, sheet, apply=False):
        return find.take(sheet, BASE, "service", apply=apply, log=lambda *_: None)

    def handle(self, n):
        return self.server.row(lib.format_id(n), "gyms")["instagram"]

    def test_a_dry_run_writes_nothing(self):
        self.assertEqual(self.quiet(self.sheet(("gym-0001", "yes", "blocschmiede"))),
                         {"gym-0001": {"instagram": "blocschmiede"}})
        self.assertTrue(self.server.gets())
        self.assertEqual(self.server.writes, [])

    def test_apply_writes_the_yes_rows_with_the_updated_at_read_and_only_those(self):
        sheet = self.sheet(("gym-0001", "yes", "blocschmiede"), ("gym-0002", "", "somebody_else"))
        self.quiet(sheet, apply=True)
        ((method, url, body),) = self.server.writes
        self.assertEqual((method, body), ("PATCH", {"instagram": "blocschmiede"}))
        self.assertIn("id=eq.gym-0001", url)
        self.assertIn("updated_at=eq." + addresses.rest.quote(STAMP, safe=""), url)
        self.assertEqual(self.handle(1), "blocschmiede")
        self.assertEqual(self.handle(2), "granite_climbing")

    def test_the_same_handle_again_changes_nothing(self):
        self.assertEqual(self.quiet(self.sheet(("gym-0002", "yes", "granite_climbing")), apply=True), {})
        self.assertEqual(self.server.writes, [])

    def test_a_handle_set_by_hand_is_never_overwritten(self):
        sheet = self.sheet(("gym-0001", "yes", "blocschmiede"), ("gym-0002", "yes", "moonclimbing"))
        with self.assertRaises(SystemExit) as stop:
            self.quiet(sheet, apply=True)
        self.assertIn("already has another handle", str(stop.exception))
        self.assertEqual(self.server.writes, [])

    def test_a_gym_that_changed_underneath_is_named_and_the_load_stops(self):
        self.serve(self.server, before_patch=lambda: self.server.change_row("gym-0001", "gyms", instagram="bloc_ka"))
        with self.assertRaises(SystemExit) as stop:
            self.quiet(self.sheet(("gym-0001", "yes", "blocschmiede")), apply=True)
        self.assertIn("gym-0001", str(stop.exception))
        self.assertIn("changed while this ran", str(stop.exception))
        self.assertEqual(self.handle(1), "bloc_ka")

    def test_a_gym_that_changed_but_already_holds_the_handle_counts_as_written(self):
        self.serve(self.server, before_patch=lambda: self.server.change_row("gym-0001", "gyms", name="Bloc",
                                                                            instagram="blocschmiede"))
        self.assertEqual(self.quiet(self.sheet(("gym-0001", "yes", "blocschmiede")), apply=True),
                         {"gym-0001": {"instagram": "blocschmiede"}})
        self.assertEqual(self.handle(1), "blocschmiede")

    def test_take_reads_past_the_1000_row_clamp(self):
        fake = self.serve(server([row(n) for n in range(1, 1201)]))
        self.assertEqual(self.quiet(self.sheet(("gym-1150", "yes", "gym_1150")), apply=True),
                         {"gym-1150": {"instagram": "gym_1150"}})
        self.assertEqual(fake.row("gym-1150", "gyms")["instagram"], "gym_1150")

    def test_bad_rows_stop_the_whole_load(self):
        for sheet_row, why in ((("gym-9999", "yes", "blocschmiede"), "no such gym"),
                               (("gym-0001", "yes", ""), "no handle"),
                               (("gym-0001", "yes", "@blocschmiede"), "not a plain handle"),
                               (("gym-0001", "yes", "BlocSchmiede"), "not a plain handle"),
                               (("gym-0001", "yes", "bloc.schmiede."), "not a plain handle"),
                               (("gym-0001", "yes", "https://instagram.com/blocschmiede"), "not a plain handle")):
            with self.assertRaises(SystemExit) as stop:
                self.quiet(self.sheet(sheet_row), apply=True)
            self.assertIn(why, str(stop.exception))
        with self.assertRaises(SystemExit) as stop:
            self.quiet(self.sheet(("gym-0001", "yes", "blocschmiede"), ("gym-0001", "yes", "blocschmiede")), apply=True)
        self.assertIn("two rows", str(stop.exception))
        self.assertEqual(self.server.writes, [])

    def test_r8_the_address_sheet_is_not_taken_as_it_is(self):
        path = os.path.join(self.dir.name, "address-review.csv")
        addresses.write_sheet(path, [{**{key: "" for key, _ in addresses.SHEET_COLUMNS}, "id": "gym-0001",
                                      "import": "yes", "instagram": "blocschmiede", "name": "x", "city": "x",
                                      "country": "Germany", "confidence": addresses.VERIFIED}])
        with self.assertRaises(SystemExit) as stop:
            self.quiet(path, apply=True)
        self.assertIn("no handle", str(stop.exception))
        self.assertEqual(self.server.writes, [])


if __name__ == "__main__":
    unittest.main()
