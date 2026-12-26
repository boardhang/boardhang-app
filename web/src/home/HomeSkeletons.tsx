// The skeletons Home shows in place of the Benchmarks and Last session sections while they
// load, shaped like what replaces them so that little moves when it arrives, with a light
// sweeping across (`.skeleton-sweep` in index.css). The rows also stand, still, behind the signed-out "Sign in to start a logbook".

import type { ReactNode } from 'react'
import { Skeleton } from '@/components/ui/skeleton'
import { cn } from '@/lib/utils'
import { NEW_BENCHMARK_ROWS } from './NewBenchmarks'
import { sectionTitle } from './sectionTitle'

/** Rows shaped like Last session's: a name (with a send mark on some) over a tries line, and
 *  a grade chip at the right. Widths vary so the rows don't read as a pattern. */
const ROWS = [
  { name: 'w-32', meta: 'w-20', sent: true },
  { name: 'w-24', meta: 'w-12', sent: false },
  { name: 'w-36', meta: 'w-24', sent: true },
]

/** A bar while loading: darker than the app's other skeletons, whose grey is faint in light mode. */
const SWEEP = 'skeleton-sweep bg-foreground/10'

/** The rows. `still`: for where nothing is loading. Each bar sits in a line box the height of
 *  the real text. */
export function SkeletonRows({
  count = ROWS.length,
  still = false,
  className,
}: {
  /** At most three. */
  count?: number
  still?: boolean
  className?: string
}) {
  const bar = still ? 'animate-none' : SWEEP
  return (
    <ul aria-hidden className={cn('divide-y', className)}>
      {ROWS.slice(0, count).map(({ name, meta, sent }, i) => (
        <li key={i} className="flex items-center gap-3 px-3 py-2.5">
          <span className="min-w-0 flex-1">
            <span className="flex h-5 items-center gap-1.5">
              <Skeleton className={cn('h-3 rounded-full', name, bar)} />
              {sent && <Skeleton className={cn('size-4 rounded-full', bar)} />}
            </span>
            <span className="mt-0.5 flex h-4 items-center">
              <Skeleton className={cn('h-2.5 rounded-full', meta, bar)} />
            </span>
          </span>
          <Skeleton className={cn('h-7 w-10 shrink-0 rounded-md', bar)} />
        </li>
      ))}
    </ul>
  )
}

/** A section that is loading. Screen readers get `label`, not the shapes. */
function LoadingSection({ title, label, children }: { title: string; label: string; children: ReactNode }) {
  return (
    <div role="status" aria-label={label}>
      <div aria-hidden className="space-y-2">
        <h2 className={sectionTitle}>{title}</h2>
        <div className="overflow-hidden rounded-xl border">{children}</div>
      </div>
    </div>
  )
}

/** The progress half's ring and two lines and, with `newCount`, the new ones under it: their
 *  strip, the first rows and "Show all". */
export function BenchmarksSkeleton({ newCount }: { newCount: number }) {
  return (
    <LoadingSection title="Benchmarks" label="Loading benchmarks">
      <div className="flex items-center gap-3 p-3">
        <Skeleton
          className={cn(
            'size-14 shrink-0 rounded-full mask-[radial-gradient(closest-side,transparent_74%,black_76%,black_95%,transparent_97%)]',
            SWEEP,
          )}
        />
        <span>
          <span className="flex h-5 items-center">
            <Skeleton className={cn('h-3 w-28 rounded-full', SWEEP)} />
          </span>
          <span className="flex h-4 items-center">
            <Skeleton className={cn('h-2.5 w-20 rounded-full', SWEEP)} />
          </span>
        </span>
      </div>
      {newCount > 0 && (
        <div className="border-t">
          <NewBenchmarksShapes count={newCount} />
        </div>
      )}
    </LoadingSection>
  )
}

function NewBenchmarksShapes({ count }: { count: number }) {
  return (
    <>
      <div className="flex h-10 items-center justify-between border-b bg-muted px-3">
        <Skeleton className={cn('h-2.5 w-14 rounded-full', SWEEP)} />
        <Skeleton className={cn('h-2.5 w-20 rounded-full', SWEEP)} />
      </div>
      <SkeletonRows count={Math.min(count, NEW_BENCHMARK_ROWS)} />
      {count > NEW_BENCHMARK_ROWS && (
        <div className="flex h-11 items-center justify-center border-t">
          <Skeleton className={cn('h-2.5 w-16 rounded-full', SWEEP)} />
        </div>
      )}
    </>
  )
}

/** The new ones' half of the card alone, for when the rest of it is known already. */
export function NewBenchmarksSkeleton({ count }: { count: number }) {
  return (
    <div role="status" aria-label="Loading new benchmarks">
      <div aria-hidden>
        <NewBenchmarksShapes count={count} />
      </div>
    </div>
  )
}

export function LastSessionSkeleton() {
  return (
    <LoadingSection title="Last session" label="Loading last session">
      <SkeletonRows />
    </LoadingSection>
  )
}
