// Points someone at the import by login from Home. Only for the people it is open to who have
// not used it: gone once an import has succeeded, while a request is open or sending is on
// hold, and for good on this device after the X (the import stays reachable from the Logbook
// and Settings). Its own dismissal key: the logbook's banner is older than the import by
// login, so having closed that one says nothing about this.

import { useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { X } from 'lucide-react'
import { hasImported } from '../logbook/loginImport/loginImportStore'
import { useLoginImport } from '../logbook/loginImport/useLoginImport'
import { Button } from '@/components/ui/button'
import { Card, CardContent } from '@/components/ui/card'
import { safeGetItem, safeSetItem } from '@/lib/pwa'

const DISMISSED_KEY = 'home.loginImportBannerDismissed'

export function ImportBanner() {
  const navigate = useNavigate()
  const { configured, overview } = useLoginImport()
  const [dismissed, setDismissed] = useState(() => safeGetItem(DISMISSED_KEY) === '1')
  const canImport =
    configured &&
    overview !== null &&
    overview.available &&
    !overview.open_job &&
    !overview.paused_until &&
    !overview.too_many_until
  if (dismissed || !canImport || hasImported(overview)) return null

  const dismiss = () => {
    safeSetItem(DISMISSED_KEY, '1')
    setDismissed(true)
  }

  return (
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
          <Button size="sm" className="shrink-0" onClick={() => void navigate({ to: '/logbook/import' })}>
            Import
          </Button>
        </div>
      </CardContent>
    </Card>
  )
}
