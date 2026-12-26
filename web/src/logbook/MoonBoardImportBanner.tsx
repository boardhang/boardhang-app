// A dismissable nudge at the top of the logbook pointing returning MoonBoard-app users to
// the import screen (/logbook/import): the import by login where it is open to them, else the
// data request. Once dismissed it stays gone (localStorage), and
// the same destination is always reachable from Settings — so dismissing loses nothing.
// Someone who has imported their climbs already doesn't get it.

import { useState } from 'react'
import { Link } from '@tanstack/react-router'
import { X } from 'lucide-react'
import { Card, CardContent } from '@/components/ui/card'
import { Button, buttonVariants } from '@/components/ui/button'
import { hasImported } from './loginImport/loginImportStore'
import { useLoginImport } from './loginImport/useLoginImport'
import { safeGetItem, safeSetItem } from '@/lib/pwa'

const DISMISSED_KEY = 'moonboard.importBannerDismissed'

export function MoonBoardImportBanner() {
  const [dismissed, setDismissed] = useState(() => safeGetItem(DISMISSED_KEY) === '1')
  const { overview, configured } = useLoginImport()
  if (dismissed || (overview && hasImported(overview))) return null

  const dismiss = () => {
    safeSetItem(DISMISSED_KEY, '1')
    setDismissed(true)
  }

  return (
    <Card role="region" aria-label="Import from MoonBoard" className="mb-4 shrink-0 border-primary/30">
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
            {overview?.available && configured
              ? 'Sign in once and your logbook comes across, usually in a few minutes.'
              : 'Bring your existing logbook across with a quick data request.'}
          </p>
          <Link
            to="/logbook/import"
            className={buttonVariants({ size: 'sm', className: 'shrink-0' })}
          >
            Import
          </Link>
        </div>
      </CardContent>
    </Card>
  )
}
