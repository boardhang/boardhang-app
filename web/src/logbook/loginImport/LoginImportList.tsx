// The import screen for someone the import by login concerns: the row that opens the form (or
// the status of the request that is open), the way without a login, and what earlier imports
// left. Notes above the list say how the last try ended and what stops the next one.
//
// An ending is told once. The list marks it seen as soon as it shows it and holds on to it
// for the rest of the visit, because the overview then no longer carries it.

import { useEffect, useRef, useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { FORM_TITLE, HEADLINE, PRIVACY_URL, RESULT_TITLE, notesFor, stageLine } from './copy'
import { ImportedClimbsSection } from './ImportedClimbsSection'
import { ImportResultSheet } from './ImportResultSheet'
import { ImportRow, ImportRows } from './ImportRow'
import { ImportStatusRow } from './ImportStatusRow'
import {
  clearLoginImportRefusal,
  hasImportedClimbs,
  markLoginImportSeen,
  type ImportJob,
  type ImportOverview,
  type LoginImportState,
} from './loginImportStore'
import { LoginImportSheet } from './LoginImportSheet'

export function LoginImportList({
  state,
  overview,
}: {
  state: LoginImportState
  overview: ImportOverview
}) {
  const navigate = useNavigate()
  const [formOpen, setFormOpen] = useState(false)
  const [ended, setEnded] = useState<ImportJob | null>(overview.unseen)
  const [resultClosed, setResultClosed] = useState(false)
  const { open_job, unseen } = overview

  // Take over an ending that arrives while the screen is open.
  if (unseen && unseen.id !== ended?.id) {
    setEnded(unseen)
    setResultClosed(false)
  } else if (open_job && ended && !unseen) {
    setEnded(null) // a new request: the last one's ending is over
  }

  const unseenId = unseen?.id
  useEffect(() => {
    if (unseenId) void markLoginImportSeen(unseenId)
  }, [unseenId])

  // A refusal was read on this visit; the next one starts without it.
  useEffect(() => clearLoginImportRefusal, [])

  const rowRef = useRef<HTMLButtonElement>(null)
  const statusRef = useRef<HTMLParagraphElement>(null)
  const returnFocus = () => statusRef.current ?? rowRef.current

  const canSend =
    overview.available &&
    state.configured &&
    !overview.paused_until &&
    !overview.too_many_until
  const again = hasImportedClimbs(overview)
  const notes = notesFor(state, ended)
  const succeeded = ended?.status === 'succeeded'
  const announcement = open_job
    ? `${HEADLINE}. ${stageLine(open_job)}.`
    : succeeded
      ? `${RESULT_TITLE}.`
      : notes.map((n) => `${n.title}. ${n.body}`).join(' ')

  return (
    <>
      {/* Always here, so that a change of its text is read out. */}
      <p role="status" className="sr-only">
        {announcement}
      </p>

      {notes.map((note) => (
        <div key={note.title} className="mb-4 border-l-2 border-destructive pl-3">
          <p className="text-sm font-semibold">{note.title}</p>
          <p className="text-sm text-muted-foreground">{note.body}</p>
        </div>
      ))}

      <ImportRows>
        {open_job ? (
          <ImportStatusRow ref={statusRef} job={open_job} />
        ) : (
          <ImportRow
            ref={rowRef}
            title={again ? 'Import again with your MoonBoard login' : FORM_TITLE}
            sub={
              !canSend
                ? 'Not available right now'
                : again
                  ? 'Brings in only what you’ve logged since'
                  : 'Signs in once. Usually takes a few minutes'
            }
            disabled={!canSend}
            onClick={() => setFormOpen(true)}
          />
        )}
        <ImportRow
          title="Request your data from Moon"
          sub="No login needed, also for Google or Apple sign-ins. Moon has a month to reply"
          onClick={() => void navigate({ to: '/logbook/import', search: { view: 'moon' } })}
        />
      </ImportRows>

      <ImportedClimbsSection overview={overview} />

      <p className="mt-6 px-1 text-xs">
        <a
          href={PRIVACY_URL}
          target="_blank"
          rel="noreferrer"
          className="font-medium underline underline-offset-4"
        >
          Privacy policy
        </a>
      </p>

      <LoginImportSheet open={formOpen} onOpenChange={setFormOpen} returnFocus={returnFocus} />
      <ImportResultSheet
        open={succeeded && !resultClosed}
        onClose={() => setResultClosed(true)}
        counts={ended?.counts ?? null}
        returnFocus={returnFocus}
      />
    </>
  )
}
