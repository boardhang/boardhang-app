#!/usr/bin/env python3
"""
The owner's tool for gyms, their states and boards, their photos, climbers' reports and flags
(the Supabase tables `gyms`, `gym_photos`, `gym_reports`, `gym_flags` and
`gym_report_settings`, and the Storage bucket `gym-photos`).

  Look
    python3 scripts/gym_admin.py flags                    # open flags, grouped by gym
    python3 scripts/gym_admin.py reports [--limit N]      # recent reports, and today's use of the limits

  Add a gym
    python3 scripts/gym_admin.py add-gym --name NAME --country COUNTRY --city CITY --lat LAT --lng LNG
                                         [--address TEXT] [--website URL] [--instagram HANDLE] [--led yes|no]
                                                          # a new gym, unconfirmed, with no board

  Change one gym (GYM is an id such as gym-0042)
    python3 scripts/gym_admin.py add-board GYM --board 2024 --angle 40 [--hold-sets 5,6,7]
                                                          # add a confirmed board, or confirm a listed one
    python3 scripts/gym_admin.py remove-board GYM --board 2024 --angle 40
                                                          # take one board off the gym
    python3 scripts/gym_admin.py promote GYM [--board B --angle A]
                                                          # a climber's report is right: that board is confirmed
    python3 scripts/gym_admin.py undo GYM [--board B --angle A]
                                                          # take back a climber's report: that board comes off
    python3 scripts/gym_admin.py close GYM                # the gym is gone: no board, hidden
    python3 scripts/gym_admin.py reopen GYM               # closed -> unconfirmed
    python3 scripts/gym_admin.py resolve GYM              # mark the gym's open flags as dealt with

  A gym's photos (NAME is a stored name such as 0123456789abcdef.jpg, as `photos` prints it)
    python3 scripts/gym_admin.py photos [GYM]             # the photos in the order shown, with their addresses
    python3 scripts/gym_admin.py photos --orphans         # files no row lists, and rows whose file is missing
    python3 scripts/gym_admin.py add-photo GYM FILE --alt TEXT [--credit TEXT] [--lead]
                                                          # the dry run prepares the file; --apply adds it
    python3 scripts/gym_admin.py remove-photo GYM NAME    # take a photo down: its row and its file

  Clear a burst of junk
    python3 scripts/gym_admin.py undo --since TIME [--device ID] [--user ID] [--further]
    python3 scripts/gym_admin.py undo --device ID
    python3 scripts/gym_admin.py undo --user ID

  Stop and start intake
    python3 scripts/gym_admin.py pause  [--reports] [--flags]    # neither flag means both
    python3 scripts/gym_admin.py resume [--reports] [--flags]

Every command that changes something is a DRY RUN until you add --apply: it reads the tables,
says what it would do and writes nothing.

A GYM LISTS EVERY BOARD IT HAS
------------------------------
A board is a board type at an angle, with its hold sets when known, and is either reported
(a climber sent it in) or confirmed (you checked it). The same board type at two angles is two
boards: that is how a wall that tilts is listed. The gym's state follows from its boards: no
board is unconfirmed, boards with none confirmed is reported, at least one confirmed board is
confirmed. --board takes 2016, Masters 2017, Masters 2019, 2024, Mini 2020 or Mini 2025.

WHAT EACH CHANGE DOES
---------------------
  add-gym       Adds a gym to the table, unconfirmed and with no board. Its id is the one after
                the highest the table holds, closed gyms included, so no id is ever used twice.
                Its address on the site, /gyms/COUNTRY/CITY/NAME, is made from the country,
                the city and the name as they are typed, and is frozen from then on: a second
                gym with that address in the same city gets -2, -3 and so on. The dry run
                shows the id and the address, and says when the gym is the first in its city
                or country, which is how a misspelt place shows. Refused, before anything is
                read, for a blank name, country or city, a pin out of range, at 0, 0 or with
                more than seven decimals, a website that is not an http:// or https:// address,
                and an Instagram handle that is not the bare account name in lower case.
                Once it is in, correct the name, place, pin, address, website or handle in
                the Supabase table editor; give it a board with add-board.
  add-board     Adds a confirmed board to the gym. When the gym already lists that board at
                that angle, it confirms that one instead. --hold-sets takes the board's
                hold-set ids, or `unknown`. Left out, a listed board keeps its hold sets and a
                new one has them "not known". Refused for a board and angle the app has no
                catalog for, and for a closed gym.
  remove-board  Takes one board off the gym, reported or confirmed. The report log is left as
                it is: to take back a climber's report, use `undo`.
                To change a board's type or angle: add-board the right one, then remove-board
                the wrong one, so the gym is never without a board in between.
  promote       A reported board becomes confirmed as the climber reported it. The board may
                be left out when the gym has exactly one reported board.
  undo          A reported board comes off the gym, and the gym's live rows in the report log
                for that board type, at any angle and applied or not, are marked voided, so any
                device can report it again. The log rows are kept. The board may be left out
                when the gym has exactly one reported board. Refused for a confirmed board:
                take that off with `remove-board`. A report of that board type that lost to
                the undone one while this ran is voided too.
                The bulk form takes every board that is still reported and whose newest
                applied report falls in the window (and came from the device or the account,
                when given; and added a board to a gym that already listed one, with
                --further), whatever else the gym lists, and undoes them all. A board you
                have promoted since is left alone. So is a board whose matching report is not
                its newest applied one (a leftover of an undo that stopped halfway, on a gym
                where that board type was reported again since): only that stale log row is
                voided, and the output says so.
  close         The gym is closed and lists no board: no key but the service role's can read
                it, so it leaves the map. Its photos stay in the list and the bucket, and its
                page shows none while it is closed.
  reopen        A closed gym returns to unconfirmed, and its report log rows are voided so that
                anyone can report it afresh. Its page shows its photos again.
  resolve       The gym's open flags are marked resolved. The gym is not changed: act on a flag
                with add-board, remove-board, promote, undo or close first, then resolve.
  pause         Reports, flags or both are refused until `resume`.

`set` is retired: with several boards per gym it no longer says what happens to the others.
Running it prints the commands above that replace it and changes nothing.

A GYM'S PHOTOS
--------------
A photo is a file in the public bucket `gym-photos` and a row of `gym_photos` that says which
gym it is of, how it is described (--alt), whose it is (--credit, left out for our own) and
where it comes in the gym's order. The file is stored under a name made from its content, so
the same file always gets the same name and a name never comes to hold another picture.

Only a photo we took, or one whose owner has said we may show it, is added. A photo that is
not ours carries a credit. A photo in which a person can be recognised is left out unless
they have agreed.

Every photo command says in its first line which Supabase project it is pointed at.

  add-photo     Without --apply it PREPARES the file and uploads nothing: the picture is
                turned upright, made at most 2000 pixels on its long side, and everything
                that is not the picture is taken out (where and when it was taken, the camera,
                previews, captions). It writes the prepared copy to a folder of its own
                outside this repository, and prints the copy's path and the command that
                uploads exactly that copy. Open the copy and look at it before you run that
                command. A photo off a phone that needs turning or shrinking is re-made by
                scripts/gym_photo_prepare.swift, which needs a Mac.
                With --apply it uploads the file as it is and then adds the row. It refuses a
                file that would still need preparing, so what you looked at is what is
                uploaded. The photo goes after the gym's last one, or before its first with
                --lead. Refused for a gym the table lacks, a closed gym, a blank --alt or
                --credit, and a file that is not a clean photo. A photo the gym already has
                is reported and nothing is written. When the gym lists the photo and the
                bucket has lost its file, only the file is stored again: the row stays as
                it is, and this works for a closed gym too.
                If it stops after the upload and before the row, run the same command again:
                it finds the file in the bucket, checks it against its name and adds the row.
  remove-photo  Deletes the photo's row and then its file, by the gym and the stored name
                alone, so it also removes a row whose file is gone and a file no row lists.
                Run again after a stop, it finishes. Allowed for a closed gym. The file's
                address can go on answering for a while and the gym's page shows the photo
                until it is next rebuilt: see "Take a photo down" in docs/gym-directory.md.
  photos        Lists a gym's photos (or every gym's) in the order the page shows them, each
                with its stored name, description, credit and address. With --orphans it
                compares the whole bucket with the whole list, names every file no row
                lists and every row whose file is missing, says how to clear each, and
                exits with status 1 when it found any.

A description, a credit or a place in the order is corrected in the Supabase table editor,
as a gym's name is. The table refuses a changed gym or path: remove the photo and add it again.

TIME is a date or a date and time, read as UTC unless it carries an offset
(2026-12-14, 2026-12-14T09:30, 2026-12-14T10:30+01:00), or a span back from now (90m, 3h, 2d).

The `gyms` table is the only place gym data lives (docs/gym-directory.md). The site reads it
and refreshes once a day, so nothing else needs running after a change here. A photo change
shows when the gym's page is next rebuilt, which can take two days.

A change to a gym writes the gym's whole list of boards, and only if the gym is still as this
script read it: every write to a gym changes its `updated_at`, a climber's report included, and
the update is sent with the `updated_at` that was read. A report that lands in between is not
overwritten, the command says so, and you run it again.

Needs SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY, the dry run and the listings too: closed
gyms, the photo list, the logs and the switch are invisible to any other key.
"""
import argparse
import datetime
import os
import re
import shlex
import sys
import tempfile
import uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import catalog_lib as rest  # noqa: E402
import gym_lib as lib  # noqa: E402
import gym_photo_lib as photo  # noqa: E402
from gym_cli import banner, count, describe, describe_boards, describe_row, name_project  # noqa: E402
from gym_lib import safe  # noqa: E402

GYMS, REPORTS, FLAGS, SETTINGS = "gyms", "gym_reports", "gym_flags", "gym_report_settings"
PHOTOS = "gym_photos"
GYM_COLUMNS = ("id", "name", "city", "country", "state", "boards", "updated_at")
PHOTO_COLUMNS = ("id", "gym_id", "path", "alt", "credit", "position")
# The daily ceilings the report and flag functions enforce across all devices, and the one for
# boards added to a gym that already lists one, across all accounts.
REPORT_LIMIT = FLAG_LIMIT = 200
FURTHER_LIMIT = 20
CHUNK = 100       # ids per `in.()` filter
DEFAULT_RECENT = 30
KEEP = object()   # "hold sets not given": a listed board keeps its own, a new one has none known

# How the app starts the note of a flag that says "this gym has a board it does not list".
# Such a flag asks for a board to be added, not for a listed one to be corrected, and `flags`
# lists it under its own heading. The app's wording, kept in step by hand.
ADDITION_PREFIX = "This gym also has this board."

# Longer than gym_cli.WHY_SERVICE_KEY: this tool reads the logs and the switch as well.
WHY_SERVICE_KEY = ("closed gyms, the report and flag logs and the pause switch are visible only to the "
                   "service-role key, so the dry run needs it too")
NEXT = "The site reads the gyms table and shows this after its next daily refresh: nothing else to run."
PHOTO_NEXT = ("The gym's page shows this when it is next rebuilt. A rebuild starts with the first visit "
              "after the page's day ends, so allow up to two days: nothing else to run.")
PHOTO_RULES = (
    "Before you apply, open the prepared copy and look at it:\n"
    "  - Only a photo we took, or one whose owner has said we may show it.\n"
    "  - A photo that is not ours carries a credit (--credit).\n"
    "  - No person who can be recognised, unless they have agreed.")
RETIRED_SET = (
    "`set` is retired: nothing was read and nothing was written.\n"
    "A gym lists every board it has, so \"set the gym's board\" no longer says what happens to the others. Use:\n"
    "  add-board GYM --board B --angle A [--hold-sets IDS]    add a confirmed board, confirm a listed one,\n"
    "                                                         or correct its hold sets\n"
    "  remove-board GYM --board B --angle A                   take one board off\n"
    "To change a board's type or angle: add-board the right one, then remove-board the wrong one.")

_GYM_ID_RE = re.compile(r"\Agym-[0-9]{4,}\Z")  # `[0-9]`: `\d` also takes other scripts' digits
_SPAN_RE = re.compile(r"\A(\d+)\s*(m|min|h|d)\Z")


def now():
    """The time, in UTC. Its own function so that tests can hold it still."""
    return datetime.datetime.now(datetime.timezone.utc)


# ── text ──────────────────────────────────────────────────────────────────────────────

def parse_time(text):
    """A timestamp as PostgREST returns it, or as the owner types it, as an aware UTC time.
    One without an offset is read as UTC. ValueError when it is not a time."""
    text = str(text).strip()
    # Postgres drops trailing zeros from the fraction (".12345"); pad it to what every Python reads.
    text = re.sub(r"\.(\d{1,6})\d*", lambda m: "." + m.group(1).ljust(6, "0"), text, count=1)
    if text[-1:] in ("Z", "z"):
        text = text[:-1] + "+00:00"
    when = datetime.datetime.fromisoformat(text)
    if when.tzinfo is None:
        when = when.replace(tzinfo=datetime.timezone.utc)
    return when.astimezone(datetime.timezone.utc)


def parse_since(text, at):
    """--since as a UTC time: a date or date and time, or a span back from `at` (90m, 3h, 2d)."""
    text = str(text or "").strip()
    span = _SPAN_RE.match(text.lower())
    if span:
        unit = {"m": "minutes", "min": "minutes", "h": "hours", "d": "days"}[span.group(2)]
        return at - datetime.timedelta(**{unit: int(span.group(1))})
    try:
        return parse_time(text)
    except (ValueError, IndexError):
        raise ValueError(f"{text!r} is not a time: give a date (2026-12-14), a date and time "
                         f"(2026-12-14T09:30, read as UTC) or a span back from now (90m, 3h, 2d)") from None


def age(stamp, at):
    """How long before `at` a stored timestamp is: `just now`, `30 min ago`, `5 h ago`, `2 d ago`."""
    try:
        seconds = (at - parse_time(stamp)).total_seconds()
    except (ValueError, TypeError, IndexError):
        return "time not known"
    if seconds < 60:
        return "just now"
    if seconds < 3600:
        return f"{int(seconds // 60)} min ago"
    if seconds < 86400:
        return f"{int(seconds // 3600)} h ago"
    return f"{int(seconds // 86400)} d ago"


def utc(when):
    return when.strftime("%Y-%m-%d %H:%M UTC")


def label(row):
    return f"{safe(row['id'])} ({safe(row.get('name'))}, {safe(row.get('city'))})"


def board_at(layout_id, angle):
    """A board type at an angle, without its hold sets: `MoonBoard 2024 at 40°`. Never raises."""
    return f"{lib.board_name(layout_id) or f'layout {safe(layout_id)}'} at {safe(angle)}°"


# ── a gym's boards ────────────────────────────────────────────────────────────────────

def readable_boards(row):
    """The row's `boards` when every entry is one the table can hold and this script can work
    with (`lib.is_row_board`). None otherwise. A board whose hold sets include an id its board
    does not have is readable: a climber's report can put one on a gym."""
    boards = row.get("boards")
    if not isinstance(boards, list) or not all(lib.is_row_board(b) for b in boards):
        return None
    return boards


def boards_of(row):
    """The row's boards, or exit. Every change here writes the gym's whole list, so a list this
    script cannot read is never rewritten."""
    boards = readable_boards(row)
    if boards is None:
        sys.exit(f"REFUSING: {label(row)} holds boards this script cannot read ({safe(row.get('boards'))}). "
                 f"Nothing written.")
    return boards


def find_board(boards, layout_id, angle):
    """The entry with this board and angle, or None."""
    return next((b for b in boards if b["layout_id"] == layout_id and b["angle"] == angle), None)


def in_order(boards):
    """The entries in the one order of the list: layout id rising, then angle falling."""
    return sorted(boards, key=lambda b: lib.board_order(b["layout_id"], b["angle"]))


def state_of(boards):
    """The state a gym that is not closed has with these boards."""
    if not boards:
        return lib.UNCONFIRMED
    return lib.CONFIRMED if any(b["state"] == lib.CONFIRMED for b in boards) else lib.REPORTED


def as_confirmed(entry):
    """A listed entry as the owner confirms it: its hold sets without any id its board does
    not have (not known when none is left), and the status confirmed."""
    return dict(entry, hold_sets=lib.known_hold_sets(entry["layout_id"], entry["hold_sets"]), state=lib.CONFIRMED)


def with_board(boards, layout_id, angle, hold_sets=KEEP):
    """`boards` after `add-board`: the listed entry with this board and angle confirmed, or a
    new confirmed entry in its place in the order. `hold_sets` KEEP keeps a listed entry's hold
    sets, those that are the board's own, and leaves a new entry's not known. The list given is
    not changed."""
    listed = find_board(boards, layout_id, angle)
    entry = {"layout_id": layout_id, "angle": angle, "hold_sets": None, "state": lib.CONFIRMED}
    if hold_sets is not KEEP:
        entry["hold_sets"] = hold_sets
    elif listed:
        entry = as_confirmed(listed)
    return in_order([b for b in boards if b is not listed] + [entry])


def without_boards(boards, entries):
    """`boards` without the entries given (matched by board and angle)."""
    gone = {(e["layout_id"], e["angle"]) for e in entries}
    return [b for b in boards if (b["layout_id"], b["angle"]) not in gone]


def named_board(args):
    """--board and --angle as (layout id, angle, the board's name), or None when neither was
    given. Exits on half a pair and on a board or angle the app lacks."""
    if args.board is None and args.angle is None:
        return None
    try:
        return lib.parse_setup(args.board, args.angle)
    except ValueError as err:
        sys.exit(f"REFUSING: {err}. Nothing read, nothing written.")


# ── reads ─────────────────────────────────────────────────────────────────────────────

def credentials():
    return rest.read_service_credentials(WHY_SERVICE_KEY)


def check_gym_id(gym_id):
    """Exit unless `gym_id` has the form of a gym id. It goes into request filters."""
    if not _GYM_ID_RE.match(str(gym_id)):
        sys.exit(f"{gym_id!r} is not a gym id (they look like gym-0042).")
    return gym_id


def read_gym(base_url, key, gym_id):
    rows = rest.table_rows(base_url, key, GYMS, columns=GYM_COLUMNS, filters=[("id", "eq", gym_id)])
    if not rows:
        sys.exit(f"No gym {gym_id} in the gyms table. A new gym is added with `gym_admin.py add-gym`.")
    return rows[0]


def rows_in(base_url, key, table, column, values, columns=None, filters=()):
    """The rows of `table` whose `column` is one of `values`, asked for a chunk at a time."""
    values = sorted(set(values))
    rows = []
    for start in range(0, len(values), CHUNK):
        rows += rest.table_rows(base_url, key, table, columns=columns,
                                filters=[(column, "in", values[start:start + CHUNK]), *filters])
    return rows


def gyms_by_id(base_url, key, gym_ids):
    return {g["id"]: g for g in rows_in(base_url, key, GYMS, "id", gym_ids, columns=GYM_COLUMNS)}


def live_log_rows(base_url, key, gym_ids):
    """The report log rows of these gyms that are not voided, applied or not."""
    return rows_in(base_url, key, REPORTS, "gym_id", gym_ids,
                   columns=("id", "gym_id", "device_id", "layout_id", "angle", "applied", "created_at"),
                   filters=[("voided", "is", False)])


def by_board_type(log_rows):
    """Log rows grouped by (gym id, layout id). An undo works per board type, because a report
    of a listed type at another angle is answered "already listed" and logged too."""
    grouped = {}
    for r in log_rows:
        grouped.setdefault((r["gym_id"], r["layout_id"]), []).append(r)
    return grouped


def log_order(row):
    """Where a report log row falls among a gym's rows: by its time, then by its id."""
    try:
        when = parse_time(row.get("created_at"))
    except (ValueError, TypeError, IndexError):
        when = datetime.datetime.min.replace(tzinfo=datetime.timezone.utc)
    return when, row["id"]


def open_flags(base_url, key, gym_id=None):
    filters = [("resolved", "is", False)] + ([("gym_id", "eq", gym_id)] if gym_id else [])
    return rest.table_rows(base_url, key, FLAGS, filters=filters)


def read_settings(base_url, key):
    """The one settings row. Read directly: its key is a boolean, which keyset paging refuses."""
    url = rest.table_url(base_url, SETTINGS, [("id", "is", True)], select=("id", "reports_open", "flags_open"))
    rows, _ = rest.sb_request(url, key)
    if not rows:
        sys.exit(f"The {SETTINGS} table has no row: the migration seeds one. Nothing read further, nothing written.")
    return rows[0]


def usage_lines(base_url, key, at):
    """The last 24 hours' use of the limits, and whether intake is open."""
    since = [("created_at", "gte", (at - datetime.timedelta(hours=24)).isoformat())]
    reports, flags, further = (
        len(rest.table_rows(base_url, key, table, columns=("id",), filters=since + extra))
        for table, extra in ((REPORTS, []), (FLAGS, []), (REPORTS, [("further", "is", True)])))
    lines = [f"Last 24 hours: {reports} of {REPORT_LIMIT} reports, {flags} of {FLAG_LIMIT} flags.",
             f"Boards added to a gym that already listed one: {further} of {FURTHER_LIMIT}."]
    for n, limit, what in ((reports, REPORT_LIMIT, "reports"), (flags, FLAG_LIMIT, "flags"),
                           (further, FURTHER_LIMIT, "boards for a gym that lists one")):
        if n >= limit:
            # Every row of the last 24 hours counts, voided or resolved, so no command frees it.
            advice = ("Resolving flags does not free the limit. If this is junk: pause --flags."
                      if what == "flags" else
                      "Undoing reports does not free the limit. If this is junk: pause, then undo --since "
                      "to take the boards off.")
            lines.append(f"LIMIT REACHED: further {what} are refused until older ones pass 24 hours. {advice}")
    settings = read_settings(base_url, key)
    lines.append(switch_line(settings))
    return lines


def switch_line(settings):
    word = lambda is_open: "open" if is_open else "PAUSED"  # noqa: E731
    return f"Reports are {word(settings.get('reports_open'))}, flags are {word(settings.get('flags_open'))}."


# ── writes ────────────────────────────────────────────────────────────────────────────

def as_read(row):
    """Filters that hold only while the gym is as `row` was read: its id, and `updated_at`
    exactly as it came back. The table changes `updated_at` on every write to the row, a
    climber's report and a table-editor edit included, so an update behind these cannot land
    on a gym anyone changed in between. An equality, not "no later than": the value is the start of
    the writing transaction, which is not always later than the one before."""
    return [("id", "eq", row["id"]), ("updated_at", "eq", row["updated_at"])]


def update_gym(base_url, key, row, boards, closed=False):
    """Write the gym's whole list of boards, in order, with the state it implies (`closed`
    for a gym being closed), if the gym is still as read. Returns the row as written, whose
    `updated_at` is what a further write must be sent with, or None when the gym changed
    underneath. Only `state` and `boards` are ever sent."""
    changes = {"state": lib.CLOSED if closed else state_of(boards), "boards": in_order(boards)}
    written = rest.sb_patch(base_url, key, GYMS, as_read(row), changes, returning=True)
    if written:
        return written[0]
    # No row matched. The gym changed since it was read, or this very request landed and was
    # sent again because its answer was lost: the first attempt changed `updated_at`, so the
    # second finds nothing. Read the gym once more: one that holds what was sent is written.
    now = rest.table_rows(base_url, key, GYMS, columns=GYM_COLUMNS, filters=[("id", "eq", row["id"])])
    if now and all(now[0].get(column) == value for column, value in changes.items()):
        return now[0]
    return None


def changed_underneath(row):
    return (f"{row['id']} changed while this ran: a climber's report or another change got in first. "
            f"That gym was not written; look again and re-run.")


def void_log_rows(base_url, key, ids):
    """Mark these report log rows voided, by id, so a report made after they were read is not
    swept up. Returns how many were marked."""
    ids, done = sorted(ids), 0
    for start in range(0, len(ids), CHUNK):
        done += len(rest.sb_patch(base_url, key, REPORTS,
                                  [("id", "in", ids[start:start + CHUNK]), ("voided", "is", False)],
                                  {"voided": True}, returning=True))
    return done


def flags_reminder(base_url, key, gym_id):
    n = len(open_flags(base_url, key, gym_id))
    if n:
        print(f"{gym_id} has {count(n, 'open flag')}: when dealt with, "
              f"python3 scripts/gym_admin.py resolve {gym_id} --apply")


def print_change(verb, row, what, after, closed=False):
    """One gym's change: what is done, then what the gym lists before and after."""
    def listing(state, boards):
        return f"{safe(state)}" + (f": {describe_boards(boards)}" if boards else "")
    print(f"{verb}  {label(row)}: {what}")
    print(f"    was {listing(row['state'], row.get('boards'))}")
    print(f"    now {listing(lib.CLOSED if closed else state_of(after), in_order(after))}")


# ── photos: what the commands share ───────────────────────────────────────────────────

def photo_order(row):
    """A gym's photos are shown lowest position first, ties by id."""
    return row["position"], row["id"]


def photos_of(base_url, key, gym_id=None):
    """The photo rows of one gym, in the order shown, or of every gym when none is given."""
    filters = [] if gym_id is None else [("gym_id", "eq", gym_id)]
    return sorted(rest.table_rows(base_url, key, PHOTOS, columns=PHOTO_COLUMNS, filters=filters), key=photo_order)


def photo_address(base_url, path):
    """Where anyone can fetch a stored photo."""
    return f"{base_url}/storage/v1/object/public/{photo.BUCKET}/{path}"


def photos_line(base_url, key, gym_id, what):
    """For `close` and `reopen`: how many photos the gym has and what happens to them.
    Prints nothing for a gym without photos."""
    n = len(photos_of(base_url, key, gym_id))
    if n:
        print(f"{gym_id} has {count(n, 'photo')}, {what}")


def store_photo(base_url, key, row, data):
    """Add one photo: upload the file, then insert its row (`row` holds gym_id, path, alt,
    credit and position). In that order a run that stops halfway leaves a file no row lists,
    which the site does not show, and the same call finishes the work: the upload answers
    that the name is taken, the stored file is fetched and checked against its name, and the
    row is inserted. Exits, changing nothing, when the stored file is not the one its name
    says. Returns True when the file was already in the bucket."""
    path = row["path"]
    answer = rest.storage_upload(base_url, key, photo.BUCKET, path, data, photo.MIME_TYPE, photo.CACHE_SECONDS)
    if answer == "exists":
        check_stored(row["gym_id"], path, rest.storage_fetch(base_url, key, photo.BUCKET, path))
    rest.sb_insert(base_url, key, PHOTOS, [row])
    return answer == "exists"


def check_stored(gym_id, path, stored):
    """Exit, changing nothing, unless `stored`, the bytes the bucket gave for `path` (None for
    no file), are the file the name says."""
    if stored is None:
        sys.exit(f"REFUSING: the bucket says it holds a file at {path}, and it could not be read back. Nothing "
                 "was changed. Run the same command again.")
    if not photo.matches_name(stored, path):
        sys.exit(f"REFUSING: the bucket already holds a file at {path} and it does not match its name: its "
                 f"content is another file's. Nothing was changed. Take it out with `gym_admin.py remove-photo "
                 f"{gym_id} {path.rsplit('/', 1)[-1]} --apply`, then add the photo again.")


def is_photo_path(path):
    """Whether `path` is one this tool stores a photo at: a gym's id, a slash, a stored name."""
    gym_id, slash, name = path.partition("/")
    return bool(slash and photo.GYM_ID_RE.fullmatch(gym_id) and photo.NAME_RE.fullmatch(name))


def prepared_copy_folder():
    """A new folder of the owner's own (no one else can read it) for the copy a dry run of
    `add-photo` prepares, under the system's temporary folder."""
    return tempfile.mkdtemp(prefix="boardhang-gym-photo-")


def inside_repo(path):
    repo, path = os.path.realpath(lib.REPO_ROOT), os.path.realpath(path)
    return os.path.commonpath([repo, path]) == repo


# ── flags, reports ────────────────────────────────────────────────────────────────────

def is_addition(flag):
    """Whether a flag asks for a board to be added (its note starts with the app's sentence
    for that) and not for a listed one to be corrected."""
    return str(flag.get("note") or "").startswith(ADDITION_PREFIX)


def print_flags(flags, gyms, at, adding):
    """One heading's flags, grouped by gym, the gym with the most first."""
    by_gym = {}
    for f in flags:
        by_gym.setdefault(f["gym_id"], []).append(f)
    for gym_id in sorted(by_gym, key=lambda g: (-len(by_gym[g]), lib.id_number({"id": g}))):
        gym = gyms.get(gym_id)
        print()
        if gym is None:
            print(f"{safe(gym_id)} (not in the gyms table): {count(len(by_gym[gym_id]), 'open flag')}")
            now_listed = None
        else:
            now_listed = gym.get("boards")
            print(f"{label(gym)}: {count(len(by_gym[gym_id]), 'open flag')}")
            print(f"  now {safe(gym.get('state'))}" + (f": {describe_boards(now_listed)}" if now_listed else ""))
        for f in sorted(by_gym[gym_id], key=lambda f: f["id"], reverse=True):
            suggested = (f.get("suggested_layout_id"), f.get("suggested_angle"), f.get("suggested_hold_sets"))
            if suggested[0] is None and suggested[1] is None:
                says = "names no board" if adding else "no suggestion"
            else:
                says = f"{'add' if adding else 'suggests'} {describe(*suggested)}"
            about = (f.get("about_layout_id"), f.get("about_angle"))
            about = "" if about == (None, None) else f"about {board_at(*about)}: "
            print(f"  #{f['id']}  {age(f.get('created_at'), at)}  {about}{says}")
            if f.get("listed_boards") != now_listed:
                print(f"      listed then: {describe_boards(f.get('listed_boards'))}")
            if f.get("note"):
                print(f'      note: "{safe(f["note"])}"')
            print(f"      device {safe(f.get('device_id'))}" + ("  (signed in)" if f.get("user_id") else ""))


def cmd_flags(args):
    base_url, key = credentials()
    at = now()
    flags = open_flags(base_url, key)
    if not flags:
        print("No open flags.")
    else:
        gyms = gyms_by_id(base_url, key, {f["gym_id"] for f in flags})
        print(f"{count(len(flags), 'open flag')} on {count(len({f['gym_id'] for f in flags}), 'gym')}.")
        corrections = [f for f in flags if not is_addition(f)]
        additions = [f for f in flags if is_addition(f)]
        if corrections:
            print(f"\nSOMETHING LISTED IS NOT RIGHT ({len(corrections)})")
            print_flags(corrections, gyms, at, adding=False)
        if additions:
            print(f"\nA BOARD TO ADD ({len(additions)}): the gym has a board it does not list. "
                  f"Add one with add-board GYM --board … --angle …")
            print_flags(additions, gyms, at, adding=True)
        print("\nAct with add-board, remove-board, promote, undo or close; then `resolve GYM --apply` marks a "
              "gym's flags dealt with.")
    print()
    for line in usage_lines(base_url, key, at):
        print(line)


def cmd_reports(args):
    base_url, key = credentials()
    at = now()
    if args.limit < 1:
        sys.exit("--limit must be at least 1.")
    url = rest.table_url(base_url, REPORTS, order="id.desc", limit=args.limit)
    recent, _ = rest.sb_request(url, key)
    recent = recent or []
    if not recent:
        print("No reports yet.")
    else:
        gyms = gyms_by_id(base_url, key, {r["gym_id"] for r in recent})
        print(f"The {count(len(recent), 'most recent report')}, newest first:")
        for r in recent:
            gym = gyms.get(r["gym_id"])
            who = label(gym) if gym else f"{safe(r['gym_id'])} (not in the gyms table)"
            if r.get("applied"):
                outcome = ("applied, added to a gym that listed a board" if r.get("further") else "applied") \
                    + (", undone since" if r.get("voided") else "")
            else:
                outcome = ("not applied (the gym already listed that board type)"
                           + (", voided" if r.get("voided") else ""))
            print(f"  #{r['id']}  {age(r.get('created_at'), at)}  {who}: {describe_row(r)}  [{outcome}]  "
                  f"device {safe(r.get('device_id'))}"
                  + (f"  (signed in, account {safe(r['user_id'])})" if r.get("user_id") else "  (not signed in)"))
    print()
    for line in usage_lines(base_url, key, at):
        print(line)


# ── add-board, remove-board, promote ──────────────────────────────────────────────────

def parse_hold_sets(text, layout_id):
    """--hold-sets as a value for `with_board`: KEEP when not given, None for `unknown`, else
    the board's ids, sorted and without duplicates. ValueError names a bad one."""
    if text is None:
        return KEEP
    if text.strip().lower() in ("unknown", "not known", "null"):
        return None
    parts = [p.strip() for p in text.split(",") if p.strip()]
    if not parts or not all(p.isascii() and p.isdigit() for p in parts):
        raise ValueError(f"--hold-sets {text!r} is not a list of hold-set ids (5,6,7) or `unknown`")
    ids = sorted({int(p) for p in parts})
    board = lib.BOARDS[layout_id]
    own = lib.hold_set_ids(layout_id)
    bad = [i for i in ids if i not in own]
    if bad:
        have = ", ".join(f"{i} {name}" for i, name in board.hold_sets)
        raise ValueError("; ".join(f"hold set {i} is not one of {board.name}'s" for i in bad) + f" (it has {have})")
    return ids


def write_one(args, base_url, key, row, after, dry, done, closed=False):
    """The tail of a command that changes one gym: the dry-run line, or the write and its
    outcome. Exits non-zero when the gym changed underneath."""
    gym_id = row["id"]
    if not args.apply:
        print(f"\nDry run: {dry}")
        flags_reminder(base_url, key, gym_id)
        return
    if update_gym(base_url, key, row, after, closed=closed) is None:
        sys.exit("\n" + changed_underneath(row))
    print(f"\nDone: {done}")
    flags_reminder(base_url, key, gym_id)
    print(NEXT)


# ── add-gym ───────────────────────────────────────────────────────────────────────────

# The id a new gym is checked under before the table is read: any id of the right form does.
STAND_IN_ID = "gym-0000"
LED = {"yes": True, "no": False}


def parse_coordinate(text, which):
    """--lat or --lng as a number. ValueError when it is not one. Range, (0, 0) and the
    number of decimals are `lib.validate`'s to check."""
    try:
        return float(str(text).strip())
    except ValueError:
        raise ValueError(f"{which} {text!r} is not a number (use a full stop for the decimals)") from None


def gym_record(args, lat, lng, gym_id, taken):
    """The new gym as a `gym_lib` record, the shape `lib.validate` checks: unconfirmed, no
    board, its slugs made from the country, city and name as typed. `taken` holds the gym slugs
    already used in that city, so a second gym of one name there gets -2, -3 and so on."""
    text = lambda value: None if value is None else value.strip()  # noqa: E731
    record = lib.new_gym(gym_id, text(args.name), lat, lng, text(args.country), text(args.city))
    record.update(address=text(args.address), website=text(args.website), instagram=text(args.instagram),
                  led=LED.get(args.led))
    record["countrySlug"], record["citySlug"] = lib.slugify(record["country"]), lib.slugify(record["city"])
    record["slug"] = lib.gym_slug(record["name"], gym_id, taken)
    return record


def record_errors(record):
    """What `lib.validate` finds wrong with the one record, without the gym's name in front."""
    who = lib.label(record)
    return [e[len(who) + 2:] if e.startswith(who + ": ") else e for e in lib.validate([record])]


def as_new_row(record):
    """The record as the `gyms` row to insert; `updated_at` is the table's to set."""
    return {"id": record["id"], "slug": record["slug"], "country_slug": record["countrySlug"],
            "city_slug": record["citySlug"], **{k: record[k] for k in (
                "name", "country", "city", "lat", "lng", "address", "website", "instagram", "led")},
            "state": lib.UNCONFIRMED, "boards": []}


def cmd_add_gym(args):
    try:
        lat, lng = parse_coordinate(args.lat, "lat"), parse_coordinate(args.lng, "lng")
    except ValueError as err:
        sys.exit(f"REFUSING: {err}. Nothing read, nothing written.")
    # Every value is checked before anything is read: the id and the slug's suffix, which only
    # the table can give, cannot make a good record bad.
    errors = record_errors(gym_record(args, lat, lng, STAND_IN_ID, set()))
    if errors:
        sys.exit("REFUSING: " + "; ".join(errors) + ". Nothing read, nothing written.")

    base_url, key = credentials()
    # Every gym, closed ones included (only the service-role key sees them): ids are never
    # used twice, and a closed gym's address is still taken.
    rows = rest.table_rows(base_url, key, GYMS, columns=("id", "slug", "country_slug", "city_slug"))
    gym_id = lib.next_id(rows)
    plain = gym_record(args, lat, lng, gym_id, set())
    place = (plain["countrySlug"], plain["citySlug"])
    taken = {r["slug"] for r in rows if (r["country_slug"], r["city_slug"]) == place}
    record = gym_record(args, lat, lng, gym_id, taken)
    errors = record_errors(record)
    if errors:
        sys.exit("REFUSING: " + "; ".join(errors) + ". Nothing written.")

    banner(args.apply, "writing to the gyms table")
    print(f"add-gym  {safe(gym_id)} ({safe(record['name'])}, {safe(record['city'])}, {safe(record['country'])}): "
          f"{safe(lib.address_path(record))}")
    print(f"    pin {record['lat']}, {record['lng']}; address {safe(record['address']) or 'none'}; "
          f"website {safe(record['website']) or 'none'}; instagram {safe(record['instagram']) or 'none'}; "
          f"LED {'not known' if record['led'] is None else 'yes' if record['led'] else 'no'}")
    print("    unconfirmed, no board")
    if record["slug"] != plain["slug"]:
        print(f"    {safe(lib.address_path(plain))} is another gym's, so this one gets {safe(record['slug'])}")
    if not any(r["country_slug"] == place[0] for r in rows):
        print(f"    the first gym in the country {safe(place[0])}: check its spelling against the gyms listed")
    elif not any((r["country_slug"], r["city_slug"]) == place for r in rows):
        print(f"    the first gym in the city {safe(place[0])}/{safe(place[1])}: check its spelling against "
              f"the gyms listed")
    if not args.apply:
        print("\nDry run: 1 gym would be added.")
        return
    rest.sb_insert(base_url, key, GYMS, [as_new_row(record)])
    print(f"\nDone: {safe(gym_id)} added, unconfirmed. Give it a board with "
          f"`add-board {safe(gym_id)} --board B --angle A`.")
    print(NEXT)


def cmd_add_board(args):
    gym_id = check_gym_id(args.gym)
    try:
        layout_id, angle, _ = lib.parse_setup(args.board, args.angle)
        hold_sets = parse_hold_sets(args.hold_sets, layout_id)
    except ValueError as err:
        sys.exit(f"REFUSING: {err}. Nothing read, nothing written.")
    base_url, key = credentials()
    row = read_gym(base_url, key, gym_id)
    if row["state"] == lib.CLOSED:
        sys.exit(f"REFUSING: {label(row)} is closed. Reopen it first (reopen {gym_id} --apply), then add its board.")
    boards = boards_of(row)
    listed = find_board(boards, layout_id, angle)
    after = with_board(boards, layout_id, angle, hold_sets)
    entry = find_board(after, layout_id, angle)
    if listed == entry:
        print(f"{label(row)} already lists {describe_row(entry)}, confirmed: nothing to do.")
        return
    banner(args.apply, "writing to the gyms table")
    if listed is None:
        what, word = f"adds {describe_row(entry)}, confirmed", "added"
    elif listed["state"] == lib.REPORTED:
        what, word = f"confirms {describe_row(entry)}, which a climber reported", "confirmed"
    else:
        what, word = f"corrects the hold sets of {board_at(layout_id, angle)}: now {describe_row(entry)}", "corrected"
    print_change("add-board", row, what, after)
    write_one(args, base_url, key, row, after, f"1 board would be {word}.", f"1 board {word}.")


def cmd_remove_board(args):
    gym_id = check_gym_id(args.gym)
    layout_id, angle, _ = named_board(args)
    base_url, key = credentials()
    row = read_gym(base_url, key, gym_id)
    boards = boards_of(row)
    listed = find_board(boards, layout_id, angle)
    if listed is None:
        sys.exit(f"REFUSING: {label(row)} does not list {board_at(layout_id, angle)} "
                 f"(it is {row['state']}: {describe_boards(boards)}). Nothing written.")
    after = without_boards(boards, [listed])
    banner(args.apply, "writing to the gyms table")
    print_change("remove-board", row, f"takes off {describe_row(listed)}, which was {listed['state']}", after)
    if listed["state"] == lib.REPORTED:
        print("    The report log is left as it is. To take back the climber's report, so that devices can "
              "report that board again, use `undo`.")
    write_one(args, base_url, key, row, after, "1 board would be taken off.", "1 board taken off.")


def cmd_promote(args):
    gym_id = check_gym_id(args.gym)
    named = named_board(args)
    base_url, key = credentials()
    row = read_gym(base_url, key, gym_id)
    if row["state"] == lib.CLOSED:
        sys.exit(f"REFUSING: {label(row)} is closed, not reported; reopen it first (reopen {gym_id}), then add "
                 f"its board (add-board).")
    boards = boards_of(row)
    reported = [b for b in boards if b["state"] == lib.REPORTED]
    if named:
        layout_id, angle, _ = named
        entry = find_board(boards, layout_id, angle)
        if entry is None:
            sys.exit(f"REFUSING: {label(row)} does not list {board_at(layout_id, angle)} "
                     f"(it is {row['state']}: {describe_boards(boards)}). To add it yourself: add-board {gym_id} "
                     f"--board … --angle …")
        if entry["state"] == lib.CONFIRMED:
            print(f"{label(row)}: {describe_row(entry)} is already confirmed: nothing to do.")
            return
    elif not boards:
        sys.exit(f"REFUSING: {label(row)} is unconfirmed; it has no report to promote. To give it a board "
                 f"yourself: add-board {gym_id} --board … --angle …")
    elif not reported:
        print(f"{label(row)} has no reported board ({describe_boards(boards)}): nothing to do.")
        return
    elif len(reported) > 1:
        sys.exit(f"REFUSING: {label(row)} has {len(reported)} reported boards; name one with --board and --angle: "
                 + "; ".join(describe_row(b) for b in reported))
    else:
        entry = reported[0]
    confirmed = as_confirmed(entry)
    after = [confirmed if b is entry else b for b in boards]
    left_out = "" if confirmed["hold_sets"] == entry["hold_sets"] else (
        ", without the hold-set ids that board does not have")
    banner(args.apply, "writing to the gyms table")
    print_change("promote", row, f"confirms {describe_row(entry)}, as a climber reported it{left_out}", after)
    write_one(args, base_url, key, row, after, "1 board would be confirmed.", "1 board confirmed.")


def cmd_set(args=None):
    sys.exit(RETIRED_SET)


# ── undo ──────────────────────────────────────────────────────────────────────────────

def void_stragglers(base_url, key, gym_id, layout_id, seen):
    """Void the reports of this board type that lost to the report just undone but were logged
    after this script read the gym's log rows (`seen`, their ids). Read once, after the board
    is off the gym: left live, such a row would answer its device "already sent" for a board
    the gym no longer lists.

    A report of the type that arrives after the board came off is applied, and it and the
    reports that lose to it belong to the gym's new board: only not-applied rows older than
    the first new applied one are voided."""
    fresh = [r for r in live_log_rows(base_url, key, [gym_id])
             if r["layout_id"] == layout_id and r["id"] not in seen]
    new_report = min((log_order(r) for r in fresh if r.get("applied")), default=None)
    return void_log_rows(base_url, key, [r["id"] for r in fresh if not r.get("applied")
                                         and (new_report is None or log_order(r) < new_report)])


def undo_boards(args, base_url, key, takes, leftovers, live, stale=()):
    """Take boards off their gyms and void their log rows.

    `takes` is [(the gym's row as read, the entries to take off)]: each gym is written once,
    with all of its boards to undo gone. For each board type taken off, the gym's live log
    rows of that type are voided, and a report that lost to it meanwhile (`void_stragglers`).
    `leftovers` are (gym id, layout id) pairs whose board is already off the gym while its log
    rows are live, from a run that stopped halfway: only their rows are voided. `live` holds
    the live log rows as read, by (gym id, layout id). `stale` are log rows voided on their
    own, their gyms untouched. Prints the tail and exits non-zero if a gym changed underneath."""
    types = {(row["id"], e["layout_id"]) for row, entries in takes for e in entries} | set(leftovers)
    n_boards = sum(len(entries) for _, entries in takes)
    n_rows = len({r["id"] for k in types for r in live.get(k, [])} | {r["id"] for r in stale})
    if not args.apply:
        print(f"\nDry run: {count(n_boards, 'board')} would be taken off, "
              f"{count(n_rows, 'log row')} would be voided.")
        return
    undone, lost, voided = 0, [], 0
    for row, entries in takes:
        if update_gym(base_url, key, row, without_boards(row["boards"], entries)) is None:
            lost.append(row)
            continue
        undone += len(entries)
        for layout_id in sorted({e["layout_id"] for e in entries}):
            seen = live.get((row["id"], layout_id), [])
            # The applied report last: while it is live and its board is off the gym, the same
            # command run again finds it and voids what this run did not get to.
            voided += void_log_rows(base_url, key, [r["id"] for r in seen if not r.get("applied")])
            voided += void_stragglers(base_url, key, row["id"], layout_id, {r["id"] for r in seen})
            voided += void_log_rows(base_url, key, [r["id"] for r in seen if r.get("applied")])
    for k in sorted(leftovers):
        voided += void_log_rows(base_url, key, [r["id"] for r in live.get(k, [])])
    voided += void_log_rows(base_url, key, [r["id"] for r in stale])
    print(f"\nDone: {count(undone, 'board')} taken off, {count(voided, 'log row')} voided "
          f"(kept, and no longer counted against a device). Anyone can report those boards again.")
    if undone:
        print(NEXT)
    if lost:
        sys.exit("\n" + "\n".join(changed_underneath(row) for row in lost))


def cmd_undo(args):
    bulk = args.since or args.device or args.user
    if args.gym and (bulk or args.further):
        sys.exit("Give a gym, or --since, --device and/or --user, not both: `undo GYM` takes back one board's "
                 "report, `undo --since TIME [--device ID] [--user ID] [--further]` every report in a window.")
    if not args.gym and (args.board is not None or args.angle is not None):
        sys.exit("--board and --angle name one board of a gym: give the gym too "
                 "(undo gym-0042 --board … --angle …).")
    if not (args.gym or bulk):
        sys.exit("undo what? Give a gym (undo gym-0042), a window (undo --since 3h), a device (undo --device ID) "
                 "or an account (undo --user ID). --further narrows one of the last three.")
    if args.gym:
        return undo_one(args)
    return undo_many(args)


def undo_one(args):
    gym_id = check_gym_id(args.gym)
    named = named_board(args)
    base_url, key = credentials()
    row = read_gym(base_url, key, gym_id)
    if row["state"] == lib.CLOSED:
        sys.exit(f"REFUSING: {label(row)} is closed, not reported. `reopen` returns it to unconfirmed.")
    boards = boards_of(row)
    log_rows = live_log_rows(base_url, key, [gym_id])
    live = by_board_type(log_rows)
    reported = [b for b in boards if b["state"] == lib.REPORTED]
    not_a_report = ("undo only takes back a climber's report. To take a confirmed board off use `remove-board`; "
                    "if the gym is gone use `close`.")
    if named:
        layout_id, angle, _ = named
        entry = find_board(boards, layout_id, angle)
        if entry is not None and entry["state"] == lib.CONFIRMED:
            sys.exit(f"REFUSING: {label(row)}: {describe_row(entry)} is confirmed, not reported; {not_a_report}")
        if entry is None:
            same_type = [b for b in boards if b["layout_id"] == layout_id]
            if same_type:
                sys.exit(f"REFUSING: {label(row)} does not list {board_at(layout_id, angle)}; it lists "
                         f"{describe_boards(same_type)}. Name the board as it is listed.")
            rows = live.get((gym_id, layout_id), [])
            if not rows:
                print(f"{label(row)} does not list {lib.board_name(layout_id)} and has no live report log rows "
                      f"for it: nothing to undo.")
                return
            banner(args.apply, "writing to the report log")
            print(f"undo  {label(row)}: {lib.board_name(layout_id)} is already off the gym; "
                  f"{count(len(rows), 'log row')} still to void")
            undo_boards(args, base_url, key, [], [(gym_id, layout_id)], live)
            flags_reminder(base_url, key, gym_id)
            return
    elif len(reported) == 1:
        entry = reported[0]
    elif len(reported) > 1:
        sys.exit(f"REFUSING: {label(row)} has {len(reported)} reported boards; name one with --board and --angle: "
                 + "; ".join(describe_row(b) for b in reported))
    elif boards:
        listed_types = {b["layout_id"] for b in boards}
        loose = sorted({layout_id for _, layout_id in live} - listed_types)
        hint = "".join(f"\nIts report log still holds live rows for {lib.board_name(t) or f'layout {safe(t)}'}, "
                       f"which it does not list: name that board (--board, --angle) to void them."
                       for t in loose)
        sys.exit(f"REFUSING: {label(row)} has no reported board ({describe_boards(boards)}); {not_a_report}{hint}")
    else:
        if not log_rows:
            print(f"{label(row)} is unconfirmed and has no live report log rows: nothing to undo.")
            return
        banner(args.apply, "writing to the report log")
        print(f"undo  {label(row)}: already unconfirmed; {count(len(log_rows), 'log row')} still to void")
        undo_boards(args, base_url, key, [], sorted(live), live)
        flags_reminder(base_url, key, gym_id)
        return
    rows = live.get((gym_id, entry["layout_id"]), [])
    banner(args.apply, "writing to the gyms table and the report log")
    print_change("undo", row, f"takes off {describe_row(entry)}, which a climber reported; "
                 f"{count(len(rows), 'log row')} to void", without_boards(boards, [entry]))
    undo_boards(args, base_url, key, [(row, [entry])], [], live)
    flags_reminder(base_url, key, gym_id)


def undo_many(args):
    at = now()
    since = device = user = None
    try:
        if args.since:
            since = parse_since(args.since, at)
    except ValueError as err:
        sys.exit(f"REFUSING: --since {err}. Nothing read, nothing written.")
    try:
        if args.device:
            device = str(uuid.UUID(args.device))
    except ValueError:
        sys.exit(f"REFUSING: --device {args.device!r} is not a device id (a UUID). Nothing read, nothing written.")
    try:
        if args.user:
            user = str(uuid.UUID(args.user))
    except ValueError:
        sys.exit(f"REFUSING: --user {args.user!r} is not an account id (a UUID). Nothing read, nothing written.")
    base_url, key = credentials()

    filters = [("applied", "is", True), ("voided", "is", False)]
    scope = []
    if since is not None:
        filters.append(("created_at", "gte", since.isoformat()))
        scope.append(f"since {utc(since)}")
    if device:
        filters.append(("device_id", "eq", device))
        scope.append(f"from device {device}")
    if user:
        filters.append(("user_id", "eq", user))
        scope.append(f"from account {user}")
    if args.further:
        filters.append(("further", "is", True))
        scope.append("that added a board to a gym which listed one")
    scope = " ".join(scope)
    matches = rest.table_rows(base_url, key, REPORTS, filters=filters,
                              columns=("id", "gym_id", "device_id", "layout_id", "angle", "created_at"))
    if not matches:
        print(f"No applied report {scope} is still in force: nothing to undo.")
        return
    matched = by_board_type(matches)
    gyms = gyms_by_id(base_url, key, {gym_id for gym_id, _ in matched})
    live = by_board_type(live_log_rows(base_url, key, [g for g, row in gyms.items() if row["state"] != lib.CLOSED]))

    takes = {}    # gym id -> [(the entry to take off, the report that put it there)]
    leftovers, leftover_lines, alone, stale, stale_lines = [], [], [], [], []
    for gym_id, layout_id in sorted(matched, key=lambda k: (lib.id_number({"id": k[0]}), k[1])):
        row = gyms.get(gym_id)
        mine = matched[(gym_id, layout_id)]
        if row is None:
            alone.append(f"{safe(gym_id)}: not in the gyms table, left alone")
            continue
        if row["state"] == lib.CLOSED:
            alone.append(f"{label(row)}: closed, left alone")
            continue
        boards = readable_boards(row)
        if boards is None:
            alone.append(f"{label(row)}: holds boards this script cannot read, left alone")
            continue
        of_type = [b for b in boards if b["layout_id"] == layout_id]
        if not of_type:
            # The board is off the gym and its rows are live: an undo that stopped halfway.
            leftovers.append((gym_id, layout_id))
            leftover_lines.append(f"{label(row)}: {lib.board_name(layout_id) or f'layout {safe(layout_id)}'}")
            continue
        # A board on the gym is its board type's NEWEST live applied report. A matching row
        # older than that was left live by an undo that stopped halfway, and the board type
        # has been reported again since: taking the board off would wipe a report this run was
        # not asked about.
        newest = max((r for r in live.get((gym_id, layout_id), []) if r.get("applied")), key=log_order, default=None)
        if newest is None or newest["id"] not in {m["id"] for m in mine}:
            stale += mine
            stale_lines.append(f"{label(row)}: log row {', '.join('#' + str(m['id']) for m in mine)}; "
                               f"the gym keeps {describe_boards(of_type)}")
            continue
        entry = find_board(of_type, layout_id, newest["angle"])
        if entry is None:
            # The reported board was taken off since (remove-board) and the gym lists the type
            # at another angle: nothing to take off, and the type's rows are voided.
            leftovers.append((gym_id, layout_id))
            leftover_lines.append(f"{label(row)}: {board_at(layout_id, newest['angle'])} "
                                  f"(the gym lists {describe_boards(of_type)} now, which stays)")
        elif entry["state"] == lib.CONFIRMED:
            alone.append(f"{label(row)}: {describe_row(entry)} is confirmed, left alone "
                         f"(you promoted or added it since)")
        else:
            takes.setdefault(gym_id, []).append((entry, newest))

    take_lines = []
    for gym_id, taken in takes.items():
        row = gyms[gym_id]
        then = state_of(without_boards(row["boards"], [entry for entry, _ in taken]))
        take_lines += [f"undo  {label(row)}: {describe_row(entry)}, reported {age(newest.get('created_at'), at)}"
                       f"; the gym is then {then}" for entry, newest in taken]

    banner(args.apply, "writing to the gyms table and the report log")
    print(f"{count(len(matches), 'applied report')} {scope}, on {count(len(gyms), 'gym')}.")
    if take_lines:
        print(f"\nStill reported: take the board off ({len(take_lines)}):")
        for line in take_lines:
            print(f"  {line}")
    if leftover_lines:
        print(f"\nAlready off the gym, log rows still to void ({len(leftover_lines)}):")
        for line in leftover_lines:
            print(f"  {line}")
    if stale_lines:
        print(f"\nReported again since, by a report outside this undo: board left alone, only the stale log row "
              f"voided ({len(stale_lines)}):")
        for line in stale_lines:
            print(f"  {line}")
    if alone:
        print(f"\nNot undone ({len(alone)}):")
        for line in alone:
            print(f"  {line}")
    undo_boards(args, base_url, key,
                [(gyms[gym_id], [entry for entry, _ in taken]) for gym_id, taken in takes.items()],
                leftovers, live, stale)


# ── close, reopen, resolve ────────────────────────────────────────────────────────────

def cmd_close(args):
    gym_id = check_gym_id(args.gym)
    base_url, key = credentials()
    row = read_gym(base_url, key, gym_id)
    if row["state"] == lib.CLOSED:
        print(f"{label(row)} is already closed: nothing to do.")
        return
    banner(args.apply, "writing to the gyms table")
    print_change("close", row, f"{row['state']} -> closed" + (", with no board" if row.get("boards") else ""),
                 [], closed=True)
    photos_line(base_url, key, gym_id, "kept in the list and the bucket: its page shows none while it is closed. "
                "To take one down, use `remove-photo`.")
    write_one(args, base_url, key, row, [], "1 gym would be closed.",
              "1 gym closed. It is no longer on the map; `reopen` brings it back as unconfirmed.", closed=True)


def cmd_reopen(args):
    gym_id = check_gym_id(args.gym)
    base_url, key = credentials()
    row = read_gym(base_url, key, gym_id)
    if row["state"] != lib.CLOSED:
        sys.exit(f"REFUSING: {label(row)} is not closed (it is {row['state']}). Nothing written.")
    log_rows = live_log_rows(base_url, key, [gym_id])
    banner(args.apply, "writing to the gyms table and the report log")
    print(f"reopen  {label(row)}: closed -> unconfirmed; {count(len(log_rows), 'log row')} to void, "
          f"so anyone can report it again")
    photos_line(base_url, key, gym_id, "shown on its page again when the page is next rebuilt.")
    if not args.apply:
        print("\nDry run: 1 gym would be reopened.")
        return
    # The log first and the gym last: a closed gym takes no report, so no row can be logged in
    # between, and a run that stops here leaves a closed gym, which `reopen` takes again.
    voided = void_log_rows(base_url, key, [r["id"] for r in log_rows])
    if update_gym(base_url, key, row, []) is None:
        sys.exit("\n" + changed_underneath(row))
    print(f"\nDone: 1 gym reopened as unconfirmed, {count(voided, 'log row')} voided. "
          f"Give it a board with `add-board`, or leave it for a climber to report.")
    print(NEXT)


def cmd_resolve(args):
    gym_id = check_gym_id(args.gym)
    base_url, key = credentials()
    row = read_gym(base_url, key, gym_id)
    flags = open_flags(base_url, key, gym_id)
    if not flags:
        print(f"{label(row)} has no open flags: nothing to do.")
        return
    banner(args.apply, "writing to the flag log")
    print(f"resolve  {label(row)}: {count(len(flags), 'flag')} "
          f"({', '.join('#' + str(f['id']) for f in flags)}). The gym itself is not changed.")
    if not args.apply:
        print(f"\nDry run: {count(len(flags), 'flag')} would be marked resolved.")
        return
    ids, done = sorted(f["id"] for f in flags), 0
    for start in range(0, len(ids), CHUNK):
        done += len(rest.sb_patch(base_url, key, FLAGS,
                                  [("id", "in", ids[start:start + CHUNK]), ("gym_id", "eq", gym_id),
                                   ("resolved", "is", False)], {"resolved": True}, returning=True))
    print(f"\nDone: {count(done, 'flag')} marked resolved (kept on the record).")


# ── pause, resume ─────────────────────────────────────────────────────────────────────

def switch(args, to_open):
    base_url, key = credentials()
    both = not (args.reports or args.flags)
    columns = [c for c, chosen in (("reports_open", args.reports), ("flags_open", args.flags)) if chosen or both]
    settings = read_settings(base_url, key)
    changes = {c: to_open for c in columns if settings.get(c) is not to_open}
    verb, state = ("resume", "open") if to_open else ("pause", "paused")
    names = " and ".join(c.split("_")[0] for c in columns)
    if not changes:
        print(f"{names.capitalize()} already {state}: nothing to do. {switch_line(settings)}")
        return
    banner(args.apply, f"writing to {SETTINGS}")
    for column in changes:
        print(f"{verb}  {column.split('_')[0]}: {'open' if settings.get(column) else 'paused'} -> {state}")
    if not args.apply:
        print(f"\nDry run: {' and '.join(c.split('_')[0] for c in changes)} would be {state}. "
              f"Now: {switch_line(settings)}")
        return
    written = rest.sb_patch(base_url, key, SETTINGS, [("id", "is", True)], changes, returning=True)
    if not written:
        sys.exit(f"\nThe {SETTINGS} row was not there to update. Nothing written.")
    print(f"\nDone. {switch_line(written[0])}")


def cmd_pause(args):
    switch(args, to_open=False)


def cmd_resume(args):
    switch(args, to_open=True)


# ── command line ──────────────────────────────────────────────────────────────────────

# ── add-photo, remove-photo, photos ───────────────────────────────────────────────────

def refuse_photo(path, reason, more=""):
    sys.exit(f"REFUSING: {path}: {reason}.{more} Nothing written.")


def cmd_add_photo(args):
    gym_id = check_gym_id(args.gym)
    alt = args.alt.strip()
    credit = None if args.credit is None else args.credit.strip()
    if not alt:
        sys.exit("REFUSING: --alt is blank. It is the photo's description, read out to someone who "
                 "cannot see it. Nothing read, nothing written.")
    if credit is not None and not credit:
        sys.exit("REFUSING: --credit is blank. Leave it out for a photo of our own. Nothing read, nothing written.")
    base_url, key = credentials()
    name_project(base_url)
    gym = read_gym(base_url, key, gym_id)

    if args.apply:
        # Only a file that is clean as it stands: the bytes the owner looked at are the bytes
        # uploaded, and the same file always gets the same stored name.
        try:
            with open(args.file, "rb") as f:
                data = f.read()
        except OSError as error:
            refuse_photo(args.file, f"it cannot be read ({error.strerror or error})")
        try:
            info = photo.check_clean(data)
        except photo.PhotoRefused as refused:
            refuse_photo(args.file, refused.reason, " --apply uploads only a prepared file: run the command "
                         "without --apply, look at the copy it prepares, and run the command it prints.")
        how = None
    else:
        try:
            prepared = photo.prepare(args.file)
        except photo.PhotoRefused as refused:
            refuse_photo(args.file, refused.reason)
        data, info = prepared.data, prepared
        how = prepared.how + (f": {prepared.reason}" if prepared.reason else "")

    name = photo.stored_name(data)
    path = photo.object_path(gym_id, name)
    listed = photos_of(base_url, key, gym_id)
    # A row that lists this photo already: the photo is there, unless the bucket has lost its
    # file. Then the file is stored again and the row stays as it is, for a closed gym too.
    lost = None
    for listed_row in listed:
        if listed_row["path"] == path:
            stored = rest.storage_fetch(base_url, key, photo.BUCKET, path)
            if stored is not None:
                check_stored(gym_id, path, stored)
                print(f"{label(gym)} already has this photo ({name}): nothing to do.")
                return
            lost = listed_row
    if lost is None:
        if gym["state"] == lib.CLOSED:
            sys.exit(f"REFUSING: {label(gym)} is closed, and a closed gym's page shows no photo. Nothing written.")
        if not listed:
            position, place = 0, "the gym's first photo"
        elif args.lead:
            position, place = listed[0]["position"] - 1, f"before its first (it has {len(listed)})"
        else:
            position, place = listed[-1]["position"] + 1, f"after its last (it has {len(listed)})"
        row = {"gym_id": gym_id, "path": path, "alt": alt, "credit": credit, "position": position}
        problems = photo.check_row(row)
        if problems:
            sys.exit("REFUSING: the table would refuse this photo: " + "; ".join(problems) + ". Nothing written.")

    banner(args.apply, f"uploading to the {photo.BUCKET} bucket" + ("" if lost else " and writing the photo list"))
    print(f"add-photo  {label(gym)}")
    print(f"    file          {safe(args.file)}" + (f" ({how})" if how else ""))
    print(f"    stored name   {name}")
    print(f"    size          {info.width} x {info.height} pixels, {info.size:,} bytes")
    if lost:
        print("    row           the gym lists this photo already, and the bucket has lost its file.")
        print("                  Only the file is stored again: the row keeps its description, credit and place,")
        print("                  and --alt, --credit and --lead change nothing.")
    else:
        print(f"    description   {safe(alt)}")
        print(f"    credit        {'no credit: our own photo' if credit is None else 'credit: ' + safe(credit)}")
        print(f"    place         {place}")

    if not args.apply:
        folder = prepared_copy_folder()
        if inside_repo(folder):
            sys.exit(f"REFUSING: the temporary folder {folder} is inside the repository, and a prepared photo "
                     "must not end up in a commit. Point TMPDIR somewhere else. Nothing written.")
        copy = os.path.join(folder, name)
        with open(copy, "wb") as f:
            f.write(data)
        again = ["python3", "scripts/gym_admin.py", "add-photo", gym_id, copy, "--alt", alt]
        again += ["--credit", credit] if credit is not None else []
        again += ["--lead"] if args.lead else []
        print(f"    prepared copy {copy}")
        print(f"\n{PHOTO_RULES}")
        print(f"\nDry run: 1 {'file would be stored again' if lost else 'photo would be added'}. To do it, run:\n"
              f"  {shlex.join([*again, '--apply'])}")
        return
    if lost:
        if rest.storage_upload(base_url, key, photo.BUCKET, path, data, photo.MIME_TYPE, photo.CACHE_SECONDS) == "exists":
            check_stored(gym_id, path, rest.storage_fetch(base_url, key, photo.BUCKET, path))
        print(f"\nDone: the file of a photo {gym_id} lists is stored again, at {photo_address(base_url, path)}")
        return
    if store_photo(base_url, key, row, data):
        print("\nThe file was already in the bucket (an earlier run stored it), and it matches its name.")
    print(f"\nDone: 1 photo added to {gym_id}, at {photo_address(base_url, path)}")
    print(PHOTO_NEXT)


def cmd_remove_photo(args):
    gym_id = check_gym_id(args.gym)
    if not photo.NAME_RE.fullmatch(args.name):
        sys.exit(f"{args.name!r} is not a stored photo name (16 hex characters in lower case, then .jpg; "
                 f"`gym_admin.py photos {gym_id}` prints them). Nothing read, nothing written.")
    base_url, key = credentials()
    name_project(base_url)
    path = photo.object_path(gym_id, args.name)
    row_filters = [("gym_id", "eq", gym_id), ("path", "eq", path)]
    nothing = f"Nothing to remove: {gym_id} lists no photo {args.name}, and the bucket holds no such file."

    if not args.apply:
        rows = rest.table_rows(base_url, key, PHOTOS, columns=PHOTO_COLUMNS, filters=row_filters)
        in_bucket = rest.storage_fetch(base_url, key, photo.BUCKET, path) is not None
        if not rows and not in_bucket:
            print(nothing)
            return
        banner(False, "")
        print(f"remove-photo  {gym_id}  {args.name}")
        print("    row   " + (f"{safe(rows[0]['alt'])}" if rows else "none: no row lists this file"))
        print("    file  " + (photo_address(base_url, path) if in_bucket else "none: the bucket holds no such file"))
        print("\nDry run: 1 photo would be removed.")
        return
    # The row first, the file second: a run that stops in between leaves a file no row
    # lists, which the site does not show, and the same command deletes it.
    banner(True, f"deleting from the photo list and the {photo.BUCKET} bucket")
    removed = rest.sb_delete(base_url, key, PHOTOS, row_filters)
    file_answer = rest.storage_delete(base_url, key, photo.BUCKET, path)
    if not removed and file_answer == "absent":
        print(nothing)
        return
    print(f"\nDone: {args.name} of {gym_id} is removed (the row {'deleted' if removed else 'was already gone'}, "
          f"the file {'deleted' if file_answer == 'deleted' else 'was already gone'}).")
    print("The file's address can go on answering for up to an hour, and the gym's page shows the photo until it "
          "is next rebuilt. When it must be gone sooner: \"Take a photo down\" in docs/gym-directory.md.")


def cmd_photos(args):
    if args.orphans and args.gym:
        sys.exit("`photos --orphans` compares the whole bucket with the whole list: leave GYM out.")
    gym_id = check_gym_id(args.gym) if args.gym else None
    base_url, key = credentials()
    name_project(base_url)
    if args.orphans:
        listed = {row["path"] for row in photos_of(base_url, key)}
        stored = rest.storage_list(base_url, key, photo.BUCKET)
        unlisted = [path for path in stored if path not in listed]
        missing = sorted(listed - set(stored))
        if not unlisted and not missing:
            print(f"No orphans: the bucket's {count(len(stored), 'file')} and the list's "
                  f"{count(len(listed), 'row')} agree.")
            return
        ours = [path for path in unlisted if is_photo_path(path)]
        foreign = [path for path in unlisted if not is_photo_path(path)]
        print(f"{count(len(unlisted), 'file')} no row lists" + (":" if unlisted else "."))
        for path in ours + foreign:
            print(f"    {safe(path)}")
        print(f"{count(len(missing), 'row')} whose file is missing" + (":" if missing else "."))
        for path in missing:
            print(f"    {safe(path)}")
        print()
        if ours:
            print("A file no row lists: `gym_admin.py remove-photo GYM NAME --apply` deletes it.")
        if foreign:
            print(f"{count(len(foreign), 'file')} of them {'is' if len(foreign) == 1 else 'are'} not named as a "
                  f"stored photo is, so this tool did not store {'it' if len(foreign) == 1 else 'them'} and "
                  f"`remove-photo` does not take {'it' if len(foreign) == 1 else 'them'}: delete "
                  f"{'it' if len(foreign) == 1 else 'them'} in the Supabase dashboard (Storage, {photo.BUCKET}).")
        if missing:
            print("A row whose file is missing: `gym_admin.py add-photo GYM FILE --alt TEXT` with the file from "
                  "the backup stores the file again and keeps the row; `remove-photo` takes the row away.")
        sys.exit(1)
    if gym_id:
        gyms = {gym_id: read_gym(base_url, key, gym_id)}
    rows = photos_of(base_url, key, gym_id)
    if not rows:
        print(f"{label(gyms[gym_id])} has no photos." if gym_id else "The list holds no photos.")
        return
    if not gym_id:
        gyms = gyms_by_id(base_url, key, {row["gym_id"] for row in rows})
    by_gym = {}
    for row in rows:
        by_gym.setdefault(row["gym_id"], []).append(row)
    for a_gym in sorted(by_gym, key=lambda g: (len(g), g)):
        gym = gyms.get(a_gym)
        closed = " (closed: its page shows none)" if gym and gym["state"] == lib.CLOSED else ""
        print(f"{label(gym) if gym else safe(a_gym)}{closed}")
        for row in by_gym[a_gym]:
            credit = "our own photo" if row["credit"] is None else f"credit: {safe(row['credit'])}"
            print(f"    {row['position']:>4}  {safe(row['path']).rsplit('/', 1)[-1]}  {safe(row['alt'])}  ({credit})")
            print(f"          {photo_address(base_url, safe(row['path']))}")
    print(f"\n{count(len(rows), 'photo')}" + ("" if gym_id else f" of {count(len(by_gym), 'gym')}") + ".")


def build_parser():
    ap = argparse.ArgumentParser(
        description="The owner's tool for gym states, boards, photos, climbers' reports and flags.",
        epilog="Every change is a dry run until you add --apply. See the top of this file for what each one does.")
    sub = ap.add_subparsers(dest="command", required=True, metavar="COMMAND")
    boards = "2016, Masters 2017, Masters 2019, 2024, Mini 2020 or Mini 2025"

    def command(name, fn, text, writes=True):
        p = sub.add_parser(name, help=text, description=text)
        if writes:
            p.add_argument("--apply", action="store_true", help="write (default: dry run)")
        p.set_defaults(run=fn)
        return p

    def gym(p, text="the gym's id, gym-0042", **kw):
        p.add_argument("gym", metavar="GYM", help=text, **kw)
        return p

    def board(p, required, which):
        p.add_argument("--board", required=required, help=f"{which}: {boards}")
        p.add_argument("--angle", required=required, help="25 or 40 (a Mini has 40 only)")
        return p

    command("flags", cmd_flags, "list open flags grouped by gym, corrections apart from boards to add",
            writes=False)
    p = command("reports", cmd_reports, "list recent reports and the last 24 hours' use of the limits", writes=False)
    p.add_argument("--limit", type=int, default=DEFAULT_RECENT, metavar="N",
                   help=f"how many recent reports to list (default {DEFAULT_RECENT})")

    p = command("add-gym", cmd_add_gym, "add a gym to the table, unconfirmed and with no board")
    p.add_argument("--name", required=True, help="the gym's name, as the site shows it")
    p.add_argument("--country", required=True, help="the country, in English: Sweden, United States")
    p.add_argument("--city", required=True, help="the city or town, as the gyms near it have it")
    p.add_argument("--lat", required=True, metavar="LAT", help="latitude, at most 7 decimals: 59.3105432")
    p.add_argument("--lng", required=True, metavar="LNG", help="longitude, at most 7 decimals: 18.1638812")
    p.add_argument("--address", metavar="TEXT", help="the street address (default: none)")
    p.add_argument("--website", metavar="URL", help="the gym's own site, http:// or https:// (default: none)")
    p.add_argument("--instagram", metavar="HANDLE", help="the account name in lower case, no @ (default: none)")
    p.add_argument("--led", choices=sorted(LED), help="whether the board has LED lights (default: not known)")
    p = board(gym(command("add-board", cmd_add_board, "add a confirmed board to a gym, or confirm a listed one")),
              True, "the board")
    p.add_argument("--hold-sets", metavar="IDS", help="the board's hold-set ids, 5,6,7, or `unknown` "
                   "(default: kept for a listed board, not known for a new one)")
    board(gym(command("remove-board", cmd_remove_board, "take one board off a gym")), True, "the board")
    board(gym(command("promote", cmd_promote, "confirm a board a climber reported")), False,
          "the board, when the gym has more than one reported board")
    p = command("undo", cmd_undo, "take back a climber's report: one board of a gym, or every report in a window")
    gym(p, "the gym's id, gym-0042 (or use --since / --device / --user)", nargs="?")
    board(p, False, "with GYM: the board, when the gym has more than one reported board")
    p.add_argument("--since", metavar="TIME", help="every report since: 2026-12-14, 2026-12-14T09:30 (UTC), 3h, 2d")
    p.add_argument("--device", metavar="ID", help="only reports from this device id")
    p.add_argument("--user", metavar="ID", help="only reports from this account id")
    p.add_argument("--further", action="store_true",
                   help="with --since, --device or --user: only boards added to a gym that already listed one")
    sub.add_parser("set", help="retired: use add-board and remove-board")
    p = gym(command("add-photo", cmd_add_photo, "prepare a photo of a gym (dry run), then add it (--apply)"))
    p.add_argument("file", metavar="FILE", help="the photo; with --apply, the prepared copy the dry run wrote")
    p.add_argument("--alt", required=True, metavar="TEXT", help="what the photo shows, in a sentence")
    p.add_argument("--credit", metavar="TEXT", help="whose photo it is, as shown under it (default: our own)")
    p.add_argument("--lead", action="store_true", help="put it before the gym's first photo (default: after its last)")
    p = gym(command("remove-photo", cmd_remove_photo, "take a photo down: delete its row and its file"))
    p.add_argument("name", metavar="NAME", help="the stored name, 0123456789abcdef.jpg, as `photos` prints it")
    p = command("photos", cmd_photos, "list a gym's photos, or every gym's, or what is out of step", writes=False)
    gym(p, "the gym's id, gym-0042 (default: every gym)", nargs="?")
    p.add_argument("--orphans", action="store_true",
                   help="compare the bucket with the list: files no row lists, rows whose file is missing")
    for name, fn, text in (("close", cmd_close, "close a gym: no board, and off the map"),
                           ("reopen", cmd_reopen, "return a closed gym to unconfirmed"),
                           ("resolve", cmd_resolve, "mark a gym's open flags as dealt with")):
        gym(command(name, fn, text))
    for name, fn, text in (("pause", cmd_pause, "refuse new reports, flags or both until resumed"),
                           ("resume", cmd_resume, "accept reports, flags or both again")):
        p = command(name, fn, text)
        p.add_argument("--reports", action="store_true", help="only reports (neither flag: both)")
        p.add_argument("--flags", action="store_true", help="only flags (neither flag: both)")
    return ap


def main():
    # `set` is retired. Whatever follows it, it says what replaces it and stops, before
    # anything is parsed, read or written.
    if sys.argv[1:2] == ["set"]:
        cmd_set()
    args = build_parser().parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
