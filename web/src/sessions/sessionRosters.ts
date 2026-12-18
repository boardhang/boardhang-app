// Who is in each of a list of sessions, for surfaces that show sessions the user is NOT in
// on this device (Home's "Resume session" rows). The active session's roster lives in
// sessionsStore (loadRoster) and stays there; this is a read-only, batched sibling: one
// `session_members` read for all the listed sessions, then one `profiles` read for everyone
// in them. Display-only, never persisted, and best-effort: any failure leaves the rows
// without avatars rather than surfacing an error.

import { useEffect, useState } from 'react'
import { supabase } from '../supabase/client'
import { avatarPublicUrl } from '../auth/avatarStorage'
import { fromSessionMemberRow, type Session, type SessionMember } from './sessionsTypes'

/** Members per session id, oldest join first. Sessions with no readable members are absent. */
export type SessionRosters = Record<string, SessionMember[]>

export async function fetchSessionRosters(sessionIds: string[]): Promise<SessionRosters> {
  if (!supabase || sessionIds.length === 0) return {}
  const { data: memberRows, error } = await supabase
    .from('session_members')
    .select('session_id, user_id, joined_at')
    .in('session_id', sessionIds)
  if (error || !memberRows) return {}
  const rows = memberRows as { session_id: string; user_id: string; joined_at: string }[]

  const profilesById: Record<string, { handle: string; displayName: string; avatarUrl: string | null }> = {}
  const userIds = [...new Set(rows.map((r) => r.user_id))]
  if (userIds.length > 0) {
    const { data: profs } = await supabase
      .from('profiles')
      .select('id, handle, display_name, avatar_url')
      .in('id', userIds)
    for (const p of (profs ?? []) as {
      id: string
      handle: string
      display_name: string
      avatar_url: string | null
    }[]) {
      profilesById[p.id] = {
        handle: p.handle,
        displayName: p.display_name,
        avatarUrl: avatarPublicUrl(p.avatar_url),
      }
    }
  }

  const rosters: SessionRosters = {}
  for (const r of [...rows].sort((a, b) => a.joined_at.localeCompare(b.joined_at))) {
    const member = fromSessionMemberRow(r, profilesById[r.user_id] ?? null)
    ;(rosters[r.session_id] ??= []).push(member)
  }
  return rosters
}

/** The rosters of the given sessions. Refetched whenever the caller hands in a new list, so
 *  pass a list that changes identity when it is reloaded (useResumableSessions' `resumable`
 *  does, on every refetch): someone who joins shows up with the next list refresh. Empty
 *  while loading or on failure. */
export function useSessionRosters(sessions: Session[]): SessionRosters {
  const [rosters, setRosters] = useState<SessionRosters>({})
  useEffect(() => {
    if (sessions.length === 0) return
    let alive = true
    void fetchSessionRosters(sessions.map((s) => s.id)).then((next) => {
      if (alive) setRosters(next)
    })
    return () => {
      alive = false
    }
  }, [sessions])
  return sessions.length === 0 ? {} : rosters
}
