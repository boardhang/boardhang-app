// The live channel of the import by login. The database sends a nudge to the person's own
// private topic when the status or stage of their request changes (migration 0024). The nudge
// is empty: it only says "read the overview again".
//
// The same form as sessions/sessionRealtime.ts, and the same rules: the channel is on top of
// the store's own reads, so without it everything still works, only later; the socket carries
// the person's token before the private channel joins; a setup that finishes after the account
// changed is dropped by the activation token.

import { useEffect } from 'react'
import type { RealtimeChannel } from '@supabase/supabase-js'
import { supabase } from '../../supabase/client'
import { refreshLoginImport } from './loginImportStore'

/** A burst of nudges becomes one read. */
export const IMPORT_NUDGE_DEBOUNCE_MS = 600

/** Must match logbook_import_nudge_person() in migration 0024. */
const IMPORT_CHANGED_EVENT = 'import-changed'

let currentUserId: string | null = null
let channel: RealtimeChannel | null = null
let debounceTimer: ReturnType<typeof setTimeout> | null = null
let activationToken = 0

function scheduleRefresh(): void {
  if (debounceTimer) clearTimeout(debounceTimer)
  debounceTimer = setTimeout(() => {
    debounceTimer = null
    void refreshLoginImport()
  }, IMPORT_NUDGE_DEBOUNCE_MS)
}

function teardown(): void {
  if (debounceTimer) clearTimeout(debounceTimer)
  debounceTimer = null
  if (channel && supabase) void supabase.removeChannel(channel)
  channel = null
}

/** Listen on this person's topic, or on none. The same person again changes nothing. */
export function activateLoginImportRealtime(userId: string | null): void {
  if (userId === currentUserId) return
  const mine = ++activationToken
  currentUserId = userId
  teardown()
  if (!userId || !supabase) return

  const client = supabase
  void client.auth
    .getSession()
    .then(({ data }) => {
      if (mine !== activationToken) return
      const token = data.session?.access_token
      if (token) client.realtime.setAuth(token)

      const ch = client.channel(`logbook-import:${userId}`, { config: { private: true } })
      ch.on('broadcast', { event: IMPORT_CHANGED_EVENT }, () => {
        if (mine === activationToken) scheduleRefresh()
      })
      // Nudges are not replayed. One sent while the socket was down is lost, so a second
      // SUBSCRIBED (a reconnect) reads the overview again.
      let hasSubscribed = false
      ch.subscribe((status) => {
        if (mine !== activationToken || status !== 'SUBSCRIBED') return
        if (hasSubscribed) scheduleRefresh()
        hasSubscribed = true
      })
      channel = ch
    })
    .catch(() => {}) // no channel: the store's own reads carry on
}

export function useLoginImportRealtime(userId: string | null): void {
  useEffect(() => {
    activateLoginImportRealtime(userId)
    return () => activateLoginImportRealtime(null)
  }, [userId])
}
