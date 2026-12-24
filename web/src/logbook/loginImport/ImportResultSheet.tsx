import { useNavigate } from '@tanstack/react-router'
import { Button } from '@/components/ui/button'
import { Drawer, DrawerContent, DrawerHeader, DrawerTitle } from '@/components/ui/drawer'
import { useHistoryBackClose } from '../../beta/useHistoryBackClose'
import { RESULT_NOTE, RESULT_TITLE, formatCount } from './copy'
import type { ImportCounts } from './loginImportStore'

const TILES: { key: keyof ImportCounts; label: string }[] = [
  { key: 'added', label: 'added' },
  { key: 'already_there', label: 'already there' },
  { key: 'waiting', label: 'waiting' },
  { key: 'left_out', label: 'left out' },
]

/** What an import brought, shown once. */
export function ImportResultSheet({
  open,
  onClose,
  counts,
  returnFocus,
}: {
  open: boolean
  onClose: () => void
  counts: ImportCounts | null
  returnFocus: () => HTMLElement | null
}) {
  const navigate = useNavigate()
  useHistoryBackClose(open, onClose, 'loginImportResult')

  return (
    <Drawer open={open} onOpenChange={(next) => !next && onClose()} showSwipeHandle>
      <DrawerContent finalFocus={() => returnFocus() ?? true}>
        <DrawerHeader>
          <DrawerTitle>{RESULT_TITLE}</DrawerTitle>
        </DrawerHeader>
        <div className="overflow-y-auto px-4 pt-4 pb-6">
          <dl className="grid grid-cols-4 gap-2 text-center">
            {TILES.map(({ key, label }) => (
              <div key={key} className="flex flex-col-reverse justify-end rounded-lg bg-muted px-1 py-3">
                <dt className="text-[0.7rem] leading-tight text-muted-foreground">{label}</dt>
                <dd className="text-lg font-bold tabular-nums">{formatCount(counts?.[key] ?? 0)}</dd>
              </div>
            ))}
          </dl>
          <p className="mt-3 text-xs text-muted-foreground">{RESULT_NOTE}</p>
          {/* `replace` takes the place of the history entry this sheet pushed, so Back from
              the logbook leads to the import screen in one step. */}
          <Button
            className="mt-4 w-full"
            onClick={() => void navigate({ to: '/logbook', replace: true })}
          >
            See your logbook
          </Button>
        </div>
      </DrawerContent>
    </Drawer>
  )
}
