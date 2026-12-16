"""Shared helpers for the gym directory scripts: the record shape, slug making, id minting,
validation and the canonical one-gym-per-line writer.

`gym-data/gyms.json` is the canonical list (docs/gym-directory.md). It follows the catalog's
rules (docs/catalog-data-pipeline.md): git is canonical, we own identity, nothing is deleted.
`id`, `slug`, `citySlug` and `countrySlug` are frozen once committed: a rename or a corrected
city changes the text on a page, never its address.
"""
import json
import os
import re
import unicodedata

REPO_ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
GYMS_PATH = os.path.join(REPO_ROOT, "gym-data", "gyms.json")

# Key order of every record in gyms.json.
GYM_KEYS = ("id", "slug", "countrySlug", "citySlug", "name", "country", "city", "lat", "lng",
            "address", "website", "led", "state", "layoutId", "angle", "boardName")

UNCONFIRMED = "unconfirmed"
CONFIRMED = "confirmed"
CLOSED = "closed"
STATES = (UNCONFIRMED, CONFIRMED, CLOSED)

# What a failed place lookup leaves in `city` / `country`. Validation refuses it.
UNKNOWN_PLACE = "?"

_ID_RE = re.compile(r"^gym-(\d{4,})$")
_SLUG_RE = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")

# Letters NFKD does not split into a base letter plus a mark.
_TRANSLITERATE = str.maketrans({
    "ß": "ss", "æ": "ae", "Æ": "ae", "ø": "o", "Ø": "o", "œ": "oe", "Œ": "oe", "đ": "d", "Đ": "d",
    "ð": "d", "Ð": "d", "þ": "th", "Þ": "th", "ł": "l", "Ł": "l", "ı": "i", "ħ": "h", "Ħ": "h",
})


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
            "website": None, "led": None, "state": UNCONFIRMED, "layoutId": None, "angle": None,
            "boardName": None}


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


def _label(gym):
    return f"{gym.get('id', '<no id>')} ({gym.get('name', '<no name>')})"


def _is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def validate(gyms):
    """Every problem in the list as a sentence naming the gym. Empty means valid."""
    errors = []
    seen_ids, seen_paths = set(), {}
    for g in gyms:
        who = _label(g)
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

        for key in ("address", "website"):
            value = g[key]
            if value is not None and (not isinstance(value, str) or not value.strip()):
                errors.append(f"{who}: {key} must be null or text")
        if isinstance(g["website"], str) and not re.match(r"^https?://\S+$", g["website"]):
            errors.append(f"{who}: website must start with http:// or https://")

        # Whether the board has LED lights, as the public list had it: true, false, or null
        # when nothing says. Not checked by us, and shown as such.
        if g["led"] is not None and not isinstance(g["led"], bool):
            errors.append(f"{who}: led must be true, false or null")

        board = (g["layoutId"], g["angle"], g["boardName"])
        if g["state"] not in STATES:
            errors.append(f"{who}: state {g['state']!r} is not one of {', '.join(STATES)}")
        elif g["state"] == CONFIRMED:
            if not isinstance(g["layoutId"], int) or isinstance(g["layoutId"], bool):
                errors.append(f"{who}: confirmed gym with no layoutId")
            if not isinstance(g["angle"], int) or isinstance(g["angle"], bool):
                errors.append(f"{who}: confirmed gym with no angle")
            if not isinstance(g["boardName"], str) or not g["boardName"].strip():
                errors.append(f"{who}: confirmed gym with no boardName")
        elif any(v is not None for v in board):
            errors.append(f"{who}: {g['state']} gym still has a board (layoutId, angle and "
                          "boardName must be null)")
    return errors


class InvalidGyms(ValueError):
    def __init__(self, errors):
        super().__init__("gym list is not valid:\n  " + "\n  ".join(errors))
        self.errors = errors


def render_gyms(gyms):
    """The canonical text of the list: sorted by id, keys in GYM_KEYS order, one gym per line.
    Raises InvalidGyms instead of rendering a list that does not validate."""
    errors = validate(gyms)
    if errors:
        raise InvalidGyms(errors)
    ordered = sorted(({k: g[k] for k in GYM_KEYS} for g in gyms), key=id_number)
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
