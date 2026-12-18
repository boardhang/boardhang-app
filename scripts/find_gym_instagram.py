#!/usr/bin/env python3
"""
Find the Instagram account of the gyms in the Supabase `gyms` table and write a review sheet.

    python3 scripts/find_gym_instagram.py find --cache DIR --sheet SHEET.csv
    python3 scripts/find_gym_instagram.py take SHEET.csv            # show what would change
    python3 scripts/find_gym_instagram.py take SHEET.csv --apply    # write the gyms table

`find` reads the table and writes nothing to it: its result is the sheet, for the owner to go
through. Every page read is kept in --cache, so a second run costs little. Give it a folder
of its own, not the address run's: a page that came back empty is read again on the next
run, and the address run's cache holds many of those.

`take` reads the sheet back and, for every row with a yes in IMPORT?, puts the row's handle
on a gym that has none. A gym that already has another handle stops the load: nothing here
overwrites what was written by hand. Each gym is written only if it is still as it was read,
as find_gym_addresses.py writes an address: a gym changed in between stops the load there,
named, unless it already holds the handle. The site picks the change up at its next daily
refresh (docs/gym-directory.md).

Both need SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY, the dry run too.

WHICH GYMS ARE LOOKED AT
------------------------
Every gym in the table that is not closed, with a `website` and no `instagram`. The handles in the old address
sheet (gym-data/address-review.csv) are not used: they came from OpenStreetMap tags or from
the first Instagram link on a page, and neither says the account is the gym's.

WHAT GETS A YES
---------------
A row gets a yes in IMPORT? only when all of these hold:

    the website       is the gym's own site, not a page on a social network or link hub
    the page          answers from the listed host (with or without www.), not another site
    the profile       is linked on the listed page itself, and is the only Instagram profile
                      on that page and on the contact pages read with it
    the handle        resembles the gym's name: once the words that only say what a place is
                      ("climbing", "boulder", "gym", ...) are dropped from both, they share a
                      run of at least four letters or digits. The site's domain may stand in
                      for the name only when the domain itself resembles the name.

Every other gym that was looked at is still written to the sheet, with the profiles found,
the page each is on and a note saying why there is no yes, for the owner to decide.
"""
import argparse
import contextlib
import csv
import html
import json
import os
import re
import sys
import threading
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlsplit

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import find_gym_addresses as addresses  # noqa: E402
import gym_lib as lib  # noqa: E402

RUN = 4  # how many letters or digits in a row a handle must share with the name

# Sites where a gym may have a page, but which are not the gym's own site. A host counts when
# it is one of these or ends in "." and one of these (m.facebook.com).
SOCIAL_HOSTS = ("facebook.com", "fb.com", "instagram.com", "linktr.ee", "linkin.bio", "beacons.ai",
                "taplink.cc", "taplink.at", "tiktok.com", "youtube.com", "twitter.com", "x.com")

# Paths on instagram.com that are not an account: posts, reels, the share and login pages.
NOT_PROFILES = addresses._NOT_HANDLES | frozenset(
    "_u _n s web static api graphql ajax privacy terms direct challenge emails session".split())

NOT_OWN_SITE = "website is not the gym's own site"
NO_ANSWER = "site did not answer"
REDIRECTED = "website redirects to another site"
NO_PROFILE = "no Instagram profile linked"
ELSEWHERE = "found on another page, not the listed one"
UNLIKE = "handle does not resemble the name"
BY_DOMAIN = "handle resembles the domain, and the domain the name"


# ───────────────────────────── reading a page ─────────────────────────────

# A link to instagram.com or www.instagram.com and the first part of its path. The host must
# stand on its own: cdninstagram.com, where Instagram keeps its pictures, and m.instagram.com
# are not it. The slash may be written as a page's scripts write it, "\/" or "/".
_PROFILE = re.compile(r"(?<![\w.-])(?:www\.)?instagram\.com(?:/|\\/|\\u002[fF])+([A-Za-z0-9._]{1,30})(?![\w.-])",
                      re.I)


def profiles(markup):
    """The Instagram accounts a page links, in lower case, each once, in the order they first
    appear. Posts, reels, share buttons and the embed script are not accounts."""
    found = []
    for m in _PROFILE.finditer(html.unescape(markup or "")):
        handle = m.group(1).lower().rstrip(".")
        if handle.split(".")[0] in NOT_PROFILES or re.search(r"\.(js|php|html?|css)$", handle):
            continue
        if lib.INSTAGRAM_RE.fullmatch(handle) and handle not in found:
            found.append(handle)
    return found


def host_of(url):
    """The host of a web address in lower case, without a leading www."""
    url = str(url or "").strip()
    if not re.match(r"^[a-z][a-z0-9+.-]*://", url, re.I):
        url = "https://" + url
    return (urlsplit(url).hostname or "").removeprefix("www.")


def same_host(a, b):
    """Whether two addresses are on one site: the same host, with or without www."""
    return bool(host_of(a)) and host_of(a) == host_of(b)


def is_social(url):
    """Whether the address is a page on a social network or a link hub."""
    host = host_of(url)
    return any(host == h or host.endswith("." + h) for h in SOCIAL_HOSTS)


# ───────────────────────────── resemblance ─────────────────────────────

def squash(text):
    """The telling part of a name or handle: folded, the generic words dropped, no spaces."""
    return "".join(w for w in addresses.fold(text).split() if w not in addresses.GENERIC_NAME_WORDS)


def resembles(handle, name):
    """Whether the two share a run of RUN letters or digits once the generic words are gone."""
    a, b = squash(handle), squash(name)
    return any(a[i:i + RUN] in b for i in range(len(a) - RUN + 1)) if len(b) >= RUN else False


# The part of some countries' domains that only says what kind of site it is: kletterwerk.co.uk.
_SECOND_LEVEL = frozenset("co com org net ac edu gov".split())


def domain_words(url):
    """The words of a site's domain without the country ending: kletterwerk-radolfzell.de is
    "kletterwerk radolfzell", scl.cornell.edu is "scl cornell"."""
    labels = host_of(url).split(".")
    if len(labels) > 1:
        labels = labels[:-1]
    if len(labels) > 1 and labels[-1] in _SECOND_LEVEL:
        labels = labels[:-1]
    return " ".join(labels)


def domain_resembles_name(url, name):
    return resembles(domain_words(url), name)


# ───────────────────────────── the verdict ─────────────────────────────

def gyms_to_check(gyms):
    """The gyms the finder looks at: open, with a website, and no handle yet. A closed gym is
    shown nowhere, so its handle would not be either."""
    return [g for g in gyms if g.get("website") and not g.get("instagram") and g.get("state") != lib.CLOSED]


def found_text(where):
    """The sheet's "found" cell: every account with the pages it is on."""
    return "; ".join(f"{handle}: {' '.join(urls)}" for handle, urls in where.items())


def judge(gym, final, pages):
    """One sheet row for a gym: the proposed handle, what was found and why there is or is
    not a yes.

    `final` is where the listed website ended up after any redirect ("" when it did not
    answer) and `pages` the (url, markup) read from it, the listed page first (read_site)."""
    website = gym["website"]
    row = {"id": gym["id"], "import": "", "name": gym["name"], "city": gym["city"],
           "country": gym["country"], "website": website, "handle": "", "found": "", "note": ""}
    if is_social(website):
        own = profiles(website) if host_of(website) == "instagram.com" else []
        row.update(handle=own[0] if len(own) == 1 else "", note=NOT_OWN_SITE)
        return row
    if not pages:
        row["note"] = NO_ANSWER
        return row

    where = {}
    for url, markup in pages:
        for handle in profiles(markup):
            where.setdefault(handle, [])
            if url not in where[handle]:
                where[handle].append(url)
    row["found"] = found_text(where)
    if len(where) == 1:
        row["handle"] = next(iter(where))

    if not same_host(website, final):
        row["note"] = f"{REDIRECTED} ({lib.safe(host_of(final))})"
    elif not where:
        row["note"] = NO_PROFILE
    elif len(where) > 1:
        row["note"] = f"{len(where)} profiles on the pages read"
    elif row["handle"] not in profiles(pages[0][1]):
        row["note"] = ELSEWHERE
    elif resembles(row["handle"], gym["name"]):
        row["import"] = "yes"
    elif domain_resembles_name(website, gym["name"]) and resembles(row["handle"], domain_words(website)):
        row.update(note=BY_DOMAIN, **{"import": "yes"})
    else:
        row["note"] = UNLIKE
    return row


# ───────────────────────────── network ─────────────────────────────

class Cache(addresses.Cache):
    """The address run's cache, except that a page kept empty (the site timed out, refused or
    was down) is fetched again, once per run."""

    def __init__(self, folder):
        super().__init__(folder)
        self.fetched = set()
        self.lock = threading.Lock()

    def page(self, url):
        path = self.page_path(url)
        with self.lock:
            again = url not in self.fetched
            self.fetched.add(url)
        if again and os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                kept = json.load(f)
            if not kept[1]:
                with contextlib.suppress(FileNotFoundError):
                    os.remove(path)
        return super().page(url)


def read_site(url, cache):
    """(where the listed page ended up, its pages): the listed page first, then the contact
    pages it links on the same site. ("", []) when the listed page did not answer."""
    final, markup = cache.page(url)
    if not markup:
        return "", []
    final = final or url
    pages = [(final, markup)]
    for link in addresses.contact_links(final, markup):
        got, more = cache.page(link)
        if more:
            pages.append((got or link, more))
    return final, pages


SHEET_COLUMNS = (("id", "id"), ("import", "IMPORT? (yes to take the handle)"),
                 ("name", "name"), ("city", "city"), ("country", "country"), ("website", "website"),
                 ("handle", "handle (proposed)"), ("found", "found (every profile and the pages it is on)"),
                 ("note", "note"))


def write_sheet(path, rows):
    """The yes rows first, then those with one handle found, then the rest."""
    rows = sorted(rows, key=lambda r: (r["import"] != "yes", not r["handle"], r["country"], r["city"], r["id"]))
    with open(path, "w", newline="", encoding="utf-8-sig") as f:
        out = csv.writer(f)
        out.writerow([title for _, title in SHEET_COLUMNS])
        for r in rows:
            out.writerow([r[key] for key, _ in SHEET_COLUMNS])


def run(base_url, key, cache_dir, sheet_path, limit=None, log=print):
    if os.path.exists(os.path.join(cache_dir, "photon.json")):
        raise SystemExit(f"{cache_dir} is the address run's cache. Give the finder a folder of its own.")
    gyms = gyms_to_check(addresses.read_gyms(base_url, key))
    if limit:
        gyms = gyms[:limit]
    cache = Cache(cache_dir)
    own = [g for g in gyms if not is_social(g["website"])]
    log(f"{len(gyms)} gyms with a website and no handle; sites to read: {len(own)}")
    with ThreadPoolExecutor(max_workers=8) as pool:
        sites = dict(zip((g["id"] for g in own), pool.map(lambda g: read_site(g["website"], cache), own)))
    rows = [judge(g, *sites.get(g["id"], ("", []))) for g in gyms]
    write_sheet(sheet_path, rows)
    yes = sum(1 for r in rows if r["import"] == "yes")
    one = sum(1 for r in rows if r["import"] != "yes" and r["handle"])
    log(f"  {yes:4}  yes\n  {one:4}  one handle found, no yes\n  {len(rows) - yes - one:4}  no handle proposed")
    log(f"wrote {sheet_path}")
    return rows


# ───────────────────────────── taking a reviewed sheet ─────────────────────────────

def plan_take(rows, gyms):
    """What the rows marked yes change in the table: ({gym id: {"instagram": handle}}, log
    lines, problems). Nothing is changed in place, and any problem means the caller must not
    write."""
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
        handle = row.get("handle", "")
        if not handle:
            problems.append(f"{who}: a yes with no handle")
            continue
        if not lib.INSTAGRAM_RE.fullmatch(handle):
            problems.append(f"{who}: {lib.safe(handle)} is not a plain handle "
                            "(the account's name in lower case, no @, no link)")
            continue
        if gym.get("instagram") and gym["instagram"] != handle:
            problems.append(f"{who}: already has another handle ({lib.safe(gym['instagram'])}); "
                            "change it by hand or clear the yes")
            continue
        changes[gym_id] = {} if gym.get("instagram") else {"instagram": handle}
        if changes[gym_id]:
            log.append(f"{who}: instagram = {handle}")
    return {gid: c for gid, c in changes.items() if c}, log, problems


def take(sheet_path, base_url, key, apply=False, log=print):
    rows = addresses.read_sheet(sheet_path)
    gyms = addresses.read_gyms(base_url, key)
    changes, lines, problems = plan_take(rows, gyms)
    for line in lines:
        log(line)
    if problems:
        raise SystemExit("Nothing written.\n  " + "\n  ".join(problems))
    log(f"{len(changes)} gym(s) to change")
    if not apply:
        log("Dry run. Add --apply to write the gyms table.")
        return changes
    written = addresses.write_changes(base_url, key, gyms, changes, log)
    log(f"{written} gym(s) written to the gyms table. The site shows them after its next daily refresh.")
    return changes


def main():
    ap = argparse.ArgumentParser(description="Find gyms' Instagram handles, and take a reviewed sheet of them")
    sub = ap.add_subparsers(dest="command", required=True)
    f = sub.add_parser("find", help="read every gym's website for its Instagram account and write a review sheet")
    f.add_argument("--cache", required=True, help="a folder of the finder's own that keeps every page read")
    f.add_argument("--sheet", required=True, help="the review sheet to write (CSV)")
    f.add_argument("--limit", type=int, help="only the first N gyms, for a trial run")
    t = sub.add_parser("take", help="put the handles of the rows marked yes into the gyms table")
    t.add_argument("sheet", help="the reviewed sheet (CSV)")
    t.add_argument("--apply", action="store_true", help="write the gyms table (default: dry run)")
    args = ap.parse_args()
    base_url, key = addresses.credentials()
    if args.command == "find":
        run(base_url, key, args.cache, args.sheet, args.limit)
    else:
        take(args.sheet, base_url, key, args.apply)


if __name__ == "__main__":
    main()
