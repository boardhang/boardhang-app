// The "Resume session" section across all boards, with its "That session has ended."
// notice. Shared by the boards drawer and the first-run page, so a session started on
// another device can be picked up whether or not a board is added here.
//
// Mounting fetches: `useResumableSessions` loads the list when this renders, so a caller
// that mounts it on demand (the drawer's content) gets a fresh list each time.

import { useSessions } from './sessionsStore'
import type { Session } from './sessionsTypes'
import { useResumableSessions } from './useResumableSessions'
import { ResumableSessionRow } from './ResumableSessionRow'

export function ResumeSessionsSection({
  onResumed,
}: {
  /** Called after a tapped session turned out to be live and its board was opened. */
  onResumed?: () => void
}) {
  const { activeSession } = useSessions()
  // Cross-device resume: this user's live sessions across all boards. The hook owns the
  // fetch, the self-heal and the adopt-and-navigate; this renders the section.
  const { resumable, resumingId, endedNotice, onResume } = useResumableSessions()
  // The section is for when no session is active. While a tap is being checked with the
  // server the store already holds that session, so keep the section until the answer:
  // the row shows "Resuming…", and a session that has ended gives way to the notice.
  const showResume = !activeSession || resumingId !== null
  if (!showResume) return null

  if (resumable.length === 0) {
    return endedNotice ? (
      <p
        role="status"
        className="rounded-xl border border-border bg-muted px-3 py-2.5 text-sm text-muted-foreground"
      >
        That session has ended.
      </p>
    ) : null
  }

  const resume = (session: Session) =>
    void onResume(session).then((resumed) => {
      if (resumed) onResumed?.()
    })

  return (
    <section className="space-y-2">
      <h2 className="text-xs font-semibold uppercase tracking-wide text-muted-foreground">
        Resume session
      </h2>
      {resumable.map((s) => (
        <ResumableSessionRow
          key={s.id}
          session={s}
          disabled={resumingId === s.id}
          onResume={resume}
        />
      ))}
    </section>
  )
}
