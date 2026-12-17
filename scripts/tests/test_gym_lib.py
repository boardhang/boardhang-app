"""Unit tests for scripts/gym_lib.py and the one-off scripts/import_gyms.py (no network).

Run:  python3 scripts/tests/test_gym_lib.py
"""
import importlib.util
import json
import os
import pathlib
import re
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


def board(layout_id=7, angle=40, hold_sets=None, state=lib.CONFIRMED, **over):
    """One entry of a gym's `boards`. `over` replaces a key as it stands, to build a bad one."""
    return {**lib.board_entry(layout_id, angle, hold_sets, state), **over}


def confirmed(n=1, boards=None, **entry):
    """A confirmed gym with one board (a Mini 2025 at 40° unless `entry` says otherwise), or
    with the `boards` given."""
    return gym(n, state=lib.CONFIRMED, boards=[board(**entry)] if boards is None else boards)


def reported(n=1, boards=None, **entry):
    return gym(n, state=lib.REPORTED,
               boards=[board(**{"state": lib.REPORTED, **entry})] if boards is None else boards)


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

    def test_a_board_needs_its_layout_angle_and_name(self):
        self.assertRejects([confirmed(1, layoutId=None)], "gym-0001 (Gym 1): board 1: no layoutId")
        self.assertRejects([confirmed(1, angle=None)], "board 1: no angle")
        self.assertRejects([confirmed(1, boardName="")], "board 1: no boardName")
        self.assertRejects([reported(1, layoutId="7")], "board 1: no layoutId")
        self.assertRejects([reported(1, angle=40.0)], "board 1: no angle")
        self.assertRejects([reported(1, boardName=None)], "board 1: no boardName")

    def test_reported_gym_is_valid_with_a_board(self):
        self.assertEqual(lib.validate([reported(1), reported(2, hold_sets=[28, 30])]), [])

    def test_hold_sets_are_null_or_a_sorted_list_of_distinct_positive_integers(self):
        for good in (None, [], [28], [28, 29, 30, 31]):
            self.assertEqual(lib.validate([confirmed(1, hold_sets=good)]), [], good)
        for bad in ([29, 28], [28, 28], [0, 28], [-1], [28.0], ["28"], [True], (28, 29), "28", 28, {}):
            self.assertRejects([confirmed(1, holdSets=bad)], "holdSets must be null or a sorted list")

    def test_hold_sets_must_belong_to_their_board(self):
        self.assertRejects([confirmed(1, hold_sets=[5, 28])], "hold set 5 is not one of Mini MoonBoard 2025's")
        # Screw-on Feet own no grid hold, so the app never offers them as a choice.
        self.assertRejects([confirmed(1, layout_id=5, hold_sets=[20])],
                           "hold set 20 is not one of MoonBoard Masters 2019's")
        # Each board of a gym is checked against its own sets, not the gym's first board's.
        two = [board(4, 25, [11, 12]), board(5, 40, [11])]
        self.assertRejects([confirmed(1, boards=two)], "board 2: hold set 11 is not one of MoonBoard Masters 2019's")

    def test_board_and_angle_must_be_a_pair_the_app_has(self):
        self.assertRejects([confirmed(1, layout_id=6, angle=25)], "Mini MoonBoard 2020 has no 25° catalog")
        self.assertRejects([reported(1, layout_id=3, angle=30)], "MoonBoard 2024 has no 30° catalog")
        self.assertRejects([confirmed(1, layoutId=1, boardName="MoonBoard 2010")],
                           "layoutId 1 is not a board the app has")
        self.assertEqual(lib.validate([confirmed(1, layout_id=3, angle=25)]), [])

    def test_board_name_must_be_the_table_s_name_for_the_layout(self):
        self.assertRejects([confirmed(1, boardName="MoonBoard 2024")],
                           "boardName 'MoonBoard 2024' is not 'Mini MoonBoard 2025'")

    def test_a_board_s_status_is_reported_or_confirmed(self):
        for bad in (lib.UNCONFIRMED, lib.CLOSED, "Confirmed", None, 1):
            self.assertRejects([confirmed(1, state=bad)], f"board 1: state {bad!r} is not one of reported, confirmed")

    def test_an_entry_has_exactly_its_five_keys(self):
        extra = board(note="by the door")
        self.assertRejects([confirmed(1, boards=[extra])], "board 1: wrong keys (missing [], unknown ['note'])")
        for key in lib.BOARD_ENTRY_KEYS:
            short = {k: v for k, v in board().items() if k != key}
            self.assertRejects([confirmed(1, boards=[short])], f"board 1: wrong keys (missing [{key!r}], unknown [])")
        for junk in (None, 7, "MoonBoard 2016", [7, 40]):
            self.assertRejects([confirmed(1, boards=[junk])], "board 1: is not a record with the keys")

    # ── the list ──

    def test_a_gym_with_two_boards_in_order_is_valid(self):
        gyms = [confirmed(1, boards=[board(4, 25, [11, 12], lib.REPORTED), board(5, 40)]),
                confirmed(2, boards=[board(2, 40), board(2, 25)]),            # one wall that tilts
                reported(3, boards=[board(3, 40, state=lib.REPORTED), board(6, 40, state=lib.REPORTED)]),
                confirmed(4, boards=[board(n, a) for n in (2, 3, 4, 5) for a in (40, 25)] + [board(6), board(7)])]
        self.assertEqual(lib.validate(gyms), [])

    def test_the_same_board_and_angle_twice_is_refused(self):
        self.assertRejects([confirmed(1, boards=[board(5, 40), board(5, 40)])],
                           "MoonBoard Masters 2019 at 40° is listed twice")
        # also when the two differ in hold sets or status
        self.assertRejects([confirmed(1, boards=[board(5, 40), board(5, 40, [17], lib.REPORTED)])],
                           "MoonBoard Masters 2019 at 40° is listed twice")

    def test_boards_are_in_one_order_layout_id_rising_then_angle_falling(self):
        self.assertRejects([confirmed(1, boards=[board(5, 40), board(4, 25)])],
                           "boards out of order: MoonBoard Masters 2017 at 25° must come before "
                           "MoonBoard Masters 2019 at 40°")
        self.assertRejects([confirmed(1, boards=[board(2, 25), board(2, 40)])],
                           "boards out of order: MoonBoard 2016 at 40° must come before MoonBoard 2016 at 25°")
        self.assertRejects([confirmed(1, boards=[board(2, 40), board(4, 40), board(3, 40)])], "boards out of order")

    def test_boards_is_a_list_never_null_or_missing(self):
        for bad in (None, {}, "[]", 0):
            self.assertRejects([gym(1, boards=bad)], "boards must be a list")
        g = gym(1)
        del g["boards"]
        self.assertRejects([g], "wrong keys (missing ['boards'], unknown [])")

    # ── the state and the list ──

    def test_the_state_agrees_with_the_boards(self):
        r, c = board(state=lib.REPORTED), board(2, 40)
        self.assertEqual(lib.validate([gym(1), gym(2, state=lib.CLOSED), reported(3), confirmed(4),
                                       confirmed(5, boards=[c, r])]), [])
        for state, boards, said in (
                (lib.UNCONFIRMED, [r], "unconfirmed gym still has a board"),
                (lib.UNCONFIRMED, [c], "unconfirmed gym still has a board"),
                (lib.CLOSED, [c], "closed gym still has a board"),
                (lib.CLOSED, [r], "closed gym still has a board"),
                (lib.REPORTED, [], "reported gym with no board"),
                (lib.REPORTED, [c], "reported gym with a confirmed board"),
                (lib.REPORTED, [c, r], "reported gym with a confirmed board"),
                (lib.CONFIRMED, [], "confirmed gym with no board"),
                (lib.CONFIRMED, [r], "confirmed gym with no confirmed board")):
            with self.subTest(state=state, boards=boards):
                self.assertRejects([gym(1, state=state, boards=boards)], said)

    def test_the_old_one_board_fields_are_unknown_keys(self):
        g = gym(1)
        g.update(layoutId=None, angle=None, boardName=None, holdSets=None)
        self.assertRejects([g], "unknown ['layoutId', 'angle', 'boardName', 'holdSets']")

    def test_the_order_key_and_the_entry_maker(self):
        pairs = [(5, 25), (2, 25), (5, 40), (2, 40), (3, 40)]
        self.assertEqual(sorted(pairs, key=lambda p: lib.board_order(*p)),
                         [(2, 40), (2, 25), (3, 40), (5, 40), (5, 25)])
        self.assertEqual(list(lib.board_entry(4, 25, [11], lib.REPORTED)), list(lib.BOARD_ENTRY_KEYS))
        self.assertEqual(lib.board_entry(4, 25, None, lib.CONFIRMED)["boardName"], "MoonBoard Masters 2017")

    def test_coordinates_out_of_range(self):
        self.assertRejects([gym(1, lat=91)], "coordinates out of range")
        self.assertRejects([gym(1, lng=-181)], "coordinates out of range")

    def test_a_coordinate_has_at_most_seven_decimals(self):
        # The hosted database prints a number with 15 significant digits, so a longer one
        # reads back changed and every push would list the gym as to update.
        self.assertRejects([gym(1, lat=52.73845739999999)], "more than 7 decimals")
        self.assertRejects([gym(1, lng=-47.87392579999999)], "more than 7 decimals")
        self.assertEqual(lib.validate([gym(1, lat=52.7384574, lng=-47.8739258)]), [])
        self.assertEqual(lib.validate([gym(1, lat=53, lng=-1.5)]), [])
        self.assertRejects([gym(1, lat=0, lng=0)], "0, 0")

    def test_empty_or_non_ascii_slug(self):
        self.assertRejects([gym(1, slug="", countrySlug="sweden", citySlug="stockholm")], "slug ''")
        self.assertRejects([gym(1, slug="klätter", countrySlug="sweden", citySlug="stockholm")], "slug 'klätter'")
        self.assertRejects([gym(1, slug="gym", countrySlug="sweden", citySlug="Stockholm")], "citySlug")

    def test_unknown_state_and_unknown_place(self):
        self.assertRejects([gym(1, state="open")], "state 'open'")
        self.assertRejects([gym(1, city=lib.UNKNOWN_PLACE)], "unknown city")

    def test_led_is_true_false_or_null(self):
        self.assertEqual(lib.validate([gym(1, led=True), gym(2, led=False), gym(3, led=None)]), [])
        self.assertRejects([gym(1, led="yes")], "led must be true, false or null")

    def test_wrong_keys(self):
        g = gym(1)
        g["phone"] = "1"
        self.assertRejects([g], "unknown ['phone']")

    def test_website_must_be_a_web_address(self):
        self.assertRejects([gym(1, website="example.com")], "website must start with")
        self.assertEqual(lib.validate([gym(1, website="https://example.com/")]), [])

    def test_a_new_gym_has_no_instagram_and_the_key_follows_website(self):
        self.assertIsNone(gym(1)["instagram"])
        self.assertEqual(lib.GYM_KEYS[lib.GYM_KEYS.index("website") + 1], "instagram")

    def test_instagram_is_null_or_a_bare_account_name(self):
        for good in (None, "blocschmiede", "_bloc.schmiede_", "b", "7", "_", "a" * 30):
            self.assertEqual(lib.validate([gym(1, instagram=good)]), [], good)

    def test_instagram_is_not_a_link_a_display_name_or_anything_else(self):
        # "blocschmiede\n" is the one a `$` at the end of the pattern would let through.
        for bad in ("@blocschmiede", "https://instagram.com/blocschmiede", "instagram.com/blocschmiede",
                    "Bloc Schmiede", "", " ", "BlocSchmiede", ".", "..", "name.", ".name", "blocschmiede\n",
                    "\nblocschmiede", " blocschmiede", "bloc-schmiede", "blöcschmiede", "a" * 31, 7, 0, True,
                    False, ["blocschmiede"]):
            with self.subTest(instagram=bad):
                self.assertEqual(lib.validate([gym(1, instagram=bad)]),
                                 ["gym-0001 (Gym 1): instagram must be null or the account's name in lower case, "
                                  "without @ and not a link"])

    def test_a_gym_without_the_instagram_key_has_wrong_keys(self):
        g = gym(1)
        del g["instagram"]
        self.assertRejects([g], "gym-0001 (Gym 1): wrong keys (missing ['instagram'], unknown [])")

    def test_the_instagram_pattern_is_one_other_scripts_can_use(self):
        self.assertTrue(lib.INSTAGRAM_RE.fullmatch("bloc.schmiede"))
        self.assertIsNone(lib.INSTAGRAM_RE.fullmatch("bloc.schmiede\n"))
        self.assertIsNone(lib.INSTAGRAM_RE.fullmatch("Bloc.Schmiede"))


class BoardTableTests(unittest.TestCase):
    def test_the_six_boards_and_their_angles(self):
        self.assertEqual(sorted(lib.BOARDS), [2, 3, 4, 5, 6, 7])
        for layout_id, board in lib.BOARDS.items():
            self.assertEqual(board.layout_id, layout_id)
            self.assertEqual(board.angles, (40,) if layout_id in (6, 7) else (40, 25), board.name)
            ids = [i for i, _ in board.hold_sets]
            self.assertEqual(ids, sorted(set(ids)), board.name)
            self.assertTrue(all(1 <= i <= 99 for i in ids) and len(ids) <= 12, board.name)

    def test_lookups_by_layout_id(self):
        self.assertEqual(lib.board_by_layout_id(7).name, "Mini MoonBoard 2025")
        self.assertIsNone(lib.board_by_layout_id(1))
        self.assertIsNone(lib.board_by_layout_id(None))
        self.assertEqual(lib.board_name(4), "MoonBoard Masters 2017")
        self.assertIsNone(lib.board_name(99))
        self.assertEqual(lib.hold_set_ids(2), (2, 3, 4))
        self.assertEqual(lib.hold_set_ids(99), ())

    def test_is_valid_setup(self):
        self.assertTrue(lib.is_valid_setup(3, 25))
        self.assertTrue(lib.is_valid_setup(6, 40, None))
        self.assertTrue(lib.is_valid_setup(7, 40, [28, 31]))
        self.assertFalse(lib.is_valid_setup(6, 25))
        self.assertFalse(lib.is_valid_setup(1, 40))
        self.assertFalse(lib.is_valid_setup(True, 40))
        self.assertFalse(lib.is_valid_setup(7, "40"))
        self.assertFalse(lib.is_valid_setup(7, 40, [31, 28]))
        self.assertFalse(lib.is_valid_setup(7, 40, [5]))

    def test_hold_set_names_keep_the_order_of_the_ids(self):
        self.assertEqual(lib.hold_set_names(7, [28, 30]), ["Hold Set F", "Wooden Holds B"])
        self.assertEqual(lib.hold_set_names(7, []), [])
        self.assertIsNone(lib.hold_set_names(7, None))
        with self.assertRaises(KeyError):
            lib.hold_set_names(7, [5])

    def test_known_hold_sets_drops_ids_the_board_lacks(self):
        self.assertEqual(lib.known_hold_sets(7, [31, 5, 28, 28]), [28, 31])
        self.assertIsNone(lib.known_hold_sets(7, None))
        self.assertEqual(lib.known_hold_sets(7, []), [])
        # none of the ids is the board's: nothing is known, which is not "no hold sets"
        self.assertIsNone(lib.known_hold_sets(7, [5]))
        self.assertIsNone(lib.known_hold_sets(99, [28]))

    def test_a_row_board_is_what_the_table_can_hold(self):
        """`is_row_board` follows the table's row check, not the registry's hold sets: a
        climber's report is checked by range only."""
        def entry(**over):
            return {"layout_id": 7, "angle": 40, "hold_sets": None, "state": "reported", **over}

        for good in (entry(), entry(hold_sets=[28, 31]), entry(hold_sets=[]), entry(hold_sets=[5]),
                     entry(hold_sets=[1, 99]), entry(hold_sets=list(range(1, 13))), entry(state="confirmed")):
            self.assertTrue(lib.is_row_board(good), good)
        for bad in (entry(hold_sets=[31, 28]), entry(hold_sets=[28, 28]), entry(hold_sets=[100]),
                    entry(hold_sets=[0]), entry(hold_sets=list(range(1, 14))),
                    entry(hold_sets=[-1]), entry(hold_sets="28"), entry(hold_sets=[True]), entry(layout_id=99),
                    entry(angle=25), entry(state="unconfirmed"), {"layout_id": 7, "angle": 40}, "oops", None,
                    {**entry(), "extra": 1}):
            self.assertFalse(lib.is_row_board(bad), bad)


_SQL_FUNCTION_RE = re.compile(
    r"create\s+or\s+replace\s+function\s+public\.gym_setup_is_valid\s*\(.*?\$\$(.*?)\$\$", re.I | re.S)
_SQL_CASE_RE = re.compile(r"\bcase\b(.*?)\belse\b", re.I | re.S)
_SQL_LIST = r"(?:in\s*\(([^)]*)\)|=\s*(\d+))"
_SQL_WHEN_RE = re.compile(rf"\bwhen\s+p_layout_id\s+{_SQL_LIST}\s+then\s+p_angle\s+{_SQL_LIST}", re.I)


def sql_setup_pairs(sql):
    """The (layout id, angle) pairs `public.gym_setup_is_valid` accepts, read from the text of a
    migration. A ValueError says what could not be read, so a reformatted function is noticed
    instead of passing unread."""
    function = _SQL_FUNCTION_RE.search(sql)
    if not function:
        raise ValueError("no `create or replace function public.gym_setup_is_valid(...) ... $$ ... $$` found")
    body = re.sub(r"--[^\n]*", "", function.group(1))
    case = _SQL_CASE_RE.search(body)
    if not case:
        raise ValueError("gym_setup_is_valid has no `case ... else` to read the boards from")
    whens = _SQL_WHEN_RE.findall(case.group(1))
    branches = len(re.findall(r"\bwhen\b", case.group(1), re.I))
    if not whens or len(whens) != branches:
        raise ValueError(f"read {len(whens)} of the {branches} `when` branches of gym_setup_is_valid: each must "
                         f"read `when p_layout_id in (..) then p_angle in (..)` (or `= n`)")
    pairs = set()
    for layouts, layout, angles, angle in whens:
        try:
            layout_ids = [int(x) for x in (layouts.split(",") if layouts else [layout])]
            angle_list = [int(x) for x in (angles.split(",") if angles else [angle])]
        except ValueError:
            raise ValueError(f"a `when` branch of gym_setup_is_valid lists something that is not a number: "
                             f"{layouts or layout!r} / {angles or angle!r}") from None
        pairs |= {(i, a) for i in layout_ids for a in angle_list}
    return pairs


class MigrationBoardTests(unittest.TestCase):
    """The database's own list of boards and angles (`gym_setup_is_valid`, hard-coded in SQL)
    against `BOARDS`, which a web test ties to the app's registry."""
    MIGRATIONS = _SCRIPTS.parent / "supabase" / "migrations"

    def current_definition(self):
        """(file name, text) of the newest migration that defines the function."""
        defining = [(p.name, p.read_text(encoding="utf-8")) for p in sorted(self.MIGRATIONS.glob("*.sql"))]
        defining = [(name, sql) for name, sql in defining if _SQL_FUNCTION_RE.search(sql)]
        self.assertTrue(defining, f"no migration in {self.MIGRATIONS} defines public.gym_setup_is_valid")
        return defining[-1]

    def test_the_sql_accepts_exactly_the_boards_and_angles_of_the_board_table(self):
        name, sql = self.current_definition()
        try:
            in_sql = sql_setup_pairs(sql)
        except ValueError as err:
            self.fail(f"{name}: cannot read the boards and angles out of gym_setup_is_valid ({err}). "
                      f"Update the parser in this test to the function's new form.")
        in_table = {(b.layout_id, angle) for b in lib.BOARDS.values() for angle in b.angles}
        self.assertEqual(
            in_sql, in_table,
            f"{name}: gym_setup_is_valid and gym_lib.BOARDS disagree on (layout id, angle). "
            f"Only in the SQL: {sorted(in_sql - in_table)}; only in BOARDS: {sorted(in_table - in_sql)}. "
            f"A new migration must replace the function when the app gains a board or an angle.")

    def test_the_reader_reads_both_forms_of_a_branch(self):
        sql = ("create or replace function public.gym_setup_is_valid(a int) returns boolean as $$\n"
               "  select case WHEN p_layout_id IN (2,3) THEN p_angle in ( 40 , 25 ) -- when in doubt\n"
               "              when p_layout_id = 7 then p_angle = 40\n"
               "              else false end $$;")
        self.assertEqual(sql_setup_pairs(sql), {(2, 40), (2, 25), (3, 40), (3, 25), (7, 40)})

    def test_the_reader_refuses_what_it_cannot_read(self):
        head = "create or replace function public.gym_setup_is_valid(a int) returns boolean as $$ "
        for sql, said in (
                ("create function public.something_else() as $$ select 1 $$;", "no `create or replace function"),
                (head + "select p_layout_id = any (array[2, 3]) $$;", "no `case ... else`"),
                (head + "select case when p_layout_id in (2) then p_angle in (40) "
                        "when p_layout_id between 6 and 7 then p_angle = 40 else false end $$;", "1 of the 2"),
                (head + "select case when p_layout_id in (2, x) then p_angle = 40 else false end $$;",
                 "not a number")):
            with self.assertRaises(ValueError, msg=sql) as caught:
                sql_setup_pairs(sql)
            self.assertIn(said, str(caught.exception))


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

    def test_the_writer_keeps_the_key_order_of_the_gym_and_of_each_board(self):
        # keys given out of order, as a script that built the record by hand might
        b1 = dict(reversed(list(board(4, 25, [11, 12], lib.REPORTED).items())))
        b2 = dict(reversed(list(board(5, 40).items())))
        g = dict(reversed(list(confirmed(1, boards=[b1, b2]).items())))
        (written,) = json.loads(lib.render_gyms([g]))
        self.assertEqual(list(written), list(lib.GYM_KEYS))
        self.assertEqual([list(b) for b in written["boards"]], [list(lib.BOARD_ENTRY_KEYS)] * 2)
        self.assertEqual([(b["layoutId"], b["angle"]) for b in written["boards"]], [(4, 25), (5, 40)])

    def test_the_writer_does_not_reorder_boards_it_refuses_them(self):
        with self.assertRaises(lib.InvalidGyms) as ctx:
            lib.render_gyms([confirmed(1, boards=[board(5, 40), board(4, 25)])])
        self.assertIn("boards out of order", str(ctx.exception))


    def test_ids_past_9999_sort_by_number(self):
        gyms = [gym(10000), gym(9999), gym(2)]
        ids = [g["id"] for g in json.loads(lib.render_gyms(gyms))]
        self.assertEqual(ids, ["gym-0002", "gym-9999", "gym-10000"])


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

        out = os.path.join(d, "gym-data", "gyms.json")
        gyms = imp.run(source, out, os.path.join(d, "cache.json"), corrections_path, delay=0,
                       report_path=os.path.join(d, "report.tsv"), fetch=fetch,
                       sleep=lambda s: None, log=lambda *a: None)
        return out, gyms

    def test_refuses_to_run_when_the_list_exists(self):
        with tempfile.TemporaryDirectory() as d:
            os.makedirs(os.path.join(d, "gym-data"))
            out = os.path.join(d, "gym-data", "gyms.json")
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
            written = lib.load_gyms(out)
        self.assertEqual(len(written), 1)
        self.assertEqual(written[0], {
            "id": "gym-0001", "slug": "klattercentret-telefonplan", "countrySlug": "sweden",
            "citySlug": "stockholm", "name": "Klättercentret Telefonplan", "country": "Sweden",
            "city": "Stockholm", "lat": 59.3, "lng": 18.0, "address": None, "website": None,
            "instagram": None, "led": True, "state": "unconfirmed", "boards": [],
        })

    def test_failed_lookup_marks_the_city_unknown_and_stops_the_write(self):
        entries = [entry("Good", 59.3, 18.0), entry("Lost Gym", 10.0, 10.0), entry("Empty", 20.0, 20.0)]
        answers = {(59.3, 18.0): photon(), (10.0, 10.0): OSError("timed out"), (20.0, 20.0): {"features": []}}
        with tempfile.TemporaryDirectory() as d:
            with self.assertRaises(SystemExit) as ctx:
                self.run_import(d, entries, answers)
            self.assertFalse(os.path.exists(os.path.join(d, "gym-data", "gyms.json")))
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

    def test_corrections_replace_looked_up_names_before_slugs_are_made(self):
        entries = [entry("Climb Lab", 55.75, 37.61), entry("Kletterhalle", 48.1, 11.5)]
        answers = {(55.75, 37.61): photon("Москва", "Россия"), (48.1, 11.5): photon("Sendling", "Germany")}
        corrections = {"55.75,37.61": {"city": "Moscow", "country": "Russia"}, "48.1,11.5": {"city": "Munich"}}
        with tempfile.TemporaryDirectory() as d:
            _, gyms = self.run_import(d, entries, answers, corrections)
        self.assertEqual([(g["countrySlug"], g["citySlug"]) for g in gyms],
                         [("russia", "moscow"), ("germany", "munich")])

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
