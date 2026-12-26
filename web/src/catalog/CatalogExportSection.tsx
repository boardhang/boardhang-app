// Settings section: download every catalog problem of the boards the user has added, all
// angles, as one CSV. Each slab is synced and checked against the server's count first, and a
// slab that is still short stops the export: it must not be passed off as the full list.

import { useEffect, useRef, useState } from 'react'
import { Button } from '@/components/ui/button'
import { Card, CardContent } from '@/components/ui/card'
import { isIosLike } from '@/lib/pwa'
import { useBoardStore } from '../board/boardStore'
import type { CatalogBoardDef } from '../board/boards'
import { downloadFile } from '../logbook/downloadFile'
import { catalogExportFilename, catalogToCsv, type CatalogExportSlab } from './catalogExport'
import { beginCatalogDownload, endCatalogDownload, useCatalogDownload } from './catalogDownload'
import { syncWholeSlab } from './catalogSync'

interface ReadyFile {
  filename: string
  csv: string
  /** The boards it was made from: adding or removing one makes it out of date. */
  boards: string
  /** The download it was made in: a rebuild since then makes it out of date. */
  run: number
}

/** Which boards these are, whatever their order. The array itself is no test: boardStore makes
 *  a new one at every write, and at every localStorage write in another tab. */
function boardsKey(boards: CatalogBoardDef[]): string {
  return boards.map((b) => b.layoutId).sort((a, b) => a - b).join('|')
}

function saveFile({ filename, csv }: ReadyFile): Promise<void> {
  // The byte order mark tells Excel it is UTF-8; without it, accented names come out garbled.
  return downloadFile(filename, `\uFEFF${csv}`, 'text/csv;charset=utf-8')
}

export function CatalogExportSection() {
  const { addedBoards } = useBoardStore()
  const [progress, setProgress] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [prepared, setPrepared] = useState<ReadyFile | null>(null)
  const [saving, setSaving] = useState(false)
  const { busy, run } = useCatalogDownload()
  const ready = prepared?.boards === boardsKey(addedBoards) && prepared.run === run ? prepared : null
  // Leaving Settings stops the export, so no download starts on another screen.
  const mounted = useRef(true)
  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
    }
  }, [])

  async function handleExport() {
    const thisRun = beginCatalogDownload()
    if (thisRun === null) return
    setError(null)
    setPrepared(null)
    setProgress('Preparing…')
    try {
      const slabs: CatalogExportSlab[] = []
      // One at a time: a first sync is a multi-megabyte paged download.
      for (const board of addedBoards) {
        for (const angle of board.angles) {
          setProgress(`Preparing ${board.name} ${angle}°…`)
          const { problems, synced, error: reason } = await syncWholeSlab(board.layoutId, angle)
          if (!mounted.current) return
          if (!synced) {
            console.error('catalog export stopped', reason)
            setError(
              `Couldn't get every problem for ${board.name} ${angle}°. Check your connection and this device's free storage, then try again.`,
            )
            return
          }
          slabs.push({ boardName: board.name, problems })
        }
      }
      const file: ReadyFile = {
        filename: catalogExportFilename(new Date()),
        csv: catalogToCsv(slabs),
        boards: boardsKey(addedBoards),
        run: thisRun,
      }
      // iOS opens its share sheet only shortly after a tap, and the sync may have outlasted
      // this one. Ask for a second tap there.
      if (isIosLike()) setPrepared(file)
      else await saveFile(file)
    } catch (err) {
      console.error('catalog export failed', err)
      if (mounted.current) setError("Couldn't export the catalog. Try again.")
    } finally {
      endCatalogDownload()
      if (mounted.current) setProgress(null)
    }
  }

  // Nothing may be awaited before saveFile: iOS opens the share sheet only from the tap itself.
  async function handleSave(file: ReadyFile) {
    setError(null)
    setSaving(true)
    try {
      await saveFile(file)
    } catch (err) {
      console.error('catalog export save failed', err)
      if (mounted.current) setError("Couldn't save the file. Try again.")
    } finally {
      if (mounted.current) setSaving(false)
    }
  }

  if (addedBoards.length === 0) return null

  return (
    <Card>
      <CardContent className="space-y-3">
        <div>
          <h2 className="text-sm font-medium">Export the catalog</h2>
          <p className="text-sm text-muted-foreground">
            Download every problem for the boards you've added, at every angle, as one CSV file.
            Problems missing on this device are downloaded first, so use Wi-Fi.
          </p>
        </div>
        {error && (
          <p className="text-sm text-destructive" role="alert">
            {error}
          </p>
        )}
        {ready ? (
          <Button className="w-full" disabled={saving} onClick={() => void handleSave(ready)}>
            Save CSV file
          </Button>
        ) : (
          <Button
            variant="outline"
            className="w-full"
            disabled={busy}
            onClick={() => void handleExport()}
          >
            {progress ?? 'Export catalog CSV'}
          </Button>
        )}
      </CardContent>
    </Card>
  )
}
