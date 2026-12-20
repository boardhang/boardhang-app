import { test } from 'node:test'
import assert from 'node:assert/strict'
import { checkRecords, shapeDocument, summarise, formatSummary, redact, rowsToRecords, credentialSource, nodeVersionOk, GYM_FLOOR, MAX_GRANTS } from './lib.mjs'

// Made-up rows in the shape the server sends: `country` filled, `countryCode` null,
// as in hangtime's real 2026-12-20 records. `id` is PowerSync's row id.
function gym(uuid, extra = {}) {
  return {
    id: `row-${uuid}`,
    gym_uuid: uuid,
    name: `Gym ${uuid}`,
    country: 'Sweden',
    countryCode: null,
    latitude: 59.3,
    longitude: 18.1,
    ...extra,
  }
}

function wall(uuid, gymUuid, extra = {}) {
  return {
    id: `row-${uuid}`,
    wall_uuid: uuid,
    gym_uuid: gymUuid,
    name: `Wall ${uuid}`,
    product_name: 'Kilter Board Original',
    ...extra,
  }
}

function sample() {
  return {
    gyms: [gym('c'), gym('a'), gym('b', { country: 'Norway' })],
    walls: [
      wall('w2', 'a'),
      wall('w1', 'a', { product_name: 'Kilter Board Homewall' }),
      wall('w3', 'b'),
      wall('w4', 'c'),
    ],
  }
}

const FETCHED_AT = '2026-12-20T12:00:00.000Z'

test('the floor is 1,000 gyms', () => {
  assert.equal(GYM_FLOOR, 1000)
})

test('shape nests walls under gyms, both sorted by uuid', () => {
  const doc = shapeDocument(sample(), { fetchedAt: FETCHED_AT })
  assert.equal(doc.fetched_at, FETCHED_AT)
  assert.deepEqual(doc.gyms.map((g) => g.gym_uuid), ['a', 'b', 'c'])
  assert.deepEqual(doc.gyms[0].walls.map((w) => w.wall_uuid), ['w1', 'w2'])
  assert.deepEqual(doc.gyms[1].walls.map((w) => w.wall_uuid), ['w3'])
  assert.deepEqual(doc.counts, { gyms: 3, walls: 4, orphan_walls: 0 })
  assert.deepEqual(doc.orphan_walls, [])
})

test('shape keeps every key the server sent, under its own name', () => {
  const rows = sample()
  rows.gyms[0].instagram = 'cgym'
  const doc = shapeDocument(rows, { fetchedAt: FETCHED_AT })
  const c = doc.gyms.find((g) => g.gym_uuid === 'c')
  assert.equal(c.instagram, 'cgym')
  assert.equal(c.countryCode, null)
  assert.equal(c.id, 'row-c')
  assert.equal(doc.gyms[0].walls[0].product_name, 'Kilter Board Homewall')
})

test('shape does not change the rows it was given', () => {
  const rows = sample()
  const before = JSON.stringify(rows)
  shapeDocument(rows, { fetchedAt: FETCHED_AT })
  assert.equal(JSON.stringify(rows), before)
})

test('a wall whose gym is unknown is kept as an orphan and counted', () => {
  const rows = sample()
  rows.walls.push(wall('w0', 'nowhere'), wall('w9', null))
  const doc = shapeDocument(rows, { fetchedAt: FETCHED_AT })
  assert.deepEqual(doc.orphan_walls.map((w) => w.wall_uuid), ['w0', 'w9'])
  assert.deepEqual(doc.counts, { gyms: 3, walls: 6, orphan_walls: 2 })
  assert.deepEqual(doc.gyms.map((g) => g.gym_uuid), ['a', 'b', 'c'])
  assert.equal(doc.gyms.flatMap((g) => g.walls).length, 4)
})

test('a gym with no walls stays, with an empty walls list', () => {
  const rows = sample()
  rows.gyms.push(gym('d'))
  const doc = shapeDocument(rows, { fetchedAt: FETCHED_AT })
  assert.deepEqual(doc.gyms.find((g) => g.gym_uuid === 'd').walls, [])
})

test('check passes on a good sample at its floor', () => {
  assert.deepEqual(checkRecords(sample(), { floor: 3 }), [])
})

test('check fails one gym below the floor, naming the count and the floor', () => {
  const failures = checkRecords(sample(), { floor: 4 })
  assert.equal(failures.length, 1)
  assert.match(failures[0], /3 gyms/)
  assert.match(failures[0], /4/)
})

test('check uses the 1,000 floor by default', () => {
  const failures = checkRecords(sample())
  assert.equal(failures.length, 1)
  assert.match(failures[0], /1000|1,000/)
})

test('check reports every bad record together, naming each', () => {
  const rows = {
    gyms: [
      gym('ok'),
      gym('dup'),
      gym('dup'),
      gym(undefined, { id: 'row-77' }),
      gym('blank', { name: '   ' }),
      gym('noname', { name: undefined }),
      gym('lat91', { latitude: 91 }),
      gym('lngm181', { longitude: -181 }),
      gym('nolat', { latitude: undefined }),
      gym('nolng', { longitude: null }),
    ],
    walls: [wall('w-ok', 'ok'), wall('w-noproduct', 'ok', { product_name: undefined }), wall('w-blank', 'ok', { product_name: '' })],
  }
  const failures = checkRecords(rows, { floor: 1 })
  const text = failures.join('\n')
  assert.match(text, /duplicate gym_uuid dup/)
  assert.match(text, /row-77.*no gym_uuid/)
  assert.match(text, /blank.*name/)
  assert.match(text, /noname.*name/)
  assert.match(text, /lat91.*latitude/)
  assert.match(text, /lngm181.*longitude/)
  assert.match(text, /nolat.*latitude/)
  assert.match(text, /nolng.*longitude/)
  assert.match(text, /w-noproduct.*product_name/)
  assert.match(text, /w-blank.*product_name/)
  assert.ok(!/gym ok\b/.test(text), 'a good gym is not named')
  assert.ok(!/w-ok/.test(text), 'a good wall is not named')
  assert.equal(failures.length, 10)
})

test('a sync with gyms but no walls at all fails: the walls table did not arrive', () => {
  const rows = sample()
  rows.walls = []
  const failures = checkRecords(rows, { floor: 3 })
  assert.equal(failures.length, 1)
  assert.match(failures[0], /no walls/)
})

test('check never throws on junk records', () => {
  const rows = { gyms: [null, 42, {}], walls: [null, {}] }
  const failures = checkRecords(rows, { floor: 0 })
  assert.ok(failures.length >= 4)
})

test('coordinates exactly on the bounds pass', () => {
  const rows = { gyms: [gym('n', { latitude: 90, longitude: -180 }), gym('s', { latitude: -90, longitude: 180 })], walls: [wall('w', 'n')] }
  assert.deepEqual(checkRecords(rows, { floor: 2 }), [])
})

test('a coordinate sent as text counts when it is a number', () => {
  const rows = { gyms: [gym('t', { latitude: '59.3', longitude: '18.1' }), gym('x', { latitude: 'north', longitude: '' })], walls: [] }
  const text = checkRecords(rows, { floor: 2 }).join('\n')
  assert.ok(!/gym t\b/.test(text))
  assert.match(text, /x.*latitude/)
  assert.match(text, /x.*longitude/)
})

test('summary counts gyms per country and walls per board model', () => {
  const rows = sample()
  rows.gyms.push(gym('d', { country: null }), gym('e', { country: '' }))
  rows.walls.push(wall('w5', 'gone'))
  const s = summarise(rows)
  assert.equal(s.gyms, 5)
  assert.equal(s.walls, 5)
  assert.equal(s.orphanWalls, 1)
  assert.deepEqual(s.perCountry, [['Sweden', 2], ['unknown', 2], ['Norway', 1]])
  assert.deepEqual(s.perProduct, [['Kilter Board Original', 4], ['Kilter Board Homewall', 1]])
})

test('summary gives real country counts when countryCode is null everywhere', () => {
  const s = summarise(sample())
  assert.ok(sample().gyms.every((g) => g.countryCode === null))
  assert.deepEqual(s.perCountry, [['Sweden', 2], ['Norway', 1]])
})

test('summary lists the union of keys, including one only one gym has', () => {
  const rows = sample()
  rows.gyms[1].only_here = true
  rows.walls[0].wall_only = 1
  const s = summarise(rows)
  assert.ok(s.gymKeys.includes('only_here'))
  assert.ok(s.gymKeys.includes('countryCode'))
  assert.deepEqual(s.gymKeys, [...s.gymKeys].sort())
  assert.ok(s.wallKeys.includes('wall_only'))
  assert.ok(!s.gymKeys.includes('walls'))
})

test('formatted summary names the counts and the keys', () => {
  const text = formatSummary(summarise(sample()))
  assert.match(text, /Gyms: 3/)
  assert.match(text, /Walls: 4/)
  assert.match(text, /Orphan walls: 0/)
  assert.match(text, /Sweden\s+2/)
  assert.match(text, /Kilter Board Homewall\s+1/)
  assert.match(text, /gym_uuid/)
  assert.match(text, /wall_uuid/)
})

test('redact hides the given secrets and anything shaped like a token', () => {
  const jwt = 'eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiIxMjMifQ.c2lnbmF0dXJlLXBhcnQ'
  const message = `failed with hunter2 and Bearer ${jwt} at sync1`
  const out = redact(message, ['hunter2'])
  assert.ok(!out.includes('hunter2'))
  assert.ok(!out.includes(jwt))
  assert.ok(!out.includes('eyJhbGci'))
  assert.match(out, /at sync1/)
})

test('storage rows become records: row id first, then every key of the JSON data', () => {
  const rows = [
    { id: 'r1', data: '{"gym_uuid":"a","name":"A","odd_key":[1,2]}' },
    { id: 'r2', data: null },
    { id: 'r3', data: 'not json' },
    { id: 'r4', data: '[1]' },
  ]
  assert.deepEqual(rowsToRecords(rows), [
    { id: 'r1', gym_uuid: 'a', name: 'A', odd_key: [1, 2] },
    { id: 'r2' },
    { id: 'r3' },
    { id: 'r4' },
  ])
})

test('a record from bad data fails the check by its row id', () => {
  const [record] = rowsToRecords([{ id: 'r3', data: 'not json' }])
  const text = checkRecords({ gyms: [record], walls: [] }, { floor: 1 }).join('\n')
  assert.match(text, /row r3: no gym_uuid/)
})

test('redact ignores empty secrets', () => {
  assert.equal(redact('plain message', ['', undefined, null]), 'plain message')
})

// A clock the tests move by hand, and credentials that live `lifetimeS` seconds from `at`.
function clock(start = 0) {
  let t = start
  return { now: () => t, advance: (ms) => { t += ms } }
}

function creds(token, at, lifetimeS) {
  return { endpoint: 'https://sync.example', token, expiresAt: new Date(at + lifetimeS * 1000), lifetimeMs: lifetimeS * 1000 }
}

test('at most 3 logins in a run, the first included', () => {
  assert.equal(MAX_GRANTS, 3)
})

test('a fresh token is handed back with no new login', async () => {
  const c = clock()
  let grants = 0
  const fetchCredentials = credentialSource(creds('t1', 0, 300), async () => { grants += 1 }, { now: c.now })
  assert.equal((await fetchCredentials()).token, 't1')
  c.advance(200_000)
  assert.equal((await fetchCredentials()).token, 't1')
  assert.equal(grants, 0)
})

test('a short-lived first token is still used, not replaced at once', async () => {
  const c = clock()
  let grants = 0
  const fetchCredentials = credentialSource(creds('t1', 0, 60), async () => { grants += 1 }, { now: c.now })
  assert.equal((await fetchCredentials()).token, 't1')
  assert.equal(grants, 0)
})

test('a token about to expire is renewed with one new login', async () => {
  const c = clock()
  let grants = 0
  const fetchCredentials = credentialSource(creds('t1', 0, 300), async () => {
    grants += 1
    return creds(`t${grants + 1}`, c.now(), 300)
  }, { now: c.now })
  c.advance(250_000)
  assert.equal((await fetchCredentials()).token, 't2')
  assert.equal((await fetchCredentials()).token, 't2')
  assert.equal(grants, 1)
})

test('past the limit it refuses without calling the login server', async () => {
  const c = clock()
  let grants = 0
  const fetchCredentials = credentialSource(creds('t1', 0, 300), async () => {
    grants += 1
    return creds(`t${grants + 1}`, c.now(), 300)
  }, { now: c.now, maxGrants: 3 })
  for (const expected of ['t2', 't3']) {
    c.advance(300_000)
    assert.equal((await fetchCredentials()).token, expected)
  }
  c.advance(300_000)
  await assert.rejects(fetchCredentials(), /limit/)
  await assert.rejects(fetchCredentials(), /limit/)
  assert.equal(grants, 2)
})

test('a failed renewal counts toward the limit', async () => {
  const c = clock()
  let grants = 0
  const fetchCredentials = credentialSource(creds('t1', 0, 300), async () => {
    grants += 1
    throw new Error('Login failed: HTTP 401, invalid_grant')
  }, { now: c.now, maxGrants: 3 })
  c.advance(300_000)
  await assert.rejects(fetchCredentials(), /401/)
  await assert.rejects(fetchCredentials(), /401/)
  await assert.rejects(fetchCredentials(), /limit/)
  assert.equal(grants, 2)
})

test('Node 22.13 or newer, and 23.5 or newer on 23.x', () => {
  for (const v of ['22.13.0', '22.19.0', '23.5.0', '23.11.1', '24.0.0', '26.1.0']) assert.ok(nodeVersionOk(v), v)
  for (const v of ['20.18.0', '22.12.0', '22.0.0', '23.4.0', '18.20.8']) assert.ok(!nodeVersionOk(v), v)
})
