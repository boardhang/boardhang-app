// The import screen end to end: the real route, store and components over a fake database.

import { act, cleanup, fireEvent, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const h = vi.hoisted(() => ({
  sealer: { configured: true, keyId: 'key-1', seal: null as unknown },
  toasts: [] as string[],
}))

vi.mock('../../supabase/client', async () => (await import('./testDatabase')).fakeClientModule)
vi.mock('./seal', () => ({ SEAL_USERNAME_MAX: 254, SEAL_PASSWORD_MAX: 128, loginSealer: h.sealer }))
vi.mock('sonner', async (original) => ({
  ...(await original<typeof import('sonner')>()),
  toast: (message: string) => h.toasts.push(message),
}))

import { renderWithRouter } from '../../test/renderWithRouter'
import {
  getLoginImportState,
  refreshLoginImport,
  syncLoginImportIdentity,
  type ImportJob,
  type ImportOverview,
} from './loginImportStore'
import { callsTo, db, job, overview, resetDatabase, succeeded } from './testDatabase'

/** What the database says from now on; with the screen open, also read it. */
async function serve(next: ImportOverview | null) {
  db.overview = next
  await act(() => refreshLoginImport())
}
function open(first: ImportOverview | null, path = '/logbook/import') {
  db.overview = first
  return renderWithRouter(path)
}
const row = (name: RegExp) => screen.findByRole('button', { name })
const fields = () => ({
  username: screen.getByLabelText<HTMLInputElement>('MoonBoard username or email'),
  password: screen.getByLabelText<HTMLInputElement>('MoonBoard password'),
})
async function openForm() {
  fireEvent.click(await row(/^Import (again )?with your MoonBoard login/))
  await screen.findByRole('dialog')
}
function fill() {
  fireEvent.change(fields().username, { target: { value: 'climber' } })
  fireEvent.change(fields().password, { target: { value: 'hunter2' } })
}
const importButton = () =>
  within(screen.getByRole('dialog')).getByRole('button', { name: /^(Import|Sending…)$/ })
/** The back gesture, as the open sheet hears it. */
const goBack = () =>
  act(() => {
    window.history.replaceState({}, '')
    window.dispatchEvent(new PopStateEvent('popstate'))
  })
const sheetGone = () => waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
async function todaysScreen() {
  expect(await screen.findByRole('tab', { name: 'Request' })).toBeInTheDocument()
  expect(screen.queryByText('Request your data from Moon')).toBeNull()
}

beforeEach(() => {
  // jsdom goes back asynchronously, which would fire a popstate in a later test (see
  // useHistoryBackClose.test.ts).
  vi.spyOn(window.history, 'back').mockImplementation(() => {})
  resetDatabase()
  h.toasts = []
  h.sealer.configured = true
  h.sealer.seal = async (jobId: string) => ({ ok: true, sealed: `sealed-${jobId}`, keyId: 'key-1' })
})
afterEach(() => {
  act(() => syncLoginImportIdentity(null))
  cleanup()
  vi.restoreAllMocks()
  window.history.replaceState({}, '')
})

describe('who sees what', () => {
  it("shows today's screen to someone signed out, without a read", async () => {
    db.session = null
    open(overview())
    await todaysScreen()
    expect(callsTo('logbook_import_overview')).toHaveLength(0)
  })

  it("shows today's screen when the import is not available", async () => {
    open(overview({ available: false }))
    await todaysScreen()
  })

  it('shows the header alone until the first read is in', async () => {
    let answer: (a: unknown) => void = () => {}
    db.handlers.logbook_import_overview = () => new Promise((r) => (answer = r))
    open(null)
    expect(await screen.findByRole('heading', { name: 'Import from MoonBoard' })).toBeInTheDocument()
    await waitFor(() => expect(callsTo('logbook_import_overview').length).toBeGreaterThan(0))
    expect(screen.queryByRole('tab')).toBeNull()
    await act(async () => answer({ data: overview(), error: null }))
    expect(await row(/^Import with/)).toBeEnabled()
  })

  it("falls back to today's screen when the first read fails, and shows the request once one succeeds", async () => {
    open(null)
    await todaysScreen()
    await serve(overview({ available: false, open_job: job() }))
    expect(screen.getByText('Waiting to start')).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Cancel and delete my login' })).toBeEnabled()
  })

  it.each([
    ['imported climbs', { imported_count: 5 }],
    ['only waiting climbs', { waiting_count: 5 }],
  ])('keeps the list, with the login row off, for someone with %s', async (_name, counts) => {
    open(overview({ available: false, ...counts }))
    const login = await row(/^Import again/)
    expect(login).toBeDisabled()
    expect(login).toHaveTextContent('Not available right now')
    expect(await row(/^Remove imported climbs/)).toBeEnabled()
    fireEvent.click(await row(/^Request your data/))
    expect(await screen.findByRole('tab', { name: 'Request' })).toBeInTheDocument()
  })

  it('offers a first import, and the way without a login', async () => {
    const { history } = open(overview())
    expect(await row(/^Import with/)).toHaveTextContent('Signs in once')
    fireEvent.click(await row(/^Request your data/))
    expect(await screen.findByRole('tab', { name: 'Upload' })).toBeInTheDocument()
    act(() => history.back())
    expect(await row(/^Import with/)).toBeInTheDocument()
  })

  it('opens the upload tab from a link to it', async () => {
    open(overview(), '/logbook/import?tab=upload')
    expect(await screen.findByRole('tab', { name: 'Upload' })).toBeInTheDocument()
  })

  it('stays on the request-and-upload screen from that link to its other tab', async () => {
    open(overview(), '/logbook/import?tab=upload')
    const tab = await screen.findByRole('tab', { name: 'Request' })
    fireEvent.mouseDown(tab)
    fireEvent.click(tab)
    await waitFor(() => expect(screen.getByRole('tab', { name: 'Request' })).toHaveAttribute('aria-selected', 'true'))
    expect(screen.queryByText('Request your data from Moon')).toBeNull()
  })

  it("does not wait long for a slow first read before it shows today's screen", async () => {
    db.handlers.logbook_import_overview = () => new Promise(() => {})
    open(null)
    expect(await screen.findByRole('tab', { name: 'Request' }, { timeout: 4000 })).toBeInTheDocument()
  })

  it('starts over for another account', async () => {
    open(overview())
    await openForm()
    fill()
    db.overview = overview({ available: false })
    act(() => syncLoginImportIdentity('user-2'))
    await act(() => refreshLoginImport())
    await todaysScreen()
    expect(screen.queryByRole('dialog')).toBeNull()
    await serve(overview())
    await openForm()
    expect(fields().username.value + fields().password.value).toBe('')
  })
})

describe('the form', () => {
  it('needs both fields', async () => {
    open(overview())
    await openForm()
    expect(importButton()).toBeDisabled()
    fireEvent.change(fields().username, { target: { value: 'climber' } })
    expect(importButton()).toBeDisabled()
    fireEvent.change(fields().password, { target: { value: 'hunter2' } })
    expect(importButton()).toBeEnabled()
  })

  it('does not send a password shorter than MoonBoard takes, and says why', async () => {
    open(overview())
    await openForm()
    const hint = () => screen.queryByText('MoonBoard passwords have at least 5 characters.')
    fireEvent.change(fields().username, { target: { value: 'climber' } })
    expect(hint()).toBeNull()
    fireEvent.change(fields().password, { target: { value: 'hunt' } })
    expect(hint()).toBeInTheDocument()
    expect(importButton()).toBeDisabled()
    fireEvent.submit(importButton().closest('form')!)
    expect(callsTo('request_logbook_import')).toHaveLength(0)
    fireEvent.change(fields().password, { target: { value: 'hunte' } })
    expect(hint()).toBeNull()
    expect(importButton()).toBeEnabled()
  })

  it('does not invite the browser to fill in or show the password', async () => {
    open(overview())
    await openForm()
    expect(fields().username).toHaveAttribute('autocomplete', 'off')
    expect(fields().password).toHaveAttribute('autocomplete', 'off')
    expect(fields().password).toHaveAttribute('type', 'password')
  })

  it('opens the details, the endorsement last', async () => {
    open(overview())
    await openForm()
    expect(screen.queryByText(/lock a MoonBoard account for a while/)).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: 'Read the details' }))
    const points = within(screen.getByRole('dialog')).getAllByRole('listitem')
    expect(points).toHaveLength(5)
    expect(points[1]).toHaveTextContent('Three wrong passwords lock a MoonBoard account')
    expect(points[4]).toHaveTextContent('Moon could block this, or lock your account.')
  })

  it('sends once, empties the fields, closes, and shows the request', async () => {
    let answer: (a: unknown) => void = () => {}
    db.handlers.request_logbook_import = () => new Promise((r) => (answer = r))
    open(overview())
    await openForm()
    fill()
    fireEvent.click(importButton())
    expect(fields().username.value + fields().password.value).toBe('')
    await waitFor(() => expect(callsTo('request_logbook_import')).toHaveLength(1))
    expect(importButton()).toHaveTextContent('Sending…')
    expect(importButton()).toBeDisabled()
    fireEvent.click(importButton())
    db.overview = overview({ open_job: job() })
    await act(async () => answer({ data: { result: 'ok' }, error: null }))
    await sheetGone()
    expect(callsTo('request_logbook_import')).toHaveLength(1)
    expect(JSON.stringify(db.calls)).not.toContain('hunter2')
    expect(screen.getByText('Your MoonBoard climbs are on the way')).toBeInTheDocument()
  })

  it('stays open with a retry when the call gets no answer', async () => {
    db.handlers.request_logbook_import = () => ({ data: null, error: { message: 'down' } })
    open(overview())
    await openForm()
    fill()
    fireEvent.click(importButton())
    expect(await screen.findByText('Couldn’t send. Try again.')).toBeInTheDocument()
    expect(fields().password.value).toBe('')
    db.handlers.request_logbook_import = () => ({ data: { result: 'ok' }, error: null })
    db.overview = overview({ open_job: job() })
    fireEvent.click(screen.getByRole('button', { name: 'Retry' }))
    await sheetGone()
    const [first, second] = callsTo('request_logbook_import')
    expect(second.args).toEqual(first.args)
  })

  it.each([
    ['Escape', () => void fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })],
    ['Back', () => goBack()],
  ])('closes only the sheet with %s, and is empty when opened again', async (_name, close) => {
    open(overview())
    await openForm()
    fill()
    close()
    await sheetGone()
    expect(await row(/^Import with/)).toBeInTheDocument()
    await openForm()
    expect(fields().username.value + fields().password.value).toBe('')
  })

  it.each([
    ['Escape', () => void fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })],
    ['Back', () => goBack()],
  ])('drops the retry when closed with %s', async (_name, close) => {
    db.handlers.request_logbook_import = () => ({ data: null, error: { message: 'down' } })
    open(overview())
    await openForm()
    fill()
    fireEvent.click(importButton())
    await screen.findByRole('button', { name: 'Retry' })
    close()
    await sheetGone()
    await openForm()
    expect(screen.queryByRole('button', { name: 'Retry' })).toBeNull()
    expect(getLoginImportState().send).toEqual({ phase: 'idle' })
  })

  it('closes when a request without an answer turns out to have arrived', async () => {
    db.handlers.request_logbook_import = () => ({ data: null, error: { message: 'down' } })
    open(overview())
    await openForm()
    fill()
    fireEvent.click(importButton())
    await screen.findByRole('button', { name: 'Retry' })
    const id = callsTo('request_logbook_import')[0].args?.p_job_id as string
    await serve(overview({ open_job: job({ id }) }))
    await sheetGone()
    expect(screen.getByText('Waiting to start')).toBeInTheDocument()
  })

  it.each([
    ['switched_off', 'The login import is switched off right now'],
    ['update_app', 'Reload Boardhang and try again'],
  ])('closes and says why when the request is refused (%s)', async (result, title) => {
    db.handlers.request_logbook_import = () => {
      if (result === 'switched_off') db.overview = overview({ available: false })
      return { data: { result }, error: null }
    }
    open(overview())
    await openForm()
    fill()
    fireEvent.click(importButton())
    await sheetGone()
    expect(await screen.findByText(title)).toBeInTheDocument()
    if (result === 'switched_off') expect(await row(/^Import with/)).toBeDisabled()
  })
})

describe('while a request is open', () => {
  it('can be canceled while it waits', async () => {
    open(overview({ open_job: job() }))
    expect(await screen.findByText('Waiting to start')).toBeInTheDocument()
    expect(screen.getByText(/sometimes up to a day/)).toBeInTheDocument()
    db.overview = overview()
    fireEvent.click(screen.getByRole('button', { name: 'Cancel and delete my login' }))
    expect(await row(/^Import with/)).toBeEnabled()
    expect(h.toasts).toContain('Import canceled. Your login is deleted.')
  })

  it('shows each stage, announces it, and can no longer be canceled', async () => {
    open(overview({ open_job: job({ status: 'running', stage: 'signing_in' }) }))
    expect(await screen.findByText('Signing in to MoonBoard')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: /^Cancel/ })).toBeNull()
    const region = screen.getAllByRole('status').find((r) => r.textContent?.includes('Signing in'))
    await serve(overview({ open_job: job({ status: 'running', stage: 'reading' }) }))
    expect(screen.getByText('Reading your logbook')).toBeInTheDocument()
    expect(region).toHaveTextContent('Reading your logbook')
    await serve(overview({ open_job: job({ status: 'running', stage: 'saving' }) }))
    expect(screen.getByText('Saving your ascents')).toBeInTheDocument()
  })

  it('does not offer the removal', async () => {
    open(overview({ open_job: job(), imported_count: 3 }))
    const remove = await row(/^Remove imported climbs/)
    expect(remove).toBeDisabled()
    expect(remove).toHaveTextContent('Not while an import is running')
  })
})

describe('endings', () => {
  const soon = new Date(Date.now() + 60_000).toISOString()
  const ended = (over: Partial<ImportJob>) => ({ unseen: job(over), latest_ending: job(over) })

  it.each([
    ['rejected', 'MoonBoard said your username or password is wrong', true, ended({ status: 'failed', code: 'login_rejected' })],
    ['unclear', 'We couldn’t tell if the sign-in worked', true, ended({ status: 'failed', code: 'login_unclear' })],
    ['our side', 'Something went wrong on our side', true, ended({ status: 'failed', code: 'service_error' })],
    ['expired', 'Your import didn’t run within 24 hours', true, ended({ status: 'expired' })],
    ['canceled by the service', 'We canceled your import', false, { available: false, ...ended({ status: 'canceled' }) }],
    ['paused', /^Sending is paused until \w+, \d\d:\d\d$/, false, { paused_until: soon, ...ended({ status: 'failed', code: 'login_rejected' }) }],
    ['5 in 24 hours', 'That’s 5 imports in 24 hours', false, { too_many_until: soon }],
  ])('explains: %s', async (_name, title, canSend, over) => {
    open(overview(over as Partial<ImportOverview>))
    expect(await screen.findByText(title)).toBeInTheDocument()
    const login = await row(/^Import with/)
    if (canSend) expect(login).toBeEnabled()
    else expect(login).toBeDisabled()
    if (_name === 'paused') expect(screen.queryByText(/username or password is wrong/)).toBeNull()
  })

  it('marks the ending seen, and keeps it on screen for this visit only', async () => {
    const failed = job({ status: 'failed', code: 'service_error' })
    db.handlers.logbook_import_mark_seen = () => {
      db.overview = overview({ available: false, latest_ending: failed })
      return { data: null, error: null }
    }
    const { router } = open(overview({ available: false, unseen: failed }))
    expect(await screen.findByText('Something went wrong on our side')).toBeInTheDocument()
    await waitFor(() => expect(callsTo('logbook_import_mark_seen')).toHaveLength(1))
    await serve(db.overview as ImportOverview)
    expect(screen.getByText('Something went wrong on our side')).toBeInTheDocument()
    await act(() => router.navigate({ to: '/settings' }))
    await act(() => router.navigate({ to: '/logbook/import' }))
    await todaysScreen()
  })
})

describe('an ending that must not get lost', () => {
  const failed = job({ status: 'failed', code: 'service_error' })
  const WHY = 'Something went wrong on our side'
  const seenBy = () => {
    db.handlers.logbook_import_mark_seen = () => {
      db.overview = overview({ latest_ending: failed })
      return { data: null, error: null }
    }
  }

  it('is still there after a look at the way without a login', async () => {
    seenBy()
    const { history } = open(overview({ unseen: failed }))
    expect(await screen.findByText(WHY)).toBeInTheDocument()
    await serve(overview({ latest_ending: failed }))
    fireEvent.click(await row(/^Request your data/))
    await screen.findByRole('tab', { name: 'Upload' })
    act(() => history.back())
    expect(await screen.findByText(WHY)).toBeInTheDocument()
  })

  it('is told after a refusal because of the request that then ends', async () => {
    seenBy()
    db.handlers.request_logbook_import = () => ({ data: { result: 'open_request' }, error: null })
    open(overview())
    await openForm()
    fill()
    fireEvent.click(importButton())
    await sheetGone()
    await serve(overview({ unseen: failed }))
    expect(await screen.findByText(WHY)).toBeInTheDocument()
  })

  it('is not marked seen until the app is in front', async () => {
    seenBy()
    const visibility = vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('hidden')
    open(overview({ unseen: failed }))
    expect(await screen.findByText(WHY)).toBeInTheDocument()
    await act(async () => {})
    expect(callsTo('logbook_import_mark_seen')).toHaveLength(0)
    visibility.mockReturnValue('visible')
    act(() => void document.dispatchEvent(new Event('visibilitychange')))
    await waitFor(() => expect(callsTo('logbook_import_mark_seen')).toHaveLength(1))
  })
})

describe('the result', () => {
  it('closes with Back, and the list stays', async () => {
    open(overview({ unseen: succeeded, imported_count: 3, past_imports: [succeeded] }))
    await screen.findByRole('dialog', { name: 'Your MoonBoard climbs are in' })
    goBack()
    await sheetGone()
    expect(await row(/^Import again/)).toBeInTheDocument()
  })

  it('leads to the logbook in place of its own history entry', async () => {
    const { router, history } = open(overview({ unseen: succeeded, imported_count: 3, past_imports: [succeeded] }))
    const entries = history.length
    fireEvent.click(await screen.findByRole('button', { name: 'See your logbook' }))
    await waitFor(() => expect(router.state.location.pathname).toBe('/logbook'))
    expect(history.length).toBe(entries)
  })

  it('opens when the import succeeds, with the four counts, and only once', async () => {
    const { router } = open(overview({ open_job: job({ status: 'running', stage: 'saving' }) }))
    expect(await screen.findByText('Saving your ascents')).toBeInTheDocument()
    db.handlers.logbook_import_mark_seen = () => {
      db.overview = overview({ imported_count: 1104, waiting_count: 17, past_imports: [succeeded] })
      return { data: null, error: null }
    }
    await serve(overview({ unseen: succeeded, imported_count: 1104, waiting_count: 17, past_imports: [succeeded] }))
    const sheet = await screen.findByRole('dialog', { name: 'Your MoonBoard climbs are in' })
    expect(within(sheet).getAllByRole('definition').map((d) => d.textContent)).toEqual(['1,104', '62', '17', '1'])
    fireEvent.keyDown(sheet, { key: 'Escape' })
    await sheetGone()
    await act(() => router.navigate({ to: '/settings' }))
    await act(() => router.navigate({ to: '/logbook/import' }))
    expect(await row(/^Import again/)).toBeEnabled()
    expect(screen.queryByRole('dialog')).toBeNull()
  })
})

describe('imported climbs', () => {
  const removed = job({
    id: 'job-0',
    status: 'succeeded',
    finished_at: '2026-11-03T12:00:00Z',
    removed_at: '2026-11-05T12:00:00Z',
    counts: { added: 1071, already_there: 0, waiting: 19, left_out: 0 },
  })
  const withImports = overview({ imported_count: 1104, waiting_count: 17, past_imports: [succeeded, removed] })

  it('lists the counts and every past import', async () => {
    open(withImports)
    expect(await row(/^1,104 in your logbook/)).toBeInTheDocument()
    expect(screen.getByText('17 waiting')).toBeInTheDocument()
    expect(screen.getByText('20 Dec 2026')).toBeInTheDocument()
    expect(screen.getByText('1,071 added, 19 waiting · removed 5 Nov 2026')).toBeInTheDocument()
  })

  it('removes only after the confirmation', async () => {
    open(withImports)
    fireEvent.click(await row(/^Remove imported climbs/))
    expect(await screen.findByText(/removes 1,104 imported climbs and the 17 still waiting/)).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Keep them' }))
    await sheetGone()
    expect(callsTo('remove_imported_climbs')).toHaveLength(0)

    fireEvent.click(await row(/^Remove imported climbs/))
    db.overview = overview({ past_imports: [removed] })
    fireEvent.click(await screen.findByRole('button', { name: 'Remove' }))
    await sheetGone()
    expect(callsTo('remove_imported_climbs')).toHaveLength(1)
    expect(h.toasts).toContain('1,104 imported climbs removed.')
    expect(screen.queryByText(/in your logbook$/)).toBeNull()
    expect(await row(/^Import with/)).toBeInTheDocument()
  })

  it('keeps the question open when the removal gets no answer', async () => {
    db.handlers.remove_imported_climbs = () => ({ data: null, error: { message: 'down' } })
    open(withImports)
    fireEvent.click(await row(/^Remove imported climbs/))
    fireEvent.click(await screen.findByRole('button', { name: 'Remove' }))
    expect(await screen.findByText('Couldn’t remove them. Try again.')).toBeInTheDocument()
  })
})
