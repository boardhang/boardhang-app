// The form for a MoonBoard login. The login lives in this component's two fields and nowhere
// else: both are emptied the moment it is handed to be locked, and whenever the sheet closes.

import { useEffect, useRef, useState, type FormEvent } from 'react'
import { Check } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { Drawer, DrawerContent, DrawerHeader, DrawerTitle } from '@/components/ui/drawer'
import { Input } from '@/components/ui/input'
import { useHistoryBackClose } from '../../beta/useHistoryBackClose'
import { FORM_TITLE, POINTS, PROMISE } from './copy'
import {
  closeLoginImportSheet,
  getLoginImportState,
  requestLoginImport,
  retryLoginImport,
} from './loginImportStore'
import { SEAL_PASSWORD_MAX, SEAL_USERNAME_MAX } from './seal'
import { useLoginImport } from './useLoginImport'

/** MoonBoard's own sign-in form takes no shorter password, so a shorter one is a slip. */
const PASSWORD_MIN = 5

export function LoginImportSheet({
  open,
  onOpenChange,
  returnFocus,
}: {
  open: boolean
  onOpenChange: (open: boolean) => void
  /** What to focus once closed: the row, or the status that took its place. */
  returnFocus: () => HTMLElement | null
}) {
  const { send } = useLoginImport()
  const [username, setUsername] = useState('')
  const [password, setPassword] = useState('')
  const [details, setDetails] = useState(false)

  const sending = send.phase === 'sending'
  const tooShort = password !== '' && password.length < PASSWORD_MIN
  const ready = username.trim() !== '' && password !== '' && !tooShort && !sending

  function clear() {
    setUsername('')
    setPassword('')
  }

  function close() {
    clear()
    closeLoginImportSheet()
    onOpenChange(false)
  }

  useHistoryBackClose(open, close, 'loginImportForm')

  // The retry can go away without a tap: the next read of the overview may show that the
  // request arrived after all. The form is done then too.
  const phaseBefore = useRef(send.phase)
  useEffect(() => {
    const arrived = phaseBefore.current === 'retry' && send.phase === 'idle'
    phaseBefore.current = send.phase
    if (arrived && open) close()
  })

  /** Accepted or refused, the list says the rest. Without an answer the retry is here. */
  async function settle(sent: Promise<void>) {
    await sent
    if (getLoginImportState().send.phase !== 'retry') close()
  }

  function submit(e: FormEvent) {
    e.preventDefault()
    if (!ready) return
    const sent = requestLoginImport(username.trim(), password)
    clear()
    void settle(sent)
  }

  return (
    <Drawer open={open} onOpenChange={(next) => !next && close()} showSwipeHandle>
      <DrawerContent finalFocus={() => returnFocus() ?? true}>
        <DrawerHeader>
          <DrawerTitle>{FORM_TITLE}</DrawerTitle>
        </DrawerHeader>
        <div className="overflow-y-auto px-4 pt-3 pb-6">
          <p className="mb-6 text-sm text-muted-foreground">{PROMISE}</p>
          <form className="space-y-5" onSubmit={submit}>
            <div className="flex flex-col gap-2.5">
              <label htmlFor="login-import-username" className="text-sm font-medium">
                MoonBoard username or email
              </label>
              <Input
                id="login-import-username"
                autoComplete="off"
                autoCapitalize="none"
                autoCorrect="off"
                spellCheck={false}
                maxLength={SEAL_USERNAME_MAX}
                readOnly={sending}
                value={username}
                onChange={(e) => setUsername(e.target.value)}
              />
            </div>
            <div className="flex flex-col gap-2.5">
              <label htmlFor="login-import-password" className="text-sm font-medium">
                MoonBoard password
              </label>
              <Input
                id="login-import-password"
                type="password"
                autoComplete="off"
                maxLength={SEAL_PASSWORD_MAX}
                readOnly={sending}
                aria-describedby={tooShort ? 'login-import-password-hint' : undefined}
                value={password}
                onChange={(e) => setPassword(e.target.value)}
              />
              {tooShort && (
                <p id="login-import-password-hint" className="text-xs text-muted-foreground">
                  MoonBoard passwords have at least {PASSWORD_MIN} characters.
                </p>
              )}
            </div>
            {send.phase === 'retry' && (
              <div role="alert" className="flex items-center justify-between gap-3">
                <p className="text-sm text-destructive">Couldn’t send. Try again.</p>
                <Button type="button" variant="outline" onClick={() => void settle(retryLoginImport())}>
                  Retry
                </Button>
              </div>
            )}
            <Button type="submit" className="w-full" disabled={!ready}>
              {sending ? 'Sending…' : 'Import'}
            </Button>
          </form>
          <ul className="mt-6 space-y-2">
            {POINTS.map((point) => (
              <li key={point.lead} className="flex gap-2 text-xs">
                <Check aria-hidden className="mt-0.5 size-3.5 shrink-0 text-muted-foreground" />
                <span>
                  <span className="font-medium">{point.lead}</span>
                  {details && <span className="text-muted-foreground"> {point.text}</span>}
                </span>
              </li>
            ))}
          </ul>
          <p className="mt-4 text-xs text-muted-foreground">
            <button
              type="button"
              aria-expanded={details}
              onClick={() => setDetails((d) => !d)}
              className="font-medium text-foreground underline underline-offset-4"
            >
              {details ? 'Show less' : 'Read the details'}
            </button>
            {' · '}By pressing Import you agree to this.
          </p>
        </div>
      </DrawerContent>
    </Drawer>
  )
}
