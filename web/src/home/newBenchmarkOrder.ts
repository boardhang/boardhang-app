// The order of Home's "New benchmarks" section. The ones around the climber's hardest send
// come first: those are the ones they are most likely to want to try next. The grade only
// orders the list; no problem is left out because of it.

import { FONT_GRADES, gradeIndex } from '../board/grades'
import type { CatalogProblem } from '../catalog/catalogSync'
import type { Ascent } from '../logbook/ascents'

/** A new benchmark and when it became one (ISO 8601). */
export interface NewBenchmarkCandidate {
  problem: CatalogProblem
  createdAt: string
}

/** Grade steps below the top grade that still count as the climber's level. */
const BAND_BELOW = 3
/** Grade steps either side of the top grade that come first. */
const NEAR_TOP = 1

const onScale = (index: number) => index < FONT_GRADES.length

/** The hardest grade sent on the board, as a position on the grade scale, or null with no
 *  graded send. */
export function topGradeIndex(ascents: Ascent[], layoutId: number): number | null {
  let top: number | null = null
  for (const a of ascents) {
    if (!a.sent || a.boardLayoutId !== layoutId) continue
    const index = gradeIndex(a.problemGrade)
    if (onScale(index) && (top === null || index > top)) top = index
  }
  return top
}

/**
 * With a top grade: one step below it to one above first, then down to three below, then the
 * rest, nearest first. Inside each of those: newest first, then most repeats. Without one:
 * newest first, then most repeats.
 */
export function orderNewBenchmarks(candidates: NewBenchmarkCandidate[], top: number | null): CatalogProblem[] {
  const ranked = candidates.map(({ problem, createdAt }) => {
    const grade = gradeIndex(problem.grade)
    return { problem, addedMs: Date.parse(createdAt), ...gradeRank(grade, top) }
  })
  ranked.sort(
    (a, b) =>
      a.tier - b.tier ||
      compare(a.distance, b.distance) ||
      b.addedMs - a.addedMs ||
      b.problem.repeats - a.problem.repeats ||
      a.problem.source_catalog_id.localeCompare(b.problem.source_catalog_id),
  )
  return ranked.map((r) => r.problem)
}

/** Which group a grade falls in, and for the last group how far outside the band it is. */
function gradeRank(grade: number, top: number | null): { tier: number; distance: number } {
  if (top === null) return { tier: 0, distance: 0 }
  if (!onScale(grade)) return { tier: 2, distance: Number.POSITIVE_INFINITY }
  const low = top - BAND_BELOW
  const high = top + NEAR_TOP
  if (grade >= top - NEAR_TOP && grade <= high) return { tier: 0, distance: 0 }
  if (grade >= low && grade <= high) return { tier: 1, distance: 0 }
  return { tier: 2, distance: grade < low ? low - grade : grade - high }
}

// Not a subtraction: two off-scale grades are both infinitely far, and their difference is NaN.
const compare = (a: number, b: number) => (a === b ? 0 : a < b ? -1 : 1)
