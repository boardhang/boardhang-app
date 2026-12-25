// "New version ready": a strip across the top of the header, shown once there is a newer
// release. Nothing reloads until the person taps it or refreshes (see appUpdate.ts for why).
// It has no close button, so it stays until they update.

import { useState } from 'react'
import { RefreshCw } from 'lucide-react'
import { useBle } from '../ble/useBle'
import { applyUpdate, useUpdateReady } from './appUpdate'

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
    // The negative margins cancel the header's padding, so the strip reaches its edges.
    <button
      type="button"
      onClick={update}
      disabled={updating}
      className="-mx-4 -mt-4 mb-1 flex min-h-11 items-center gap-2.5 bg-primary px-4 py-1.5 text-left text-sm text-primary-foreground outline-none focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:ring-inset"
    >
      <RefreshCw className="size-4 shrink-0" aria-hidden />
      <span className="min-w-0 flex-1">
        <span className="block font-medium">New version ready</span>
        {state === 'connected' && (
          <span className="block text-xs">You’ll need to connect to your board again.</span>
        )}
      </span>
      <span className="shrink-0 font-semibold">{updating ? 'Updating…' : 'Update'}</span>
    </button>
  )
}
