// Fetch every gym and wall the Kilter app syncs, check the list, and write it as one raw
// JSON file. Hand-run, with a dedicated, empty Kilter account; see the "Fetch the Kilter
// gyms" runbook entry in docs/gym-directory.md.
//
//   read -rs KILTER_PASSWORD; export KILTER_PASSWORD
//   KILTER_USERNAME=... npm run fetch [-- --out <path>]
//   unset KILTER_PASSWORD
//
// The login and sync follow hangtime's api/kilter.client.ts
// (github.com/Stevie-Ray/hangtime-climbing-boards), with two changes: the password grant
// runs once before syncing, so a wrong password never turns into repeated login attempts,
// and rows are read raw from PowerSync's row storage, every key the server sends.
//
// Only I/O lives here. Checking, shaping, summarising and the login limit are in lib.mjs.

import { mkdtemp, mkdir, rename, rm, writeFile } from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import { parseArgs } from 'node:util'
import { PowerSyncDatabase, Schema, Table, column } from '@powersync/node'
import {
  checkRecords,
  credentialSource,
  formatSummary,
  nodeVersionOk,
  redact,
  rowsToRecords,
  shapeDocument,
  summarise,
} from './lib.mjs'

const AUTH_URL = 'https://idp.kiltergrips.com/realms/kilter/protocol/openid-connect/token'
const SYNC_ENDPOINT = 'https://sync1.kiltergrips.com'
const CLIENT_ID = 'kilter'
const SCOPE = 'openid offline_access'
const LOGIN_TIMEOUT_MS = 10_000
const SYNC_TIMEOUT_MS = 120_000
const CLOSE_TIMEOUT_MS = 5_000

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
  const lifetimeMs = (Number.isFinite(body.expires_in) && body.expires_in > 0 ? body.expires_in : 300) * 1000
  return {
    endpoint: SYNC_ENDPOINT,
    token: body.access_token,
    expiresAt: new Date(Date.now() + lifetimeMs),
    lifetimeMs,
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
  // The deadline covers connecting too, not only the wait for the first sync.
  const deadline = AbortSignal.timeout(SYNC_TIMEOUT_MS)
  const aborted = new Promise((resolve) => deadline.addEventListener('abort', resolve, { once: true }))
  await Promise.race([db.connect(backend), aborted])
  // waitForFirstSync resolves, not rejects, when its signal aborts, so whether the first
  // sync really finished is read from the status afterwards.
  await db.waitForFirstSync({ signal: deadline })
  if (!db.currentStatus.hasSynced) {
    throw new StopError(`The sync did not finish within ${SYNC_TIMEOUT_MS / 1000} seconds. Nothing was written.`)
  }
  const gyms = rowsToRecords(await db.getAll('SELECT id, data FROM ps_data__gyms ORDER BY id'))
  const walls = rowsToRecords(await db.getAll('SELECT id, data FROM ps_data__walls ORDER BY id'))
  return { gyms, walls }
}

// What the run made and must remove: the database, the temp dir, a half-written output.
const owned = { db: null, dir: null, partial: null, written: false }
let cleaning = null

// The file appears whole or not at all: written next to its place, then renamed over it.
async function writeAtomically(file, text) {
  await mkdir(path.dirname(file), { recursive: true })
  const partial = `${file}.partial-${process.pid}`
  owned.partial = partial
  await writeFile(partial, text)
  await rename(partial, file)
  owned.partial = null
  owned.written = true
}

// Close the database and delete the temp dir and any half-written output: after success,
// a failed check, an error or Ctrl-C. Every caller shares one run, so a signal that
// arrives while main's own cleanup is under way waits for it to finish.
function cleanUp() {
  cleaning ??= (async () => {
    const { db, dir, partial } = owned
    if (db) {
      try {
        await Promise.race([db.close(), new Promise((resolve) => setTimeout(resolve, CLOSE_TIMEOUT_MS).unref())])
      } catch (error) {
        say(`Could not close the database cleanly: ${error.message}`)
      }
    }
    for (const target of [dir, partial]) {
      if (!target) continue
      try {
        await rm(target, { recursive: true, force: true })
      } catch (error) {
        say(`Could not remove ${target}: ${error.message}`)
      }
    }
  })()
  return cleaning
}

let stopping = false
for (const signal of ['SIGINT', 'SIGTERM']) {
  process.on(signal, () => {
    if (stopping) {
      say('Still cleaning up…')
      return
    }
    stopping = true
    say(`\nStopped (${signal}). Cleaning up${owned.written ? '.' : '; nothing was written.'}`)
    cleanUp().finally(() => process.exit(130))
  })
}

async function main() {
  if (!nodeVersionOk(process.versions.node)) {
    throw new StopError(`Node ${process.versions.node} is too old: this script needs Node 22.13 or newer.`)
  }
  const options = readOptions()
  secrets.push(options.password)

  say('Logging in to Kilter…')
  const first = await grant(options.username, options.password)

  // mkdtemp makes the directory owner-only (0700).
  owned.dir = await mkdtemp(path.join(os.tmpdir(), 'kilter-gyms-'))
  say('Syncing the gym list (up to two minutes)…')
  owned.db = openDatabase(owned.dir)
  const backend = {
    fetchCredentials: credentialSource(first, () => grant(options.username, options.password)),
    uploadData: async () => {
      // Read-only: this script never writes back to Kilter.
    },
  }
  const records = await fetchRecords(owned.db, backend)

  const failures = checkRecords(records)
  if (failures.length > 0) {
    say(`The list failed ${failures.length} check(s). Nothing was written.`)
    for (const failure of failures) say(`  - ${failure}`)
    process.exitCode = 1
    return
  }

  const doc = shapeDocument(records, { fetchedAt: new Date().toISOString() })
  await writeAtomically(options.out, `${JSON.stringify(doc, null, 2)}\n`)
  say(`Wrote ${options.out}\n`)
  console.log(formatSummary(summarise(records)))
}

try {
  await main()
} catch (error) {
  say(error instanceof StopError ? error.message : `Failed: ${error?.message ?? error}`)
  process.exitCode = 1
} finally {
  await cleanUp()
  // A worker thread the database failed to stop must not keep the process alive. The timer
  // is unref'd, so it fires only if something else still holds the process open.
  setTimeout(() => process.exit(), 3_000).unref()
}
