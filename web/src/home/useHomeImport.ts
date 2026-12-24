// Which card of the import by login Home shows, if any.
//
// The banner's X hides only the banner, for good on this device (the import stays reachable
// from the Logbook and Settings). It has its own dismissal key: the logbook's banner is older
// than the import by login, so having closed that one says nothing about this.

import { useState } from 'react'
import { hasImported } from '../logbook/loginImport/loginImportStore'
import { useLoginImport } from '../logbook/loginImport/useLoginImport'
import { safeGetItem, safeSetItem } from '@/lib/pwa'

const DISMISSED_KEY = 'home.loginImportBannerDismissed'

/** What Home shows of the import, for `HomeImport` and for what has to make room for it. */
export function useHomeImport() {
  const state = useLoginImport()
  const { configured, overview, status } = state
  const [dismissed, setDismissed] = useState(() => safeGetItem(DISMISSED_KEY) === '1')
  let card: 'banner' | 'status' | 'ending' | null = null
  if (overview?.open_job) card = 'status'
  else if (overview?.unseen) card = 'ending'
  else if (
    !dismissed &&
    configured &&
    overview?.available &&
    !overview.paused_until &&
    !overview.too_many_until &&
    !hasImported(overview)
  ) {
    card = 'banner'
  }
  const dismiss = () => {
    safeSetItem(DISMISSED_KEY, '1')
    setDismissed(true)
  }
  /** `pending`: the first read is on its way, so a card may still come. */
  return { state, card, pending: status === 'loading', dismiss }
}

export type HomeImportView = ReturnType<typeof useHomeImport>
