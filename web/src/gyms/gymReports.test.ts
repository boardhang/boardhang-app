import { act, renderHook, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { toast } from 'sonner'
import {
  ADDITION_NOTE,
  flagGymSetup,
  flagGymSetupOrReport,
  GYM_REPORTS_DEV_KEY,
  GYM_REPORTS_DEVICE_KEY,
  gymReportsEnabled,
  hasSession,
  reportGymSetup,
  reportHoldSets,
  sendFlagOrReportWithMessages,
  sendReportOnceSignedIn,
  sendReportWithMessages,
  setOpenGymOnMap,
  setupsMatch,
} from './gymReports'
import { ensureGymsLoaded, GYMS_SAVED_KEY, resetGymsStore, useGyms, type Gym, type GymBoard } from './gymsStore'

// ── The fake Supabase client ───────────────────────────────────────────────────────────
// `rpc` answers from `h`, per function name. The table read behind the gym list always
// fails, so the store shows the saved copy a test puts on the device.
//   configured  false makes the module export a null client (Supabase not set up)
//   answers     what each function returns as `data`
//   error       when set, every call answers with it instead
//   throws      when set, every call rejects (a network failure)
//   hold        when set, every call waits for this promise first
//   session     what the client's session read answers: a session, or null for signed out
//   sessionThrows  when set, the session read rejects
//   sessionHold    when set, the session read waits for this promise first
const h = vi.hoisted(() => ({
  configured: true,
  answers: {} as Record<string, unknown>,
  error: null as { message: string; code?: string } | null,
  throws: null as Error | null,
  hold: null as Promise<void> | null,
  rpc: [] as { fn: string; args: Record<string, unknown> }[],
  signals: [] as AbortSignal[],
  session: null as { user: { id: string } } | null,
  sessionThrows: null as Error | null,
  sessionHold: null as Promise<void> | null,
  sessionReads: 0,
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
      abortSignal: async (signal: AbortSignal) => {
        h.rpc.push({ fn, args })
        h.signals.push(signal)
        if (h.hold) await h.hold
        if (h.throws) throw h.throws
        if (h.error) return { data: null, error: h.error }
        return { data: h.answers[fn] ?? null, error: null }
      },
    }),
    auth: {
      getSession: async () => {
        h.sessionReads += 1
        if (h.sessionHold) await h.sessionHold
        if (h.sessionThrows) throw h.sessionThrows
        return { data: { session: h.session }, error: null }
      },
    },
  }
  return {
    get supabase() {
      return h.configured ? builder : null
    },
    isConfigured: true,
  }
})

vi.mock('sonner', () => ({
  toast: { success: vi.fn(), info: vi.fn(), error: vi.fn() },
}))

// ── Fixtures ───────────────────────────────────────────────────────────────────────────
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/
const GYM = 'gym-0002'
const gym = (n: number, over: Partial<Gym> = {}): Gym => ({
  id: `gym-000${n}`,
  name: `Gym ${n}`,
  city: 'Town',
  country: 'Land',
  lat: 10,
  lng: 20,
  ...over,
})

const NAMES: Record<number, string> = { 3: 'MoonBoard 2024', 4: 'MoonBoard Masters 2017', 5: 'MoonBoard Masters 2019' }
/** One board of a gym, as the gym list carries it. */
const board = (layoutId: number, angle: number, over: Partial<GymBoard> = {}): GymBoard => ({
  layoutId,
  angle,
  boardName: NAMES[layoutId],
  ...over,
})
/** One entry of a gym's `boards`, as the database answers with it. */
const entry = (layoutId: number, angle: number, holdSets: number[] | null = null, state = 'confirmed') => ({
  layout_id: layoutId,
  angle,
  hold_sets: holdSets,
  state,
})

const onHost = (hostname: string) => vi.stubGlobal('location', { hostname })
const answer = (fn: 'report_gym_setup' | 'flag_gym_setup', data: unknown) => (h.answers[fn] = data)
const toasts = () => [
  ...vi.mocked(toast.success).mock.calls,
  ...vi.mocked(toast.info).mock.calls,
  ...vi.mocked(toast.error).mock.calls,
]

/** Load the gym list from a saved copy, as the map page would have. */
async function loadGyms(list: Gym[]) {
  localStorage.setItem(GYMS_SAVED_KEY, JSON.stringify({ v: 2, gyms: list }))
  const hook = renderHook(() => useGyms())
  act(() => ensureGymsLoaded())
  await waitFor(() => expect(hook.result.current.status).toBe('loaded'))
  return hook
}

beforeEach(() => {
  localStorage.clear()
  resetGymsStore()
  h.configured = true
  h.answers = {}
  h.error = null
  h.throws = null
  h.hold = null
  h.rpc = []
  h.signals = []
  h.session = null
  h.sessionThrows = null
  h.sessionHold = null
  h.sessionReads = 0
  vi.mocked(toast.success).mockClear()
  vi.mocked(toast.info).mockClear()
  vi.mocked(toast.error).mockClear()
  onHost('www.boardhang.app')
})

afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('the device id', () => {
  it('is created once, kept on the device and reused', async () => {
    answer('report_gym_setup', { result: 'already_sent' })
    answer('flag_gym_setup', { result: 'sent' })
    await reportGymSetup(GYM, { layoutId: 3, angle: 40 })
    const kept = localStorage.getItem(GYM_REPORTS_DEVICE_KEY)
    expect(kept).toMatch(UUID)
    await flagGymSetup('gym-0003')
    await reportGymSetup('gym-0004', { layoutId: 3, angle: 40 })
    expect(h.rpc.map((call) => call.args.p_device_id)).toEqual([kept, kept, kept])
    expect(localStorage.getItem(GYM_REPORTS_DEVICE_KEY)).toBe(kept)
  })

  it('replaces a kept value that is not a UUID', async () => {
    localStorage.setItem(GYM_REPORTS_DEVICE_KEY, 'nonsense')
    await flagGymSetup(GYM)
    expect(h.rpc[0].args.p_device_id).toMatch(UUID)
    expect(localStorage.getItem(GYM_REPORTS_DEVICE_KEY)).toBe(h.rpc[0].args.p_device_id)
  })

  it('is a version 4 UUID where the browser has no randomUUID', async () => {
    // A page that is not a secure context (a developer's build on a LAN address).
    const getRandomValues = vi.fn((bytes: Uint8Array) => bytes.fill(0xff))
    vi.stubGlobal('crypto', { getRandomValues })
    answer('report_gym_setup', { result: 'already_sent' })
    await reportGymSetup(GYM, { layoutId: 5, angle: 40 })
    const sent = h.rpc[0].args.p_device_id as string
    expect(getRandomValues).toHaveBeenCalledTimes(1)
    expect(sent).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/)
    expect(sent).toBe('ffffffff-ffff-4fff-bfff-ffffffffffff')
    expect(localStorage.getItem(GYM_REPORTS_DEVICE_KEY)).toBe(sent)
  })

  it('with storage blocked makes no call and the result is unavailable', async () => {
    vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
      throw new Error('denied')
    })
    expect(await reportGymSetup(GYM, { layoutId: 3, angle: 40 })).toEqual({ result: 'unavailable' })
    expect(await flagGymSetup(GYM)).toEqual({ result: 'unavailable' })
    expect(h.rpc).toEqual([])
  })

  it('with storage that cannot be written makes no call', async () => {
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new Error('quota')
    })
    expect(await reportGymSetup(GYM, { layoutId: 3, angle: 40 })).toEqual({ result: 'unavailable' })
    expect(h.rpc).toEqual([])
  })
})

describe('hold sets', () => {
  it('are sent as the sorted filterable ids when the selection was changed', async () => {
    // 20 is Screw-on Feet on the Masters 2019: it owns no grid hold, so it is not filterable.
    await reportGymSetup(GYM, { layoutId: 5, angle: 40, holdSets: new Set([22, 20, 17]), holdSetsChanged: true })
    expect(h.rpc[0].args.p_hold_sets).toEqual([17, 22])
    await flagGymSetup(GYM, { suggestion: { layoutId: 3, angle: 25, holdSets: [6, 5, 6], holdSetsChanged: true } })
    expect(h.rpc[1].args.p_hold_sets).toEqual([5, 6])
  })

  it('are sent as null when the selection was not changed', async () => {
    await reportGymSetup(GYM, { layoutId: 5, angle: 40, holdSets: [17, 18], holdSetsChanged: false })
    await reportGymSetup(GYM, { layoutId: 5, angle: 40, holdSets: [17, 18] })
    await reportGymSetup(GYM, { layoutId: 5, angle: 40 })
    await flagGymSetup(GYM, { suggestion: { layoutId: 5, angle: 40, holdSets: [17, 18] } })
    expect(h.rpc.map((call) => call.args.p_hold_sets)).toEqual([null, null, null, null])
  })

  it('reportHoldSets is the one rule: sorted, no repeats, null when not known', () => {
    expect(reportHoldSets({ layoutId: 3, angle: 40, holdSets: [7, 5, 5], holdSetsChanged: true })).toEqual([5, 7])
    expect(reportHoldSets({ layoutId: 3, angle: 40, holdSets: [7, 5] })).toBeNull()
    expect(reportHoldSets({ layoutId: 3, angle: 40, holdSets: [], holdSetsChanged: true })).toBeNull()
    expect(reportHoldSets({ layoutId: 3, angle: 40, holdSetsChanged: true })).toBeNull()
  })
})

describe('the requests', () => {
  it('a report sends the gym, the device, the board and the angle', async () => {
    await reportGymSetup(GYM, { layoutId: 3, angle: 25 })
    expect(h.rpc).toEqual([
      {
        fn: 'report_gym_setup',
        args: { p_gym_id: GYM, p_device_id: expect.stringMatching(UUID), p_layout_id: 3, p_angle: 25, p_hold_sets: null },
      },
    ])
  })

  it('a flag with nothing filled in sends no suggestion and no note', async () => {
    await flagGymSetup(GYM)
    await flagGymSetup(GYM, { note: '   ' })
    const empty = {
      p_gym_id: GYM,
      p_device_id: expect.stringMatching(UUID),
      p_layout_id: null,
      p_angle: null,
      p_hold_sets: null,
      p_note: null,
      p_about_layout_id: null,
      p_about_angle: null,
    }
    expect(h.rpc).toEqual([
      { fn: 'flag_gym_setup', args: empty },
      { fn: 'flag_gym_setup', args: empty },
    ])
  })

  it('a flag sends the suggested board and angle and the trimmed note', async () => {
    await flagGymSetup(GYM, { suggestion: { layoutId: 7, angle: 40 }, note: '  It is the Mini now. ' })
    expect(h.rpc[0].args).toMatchObject({ p_layout_id: 7, p_angle: 40, p_hold_sets: null, p_note: 'It is the Mini now.' })
  })

  it('a flag about one listed board names it by its type and angle', async () => {
    await flagGymSetup(GYM, { suggestion: { layoutId: 5, angle: 40 }, about: { layoutId: 5, angle: 25 } })
    expect(h.rpc[0].args).toMatchObject({ p_layout_id: 5, p_angle: 40, p_about_layout_id: 5, p_about_angle: 25, p_note: null })
    await flagGymSetup(GYM, { note: 'gone', about: null })
    expect(h.rpc[1].args).toMatchObject({ p_about_layout_id: null, p_about_angle: null })
  })

  it('a flag that reports one more board starts its note with the fixed sentence', async () => {
    // The owner's `flags` command tells such a flag by this exact start
    // (ADDITION_PREFIX in scripts/gym_admin.py): change both together.
    expect(ADDITION_NOTE).toBe('This gym also has this board.')
    await flagGymSetup(GYM, { suggestion: { layoutId: 4, angle: 25 }, addition: true })
    await flagGymSetup(GYM, { suggestion: { layoutId: 4, angle: 25 }, addition: true, note: '  Next to the 2019. ' })
    await flagGymSetup(GYM, { suggestion: { layoutId: 4, angle: 25 }, addition: false, note: 'Next to the 2019.' })
    expect(h.rpc.map((call) => call.args.p_note)).toEqual([
      'This gym also has this board.',
      'This gym also has this board. Next to the 2019.',
      'Next to the 2019.',
    ])
  })

  it('carry no position and no account', async () => {
    await reportGymSetup(GYM, { layoutId: 5, angle: 40, holdSets: [17], holdSetsChanged: true })
    await flagGymSetup(GYM, { suggestion: { layoutId: 3, angle: 25 }, note: 'Wrong board', about: { layoutId: 3, angle: 40 } })
    expect(Object.keys(h.rpc[0].args).sort()).toEqual(['p_angle', 'p_device_id', 'p_gym_id', 'p_hold_sets', 'p_layout_id'])
    expect(Object.keys(h.rpc[1].args).sort()).toEqual([
      'p_about_angle',
      'p_about_layout_id',
      'p_angle',
      'p_device_id',
      'p_gym_id',
      'p_hold_sets',
      'p_layout_id',
      'p_note',
    ])
    expect(JSON.stringify(h.rpc)).not.toMatch(/lat|lng|lon|coord|position|location|accuracy|user|account|email/i)
  })
})

describe('outcomes', () => {
  it('each report result maps to its outcome', async () => {
    const send = () => reportGymSetup(GYM, { layoutId: 3, angle: 25 })
    answer('report_gym_setup', { result: 'applied', state: 'reported', boards: [entry(3, 25, null, 'reported')] })
    expect(await send()).toEqual({ result: 'applied' })
    // "Already known": the gym lists this board type, here at another angle.
    answer('report_gym_setup', { result: 'already_known', state: 'confirmed', boards: [entry(3, 40, [6, 5]), entry(5, 40)] })
    expect(await send()).toEqual({ result: 'already-known', board: board(3, 40, { holdSets: [5, 6] }) })
    answer('report_gym_setup', { result: 'already_sent' })
    expect(await send()).toEqual({ result: 'already-sent' })
    answer('report_gym_setup', { result: 'limit' })
    expect(await send()).toEqual({ result: 'limit' })
    answer('report_gym_setup', { result: 'invalid' })
    expect(await send()).toEqual({ result: 'invalid' })
    // The gym lists boards of other types: adding one more takes an account, and has a
    // limit of its own, which is told from the general one by the list it carries.
    answer('report_gym_setup', { result: 'sign_in_needed', state: 'confirmed', boards: [entry(5, 40)] })
    expect(await send()).toEqual({ result: 'sign-in-needed' })
    answer('report_gym_setup', { result: 'limit', state: 'confirmed', boards: [entry(5, 40)] })
    expect(await send()).toEqual({ result: 'further-limit' })
    // Without a list the refusal is still a refusal, and the limit is the general one.
    answer('report_gym_setup', { result: 'sign_in_needed' })
    expect(await send()).toEqual({ result: 'sign-in-needed' })
    answer('report_gym_setup', { result: 'limit', state: 'confirmed' })
    expect(await send()).toEqual({ result: 'limit' })
  })

  it('already known names the entry at the climber’s angle when the gym has the type at two', async () => {
    const tilting = { result: 'already_known', state: 'confirmed', boards: [entry(3, 40), entry(3, 25, null, 'reported')] }
    answer('report_gym_setup', tilting)
    expect(await reportGymSetup(GYM, { layoutId: 3, angle: 25 })).toEqual({
      result: 'already-known',
      board: board(3, 25, { state: 'reported' }),
    })
    expect(await reportGymSetup('gym-0003', { layoutId: 3, angle: 40 })).toEqual({
      result: 'already-known',
      board: board(3, 40),
    })
  })

  it('each flag result maps to its outcome', async () => {
    const results = { sent: 'sent', already_sent: 'already-sent', limit: 'limit', invalid: 'invalid', no_setup: 'no-setup' }
    for (const [result, outcome] of Object.entries(results)) {
      answer('flag_gym_setup', { result })
      expect(await flagGymSetup(GYM)).toEqual({ result: outcome })
    }
  })

  it('an unknown gym is unavailable', async () => {
    answer('report_gym_setup', { result: 'unknown_gym' })
    answer('flag_gym_setup', { result: 'unknown_gym' })
    expect(await reportGymSetup(GYM, { layoutId: 3, angle: 25 })).toEqual({ result: 'unavailable' })
    expect(await flagGymSetup(GYM)).toEqual({ result: 'unavailable' })
  })

  it('a network error and a database error are unavailable, not thrown', async () => {
    h.throws = new TypeError('Failed to fetch')
    expect(await reportGymSetup(GYM, { layoutId: 3, angle: 25 })).toEqual({ result: 'unavailable' })
    expect(await flagGymSetup(GYM)).toEqual({ result: 'unavailable' })
    h.throws = null
    h.error = { message: 'function does not exist', code: 'PGRST202' }
    expect(await reportGymSetup(GYM, { layoutId: 3, angle: 25 })).toEqual({ result: 'unavailable' })
    expect(await flagGymSetup(GYM)).toEqual({ result: 'unavailable' })
    expect(h.rpc).toHaveLength(4)
  })

  it('a call that gets no answer in 15 s is unavailable, and is cancelled', async () => {
    vi.useFakeTimers()
    h.hold = new Promise<void>(() => {})
    const settled = vi.fn()
    void reportGymSetup(GYM, { layoutId: 5, angle: 40 }).then(settled)
    void flagGymSetup(GYM).then(settled)
    await vi.advanceTimersByTimeAsync(14_000)
    expect(h.rpc).toHaveLength(2)
    expect(settled).not.toHaveBeenCalled()
    await vi.advanceTimersByTimeAsync(1_500)
    expect(settled.mock.calls).toEqual([[{ result: 'unavailable' }], [{ result: 'unavailable' }]])
    expect(h.signals.map((signal) => signal.aborted)).toEqual([true, true])
  })

  it('a null client is unavailable and makes no call', async () => {
    h.configured = false
    expect(await reportGymSetup(GYM, { layoutId: 3, angle: 25 })).toEqual({ result: 'unavailable' })
    expect(await flagGymSetup(GYM)).toEqual({ result: 'unavailable' })
    expect(h.rpc).toEqual([])
  })

  it('an answer of any other shape is unavailable', async () => {
    const shapes = [null, 'applied', [], {}, { result: 'weird' }, { result: 'sent' }, { result: 'no_setup' }]
    for (const shape of shapes) {
      answer('report_gym_setup', shape)
      expect(await reportGymSetup(GYM, { layoutId: 3, angle: 25 })).toEqual({ result: 'unavailable' })
    }
    for (const shape of [null, 'sent', {}, { result: 'applied' }, { result: 'already_known' }]) {
      answer('flag_gym_setup', shape)
      expect(await flagGymSetup(GYM)).toEqual({ result: 'unavailable' })
    }
  })

  it('an answer without the gym’s list keeps its result and names no board', async () => {
    const send = () => reportGymSetup(GYM, { layoutId: 3, angle: 25 })
    answer('report_gym_setup', { result: 'applied' })
    expect(await send()).toEqual({ result: 'applied' })
    for (const shape of [{}, { state: 'confirmed' }, { state: 'confirmed', boards: 'x' }, { boards: [entry(5, 40)] }]) {
      answer('report_gym_setup', { result: 'already_known', ...shape })
      expect(await send()).toEqual({ result: 'already-known', board: null })
    }
  })
})

// The answers `report_gym_setup` gives, copied as they are from the assertions of
// supabase/migrations/tests/0019_gyms_rls.sql. If the function's answer changes shape, that
// file's assertions change, and these must be copied again.
describe('the database’s answers, as its own test asserts them', () => {
  const read = (text: string) => JSON.parse(text) as unknown
  const m17 = board(4, 25, { holdSets: [11, 12], state: 'reported' })
  const m19 = (angle: number, over: Partial<GymBoard> = {}) => board(5, angle, over)

  /** Send one report of `draft` with this answer, and give the outcome and the gym after it. */
  async function sendWith(text: string, draft: { layoutId: number; angle: number }, before: Partial<Gym> = {}) {
    resetGymsStore()
    const hook = await loadGyms([gym(1), gym(2, before)])
    answer('report_gym_setup', read(text))
    let outcome: unknown
    await act(async () => {
      outcome = await reportGymSetup(GYM, draft)
    })
    const after = hook.result.current.gyms[1]
    hook.unmount()
    return { outcome, after }
  }

  it('applied, for the first board of a gym (AE1)', async () => {
    const { outcome, after } = await sendWith(
      `{"result": "applied", "state": "reported",
        "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "reported"}]}`,
      { layoutId: 5, angle: 40 },
    )
    expect(outcome).toEqual({ result: 'applied' })
    expect(after).toEqual({ ...gym(2), state: 'reported', boards: [m19(40, { state: 'reported' })] })
  })

  it('applied, for a further board of a confirmed gym (AE2)', async () => {
    const { outcome, after } = await sendWith(
      `{"result": "applied", "state": "confirmed",
        "boards": [{"layout_id": 4, "angle": 25, "hold_sets": [11, 12], "state": "reported"},
                   {"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}`,
      { layoutId: 4, angle: 25 },
      { boards: [m19(40)] },
    )
    expect(outcome).toEqual({ result: 'applied' })
    // Both boards, the new one as a climber's report, and the gym still confirmed.
    expect(after).toEqual({ ...gym(2), boards: [m17, m19(40)] })
  })

  it('already known, for a listed board type at another angle (AE4)', async () => {
    const { outcome, after } = await sendWith(
      `{"result": "already_known", "state": "confirmed",
        "boards": [{"layout_id": 5, "angle": 25, "hold_sets": null, "state": "confirmed"}]}`,
      { layoutId: 5, angle: 40 },
    )
    expect(outcome).toEqual({ result: 'already-known', board: m19(25) })
    expect(after).toEqual({ ...gym(2), boards: [m19(25)] })
  })

  it('already known, for a listed board with other hold sets (AE5)', async () => {
    const { outcome, after } = await sendWith(
      `{"result": "already_known", "state": "confirmed",
        "boards": [{"layout_id": 3, "angle": 40, "hold_sets": [5, 6], "state": "confirmed"}]}`,
      { layoutId: 3, angle: 40 },
    )
    expect(outcome).toEqual({ result: 'already-known', board: board(3, 40, { holdSets: [5, 6] }) })
    expect(after).toEqual({ ...gym(2), boards: [board(3, 40, { holdSets: [5, 6] })] })
  })

  it('sign in needed, for a further board from a signed-out caller (AE3)', async () => {
    const { outcome, after } = await sendWith(
      `{"result": "sign_in_needed", "state": "confirmed",
        "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}`,
      { layoutId: 4, angle: 25 },
    )
    expect(outcome).toEqual({ result: 'sign-in-needed' })
    // This device thought the gym had no board: it takes the list all the same.
    expect(after).toEqual({ ...gym(2), boards: [m19(40)] })
  })

  it('the limit on further boards, which carries the gym’s list (AE8)', async () => {
    const { outcome, after } = await sendWith(
      `{"result": "limit", "state": "confirmed",
        "boards": [{"layout_id": 5, "angle": 40, "hold_sets": null, "state": "confirmed"}]}`,
      { layoutId: 4, angle: 25 },
      { state: 'reported', boards: [m19(40, { state: 'reported' })] },
    )
    expect(outcome).toEqual({ result: 'further-limit' })
    expect(after).toEqual({ ...gym(2), boards: [m19(40)] })
  })

  it('the general limit, which carries none', async () => {
    const { outcome, after } = await sendWith(`{"result": "limit"}`, { layoutId: 4, angle: 25 }, { boards: [m19(40)] })
    expect(outcome).toEqual({ result: 'limit' })
    expect(after).toEqual({ ...gym(2), boards: [m19(40)] })
  })
})

describe('the session', () => {
  it('is there or not, as the client says once it has restored it', async () => {
    expect(await hasSession()).toBe(false)
    h.session = { user: { id: 'user-1' } }
    expect(await hasSession()).toBe(true)
  })

  it('counts as signed out with no client, a failed read or no answer in time', async () => {
    h.session = { user: { id: 'user-1' } }
    h.configured = false
    expect(await hasSession()).toBe(false)
    h.configured = true
    h.sessionThrows = new Error('storage is blocked')
    expect(await hasSession()).toBe(false)
    h.sessionThrows = null
    vi.useFakeTimers()
    h.sessionHold = new Promise<void>(() => {})
    const settled = vi.fn()
    void hasSession().then(settled)
    await vi.advanceTimersByTimeAsync(14_000)
    expect(settled).not.toHaveBeenCalled()
    await vi.advanceTimersByTimeAsync(1_500)
    expect(settled).toHaveBeenCalledWith(false)
  })
})

describe('a report pressed while the session was being restored', () => {
  const place = { id: GYM, name: 'Klatreverket' }
  const draft = { layoutId: 4, angle: 25 }
  const APPLIED = { result: 'applied', state: 'confirmed', boards: [entry(4, 25, null, 'reported'), entry(5, 40)] }

  it('waits for the session, then is sent with its message when the climber is signed in', async () => {
    let restored = () => {}
    h.sessionHold = new Promise<void>((resolve) => (restored = resolve))
    answer('report_gym_setup', APPLIED)
    const settled = vi.fn()
    void sendReportOnceSignedIn(place, draft).then(settled)
    await new Promise((resolve) => setTimeout(resolve, 20))
    expect(h.rpc).toEqual([])
    expect(settled).not.toHaveBeenCalled()

    h.session = { user: { id: 'user-1' } }
    restored()
    await waitFor(() => expect(settled).toHaveBeenCalledWith({ result: 'applied' }))
    expect(h.rpc.map((call) => call.fn)).toEqual(['report_gym_setup'])
    expect(vi.mocked(toast.success).mock.calls[0][0]).toBe('Thanks. Other climbers can now find this board at Klatreverket.')
  })

  it('sends nothing and says nothing when the climber is signed out', async () => {
    answer('report_gym_setup', APPLIED)
    expect(await sendReportOnceSignedIn(place, draft)).toBeNull()
    expect(h.rpc).toEqual([])
    expect(toasts()).toEqual([])
  })
})

describe('where sending is on', () => {
  it('on the production host it is on', () => {
    expect(gymReportsEnabled()).toBe(true)
  })

  it('on another host with no developer flag no call is made', async () => {
    for (const host of ['localhost', 'boardly-git-feat-x.vercel.app', 'boardhang.app', 'www.boardhang.app.evil.example']) {
      onHost(host)
      expect(gymReportsEnabled()).toBe(false)
      expect(await reportGymSetup(GYM, { layoutId: 3, angle: 25 })).toEqual({ result: 'unavailable' })
      expect(await flagGymSetup(GYM)).toEqual({ result: 'unavailable' })
    }
    expect(h.rpc).toEqual([])
    // Nothing is kept on a device that sends nothing.
    expect(localStorage.getItem(GYM_REPORTS_DEVICE_KEY)).toBeNull()
  })

  it('the developer flag switches a local build on', async () => {
    onHost('localhost')
    localStorage.setItem(GYM_REPORTS_DEV_KEY, '1')
    expect(gymReportsEnabled()).toBe(true)
    answer('flag_gym_setup', { result: 'sent' })
    expect(await flagGymSetup(GYM)).toEqual({ result: 'sent' })
    expect(h.rpc).toHaveLength(1)
    localStorage.setItem(GYM_REPORTS_DEV_KEY, 'true')
    expect(gymReportsEnabled()).toBe(false)
  })
})

describe('the gym list after a report', () => {
  it('an applied report makes the gym reported with the answer’s board', async () => {
    const hook = await loadGyms([gym(1), gym(2), gym(3)])
    answer('report_gym_setup', { result: 'applied', state: 'reported', boards: [entry(5, 40, [17, 19], 'reported')] })
    await act(async () => {
      await reportGymSetup(GYM, { layoutId: 5, angle: 40, holdSets: [19, 17], holdSetsChanged: true })
    })
    expect(hook.result.current.gyms[1]).toEqual({
      ...gym(2),
      state: 'reported',
      boards: [board(5, 40, { holdSets: [17, 19], state: 'reported' })],
    })
    expect(hook.result.current.gyms[0]).toEqual(gym(1))
  })

  it('an already-known answer replaces the gym’s boards with the listed ones', async () => {
    // This device's copy is old: the gym has since got a second board, and the first was confirmed.
    const hook = await loadGyms([gym(1), gym(2, { state: 'reported', boards: [board(5, 40, { state: 'reported' })] })])
    answer('report_gym_setup', {
      result: 'already_known',
      state: 'confirmed',
      boards: [entry(3, 25, null, 'reported'), entry(5, 40)],
    })
    await act(async () => {
      await reportGymSetup(GYM, { layoutId: 5, angle: 40 })
    })
    expect(hook.result.current.gyms[1]).toEqual({
      ...gym(2),
      boards: [board(3, 25, { state: 'reported' }), board(5, 40)],
    })
  })

  it('an answer without a list leaves the gym’s boards as they were', async () => {
    const hook = await loadGyms([gym(1), gym(2, { boards: [board(3, 25)] })])
    const before = hook.result.current.gyms
    for (const result of ['applied', 'already_known', 'sign_in_needed', 'limit']) {
      answer('report_gym_setup', { result })
      await act(async () => {
        await reportGymSetup(GYM, { layoutId: 3, angle: 25 })
      })
      for (const half of [{ state: 'confirmed' }, { boards: [entry(5, 40)] }, { state: 'closed', boards: [] }]) {
        answer('report_gym_setup', { result, ...half })
        await act(async () => {
          await reportGymSetup(GYM, { layoutId: 3, angle: 25 })
        })
      }
    }
    expect(hook.result.current.gyms).toBe(before)
  })

  it('a refusal that carries the gym’s list updates the gym too', async () => {
    const hook = await loadGyms([gym(1), gym(2, { boards: [board(5, 40)] })])
    answer('report_gym_setup', {
      result: 'sign_in_needed',
      state: 'confirmed',
      boards: [entry(3, 25, null, 'reported'), entry(5, 40)],
    })
    await act(async () => {
      await reportGymSetup(GYM, { layoutId: 4, angle: 25 })
    })
    expect(hook.result.current.gyms[1]).toEqual({ ...gym(2), boards: [board(3, 25, { state: 'reported' }), board(5, 40)] })
    answer('report_gym_setup', { result: 'limit', state: 'confirmed', boards: [entry(5, 40)] })
    await act(async () => {
      await reportGymSetup(GYM, { layoutId: 4, angle: 25 })
    })
    expect(hook.result.current.gyms[1]).toEqual({ ...gym(2), boards: [board(5, 40)] })
  })

  it('any other outcome, and a flag, leave the list alone', async () => {
    const hook = await loadGyms([gym(1), gym(2, { boards: [board(3, 25)] })])
    const before = hook.result.current.gyms
    for (const result of ['already_sent', 'limit', 'invalid', 'unknown_gym']) {
      answer('report_gym_setup', { result })
      await act(async () => {
        await reportGymSetup(GYM, { layoutId: 5, angle: 40 })
      })
    }
    answer('flag_gym_setup', { result: 'sent' })
    await act(async () => {
      await flagGymSetup(GYM, { suggestion: { layoutId: 5, angle: 40 } })
    })
    expect(hook.result.current.gyms).toBe(before)
  })
})

describe('setupsMatch', () => {
  const draft = { layoutId: 5, angle: 40 }
  const m19 = (angle: number, holdSets?: number[]) => board(5, angle, holdSets ? { holdSets } : {})
  const lists = (...boards: GymBoard[]) => ({ boards })

  it('finds the board type at the same angle listed, when one side does not know the hold sets', () => {
    expect(setupsMatch(lists(m19(40)), draft)).toEqual({ listed: 'same', entry: m19(40) })
    expect(setupsMatch(lists(m19(40, [17, 19])), draft).listed).toBe('same')
    expect(setupsMatch(lists(m19(40)), { ...draft, holdSets: [17, 19], holdSetsChanged: true }).listed).toBe('same')
    expect(setupsMatch(lists(m19(40, [17])), { ...draft, holdSets: null }).listed).toBe('same')
    expect(setupsMatch(lists(m19(40, [17])), { ...draft, holdSets: [], holdSetsChanged: true }).listed).toBe('same')
  })

  it('finds the same hold sets in another order listed', () => {
    const mine = (holdSets: Iterable<number>) => ({ ...draft, holdSets, holdSetsChanged: true })
    expect(setupsMatch(lists(m19(40, [17, 19])), mine([19, 17])).listed).toBe('same')
    expect(setupsMatch(lists(m19(40, [17, 19])), mine(new Set([19, 17]))).listed).toBe('same')
    expect(setupsMatch(lists(m19(40, [17, 19])), mine([17, 19, 17])).listed).toBe('same')
  })

  it('says the listed entry differs when the type is listed at another angle', () => {
    expect(setupsMatch(lists(m19(25)), draft)).toEqual({ listed: 'differs', entry: m19(25), differs: 'angle' })
    // Whatever the hold sets say: the angle comes first.
    expect(setupsMatch(lists(m19(25, [17])), { ...draft, holdSets: [17], holdSetsChanged: true })).toMatchObject({
      listed: 'differs',
      differs: 'angle',
    })
  })

  it('says the listed entry differs when both sides know the hold sets and they contradict', () => {
    const mine = (holdSets: number[]) => ({ ...draft, holdSets, holdSetsChanged: true })
    expect(setupsMatch(lists(m19(40, [17, 19])), mine([17, 18]))).toEqual({
      listed: 'differs',
      entry: m19(40, [17, 19]),
      differs: 'hold-sets',
    })
    expect(setupsMatch(lists(m19(40, [17])), mine([17, 19])).listed).toBe('differs')
  })

  it('treats a selection the climber did not change as not known', () => {
    const untouched = { ...draft, holdSets: [17, 18, 19, 21, 22, 23], holdSetsChanged: false }
    expect(setupsMatch(lists(m19(40, [17, 19])), untouched).listed).toBe('same')
    expect(setupsMatch(lists(m19(40, [17, 19])), { ...untouched, holdSetsChanged: true }).listed).toBe('differs')
  })

  it('matches either angle of a gym that lists the type at both', () => {
    const tilting = lists(m19(40, [17]), m19(25))
    expect(setupsMatch(tilting, draft)).toEqual({ listed: 'same', entry: m19(40, [17]) })
    expect(setupsMatch(tilting, { layoutId: 5, angle: 25 })).toEqual({ listed: 'same', entry: m19(25) })
    // Each angle is compared with its own entry's hold sets.
    const mine = { holdSets: [19], holdSetsChanged: true }
    expect(setupsMatch(tilting, { ...draft, ...mine })).toMatchObject({ listed: 'differs', differs: 'hold-sets' })
    expect(setupsMatch(tilting, { layoutId: 5, angle: 25, ...mine }).listed).toBe('same')
  })

  it('says the type is not listed when the gym has no entry of it', () => {
    expect(setupsMatch(lists(board(3, 40), board(4, 25)), draft)).toEqual({ listed: 'no' })
    // A gym with no board lists nothing.
    expect(setupsMatch(gym(1), draft)).toEqual({ listed: 'no' })
    expect(setupsMatch(lists(), draft)).toEqual({ listed: 'no' })
  })

  it('picks the entry of the climber’s type out of a gym with other boards', () => {
    const listed = gym(2, { boards: [board(3, 25), board(4, 40), m19(40, [17, 19])] })
    expect(setupsMatch(listed, { ...draft, holdSets: [19, 17], holdSetsChanged: true })).toEqual({
      listed: 'same',
      entry: m19(40, [17, 19]),
    })
    expect(setupsMatch(listed, { layoutId: 3, angle: 40 })).toMatchObject({ listed: 'differs', differs: 'angle' })
  })
})

describe('report messages', () => {
  const place = { id: GYM, name: 'Klatreverket' }
  const draft = { layoutId: 5, angle: 25 }
  const APPLIED = { result: 'applied', state: 'reported', boards: [entry(5, 25, null, 'reported')] }
  const KNOWN = { result: 'already_known', state: 'confirmed', boards: [entry(3, 25), entry(5, 40)] }
  /** The "See it" button of the one message shown, or undefined when it has none. */
  const action = () => (toasts()[0][1] as { action?: { label: string; onClick: () => void } }).action

  afterEach(() => setOpenGymOnMap(null))

  it('applied says other climbers can now find the board at the gym', async () => {
    answer('report_gym_setup', APPLIED)
    expect((await sendReportWithMessages(place, draft)).result).toBe('applied')
    expect(toasts()).toHaveLength(1)
    expect(vi.mocked(toast.success).mock.calls[0][0]).toBe('Thanks. Other climbers can now find this board at Klatreverket.')
  })

  it('already known says what the gym is listed as, with the board’s short name', async () => {
    answer('report_gym_setup', KNOWN)
    await sendReportWithMessages(place, draft)
    expect(toasts()).toHaveLength(1)
    expect(vi.mocked(toast.info).mock.calls[0][0]).toBe('Klatreverket is listed with a Masters 2019 at 40°.')
  })

  it('already known without the gym’s list still says the board is listed', async () => {
    answer('report_gym_setup', { result: 'already_known' })
    await sendReportWithMessages(place, draft)
    expect(toasts()).toHaveLength(1)
    expect(vi.mocked(toast.info).mock.calls[0][0]).toBe('Klatreverket already has this board listed.')
  })

  it.each([
    ['applied', APPLIED],
    ['already known', KNOWN],
    ['already known without the gym’s list', { result: 'already_known' }],
  ])('%s has a "See it" button that opens the gym on the map', async (_name, answered) => {
    const open = vi.fn()
    setOpenGymOnMap(open)
    answer('report_gym_setup', answered)
    await sendReportWithMessages(place, draft)
    expect(action()?.label).toBe('See it')
    // Nothing opens until it is pressed.
    expect(open).not.toHaveBeenCalled()
    action()!.onClick()
    expect(open).toHaveBeenCalledTimes(1)
    expect(open).toHaveBeenCalledWith(GYM)
  })

  it('has no button when nothing can open the map', async () => {
    answer('report_gym_setup', APPLIED)
    await sendReportWithMessages(place, draft)
    answer('report_gym_setup', KNOWN)
    await sendReportWithMessages(place, draft)
    expect(toasts()).toEqual([
      ['Thanks. Other climbers can now find this board at Klatreverket.', { action: undefined }],
      ['Klatreverket is listed with a Masters 2019 at 40°.', { action: undefined }],
    ])
  })

  it('has no button once the way to open the map is taken away again', async () => {
    setOpenGymOnMap(vi.fn())
    setOpenGymOnMap(null)
    answer('report_gym_setup', APPLIED)
    await sendReportWithMessages(place, draft)
    expect(action()).toBeUndefined()
  })

  it('uses the way to open the map that is registered when the message shows', async () => {
    const first = vi.fn()
    const second = vi.fn()
    setOpenGymOnMap(first)
    answer('report_gym_setup', APPLIED)
    await sendReportWithMessages(place, draft)
    setOpenGymOnMap(second)
    action()!.onClick()
    expect(first).toHaveBeenCalledWith(GYM)
    expect(second).not.toHaveBeenCalled()
  })

  describe('when the gym lists other boards and the database did not take this one', () => {
    const REFUSED = { result: 'sign_in_needed', state: 'confirmed', boards: [entry(3, 25)] }

    it('signed out: says to sign in, with "See it" to the gym, where the board can be added', async () => {
      const open = vi.fn()
      setOpenGymOnMap(open)
      answer('report_gym_setup', REFUSED)
      expect((await sendReportWithMessages(place, draft)).result).toBe('sign-in-needed')
      expect(toasts()).toHaveLength(1)
      expect(vi.mocked(toast.info).mock.calls[0][0]).toBe('Klatreverket lists other boards. Sign in to add yours.')
      expect(action()?.label).toBe('See it')
      action()!.onClick()
      expect(open).toHaveBeenCalledWith(GYM)
    })

    it('signed in: says this account cannot add boards, with nothing to press', async () => {
      setOpenGymOnMap(vi.fn())
      h.session = { user: { id: 'user-1' } }
      answer('report_gym_setup', REFUSED)
      await sendReportWithMessages(place, draft)
      expect(toasts()).toEqual([
        ['Your board was not added to Klatreverket. This account cannot add boards to gyms.', { action: undefined }],
      ])
    })

    it('asks for the session only for this answer', async () => {
      answer('report_gym_setup', APPLIED)
      await sendReportWithMessages(place, draft)
      answer('report_gym_setup', KNOWN)
      await sendReportWithMessages(place, draft)
      answer('report_gym_setup', { result: 'limit' })
      await sendReportWithMessages(place, draft)
      expect(h.sessionReads).toBe(0)
      answer('report_gym_setup', REFUSED)
      await sendReportWithMessages(place, draft)
      expect(h.sessionReads).toBe(1)
    })
  })

  it('the limit on further boards says the board was not added today, with nothing to press', async () => {
    setOpenGymOnMap(vi.fn())
    answer('report_gym_setup', { result: 'limit', state: 'confirmed', boards: [entry(3, 25)] })
    expect((await sendReportWithMessages(place, draft)).result).toBe('further-limit')
    expect(toasts()).toEqual([['Your board was not added to Klatreverket today. Try again tomorrow.', { action: undefined }]])
  })

  it('already sent and invalid say nothing', async () => {
    answer('report_gym_setup', { result: 'already_sent' })
    await sendReportWithMessages(place, draft)
    answer('report_gym_setup', { result: 'invalid' })
    await sendReportWithMessages(place, draft)
    expect(toasts()).toEqual([])
  })

  it('a report that was not sent says nothing: the limit, no connection, sending off', async () => {
    setOpenGymOnMap(vi.fn())
    answer('report_gym_setup', { result: 'limit' })
    expect((await sendReportWithMessages(place, draft)).result).toBe('limit')
    h.throws = new TypeError('Failed to fetch')
    expect((await sendReportWithMessages(place, draft)).result).toBe('unavailable')
    h.throws = null
    onHost('localhost')
    expect((await sendReportWithMessages(place, draft)).result).toBe('unavailable')
    expect(toasts()).toEqual([])
  })
})

describe('a flag from the add flow', () => {
  const place = { id: GYM, name: 'Klatreverket' }
  const draft = { layoutId: 5, angle: 40, holdSets: [19, 17], holdSetsChanged: true }

  it('sends the draft as the suggestion', async () => {
    answer('flag_gym_setup', { result: 'sent' })
    expect(await flagGymSetupOrReport(GYM, draft)).toEqual({ sent: 'flag', outcome: { result: 'sent' } })
    expect(h.rpc).toHaveLength(1)
    expect(h.rpc[0]).toMatchObject({
      fn: 'flag_gym_setup',
      args: {
        p_gym_id: GYM,
        p_layout_id: 5,
        p_angle: 40,
        p_hold_sets: [17, 19],
        p_note: null,
        p_about_layout_id: null,
        p_about_angle: null,
      },
    })
  })

  it('says which listed board it is about, and whether it reports one more board', async () => {
    answer('flag_gym_setup', { result: 'sent' })
    // "The listed angle is wrong": about the listed entry, a correction.
    await flagGymSetupOrReport(GYM, draft, { about: { layoutId: 5, angle: 25 } })
    // "This gym has it at both angles": about the listed entry, an addition.
    await flagGymSetupOrReport(GYM, draft, { about: { layoutId: 5, angle: 25 }, addition: true })
    // "This gym also has this board": about no listed board, an addition.
    await sendFlagOrReportWithMessages(place, draft, { addition: true })
    expect(h.rpc.map((call) => [call.args.p_about_layout_id, call.args.p_about_angle, call.args.p_note])).toEqual([
      [5, 25, null],
      [5, 25, ADDITION_NOTE],
      [null, null, ADDITION_NOTE],
    ])
    for (const call of h.rpc) expect(call.args).toMatchObject({ p_layout_id: 5, p_angle: 40, p_hold_sets: [17, 19] })
    expect(toast.success).toHaveBeenCalledWith("Thanks. We'll check Klatreverket.", { action: undefined })
  })

  it('that returns no setup is followed by a report of the same setup', async () => {
    answer('flag_gym_setup', { result: 'no_setup' })
    answer('report_gym_setup', { result: 'applied', state: 'reported', boards: [entry(5, 40, [17, 19], 'reported')] })
    expect(await flagGymSetupOrReport(GYM, draft)).toEqual({ sent: 'report', outcome: { result: 'applied' } })
    expect(h.rpc.map((call) => call.fn)).toEqual(['flag_gym_setup', 'report_gym_setup'])
    expect(h.rpc[1].args).toMatchObject({ p_gym_id: GYM, p_layout_id: 5, p_angle: 40, p_hold_sets: [17, 19] })
    expect(h.rpc[1].args.p_device_id).toBe(h.rpc[0].args.p_device_id)
  })

  it('no other flag outcome is followed by a report', async () => {
    for (const result of ['sent', 'already_sent', 'limit', 'invalid', 'unknown_gym']) {
      answer('flag_gym_setup', { result })
      expect((await flagGymSetupOrReport(GYM, draft)).sent).toBe('flag')
    }
    expect(h.rpc.every((call) => call.fn === 'flag_gym_setup')).toBe(true)
  })

  it('says so when the flag was sent, with no "See it": nothing on the map has changed', async () => {
    setOpenGymOnMap(vi.fn())
    try {
      answer('flag_gym_setup', { result: 'sent' })
      await sendFlagOrReportWithMessages(place, draft)
      expect(toast.success).toHaveBeenCalledWith("Thanks. We'll check Klatreverket.", { action: undefined })
      expect(toasts()).toHaveLength(1)
    } finally {
      setOpenGymOnMap(null)
    }
  })

  it('says nothing when it was already sent or invalid', async () => {
    answer('flag_gym_setup', { result: 'already_sent' })
    await sendFlagOrReportWithMessages(place, draft)
    answer('flag_gym_setup', { result: 'invalid' })
    await sendFlagOrReportWithMessages(place, draft)
    expect(toasts()).toEqual([])
  })

  it('says nothing when the flag could not be sent', async () => {
    answer('flag_gym_setup', { result: 'limit' })
    expect((await sendFlagOrReportWithMessages(place, draft)).outcome.result).toBe('limit')
    h.throws = new TypeError('Failed to fetch')
    expect((await sendFlagOrReportWithMessages(place, draft)).outcome.result).toBe('unavailable')
    expect(toasts()).toEqual([])
  })

  it('shows the report message when the flag fell back to a report', async () => {
    answer('flag_gym_setup', { result: 'no_setup' })
    answer('report_gym_setup', { result: 'applied', state: 'reported', boards: [entry(5, 40, null, 'reported')] })
    const open = vi.fn()
    setOpenGymOnMap(open)
    try {
      await sendFlagOrReportWithMessages(place, draft)
      expect(toasts()).toHaveLength(1)
      const [text, options] = vi.mocked(toast.success).mock.calls[0] as unknown as [string, { action: { label: string; onClick: () => void } }]
      expect(text).toBe('Thanks. Other climbers can now find this board at Klatreverket.')
      expect(options.action.label).toBe('See it')
      options.action.onClick()
      expect(open).toHaveBeenCalledWith(GYM)
    } finally {
      setOpenGymOnMap(null)
    }
  })
})
