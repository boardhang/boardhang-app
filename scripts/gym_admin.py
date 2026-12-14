#!/usr/bin/env python3
"""
The owner's tool for gym states, setups, climbers' reports and flags (the Supabase tables
`gyms`, `gym_reports`, `gym_flags` and `gym_report_settings`).

  Look
    python3 scripts/gym_admin.py flags                    # open flags, grouped by gym
    python3 scripts/gym_admin.py reports [--limit N]      # recent reports, and today's use of the limits

  Change one gym (GYM is an id such as gym-0042)
    python3 scripts/gym_admin.py promote GYM              # a climber's report is right: reported -> confirmed
    python3 scripts/gym_admin.py set GYM --board 2024 --angle 40 [--hold-sets 5,6,7]
                                                          # set or correct the setup; the gym becomes confirmed
    python3 scripts/gym_admin.py undo GYM                 # take back a report: reported -> unconfirmed
    python3 scripts/gym_admin.py close GYM                # the gym is gone: clear the setup, hide it
    python3 scripts/gym_admin.py reopen GYM               # closed -> unconfirmed
    python3 scripts/gym_admin.py resolve GYM              # mark the gym's open flags as dealt with

  Clear a burst of junk
    python3 scripts/gym_admin.py undo --since TIME [--device ID]
    python3 scripts/gym_admin.py undo --device ID

  Stop and start intake
    python3 scripts/gym_admin.py pause  [--reports] [--flags]    # neither flag means both
    python3 scripts/gym_admin.py resume [--reports] [--flags]

Every command that changes something is a DRY RUN until you add --apply: it reads the tables,
says what it would do and writes nothing.

WHAT EACH CHANGE DOES
---------------------
  promote   A reported gym becomes confirmed with the setup the climber reported. Refused for
            a gym that has no report (use `set`).
  set       The gym becomes confirmed with the board and angle you give, whatever it was
            before (not confirmed, reported or confirmed). --board takes what the confirm
            sheet takes: 2016, Masters 2017, Masters 2019, 2024, Mini 2020, Mini 2025.
            --hold-sets takes the board's hold-set ids, or `unknown`. Left out, the hold sets
            are kept when the board stays the same and become "not known" when it changes.
            Refused for a board and angle the app has no catalog for, and for a closed gym.
  undo      A reported gym returns to unconfirmed: its setup and report time are cleared and
            its rows in the report log are marked voided, so any device can report it again.
            The log rows are kept. Refused for a confirmed gym: correct it with `set`, or
            `close` it. A report that lost to the undone one while this ran is voided too.
            The bulk form takes every still-reported gym whose applied report falls in the
            window (and came from the device, when given) and undoes them all. A gym you have
            since promoted or set is left alone. So is a gym whose matching report is not its
            newest applied one (a leftover of an undo that stopped halfway, on a gym reported
            again since): only that stale log row is voided, and the output says so.
  close     The setup is cleared and the gym is closed: no key but the service role's can
            read it, so it leaves the map.
  reopen    A closed gym returns to unconfirmed, and its report log rows are voided so that
            anyone can report it afresh.
  resolve   The gym's open flags are marked resolved. The gym is not changed: act on a flag
            with promote, set, undo or close first, then resolve.
  pause     Reports, flags or both are refused until `resume`.

TIME is a date or a date and time, read as UTC unless it carries an offset
(2026-12-14, 2026-12-14T09:30, 2026-12-14T10:30+01:00), or a span back from now (90m, 3h, 2d).

The table is the master of state and setup (scripts/sync_gyms.py says who owns what). After a
change here, `python3 scripts/sync_gyms.py pull --apply` copies it into gym-data/gyms.json and
scripts/publish_gym_data.py carries it to the site.

A change to a gym is written only if the gym is still as this script read it: a report that
lands in between is not overwritten, the command says so, and you run it again.

Needs SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY, the dry run and the two listings too: closed
gyms, the logs and the switch are invisible to any other key.
"""
import argparse
import datetime
import os
import re
import sys
import uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import catalog_lib as rest  # noqa: E402
import gym_lib as lib  # noqa: E402
from gym_cli import banner, count, describe, describe_row  # noqa: E402
from gym_lib import safe  # noqa: E402

GYMS, REPORTS, FLAGS, SETTINGS = "gyms", "gym_reports", "gym_flags", "gym_report_settings"
GYM_COLUMNS = ("id", "name", "city", "country", "state", "layout_id", "angle", "hold_sets", "reported_at")
# The daily ceilings the report and flag functions enforce across all devices.
REPORT_LIMIT = FLAG_LIMIT = 200
CHUNK = 100       # ids per `in.()` filter
DEFAULT_RECENT = 30
KEEP = object()   # "hold sets not given": keep them when the board stays the same
CLEARED = {"layout_id": None, "angle": None, "hold_sets": None, "reported_at": None}

# Longer than gym_cli.WHY_SERVICE_KEY: this tool reads the logs and the switch as well.
WHY_SERVICE_KEY = ("closed gyms, the report and flag logs and the pause switch are visible only to the "
                   "service-role key, so the dry run needs it too")
NEXT = ("Next: python3 scripts/sync_gyms.py pull --apply, then scripts/publish_gym_data.py, to bring the "
        "file and the site in line.")

_GYM_ID_RE = re.compile(r"\Agym-\d{4,}\Z")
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
        sys.exit(f"No gym {gym_id} in the gyms table. Gyms are added in gym-data/gyms.json and pushed "
                 f"(scripts/sync_gyms.py push).")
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
                   columns=("id", "gym_id", "device_id", "applied", "created_at"), filters=[("voided", "is", False)])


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
    """The last 24 hours' use of the two limits, and whether intake is open."""
    since = (at - datetime.timedelta(hours=24)).isoformat()
    used = [len(rest.table_rows(base_url, key, table, columns=("id",), filters=[("created_at", "gte", since)]))
            for table in (REPORTS, FLAGS)]
    lines = [f"Last 24 hours: {used[0]} of {REPORT_LIMIT} reports, {used[1]} of {FLAG_LIMIT} flags."]
    for n, limit, what in ((used[0], REPORT_LIMIT, "reports"), (used[1], FLAG_LIMIT, "flags")):
        if n >= limit:
            lines.append(f"LIMIT REACHED: further {what} are refused until older ones pass 24 hours. "
                         f"If this is junk: pause, then undo --since.")
    settings = read_settings(base_url, key)
    lines.append(switch_line(settings))
    return lines


def switch_line(settings):
    word = lambda is_open: "open" if is_open else "PAUSED"  # noqa: E731
    return f"Reports are {word(settings.get('reports_open'))}, flags are {word(settings.get('flags_open'))}."


# ── writes ────────────────────────────────────────────────────────────────────────────

def as_read(row):
    """Filters that hold only while the gym is as `row` was read: the same state, board, angle
    and report time. An update behind them cannot land on a gym a climber's report (or
    another run of this script) changed in between."""
    filters = [("id", "eq", row["id"]), ("state", "eq", row["state"])]
    for column in ("layout_id", "angle", "reported_at"):
        value = row.get(column)
        filters.append((column, "is", None) if value is None else (column, "eq", value))
    return filters


def update_gym(base_url, key, row, changes):
    """Write `changes` to the gym if it is still as read. False when it changed underneath."""
    return bool(rest.sb_patch(base_url, key, GYMS, as_read(row), changes, returning=True))


def changed_underneath(row):
    return (f"{row['id']} changed while this ran (it is no longer {row['state']} with what was read): a report "
            f"or another change got in first. That gym was not written; look again and re-run.")


def void_log_rows(base_url, key, ids):
    """Mark these report log rows voided, by id, so a report made after they were read is not
    swept up. Returns how many were marked."""
    ids, done = sorted(ids), 0
    for start in range(0, len(ids), CHUNK):
        done += len(rest.sb_patch(base_url, key, REPORTS,
                                  [("id", "in", ids[start:start + CHUNK]), ("voided", "is", False)],
                                  {"voided": True}, returning=True))
    return done


def set_changes(row, layout_id, angle, hold_sets=KEEP):
    """What confirming `row` with this board and angle changes, as {column: value}; empty when
    it is already confirmed that way. `hold_sets` KEEP keeps the gym's hold sets when the
    board stays the same and makes them not known when it changes."""
    if hold_sets is KEEP:
        same_board = row.get("layout_id") == layout_id and isinstance(row.get("hold_sets"), list)
        hold_sets = lib.known_hold_sets(layout_id, row["hold_sets"]) if same_board else None
    target = {"state": lib.CONFIRMED, "layout_id": layout_id, "angle": angle, "hold_sets": hold_sets}
    return {column: value for column, value in target.items() if row.get(column) != value}


def flags_reminder(base_url, key, gym_id):
    n = len(open_flags(base_url, key, gym_id))
    if n:
        print(f"{gym_id} has {count(n, 'open flag')}: when dealt with, "
              f"python3 scripts/gym_admin.py resolve {gym_id} --apply")


# ── flags, reports ────────────────────────────────────────────────────────────────────

def cmd_flags(args):
    base_url, key = credentials()
    at = now()
    flags = open_flags(base_url, key)
    if not flags:
        print("No open flags.")
    else:
        by_gym = {}
        for f in flags:
            by_gym.setdefault(f["gym_id"], []).append(f)
        gyms = gyms_by_id(base_url, key, by_gym)
        print(f"{count(len(flags), 'open flag')} on {count(len(by_gym), 'gym')}.")
        for gym_id in sorted(by_gym, key=lambda g: (-len(by_gym[g]), lib.id_number({"id": g}))):
            gym = gyms.get(gym_id)
            print()
            if gym is None:
                print(f"{safe(gym_id)} (not in the gyms table): {count(len(by_gym[gym_id]), 'open flag')}")
                now_listed = None
            else:
                now_listed = (gym.get("layout_id"), gym.get("angle"), gym.get("hold_sets"))
                has_board = gym.get("state") in lib.BOARD_STATES
                print(f"{label(gym)}: {count(len(by_gym[gym_id]), 'open flag')}")
                print(f"  now {safe(gym.get('state'))}" + (f": {describe_row(gym)}" if has_board else ""))
            for f in sorted(by_gym[gym_id], key=lambda f: f["id"], reverse=True):
                suggested = (f.get("suggested_layout_id"), f.get("suggested_angle"), f.get("suggested_hold_sets"))
                says = "no suggestion" if suggested[0] is None and suggested[1] is None \
                    else f"suggests {describe(*suggested)}"
                print(f"  #{f['id']}  {age(f.get('created_at'), at)}  {says}")
                listed = (f.get("listed_layout_id"), f.get("listed_angle"), f.get("listed_hold_sets"))
                if listed != now_listed:
                    print(f"      listed then: {describe(*listed)}")
                if f.get("note"):
                    print(f'      note: "{safe(f["note"])}"')
                print(f"      device {safe(f.get('device_id'))}" + ("  (signed in)" if f.get("user_id") else ""))
        print("\nAct with promote, set, undo or close; then `resolve GYM --apply` marks a gym's flags dealt with.")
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
                outcome = "applied, undone since" if r.get("voided") else "applied"
            else:
                outcome = "not applied (the gym already had a setup)" + (", voided" if r.get("voided") else "")
            print(f"  #{r['id']}  {age(r.get('created_at'), at)}  {who}: "
                  f"{describe(r.get('layout_id'), r.get('angle'), r.get('hold_sets'))}  [{outcome}]  "
                  f"device {safe(r.get('device_id'))}" + ("  (signed in)" if r.get("user_id") else ""))
    print()
    for line in usage_lines(base_url, key, at):
        print(line)


# ── promote, set ──────────────────────────────────────────────────────────────────────

def cmd_promote(args):
    gym_id = check_gym_id(args.gym)
    base_url, key = credentials()
    row = read_gym(base_url, key, gym_id)
    state = row["state"]
    if state == lib.CONFIRMED:
        print(f"{label(row)} is already confirmed ({describe_row(row)}): nothing to do.")
        return
    if state != lib.REPORTED:
        hint = ("it has no report to promote. To give it a setup yourself: set GYM --board … --angle …"
                if state == lib.UNCONFIRMED else "reopen it first (reopen GYM), then set its setup.")
        sys.exit(f"REFUSING: {label(row)} is {state}, not reported; {hint}")
    if not lib.is_valid_setup(row.get("layout_id"), row.get("angle")):
        sys.exit(f"REFUSING: {label(row)} is reported with {describe_row(row)}, which the app has no catalog "
                 f"for. Correct it with set GYM --board … --angle …, or undo the report.")
    banner(args.apply, "writing to the gyms table")
    print(f"promote  {label(row)}: reported -> confirmed, {describe_row(row)}")
    if not args.apply:
        print("\nDry run: 1 gym would be confirmed.")
        flags_reminder(base_url, key, gym_id)
        return
    if not update_gym(base_url, key, row, {"state": lib.CONFIRMED}):
        sys.exit("\n" + changed_underneath(row))
    print("\nDone: 1 gym confirmed.")
    flags_reminder(base_url, key, gym_id)
    print(NEXT)


def parse_hold_sets(text, layout_id):
    """--hold-sets as a value for `set_changes`: KEEP when not given, None for `unknown`,
    else the board's ids, sorted and without duplicates. ValueError names a bad one."""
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


def cmd_set(args):
    gym_id = check_gym_id(args.gym)
    try:
        layout_id, angle, _ = lib.parse_setup(args.board, args.angle)
        hold_sets = parse_hold_sets(args.hold_sets, layout_id)
    except ValueError as err:
        sys.exit(f"REFUSING: {err}. Nothing read, nothing written.")
    base_url, key = credentials()
    row = read_gym(base_url, key, gym_id)
    if row["state"] == lib.CLOSED:
        sys.exit(f"REFUSING: {label(row)} is closed. Reopen it first (reopen {gym_id} --apply), then set its setup.")
    changes = set_changes(row, layout_id, angle, hold_sets)
    after = dict(row, **changes)
    if not changes:
        print(f"{label(row)} is already confirmed with {describe_row(row)}: nothing to do.")
        return
    banner(args.apply, "writing to the gyms table")
    was = f"was {row['state']}" + (f": {describe_row(row)}" if row["state"] in lib.BOARD_STATES else "")
    print(f"set  {label(row)}: confirmed, {describe_row(after)}  ({was})")
    if not args.apply:
        print("\nDry run: 1 gym would be set.")
        flags_reminder(base_url, key, gym_id)
        return
    if not update_gym(base_url, key, row, changes):
        sys.exit("\n" + changed_underneath(row))
    print("\nDone: 1 gym set and confirmed.")
    flags_reminder(base_url, key, gym_id)
    print(NEXT)


# ── undo ──────────────────────────────────────────────────────────────────────────────

def void_stragglers(base_url, key, gym_id, seen):
    """Void the reports that lost to the report just undone but were logged after this script
    read the gym's log rows (`seen`, their ids). Read once, after the gym is unconfirmed again:
    left live, such a row would answer its device "already sent" for a gym with no setup.

    A report that arrives after the gym was cleared is applied, and it and the reports that
    lose to it belong to the gym's new setup: only not-applied rows older than the first new
    applied one are voided."""
    fresh = [r for r in live_log_rows(base_url, key, [gym_id]) if r["id"] not in seen]
    new_report = min((log_order(r) for r in fresh if r.get("applied")), default=None)
    return void_log_rows(base_url, key, [r["id"] for r in fresh if not r.get("applied")
                                         and (new_report is None or log_order(r) < new_report)])


def undo_gyms(args, base_url, key, reported, leftovers, log_rows, stale=()):
    """Return the `reported` gyms to unconfirmed and void `log_rows`, the live log rows of
    those gyms and of `leftovers` (gyms already unconfirmed that still have live rows, from a
    run that stopped halfway). `stale` are log rows voided on their own, their gyms untouched.
    Prints the tail and exits non-zero if a gym changed underneath."""
    by_gym = {}
    for r in log_rows:
        by_gym.setdefault(r["gym_id"], []).append(r["id"])
    if not args.apply:
        print(f"\nDry run: {count(len(reported), 'gym')} would return to unconfirmed, "
              f"{count(len(log_rows) + len(stale), 'log row')} would be voided.")
        return
    undone, lost, voided = 0, [], 0
    for row in reported:
        if not update_gym(base_url, key, row, {"state": lib.UNCONFIRMED, **CLEARED}):
            lost.append(row)
            continue
        undone += 1
        seen = by_gym.get(row["id"], [])
        voided += void_log_rows(base_url, key, seen)
        voided += void_stragglers(base_url, key, row["id"], set(seen))
    for row in leftovers:
        voided += void_log_rows(base_url, key, by_gym.get(row["id"], []))
    voided += void_log_rows(base_url, key, [r["id"] for r in stale])
    print(f"\nDone: {count(undone, 'gym')} returned to unconfirmed, {count(voided, 'log row')} voided "
          f"(kept, and no longer counted against a device). Anyone can report those gyms again.")
    if undone:
        print(NEXT)
    if lost:
        sys.exit("\n" + "\n".join(changed_underneath(row) for row in lost))


def cmd_undo(args):
    if args.gym and (args.since or args.device):
        sys.exit("Give a gym, or --since and/or --device, not both: `undo GYM` takes back one gym's report, "
                 "`undo --since TIME [--device ID]` every report in a window.")
    if not (args.gym or args.since or args.device):
        sys.exit("undo what? Give a gym (undo gym-0042), a window (undo --since 3h) or a device (undo --device ID).")
    if args.gym:
        return undo_one(args)
    return undo_many(args)


def undo_one(args):
    gym_id = check_gym_id(args.gym)
    base_url, key = credentials()
    row = read_gym(base_url, key, gym_id)
    state = row["state"]
    if state == lib.CONFIRMED:
        sys.exit(f"REFUSING: {label(row)} is confirmed, not reported; undo only takes back a climber's report. "
                 f"To correct its setup use `set`; if the gym is gone use `close`.")
    if state == lib.CLOSED:
        sys.exit(f"REFUSING: {label(row)} is closed, not reported. `reopen` returns it to unconfirmed.")
    log_rows = live_log_rows(base_url, key, [gym_id])
    if state == lib.UNCONFIRMED and not log_rows:
        print(f"{label(row)} is unconfirmed and has no live report log rows: nothing to undo.")
        return
    banner(args.apply, "writing to the gyms table and the report log")
    if state == lib.REPORTED:
        print(f"undo  {label(row)}: reported -> unconfirmed, clearing {describe_row(row)}; "
              f"{count(len(log_rows), 'log row')} to void")
        undo_gyms(args, base_url, key, [row], [], log_rows)
    else:
        print(f"undo  {label(row)}: already unconfirmed; {count(len(log_rows), 'log row')} still to void")
        undo_gyms(args, base_url, key, [], [row], log_rows)
    flags_reminder(base_url, key, gym_id)


def undo_many(args):
    at = now()
    since = device = None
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
    base_url, key = credentials()

    filters = [("applied", "is", True), ("voided", "is", False)]
    scope = []
    if since is not None:
        filters.append(("created_at", "gte", since.isoformat()))
        scope.append(f"since {utc(since)}")
    if device:
        filters.append(("device_id", "eq", device))
        scope.append(f"from device {device}")
    scope = " ".join(scope)
    matches = rest.table_rows(base_url, key, REPORTS, columns=("id", "gym_id", "device_id", "created_at"),
                              filters=filters)
    if not matches:
        print(f"No applied report {scope} is still in force: nothing to undo.")
        return
    matched = {}  # gym id -> its matching log rows
    for m in matches:
        matched.setdefault(m["gym_id"], []).append(m)
    gyms = gyms_by_id(base_url, key, matched)
    live = {}     # gym id -> its live log rows, applied or not
    for r in live_log_rows(base_url, key, [g for g, row in gyms.items()
                                           if row["state"] in (lib.REPORTED, lib.UNCONFIRMED)]):
        live.setdefault(r["gym_id"], []).append(r)
    reported, leftovers, alone, stale, stale_lines, when = [], [], [], [], [], {}
    for gym_id in sorted(matched, key=lambda g: lib.id_number({"id": g})):
        row = gyms.get(gym_id)
        if row is None:
            alone.append(f"{safe(gym_id)}: not in the gyms table, left alone")
        elif row["state"] == lib.REPORTED:
            # The gym's setup is its NEWEST live applied report. A matching row older than that
            # was left live by an undo that stopped halfway, and the gym has been reported
            # again since: taking the gym back would wipe a report this run was not asked about.
            newest = max((r for r in live.get(gym_id, []) if r.get("applied")), key=log_order, default=None)
            if newest is not None and newest["id"] in {m["id"] for m in matched[gym_id]}:
                reported.append(row)
                when[gym_id] = newest.get("created_at")
            else:
                stale += matched[gym_id]
                stale_lines.append(f"{label(row)}: log row {', '.join('#' + str(m['id']) for m in matched[gym_id])}; "
                                   f"the gym keeps {describe_row(row)}")
        elif row["state"] == lib.UNCONFIRMED:
            leftovers.append(row)
        else:
            alone.append(f"{label(row)}: {row['state']}, left alone" +
                         (" (you promoted or set it since)" if row["state"] == lib.CONFIRMED else ""))
    log_rows = [r for row in reported + leftovers for r in live.get(row["id"], [])]

    banner(args.apply, "writing to the gyms table and the report log")
    print(f"{count(len(matches), 'applied report')} {scope}, on {count(len(gyms), 'gym')}.")
    if reported:
        print(f"\nStill reported: return to unconfirmed ({len(reported)}):")
        for row in reported:
            print(f"  undo  {label(row)}: {describe_row(row)}, reported {age(when.get(row['id']), at)}")
    if leftovers:
        print(f"\nAlready unconfirmed, log rows still to void ({len(leftovers)}):")
        for row in leftovers:
            print(f"  {label(row)}")
    if stale_lines:
        print(f"\nReported again since, by a report outside this undo: gym left alone, only the stale log row "
              f"voided ({len(stale_lines)}):")
        for line in stale_lines:
            print(f"  {line}")
    if alone:
        print(f"\nNot undone ({len(alone)}):")
        for line in alone:
            print(f"  {line}")
    undo_gyms(args, base_url, key, reported, leftovers, log_rows, stale)


# ── close, reopen, resolve ────────────────────────────────────────────────────────────

def cmd_close(args):
    gym_id = check_gym_id(args.gym)
    base_url, key = credentials()
    row = read_gym(base_url, key, gym_id)
    if row["state"] == lib.CLOSED:
        print(f"{label(row)} is already closed: nothing to do.")
        return
    banner(args.apply, "writing to the gyms table")
    had = f", clearing {describe_row(row)}" if row["state"] in lib.BOARD_STATES else ""
    print(f"close  {label(row)}: {row['state']} -> closed{had}")
    if not args.apply:
        print("\nDry run: 1 gym would be closed.")
        flags_reminder(base_url, key, gym_id)
        return
    if not update_gym(base_url, key, row, {"state": lib.CLOSED, **CLEARED}):
        sys.exit("\n" + changed_underneath(row))
    print("\nDone: 1 gym closed. It is no longer on the map; `reopen` brings it back as unconfirmed.")
    flags_reminder(base_url, key, gym_id)
    print(NEXT)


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
    if not args.apply:
        print("\nDry run: 1 gym would be reopened.")
        return
    if not update_gym(base_url, key, row, {"state": lib.UNCONFIRMED, **CLEARED}):
        sys.exit("\n" + changed_underneath(row))
    voided = void_log_rows(base_url, key, [r["id"] for r in log_rows])
    print(f"\nDone: 1 gym reopened as unconfirmed, {count(voided, 'log row')} voided. "
          f"Give it a setup with `set`, or leave it for a climber to report.")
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

def main():
    ap = argparse.ArgumentParser(
        description="The owner's tool for gym states, setups, climbers' reports and flags.",
        epilog="Every change is a dry run until you add --apply. See the top of this file for what each one does.")
    sub = ap.add_subparsers(dest="command", required=True, metavar="COMMAND")

    def command(name, fn, text, writes=True):
        p = sub.add_parser(name, help=text, description=text)
        if writes:
            p.add_argument("--apply", action="store_true", help="write (default: dry run)")
        p.set_defaults(run=fn)
        return p

    command("flags", cmd_flags, "list open flags grouped by gym, with each suggestion and note", writes=False)
    p = command("reports", cmd_reports, "list recent reports and the last 24 hours' use of the limits", writes=False)
    p.add_argument("--limit", type=int, default=DEFAULT_RECENT, metavar="N",
                   help=f"how many recent reports to list (default {DEFAULT_RECENT})")

    command("promote", cmd_promote, "confirm a reported gym with the setup the climber reported") \
        .add_argument("gym", metavar="GYM", help="the gym's id, gym-0042")
    p = command("set", cmd_set, "set or correct a gym's setup; the gym becomes confirmed")
    p.add_argument("gym", metavar="GYM", help="the gym's id, gym-0042")
    p.add_argument("--board", required=True, help="2016, Masters 2017, Masters 2019, 2024, Mini 2020 or Mini 2025")
    p.add_argument("--angle", required=True, help="25 or 40 (a Mini has 40 only)")
    p.add_argument("--hold-sets", metavar="IDS", help="the board's hold-set ids, 5,6,7, or `unknown` "
                   "(default: kept when the board stays the same, else not known)")
    p = command("undo", cmd_undo, "take back a climber's report: one gym, or every report in a window")
    p.add_argument("gym", metavar="GYM", nargs="?", help="the gym's id, gym-0042 (or use --since / --device)")
    p.add_argument("--since", metavar="TIME", help="every report since: 2026-12-14, 2026-12-14T09:30 (UTC), 3h, 2d")
    p.add_argument("--device", metavar="ID", help="only reports from this device id")
    for name, fn, text in (("close", cmd_close, "close a gym: clear its setup and take it off the map"),
                           ("reopen", cmd_reopen, "return a closed gym to unconfirmed"),
                           ("resolve", cmd_resolve, "mark a gym's open flags as dealt with")):
        command(name, fn, text).add_argument("gym", metavar="GYM", help="the gym's id, gym-0042")
    for name, fn, text in (("pause", cmd_pause, "refuse new reports, flags or both until resumed"),
                           ("resume", cmd_resume, "accept reports, flags or both again")):
        p = command(name, fn, text)
        p.add_argument("--reports", action="store_true", help="only reports (neither flag: both)")
        p.add_argument("--flags", action="store_true", help="only flags (neither flag: both)")

    args = ap.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
