/** Inclusive ordinal [min, max] over FONT_GRADES. */
export type GradeRange = [number, number]

/**
 * The range after tapping `grade` in the grade buttons:
 * - a lone selected grade + another grade → everything between the two;
 * - the lone selected grade itself → null (cleared);
 * - anything else (nothing selected, or a range already set) → start over from the tapped grade.
 *
 * A range covering the whole `span` is null too: it filters nothing. A lone grade outside the
 * span has no button on screen, so it never acts as the first end of a new range.
 */
export function tapGrade(value: GradeRange | null, grade: number, span: GradeRange): GradeRange | null {
  const lone = value && value[0] === value[1] && value[0] >= span[0] && value[0] <= span[1]
  if (!lone) return span[0] === span[1] ? null : [grade, grade]
  if (value[0] === grade) return null
  const next: GradeRange = [Math.min(value[0], grade), Math.max(value[0], grade)]
  return next[0] === span[0] && next[1] === span[1] ? null : next
}
