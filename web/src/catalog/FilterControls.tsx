// The filter/sort controls shown inside the filter bottom sheet (search lives in
// the catalog top bar). Controlled: the parent owns FilterState and passes the
// slab's grade span + available methods. Built on shadcn Select/Toggle.
//
// The "Holds" row opens HoldFilterPicker — a full-board picker that writes the
// tapped positions into state.holdsFilter (applyFilters matches problems that
// use all selected holds). The "Setter" row opens SetterFilterSheet the same way.

import { useId, useState } from 'react'
import { ChevronRight, Pin } from 'lucide-react'
import type { CatalogBoardDef } from '../board/boards'
import type { SavedList } from '../lists/listsTypes'
import { gradeBadgeCls } from '../board/gradeBadge'
import { GradeRangeBadges } from '../board/GradeRangeBadges'
import { GradeRangeButtons } from '../board/GradeRangeButtons'
import { HoldFilterPicker } from './HoldFilterPicker'
import { MemberStatusRow } from './MemberStatusRow'
import { SetterFilterSheet } from './SetterFilterSheet'
import { SessionStatusRows } from './SessionStatusRows'
import { useSessionFilterRows } from './useSessionFilterRows'
import { SortSection } from './SortSection'
import {
  BENCHMARK_LABEL,
  FAVORITES_LABEL,
  METHOD_LABELS,
  SETTER_LABEL,
  SORT_KEYS,
  SORT_LABELS,
  sortDimension,
  type FilterState,
  type SetterOption,
  type SortKey,
  type StatusKey,
} from './filters'
import { Button } from '@/components/ui/button'
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select'
import { Toggle } from '@/components/ui/toggle'
import { cn } from '@/lib/utils'
import type { PinnableFacetId } from './pinnableFacets'
import { togglePinned, usePinnedFacets } from './pinnedFiltersStore'


const RATING_LABELS: Record<string, string> = {
  '0': 'Any rating',
  '1': '1★ and up',
  '2': '2★ and up',
  '3': '3★ and up',
  '4': '4★ and up',
  '5': '5★ and up',
}

/** One member's row in the per-member "Ascent status" section (U5). */
interface FilterControlsProps {
  state: FilterState
  /** Receives only the changed fields; the caller merges them into the current filters. */
  onChange: (patch: Partial<FilterState>) => void
  /** The active board — supplies geometry + hold-set membership for the picker, and scopes
   *  the per-member session rows (read directly via useSessionFilterRows). */
  board: CatalogBoardDef
  /** The slab's actual grade span as ordinal [min, max]. */
  gradeSpan: [number, number]
  /** Signed in AND ascents loaded — gates the status filter's count + Reset. */
  statusReady: boolean
  /** Definitively signed out — disables the status chips and shows the hint. */
  signedOut: boolean
  /** This board's live lists — the "Saved lists" pills (section hidden when empty). */
  boardLists: SavedList[]
  /** The slab's setters with faceted counts — a thunk the Setter sheet calls only while open. */
  getSetterOptions: () => SetterOption[]
}

/** The Setter opener's collapsed value: the one name when one is picked, else a count. */
function setterOpenerLabel(selected: string[]): string {
  if (selected.length === 0) return 'Any'
  return selected.length === 1 ? selected[0] : `${selected.length} selected`
}

function Field({
  label,
  className,
  children,
  pin,
}: {
  label: string
  className?: string
  children: React.ReactNode
  /** Optional pin toggle rendered at the right of the label row (the facet's pin control). */
  pin?: React.ReactNode
}) {
  return (
    <div className={cn('space-y-1.5', className)}>
      <div className="flex min-h-6 items-center justify-between gap-2">
        <div className="text-xs font-medium text-muted-foreground">{label}</div>
        {pin}
      </div>
      {children}
    </div>
  )
}

/** Pin/unpin a facet to the header filter bar. Filled when pinned, muted outline when not;
 *  pinning updates the nav live (no save step). */
function PinToggle({
  layoutId,
  facetId,
  pinned,
}: {
  layoutId: number
  facetId: PinnableFacetId
  pinned: boolean
}) {
  return (
    <button
      type="button"
      onClick={() => togglePinned(layoutId, facetId)}
      aria-pressed={pinned}
      aria-label={pinned ? 'Unpin from filter bar' : 'Pin to filter bar'}
      title={pinned ? 'Unpin from filter bar' : 'Pin to filter bar'}
      className={cn(
        'shrink-0 rounded-md p-1 transition-colors',
        pinned ? 'bg-primary/10 text-primary' : 'text-muted-foreground/40 hover:text-foreground',
      )}
    >
      <Pin className={cn('size-3.5', pinned && 'fill-current')} aria-hidden />
    </button>
  )
}

export function FilterControls({
  state,
  onChange,
  board,
  gradeSpan,
  statusReady,
  signedOut,
  boardLists,
  getSetterOptions,
}: FilterControlsProps) {
  // Session rows come from the store hook directly (no prop drilling), matching how
  // SessionBar/SessionPill read session state.
  const session = useSessionFilterRows(board)
  const set = onChange
  // Pinned-set for this board's layout — drives the per-row pin icons; live-updates the nav.
  const pinned = usePinnedFacets(board.layoutId)
  const pin = (facetId: PinnableFacetId) => (
    <PinToggle layoutId={board.layoutId} facetId={facetId} pinned={pinned.includes(facetId)} />
  )
  const [holdPickerOpen, setHoldPickerOpen] = useState(false)
  const [setterSheetOpen, setSetterSheetOpen] = useState(false)
  const statusHintId = useId()
  const toggleStatus = (k: StatusKey, active: boolean) =>
    set({ statusFilters: active ? [...state.statusFilters, k] : state.statusFilters.filter((x) => x !== k) })
  const secondaryOptions = SORT_KEYS.filter(
    (k) => sortDimension(k) !== sortDimension(state.sortPrimary),
  )
  const secondaryItems: Record<string, string> = {
    none: 'No tiebreak',
    ...Object.fromEntries(secondaryOptions.map((k) => [k, SORT_LABELS[k]])),
  }

  function changePrimary(primary: SortKey) {
    const keep = state.sortSecondary && sortDimension(state.sortSecondary) !== sortDimension(primary)
    set({ sortPrimary: primary, sortSecondary: keep ? state.sortSecondary : null })
  }

  return (
    <div className="space-y-5">
      <SortSection
        primary={state.sortPrimary}
        secondary={state.sortSecondary}
        onChangePrimary={changePrimary}
        onChangeSecondary={(k) => set({ sortSecondary: k })}
        secondaryOptions={secondaryOptions}
        secondaryItems={secondaryItems}
        pin={pin('sort')}
      />

      <div className="space-y-2">
        {/* Header carries the live min–max readout (title left, grades + clear + pin right). */}
        <div className="flex min-h-6 items-center gap-2">
          <span className="text-xs font-medium text-muted-foreground">Grade</span>
          <div className="ml-auto flex items-center gap-1.5">
            {state.gradeRange ? (
              <>
                <GradeRangeBadges range={state.gradeRange} />
                <Button
                  variant="ghost"
                  size="xs"
                  className="text-muted-foreground"
                  aria-label="Clear grade range"
                  onClick={() => set({ gradeRange: null })}
                >
                  Clear
                </Button>
              </>
            ) : (
              <span className={gradeBadgeCls}>Any grade</span>
            )}
          </div>
          {pin('grade')}
        </div>
        {/* -mx-4: the row scrolls out to the sheet's edges. */}
        <GradeRangeButtons
          span={gradeSpan}
          value={state.gradeRange}
          onChange={(gradeRange) => set({ gradeRange })}
          className="-mx-4 px-4"
        />
      </div>

      <Field label="Holds" pin={pin('holds')}>
        <button
          type="button"
          onClick={() => setHoldPickerOpen(true)}
          className="flex w-full items-center justify-between rounded-md border border-input bg-transparent px-3 py-2 text-sm transition hover:bg-accent"
        >
          <span className={state.holdsFilter.length === 0 ? 'text-muted-foreground' : ''}>
            {state.holdsFilter.length === 0 ? 'Any' : `${state.holdsFilter.length} selected`}
          </span>
          <ChevronRight className="size-4 shrink-0 text-muted-foreground" />
        </button>
      </Field>

      {/* Benchmarks + Favorites + the min-rating select share one flat row (iOS parity).
          Ascent status now lives in its own section below (per-member in a session). */}
      <Field label="Filter">
        {/* Three facets share this row (iOS parity) — each carries its own pin control. */}
        <div className="flex flex-wrap items-center gap-2">
          <span className="inline-flex items-center gap-0.5">
            <Toggle variant="outline" size="sm" pressed={state.benchmarkOnly} onPressedChange={(v) => set({ benchmarkOnly: v })}>
              {BENCHMARK_LABEL}
            </Toggle>
            {pin('benchmarks')}
          </span>
          <span className="inline-flex items-center gap-0.5">
            <Toggle variant="outline" size="sm" pressed={state.favoritesOnly} onPressedChange={(v) => set({ favoritesOnly: v })}>
              {FAVORITES_LABEL}
            </Toggle>
            {pin('favorites')}
          </span>
          <span className="inline-flex items-center gap-0.5">
            <Select items={RATING_LABELS} value={String(state.minStars)} onValueChange={(v) => set({ minStars: Number(v) })}>
              <SelectTrigger className="w-32">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {Object.entries(RATING_LABELS).map(([v, label]) => (
                  <SelectItem key={v} value={v}>
                    {label}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            {pin('stars')}
          </span>
        </div>
      </Field>

      {/* Ascent status: one self row when solo, one row per member (self first) in a session.
          Soft-caps at ~8 rows; the section scrolls within the sheet on mobile. */}
      {/* No pinning status while signed out — it can't filter, so a pinned nav control would be
          dead weight (and FilterPillBar hides an already-pinned status control when signed out). */}
      <Field label="Ascent status" pin={signedOut ? undefined : pin('status')}>
        {session ? (
          <SessionStatusRows session={session} />
        ) : (
          <>
            <MemberStatusRow
              ariaLabel="Your ascent status"
              selected={state.statusFilters}
              onToggle={toggleStatus}
              rowState={signedOut ? 'signed-out' : statusReady ? 'ready' : 'loading'}
              hintId={statusHintId}
            />
            {signedOut && (
              <div id={statusHintId} className="mt-1.5 text-xs text-muted-foreground">
                Sign in to filter by status
              </div>
            )}
          </>
        )}
      </Field>

      {/* Foot rules — a fixed list (iOS parity), always shown so it's discoverable
          before any method-tagged problem loads. Label kept as "Method" to match iOS. */}
      <Field label="Method" pin={pin('methods')}>
        <div className="flex flex-wrap gap-1.5">
          {METHOD_LABELS.map((m) => (
            <Toggle
              key={m}
              variant="outline"
              size="sm"
              pressed={state.methods.includes(m)}
              onPressedChange={(active) =>
                set({ methods: active ? [...state.methods, m] : state.methods.filter((x) => x !== m) })
              }
            >
              {m}
            </Toggle>
          ))}
        </div>
      </Field>

      {/* Setter — an opener row (like Holds) into the searchable setter sheet: the slab has
          hundreds to thousands of setters, far too many for inline pills. */}
      <Field label={SETTER_LABEL} pin={pin('setters')}>
        <button
          type="button"
          onClick={() => setSetterSheetOpen(true)}
          aria-label="Filter by setter"
          className="flex w-full items-center justify-between rounded-md border border-input bg-transparent px-3 py-2 text-sm transition hover:bg-accent"
        >
          <span className={cn('truncate', state.setterFilter.length === 0 && 'text-muted-foreground')}>
            {setterOpenerLabel(state.setterFilter)}
          </span>
          <ChevronRight className="size-4 shrink-0 text-muted-foreground" />
        </button>
      </Field>

      {/* Saved lists — one multi-select pill per list on this board (OR / union), the same
          `listFilter` the header pill bar drives. Hidden when the board has no lists (R4). */}
      {boardLists.length > 0 && (
        <Field label="Saved lists" pin={pin('lists')}>
          <div className="flex flex-wrap gap-1.5">
            {boardLists.map((list) => (
              <Toggle
                key={list.id}
                variant="outline"
                size="sm"
                pressed={state.listFilter.includes(list.id)}
                onPressedChange={(active) =>
                  set({
                    listFilter: active
                      ? [...state.listFilter, list.id]
                      : state.listFilter.filter((x) => x !== list.id),
                  })
                }
                title={list.name}
                className="max-w-[12rem] truncate"
              >
                {list.name}
              </Toggle>
            ))}
          </div>
        </Field>
      )}

      <HoldFilterPicker
        board={board}
        open={holdPickerOpen}
        onOpenChange={setHoldPickerOpen}
        value={state.holdsFilter}
        onChange={(holdsFilter) => set({ holdsFilter })}
      />
      <SetterFilterSheet
        open={setterSheetOpen}
        onOpenChange={setSetterSheetOpen}
        getOptions={getSetterOptions}
        selected={state.setterFilter}
        onChange={(setterFilter) => set({ setterFilter })}
      />
    </div>
  )
}
