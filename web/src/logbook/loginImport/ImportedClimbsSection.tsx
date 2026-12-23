import { useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { REMOVE_BUSY, formatCount, formatDate } from './copy'
import { ImportRow, ImportRows } from './ImportRow'
import { hasImportedClimbs, type ImportJob, type ImportOverview } from './loginImportStore'
import { RemoveImportedDialog } from './RemoveImportedDialog'

function pastLine({ counts, removed_at }: ImportJob): string {
  const line = `${formatCount(counts?.added ?? 0)} added, ${formatCount(counts?.waiting ?? 0)} waiting`
  return removed_at ? `${line} · removed ${formatDate(removed_at)}` : line
}

/** What earlier imports left: climbs in the logbook, climbs that wait, the imports
 *  themselves, and the way to take it all out again. */
export function ImportedClimbsSection({ overview }: { overview: ImportOverview }) {
  const navigate = useNavigate()
  const [removing, setRemoving] = useState(false)
  const { imported_count, waiting_count, past_imports, open_job } = overview
  const removable = hasImportedClimbs(overview)
  if (!removable && past_imports.length === 0) return null

  return (
    <section>
      <h2 className="mt-6 mb-2 px-1 text-xs font-semibold tracking-wide text-muted-foreground uppercase">
        Imported climbs
      </h2>
      <ImportRows>
        {imported_count > 0 && (
          <ImportRow
            title={`${formatCount(imported_count)} in your logbook`}
            onClick={() => void navigate({ to: '/logbook' })}
          />
        )}
        {waiting_count > 0 && (
          <ImportRow
            title={`${formatCount(waiting_count)} waiting`}
            sub="On problems Boardhang doesn’t have yet. They show up on their own when the problem is added"
          />
        )}
        {past_imports.map((job) => (
          <ImportRow
            key={job.id}
            title={formatDate(job.finished_at ?? job.created_at)}
            sub={pastLine(job)}
          />
        ))}
        {removable && (
          <ImportRow
            title="Remove imported climbs"
            sub={open_job ? REMOVE_BUSY : 'Climbs you logged in Boardhang stay'}
            destructive
            disabled={open_job !== null}
            onClick={() => setRemoving(true)}
          />
        )}
      </ImportRows>
      <RemoveImportedDialog open={removing} onOpenChange={setRemoving} overview={overview} />
    </section>
  )
}
