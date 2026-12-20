// Fetch every gym and wall the Kilter app syncs, check the list, and write it as one raw
// JSON file. Hand-run, with a dedicated, empty Kilter account; see the "Fetch the Kilter
// gyms" runbook entry in docs/gym-directory.md.
//
//   read -rs KILTER_PASSWORD; export KILTER_PASSWORD
//   KILTER_USERNAME=... npm run fetch [-- --out <path>]
//
// The login and sync follow hangtime's api/kilter.client.ts
// (github.com/Stevie-Ray/hangtime-climbing-boards), with two changes: the password grant
// runs once before syncing, so a wrong password never turns into repeated login attempts,
// and rows are read raw from PowerSync's row storage, every key the server sends.
//
// Only I/O lives here. Checking, shaping and summarising are in lib.mjs.

import { mkdtemp, mkdir, rm, writeFile } from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import { parseArgs } from 'node:util'
import { PowerSyncDatabase, Schema, Table, column } from '@powersync/node'
import { checkRecords, formatSummary, redact, rowsToRecords, shapeDocument, summarise } from './lib.mjs'

const AUTH_URL = 'https://idp.kiltergrips.com/realms/kilter/protocol/openid-connect/token'
const SYNC_ENDPOINT = 'https://sync1.kiltergrips.com'
const CLIENT_ID = 'kilter'
const SCOPE = 'openid offline_access'
const LOGIN_TIMEOUT_MS = 10_000
const SYNC_TIMEOUT_MS = 120_000
// The one login before syncing, plus a few renewals should the token expire mid-sync.
// Past this the connector refuses without calling the login server.
const MAX_GRANTS = 3

// Only the two public tables. No user-scoped table (logs, ratings, profile) is declared
// or read. The columns are a minimal view; the script reads the raw JSON in
// ps_data__gyms / ps_data__walls, so the server's own key names are kept.
const SCHEMA = new Schema({
  gyms: new Table({ gym_uuid: column.text, name: column.text }),
  walls: new Table({ wall_uuid: column.text, gym_uuid: column.text, product_name: column.text }),
})

class StopError extends Error {}

const secrets = []

function say(message) {
  console.error(redact(message, secrets))
}

function checkNodeVersion() {
  // The node:sqlite path calls DatabaseSync with allowExtension and loadExtension:
  // Node 22.13 or newer, 23.5 or newer on 23.x.
  const [major, minor] = process.versions.node.split('.').map(Number)
  const ok = major > 23 || (major === 23 && minor >= 5) || (major === 22 && minor >= 13)
  if (!ok) throw new StopError(`Node ${process.versions.node} is too old: this script needs Node 22.13 or newer.`)
}

function readOptions() {
  let values
  try {
    ;({ values } = parseArgs({ options: { out: { type: 'string' } }, strict: true, allowPositionals: false }))
  } catch (error) {
    throw new StopError(`${error.message}\nUsage: npm run fetch [-- --out <path>]`)
  }
  const missing = ['KILTER_USERNAME', 'KILTER_PASSWORD'].filter((name) => !process.env[name])
  if (missing.length > 0) {
    const them = missing.length > 1 ? 'them' : 'it'
    throw new StopError(`Missing ${missing.join(' and ')}. Set ${them} for the dedicated Kilter account; see docs/gym-directory.md.`)
  }
  const today = new Date().toISOString().slice(0, 10)
  return {
    username: process.env.KILTER_USERNAME,
    password: process.env.KILTER_PASSWORD,
    out: path.resolve(values.out ?? path.join(import.meta.dirname, 'out', `kilter-gyms-${today}.json`)),
  }
}

// One Keycloak password grant. A refusal reports the HTTP status and Keycloak's error
// code only, never the request or the rest of the answer.
async function grant(username, password) {
  let response
  try {
    response = await fetch(AUTH_URL, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ grant_type: 'password', client_id: CLIENT_ID, username, password, scope: SCOPE }),
      signal: AbortSignal.timeout(LOGIN_TIMEOUT_MS),
    })
  } catch (error) {
    throw new StopError(`Login failed: could not reach the Kilter login server (${error.message}).`)
  }
  if (!response.ok) {
    let code = 'no error code'
    try {
      const body = await response.json()
      if (typeof body?.error === 'string') code = body.error
    } catch {
      // not JSON: keep the status only
    }
    throw new StopError(`Login failed: HTTP ${response.status}, ${code}. No sync was started.`)
  }
  const body = await response.json()
  if (typeof body?.access_token !== 'string' || body.access_token === '') {
    throw new StopError(`Login failed: HTTP ${response.status} but no access token in the answer. No sync was started.`)
  }
  secrets.push(body.access_token)
  if (typeof body.refresh_token === 'string') secrets.push(body.refresh_token)
  const lifetime = Number.isFinite(body.expires_in) ? body.expires_in : 300
  return {
    endpoint: SYNC_ENDPOINT,
    token: body.access_token,
    expiresAt: new Date(Date.now() + Math.max(lifetime - 60, 1) * 1000),
  }
}

// Hands PowerSync the token from the login that already succeeded, and grants again only
// when it is about to expire. PowerSync retries a failing connector forever, so the
// number of grants is capped.
function connector(first, username, password) {
  let credentials = first
  let grants = 1
  return {
    fetchCredentials: async () => {
      if (credentials.expiresAt.getTime() > Date.now() + 30_000) return credentials
      if (grants >= MAX_GRANTS) throw new Error('the Kilter token expired and the renewal limit is reached')
      grants += 1
      credentials = await grant(username, password)
      return credentials
    },
    uploadData: async () => {
      // Read-only: this script never writes back to Kilter.
    },
  }
}

// PowerSync's own log lines, redacted, warnings and errors only.
const logger = {
  log({ level, message, error }) {
    if (level < 40) return
    say(`PowerSync: ${message}${error ? ` (${error.message ?? error})` : ''}`)
  },
}

function openDatabase(dir) {
  return new PowerSyncDatabase({
    schema: SCHEMA,
    database: { dbFilename: 'kilter.db', dbLocation: dir, implementation: { type: 'node:sqlite' } },
    logger,
  })
}

async function fetchRecords(db, backend) {
  await db.connect(backend)
  // waitForFirstSync resolves, not rejects, when its signal aborts, so whether the first
  // sync really finished is read from the status afterwards.
  await db.waitForFirstSync({ signal: AbortSignal.timeout(SYNC_TIMEOUT_MS) })
  if (!db.currentStatus.hasSynced) {
    throw new StopError(`The sync did not finish within ${SYNC_TIMEOUT_MS / 1000} seconds. Nothing was written.`)
  }
  const gyms = rowsToRecords(await db.getAll('SELECT id, data FROM ps_data__gyms'))
  const walls = rowsToRecords(await db.getAll('SELECT id, data FROM ps_data__walls'))
  return { gyms, walls }
}

// Close the database and delete the temp dir: after success, a failed check, an error
// or Ctrl-C. Safe to run twice.
const cleanup = {
  db: null,
  dir: null,
  async run() {
    const { db, dir } = this
    this.db = null
    this.dir = null
    if (db) {
      try {
        await Promise.race([db.close(), new Promise((resolve) => setTimeout(resolve, 5_000).unref())])
      } catch (error) {
        say(`Could not close the database cleanly: ${error.message}`)
      }
    }
    if (dir) await rm(dir, { recursive: true, force: true })
  },
}

for (const signal of ['SIGINT', 'SIGTERM']) {
  process.once(signal, () => {
    say(`\nStopped (${signal}). Cleaning up; nothing was written.`)
    cleanup.run().finally(() => process.exit(130))
  })
}

async function main() {
  checkNodeVersion()
  const options = readOptions()
  secrets.push(options.password)

  say('Logging in to Kilter…')
  const first = await grant(options.username, options.password)

  // mkdtemp makes the directory owner-only (0700).
  cleanup.dir = await mkdtemp(path.join(os.tmpdir(), 'kilter-gyms-'))
  say('Syncing the gym list (up to two minutes)…')
  cleanup.db = openDatabase(cleanup.dir)
  const records = await fetchRecords(cleanup.db, connector(first, options.username, options.password))

  const failures = checkRecords(records)
  if (failures.length > 0) {
    say(`The list failed ${failures.length} check(s). Nothing was written.`)
    for (const failure of failures) say(`  - ${failure}`)
    process.exitCode = 1
    return
  }

  const doc = shapeDocument(records, { fetchedAt: new Date().toISOString() })
  await mkdir(path.dirname(options.out), { recursive: true })
  await writeFile(options.out, `${JSON.stringify(doc, null, 2)}\n`)
  say(`Wrote ${options.out}\n`)
  console.log(formatSummary(summarise(records)))
}

try {
  await main()
} catch (error) {
  say(error instanceof StopError ? error.message : `Failed: ${error?.message ?? error}`)
  process.exitCode = 1
} finally {
  await cleanup.run()
}
