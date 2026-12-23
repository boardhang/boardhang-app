import { constants, createPrivateKey, privateDecrypt } from 'node:crypto'
import { afterEach, beforeAll, describe, expect, it, vi } from 'vitest'
import { createLoginSealer, SEAL_MAX_BYTES } from './seal'

const JOB = '0b0f6f0e-3c58-4f0e-9a52-6f0a4f0f8a11'
const USER = '7c1d2a44-9b1e-4c53-8d0e-2f6a1b9c3d22'
const OTHER_JOB = '0b0f6f0e-3c58-4f0e-9a52-6f0a4f0f8a12'
const OTHER_USER = '7c1d2a44-9b1e-4c53-8d0e-2f6a1b9c3d23'
const KEY_ID = 'test-key-0001'

// One made-up key pair for the whole file: generating 4096 bits takes a moment.
let publicKey: string
let privateKey: CryptoKey
let privatePkcs8: Uint8Array

function toBase64(bytes: Uint8Array): string {
  let s = ''
  for (const b of bytes) s += String.fromCharCode(b)
  return btoa(s)
}

function fromBase64(text: string): Uint8Array<ArrayBuffer> {
  const raw = atob(text)
  const bytes = new Uint8Array(raw.length)
  for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i)
  return bytes
}

function label(jobId: string, userId: string): Uint8Array<ArrayBuffer> {
  return new TextEncoder().encode(`boardhang-import:v1:${jobId}:${userId}`)
}

async function open(sealed: string, jobId: string, userId: string): Promise<unknown> {
  const plain = await crypto.subtle.decrypt(
    { name: 'RSA-OAEP', label: label(jobId, userId) },
    privateKey,
    fromBase64(sealed),
  )
  return JSON.parse(new TextDecoder().decode(plain))
}

function jsonBytes(username: string, password: string): number {
  return new TextEncoder().encode(JSON.stringify({ username, password })).length
}

/** A login inside both character caps whose JSON is exactly `bytes` long. */
function loginOfBytes(bytes: number): { username: string; password: string } {
  const username = 'u'.repeat(100)
  const left = bytes - jsonBytes(username, '')
  const wide = 95 // three bytes each
  const password = '✓'.repeat(wide) + 'p'.repeat(left - wide * 3)
  expect(username.length).toBeLessThanOrEqual(254)
  expect(password.length).toBeLessThanOrEqual(128)
  expect(jsonBytes(username, password)).toBe(bytes)
  return { username, password }
}

function watchCrypto() {
  return {
    importKey: vi.spyOn(crypto.subtle, 'importKey'),
    encrypt: vi.spyOn(crypto.subtle, 'encrypt'),
  }
}

beforeAll(async () => {
  const pair = await crypto.subtle.generateKey(
    { name: 'RSA-OAEP', modulusLength: 4096, publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' },
    true,
    ['encrypt', 'decrypt'],
  )
  publicKey = toBase64(new Uint8Array(await crypto.subtle.exportKey('spki', pair.publicKey)))
  privateKey = pair.privateKey
  privatePkcs8 = new Uint8Array(await crypto.subtle.exportKey('pkcs8', pair.privateKey))
}, 60_000)

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllEnvs()
  vi.resetModules()
})

describe('createLoginSealer', () => {
  it('seals a login that opens again with the same job and user', async () => {
    const sealer = createLoginSealer(publicKey, KEY_ID)
    expect(sealer.configured).toBe(true)
    expect(sealer.keyId).toBe(KEY_ID)

    const result = await sealer.seal(JOB, USER, 'anna@example.com', 'pås swörd ✓ 🧗')
    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.keyId).toBe(KEY_ID)
    expect(await open(result.sealed, JOB, USER)).toEqual({
      username: 'anna@example.com',
      password: 'pås swörd ✓ 🧗',
    })
  })

  it('gives base64 of exactly the 512 bytes a 4096-bit key produces', async () => {
    const result = await createLoginSealer(publicKey, KEY_ID).seal(JOB, USER, 'anna', 'secret')
    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.sealed).toMatch(/^[A-Za-z0-9+/]{683}=$/)
    expect(fromBase64(result.sealed)).toHaveLength(512)
  })

  it('is opened the same way by a second implementation', async () => {
    const result = await createLoginSealer(publicKey, KEY_ID).seal(JOB, USER, 'anna', 'pås swörd ✓')
    expect(result.ok).toBe(true)
    if (!result.ok) return
    const plain = privateDecrypt(
      {
        key: createPrivateKey({ key: Buffer.from(privatePkcs8), format: 'der', type: 'pkcs8' }),
        padding: constants.RSA_PKCS1_OAEP_PADDING,
        oaepHash: 'sha256',
        oaepLabel: Buffer.from(label(JOB, USER)),
      },
      Buffer.from(result.sealed, 'base64'),
    )
    // Byte for byte: key order and spacing are part of the contract.
    expect(plain.toString('utf8')).toBe('{"username":"anna","password":"pås swörd ✓"}')
  })

  it('does not open for another job or another user', async () => {
    const result = await createLoginSealer(publicKey, KEY_ID).seal(JOB, USER, 'anna', 'secret')
    expect(result.ok).toBe(true)
    if (!result.ok) return
    await expect(open(result.sealed, OTHER_JOB, USER)).rejects.toBeDefined()
    await expect(open(result.sealed, JOB, OTHER_USER)).rejects.toBeDefined()
  })

  it('seals differently every time', async () => {
    const sealer = createLoginSealer(publicKey, KEY_ID)
    const a = await sealer.seal(JOB, USER, 'anna', 'secret')
    const b = await sealer.seal(JOB, USER, 'anna', 'secret')
    expect(a.ok && b.ok && a.sealed !== b.sealed).toBe(true)
  })

  it('refuses a username of 255 characters or a password of 129 before any crypto call', async () => {
    const sealer = createLoginSealer(publicKey, KEY_ID)
    const spy = watchCrypto()
    expect(await sealer.seal(JOB, USER, 'u'.repeat(255), 'secret')).toEqual({ ok: false, reason: 'too_long' })
    expect(await sealer.seal(JOB, USER, 'anna', 'p'.repeat(129))).toEqual({ ok: false, reason: 'too_long' })
    expect(spy.importKey).not.toHaveBeenCalled()
    expect(spy.encrypt).not.toHaveBeenCalled()
  })

  it('seals a username of 254 characters with a password of 128', async () => {
    const username = 'u'.repeat(254)
    const password = 'p'.repeat(128)
    const result = await createLoginSealer(publicKey, KEY_ID).seal(JOB, USER, username, password)
    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(await open(result.sealed, JOB, USER)).toEqual({ username, password })
  })

  it('seals a login whose JSON is exactly the most the key can hold', async () => {
    const { username, password } = loginOfBytes(SEAL_MAX_BYTES)
    expect(SEAL_MAX_BYTES).toBe(446)
    const result = await createLoginSealer(publicKey, KEY_ID).seal(JOB, USER, username, password)
    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(await open(result.sealed, JOB, USER)).toEqual({ username, password })
  })

  it('refuses one byte more, inside both character caps, before any crypto call', async () => {
    const { username, password } = loginOfBytes(SEAL_MAX_BYTES + 1)
    const sealer = createLoginSealer(publicKey, KEY_ID)
    const spy = watchCrypto()
    expect(await sealer.seal(JOB, USER, username, password)).toEqual({ ok: false, reason: 'too_long' })
    expect(spy.importKey).not.toHaveBeenCalled()
    expect(spy.encrypt).not.toHaveBeenCalled()
  })

  it('refuses a full-length login of multi-byte characters as too long', async () => {
    const sealer = createLoginSealer(publicKey, KEY_ID)
    const result = await sealer.seal(JOB, USER, 'u'.repeat(254), 'å'.repeat(128))
    expect(result).toEqual({ ok: false, reason: 'too_long' })
  })

  it('is not configured, and refuses, when either value is missing', async () => {
    const spy = watchCrypto()
    for (const [key, id] of [
      [undefined, KEY_ID],
      [publicKey, undefined],
      ['', KEY_ID],
      [publicKey, ''],
      [undefined, undefined],
    ] as const) {
      const sealer = createLoginSealer(key, id)
      expect(sealer.configured).toBe(false)
      expect(sealer.keyId).toBeNull()
      expect(await sealer.seal(JOB, USER, 'anna', 'secret')).toEqual({ ok: false, reason: 'not_configured' })
    }
    expect(spy.importKey).not.toHaveBeenCalled()
    expect(spy.encrypt).not.toHaveBeenCalled()
  })

  it('answers "failed" for a public key that cannot be read, without throwing', async () => {
    for (const broken of ['not base64 at all!', toBase64(new Uint8Array([1, 2, 3, 4]))]) {
      const sealer = createLoginSealer(broken, KEY_ID)
      expect(await sealer.seal(JOB, USER, 'anna', 'secret')).toEqual({ ok: false, reason: 'failed' })
    }
  })

  it('writes nothing to the console, whether it seals or refuses', async () => {
    const spies = (['log', 'info', 'warn', 'error', 'debug'] as const).map((m) =>
      vi.spyOn(console, m).mockImplementation(() => {}),
    )
    await createLoginSealer(publicKey, KEY_ID).seal(JOB, USER, 'anna', 'secret')
    await createLoginSealer(publicKey, KEY_ID).seal(JOB, USER, 'u'.repeat(255), 'secret')
    await createLoginSealer('not base64 at all!', KEY_ID).seal(JOB, USER, 'anna', 'secret')
    await createLoginSealer(undefined, undefined).seal(JOB, USER, 'anna', 'secret')
    for (const spy of spies) expect(spy).not.toHaveBeenCalled()
  })
})

describe('loginSealer (from the build variables)', () => {
  it('is configured when both variables are set', async () => {
    vi.stubEnv('VITE_LOGBOOK_IMPORT_PUBLIC_KEY', publicKey)
    vi.stubEnv('VITE_LOGBOOK_IMPORT_KEY_ID', KEY_ID)
    const { loginSealer } = await import('./seal')
    expect(loginSealer.configured).toBe(true)
    expect(loginSealer.keyId).toBe(KEY_ID)
    const result = await loginSealer.seal(JOB, USER, 'anna', 'secret')
    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(await open(result.sealed, JOB, USER)).toEqual({ username: 'anna', password: 'secret' })
  })

  it('is not configured when either variable is missing', async () => {
    vi.stubEnv('VITE_LOGBOOK_IMPORT_PUBLIC_KEY', publicKey)
    vi.stubEnv('VITE_LOGBOOK_IMPORT_KEY_ID', '')
    const first = await import('./seal')
    expect(first.loginSealer.configured).toBe(false)

    vi.resetModules()
    vi.stubEnv('VITE_LOGBOOK_IMPORT_PUBLIC_KEY', '')
    vi.stubEnv('VITE_LOGBOOK_IMPORT_KEY_ID', KEY_ID)
    const second = await import('./seal')
    expect(second.loginSealer.configured).toBe(false)
    expect(await second.loginSealer.seal(JOB, USER, 'anna', 'secret')).toEqual({
      ok: false,
      reason: 'not_configured',
    })
  })
})
