import { renderHook, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { Session } from './sessionsTypes'

const h = vi.hoisted(() => ({
  members: [] as { session_id: string; user_id: string; joined_at: string }[],
  profiles: [] as { id: string; handle: string; display_name: string; avatar_url: string | null }[],
  membersError: null as string | null,
  reads: [] as { table: string; ids: string[] }[],
}))

vi.mock('../supabase/client', () => ({
  supabase: {
    from: (table: string) => ({
      select: () => ({
        in: async (_col: string, ids: string[]) => {
          h.reads.push({ table, ids })
          if (table === 'session_members') {
            return h.membersError
              ? { data: null, error: { message: h.membersError } }
              : { data: h.members.filter((m) => ids.includes(m.session_id)), error: null }
          }
          return { data: h.profiles.filter((p) => ids.includes(p.id)), error: null }
        },
      }),
    }),
  },
}))
vi.mock('../auth/avatarStorage', () => ({
  avatarPublicUrl: (path: string | null) => (path ? `https://cdn/${path}` : null),
}))

import { fetchSessionRosters, useSessionRosters } from './sessionRosters'

const session = (id: string) => ({ id }) as Session

beforeEach(() => {
  h.members = [
    { session_id: 's1', user_id: 'leo', joined_at: '2026-12-18T19:20:00Z' },
    { session_id: 's1', user_id: 'anna', joined_at: '2026-12-18T19:10:00Z' },
    { session_id: 's2', user_id: 'ghost', joined_at: '2026-12-18T18:00:00Z' },
  ]
  h.profiles = [
    { id: 'anna', handle: 'anna', display_name: 'Anna Berg', avatar_url: 'anna/a.webp' },
    { id: 'leo', handle: 'leo', display_name: 'Leo', avatar_url: null },
  ]
  h.membersError = null
  h.reads = []
})

describe('fetchSessionRosters', () => {
  it('reads every session in one batch and groups members by session, oldest join first', async () => {
    const rosters = await fetchSessionRosters(['s1', 's2'])
    expect(h.reads.map((r) => r.table)).toEqual(['session_members', 'profiles'])
    expect(rosters.s1.map((m) => m.userId)).toEqual(['anna', 'leo'])
    expect(rosters.s1[0]).toMatchObject({
      displayName: 'Anna Berg',
      handle: 'anna',
      avatarUrl: 'https://cdn/anna/a.webp',
    })
  })

  it('keeps a member whose profile is not readable, without a name', async () => {
    const rosters = await fetchSessionRosters(['s2'])
    expect(rosters.s2).toEqual([
      { userId: 'ghost', joinedAt: '2026-12-18T18:00:00Z', handle: null, displayName: null, avatarUrl: null },
    ])
  })

  it('reads nothing for no sessions, and gives up quietly on an error', async () => {
    expect(await fetchSessionRosters([])).toEqual({})
    expect(h.reads).toEqual([])
    h.membersError = 'boom'
    expect(await fetchSessionRosters(['s1'])).toEqual({})
  })
})

describe('useSessionRosters', () => {
  it('refetches when handed a reloaded list, so someone who joined shows up', async () => {
    const first = [session('s1')]
    const { result, rerender } = renderHook(({ list }) => useSessionRosters(list), {
      initialProps: { list: first },
    })
    await waitFor(() => expect(result.current.s1?.map((m) => m.userId)).toEqual(['anna', 'leo']))

    h.members.push({ session_id: 's1', user_id: 'mo', joined_at: '2026-12-18T19:30:00Z' })
    rerender({ list: first }) // same list: no refetch
    rerender({ list: [session('s1')] }) // the list reloaded
    await waitFor(() => expect(result.current.s1?.map((m) => m.userId)).toEqual(['anna', 'leo', 'mo']))
    expect(h.reads.filter((r) => r.table === 'session_members')).toHaveLength(2)
  })

})
