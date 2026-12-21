import { matchRemotePattern } from 'next/dist/shared/lib/match-remote-pattern'
import { describe, expect, it, vi } from 'vitest'
import { credits, photoRemotePatterns, photoSrc } from './gym-photos'

const PROJECT = 'https://abcdefghijklmnop.supabase.co'
const FILE = `${PROJECT}/storage/v1/object/public/gym-photos/gym-0001/0123456789abcdef.jpg`

describe('a photo’s address', () => {
  it('is the stored path under the bucket’s public address on the project', () => {
    expect(photoSrc(PROJECT, 'gym-0001/0123456789abcdef.jpg')).toBe(FILE)
  })
})

describe('credits', () => {
  it('names each credit once, in the order it first appears, and skips our own photos', () => {
    const photo = (credit: string | null) => ({ src: '/x.jpg', alt: 'x', credit })
    expect(credits([photo('Ada'), photo(null), photo('Bo'), photo('Ada')])).toEqual(['Ada', 'Bo'])
  })
})

describe('next.config.ts', () => {
  it('lets next/image fetch from the photo bucket of the project in SUPABASE_URL, and keeps a resized copy seven days', async () => {
    vi.stubEnv('SUPABASE_URL', PROJECT)
    vi.stubEnv('VERCEL_ENV', '')
    const { default: config } = await import('../next.config')
    vi.unstubAllEnvs()
    expect(config.images?.remotePatterns).toEqual(photoRemotePatterns({ SUPABASE_URL: PROJECT }))
    expect(config.images?.minimumCacheTTL).toBe(7 * 24 * 60 * 60)
  })
})

describe('the image pattern, built from the project’s address', () => {
  const allowed = (address: string, env: Record<string, string | undefined> = { SUPABASE_URL: PROJECT }) =>
    photoRemotePatterns(env).some((pattern) => matchRemotePattern(pattern, new URL(address)))

  it('is one pattern, and it allows a file of the photo bucket on that host', () => {
    expect(photoRemotePatterns({ SUPABASE_URL: PROJECT })).toHaveLength(1)
    expect(allowed(FILE)).toBe(true)
  })

  it('refuses another bucket, a query string, another host, a port and plain http', () => {
    const refused = [
      FILE.replace('/gym-photos/', '/avatars/'),
      `${FILE}?width=10`,
      FILE.replace('abcdefghijklmnop', 'another-project'),
      FILE.replace('.supabase.co', '.supabase.co.example.test'),
      FILE.replace('.supabase.co/', '.supabase.co:8443/'),
      FILE.replace('https://', 'http://'),
      // not the public address: the one a key reads a file from, and the listing
      FILE.replace('/object/public/', '/object/authenticated/'),
      `${PROJECT}/storage/v1/object/list/gym-photos`,
    ]
    expect(refused.filter((address) => allowed(address))).toEqual([])
  })

  it('accepts a trailing slash on the project’s address', () => {
    expect(allowed(FILE, { SUPABASE_URL: `${PROJECT}/` })).toBe(true)
    expect(photoRemotePatterns({ SUPABASE_URL: `${PROJECT}//` })).toEqual(photoRemotePatterns({ SUPABASE_URL: PROJECT }))
  })

  it('gives no pattern for an address that is not a plain https host, or for none', () => {
    const bad = [
      undefined,
      '',
      'http://127.0.0.1:54321',
      'http://abcdefghijklmnop.supabase.co',
      'https://abcdefghijklmnop.supabase.co:8443',
      'https://abcdefghijklmnop.supabase.co/rest/v1',
      'https://user:secret@abcdefghijklmnop.supabase.co',
      'https://abcdefghijklmnop.supabase.co?x=1',
      'https://abcdefghijklmnop.supabase.co#x',
      'https://*.supabase.co',
      'https://**.supabase.co',
      // other characters the image pattern reads as a glob
      'https://!a.supabase.co',
      'https://{a,b}.supabase.co',
      'https://a+(b).supabase.co',
      'https://[ab].supabase.co',
      'abcdefghijklmnop.supabase.co',
      'not an address',
    ]
    for (const address of bad) {
      expect(photoRemotePatterns({ SUPABASE_URL: address }), String(address)).toEqual([])
    }
  })

  it('fails a production build whose address gives no pattern, as a missing address fails the gym read', () => {
    for (const address of [undefined, 'http://127.0.0.1:54321', 'https://*.supabase.co']) {
      expect(() => photoRemotePatterns({ SUPABASE_URL: address, VERCEL_ENV: 'production' }), String(address)).toThrow(
        /gym photos: SUPABASE_URL/,
      )
    }
    expect(photoRemotePatterns({ SUPABASE_URL: PROJECT, VERCEL_ENV: 'production' })).toHaveLength(1)
    // a preview or a local build against a stand-in still builds, without photos
    expect(photoRemotePatterns({ SUPABASE_URL: 'http://127.0.0.1:54321', VERCEL_ENV: 'preview' })).toEqual([])
  })
})
