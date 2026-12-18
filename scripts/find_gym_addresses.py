#!/usr/bin/env python3
"""
Find street addresses for the gyms in the Supabase `gyms` table and write a review sheet.

    python3 scripts/find_gym_addresses.py find --cache DIR --sheet SHEET.csv
    python3 scripts/find_gym_addresses.py take SHEET.csv            # show what would change
    python3 scripts/find_gym_addresses.py take SHEET.csv --apply    # write the gyms table

`find` reads the table and writes nothing to it: its result is the sheet, for the owner to go
through. Every network answer is kept in --cache, so a second run costs nothing and a
stopped run carries on where it was.

`take` reads the sheet back and, for every row with a yes in IMPORT?, puts the row's address
and website on a gym that has none. A gym that already has another address stops the load:
nothing here overwrites what was written by hand. Each gym is written only if it is still as
it was read (its `updated_at`), so an edit made while this runs is not overwritten: when a
gym changed and does not already hold the sheet's value, the load stops there and names it.
Run it again: gyms already written are skipped. The site picks the change up at its next
daily refresh (docs/gym-directory.md).

Both need SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY, the dry run too: closed gyms are
invisible to any other key, and a write needs it.

HOW AN ADDRESS IS FOUND
-----------------------
For every gym that is not closed and has no address:

1. The gym is looked for by name in OpenStreetMap with Photon (https://photon.komoot.io),
   within 15 km of its pin: many pins on the public list sit on the city centre and not on
   the gym. Each find's own tags are then read from OpenStreetMap itself. Only a place whose
   name matches the gym's is kept.
2. The address is read from that place's own `addr:*` tags. When it has none, the tagged
   addresses within 60 m of it are taken as candidates instead.
3. The gym's own website (the place's `website` tag) is fetched, with up to four of its
   contact pages, and searched for the candidate's street with its house number next to it.

WHAT "VERIFIED" MEANS
---------------------
A row is marked `verified`, and gets a yes in IMPORT?, only when three sources agree:

    the public list     says a gym of this name is at this pin
    OpenStreetMap       has a sports place of this name within 300 m of the pin, with this address
    the gym's own site  shows this street and house number

`verified, pin far` is the same with the pin further away than 300 m: the address is the
named gym's beyond doubt, and it is the only place of that name within 15 km, but the pin
does not agree. It gets no yes: the owner decides, and the pin wants correcting too.

Anything less is written to the sheet with what is missing and no yes. The address of the
nearest building is never proposed on its own: it is often the neighbour's.

Addresses and websites read here are (c) OpenStreetMap contributors under the ODbL, as the
`city` and `country` fields already are (gym-data/README.md).
"""
import argparse
import csv
import difflib
import hashlib
import html
import json
import math
import os
import re
import subprocess
import sys
import threading
import time
import unicodedata
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlencode, urljoin, urlsplit
from urllib.request import Request, urlopen

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import catalog_lib as rest  # noqa: E402
import gym_cli as cli  # noqa: E402
import gym_lib as lib  # noqa: E402

PHOTON_URL = "https://photon.komoot.io/api/"
PHOTON_REVERSE_URL = "https://photon.komoot.io/reverse"
OSM_API_URL = "https://api.openstreetmap.org/api/0.6"
HEADERS = {"User-Agent": "gym-list-import/1.0"}
BROWSER_AGENT = "Mozilla/5.0 (compatible; gym-list-check/1.0)"

PIN_RADIUS_M = 300      # a place this close to the pin is where the gym is said to be
SEARCH_RADIUS_M = 15000 # how far from the pin a place of the gym's name is looked for
SAME_PLACE_M = 150      # two finds this close together are one place
NEARBY_RADIUS_M = 60    # how far from the place a tagged address may be and still be a candidate
OSM_API_BATCH = 80
MAX_CONTACT_PAGES = 4

VERIFIED = "verified"
VERIFIED_PIN_FAR = "verified, pin far"
OSM_ONLY = "osm only"
AMBIGUOUS = "ambiguous"
NO_ADDRESS = "no address in osm"
NOT_FOUND = "not found in osm"


# ───────────────────────────── text ─────────────────────────────

_LETTERS = str.maketrans({"ß": "ss", "ø": "o", "æ": "ae", "œ": "oe", "đ": "d", "ł": "l", "ı": "i"})


def fold(text):
    """Lower case, accents off, everything that is not a letter or digit to one space."""
    text = unicodedata.normalize("NFKD", str(text or "").lower().translate(_LETTERS))
    text = "".join(c for c in text if not unicodedata.combining(c))
    return re.sub(r"[\W_]+", " ", text).strip()


# Words that say what a place is and not which one it is.
GENERIC_NAME_WORDS = frozenset("""
the a an and und et y de la le el les los las du des di da of at
climbing climb gym gyms boulder boulders bouldering boulderhalle boulderhal kletterhalle
kletterzentrum klatterhall klatterhallen klatterklubb klatring klatrehal klatreklub
escalada escalade escalar rocodromo arrampicata salle sala centre center centro centrum
club klub klubb verein wall walls hall halle indoor rock rocks
moonboard moon board mini masters led
""".split())


def name_words(name, city=""):
    """The words of a name that tell this gym from another: not the generic ones, not the
    city's, not a board's year."""
    drop = GENERIC_NAME_WORDS | set(fold(city).split())
    return {w for w in fold(name).split()
            if w not in drop and not re.fullmatch(r"(19|20)\d\d", w) and len(w) >= 2}


def name_match(gym_name, city, other_name):
    """How the two names agree: "exact", "words", "close" or None.

    exact   the same once folded, with or without the generic words and the city
    words   one name's telling words are all in the other's, and they are not flimsy
    close   nearly the same spelling (CityRock! and CityROCK)
    """
    a, b = fold(gym_name), fold(other_name)
    if not a or not b:
        return None
    if a.replace(" ", "") == b.replace(" ", ""):
        return "exact"
    wa, wb = name_words(gym_name, city), name_words(other_name, city)
    if wa and wb and (wa <= wb or wb <= wa):
        small = wa if len(wa) <= len(wb) else wb
        if len(small) >= 2 or max(len(w) for w in small) >= 4:
            return "exact" if wa == wb else "words"
    ca, cb = a.replace(" ", ""), b.replace(" ", "")
    if min(len(ca), len(cb)) >= 6 and difflib.SequenceMatcher(None, ca, cb).ratio() >= 0.88:
        return "close"
    return None


# Words of a street name that a website may shorten, move or leave out.
STREET_TYPE_WORDS = frozenset("""
strasse str street st road rd avenue ave av avda avenida boulevard blvd bd drive dr lane ln
court ct place pl way highway hwy parkway pkwy square sq terrace close
north south east west n s e w ne nw se sw northeast northwest southeast southwest
calle c carrer cl paseo plaza camino carretera ctra poligono
rue chemin ch route rte allee impasse quai cours
via viale piazza corso strada
rua travessa estrada
weg platz gasse ring allee
de del la las los el du des le l d da do dos das di della
suite ste unit
""".split())

_STREET_SUFFIX = re.compile(r"(strasse|str|straat)$")


def street_words(tokens):
    """Tokens with the street-type words taken out and a glued-on "strasse" cut off, so that
    Hauptstraße, Hauptstr. and Haupt Strasse all read as "haupt"."""
    out = []
    for t in tokens:
        if t in STREET_TYPE_WORDS:
            continue
        cut = _STREET_SUFFIX.sub("", t)
        out.append(cut if len(cut) >= 3 else t)
    return out


def page_tokens(markup):
    """The words of a page, tags out, entities and JSON escapes read, folded like a street."""
    text = re.sub(r"\\u([0-9a-fA-F]{4})", lambda m: chr(int(m.group(1), 16)), markup or "")
    text = html.unescape(re.sub(r"<[^>]*>", " ", text))
    return street_words(fold(text).split())


def number_forms(housenumber):
    """The ways a house number may stand on a page, most exact first: "26E" is 26e, then 26;
    "172/6" and "10-12" are their first number."""
    folded = fold(housenumber).split()
    if not folded:
        return []
    forms = ["".join(folded)] if len(folded) > 1 else []
    forms.append(folded[0])
    digits = re.match(r"\d+", folded[0])
    if digits and digits.group(0) not in forms:
        forms.append(digits.group(0))
    return forms


def page_shows(tokens, street, housenumber, postcode=None):
    """Whether a page's tokens show this street with this house number beside it.

    The street's own words must stand together and the number within three words of them,
    before or after. A street whose only word is short ("32nd", "Elm") also needs the
    postcode somewhere on the page. Returns the words around the find, or None.
    """
    core = street_words(fold(street).split())
    numbers = number_forms(housenumber)
    if not core or not numbers or all(w.isdigit() for w in core):
        return None
    if sum(len(w) for w in core) < 4:
        return None
    if len(core) == 1 and len(core[0]) < 5:
        code = fold(postcode).replace(" ", "")
        if not code or code not in "".join(tokens):
            return None
    n = len(core)
    for i in range(len(tokens) - n + 1):
        if tokens[i:i + n] != core:
            continue
        around = tokens[max(0, i - 3):i] + tokens[i + n:i + n + 3]
        glued = {a + b for a, b in zip(around, around[1:])}
        if any(f in around or f in glued for f in numbers):
            return " ".join(tokens[max(0, i - 4):i + n + 5])
    return None


# ───────────────────────────── addresses ─────────────────────────────

# Countries that write the house number before the street.
_NUMBER_FIRST = frozenset("""
united states|canada|united kingdom|ireland|australia|new zealand|france|luxembourg|
south africa|singapore|malaysia|india|hong kong|philippines
""".replace("\n", "").split("|"))
# Countries that write "City, STATE postcode".
_STATE_LINE = frozenset(("united states", "canada", "australia"))
# Countries that write "City postcode".
_CITY_FIRST = frozenset(("united kingdom", "ireland", "new zealand", "singapore", "south africa"))
# Countries whose addresses this does not try to lay out.
_NOT_LAID_OUT = frozenset(("japan", "taiwan", "china", "south korea", "hong kong", "thailand"))


# How a country spaces its postcode, for a tag that was written without the space.
_POSTCODE_SHAPES = {
    "netherlands": (r"(\d{4})\s*([A-Za-z]{2})", "{0} {1}"),
    "sweden": (r"(\d{3})\s*(\d{2})", "{0} {1}"),
    "czechia": (r"(\d{3})\s*(\d{2})", "{0} {1}"),
    "slovakia": (r"(\d{3})\s*(\d{2})", "{0} {1}"),
    "canada": (r"([A-Za-z]\d[A-Za-z])\s*(\d[A-Za-z]\d)", "{0} {1}"),
    "poland": (r"(\d{2})-?(\d{3})", "{0}-{1}"),
}


def tidy_postcode(code, country):
    """The postcode spaced as its country writes it: 1014AK is 1014 AK, 41703 is 417 03.
    Anything of another shape is left as it is."""
    code = str(code or "").strip()
    shape = _POSTCODE_SHAPES.get(country.strip().lower())
    m = re.fullmatch(shape[0], code) if shape else None
    return shape[1].format(*(part.upper() for part in m.groups())) if m else code


def format_address(tags, country, city):
    """One line from a place's addr:* tags, laid out the way the country writes it. None when
    there is no street with a house number, or the country is one this does not lay out."""
    street = (tags.get("addr:street") or tags.get("addr:place") or "").strip()
    number = (tags.get("addr:housenumber") or "").strip()
    where = country.strip().lower()
    if not street or not number or where in _NOT_LAID_OUT:
        return None
    first = f"{number} {street}" if where in _NUMBER_FIRST else f"{street} {number}"
    town = (tags.get("addr:city") or city or "").strip()
    code = tidy_postcode(tags.get("addr:postcode"), country)
    state = (tags.get("addr:state") or tags.get("addr:province") or "").strip()
    if where in _STATE_LINE:
        second = ", ".join(x for x in (town, " ".join(x for x in (state, code) if x)) if x)
    elif where in _CITY_FIRST:
        second = " ".join(x for x in (town, code) if x)
    else:
        second = " ".join(x for x in (code, town) if x)
    return ", ".join(x for x in (first, second) if x)


def plain_number(housenumber):
    """Whether a house number reads as one: 8, 26E, 172/6, 22-24, 1737 B. A tag that also
    holds a gate or a floor is for a person to tidy."""
    return bool(re.fullmatch(r"\d+[A-Za-z]?([/\-]\d+[A-Za-z]?)?( [A-Za-z])?", str(housenumber or "").strip()))


def address_key(tags):
    return (fold(tags.get("addr:street") or tags.get("addr:place")), fold(tags.get("addr:housenumber")))


_NOT_HANDLES = frozenset("""p explore reel reels stories accounts about legal developer directory
tv invites share oauth sharer embed""".split())


def instagram_handle(text):
    """The account name in a tag value or a page: a bare handle, an @handle or a profile link."""
    text = str(text or "").strip()
    for m in re.finditer(r"instagram\.com/([A-Za-z0-9._]{2,30})", text):
        handle = m.group(1).rstrip(".")
        if handle.lower() not in _NOT_HANDLES:
            return handle
    m = re.fullmatch(r"@?([A-Za-z0-9._]{2,30})", text)
    return m.group(1) if m and "instagram" not in text else None


def metres(a_lat, a_lng, b_lat, b_lng):
    p1, p2 = math.radians(a_lat), math.radians(b_lat)
    dp, dl = p2 - p1, math.radians(b_lng - a_lng)
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * 6371000 * math.asin(math.sqrt(h))


# ───────────────────────────── matching ─────────────────────────────

# Not `brand` or `operator`: they name the chain, and every branch of it would match.
_NAME_TAGS = ("name", "alt_name", "short_name", "official_name", "old_name")


def is_climbing_place(tags):
    sport = tags.get("sport") or ""
    return "climbing" in sport or "bouldering" in sport


def place_website(tags):
    for key in ("website", "contact:website", "url"):
        value = (tags.get(key) or "").split(";")[0].strip()
        if value:
            return value if re.match(r"^https?://", value, re.I) else f"https://{value}"
    return None


def is_sports_place(tags):
    return is_climbing_place(tags) or tags.get("leisure") in ("sports_centre", "fitness_centre", "sports_hall")


def match_places(gym, elements):
    """The elements whose name matches this gym's, within the search radius. Best first:
    the better name match, then the one with an address, then the nearer.

    A name that is only close, or matches by words alone, counts only on a sports place.
    Further from the pin than PIN_RADIUS_M every match must be a sports place."""
    order = {"exact": 0, "words": 1, "close": 2}
    found = []
    for el in elements:
        tags = el.get("tags") or {}
        distance = metres(gym["lat"], gym["lng"], el["lat"], el["lng"])
        if distance > SEARCH_RADIUS_M:
            continue
        levels = [name_match(gym["name"], gym["city"], tags[k]) for k in _NAME_TAGS if tags.get(k)]
        levels = [lv for lv in levels if lv]
        if not levels:
            continue
        level = min(levels, key=order.get)
        sporty = is_sports_place(tags)
        if not sporty and (level != "exact" or distance > PIN_RADIUS_M):
            continue
        found.append({"element": el, "level": level, "distance": distance, "sporty": sporty})
    found.sort(key=lambda f: (order[f["level"]], not f["element"]["tags"].get("addr:housenumber"), f["distance"]))
    return found


def choose_place(matches):
    """(the matches that are the gym, pin_far, why not) out of a gym's name matches.

    Matches within PIN_RADIUS_M of the pin are the gym. With none there, the matches further
    out are the gym only when they are all one place; several places of the name is a "why not"."""
    near = [m for m in matches if m["distance"] <= PIN_RADIUS_M]
    if near or not matches:
        return near, False, None
    first = matches[0]["element"]
    apart = [m for m in matches
             if metres(first["lat"], first["lng"], m["element"]["lat"], m["element"]["lng"]) > SAME_PLACE_M]
    if apart:
        names = sorted({m["element"]["tags"].get("name", "?") for m in matches})
        return [], True, f"{len(names)} places of this name within {SEARCH_RADIUS_M // 1000} km: " + " / ".join(names[:5])
    return matches, True, None


# ───────────────────────────── network ─────────────────────────────

def get_json(url, params=None, data=None, tries=4):
    target = f"{url}?{urlencode(params)}" if params else url
    body = urlencode(data).encode() if data else None
    for attempt in range(tries):
        try:
            with urlopen(Request(target, data=body, headers=HEADERS), timeout=200) as r:
                return json.load(r)
        except Exception as err:  # noqa: BLE001  a busy server: wait and ask again
            if attempt == tries - 1:
                raise
            print(f"  {err}; waiting", flush=True)
            time.sleep(20 * (attempt + 1))


_SPORTS_TAGS = ("leisure:sports_centre", "leisure:fitness_centre")


def photon_queries(gym):
    """What Photon is asked, in turn, until one answer holds a place of the gym's name: the
    full name; its telling words; and its longest telling word among sports places only,
    which finds "Murikka" for "Murikka ry" and a climbing hall behind a common word."""
    full = fold(gym["name"])
    words = name_words(gym["name"], gym["city"])
    queries = [(gym["name"], ())]
    short = " ".join(w for w in full.split() if w in words)
    if short and short != full:
        queries.append((short, ()))
    longest = max(words, key=len, default="")
    if len(longest) >= 4:
        queries.append((longest, _SPORTS_TAGS))
    return queries


def photon_places(gym):
    """Photon's finds for the gym's name within the search radius of its pin:
    [{"id": "node/1", "name": ..., "lat": ..., "lng": ..., "street": ...}]."""
    found = {}
    for q, only in photon_queries(gym):
        params = [("q", q), ("lat", gym["lat"]), ("lon", gym["lng"]), ("limit", 10)]
        params += [("osm_tag", tag) for tag in only]
        answer = get_json(PHOTON_URL, params)
        time.sleep(1)
        for f in answer.get("features") or []:
            p = f.get("properties") or {}
            kind = {"N": "node", "W": "way", "R": "relation"}.get(p.get("osm_type"))
            lng, lat = f["geometry"]["coordinates"][:2]
            if not kind or not p.get("osm_id") or not p.get("name"):
                continue
            if metres(gym["lat"], gym["lng"], lat, lng) > SEARCH_RADIUS_M:
                continue
            found[f"{kind}/{p['osm_id']}"] = {"id": f"{kind}/{p['osm_id']}", "name": p["name"],
                                              "lat": lat, "lng": lng, "street": p.get("street")}
        if any(name_match(gym["name"], gym["city"], c["name"]) for c in found.values()):
            break
    return list(found.values())


def osm_tags(ids):
    """{id: tags} read from OpenStreetMap itself for "node/1"-style ids. An id that is gone
    has no entry. A batch with a missing id is refused whole, so it is then read one by one."""
    out = {}
    kinds = {}
    for key in ids:
        kind, number = key.split("/")
        kinds.setdefault(kind, []).append(number)
    for kind, numbers in sorted(kinds.items()):
        for start in range(0, len(numbers), OSM_API_BATCH):
            batch = numbers[start:start + OSM_API_BATCH]
            for group in ([batch] if len(batch) > 1 else []) + [[n] for n in batch]:
                if all(f"{kind}/{n}" in out for n in group):
                    continue
                try:
                    answer = get_json(f"{OSM_API_URL}/{kind}s.json", {f"{kind}s": ",".join(group)}, tries=1)
                except Exception:  # noqa: BLE001  a missing id: the one-by-one pass sorts it out
                    time.sleep(1)
                    continue
                for el in answer.get("elements") or []:
                    if el.get("visible", True):
                        out[f"{kind}/{el['id']}"] = el.get("tags") or {}
                time.sleep(1)
    return out


def photon_addresses(lat, lng):
    """The tagged addresses within NEARBY_RADIUS_M of a point, as addr:* tags with a position."""
    answer = get_json(PHOTON_REVERSE_URL, {"lat": lat, "lon": lng, "limit": 8,
                                           "radius": NEARBY_RADIUS_M / 1000})
    out = []
    for f in answer.get("features") or []:
        p = f.get("properties") or {}
        if not p.get("street") or not p.get("housenumber"):
            continue
        a_lng, a_lat = f["geometry"]["coordinates"][:2]
        tags = {"addr:street": p["street"], "addr:housenumber": p["housenumber"]}
        for ours, theirs in (("addr:postcode", "postcode"), ("addr:city", "city"), ("addr:state", "state")):
            if p.get(theirs):
                tags[ours] = p[theirs]
        out.append({"id": "", "lat": a_lat, "lng": a_lng, "tags": tags})
    return out


def fetch_page(url):
    """(final url, markup) with curl, which follows redirects and reads what a browser reads.
    Only http and https, never more than 4 MB, never longer than 25 s. ("", "") on any failure."""
    if not re.match(r"^https?://[^\s/]+\.[^\s/]+", url or "", re.I):
        return "", ""
    try:
        done = subprocess.run(
            ["curl", "-sL", "--max-time", "25", "--compressed", "--max-filesize", "4000000",
             "--proto", "=http,https", "--proto-redir", "=http,https", "-A", BROWSER_AGENT,
             "-w", "\n%{url_effective}", "--", url],
            capture_output=True, timeout=40, check=False)
    except (subprocess.TimeoutExpired, OSError):
        return "", ""
    raw = done.stdout.decode("utf-8", errors="replace")
    markup, _, final = raw.rpartition("\n")
    return (final.strip() or url), markup


_CONTACT_WORDS = ("kontakt", "contact", "contatti", "impressum", "imprint", "anfahrt", "standort",
                  "location", "locat", "find", "visit", "adress", "address", "about", "uber", "ueber",
                  "om-oss", "omoss", "hitta", "yhteys", "sijainti", "elerhetoseg", "iletisim",
                  "anreise", "trouver", "ubicacion", "localiza", "llegar", "pratique", "praktisch",
                  "bereikbaar", "info", "acces", "dove", "onde", "donde", "legal", "mentions",
                  "hours", "horaire", "offnungszeiten", "oeffnungszeiten", "aukiolo")


def contact_links(base, markup):
    """Up to four links on the page that look like a contact, about or legal page of the same site."""
    host = urlsplit(base).netloc.lower().removeprefix("www.")
    scored = {}
    for m in re.finditer(r"<a\b[^>]*?href\s*=\s*[\"']([^\"'#]+)[\"'][^>]*>(.*?)</a>", markup or "", re.I | re.S):
        target = urljoin(base, html.unescape(m.group(1).strip()))
        parts = urlsplit(target)
        if parts.scheme not in ("http", "https") or parts.netloc.lower().removeprefix("www.") != host:
            continue
        if re.search(r"\.(pdf|jpe?g|png|zip|ics)$", parts.path, re.I):
            continue
        seen = fold(parts.path + " " + re.sub(r"<[^>]*>", " ", m.group(2))).replace(" ", "-")
        for rank, word in enumerate(_CONTACT_WORDS):
            if word in seen:
                scored.setdefault(target, rank)
                break
    return [u for u, _ in sorted(scored.items(), key=lambda kv: kv[1])][:MAX_CONTACT_PAGES]


class Cache:
    """One JSON file per kind of answer, rewritten as answers arrive; pages as files."""

    def __init__(self, folder):
        self.folder = folder
        os.makedirs(os.path.join(folder, "pages"), exist_ok=True)
        self.data = {}

    def table(self, name):
        if name not in self.data:
            path = os.path.join(self.folder, f"{name}.json")
            self.data[name] = json.load(open(path, encoding="utf-8")) if os.path.exists(path) else {}
        return self.data[name]

    def save(self, name):
        lib.write_text_atomic(os.path.join(self.folder, f"{name}.json"),
                              json.dumps(self.data[name], ensure_ascii=False))

    def page_path(self, url):
        """The file a page's answer is kept in."""
        return os.path.join(self.folder, "pages", hashlib.sha1(url.encode()).hexdigest() + ".json")

    def page(self, url):
        path = self.page_path(url)
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                return tuple(json.load(f))
        answer = fetch_page(url)
        # Two gyms of one chain share a site, and their threads may fetch one page at once:
        # each writes its own temporary file, and the last rename wins with the same text.
        tmp = f"{path}.{threading.get_ident()}.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(answer, f, ensure_ascii=False)
        os.replace(tmp, path)
        return answer


# ───────────────────────────── the stages ─────────────────────────────

def find_places(gyms, cache, log=print):
    """Stage 1: for every gym, the OpenStreetMap elements that may be it, tags and all."""
    photon, tags = cache.table("photon"), cache.table("tags")

    todo = [g for g in gyms if g["id"] not in photon]
    for i, g in enumerate(todo):
        try:
            photon[g["id"]] = photon_places(g)
        except Exception as err:  # noqa: BLE001
            log(f"  photon failed for {g['id']}: {err}")
            continue
        if (i + 1) % 25 == 0 or i == len(todo) - 1:
            cache.save("photon")
            log(f"  names looked up: {i + 1} / {len(todo)}")

    wanted = sorted({c["id"] for g in gyms for c in photon.get(g["id"], []) if c["id"] not in tags})
    for start in range(0, len(wanted), OSM_API_BATCH * 4):
        batch = wanted[start:start + OSM_API_BATCH * 4]
        got = osm_tags(batch)
        for key in batch:
            tags[key] = got.get(key)      # None: the element is gone
        cache.save("tags")
        log(f"  places read: {min(start + len(batch), len(wanted))} / {len(wanted)}")

    out = {}
    for g in gyms:
        out[g["id"]] = []
        for c in photon.get(g["id"], []):
            own = tags.get(c["id"])
            if own is None:
                continue
            own = dict(own)
            own.setdefault("name", c["name"])
            if own.get("addr:housenumber") and not (own.get("addr:street") or own.get("addr:place")) and c.get("street"):
                own["addr:street"] = c["street"]
            out[g["id"]].append({"id": c["id"], "lat": c["lat"], "lng": c["lng"], "tags": own})
    return out


def find_nearby_addresses(chosen, cache, log=print):
    """Stage 2: for a chosen place with a website and no address of its own, the tagged
    addresses within 60 m of it. They are candidates only: the gym's website decides."""
    nearby = cache.table("nearby")
    todo = [(gid, m[0]["element"]) for gid, m in chosen.items()
            if m and gid not in nearby and not any(format_ready(x["element"]["tags"]) for x in m)
            and any(place_website(x["element"]["tags"]) for x in m)]
    for i, (gid, el) in enumerate(todo):
        try:
            nearby[gid] = photon_addresses(el["lat"], el["lng"])
        except Exception as err:  # noqa: BLE001
            log(f"  nearby addresses failed for {gid}: {err}")
        time.sleep(1)
        if (i + 1) % 25 == 0 or i == len(todo) - 1:
            cache.save("nearby")
            log(f"  nearby addresses read: {i + 1} / {len(todo)}")
    return nearby


def format_ready(tags):
    return bool((tags.get("addr:street") or tags.get("addr:place")) and tags.get("addr:housenumber"))


def read_site(url, cache):
    """The pages of a gym's site worth searching: the one linked, and its contact pages."""
    final, markup = cache.page(url)
    pages = [(final or url, markup)] if markup else []
    for link in contact_links(final or url, markup):
        got, more = cache.page(link)
        if more:
            pages.append((got or link, more))
    return pages


def judge(gym, matches, pin_far, why_not, nearby, pages):
    """One sheet row for a gym: what is proposed, how sure it is and why.

    `matches` are the places chosen as the gym (choose_place), `why_not` its reason for
    choosing none, `nearby` the candidate addresses around a place with none of its own and
    `pages` the (url, markup) of the gym's site."""
    row = {"id": gym["id"], "import": "", "name": gym["name"], "city": gym["city"],
           "country": gym["country"], "address": "", "confidence": NOT_FOUND, "evidence": "",
           "osm_name": "", "name_match": "", "metres_from_pin": "", "osm": "", "website": "",
           "place_lat": "", "place_lng": "",
           "instagram": "", "note": ""}
    if why_not:
        row.update(confidence=AMBIGUOUS, note=why_not)
        return row
    if not matches:
        return row
    best = matches[0]
    tags = best["element"]["tags"]
    row.update(osm_name=tags.get("name", ""), name_match=best["level"],
               metres_from_pin=str(round(best["distance"])),
               place_lat=str(best["element"]["lat"]), place_lng=str(best["element"]["lng"]),
               osm=f"https://www.openstreetmap.org/{best['element']['id']}")
    website = next((w for w in (place_website(m["element"]["tags"]) for m in matches) if w), None)
    row["website"] = website or ""
    for m in matches:
        t = m["element"]["tags"]
        handle = instagram_handle(t.get("contact:instagram") or t.get("instagram"))
        if handle:
            row["instagram"] = handle
            break
    if not row["instagram"]:
        for _, markup in pages:
            handle = instagram_handle(markup) if "instagram.com/" in markup else None
            if handle:
                row["instagram"] = handle
                break

    own = [m["element"] for m in matches if format_ready(m["element"]["tags"])]
    candidates, seen = [], set()
    for el in own + (nearby or []):
        key = address_key(el["tags"])
        if key not in seen and format_ready(el["tags"]):
            seen.add(key)
            candidates.append((el, el in own))

    tokens = [(url, page_tokens(markup)) for url, markup in pages]
    shown = []
    for el, is_own in candidates:
        t = el["tags"]
        for url, toks in tokens:
            words = page_shows(toks, t.get("addr:street") or t.get("addr:place"),
                               t.get("addr:housenumber"), t.get("addr:postcode"))
            if words:
                shown.append((el, is_own, url, words))
                break

    if len({address_key(el["tags"]) for el, _, _, _ in shown}) > 1:
        row.update(confidence=AMBIGUOUS, note="the site shows more than one nearby address: "
                   + " / ".join(sorted({format_address(el["tags"], gym["country"], gym["city"]) or "?"
                                        for el, _, _, _ in shown})))
        return row
    if shown:
        el, is_own, url, words = shown[0]
        address = format_address(el["tags"], gym["country"], gym["city"])
        if not address:
            row.update(confidence=OSM_ONLY, note="address found and shown on the site, but this "
                       "country's layout is not handled: write it by hand", evidence=url)
            return row
        notes, sure = [], True
        if pin_far:
            notes.append(f"pin is {best['distance'] / 1000:.1f} km from this place")
        if not best["sporty"]:
            notes.append("the place is not tagged as a sports place")
            sure = False
        if not plain_number(el["tags"].get("addr:housenumber")):
            notes.append("the house number wants tidying by hand")
            sure = False
        code = fold(el["tags"].get("addr:postcode")).replace(" ", "")
        if code and not any(code in "".join(toks) for _, toks in tokens):
            notes.append("the site does not show this postcode")
            sure = False
        if not is_own:
            notes.append(f"address is from a building within {NEARBY_RADIUS_M} m of the place")
        if not el["tags"].get("addr:city"):
            notes.append("city is ours, the place has none")
        if not el["tags"].get("addr:postcode"):
            notes.append("no postcode")
        row.update(address=address, evidence=f"{url} shows: {words}", note="; ".join(notes))
        if pin_far:
            row["confidence"] = VERIFIED_PIN_FAR
        elif sure:
            row.update(confidence=VERIFIED, **{"import": "yes"})
        else:
            row["confidence"] = OSM_ONLY
        return row
    far = f"; pin is {best['distance'] / 1000:.1f} km from this place" if pin_far else ""
    if own:
        address = format_address(own[0]["tags"], gym["country"], gym["city"]) or ""
        if len({address_key(el["tags"]) for el in own}) > 1:
            why = "the matching places have different addresses"
        elif not website:
            why = "the place has no website to check against"
        elif not pages:
            why = "the website did not answer"
        else:
            why = f"the address is not on the {len(pages)} page(s) read"
        row.update(address=address, confidence=OSM_ONLY, note=why + far)
        return row
    row.update(confidence=NO_ADDRESS,
               note="place found, no address on it" + ("" if website else " and no website") + far)
    return row


SHEET_COLUMNS = (("id", "id"), ("import", "IMPORT? (yes to take the address and website)"),
                 ("name", "name"), ("city", "city"), ("country", "country"),
                 ("address", "address (proposed)"), ("confidence", "confidence"),
                 ("evidence", "evidence"), ("website", "website"), ("instagram", "instagram"),
                 ("osm_name", "osm name"), ("name_match", "name match"),
                 ("metres_from_pin", "metres from pin"), ("place_lat", "place lat"),
                 ("place_lng", "place lng"), ("osm", "osm"), ("note", "note"))


def write_sheet(path, rows):
    order = {VERIFIED: 0, VERIFIED_PIN_FAR: 1, OSM_ONLY: 2, AMBIGUOUS: 3, NO_ADDRESS: 4, NOT_FOUND: 5}
    rows = sorted(rows, key=lambda r: (order[r["confidence"]], r["country"], r["city"], r["id"]))
    with open(path, "w", newline="", encoding="utf-8-sig") as f:
        out = csv.writer(f)
        out.writerow([title for _, title in SHEET_COLUMNS])
        for r in rows:
            out.writerow([r[key] for key, _ in SHEET_COLUMNS])


def run(base_url, key, cache_dir, sheet_path, limit=None, log=print):
    gyms = [g for g in read_gyms(base_url, key) if g["state"] != lib.CLOSED and not g.get("address")]
    if limit:
        gyms = gyms[:limit]
    cache = Cache(cache_dir)
    log(f"{len(gyms)} gyms without an address")

    elements = find_places(gyms, cache, log)
    picked = {g["id"]: choose_place(match_places(g, elements[g["id"]])) for g in gyms}
    chosen = {gid: p[0] for gid, p in picked.items()}
    log(f"found in OpenStreetMap by name: {sum(1 for m in chosen.values() if m)}")
    nearby = find_nearby_addresses(chosen, cache, log)

    sites = {}
    for gid, matches in chosen.items():
        site = next((w for w in (place_website(m["element"]["tags"]) for m in matches) if w), None)
        if site:
            sites[gid] = site
    log(f"websites to read: {len(sites)}")
    with ThreadPoolExecutor(max_workers=8) as pool:
        pages = dict(zip(sites, pool.map(lambda url: read_site(url, cache), sites.values())))

    rows = [judge(g, *picked[g["id"]], nearby.get(g["id"]), pages.get(g["id"], [])) for g in gyms]
    write_sheet(sheet_path, rows)
    counts = {}
    for r in rows:
        counts[r["confidence"]] = counts.get(r["confidence"], 0) + 1
    for name in (VERIFIED, VERIFIED_PIN_FAR, OSM_ONLY, AMBIGUOUS, NO_ADDRESS, NOT_FOUND):
        log(f"  {counts.get(name, 0):4}  {name}")
    log(f"wrote {sheet_path}")
    return rows


# ───────────────────────────── the gyms table ─────────────────────────────
# The sheet scripts here and in find_gym_instagram.py read the gyms from the table and write
# each value they take back to it, as gym_admin.py writes a gym's boards.

GYMS = "gyms"
# What the sheets read of a gym, and `updated_at`, which every write is conditional on.
GYM_COLUMNS = ("id", "name", "city", "country", "lat", "lng", "address", "website", "instagram", "state",
               "updated_at")


def credentials():
    return rest.read_service_credentials(cli.WHY_SERVICE_KEY)


def read_gyms(base_url, key):
    """Every gym, closed ones included, in id order: `table_rows` pages past the 1000 rows the
    hosted project answers at most."""
    return rest.table_rows(base_url, key, GYMS, columns=GYM_COLUMNS)


def write_changes(base_url, key, gyms, changes, log=print):
    """Write each gym's `changes` ({gym id: {column: value}}), in id order, each only if the gym
    is still as it was read: its id and its `updated_at` exactly as `gyms` holds them. Returns
    how many gyms are written.

    A write that matches no row means the gym changed since it was read, or that this very
    request landed and was sent again after its answer was lost. The gym is read once more: one
    that holds every value sent counts as written; any other stops the load, naming the gym,
    so that nothing is written over an edit made in between."""
    by_id = {g["id"]: g for g in gyms}
    written = 0
    for gym_id in sorted(changes):
        gym, change = by_id[gym_id], changes[gym_id]
        as_read = [("id", "eq", gym_id), ("updated_at", "eq", gym["updated_at"])]
        if not rest.sb_patch(base_url, key, GYMS, as_read, change, returning=True):
            now = rest.table_rows(base_url, key, GYMS, columns=GYM_COLUMNS, filters=[("id", "eq", gym_id)])
            if not (now and all(now[0].get(column) == value for column, value in change.items())):
                raise SystemExit(f"{lib.label(gym)} changed while this ran, and was not written. "
                                 f"Stopped there, {written} gym(s) written. Look at it, then run the same "
                                 f"command again: gyms already written are skipped.")
        written += 1
    return written


# ───────────────────────────── taking a reviewed sheet ─────────────────────────────

def read_sheet(path):
    """Rows as dicts keyed by the first word(s) of each header, lower case ("id", "import",
    "address", "website"), as scripts/confirm_gyms.py reads its sheet."""
    with open(path, newline="", encoding="utf-8-sig") as f:
        sample = f.read(4096)
        f.seek(0)
        dialect = csv.Sniffer().sniff(sample, delimiters=",;\t") if sample.strip() else csv.excel
        rows = list(csv.reader(f, dialect))
    if not rows:
        return []
    keys = [re.split(r"[?(]", h)[0].strip().lower() for h in rows[0]]
    return [{k: (v or "").strip() for k, v in zip(keys, row)} for row in rows[1:] if any(c.strip() for c in row)]


def plan_take(rows, gyms):
    """What the rows marked yes change in the table: ({gym id: {column: new value}}, log lines,
    problems). Nothing is changed in place, and any problem means the caller must not write."""
    by_id = {g["id"]: g for g in gyms}
    changes, log, problems = {}, [], []
    for row in rows:
        if row.get("import", "").lower() not in ("yes", "y"):
            continue
        gym_id = row.get("id", "")
        gym = by_id.get(gym_id)
        who = lib.label({"id": gym_id, "name": row.get("name", "")})
        if gym is None:
            problems.append(f"{who}: no such gym in the gyms table")
            continue
        if gym_id in changes:
            problems.append(f"{who}: marked yes on two rows")
            continue
        address, site = row.get("address", ""), row.get("website", "")
        if not address:
            problems.append(f"{who}: a yes with no address")
            continue
        if gym.get("address") and gym["address"] != address:
            problems.append(f"{who}: already has another address ({lib.safe(gym['address'])}); "
                            "change it by hand or clear the yes")
            continue
        if site and not re.match(r"^https?://\S+$", site):
            problems.append(f"{who}: website must start with http:// or https://")
            continue
        change = {}
        if not gym.get("address"):
            change["address"] = address
        if site and not gym.get("website"):
            change["website"] = site
        changes[gym_id] = change
        if change:
            log.append(f"{who}: " + ", ".join(f"{k} = {lib.safe(v)}" for k, v in change.items()))
    return {gid: c for gid, c in changes.items() if c}, log, problems


def take(sheet_path, base_url, key, apply=False, log=print):
    rows = read_sheet(sheet_path)
    gyms = read_gyms(base_url, key)
    changes, lines, problems = plan_take(rows, gyms)
    for line in lines:
        log(line)
    if problems:
        raise SystemExit("Nothing written.\n  " + "\n  ".join(problems))
    log(f"{len(changes)} gym(s) to change")
    if not apply:
        log("Dry run. Add --apply to write the gyms table.")
        return changes
    written = write_changes(base_url, key, gyms, changes, log)
    log(f"{written} gym(s) written to the gyms table. The site shows them after its next daily refresh.")
    return changes


def main():
    ap = argparse.ArgumentParser(description="Find gym addresses, and take a reviewed sheet of them")
    sub = ap.add_subparsers(dest="command", required=True)
    f = sub.add_parser("find", help="look every gym without an address up and write a review sheet")
    f.add_argument("--cache", required=True, help="folder that keeps every network answer")
    f.add_argument("--sheet", required=True, help="the review sheet to write (CSV)")
    f.add_argument("--limit", type=int, help="only the first N gyms, for a trial run")
    t = sub.add_parser("take", help="put the addresses of the rows marked yes into the gyms table")
    t.add_argument("sheet", help="the reviewed sheet (CSV)")
    t.add_argument("--apply", action="store_true", help="write the gyms table (default: dry run)")
    args = ap.parse_args()
    base_url, key = credentials()
    if args.command == "find":
        run(base_url, key, args.cache, args.sheet, args.limit)
    else:
        take(args.sheet, base_url, key, args.apply)


if __name__ == "__main__":
    main()
