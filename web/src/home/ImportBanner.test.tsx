// The banner on Home for the import by login, with the real store over a fake database.

import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const h = vi.hoisted(() => ({ configured: true, navigate: vi.fn() }))
vi.mock('../supabase/client', async () => (await import('../logbook/loginImport/testDatabase')).fakeClientModule)
vi.mock('@tanstack/react-router', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  useNavigate: () => h.navigate,
}))
vi.mock('../logbook/loginImport/useLoginImport', async (orig) => {
  const real = (await orig()) as typeof import('../logbook/loginImport/useLoginImport')
  return { ...real, useLoginImport: () => ({ ...real.useLoginImport(), configured: h.configured }) }
})

import { refreshLoginImport, syncLoginImportIdentity, type ImportOverview } from '../logbook/loginImport/loginImportStore'
import { db, job, overview, resetDatabase, succeeded } from '../logbook/loginImport/testDatabase'
import { ImportBanner } from './ImportBanner'

const OPEN = { name: 'Import' }

async function show(first: ImportOverview | null) {
  db.overview = first
  const utils = render(<ImportBanner />)
  await act(async () => {
    syncLoginImportIdentity('user-1')
    await refreshLoginImport()
  })
  return utils
}

beforeEach(() => {
  resetDatabase()
  localStorage.clear()
  h.configured = true
  h.navigate.mockClear()
})
afterEach(() => {
  act(() => syncLoginImportIdentity(null))
  cleanup()
})

describe('ImportBanner', () => {
  it('leads someone the import is open to to the import screen', async () => {
    await show(overview())
    fireEvent.click(screen.getByRole('button', OPEN))
    expect(h.navigate).toHaveBeenCalledWith({ to: '/logbook/import' })
  })

  it.each([
    ['it is not open to', overview({ available: false })],
    ['we know nothing about yet', null],
    ['has imported', overview({ past_imports: [succeeded] })],
    ['has a request open', overview({ open_job: job() })],
    ['has sending paused', overview({ paused_until: '2026-12-24T10:00:00Z' })],
    ['has sent too many', overview({ too_many_until: '2026-12-24T10:00:00Z' })],
  ])('is not there for someone %s', async (_name, first) => {
    await show(first)
    expect(screen.queryByRole('button', OPEN)).toBeNull()
  })

  it('is not there in a build that cannot lock a login', async () => {
    h.configured = false
    await show(overview())
    expect(screen.queryByRole('button', OPEN)).toBeNull()
  })

  it('goes away on sign-out', async () => {
    await show(overview())
    act(() => syncLoginImportIdentity(null))
    expect(screen.queryByRole('button', OPEN)).toBeNull()
  })

  it('stays away after the X, without opening the import', async () => {
    const { unmount } = await show(overview())
    fireEvent.click(screen.getByRole('button', { name: 'Dismiss import banner' }))
    expect(screen.queryByRole('button', OPEN)).toBeNull()
    expect(h.navigate).not.toHaveBeenCalled()
    unmount()
    render(<ImportBanner />)
    expect(screen.queryByRole('button', OPEN)).toBeNull()
  })
})
