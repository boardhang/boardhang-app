// The import by login on Home. One place, below "Join a session", that holds in turn:
//
// • the banner, for the people the import is open to who have not used it. Its button opens
//   the form right here, unless the day's imports are all taken: then it says so;
// • the status of the open request, as on the import screen;
// • the logbook's card for an ending the person has not seen, which leads to the import screen.
//
// Someone who signed in through "Sign in to import" gets the form without another tap. The
// first-run page shows this place too, as they may have no board yet.

import { useEffect, useRef, useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { X } from 'lucide-react'
import { useAuth } from '../auth/AuthProvider'
import { FULL_NOTE, HEADLINE, notesFor, stageLine } from '../logbook/loginImport/copy'
import { ImportNoticeCard } from '../logbook/loginImport/ImportNoticeCard'
import { ImportStatusRow } from '../logbook/loginImport/ImportStatusRow'
import { forgetImportForm, importFormWanted } from '../logbook/loginImport/importTeaser'
import { LoginImportSheet } from '../logbook/loginImport/LoginImportSheet'
import {
  canSendLogin,
  clearLoginImportRefusal,
  openLoginImportSheet,
} from '../logbook/loginImport/loginImportStore'
import { Button } from '@/components/ui/button'
import { Card, CardContent } from '@/components/ui/card'
import type { HomeImportView } from './useHomeImport'

export function HomeImport({ view }: { view: HomeImportView }) {
  // Leaving the page forgets a "Sign in to import" that has not led to the form yet.
  useEffect(() => forgetImportForm, [])
  // Another account starts over: no form, and nothing typed, is carried across.
  return <HomeImportFor key={view.state.userId} view={view} />
}

function HomeImportFor({ view }: { view: HomeImportView }) {
  const { state, card, dismiss } = view
  const { overview, send } = state
  const [formOpen, setFormOpen] = useState(false)
  const buttonRef = useRef<HTMLButtonElement>(null)
  const statusRef = useRef<HTMLParagraphElement>(null)

  // A refusal was read on this visit; the next one starts without it.
  useEffect(() => clearLoginImportRefusal, [])

  // Signed in, with a profile, by way of "Sign in to import". When nothing can be sent and
  // nothing here says why, the import screen does.
  const { status } = useAuth()
  const navigate = useNavigate()
  useEffect(() => {
    if (status !== 'signedInWithProfile' || !overview || !importFormWanted()) return
    forgetImportForm()
    if (canSendLogin(state)) {
      openLoginImportSheet()
      setFormOpen(true)
    } else if (!card) {
      void navigate({ to: '/logbook/import' })
    }
  }, [status, overview, state, card, navigate])

  const openJob = overview?.open_job ?? null
  // Only right after a refused send: a pause or a limit is no news on every later visit.
  const notes = send.phase === 'refused' ? notesFor(state, null) : []

  return (
    <>
      {/* Always here, so that a change of its text is read out. Out of the flow, so that it
          adds no gap to Home. */}
      <p role="status" className="sr-only">
        {openJob
          ? `${HEADLINE}. ${stageLine(openJob)}.`
          : notes.map((n) => `${n.title}. ${n.body}`).join(' ')}
      </p>

      {notes.map((note) => (
        <div key={note.title} className="border-l-2 border-destructive pl-3">
          <p className="text-sm font-semibold">{note.title}</p>
          <p className="text-sm text-muted-foreground">{note.body}</p>
        </div>
      ))}

      {openJob && (
        <section aria-label="MoonBoard import" className="rounded-xl border">
          <ImportStatusRow ref={statusRef} job={openJob} />
        </section>
      )}

      <ImportNoticeCard className="shrink-0" />

      {card === 'banner' && (
        <Card role="region" aria-label="Import from MoonBoard" className="shrink-0 border-primary/30">
          <CardContent className="flex flex-col gap-2 text-sm">
            <div className="flex items-start gap-3">
              <p className="min-w-0 flex-1 font-medium">Climbed on the MoonBoard app before?</p>
              <Button
                variant="ghost"
                size="icon-sm"
                aria-label="Dismiss import banner"
                onClick={dismiss}
                className="-mt-1 -mr-1 shrink-0"
              >
                <X />
              </Button>
            </div>
            <div className="flex items-center gap-3">
              <p className="min-w-0 flex-1 text-xs text-muted-foreground">
                {overview?.full
                  ? FULL_NOTE
                  : 'Sign in once and your logbook comes across, usually in a few minutes.'}
              </p>
              <Button
                ref={buttonRef}
                size="sm"
                className="shrink-0"
                disabled={overview?.full}
                variant={overview?.full ? 'secondary' : 'default'}
                onClick={() => {
                  openLoginImportSheet()
                  setFormOpen(true)
                }}
              >
                {overview?.full ? 'Full today' : 'Import'}
              </Button>
            </div>
          </CardContent>
        </Card>
      )}

      {/* Outside the banner: the status takes the banner's place while the form is closing. */}
      <LoginImportSheet
        open={formOpen}
        onOpenChange={setFormOpen}
        returnFocus={() => statusRef.current ?? buttonRef.current}
      />
    </>
  )
}
