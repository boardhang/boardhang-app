---
title: An admin script reads every row the table can hold, and narrows only what it writes
date: 2026-12-16
category: docs/solutions/design-patterns
module: Owner scripts for the gym directory (scripts/gym_admin.py, gym_lib.py, confirm_gyms.py)
problem_type: design_pattern
component: tooling
severity: high
applies_when:
  - "A script validates rows it reads from a table that a public function also writes"
  - "The same rule exists twice, once in SQL and once in a script, and the two can drift"
  - "A command makes two writes that no transaction joins (a row, then its log)"
  - "A write is guarded by a compare-and-set and the HTTP layer retries failed requests"
related_components:
  - database
  - testing_framework
tags: [owner-scripts, validation, postgrest, compare-and-set, retry, idempotent-rerun, undo, supabase, gym-directory]
---

# An admin script reads every row the table can hold, and narrows only what it writes

## Context

A gym's row holds a list of boards, and each board may carry hold-set ids
([gym-directory.md](../../gym-directory.md)). Two places check those ids, and they did not
agree:

- The database (`0019_gyms.sql`) checks a climber's report **by range only**: at most 12
  ids from 1 to 99. That is on purpose: the app shows only the ids its registry has for a
  board and ignores the rest, and the function must not need a migration for every new
  hold set.
- The owner's script (`gym_admin.py`) checked every board of a gym it read **against the
  registry**: the ids had to be that board's own.

So one signed-out report of a MoonBoard 2024 with hold set `1` (a 2016 id) put a board on
the gym that the script called unreadable. Every command starts by reading the gym, so
`undo`, `promote`, `add-board`, `remove-board`, the bulk undo and `confirm_gyms.py` all
refused that gym with "holds boards this script cannot read". The emergency path for junk
reports could not remove the one kind of junk a caller can choose to send. Tests did not
see it, because every fixture used hold sets the board has. The code review found it; five
reviewers reported it independently.

## Guidance

### 1. Read with the table's rule, write with your own

A script that works on rows someone else can write accepts everything the table's own
checks accept. Its stricter idea of a good value is applied to what it **writes**, never
to what it **reads**.

```python
# gym_lib.py: the table's row check (gym_boards_are_valid), not the registry's hold sets.
def is_row_board(entry):
    if not isinstance(entry, dict) or set(entry) != set(ROW_BOARD_KEYS):
        return False
    hold_sets = entry["hold_sets"]
    return (is_valid_setup(entry["layout_id"], entry["angle"]) and entry["state"] in BOARD_STATES
            and (hold_sets is None or (is_int_list(hold_sets) and len(hold_sets) <= 12
                                       and all(1 <= i <= 99 for i in hold_sets)
                                       and all(a < b for a, b in zip(hold_sets, hold_sets[1:])))))
```

```python
# gym_admin.py: the narrowing happens where the owner puts their name to the value.
def as_confirmed(entry):
    return dict(entry, hold_sets=lib.known_hold_sets(entry["layout_id"], entry["hold_sets"]), state=lib.CONFIRMED)
```

A board the script only passes through (another board of the same gym) is written back
exactly as it was read. When narrowing leaves nothing, the result is "not known"
(`None`), not "none" (`[]`): a list of ids that say nothing about this board is not a
statement that the wall is empty.

"Refuse what I cannot read" stays right for a row the table itself could not hold (an
unknown layout, a missing key). That is damage, and a write on top of it would guess.

### 2. Order two writes so that running the command again finishes it

The scripts write through PostgREST, one request per write, with no transaction around a
gym and its log rows. A command that can stop between its writes must leave a state the
same command picks up:

- `reopen` voids the gym's log rows **first** and writes the gym **last**. A closed gym
  takes no report, so nothing new is logged in between, and a run that stops leaves a
  closed gym, which `reopen` accepts again. The other order left an open gym with live log
  rows that no command would void.
- A bulk `undo` finds its work through the applied report. It voids that row **last**:
  until then it is live, and "a live applied report whose board is off its gym" is what the
  next run looks for.

The rule: the write that the next run uses to find the work goes last.

### 3. A compare-and-set that matched nothing may be your own retry

Every gym write is `PATCH … where id = ? and updated_at = ?`, and a trigger changes
`updated_at` on every write. The HTTP helper sends a request again after a 429, a 5xx
answer or a network error. When
the first attempt lands and only its answer is lost, the retry matches no row, which looks
exactly like "someone else changed the gym".

```python
written = rest.sb_patch(base_url, key, GYMS, as_read(row), changes, returning=True)
if written:
    return written[0]
now = rest.table_rows(base_url, key, GYMS, columns=GYM_COLUMNS, filters=[("id", "eq", row["id"])])
if now and all(now[0].get(column) == value for column, value in changes.items()):
    return now[0]          # the row holds what was sent: written
return None                # it holds something else: changed underneath
```

Without the second read, an undo whose gym write landed stopped before voiding its log
rows and told the owner to run it again.

### 4. Pin the copies to each other with a test

The script holds copies of values that live elsewhere: the daily limits (SQL literals) and
the note the app sends with an added board. A test reads the other file and compares:

```python
limits = lambda body: [int(n) for n in re.findall(r"if v_recent >= (\d+) then", body)]
self.assertEqual(limits(report_fn), [5, mod.REPORT_LIMIT, 1, mod.FURTHER_LIMIT])
```

## Why This Matters

The owner's commands are the only way to correct what a public function wrote. A reader
that is stricter than the writer turns any value in the gap into a row that cannot be
corrected, and a caller chooses the value. Here the gap was one integer in a JSON list.

The same holds in time: a script that stops halfway is normal (a closed laptop, a 502),
and "run it again" is only an answer if the second run can see what the first left.

## When to Apply

- Before adding validation to a reader: find the rule the writer enforces and accept at
  least that. Put the stricter rule on the write path.
- When a fixture file only holds "nice" values: add one row with every value the table
  accepts and the app would not produce, and run each command against it.
- When a command makes more than one write: write down what the row and the log look like
  after each possible stop, and check that a rerun starts from each of them.
- When a compare-and-set sits behind a retrying client: decide what "no row matched"
  means before the first 502 decides it for you.

## Examples

The test that would have caught the first one runs every command against one such board:

```python
foreign = board(3, 40, [1, 5], state=R)          # MoonBoard 2024 has hold sets 5 to 10
cases = (
    (["undo", "gym-0001"], ("unconfirmed", [])),
    (["remove-board", "gym-0001", "--board", "2024", "--angle", "40"], ("unconfirmed", [])),
    (["promote", "gym-0001"], ("confirmed", [(3, 40, [5], "confirmed")])),
    (["add-board", "gym-0001", "--board", "2016", "--angle", "40"],
     ("confirmed", [(2, 40, None, "confirmed"), (3, 40, [1, 5], "reported")])),
    (["close", "gym-0001"], ("closed", [])),
)
```

A stop between two writes is tested by a wrapper around the fake server that fails one
request, followed by a second run of the same command:

```python
def stopping(req, timeout=None):
    if req.get_method() == "PATCH" and len(server.writes) == 1:
        raise http_error(400, b"boom")
    return server(req, timeout)

self.run_cli(["reopen", "gym-0001", "--apply"], server, urlopen=stopping)   # exits 1, gym still closed
self.run_cli(["reopen", "gym-0001", "--apply"], server)                     # finishes
```

## Related

- [Anonymous writes through SECURITY DEFINER functions](../architecture-patterns/anonymous-writes-through-security-definer-functions.md):
  the functions whose range-only check this is about.
- [Testing Supabase RLS and RPC migrations locally](../developer-experience/testing-supabase-rls-rpc-migrations-locally.md)
- [The owner's commands](../../gym-directory.md) in the gym directory doc.
