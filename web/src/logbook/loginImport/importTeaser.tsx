// The import by login for people who are signed out: whether to mention it at all, and the way
// from "Sign in to import" to the form.
//
// The form needs an account, so the tap is remembered while someone signs in (and, new here,
// fills in a profile). Home and the first-run page open the form when that is done
// (HomeImport). Closing the sign-in, or leaving the page, forgets the tap, so that a later,
// unrelated sign-in never opens a form nobody asked for.

import { useEffect, useState } from 'react'
import { ChevronRight, Import } from 'lucide-react'
import { useAuth } from '../../auth/AuthProvider'
import { SignInDialog } from '../../auth/SignInDialog'
import { supabase } from '../../supabase/client'
import { Button } from '@/components/ui/button'
import { safeGetItem, safeSetItem } from '@/lib/pwa'
import { SIGN_IN_INTRO, SIGN_IN_TITLE } from './copy'
import { useLoginImport } from './useLoginImport'

const OPEN_KEY = 'loginImport.openToAll'

/** Whether the import is open to every account. For use while signed out: signed in, the
 *  overview says it. Starts from the last answer on this device, so that the page does not
 *  change under someone who has been here before. */
export function useImportOpen(): boolean {
  const { configured } = useLoginImport()
  const [open, setOpen] = useState(() => safeGetItem(OPEN_KEY) === '1')
  useEffect(() => {
    if (!supabase || !configured) return
    let gone = false
    void Promise.resolve(supabase.rpc('logbook_import_is_open')).then(
      ({ data, error }) => {
        // Not a yes or a no (a database without the function, too): keep the last answer.
        if (error || typeof data !== 'boolean') return
        safeSetItem(OPEN_KEY, data ? '1' : '0')
        if (!gone) setOpen(data)
      },
      () => {},
    )
    return () => {
      gone = true
    }
  }, [configured])
  return configured && open
}

let formWanted = false
export const importFormWanted = (): boolean => formWanted
export function forgetImportForm(): void {
  formWanted = false
}

/** "Sign in to import": `start` opens the sign-in; render `dialog` once. */
export function useSignInToImport() {
  const { status } = useAuth()
  const [open, setOpen] = useState(false)
  return {
    start: () => {
      formWanted = true
      setOpen(true)
    },
    dialog: (
      <SignInDialog
        open={open}
        onOpenChange={(next) => {
          setOpen(next)
          if (!next && status === 'signedOut') forgetImportForm()
        }}
        title={SIGN_IN_TITLE}
        intro={SIGN_IN_INTRO}
      />
    ),
  }
}

/** The first-run page's row, in the look of "Join a session". */
export function ImportTeaserRow() {
  const importOpen = useImportOpen()
  const { start, dialog } = useSignInToImport()
  if (!importOpen) return null
  return (
    <>
      <Button
        variant="outline"
        onClick={start}
        className="h-auto min-h-14 w-full justify-start gap-3 rounded-xl px-3 py-2.5 text-left font-normal"
      >
        <span className="flex size-9 shrink-0 items-center justify-center rounded-lg bg-muted">
          <Import className="size-5" />
        </span>
        <span className="min-w-0 flex-1">
          <span className="block text-sm font-medium">Import your MoonBoard logbook</span>
          <span className="block truncate text-xs text-muted-foreground">
            Sign in, then bring your climbs across
          </span>
        </span>
        <ChevronRight className="size-4 text-muted-foreground" />
      </Button>
      {dialog}
    </>
  )
}
