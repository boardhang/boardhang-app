import { useState, type Ref } from 'react'
import { Loader2 } from 'lucide-react'
import { toast } from 'sonner'
import { Button } from '@/components/ui/button'
import { CLOSE_NOTE, HEADLINE, WAITING_NOTE, stageLine } from './copy'
import { cancelLoginImport, type ImportJob } from './loginImportStore'

/** An open request, in the place of the row that starts one. It can be canceled while it
 *  waits. */
export function ImportStatusRow({ job, ref }: { job: ImportJob; ref?: Ref<HTMLParagraphElement> }) {
  const [canceling, setCanceling] = useState(false)
  const waiting = job.status === 'queued'

  async function cancel() {
    setCanceling(true)
    const result = await cancelLoginImport()
    setCanceling(false)
    if (result === 'ok') toast('Import canceled. Your login is deleted.')
    else if (result === 'not_waiting') toast('Too late to cancel: the import has started or ended.')
    else toast('Couldn’t cancel. Try again.')
  }

  return (
    <div className="px-3 py-3">
      {/* Takes the focus when the form closes: the headline, not the cancel button. */}
      <p ref={ref} tabIndex={-1} className="text-sm font-semibold outline-none">
        {HEADLINE}
      </p>
      <p className="mt-1 flex items-center gap-2 text-sm">
        <Loader2 aria-hidden className="size-3.5 animate-spin text-muted-foreground" />
        {stageLine(job)}
      </p>
      <p className="mt-2 text-xs text-muted-foreground">{waiting ? WAITING_NOTE : CLOSE_NOTE}</p>
      {waiting && (
        <Button
          variant="outline"
          size="sm"
          className="mt-3"
          disabled={canceling}
          onClick={() => void cancel()}
        >
          {canceling ? 'Canceling…' : 'Cancel and delete my login'}
        </Button>
      )}
    </div>
  )
}
