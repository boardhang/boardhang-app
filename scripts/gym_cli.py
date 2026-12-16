"""What the gym scripts that work on the Supabase `gyms` table (sync_gyms.py, gym_admin.py,
confirm_gyms.py) say the same way: the dry-run banner, counts, a setup in words, and why they
need the service-role key. Nothing here reads or writes anything.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gym_lib as lib  # noqa: E402

WHY_SERVICE_KEY = "closed gyms are visible only to the service-role key, so the dry run needs it too"


def banner(apply, what):
    """The first line of a command that can write: a dry run, or what is being written."""
    print("DRY RUN: nothing will be written (pass --apply to write)." if not apply else f"APPLY: {what}.")


def count(n, word):
    return f"{n} {word}" + ("" if n == 1 else "s")


def describe(layout_id, angle, hold_sets):
    """A setup as words: `MoonBoard 2024 at 40°, Hold Set D (5), Hold Set E (6)`. Never raises,
    whatever the row holds, and nothing it prints can carry a control character."""
    if layout_id is None and angle is None:
        return "no setup"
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
    """The setup of a `gyms` or `gym_reports` row, as words."""
    return describe(row.get("layout_id"), row.get("angle"), row.get("hold_sets"))
