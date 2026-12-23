import { useState } from 'react'
import { Trash2 } from 'lucide-react'
import { REMOVE_BUSY } from './copy'
import { hasImportedClimbs, type ImportOverview } from './loginImportStore'
import { RemoveImportedDialog } from './RemoveImportedDialog'
import { useLoginImport } from './useLoginImport'

/** "Remove imported climbs" in Settings, for someone who has any. */
export function SettingsRemoveRow() {
  const { overview, userId } = useLoginImport()
  if (!overview || !hasImportedClimbs(overview)) return null
  // By account, so that a question left open is not asked of the next one.
  return <RemoveRow key={userId} overview={overview} />
}

function RemoveRow({ overview }: { overview: ImportOverview }) {
  const [open, setOpen] = useState(false)
  const busy = overview.open_job !== null

  return (
    <>
      <button
        type="button"
        disabled={busy}
        onClick={() => setOpen(true)}
        className="flex w-full items-center gap-3 px-4 py-3 text-left transition-colors hover:bg-accent/50 disabled:opacity-50 disabled:hover:bg-transparent"
      >
        <Trash2 className="size-5 shrink-0 text-destructive" />
        <span className="min-w-0 flex-1">
          <span className="block text-sm font-medium text-destructive">Remove imported climbs</span>
          <span className="mt-0.5 block text-xs text-muted-foreground">
            {busy ? REMOVE_BUSY : 'Climbs you logged in Boardhang stay'}
          </span>
        </span>
      </button>
      <RemoveImportedDialog open={open} onOpenChange={setOpen} overview={overview} />
    </>
  )
}
