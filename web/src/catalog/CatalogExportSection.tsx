// Settings section: download every catalog problem of the boards the user has added, all
// angles, as one CSV. Each slab is synced first, and a failed sync stops the export: a cache
// left short by an interrupted download must not be passed off as the full list.

import { useEffect, useRef, useState } from 'react'
import { Button } from '@/components/ui/button'
import { Card, CardContent } from '@/components/ui/card'
import { isIosLike } from '@/lib/pwa'
import { useBoardStore } from '../board/boardStore'
import type { CatalogBoardDef } from '../board/boards'
import { downloadFile } from '../logbook/downloadFile'
import { catalogExportFilename, catalogToCsv, type CatalogExportSlab } from './catalogExport'
import { syncSlab } from './catalogSync'

interface ReadyFile {
  filename: string
  csv: string
  /** The boards it was made from: adding or removing one makes it out of date. */
  boards: CatalogBoardDef[]
}

function saveFile({ filename, csv }: ReadyFile): Promise<void> {
  return downloadFile(filename, csv, 'text/csv;charset=utf-8')
}

export function CatalogExportSection() {
  const { addedBoards } = useBoardStore()
  const [progress, setProgress] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [prepared, setPrepared] = useState<ReadyFile | null>(null)
  const ready = prepared?.boards === addedBoards ? prepared : null
  // Leaving Settings stops the export, so no download starts on another screen.
  const mounted = useRef(true)
  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
    }
  }, [])

  async function handleExport() {
    setError(null)
    setPrepared(null)
    setProgress('Preparing…')
    try {
      const slabs: CatalogExportSlab[] = []
      // One at a time: a first sync is a multi-megabyte paged download.
      for (const board of addedBoards) {
        for (const angle of board.angles) {
          setProgress(`Preparing ${board.name} ${angle}°…`)
          const { problems, synced } = await syncSlab(board.layoutId, angle)
          if (!mounted.current) return
          if (!synced) {
            setError(
              `Couldn't get every problem for ${board.name} ${angle}°. Check your connection and try again.`,
            )
            return
          }
          slabs.push({ boardName: board.name, problems })
        }
      }
      const file: ReadyFile = {
        filename: catalogExportFilename(new Date()),
        csv: catalogToCsv(slabs),
        boards: addedBoards,
      }
      // iOS opens its share sheet only shortly after a tap, and the sync may have outlasted
      // this one. Ask for a second tap there.
      if (isIosLike()) setPrepared(file)
      else await saveFile(file)
    } catch (err) {
      console.error('catalog export failed', err)
      if (mounted.current) setError("Couldn't export the catalog. Try again.")
    } finally {
      if (mounted.current) setProgress(null)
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
            Boards you haven't opened yet are downloaded first, so use Wi-Fi.
          </p>
        </div>
        {error && (
          <p className="text-sm text-destructive" role="alert">
            {error}
          </p>
        )}
        {ready ? (
          <Button className="w-full" onClick={() => void saveFile(ready)}>
            Save CSV file
          </Button>
        ) : (
          <Button
            variant="outline"
            className="w-full"
            disabled={progress !== null}
            onClick={() => void handleExport()}
          >
            {progress ?? 'Export catalog CSV'}
          </Button>
        )}
      </CardContent>
    </Card>
  )
}
