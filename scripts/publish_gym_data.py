#!/usr/bin/env python3
"""
Copy the canonical gym list into the two apps that show it.

    python3 scripts/publish_gym_data.py            # write the copies
    python3 scripts/publish_gym_data.py --check    # exit 1 when a copy is stale

WHY
---
The content site's deploy uploads only site/ and the web app bundles only web/, so neither
can read gym-data/ at build time. This writes a copy into each, and both are committed:

    site/lib/gyms.generated.json   every gym, closed ones included (a closed gym keeps its page),
                                   plus `holdSetNames`: the site has no board registry
    web/public/gyms.json           what the map needs; closed gyms left out; null fields dropped;
                                   `boards` only when the gym has one; `state`, on a gym and on
                                   a board, only when it is "reported"

It also writes gym-data/boards.generated.json, the board table of gym_lib as JSON. Nothing
ships it: web/src/gyms/gymData.test.ts reads it to compare that table with the app's registry.

Run it after every edit of gym-data/gyms.json. Nothing runs it automatically:
scripts/tests/test_publish_gym_data.py fails when a committed copy is stale.
"""
import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gym_lib as lib  # noqa: E402

SITE_COPY = os.path.join("site", "lib", "gyms.generated.json")
WEB_COPY = os.path.join("web", "public", "gyms.json")

BOARDS_COPY = os.path.join("gym-data", "boards.generated.json")

# The app copy's keys, in order. A gym with `boards` has a board. A board with a `state` is
# one a climber reported and a board without is confirmed; a gym with a `state` has reported
# boards only.
WEB_KEYS = ("id", "name", "city", "country", "lat", "lng", "website", "led", "state", "boards")

# The site copy still holds ONE board per gym, in four fields on the gym, while
# gym-data/gyms.json and the app copy hold a list. It takes the list in the commit that
# changes the site; until then it is built from the gym's only board.
_ONE_BOARD_KEYS = ("layoutId", "angle", "boardName", "holdSets")


def _one_board(g):
    """The gym as the copies hold it: its fields, then its only board's, or nulls."""
    board = g["boards"][0] if g["boards"] else {}
    return {**{k: g[k] for k in lib.GYM_KEYS if k != "boards"}, **{k: board.get(k) for k in _ONE_BOARD_KEYS}}


def _in_order(gyms):
    """The gyms in id order, or InvalidGyms."""
    lib.render_gyms(gyms)  # validates
    return sorted(gyms, key=lib.id_number)


def _checked(gyms):
    """The gyms in id order, each with one board at most, or InvalidGyms."""
    several = [f"{lib.label(g)}: has {len(g['boards'])} boards, and the site copy holds one per gym"
               for g in _in_order(gyms) if len(g["boards"]) > 1]
    if several:
        raise lib.InvalidGyms(several)
    return [_one_board(g) for g in _in_order(gyms)]


def site_text(gyms):
    """Every record whole, plus the names of its hold sets in the order of `holdSets`."""
    return lib.render_lines([{**g, "holdSetNames": lib.hold_set_names(g["layoutId"], g["holdSets"])}
                             for g in _checked(gyms)])


def _only_reported(record):
    """`record` without its nulls, and without its `state` unless that is "reported"."""
    return {k: v for k, v in record.items() if v is not None and (k != "state" or v == lib.REPORTED)}


def _web_record(g):
    """A gym as the app copy holds it: every board it lists, and no `boards` when it has none."""
    record = _only_reported({k: g[k] for k in WEB_KEYS})
    if record["boards"]:
        record["boards"] = [_only_reported({k: b[k] for k in lib.BOARD_ENTRY_KEYS}) for b in g["boards"]]
    else:
        del record["boards"]
    return record


def web_text(gyms):
    return lib.render_lines([_web_record(g) for g in _in_order(gyms) if g["state"] != lib.CLOSED])


def boards_text():
    return lib.render_lines(lib.boards_table())


def build_outputs(gyms):
    """Every copy as {path relative to the repo root: text}."""
    return {SITE_COPY: site_text(gyms), WEB_COPY: web_text(gyms), BOARDS_COPY: boards_text()}


def stale_copies(outputs, root=lib.REPO_ROOT):
    """The paths whose file on disk differs from a fresh build, or is missing."""
    stale = []
    for rel, text in outputs.items():
        path = os.path.join(root, rel)
        try:
            with open(path, encoding="utf-8") as f:
                current = f.read()
        except FileNotFoundError:
            current = None
        if current != text:
            stale.append(rel)
    return stale


def main():
    ap = argparse.ArgumentParser(description="Copy gym-data/gyms.json into site/ and web/")
    ap.add_argument("--check", action="store_true", help="write nothing; exit 1 when a copy is stale")
    args = ap.parse_args()
    try:
        outputs = build_outputs(lib.load_gyms())
    except lib.InvalidGyms as err:
        raise SystemExit(f"Nothing written. {err}")
    if args.check:
        stale = stale_copies(outputs)
        if stale:
            raise SystemExit("stale: " + ", ".join(stale) + "\nrun python3 scripts/publish_gym_data.py")
        print("every copy is up to date")
        return
    for rel, text in outputs.items():
        lib.write_text_atomic(os.path.join(lib.REPO_ROOT, rel), text)
        print(f"wrote {rel}")


if __name__ == "__main__":
    main()
