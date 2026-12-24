import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

type Answer = { data: unknown; error: { message: string } | null }
type Handler = (args?: Record<string, unknown>) => Answer | Promise<Answer>

const h = vi.hoisted(() => ({
  configured: true,
  calls: [] as { name: string; args?: Record<string, unknown> }[],
  handlers: {} as Record<string, Handler>,
  sealArgs: [] as string[][],
  sealResult: null as null | { ok: false; reason: string },
  logbookLoads: 0,
}))

vi.mock('../../supabase/client', () => ({
  get supabase() {
    if (!h.configured) return null
    return {
      rpc: async (name: string, args?: Record<string, unknown>) => {
        h.calls.push({ name, args })
        return h.handlers[name](args)
      },
    }
  },
}))

vi.mock('./seal', () => ({
  loginSealer: {
    configured: true,
    keyId: 'key-1',
    seal: async (...args: string[]) => {
      h.sealArgs.push(args)
      return h.sealResult ?? { ok: true, sealed: `sealed-for-${args[0]}`, keyId: 'key-1' }
    },
  },
}))

vi.mock('../ascents', () => ({
  reloadAscents: async () => {
    h.logbookLoads += 1
  },
}))

import {
  ANSWER_LIMIT_MS,
  POLL_MS,
  cancelLoginImport,
  closeLoginImportSheet,
  getLoginImportState,
  markLoginImportSeen,
  openLoginImportSheet,
  refreshLoginImport,
  removeImportedClimbs,
  requestLoginImport,
  retryLoginImport,
  startLoginImport,
  syncLoginImportIdentity,
  type ImportJob,
  type ImportOverview,
} from './loginImportStore'

const ok = (data: unknown): Answer => ({ data, error: null })
const down: Answer = { data: null, error: { message: 'network down' } }

function job(over: Partial<ImportJob> = {}): ImportJob {
  return {
    id: 'job-1',
    status: 'queued',
    stage: null,
    code: null,
    counts: null,
    created_at: '2026-12-23T10:00:00Z',
    finished_at: null,
    removed_at: null,
    seen: false,
    ...over,
  }
}

function overview(over: Partial<ImportOverview> = {}): ImportOverview {
  return {
    available: true,
    open_job: null,
    latest_ending: null,
    paused_until: null,
    too_many_until: null,
    imported_count: 0,
    waiting_count: 0,
    past_imports: [],
    unseen: null,
    ...over,
  }
}

const done = job({ status: 'succeeded', counts: { added: 3, already_there: 0, waiting: 0, left_out: 0 } })

/** What the database would answer to the next overview reads. */
function serve(o: ImportOverview | null): void {
  h.handlers.logbook_import_overview = () => (o ? ok(o) : down)
}
const callsTo = (name: string) => h.calls.filter((c) => c.name === name)
const reads = () => callsTo('logbook_import_overview').length
const flush = () => vi.advanceTimersByTimeAsync(0)

function setVisible(visible: boolean): void {
  Object.defineProperty(document, 'visibilityState', {
    configurable: true,
    get: () => (visible ? 'visible' : 'hidden'),
  })
  document.dispatchEvent(new Event('visibilitychange'))
}

let stop: () => void = () => {}
async function start(o: ImportOverview | null = overview()): Promise<void> {
  serve(o)
  syncLoginImportIdentity('user-1')
  stop = startLoginImport()
  await flush()
}

beforeEach(() => {
  vi.useFakeTimers()
  h.configured = true
  h.calls = []
  h.sealArgs = []
  h.sealResult = null
  h.logbookLoads = 0
  h.handlers = {
    request_logbook_import: () => ok({ result: 'ok' }),
    cancel_logbook_import: () => ok({ result: 'ok' }),
    remove_imported_climbs: () => ok({ result: 'ok', removed: 3, waiting_removed: 1 }),
    logbook_import_mark_seen: () => ok(null),
  }
  serve(overview())
  setVisible(true)
})

afterEach(() => {
  stop()
  stop = () => {}
  syncLoginImportIdentity(null)
  vi.useRealTimers()
})

describe('reading the overview', () => {
  it('is loading until the first answer, then ready', async () => {
    serve(overview({ imported_count: 7 }))
    syncLoginImportIdentity('user-1')
    expect(getLoginImportState().status).toBe('loading')
    stop = startLoginImport()
    await flush()
    expect(getLoginImportState()).toMatchObject({ status: 'ready', overview: { imported_count: 7 } })
  })

  it('makes no call when signed out', async () => {
    stop = startLoginImport()
    await refreshLoginImport()
    await requestLoginImport('me', 'secret')
    await removeImportedClimbs()
    await markLoginImportSeen('job-1')
    expect(h.calls).toEqual([])
    expect(getLoginImportState().status).toBe('inert')
  })

  it('makes no call when Supabase is not configured', async () => {
    h.configured = false
    syncLoginImportIdentity('user-1')
    stop = startLoginImport()
    await requestLoginImport('me', 'secret')
    expect(h.calls).toEqual([])
    expect(getLoginImportState().status).toBe('inert')
  })

  it('reads again when the app comes back to the front', async () => {
    await start()
    setVisible(false)
    expect(reads()).toBe(1)
    setVisible(true)
    await flush()
    expect(reads()).toBe(2)
  })

  it('reads on the timer while a request is open, and only while visible', async () => {
    await start(overview({ open_job: job() }))
    await vi.advanceTimersByTimeAsync(POLL_MS)
    expect(reads()).toBe(2)
    setVisible(false)
    await vi.advanceTimersByTimeAsync(POLL_MS * 3)
    expect(reads()).toBe(2)
  })

  it('runs no timer without an open request, and stops it when the request ends', async () => {
    await start()
    await vi.advanceTimersByTimeAsync(POLL_MS * 3)
    expect(reads()).toBe(1)
    serve(overview({ open_job: job() }))
    await refreshLoginImport()
    serve(overview({ latest_ending: job({ status: 'failed', code: 'service_error' }) }))
    await vi.advanceTimersByTimeAsync(POLL_MS)
    const after = reads()
    await vi.advanceTimersByTimeAsync(POLL_MS * 3)
    expect(reads()).toBe(after)
  })

  it('keeps the overview shown when a read fails, and says so', async () => {
    await start(overview({ imported_count: 7 }))
    serve(null)
    await refreshLoginImport()
    expect(getLoginImportState()).toMatchObject({ status: 'error', overview: { imported_count: 7 } })
  })

  it('retries a failed first read until one succeeds, then stops', async () => {
    await start(null)
    expect(getLoginImportState()).toMatchObject({ status: 'error', overview: null })
    await vi.advanceTimersByTimeAsync(POLL_MS)
    expect(getLoginImportState().status).toBe('error')
    serve(overview())
    await vi.advanceTimersByTimeAsync(POLL_MS)
    expect(getLoginImportState().status).toBe('ready')
    const after = reads()
    await vi.advanceTimersByTimeAsync(POLL_MS * 2)
    expect(reads()).toBe(after)
  })

  it('drops an older answer that arrives after a newer one', async () => {
    await start()
    let answerOld: (a: Answer) => void = () => {}
    h.handlers.logbook_import_overview = () => new Promise((r) => (answerOld = r))
    const old = refreshLoginImport()
    serve(overview({ imported_count: 9 }))
    await refreshLoginImport()
    answerOld(ok(overview({ imported_count: 1 })))
    await old
    expect(getLoginImportState().overview?.imported_count).toBe(9)
  })

  it('drops an answer that was on its way for another account', async () => {
    await start()
    let answer: (a: Answer) => void = () => {}
    h.handlers.logbook_import_overview = () => new Promise((r) => (answer = r))
    const old = refreshLoginImport()
    syncLoginImportIdentity('user-2')
    answer(ok(overview({ imported_count: 5 })))
    await old
    expect(getLoginImportState()).toMatchObject({ userId: 'user-2', status: 'loading', overview: null })
  })
})

describe('answers that come late', () => {
  /** Answers the next calls to `name` by hand, in order. */
  function hold(name: string) {
    const answers: ((a: Answer) => void)[] = []
    h.handlers[name] = () => new Promise((resolve) => answers.push(resolve))
    return answers
  }

  it('drops a read that started before an accepted request', async () => {
    await start()
    const answers = hold('logbook_import_overview')
    void refreshLoginImport()
    await requestLoginImport('me', 'a')
    const sent = callsTo('request_logbook_import')[0].args?.p_job_id
    answers[0](ok(overview()))
    await flush()
    expect(getLoginImportState().overview?.open_job).toMatchObject({ id: sent, status: 'queued' })
  })

  it.each([
    ['a refusal', ok({ result: 'switched_off' })],
    ['no answer', down],
  ])('keeps %s to one account from reaching the next', async (_name, answer) => {
    await start()
    const answers = hold('request_logbook_import')
    const sending = requestLoginImport('me', 'a')
    await flush()
    syncLoginImportIdentity('user-2')
    answers[0](answer)
    await sending
    expect(getLoginImportState()).toMatchObject({ userId: 'user-2', send: { phase: 'idle' } })
    await retryLoginImport()
    expect(callsTo('request_logbook_import')).toHaveLength(1)
  })

  it('offers the retry when a request hangs', async () => {
    await start()
    hold('request_logbook_import')
    const sending = requestLoginImport('me', 'a')
    await vi.advanceTimersByTimeAsync(ANSWER_LIMIT_MS - 1)
    expect(getLoginImportState().send).toEqual({ phase: 'sending' })
    await vi.advanceTimersByTimeAsync(1)
    await sending
    expect(getLoginImportState().send).toEqual({ phase: 'retry' })
  })

  it('reports an error when the first read hangs', async () => {
    hold('logbook_import_overview')
    syncLoginImportIdentity('user-1')
    void refreshLoginImport()
    await vi.advanceTimersByTimeAsync(ANSWER_LIMIT_MS)
    expect(getLoginImportState().status).toBe('error')
  })

  it('takes a canceled request off the screen before the next read is in', async () => {
    await start(overview({ open_job: job() }))
    hold('logbook_import_overview')
    expect(await cancelLoginImport()).toBe('ok')
    expect(getLoginImportState().overview?.open_job).toBeNull()
  })
})

describe('reloading the logbook', () => {
  it('reloads once when a request turns succeeded', async () => {
    await start(overview({ open_job: job({ status: 'running', stage: 'saving' }) }))
    expect(h.logbookLoads).toBe(0)
    serve(overview({ latest_ending: done, past_imports: [done], unseen: done, imported_count: 3 }))
    await refreshLoginImport()
    await refreshLoginImport()
    expect(h.logbookLoads).toBe(1)
  })

  it('reloads for an import that changed climbs without adding any', async () => {
    await start(overview({ open_job: job(), imported_count: 3 }))
    serve(overview({ past_imports: [done], imported_count: 3 }))
    await refreshLoginImport()
    expect(h.logbookLoads).toBe(1)
  })

  it('reloads once when the imported count grows without a request', async () => {
    await start(overview({ imported_count: 3 }))
    serve(overview({ imported_count: 4 }))
    await refreshLoginImport()
    await refreshLoginImport()
    expect(h.logbookLoads).toBe(1)
  })
})

describe('requesting an import', () => {
  it('sends the id, the key id and the locked text, never the login', async () => {
    await start()
    await requestLoginImport('climber@example.com', 'hunter2')
    const [sent] = callsTo('request_logbook_import')
    const jobId = h.sealArgs[0][0]
    expect(jobId).toMatch(/^[0-9a-f-]{36}$/)
    expect(h.sealArgs[0][1]).toBe('user-1')
    expect(sent.args).toEqual({ p_job_id: jobId, p_key_id: 'key-1', p_sealed: `sealed-for-${jobId}` })
    expect(JSON.stringify([h.calls, getLoginImportState()])).not.toMatch(/hunter2|climber@example/)
    expect(getLoginImportState().send).toEqual({ phase: 'idle' })
    await flush()
    expect(reads()).toBe(2)
  })

  it('uses a new id for every request', async () => {
    await start()
    await requestLoginImport('me', 'a')
    await requestLoginImport('me', 'a')
    expect(h.sealArgs[0][0]).not.toBe(h.sealArgs[1][0])
  })

  it('sends one request for two taps', async () => {
    await start()
    const first = requestLoginImport('me', 'a')
    expect(getLoginImportState().send.phase).toBe('sending')
    await Promise.all([first, requestLoginImport('me', 'a')])
    expect(callsTo('request_logbook_import')).toHaveLength(1)
  })

  it.each([
    ['not_invited', undefined],
    ['switched_off', undefined],
    ['open_request', undefined],
    ['paused', '2026-12-24T14:20:00Z'],
    ['too_many', '2026-12-24T09:05:00Z'],
    ['update_app', undefined],
  ])('reports the refusal %s with its until time', async (result, until) => {
    await start()
    h.handlers.request_logbook_import = () => ok({ result, until })
    await requestLoginImport('me', 'a')
    expect(getLoginImportState().send).toEqual({ phase: 'refused', reason: result, until: until ?? null })
    closeLoginImportSheet() // the note is shown outside the sheet, so it stays
    expect(getLoginImportState().send.phase).toBe('refused')
  })

  it.each([
    ['too_long', 'too_long'],
    ['failed', 'seal_failed'],
  ])('sends nothing when the login cannot be locked (%s)', async (reason, shown) => {
    await start()
    h.sealResult = { ok: false, reason }
    await requestLoginImport('me', 'a')
    expect(callsTo('request_logbook_import')).toHaveLength(0)
    expect(getLoginImportState().send).toMatchObject({ phase: 'refused', reason: shown })
  })

  it('offers a retry that sends the same request when the call throws', async () => {
    await start()
    h.handlers.request_logbook_import = () => {
      throw new Error('fetch failed')
    }
    await requestLoginImport('climber@example.com', 'hunter2')
    expect(getLoginImportState().send).toEqual({ phase: 'retry' })
    expect(JSON.stringify(getLoginImportState())).not.toMatch(/hunter2|climber@example/)
    await retryLoginImport()
    expect(getLoginImportState().send).toEqual({ phase: 'retry' })
    h.handlers.request_logbook_import = () => ok({ result: 'ok' })
    await retryLoginImport()
    expect(getLoginImportState().send).toEqual({ phase: 'idle' })
    const sent = callsTo('request_logbook_import').map((c) => c.args)
    expect(sent).toHaveLength(3)
    expect(sent[1]).toEqual(sent[0])
    expect(sent[2]).toEqual(sent[0])
    expect(h.sealArgs).toHaveLength(1)
  })

  it('drops the kept request when the sheet closes', async () => {
    await start()
    h.handlers.request_logbook_import = () => down
    await requestLoginImport('me', 'a')
    closeLoginImportSheet()
    expect(getLoginImportState().send).toEqual({ phase: 'idle' })
    await retryLoginImport()
    expect(callsTo('request_logbook_import')).toHaveLength(1)
  })

  it('says "not sent" when the call fails after the sheet was closed', async () => {
    await start()
    h.handlers.request_logbook_import = () => down
    const sending = requestLoginImport('me', 'a')
    closeLoginImportSheet()
    await sending
    expect(getLoginImportState().send).toMatchObject({ phase: 'refused', reason: 'not_sent' })
  })

  it('offers the retry again when the sheet was opened anew before the call failed', async () => {
    await start()
    h.handlers.request_logbook_import = () => down
    const sending = requestLoginImport('me', 'a')
    closeLoginImportSheet()
    openLoginImportSheet()
    await sending
    expect(getLoginImportState().send).toEqual({ phase: 'retry' })
  })

  it('lets go of a refusal once the open request it was about is shown', async () => {
    await start()
    h.handlers.request_logbook_import = () => ok({ result: 'open_request' })
    await requestLoginImport('me', 'a')
    expect(getLoginImportState().send).toMatchObject({ reason: 'open_request' })
    serve(overview({ open_job: job() }))
    await refreshLoginImport()
    expect(getLoginImportState().send).toEqual({ phase: 'idle' })
  })

  it('lets go of a refusal when a request ends after it, not for an ending known before', async () => {
    const old = job({ id: 'old', status: 'expired' })
    await start(overview({ unseen: old }))
    h.handlers.request_logbook_import = () => ok({ result: 'update_app' })
    await requestLoginImport('me', 'a')
    await flush()
    expect(getLoginImportState().send).toMatchObject({ reason: 'update_app' })
    serve(overview({ unseen: job({ status: 'failed', code: 'service_error' }) }))
    await refreshLoginImport()
    expect(getLoginImportState().send).toEqual({ phase: 'idle' })
  })

  it.each([false, true])(
    'clears the retry or "not sent" when the request arrived after all (closed: %s)',
    async (closed) => {
      await start()
      h.handlers.request_logbook_import = (args) => {
        serve(overview({ open_job: job({ id: args?.p_job_id as string }) }))
        return down
      }
      const sending = requestLoginImport('me', 'a')
      if (closed) closeLoginImportSheet()
      await sending
      await flush()
      expect(getLoginImportState().send).toEqual({ phase: 'idle' })
      await retryLoginImport()
      expect(callsTo('request_logbook_import')).toHaveLength(1)
    },
  )

  it('sends nothing when the account changes while the login is being locked', async () => {
    await start()
    const sending = requestLoginImport('me', 'a')
    syncLoginImportIdentity('user-2')
    await sending
    expect(callsTo('request_logbook_import')).toHaveLength(0)
    expect(getLoginImportState().send).toEqual({ phase: 'idle' })
  })
})

describe('cancel, remove and mark seen', () => {
  it('cancels the open request and reads again', async () => {
    await start(overview({ open_job: job() }))
    serve(overview())
    expect(await cancelLoginImport()).toBe('ok')
    await flush()
    expect(callsTo('cancel_logbook_import')[0].args).toEqual({ p_job_id: 'job-1' })
    expect(getLoginImportState().overview?.open_job).toBeNull()
  })

  it('tells a cancel that came too late from one that got no answer', async () => {
    await start(overview({ open_job: job() }))
    h.handlers.cancel_logbook_import = () => ok({ result: 'not_waiting' })
    expect(await cancelLoginImport()).toBe('not_waiting')
    h.handlers.cancel_logbook_import = () => down
    expect(await cancelLoginImport()).toBe('error')
  })

  it('reloads the logbook once after a removal', async () => {
    await start(overview({ imported_count: 3, waiting_count: 1 }))
    serve(overview())
    expect(await removeImportedClimbs()).toBe('ok')
    await flush()
    expect(h.logbookLoads).toBe(1)
    expect(getLoginImportState().overview).toMatchObject({ imported_count: 0, waiting_count: 0 })
  })

  it('leaves the logbook alone when a removal is refused', async () => {
    await start(overview({ imported_count: 3 }))
    h.handlers.remove_imported_climbs = () => ok({ result: 'open_request' })
    expect(await removeImportedClimbs()).toBe('open_request')
    await flush()
    expect(h.logbookLoads).toBe(0)
  })

  it('reloads the logbook when a removal went through but its answer was lost', async () => {
    await start(overview({ imported_count: 3 }))
    h.handlers.remove_imported_climbs = () => {
      serve(overview())
      return down
    }
    expect(await removeImportedClimbs()).toBe('error')
    await flush()
    expect(h.logbookLoads).toBe(1)
  })

  it('marks a request seen once, however many places show it', async () => {
    await start(overview({ unseen: done }))
    await Promise.all([markLoginImportSeen('job-1'), markLoginImportSeen('job-1')])
    await markLoginImportSeen('job-1')
    expect(callsTo('logbook_import_mark_seen')).toHaveLength(1)
  })

  it('may mark it again when the call failed', async () => {
    await start(overview({ unseen: done }))
    h.handlers.logbook_import_mark_seen = () => down
    await markLoginImportSeen('job-1')
    await markLoginImportSeen('job-1')
    expect(callsTo('logbook_import_mark_seen')).toHaveLength(2)
  })
})
