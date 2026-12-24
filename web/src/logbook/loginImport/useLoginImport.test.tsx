import { act, renderHook } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'

const h = vi.hoisted(() => ({
  available: false,
  latestEnding: null as null | { id: string },
  reads: 0,
  listening: [] as (string | null)[],
}))

vi.mock('../../supabase/client', () => ({
  supabase: {
    rpc: async () => {
      h.reads += 1
      return {
        data: {
          available: h.available,
          open_job: null,
          latest_ending: h.latestEnding,
          imported_count: 0,
          past_imports: [],
        },
        error: null,
      }
    },
  },
}))
vi.mock('./loginImportRealtime', () => ({
  useLoginImportRealtime: (userId: string | null) => h.listening.push(userId),
}))

import { syncLoginImportIdentity } from './loginImportStore'
import { useLoginImportLifecycle } from './useLoginImport'

beforeEach(() => {
  h.available = false
  h.latestEnding = null
  h.reads = 0
  h.listening = []
})
afterEach(() => act(() => syncLoginImportIdentity(null)))

async function mountSignedIn() {
  renderHook(() => useLoginImportLifecycle())
  expect(h.reads).toBe(0)
  await act(async () => syncLoginImportIdentity('user-1'))
}

it('reads the overview once someone is signed in, and does not listen for an account no import concerns', async () => {
  await mountSignedIn()
  expect(h.reads).toBe(1)
  expect(new Set(h.listening)).toEqual(new Set([null]))
})

it('listens when the import is available', async () => {
  h.available = true
  await mountSignedIn()
  expect(h.listening.at(-1)).toBe('user-1')
})

it('listens when there is a request on record though the import is not available', async () => {
  h.latestEnding = { id: 'job-1' }
  await mountSignedIn()
  expect(h.listening.at(-1)).toBe('user-1')
})
