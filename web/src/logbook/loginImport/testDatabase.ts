// A stand-in for the database, for tests that run the real store and components of the import
// by login. Use it with
//   vi.mock('../../supabase/client', async () => (await import('./testDatabase')).fakeClientModule)

import type { ImportJob, ImportOverview } from './loginImportStore'

type Answer = { data: unknown; error: { message: string } | null }
type Handler = (args?: Record<string, unknown>) => unknown

const SIGNED_IN = { access_token: 'tok', user: { id: 'user-1', app_metadata: {} } }

export const db = {
  session: SIGNED_IN as typeof SIGNED_IN | null,
  /** What the overview answers; null = the read fails. */
  overview: null as ImportOverview | null,
  calls: [] as { name: string; args?: Record<string, unknown> }[],
  handlers: {} as Record<string, Handler>,
  tables: {} as Record<string, unknown[]>,
}

export function resetDatabase(): void {
  db.session = SIGNED_IN
  db.overview = null
  db.calls = []
  // The account has a profile, so that the app does not ask for one over the screen under test.
  db.tables = { profiles: [{ id: 'user-1', handle: 'climber', display_name: 'Climber' }] }
  db.handlers = {
    logbook_import_overview: () =>
      db.overview ? { data: db.overview, error: null } : { data: null, error: { message: 'down' } },
    request_logbook_import: () => ({ data: { result: 'ok' }, error: null }),
    cancel_logbook_import: () => ({ data: { result: 'ok' }, error: null }),
    remove_imported_climbs: () => ({ data: { result: 'ok' }, error: null }),
  }
}

export const callsTo = (name: string) => db.calls.filter((c) => c.name === name)

// A table read answers with these rows, whatever is chained onto it. The account has a
// profile, so that the app does not ask for one over the screen under test.
const query = (rows: unknown[]): unknown => {
  const q: unknown = new Proxy(
    {},
    {
      get: (_t, prop) =>
        prop === 'then'
          ? (resolve: (a: Answer) => void) => resolve({ data: rows, error: null })
          : () => q,
    },
  )
  return q
}

const channel = { on: () => channel, subscribe: () => channel }

export const fakeClientModule = {
  isConfigured: true,
  supabase: {
    auth: {
      getSession: async () => ({ data: { session: db.session }, error: null }),
      onAuthStateChange: (cb: (event: string, session: unknown) => void) => {
        cb('INITIAL_SESSION', db.session)
        return { data: { subscription: { unsubscribe: () => {} } } }
      },
    },
    realtime: { setAuth: () => {} },
    channel: () => channel,
    removeChannel: () => {},
    from: (table: string) => query(db.tables[table] ?? []),
    rpc: async (name: string, args?: Record<string, unknown>) => {
      db.calls.push({ name, args })
      const handler = db.handlers[name]
      return handler ? handler(args) : { data: null, error: null }
    },
  },
}

export function job(over: Partial<ImportJob> = {}): ImportJob {
  return {
    id: 'job-1',
    status: 'queued',
    stage: null,
    code: null,
    counts: null,
    created_at: '2026-12-20T10:00:00Z',
    finished_at: null,
    removed_at: null,
    seen: false,
    ...over,
  }
}
export function overview(over: Partial<ImportOverview> = {}): ImportOverview {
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
export const succeeded = job({
  status: 'succeeded',
  finished_at: '2026-12-20T12:00:00Z',
  counts: { added: 1104, already_there: 62, waiting: 17, left_out: 1 },
})
