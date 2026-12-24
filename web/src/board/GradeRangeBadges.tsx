import { gradeBadgeCls } from './gradeBadge'
import type { GradeRange } from './gradeRange'
import { FONT_GRADES } from './grades'

/** A grade range as badges: "6C to 7A", or the one grade when both ends match. */
export function GradeRangeBadges({ range: [lo, hi] }: { range: GradeRange }) {
  return (
    <>
      <span className={gradeBadgeCls}>{FONT_GRADES[lo]}</span>
      {hi !== lo && (
        <>
          <span className="text-xs text-muted-foreground">to</span>
          <span className={gradeBadgeCls}>{FONT_GRADES[hi]}</span>
        </>
      )}
    </>
  )
}
