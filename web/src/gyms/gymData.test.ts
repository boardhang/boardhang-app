import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { BOARDS, boardByLayoutId, defaultAngle } from '../board/boards'
import { holdSetContext } from '../board/holdSetMembership'
import { instagramUrl } from './gymLinks'

// Guards the published gym list (public/gyms.json, written by scripts/publish_gym_data.py
// from gym-data/gyms.json) against the board registry. A gym's boards are typed in by hand,
// so a layout the app does not have, an angle that board does not offer or a misspelt board
// name must not ship. See docs/gym-directory.md.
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
  instagram?: string
  led?: boolean
  /** Only ever "reported": every board is a climber's word. A gym with a confirmed board
   *  has no state. */
  state?: string
  /** Every board the gym lists. Left out for a gym with none. */
  boards?: PublishedBoard[]
}

interface PublishedBoard {
  layoutId: number
  angle: number
  boardName: string
  holdSets?: number[]
  /** Only ever "reported"; a confirmed board has no state. */
  state?: string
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
/** Every listed board, with the id of its gym for the failure message. */
const boards = gyms.flatMap((g) => (g.boards ?? []).map((b) => ({ gym: g.id, ...b })))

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
  it('holds only Instagram handles the sheet would link', () => {
    for (const g of gyms) {
      if ('instagram' in g) expect(instagramUrl(g.instagram), g.id).not.toBeNull()
    }
  })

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

  it('gives every listed board a board, an angle and a name from the registry', () => {
    expect(boards.length).toBeGreaterThan(0)
    for (const b of boards) {
      const board = boardByLayoutId(b.layoutId)
      expect(board, `${b.gym}: layoutId ${b.layoutId} is not in BOARDS`).toBeDefined()
      expect(board?.angles, `${b.gym}: ${board?.name} has no ${b.angle}° catalog`).toContain(b.angle)
      expect(b.boardName, `${b.gym}: boardName must equal the registry's name`).toBe(board?.name)
    }
  })

  it('holds a board list only for a gym that lists a board, and no board in fields on the gym', () => {
    for (const g of gyms) {
      if (g.boards !== undefined) expect(g.boards.length, `${g.id}: an empty list is left out`).toBeGreaterThan(0)
      for (const key of ['layoutId', 'angle', 'boardName', 'holdSets', 'holdSetNames']) {
        expect(key in g, `${g.id}: ${key} belongs to a board, not to the gym`).toBe(false)
      }
    }
  })

  it('lists a gym’s boards in order, layout id rising then the steeper angle first, with no board twice', () => {
    for (const g of gyms) {
      const list = g.boards ?? []
      const ordered = [...list].sort((a, b) => a.layoutId - b.layoutId || b.angle - a.angle)
      expect(list, g.id).toEqual(ordered)
      expect(new Set(list.map((b) => `${b.layoutId}@${b.angle}`)).size, g.id).toBe(list.length)
    }
  })

  it('marks a board, and a gym with no confirmed board, as reported or leaves the state out', () => {
    for (const b of boards) {
      if (b.state !== undefined) expect(b.state, b.gym).toBe('reported')
    }
    for (const g of gyms) {
      const list = g.boards ?? []
      // A gym is reported when it lists boards and none of them is confirmed.
      const allReported = list.length > 0 && list.every((b) => b.state === 'reported')
      expect(g.state, g.id).toBe(allReported ? 'reported' : undefined)
    }
  })

  it("lists only hold sets of the board's own, sorted and without repeats", () => {
    for (const b of boards) {
      expect('holdSetNames' in b, `${b.gym}: names belong to the site copy only`).toBe(false)
      if (b.holdSets === undefined) continue
      const own = filterableHoldSets(b.layoutId).map((s) => s.id)
      for (const id of b.holdSets) expect(own, `${b.gym}: hold set ${id} is not one of ${b.boardName}'s`).toContain(id)
      expect(b.holdSets.length, `${b.gym}: unknown hold sets are left out`).toBeGreaterThan(0)
      expect(b.holdSets, b.gym).toEqual([...new Set(b.holdSets)].sort((a, b) => a - b))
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
