"""Shared helpers for the gym directory scripts: the record shape, slug making, id minting,
validation, the canonical one-gym-per-line writer, and the escaping every script prints a
gym's name, city or a climber's note through (`safe`, `label`).

`gym-data/gyms.json` is the canonical list (docs/gym-directory.md). It follows the catalog's
rules (docs/catalog-data-pipeline.md): git is canonical, we own identity, nothing is deleted.
`id`, `slug`, `citySlug` and `countrySlug` are frozen once committed: a rename or a corrected
city changes the text on a page, never its address.
"""
import collections
import json
import os
import re
import unicodedata

REPO_ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
GYMS_PATH = os.path.join(REPO_ROOT, "gym-data", "gyms.json")

# The decimals a `lat` or `lng` may have: about a centimetre on the ground. The hosted database
# prints a number with 15 significant digits (its `extra_float_digits` is 0), so a longer one
# reads back changed and sync_gyms.py would list the gym as to update on every push.
COORD_DECIMALS = 7

# Key order of every record in gyms.json. `boards` is the list of every board the gym has,
# empty for a gym with none.
GYM_KEYS = ("id", "slug", "countrySlug", "citySlug", "name", "country", "city", "lat", "lng",
            "address", "website", "instagram", "led", "state", "boards")
# Key order of every entry of `boards`: one board at one angle. The same board type at two
# angles is two entries, which is how a wall that tilts is listed.
BOARD_ENTRY_KEYS = ("layoutId", "angle", "boardName", "holdSets", "state")

# A gym's state always agrees with its boards (`_state_errors`):
#   unconfirmed  no board
#   reported     at least one board, none confirmed
#   confirmed    at least one confirmed board (a reported one may stand next to it)
#   closed       no board
UNCONFIRMED = "unconfirmed"
REPORTED = "reported"
CONFIRMED = "confirmed"
CLOSED = "closed"
STATES = (UNCONFIRMED, REPORTED, CONFIRMED, CLOSED)
# The states in which a gym has a board. They are also the two statuses a board has:
# `reported` is one a climber sent in from the app, `confirmed` is one the owner checked.
BOARD_STATES = (REPORTED, CONFIRMED)

# The boards the app has, by layout id, as web/src/board/boards.ts has them: the name, the
# angles with a catalog, and the hold sets a climber can switch on and off, as (id, name) in
# id order. A set that owns no grid hold (Screw-on Feet) is not a choice in the app and is
# left out. web/src/gyms/gymData.test.ts compares this table with that registry through
# gym-data/boards.generated.json, so a slip here cannot ship.
Board = collections.namedtuple("Board", "layout_id name angles hold_sets")

BOARDS = {b.layout_id: b for b in (
    Board(2, "MoonBoard 2016", (40, 25),
          ((2, "Hold Set A"), (3, "Hold Set B"), (4, "Original School Holds"))),
    Board(4, "MoonBoard Masters 2017", (40, 25),
          ((11, "Hold Set A"), (12, "Hold Set B"), (13, "Hold Set C"), (14, "Original School Holds"),
           (16, "Wooden Holds"))),
    Board(5, "MoonBoard Masters 2019", (40, 25),
          ((17, "Hold Set A"), (18, "Hold Set B"), (19, "Original School Holds"), (21, "Wooden Holds"),
           (22, "Wooden Holds B"), (23, "Wooden Holds C"))),
    Board(3, "MoonBoard 2024", (40, 25),
          ((5, "Hold Set D"), (6, "Hold Set E"), (7, "Hold Set F"), (8, "Wooden Holds"),
           (9, "Wooden Holds B"), (10, "Wooden Holds C"))),
    Board(6, "Mini MoonBoard 2020", (40,),
          ((24, "Original School Holds"), (25, "Wooden Holds"), (26, "Wooden Holds B"),
           (27, "Wooden Holds C"))),
    Board(7, "Mini MoonBoard 2025", (40,),
          ((28, "Hold Set F"), (29, "Original School Holds"), (30, "Wooden Holds B"),
           (31, "Wooden Holds C"))),
)}

# What a failed place lookup leaves in `city` / `country`. Validation refuses it.
UNKNOWN_PLACE = "?"

_ID_RE = re.compile(r"^gym-(\d{4,})$")
_SLUG_RE = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")
# A gym's `instagram`: the bare account name in lower case, Instagram's own characters, at
# most 30 of them and no dot at either end. The site and the app build a link from it, so a
# fixed character set is what keeps a bad value from becoming another URL. Use `fullmatch`:
# with `match` and a `$`, a name with a newline after it would pass.
INSTAGRAM_RE = re.compile(r"[a-z0-9_]([a-z0-9._]{0,28}[a-z0-9_])?")

# Letters NFKD does not split into a base letter plus a mark.
_TRANSLITERATE = str.maketrans({
    "ß": "ss", "æ": "ae", "Æ": "ae", "ø": "o", "Ø": "o", "œ": "oe", "Œ": "oe", "đ": "d", "Đ": "d",
    "ð": "d", "Ð": "d", "þ": "th", "Þ": "th", "ł": "l", "Ł": "l", "ı": "i", "ħ": "h", "Ħ": "h",
})


def _is_int(value):
    return isinstance(value, int) and not isinstance(value, bool)


def is_int_list(value):
    """Whether `value` is a list of integers and nothing else (true and false are not)."""
    return isinstance(value, list) and all(_is_int(i) for i in value)


_ESCAPES = {"\\": "\\\\", "\n": "\\n", "\r": "\\r", "\t": "\\t"}


def safe(text):
    """`text` with nothing in it that can move the cursor, recolour the terminal or reorder
    what follows: control and format characters (escape, newline, zero-width, right-to-left
    override) and line separators print as backslash escapes, and a backslash is doubled so
    the result reads one way only. None is the empty text. Gym names come from a public list
    and climbers type notes; the owner reads both in a terminal."""
    out = []
    for ch in "" if text is None else str(text):
        if ch in _ESCAPES:
            out.append(_ESCAPES[ch])
        elif unicodedata.category(ch) in ("Cc", "Cf", "Cs", "Co", "Cn", "Zl", "Zp"):
            code = ord(ch)
            out.append(f"\\x{code:02x}" if code < 0x100 else f"\\u{code:04x}" if code < 0x10000 else f"\\U{code:08x}")
        else:
            out.append(ch)
    return "".join(out)


def label(gym):
    """A gym in a line of output, from a file record or a table row: `gym-0042 (Name)`."""
    return f"{safe(str(gym.get('id', '<no id>')))} ({safe(str(gym.get('name', '<no name>')))})"


def board_by_layout_id(layout_id):
    """The board with this layout id, or None when the app has no such board."""
    return BOARDS.get(layout_id) if _is_int(layout_id) else None


def board_name(layout_id):
    """The board's name as the app has it, or None when the app has no such board."""
    board = board_by_layout_id(layout_id)
    return board.name if board else None


def hold_set_ids(layout_id):
    """The ids of the board's hold sets, in order. Empty when the app has no such board."""
    board = board_by_layout_id(layout_id)
    return tuple(i for i, _ in board.hold_sets) if board else ()


def is_hold_set_list(value):
    """Whether `value` has the shape of a `holdSets` list: a list of distinct positive
    integers in rising order. Says nothing about which board they belong to."""
    return (is_int_list(value) and all(i > 0 for i in value)
            and all(a < b for a, b in zip(value, value[1:])))


def is_valid_setup(layout_id, angle, hold_sets=None):
    """Whether the app has this board at this angle and, when hold sets are given, whether
    they are a well-formed list of that board's own."""
    board = board_by_layout_id(layout_id)
    if board is None or not _is_int(angle) or angle not in board.angles:
        return False
    if hold_sets is None:
        return True
    return is_hold_set_list(hold_sets) and set(hold_sets) <= set(hold_set_ids(layout_id))


def known_hold_sets(layout_id, ids):
    """`ids` as a `holdSets` value for this board: sorted, without duplicates, and without
    any id the board does not have. None (not known) stays None, and so does a list in which
    no id is the board's: that says nothing about the board, which is not "no hold sets"."""
    if ids is None:
        return None
    own = sorted(set(ids) & set(hold_set_ids(layout_id)))
    return own if own or not ids else None


# The keys of one board in a `gyms` row's `boards`. The file's entry has the same four in camel
# case plus `boardName`, which the table does not store.
ROW_BOARD_KEYS = ("layout_id", "angle", "hold_sets", "state")


def is_row_board(entry):
    """Whether `entry` is a board a `gyms` row can hold and the scripts can work with: exactly
    the four keys, a board and angle the app has, one of the two statuses, and hold sets that
    are not known or a list of at most 12 whole numbers from 1 to 99 in rising order.

    That is the table's row check, not the registry's hold sets: the report function checks a
    climber's ids by range only, so a listed board can carry an id its board does not have.
    The scripts must still read such a board, or the owner could not take it off."""
    if not isinstance(entry, dict) or set(entry) != set(ROW_BOARD_KEYS):
        return False
    hold_sets = entry["hold_sets"]
    return (is_valid_setup(entry["layout_id"], entry["angle"]) and entry["state"] in BOARD_STATES
            and (hold_sets is None or (is_int_list(hold_sets) and len(hold_sets) <= 12
                                       and all(1 <= i <= 99 for i in hold_sets)
                                       and all(a < b for a, b in zip(hold_sets, hold_sets[1:])))))


def hold_set_names(layout_id, ids):
    """The names of the board's hold sets `ids`, in the same order; None for None. An id the
    board does not have is a KeyError: validate first, or pass the ids through
    `known_hold_sets`."""
    if ids is None:
        return None
    board = board_by_layout_id(layout_id)
    names = dict(board.hold_sets) if board else {}
    return [names[i] for i in ids]


def board_order(layout_id, angle):
    """The sort key of a board in a gym's list: layout id rising, then angle falling. The one
    order of the list, in the file and in the table, so two equal lists are the same text."""
    return (layout_id, -angle)


def board_entry(layout_id, angle, hold_sets, state):
    """One entry of a gym's `boards`, with the board's name looked up and the keys in order.
    A KeyError for a layout id the app does not have: check first."""
    return {"layoutId": layout_id, "angle": angle, "boardName": BOARDS[layout_id].name,
            "holdSets": hold_sets, "state": state}


def board_key(text):
    """A board as the owner may type it, in a sheet or on a command line: lower case, without
    the word MoonBoard. `MoonBoard 2024`, `2024` and `moonboard  2024` are one key."""
    return re.sub(r"\s+", " ", str(text).lower().replace("moonboard", "")).strip()


# What the owner may call a board -> its layout id.
LAYOUT_BY_BOARD_KEY = {board_key(b.name): b.layout_id for b in BOARDS.values()}


def parse_setup(board, angle):
    """A board and an angle as the owner typed them -> (layout id, angle, the board's name).
    A ValueError says what is wrong: nothing given, a board or an angle the app lacks."""
    if not board or not angle:
        raise ValueError("needs both a board and an angle")
    layout_id = LAYOUT_BY_BOARD_KEY.get(board_key(board))
    if layout_id is None:
        raise ValueError(f"unknown board {board!r} (use one of: {', '.join(k.title() for k in LAYOUT_BY_BOARD_KEY)})")
    digits = str(angle).replace("°", "").strip()
    if not (digits.isascii() and digits.isdigit()):
        raise ValueError(f"angle {angle!r} is not a number")
    found = BOARDS[layout_id]
    if int(digits) not in found.angles:
        raise ValueError(f"{found.name} has no {int(digits)}° catalog in the app "
                         f"(it has {', '.join(map(str, found.angles))})")
    return layout_id, int(digits), found.name


def boards_table():
    """The board table as plain records, for gym-data/boards.generated.json."""
    return [{"layoutId": b.layout_id, "name": b.name, "angles": list(b.angles),
             "holdSets": [{"id": i, "name": n} for i, n in b.hold_sets]} for b in BOARDS.values()]


def slugify(text):
    """An ASCII slug of `text`: accents dropped, lower case, runs of anything else become one
    hyphen. Empty when the text has no Latin letters or digits."""
    text = unicodedata.normalize("NFKD", (text or "").translate(_TRANSLITERATE))
    text = "".join(ch for ch in text if not unicodedata.combining(ch))
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")


def gym_slug(name, gym_id, taken):
    """The slug for a gym's own path segment. A name with no Latin letters falls back to the
    gym's id. `taken` holds the slugs already used in the same city: the first gym keeps the
    plain slug and later ones get -2, -3 and so on."""
    base = slugify(name) or gym_id
    slug, n = base, 1
    while slug in taken:
        n += 1
        slug = f"{base}-{n}"
    return slug


def format_id(n):
    return f"gym-{n:04d}"


def id_number(gym):
    """The number in a gym's id, for ordering: gym-10000 comes after gym-9999."""
    m = _ID_RE.match(str(gym.get("id", "")))
    return int(m.group(1)) if m else 0


def next_id(gyms):
    """The next unused id. Ids are never reused, so it is one past the highest ever minted,
    closed gyms included."""
    highest = 0
    for g in gyms:
        m = _ID_RE.match(str(g.get("id", "")))
        if m:
            highest = max(highest, int(m.group(1)))
    return format_id(highest + 1)


def address_path(gym):
    """The gym's page address on the content site, from its frozen slugs."""
    return f"/gyms/{gym.get('countrySlug')}/{gym.get('citySlug')}/{gym.get('slug')}"


def new_gym(gym_id, name, lat, lng, country, city):
    """An unconfirmed record without slugs; `assign_slugs` fills them in."""
    return {"id": gym_id, "slug": "", "countrySlug": "", "citySlug": "", "name": name,
            "country": country, "city": city, "lat": lat, "lng": lng, "address": None,
            "website": None, "instagram": None, "led": None, "state": UNCONFIRMED, "boards": []}


def assign_slugs(gyms):
    """Fill in the slugs of records that have none, in id order, leaving frozen ones alone.
    A city or country with no Latin letters gets an empty slug, which validation refuses."""
    taken = {}
    for g in gyms:
        if g.get("slug"):
            taken.setdefault((g["countrySlug"], g["citySlug"]), set()).add(g["slug"])
    for g in sorted(gyms, key=id_number):
        if g.get("slug"):
            continue
        g["countrySlug"] = slugify(g["country"])
        g["citySlug"] = slugify(g["city"])
        used = taken.setdefault((g["countrySlug"], g["citySlug"]), set())
        g["slug"] = gym_slug(g["name"], g["id"], used)
        used.add(g["slug"])
    return gyms


def _is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _entry_errors(entry):
    """What is wrong with one entry of `boards`, taken alone."""
    if not isinstance(entry, dict):
        return ["is not a record with the keys " + ", ".join(BOARD_ENTRY_KEYS)]
    missing = [k for k in BOARD_ENTRY_KEYS if k not in entry]
    extra = [k for k in entry if k not in BOARD_ENTRY_KEYS]
    if missing or extra:
        return [f"wrong keys (missing {missing}, unknown {extra})"]

    layout_id, angle, name, hold_sets, state = (entry[k] for k in BOARD_ENTRY_KEYS)
    errors = []
    if state not in BOARD_STATES:
        errors.append(f"state {state!r} is not one of {', '.join(BOARD_STATES)}")
    if not _is_int(layout_id):
        errors.append("no layoutId")
    if not _is_int(angle):
        errors.append("no angle")
    if not isinstance(name, str) or not name.strip():
        errors.append("no boardName")
    shaped = hold_sets is None or is_hold_set_list(hold_sets)
    if not shaped:
        errors.append("holdSets must be null or a sorted list of distinct positive integers")
    if not _is_int(layout_id):
        return errors

    board = board_by_layout_id(layout_id)
    if board is None:
        return errors + [f"layoutId {layout_id} is not a board the app has "
                         f"(it has {', '.join(map(str, sorted(BOARDS)))})"]
    if _is_int(angle) and angle not in board.angles:
        errors.append(f"{board.name} has no {angle}° catalog in the app (it has {', '.join(map(str, board.angles))})")
    if isinstance(name, str) and name.strip() and name != board.name:
        errors.append(f"boardName {name!r} is not {board.name!r}, the name of layoutId {layout_id}")
    if shaped and hold_sets:
        own = hold_set_ids(layout_id)
        errors += [f"hold set {i} is not one of {board.name}'s ({', '.join(map(str, own))})"
                   for i in hold_sets if i not in own]
    return errors


def _state_errors(state, boards):
    """Where a gym's state and its boards disagree. `boards` is a list of well-formed entries."""
    confirmed = sum(1 for b in boards if b["state"] == CONFIRMED)
    if state in (UNCONFIRMED, CLOSED):
        return [f"{state} gym still has a board (boards must be empty)"] if boards else []
    if not boards:
        return [f"{state} gym with no board"]
    if state == REPORTED and confirmed:
        return ["reported gym with a confirmed board (a gym with a confirmed board is confirmed)"]
    if state == CONFIRMED and not confirmed:
        return ["confirmed gym with no confirmed board (a gym with only reported boards is reported)"]
    return []


def boards_errors(state, boards):
    """What is wrong with a gym's `state` and `boards` together, as sentences: each entry on
    its own, then the list (one order, no board and angle twice), then whether the state
    agrees with it. Empty means valid. These are the rules the `gyms` table checks on every
    row (docs/gym-directory.md, "A gym's boards"), plus the board's name and the rule that
    hold sets are the board's own."""
    if state not in STATES:
        return [f"state {state!r} is not one of {', '.join(STATES)}"]
    if not isinstance(boards, list):
        return ["boards must be a list (empty for a gym with no board)"]
    errors = [f"board {n}: {e}" for n, entry in enumerate(boards, 1) for e in _entry_errors(entry)]
    if errors:
        return errors

    def words(b):
        return f"{b['boardName']} at {b['angle']}°"

    for before, after in zip(boards, boards[1:]):
        a, b = (board_order(x["layoutId"], x["angle"]) for x in (before, after))
        if a == b:
            errors.append(f"{words(after)} is listed twice")
        elif a > b:
            errors.append(f"boards out of order: {words(after)} must come before {words(before)} "
                          "(layout id rising, then angle falling)")
    return errors + _state_errors(state, boards)


def validate(gyms):
    """Every problem in the list as a sentence naming the gym. Empty means valid."""
    errors = []
    seen_ids, seen_paths = set(), {}
    for g in gyms:
        who = label(g)
        missing = [k for k in GYM_KEYS if k not in g]
        extra = [k for k in g if k not in GYM_KEYS]
        if missing or extra:
            errors.append(f"{who}: wrong keys (missing {missing}, unknown {extra})")
            continue

        if not _ID_RE.match(str(g["id"])):
            errors.append(f"{who}: id is not of the form gym-0001")
        if g["id"] in seen_ids:
            errors.append(f"{who}: duplicate id")
        seen_ids.add(g["id"])

        for key in ("slug", "countrySlug", "citySlug"):
            value = g[key]
            if not isinstance(value, str) or not _SLUG_RE.match(value):
                errors.append(f"{who}: {key} {value!r} is empty or not a plain ASCII slug")
        path = address_path(g)
        if path in seen_paths:
            errors.append(f"{who}: duplicate address path {path} (also {seen_paths[path]})")
        seen_paths.setdefault(path, g["id"])

        if not isinstance(g["name"], str) or not g["name"].strip():
            errors.append(f"{who}: empty name")
        for key in ("country", "city"):
            value = g[key]
            if not isinstance(value, str) or not value.strip() or value == UNKNOWN_PLACE:
                errors.append(f"{who}: unknown {key}")

        lat, lng = g["lat"], g["lng"]
        if not (_is_number(lat) and _is_number(lng) and -90 <= lat <= 90 and -180 <= lng <= 180):
            errors.append(f"{who}: coordinates out of range ({lat}, {lng})")
        elif lat == 0 and lng == 0:
            errors.append(f"{who}: coordinates are 0, 0 (no real position)")
        elif round(lat, COORD_DECIMALS) != lat or round(lng, COORD_DECIMALS) != lng:
            errors.append(f"{who}: a coordinate has more than {COORD_DECIMALS} decimals ({lat}, {lng})")

        for key in ("address", "website"):
            value = g[key]
            if value is not None and (not isinstance(value, str) or not value.strip()):
                errors.append(f"{who}: {key} must be null or text")
        if isinstance(g["website"], str) and not re.match(r"^https?://\S+$", g["website"]):
            errors.append(f"{who}: website must start with http:// or https://")
        instagram = g["instagram"]
        if instagram is not None and not (isinstance(instagram, str) and INSTAGRAM_RE.fullmatch(instagram)):
            errors.append(f"{who}: instagram must be null or the account's name in lower case, "
                          "without @ and not a link")

        # Whether the board has LED lights, as the public list had it: true, false, or null
        # when nothing says. Not checked by us, and shown as such.
        if g["led"] is not None and not isinstance(g["led"], bool):
            errors.append(f"{who}: led must be true, false or null")

        errors += [f"{who}: {e}" for e in boards_errors(g["state"], g["boards"])]
    return errors


class InvalidGyms(ValueError):
    def __init__(self, errors):
        super().__init__("gym list is not valid:\n  " + "\n  ".join(errors))
        self.errors = errors


def render_gyms(gyms):
    """The canonical text of the list: sorted by id, keys in GYM_KEYS order and each board's in
    BOARD_ENTRY_KEYS order, one gym per line. The boards stay in the order given: validation
    refuses a list that is not in its one order, so nothing here needs to sort it.
    Raises InvalidGyms instead of rendering a list that does not validate."""
    errors = validate(gyms)
    if errors:
        raise InvalidGyms(errors)
    ordered = sorted(({**{k: g[k] for k in GYM_KEYS},
                       "boards": [{k: b[k] for k in BOARD_ENTRY_KEYS} for b in g["boards"]]}
                      for g in gyms), key=id_number)
    return render_lines(ordered)


def render_lines(records):
    """A JSON array with one record per line. Byte-identical for equal input."""
    lines = ["["]
    for i, record in enumerate(records):
        lines.append(json.dumps(record, ensure_ascii=False) + ("," if i < len(records) - 1 else ""))
    lines.append("]")
    return "\n".join(lines) + "\n"


def write_text_atomic(path, text):
    """Write via a sibling temp file and rename, so an interrupted write never leaves a
    truncated file behind."""
    tmp = f"{path}.tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(text)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def write_gyms(path, gyms):
    """Validate, then write the list in canonical form. Nothing is written when it is invalid."""
    text = render_gyms(gyms)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    write_text_atomic(path, text)


def load_gyms(path=GYMS_PATH):
    with open(path, encoding="utf-8") as f:
        return json.load(f)
