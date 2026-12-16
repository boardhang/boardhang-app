import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { toast } from 'sonner'
import { boardByLayoutId } from '../board/boards'
import {
  addBoard,
  getActiveBoardId,
  getActiveHoldSetsRaw,
  getAddedBoardIds,
  getAngle,
  removeBoard,
  setActiveHoldSetsRaw,
  setAngle,
} from '../board/boardStore'
import { GYM_REPORTS_DEV_KEY, sendFlagOrReportWithMessages, sendReportWithMessages } from '../gyms/gymReports'
import { GYMS_SAVED_KEY, resetGymsStore, type Gym } from '../gyms/gymsStore'
import { BottomSlotContext } from '../shell/bottomSlot'

const h = vi.hoisted(() => ({
  canGoBack: true,
  navigate: vi.fn(),
  historyBack: vi.fn(),
  // The fake Supabase client (as in gymReports.test.ts): `rpc` answers from `answers` per
  // function name, or rejects when `throws` is set. The table read behind the gym list
  // always fails, so the list is the saved copy a test puts on the device.
  answers: {} as Record<string, unknown>,
  throws: null as Error | null,
  rpc: [] as { fn: string; args: Record<string, unknown> }[],
}))
vi.mock('@tanstack/react-router', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  useNavigate: () => h.navigate,
  useCanGoBack: () => h.canGoBack,
  useRouter: () => ({ history: { back: h.historyBack } }),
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
        if (h.throws) throw h.throws
        return { data: h.answers[fn] ?? null, error: null }
      },
    }),
  }
  return { supabase: builder, isConfigured: true }
})

vi.mock('sonner', () => ({
  toast: { success: vi.fn(), info: vi.fn(), error: vi.fn() },
}))

// The real module, with the two entry points the page calls wrapped so a test can assert
// the call and still have it run through to the fake client.
vi.mock('../gyms/gymReports', async (orig) => {
  const real = (await orig()) as typeof import('../gyms/gymReports')
  return {
    ...real,
    sendReportWithMessages: vi.fn(real.sendReportWithMessages),
    sendFlagOrReportWithMessages: vi.fn(real.sendFlagOrReportWithMessages),
  }
})

import { AddBoardSetup } from './AddBoardSetup'

const MASTERS_2019 = boardByLayoutId(5)! // 40° and 25°, six filterable hold sets
const MINI_2025 = boardByLayoutId(7)! // 40° only, sets 28–31

// ── Gyms, as the list has them. The board under test is Masters 2019 at 40°. ──────────
const UNCONFIRMED: Gym = { id: 'gym-0295', name: 'IKSU Sport', city: 'Umeå', country: 'Sweden', lat: 63.818, lng: 20.318 }
/** Confirmed with the draft's board and angle; its hold sets are not known. */
const SAME: Gym = {
  id: 'gym-0004',
  name: 'Oslo Klatresenter',
  city: 'Oslo',
  country: 'Norway',
  lat: 59.93,
  lng: 10.76,
  boards: [{ layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019' }],
}
/** Reported with the draft's board and angle, and every hold set. */
const SAME_WITH_SETS: Gym = {
  ...SAME,
  id: 'gym-0006',
  name: 'Klatreverket',
  state: 'reported',
  boards: [
    {
      layoutId: 5,
      angle: 40,
      boardName: 'MoonBoard Masters 2019',
      holdSets: [17, 18, 19, 21, 22, 23],
      state: 'reported',
    },
  ],
}
/** Confirmed with another board. */
const OTHER: Gym = {
  id: 'gym-0002',
  name: 'Karbin',
  city: 'Stockholm',
  country: 'Sweden',
  lat: 59.34,
  lng: 18.05,
  boards: [{ layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' }],
}
const GYMS = [UNCONFIRMED, SAME, SAME_WITH_SETS, OTHER]

let slot: HTMLElement

beforeEach(() => {
  h.canGoBack = true
  h.navigate.mockClear()
  h.historyBack.mockClear()
  h.answers = {}
  h.throws = null
  h.rpc = []
  vi.mocked(toast.success).mockClear()
  vi.mocked(toast.info).mockClear()
  vi.mocked(sendReportWithMessages).mockClear()
  vi.mocked(sendFlagOrReportWithMessages).mockClear()
  localStorage.clear()
  window.dispatchEvent(new StorageEvent('storage')) // reset boardStore snapshot
  resetGymsStore()
  // No static gym file: with no saved copy either, the gym list fails to load.
  vi.stubGlobal('fetch', vi.fn(async () => Promise.reject(new Error('offline'))))
  // jsdom's real history traversal is async and would fire stray popstates into later
  // tests (see useHistoryBackClose.test.ts).
  const back = vi.spyOn(window.history, 'back').mockImplementation(() => {})
  slot = document.createElement('div')
  slot.setAttribute('data-testid', 'bottom-slot')
  document.body.appendChild(slot)
  return () => {
    slot.remove()
    back.mockRestore()
    window.history.replaceState({}, '')
  }
})

afterEach(() => {
  vi.unstubAllGlobals()
})

/** Mount step 2 with the shell's bottom slot, where the docked bar portals. */
function renderSetup(board = MASTERS_2019, gymId?: string) {
  return render(
    <BottomSlotContext.Provider value={slot}>
      <AddBoardSetup board={board} gymId={gymId} />
    </BottomSlotContext.Provider>,
  )
}

const bar = () => within(screen.getByTestId('bottom-slot'))
const pressed = (name: string) => screen.getByRole('button', { name }).getAttribute('aria-pressed')

describe('AddBoardSetup', () => {
  it('asks "How is it set up?" as step 2 of 2', () => {
    renderSetup()
    expect(screen.getByRole('heading', { name: 'How is it set up?' })).toBeInTheDocument()
    expect(screen.getByText('2 of 2')).toBeInTheDocument()
  })

  it('pre-selects the default angle and every hold set for a board never added', () => {
    renderSetup()
    expect(pressed('40°')).toBe('true')
    expect(pressed('25°')).toBe('false')
    const sets = within(screen.getByRole('group', { name: 'Hold sets on the wall' })).getAllByRole('button')
    expect(sets.every((s) => s.getAttribute('aria-pressed') === 'true')).toBe(true)
    expect(bar().getByText('MoonBoard Masters 2019')).toBeInTheDocument()
    expect(bar().getByText('40° · all hold sets')).toBeInTheDocument()
  })

  it('starts from the remembered setup of a board that was removed earlier', () => {
    addBoard(7)
    setActiveHoldSetsRaw(7, '28|30')
    addBoard(5)
    setAngle(5, 25)
    removeBoard(7)
    removeBoard(5)

    const { unmount } = renderSetup(MASTERS_2019)
    expect(pressed('25°')).toBe('true')
    unmount()

    renderSetup(MINI_2025)
    expect(pressed('Hold Set F')).toBe('true')
    expect(pressed('Original School Holds')).toBe('false')
    expect(bar().getByText('40° · 2 of 4 hold sets')).toBeInTheDocument()
  })

  it('updates the bar summary as the angle and hold sets change', () => {
    renderSetup()
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    expect(bar().getByText('25° · all hold sets')).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' }))
    expect(bar().getByText('25° · 5 of 6 hold sets')).toBeInTheDocument()
  })

  it('saves nothing until "Add board" is pressed', () => {
    addBoard(7)
    const { unmount } = renderSetup()
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' }))
    unmount() // leave without adding

    expect(getAddedBoardIds()).toEqual([7])
    expect(getActiveBoardId()).toBe(7)
    expect(getAngle(MASTERS_2019)).toBe(40)
    expect(getActiveHoldSetsRaw(5)).toBe('')
    expect(localStorage.getItem('angle_5')).toBeNull()
    expect(localStorage.getItem('activeHoldSets_5')).toBeNull()
  })

  it('"Add board" adds the board with the chosen setup and makes it active over another board', () => {
    addBoard(7) // already active
    renderSetup()
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' })) // 17 off
    fireEvent.click(bar().getByRole('button', { name: 'Add board' }))

    expect(getAddedBoardIds()).toEqual([5, 7])
    expect(getActiveBoardId()).toBe(5)
    expect(getAngle(MASTERS_2019)).toBe(25)
    // The same keys and value formats the old settings drawer wrote.
    expect(localStorage.getItem('addedBoards')).toBe('5|7')
    expect(localStorage.getItem('activeBoardId')).toBe('5')
    expect(localStorage.getItem('angle_5')).toBe('25')
    expect(localStorage.getItem('activeHoldSets_5')).toBe('18|19|21|22|23')
  })

  it('"Add board" lands on the board’s catalog at the chosen angle, replacing this step', () => {
    renderSetup()
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    fireEvent.click(bar().getByRole('button', { name: 'Add board' }))
    expect(h.navigate).toHaveBeenCalledTimes(1)
    expect(h.navigate).toHaveBeenCalledWith(
      expect.objectContaining({
        to: '/board/$layoutId/catalog',
        params: { layoutId: '5' },
        search: expect.objectContaining({ angle: 25 }),
        replace: true,
      }),
    )
  })

  it('stores an unchanged full selection as the "all hold sets" value', () => {
    renderSetup(MINI_2025)
    fireEvent.click(bar().getByRole('button', { name: 'Add board' }))
    expect(localStorage.getItem('activeHoldSets_7')).toBe('')
    expect(localStorage.getItem('angle_7')).toBe('40')
  })

  it('the back arrow returns to step 1 through history', () => {
    renderSetup()
    fireEvent.click(screen.getByRole('button', { name: 'Back' }))
    expect(h.historyBack).toHaveBeenCalledTimes(1)
    expect(h.navigate).not.toHaveBeenCalled()
  })

  it('the back arrow opens step 1 directly when this step was deep-linked', () => {
    h.canGoBack = false
    renderSetup()
    fireEvent.click(screen.getByRole('button', { name: 'Back' }))
    expect(h.navigate).toHaveBeenCalledWith({ to: '/boards/add', replace: true })
  })
})

// ── The gym step ───────────────────────────────────────────────────────────────────────
const GYM_ROW = 'Is this board at a gym? (optional)'
const WRONG = 'Tell Boardhang this gym’s listed setup is wrong'

/** Put the gym list on the device as its last good copy, and switch sending on. */
function withGyms(list: Gym[] = GYMS) {
  localStorage.setItem(GYMS_SAVED_KEY, JSON.stringify({ v: 2, gyms: list }))
  localStorage.setItem(GYM_REPORTS_DEV_KEY, '1')
}

// `hidden`: while the picker is open the page behind it is hidden from assistive tech.
const gymRow = () => within(screen.getByRole('group', { name: GYM_ROW, hidden: true }))
const chooseButton = () => gymRow().getByRole('button', { name: 'Choose a gym', hidden: true })
const changeButton = (gym: Gym) =>
  gymRow().getByRole('button', { name: `${gym.name}, ${gym.city}, ${gym.country}. Change gym`, hidden: true })
const wrongBox = () => gymRow().queryByRole('checkbox', { name: WRONG })
const addBoardButton = () => bar().getByRole('button', { name: 'Add board' })
const sent = () => h.rpc.map((call) => call.fn)
const noDialog = () => waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())

/** Open the picker from the row, search and pick. */
async function chooseGym(gym: Gym, opener: () => HTMLElement = chooseButton) {
  fireEvent.click(opener())
  await screen.findByRole('dialog', { name: 'Which gym?' })
  fireEvent.change(screen.getByRole('searchbox', { name: 'Search a gym or a city' }), { target: { value: gym.name } })
  fireEvent.click(screen.getAllByRole('button').find((b) => b.getAttribute('data-gym') === gym.id)!)
  await noDialog()
}

describe('AddBoardSetup: the gym step', () => {
  it('offers the optional gym row under the setup fields, still as step 2 of 2', () => {
    withGyms()
    renderSetup()
    expect(screen.getByText('2 of 2')).toBeInTheDocument()
    expect(chooseButton()).toBeInTheDocument()
    const sets = screen.getByRole('group', { name: 'Hold sets on the wall' })
    const row = screen.getByRole('group', { name: GYM_ROW })
    expect(sets.compareDocumentPosition(row) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
  })

  it('with no gym chosen, "Add board" stores what it stores today and makes no call', async () => {
    withGyms()
    addBoard(7)
    renderSetup()
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' }))
    fireEvent.click(addBoardButton())

    expect(localStorage.getItem('addedBoards')).toBe('5|7')
    expect(localStorage.getItem('activeBoardId')).toBe('5')
    expect(localStorage.getItem('angle_5')).toBe('25')
    expect(localStorage.getItem('activeHoldSets_5')).toBe('18|19|21|22|23')
    expect(h.navigate).toHaveBeenCalledTimes(1)
    await act(async () => {})
    expect(sendReportWithMessages).not.toHaveBeenCalled()
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()
    expect(h.rpc).toEqual([])
    expect(toast.success).not.toHaveBeenCalled()
    expect(toast.info).not.toHaveBeenCalled()
  })

  it('shows the chosen gym, and saves and sends nothing until "Add board" is pressed', async () => {
    withGyms()
    const { unmount } = renderSetup()
    await chooseGym(UNCONFIRMED)
    expect(changeButton(UNCONFIRMED)).toBeInTheDocument()
    expect(gymRow().getByText('Umeå, Sweden')).toBeInTheDocument()
    expect(screen.getByText('2 of 2')).toBeInTheDocument()
    unmount() // leave without adding

    await act(async () => {})
    expect(getAddedBoardIds()).toEqual([])
    expect(h.rpc).toEqual([])
    expect(sendReportWithMessages).not.toHaveBeenCalled()
  })

  it('reports the board and angle for a gym with no setup, after the board is added', async () => {
    withGyms()
    h.answers.report_gym_setup = {
      result: 'applied',
      state: 'reported',
      boards: [{ layout_id: 5, angle: 25, hold_sets: null, state: 'reported' }],
    }
    renderSetup()
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    await chooseGym(UNCONFIRMED)
    expect(
      gymRow().getByText('No board is listed for this gym yet. Adding this board shows it on the gym map as reported by a climber.'),
    ).toBeInTheDocument()
    expect(wrongBox()).toBeNull()

    // The local add has already run when the report is sent.
    const seen: { added: number[]; navigated: number }[] = []
    const real = vi.mocked(sendReportWithMessages).getMockImplementation()!
    vi.mocked(sendReportWithMessages).mockImplementationOnce((...args) => {
      seen.push({ added: getAddedBoardIds(), navigated: h.navigate.mock.calls.length })
      return real(...args)
    })
    fireEvent.click(addBoardButton())

    expect(seen).toEqual([{ added: [5], navigated: 1 }])
    expect(getAngle(MASTERS_2019)).toBe(25)
    expect(sendReportWithMessages).toHaveBeenCalledTimes(1)
    expect(sendReportWithMessages).toHaveBeenCalledWith(
      { id: 'gym-0295', name: 'IKSU Sport' },
      expect.objectContaining({ layoutId: 5, angle: 25, holdSetsChanged: false }),
    )
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()

    // Through the real module to the database function.
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(h.rpc[0].fn).toBe('report_gym_setup')
    expect(h.rpc[0].args).toMatchObject({ p_gym_id: 'gym-0295', p_layout_id: 5, p_angle: 25, p_hold_sets: null })
    // No "See it" here: the app shell, which opens the map for it, is not mounted.
    await waitFor(() =>
      expect(toast.success).toHaveBeenCalledWith('Thanks. Other climbers can now find this board at IKSU Sport.', {
        action: undefined,
      }),
    )
    // This device's copy of the gym list has the report at once.
    const saved = JSON.parse(localStorage.getItem(GYMS_SAVED_KEY)!) as { gyms: Gym[] }
    expect(saved.gyms.find((g) => g.id === 'gym-0295')).toMatchObject({
      state: 'reported',
      boards: [{ layoutId: 5, angle: 25, boardName: 'MoonBoard Masters 2019', state: 'reported' }],
    })
  })

  it('"Add board" pressed twice adds the board once and sends one report', async () => {
    withGyms()
    h.answers.report_gym_setup = {
      result: 'applied',
      state: 'reported',
      boards: [{ layout_id: 5, angle: 40, hold_sets: null, state: 'reported' }],
    }
    renderSetup()
    await chooseGym(UNCONFIRMED)
    // Two presses before the page is gone: the list still has no setup for the gym.
    const button = addBoardButton()
    fireEvent.click(button)
    fireEvent.click(button)

    expect(h.navigate).toHaveBeenCalledTimes(1)
    expect(sendReportWithMessages).toHaveBeenCalledTimes(1)
    await waitFor(() => expect(toast.success).toHaveBeenCalledTimes(1))
    expect(h.rpc).toHaveLength(1)
    expect(getAddedBoardIds()).toEqual([5])
  })

  // Deliberate (the plan: a report already sent says nothing): this device reported the gym
  // before, so there is nothing new to tell the climber and nothing to write to the list.
  it.each(['already_sent', 'invalid'])('says nothing and leaves the list alone when the report answers %s', async (result) => {
    withGyms()
    h.answers.report_gym_setup = { result }
    renderSetup()
    await chooseGym(UNCONFIRMED)
    const before = localStorage.getItem(GYMS_SAVED_KEY)
    fireEvent.click(addBoardButton())

    await waitFor(() => expect(vi.mocked(sendReportWithMessages).mock.results[0]?.type).toBe('return'))
    await expect(vi.mocked(sendReportWithMessages).mock.results[0].value).resolves.toEqual({
      result: result === 'already_sent' ? 'already-sent' : 'invalid',
    })
    expect(h.rpc).toHaveLength(1)
    expect(getAddedBoardIds()).toEqual([5])
    expect(toast.success).not.toHaveBeenCalled()
    expect(toast.info).not.toHaveBeenCalled()
    expect(localStorage.getItem(GYMS_SAVED_KEY)).toBe(before)
  })

  it('sends hold sets only after the climber changed the selection on this page', async () => {
    withGyms()
    renderSetup()
    await chooseGym(UNCONFIRMED)
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' })) // 17 off
    fireEvent.click(addBoardButton())

    expect(sendReportWithMessages).toHaveBeenCalledWith(
      { id: 'gym-0295', name: 'IKSU Sport' },
      expect.objectContaining({ layoutId: 5, angle: 40, holdSetsChanged: true }),
    )
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(h.rpc[0].args).toMatchObject({ p_layout_id: 5, p_angle: 40, p_hold_sets: [18, 19, 21, 22, 23] })
  })

  it('sends a remembered selection the climber did not touch as not known', async () => {
    addBoard(5)
    setActiveHoldSetsRaw(5, '18|19')
    removeBoard(5)
    withGyms()
    renderSetup()
    expect(bar().getByText('40° · 2 of 6 hold sets')).toBeInTheDocument()
    await chooseGym(UNCONFIRMED)
    fireEvent.click(addBoardButton())

    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(h.rpc[0].args.p_hold_sets).toBeNull()
    expect(localStorage.getItem('activeHoldSets_5')).toBe('18|19')
  })

  it('adds the board and says nothing when the report cannot be sent', async () => {
    withGyms()
    h.throws = new Error('offline')
    renderSetup()
    await chooseGym(UNCONFIRMED)
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    expect(getActiveBoardId()).toBe(5)
    expect(h.navigate).toHaveBeenCalledWith(
      expect.objectContaining({ to: '/board/$layoutId/catalog', params: { layoutId: '5' }, replace: true }),
    )
    await waitFor(() => expect(vi.mocked(sendReportWithMessages).mock.results[0]?.type).toBe('return'))
    await expect(vi.mocked(sendReportWithMessages).mock.results[0].value).resolves.toEqual({ result: 'unavailable' })
    expect(toast.info).not.toHaveBeenCalled()
    expect(toast.success).not.toHaveBeenCalled()
  })

  it('shows a matching gym’s listed setup with no checkbox, and sends nothing', async () => {
    withGyms()
    renderSetup()
    await chooseGym(SAME_WITH_SETS)
    const row = screen.getByRole('group', { name: GYM_ROW })
    expect(row).toHaveTextContent('Listed with MoonBoard Masters 2019 at 40°')
    expect(row).toHaveTextContent('Hold sets: ')
    expect(row).toHaveTextContent('Reported by a climber')
    expect(wrongBox()).toBeNull()
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    await act(async () => {})
    expect(h.rpc).toEqual([])
    expect(sendReportWithMessages).not.toHaveBeenCalled()
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()
  })

  it('shows no checkbox for a confirmed gym with unknown hold sets and the same board and angle', async () => {
    withGyms()
    renderSetup()
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' })) // the draft knows its hold sets
    await chooseGym(SAME)
    const row = screen.getByRole('group', { name: GYM_ROW })
    expect(row).toHaveTextContent('Listed with MoonBoard Masters 2019 at 40°')
    expect(row).not.toHaveTextContent('Reported by a climber')
    expect(row).not.toHaveTextContent('Hold sets:')
    expect(wrongBox()).toBeNull()
  })

  it('offers the checkbox once the draft stops matching: other hold sets, or another angle', async () => {
    withGyms()
    renderSetup()
    await chooseGym(SAME_WITH_SETS)
    expect(wrongBox()).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' }))
    expect(wrongBox()).not.toBeNull()
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' })) // back to every set
    expect(wrongBox()).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    expect(wrongBox()).not.toBeNull()
  })

  it('offers the checkbox, unticked, for a gym listed with another setup; unticked it sends nothing', async () => {
    withGyms()
    renderSetup()
    await chooseGym(OTHER)
    expect(screen.getByRole('group', { name: GYM_ROW })).toHaveTextContent('Listed with MoonBoard 2024 at 25°')
    expect(wrongBox()).toHaveAttribute('aria-checked', 'false')
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    await act(async () => {})
    expect(h.rpc).toEqual([])
    expect(sendReportWithMessages).not.toHaveBeenCalled()
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()
  })

  it('ticked, "Add board" flags the listed setup with the draft as the suggestion', async () => {
    withGyms()
    h.answers.flag_gym_setup = { result: 'sent' }
    renderSetup()
    await chooseGym(OTHER)
    fireEvent.click(wrongBox()!)
    expect(wrongBox()).toHaveAttribute('aria-checked', 'true')
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    expect(sendFlagOrReportWithMessages).toHaveBeenCalledTimes(1)
    expect(sendFlagOrReportWithMessages).toHaveBeenCalledWith(
      { id: 'gym-0002', name: 'Karbin' },
      expect.objectContaining({ layoutId: 5, angle: 40, holdSetsChanged: false }),
    )
    expect(sendReportWithMessages).not.toHaveBeenCalled()
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(h.rpc[0].fn).toBe('flag_gym_setup')
    expect(h.rpc[0].args).toMatchObject({
      p_gym_id: 'gym-0002',
      p_layout_id: 5,
      p_angle: 40,
      p_hold_sets: null,
      p_note: null,
    })
    await waitFor(() => expect(toast.success).toHaveBeenCalledWith("Thanks. We'll check Karbin.", { action: undefined }))
  })

  it('a box ticked and then made moot by a matching draft sends nothing', async () => {
    withGyms()
    renderSetup()
    await chooseGym(SAME)
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    fireEvent.click(wrongBox()!)
    fireEvent.click(screen.getByRole('button', { name: '40°' })) // the draft matches again
    expect(wrongBox()).toBeNull()
    fireEvent.click(addBoardButton())

    await act(async () => {})
    expect(h.rpc).toEqual([])
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()
  })

  it('follows a flag that comes back "no setup" with a report of the draft', async () => {
    withGyms()
    h.answers.flag_gym_setup = { result: 'no_setup' }
    h.answers.report_gym_setup = {
      result: 'applied',
      state: 'reported',
      boards: [{ layout_id: 5, angle: 40, hold_sets: null, state: 'reported' }],
    }
    renderSetup()
    await chooseGym(OTHER)
    fireEvent.click(wrongBox()!)
    fireEvent.click(addBoardButton())

    await waitFor(() => expect(sent()).toEqual(['flag_gym_setup', 'report_gym_setup']))
    expect(h.rpc[1].args).toMatchObject({ p_gym_id: 'gym-0002', p_layout_id: 5, p_angle: 40, p_hold_sets: null })
    await waitFor(() =>
      expect(toast.success).toHaveBeenCalledWith('Thanks. Other climbers can now find this board at Karbin.', {
        action: undefined,
      }),
    )
  })

  it('unticks the checkbox when another gym is chosen', async () => {
    const SECOND: Gym = { ...OTHER, id: 'gym-0009', name: 'Klättercentret' }
    withGyms([...GYMS, SECOND])
    renderSetup()
    await chooseGym(OTHER)
    fireEvent.click(wrongBox()!)
    await chooseGym(SECOND, () => changeButton(OTHER))
    expect(changeButton(SECOND)).toBeInTheDocument()
    expect(wrongBox()).toHaveAttribute('aria-checked', 'false')
  })

  it('the clear control takes the gym away again, and nothing is sent', async () => {
    withGyms()
    renderSetup()
    await chooseGym(UNCONFIRMED)
    fireEvent.click(gymRow().getByRole('button', { name: 'Remove IKSU Sport' }))
    expect(chooseButton()).toBeInTheDocument()
    await waitFor(() => expect(chooseButton()).toHaveFocus())
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    await act(async () => {})
    expect(h.rpc).toEqual([])
    expect(sendReportWithMessages).not.toHaveBeenCalled()
  })

  it('starts on the gym in the link, and shows none for an id that is not on the list', async () => {
    withGyms()
    const { unmount } = renderSetup(MASTERS_2019, 'gym-0295')
    expect(changeButton(UNCONFIRMED)).toBeInTheDocument()
    fireEvent.click(addBoardButton())
    await waitFor(() => expect(sent()).toEqual(['report_gym_setup']))
    expect(h.rpc[0].args.p_gym_id).toBe('gym-0295')
    unmount()

    removeBoard(5)
    h.rpc = []
    renderSetup(MASTERS_2019, 'gym-9999')
    expect(chooseButton()).toBeInTheDocument()
    fireEvent.click(addBoardButton())
    await act(async () => {})
    expect(h.rpc).toEqual([])
  })

  it('closing the picker returns focus to the row, and Back closes it and stays on the page', async () => {
    withGyms()
    renderSetup()
    fireEvent.click(chooseButton())
    await screen.findByRole('dialog', { name: 'Which gym?' })
    await waitFor(() => expect(screen.getByRole('searchbox', { name: 'Search a gym or a city' })).toHaveFocus())
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await noDialog()
    await waitFor(() => expect(chooseButton()).toHaveFocus())

    fireEvent.click(chooseButton())
    await screen.findByRole('dialog', { name: 'Which gym?' })
    expect(window.history.state?.gymPicker).toBe(true)
    act(() => {
      // jsdom's history traversal is async; replace+dispatch models the browser's Back.
      window.history.replaceState({}, '')
      window.dispatchEvent(new PopStateEvent('popstate'))
    })
    await noDialog()
    expect(screen.getByRole('heading', { name: 'How is it set up?' })).toBeInTheDocument()
    expect(h.navigate).not.toHaveBeenCalled()
    expect(h.historyBack).not.toHaveBeenCalled()
    expect(getAddedBoardIds()).toEqual([])
  })

  it('after a gym is picked, focus lands on the row that now names it', async () => {
    withGyms()
    renderSetup()
    await chooseGym(UNCONFIRMED)
    await waitFor(() => expect(changeButton(UNCONFIRMED)).toHaveFocus())
  })

  it('with the gym list failed, hides the row, ignores the link’s gym and still adds the board', async () => {
    localStorage.setItem(GYM_REPORTS_DEV_KEY, '1') // sending is on; there is just no list
    renderSetup(MASTERS_2019, 'gym-0295')
    await waitFor(() => expect(fetch).toHaveBeenCalled())
    await act(async () => {})
    expect(screen.queryByRole('group', { name: GYM_ROW })).toBeNull()
    expect(screen.queryByText(GYM_ROW)).toBeNull()
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    expect(h.navigate).toHaveBeenCalledTimes(1)
    await act(async () => {})
    expect(h.rpc).toEqual([])
    expect(sendReportWithMessages).not.toHaveBeenCalled()
  })

  it('asks for no location', async () => {
    const getCurrentPosition = vi.fn()
    const original = Object.getOwnPropertyDescriptor(navigator, 'geolocation')
    Object.defineProperty(navigator, 'geolocation', { value: { getCurrentPosition }, configurable: true })
    try {
      withGyms()
      renderSetup()
      await chooseGym(UNCONFIRMED)
      fireEvent.click(addBoardButton())
      await waitFor(() => expect(h.rpc).toHaveLength(1))
      expect(getCurrentPosition).not.toHaveBeenCalled()
    } finally {
      if (original) Object.defineProperty(navigator, 'geolocation', original)
      else delete (navigator as { geolocation?: unknown }).geolocation
    }
  })
})
