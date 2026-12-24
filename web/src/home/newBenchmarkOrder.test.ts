import { describe, expect, it } from 'vitest'
import type { CatalogProblem } from '../catalog/catalogSync'
import type { Ascent } from '../logbook/ascents'
import { orderNewBenchmarks, topGradeIndex } from './newBenchmarkOrder'
import { gradeIndex } from '../board/grades'

const LAYOUT = 3

const sent = (problemGrade: string, over: Partial<Ascent> = {}): Ascent => ({
  id: `a-${problemGrade}`,
  date: '2026-12-01T20:00:00Z',
  sourceCatalogId: null,
  userProblemId: null,
  problemName: 'Any',
  problemGrade,
  votedGrade: problemGrade,
  tries: 1,
  stars: 0,
  comment: '',
  sent: true,
  boardLayoutId: LAYOUT,
  ...over,
})

const candidate = (id: string, grade: string, createdAt = '2026-12-10T10:00:00+00:00', repeats = 0) => ({
  problem: { source_catalog_id: id, grade, repeats } as CatalogProblem,
  createdAt,
})

const ids = (problems: CatalogProblem[]) => problems.map((p) => p.source_catalog_id)

describe('topGradeIndex', () => {
  it('is the hardest grade sent on the board', () => {
    expect(topGradeIndex([sent('6B+'), sent('7A'), sent('6C')], LAYOUT)).toBe(gradeIndex('7A'))
  })

  it('ignores tries that were not sends, other boards and grades off the scale', () => {
    const ascents = [
      sent('6B'),
      sent('7C', { sent: false }),
      sent('7B', { boardLayoutId: 9 }),
      sent('V9'),
    ]
    expect(topGradeIndex(ascents, LAYOUT)).toBe(gradeIndex('6B'))
  })

  it('is null with no sends', () => {
    expect(topGradeIndex([], LAYOUT)).toBeNull()
    expect(topGradeIndex([sent('7A', { sent: false })], LAYOUT)).toBeNull()
  })
})

describe('orderNewBenchmarks', () => {
  it('with no top grade: newest first, then most repeats', () => {
    const ordered = orderNewBenchmarks(
      [
        candidate('old', '7A', '2026-12-01T10:00:00+00:00', 900),
        candidate('new-quiet', '6B', '2026-12-20T10:00:00+00:00', 1),
        candidate('new-busy', '8A', '2026-12-20T10:00:00+00:00', 50),
      ],
      null,
    )
    expect(ids(ordered)).toEqual(['new-busy', 'new-quiet', 'old'])
  })

  it('one grade below the top to one above comes first, then down to three below, then the rest', () => {
    const top = gradeIndex('7A')
    const ordered = orderNewBenchmarks(
      [
        candidate('far-below', '6A+'),
        candidate('band-low', '6B+'),
        candidate('above', '7A+'),
        candidate('top', '7A'),
        candidate('just-outside', '7B'),
        candidate('below', '6C+'),
        candidate('band', '6C'),
      ],
      top,
    )
    expect(ids(ordered).slice(0, 3).sort()).toEqual(['above', 'below', 'top'])
    expect(ids(ordered).slice(3, 5).sort()).toEqual(['band', 'band-low'])
    // Outside the band the nearest comes first: 7B is one step above it, 6A+ two below.
    expect(ids(ordered).slice(5)).toEqual(['just-outside', 'far-below'])
  })

  it('inside a group: newest first, then most repeats', () => {
    const top = gradeIndex('7A')
    const ordered = orderNewBenchmarks(
      [
        candidate('older', '7A', '2026-12-05T10:00:00+00:00', 500),
        candidate('newer-quiet', '6C+', '2026-12-15T10:00:00+00:00', 2),
        candidate('newer-busy', '7A+', '2026-12-15T10:00:00+00:00', 40),
      ],
      top,
    )
    expect(ids(ordered)).toEqual(['newer-busy', 'newer-quiet', 'older'])
  })

  it('a grade off the scale goes last', () => {
    const ordered = orderNewBenchmarks(
      [candidate('odd', '?', '2026-12-20T10:00:00+00:00'), candidate('far', '8B+', '2026-12-01T10:00:00+00:00')],
      gradeIndex('6B'),
    )
    expect(ids(ordered)).toEqual(['far', 'odd'])
  })
})
