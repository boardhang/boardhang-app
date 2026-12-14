import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { BOARDS, boardByLayoutId, defaultAngle } from '../board/boards'
import { holdSetContext } from '../board/holdSetMembership'

// Guards the published gym list (public/gyms.json, written by scripts/publish_gym_data.py
// from gym-data/gyms.json) against the board registry. A gym is confirmed by typing its
// board in by hand, so a layout the app does not have, an angle that board does not offer
// or a misspelt board name must not ship. See docs/gym-directory.md.
//
// The scripts keep their own board table (BOARDS in scripts/gym_lib.py), which the same
// publish step writes out as gym-data/boards.generated.json. It is compared with the
// registry here, so the two cannot drift.
interface PublishedGym {
  id: string
  name: string
  city: string
  country: string
  lat: number
  lng: number
  website?: string
  led?: boolean
  /** Only ever "reported"; a confirmed gym has a board and no state. */
  state?: string
  layoutId?: number
  angle?: number
  boardName?: string
  holdSets?: number[]
}

interface ScriptBoard {
  layoutId: number
  name: string
  angles: number[]
  holdSets: { id: number; name: string }[]
}

const readJson = <T>(...path: string[]): T => JSON.parse(readFileSync(join(process.cwd(), ...path), 'utf8')) as T

const gyms = readJson<PublishedGym[]>('public', 'gyms.json')
const scriptBoards = readJson<ScriptBoard[]>('..', 'gym-data', 'boards.generated.json')
const withBoard = gyms.filter(
  (g) =>
    g.layoutId !== undefined ||
    g.angle !== undefined ||
    g.boardName !== undefined ||
    g.holdSets !== undefined ||
    g.state !== undefined,
)

/** The hold sets a climber can switch on and off: what `holdSetContext().active` yields
 *  when nothing is stored, in id order. Sets that own no hold (Screw-on Feet) are not in it. */
function filterableHoldSets(layoutId: number): { id: number; name: string }[] {
  const board = boardByLayoutId(layoutId)
  if (!board) return []
  const active = holdSetContext(board.membershipResource, '').active
  return board.holdSets
    .filter((s) => active.has(s.id))
    .map((s) => ({ id: s.id, name: s.name }))
    .sort((a, b) => a.id - b.id)
}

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

  it('gives every gym with a board a board, an angle and a name from the registry', () => {
    for (const g of withBoard) {
      const board = boardByLayoutId(g.layoutId as number)
      expect(board, `${g.id}: layoutId ${g.layoutId} is not in BOARDS`).toBeDefined()
      expect(board?.angles, `${g.id}: ${board?.name} has no ${g.angle}° catalog`).toContain(g.angle)
      expect(g.boardName, `${g.id}: boardName must equal the registry's name`).toBe(board?.name)
    }
  })

  it('marks a gym as reported or leaves the state out', () => {
    for (const g of gyms) {
      if (g.state !== undefined) expect(g.state, g.id).toBe('reported')
    }
  })

  it("lists only hold sets of the gym's own board, sorted and without repeats", () => {
    for (const g of gyms) {
      if (g.holdSets === undefined) continue
      const own = filterableHoldSets(g.layoutId as number).map((s) => s.id)
      for (const id of g.holdSets) expect(own, `${g.id}: hold set ${id} is not one of ${g.boardName}'s`).toContain(id)
      expect(g.holdSets, g.id).toEqual([...new Set(g.holdSets)].sort((a, b) => a - b))
      expect('holdSetNames' in g, `${g.id}: names belong to the site copy only`).toBe(false)
    }
  })

  it("the scripts' board table equals the registry: boards, names, angles and hold sets", () => {
    const byLayout = (a: { layoutId: number }, b: { layoutId: number }) => a.layoutId - b.layoutId
    const fromRegistry = BOARDS.map((b) => ({
      layoutId: b.layoutId,
      name: b.name,
      angles: b.angles,
      holdSets: filterableHoldSets(b.layoutId),
    }))
    expect([...scriptBoards].sort(byLayout)).toEqual(fromRegistry.sort(byLayout))
    for (const b of fromRegistry) expect(b.holdSets.length, b.name).toBeGreaterThan(0)
  })

  // The content site cannot import the registry, so site/lib/gyms.ts hard-codes the angle a
  // board link may leave out (DEFAULT_BOARD_ANGLE). Change both together.
  it('every board defaults to 40°, the angle the content site leaves out of a board link', () => {
    for (const board of BOARDS) expect(defaultAngle(board), board.name).toBe(40)
  })
})
