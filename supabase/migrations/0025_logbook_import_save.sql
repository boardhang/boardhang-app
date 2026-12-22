-- 0025_logbook_import_save.sql
-- Logbook import, the second of two files: the part that writes climbs into a logbook.
-- 0024_logbook_import_jobs.sql is the first. It holds every table of the import and every
-- column but one; this file needs it, and nothing in 0024 needs this file.
--
-- What it is for. An imported climb carries a hidden mark, ascents.imported (0024). This file
-- decides who may write that mark, lets the import write many climbs without nudging a live
-- session once for each, gives a problem's holds the fingerprint by which a waiting climb
-- finds its problem in the catalog, and gives the owner a list of the problems most waited
-- for. And it holds the save: the one function through which the import service hands over
-- the climbs of a request, and which turns them into logbook rows and waiting climbs.
--
-- One extension, one column, five functions, one trigger, one index and one view:
--   • uuid-ossp, in the `extensions` schema. An imported send gets a computed id (a UUIDv5),
--     so that importing the same logbook again adds only what is new.
--   • logbook_import_config.id_secret — a random value that those ids are worked out with.
--                                      Made by the database when the column is added, and
--                                      read by the save alone.
--   • ascents_pin_imported()         — a trigger function, and the BEFORE INSERT OR UPDATE
--                                      trigger of the same name on ascents: the pin on the
--                                      mark.
--   • logbook_import_quiet_nudges()  — sets the quiet flag for the rest of the transaction
--                                      that calls it. No client role may execute it.
--   • ascents_emit_activity()        — the function behind 0012's trigger on ascents,
--                                      REPLACED: 0012's body, and an early return while the
--                                      quiet flag is set. The trigger itself is not touched.
--   • catalog_hold_key(jsonb)        — the fingerprint of a problem's holds. No client role
--                                      may execute it.
--   • catalog_problems_hold_key_idx  — an index on the catalog by board, angle and
--                                      fingerprint.
--   • logbook_import_most_waited     — a view for the owner: the problems imported climbs
--                                      wait for, most people first. No client access.
--   • logbook_import_save()          — the save. For the import service: it raises for every
--                                      other caller.
--
-- NOT YET IN THIS FILE: the release of waiting climbs with its schedule, and the removal of
-- imported climbs. Until they are here a climb that waits stays waiting until a later import
-- of its person finds its problem in the catalog (rule 3 of a save), and nothing takes the
-- mark off a climb but its person's own write (see THE MARK).
--
-- THE MARK: WHO MAY WRITE IT
--   A write that arrives as `anon` or `authenticated` cannot change ascents.imported. Those
--   are the two roles a person's request through the API runs as, so this is every write a
--   person makes. On an insert the mark is stored false, whatever was sent. On an update it
--   keeps the value the row had, whatever was sent, with two exceptions, in which the person's
--   write takes the mark OFF (no write of theirs can put it on):
--     a. a deleted climb that still has the mark is brought back (`deleted` goes from true to
--        false), or
--     b. `tries` or `sent` changes on a marked climb that was not a send.
--   The app keeps a day's tries on one row per problem: it gives that row a random id, finds
--   it again by person, problem and day, and adds to it. So a try logged by hand can land on a
--   row an import made. From then on the row holds the person's own numbers, and without (b) a
--   later removal of imported climbs would take it along. A change to anything else (stars,
--   comment, date, grade vote), and any change to an imported send, keeps the mark.
--
--   The trigger knows the writer by `current_user`, which is why its function is NOT
--   SECURITY DEFINER: it has to run as the role that writes. A write as any other role is
--   left as it is: the table owner in the SQL Editor, the service role, and above all a
--   SECURITY DEFINER function made by the role that applies this file, which is what the save
--   is, and what the release and the removal will be. Inside those, `current_user` is that
--   role, so they write the mark as they see fit, and the two exceptions are not applied to
--   them.
--   A setting is not used for this. 0011 records that a signed-in session can set a custom
--   setting for itself; it cannot choose the role it arrives as.
--
-- THE QUIET FLAG
--   0012's trigger nudges a person's live sessions once for every climb written. An import
--   writes hundreds in one go, so the save does, and the release and the removal will,
--       perform public.logbook_import_quiet_nudges();
--   before it writes, and afterwards call 0012's public.emit_ascent_activity(person, board)
--   once for each board it touched. That function is not changed, and the flag does not
--   quiet it.
--   The flag is the custom setting `logbook_import.quiet`, set for the calling transaction
--   only, and its value is that transaction's id. ascents_emit_activity() returns early only
--   when the setting names the transaction that is doing the write. So the flag ends with its
--   transaction twice over: the setting is dropped at commit or rollback, and a value left
--   behind by any other means names a transaction that is over and quiets nothing. (The API
--   serves one person after another on the same connections; a flag that outlived its
--   transaction would silence the next person's nudges.) Unset, empty, or anything else: the
--   nudge goes out as before.
--   Unlike the mark, this may rest on a setting. A session that sets it for itself, to the id
--   of its own transaction, quiets its own nudge for that one transaction and gains nothing:
--   the nudge only tells the person's own crew to read again, and the pin does not look at
--   the setting. A filter on the mark would be wrong here: a hand edit of an imported climb
--   must still nudge the crew.
--
-- THE FINGERPRINT
--   catalog_hold_key(holds) gives the key that hold_key() in scripts/catalog_lib.py gives for
--   the same holds, which is the `hold_key` of the snapshots in catalog-data/: every hold
--   written as "c,r,t", those texts sorted and joined with ";", hashed with SHA-256, in hex.
--   An empty list is the hash of the empty text. No value and JSON null count as an empty
--   list, as in the Python.
--   The sort is `collate "C"`: byte order, which in a UTF-8 database is the code point order
--   Python sorts by. Left to the database's own collation the order can differ (a collation
--   that passes over the commas puts "10,1,right" before "1,10,right"), and the key with it.
--   A value that is not a list of holds has NO key (null), which matches nothing, and the
--   function never raises: it sits in an index on the catalog, where an error would refuse
--   the catalog write. A hold is an object whose `c` and `r` are whole numbers and whose `t`
--   is text. One hold that is not makes the whole value keyless, so that no key is ever made
--   from part of a list. On such values the Python does something else (it raises on some and
--   makes a key from others); the catalog holds none of them. One thing the function cannot
--   see: jsonb does not keep how a number was written, so 1e2 is the whole number 100 here.
--   IMMUTABLE is true of it: the result depends on the argument and on nothing else.
--   (convert_to is marked STABLE because it reads the database's encoding, which a database
--   never changes.) The index keeps each key as it was computed when its row was written. If
--   this function is ever changed to give another result, rebuild the index:
--       reindex index public.catalog_problems_hold_key_idx;
--
--   Why an index on the function and not a stored key: the catalog table holds a problem's
--   holds and no key, and it is written from more than one place (the catalog import, the
--   Table Editor). A stored key would have to be filled in by every one of them, or by a
--   trigger on the catalog, and could then disagree with the holds beside it. The index
--   computes the key inside the database as a row is written, and there is nothing to keep in
--   step. It costs a catalog write some tens of microseconds a row.
--   The index runs the function as whoever writes the catalog row, so that role needs EXECUTE
--   on it. The table owner has it, and the service role, which the catalog import writes as,
--   is granted it below. No client role can write the catalog, and reading it needs no right
--   on the function.
--
-- THE VIEW
--   logbook_import_most_waited has one row for each problem that climbs wait for: the board
--   (layout_id), the angle, the name most of those climbs carry, the fingerprint (hold_key),
--   and how many people and how many climbs wait. Most people first, then most climbs. The
--   owner reads it in the dashboard to see which problems the catalog should get next.
--   It is made with security_invoker: it reads the waiting table with the rights of whoever
--   asks, never with its owner's. Every privilege on it is revoked from PUBLIC, anon and
--   authenticated. Were SELECT on it granted back by mistake, the read would still be refused
--   at the waiting table, which has no client privilege and no policy (0024).
--
-- THE SAVE
--   logbook_import_save(p_job uuid, p_rows jsonb, p_left_out integer) returns jsonb. The
--   import service is written against this, and so is the app, which shows the counts: change
--   it only together with them.
--
--   The import service calls it once for a request it has picked up (0024), when it has the
--   person's climbs. p_job is the request, p_rows the list of climbs, p_left_out the number of
--   climbs the import service left out of the list itself. Like the seven functions of 0024
--   it raises SQLSTATE 42501 ("not the import service") for every other caller, and it
--   writes: call it with POST.
--     {"result": "ok", "added": n, "already_there": n, "waiting": n, "left_out": n}
--         The request was running. Its climbs are saved, and the request has ended as
--         succeeded, with the same four counts in its row.
--           added          climbs that are new in the logbook
--           already_there  climbs the logbook had: logged by hand, or imported before. (And
--                          a climb that is left out because another account holds its id:
--                          THE IDS.)
--           waiting        climbs on a problem the catalog does not have (they wait). A
--                          send imported before is not among them: rule 3.
--           left_out       p_left_out, as it came
--         added + already_there + waiting is the number of climbs in p_rows. An empty list
--         is a finished import, and all three are 0.
--     {"result": "gone"}
--         The request is not running: there is no such request (its account may have been
--         deleted), it still waits, or it has ended, by an earlier save included. Nothing is
--         written, and the line is left as it is. Not an error: the import service takes
--         `gone` as the end of its work on that request. A save that is sent a second time,
--         because the answer to the first was lost, ends this way.
--   It raises SQLSTATE 22023 when p_rows is not a list, when p_left_out is missing or below
--   zero, and when a climb in the list is not well formed (below); a value of the wrong type
--   raises with the SQLSTATE Postgres gives it, which is of class 22 as well. Whenever it
--   raises, nothing is written and the request is still running: what becomes of it is the
--   import service's to say.
--
--   A climb is an object with these keys. A key that is left out counts as null.
--     entry_id           whole number, required. The import service's number for the entry
--                        of the person's logbook that the climb comes from. The same entry has
--                        the same number in every import of that person, and no two climbs of
--                        one list share a number.
--     kind               required: "send", or "tries" for tries that did not end in a send.
--     source_catalog_id  the catalog's id of the problem, or null when none was found. It may
--                        be an id the catalog does not have yet.
--     layout_id, angle   the board and the angle. Required for a climb whose problem the
--                        catalog does not have, or has marked deleted. For a problem it has,
--                        the catalog's own board is what counts.
--     hold_key           the fingerprint of the problem's holds (as catalog_hold_key() gives
--                        it), or null when the holds are not known. A climb whose problem the
--                        catalog does not have needs a catalog id or a fingerprint, and may
--                        lack one of the two. With neither it is not well formed. An empty
--                        text counts as none, for both.
--     name               the problem's name as the import carries it. Kept with a climb that
--                        waits; a climb in the catalog takes the catalog's name and grade.
--     voted_grade        the grade the person voted, or null or empty for none.
--     date               required: when the climb was made, a time with its offset.
--     tries              required: 1 or more. For a send, the tries it took.
--     stars              required: 0 to 5.
--     comment            text, or null for none.
--     day_start          the first moment of the person's own calendar day that the climb
--                        belongs to, or null. The database never works out a time zone:
--                        where this is null, the day is the UTC day of `date`.
--     foot_rule          the problem's foot rule as the import carries it, or null. Kept with
--                        a climb that waits.
--
-- THE RULES OF A SAVE
--   1. All or nothing. A save is one transaction. Whatever makes it raise undoes all of it.
--   2. It never writes what the person logged. A climb without the mark is the person's own:
--      logged by hand, or made their own by a later write (THE MARK). A save writes no column
--      of such a row. What it may change has the mark: a tries row an import made, which it
--      raises or takes out (rules 6 and 7), and an imported send, of which it raises the
--      tries and nothing else (rule 6).
--   3. In the catalog, or waiting. A climb whose source_catalog_id is a problem the catalog
--      has, and has not marked deleted, goes to the logbook under the catalog's name, grade
--      and board. Every other climb waits in logbook_import_waiting, with the catalog id it
--      came with, the board, angle, fingerprint, name and foot rule of its problem, its
--      day_start, and the climb itself. Its problem is found later by the catalog id or by
--      the fingerprint, so it has at least one of the two; the fingerprint is empty (null)
--      only where there is a catalog id (0024's check on the table). A climb that waits
--      already is left as it is.
--      A climb is in ONE place, the logbook or the waiting table. Once the catalog has the
--      problem of a climb that waits, a save that carries its entry takes the climb out of
--      the waiting table, and the rules below make of it what they make of any other climb:
--      it comes in, or it is passed over. And a send that the logbook holds already under
--      its id (rule 8) is not made to wait when the catalog has marked its problem deleted
--      since. It counts as already there.
--      No climb waits under an id that another account holds (THE IDS).
--   4. A day's tries belong together. The logbook holds one row that is not a send per
--      person, problem and UTC day: the app keeps the day's tries on that row, and 0002's
--      unique index refuses a second. So the climbs of a list that share a problem and a UTC
--      day are folded first. Where the day has a send, its tries entries are added to the
--      day's first send; where it has none, they become one entry with the tries added up
--      and the first entry's date, stars and comment. First is by time, then by entry number.
--      (A day the import service has folded already arrives as one climb and stays one.)
--   5. Already logged by hand. A send is passed over when the person has a send of that
--      problem which they logged by hand and have not deleted, either inside the person's
--      own day (the 24 hours from day_start) or within 12 hours of the climb's time. The
--      person's day is not the UTC day, and the time on a climb logged by hand is the time
--      it was typed in: a send typed in soon after the person's midnight can be stored on
--      another UTC day than the import's send of the same evening.
--      Sends pair off ONE FOR ONE. A send of the list is passed over only for a send by hand
--      of its own, and a send by hand is used once: typed in late in the evening, it is
--      inside that day and within 12 hours of a send of the next morning, and it still
--      stands for one of the two. The order is fixed. First by day: within a problem and a
--      day, the list's sends in order of time (then entry number) pair with the sends by
--      hand that fall in that day, in order of time. So of two sends on a day with one send
--      by hand, the earlier is passed over and the later comes in; and the send of the
--      evening's own day is the one passed over, not the next morning's. Then every send by
--      hand that is still free takes the nearest send of the list that is still free and
--      within 12 hours of it: of two equally near the earlier, then the lower entry number.
--      Two sends by hand that take the same send pass that one over, once.
--      A send of the list that the logbook holds already under its id (rule 8) takes no part
--      in this. Its row is there and stays as it is, so no send by hand has to stand for it:
--      a send typed in later in the day is left for a later entry of that day.
--      A tries entry is passed over when the person has ANY climb of that problem which they
--      logged by hand and have not deleted inside the person's own day; and when they have a
--      row that is not a send on the same UTC day, whatever their own day says (rule 4's one
--      row).
--   6. What an import made follows the import, as long as it has the mark.
--      A tries row an import made: a tries entry for its problem and UTC day raises its tries
--      to the entry's when those are more, and never lowers them; its date, stars and comment
--      stay, also where the person has changed them. The entry itself is not a new climb.
--      Once the person changes the tries, the row is theirs (THE MARK) and rule 5 applies.
--      And a tries row an import made that the person DELETED stays deleted: its entry is
--      passed over.
--      An imported send: its entry raises its tries in the same way, to the entry's when
--      those are more, and never lowers them. The send is found by its id, and is raised only
--      while it is live, still a send and still marked. The entry's tries are those that
--      rule 4 leaves, so the tries entries of the day that are folded into the entry count
--      toward them. Nothing else of the row changes, and the entry counts as already there.
--      A send keeps its mark when the person edits it (THE MARK), so a number of tries they
--      typed on an imported send gives way to a higher one. Not raised: a send logged by
--      hand, and an imported send the person has deleted, switched to not sent, or made
--      their own by bringing it back. And nothing lowers a send: tries that an earlier save
--      folded into it stay there when a later list folds them elsewhere.
--   7. The day got a send. Where the list has a send for a problem and UTC day, the live
--      tries row an import made for that day is deleted, and keeps its mark: the send carries
--      the day's tries (rule 4). That is so whether the send comes in or is passed over under
--      rule 5. Rules 6 and 7 look at what the import carries, not at what the person logged
--      beside it, so that a day imported in its middle and again later ends as if it had been
--      imported once, at its end.
--      Neither rule touches a row under the id of one of the list's entries. A tries row an
--      import made has a random id (THE IDS). A marked row that is not a send and sits under
--      an entry's id came in as a send, and the person has switched it to not sent since:
--      rule 8 leaves it as it is.
--   8. What comes in. A send comes in under the id worked out from its entry (THE IDS). When
--      a row of the person is there under that id, it is that entry, imported before, and it
--      stays: live, edited by the person, or deleted by the person. (The function calls such
--      a send held.) Nothing of it is written but the tries of a live send, which rule 6 may
--      raise. One kind of row is written into as a whole: a deleted row WITHOUT the mark,
--      which is what removing imported climbs leaves behind. It comes back live and marked,
--      as the import carries it. Under an id that another account holds, nothing comes in
--      (THE IDS).
--      A tries entry comes in as a new row under a random id.
--      Every row that comes in carries the mark, and the grade vote of a tries row is the
--      catalog's grade (a tries row has no vote of its own).
--   9. The counts. `added` is the rows of rule 8, and `waiting` the climbs that wait under
--      rule 3, those that waited already included. Every other climb is `already_there`,
--      whichever rule passed it over: an entry folded under rule 4 is one, and so are a send
--      that is held while the catalog has marked its problem deleted, and a climb that is
--      left out because another account holds its id. So the three counts add up to the
--      climbs in the list.
--  10. One nudge per board. The save sets the quiet flag, and when it is done calls
--      emit_ascent_activity() once for each board on which it wrote a climb. The person's own
--      screen hears of the request's ending from 0024's trigger on the request row.
--
-- THE IDS
--   An imported send, and a climb that waits, has an id that is worked out: a UUIDv5, in a
--   namespace of the import's own, over three things joined by "|": the id secret, the
--   person's id and the entry's number. The same entry of the same person therefore has the
--   same id in every import, and that is how a later save knows the climbs of an earlier one,
--   those the person has deleted included.
--   The secret is logbook_import_config.id_secret: a random uuid the database makes when this
--   file adds the column. Without it the id would follow from an account id and an entry
--   number alone. Anyone who knows an account id could then try numbers, insert a climb of
--   their own under each id, and learn from what is refused which entries that person has
--   imported: how much they have logged, though not what. Nobody reads the secret. The
--   config table is closed to every client role (0024), and of all the functions only the
--   save reads the column. It is in no answer, no error, no request row and no message.
--   NEVER CHANGE IT. Under another secret a save would not know the sends of the saves before
--   it, and would add every one of them again. It sits in the table, so every copy of the
--   database carries it; a database made anew gets one of its own.
--   AN ID THAT IS TAKEN. Should another account hold a row under such an id all the same, as
--   a climb or as a waiting climb, that one climb is left out: nothing of it is written, the
--   other account's row is not touched, the rest of the list is saved, and the save does not
--   raise. The climb counts as already there, so the counts still add up. The save looks for
--   such ids when it starts, and a climb it finds leaves the list before any rule looks at
--   it. What another account takes after that look meets the same rule where the rows are
--   written: a send is not brought in under an id that another account holds, and a climb is
--   not made to wait under one.
--   Only the person can arrange such a clash, because nobody else can work the id out: they
--   free the id of one of their imported climbs and take it under a second account. Refusing
--   the whole save would protect nobody. It would give that one person a way to stop the
--   import for everyone, as often as they like: the request of a save that raises stays
--   running, and both ways 0024 has of ending such a request (a reported service error, and
--   failing it for its silence) stop the line.
--   A tries row gets a RANDOM id, as the app's own tries rows do. An id worked out from the
--   problem and the day would be the same for everyone, so that a second person's row would
--   collide with the first's. A later save finds a tries row by what it is instead: the
--   person's row on that problem and UTC day that is not a send (rule 4).
--
-- What makes it safe. Apart from the save, which runs when the import service calls it and
-- at no other time, the file creates no table, and it changes one row: the config row gets
-- its secret. Two things in it run on every write to a logbook, and one on every write to the
-- catalog:
--   • the pin sets `imported` in the row being written and does nothing else. It reads only
--     that row, raises nothing and refuses no write; every other column is stored as sent.
--   • the nudge function is 0012's with one comparison in front of it. With the flag unset it
--     does what it did, and 0012's own suite runs on it again in the migration test.
--   • the fingerprint function never raises, so it cannot refuse a catalog write.
-- After the extension the file runs a guard, and stops there, before anything else is made,
-- on a database older than Postgres 15 (the view's security_invoker needs it) and on one
-- where 0024 has not been applied (the pin would then fail every logbook write, for want of
-- the column).
--
-- WHAT MAKES THE SAVE SAFE
--   1. One caller. It begins with logbook_import_assert_service() (0024): everyone but the
--      account the config row names is refused before a row is read. EXECUTE is revoked from
--      PUBLIC, anon and authenticated and granted to authenticated alone, because the import
--      service signs in as an ordinary account. The grant lets a signed-in caller reach the
--      function, and the function lets one account in.
--   2. It cannot be aimed. The logbook it writes is that of the request's person, read from
--      the request row: the caller names a request and nothing else. The request must be
--      running, and only a pickup makes it so.
--   3. It writes that person's rows and nobody else's. Every statement that changes or
--      deletes a climb or a waiting climb names the person, and so does the one that writes
--      into a row it finds under a send's id. Under an id that another account holds,
--      nothing is written at all, whenever that account took it (THE IDS).
--   4. Its locks come in one order: first the lock of the request's person (0024's, which
--      every call of that person takes, and the pickup), then the request row. Under the
--      person's lock the request is looked at again, so of two saves at once the second
--      finds the request ended and answers `gone`. The request row is held to the end: the
--      tidy passes over a row that is held, and a stage or a failure that is reported
--      meanwhile waits, and then finds the request ended. The release of waiting climbs and
--      the removal of imported climbs will take the same person's lock first.
--   5. It writes as the owner of the logbook's table and through that table's triggers, not
--      around them: the pin lets the owner's mark through, 0002's trigger stamps updated_at,
--      and 0012's is quiet for this one transaction.
--   6. The unique index never ends a save. The climbs are folded (rule 4), a row that is
--      there is looked for first (rules 5 and 6), and should the person log a try in the
--      very moment between the look and the insert, the insert passes that climb over
--      instead of failing.
--   7. A caller decides nothing but values. Every climb is read into typed columns, there is
--      no dynamic SQL, the function is SECURITY DEFINER with an empty search_path, and every
--      object is schema-qualified. Every UPDATE and DELETE has a WHERE clause, which a
--      hosted project demands on the connections the API uses.
--   8. Only at READ COMMITTED (the check is 0024's): it locks, and then decides on what it
--      reads.
--   9. It has a time limit of its own: see the function.
--   What it does not rule out: an account that is deleted in the very moment its import is
--   saved. Each of the two can then wait for a row the other holds, and Postgres ends one of
--   them with a deadlock error after a second. Nothing is half-written either way. A save
--   that was ended is sent again and answers `gone`; a deletion that was ended is asked for
--   again.
--
-- Safe to run twice: the functions, the trigger and the view are replaced in place (the
-- trigger with CREATE OR REPLACE, so that there is no moment without the pin), the extension,
-- the column and the index are made only when missing (so the secret that came with the
-- column is made once, and never again), and the privilege statements repeat to no effect.
--
-- Statement order: uuid-ossp → the guard → the fingerprint (function, privileges, index) →
-- the pin (function, trigger, privileges) → the quiet flag (the helper, then 0012's function
-- replaced) → the view → the id secret → the save.
-- The index comes BEFORE the trigger on purpose. Making a trigger locks ascents against
-- writes until the transaction ends, and the file is one transaction when it is run whole
-- (pasted into the SQL Editor, or by `supabase db push`). Building the index is the one slow
-- statement here. With the trigger made after it, logbook writes wait only for the moment
-- the last statements take; the other way round they would wait for as long as the index
-- takes to build.
-- The id secret and the save come last, and are quick. Adding the column locks the config
-- table until the transaction ends. What waits for that is a call of the import, which reads
-- its switches there, and never a logbook write; placed behind the index, it waits a moment.

create extension if not exists "uuid-ossp" with schema extensions;

do $$
begin
    if current_setting('server_version_num')::int < 150000 then
        raise exception '0025_logbook_import_save.sql needs Postgres 15 or newer, and this is %',
            current_setting('server_version');
    end if;
    if to_regclass('public.logbook_import_waiting') is null
       or not exists (select 1 from pg_attribute a
                      where a.attrelid = to_regclass('public.ascents')
                        and a.attname = 'imported'
                        and not a.attisdropped) then
        raise exception 'public.ascents has no "imported" column, or public.logbook_import_waiting is missing: apply 0024_logbook_import_jobs.sql first';
    end if;
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- catalog_hold_key: the fingerprint of a problem's holds (see THE FINGERPRINT above).
--
-- Every hold of the list becomes its "c,r,t" text, or null when it is not a hold. `->` on
-- anything but an object gives null, so a list entry that is not an object fails the first
-- test like any other. One null and the whole value has no key. A hold listed twice counts
-- twice, as in the Python.
create or replace function public.catalog_hold_key(p_holds jsonb)
    returns text
    language plpgsql
    immutable
    set search_path = ''
as $$
declare
    v_joined text;
    v_bad    bigint;
begin
    if p_holds is null or jsonb_typeof(p_holds) = 'null' then
        return encode(sha256(''::bytea), 'hex');
    end if;
    if jsonb_typeof(p_holds) <> 'array' then
        return null;
    end if;

    select coalesce(string_agg(s.hold, ';' order by s.hold collate "C"), ''),
           count(*) filter (where s.hold is null)
    into v_joined, v_bad
    from (
        select case
                   when jsonb_typeof(h -> 'c') = 'number' and (h ->> 'c') ~ '^-?[0-9]+$'
                    and jsonb_typeof(h -> 'r') = 'number' and (h ->> 'r') ~ '^-?[0-9]+$'
                    and jsonb_typeof(h -> 't') = 'string'
                   then (h ->> 'c') || ',' || (h ->> 'r') || ',' || (h ->> 't')
               end as hold
        from jsonb_array_elements(p_holds) as h
    ) s;
    if v_bad > 0 then
        return null;
    end if;
    return encode(sha256(convert_to(v_joined, 'UTF8')), 'hex');
end;
$$;

-- The service role is named only where there is one: it is the role the catalog import writes
-- as, and the index below runs this function as the writer.
revoke all on function public.catalog_hold_key(jsonb) from public, anon, authenticated;

do $$
begin
    if exists (select 1 from pg_roles where rolname = 'service_role') then
        grant execute on function public.catalog_hold_key(jsonb) to service_role;
    end if;
end $$;

-- A waiting climb is matched to the catalog by board, angle and fingerprint. The release looks
-- at every waiting climb each time it runs, and this keeps each look a single index probe.
create index if not exists catalog_problems_hold_key_idx
    on public.catalog_problems (layout_id, angle, public.catalog_hold_key(holds));

-- ─────────────────────────────────────────────────────────────────────────────
-- ascents_pin_imported: the pin on the mark (see THE MARK above).
--
-- Not SECURITY DEFINER, on purpose: `current_user` must be the role that writes. BEFORE, so
-- that it can change the row on its way in; on INSERT and on UPDATE, so that an upsert is
-- covered on both of its paths. It fires before 0002's ascents_set_updated_at (triggers of one
-- kind fire in name order), and neither touches what the other sets.
create or replace function public.ascents_pin_imported()
    returns trigger
    language plpgsql
    set search_path = ''
as $$
begin
    if current_user not in ('anon', 'authenticated') then
        return new;
    end if;

    if tg_op = 'INSERT' then
        new.imported := false;
        return new;
    end if;

    new.imported := old.imported;
    if old.imported then
        if (old.deleted and not new.deleted)
           or (not old.sent and (new.tries is distinct from old.tries
                                 or new.sent is distinct from old.sent)) then
            new.imported := false;
        end if;
    end if;
    return new;
end;
$$;

create or replace trigger ascents_pin_imported
    before insert or update on public.ascents
    for each row execute function public.ascents_pin_imported();

revoke all on function public.ascents_pin_imported() from public, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_quiet_nudges: sets the quiet flag for the rest of the calling transaction
-- (see THE QUIET FLAG above). It gives the transaction an id if it has none yet, which a
-- transaction that is about to write would get anyway.
--
-- Private: for the save, the release and the removal, which call it as their owner.
-- Executable by no client role.
create or replace function public.logbook_import_quiet_nudges()
    returns void
    language plpgsql
    set search_path = ''
as $$
begin
    perform set_config('logbook_import.quiet', pg_current_xact_id()::text, true);
end;
$$;

revoke all on function public.logbook_import_quiet_nudges() from public, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- ascents_emit_activity: the function behind 0012's trigger of the same name, replaced. The
-- body is 0012's with the first three lines added: nothing is sent while the quiet flag names
-- this transaction. A write always has a transaction id by the time an AFTER trigger runs.
-- With the setting unset the comparison is null, and the nudge goes out.
-- Still SECURITY DEFINER with an empty search_path, as in 0012: replacing a function resets
-- whatever is not written out again.
create or replace function public.ascents_emit_activity()
    returns trigger
    language plpgsql
    security definer
    set search_path = ''
as $$
begin
    if current_setting('logbook_import.quiet', true) = pg_current_xact_id_if_assigned()::text then
        return null;
    end if;
    perform public.emit_ascent_activity(new.user_id, new.board_layout_id);
    return null;
end;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_most_waited: the owner's list (see THE VIEW above).
--
-- One row per board, angle and fingerprint. The name is the one most of the waiting climbs
-- carry, spaces at its ends not counted and blank names left out; of two names equally common,
-- the first in sort order. The order ends on board, angle and fingerprint, so that problems
-- with the same counts come in the same order every time.
create or replace view public.logbook_import_most_waited
    with (security_invoker = true)
as
select w.layout_id,
       w.angle,
       coalesce(mode() within group (order by nullif(btrim(w.problem_name), '')), '') as problem_name,
       w.hold_key,
       count(distinct w.user_id) as people,
       count(*) as climbs
from public.logbook_import_waiting w
group by w.layout_id, w.angle, w.hold_key
order by count(distinct w.user_id) desc, count(*) desc, w.layout_id, w.angle, w.hold_key;

revoke all on table public.logbook_import_most_waited from public, anon, authenticated;

comment on view public.logbook_import_most_waited is
    'Logbook import: the problems imported climbs wait for, most people first. For the owner, in the dashboard. No client access.';

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_config.id_secret: the secret in the ids of imported climbs (THE IDS above).
--
-- One statement makes the column and its value: the default fills the config row at the
-- moment the column is added, with a random uuid nobody has seen. On a second run the column
-- is there and the statement does nothing, so the value is made once and stays. The default
-- also means that the row is never without one.
-- No privilege statement is needed. 0024 took every privilege on this table from PUBLIC, anon
-- and authenticated, and a column added later is under the table's privileges like the rest.
alter table public.logbook_import_config
    add column if not exists id_secret uuid not null default gen_random_uuid();
comment on column public.logbook_import_config.id_secret is
    'Logbook import: a random value that the ids of imported climbs are worked out with. Made once by the database. Never change it, never copy it out.';

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_save: the save. THE SAVE and THE RULES OF A SAVE above say what it answers
-- and why; the numbers in the body are the rules'.
--
-- ITS TIME LIMIT. On a hosted project a signed-in caller's statement is cut off after a few
-- seconds, and a large logbook takes longer to save than that. So the function carries a
-- statement_timeout of its own, as a setting. The setting takes effect through the API, and
-- only where the API layer applies a function's own settings to a call: it reads them off
-- the function and sets them for the call's transaction before the call starts. (A hosted
-- project's API layer does that for statement_timeout unless it has been set up otherwise.)
-- Postgres starts a statement's clock when the statement arrives, so the same setting, coming
-- into force inside the function, is too late for the call it is part of: a call made any
-- other way keeps the time limit of its own session, shorter or longer.
-- The migration test cannot show the API's part. It checks that the function carries the
-- setting, and the rest is confirmed by timing a large save through the API (manual step 7).
-- 120 seconds is PROVISIONAL: the number is fixed by that timing.
--
-- THE LIST IT WORKS ON is a temporary table, made in this transaction and dropped with it.
-- (The first lines drop the one an earlier save in the same transaction left; through the API
-- there is never one.) It holds the climbs in typed columns, each beside its catalog problem
-- where the catalog has one. `held` says that a send is in the logbook already under its own
-- id, and `there` that a rule has found the climb in the logbook. Two kinds of climb leave
-- the list on the way: one whose id another account holds, before any rule looks at it, and a
-- tries entry that is folded into another entry of its day.
--
-- ITS LOCKS, IN ORDER: the person's lock, then the request row. The request is read once
-- before that, without a lock, only to learn whose it is: the lock has to come before the
-- row. After the two it waits for nothing but a climb of the person's own that the person is
-- writing at that very moment.
create or replace function public.logbook_import_save(p_job uuid, p_rows jsonb, p_left_out int)
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
    set statement_timeout = '120s'
as $$
declare
    -- The namespace of the ids (THE IDS). A constant, and nothing to hide: the secret is in
    -- the name that is hashed.
    c_namespace constant uuid := 'ffece1de-94a8-413c-b2db-baa750045ac6';
    v_user    uuid;
    v_secret  uuid;
    v_total   int;             -- the climbs in the list
    v_waiting int;             -- of them, those that wait (rule 3)
    v_added   int := 0;        -- of them, those that came in as a row (rule 8)
    v_n       int;
    v_boards  int[] := '{}';   -- the boards a climb was written on (rule 10)
    v_touched int[];
    v_board   int;
    v_send    record;
    v_counts  jsonb;
begin
    perform public.logbook_import_assert_service();

    -- What it was handed, checked before the request is looked at (as the stage and the
    -- failure check theirs).
    if p_rows is null or jsonb_typeof(p_rows) <> 'array' then
        raise exception 'logbook_import_save: the climbs must be a list' using errcode = '22023';
    end if;
    if p_left_out is null or p_left_out < 0 then
        raise exception 'logbook_import_save: the number left out must be 0 or more' using errcode = '22023';
    end if;

    -- Whose request it is. No lock yet: the person's lock comes first. A request is saved
    -- after its pickup and never runs a second time, so one that is not running now is gone.
    select j.user_id into v_user
    from public.logbook_import_jobs j
    where j.id = p_job and j.status = 'running';
    if not found then
        return jsonb_build_object('result', 'gone');
    end if;

    perform public.logbook_import_lock_person(v_user);

    -- Under the person's lock the request is looked at again, and held from here to the end.
    -- It may have ended while this call waited: by a save before this one, by a failure, or
    -- together with its account.
    perform 1
    from public.logbook_import_jobs j
    where j.id = p_job and j.status = 'running'
    for update;
    if not found then
        return jsonb_build_object('result', 'gone');
    end if;

    select c.id_secret into v_secret from public.logbook_import_config c where c.id;
    if v_secret is null then
        raise exception 'logbook_import_save: the config row has no id secret';
    end if;

    -- From here on 0012's trigger is quiet for this transaction (rule 10).
    perform public.logbook_import_quiet_nudges();

    -- The list. A value of the wrong type raises here. An empty text for the catalog id or
    -- for the fingerprint counts as none. Beside each climb:
    --   in_catalog  its problem is in the catalog and not marked deleted (rule 3)
    --   board       the catalog's board for such a problem, the climb's own otherwise
    --   utc_day     the UTC day of its time: the day of the logbook's one tries row (rule 4)
    --   day_from    the first moment of the person's own day (rule 5): day_start, or the
    --               start of that UTC day where none was given
    --   entry_uuid  the id worked out from its entry (THE IDS)
    --   held        set further down, for a send that the logbook holds already under that id
    --   row_tries   set with it: the tries of that row, where the row is one that rule 6 may
    --               raise (live, still a send, still marked)
    --   there       set further down, for a climb that a rule finds in the logbook
    if to_regclass('pg_temp._logbook_import_climbs') is not null then
        drop table pg_temp._logbook_import_climbs;
    end if;
    create temp table _logbook_import_climbs on commit drop as
    select x.entry_id, x.kind, nullif(x.source_catalog_id, '') as source_catalog_id, x.layout_id, x.angle,
           nullif(x.hold_key, '') as hold_key, x.name, x.voted_grade,
           x.date, x.tries, x.stars, x.comment, x.day_start, x.foot_rule,
           c.source_catalog_id is not null as in_catalog,
           c.name as catalog_name,
           c.grade as catalog_grade,
           coalesce(c.layout_id, x.layout_id) as board,
           (x.date at time zone 'utc')::date as utc_day,
           coalesce(x.day_start, date_trunc('day', x.date at time zone 'utc') at time zone 'utc') as day_from,
           extensions.uuid_generate_v5(
               c_namespace, v_secret::text || '|' || v_user::text || '|' || x.entry_id::text) as entry_uuid,
           false as held,
           null::int as row_tries,
           false as there
    from jsonb_to_recordset(p_rows) as x(
             entry_id bigint, kind text, source_catalog_id text, layout_id int, angle int, hold_key text,
             name text, voted_grade text, date timestamptz, tries int, stars int, comment text,
             day_start timestamptz, foot_rule text)
    left join public.catalog_problems c
           on c.source_catalog_id = x.source_catalog_id and not c.deleted;

    select count(*) into v_total from pg_temp._logbook_import_climbs i;

    -- One climb that is not well formed refuses the whole list. A climb that will wait
    -- needs its board and its angle, and a catalog id or a fingerprint to be found by later.
    if exists (
        select 1
        from pg_temp._logbook_import_climbs i
        where i.entry_id is null
           or i.kind is null or i.kind not in ('send', 'tries')
           or i.tries is null or i.tries < 1
           or i.stars is null or i.stars not between 0 and 5
           or i.date is null
           or (not i.in_catalog and (i.board is null or i.angle is null
                                     or (i.hold_key is null and i.source_catalog_id is null)))
    ) then
        raise exception 'logbook_import_save: a climb in the list is not well formed' using errcode = '22023';
    end if;
    if (select count(distinct i.entry_id) from pg_temp._logbook_import_climbs i) <> v_total then
        raise exception 'logbook_import_save: an entry is in the list twice' using errcode = '22023';
    end if;

    -- THE IDS. A climb whose id another account holds, as a climb or as a waiting climb, is
    --    left out: it leaves the list here, before any rule looks at it, and nothing of it is
    --    written. It stays in v_total, so it ends as already there (rule 9). (A tries entry on
    --    a problem the catalog has comes in under a random id, and is not looked at.)
    delete from pg_temp._logbook_import_climbs i
    where (not i.in_catalog or i.kind = 'send')
      and (exists (select 1 from public.ascents a
                   where a.id = i.entry_uuid and a.user_id <> v_user)
           or exists (select 1 from public.logbook_import_waiting w
                      where w.id = i.entry_uuid and w.user_id <> v_user));

    -- 8, looked at early: which sends the logbook holds already under their ids. A send is
    --    held when this person has a row under its id that is live, or deleted with its mark
    --    still on. That entry was imported before, and rule 8 leaves its row as it is. (A
    --    deleted row without the mark does not count. It is what removing imported climbs
    --    leaves, and rule 8 brings it back.)
    update pg_temp._logbook_import_climbs i
    set held = true,
        row_tries = (select p.tries
                     from public.ascents p
                     where p.id = i.entry_uuid
                       and p.user_id = v_user
                       and p.sent and not p.deleted and p.imported)
    where i.kind = 'send'
      and exists (
          select 1
          from public.ascents p
          where p.id = i.entry_uuid
            and p.user_id = v_user
            and (not p.deleted or p.imported)
      );

    -- 3. A climb is in one place. Where the catalog has the problem of a climb that waited,
    --    the climb waits no longer: its waiting row goes, and the rules below make of the
    --    climb what they make of any other. This stands before the fold, which takes entries
    --    out of the list: the waiting row of an entry that is folded away goes too.
    delete from public.logbook_import_waiting w
    using pg_temp._logbook_import_climbs i
    where w.user_id = v_user
      and w.id = i.entry_uuid
      and i.in_catalog;

    -- 4. The climbs that share a problem and a UTC day are folded, in one statement: the
    --    entry that is kept takes the tries, and the tries entries folded into it leave the
    --    list. They are in v_total and come in under no id, so they end as already there
    --    (rule 9).
    with day as (
        select i.source_catalog_id, i.utc_day,
               (array_agg(i.entry_id order by i.date, i.entry_id) filter (where i.kind = 'send'))[1] as first_send,
               (array_agg(i.entry_id order by i.date, i.entry_id) filter (where i.kind = 'tries'))[1] as first_tries,
               sum(i.tries) filter (where i.kind = 'tries') as loose
        from pg_temp._logbook_import_climbs i
        where i.in_catalog
        group by i.source_catalog_id, i.utc_day
        having count(*) filter (where i.kind = 'tries') > 0 and count(*) > 1
    ), summed as (
        update pg_temp._logbook_import_climbs i
        set tries = case when d.first_send is null then d.loose else i.tries + d.loose end
        from day d
        where i.entry_id = coalesce(d.first_send, d.first_tries)
    )
    delete from pg_temp._logbook_import_climbs i
    using day d
    where i.in_catalog and i.kind = 'tries'
      and i.source_catalog_id = d.source_catalog_id
      and i.utc_day = d.utc_day
      and i.entry_id <> coalesce(d.first_send, d.first_tries);

    -- 5. Sends the person logged by hand, paired off one for one: a send of the list is passed
    --    over only for a send by hand of its own, and a send by hand is used once.
    --      by_hand   the person's sends by hand on a problem the catalog has
    --      sends     the list's sends, numbered within their problem and day, by time. A send
    --                that is held takes no part: its row is there and stays as it is, so no
    --                send by hand has to stand for it, and one typed in later in the day is
    --                left for a later entry.
    --      on_day    each send by hand that falls in a day of the list's sends, numbered within
    --                that day, by time. It belongs to one day at most: the earliest that holds
    --                it.
    --      same_day  first by day: the nth send of the list with the nth send by hand
    --      near      then every send by hand that is still free takes the nearest send of the
    --                list that is still free and within 12 hours: of two equally near the
    --                earlier, then the lower entry number. Two that take the same one pass
    --                that one over, once.
    with by_hand as (
        select h.id, h.source_catalog_id, h.date
        from public.ascents h
        where h.user_id = v_user
          and h.sent and not h.deleted and not h.imported
          and h.source_catalog_id is not null
    ), sends as (
        select i.entry_id, i.source_catalog_id, i.date, i.day_from,
               row_number() over (partition by i.source_catalog_id, i.day_from order by i.date, i.entry_id) as nth
        from pg_temp._logbook_import_climbs i
        where i.in_catalog and i.kind = 'send' and not i.held
    ), on_day as (
        select d.id, d.source_catalog_id, d.day_from,
               row_number() over (partition by d.source_catalog_id, d.day_from order by d.date, d.id) as nth
        from (
            select distinct on (h.id) h.id, h.date, h.source_catalog_id, s.day_from
            from by_hand h
            join sends s
              on s.source_catalog_id = h.source_catalog_id
             and h.date >= s.day_from and h.date < s.day_from + interval '24 hours'
            order by h.id, s.day_from
        ) d
    ), same_day as (
        select s.entry_id, o.id as hand_id
        from sends s
        join on_day o
          on o.source_catalog_id = s.source_catalog_id and o.day_from = s.day_from and o.nth = s.nth
    ), near as (
        select distinct on (h.id) s.entry_id, h.id as hand_id
        from by_hand h
        join sends s
          on s.source_catalog_id = h.source_catalog_id
         and h.date >= s.date - interval '12 hours' and h.date <= s.date + interval '12 hours'
        where not exists (select 1 from same_day p where p.hand_id = h.id)
          and not exists (select 1 from same_day p where p.entry_id = s.entry_id)
        order by h.id, abs(extract(epoch from (h.date - s.date))), s.date, s.entry_id
    )
    update pg_temp._logbook_import_climbs i
    set there = true
    where i.in_catalog and i.kind = 'send'
      and (exists (select 1 from same_day p where p.entry_id = i.entry_id)
           or exists (select 1 from near p where p.entry_id = i.entry_id));

    -- 5. A tries entry, and any climb the person logged by hand inside the person's own day.
    update pg_temp._logbook_import_climbs i
    set there = true
    where i.in_catalog and i.kind = 'tries'
      and exists (
          select 1
          from public.ascents h
          where h.user_id = v_user
            and h.source_catalog_id = i.source_catalog_id
            and not h.deleted and not h.imported
            and h.date >= i.day_from and h.date < i.day_from + interval '24 hours'
      );

    -- 6. The tries row an import made for the entry's problem and UTC day is raised, never
    --    lowered. Every condition is in the statement itself: a row the person is changing
    --    at this very moment is waited for, and then judged as they left it.
    --    A tries row an import made has a random id. A row under the id of one of the list's
    --    entries is no such row, however it looks: it came in as a send, and the person has
    --    switched it to not sent since. Rule 8 leaves it as it is, and so do this statement
    --    and the next.
    with written as (
        update public.ascents a
        set tries = i.tries
        from pg_temp._logbook_import_climbs i
        where i.in_catalog and i.kind = 'tries'
          and a.user_id = v_user
          and a.source_catalog_id = i.source_catalog_id
          and not a.sent and not a.deleted and a.imported
          and (a.date at time zone 'utc')::date = i.utc_day
          and a.tries < i.tries
          and not exists (select 1 from pg_temp._logbook_import_climbs e where e.entry_uuid = a.id)
        returning a.board_layout_id
    )
    select coalesce(array_agg(distinct w.board_layout_id), '{}') into v_touched from written w;
    v_boards := v_boards || v_touched;

    -- 6, for a send. An imported send follows its entry as well: its tries are raised to the
    --    entry's when those are more, and never lowered. The entry's tries are what the fold
    --    left (rule 4), so the day's tries entries count toward them. The row is found by its
    --    id, and it must be this person's, live, still a send and still marked: every
    --    condition is in the statement, on the row itself. A send by hand has no such id, and
    --    a row the person deleted, switched to not sent or made their own stays as it is.
    --    The rows are written one by one, each by its id, and only those whose tries were
    --    fewer when the save looked (row_tries): mostly none, and a handful after a day at
    --    the wall. One statement for all of them would leave the planner to join the list to
    --    the logbook, and where it misjudges a logbook that has just grown it reads one of
    --    the two once for every row of the other.
    for v_send in
        select i.entry_uuid, i.tries
        from pg_temp._logbook_import_climbs i
        where i.kind = 'send' and i.row_tries < i.tries
    loop
        update public.ascents a
        set tries = v_send.tries
        where a.id = v_send.entry_uuid
          and a.user_id = v_user
          and a.sent and not a.deleted and a.imported
          and a.tries < v_send.tries
        returning a.board_layout_id into v_board;
        if found then
            v_boards := v_boards || v_board;
        end if;
    end loop;

    -- 7. The tries row an import made gives way to the day's send, whether that send comes in
    --    or is passed over. It keeps its mark, and by that mark it stays deleted (below).
    with written as (
        update public.ascents a
        set deleted = true
        from (
            select distinct i.source_catalog_id, i.utc_day
            from pg_temp._logbook_import_climbs i
            where i.in_catalog and i.kind = 'send'
        ) s
        where a.user_id = v_user
          and a.source_catalog_id = s.source_catalog_id
          and not a.sent and not a.deleted and a.imported
          and (a.date at time zone 'utc')::date = s.utc_day
          and not exists (select 1 from pg_temp._logbook_import_climbs e where e.entry_uuid = a.id)
        returning a.board_layout_id
    )
    select coalesce(array_agg(distinct w.board_layout_id), '{}') into v_touched from written w;
    v_boards := v_boards || v_touched;

    -- 5 and 6. A tries entry whose problem and UTC day has a row that is not a send is there
    --    already. That row is a live one, whoever made it (the row just raised is one), or a
    --    deleted one that still has its mark: an import made it, and then the person deleted
    --    it or it gave way to a send.
    update pg_temp._logbook_import_climbs i
    set there = true
    where i.in_catalog and i.kind = 'tries' and not i.there
      and exists (
          select 1
          from public.ascents a
          where a.user_id = v_user
            and a.source_catalog_id = i.source_catalog_id
            and not a.sent
            and (a.date at time zone 'utc')::date = i.utc_day
            and (not a.deleted or a.imported)
      );

    -- 8. The sends come in under their ids. A row that is there is left alone, except a
    --    deleted one without the mark, which comes back. Whose rows are under these ids was
    --    looked at when the save began (THE IDS). For what another account has taken since,
    --    the rule stands here once more: on the row itself, where the id is held as a climb,
    --    and in the first condition, where it is held as a waiting climb.
    with written as (
        insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, problem_grade, voted_grade,
                                    tries, stars, comment, sent, board_layout_id, imported, deleted)
        select i.entry_uuid, v_user, i.date, i.source_catalog_id, i.catalog_name, i.catalog_grade,
               case when coalesce(i.voted_grade, '') <> '' then i.voted_grade else i.catalog_grade end,
               i.tries, i.stars, coalesce(i.comment, ''), true, i.board, true, false
        from pg_temp._logbook_import_climbs i
        where i.in_catalog and i.kind = 'send' and not i.there
          and not exists (select 1 from public.logbook_import_waiting w
                          where w.id = i.entry_uuid and w.user_id <> v_user)
        on conflict (id) do update
            set date = excluded.date,
                source_catalog_id = excluded.source_catalog_id,
                problem_name = excluded.problem_name,
                problem_grade = excluded.problem_grade,
                voted_grade = excluded.voted_grade,
                tries = excluded.tries,
                stars = excluded.stars,
                comment = excluded.comment,
                sent = excluded.sent,
                board_layout_id = excluded.board_layout_id,
                imported = true,
                deleted = false
            where public.ascents.user_id = excluded.user_id
              and public.ascents.deleted
              and not public.ascents.imported
        returning board_layout_id
    )
    select count(*), coalesce(array_agg(distinct w.board_layout_id), '{}') into v_n, v_touched from written w;
    v_added := v_added + v_n;
    v_boards := v_boards || v_touched;

    -- 8. The tries entries come in as new rows under random ids. ON CONFLICT DO NOTHING is
    --    there for one case: the person logged a try on that problem and day after the look
    --    above and before this insert. The unique index would refuse the row, and the whole
    --    save with it. Passed over instead, the climb counts as already there.
    with written as (
        insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, problem_grade, voted_grade,
                                    tries, stars, comment, sent, board_layout_id, imported, deleted)
        select gen_random_uuid(), v_user, i.date, i.source_catalog_id, i.catalog_name, i.catalog_grade, i.catalog_grade,
               i.tries, i.stars, coalesce(i.comment, ''), false, i.board, true, false
        from pg_temp._logbook_import_climbs i
        where i.in_catalog and i.kind = 'tries' and not i.there
        on conflict do nothing
        returning board_layout_id
    )
    select count(*), coalesce(array_agg(distinct w.board_layout_id), '{}') into v_n, v_touched from written w;
    v_added := v_added + v_n;
    v_boards := v_boards || v_touched;

    -- 3. What the catalog lacks, waits: under its catalog id, its fingerprint, or both. A
    --    climb that waits already is left as it is. A send that is held does not wait.
    --    The waiting climbs are written here, with the other rows that come in and after
    --    every statement that can wait for a row, so that what another account has taken in
    --    the meantime is seen. A climb is not made to wait under an id that another account
    --    holds as a climb (the condition, which sees what was committed before this
    --    statement began) or as a waiting climb (ON CONFLICT).
    insert into public.logbook_import_waiting
        (id, user_id, source_catalog_id, layout_id, angle, hold_key, problem_name, foot_rule, day_start, climb)
    select i.entry_uuid, v_user, i.source_catalog_id, i.board, i.angle, i.hold_key, coalesce(i.name, ''),
           i.foot_rule, i.day_start,
           jsonb_build_object('kind', i.kind, 'date', i.date, 'tries', i.tries, 'stars', i.stars,
                              'voted_grade', coalesce(i.voted_grade, ''), 'comment', coalesce(i.comment, ''))
    from pg_temp._logbook_import_climbs i
    where not i.in_catalog and not i.held
      and not exists (select 1 from public.ascents a
                      where a.id = i.entry_uuid and a.user_id <> v_user)
    on conflict (id) do nothing;

    -- 9. The climbs that wait are counted by what is there now: the list's climbs that wait
    --    under this person's name, written just now or waiting already. A climb that could
    --    not be written, because another account took its id while this save ran, is not
    --    among them, and so ends as already there.
    select count(*) into v_waiting
    from pg_temp._logbook_import_climbs i
    where not i.in_catalog and not i.held
      and exists (select 1 from public.logbook_import_waiting w
                  where w.id = i.entry_uuid and w.user_id = v_user);

    -- 9. The counts, and the end of the request. A climb that neither came in nor waits is
    --    already there, so the three always add up to the climbs in the list.
    v_counts := jsonb_build_object('added', v_added, 'already_there', v_total - v_waiting - v_added,
                                   'waiting', v_waiting, 'left_out', p_left_out);
    update public.logbook_import_jobs j
    set status = 'succeeded', stage = null, counts = v_counts, finished_at = now(), heartbeat_at = now()
    where j.id = p_job;

    -- 10. One nudge for each board a climb was written on.
    for v_board in select distinct b.board from unnest(v_boards) as b(board) order by b.board loop
        perform public.emit_ascent_activity(v_user, v_board);
    end loop;

    return jsonb_build_object('result', 'ok') || v_counts;
end;
$$;

-- For the import service only, which signs in as an ordinary account: the function lets that
-- one account in (logbook_import_assert_service), and the grant lets it reach the function.
revoke all on function public.logbook_import_save(uuid, jsonb, int) from public, anon, authenticated;
grant execute on function public.logbook_import_save(uuid, jsonb, int) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- Manual steps (no SQL equivalent), in this order:
--   1. Apply 0024_logbook_import_jobs.sql, then this file straight after it (SQL Editor →
--      paste + Run, or `supabase db push`). Building the index reads every catalog problem
--      once and takes a few seconds. The catalog can be read meanwhile; writes to it wait.
--      Logbook writes wait only for the moment at the end in which the trigger is made.
--   2. In the SQL Editor, check the fingerprint on this database. The migration test cannot
--      stand in for this: its Postgres sorts text bytewise whatever the collation, and a
--      hosted project does not. Both must answer true. The second is a problem from
--      catalog-data/moonboard2016_40.json whose holds a collation that passes over commas
--      sorts in another order:
--          select public.catalog_hold_key('[]'::jsonb)
--                 = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
--          select public.catalog_hold_key(
--                     '[{"c":6,"r":2,"t":"start"},{"c":1,"r":8,"t":"right"},{"c":5,"r":12,"t":"right"},
--                       {"c":5,"r":14,"t":"right"},{"c":10,"r":18,"t":"end"}]'::jsonb)
--                 = 'bbba53b24257497b31cc62ca156edf3834ddf2f150674446c1c13a2a69a9897a';
--      And this should answer 0. A catalog problem counted here has holds that cannot be read
--      as a list of holds: it has no fingerprint, and a waiting climb can find it by its
--      catalog id only. Look at each one before the import is switched on:
--          select count(*) from public.catalog_problems
--           where public.catalog_hold_key(holds) is null;
--   3. In the app, signed in: log a climb by hand, change it and delete it. Each must go
--      through as it did before.
--   4. Before the import is switched on for the first time, check that no climb carries the
--      mark yet. Between the two files a signed-in person could set it on their own climbs,
--      and the pin leaves a mark that is already there alone. This should answer 0:
--          select count(*) from public.ascents where imported;
--      If it does not, nothing has been imported yet, so every mark is one a person set:
--          update public.ascents set imported = false where imported;
--   5. Check that the config row has its id secret, in the SQL Editor. This answers true:
--          select id_secret is not null from public.logbook_import_config;
--      Do not look at the value, never change it, and never copy it anywhere (THE IDS says
--      why). Should this database ever be put back from a copy, the row must come back with
--      it: with another secret, the next import of every person would add all their imported
--      sends a second time.
--   6. Check the save with the PUBLIC key, before the import service is pointed at this
--      project (as 0024's step 4 does for the other functions). Signed out, a call of
--      logbook_import_save is refused. Signed in as any account but the import service's, it
--      raises "not the import service".
--   7. The save's time limit, 120 seconds, is PROVISIONAL, and it takes effect only where
--      the API applies a function's own settings to a call (see the function). Confirm both
--      by timing a large save through the API, as the import service's account, before this
--      file is merged and again on each project before the import is switched on there: the
--      call must outlast the few seconds a signed-in caller's statement gets, and end well
--      inside the limit. Write the number that is chosen then into the function's
--      `set statement_timeout`.
--
-- BACK-OUT. If a logbook write misbehaves after this file is applied, run the two statements
-- between the rules below in the SQL Editor, without the "-- " that starts each line. The
-- first takes the pin away. The second puts the function behind 0012's trigger back as 0012
-- made it.
-- What that gives up: a signed-in person can again set the mark on their own climbs through
-- the API, as between the two files, and the quiet flag quiets nothing. So keep the import
-- switched off meanwhile (0024: update public.logbook_import_config set enabled = false where id;),
-- and apply this file again to put both back.
-- The fingerprint, its index and the view take no part in a logbook write, and stay. So do
-- the id secret and the save, which runs when the import service calls it and at no other
-- time. If it is a write to the CATALOG that misbehaves, drop the index instead, and apply
-- this file again to build it anew:
--     drop index if exists public.catalog_problems_hold_key_idx;
--
-- ----------------------------------------------------------------------------- back-out
-- drop trigger if exists ascents_pin_imported on public.ascents;
--
-- create or replace function public.ascents_emit_activity()
--     returns trigger
--     language plpgsql
--     security definer
--     set search_path = ''
-- as $$
-- begin
--     perform public.emit_ascent_activity(new.user_id, new.board_layout_id);
--     return null;
-- end;
-- $$;
-- ----------------------------------------------------------------------------- back-out
-- ─────────────────────────────────────────────────────────────────────────────
