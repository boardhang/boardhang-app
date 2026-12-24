import { useEffect, useSyncExternalStore } from 'react'
import { useLoginImportRealtime } from './loginImportRealtime'
import {
  getLoginImportState,
  hearsAboutImports,
  startLoginImport,
  subscribeLoginImport,
  type LoginImportState,
} from './loginImportStore'

/** Reactive view of the import by login. */
export function useLoginImport(): LoginImportState {
  return useSyncExternalStore(subscribeLoginImport, getLoginImportState)
}

/** Keeps the overview fresh while someone is signed in, on any screen, and listens live for
 *  the people an import can concern. Mounted once, in the app shell. */
export function useLoginImportLifecycle(): void {
  const { userId, overview } = useLoginImport()
  useEffect(() => {
    if (userId) return startLoginImport()
  }, [userId])
  useLoginImportRealtime(hearsAboutImports(overview) ? userId : null)
}
