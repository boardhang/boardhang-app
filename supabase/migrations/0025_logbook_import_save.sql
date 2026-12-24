-- 0025_logbook_import_save.sql
-- Logbook import, the second of two files: the part that writes climbs into a logbook.
-- 0024_logbook_import_jobs.sql is the first. It holds every table of the import and every
-- column but one; this file needs it, and nothing in 0024 needs this file.
--
-- What it is for. An imported climb carries a hidden mark, ascents.imported (0024). This file
-- decides who may write that mark, lets the import write many climbs without nudging a live
-- session once for each, gives a problem's holds the fingerprint by which a waiting climb
-- finds its problem in the catalog, and gives the owner a list of the problems most waited
-- for. And it holds the three functions that write climbs:
--   the save      through which the import service hands over the climbs of a request, and
--                 which turns them into logbook rows and waiting climbs;
--   the release   which the scheduler runs, and which brings a waiting climb into the logbook
--                 once the catalog has its problem;
--   the removal   by which a person takes every imported climb out of their logbook again.
--
-- One extension, one column, nine functions, one trigger, one index, two views and one
-- scheduled job:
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
--   • logbook_import_new_list()      — makes the list of climbs the rules work on, empty: one
--                                      place for the save and the release. No client role
--                                      may execute it.
--   • logbook_import_bring_in()      — what a list of climbs does to a logbook: the rules of a
--                                      save, in one routine for the save and the release. No
--                                      client role may execute it.
--   • logbook_import_save()          — the save. For the import service: it raises for every
--                                      other caller.
--   • logbook_import_releasable      — a view: the waiting climbs whose problem the catalog
--                                      has now, each beside that problem. Read by the release.
--                                      No client access.
--   • logbook_import_release_waiting() — the release. For the scheduler, and executable by no
--                                      API role. Scheduled by this file every 5 minutes, as
--                                      the job `logbook_import_release_waiting`.
--   • remove_imported_climbs()       — the removal. For a signed-in person, about their own
--                                      logbook.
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
--   left as it is: the table owner in the SQL Editor, the service role, and above all the
--   import's own three: the save and the removal, which are SECURITY DEFINER functions made by
--   the role that applies this file, and the release, which the scheduler runs as that role.
--   Inside those, `current_user` is that role, so they write the mark as they see fit, and
--   the two exceptions are not applied to them. The save and the release put the mark on what
--   they bring in. The removal takes it off every climb it deletes.
--   A setting is not used for this. 0011 records that a signed-in session can set a custom
--   setting for itself; it cannot choose the role it arrives as.
--
-- THE QUIET FLAG
--   0012's trigger nudges a person's live sessions once for every climb written. An import
--   writes hundreds in one go, and so does taking them out again. So the save, the release and
--   the removal each do
--       perform public.logbook_import_quiet_nudges();
--   before they write, and afterwards call 0012's public.emit_ascent_activity(person, board)
--   once for each board they touched. That function is not changed, and the flag does not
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
--   how many people and how many climbs wait, and last the catalog id of climbs that wait with
--   no fingerprint (source_catalog_id). Most people first, then most climbs. The owner reads
--   it in the dashboard to see which problems the catalog should get next.
--   For this list a problem is a board, an angle and a fingerprint. A climb can also wait
--   under a catalog id with NO fingerprint (rule 3 of a save), and on one board at one angle
--   all such climbs have the same empty fingerprint, whatever they wait for. So those are one
--   row for each catalog id, which the last column names. In a row for a fingerprint that
--   column is empty, whatever catalog ids its climbs came with.
--   (The release is stricter than the list. Two problems can have the same holds, and a climb
--   that carries a catalog id waits for that id: THE RELEASE, FINDING THE PROBLEM. Climbs that
--   wait for two such problems are ONE row here, under the name most of them carry.)
--   It is made with security_invoker: it reads the waiting table with the rights of whoever
--   asks, never with its owner's. Every privilege on it is revoked from PUBLIC, anon and
--   authenticated. Were SELECT on it granted back by mistake, the read would still be refused
--   at the waiting table, which has no client privilege and no policy (0024).
--   (The file's second view, logbook_import_releasable, is the release's: THE RELEASE.)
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
--   Rules 3 to 8, what a list of climbs does to a logbook, are ONE routine,
--   logbook_import_bring_in(). The save calls it for the climbs it was handed, and the release
--   calls it for climbs that waited (THE RELEASE): a climb comes in under the same rules
--   whichever way it comes.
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
--      the fingerprint (THE RELEASE, FINDING THE PROBLEM, says which of the two decides), so
--      it has at least one of the two; the fingerprint is empty (null) only where there is a
--      catalog id (0024's check on the table). A climb that waits already is left as it is.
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
--      Neither rule touches a row that came in as a SEND. Such a row is known by its id, and
--      not by the list at hand: an id worked out from an entry is a UUID of version 5, and a
--      tries row an import made has a random id, of version 4 (THE IDS, WHAT AN ID TELLS). A
--      marked row that is not a send and has a version-5 id came in as a send, and the person
--      has switched it to not sent since: rule 8 leaves it as it is, and so do rules 6 and 7,
--      also when the list does not carry its entry. (The list of a release never carries it:
--      THE RELEASE. And an entry can be gone from a later import.) A row under the id of one
--      of the list's entries is passed over as well, whatever its id looks like.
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
--   save reads the column. (The release needs no id worked out: a climb waits under its
--   id.) It is in no answer, no error, no request row and no message.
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
--   WHAT AN ID TELLS. Every row the import writes with the mark is under one of two kinds of
--   id. A send is under the id worked out from its entry, a UUID of version 5: the save works
--   it out, a climb that waits is kept under it, and the release brings the climb in under
--   the id it waited under. A tries row is under a random id, of version 4 (gen_random_uuid).
--   No statement of the import writes a marked row any other way. Rules 6 and 7 rest on that:
--   among a person's marked rows that are not sends, one with a version-5 id came in as a
--   send, and one with a version-4 id is a tries row an import made. The version is the 15th
--   character of the id's text.
--   Two things can break the pattern, neither of them the import's doing: a waiting climb
--   that was written by hand under an id of another kind, and a person who changes the id of
--   a row of their own through the API. What that changes is which of that one person's own
--   marked rows the two rules pass over, and nothing of anyone else's.
--
-- THE RELEASE
--   logbook_import_release_waiting() returns jsonb. The scheduler runs it every 5 minutes, and
--   the owner may run it by hand in the SQL Editor. No API role may execute it.
--     {"people": n, "released": n, "added": n, "busy": n, "failed": n, "put_off": n}
--         people    the people of whom at least one climb left the waiting table in this run
--         released  those climbs
--         added     of them, the ones that came in as a row. The others were passed over: the
--                   logbook had them. (A tries row that came in and gave way to a send in the
--                   same run, rule 7, is among the added.)
--         busy      the people who were left for the next run, because a call of their own or
--                   a save for them was under way
--         failed    the people for whom something went wrong. Nothing of theirs was written,
--                   and the next run tries them again.
--         put_off   the people who had a climb to release and were not taken in this run,
--                   because the run had its 50 people (AT MOST 50 PEOPLE A RUN, below). The
--                   runs after it take them.
--     A run with nothing to release answers six zeros, and has written nothing at all. (One
--     kind of run answers six zeros and is not that one: the end of WHAT COMES IN UNDER WHICH
--     ID, below.)
--
--   WHAT IT DOES. A climb on a problem the catalog lacks waits (rule 3). Every run looks at
--   EVERY waiting climb and asks whether the catalog has its problem now. There is no shortcut
--   by what has changed in the catalog since the last run: a climb can be parked after its
--   problem arrived, and such a shortcut would leave it waiting for good. A climb whose
--   problem is there leaves the waiting table and goes through the rules of a save as a climb
--   of a list. It comes in, or it is passed over because the logbook has it: a send the
--   person has logged by hand meanwhile (rule 5), a tries entry whose day has its row (rules
--   5 and 6). A climb whose problem is still not there waits on, untouched.
--
--   FINDING THE PROBLEM
--     1. By the catalog id the climb waits with, when the catalog has a problem under that id
--        and has not marked it deleted.
--     2. By the fingerprint, on the climb's board at the climb's angle: a problem there that
--        is not marked deleted and whose holds have the climb's fingerprint (catalog_hold_key
--        of its holds). The same holds on another board, or at another angle, are another
--        problem. The fingerprint decides for two kinds of climb, and for no other:
--          • a climb that waits with NO catalog id (none, or an empty text);
--          • a climb whose catalog id the catalog HAS, and has marked deleted.
--     A CLIMB WHOSE CATALOG ID THE CATALOG DOES NOT HAVE WAITS FOR THAT ID, whatever its
--     fingerprint would find. The id names one problem, which is still to come, and a problem
--     with the same holds that is there already is another problem. A save goes by the catalog
--     id alone as well (rule 3), and the two have to agree: released onto the other problem, a
--     send would stay there for good when its own problem arrives (it is known by its id,
--     wherever it sits), and a tries entry would come in a second time, on its own problem, at
--     the next import.
--     A climb that waits with no fingerprint is found by its catalog id, or not at all.
--     Several problems on one board at one angle can have the same holds. The climb then goes
--     to one of them: the one whose name is the climb's (spaces at the ends and upper and
--     lower case aside); then the one whose method fits the climb's foot rule; then the one
--     with the most repeats; then the one with the higher id. The order is fixed, so that a
--     climb lands on the same problem whenever it is looked at.
--     A problem that is marked deleted is not there. A climb that waits under its id is
--     released when the mark is taken off, or onto another problem with its fingerprint as soon
--     as the catalog has one: the catalog has let the first problem go, and the climb follows
--     its holds. (Should the mark be taken off after THAT, the climb stays where it was
--     released, and what goes for a climb on another problem with the same holds goes for it:
--     the paragraph above.)
--
--   SAVE BY SAVE. The climbs of a person that ONE save parked are one list for the rules (they
--   share the moment they were parked, logbook_import_waiting.created_at), and a person's
--   lists go through the rules one after the other, the oldest first. The rules were written
--   for the list of one import at a time, and it shows in a day that was imported in its
--   middle:
--     An import in the middle of a day parks a tries entry of 3. The person sends the problem
--     later that day, and the next import parks the day's send. Its 5 tries have those 3 in
--     them (the import service folds a day: rule 4). List by list, the tries row comes in,
--     then gives way to the send (rule 7), and the logbook has a send of 5: where it would be
--     had the catalog had the problem all along. Taken as one list, the two would be folded,
--     the send would come in with 8, and nothing ever lowers a send.
--   What one save parked side by side IS folded, as a save folds its list: a save does not
--   fold the climbs it parks.
--   That moment is ALL that tells a person's lists apart, and all that orders them. It is the
--   database's clock at the start of the save's transaction, to the microsecond: one moment
--   for everything a save parks, while a climb that waits already keeps the moment of the save
--   that parked it. A person's saves do not share a moment, and their moments come in the
--   order of the saves: a person has one open request at a time (0024's unique index), a save
--   ends its request in the transaction that parks its climbs, and a second call for an ended
--   request parks nothing. So a person's next save starts after this one is through.
--   Only a clock that is set BACK between two saves of a person changes that. Set back past
--   the earlier save, it puts the later save's list first: the example then ends with the
--   tries row beside the day's send, and the next import puts that right (WHAT A WAITING CLIMB
--   CAN BE BEHIND ON, below). Set back to the earlier save's very microsecond, it makes ONE
--   list of the two saves, folded as one save's list is: the send of 8, which no import
--   lowers. Nothing breaks such a tie: the moment is all a waiting climb keeps of its save.
--   (Two saves made by hand in one transaction share their moment in the same way. Over the
--   API every call is a transaction of its own.)
--   Inside a list, of two climbs made at the very same moment the one with the lower waiting
--   id counts as the first.
--   What this order cannot know is which of the older waiting climbs a later import still
--   carried. So two things come out smaller than one import of the whole logbook would make
--   them, until the person's next import, which carries the whole day, puts them right: two
--   tries entries of one day that different saves parked end as the larger of the two and not
--   their sum (rule 6 then raises the row); and where different saves parked two sends of one
--   day, one send by hand on that day passes both over (rule 5 then brings one in).
--
--   AT MOST 50 PEOPLE A RUN. A run is one transaction. It keeps the lock of every person it
--   has handled, and the rows it wrote for them, until it ends. A call of such a person's own
--   waits behind the rest of the run meanwhile, and the API gives that call a few seconds. And
--   the locks a run holds add up in a table the whole database shares, which has an end. After
--   a large addition to the catalog a great many people can have a climb to release at once.
--   So a run takes at most 50 of them, and the runs after it, 5 minutes apart, take the rest:
--   `put_off` says how many a run left.
--   The 50 are picked AT RANDOM among everyone who has a climb to release, anew at every run,
--   and are then handled in the order of their ids. Taken in a fixed order, the same people
--   would come first every time, and for some people a run can do nothing, run after run: a
--   person whose only such climb is passed over every time (its id is held by another account,
--   next paragraph) and a person whose release fails every time. Picked at random, such a
--   person has a place in a run as often as anyone else, and no oftener: they cannot keep the
--   others out.
--   A person who is busy counts among the 50, and so does a person whose release fails.
--   The number is PROVISIONAL (manual step 7).
--
--   WHAT COMES IN UNDER WHICH ID. A send comes in under the id it waited under, which is the id
--   worked out from its entry (THE IDS), so that a later import knows it. A tries row comes in
--   under a new random id, never under the id it waited under, and is found again by what it
--   is. A send whose id another account holds as a climb is passed over (THE IDS): it goes on
--   waiting, the person's other climbs are released, nothing is raised, and every later run
--   passes it over again until the id is free. (Where the other account takes the id in the
--   very moment of a run, after the run has looked, the send is not written and waits no
--   longer, as in a save: the other account's row is not touched, and an import of the person
--   that finds the id taken counts the climb as already there.)
--   A person whose ONLY climb with a problem is such a send has something to release at every
--   run, and nothing is released. Each run that picks them takes their lock, makes a list for
--   them and puts it through the rules, and writes nothing to the logbook or to the waiting
--   table. That run is not a run with nothing to release, though it can answer six zeros
--   like one.
--
--   WHAT A WAITING CLIMB CAN BE BEHIND ON. Three things, each put right by the rules, when the
--   climb is released or at the person's next import:
--     • A climb that waits already is left as it is by a later save (rule 3). So a tries entry
--       can wait with an older total than its day ended with. It is released with that total,
--       and the next import raises the row (rule 6).
--     • A tries entry can come in as a tries row beside an imported send of its problem and
--       day, where one import would have folded the two: when a save brought that send in
--       first (the problem arrived, and the person's import ran before the next run of the
--       release), or when the tries entry was parked by a later save than the send. The next
--       import takes the row out (rule 7) and raises the send to the day's total (rule 6).
--     • When the catalog marks a problem deleted, a later import parks again what the logbook
--       does not hold under the entry's own id: a tries entry, whose row has a random id, and
--       the entry of a send that a removal took out. Such a climb counts as waiting although
--       the logbook knows it. When the problem is back, the tries entry finds its row by
--       person, problem and day, raises it and adds nothing (rule 6), and the send comes back
--       (rule 8).
--   One thing is NOT put right by the rules. Where the catalog marks a problem deleted and
--   has ANOTHER problem with the same holds on that board at that angle (a copy is taken out
--   and the problem it copied stays, say), a climb parked again as in the last point is
--   released onto that other problem (FINDING THE PROBLEM). For a send that a removal took
--   out, that is as it should be: it comes back there. A tries entry comes in there as a row
--   of its own, beside the row the logbook keeps on the deleted problem, so the day's tries
--   are in the logbook twice, once on each problem. Later imports park the entry again and
--   add nothing more (rules 5 and 6). Only the person can take one of the two out; a removal
--   takes both, with every other imported climb.
--
--   WHO HEARS OF IT. The person's live sessions: one nudge for each board a climb was written
--   on (rule 10). And the person's own screen: one nudge on their private topic (0024's, with
--   nothing in it) whenever at least one of their climbs left the waiting table. That is so
--   also when every one of them was passed over, because the numbers that screen shows have
--   changed. The owner is not told of a release.
--
-- THE REMOVAL
--   remove_imported_climbs() returns jsonb. For a signed-in person, about their own logbook:
--   it takes no argument, and the logbook is the caller's. The app is written against this:
--   change it only together with the app. It writes: call it with POST.
--     {"result": "ok", "removed": n, "waiting_removed": n}
--         removed          the imported climbs that were in the logbook, and are deleted now
--         waiting_removed  the climbs that waited, and wait no longer
--       Both are 0 when there was nothing to remove, which is no error.
--     {"result": "open_request"}
--         The caller has an import request that waits or runs. Nothing is changed. (Its save
--         may be on its way, and would bring the climbs straight back.)
--     {"result": "not_signed_in"}
--         The caller has no user id. Nothing is read. (A signed-out caller does not get this
--         far: it is refused at the grant.)
--   It raises only for a fault in the setup, a transaction above READ COMMITTED, as the
--   functions for a person in 0024 do.
--
--   WHAT IT DOES, for the caller and for nobody else:
--     1. Every climb of theirs that carries the mark is deleted, loses the mark and loses its
--        comment. Deleted in the logbook's own way: the row stays and says deleted, which is
--        what the app's sync understands. No word an import brought stays behind. This goes
--        for a marked climb the person had deleted already as well.
--     2. Every climb of theirs that waits is deleted outright.
--     3. Their import requests that succeeded are stamped as removed (removed_at), each once:
--        a request that has its stamp keeps it.
--     4. One nudge for each board on which a climb left the logbook (THE QUIET FLAG).
--   WHAT IT LEAVES ALONE: every climb without the mark. That is what the person logged by
--   hand, and what they made their own (THE MARK): a tries row an import made, to which the
--   person has added a try, stays in the logbook. An imported send keeps its mark whatever the
--   person changes on it, so stars and words they put on such a send go with it.
--
--   AFTERWARDS the logbook holds no climb an import may write into, and the next import starts
--   clean (rule 8): every send comes back under its id, as the import carries it, and every
--   tries entry comes in as a new row. Because the removal takes the mark off, that goes for a
--   send the person had deleted by hand before the removal too: the mark is what told a save
--   that a climb was imported before, and stays deleted. (A deleted row without the mark under
--   a send's id comes back whoever deleted it. Nothing tells what a removal left from an
--   imported climb the person made their own and then deleted.)
--   The person's own screen is not nudged: it is the screen that asked.
--
-- What makes it safe. The file creates no table, and applying it changes one row: the config
-- row gets its secret. Two things in it run on every write to a logbook, one on every write
-- to the catalog, and one every 5 minutes with nobody calling it:
--   • the pin sets `imported` in the row being written and does nothing else. It reads only
--     that row, raises nothing and refuses no write; every other column is stored as sent.
--   • the nudge function is 0012's with one comparison in front of it. With the flag unset it
--     does what it did, and 0012's own suite runs on it again in the migration test.
--   • the fingerprint function never raises, so it cannot refuse a catalog write.
--   • the release reads the waiting climbs, and as long as none of them has its problem in
--     the catalog it writes nothing at all. Before the first import nothing waits.
-- The save runs when the import service calls it, the removal when a person does, and neither
-- at any other time.
-- After the extension the file runs a guard, and stops there, before anything else is made,
-- on a database older than Postgres 15 (the views' security_invoker needs it) and on one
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
--      meanwhile waits, and then finds the request ended. The removal of imported climbs
--      takes the same person's lock first, and the release of waiting climbs tries it.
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
-- WHAT MAKES THE RELEASE SAFE
--   1. Nobody calls it, and nobody can aim it. It takes no argument. EXECUTE is revoked from
--      PUBLIC, anon, authenticated and the service role: it is run by the scheduler, as the
--      role that applies this file, and by the owner by hand. The same four are shut out of
--      what stands behind it: the routine it calls, the function that makes the routine's
--      list, and the view it reads. It is not SECURITY DEFINER, and neither is the routine it
--      calls: were EXECUTE ever granted by mistake, a client's call would run with the
--      client's own rights and be refused at the waiting table.
--   2. The rules of a save, by the statements of a save (logbook_import_bring_in), so that the
--      two cannot drift apart. What is safe about those statements is said above: they write
--      one person's rows, never a climb without the mark, nothing under an id that another
--      account holds, and the unique index never ends them.
--   3. It writes for the person a waiting climb belongs to and for nobody else: a person's
--      list is made from that person's waiting rows, and the routine is handed that person.
--   4. One person's lock, tried. It never runs between the steps of that person's save,
--      removal or request, and it never waits for a person (the function says why).
--   5. One person's failure is that person's. Each person is released inside a block of their
--      own, which is undone as a whole, so nobody is ever half released: what a run did for a
--      person is all there, or none of it is.
--   6. It reads the catalog and never writes it, and it writes nothing of the import's
--      requests or switches. A fault in it cannot hold back the stamp of the sweep (0024),
--      which is a job of its own.
--   7. Only at READ COMMITTED, and through the triggers of the logbook's table, like the save.
--   8. A run has an end. It takes at most 50 people, whoever they are and however many have a
--      climb to release, so what it locks and what it holds back until it ends is the work
--      for 50 people at most (THE RELEASE, AT MOST 50 PEOPLE A RUN).
--   What it does not rule out:
--     • A run that takes too long all the same. The number of PEOPLE in a run is bounded, the
--       number of climbs that wait for one person is not, and releasing a person's climbs is
--       about as much work as saving them. A call of a person's own that waits behind a long
--       run can outwait the few seconds the API gives it; it is refused then, and is made
--       again. And the scheduler's own time limit can cut a run off: such a run has written
--       nothing, and the next one starts over with 50 people picked anew. That is why the
--       number is PROVISIONAL, and what manual step 7 has the owner time.
--     • That a person waits some runs for their turn. With N people to release, the last of
--       them is reached after about N / 50 runs, 5 minutes apart, and a person the runs can
--       do nothing for takes a place in each run that picks them.
--     • An account that is deleted in the very moment its climbs are released: the worst of
--       that is a deadlock error, which is that person's failure for this run, or the
--       deletion's, which is then asked for again.
--
-- WHAT MAKES THE REMOVAL SAFE
--   1. It cannot be aimed. It takes no argument: the logbook is that of auth.uid(), and every
--      statement names that person. EXECUTE is revoked from PUBLIC, anon and authenticated
--      and granted to authenticated alone, and a caller with no user id is answered before a
--      row is read.
--   2. It takes out what carries the mark and nothing else, and only an import puts the mark
--      on a climb (THE MARK). A climb the person logged by hand is not locked, not written
--      and not stamped.
--   3. The person's lock first, as in every call of that person, in the save and in the
--      release. It never runs between the steps of one of them, and what it saw when it
--      looked for an open request holds to its end.
--   4. Every outcome the app must tell apart is a returned value, never a raised error (0024's
--      rule for what a person calls).
--   5. It deletes as the logbook deletes. The row stays, says deleted and is stamped by 0002's
--      trigger, so the app's sync takes the climb away wherever the person is signed in. It
--      writes through the triggers of the logbook's table: the pin lets the owner's mark
--      through, and 0012's trigger is quiet for this one transaction.
--   6. No dynamic SQL, SECURITY DEFINER with an empty search_path, every object
--      schema-qualified, every UPDATE and DELETE with a WHERE clause, a time limit of its own.
--   What it cannot give back: the stars and the words a person put on an imported send, and
--   which imported climbs they had deleted. The app asks before it calls.
--
-- Safe to run twice: the functions, the trigger and the views are replaced in place (the
-- trigger with CREATE OR REPLACE, so that there is no moment without the pin; the owner's list
-- with its newest column last, the one place where CREATE OR REPLACE VIEW can add a column),
-- the extension, the column and the index are made only when missing (so the secret that came
-- with the column is made once, and never again), scheduling the release under the name it
-- already has replaces that job, and the privilege statements repeat to no effect.
--
-- Statement order: uuid-ossp → the guard → the fingerprint (function, privileges, index) →
-- the pin (function, trigger, privileges) → the quiet flag (the helper, then 0012's function
-- replaced) → the owner's list → the id secret → the list's maker and the routine behind the
-- save and the release → the save → the release (its view, its function, its schedule) → the
-- removal.
-- The index comes BEFORE the trigger on purpose. Making a trigger locks ascents against
-- writes until the transaction ends, and the file is one transaction when it is run whole
-- (pasted into the SQL Editor, or by `supabase db push`). Building the index is the one slow
-- statement here. With the trigger made after it, logbook writes wait only for the moment
-- the last statements take; the other way round they would wait for as long as the index
-- takes to build.
-- The id secret and everything after it come last, and are quick. Adding the column locks the
-- config table until the transaction ends. What waits for that is a call of the import, which
-- reads its switches there, and never a logbook write; placed behind the index, it waits a
-- moment. Nothing after it takes a lock on the logbook's table or on the catalog: functions,
-- a view over tables that are there, and a job for the scheduler.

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
-- One row per board, angle and fingerprint; and, for the climbs that wait with no fingerprint,
-- one row per board, angle and catalog id. The name is the one most of the waiting climbs
-- carry, spaces at its ends not counted and blank names left out; of two names equally common,
-- the first in sort order. The order ends on board, angle, fingerprint and catalog id, so that
-- problems with the same counts come in the same order every time.
-- source_catalog_id is the LAST column on purpose: the view was made without it at first, and
-- CREATE OR REPLACE VIEW can add a column at the end and nowhere else.
create or replace view public.logbook_import_most_waited
    with (security_invoker = true)
as
select w.layout_id,
       w.angle,
       coalesce(mode() within group (order by nullif(btrim(w.problem_name), '')), '') as problem_name,
       w.hold_key,
       count(distinct w.user_id) as people,
       count(*) as climbs,
       case when nullif(w.hold_key, '') is null then w.source_catalog_id end as source_catalog_id
from public.logbook_import_waiting w
group by w.layout_id, w.angle, w.hold_key,
         case when nullif(w.hold_key, '') is null then w.source_catalog_id end
order by count(distinct w.user_id) desc, count(*) desc, w.layout_id, w.angle, w.hold_key,
         case when nullif(w.hold_key, '') is null then w.source_catalog_id end;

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
-- logbook_import_new_list: makes the list of climbs that logbook_import_bring_in (below) works
-- on, empty. ONE place for the save and for the release of waiting climbs: each calls this and
-- then fills the list by naming its columns, so that the two cannot hand the rules lists of
-- different shapes. logbook_import_bring_in says what each column is for.
--
-- The list is a temporary table in the caller's own session, pg_temp._logbook_import_climbs,
-- and goes with the caller's transaction (ON COMMIT DROP). A list that an earlier call in the
-- same transaction left is dropped first: the release makes one list after the other in one
-- transaction, and so does whoever calls a save twice by hand. Through the API every save is
-- a transaction of its own, and finds none.
--
-- No column is NOT NULL, and none has a check. What a climb must have is checked by the save
-- and by the routine, each of which refuses the whole list with a message of its own; a
-- constraint here would refuse it first, with another. The five columns the routine fills in
-- start out as it expects them: nothing worked out, not held, not there.
--
-- Private: it runs as whoever calls it, which is the save (as its owner) or the release. No
-- client role may execute it, and it would give one nothing: an empty table of the caller's
-- own, in the caller's own session. The service role is shut out as well, in the guard after
-- the release.
create or replace function public.logbook_import_new_list()
    returns void
    language plpgsql
    set search_path = ''
as $$
begin
    if to_regclass('pg_temp._logbook_import_climbs') is not null then
        drop table pg_temp._logbook_import_climbs;
    end if;
    create temp table _logbook_import_climbs (
        -- the climb, as the import carries it
        entry_id          bigint,
        kind              text,
        source_catalog_id text,
        layout_id         int,
        angle             int,
        hold_key          text,
        name              text,
        voted_grade       text,
        date              timestamptz,
        tries             int,
        stars             int,
        comment           text,
        day_start         timestamptz,
        foot_rule         text,
        -- its problem, and its id
        in_catalog        boolean,
        catalog_name      text,
        catalog_grade     text,
        board             int,
        entry_uuid        uuid,
        -- what the routine works out
        utc_day           date,
        day_from          timestamptz,
        held              boolean default false,
        row_tries         int,
        there             boolean default false
    ) on commit drop;
    -- Two indexes, for speed alone: no rule depends on them. The rules join the list to the
    -- person's logbook, and the database picks how. What it has on record about the logbook is
    -- from before this import, so it takes the person for someone with hardly a climb, and
    -- goes through the whole list once for every row of theirs it meets. With an index that
    -- look is a probe. Without, a logbook imported a second time took the square of its size
    -- (24,000 climbs, every fourth a tries entry: about 20 seconds, against 1).
    create index on pg_temp._logbook_import_climbs (source_catalog_id);
    create index on pg_temp._logbook_import_climbs (entry_uuid);
end;
$$;

revoke all on function public.logbook_import_new_list() from public, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_bring_in: what a list of climbs does to a person's logbook. Rules 3 to 8 of
-- THE RULES OF A SAVE above, in ONE place for the save and for the release of waiting climbs,
-- so that the two cannot drift: a climb that waited comes in under the very statements a climb
-- of a save comes in under. The numbers in the body are the rules'.
--
-- THE LIST IT WORKS ON is a temporary table that its caller makes in the caller's own
-- transaction (with logbook_import_new_list, above), pg_temp._logbook_import_climbs, and that
-- is dropped with that transaction. It holds one row for each climb, in typed columns:
--     entry_id       a number that tells the climbs of the list apart, and says which of two
--                    climbs made at the same moment is the first (rules 4 and 5)
--     kind, date, tries, stars, comment, voted_grade, day_start
--                    the climb, as THE SAVE describes it
--     source_catalog_id, in_catalog, catalog_name, catalog_grade, board
--                    its problem. in_catalog says that the catalog has the problem and has not
--                    marked it deleted (rule 3): the name and the grade are then the
--                    catalog's, and board is the catalog's board. For every other climb board
--                    is the climb's own.
--     layout_id, angle, hold_key, name, foot_rule
--                    what a climb that waits is kept with
--     entry_uuid     the id worked out from its entry (THE IDS)
--   and five columns that the caller leaves as the list's maker set them (empty, empty,
--   false, empty, false) and this routine sets:
--     utc_day        the UTC day of the climb's time: the day of the logbook's one tries row
--                    (rule 4)
--     day_from       the first moment of the person's own day (rule 5): day_start, or the
--                    start of that UTC day where none was given
--     held           the climb is a send that the logbook holds already under that id
--     row_tries      the tries of that row, where the row is one that rule 6 may raise (live,
--                    still a send, still marked)
--     there          a rule has found the climb in the logbook
-- Two kinds of climb leave the list on the way: one whose id another account holds, before any
-- rule looks at it, and a tries entry that is folded into another entry of its day.
--
-- It answers `added`, the climbs that came in as a row (rule 8), and `boards`, the boards on
-- which it wrote a climb. Sending the nudges (rule 10) is the caller's, and so is counting what
-- waits (rule 9): the caller reads the list as this routine leaves it. And so is counting the
-- logbook table again after many new climbs (THE COUNT, at the save), which `added` is for.
--
-- WHAT ITS CALLER MUST HAVE DONE: taken the person's lock (0024's), set the quiet flag, and
-- made and filled the list. The routine checks no caller and takes no lock itself. It refuses
-- a list with a climb it could not apply (a kind it does not know, no time, tries below 1,
-- stars outside 0 to 5), so that no climb is ever taken out of the waiting table and then
-- written nowhere. Under the person's lock it waits for nothing but a climb of the person's
-- own that the person is writing at that very moment.
--
-- Private: it runs as whoever calls it, which is the save or the release, as the owner of the
-- logbook's table. Executable by no client role, and not by the service role (the guard after
-- the release). And NOT SECURITY DEFINER, on purpose: were EXECUTE ever granted by mistake, a
-- client's call would run with that client's own rights, and stop at the waiting table, on
-- which no client holds anything (0024).
create or replace function public.logbook_import_bring_in(p_user uuid, out added int, out boards int[])
    language plpgsql
    set search_path = ''
as $$
declare
    v_n       int;
    v_touched int[];
    v_board   int;
    v_send    record;
begin
    added := 0;
    boards := '{}';
    if p_user is null then
        raise exception 'logbook_import_bring_in needs a person' using errcode = 'null_value_not_allowed';
    end if;

    -- Every climb of the list must be one the statements below know what to do with. (The save
    -- has refused such a list by now, with a message of its own.)
    if exists (
        select 1
        from pg_temp._logbook_import_climbs i
        where i.kind is null or i.kind not in ('send', 'tries')
           or i.tries is null or i.tries < 1
           or i.stars is null or i.stars not between 0 and 5
           or i.date is null
           or i.entry_uuid is null
    ) then
        raise exception 'logbook_import_bring_in: a climb in the list is not well formed' using errcode = '22023';
    end if;

    -- The two days of every climb: its UTC day (rule 4) and the person's own day (rule 5).
    update pg_temp._logbook_import_climbs i
    set utc_day = (i.date at time zone 'utc')::date,
        day_from = coalesce(i.day_start, date_trunc('day', i.date at time zone 'utc') at time zone 'utc')
    where i.utc_day is null;

    -- THE IDS. A climb whose id another account holds, as a climb or as a waiting climb, is
    --    left out: it leaves the list here, before any rule looks at it, and nothing of it is
    --    written. A save has counted it by now, so there it ends as already there (rule 9); a
    --    climb that waited goes on waiting. (A tries entry on a problem the catalog has comes
    --    in under a random id, and is not looked at.)
    delete from pg_temp._logbook_import_climbs i
    where (not i.in_catalog or i.kind = 'send')
      and (exists (select 1 from public.ascents a
                   where a.id = i.entry_uuid and a.user_id <> p_user)
           or exists (select 1 from public.logbook_import_waiting w
                      where w.id = i.entry_uuid and w.user_id <> p_user));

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
                       and p.user_id = p_user
                       and p.sent and not p.deleted and p.imported)
    where i.kind = 'send'
      and exists (
          select 1
          from public.ascents p
          where p.id = i.entry_uuid
            and p.user_id = p_user
            and (not p.deleted or p.imported)
      );

    -- 3. A climb is in one place. Where the catalog has the problem of a climb that waited,
    --    the climb waits no longer: its waiting row goes, and the rules below make of the
    --    climb what they make of any other. This stands before the fold, which takes entries
    --    out of the list: the waiting row of an entry that is folded away goes too.
    delete from public.logbook_import_waiting w
    using pg_temp._logbook_import_climbs i
    where w.user_id = p_user
      and w.id = i.entry_uuid
      and i.in_catalog;

    -- 4. The climbs that share a problem and a UTC day are folded, in one statement: the
    --    entry that is kept takes the tries, and the tries entries folded into it leave the
    --    list. They come in under no id, so in a save they end as already there (rule 9).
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
        where h.user_id = p_user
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
          where h.user_id = p_user
            and h.source_catalog_id = i.source_catalog_id
            and not h.deleted and not h.imported
            and h.date >= i.day_from and h.date < i.day_from + interval '24 hours'
      );

    -- 6. The tries row an import made for the entry's problem and UTC day is raised, never
    --    lowered. Every condition is in the statement itself: a row the person is changing
    --    at this very moment is waited for, and then judged as they left it.
    --    A tries row an import made has a random id, a UUID of version 4. A row whose id is
    --    of version 5 is no such row, however it looks: its id was worked out from an entry,
    --    so it came in as a send, and the person has switched it to not sent since. Rule 8
    --    leaves it as it is, and so do this statement and the next, whether or not the list
    --    carries its entry (the list of a release never does). The version is the 15th
    --    character of the id's text (THE IDS, WHAT AN ID TELLS). A row under the id of one of
    --    the list's entries is passed over as well, whatever its id looks like.
    with written as (
        update public.ascents a
        set tries = i.tries
        from pg_temp._logbook_import_climbs i
        where i.in_catalog and i.kind = 'tries'
          and a.user_id = p_user
          and a.source_catalog_id = i.source_catalog_id
          and not a.sent and not a.deleted and a.imported
          and (a.date at time zone 'utc')::date = i.utc_day
          and a.tries < i.tries
          and substr(a.id::text, 15, 1) <> '5'
          and not exists (select 1 from pg_temp._logbook_import_climbs e where e.entry_uuid = a.id)
        returning a.board_layout_id
    )
    select coalesce(array_agg(distinct w.board_layout_id), '{}') into v_touched from written w;
    boards := boards || v_touched;

    -- 6, for a send. An imported send follows its entry as well: its tries are raised to the
    --    entry's when those are more, and never lowered. The entry's tries are what the fold
    --    left (rule 4), so the day's tries entries count toward them. The row is found by its
    --    id, and it must be this person's, live, still a send and still marked: every
    --    condition is in the statement, on the row itself. A send by hand has no such id, and
    --    a row the person deleted, switched to not sent or made their own stays as it is.
    --    The rows are written one by one, each by its id, and only those whose tries were
    --    fewer at the look above (row_tries): mostly none, and a handful after a day at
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
          and a.user_id = p_user
          and a.sent and not a.deleted and a.imported
          and a.tries < v_send.tries
        returning a.board_layout_id into v_board;
        if found then
            boards := boards || v_board;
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
        where a.user_id = p_user
          and a.source_catalog_id = s.source_catalog_id
          and not a.sent and not a.deleted and a.imported
          and (a.date at time zone 'utc')::date = s.utc_day
          and substr(a.id::text, 15, 1) <> '5'
          and not exists (select 1 from pg_temp._logbook_import_climbs e where e.entry_uuid = a.id)
        returning a.board_layout_id
    )
    select coalesce(array_agg(distinct w.board_layout_id), '{}') into v_touched from written w;
    boards := boards || v_touched;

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
          where a.user_id = p_user
            and a.source_catalog_id = i.source_catalog_id
            and not a.sent
            and (a.date at time zone 'utc')::date = i.utc_day
            and (not a.deleted or a.imported)
      );

    -- 8. The sends come in under their ids. A row that is there is left alone, except a
    --    deleted one without the mark, which comes back. Whose rows are under these ids was
    --    looked at when this routine began (THE IDS). For what another account has taken since,
    --    the rule stands here once more: on the row itself, where the id is held as a climb,
    --    and in the first condition, where it is held as a waiting climb.
    with written as (
        insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, problem_grade, voted_grade,
                                    tries, stars, comment, sent, board_layout_id, imported, deleted)
        select i.entry_uuid, p_user, i.date, i.source_catalog_id, i.catalog_name, i.catalog_grade,
               case when coalesce(i.voted_grade, '') <> '' then i.voted_grade else i.catalog_grade end,
               i.tries, i.stars, coalesce(i.comment, ''), true, i.board, true, false
        from pg_temp._logbook_import_climbs i
        where i.in_catalog and i.kind = 'send' and not i.there
          and not exists (select 1 from public.logbook_import_waiting w
                          where w.id = i.entry_uuid and w.user_id <> p_user)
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
    added := added + v_n;
    boards := boards || v_touched;

    -- 8. The tries entries come in as new rows under random ids. ON CONFLICT DO NOTHING is
    --    there for one case: the person logged a try on that problem and day after the look
    --    above and before this insert. The unique index would refuse the row, and with it
    --    everything the caller is doing. Passed over instead, the climb counts as already
    --    there.
    with written as (
        insert into public.ascents (id, user_id, date, source_catalog_id, problem_name, problem_grade, voted_grade,
                                    tries, stars, comment, sent, board_layout_id, imported, deleted)
        select gen_random_uuid(), p_user, i.date, i.source_catalog_id, i.catalog_name, i.catalog_grade, i.catalog_grade,
               i.tries, i.stars, coalesce(i.comment, ''), false, i.board, true, false
        from pg_temp._logbook_import_climbs i
        where i.in_catalog and i.kind = 'tries' and not i.there
        on conflict do nothing
        returning board_layout_id
    )
    select count(*), coalesce(array_agg(distinct w.board_layout_id), '{}') into v_n, v_touched from written w;
    added := added + v_n;
    boards := boards || v_touched;

    -- 3. What the catalog lacks, waits: under its catalog id, its fingerprint, or both. A
    --    climb that waits already is left as it is. A send that is held does not wait.
    --    The waiting climbs are written here, with the other rows that come in and after
    --    every statement that can wait for a row, so that what another account has taken in
    --    the meantime is seen. A climb is not made to wait under an id that another account
    --    holds as a climb (the condition, which sees what was committed before this
    --    statement began) or as a waiting climb (ON CONFLICT).
    --    (Only a save hands over such climbs. Every climb in a list of the release has its
    --    problem.)
    insert into public.logbook_import_waiting
        (id, user_id, source_catalog_id, layout_id, angle, hold_key, problem_name, foot_rule, day_start, climb)
    select i.entry_uuid, p_user, i.source_catalog_id, i.board, i.angle, i.hold_key, coalesce(i.name, ''),
           i.foot_rule, i.day_start,
           jsonb_build_object('kind', i.kind, 'date', i.date, 'tries', i.tries, 'stars', i.stars,
                              'voted_grade', coalesce(i.voted_grade, ''), 'comment', coalesce(i.comment, ''))
    from pg_temp._logbook_import_climbs i
    where not i.in_catalog and not i.held
      and not exists (select 1 from public.ascents a
                      where a.id = i.entry_uuid and a.user_id <> p_user)
    on conflict (id) do nothing;
end;
$$;

revoke all on function public.logbook_import_bring_in(uuid) from public, anon, authenticated;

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
-- WHAT IS ITS OWN, and what it shares. The save checks its caller and what it was handed,
-- takes the locks, makes the list of climbs (logbook_import_bring_in above says what the list
-- is) with each climb beside its catalog problem where the catalog has one, counts, and ends
-- the request. What the list does to the logbook (rules 3 to 8) is that routine's, which the
-- release of waiting climbs calls as well. (The list is made empty by logbook_import_new_list,
-- which the release calls too, and filled here.)
--
-- THE COUNT. A logbook that has just grown by many climbs is counted again (ANALYZE), for
-- speed alone: no rule depends on it. The database picks how to run a statement from what it
-- has on record about a table, and it brings that up to date by itself only now and then.
-- Until it does, it takes this person for someone with hardly a climb, and the next import of
-- the same logbook, the removal of its climbs and a release each read the person's logbook
-- once for every climb of theirs: 6 seconds at 5,000 climbs and 24 at 10,000 on a small hosted
-- project, where a first import takes 1. Counting takes a sample of the table, so its cost
-- does not grow with the table beyond a point.
--   • The save counts once, at its end, when it has added c_many climbs or more. Fewer are
--     not worth a count: so few cost nothing to read often.
--   • The release counts once for a RUN, at its end, when the run has brought that many in,
--     and not once for each person: everyone a run has handled stands still until the run
--     ends. (And before a further list of one person, when the lists before it brought that
--     many in, so that the rules do not run on what the database knew before those.)
--   • It never waits (SKIP_LOCKED): where something else is at work on the table, the
--     database's own upkeep or another save that is counting, the count is left out, with a
--     warning in the database's log, and the database's own count comes later. The lock it
--     takes is kept to the end of the transaction. It holds back no read and no write of a
--     climb, only upkeep of the table itself.
--   • It never fails anything: a count that raises is caught, and leaves a warning in the
--     database's log with the error's SQLSTATE.
--   • It is best effort. A count that was left out is not made up for, and the list's two
--     indexes (logbook_import_new_list) carry such a save meanwhile.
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
    -- From this many new climbs on, the logbook table is counted again (THE COUNT).
    c_many    constant int := 100;
    v_user    uuid;
    v_secret  uuid;
    v_total   int;             -- the climbs in the list
    v_waiting int;             -- of them, those that wait (rule 3)
    v_added   int := 0;        -- of them, those that came in as a row (rule 8)
    v_boards  int[] := '{}';   -- the boards a climb was written on (rule 10)
    v_board   int;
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

    -- The list (logbook_import_bring_in above names its columns). A value of the wrong type
    -- raises here. An empty text for the catalog id or for the fingerprint counts as none.
    -- Beside each climb:
    --   in_catalog  its problem is in the catalog and not marked deleted (rule 3)
    --   board       the catalog's board for such a problem, the climb's own otherwise
    --   entry_uuid  the id worked out from its entry (THE IDS)
    -- The other five columns are left as the list's maker set them, for the routine to set.
    perform public.logbook_import_new_list();
    insert into pg_temp._logbook_import_climbs (
        entry_id, kind, source_catalog_id, layout_id, angle, hold_key, name, voted_grade,
        date, tries, stars, comment, day_start, foot_rule,
        in_catalog, catalog_name, catalog_grade, board, entry_uuid)
    select x.entry_id, x.kind, nullif(x.source_catalog_id, ''), x.layout_id, x.angle,
           nullif(x.hold_key, ''), x.name, x.voted_grade,
           x.date, x.tries, x.stars, x.comment, x.day_start, x.foot_rule,
           c.source_catalog_id is not null,
           c.name,
           c.grade,
           coalesce(c.layout_id, x.layout_id),
           extensions.uuid_generate_v5(
               c_namespace, v_secret::text || '|' || v_user::text || '|' || x.entry_id::text)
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

    -- 3 to 8. What the list does to the logbook is one routine, the one that also brings in a
    --    climb that waited: logbook_import_bring_in(), above. It leaves the list as the count
    --    below needs it: without the climbs that were left out or folded, and with `held` set.
    select b.added, b.boards into v_added, v_boards
    from public.logbook_import_bring_in(v_user) b;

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

    -- THE COUNT (above), last: a save that fails before here has not paid for one.
    if v_added >= c_many then
        begin
            analyze (skip_locked) public.ascents;
        exception when others then
            raise warning 'logbook import: the logbook table could not be counted again (SQLSTATE %). No rule depends on the count.', sqlstate;
        end;
    end if;

    return jsonb_build_object('result', 'ok') || v_counts;
end;
$$;

-- For the import service only, which signs in as an ordinary account: the function lets that
-- one account in (logbook_import_assert_service), and the grant lets it reach the function.
revoke all on function public.logbook_import_save(uuid, jsonb, int) from public, anon, authenticated;
grant execute on function public.logbook_import_save(uuid, jsonb, int) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_releasable: the waiting climbs whose problem the catalog has NOW, each beside
-- that problem. THE RELEASE above says how a problem is found; this view is the one place
-- where it is written down. The release reads it more than once in a run: once to see WHO
-- has a climb to release; then, for each person of the run and under that person's lock, once
-- for the saves that parked their climbs, and once for each of those saves, to fill its list.
-- Read from one definition, these cannot drift.
--
-- One row for each waiting climb that has a problem: the columns of the waiting row, and four
-- of the problem (catalog_id, catalog_name, catalog_grade, catalog_board). A climb whose
-- problem the catalog lacks, or has marked deleted, has no row.
--   by_id   the problem under the climb's catalog id, when the catalog has it and has not
--           marked it deleted. This comes first, and where it finds a problem nothing else is
--           looked at.
--   by_key  otherwise, and only for a climb that HAS a fingerprint and that the fingerprint
--           may decide for: a climb with no catalog id (none, or an empty text), or one whose
--           catalog id is in the catalog and marked deleted, which a second look at the
--           primary key says. The problems on the climb's board at the climb's angle whose
--           holds have that fingerprint and that are not marked deleted. Of several, one, in
--           the order below. The comparison is the one the index catalog_problems_hold_key_idx
--           is built on, word for word, so that such a climb costs one probe of that index. A
--           climb with no fingerprint is never looked up this way, and neither is a climb
--           whose catalog id the catalog does not have: that one has no row here, and waits.
-- The four columns of the problem are by_id's where that found one, and by_key's otherwise.
-- (The catalog's name, grade and board are never empty of value, so the first that is there
-- is the one that was found.)
-- The foot rule is the import's word, and `method` is the catalog's word for the same thing:
-- "Any marked holds" is a problem with no method, "No kickboard" is the method of that name,
-- and "Footless" is either of the two footless methods. Any other foot rule, and none at all,
-- fits no method, and then the foot rule decides nothing.
--
-- Made with security_invoker, like the owner's list: it reads the waiting table with the
-- rights of whoever asks. Every privilege on it is revoked from PUBLIC, anon and
-- authenticated (and from the service role, in the guard after the release), and behind that
-- stands the waiting table, which has no client privilege and no policy (0024). The owner can
-- read it in the dashboard: it is empty but for the minutes between a problem's arrival and
-- the next run, and a row that stays is a climb the release keeps passing over (THE RELEASE
-- says when that is).
create or replace view public.logbook_import_releasable
    with (security_invoker = true)
as
select w.id, w.user_id, w.created_at, w.layout_id, w.angle, w.hold_key, w.problem_name, w.foot_rule,
       w.day_start, w.climb,
       coalesce(by_id.source_catalog_id, by_key.source_catalog_id) as catalog_id,
       coalesce(by_id.name, by_key.name) as catalog_name,
       coalesce(by_id.grade, by_key.grade) as catalog_grade,
       coalesce(by_id.layout_id, by_key.layout_id) as catalog_board
from public.logbook_import_waiting w
left join public.catalog_problems by_id
       on by_id.source_catalog_id = w.source_catalog_id
      and not by_id.deleted
left join lateral (
    select k.source_catalog_id, k.name, k.grade, k.layout_id
    from public.catalog_problems k
    where by_id.source_catalog_id is null
      and w.hold_key is not null
      and (nullif(w.source_catalog_id, '') is null
           or exists (select 1 from public.catalog_problems gone
                      where gone.source_catalog_id = w.source_catalog_id and gone.deleted))
      and k.layout_id = w.layout_id
      and k.angle = w.angle
      and public.catalog_hold_key(k.holds) = w.hold_key
      and not k.deleted
    order by (lower(btrim(k.name)) = lower(btrim(w.problem_name))) desc,
             (case w.foot_rule
                  when 'Any marked holds' then k.method is null
                  when 'No kickboard' then coalesce(k.method = 'No kickboard', false)
                  when 'Footless' then coalesce(k.method in ('Footless', 'Footless + kickboard'), false)
                  else false
              end) desc,
             k.repeats desc,
             k.source_catalog_id collate "C" desc
    limit 1
) by_key on true
where by_id.source_catalog_id is not null
   or by_key.source_catalog_id is not null;

revoke all on table public.logbook_import_releasable from public, anon, authenticated;

comment on view public.logbook_import_releasable is
    'Logbook import: the waiting climbs whose problem the catalog has now, each beside that problem. Read by the release, and by the owner in the dashboard. No client access.';

-- ─────────────────────────────────────────────────────────────────────────────
-- logbook_import_release_waiting: the release. THE RELEASE above says what it does and what it
-- answers.
--
-- ONE PERSON AFTER THE OTHER, each inside a block of their own (a block with an exception
-- handler is a transaction within the transaction). Whatever goes wrong for one person undoes
-- what this run wrote for THAT person, and nothing else: their climbs wait as before, the run
-- goes on to the next person, and the next run tries them again. The run says so in the
-- database's log, with the error's SQLSTATE and nothing about the person or their climbs, and
-- counts it in its answer. (A statement that is cancelled, by a time limit for one, is no such
-- error: it ends the whole run, which has then written nothing, and the next run starts over.)
--
-- IT NEVER WAITS FOR A PERSON. It takes the person's lock (0024's, through the helper the
-- pickup uses), but it only TRIES. A person who is in the middle of a call of their own, of a
-- save or of a removal is left for the next run. A run keeps what it has locked until it ends,
-- so if it waited, everyone it has brought climbs in for so far would stand still for as long
-- as one person's save takes. With a person's lock in hand it waits for nothing but a climb of
-- that person's own that the person is writing at that very moment.
--
-- THE COUNT (the save says what it is and why) is made once for a run, at its end, when the
-- run has brought c_many climbs or more in, and outside every person's block. Within one
-- person it is also made before a further list, when the lists before it brought that many
-- in. It waits for nothing and fails nothing.
--
-- AT MOST c_people PEOPLE, PICKED AT RANDOM (THE RELEASE above says why, both). One statement
-- reads the view once: it counts everyone who has a climb to release and keeps c_people of
-- them, in an order that is random. They are then taken in the order of their ids.
--
-- A RUN WITH NOTHING TO RELEASE, which is nearly every run, reads the waiting climbs once and
-- writes nothing: no lock, no list, not even a transaction id. That is why the quiet flag is
-- set inside each person's block and not once at the top. (Set inside a block that fails, it
-- is undone with the block, and the next person's block sets it again.)
-- "Nothing to release" means that no waiting climb has its problem. A person whose only climb
-- with a problem is passed over at every run (THE RELEASE, WHAT COMES IN UNDER WHICH ID) is
-- another matter: each run that picks them takes their lock and a transaction id, makes
-- their list and puts it through the rules, and writes nothing to the logbook. (A person
-- whose release fails costs a run as much, and what was done for them is undone.)
--
-- THE LIST is made as the save makes its own, by logbook_import_new_list (logbook_import_bring_in
-- names the columns), and filled from the waiting row and the problem the view found for it.
-- Every climb in it has its problem. entry_uuid is the id the climb waited under. A waiting
-- climb does not keep its entry's number, so entry_id is a number of the list's own, in the
-- order of those ids: it says which of two climbs made at the very same moment counts as the
-- first, and nothing else.
--
-- Not SECURITY DEFINER, like the sweep: the scheduler runs it as the role that scheduled it,
-- which is the role that applies this file and owns the tables. That is also what lets the
-- mark through the pin.
create or replace function public.logbook_import_release_waiting()
    returns jsonb
    language plpgsql
    set search_path = ''
as $$
declare
    -- The most people one run takes. PROVISIONAL: manual step 7 says what fixes the number.
    c_people   constant int := 50;
    -- From this many new climbs on, the logbook table is counted again (THE COUNT, at the save).
    c_many     constant int := 100;
    v_persons  uuid[];
    v_person   uuid;
    v_parked   timestamptz;
    v_before   bigint;
    v_after    bigint;
    v_n        int;
    v_touched  int[];
    v_added    int;
    v_fresh    int;           -- of them, the ones the logbook table has not been counted with
    v_boards   int[];
    v_board    int;
    v_state    text;
    v_people   int := 0;      -- the people of whom a climb left the waiting table
    v_released bigint := 0;   -- those climbs
    v_came_in  bigint := 0;   -- of them, the ones that came in as a row
    v_busy     int := 0;      -- the people left for the next run because their lock was taken
    v_failed   int := 0;      -- the people for whom something went wrong
    v_put_off  int := 0;      -- the people who had a climb to release and were not taken in this run
begin
    -- It takes a lock and then decides on what it reads, like every function of the import:
    -- only at READ COMMITTED. (The helper that tries the person's lock makes this check too,
    -- but it is called inside a person's block, where an error is that person's failure and
    -- the run goes on. Here it is the run's, before anything is read.)
    if current_setting('transaction_isolation') not in ('read committed', 'read uncommitted') then
        raise exception 'the logbook import must run at READ COMMITTED isolation, not %',
            current_setting('transaction_isolation')
            using errcode = 'invalid_transaction_state';
    end if;

    -- Who has a climb to release, and of them the people of THIS run: at most c_people, picked
    -- at random, in the order of their ids. A look and no more: what is released is read
    -- again below, for each person, under that person's lock.
    select coalesce(array_agg(p.user_id order by p.user_id), '{}'),
           coalesce(max(p.everyone) - count(*), 0)
    into v_persons, v_put_off
    from (select d.user_id, count(*) over () as everyone
          from (select distinct r.user_id from public.logbook_import_releasable r) d
          order by random()
          limit c_people) p;

    foreach v_person in array v_persons loop
        begin
            -- The person's lock (0024's), tried and not waited for.
            if not public.logbook_import_try_lock_person(v_person) then
                v_busy := v_busy + 1;
                continue;
            end if;
            -- From here on 0012's trigger is quiet (rule 10).
            perform public.logbook_import_quiet_nudges();

            select count(*) into v_before from public.logbook_import_waiting w where w.user_id = v_person;
            v_added := 0;
            v_fresh := 0;
            v_boards := '{}';

            -- Save by save, oldest first: the climbs that one save parked are one list. The
            -- lists are told apart by the moment they were parked, and by nothing else (THE
            -- RELEASE above, SAVE BY SAVE).
            for v_parked in
                select distinct r.created_at
                from public.logbook_import_releasable r
                where r.user_id = v_person
                order by r.created_at
            loop
                -- THE COUNT, before a further list of a person whose lists so far brought
                -- many climbs in.
                if v_fresh >= c_many then
                    begin
                        analyze (skip_locked) public.ascents;
                    exception when others then
                        raise warning 'logbook import: the logbook table could not be counted again (SQLSTATE %). No rule depends on the count.', sqlstate;
                    end;
                    v_fresh := 0;
                end if;

                perform public.logbook_import_new_list();
                insert into pg_temp._logbook_import_climbs (
                    entry_id, kind, source_catalog_id, layout_id, angle, hold_key, name, voted_grade,
                    date, tries, stars, comment, day_start, foot_rule,
                    in_catalog, catalog_name, catalog_grade, board, entry_uuid)
                select row_number() over (order by r.id),
                       r.climb ->> 'kind',
                       r.catalog_id,
                       r.layout_id, r.angle, r.hold_key,
                       r.problem_name,
                       r.climb ->> 'voted_grade',
                       (r.climb ->> 'date')::timestamptz,
                       (r.climb ->> 'tries')::int,
                       (r.climb ->> 'stars')::int,
                       r.climb ->> 'comment',
                       r.day_start, r.foot_rule,
                       true,
                       r.catalog_name,
                       r.catalog_grade,
                       r.catalog_board,
                       r.id
                from public.logbook_import_releasable r
                where r.user_id = v_person
                  and r.created_at = v_parked;

                select b.added, b.boards into v_n, v_touched
                from public.logbook_import_bring_in(v_person) b;
                v_added := v_added + v_n;
                v_fresh := v_fresh + v_n;
                v_boards := v_boards || v_touched;
            end loop;

            select count(*) into v_after from public.logbook_import_waiting w where w.user_id = v_person;

            -- 10. One nudge for each board a climb was written on. And one to the person's own
            --     screen (0024's), when a climb of theirs left the waiting table: what that
            --     screen shows has changed, also where every climb was passed over.
            for v_board in select distinct b.board from unnest(v_boards) as b(board) order by b.board loop
                perform public.emit_ascent_activity(v_person, v_board);
            end loop;
            if v_after < v_before then
                perform public.logbook_import_nudge_person(v_person);
                v_people := v_people + 1;
                v_released := v_released + (v_before - v_after);
                v_came_in := v_came_in + v_added;
            end if;
        exception when others then
            get stacked diagnostics v_state = returned_sqlstate;
            v_failed := v_failed + 1;
            raise warning 'logbook import: the waiting climbs of one person could not be released (SQLSTATE %). They wait as before, and the next run tries again.', v_state;
        end;
    end loop;

    -- THE COUNT, once for the run and outside every person's block.
    if v_came_in >= c_many then
        begin
            analyze (skip_locked) public.ascents;
        exception when others then
            raise warning 'logbook import: the logbook table could not be counted again (SQLSTATE %). No rule depends on the count.', sqlstate;
        end;
    end if;

    return jsonb_build_object('people', v_people, 'released', v_released, 'added', v_came_in,
                              'busy', v_busy, 'failed', v_failed, 'put_off', v_put_off);
end;
$$;

-- For the scheduler, and for the owner by hand in the SQL Editor. No API role may execute it:
-- not anon, not a signed-in account and, inside a guard as for the sweep in 0024, not the
-- service role either (a hosted project grants that role EXECUTE on every new function, and
-- every privilege on every new view).
-- The same guard shuts the service role out of what stands behind the release and is nobody's
-- to call or to read but the owner's: the routine that applies the rules, the function that
-- makes its list, and the view of what can be released. PUBLIC, anon and authenticated lost
-- those where each is made, above.
revoke all on function public.logbook_import_release_waiting() from public, anon, authenticated;

do $$
begin
    if exists (select 1 from pg_roles where rolname = 'service_role') then
        revoke all on function public.logbook_import_release_waiting() from service_role;
        revoke all on function public.logbook_import_bring_in(uuid) from service_role;
        revoke all on function public.logbook_import_new_list() from service_role;
        revoke all on table public.logbook_import_releasable from service_role;
    end if;
end $$;

-- The schedule: the release, every 5 minutes, under a fixed name of its own. It is a second
-- job beside the sweep's (0024) on purpose: the import counts as switched off when the sweep
-- has not stamped its time for 15 minutes, and a fault in the release must never hold that
-- stamp back. Scheduling a name that is already there replaces that job, so running this file
-- twice leaves one job.
--
-- pg_cron is switched on in the dashboard and is not created here (as in 0024). Where it is
-- not switched on there is no `cron` schema and nothing is scheduled: the file still applies,
-- and climbs that wait go on waiting until an import of their person finds their problem in
-- the catalog (rule 3).
do $$
begin
    if to_regnamespace('cron') is null then
        raise notice 'logbook import: there is no cron schema, so the release of waiting climbs is not scheduled. Switch pg_cron on and run this file again.';
        return;
    end if;
    perform cron.schedule('logbook_import_release_waiting', '*/5 * * * *', 'select public.logbook_import_release_waiting()');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- remove_imported_climbs: the removal. THE REMOVAL above says what it does and what it
-- answers.
--
-- IN THIS ORDER: the caller's own id (no id, nothing to do); the person's lock (0024's, waited
-- for, as in every call a person makes); under the lock, the look for an open request; then
-- the three statements, and the nudges. No request can open, and no save and no release can
-- write, between that look and the end: each of them takes the same lock first.
--
-- THE CLIMBS are taken in two steps inside one statement. First the person's marked rows are
-- locked, as they are at that moment: a row the person is writing just then is waited for and
-- then read as they left it, and if their write took the mark off, the row is theirs and
-- stays. Then those same rows are written. That is how the answer can say how many of them
-- were still in the logbook, and how the nudges can go to the boards of those alone. A marked
-- row that was deleted already loses its mark and its comment like the rest, and nothing
-- changes for anyone who looks at the logbook.
--
-- ITS TIME LIMIT is the save's, and for the same reason: called through the API it would
-- otherwise be cut off after the few seconds a signed-in caller's statement gets, and it
-- writes as many rows as the person's imports brought in. logbook_import_save above says how
-- such a setting takes effect, and why the number is PROVISIONAL (manual step 7).
create or replace function public.remove_imported_climbs()
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
    set statement_timeout = '120s'
as $$
declare
    v_uid     uuid := auth.uid();
    v_removed int;
    v_waiting int;
    v_boards  int[];
    v_board   int;
begin
    -- No user id: nothing is read and nothing is locked. (anon never gets here: it is refused
    -- at the grant. This is the second layer.)
    if v_uid is null then
        return jsonb_build_object('result', 'not_signed_in');
    end if;

    perform public.logbook_import_lock_person(v_uid);

    -- Not while a request of the person's waits or runs: its save may be on its way.
    if exists (
        select 1 from public.logbook_import_jobs j
        where j.user_id = v_uid and j.status in ('queued', 'running')
    ) then
        return jsonb_build_object('result', 'open_request');
    end if;

    -- From here on 0012's trigger is quiet for this transaction.
    perform public.logbook_import_quiet_nudges();

    -- Every climb of the person's that carries the mark: deleted, the mark off, the comment
    -- gone. `marked` holds the rows as they were; `written` is what was done to them.
    with marked as (
        select a.id, a.deleted
        from public.ascents a
        where a.user_id = v_uid and a.imported
        for update
    ), written as (
        update public.ascents a
        set deleted = true, imported = false, comment = ''
        from marked m
        where a.id = m.id and a.user_id = v_uid and a.imported
        returning a.board_layout_id, m.deleted as was_deleted
    )
    select count(*) filter (where not w.was_deleted),
           coalesce(array_agg(distinct w.board_layout_id) filter (where not w.was_deleted), '{}')
    into v_removed, v_boards
    from written w;

    -- Every climb of the person's that waits.
    delete from public.logbook_import_waiting w where w.user_id = v_uid;
    get diagnostics v_waiting = row_count;

    -- The person's imports are stamped as removed: the requests that succeeded and have no
    -- stamp yet. (A change to this column alone fires neither trigger on the request rows.)
    update public.logbook_import_jobs j
    set removed_at = now()
    where j.user_id = v_uid and j.status = 'succeeded' and j.removed_at is null;

    -- One nudge for each board a climb left the logbook on.
    for v_board in select distinct b.board from unnest(v_boards) as b(board) order by b.board loop
        perform public.emit_ascent_activity(v_uid, v_board);
    end loop;

    return jsonb_build_object('result', 'ok', 'removed', v_removed, 'waiting_removed', v_waiting);
end;
$$;

-- For a signed-in person, about their own logbook. A signed-out caller is refused at the
-- grant.
revoke all on function public.remove_imported_climbs() from public, anon, authenticated;
grant execute on function public.remove_imported_climbs() to authenticated;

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
--   6. Check with the PUBLIC key, before the import service is pointed at this project and
--      before any app that calls the removal ships (as 0024's step 4 does for the other
--      functions).
--      Signed out: a call of logbook_import_save, of remove_imported_climbs and of
--      logbook_import_release_waiting is refused, each of them.
--      Signed in as any account but the import service's: logbook_import_save raises "not the
--      import service", and logbook_import_release_waiting is refused. remove_imported_climbs
--      answers {"result": "ok", "removed": 0, "waiting_removed": 0} for an account that has
--      imported nothing, and changes nothing.
--   7. The time limit of the save and of the removal, 120 seconds, is PROVISIONAL, and it
--      takes effect only where the API applies a function's own settings to a call (see the
--      save). Confirm both by timing a large save through the API, as the import service's
--      account, and then the removal of those climbs, as their person, before this file is
--      merged and again on each project before the import is switched on there: each call
--      must outlast the few seconds a signed-in caller's statement gets, and end well inside
--      the limit. Write the number that is chosen then into `set statement_timeout` of both
--      functions.
--      The most people one run of the release takes, 50, is PROVISIONAL too (c_people in the
--      function; THE RELEASE says what the number is for). A call of a person's own waits
--      behind a run that has handled them, until the run ends, and has only those few
--      seconds. So time a run that releases 50 people who each have a large list waiting, in
--      the SQL Editor, on each project before the import is switched on there: it must end
--      well inside those few seconds. Write the number that is chosen then into c_people.
--      (The run's time includes THE COUNT of the logbook table at its end, which reads a
--      sample of the whole table: time it on a table of the project's real size.)
--   8. Check the schedule of the release, in the SQL Editor:
--          select jobname, schedule, command from cron.job
--           where jobname = 'logbook_import_release_waiting';
--      One row, `*/5 * * * *`. No row means pg_cron was off when the file ran: switch it on
--      and run the file again. Then run the release once by hand:
--          select public.logbook_import_release_waiting();
--      It answers six zeros as long as nothing waits.
--   9. Check that the service role may not run the release, nor the routine behind it, nor
--      the function that makes its list, and may not read the view of what can be released.
--      Each of the four answers false:
--          select has_function_privilege('service_role',
--                                        'public.logbook_import_release_waiting()', 'execute'),
--                 has_function_privilege('service_role',
--                                        'public.logbook_import_bring_in(uuid)', 'execute'),
--                 has_function_privilege('service_role',
--                                        'public.logbook_import_new_list()', 'execute'),
--                 has_table_privilege('service_role',
--                                     'public.logbook_import_releasable', 'select');
--
-- Once the import is in use, two things for the owner to look at in the dashboard:
--     select * from public.logbook_import_most_waited;   -- which problems the catalog lacks
--     select * from public.logbook_import_releasable;    -- climbs whose problem is there now
-- The second is empty but for the minutes between a problem's arrival and the next run (the
-- next few runs, when more than 50 people have a climb to release: `put_off` in the answer of
-- a run by hand says how many a run left). A row that stays is a climb the release keeps
-- passing over (its id is held by another account: THE IDS) or the climb of a person whose
-- release fails. For each failure the database's log has a line that begins "logbook import:
-- the waiting climbs of one person could not be released", with the error's SQLSTATE.
--
-- BACK-OUT. If a logbook write misbehaves after this file is applied, run the two statements
-- between the rules below in the SQL Editor, without the "-- " that starts each line. The
-- first takes the pin away. The second puts the function behind 0012's trigger back as 0012
-- made it.
-- What that gives up: a signed-in person can again set the mark on their own climbs through
-- the API, as between the two files, and the quiet flag quiets nothing. So keep the import
-- switched off meanwhile (0024: update public.logbook_import_config set enabled = false where id;),
-- and apply this file again to put both back.
-- The fingerprint, its index and the two views take no part in a logbook write, and stay. So
-- do the id secret, the save, which runs when the import service calls it, and the removal,
-- which runs when a person does. If it is a write to the CATALOG that misbehaves, drop the
-- index instead, and apply this file again to build it anew:
--     drop index if exists public.catalog_problems_hold_key_idx;
-- If it is the RELEASE that misbehaves, the one part of this file that writes to logbooks with
-- nobody calling it, take its job off the schedule:
--     select cron.unschedule('logbook_import_release_waiting');
-- Climbs that wait then go on waiting, and nothing else changes: a waiting climb still comes
-- in with the next import of its person that finds its problem in the catalog (rule 3).
-- Applying this file again schedules the release again.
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
