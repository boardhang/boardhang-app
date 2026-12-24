// "A new version is ready": shown once a new release has downloaded. Nothing reloads
// until the person taps Update or refreshes (see appUpdate.ts for why).

import { useState } from 'react'
import { X } from 'lucide-react'
import { Card, CardContent } from '@/components/ui/card'
import { Button } from '@/components/ui/button'
import { useBle } from '../ble/useBle'
import { applyUpdate, dismissUpdate, useUpdateReady } from './appUpdate'

export function UpdateBanner() {
  const ready = useUpdateReady()
  const { state } = useBle()
  const [updating, setUpdating] = useState(false)

  if (!ready) return null

  const update = () => {
    setUpdating(true)
    applyUpdate(() => setUpdating(false))
  }

  return (
    <Card role="region" aria-label="New version" className="shrink-0 border-primary/30">
      <CardContent className="flex items-center gap-3 text-sm">
        <div className="min-w-0 flex-1">
          <p className="font-medium">A new version is ready</p>
          {state === 'connected' && (
            <p className="text-xs text-muted-foreground">
              You’ll need to connect to your board again.
            </p>
          )}
        </div>
        <Button size="sm" onClick={update} disabled={updating} className="shrink-0">
          {updating ? 'Updating…' : 'Update'}
        </Button>
        <Button
          variant="ghost"
          size="icon-sm"
          aria-label="Dismiss new version banner"
          onClick={dismissUpdate}
          className="-mr-1 shrink-0"
        >
          <X />
        </Button>
      </CardContent>
    </Card>
  )
}
