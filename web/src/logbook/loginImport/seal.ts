// Locks a MoonBoard login in the browser before it is queued as an import request.
//
// The login is encrypted here with a public key that ships in the build, and only the
// import service can open it. Boardhang's database stores the locked text and nothing
// else: the plain login is never logged, stored or sent. The lock is tied to one request
// of one account through the label, so a locked login copied onto another request does
// not open.
//
// The format is a contract with the import service and must not drift:
//   RSA-OAEP, SHA-256, a 4096-bit key (SPKI, base64, from the build)
//   label      boardhang-import:v1:<job id>:<user id>
//   plaintext  the UTF-8 bytes of JSON.stringify({ username, password }), in that key order
//   result     standard base64 of the 512 bytes the key produces (684 characters)
//
// Without both build variables the import by login is switched off: `configured` is false
// and the screen does not offer it.

/** Longest username and password, in characters as the form counts them. */
export const SEAL_USERNAME_MAX = 254
export const SEAL_PASSWORD_MAX = 128

/** The most a 4096-bit key can lock with OAEP and SHA-256: 512 - 2 * 32 - 2 bytes. A login
 *  of plain ASCII at both caps is 411 bytes and always fits; one with many multi-byte
 *  characters may not, and past this limit the browser fails with an error that says
 *  nothing. So the JSON's byte length is checked too, and answers the same "too long". */
export const SEAL_MAX_BYTES = 446

export type SealRefusal =
  /** A build variable is missing: the import by login is switched off in this build. */
  | 'not_configured'
  /** Over a character cap, or over the bytes the key can lock. */
  | 'too_long'
  /** The browser could not lock it (a key that cannot be read, or no WebCrypto). */
  | 'failed'

export type SealResult =
  | { ok: true; sealed: string; keyId: string }
  | { ok: false; reason: SealRefusal }

export interface LoginSealer {
  /** Whether this build carries a key. The screen offers the import only when it does. */
  readonly configured: boolean
  /** The id of the key in this build, sent with the request; null when not configured. */
  readonly keyId: string | null
  /** Lock a login for one request of one account. Never throws and never logs. */
  seal(jobId: string, userId: string, username: string, password: string): Promise<SealResult>
}

function fromBase64(text: string): Uint8Array<ArrayBuffer> {
  const raw = atob(text)
  const bytes = new Uint8Array(raw.length)
  for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i)
  return bytes
}

function toBase64(bytes: Uint8Array): string {
  let raw = ''
  for (const b of bytes) raw += String.fromCharCode(b)
  return btoa(raw)
}

export function createLoginSealer(publicKey: string | undefined, keyId: string | undefined): LoginSealer {
  const configured = Boolean(publicKey && keyId)

  async function seal(jobId: string, userId: string, username: string, password: string): Promise<SealResult> {
    if (!publicKey || !keyId) return { ok: false, reason: 'not_configured' }
    if (username.length > SEAL_USERNAME_MAX || password.length > SEAL_PASSWORD_MAX) {
      return { ok: false, reason: 'too_long' }
    }
    const plain = new TextEncoder().encode(JSON.stringify({ username, password }))
    if (plain.length > SEAL_MAX_BYTES) return { ok: false, reason: 'too_long' }
    try {
      const key = await crypto.subtle.importKey(
        'spki',
        fromBase64(publicKey),
        { name: 'RSA-OAEP', hash: 'SHA-256' },
        false,
        ['encrypt'],
      )
      const label = new TextEncoder().encode(`boardhang-import:v1:${jobId}:${userId}`)
      const sealed = await crypto.subtle.encrypt({ name: 'RSA-OAEP', label }, key, plain)
      return { ok: true, sealed: toBase64(new Uint8Array(sealed)), keyId }
    } catch {
      // The error is dropped on purpose: nothing about a login attempt is logged.
      return { ok: false, reason: 'failed' }
    }
  }

  return { configured, keyId: configured ? (keyId as string) : null, seal }
}

/** The sealer for this build. Both variables are read once, here. */
export const loginSealer = createLoginSealer(
  import.meta.env.VITE_LOGBOOK_IMPORT_PUBLIC_KEY,
  import.meta.env.VITE_LOGBOOK_IMPORT_KEY_ID,
)
