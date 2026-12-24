// Every screen that shows sent state loads the logbook through this hook, so a load that
// failed must be tried again from any of them.
import { act, renderHook, waitFor } from '@testing-library/react'
import { beforeEach, expect, it, vi } from 'vitest'

const h = vi.hoisted(() => ({ reads: 0, down: true, auth: 'signedInWithProfile' }))
vi.mock('../supabase/client', () => {
  const b: Record<string, unknown> = {}
  for (const m of ['select', 'eq', 'or', 'order']) b[m] = () => b
  b.limit = async () => {
    h.reads++
    return h.down ? { data: null, count: null, error: { message: 'offline' } } : { data: [], count: 0, error: null }
  }
  return {
    supabase: { from: () => b, auth: { getSession: async () => ({ data: { session: { user: { id: 'u' } } }, error: null }) } },
    isConfigured: true,
  }
})
vi.mock('../auth/AuthProvider', () => ({ useAuth: () => ({ status: h.auth, isRestoring: false }) }))
import { resetAscents, useEnsureAscentsLoaded } from './ascents'

const online = () => act(async () => void window.dispatchEvent(new Event('online')))
const front = () => act(async () => void document.dispatchEvent(new Event('visibilitychange')))

beforeEach(() => {
  resetAscents()
  Object.assign(h, { reads: 0, down: true, auth: 'signedInWithProfile' })
})

it('loads a logbook that failed to load again once online or back at the front, and only that one', async () => {
  const { result } = renderHook(() => useEnsureAscentsLoaded())
  await waitFor(() => expect(result.current.status).toBe('error'))
  await online()
  await waitFor(() => expect(h.reads).toBe(2))
  await waitFor(() => expect(result.current.status).toBe('error'))
  h.down = false
  await front()
  await waitFor(() => expect(result.current.status).toBe('loaded'))
  expect(h.reads).toBe(3)
  await online()
  await front()
  expect(h.reads).toBe(3)
})
