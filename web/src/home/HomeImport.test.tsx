// The import by login on Home: the real store and components over a fake database.

import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const h = vi.hoisted(() => ({
  sealer: {
    configured: true,
    keyId: 'key-1',
    seal: async (jobId: string) => ({ ok: true, sealed: `sealed-${jobId}`, keyId: 'key-1' }),
  },
  configured: true,
  navigate: vi.fn(),
}))
vi.mock('../supabase/client', async () => (await import('../logbook/loginImport/testDatabase')).fakeClientModule)
vi.mock('../logbook/loginImport/seal', () => ({
  SEAL_USERNAME_MAX: 254,
  SEAL_PASSWORD_MAX: 128,
  loginSealer: h.sealer,
}))
vi.mock('@tanstack/react-router', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  useNavigate: () => h.navigate,
}))
vi.mock('../logbook/loginImport/useLoginImport', async (orig) => {
  const real = (await orig()) as typeof import('../logbook/loginImport/useLoginImport')
  return { ...real, useLoginImport: () => ({ ...real.useLoginImport(), configured: h.configured }) }
})

import { refreshLoginImport, syncLoginImportIdentity, type ImportOverview } from '../logbook/loginImport/loginImportStore'
import { callsTo, db, job, overview, resetDatabase, succeeded } from '../logbook/loginImport/testDatabase'
import { HomeImport as View } from './HomeImport'
import { useHomeImport } from './useHomeImport'

function HomeImport() {
  return <View view={useHomeImport()} />
}

const banner = () => screen.queryByRole('region', { name: 'Import from MoonBoard' })
const HEADLINE = 'Your MoonBoard climbs are on the way'

async function serve(next: ImportOverview | null) {
  db.overview = next
  await act(() => refreshLoginImport())
}
async function show(first: ImportOverview | null) {
  const utils = render(<HomeImport />)
  act(() => syncLoginImportIdentity('user-1'))
  await serve(first)
  return utils
}
async function openForm() {
  fireEvent.click(within(banner()!).getByRole('button', { name: 'Import' }))
  return screen.findByRole('dialog', { name: 'Import with your MoonBoard login' })
}
async function send() {
  const dialog = within(await openForm())
  fireEvent.change(dialog.getByLabelText('MoonBoard username or email'), { target: { value: 'climber' } })
  fireEvent.change(dialog.getByLabelText('MoonBoard password'), { target: { value: 'hunter2' } })
  fireEvent.click(dialog.getByRole('button', { name: 'Import' }))
}
const sheetGone = () => waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())

beforeEach(() => {
  vi.spyOn(window.history, 'back').mockImplementation(() => {})
  resetDatabase()
  localStorage.clear()
  h.configured = true
  h.navigate.mockClear()
})
afterEach(() => {
  act(() => syncLoginImportIdentity(null))
  cleanup()
  vi.restoreAllMocks()
  window.history.replaceState({}, '')
})

describe('the banner', () => {
  it.each([
    ['it is not open to', overview({ available: false })],
    ['we know nothing about yet', null],
    ['has imported', overview({ past_imports: [succeeded] })],
    ['has sending paused', overview({ paused_until: '2026-12-24T10:00:00Z' })],
    ['has sent too many', overview({ too_many_until: '2026-12-24T10:00:00Z' })],
  ])('is not there for someone %s', async (_name, first) => {
    await show(first)
    expect(banner()).toBeNull()
  })

  it('is not there in a build that cannot lock a login', async () => {
    h.configured = false
    await show(overview())
    expect(banner()).toBeNull()
  })

  it('goes away on sign-out', async () => {
    await show(overview())
    expect(banner()).not.toBeNull()
    act(() => syncLoginImportIdentity(null))
    expect(banner()).toBeNull()
  })

  it('stays away after the X, but a request still shows', async () => {
    const { unmount } = await show(overview())
    fireEvent.click(screen.getByRole('button', { name: 'Dismiss import banner' }))
    expect(banner()).toBeNull()
    unmount()
    render(<HomeImport />)
    expect(banner()).toBeNull()
    await serve(overview({ open_job: job() }))
    expect(screen.getByText(HEADLINE)).toBeInTheDocument()
  })
})

describe('importing from Home', () => {
  it('opens the form here, and closing it leaves the banner', async () => {
    await show(overview())
    const dialog = await openForm()
    expect(h.navigate).not.toHaveBeenCalled()
    fireEvent.keyDown(dialog, { key: 'Escape' })
    await sheetGone()
    expect(banner()).not.toBeNull()
  })

  it('sends, then the status takes the banner’s place and follows the stages', async () => {
    await show(overview())
    db.overview = overview({ open_job: job() })
    await send()
    await sheetGone()
    expect(callsTo('request_logbook_import')).toHaveLength(1)
    expect(banner()).toBeNull()
    expect(screen.getByText(HEADLINE)).toBeInTheDocument()
    expect(screen.getByText('Waiting to start')).toBeInTheDocument()
    await serve(overview({ open_job: job({ status: 'running', stage: 'reading' }) }))
    expect(screen.getByText('Reading your logbook')).toBeInTheDocument()
    expect(h.navigate).not.toHaveBeenCalled()
  })

  it('brings the banner back after a cancel', async () => {
    await show(overview({ open_job: job() }))
    db.overview = overview()
    fireEvent.click(screen.getByRole('button', { name: 'Cancel and delete my login' }))
    await waitFor(() => expect(banner()).not.toBeNull())
  })

  it('says why a send was refused, for this visit', async () => {
    db.handlers.request_logbook_import = () => {
      db.overview = overview({ available: false })
      return { data: { result: 'switched_off' }, error: null }
    }
    const { unmount } = await show(overview())
    await send()
    await sheetGone()
    const title = 'The login import is switched off right now'
    expect(screen.getByText(title)).toBeInTheDocument()
    unmount()
    render(<HomeImport />)
    expect(screen.queryByText(title)).toBeNull()
  })

  it.each([
    ['Your MoonBoard climbs are in', 'See the details', overview({ unseen: succeeded, past_imports: [succeeded] })],
    ['Your MoonBoard import didn’t run', 'See why', overview({ unseen: job({ status: 'failed' }) })],
  ])('tells how it ended in place of the status (%s)', async (title, action, ending) => {
    await show(overview({ open_job: job() }))
    await serve(ending)
    expect(screen.queryByText(HEADLINE)).toBeNull()
    expect(banner()).toBeNull()
    expect(screen.getByText(title)).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: action }))
    expect(h.navigate).toHaveBeenCalledWith({ to: '/logbook/import' })
  })
})
