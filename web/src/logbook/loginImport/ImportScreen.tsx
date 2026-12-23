// /logbook/import. Most people get the request-and-upload screen. Someone the import by login
// concerns gets the list instead: it is available to them, or they have an open request or
// imported climbs, or there is an ending or a refusal to explain.

import { useEffect, useState } from 'react'
import { getRouteApi } from '@tanstack/react-router'
import { useAuth } from '../../auth/AuthProvider'
import { ImportFromMoonBoardScreen } from '../ImportFromMoonBoardScreen'
import { ImportHeader } from './ImportHeader'
import { LoginImportList } from './LoginImportList'
import {
  clearLoginImportRefusal,
  getLoginImportState,
  hasImportedClimbs,
  refreshLoginImport,
  type LoginImportState,
} from './loginImportStore'
import { useHeldEnding } from './useHeldEnding'
import { useLoginImport } from './useLoginImport'

/** How long the screen waits for the first read before it shows the request-and-upload screen,
 *  which works without it. */
const FIRST_READ_WAIT_MS = 3_000

const routeApi = getRouteApi('/logbook/import')

function listConcerns({ configured, overview, send }: LoginImportState): boolean {
  if (!overview) return false
  return (
    (overview.available && configured) ||
    overview.open_job !== null ||
    hasImportedClimbs(overview) ||
    overview.unseen !== null ||
    send.phase === 'refused'
  )
}

export function ImportScreen() {
  return (
    <div className="flex flex-1 flex-col px-3 pb-8">
      <ImportHeader />
      <ImportBody />
    </div>
  )
}

function ImportBody() {
  const state = useLoginImport()
  const { isRestoring } = useAuth()
  const { tab, view } = routeApi.useSearch()
  const { userId, overview, status } = state

  // The first read is on its way when the app starts; a later visit asks again.
  useEffect(() => {
    if (getLoginImportState().status !== 'loading') void refreshLoginImport()
  }, [])

  // A refusal was read on this visit; the next one starts without it.
  useEffect(() => clearLoginImportRefusal, [])

  const [waited, setWaited] = useState(false)
  useEffect(() => {
    const timer = setTimeout(() => setWaited(true), FIRST_READ_WAIT_MS)
    return () => clearTimeout(timer)
  }, [])

  // Once shown, the list stays for the visit: reading an ending, or removing the last climbs,
  // may take away the reason it was shown, and the screen should not change underneath. It
  // stays for that account only.
  const [listShownTo, setListShownTo] = useState<string | null>(null)
  const concerns = listConcerns(state)
  if (concerns && listShownTo !== userId) setListShownTo(userId)

  const moon = view === 'moon' || tab === 'upload'
  const showList = !moon && overview !== null && (concerns || listShownTo === userId)
  const held = useHeldEnding(state, showList)

  if (moon) return <ImportFromMoonBoardScreen />
  if (showList) {
    return <LoginImportList key={userId} state={state} overview={overview} held={held} />
  }
  // Not known yet: only the header, so that neither screen flashes before the other.
  if (!waited && (status === 'loading' || (isRestoring && status === 'inert'))) return null
  return <ImportFromMoonBoardScreen />
}
