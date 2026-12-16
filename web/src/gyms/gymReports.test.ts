import { act, renderHook, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { toast } from 'sonner'
import {
  flagGymSetup,
  flagGymSetupOrReport,
  GYM_REPORTS_DEV_KEY,
  GYM_REPORTS_DEVICE_KEY,
  gymReportsEnabled,
  reportGymSetup,
  reportHoldSets,
  sendFlagOrReportWithMessages,
  sendReportWithMessages,
  setOpenGymOnMap,
  setupsMatch,
} from './gymReports'
import { ensureGymsLoaded, GYMS_SAVED_KEY, resetGymsStore, useGyms, type Gym } from './gymsStore'

// ── The fake Supabase client ───────────────────────────────────────────────────────────
// `rpc` answers from `h`, per function name. The table read behind the gym list always
// fails, so the store shows the saved copy a test puts on the device.
//   configured  false makes the module export a null client (Supabase not set up)
//   answers     what each function returns as `data`
//   error       when set, every call answers with it instead
//   throws      when set, every call rejects (a network failure)
//   hold        when set, every call waits for this promise first
const h = vi.hoisted(() => ({
  configured: true,
  answers: {} as Record<string, unknown>,
  error: null as { message: string; code?: string } | null,
  throws: null as Error | null,
  hold: null as Promise<void> | null,
  rpc: [] as { fn: string; args: Record<string, unknown> }[],
  signals: [] as AbortSignal[],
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

const onHost = (hostname: string) => vi.stubGlobal('location', { hostname })
const answer = (fn: 'report_gym_setup' | 'flag_gym_setup', data: unknown) => (h.answers[fn] = data)
const toasts = () => [
  ...vi.mocked(toast.success).mock.calls,
  ...vi.mocked(toast.info).mock.calls,
  ...vi.mocked(toast.error).mock.calls,
]

/** Load the gym list from a saved copy, as the map page would have. */
async function loadGyms(list: Gym[]) {
  localStorage.setItem(GYMS_SAVED_KEY, JSON.stringify({ v: 1, gyms: list }))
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

  it('carry no position', async () => {
    await reportGymSetup(GYM, { layoutId: 5, angle: 40, holdSets: [17], holdSetsChanged: true })
    await flagGymSetup(GYM, { suggestion: { layoutId: 3, angle: 25 }, note: 'Wrong board' })
    expect(Object.keys(h.rpc[0].args).sort()).toEqual(['p_angle', 'p_device_id', 'p_gym_id', 'p_hold_sets', 'p_layout_id'])
    expect(Object.keys(h.rpc[1].args).sort()).toEqual([
      'p_angle',
      'p_device_id',
      'p_gym_id',
      'p_hold_sets',
      'p_layout_id',
      'p_note',
    ])
    expect(JSON.stringify(h.rpc)).not.toMatch(/lat|lng|lon|coord|position|location|accuracy/i)
  })
})

describe('outcomes', () => {
  const listed = { state: 'confirmed', layout_id: 5, angle: 40, hold_sets: [17, 19] }

  it('each report result maps to its outcome', async () => {
    const send = () => reportGymSetup(GYM, { layoutId: 3, angle: 25 })
    answer('report_gym_setup', { result: 'applied', state: 'reported', layout_id: 3, angle: 25, hold_sets: null })
    expect(await send()).toEqual({
      result: 'applied',
      setup: { state: 'reported', layoutId: 3, angle: 25, holdSets: null },
    })
    answer('report_gym_setup', { result: 'already_known', ...listed })
    expect(await send()).toEqual({
      result: 'already-known',
      setup: { state: 'confirmed', layoutId: 5, angle: 40, holdSets: [17, 19] },
    })
    answer('report_gym_setup', { result: 'already_sent' })
    expect(await send()).toEqual({ result: 'already-sent' })
    answer('report_gym_setup', { result: 'limit' })
    expect(await send()).toEqual({ result: 'limit' })
    answer('report_gym_setup', { result: 'invalid' })
    expect(await send()).toEqual({ result: 'invalid' })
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
    // "Already known" must say what is listed.
    answer('report_gym_setup', { result: 'already_known' })
    expect(await reportGymSetup(GYM, { layoutId: 3, angle: 25 })).toEqual({ result: 'unavailable' })
    answer('report_gym_setup', { result: 'already_known', state: 'closed', layout_id: 3, angle: 25 })
    expect(await reportGymSetup(GYM, { layoutId: 3, angle: 25 })).toEqual({ result: 'unavailable' })
  })

  it('an applied answer that leaves out the setup is the sent setup, reported', async () => {
    answer('report_gym_setup', { result: 'applied' })
    expect(await reportGymSetup(GYM, { layoutId: 5, angle: 40, holdSets: [19, 17], holdSetsChanged: true })).toEqual({
      result: 'applied',
      setup: { state: 'reported', layoutId: 5, angle: 40, holdSets: [17, 19] },
    })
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
  it('an applied report updates the gym to reported with the sent setup', async () => {
    const hook = await loadGyms([gym(1), gym(2), gym(3)])
    answer('report_gym_setup', { result: 'applied', state: 'reported', layout_id: 5, angle: 40, hold_sets: [17, 19] })
    await act(async () => {
      await reportGymSetup(GYM, { layoutId: 5, angle: 40, holdSets: [19, 17], holdSetsChanged: true })
    })
    expect(hook.result.current.gyms[1]).toEqual({
      ...gym(2),
      state: 'reported',
      layoutId: 5,
      angle: 40,
      boardName: 'MoonBoard Masters 2019',
      holdSets: [17, 19],
    })
    expect(hook.result.current.gyms[0]).toEqual(gym(1))
  })

  it('an already-known answer updates the gym to the listed setup', async () => {
    const hook = await loadGyms([gym(1), gym(2)])
    answer('report_gym_setup', { result: 'already_known', state: 'confirmed', layout_id: 3, angle: 25, hold_sets: null })
    await act(async () => {
      await reportGymSetup(GYM, { layoutId: 5, angle: 40 })
    })
    expect(hook.result.current.gyms[1]).toEqual({ ...gym(2), layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' })
  })

  it('any other outcome, and a flag, leave the list alone', async () => {
    const hook = await loadGyms([gym(1), gym(2, { layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' })])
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
  const a = { layoutId: 5, angle: 40 }

  it('matches the same board and angle when one side does not know the hold sets', () => {
    expect(setupsMatch(a, { ...a })).toBe(true)
    expect(setupsMatch({ ...a, holdSets: [17, 19] }, a)).toBe(true)
    expect(setupsMatch(a, { ...a, holdSets: [17, 19] })).toBe(true)
    expect(setupsMatch({ ...a, holdSets: null }, { ...a, holdSets: [17] })).toBe(true)
    expect(setupsMatch({ ...a, holdSets: [] }, { ...a, holdSets: [17] })).toBe(true)
  })

  it('matches the same hold sets in another order', () => {
    expect(setupsMatch({ ...a, holdSets: [19, 17] }, { ...a, holdSets: [17, 19] })).toBe(true)
    expect(setupsMatch({ ...a, holdSets: new Set([19, 17]) }, { ...a, holdSets: [17, 19, 17] })).toBe(true)
  })

  it('does not match a different angle or board', () => {
    expect(setupsMatch({ layoutId: 3, angle: 40 }, { layoutId: 3, angle: 25 })).toBe(false)
    expect(setupsMatch({ layoutId: 3, angle: 40 }, { layoutId: 5, angle: 40 })).toBe(false)
  })

  it('does not match different known hold sets', () => {
    expect(setupsMatch({ ...a, holdSets: [17, 19] }, { ...a, holdSets: [17, 18] })).toBe(false)
    expect(setupsMatch({ ...a, holdSets: [17] }, { ...a, holdSets: [17, 19] })).toBe(false)
  })

  it('treats a selection the climber did not change as not known', () => {
    const untouched = { ...a, holdSets: [17, 18, 19, 21, 22, 23], holdSetsChanged: false }
    expect(setupsMatch(untouched, { ...a, holdSets: [17, 19] })).toBe(true)
    expect(setupsMatch({ ...untouched, holdSetsChanged: true }, { ...a, holdSets: [17, 19] })).toBe(false)
  })

  it('takes a gym from the list as a side', () => {
    const listed = gym(2, { layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019', holdSets: [17, 19] })
    expect(setupsMatch({ ...a, holdSets: [19, 17], holdSetsChanged: true }, listed)).toBe(true)
    // A gym with no setup matches nothing.
    expect(setupsMatch(a, gym(1))).toBe(false)
  })
})

describe('report messages', () => {
  const place = { id: GYM, name: 'Klatreverket' }
  const draft = { layoutId: 3, angle: 25 }
  const APPLIED = { result: 'applied', state: 'reported', layout_id: 3, angle: 25, hold_sets: null }
  const KNOWN = { result: 'already_known', state: 'confirmed', layout_id: 5, angle: 40, hold_sets: null }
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

  it('already known with a board the app does not have still says it is listed', async () => {
    answer('report_gym_setup', { ...KNOWN, layout_id: 99 })
    await sendReportWithMessages(place, draft)
    expect(toasts()).toHaveLength(1)
    expect(vi.mocked(toast.info).mock.calls[0][0]).toBe('Klatreverket already has a board listed.')
  })

  it.each([
    ['applied', APPLIED],
    ['already known', KNOWN],
    ['already known with a board the app lacks', { ...KNOWN, layout_id: 99 }],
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
      args: { p_gym_id: GYM, p_layout_id: 5, p_angle: 40, p_hold_sets: [17, 19], p_note: null },
    })
  })

  it('that returns no setup is followed by a report of the same setup', async () => {
    answer('flag_gym_setup', { result: 'no_setup' })
    answer('report_gym_setup', { result: 'applied', state: 'reported', layout_id: 5, angle: 40, hold_sets: [17, 19] })
    expect(await flagGymSetupOrReport(GYM, draft)).toEqual({
      sent: 'report',
      outcome: { result: 'applied', setup: { state: 'reported', layoutId: 5, angle: 40, holdSets: [17, 19] } },
    })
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
    answer('report_gym_setup', { result: 'applied', state: 'reported', layout_id: 5, angle: 40, hold_sets: null })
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
