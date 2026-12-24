// The nav control for a PINNED rich facet (Grade, Holds, Sort, min-stars, Status, Methods).
// Renders a compact header button that reflects the facet's active value; tapping opens the
// facet's control. Grade/Sort/min-stars/Status/Methods open a shadcn Popover with the control
// plus an inline Clear (no ✕ micro-target in the nav row); Holds routes to the full-board
// HoldFilterPicker. An active facet's button gets the accent fill so "on" reads at a glance.
//
// Status is the one facet with two shapes: solo it edits FilterState.statusFilters, but inside a
// collab session it edits PER-MEMBER status in the sessions store (the sheet's U5 rows) — so the
// popover swaps in SessionStatusRows and clears via the store, not a FilterState patch.
//
// Lists and Setter are handled by FilterPillBar directly (each opens its own sheet; Lists is
// board-gated), so they are not cases here. The control markup mirrors FilterControls so the two
// surfaces match.

import { useRef, useState } from 'react'
import { ChevronRight } from 'lucide-react'
import type { CatalogBoardDef } from '../board/boards'
import { FONT_GRADES } from '../board/grades'
import { GradeRangeButtons } from '../board/GradeRangeButtons'
import { HoldFilterPicker } from './HoldFilterPicker'
import { SessionStatusRows } from './SessionStatusRows'
import { useSessionFilterRows } from './useSessionFilterRows'
import {
  METHOD_LABELS,
  SORT_LABELS,
  STATUS_KEYS,
  STATUS_LABELS,
  STATUS_SHORT_LABELS,
  sortDimension,
  type FilterState,
  type SortKey,
  type StatusKey,
} from './filters'
import {
  facetActiveLabel,
  facetClearPatch,
  facetPaused,
  isFacetActive,
  type FacetContext,
  type PinnableFacetId,
} from './pinnableFacets'
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from '@/components/ui/popover'
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select'
import { Toggle } from '@/components/ui/toggle'
import { Button } from '@/components/ui/button'
import { cn } from '@/lib/utils'

const SORT_KEYS: SortKey[] = ['easiest', 'hardest', 'rated', 'repeats']
const RATING_LABELS: Record<string, string> = {
  '0': 'Any rating',
  '1': '1★ and up',
  '2': '2★ and up',
  '3': '3★ and up',
  '4': '4★ and up',
  '5': '5★ and up',
}

interface FacetControlPopoverProps {
  facetId: Exclude<PinnableFacetId, 'benchmarks' | 'favorites' | 'lists' | 'setters'>
  filters: FilterState
  /** Receives only the changed fields; the caller merges them into the current filters. */
  onChange: (patch: Partial<FilterState>) => void
  ctx: FacetContext
  /** The slab's grade span (ordinal [min, max]) for the Grade buttons. */
  gradeSpan: [number, number]
  /** The active board — the HoldFilterPicker's geometry source. */
  board: CatalogBoardDef
}

/** Shared nav-trigger styling: the tinted accent "on" look when active (matching the pressed
 *  Benchmarks/Favorites toggles), a plain outline when not — never the loud solid primary.
 *
 *  `paused` is the third state (session status only): selected but not being applied. It reads
 *  as a dashed, dimmed outline — deliberately NOT the accent fill (nothing is filtering) and not
 *  the plain outline either (something IS set). The dash carries it; opacity alone would read as
 *  disabled, and the control is fully interactive. */
function triggerClass(active: boolean, paused = false): string {
  return cn(
    'inline-flex h-6 shrink-0 items-center gap-1 rounded-md px-2 text-xs font-medium transition-colors',
    active
      ? 'border border-accent bg-accent text-accent-foreground'
      : 'border border-input bg-transparent text-foreground hover:bg-muted hover:text-foreground',
    paused && 'border-dashed opacity-60',
  )
}

export function FacetControlPopover({
  facetId,
  filters,
  onChange,
  ctx,
  gradeSpan,
  board,
}: FacetControlPopoverProps) {
  const active = isFacetActive(facetId, filters, ctx)
  const label = facetActiveLabel(facetId, filters, ctx)
  // Selected but not applied (stale/failed projection) — dimmed, and said out loud in the
  // accessible name, since dimming reaches neither a screen reader nor a colour-blind user.
  const paused = facetPaused(facetId, ctx)
  const triggerLabel = paused ? `${label} — filtering paused, showing all problems` : label
  // "Is there something to clear" — for session status that is the raw selection count, not
  // `active` (which a paused projection correctly turns off).
  const clearable =
    facetId === 'status' && ctx.inSession ? ctx.sessionStatus.members > 0 : active
  const set = onChange

  // Status-in-a-session renders the per-member rows instead of the single-user chips. Read
  // unconditionally (hook rules) — undefined unless a session targets this board.
  const session = useSessionFilterRows(board)
  const sessionStatus = facetId === 'status' ? session : undefined

  // Holds is not a popover — it opens the full-board picker, like the sheet's Holds row.
  const [holdPickerOpen, setHoldPickerOpen] = useState(false)
  const contentRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  if (facetId === 'holds') {
    return (
      <>
        <button
          type="button"
          onClick={() => setHoldPickerOpen(true)}
          aria-label="Filter by holds"
          className={triggerClass(active)}
        >
          {label}
        </button>
        <HoldFilterPicker
          board={board}
          open={holdPickerOpen}
          onOpenChange={setHoldPickerOpen}
          value={filters.holdsFilter}
          onChange={(holdsFilter) => set({ holdsFilter })}
        />
      </>
    )
  }

  return (
    <Popover>
      <PopoverTrigger
        ref={triggerRef}
        render={
          <button
            type="button"
            aria-label={triggerLabel}
            title={paused ? 'Filtering paused — showing all problems' : undefined}
            className={triggerClass(active, paused)}
          />
        }
      >
        {label}
        <ChevronRight aria-hidden className="size-3 rotate-90 opacity-60" />
      </PopoverTrigger>
      {/* w-80 for the session rows: a member line is an avatar + name + the three-segment control,
          and at w-72 the name column starves to ~7 characters. Still clears a 390px phone. */}
      <PopoverContent
        ref={contentRef}
        // Grade spans the whole column (the app shell caps at 480px) under the filter bar, so as
        // many grades as possible fit; every other facet is a small popover under its own button.
        align={facetId === 'grade' ? 'center' : 'start'}
        anchor={
          facetId === 'grade' ? () => triggerRef.current?.closest('[role="group"]') ?? null : undefined
        }
        className={cn(
          'space-y-3',
          facetId === 'grade'
            ? 'w-[calc(min(100vw,480px)-2rem)]'
            : sessionStatus
              ? 'w-80'
              : 'w-64',
        )}
        // By default the first button gets focus, and focusing the easiest grade would scroll the
        // grade row away from the selection — so focus the selected grade. Touch focuses the popup
        // itself, which is what Base UI does when no initialFocus is given.
        initialFocus={(openType) =>
          openType === 'touch'
            ? contentRef.current
            : ((facetId === 'grade' &&
                contentRef.current?.querySelector<HTMLElement>('[aria-pressed="true"]')) ||
              true)
        }
      >
        {sessionStatus ? (
          <div className="space-y-1.5">
            <div className="text-xs font-medium text-muted-foreground">Ascent status</div>
            <SessionStatusRows session={sessionStatus} scrollClassName="max-h-56" />
          </div>
        ) : (
          <FacetBody facetId={facetId} filters={filters} set={set} gradeSpan={gradeSpan} />
        )}
        {/* Clear keys off "is there something to clear", which for session status is NOT the same
            as `active`: a paused projection makes the facet correctly read inactive (nothing is
            being filtered) while the selections still exist in the rows below. Gating Clear on
            `active` would strand a user with selections they can see and cannot remove. */}
        {clearable && facetId !== 'sort' && (
          <Button
            variant="ghost"
            size="sm"
            className="w-full text-muted-foreground"
            // Per-member status lives in the sessions store — clearing it is a store write,
            // not a FilterState patch (see facetClearPatch).
            onClick={() => (sessionStatus ? sessionStatus.onClearAll() : set(facetClearPatch(facetId)))}
          >
            Clear
          </Button>
        )}
      </PopoverContent>
    </Popover>
  )
}

/** The per-facet control body inside the popover (mirrors the FilterControls rows). */
function FacetBody({
  facetId,
  filters,
  set,
  gradeSpan,
}: {
  facetId: PinnableFacetId
  filters: FilterState
  set: (patch: Partial<FilterState>) => void
  gradeSpan: [number, number]
}) {
  switch (facetId) {
    case 'grade':
      return <GradeBody filters={filters} set={set} gradeSpan={gradeSpan} />
    case 'sort':
      return <SortBody filters={filters} set={set} />
    case 'stars':
      return (
        <div className="space-y-1.5">
          <div className="text-xs font-medium text-muted-foreground">Min rating</div>
          <Select
            items={RATING_LABELS}
            value={String(filters.minStars)}
            onValueChange={(v) => set({ minStars: Number(v) })}
          >
            <SelectTrigger className="w-full">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              {Object.entries(RATING_LABELS).map(([v, l]) => (
                <SelectItem key={v} value={v}>
                  {l}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
      )
    case 'status':
      return (
        <div className="space-y-1.5">
          <div className="text-xs font-medium text-muted-foreground">Ascent status</div>
          <div className="flex flex-wrap gap-1.5">
            {STATUS_KEYS.map((k) => (
              <Toggle
                key={k}
                variant="outline"
                size="sm"
                pressed={filters.statusFilters.includes(k)}
                onPressedChange={(on) =>
                  set({
                    statusFilters: on
                      ? [...filters.statusFilters, k]
                      : filters.statusFilters.filter((x) => x !== k),
                  })
                }
                // Shared picker wording (see STATUS_SHORT_LABELS); the canonical form stays on the
                // title, which is also what this facet's chip and collapsed label say.
                title={STATUS_LABELS[k as StatusKey]}
              >
                {STATUS_SHORT_LABELS[k as StatusKey]}
              </Toggle>
            ))}
          </div>
        </div>
      )
    case 'methods':
      return (
        <div className="space-y-1.5">
          <div className="text-xs font-medium text-muted-foreground">Method</div>
          <div className="flex flex-wrap gap-1.5">
            {METHOD_LABELS.map((m) => (
              <Toggle
                key={m}
                variant="outline"
                size="sm"
                pressed={filters.methods.includes(m)}
                onPressedChange={(on) =>
                  set({
                    methods: on ? [...filters.methods, m] : filters.methods.filter((x) => x !== m),
                  })
                }
              >
                {m}
              </Toggle>
            ))}
          </div>
        </div>
      )
    default:
      return null
  }
}

/** Grade range buttons, with the selected range spelled out in the label. */
function GradeBody({
  filters,
  set,
  gradeSpan,
}: {
  filters: FilterState
  set: (patch: Partial<FilterState>) => void
  gradeSpan: [number, number]
}) {
  const range = filters.gradeRange
  return (
    <div className="space-y-1.5">
      <div className="text-xs font-medium text-muted-foreground">
        {!range
          ? 'Grade · Any'
          : range[0] === range[1]
            ? `Grade · ${FONT_GRADES[range[0]]}`
            : `Grade · ${FONT_GRADES[range[0]]} – ${FONT_GRADES[range[1]]}`}
      </div>
      {/* -mx-2.5: the row scrolls out to the popover's edges. */}
      <GradeRangeButtons
        span={gradeSpan}
        value={range}
        onChange={(gradeRange) => set({ gradeRange })}
        className="-mx-2.5 px-2.5"
      />
    </div>
  )
}

/** Primary + secondary sort selects (the secondary must sit on a different dimension). */
function SortBody({
  filters,
  set,
}: {
  filters: FilterState
  set: (patch: Partial<FilterState>) => void
}) {
  const secondaryOptions = SORT_KEYS.filter(
    (k) => sortDimension(k) !== sortDimension(filters.sortPrimary),
  )
  // base-ui's Select resolves the trigger label from `items`; without it the trigger shows
  // the raw value. Mirror FilterControls' item maps.
  const secondaryItems: Record<string, string> = {
    none: 'No tiebreak',
    ...Object.fromEntries(secondaryOptions.map((k) => [k, SORT_LABELS[k]])),
  }
  const changePrimary = (primary: SortKey) => {
    const keep =
      filters.sortSecondary && sortDimension(filters.sortSecondary) !== sortDimension(primary)
    set({ sortPrimary: primary, sortSecondary: keep ? filters.sortSecondary : null })
  }
  return (
    <div className="space-y-3">
      <div className="space-y-1.5">
        <div className="text-xs font-medium text-muted-foreground">Sort by</div>
        <Select
          items={SORT_LABELS}
          value={filters.sortPrimary}
          onValueChange={(v) => changePrimary(v as SortKey)}
        >
          <SelectTrigger className="w-full">
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            {SORT_KEYS.map((k) => (
              <SelectItem key={k} value={k}>
                {SORT_LABELS[k]}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      </div>
      <div className="space-y-1.5">
        <div className="text-xs font-medium text-muted-foreground">Then by</div>
        <Select
          items={secondaryItems}
          value={filters.sortSecondary ?? 'none'}
          onValueChange={(v) => set({ sortSecondary: v === 'none' ? null : (v as SortKey) })}
        >
          <SelectTrigger className="w-full">
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            <SelectItem value="none">No tiebreak</SelectItem>
            {secondaryOptions.map((k) => (
              <SelectItem key={k} value={k}>
                {SORT_LABELS[k]}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      </div>
    </div>
  )
}
