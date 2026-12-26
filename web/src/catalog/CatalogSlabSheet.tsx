// The sheet for one board+angle in Settings → Catalog data: export it as a CSV or rebuild it,
// and where that has got to. It shows a job; CatalogDataSection runs it.

import { useState } from 'react'
import { Download, Loader2, RefreshCw, Share } from 'lucide-react'
import { Button } from '@/components/ui/button'
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog'
import { Drawer, DrawerContent, DrawerTitle } from '@/components/ui/drawer'

export interface ExportFile {
  filename: string
  csv: string
}

export type SlabJob =
  | { kind: 'export' | 'rebuild'; status: 'busy' }
  | { kind: 'export' | 'rebuild'; status: 'error'; error: string }
  /** iOS only waits here: elsewhere the file saves by itself. */
  | { kind: 'export'; status: 'ready'; file: ExportFile; saving?: boolean; error?: string }

function Action({
  icon: Icon,
  title,
  detail,
  ...props
}: { icon: typeof Download; title: string; detail: string } & React.ComponentProps<typeof Button>) {
  return (
    <Button
      variant="outline"
      className="h-auto w-full items-start justify-start gap-3 p-3.5 text-left whitespace-normal"
      {...props}
    >
      <Icon className="mt-0.5 size-5" />
      <span className="min-w-0">
        <span className="block">{title}</span>
        <span className="block font-normal text-muted-foreground">{detail}</span>
      </span>
    </Button>
  )
}

export function CatalogSlabSheet({
  label,
  count,
  job,
  blocked,
  open,
  onOpenChange,
  onExport,
  onRebuild,
  onResumeRebuild,
  onSave,
  onBack,
}: {
  label: string
  count: string
  job: SlabJob | null
  /** A download is going, of this board or another: no second one may start. */
  blocked: boolean
  open: boolean
  onOpenChange: (open: boolean) => void
  onExport: () => void
  onRebuild: () => void
  /** Go on with a rebuild that failed, without deleting what it did download. */
  onResumeRebuild: () => void
  onSave: (file: ExportFile) => void
  /** Drop a failed job or an unsaved file, and show the choices again. */
  onBack: () => void
}) {
  const [confirming, setConfirming] = useState(false)

  return (
    <Drawer
      open={open}
      onOpenChange={(next) => {
        // Or it would be asked again, unprompted, for the next board opened.
        if (!next) setConfirming(false)
        onOpenChange(next)
      }}
      showSwipeHandle
    >
      <DrawerContent>
        <div className="flex max-h-[75dvh] flex-col gap-3 overflow-y-auto px-4 pt-3 pb-8">
          <div>
            <DrawerTitle>{label}</DrawerTitle>
            <p className="text-muted-foreground first-letter:uppercase">{count}</p>
          </div>

          {job === null && (
            <>
              <Action
                icon={Download}
                title="Export as CSV"
                detail="Every problem at this angle, for Excel or Sheets. Problems missing on this device are downloaded first."
                disabled={blocked}
                onClick={onExport}
              />
              <Action
                icon={RefreshCw}
                title="Rebuild"
                detail="For a board that's missing problems. Deletes the copy on this device and downloads it again."
                disabled={blocked}
                onClick={() => setConfirming(true)}
              />
              {blocked && (
                <p className="text-muted-foreground" role="status">
                  Another download is running. Wait for it to finish.
                </p>
              )}
            </>
          )}

          {job?.status === 'busy' && (
            <div role="status" className="space-y-3">
              <p className="flex items-center gap-3 rounded-lg border p-3.5 font-medium">
                <Loader2 className="size-5 animate-spin text-muted-foreground" />
                Downloading problems…
              </p>
              <p className="text-muted-foreground">
                Stay in Settings until it finishes. A big board can take a while.
              </p>
            </div>
          )}

          {job?.status === 'ready' && (
            <>
              <div role="status" className="rounded-lg border p-3.5">
                <p className="font-medium">Your file is ready</p>
                <p className="break-all text-muted-foreground">{job.file.filename}</p>
              </div>
              {job.error && (
                <p className="text-destructive" role="alert">
                  {job.error}
                </p>
              )}
              <Button className="h-11 w-full" disabled={job.saving} onClick={() => onSave(job.file)}>
                <Share />
                Save file
              </Button>
            </>
          )}

          {job?.status === 'error' && (
            <>
              <p className="rounded-lg border p-3.5 text-destructive" role="alert">
                {job.error}
              </p>
              <Button
                className="h-11 w-full"
                disabled={blocked}
                onClick={job.kind === 'export' ? onExport : onResumeRebuild}
              >
                Try again
              </Button>
            </>
          )}

          {(job?.status === 'error' || (job?.status === 'ready' && !job.saving)) && (
            <Button variant="ghost" className="h-11 w-full" onClick={onBack}>
              Back
            </Button>
          )}
        </div>

        {/* Inside the drawer, so closing it leaves the drawer open. The drawer then sees its
            pointer events too: without swipe-ignore, a mouse drag on it swipes the drawer shut. */}
        <Dialog open={confirming} onOpenChange={setConfirming}>
          <DialogContent className="sm:max-w-sm" data-base-ui-swipe-ignore>
            <DialogHeader>
              <DialogTitle>Rebuild {label}?</DialogTitle>
              <DialogDescription>
                Deletes this board's problems from this device and downloads them all again —
                up to tens of thousands. Use Wi-Fi, and keep this screen open until it
                finishes. Other boards, your logbook, lists and favourites are untouched.
              </DialogDescription>
            </DialogHeader>
            <DialogFooter>
              <Button variant="ghost" onClick={() => setConfirming(false)}>
                Cancel
              </Button>
              <Button
                variant="destructive"
                onClick={() => {
                  setConfirming(false)
                  onRebuild()
                }}
              >
                Rebuild
              </Button>
            </DialogFooter>
          </DialogContent>
        </Dialog>
      </DrawerContent>
    </Drawer>
  )
}
