import { existsSync } from 'node:fs'
import { extname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { describe, expect, it } from 'vitest'
import { credits, GYM_PHOTOS, PHOTO_TYPES, photoSrc, photosFor } from './gym-photos'

const entries = Object.entries(GYM_PHOTOS)

describe('the hand-kept photo table', () => {
  // The gym list is the gyms table, read when the site builds, so a test here can check an id's
  // shape only. That each id names a gym in the table is checked by the nightly export
  // (scripts/export_gyms.py), which refuses to write when one does not.
  it('names gyms by ids of the table’s shape, each once', () => {
    const ids = entries.map(([id]) => id)
    expect(ids.filter((id) => !/^gym-\d{4,}$/.test(id))).toEqual([])
    expect(new Set(ids).size).toBe(ids.length)
  })

  it('points only at files that exist in public/gym-photos, of a type a browser shows', () => {
    const missing: string[] = []
    for (const [id, photos] of entries) {
      for (const photo of photos) {
        const src = photoSrc(id, photo.file)
        const onDisk = fileURLToPath(new URL(`../public${src}`, import.meta.url))
        if (!existsSync(onDisk) || !PHOTO_TYPES.includes(extname(photo.file).toLowerCase())) missing.push(src)
      }
    }
    expect(missing).toEqual([])
  })

  it('describes every photo, and lists no file twice for a gym', () => {
    for (const [id, photos] of entries) {
      expect(photos.length, id).toBeGreaterThan(0)
      for (const photo of photos) expect(photo.alt.trim(), `${id}/${photo.file}`).not.toBe('')
      expect(new Set(photos.map((photo) => photo.file)).size, id).toBe(photos.length)
    }
  })
})

describe('photosFor and credits', () => {
  it('gives nothing for a gym with no photos', () => {
    expect(photosFor('gym-none')).toEqual([])
  })

  it('names each credit once, in the order it first appears, and skips our own photos', () => {
    const photo = (credit: string | null) => ({ src: '/x.jpg', alt: 'x', credit })
    expect(credits([photo('Ada'), photo(null), photo('Bo'), photo('Ada')])).toEqual(['Ada', 'Bo'])
  })
})
