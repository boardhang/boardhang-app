#!/usr/bin/env python3
"""
Copy the canonical gym list into the two apps that show it.

    python3 scripts/publish_gym_data.py            # write both copies
    python3 scripts/publish_gym_data.py --check    # exit 1 when a copy is stale

WHY
---
The content site's deploy uploads only site/ and the web app bundles only web/, so neither
can read gym-data/ at build time. This writes a copy into each, and both are committed:

    site/lib/gyms.generated.json   every gym, closed ones included (a closed gym keeps its page)
    web/public/gyms.json           what the map needs; closed gyms left out; null fields dropped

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

# The app copy's keys, in order. A gym with a `layoutId` is a confirmed one.
WEB_KEYS = ("id", "name", "city", "country", "lat", "lng", "website", "led", "layoutId", "angle", "boardName")


def site_text(gyms):
    return lib.render_gyms(gyms)


def web_text(gyms):
    lib.render_gyms(gyms)  # validates
    open_gyms = sorted((g for g in gyms if g["state"] != lib.CLOSED), key=lib.id_number)
    return lib.render_lines([{k: g[k] for k in WEB_KEYS if g[k] is not None} for g in open_gyms])


def build_outputs(gyms):
    """Both copies as {path relative to the repo root: text}."""
    return {SITE_COPY: site_text(gyms), WEB_COPY: web_text(gyms)}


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
        print("both copies are up to date")
        return
    for rel, text in outputs.items():
        lib.write_text_atomic(os.path.join(lib.REPO_ROOT, rel), text)
        print(f"wrote {rel}")


if __name__ == "__main__":
    main()
