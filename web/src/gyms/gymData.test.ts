import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { BOARDS, boardByLayoutId, defaultAngle } from '../board/boards'

// Guards the published gym list (public/gyms.json, written by scripts/publish_gym_data.py
// from gym-data/gyms.json) against the board registry. A gym is confirmed by typing its
// board in by hand, so a layout the app does not have, an angle that board does not offer
// or a misspelt board name must not ship. See docs/gym-directory.md.
interface PublishedGym {
  id: string
  name: string
  city: string
  country: string
  lat: number
  lng: number
  website?: string
  led?: boolean
  layoutId?: number
  angle?: number
  boardName?: string
}

const gyms = JSON.parse(readFileSync(join(process.cwd(), 'public', 'gyms.json'), 'utf8')) as PublishedGym[]
const confirmed = gyms.filter(
  (g) => g.layoutId !== undefined || g.angle !== undefined || g.boardName !== undefined,
)

describe('published gym list', () => {
  it('holds gyms, with a name, a place and a position for every one', () => {
    // Closed gyms are left out of this copy, so the count only ever needs to be above zero.
    expect(gyms.length).toBeGreaterThan(0)
    expect(new Set(gyms.map((g) => g.id)).size).toBe(gyms.length)
    for (const g of gyms) {
      expect(g.id).toMatch(/^gym-\d{4,}$/)
      expect(g.name && g.city && g.country, g.id).toBeTruthy()
      expect(Math.abs(g.lat) <= 90 && Math.abs(g.lng) <= 180, g.id).toBe(true)
    }
  })

  it('gives every confirmed gym a board, an angle and a name from the registry', () => {
    for (const g of confirmed) {
      const board = boardByLayoutId(g.layoutId as number)
      expect(board, `${g.id}: layoutId ${g.layoutId} is not in BOARDS`).toBeDefined()
      expect(board?.angles, `${g.id}: ${board?.name} has no ${g.angle}° catalog`).toContain(g.angle)
      expect(g.boardName, `${g.id}: boardName must equal the registry's name`).toBe(board?.name)
    }
  })

  // The content site cannot import the registry, so site/lib/gyms.ts hard-codes the angle a
  // board link may leave out (DEFAULT_BOARD_ANGLE). Change both together.
  it('every board defaults to 40°, the angle the content site leaves out of a board link', () => {
    for (const board of BOARDS) expect(defaultAngle(board), board.name).toBe(40)
  })
})
