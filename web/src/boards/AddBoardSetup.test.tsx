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
import {
  GYM_REPORTS_DEV_KEY,
  sendFlagOrReportWithMessages,
  sendReportOnceSignedIn,
  sendReportWithMessages,
} from '../gyms/gymReports'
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
  // When set, a function call waits for this promise before it answers.
  hold: null as Promise<void> | null,
  rpc: [] as { fn: string; args: Record<string, unknown> }[],
  // What `useAuth()` gives the page, and what the client's own session read answers. The
  // session read waits for `sessionHold` when it is set, as it does while a session is
  // being restored.
  auth: { status: 'signedOut', isRestoring: false } as { status: string; isRestoring: boolean },
  authListeners: new Set<() => void>(),
  session: null as { user: { id: string } } | null,
  sessionHold: null as Promise<void> | null,
}))

/** Change what `useAuth()` gives, as a sign-in or a finished restore does. */
function setAuth(next: { status: string; isRestoring?: boolean }) {
  h.auth = { isRestoring: false, ...next }
  h.session = next.status === 'signedOut' ? null : { user: { id: 'user-1' } }
  act(() => h.authListeners.forEach((listener) => listener()))
}
const SIGNED_IN = { status: 'signedInWithProfile' }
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
        if (h.hold) await h.hold
        if (h.throws) throw h.throws
        return { data: h.answers[fn] ?? null, error: null }
      },
    }),
    auth: {
      getSession: async () => {
        if (h.sessionHold) await h.sessionHold
        return { data: { session: h.session }, error: null }
      },
    },
  }
  return { supabase: builder, isConfigured: true }
})

// The app's sign-in state, as a store a test can change while the page is mounted.
vi.mock('../auth/AuthProvider', async () => {
  const { useSyncExternalStore } = await import('react')
  const subscribe = (listener: () => void) => {
    h.authListeners.add(listener)
    return () => h.authListeners.delete(listener)
  }
  return { useAuth: () => useSyncExternalStore(subscribe, () => h.auth) }
})

// The sign-in dialog, cut down to what the page relies on: it is a dialog with the given
// title, it can be dismissed, and it closes itself once the session lands.
vi.mock('../auth/SignInDialog', async () => {
  const { useEffect } = await import('react')
  const { useAuth } = (await import('../auth/AuthProvider')) as unknown as { useAuth: () => { status: string } }
  return {
    SignInDialog: ({ open, onOpenChange, title }: { open: boolean; onOpenChange: (open: boolean) => void; title: string }) => {
      const { status } = useAuth()
      useEffect(() => {
        if (open && status !== 'signedOut') onOpenChange(false)
      }, [open, status, onOpenChange])
      return open ? (
        <div role="dialog" aria-label={title}>
          <button type="button" onClick={() => onOpenChange(false)}>
            Not now
          </button>
        </div>
      ) : null
    },
  }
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
    sendReportOnceSignedIn: vi.fn(real.sendReportOnceSignedIn),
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
/** Confirmed with the draft's board at the other angle. */
const AT_25: Gym = {
  ...SAME,
  id: 'gym-0005',
  name: 'The School Room',
  boards: [{ layoutId: 5, angle: 25, boardName: 'MoonBoard Masters 2019' }],
}
/** One wall that tilts: the draft's board at both angles, each with its own hold sets. */
const BOTH: Gym = {
  ...SAME,
  id: 'gym-0010',
  name: 'Kipphalle',
  boards: [
    { layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019' },
    { layoutId: 5, angle: 25, boardName: 'MoonBoard Masters 2019', holdSets: [17, 18] },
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
/** Two boards, neither of the draft's type. */
const TWO_OTHERS: Gym = {
  ...OTHER,
  id: 'gym-0334',
  name: 'Blocschokolade',
  boards: [
    { layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' },
    { layoutId: 4, angle: 25, boardName: 'MoonBoard Masters 2017', state: 'reported' },
  ],
}
const GYMS = [UNCONFIRMED, SAME, SAME_WITH_SETS, AT_25, BOTH, OTHER, TWO_OTHERS]

let slot: HTMLElement

beforeEach(() => {
  h.canGoBack = true
  h.navigate.mockClear()
  h.historyBack.mockClear()
  h.answers = {}
  h.throws = null
  h.hold = null
  h.rpc = []
  h.auth = { status: 'signedOut', isRestoring: false }
  h.session = null
  h.sessionHold = null
  vi.mocked(toast.success).mockClear()
  vi.mocked(toast.info).mockClear()
  vi.mocked(sendReportWithMessages).mockClear()
  vi.mocked(sendReportOnceSignedIn).mockClear()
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
// What the climber can choose to tell Boardhang, each a checkbox that starts unticked.
const HOLD_SETS_WRONG = 'Tell Boardhang the listed hold sets are wrong'
const ANGLE_WRONG = 'Tell Boardhang the listed angle is wrong'
const BOTH_ANGLES = 'Tell Boardhang this gym has it at both angles'
const ALSO_HAS = 'Tell Boardhang this gym also has this board'
const WILL_BE_ADDED = 'Your board will be added to this gym, shown as reported by a climber.'
const SIGN_IN = 'Sign in to add yours'
/** The start of the note of a flag that reports one more board (scripts/gym_admin.py reads it). */
const ADDITION = 'This gym also has this board.'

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
const box = (name: string) => gymRow().queryByRole('checkbox', { name })
const boxes = () => gymRow().queryAllByRole('checkbox')
const signInButton = () => gymRow().queryByRole('button', { name: SIGN_IN })
const signInDialog = () => screen.queryByRole('dialog', { name: 'Sign in to add your board' })
/** The gym as this device's saved copy of the list has it now. */
const savedGym = (id: string) =>
  (JSON.parse(localStorage.getItem(GYMS_SAVED_KEY)!) as { gyms: Gym[] }).gyms.find((g) => g.id === id)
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
    expect(boxes()).toEqual([])
    expect(signInButton()).toBeNull()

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

  it('a signed-in climber’s first board of a gym is the same report', async () => {
    withGyms()
    h.answers.report_gym_setup = {
      result: 'applied',
      state: 'reported',
      boards: [{ layout_id: 5, angle: 40, hold_sets: null, state: 'reported' }],
    }
    setAuth(SIGNED_IN)
    renderSetup()
    await chooseGym(UNCONFIRMED)
    expect(gymRow().getByText(/No board is listed for this gym yet/)).toBeInTheDocument()
    expect(gymRow().queryByText(WILL_BE_ADDED)).toBeNull()
    fireEvent.click(addBoardButton())
    await waitFor(() => expect(sent()).toEqual(['report_gym_setup']))
    expect(h.rpc[0].args).toMatchObject({ p_gym_id: 'gym-0295', p_layout_id: 5, p_angle: 40, p_hold_sets: null })
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()
  })

  // ── The gym lists this board at this angle ────────────────────────────────────────
  it.each(['signed out', 'signed in'])('shows a matching gym’s boards with nothing to tick, and sends nothing (%s)', async (who) => {
    withGyms()
    if (who === 'signed in') setAuth(SIGNED_IN)
    renderSetup()
    await chooseGym(SAME_WITH_SETS)
    const row = screen.getByRole('group', { name: GYM_ROW })
    expect(row).toHaveTextContent('Listed with MoonBoard Masters 2019 at 40°')
    expect(row).toHaveTextContent('Hold sets: ')
    expect(row).toHaveTextContent('Reported by a climber')
    expect(boxes()).toEqual([])
    expect(signInButton()).toBeNull()
    expect(row).not.toHaveTextContent(WILL_BE_ADDED)
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    await act(async () => {})
    expect(h.rpc).toEqual([])
    expect(sendReportWithMessages).not.toHaveBeenCalled()
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()
  })

  it('has nothing to tick for a confirmed gym with unknown hold sets and the same board and angle', async () => {
    withGyms()
    renderSetup()
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' })) // the draft knows its hold sets
    await chooseGym(SAME)
    const row = screen.getByRole('group', { name: GYM_ROW })
    expect(row).toHaveTextContent('Listed with MoonBoard Masters 2019 at 40°')
    expect(row).not.toHaveTextContent('Reported by a climber')
    expect(row).not.toHaveTextContent('Hold sets:')
    expect(boxes()).toEqual([])
  })

  it('names every board of the gym, and matches either angle of a wall that tilts', async () => {
    withGyms()
    renderSetup()
    await chooseGym(BOTH)
    const row = screen.getByRole('group', { name: GYM_ROW })
    expect(row).toHaveTextContent('Listed with MoonBoard Masters 2019 at 40°')
    expect(row).toHaveTextContent('Listed with MoonBoard Masters 2019 at 25°')
    expect(boxes()).toEqual([])
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    expect(boxes()).toEqual([])
    // Each angle is compared with its own entry: the 25° one lists hold sets A and B.
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' }))
    expect(boxes().map((b) => b.getAttribute('aria-labelledby'))).toHaveLength(1)
    expect(box(HOLD_SETS_WRONG)).not.toBeNull()
    fireEvent.click(screen.getByRole('button', { name: '40°' }))
    expect(boxes()).toEqual([])
  })

  // ── The gym lists this board at this angle with other hold sets ───────────────────
  it('offers "the listed hold sets are wrong", unticked, when the hold sets contradict; unticked it sends nothing', async () => {
    withGyms()
    renderSetup()
    await chooseGym(SAME_WITH_SETS)
    expect(boxes()).toEqual([])
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' }))
    expect(boxes()).toHaveLength(1)
    expect(box(HOLD_SETS_WRONG)).toHaveAttribute('aria-checked', 'false')
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' })) // back to every set
    expect(boxes()).toEqual([])
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' }))
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    await act(async () => {})
    expect(h.rpc).toEqual([])
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()
  })

  it.each(['signed out', 'signed in'])('ticked, it flags that board with the climber’s setup as the suggestion (%s)', async (who) => {
    withGyms()
    h.answers.flag_gym_setup = { result: 'sent' }
    if (who === 'signed in') setAuth(SIGNED_IN)
    renderSetup()
    await chooseGym(SAME_WITH_SETS)
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' })) // 17 off
    fireEvent.click(box(HOLD_SETS_WRONG)!)
    expect(box(HOLD_SETS_WRONG)).toHaveAttribute('aria-checked', 'true')
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    expect(sendFlagOrReportWithMessages).toHaveBeenCalledTimes(1)
    expect(sendFlagOrReportWithMessages).toHaveBeenCalledWith(
      { id: 'gym-0006', name: 'Klatreverket' },
      expect.objectContaining({ layoutId: 5, angle: 40, holdSetsChanged: true }),
      { about: { layoutId: 5, angle: 40 }, addition: false },
    )
    expect(sendReportWithMessages).not.toHaveBeenCalled()
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(h.rpc[0].fn).toBe('flag_gym_setup')
    expect(h.rpc[0].args).toMatchObject({
      p_gym_id: 'gym-0006',
      p_layout_id: 5,
      p_angle: 40,
      p_hold_sets: [18, 19, 21, 22, 23],
      p_note: null,
      p_about_layout_id: 5,
      p_about_angle: 40,
    })
    await waitFor(() =>
      expect(toast.success).toHaveBeenCalledWith("Thanks. We'll check Klatreverket.", { action: undefined }),
    )
  })

  // ── The gym lists this board type at another angle ────────────────────────────────
  it('offers two choices, neither chosen, when the gym lists the board at another angle; untouched it sends nothing', async () => {
    withGyms()
    renderSetup()
    await chooseGym(AT_25)
    expect(screen.getByRole('group', { name: GYM_ROW })).toHaveTextContent('Listed with MoonBoard Masters 2019 at 25°')
    expect(boxes()).toHaveLength(2)
    expect(box(ANGLE_WRONG)).toHaveAttribute('aria-checked', 'false')
    expect(box(BOTH_ANGLES)).toHaveAttribute('aria-checked', 'false')
    expect(signInButton()).toBeNull()
    // Only one of the two can be on, and either can be taken off again.
    fireEvent.click(box(ANGLE_WRONG)!)
    expect(box(ANGLE_WRONG)).toHaveAttribute('aria-checked', 'true')
    fireEvent.click(box(BOTH_ANGLES)!)
    expect(box(ANGLE_WRONG)).toHaveAttribute('aria-checked', 'false')
    expect(box(BOTH_ANGLES)).toHaveAttribute('aria-checked', 'true')
    fireEvent.click(box(BOTH_ANGLES)!)
    expect(box(BOTH_ANGLES)).toHaveAttribute('aria-checked', 'false')
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    await act(async () => {})
    expect(h.rpc).toEqual([])
    expect(sendReportWithMessages).not.toHaveBeenCalled()
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()
  })

  it('"the listed angle is wrong" flags the listed board, with no addition mark', async () => {
    withGyms()
    h.answers.flag_gym_setup = { result: 'sent' }
    renderSetup()
    await chooseGym(AT_25)
    fireEvent.click(box(ANGLE_WRONG)!)
    fireEvent.click(addBoardButton())

    await waitFor(() => expect(sent()).toEqual(['flag_gym_setup']))
    expect(h.rpc[0].args).toMatchObject({
      p_gym_id: 'gym-0005',
      p_layout_id: 5,
      p_angle: 40,
      p_hold_sets: null,
      p_note: null,
      p_about_layout_id: 5,
      p_about_angle: 25,
    })
    await waitFor(() =>
      expect(toast.success).toHaveBeenCalledWith("Thanks. We'll check The School Room.", { action: undefined }),
    )
  })

  it.each(['signed out', 'signed in'])('"this gym has it at both angles" flags the listed board as an addition (%s)', async (who) => {
    withGyms()
    h.answers.flag_gym_setup = { result: 'sent' }
    if (who === 'signed in') setAuth(SIGNED_IN)
    renderSetup()
    await chooseGym(AT_25)
    fireEvent.click(box(BOTH_ANGLES)!)
    fireEvent.click(addBoardButton())

    await waitFor(() => expect(sent()).toEqual(['flag_gym_setup']))
    expect(h.rpc[0].args).toMatchObject({
      p_gym_id: 'gym-0005',
      p_layout_id: 5,
      p_angle: 40,
      p_note: ADDITION,
      p_about_layout_id: 5,
      p_about_angle: 25,
    })
    // A report of this board would change nothing, signed in or not, so none is sent.
    expect(sendReportWithMessages).not.toHaveBeenCalled()
  })

  it('a choice made for one case does not carry over to another, or come back with its own', async () => {
    withGyms()
    renderSetup()
    await chooseGym(SAME_WITH_SETS)
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    fireEvent.click(box(ANGLE_WRONG)!)
    fireEvent.click(screen.getByRole('button', { name: '40°' })) // the draft matches again
    expect(boxes()).toEqual([])
    // Now the hold sets contradict: that box starts unticked, whatever was ticked before.
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' }))
    expect(box(HOLD_SETS_WRONG)).toHaveAttribute('aria-checked', 'false')
    fireEvent.click(box(HOLD_SETS_WRONG)!)
    // Still the same case with one more set off: the tick stays.
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set B' }))
    expect(box(HOLD_SETS_WRONG)).toHaveAttribute('aria-checked', 'true')
    // Back at the other angle the earlier tick is gone, and so is this one after it.
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    expect(box(ANGLE_WRONG)).toHaveAttribute('aria-checked', 'false')
    expect(box(BOTH_ANGLES)).toHaveAttribute('aria-checked', 'false')
    fireEvent.click(screen.getByRole('button', { name: '40°' }))
    expect(box(HOLD_SETS_WRONG)).toHaveAttribute('aria-checked', 'false')
    fireEvent.click(addBoardButton())

    await act(async () => {})
    expect(h.rpc).toEqual([])
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()
  })

  // ── The gym lists boards, none of this type: signed in ────────────────────────────
  it('signed in: says the board will be added, and "Add board" reports it', async () => {
    withGyms()
    // As the database answers a further board (supabase/migrations/tests/0019_gyms_rls.sql, AE2).
    h.answers.report_gym_setup = {
      result: 'applied',
      state: 'confirmed',
      boards: [
        { layout_id: 3, angle: 25, hold_sets: null, state: 'confirmed' },
        { layout_id: 5, angle: 40, hold_sets: null, state: 'reported' },
      ],
    }
    setAuth(SIGNED_IN)
    renderSetup()
    await chooseGym(OTHER)
    const row = screen.getByRole('group', { name: GYM_ROW })
    expect(row).toHaveTextContent('Listed with MoonBoard 2024 at 25°')
    expect(gymRow().getByText(WILL_BE_ADDED)).toBeInTheDocument()
    expect(boxes()).toEqual([])
    expect(signInButton()).toBeNull()
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    expect(sendReportWithMessages).toHaveBeenCalledTimes(1)
    expect(sendReportWithMessages).toHaveBeenCalledWith(
      { id: 'gym-0002', name: 'Karbin' },
      expect.objectContaining({ layoutId: 5, angle: 40, holdSetsChanged: false }),
    )
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()
    await waitFor(() => expect(sent()).toEqual(['report_gym_setup']))
    expect(h.rpc[0].args).toMatchObject({ p_gym_id: 'gym-0002', p_layout_id: 5, p_angle: 40, p_hold_sets: null })
    await waitFor(() =>
      expect(toast.success).toHaveBeenCalledWith('Thanks. Other climbers can now find this board at Karbin.', {
        action: undefined,
      }),
    )
    // The gym then has both boards on this device, the new one as a climber's report.
    expect(savedGym('gym-0002')?.boards).toEqual([
      { layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' },
      { layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019', state: 'reported' },
    ])
    expect(savedGym('gym-0002')?.state).toBeUndefined()
  })

  it('signed in, the database refuses the account: says so with no sign-in to offer, and takes the answer’s list', async () => {
    withGyms()
    // As the database answers (0019_gyms_rls.sql, AE3 and AE9), here for a gym whose list moved on.
    h.answers.report_gym_setup = {
      result: 'sign_in_needed',
      state: 'confirmed',
      boards: [
        { layout_id: 3, angle: 40, hold_sets: null, state: 'confirmed' },
        { layout_id: 4, angle: 25, hold_sets: null, state: 'reported' },
      ],
    }
    setAuth(SIGNED_IN)
    renderSetup()
    await chooseGym(OTHER)
    fireEvent.click(addBoardButton())

    await waitFor(() =>
      expect(toast.info).toHaveBeenCalledWith('Your board was not added to Karbin. This account cannot add boards to gyms.', {
        action: undefined,
      }),
    )
    expect(toast.success).not.toHaveBeenCalled()
    expect(getAddedBoardIds()).toEqual([5])
    expect(savedGym('gym-0002')?.boards).toEqual([
      { layoutId: 3, angle: 40, boardName: 'MoonBoard 2024' },
      { layoutId: 4, angle: 25, boardName: 'MoonBoard Masters 2017', state: 'reported' },
    ])
  })

  it('signed in with an old list: "already known" ends without an error and updates the gym', async () => {
    withGyms()
    // Someone else added the board since this device read the list (0019_gyms_rls.sql, AE4).
    h.answers.report_gym_setup = {
      result: 'already_known',
      state: 'confirmed',
      boards: [
        { layout_id: 3, angle: 25, hold_sets: null, state: 'confirmed' },
        { layout_id: 5, angle: 25, hold_sets: null, state: 'confirmed' },
      ],
    }
    setAuth(SIGNED_IN)
    renderSetup()
    await chooseGym(OTHER)
    fireEvent.click(addBoardButton())

    await waitFor(() =>
      expect(toast.info).toHaveBeenCalledWith('Karbin is listed with a Masters 2019 at 25°.', { action: undefined }),
    )
    expect(getAddedBoardIds()).toEqual([5])
    expect(savedGym('gym-0002')?.boards).toHaveLength(2)
  })

  it('signed in on a day with no room for more boards: says it was not added today and updates the gym', async () => {
    withGyms()
    // The limit on further boards carries the gym's list (0019_gyms_rls.sql, AE8).
    h.answers.report_gym_setup = {
      result: 'limit',
      state: 'confirmed',
      boards: [{ layout_id: 3, angle: 40, hold_sets: null, state: 'confirmed' }],
    }
    setAuth(SIGNED_IN)
    renderSetup()
    await chooseGym(OTHER)
    fireEvent.click(addBoardButton())

    await waitFor(() =>
      expect(toast.info).toHaveBeenCalledWith('Your board was not added to Karbin today. Try again tomorrow.', {
        action: undefined,
      }),
    )
    await expect(vi.mocked(sendReportWithMessages).mock.results[0].value).resolves.toEqual({ result: 'further-limit' })
    expect(getAddedBoardIds()).toEqual([5])
    expect(savedGym('gym-0002')?.boards).toEqual([{ layoutId: 3, angle: 40, boardName: 'MoonBoard 2024' }])
  })

  it('an answer without a list leaves the gym’s boards on the device as they were', async () => {
    withGyms()
    h.answers.report_gym_setup = { result: 'sign_in_needed' }
    setAuth(SIGNED_IN)
    renderSetup()
    await chooseGym(TWO_OTHERS)
    const before = localStorage.getItem(GYMS_SAVED_KEY)
    fireEvent.click(addBoardButton())

    await waitFor(() => expect(toast.info).toHaveBeenCalledTimes(1))
    expect(localStorage.getItem(GYMS_SAVED_KEY)).toBe(before)
  })

  // ── The gym lists boards, none of this type: signed out ───────────────────────────
  it('signed out: offers sign-in and "this gym also has this board"; untouched it sends nothing', async () => {
    withGyms()
    renderSetup()
    await chooseGym(TWO_OTHERS)
    const row = screen.getByRole('group', { name: GYM_ROW })
    expect(row).toHaveTextContent('Listed with MoonBoard 2024 at 25°')
    expect(row).toHaveTextContent('Listed with MoonBoard Masters 2017 at 25°')
    expect(row).toHaveTextContent('Reported by a climber')
    expect(signInButton()).toBeInTheDocument()
    expect(boxes()).toHaveLength(1)
    expect(box(ALSO_HAS)).toHaveAttribute('aria-checked', 'false')
    expect(row).not.toHaveTextContent(WILL_BE_ADDED)
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    await act(async () => {})
    expect(h.rpc).toEqual([])
    expect(sendReportWithMessages).not.toHaveBeenCalled()
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()
  })

  it('signed out, ticked: flags the gym as having one more board, about no listed board', async () => {
    withGyms()
    h.answers.flag_gym_setup = { result: 'sent' }
    renderSetup()
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    await chooseGym(OTHER)
    fireEvent.click(box(ALSO_HAS)!)
    expect(box(ALSO_HAS)).toHaveAttribute('aria-checked', 'true')
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    expect(sendFlagOrReportWithMessages).toHaveBeenCalledWith(
      { id: 'gym-0002', name: 'Karbin' },
      expect.objectContaining({ layoutId: 5, angle: 25, holdSetsChanged: false }),
      { about: null, addition: true },
    )
    expect(sendReportWithMessages).not.toHaveBeenCalled()
    await waitFor(() => expect(sent()).toEqual(['flag_gym_setup']))
    expect(h.rpc[0].args).toMatchObject({
      p_gym_id: 'gym-0002',
      p_layout_id: 5,
      p_angle: 25,
      p_hold_sets: null,
      p_note: ADDITION,
      p_about_layout_id: null,
      p_about_angle: null,
    })
    await waitFor(() => expect(toast.success).toHaveBeenCalledWith("Thanks. We'll check Karbin.", { action: undefined }))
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
    fireEvent.click(box(ALSO_HAS)!)
    fireEvent.click(addBoardButton())

    await waitFor(() => expect(sent()).toEqual(['flag_gym_setup', 'report_gym_setup']))
    expect(h.rpc[1].args).toMatchObject({ p_gym_id: 'gym-0002', p_layout_id: 5, p_angle: 40, p_hold_sets: null })
    await waitFor(() =>
      expect(toast.success).toHaveBeenCalledWith('Thanks. Other climbers can now find this board at Karbin.', {
        action: undefined,
      }),
    )
  })

  it('unticks the box when another gym is chosen', async () => {
    const SECOND: Gym = { ...OTHER, id: 'gym-0009', name: 'Klättercentret' }
    withGyms([...GYMS, SECOND])
    renderSetup()
    await chooseGym(OTHER)
    fireEvent.click(box(ALSO_HAS)!)
    await chooseGym(SECOND, () => changeButton(OTHER))
    expect(changeButton(SECOND)).toBeInTheDocument()
    expect(box(ALSO_HAS)).toHaveAttribute('aria-checked', 'false')
  })

  // ── Signing in from the step ──────────────────────────────────────────────────────
  it('signing in inside the step keeps the angle, the hold sets and the gym, and "Add board" then reports', async () => {
    withGyms()
    h.answers.report_gym_setup = {
      result: 'applied',
      state: 'confirmed',
      boards: [
        { layout_id: 3, angle: 25, hold_sets: null, state: 'confirmed' },
        { layout_id: 5, angle: 25, hold_sets: [18, 19, 21, 22, 23], state: 'reported' },
      ],
    }
    renderSetup()
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' })) // 17 off
    await chooseGym(OTHER)
    fireEvent.click(box(ALSO_HAS)!) // what a signed-out climber could say; moot once signed in
    fireEvent.click(signInButton()!)
    expect(signInDialog()).toBeInTheDocument()
    // The step is still there under the dialog, with nothing sent or stored.
    expect(h.rpc).toEqual([])
    expect(getAddedBoardIds()).toEqual([])

    setAuth(SIGNED_IN) // the session lands
    await waitFor(() => expect(signInDialog()).toBeNull())
    expect(gymRow().getByText(WILL_BE_ADDED)).toBeInTheDocument()
    expect(signInButton()).toBeNull()
    expect(boxes()).toEqual([])
    expect(changeButton(OTHER)).toBeInTheDocument()
    expect(pressed('25°')).toBe('true')
    expect(pressed('Hold Set A')).toBe('false')
    expect(bar().getByText('25° · 5 of 6 hold sets')).toBeInTheDocument()

    fireEvent.click(addBoardButton())
    await waitFor(() => expect(sent()).toEqual(['report_gym_setup']))
    expect(h.rpc[0].args).toMatchObject({
      p_gym_id: 'gym-0002',
      p_layout_id: 5,
      p_angle: 25,
      p_hold_sets: [18, 19, 21, 22, 23],
    })
    expect(sendFlagOrReportWithMessages).not.toHaveBeenCalled()
    expect(getAngle(MASTERS_2019)).toBe(25)
  })

  it('a sign-in that is dismissed leaves the step as it was', async () => {
    withGyms()
    renderSetup()
    await chooseGym(OTHER)
    fireEvent.click(signInButton()!)
    fireEvent.click(screen.getByRole('button', { name: 'Not now' }))
    expect(signInDialog()).toBeNull()
    expect(signInButton()).toBeInTheDocument()
    expect(box(ALSO_HAS)).toHaveAttribute('aria-checked', 'false')
    expect(h.rpc).toEqual([])
    expect(getAddedBoardIds()).toEqual([])
  })

  // ── While the session is being restored ───────────────────────────────────────────
  describe('while the session is still being restored', () => {
    let restored = () => {}
    beforeEach(() => {
      h.auth = { status: 'signedOut', isRestoring: true }
      h.sessionHold = new Promise<void>((resolve) => (restored = resolve))
    })

    it('shows the listed boards and neither row, and offers them once the status is known', async () => {
      withGyms()
      renderSetup()
      await chooseGym(OTHER)
      const row = screen.getByRole('group', { name: GYM_ROW })
      expect(row).toHaveTextContent('Listed with MoonBoard 2024 at 25°')
      expect(row).not.toHaveTextContent(WILL_BE_ADDED)
      expect(signInButton()).toBeNull()
      expect(boxes()).toEqual([])

      setAuth({ status: 'signedOut' })
      expect(signInButton()).toBeInTheDocument()
      expect(box(ALSO_HAS)).not.toBeNull()
      setAuth(SIGNED_IN)
      expect(gymRow().getByText(WILL_BE_ADDED)).toBeInTheDocument()
      expect(signInButton()).toBeNull()
    })

    it('a press adds the board at once and sends the report once the climber turns out signed in', async () => {
      withGyms()
      h.answers.report_gym_setup = {
        result: 'applied',
        state: 'confirmed',
        boards: [
          { layout_id: 3, angle: 25, hold_sets: null, state: 'confirmed' },
          { layout_id: 5, angle: 40, hold_sets: null, state: 'reported' },
        ],
      }
      renderSetup()
      await chooseGym(OTHER)
      fireEvent.click(addBoardButton())

      // The board is on the device and the page has moved on; nothing has left yet.
      expect(getAddedBoardIds()).toEqual([5])
      expect(h.navigate).toHaveBeenCalledTimes(1)
      expect(sendReportOnceSignedIn).toHaveBeenCalledTimes(1)
      await act(async () => {})
      expect(h.rpc).toEqual([])

      h.session = { user: { id: 'user-1' } }
      await act(async () => restored())
      await waitFor(() => expect(sent()).toEqual(['report_gym_setup']))
      expect(h.rpc[0].args).toMatchObject({ p_gym_id: 'gym-0002', p_layout_id: 5, p_angle: 40 })
      await waitFor(() => expect(toast.success).toHaveBeenCalledTimes(1))
    })

    it('a press sends nothing once the climber turns out signed out', async () => {
      withGyms()
      renderSetup()
      await chooseGym(OTHER)
      fireEvent.click(addBoardButton())
      expect(getAddedBoardIds()).toEqual([5])

      h.session = null
      await act(async () => restored())
      await expect(vi.mocked(sendReportOnceSignedIn).mock.results[0].value).resolves.toBeNull()
      expect(h.rpc).toEqual([])
      expect(toast.success).not.toHaveBeenCalled()
      expect(toast.info).not.toHaveBeenCalled()
    })

    it('the first board of a gym does not wait: it needs no account', async () => {
      withGyms()
      renderSetup()
      await chooseGym(UNCONFIRMED)
      expect(gymRow().getByText(/No board is listed for this gym yet/)).toBeInTheDocument()
      fireEvent.click(addBoardButton())
      await waitFor(() => expect(sent()).toEqual(['report_gym_setup']))
      expect(sendReportOnceSignedIn).not.toHaveBeenCalled()
    })
  })

  // ── The add never waits ────────────────────────────────────────────────────────────
  it('adding the board finishes when the report never answers', async () => {
    withGyms()
    h.hold = new Promise<void>(() => {})
    setAuth(SIGNED_IN)
    renderSetup()
    await chooseGym(OTHER)
    fireEvent.click(addBoardButton())

    expect(getAddedBoardIds()).toEqual([5])
    expect(getActiveBoardId()).toBe(5)
    expect(h.navigate).toHaveBeenCalledWith(
      expect.objectContaining({ to: '/board/$layoutId/catalog', params: { layoutId: '5' }, replace: true }),
    )
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(toast.success).not.toHaveBeenCalled()
    expect(toast.info).not.toHaveBeenCalled()
  })

  it('with sending off nothing leaves, whatever the step offered', async () => {
    withGyms()
    localStorage.removeItem(GYM_REPORTS_DEV_KEY)
    setAuth(SIGNED_IN)
    const further = renderSetup()
    await chooseGym(OTHER)
    expect(gymRow().getByText(WILL_BE_ADDED)).toBeInTheDocument()
    fireEvent.click(addBoardButton())
    await waitFor(() => expect(vi.mocked(sendReportWithMessages).mock.results[0]?.type).toBe('return'))
    await expect(vi.mocked(sendReportWithMessages).mock.results[0].value).resolves.toEqual({ result: 'unavailable' })
    further.unmount()

    removeBoard(5)
    renderSetup()
    await chooseGym(AT_25)
    fireEvent.click(box(BOTH_ANGLES)!)
    fireEvent.click(addBoardButton())
    await waitFor(() => expect(vi.mocked(sendFlagOrReportWithMessages).mock.results[0]?.type).toBe('return'))
    await vi.mocked(sendFlagOrReportWithMessages).mock.results[0].value
    expect(getAddedBoardIds()).toEqual([5])
    expect(h.rpc).toEqual([])
    expect(toast.success).not.toHaveBeenCalled()
    expect(toast.info).not.toHaveBeenCalled()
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
