import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

interface FakeChannel {
  name: string
  opts: { config?: { private?: boolean } }
  handlers: Record<string, () => void>
  statusCb: (status: string) => void
}

const h = vi.hoisted(() => ({
  nullClient: false,
  log: [] as string[],
  channels: [] as FakeChannel[],
  removed: [] as unknown[],
  refreshes: 0,
}))

vi.mock('./loginImportStore', () => ({
  refreshLoginImport: async () => {
    h.refreshes += 1
  },
}))

vi.mock('../../supabase/client', () => ({
  get supabase() {
    if (h.nullClient) return null
    return {
      auth: { getSession: async () => ({ data: { session: { access_token: 'tok' } } }) },
      realtime: { setAuth: (t: string) => h.log.push(`auth:${t}`) },
      channel: (name: string, opts: FakeChannel['opts']) => {
        const ch = {
          name,
          opts,
          handlers: {} as FakeChannel['handlers'],
          statusCb: (() => {}) as FakeChannel['statusCb'],
          on(_type: string, filter: { event: string }, cb: () => void) {
            ch.handlers[filter.event] = cb
            return ch
          },
          subscribe(cb: (status: string) => void) {
            h.log.push(`subscribe:${name}`)
            ch.statusCb = cb
            cb('SUBSCRIBED')
            return ch
          },
        }
        h.channels.push(ch)
        return ch
      },
      removeChannel: (ch: unknown) => h.removed.push(ch),
    }
  },
}))

import { IMPORT_NUDGE_DEBOUNCE_MS, activateLoginImportRealtime } from './loginImportRealtime'

const flush = () => vi.advanceTimersByTimeAsync(0)
const settle = () => vi.advanceTimersByTimeAsync(IMPORT_NUDGE_DEBOUNCE_MS)

beforeEach(() => {
  vi.useFakeTimers()
  h.nullClient = false
  h.log = []
  h.channels = []
  h.removed = []
  h.refreshes = 0
})

afterEach(() => {
  activateLoginImportRealtime(null)
  vi.useRealTimers()
})

describe('loginImportRealtime', () => {
  it("authorizes, then joins the person's own private topic", async () => {
    activateLoginImportRealtime('user-1')
    await flush()
    expect(h.log).toEqual(['auth:tok', 'subscribe:logbook-import:user-1'])
    expect(h.channels[0].opts.config?.private).toBe(true)
  })

  it('reads once for one nudge and once for a burst of three', async () => {
    activateLoginImportRealtime('user-1')
    await flush()
    const nudge = h.channels[0].handlers['import-changed']
    nudge()
    expect(h.refreshes).toBe(0)
    await settle()
    expect(h.refreshes).toBe(1)
    nudge()
    nudge()
    nudge()
    await settle()
    expect(h.refreshes).toBe(2)
  })

  it('reads again after a reconnect, not after the first join', async () => {
    activateLoginImportRealtime('user-1')
    await flush()
    await settle()
    expect(h.refreshes).toBe(0)
    h.channels[0].statusCb('CLOSED')
    h.channels[0].statusCb('SUBSCRIBED')
    await settle()
    expect(h.refreshes).toBe(1)
  })

  it('opens one channel when the account changes away and back during setup', async () => {
    activateLoginImportRealtime('user-1')
    activateLoginImportRealtime(null)
    activateLoginImportRealtime('user-1')
    await flush()
    expect(h.channels).toHaveLength(1)
  })

  it('leaves the channel and ignores what still arrives after signing out', async () => {
    activateLoginImportRealtime('user-1')
    await flush()
    const nudge = h.channels[0].handlers['import-changed']
    nudge()
    activateLoginImportRealtime(null)
    nudge()
    await settle()
    expect(h.removed).toEqual([h.channels[0]])
    expect(h.refreshes).toBe(0)
  })

  it('does nothing without Supabase', async () => {
    h.nullClient = true
    activateLoginImportRealtime('user-1')
    await flush()
    expect(h.channels).toHaveLength(0)
  })
})
