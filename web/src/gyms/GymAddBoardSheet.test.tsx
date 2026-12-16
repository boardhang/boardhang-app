import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { toast } from 'sonner'
import { addBoard, getActiveBoardId, getAddedBoardIds, getAngle, setAngle } from '../board/boardStore'
import { boardByLayoutId } from '../board/boards'
import { GYM_REPORTS_DEV_KEY } from './gymReports'
import { ensureGymsLoaded, GYMS_SAVED_KEY, resetGymsStore, useGyms, type Gym } from './gymsStore'

// ── The fake Supabase client ───────────────────────────────────────────────────────────
// Every test here goes through the real gymReports module and the real gym store; only
// the client under them is faked. `answer` is what `report_gym_setup` returns as `data`.
// With `hold` set, a call waits until the test lets it go; with `throws` set it fails.
// The table read fails, so the gym list is the copy a test saves on the device.
const h = vi.hoisted(() => ({
  answer: null as unknown,
  hold: null as Promise<void> | null,
  throws: null as Error | null,
  rpc: [] as { fn: string; args: Record<string, unknown> }[],
  session: { user: { id: 'user-1' } } as { user: { id: string } } | null,
  navigate: vi.fn(),
}))

vi.mock('../supabase/client', () => {
  const builder: Record<string, unknown> = {
    from: () => builder,
    select: () => builder,
    order: () => builder,
    abortSignal: () => builder,
    range: async () => ({ data: null, error: { message: 'no table', code: '42P01' } }),
    // As supabase-js has it: `rpc(…)` is a builder, sent once it is awaited.
    rpc: (fn: string, args: Record<string, unknown>) => ({
      abortSignal: async () => {
        h.rpc.push({ fn, args })
        if (h.hold) await h.hold
        if (h.throws) throw h.throws
        return { data: h.answer, error: null }
      },
    }),
    auth: { getSession: async () => ({ data: { session: h.session }, error: null }) },
  }
  return { supabase: builder, isConfigured: true }
})

vi.mock('sonner', () => ({
  toast: { success: vi.fn(), info: vi.fn(), error: vi.fn() },
}))
vi.mock('@tanstack/react-router', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  useNavigate: () => h.navigate,
}))
// Signed in: the gym sheet opens this sheet only for a signed-in climber
// (GymSheet.test.tsx has the signed-out way in).
vi.mock('../auth/AuthProvider', () => ({
  useAuth: () => ({ status: 'signedInWithProfile', isRestoring: false }),
}))
vi.mock('../auth/SignInDialog', () => ({ SignInDialog: () => null }))

import { GymSheet } from './GymSheet'

const M19 = { layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019' }
/** A confirmed gym that lists one board, a Masters 2019. */
const KARBIN: Gym = { id: 'gym-0002', name: 'Karbin', city: 'Stockholm', country: 'Sweden', lat: 59.34, lng: 18.05, boards: [M19] }
const OTHER: Gym = { ...KARBIN, id: 'gym-0003', name: 'Klätterverket', boards: [{ layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' }] }

/** The database's answer after it has read the gym: the gym's state and whole list. */
const entry = (layout_id: number, angle: number, state = 'confirmed') => ({ layout_id, angle, hold_sets: null, state })
const ADDED = { result: 'applied', state: 'confirmed', boards: [entry(4, 25, 'reported'), entry(5, 40)] }

/** The map page, cut down to what matters here: the gym's sheet, fed from the gym store. */
function Map({ gymId = KARBIN.id }: { gymId?: string }) {
  const { gyms } = useGyms()
  return <GymSheet gym={gyms.find((gym) => gym.id === gymId) ?? null} onClose={() => {}} />
}

const ACTION = 'Another board here? Add it'
const TITLE = 'Which board is also here?'
const NEEDS_BOARD = 'Choose a board to add.'
const NEEDS_ANGLE = 'Choose the angle to add it.'
const THANKS = 'Thanks. Other climbers can now find this board at Karbin.'

// `hidden`: while this sheet is open the gym sheet behind it is hidden from assistive tech.
const gymSheet = () => within(screen.getByRole('dialog', { name: 'Karbin', hidden: true }))
const action = () => gymSheet().getByRole('button', { name: ACTION, hidden: true })
const sheet = () => screen.queryByRole('dialog', { name: TITLE })
const boards = () => within(screen.getByRole('group', { name: 'The board to add' }))
const angles = () => within(screen.getByRole('group', { name: 'Its angle' }))
const offered = () =>
  boards()
    .getAllByRole('button')
    .map((b) => b.getAttribute('aria-label'))
const pressed = (group: ReturnType<typeof boards>) =>
  group
    .getAllByRole('button')
    .filter((b) => b.getAttribute('aria-pressed') === 'true')
    .map((b) => b.getAttribute('aria-label'))
const board = (name: string) => boards().getByRole('button', { name })
const angle = (name: string) => angles().getByRole('button', { name })
const send = () => screen.getByRole('button', { name: /^(Add to this gym|Adding)$/ })
/** The boards the gym's sheet shows, by the name on each box's button. */
const shownBoards = () =>
  gymSheet()
    .getAllByRole('button', { name: /^Open this board/, hidden: true })
    .map((b) => b.getAttribute('aria-label') ?? b.textContent)

/** Load the gym list from a saved copy, open the gym's sheet and tap the action. */
async function openSheet(gyms: Gym[] = [KARBIN, OTHER]) {
  localStorage.setItem(GYMS_SAVED_KEY, JSON.stringify({ v: 2, gyms }))
  render(<Map />)
  act(() => ensureGymsLoaded())
  await screen.findByRole('dialog', { name: 'Karbin' })
  fireEvent.click(screen.getByRole('button', { name: ACTION }))
  return within(await screen.findByRole('dialog', { name: TITLE }))
}

/** Pick the Masters 2017 at 25°: a board Karbin does not list. */
function pickMasters2017() {
  fireEvent.click(board('MoonBoard Masters 2017'))
  fireEvent.click(angle('25°'))
}

// history.back() is mocked: jsdom's real traversal is async and would fire stray popstates
// into later tests (see useHistoryBackClose.test.ts).
beforeEach(() => {
  localStorage.clear()
  localStorage.setItem(GYM_REPORTS_DEV_KEY, '1') // sending is off outside production without it
  window.dispatchEvent(new StorageEvent('storage')) // reset the boardStore snapshot
  resetGymsStore()
  h.answer = ADDED
  h.hold = null
  h.throws = null
  h.rpc = []
  h.session = { user: { id: 'user-1' } }
  h.navigate.mockClear()
  vi.mocked(toast.success).mockClear()
  vi.mocked(toast.info).mockClear()
  vi.spyOn(window.history, 'back').mockImplementation(() => {})
})
afterEach(() => {
  vi.restoreAllMocks()
  window.history.replaceState({}, '')
})

describe('adding a board to a gym from its sheet', () => {
  it('AE13: a signed-in climber adds a Masters 2017 at 25° to a gym listing a 2019, and their own boards stay as they were', async () => {
    // The climber already has a Masters 2017 in the app, at 40°.
    addBoard(4)
    setAngle(4, 40)
    const mine = boardByLayoutId(4)!
    const dialog = await openSheet()

    // Every board type but the one the gym lists.
    expect(screen.getByRole('dialog', { name: TITLE })).toHaveTextContent('Listed now: MoonBoard Masters 2019 at 40°')
    expect(offered()).toEqual([
      'Mini MoonBoard 2025',
      'Mini MoonBoard 2020',
      'MoonBoard 2024',
      'MoonBoard Masters 2017',
      'MoonBoard 2016',
    ])
    expect(dialog.queryByText(/listed now/i, { selector: 'button *' })).toBeNull()

    pickMasters2017()
    fireEvent.click(send())

    // One report, of that board and angle, with hold sets not known.
    await waitFor(() => expect(sheet()).toBeNull())
    expect(h.rpc).toHaveLength(1)
    expect(h.rpc[0].fn).toBe('report_gym_setup')
    expect(h.rpc[0].args).toEqual({
      p_gym_id: 'gym-0002',
      p_device_id: expect.stringMatching(/^[0-9a-f-]{36}$/),
      p_layout_id: 4,
      p_angle: 25,
      p_hold_sets: null,
    })
    expect(toast.success).toHaveBeenCalledWith(THANKS)

    // The gym lists both, the new one as a climber's report.
    expect(shownBoards()).toEqual([
      'Open this board: MoonBoard Masters 2017 at 25°',
      'Open this board: MoonBoard Masters 2019 at 40°',
    ])
    expect(gymSheet().getAllByText('Reported by a climber')).toHaveLength(1)
    // And on the device, for the next visit.
    const saved = (JSON.parse(localStorage.getItem(GYMS_SAVED_KEY)!) as { gyms: Gym[] }).gyms[0]
    expect(saved.boards).toEqual([
      { layoutId: 4, angle: 25, boardName: 'MoonBoard Masters 2017', state: 'reported' },
      M19,
    ])

    // The climber's own boards are unchanged: nothing added, nothing made active, no angle moved.
    expect(getAddedBoardIds()).toEqual([4])
    expect(getActiveBoardId()).toBe(4)
    expect(getAngle(mine)).toBe(40)
    expect(h.navigate).not.toHaveBeenCalled()
  })

  it('adds nothing on the device for a climber with no board either', async () => {
    const activeBefore = getActiveBoardId()
    await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    await waitFor(() => expect(sheet()).toBeNull())
    expect(getAddedBoardIds()).toEqual([])
    expect(getActiveBoardId()).toBe(activeBefore)
  })

  it('offers only the types the gym lacks, also for a gym with several boards', async () => {
    const TWO: Gym = {
      ...KARBIN,
      boards: [{ layoutId: 4, angle: 25, boardName: 'MoonBoard Masters 2017', state: 'reported' }, M19],
    }
    await openSheet([TWO])
    expect(screen.getByRole('dialog', { name: TITLE })).toHaveTextContent(
      'Listed now: MoonBoard Masters 2017 at 25°, MoonBoard Masters 2019 at 40°',
    )
    expect(offered()).toEqual(['Mini MoonBoard 2025', 'Mini MoonBoard 2020', 'MoonBoard 2024', 'MoonBoard 2016'])
  })

  it('waits for a board and then its angle before anything can be sent', async () => {
    const dialog = await openSheet()
    expect(pressed(boards())).toEqual([])
    expect(send()).toBeDisabled()
    expect(dialog.getByText(NEEDS_BOARD)).toBeInTheDocument()
    expect(send()).toHaveAccessibleDescription(NEEDS_BOARD)
    fireEvent.click(send())

    fireEvent.click(board('MoonBoard Masters 2017'))
    expect(angles().getAllByRole('button').map((b) => b.getAttribute('aria-label'))).toEqual(['40°', '25°'])
    expect(pressed(angles())).toEqual([])
    expect(send()).toBeDisabled()
    expect(send()).toHaveAccessibleDescription(NEEDS_ANGLE)
    fireEvent.click(send())
    expect(h.rpc).toHaveLength(0)

    fireEvent.click(angle('40°'))
    expect(send()).toBeEnabled()
    expect(send()).not.toHaveAccessibleDescription()
    // Un-choosing the board takes "Send" away again.
    fireEvent.click(board('MoonBoard Masters 2017'))
    expect(send()).toBeDisabled()
    expect(send()).toHaveAccessibleDescription(NEEDS_BOARD)
    expect(h.rpc).toHaveLength(0)
  })

  it('a Mini offers 40° only: choosing the board chooses the angle', async () => {
    const dialog = await openSheet()
    fireEvent.click(board('Mini MoonBoard 2025'))
    expect(screen.queryByRole('group', { name: 'Its angle' })).toBeNull()
    expect(dialog.getByText('Mini MoonBoard 2025 is always 40°.')).toBeInTheDocument()
    expect(send()).toBeEnabled()
    h.answer = { result: 'applied', state: 'confirmed', boards: [entry(5, 40), entry(7, 40, 'reported')] }
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(h.rpc[0].args).toMatchObject({ p_layout_id: 7, p_angle: 40, p_hold_sets: null })
  })

  it('keeps an angle the next board has too, and drops one it lacks', async () => {
    await openSheet()
    fireEvent.click(board('MoonBoard Masters 2017'))
    fireEvent.click(angle('25°'))
    fireEvent.click(board('MoonBoard 2024'))
    expect(pressed(angles())).toEqual(['25°'])
    fireEvent.click(board('Mini MoonBoard 2020'))
    fireEvent.click(board('MoonBoard 2016'))
    expect(pressed(angles())).toEqual(['40°'])
  })

  it('says what becomes of the board, and that the climber’s own boards stay as they are', async () => {
    const dialog = await openSheet()
    expect(
      dialog.getByText('The board is added to this gym, shown as reported by a climber. Nothing changes in your own boards.'),
    ).toBeInTheDocument()
  })
})

describe('the answer', () => {
  it('disables the button and shows progress while the call runs, and sends once', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    await waitFor(() => expect(send()).toHaveTextContent('Adding'))
    expect(send()).toBeDisabled()
    fireEvent.click(send())
    expect(h.rpc).toHaveLength(1)
    // Still there, and the gym as it was, until the answer comes.
    expect(sheet()).not.toBeNull()
    expect(shownBoards()).toEqual(['Open this board'])
    await act(async () => release())
    await waitFor(() => expect(sheet()).toBeNull())
    expect(h.rpc).toHaveLength(1)
  })

  it.each([
    ['the limit on further boards', { result: 'limit', state: 'confirmed', boards: [entry(5, 40)] }],
    ['the device’s limit', { result: 'limit' }],
  ])('%s shows "not added today" and keeps the sheet open, with what was picked', async (_name, answered) => {
    h.answer = answered
    const dialog = await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    expect(await dialog.findByRole('alert')).toHaveTextContent('Not added today. Try again tomorrow.')
    expect(sheet()).not.toBeNull()
    expect(pressed(boards())).toEqual(['MoonBoard Masters 2017'])
    expect(pressed(angles())).toEqual(['25°'])
    expect(send()).toBeEnabled()
    expect(toast.success).not.toHaveBeenCalled()
    expect(shownBoards()).toEqual(['Open this board'])
  })

  it('"already known" says which board the gym lists, and the gym and the tiles follow the answer', async () => {
    // Someone added a Masters 2017 at 40° since this device read the list.
    h.answer = { result: 'already_known', state: 'confirmed', boards: [entry(4, 40, 'reported'), entry(5, 40)] }
    const dialog = await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    expect(await dialog.findByRole('alert')).toHaveTextContent('Not added. This gym already lists a Masters 2017 at 40°.')
    expect(sheet()).not.toBeNull()
    expect(shownBoards()).toEqual([
      'Open this board: MoonBoard Masters 2017 at 40°',
      'Open this board: MoonBoard Masters 2019 at 40°',
    ])
    // The board is no longer on offer, so nothing is chosen.
    expect(offered()).toEqual(['Mini MoonBoard 2025', 'Mini MoonBoard 2020', 'MoonBoard 2024', 'MoonBoard 2016'])
    expect(pressed(boards())).toEqual([])
    expect(send()).toBeDisabled()
    expect(screen.getByRole('dialog', { name: TITLE })).toHaveTextContent(
      'Listed now: MoonBoard Masters 2017 at 40°, MoonBoard Masters 2019 at 40°',
    )
    expect(toast.success).not.toHaveBeenCalled()
  })

  it('"sign in needed" to a signed-in climber says this account cannot add boards, and updates the gym', async () => {
    h.answer = { result: 'sign_in_needed', state: 'confirmed', boards: [entry(3, 25), entry(5, 40)] }
    const dialog = await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    expect(await dialog.findByRole('alert')).toHaveTextContent('Not added. This account cannot add boards to gyms.')
    expect(sheet()).not.toBeNull()
    expect(shownBoards()).toEqual([
      'Open this board: MoonBoard 2024 at 25°',
      'Open this board: MoonBoard Masters 2019 at 40°',
    ])
    // What was picked is still on offer, and still picked.
    expect(pressed(boards())).toEqual(['MoonBoard Masters 2017'])
    expect(offered()).not.toContain('MoonBoard 2024')
  })

  it('"sign in needed" with no session left says to sign in', async () => {
    h.answer = { result: 'sign_in_needed', state: 'confirmed', boards: [entry(5, 40)] }
    h.session = null // signed out in another tab since the sheet opened
    const dialog = await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    expect(await dialog.findByRole('alert')).toHaveTextContent('Not added. Sign in to add a board to this gym.')
  })

  it.each([
    // Sent before, so "not added" would be wrong: it may be on the gym, or with the owner.
    ['already_sent', 'You have already sent this board for this gym.'],
    ['invalid', 'Not added. That board and angle do not go together.'],
  ])('%s shows its line', async (result, line) => {
    h.answer = { result }
    const dialog = await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    // The whole line: "Not added." in front of the first would be wrong.
    expect((await dialog.findByRole('alert')).textContent).toBe(line)
    expect(sheet()).not.toBeNull()
  })

  it('no answer shows "not sent" and leaves the sheet open; sending again can still add the board', async () => {
    h.throws = new Error('offline')
    const dialog = await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    expect(await dialog.findByRole('alert')).toHaveTextContent('Not sent. Check your connection and try again.')
    expect(sheet()).not.toBeNull()
    expect(pressed(boards())).toEqual(['MoonBoard Masters 2017'])
    expect(shownBoards()).toEqual(['Open this board'])
    expect(toast.success).not.toHaveBeenCalled()

    h.throws = null
    fireEvent.click(send())
    await waitFor(() => expect(sheet()).toBeNull())
    expect(h.rpc).toHaveLength(2)
    expect(toast.success).toHaveBeenCalledWith(THANKS)
  })

  it('sends nothing on a build where sending is off, and says it was not sent', async () => {
    localStorage.removeItem(GYM_REPORTS_DEV_KEY)
    const dialog = await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    expect(await dialog.findByRole('alert')).toHaveTextContent('Not sent.')
    expect(h.rpc).toHaveLength(0)
  })
})

describe('the next visit', () => {
  /** Close the sheet from its own controls and open it again. */
  async function reopen() {
    fireEvent.keyDown(screen.getByRole('dialog', { name: TITLE }), { key: 'Escape' })
    await waitFor(() => expect(sheet()).toBeNull())
    fireEvent.click(action())
    return within(await screen.findByRole('dialog', { name: TITLE }))
  }

  it('starts with nothing chosen and no line from before', async () => {
    h.answer = { result: 'limit' }
    const first = await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    await first.findByRole('alert')
    const second = await reopen()
    expect(pressed(boards())).toEqual([])
    expect(second.queryByRole('alert')).toBeNull()
    expect(send()).toHaveAccessibleDescription(NEEDS_BOARD)
  })

  it('an answer that comes after the sheet was closed and opened again does not close it or leave a line', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    const second = await reopen()
    await act(async () => release())
    await waitFor(() => expect(toast.success).toHaveBeenCalledWith(THANKS))
    // The board was added all the same, and the gym's sheet shows it.
    expect(shownBoards()).toHaveLength(2)
    expect(sheet()).not.toBeNull()
    expect(second.queryByRole('alert')).toBeNull()
  })
})

describe('a sheet closed while the call runs', () => {
  it('opens again ready to send, not left on "Adding"', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.answer = { result: 'limit' }
    await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    await waitFor(() => expect(send()).toHaveTextContent('Adding'))
    fireEvent.keyDown(screen.getByRole('dialog', { name: TITLE }), { key: 'Escape' })
    await waitFor(() => expect(sheet()).toBeNull())
    fireEvent.click(action())
    await screen.findByRole('dialog', { name: TITLE })
    // The earlier call is still out, and this visit does not wait for it.
    expect(send()).toHaveTextContent('Add to this gym')
    pickMasters2017()
    expect(send()).toBeEnabled()
    await act(async () => release())
  })

  it('the earlier answer does not end the wait of a send made on the next visit', async () => {
    let releaseFirst = () => {}
    let releaseSecond = () => {}
    h.hold = new Promise<void>((resolve) => (releaseFirst = resolve))
    h.answer = { result: 'limit' }
    await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    fireEvent.keyDown(screen.getByRole('dialog', { name: TITLE }), { key: 'Escape' })
    await waitFor(() => expect(sheet()).toBeNull())
    fireEvent.click(action())
    const second = within(await screen.findByRole('dialog', { name: TITLE }))

    h.hold = new Promise<void>((resolve) => (releaseSecond = resolve))
    pickMasters2017()
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(2))
    await act(async () => releaseFirst())
    await act(async () => {})
    // The first answer is for a visit that is over: this one is still waiting for its own.
    expect(send()).toHaveTextContent('Adding')
    expect(send()).toBeDisabled()
    expect(second.queryByRole('alert')).toBeNull()

    await act(async () => releaseSecond())
    expect(await second.findByRole('alert')).toHaveTextContent('Not added today. Try again tomorrow.')
    expect(send()).toHaveTextContent('Add to this gym')
  })
})

describe('a late answer that is not "added"', () => {
  it('leaves no line on a sheet that was closed and opened again meanwhile', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.answer = { result: 'limit' }
    await openSheet()
    pickMasters2017()
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    fireEvent.keyDown(screen.getByRole('dialog', { name: TITLE }), { key: 'Escape' })
    await waitFor(() => expect(sheet()).toBeNull())
    fireEvent.click(action())
    const second = within(await screen.findByRole('dialog', { name: TITLE }))
    await act(async () => release())
    // Long enough for the answer to have been handled.
    await waitFor(() => expect(send()).toHaveTextContent('Add to this gym'))
    await act(async () => {})
    expect(second.queryByRole('alert')).toBeNull()
    expect(sheet()).not.toBeNull()
  })
})

describe('focus and history', () => {
  it('moves focus to the title on open and back to the action on close', async () => {
    await openSheet()
    await waitFor(() => expect(screen.getByRole('heading', { name: TITLE })).toHaveFocus())
    fireEvent.keyDown(screen.getByRole('dialog', { name: TITLE }), { key: 'Escape' })
    await waitFor(() => expect(sheet()).toBeNull())
    await waitFor(() => expect(action()).toHaveFocus())
  })

  it('takes one history entry while open, and pops it when closed from its own controls', async () => {
    await openSheet()
    expect(window.history.state).toMatchObject({ gymAddBoard: true })
    fireEvent.keyDown(screen.getByRole('dialog', { name: TITLE }), { key: 'Escape' })
    await waitFor(() => expect(window.history.back).toHaveBeenCalledTimes(1))
  })

  it('Back closes it and leaves the gym sheet open', async () => {
    await openSheet()
    act(() => {
      // jsdom's history traversal is async; replace+dispatch models the browser's Back.
      window.history.replaceState({ ...window.history.state, gymAddBoard: undefined }, '')
      window.dispatchEvent(new PopStateEvent('popstate'))
    })
    await waitFor(() => expect(sheet()).toBeNull())
    expect(screen.getByRole('dialog', { name: 'Karbin' })).toBeInTheDocument()
    expect(h.rpc).toHaveLength(0)
  })
})
