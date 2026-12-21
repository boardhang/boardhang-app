---
title: Let a signed-out caller write only through SECURITY DEFINER functions, and test the revokes against Supabase's default privileges
date: 2026-12-14
category: docs/solutions/architecture-patterns
module: Supabase migrations / gym directory (0019_gyms.sql)
problem_type: architecture_pattern
component: database
severity: high
applies_when:
  - "A feature needs a write from a caller with no account (the `anon` role)"
  - "A migration REVOKEs table or function privileges instead of leaving Supabase's defaults and letting RLS gate rows"
  - "Limits on anonymous use must hold when calls arrive at the same time"
  - "You run supabase/migrations/tests/run_rls_test.sh many times in a row"
related_components:
  - authentication
  - testing_framework
tags: [supabase, postgres, anon, security-definer, revoke, default-privileges, advisory-lock, rate-limit, rls, docker]
---

# Let a signed-out caller write only through SECURITY DEFINER functions, and test the revokes against Supabase's default privileges

## Context

A climber can tell Boardhang which board a gym has without an account
([gym-directory.md](../../gym-directory.md)). That made `0019_gyms.sql` the schema's first
migration with functions the `anon` role may execute, and its first write path for a
signed-out caller. Every earlier function is granted to `authenticated` only.

Two things are easy to get wrong here, and neither shows up in a client test:

- A hosted Supabase project grants every table, sequence and function that `postgres`
  creates in `public` to `anon` and `authenticated` in full, at the moment it is created.
  A new table is writable by anyone unless RLS or a revoke says otherwise.
- The existing test runner stood in for those defaults with a block of GRANTs issued
  *after* the migrations. That cannot test a migration that revokes.

## Guidance

### 1. The functions are the only client write path

- Tables: `revoke all ... from public, anon, authenticated` on every table and id sequence
  the migration creates, then grant back exactly what is meant (`select` on `gyms` and
  nothing else). RLS is on for all of them as a second layer, with no policy on the tables
  a client must never touch, so they stay closed even if a privilege is granted back by
  mistake.
- Functions: `security definer`, `set search_path = ''`, every object schema-qualified,
  `revoke all on function ... from public, anon, authenticated`, then
  `grant execute ... to anon, authenticated`. A private helper gets the revoke and no grant.
- Grant the service role explicitly too (`grant all ... to service_role`), so the owner's
  scripts do not rest on the project's defaults either.

Revoke first, then grant, for every object. The end state is then the same on a project
whose defaults grant everything and on one whose defaults grant nothing.

`revoke ... from public` alone is the trap. It takes away the right every role has by
default and leaves the grants the project made to `anon` and `authenticated` by name, so the
function stays callable through the API while its comment says it is private. The two
session nudge helpers of 0012 and 0013 were left open this way until
`0022_session_nudge_helpers_private.sql` revoked them by name, and ten functions meant for
signed-in people stayed open to signed-out callers until
`0023_signed_in_only_functions.sql` did the same. A revoke also takes away only what the role
running it gave, and answers with a warning when that is nothing: 0023 reads the privilege
list again after its revoke and raises if it did not take hold. Who is on the revoke depends
on who calls the function: one for signed-in people is revoked from `public` and `anon` and
granted to `authenticated`; a helper only a trigger runs is revoked from all three and
granted to nobody. In a test, read the privilege
list entry by entry (`aclexplode(proacl)`): `has_function_privilege('anon', ...)` also
answers true for a function that only PUBLIC may run, and it answers true for a superuser
owner whatever the list says.

### 2. Give the caller very little to decide

- Check every argument before anything is read or written. Types do part of it (a `uuid`
  device id is refused by its type). One `immutable` helper holds what the app supports, so
  two functions cannot drift apart.
- The one free text (a note) is cleaned, not trusted: control and bidirectional characters
  removed, made one line, cut to a fixed length.
- No dynamic SQL.
- Answer only with what is already public. A closed gym answers exactly like one that does
  not exist.

### 3. Return values, do not raise

Every outcome a client must tell apart is a `result` in the returned JSON (`applied`,
`already_known`, `already_sent`, `limit`, `invalid`, `unknown_gym`, `no_setup`). A raised
error reaches a client looking like an outage; a returned value cannot be mistaken for one.
The functions raise only for a fault in the setup (a transaction above READ COMMITTED) and
for a unique violation they do not recognise, which is matched by constraint name so that
an unrelated collision cannot pass for "already sent".

### 4. First write wins by one conditional update

```sql
update public.gyms g
set state = 'reported', layout_id = p_layout_id, angle = p_angle, ...
where g.id = p_gym_id and g.state = 'unconfirmed';
v_applied := found;
```

Whether a row changed is the answer, and it is what the log row records. There is no
read-then-write for two callers to interleave in. The update and the log insert sit in one
block, so they stand or fall together.

### 5. Count limits under advisory locks, in a fixed order

The limits are counts over the log tables for the last 24 hours. A count is a plain read,
so two simultaneous calls could each see room. Each count is taken under
`pg_advisory_xact_lock`:

1. the caller's device key, before that device's own checks (already sent, its daily 5);
2. one fixed key for all devices, before the all-devices count (200).

Always in that order, and both functions use the same two keys. A call waiting for the
second lock holds only its own device's lock, which no other device's call asks for, so
they cannot deadlock. A device that repeats itself or is over its own limit returns before
the second lock and never queues the others.

This relies on READ COMMITTED, where each statement in a volatile function sees what the
previous lock holder committed. Both functions check `transaction_isolation` and raise at
any other level. The owner's scripts do not take the locks, so the report function reads
the gym row `for update`.

Decide what counts, and say it in the migration: here every row written in the window
counts, a report that did not apply and a voided one included, so undoing a burst does not
hand out a fresh allowance. A refused call writes no row and uses nothing.

The device id is a random UUID the browser keeps. It is not a secret and can be rotated, so
the per-device limits only slow an honest client. The all-devices limit, a pause switch in
a table only the service role can write, and a bulk undo are the real ceiling.

### 6. Test the revokes against default privileges loaded BEFORE the migration

`supabase/migrations/tests/stub_default_privileges.sql` runs
`alter default privileges in schema public grant all on tables | sequences | functions to
anon, authenticated`, and is the first file in the 0019 chain of `run_rls_test.sh`. The
tables are then created with the default grants, as on the hosted project, and the
migration's own REVOKEs are what take them away. The runner's post-migration grant block
does not name the 0019 tables.

Granting after the migration would have hidden a missing revoke in both directions:

- a grant issued after the migration undoes the revoke, so "permission denied" could never
  be asserted;
- leaving the grant out leaves the table with no privileges whether or not the revoke was
  written, so "permission denied" passes on a migration that revoked nothing.

Two more choices make every privilege statement load-bearing in the test:

- The stub creates `service_role` and gives it **no** defaults, so dropping the migration's
  grant to it fails an assertion.
- The assertion file begins by proving the defaults are in force: it creates a probe table,
  sequence and function and checks their grants, so a chain that forgets the stub fails
  instead of passing for the wrong reason.

The assertion file (`tests/0019_gyms_rls.sql`) also covers what a single connection cannot:
races over two real connections with `dblink` (two devices on one gym, one device twice,
the last slot under each limit, the owner changing a gym while a report is in flight), and
RLS as a second layer with the table privileges handed back.

### 7. Prove the hosted path once, by hand

The throwaway Postgres has no API in front of it. The signed-out smoke test in
[gym-directory.md](../../gym-directory.md#the-signed-out-smoke-test) runs with the public
key against the hosted project before the app that calls the functions ships. Include one
call that passes validation and still writes nothing (a valid board, a gym id that does not
exist): it runs every check and both locks, which a call refused at the first check does
not.

## What bit

**The runner leaked one Docker volume per container and filled the disk.** The
`postgres:16-alpine` image declares its data directory as a volume, so every container gets
an anonymous one of about 50 MB. The runner's cleanup was `docker rm -f`, which removes the
container and leaves the volume. One full run starts a container per case. After about 145
runs, most of them repeats made while removing one statement at a time from the migration
to see an assertion fail, the disk was full and Docker Desktop stopped.

- The runner's cleanup is `docker rm -f -v`, which removes the anonymous volume with the
  container.
- Keep such repeat runs sequential, not in parallel.
- When disk space drops for no clear reason, look at `docker volume ls` and prune
  (`docker volume prune`).

## Why This Matters

A table left on Supabase's defaults with RLS forgotten, or a function left executable by
`public`, is open to anyone holding the public key, which ships in the app. For a write
path with no sign-in there is no user to hold to account, so the whole of the protection is
what the database refuses. A test that cannot fail when a revoke is missing gives no
evidence about that.

## When to Apply

- Any migration that grants `anon` execute on a function that writes.
- Any migration that revokes privileges: load `stub_default_privileges.sql` first in its
  chain and keep its tables out of the runner's grant block.
- Not needed for a migration that leaves the defaults alone and gates rows with RLS; the
  grant-after pattern in
  [testing-supabase-rls-rpc-migrations-locally.md](../developer-experience/testing-supabase-rls-rpc-migrations-locally.md)
  is right for those.

## Related

- `supabase/migrations/0019_gyms.sql` — the migration; its header lists the same reasoning
  next to the code.
- `supabase/migrations/tests/stub_default_privileges.sql`,
  `supabase/migrations/tests/0019_gyms_rls.sql`, `supabase/migrations/tests/run_rls_test.sh`.
- `supabase/migrations/0011_beta_user_submissions.sql` — `enforce_beta_pending_cap()`, the
  earlier use of `pg_advisory_xact_lock` for a cap.
- [testing-supabase-rls-rpc-migrations-locally.md](../developer-experience/testing-supabase-rls-rpc-migrations-locally.md)
  — the harness this builds on.
- [gym-directory.md](../../gym-directory.md) — the subsystem, the limits and the owner's
  runbook.
