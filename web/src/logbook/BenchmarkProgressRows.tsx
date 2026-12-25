// Benchmark progress, the upper half of Home's Benchmarks section: a ring with the share of
// the board's benchmarks the user has sent. "Show grades" expands one bar per grade (sent of
// total), hardest grade on top; collapsed by default so Home stays short.
//
// Expanded, it has two modes. "All grades" (the default): the ring and count cover
// every benchmark on the board, while the bars stop at the user's hardest send — the grades
// above it are all empty and would only make the list long. "Custom": the catalog
// filter's grade buttons set a range, and the ring, count and bars all follow it.
// The mode and the expanded state are remembered per device, the custom range per board.
//
// Totals come from the cached catalog slab for the board's current angle — a cache read
// only, it never starts a slab download. With no cached slab (or no benchmarks) there are
// no rows, and the section leaves this half out.

import { useEffect, useId, useMemo, useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { ChevronDown, SlidersHorizontal } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { ToggleGroup, ToggleGroupItem } from '@/components/ui/toggle-group'
import { cn } from '@/lib/utils'
import { GradeRangeBadges } from '../board/GradeRangeBadges'
import { GradeRangeButtons } from '../board/GradeRangeButtons'
import type { GradeRange } from '../board/gradeRange'
import { defaultAngle, hasAngleChoice, type CatalogBoardDef } from '../board/boards'
import { getActiveHoldSetsRaw, getAngle } from '../board/boardStore'
import { holdSetContext, isClimbable } from '../board/holdSetMembership'
import type { BenchmarkEvent } from '../catalog/benchmarkNewsStore'
import { CATALOG_SEARCH_DEFAULTS, filtersToSearch } from '../catalog/catalogSearch'
import { readSlabBenchmarks, type CatalogProblem } from '../catalog/catalogSync'
import { DEFAULT_FILTERS } from '../catalog/filters'
import {
  benchmarkRows,
  type BenchmarkGradeRow,
  defaultRange,
  EVERY_GRADE,
  gradeSpan,
  loadExpanded,
  loadMode,
  loadRange,
  pickedGrades,
  rangeText,
  rowsInRange,
  saveExpanded,
  saveMode,
  saveRange,
  summarize,
  type RangeMode,
} from './benchmarkProgress'

const RING_RADIUS = 24
const RING_LENGTH = 2 * Math.PI * RING_RADIUS
/** Shortest track, in percent, so a grade with very few benchmarks is still visible. */
const MIN_TRACK = 6

const MODES: { value: RangeMode; label: string }[] = [
  { value: 'all', label: 'All grades' },
  { value: 'custom', label: 'Custom' },
]

/** The benchmarks last read, so on the way back to Home the section is drawn at once. Read
 *  again at every visit: a catalog sync can have changed them. */
let lastRead: { key: string; benchmarks: CatalogProblem[] } | null = null

/** The board's benchmarks per grade at its angle, with how many of them are in `sentIds`.
 *  Undefined until the cache has answered; empty when it holds none. Null `sentIds` (the
 *  climber's sends are not known) gives no rows, but signed in the cache is read all the same,
 *  so they are there with the logbook. `confirmed`, the new
 *  benchmarks last brought up to date from the server, has the cache read again when others
 *  are: they are in it only from then on. */
export function useBenchmarkProgress(
  board: CatalogBoardDef,
  sentIds: ReadonlySet<string> | null,
  { signedIn = true, confirmed = null }: { signedIn?: boolean; confirmed?: BenchmarkEvent[] | null } = {},
): BenchmarkGradeRow[] | undefined {
  const { layoutId } = board
  const angle = getAngle(board)
  const activeHoldSetsRaw = getActiveHoldSetsRaw(layoutId)

  // Tagged with the slab they belong to so a board/angle switch never counts the previous
  // slab's rows while the new one loads.
  const slabKey = `${layoutId}_${angle}`
  const [read, setRead] = useState(lastRead)
  // By id, and kept while the next list is on its way: a fetch that brings the same ones costs
  // no second read.
  const [brought, setBrought] = useState('')
  const confirmedIds = confirmed?.map((e) => e.sourceCatalogId).join() ?? brought
  if (confirmedIds !== brought) setBrought(confirmedIds)
  useEffect(() => {
    if (!signedIn) return
    let cancelled = false
    readSlabBenchmarks(layoutId, angle)
      .catch((): CatalogProblem[] => []) // no cache → no progress
      .then((benchmarks) => {
        if (cancelled) return
        const next = { key: slabKey, benchmarks }
        // Not an empty one: the catalog may be here by the next visit, and the new benchmarks
        // would be drawn before the progress above them.
        lastRead = benchmarks.length > 0 ? next : null
        setRead(next)
      })
    return () => {
      cancelled = true
    }
  }, [signedIn, layoutId, angle, slabKey, brought])

  return useMemo(() => {
    if (!sentIds) return []
    if (read?.key !== slabKey) return undefined
    const { membership, active } = holdSetContext(board.membershipResource, activeHoldSetsRaw)
    return benchmarkRows(read.benchmarks, sentIds, (holds) => isClimbable(membership, holds, active))
  }, [read, slabKey, board.membershipResource, activeHoldSetsRaw, sentIds])
}

/** The All grades / Custom choice and the custom range, as remembered on this device. */
export interface GradeChoice {
  mode: RangeMode
  picked: GradeRange | null
  changeMode: (next: RangeMode) => void
  changeRange: (next: GradeRange) => void
}

/** Use in a component with `key={layoutId}`, so the custom range reloads on a board switch. */
export function useGradeChoice(layoutId: number): GradeChoice {
  const [mode, setMode] = useState<RangeMode>(loadMode)
  const [picked, setPicked] = useState<GradeRange | null>(() => loadRange(layoutId))
  return {
    mode,
    picked,
    changeMode: (next) => {
      saveMode(next)
      setMode(next)
    },
    changeRange: (next) => {
      setPicked(next)
      saveRange(layoutId, next)
    },
  }
}

interface Props {
  board: CatalogBoardDef
  /** From `useBenchmarkProgress`. */
  rows: BenchmarkGradeRow[]
  /** From `useGradeChoice`. */
  choice: GradeChoice
}

export function BenchmarkProgress({ board, rows: allRows, choice: { mode, picked, changeMode, changeRange } }: Props) {
  const navigate = useNavigate()
  const gradesId = useId()
  const angle = getAngle(board)

  const [expanded, setExpanded] = useState(loadExpanded)

  const span = gradeSpan(allRows)
  const upToHardest = defaultRange(allRows)
  if (!span || !upToHardest) return null

  const narrowed = pickedGrades(allRows, mode, picked)
  const custom = narrowed ?? span
  const isCustom = mode === 'custom'
  // The bars: the custom range, or only up to the hardest send.
  const rows = rowsInRange(allRows, isCustom ? custom : upToHardest)
  const maxTotal = summarize(rows).maxTotal
  // The ring and count: the custom range, or the whole board.
  const summary = summarize(isCustom ? rows : allRows)

  function toggleExpanded() {
    saveExpanded(!expanded)
    setExpanded(!expanded)
  }

  /** Open the catalog on this grade's benchmarks the user hasn't sent yet. */
  function openUnsent(ordinal: number) {
    void navigate({
      to: '/board/$layoutId/catalog',
      params: { layoutId: String(board.layoutId) },
      search: {
        ...CATALOG_SEARCH_DEFAULTS,
        ...filtersToSearch({
          ...DEFAULT_FILTERS,
          benchmarkOnly: true,
          gradeRange: [ordinal, ordinal],
          statusFilters: ['attempted', 'unlogged'],
        }),
        angle: angle === defaultAngle(board) ? 0 : angle,
      },
    })
  }

  return (
    <div className="p-3">
      <div className="flex items-center gap-3">
        <div
          role="img"
          aria-label={`${summary.percent}% of benchmarks sent`}
          className="relative size-14 shrink-0"
        >
          <svg viewBox="0 0 56 56" className="size-14 -rotate-90" aria-hidden>
            <circle cx="28" cy="28" r={RING_RADIUS} fill="none" strokeWidth="6" className="stroke-muted" />
            {/* Skipped at 0%: a zero-length dash with a round cap would still draw a dot. */}
            {summary.percent > 0 && (
              <circle
                cx="28"
                cy="28"
                r={RING_RADIUS}
                fill="none"
                strokeWidth="6"
                strokeLinecap="round"
                strokeDasharray={`${(RING_LENGTH * summary.percent) / 100} ${RING_LENGTH}`}
                className="stroke-primary"
              />
            )}
          </svg>
          <span className="absolute inset-0 flex items-center justify-center text-xs font-semibold tabular-nums">
            {summary.percent}%
          </span>
        </div>

        {/* Wraps: on a small phone the pill goes under the count. */}
        <div className="flex min-w-0 flex-1 flex-wrap items-center justify-between gap-x-2 gap-y-1.5">
          <div className="whitespace-nowrap">
            <p className="text-sm font-semibold tabular-nums">
              {summary.sent} of {summary.total} sent
            </p>
            <p className="text-xs text-muted-foreground tabular-nums">
              {summary.total - summary.sent} left
              {hasAngleChoice(board) && ` at ${angle}°`}
            </p>
          </div>

          {/* Says what a smaller total covers, so it isn't mistaken for the whole board, and that
              the new ones are filtered too. after: a taller touch target than the pill. */}
          {narrowed && (
            <button
              type="button"
              aria-label={`Grade filter: ${rangeText(narrowed)}`}
              aria-expanded={expanded}
              aria-controls={gradesId}
              onClick={toggleExpanded}
              className="relative flex h-7 shrink-0 items-center gap-1.5 rounded-full bg-primary/10 pr-2.5 pl-2 text-xs font-semibold whitespace-nowrap text-primary tabular-nums transition-colors outline-none after:absolute after:-inset-y-2 after:inset-x-0 hover:bg-primary/20 focus-visible:ring-3 focus-visible:ring-ring/50 dark:bg-primary/20 dark:text-blue-200 dark:hover:bg-primary/30"
            >
              <SlidersHorizontal aria-hidden className="size-3.5" />
              {rangeText(narrowed)}
            </button>
          )}
        </div>

        <Button
          variant="ghost"
          size="icon-sm"
          className="shrink-0 text-muted-foreground"
          aria-label={expanded ? 'Hide grades' : 'Show grades'}
          aria-expanded={expanded}
          aria-controls={gradesId}
          onClick={toggleExpanded}
        >
          <ChevronDown className={cn('transition-transform', expanded && 'rotate-180')} aria-hidden />
        </Button>
      </div>

      {expanded && (
        <div id={gradesId} className="mt-3">
          {span[0] < span[1] && (
            <div className="mb-3 space-y-3">
              <ToggleGroup
                aria-label="Grades shown"
                variant="outline"
                size="sm"
                spacing={0}
                value={[mode]}
                // Single-select base-ui group returns a one-item array; ignore an empty
                // array so the current choice can't be toggled off (one is always chosen).
                onValueChange={(value) => {
                  const next = value[0] as RangeMode | undefined
                  if (next) changeMode(next)
                }}
                className="w-full"
              >
                {MODES.map(({ value, label }) => (
                  <ToggleGroupItem key={value} value={value} className="flex-1 text-xs">
                    {label}
                  </ToggleGroupItem>
                ))}
              </ToggleGroup>

              {/* Custom: the same grade buttons as the catalog filter. */}
              {isCustom && (
                <div className="space-y-2">
                  <div className="flex items-center gap-2">
                    <span className="text-xs font-medium text-muted-foreground">Grade</span>
                    <div className="ml-auto flex items-center gap-1.5">
                      <GradeRangeBadges range={custom} />
                    </div>
                  </div>
                  {/* -mx-3: the row scrolls out to the card's edges. */}
                  <GradeRangeButtons
                    span={span}
                    value={custom}
                    onChange={(next) => changeRange(next ?? EVERY_GRADE)}
                    className="-mx-3 px-3"
                  />
                </div>
              )}
            </div>
          )}
          {/* Hardest grade on top, like a pyramid. Track length = this grade's share of the
              largest visible grade; fill = sent / total. */}
          <ul className="space-y-0.5">
            {[...rows].reverse().map((row) => (
              <li key={row.ordinal}>
                <button
                  type="button"
                  onClick={() => openUnsent(row.ordinal)}
                  aria-label={`${row.grade}: ${row.sent} of ${row.total} sent. Show the ones left in the catalog`}
                  className="grid w-full grid-cols-[2rem_1fr_3rem] items-center gap-2 rounded-md py-1.5 text-xs text-muted-foreground tabular-nums transition-colors hover:text-foreground"
                >
                  <span className="text-left">{row.grade}</span>
                  <span className="block">
                    <span
                      className="block h-2 overflow-hidden rounded-full bg-muted"
                      style={{ width: `${Math.max((row.total / maxTotal) * 100, MIN_TRACK)}%` }}
                    >
                      <span
                        className="block h-full rounded-full bg-primary"
                        style={{ width: `${(row.sent / row.total) * 100}%` }}
                      />
                    </span>
                  </span>
                  <span className="text-right">
                    {row.sent}/{row.total}
                  </span>
                </button>
              </li>
            ))}
          </ul>
        </div>
      )}
    </div>
  )
}
