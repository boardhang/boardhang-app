"""What the gym scripts that work on the Supabase `gyms` table (gym_admin.py, confirm_gyms.py,
find_gym_addresses.py, find_gym_instagram.py) say the same way: the dry-run banner, the project
a command is pointed at, counts, a board or a gym's boards in words, and why they need the
service-role key. Nothing here reads or writes anything.
"""
import os
import sys
from urllib.parse import urlsplit

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gym_lib as lib  # noqa: E402

WHY_SERVICE_KEY = "closed gyms are visible only to the service-role key, so the dry run needs it too"
# The two hosted projects, by the first label of their address (CONTEXT.md). The owner's
# shell is set up for production, so a command that stores or deletes files says in words
# which one it is pointed at.
PROJECTS = {"wfgabizrlttwgmbavxuh": "PRODUCTION", "okrkgbzmdrmsfgctsari": "dev"}


def name_project(base_url):
    """Print the Supabase project a command is pointed at, as its first line."""
    host = urlsplit(base_url).hostname or str(base_url)
    known = PROJECTS.get(host.split(".")[0], "not a project this script knows")
    print(f"Supabase project: {lib.safe(host)} ({known})")


def banner(apply, what):
    """The first line of a command that can write: a dry run, or what is being written."""
    print("DRY RUN: nothing will be written (pass --apply to write)." if not apply else f"APPLY: {what}.")


def count(n, word):
    return f"{n} {word}" + ("" if n == 1 else "s")


def describe(layout_id, angle, hold_sets):
    """A board as words: `MoonBoard 2024 at 40°, Hold Set D (5), Hold Set E (6)`. Never raises,
    whatever the row holds, and nothing it prints can carry a control character."""
    if layout_id is None and angle is None:
        return "no board"
    board = lib.board_by_layout_id(layout_id)
    name = board.name if board else f"layout {lib.safe(layout_id)} (not a board the app has)"
    if hold_sets is None:
        sets = "hold sets not known"
    elif not isinstance(hold_sets, list) or not hold_sets:
        sets = f"hold sets {lib.safe(hold_sets)}" if hold_sets else "no hold sets"
    else:
        own = dict(board.hold_sets) if board else {}
        sets = ", ".join(f"{own[i]} ({i})" if isinstance(i, int) and i in own else f"hold set {lib.safe(i)}"
                         for i in hold_sets)
    return f"{name} at {lib.safe(angle)}°, {sets}"


def describe_row(row):
    """The board of a `gym_reports` row, or of one entry of a gym's `boards`, as words."""
    return describe(row.get("layout_id"), row.get("angle"), row.get("hold_sets"))


def describe_boards(boards):
    """Every board of a `gyms` row (or of a flag's `listed_boards`) as words, `; ` between
    them, and `no board` for an empty list. In a list that holds a confirmed board, a board a
    climber reported says so: `MoonBoard Masters 2017 at 25°, hold sets not known (reported)`.
    Never raises, whatever the row holds."""
    if not isinstance(boards, list):
        return f"boards {lib.safe(boards)}"
    if not boards:
        return "no board"
    entries = [b for b in boards if isinstance(b, dict)]
    mixed = any(b.get("state") == lib.CONFIRMED for b in entries)
    words = []
    for b in boards:
        if not isinstance(b, dict):
            words.append(f"board {lib.safe(b)}")
            continue
        aside = " (reported)" if mixed and b.get("state") == lib.REPORTED else ""
        words.append(describe_row(b) + aside)
    return "; ".join(words)
