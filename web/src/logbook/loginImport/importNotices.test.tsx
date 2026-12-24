// What the import by login shows outside its own screen: the card and the banner on the
// logbook, and the removal in Settings. Real routes and store over a fake database.

import { act, cleanup, fireEvent, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

vi.mock('../../supabase/client', async () => (await import('./testDatabase')).fakeClientModule)

import { activateBoard, addBoard } from '../../board/boardStore'
import { renderWithRouter } from '../../test/renderWithRouter'
import { resetAscents } from '../ascents'
import { refreshLoginImport, syncLoginImportIdentity, type ImportOverview } from './loginImportStore'
import { callsTo, db, job, overview, resetDatabase, succeeded } from './testDatabase'

const BOARD = 7
const ascent = {
  id: 'a1',
  date: '2026-12-20T12:00:00Z',
  source_catalog_id: null,
  user_problem_id: null,
  problem_name: 'Test Problem',
  problem_grade: '6A',
  voted_grade: '6A',
  tries: 1,
  stars: 0,
  comment: '',
  sent: true,
  board_layout_id: BOARD,
}

const IN = 'Your MoonBoard climbs are in'
const DIDNT_RUN = 'Your MoonBoard import didn’t run'
const BANNER = 'Climbed on the MoonBoard app before?'

async function open(path: string, first: ImportOverview) {
  db.overview = first
  const utils = renderWithRouter(path)
  if (db.session) await waitFor(() => expect(callsTo('logbook_import_overview')).not.toHaveLength(0))
  await screen.findByRole('heading', { name: path === '/settings' ? 'Settings' : 'Logbook' })
  await act(async () => {})
  return utils
}

beforeEach(() => {
  resetDatabase()
  localStorage.clear()
  vi.spyOn(window.history, 'back').mockImplementation(() => {})
  addBoard(BOARD)
  activateBoard(BOARD)
  db.tables.ascents = [ascent]
})
afterEach(() => {
  act(() => {
    syncLoginImportIdentity(null)
    resetAscents()
  })
  cleanup()
  vi.restoreAllMocks()
  window.history.replaceState({}, '')
})

describe('the card on the logbook', () => {
  it.each([
    ['a logbook with climbs', [ascent], 'Test Problem'],
    ['an empty logbook', [], /switch boards|import from moonboard/i],
  ])('says the climbs are in, on %s', async (_name, rows, alsoThere) => {
    db.tables.ascents = rows
    await open('/logbook', overview({ unseen: succeeded }))
    expect(await screen.findByText(IN)).toBeInTheDocument()
    expect(
      screen.getByText('1,104 added. 17 are waiting for problems Boardhang doesn’t have yet.'),
    ).toBeInTheDocument()
    expect((await screen.findAllByText(alsoThere)).length).toBeGreaterThan(0)
  })

  it.each(['failed', 'expired', 'canceled'] as const)(
    'says an import that ended as %s didn’t run, whether or not the import is still available',
    async (status) => {
      await open('/logbook', overview({ available: false, unseen: job({ status }) }))
      expect(await screen.findByText(DIDNT_RUN)).toBeInTheDocument()
    },
  )

  it('is not there for an ending that was seen, as a cancel by the person is', async () => {
    const canceled = job({ status: 'canceled', seen: true })
    await open('/logbook', overview({ latest_ending: canceled }))
    expect(screen.queryByText(DIDNT_RUN)).toBeNull()
  })

  it('is not there for a signed-out visitor', async () => {
    db.session = null
    await open('/logbook', overview({ unseen: succeeded }))
    expect(screen.queryByText(IN)).toBeNull()
  })

  it('goes away with the X, which marks the import seen once', async () => {
    await open('/logbook', overview({ unseen: succeeded }))
    fireEvent.click(await screen.findByRole('button', { name: 'Dismiss import notice' }))
    expect(screen.queryByText(IN)).toBeNull()
    await waitFor(() => expect(callsTo('logbook_import_mark_seen')).toHaveLength(1))
    expect(callsTo('logbook_import_mark_seen')[0].args).toEqual({ p_job_id: 'job-1' })
  })

  it('appears without a reload, inside a live region', async () => {
    await open('/logbook', overview({ open_job: job({ status: 'running', stage: 'saving' }) }))
    expect(screen.queryByText(IN)).toBeNull()
    db.overview = overview({ unseen: succeeded })
    await act(() => refreshLoginImport())
    expect(screen.getByText(IN).closest('[role="status"]')).not.toBeNull()
  })

  it.each([
    ['See the details', succeeded, 'dialog'],
    ['See why', job({ status: 'canceled' }), 'note'],
  ])('leads to the explanation (%s), even when the import has been switched off', async (button, unseen, shown) => {
    await open('/logbook', overview({ available: false, unseen }))
    // As the database does: once marked, the ending is no longer in the overview.
    db.handlers.logbook_import_mark_seen = () => {
      db.overview = overview({ available: false })
      return { data: null, error: null }
    }
    fireEvent.click(await screen.findByRole('button', { name: button }))
    if (shown === 'dialog') expect(await screen.findByRole('dialog', { name: IN })).toBeInTheDocument()
    else expect(await screen.findByText('We canceled your import')).toBeInTheDocument()
    await waitFor(() => expect(callsTo('logbook_import_mark_seen')).toHaveLength(1))
  })
})

describe('the import banner on the logbook', () => {
  it('stays for someone who has not imported', async () => {
    await open('/logbook', overview())
    expect(await screen.findByText(BANNER)).toBeInTheDocument()
  })

  it('is gone for someone who has', async () => {
    await open('/logbook', overview({ past_imports: [succeeded], imported_count: 3 }))
    expect(await screen.findByText('Test Problem')).toBeInTheDocument()
    expect(screen.queryByText(BANNER)).toBeNull()
  })
})

describe('the removal in Settings', () => {
  const name = /^Remove imported climbs/

  it('is not there without imported climbs', async () => {
    await open('/settings', overview())
    expect(screen.queryByRole('button', { name })).toBeNull()
  })

  it('asks the same question with the same counts', async () => {
    await open('/settings', overview({ imported_count: 1104, waiting_count: 17 }))
    fireEvent.click(await screen.findByRole('button', { name }))
    const dialog = await screen.findByRole('dialog', { name: 'Remove imported climbs?' })
    expect(within(dialog).getByText(/removes 1,104 imported climbs and the 17 still waiting/)).toBeInTheDocument()
    db.overview = overview()
    fireEvent.click(within(dialog).getByRole('button', { name: 'Remove' }))
    await waitFor(() => expect(callsTo('remove_imported_climbs')).toHaveLength(1))
    await waitFor(() => expect(screen.queryByRole('button', { name })).toBeNull())
  })

  it('does not ask the next account the question left open', async () => {
    await open('/settings', overview({ imported_count: 3 }))
    fireEvent.click(await screen.findByRole('button', { name }))
    await screen.findByRole('dialog')
    act(() => syncLoginImportIdentity('user-2'))
    await act(() => refreshLoginImport())
    expect(await screen.findByRole('button', { name })).toBeInTheDocument()
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('is off while a request is open', async () => {
    await open('/settings', overview({ imported_count: 3, open_job: job() }))
    const button = await screen.findByRole('button', { name })
    expect(button).toBeDisabled()
    expect(button).toHaveTextContent('Not while an import is running')
  })
})
