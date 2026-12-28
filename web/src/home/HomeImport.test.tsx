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
  status: 'signedInWithProfile',
  navigate: vi.fn(),
}))
vi.mock('../supabase/client', async () => (await import('../logbook/loginImport/testDatabase')).fakeClientModule)
vi.mock('../auth/AuthProvider', () => ({ useAuth: () => ({ status: h.status }) }))
vi.mock('../auth/SignInDialog', () => ({
  SignInDialog: (p: { open: boolean; title: string; intro?: string; onOpenChange: (o: boolean) => void }) =>
    p.open ? (
      <div role="dialog" aria-label={p.title}>
        {p.intro}
        <button onClick={() => p.onOpenChange(false)}>Close sign-in</button>
      </div>
    ) : null,
}))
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
import { ImportTeaserRow } from '../logbook/loginImport/importTeaser'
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
  h.status = 'signedInWithProfile'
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

describe('when the day is full', () => {
  it('the banner says so and sends nobody to the form', async () => {
    await show(overview({ full: true }))
    expect(banner()).toHaveTextContent('Today’s imports are all taken. Check back tomorrow.')
    expect(within(banner()!).getByRole('button', { name: 'Full today' })).toBeDisabled()
  })

  it('says so when the last place went while they typed', async () => {
    db.handlers.request_logbook_import = () => {
      db.overview = overview({ full: true })
      return { data: { result: 'full' }, error: null }
    }
    await show(overview())
    await send()
    await sheetGone()
    expect(screen.getByText('Someone just took today’s last import')).toBeInTheDocument()
    await waitFor(() => expect(within(banner()!).getByRole('button', { name: 'Full today' })).toBeDisabled())
  })
})

describe('signing in to import', () => {
  const FORM = 'Import with your MoonBoard login'
  const teaser = () => screen.queryByRole('button', { name: /Import your MoonBoard logbook/ })
  function Page() {
    return (
      <>
        {h.status === 'signedOut' && <ImportTeaserRow />}
        <HomeImport />
      </>
    )
  }
  async function signedOut(answer: unknown) {
    h.status = 'signedOut'
    db.handlers.logbook_import_is_open = () => answer
    const utils = render(<Page />)
    await act(async () => {})
    return utils
  }
  const signIn = async ({ rerender }: { rerender: (ui: React.ReactNode) => void }, status: string, next: ImportOverview) => {
    h.status = status
    act(() => syncLoginImportIdentity('user-1'))
    rerender(<Page />)
    await serve(next)
  }

  it.each([
    ['closed', { data: false, error: null }],
    ['not known to the database', { data: null, error: { message: 'no such function' } }],
  ])('there is no teaser while the import is %s', async (_name, answer) => {
    await signedOut(answer)
    expect(teaser()).toBeNull()
  })

  it('keeps the last answer when the next one does not come', async () => {
    const { unmount } = await signedOut({ data: true, error: null })
    expect(teaser()).not.toBeNull()
    unmount()
    await signedOut({ data: null, error: { message: 'offline' } })
    expect(teaser()).not.toBeNull()
  })

  it('there is no teaser in a build that cannot lock a login', async () => {
    h.configured = false
    await signedOut({ data: true, error: null })
    expect(teaser()).toBeNull()
    expect(callsTo('logbook_import_is_open')).toHaveLength(0)
  })

  it('names both logins, then opens the form once there is a profile', async () => {
    const page = await signedOut({ data: true, error: null })
    fireEvent.click(teaser()!)
    expect(screen.getByRole('dialog', { name: 'First, your Boardhang account' })).toHaveTextContent('MoonBoard login')
    await signIn(page, 'signedInNoProfile', overview())
    expect(screen.queryByRole('dialog')).toBeNull()
    h.status = 'signedInWithProfile'
    page.rerender(<Page />)
    expect(await screen.findByRole('dialog', { name: FORM })).toBeInTheDocument()
  })

  it('opens no form after the sign-in was closed, or for a sign-in from elsewhere', async () => {
    const page = await signedOut({ data: true, error: null })
    fireEvent.click(teaser()!)
    fireEvent.click(screen.getByRole('button', { name: 'Close sign-in' }))
    await signIn(page, 'signedInWithProfile', overview())
    expect(banner()).not.toBeNull()
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('forgets the tap when the page is left', async () => {
    const page = await signedOut({ data: true, error: null })
    fireEvent.click(teaser()!)
    page.unmount()
    h.status = 'signedInWithProfile'
    await show(overview())
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('on a full day shows the banner that says so, and no form', async () => {
    const page = await signedOut({ data: true, error: null })
    fireEvent.click(teaser()!)
    await signIn(page, 'signedInWithProfile', overview({ full: true }))
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(banner()).toHaveTextContent('all taken')
    expect(h.navigate).not.toHaveBeenCalled()
  })

  it('goes to the import screen when nothing here says why there is no form', async () => {
    const page = await signedOut({ data: true, error: null })
    fireEvent.click(teaser()!)
    await signIn(page, 'signedInWithProfile', overview({ paused_until: '2027-01-01T10:00:00Z' }))
    expect(h.navigate).toHaveBeenCalledWith({ to: '/logbook/import' })
  })
})
