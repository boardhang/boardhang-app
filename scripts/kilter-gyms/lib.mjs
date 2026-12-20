// Pure logic for fetch-kilter-gyms.mjs: check, shape and summarise the raw gym and wall
// records. No I/O here, so the tests need no login and no network.
//
// A row is the server's own JSON record for a gym or a wall, with PowerSync's row id
// added as `id`: { id, gym_uuid, name, ... }. Keys stay exactly as the server sends them.

// The Kilter app listed 1,169 gyms on 2026-12-20. Fewer than this almost always means a
// partial or failed sync, so the run writes nothing.
export const GYM_FLOOR = 1000

const UNKNOWN = 'unknown'

function isRecord(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

function isFilled(value) {
  return typeof value === 'string' ? value.trim() !== '' : value !== null && value !== undefined
}

// A coordinate as a number, or null when it is missing or not a number. A number sent as
// text counts: the server's JSON types are unverified until the first live run.
function coordinate(value) {
  if (typeof value === 'number') return Number.isFinite(value) ? value : null
  if (typeof value === 'string' && value.trim() !== '') {
    const n = Number(value)
    return Number.isFinite(n) ? n : null
  }
  return null
}

// Code-unit order, not localeCompare: the same on every machine, so runs diff cleanly.
function compareText(x, y) {
  if (x < y) return -1
  if (x > y) return 1
  return 0
}

function byKey(key) {
  return (a, b) => compareText(String(a[key] ?? a.id ?? ''), String(b[key] ?? b.id ?? ''))
}

function gymLabel(gym, index) {
  if (isFilled(gym?.gym_uuid)) return `gym ${gym.gym_uuid}`
  if (isFilled(gym?.id)) return `gym at row ${gym.id}`
  return `gym number ${index + 1}`
}

function wallLabel(wall, index) {
  if (isFilled(wall?.wall_uuid)) return `wall ${wall.wall_uuid}`
  if (isFilled(wall?.id)) return `wall at row ${wall.id}`
  return `wall number ${index + 1}`
}

/**
 * Rows of PowerSync's row storage (`ps_data__gyms`, `ps_data__walls`: columns id, data)
 * as records: the row id, then every key of the server's JSON record under its own name.
 * Data that is missing or not a JSON object gives a record with only the id, which the
 * check then refuses by row id.
 */
export function rowsToRecords(rows) {
  return rows.map(({ id, data }) => {
    let parsed = null
    try {
      parsed = typeof data === 'string' ? JSON.parse(data) : null
    } catch {
      parsed = null
    }
    return { id, ...(isRecord(parsed) ? parsed : {}) }
  })
}

/**
 * Every reason the records are not safe to write, or [] when they are. Never throws.
 * Gyms are named by gym_uuid (row id when it is missing), walls by wall_uuid.
 */
export function checkRecords({ gyms, walls }, { floor = GYM_FLOOR } = {}) {
  const failures = []
  const gymList = Array.isArray(gyms) ? gyms : []
  const wallList = Array.isArray(walls) ? walls : []

  if (gymList.length < floor) {
    failures.push(`only ${gymList.length} gyms, fewer than the floor of ${floor}: the sync looks partial`)
  }
  if (wallList.length === 0) {
    failures.push('no walls at all: the walls table did not arrive')
  }

  const seen = new Map()
  gymList.forEach((gym, i) => {
    const label = gymLabel(gym, i)
    if (!isRecord(gym)) {
      failures.push(`${label}: not a record`)
      return
    }
    if (!isFilled(gym.gym_uuid)) {
      failures.push(`${label}: no gym_uuid`)
    } else {
      seen.set(gym.gym_uuid, (seen.get(gym.gym_uuid) ?? 0) + 1)
    }
    if (typeof gym.name !== 'string' || gym.name.trim() === '') {
      failures.push(`${label}: blank or missing name`)
    }
    const lat = coordinate(gym.latitude)
    if (lat === null || lat < -90 || lat > 90) {
      failures.push(`${label}: latitude ${JSON.stringify(gym.latitude ?? null)} is missing or outside -90…90`)
    }
    const lng = coordinate(gym.longitude)
    if (lng === null || lng < -180 || lng > 180) {
      failures.push(`${label}: longitude ${JSON.stringify(gym.longitude ?? null)} is missing or outside -180…180`)
    }
  })
  for (const [uuid, count] of seen) {
    if (count > 1) failures.push(`duplicate gym_uuid ${uuid} (${count} gyms)`)
  }

  wallList.forEach((wall, i) => {
    const label = wallLabel(wall, i)
    if (!isRecord(wall)) {
      failures.push(`${label}: not a record`)
      return
    }
    if (!isFilled(wall.product_name)) failures.push(`${label}: no product_name`)
  })

  return failures
}

/**
 * The output document. Call it only on records that passed checkRecords, so every gym
 * has a present, unique gym_uuid. Gyms sorted by gym_uuid, walls by wall_uuid, so two
 * runs diff cleanly. Walls whose gym_uuid matches no gym go to orphan_walls.
 */
export function shapeDocument({ gyms, walls }, { fetchedAt }) {
  const wallsByGym = new Map(gyms.map((gym) => [gym.gym_uuid, []]))
  const orphans = []
  for (const wall of walls) {
    const list = isFilled(wall.gym_uuid) ? wallsByGym.get(wall.gym_uuid) : undefined
    ;(list ?? orphans).push({ ...wall })
  }

  const shaped = [...gyms].sort(byKey('gym_uuid')).map((gym) => ({
    ...gym,
    walls: wallsByGym.get(gym.gym_uuid).sort(byKey('wall_uuid')),
  }))

  return {
    source: 'Kilter app sync (sync1.kiltergrips.com)',
    fetched_at: fetchedAt,
    counts: { gyms: gyms.length, walls: walls.length, orphan_walls: orphans.length },
    gyms: shaped,
    orphan_walls: orphans.sort(byKey('wall_uuid')),
  }
}

function tally(values) {
  const counts = new Map()
  for (const value of values) {
    const key = isFilled(value) ? String(value).trim() : UNKNOWN
    counts.set(key, (counts.get(key) ?? 0) + 1)
  }
  // Most first, then by name, so the printout is stable.
  return [...counts].sort((a, b) => b[1] - a[1] || compareText(a[0], b[0]))
}

function keyUnion(records) {
  const keys = new Set()
  for (const record of records) for (const key of Object.keys(record)) keys.add(key)
  return [...keys].sort()
}

/**
 * Counts for the printout: gyms, walls and orphan walls, gyms per `country` (Kilter fills
 * `country`, not `countryCode`), walls per board model (`product_name`), and every key
 * seen on gym and wall records, which shows the server's true field names.
 */
export function summarise({ gyms, walls }) {
  const known = new Set(gyms.map((gym) => gym.gym_uuid))
  return {
    gyms: gyms.length,
    walls: walls.length,
    orphanWalls: walls.filter((wall) => !isFilled(wall.gym_uuid) || !known.has(wall.gym_uuid)).length,
    perCountry: tally(gyms.map((gym) => gym.country)),
    perProduct: tally(walls.map((wall) => wall.product_name)),
    gymKeys: keyUnion(gyms),
    wallKeys: keyUnion(walls),
  }
}

function table(entries) {
  const width = Math.max(0, ...entries.map(([name]) => name.length))
  return entries.map(([name, count]) => `  ${name.padEnd(width)}  ${count}`).join('\n')
}

export function formatSummary(summary) {
  return [
    `Gyms: ${summary.gyms}`,
    `Walls: ${summary.walls}`,
    `Orphan walls: ${summary.orphanWalls}`,
    '',
    'Gyms per country:',
    table(summary.perCountry),
    '',
    'Walls per board model:',
    table(summary.perProduct),
    '',
    `Keys on gym records: ${summary.gymKeys.join(', ')}`,
    `Keys on wall records: ${summary.wallKeys.join(', ')}`,
  ].join('\n')
}

// A JWT: three base64url parts, the first starting with eyJ ('{"').
const TOKEN_SHAPE = /eyJ[\w-]*\.[\w-]+\.[\w-]+/g

/** The message with every given secret and anything shaped like a token replaced. */
export function redact(message, secrets = []) {
  let out = String(message).replace(TOKEN_SHAPE, '[redacted token]')
  for (const secret of secrets) {
    if (typeof secret === 'string' && secret !== '') out = out.replaceAll(secret, '[redacted]')
  }
  return out
}

// The one login before syncing, plus renewals should the token expire mid-sync. Past this
// the credential source refuses without calling the login server.
export const MAX_GRANTS = 3

/**
 * The connector's fetchCredentials: hands back the token from the login that already
 * succeeded, and logs in again only when that token is about to expire. PowerSync retries
 * a failing connector forever, so every login, failed ones included, counts toward
 * `maxGrants`. Credentials carry `expiresAt` (a Date) and `lifetimeMs`. "About to expire" is
 * the last minute, or the last half of a shorter lifetime, so a short-lived first token is
 * still used and not replaced at once.
 */
export function credentialSource(first, grantAgain, { maxGrants = MAX_GRANTS, now = Date.now } = {}) {
  let credentials = first
  let grants = 1
  return async () => {
    const left = credentials.expiresAt.getTime() - now()
    if (left > Math.min(60_000, credentials.lifetimeMs / 2)) return credentials
    if (grants >= maxGrants) throw new Error(`the Kilter token expired and the limit of ${maxGrants} logins is reached`)
    grants += 1
    credentials = await grantAgain()
    return credentials
  }
}

/** Whether node:sqlite can load PowerSync's extension: Node 22.13+, or 23.5+ on 23.x. */
export function nodeVersionOk(version) {
  const [major, minor] = version.split('.').map(Number)
  if (major === 22) return minor >= 13
  if (major === 23) return minor >= 5
  return major > 23
}
