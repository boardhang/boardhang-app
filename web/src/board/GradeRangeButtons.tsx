// Grade range picker: one button per grade, in a sideways-scrolling row (wrapped onto several
// lines when there is a mouse). Tap one grade for
// just that grade, tap a second to fill in everything between (see `tapGrade`). Shared by the
// catalog's filter sheet, its pinned Grade control and the Logbook's benchmark card.

import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { Toggle } from '@/components/ui/toggle'
import { cn } from '@/lib/utils'
import { FONT_GRADES } from './grades'
import { tapGrade, type GradeRange } from './gradeRange'

interface GradeRangeButtonsProps {
  /** The grades on offer, as an ordinal [min, max]. */
  span: GradeRange
  /** The selected range; null = any grade. */
  value: GradeRange | null
  onChange: (next: GradeRange | null) => void
  /** Classes for the scrolling row, e.g. a negative margin so it runs to the container's edge. */
  className?: string
}

/** How long a tap is shown without `value` following it. */
const PENDING_MS = 1000

const rangeKey = (range: GradeRange | null) => range?.join('-') ?? ''

export function GradeRangeButtons({ span, value, onChange, className }: GradeRangeButtonsProps) {
  // The catalog's range travels through the URL, so `value` lags a tap by a moment. Hold the
  // tapped range until `value` changes: the button responds at once, and a quick second tap
  // extends the first one instead of acting on the old range.
  const [pending, setPending] = useState<{ range: GradeRange | null } | null>(null)
  const [seenValue, setSeenValue] = useState(rangeKey(value))
  if (seenValue !== rangeKey(value)) {
    setSeenValue(rangeKey(value))
    setPending(null)
  }
  // If `value` never follows (say "Clear filters" right after a tap), stop showing the tap.
  useEffect(() => {
    if (!pending) return
    const timer = setTimeout(() => setPending(null), PENDING_MS)
    return () => clearTimeout(timer)
  }, [pending])
  const shown = pending ? pending.range : value

  // Open on the selected grades, which may sit off the right edge. Only on mount and when the
  // offered grades change, never on a tap: the row must not move under the finger.
  const rowRef = useRef<HTMLDivElement>(null)
  const [spanLo, spanHi] = span
  useLayoutEffect(() => {
    const row = rowRef.current
    const pressed = row?.querySelectorAll<HTMLElement>('[aria-pressed="true"]')
    if (!row || !pressed?.length) return
    const first = pressed[0]
    const last = pressed[pressed.length - 1]
    const width = last.offsetLeft + last.offsetWidth - first.offsetLeft
    // Centre the range; one too wide to fit starts at its easiest grade instead.
    row.scrollLeft = first.offsetLeft - Math.max(16, (row.clientWidth - width) / 2)
  }, [spanLo, spanHi])

  function tap(grade: number) {
    const next = tapGrade(shown, grade, span)
    if (rangeKey(next) === rangeKey(shown)) return
    setPending({ range: next })
    onChange(next)
  }

  const grades = Array.from({ length: spanHi - spanLo + 1 }, (_, i) => spanLo + i)
  return (
    <div className="space-y-1.5">
      <div
        ref={rowRef}
        role="group"
        aria-label="Grade range"
        // py/-my: room for the focus ring, which the scroll box would otherwise clip.
        // No scrollbar: it sits on top of the buttons. The edge fade shows there are more grades.
        // A wheel mouse can't scroll sideways, so with a mouse the row wraps to show every grade.
        className={cn('no-scrollbar scroll-fade-x scroll-fade-6 relative -my-1 flex gap-1.5 overflow-x-auto overscroll-x-contain py-1 pointer-fine:flex-wrap pointer-fine:mask-none', className)}
      >
        {grades.map((grade) => {
          const isEnd = shown !== null && (grade === shown[0] || grade === shown[1])
          return (
            <Toggle
              key={grade}
              variant="outline"
              pressed={shown !== null && grade >= shown[0] && grade <= shown[1]}
              onPressedChange={() => tap(grade)}
              className={cn(
                'h-11 w-[50px] shrink-0 px-0 font-semibold tabular-nums',
                isEnd
                  ? 'hover:bg-primary hover:text-primary-foreground aria-pressed:border-primary aria-pressed:bg-primary aria-pressed:text-primary-foreground'
                  : // Between the ends: the same tint as the readout badges (gradeBadgeCls).
                    'aria-pressed:border-transparent aria-pressed:bg-primary/10 aria-pressed:text-primary dark:aria-pressed:text-blue-200',
              )}
            >
              {FONT_GRADES[grade]}
            </Toggle>
          )
        })}
      </div>
      <p className="pt-1 text-xs text-muted-foreground">
        {shown === null
          ? 'Tap a grade.'
          : shown[0] === shown[1]
            ? 'Tap another grade to make a range.'
            : 'Tap any grade to start again.'}
      </p>
    </div>
  )
}
