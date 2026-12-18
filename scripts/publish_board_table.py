#!/usr/bin/env python3
"""
Copy the scripts' board table (`BOARDS` in scripts/gym_lib.py) where others can read it.

    python3 scripts/publish_board_table.py            # write the copies that changed
    python3 scripts/publish_board_table.py --check    # exit 1 when a copy is stale

WHY
---
The gyms table stores a board as its layout id, angle, hold-set ids and state. The content
site shows board names and hold-set names, and its deploy uploads only site/, so it cannot
import gym_lib. This writes the table as JSON, and both copies are committed:

    site/lib/boards.generated.json   the site's lookup, keyed by layout id: each board's name,
                                     angles, and its hold sets as {id: name}
    gym-data/boards.generated.json   the table as a list of records, one board per line

The board table is code, not gym data, so a copy of it is not a second source of gyms.

Run it after every edit of `BOARDS`. Nothing runs it automatically:
scripts/tests/test_publish_board_table.py fails when a committed copy is stale.
"""
import argparse
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gym_lib as lib  # noqa: E402

BOARDS_COPY = os.path.join("gym-data", "boards.generated.json")
SITE_COPY = os.path.join("site", "lib", "boards.generated.json")


def boards_text():
    return lib.render_lines(lib.boards_table())


def site_text():
    """A JSON object with one board per line, keyed by layout id in rising order, which is
    also the order JavaScript keeps integer-like keys in. Byte-identical for equal input."""
    boards = sorted(lib.BOARDS.values(), key=lambda b: b.layout_id)
    lines = ["{"]
    for i, b in enumerate(boards):
        entry = {"name": b.name, "angles": list(b.angles), "holdSets": {str(k): n for k, n in b.hold_sets}}
        comma = "," if i < len(boards) - 1 else ""
        lines.append(f"{json.dumps(str(b.layout_id))}: {json.dumps(entry, ensure_ascii=False)}{comma}")
    lines.append("}")
    return "\n".join(lines) + "\n"


def build_outputs():
    """Every copy as {path relative to the repo root: text}."""
    return {BOARDS_COPY: boards_text(), SITE_COPY: site_text()}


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
    ap = argparse.ArgumentParser(description="Copy the board table of scripts/gym_lib.py into gym-data/ and site/")
    ap.add_argument("--check", action="store_true", help="write nothing; exit 1 when a copy is stale")
    args = ap.parse_args()
    outputs = build_outputs()
    stale = stale_copies(outputs)
    if not stale:
        print("every copy is up to date")
        return
    if args.check:
        raise SystemExit("stale: " + ", ".join(stale) + "\nrun python3 scripts/publish_board_table.py")
    for rel in stale:
        lib.write_text_atomic(os.path.join(lib.REPO_ROOT, rel), outputs[rel])
        print(f"wrote {rel}")


if __name__ == "__main__":
    main()
