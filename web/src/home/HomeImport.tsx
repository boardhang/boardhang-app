// The import by login on Home. One place, below "Join a session", that holds in turn:
//
// • the banner, for the people the import is open to who have not used it. Its button opens
//   the form right here;
// • the status of the open request, as on the import screen;
// • the logbook's card for an ending the person has not seen, which leads to the import screen.
//
// The banner's X hides only the banner, for good on this device (the import stays reachable
// from the Logbook and Settings). It has its own dismissal key: the logbook's banner is older
// than the import by login, so having closed that one says nothing about this.

import { useEffect, useRef, useState } from 'react'
import { X } from 'lucide-react'
import { HEADLINE, notesFor, stageLine } from '../logbook/loginImport/copy'
import { ImportNoticeCard } from '../logbook/loginImport/ImportNoticeCard'
import { ImportStatusRow } from '../logbook/loginImport/ImportStatusRow'
import { LoginImportSheet } from '../logbook/loginImport/LoginImportSheet'
import {
  clearLoginImportRefusal,
  hasImported,
  openLoginImportSheet,
  type LoginImportState,
} from '../logbook/loginImport/loginImportStore'
import { useLoginImport } from '../logbook/loginImport/useLoginImport'
import { Button } from '@/components/ui/button'
import { Card, CardContent } from '@/components/ui/card'
import { safeGetItem, safeSetItem } from '@/lib/pwa'

const DISMISSED_KEY = 'home.loginImportBannerDismissed'

export function HomeImport() {
  const state = useLoginImport()
  // Another account starts over: no form, and nothing typed, is carried across.
  return <HomeImportFor key={state.userId} state={state} />
}

function HomeImportFor({ state }: { state: LoginImportState }) {
  const { configured, overview, send } = state
  const [dismissed, setDismissed] = useState(() => safeGetItem(DISMISSED_KEY) === '1')
  const [formOpen, setFormOpen] = useState(false)
  const buttonRef = useRef<HTMLButtonElement>(null)
  const statusRef = useRef<HTMLParagraphElement>(null)

  // A refusal was read on this visit; the next one starts without it.
  useEffect(() => clearLoginImportRefusal, [])

  const openJob = overview?.open_job ?? null
  // Only right after a refused send: a pause or a limit is no news on every later visit.
  const notes = send.phase === 'refused' ? notesFor(state, null) : []
  const showBanner =
    !dismissed &&
    configured &&
    overview !== null &&
    overview.available &&
    !openJob &&
    !overview.unseen &&
    !overview.paused_until &&
    !overview.too_many_until &&
    !hasImported(overview)

  const dismiss = () => {
    safeSetItem(DISMISSED_KEY, '1')
    setDismissed(true)
  }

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

      {showBanner && (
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
                Sign in once and your logbook comes across, usually in a few minutes.
              </p>
              <Button
                ref={buttonRef}
                size="sm"
                className="shrink-0"
                onClick={() => {
                  openLoginImportSheet()
                  setFormOpen(true)
                }}
              >
                Import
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
