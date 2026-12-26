// Settings section: what the local catalog cache holds, per owned board+angle. Tapping one
// opens a sheet to export it as a CSV, or to rebuild it (wipe it and download it again).
//
// Pull-to-refresh (CatalogScreen) already resets a slab's sync cursor, but it's additive: it
// can't recover a cache the browser evicted or a first sync left half-written, and it gives no
// signal that a slab is short. The count makes that visible, and Rebuild repairs it.
//
// The jobs (a rebuild or an export) live here rather than in the sheet, so they go on when the
// sheet is closed: the row shows where its job is, and opening the row again picks it up.

import { useCallback, useEffect, useRef, useState } from 'react'
import { ChevronRight } from 'lucide-react'
import { toast } from 'sonner'
import { Card, CardContent } from '@/components/ui/card'
import { isIosLike } from '@/lib/pwa'
import { useBoardStore } from '../board/boardStore'
import type { CatalogBoardDef } from '../board/boards'
import { downloadFile } from '../logbook/downloadFile'
import { beginCatalogDownload, endCatalogDownload, useCatalogDownloading } from './catalogDownload'
import { catalogExportFilename, catalogToCsv } from './catalogExport'
import { CatalogSlabSheet, type SlabJob } from './CatalogSlabSheet'
import { countSlab, rebuildSlab, syncWholeSlab } from './catalogSync'

interface Slab {
  key: string
  board: CatalogBoardDef
  angle: number
}

/** Every slab the user could browse: one per owned board × wall angle. */
function slabsFor(boards: CatalogBoardDef[]): Slab[] {
  return boards.flatMap((board) =>
    board.angles.map((angle) => ({ key: `${board.layoutId}_${angle}`, board, angle })),
  )
}

/** At the top: the bottom edge is where the sheet's buttons are, if it is opened again. */
const TOP_TOAST = { position: 'top-center' } as const

const slabLabel = ({ board, angle }: Slab) => `${board.name} ${angle}°`

/** What a slab holds on this device, e.g. "1,500 problems". */
function countText(count: number | undefined): string {
  if (count === undefined) return '—'
  return count === 0 ? 'not downloaded yet' : `${count.toLocaleString()} problems`
}

function rowText(job: SlabJob | null, count: number | undefined): string {
  if (job?.status === 'busy') return 'downloading…'
  if (job?.status === 'ready') return 'file ready to save'
  if (job?.status === 'error') return job.kind === 'export' ? 'export failed' : 'download failed'
  return countText(count)
}

export function CatalogDataSection() {
  const { addedBoards } = useBoardStore()
  const slabs = slabsFor(addedBoards)
  const [counts, setCounts] = useState<Record<string, number | undefined>>({})
  // Per slab: only one downloads at a time, but a file waiting to be saved, or a failure, must
  // outlast a job on another board.
  const [jobs, setJobs] = useState<Record<string, SlabJob | null>>({})
  const downloading = useCatalogDownloading()
  // The slab stays set while the sheet slides out, so its content doesn't vanish first.
  const [slab, setSlab] = useState<Slab | null>(null)
  const [open, setOpen] = useState(false)
  /** The slab whose sheet is showing, for a job that ends after a later render. */
  const shown = useRef<string | null>(null)
  useEffect(() => {
    shown.current = open ? (slab?.key ?? null) : null
  }, [open, slab])
  // Guards the async writes against leaving Settings mid-flight.
  const mounted = useRef(true)
  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
    }
  }, [])

  const setCount = useCallback((key: string, count: number | undefined) => {
    if (mounted.current) setCounts((prev) => ({ ...prev, [key]: count }))
  }, [])

  const setJob = (key: string, job: SlabJob | null) => {
    if (mounted.current) setJobs((prev) => ({ ...prev, [key]: job }))
  }

  // Counts are read once per visit: a job here reports its own, and a catalog visit re-enters
  // this screen. `addedBoards` is boardStore's cached snapshot (stable between writes), so this
  // doesn't loop.
  useEffect(() => {
    for (const { key, board, angle } of slabsFor(addedBoards)) {
      countSlab(board.layoutId, angle)
        .then((count) => setCount(key, count))
        .catch(() => setCount(key, undefined))
    }
  }, [addedBoards, setCount])

  /** Say how a job ended, and close its sheet if that is the one showing. */
  function finish(target: Slab, message: string) {
    toast(message, TOP_TOAST)
    if (!mounted.current) return
    setJob(target.key, null)
    if (shown.current === target.key) setOpen(false)
  }

  /** `download` is `syncWholeSlab` for another try: the failed one emptied the board already, and
   *  the problems it did get are kept, so this goes on from there instead of from nothing. */
  async function handleRebuild(target: Slab, download = rebuildSlab) {
    if (!beginCatalogDownload()) return
    const { key, board, angle } = target
    const fail = (error: string) => {
      setJob(key, { kind: 'rebuild', status: 'error', error })
      // The open sheet says it itself.
      if (!mounted.current || shown.current !== key) {
        toast(`${slabLabel(target)} didn't finish downloading. Try again.`, TOP_TOAST)
      }
    }
    setJob(key, { kind: 'rebuild', status: 'busy' })
    setCount(key, undefined) // the old number is wrong as soon as the board is emptied
    try {
      const { problems, synced, superseded, error } = await download(board.layoutId, angle)
      setCount(key, problems.length)
      if (superseded) {
        // Another full download of this board took over, and reports for itself.
        setJob(key, null)
      } else if (synced) {
        finish(target, `${slabLabel(target)} rebuilt: ${problems.length.toLocaleString()} problems`)
      } else {
        fail(`The download didn't finish (${error ?? 'unknown error'}). Try again.`)
      }
    } catch (err) {
      countSlab(board.layoutId, angle)
        .then((count) => setCount(key, count))
        .catch(() => {}) // storage is failing: the count stays unknown
      fail(`The download didn't finish (${err instanceof Error ? err.message : String(err)}). Try again.`)
    } finally {
      endCatalogDownload()
    }
  }

  async function handleExport(target: Slab) {
    if (!beginCatalogDownload()) return
    const { key, board, angle } = target
    const fail = (error: string) => setJob(key, { kind: 'export', status: 'error', error })
    setJob(key, { kind: 'export', status: 'busy' })
    try {
      // Checked against the server's count: a short slab must not be passed off as the full list.
      const { problems, synced, error } = await syncWholeSlab(board.layoutId, angle)
      // Leaving Settings stops the export, so no file is saved on another screen.
      if (!mounted.current) return
      setCount(key, problems.length)
      if (!synced) {
        console.error('catalog export stopped', error)
        fail(
          "Couldn't get every problem, so nothing was saved. Check your connection and this device's free storage.",
        )
        return
      }
      const file = {
        filename: catalogExportFilename(board.name, angle, new Date()),
        csv: catalogToCsv(board.name, problems),
      }
      // iOS opens its share sheet only shortly after a tap, and the sync may have outlasted
      // this one. Ask for a second tap there.
      if (isIosLike()) setJob(key, { kind: 'export', status: 'ready', file })
      else await handleSave(target, file)
    } catch (err) {
      console.error('catalog export failed', err)
      fail("Couldn't export this board. Try again.")
    } finally {
      endCatalogDownload()
    }
  }

  // Nothing may be awaited before downloadFile: iOS opens the share sheet only from the tap.
  async function handleSave(target: Slab, file: { filename: string; csv: string }) {
    const { key } = target
    setJob(key, { kind: 'export', status: 'ready', file, saving: true })
    try {
      // The byte order mark tells Excel it is UTF-8; without it, accented names come out garbled.
      const saved = await downloadFile(file.filename, `\uFEFF${file.csv}`, 'text/csv;charset=utf-8')
      if (saved) finish(target, `${slabLabel(target)} exported`)
      else setJob(key, { kind: 'export', status: 'ready', file })
    } catch (err) {
      console.error('catalog export save failed', err)
      setJob(key, { kind: 'export', status: 'ready', file, error: "Couldn't save the file. Try again." })
    }
  }

  if (slabs.length === 0) return null
  const jobFor = (key: string) => jobs[key] ?? null

  return (
    <Card>
      <CardContent className="space-y-3">
        <div>
          <h2 className="text-sm font-medium">Catalog data</h2>
          <p className="text-sm text-muted-foreground">
            Problems are kept on this device. Tap a board to export it as a CSV file, or to rebuild
            it if problems are missing.
          </p>
        </div>

        <ul className="divide-y overflow-hidden rounded-md border text-sm">
          {slabs.map((s) => {
            const rowJob = jobFor(s.key)
            return (
              <li key={s.key}>
                <button
                  type="button"
                  className="flex w-full items-center gap-3 px-3 py-2.5 text-left transition-colors outline-none hover:bg-accent/50 focus-visible:bg-accent/50"
                  onClick={() => {
                    setSlab(s)
                    setOpen(true)
                  }}
                >
                  <span className="min-w-0 flex-1">
                    <span className="block truncate font-medium">{s.board.name}</span>
                    <span
                      className={`block text-xs ${rowJob?.status === 'error' ? 'text-destructive' : 'text-muted-foreground'}`}
                    >
                      {s.angle}° · {rowText(rowJob, counts[s.key])}
                    </span>
                  </span>
                  <ChevronRight className="size-4 shrink-0 text-muted-foreground" />
                </button>
              </li>
            )
          })}
        </ul>

        {slab && (
          <CatalogSlabSheet
            label={slabLabel(slab)}
            count={countText(counts[slab.key])}
            job={jobFor(slab.key)}
            blocked={downloading}
            open={open}
            onOpenChange={setOpen}
            onExport={() => void handleExport(slab)}
            onRebuild={() => void handleRebuild(slab)}
            onResumeRebuild={() => void handleRebuild(slab, syncWholeSlab)}
            onSave={(file) => void handleSave(slab, file)}
            onBack={() => setJob(slab.key, null)}
          />
        )}
      </CardContent>
    </Card>
  )
}
