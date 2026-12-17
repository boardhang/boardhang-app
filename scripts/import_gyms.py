#!/usr/bin/env python3
"""
One-off import of the gym directory's starting list into gym-data/gyms.json.

Run once, before the list exists. It refuses to run when gym-data/gyms.json is already there:
from the first commit on, the committed file is canonical and is edited by hand
(docs/gym-directory.md).

    python3 scripts/import_gyms.py PATH_TO_LIST.json --cache PLACE_CACHE.json \
        [--corrections CORRECTIONS.json] [--delay 1.0] [--report REPORT.tsv]

INPUT
-----
A local copy of the public list of MoonBoard locations, as it stood in May 2026: a JSON file
holding an array (bare, or under one key) of entries shaped
    {"Name": ..., "Latitude": ..., "Longitude": ..., "IsCommercial": true|false,
     "IsLed": true|false, ...}
The file itself is not committed. Kept: commercial MoonBoard entries with a real position.
Left out: home boards (IsCommercial false), entries of another shape (another board maker's),
and entries pinned at 0, 0.

PLACES
------
The list has no city or country, so each pin is looked up once against Photon
(https://photon.komoot.io, OpenStreetMap data), asking for English names, one request per
--delay seconds. Every answer is saved in --cache so a retry costs nothing. The looked-up
names are (c) OpenStreetMap contributors under the ODbL (gym-data/README.md).

REVIEW
------
Some lookups return a district, a non-Latin name or nothing. Write the fixes in a local
--corrections file and run again (delete the uncommitted output first):
    {"<lat>,<lng>": {"city": "Stockholm", "country": "Sweden"}, ...}
keyed exactly as in --report. Slugs are made from the corrected names. A gym whose place is
still unknown stops the write. {"skip": true} leaves an entry out: for a pin that is not a
real position (a country's midpoint, say) with nothing to say where the gym is.
"""
import argparse
import json
import os
import sys
import time
from urllib.parse import urlencode
from urllib.request import Request, urlopen

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gym_lib as lib  # noqa: E402

PHOTON_URL = "https://photon.komoot.io/reverse"
HEADERS = {"User-Agent": "gym-list-import/1.0"}

# Photon's `type` values that mean the feature itself is a settlement.
_SETTLEMENT_TYPES = ("city", "town", "village")


def read_entries(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    if isinstance(data, dict):
        lists = [v for v in data.values() if isinstance(v, list)]
        if len(lists) != 1:
            raise SystemExit(f"{path}: expected one array of entries")
        data = lists[0]
    if not isinstance(data, list):
        raise SystemExit(f"{path}: expected an array of entries")
    return data


def is_moonboard_entry(entry):
    """The MoonBoard shape of the public list. Other makers' entries have other keys."""
    return isinstance(entry, dict) and all(k in entry for k in ("Name", "IsCommercial", "Latitude", "Longitude"))


def keep_entry(entry):
    """Commercial MoonBoard entries with a real position."""
    if not is_moonboard_entry(entry) or entry["IsCommercial"] is not True:
        return False
    lat, lng = entry["Latitude"], entry["Longitude"]
    if not isinstance(lat, (int, float)) or not isinstance(lng, (int, float)):
        return False
    if lat == 0 and lng == 0:
        return False
    return bool(clean_name(entry["Name"]))


def clean_name(name):
    return " ".join(str(name or "").split())


def place_key(lat, lng):
    return f"{lat},{lng}"


def place_from_photon(answer):
    """(city, country, field the city came from) out of one Photon reverse answer.
    A missing part is UNKNOWN_PLACE."""
    features = (answer or {}).get("features") or []
    if not features:
        return lib.UNKNOWN_PLACE, lib.UNKNOWN_PLACE, "none"
    props = features[0].get("properties") or {}
    country = props.get("country") or lib.UNKNOWN_PLACE
    if props.get("city"):
        return props["city"], country, "city"
    if props.get("type") in _SETTLEMENT_TYPES and props.get("name"):
        return props["name"], country, "name"
    for field in ("locality", "district", "county"):
        if props.get(field):
            return props[field], country, field
    return lib.UNKNOWN_PLACE, country, "none"


def fetch_place(lat, lng):
    query = urlencode({"lat": lat, "lon": lng, "lang": "en", "limit": 1})
    with urlopen(Request(f"{PHOTON_URL}?{query}", headers=HEADERS), timeout=30) as r:
        return json.load(r)


class PlaceCache:
    """Photon answers by pin, kept in a local file that is rewritten after every new answer."""

    def __init__(self, path):
        self.path = path
        self.answers = {}
        if path and os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                self.answers = json.load(f)

    def get(self, key):
        return self.answers.get(key)

    def put(self, key, answer):
        self.answers[key] = answer
        if self.path:
            lib.write_text_atomic(self.path, json.dumps(self.answers, ensure_ascii=False))


def lookup_places(entries, cache, delay, fetch=fetch_place, sleep=time.sleep, log=print):
    """Photon's answer for every entry, from the cache where it has one. A failed request
    leaves no answer (and is not cached, so the next run retries it)."""
    answers = {}
    for i, entry in enumerate(entries):
        key = place_key(entry["Latitude"], entry["Longitude"])
        answer = cache.get(key)
        if answer is None:
            try:
                answer = fetch(entry["Latitude"], entry["Longitude"])
                cache.put(key, answer)
            except Exception as err:  # network errors of any kind: report, carry on
                log(f"  lookup failed for {clean_name(entry['Name'])} ({key}): {err}")
                answer = None
            sleep(delay)
            if (i + 1) % 50 == 0:
                log(f"  {i + 1} / {len(entries)} looked up")
        answers[key] = answer
    return answers


def build_gyms(entries, answers, corrections=None):
    """Records for the kept entries, ids minted in list order, plus a review row per gym."""
    corrections = corrections or {}
    gyms, report = [], []
    for entry in entries:
        if not keep_entry(entry):
            continue
        lat, lng = entry["Latitude"], entry["Longitude"]
        key = place_key(lat, lng)
        city, country, via = place_from_photon(answers.get(key))
        fix = corrections.get(key) or {}
        if fix.get("skip"):
            continue
        if fix.get("city"):
            city, via = fix["city"], "corrected"
        if fix.get("country"):
            country = fix["country"]
        gym = lib.new_gym(lib.format_id(len(gyms) + 1), clean_name(entry["Name"]), lat, lng, country, city)
        if isinstance(entry.get("IsLed"), bool):
            gym["led"] = entry["IsLed"]
        gyms.append(gym)
        report.append((gym["id"], key, country, city, via, gym["name"]))
    return lib.assign_slugs(gyms), report


def run(source, out_path, cache_path, corrections_path=None, delay=1.0, report_path=None,
        fetch=fetch_place, sleep=time.sleep, log=print):
    if os.path.exists(out_path):
        raise SystemExit(f"{out_path} already exists. The import runs once; edit the file by "
                         "hand from now on (docs/gym-directory.md).")
    entries = read_entries(source)
    kept = [e for e in entries if keep_entry(e)]
    log(f"{len(entries)} entries, {len(kept)} kept")
    corrections = {}
    if corrections_path:
        with open(corrections_path, encoding="utf-8") as f:
            corrections = json.load(f)
    answers = lookup_places(kept, PlaceCache(cache_path), delay, fetch=fetch, sleep=sleep, log=log)
    gyms, report = build_gyms(kept, answers, corrections)
    if report_path:
        rows = ["\t".join(("id", "key", "country", "city", "via", "name"))]
        rows += ["\t".join(row) for row in report]
        lib.write_text_atomic(report_path, "\n".join(rows) + "\n")
    try:
        lib.write_gyms(out_path, gyms)
    except lib.InvalidGyms as err:
        raise SystemExit(f"Nothing written. {err}")
    log(f"wrote {len(gyms)} gyms to {out_path}")
    return gyms


def main():
    ap = argparse.ArgumentParser(description="One-off import of the gym directory's starting list")
    ap.add_argument("source", help="local copy of the public list (JSON)")
    ap.add_argument("--cache", required=True, help="local file that keeps every place lookup answer")
    ap.add_argument("--corrections", help="local JSON of reviewed place names, by pin")
    ap.add_argument("--delay", type=float, default=1.0, help="seconds between place lookups (at least 1)")
    ap.add_argument("--report", help="write a tab-separated review sheet here")
    ap.add_argument("--out", default=lib.GYMS_PATH, help=argparse.SUPPRESS)
    args = ap.parse_args()
    if args.delay < 1.0:
        raise SystemExit("--delay must be at least 1 second: one place lookup per second at most")
    run(args.source, args.out, args.cache, args.corrections, args.delay, args.report)


if __name__ == "__main__":
    main()
