import { useState } from 'react'
import { toast } from 'sonner'
import { Button } from '@/components/ui/button'
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog'
import { REMOVE_BUSY, removeQuestion, removedMessage } from './copy'
import { removeImportedClimbs, type ImportOverview } from './loginImportStore'

/** The confirmation behind every "Remove imported climbs" row. */
export function RemoveImportedDialog({
  open,
  onOpenChange,
  overview,
}: {
  open: boolean
  onOpenChange: (open: boolean) => void
  overview: ImportOverview
}) {
  const [removing, setRemoving] = useState(false)
  const [error, setError] = useState<string | null>(null)

  function change(next: boolean) {
    setError(null)
    onOpenChange(next)
  }

  async function remove() {
    const count = overview.imported_count
    setRemoving(true)
    setError(null)
    const result = await removeImportedClimbs()
    setRemoving(false)
    if (result === 'ok') {
      change(false)
      toast(removedMessage(count))
    } else {
      setError(result === 'open_request' ? `${REMOVE_BUSY}.` : 'Couldn’t remove them. Try again.')
    }
  }

  return (
    <Dialog open={open} onOpenChange={change}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Remove imported climbs?</DialogTitle>
          <DialogDescription>{removeQuestion(overview)}</DialogDescription>
        </DialogHeader>
        {error && (
          <p role="alert" className="text-sm text-destructive">
            {error}
          </p>
        )}
        <DialogFooter>
          <Button variant="outline" disabled={removing} onClick={() => change(false)}>
            Keep them
          </Button>
          <Button variant="destructive" disabled={removing} onClick={() => void remove()}>
            {removing ? 'Removing…' : 'Remove'}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
