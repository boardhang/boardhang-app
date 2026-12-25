// Deleting an account: the person's files go first, through the Storage API, and the account
// is only deleted once they are all gone.

import { act, cleanup, render } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'

const UID = 'user-1'

const m = vi.hoisted(() => {
  const state = {
    files: {} as Record<string, string[]>,
    calls: [] as string[],
    signedIn: true,
    listError: null as Error | null,
    removeError: null as Error | null,
    keepsFiles: false,
    rpcError: null as Error | null,
  }
  const client = {
    auth: {
      getSession: async () => ({
        data: { session: state.signedIn ? { user: { id: 'user-1' } } : null },
      }),
      onAuthStateChange: () => ({ data: { subscription: { unsubscribe: () => {} } } }),
      signOut: async () => {
        state.calls.push('signOut')
        return { error: null }
      },
    },
    storage: {
      from: (bucket: string) => ({
        list: async (folder: string, { limit }: { limit: number }) => {
          if (state.listError) return { data: null, error: state.listError }
          const names = (state.files[bucket] ?? [])
            .filter((path) => path.startsWith(`${folder}/`))
            .map((path) => ({ name: path.slice(folder.length + 1) }))
          return { data: names.slice(0, limit), error: null }
        },
        remove: async (paths: string[]) => {
          state.calls.push(`remove ${bucket} ${paths.length}`)
          if (state.removeError) return { data: null, error: state.removeError }
          if (state.keepsFiles) return { data: [], error: null }
          state.files[bucket] = state.files[bucket].filter((path) => !paths.includes(path))
          return { data: paths.map((name) => ({ name })), error: null }
        },
      }),
    },
    rpc: async (name: string) => {
      state.calls.push(name)
      return { error: state.rpcError }
    },
  }
  return { state, client }
})

vi.mock('../supabase/client', () => ({ supabase: m.client, isConfigured: true }))

import { AuthProvider, useAuth } from './AuthProvider'

let deleteAccount: () => Promise<void>

function Grab() {
  deleteAccount = useAuth().deleteAccount
  return null
}

beforeEach(async () => {
  Object.assign(m.state, {
    files: {},
    calls: [],
    signedIn: true,
    listError: null,
    removeError: null,
    keepsFiles: false,
    rpcError: null,
  })
  await act(async () => {
    render(
      <AuthProvider>
        <Grab />
      </AuthProvider>,
    )
  })
})

afterEach(cleanup)

it('deletes an account that has no files', async () => {
  await deleteAccount()
  expect(m.state.calls).toEqual(['delete_user', 'signOut'])
})

it('removes the files of both buckets before the account, and nobody else’s', async () => {
  m.state.files = {
    avatars: [`${UID}/a.webp`, 'user-2/b.webp'],
    'logbook-imports': [`${UID}/a.csv`, `${UID}/b.json`],
  }
  await deleteAccount()
  expect(m.state.calls).toEqual([
    'remove avatars 1',
    'remove logbook-imports 2',
    'delete_user',
    'signOut',
  ])
  expect(m.state.files).toEqual({ avatars: ['user-2/b.webp'], 'logbook-imports': [] })
})

it('removes more files than one page lists', async () => {
  m.state.files = { avatars: Array.from({ length: 130 }, (_, i) => `${UID}/${i}.webp`) }
  await deleteAccount()
  expect(m.state.calls).toEqual(['remove avatars 100', 'remove avatars 30', 'delete_user', 'signOut'])
})

it.each([
  ['listing the files fails', { listError: new Error('boom') }],
  ['removing a file fails', { removeError: new Error('boom') }],
  ['a file is kept without an error', { keepsFiles: true }],
])('keeps the account when %s', async (_, failure) => {
  m.state.files = { avatars: [`${UID}/a.webp`] }
  Object.assign(m.state, failure)
  await expect(deleteAccount()).rejects.toThrow()
  expect(m.state.calls).not.toContain('delete_user')
  expect(m.state.calls).not.toContain('signOut')
})

it('stays signed in when the account itself is not deleted', async () => {
  m.state.rpcError = new Error('boom')
  await expect(deleteAccount()).rejects.toThrow('boom')
  expect(m.state.calls).toEqual(['delete_user'])
})

it('does nothing without a session', async () => {
  m.state.signedIn = false
  await expect(deleteAccount()).rejects.toThrow('signed in')
  expect(m.state.calls).toEqual([])
})
