// The import screen for someone the import by login concerns: the row that opens the form (or
// the status of the request that is open), the way without a login, and what earlier imports
// left. Notes above the list say how the last try ended and what stops the next one.
//
// An ending is told once. The list marks it seen as soon as someone can see it here. The
// screen holds on to it for the rest of the visit (useHeldEnding.ts), because the overview then
// no longer carries it.

import { useEffect, useRef, useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { FORM_TITLE, FULL_NOTE, HEADLINE, PRIVACY_URL, RESULT_TITLE, notesFor, stageLine } from './copy'
import { ImportedClimbsSection } from './ImportedClimbsSection'
import { ImportResultSheet } from './ImportResultSheet'
import { ImportRow, ImportRows } from './ImportRow'
import { ImportStatusRow } from './ImportStatusRow'
import {
  canSendLogin,
  hasImportedClimbs,
  markLoginImportSeen,
  openLoginImportSheet,
  type ImportOverview,
  type LoginImportState,
} from './loginImportStore'
import { LoginImportSheet } from './LoginImportSheet'
import type { HeldEnding } from './useHeldEnding'

export function LoginImportList({
  state,
  overview,
  held,
}: {
  state: LoginImportState
  overview: ImportOverview
  held: HeldEnding
}) {
  const navigate = useNavigate()
  const [formOpen, setFormOpen] = useState(false)
  const { ended, resultClosed, closeResult } = held
  const { open_job } = overview

  // Not while the app is in the background: the page may be dropped before anyone looks,
  // and the ending would never have been told.
  const unseenId = overview.unseen?.id
  useEffect(() => {
    if (!unseenId) return
    const mark = () => {
      if (document.visibilityState === 'visible') void markLoginImportSeen(unseenId)
    }
    mark()
    document.addEventListener('visibilitychange', mark)
    return () => document.removeEventListener('visibilitychange', mark)
  }, [unseenId])

  const rowRef = useRef<HTMLButtonElement>(null)
  const statusRef = useRef<HTMLParagraphElement>(null)
  const returnFocus = () => statusRef.current ?? rowRef.current

  const canSend = canSendLogin(state)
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
                ? overview.available && overview.full
                  ? FULL_NOTE
                  : 'Not available right now'
                : again
                  ? 'Brings in only what you’ve logged since'
                  : 'Signs in once. Usually takes a few minutes'
            }
            disabled={!canSend}
            onClick={() => {
              openLoginImportSheet()
              setFormOpen(true)
            }}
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
        onClose={closeResult}
        counts={ended?.counts ?? null}
        returnFocus={returnFocus}
      />
    </>
  )
}
