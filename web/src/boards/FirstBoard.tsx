// The first-run page, shown at /boards while no board is added: any session to resume
// from another device, one card with one "Add a board" button, and the "Join a session"
// row for joining a friend's session. Under it the import by login: a row that asks to sign in
// first, and signed in what Home shows of it (`HomeImport`). The header shows no board name here, because there is no
// board yet, so the boards drawer (the other place resume rows live) cannot be opened.

import { useNavigate } from '@tanstack/react-router'
import { SquarePlus } from 'lucide-react'
import { useAuth } from '../auth/AuthProvider'
import { HomeImport } from '../home/HomeImport'
import { useHomeImport } from '../home/useHomeImport'
import { ImportTeaserRow } from '../logbook/loginImport/importTeaser'
import { useSessions } from '../sessions/sessionsStore'
import { JoinSessionRow } from '../sessions/JoinSessionRow'
import { ResumeSessionsSection } from '../sessions/ResumeSessionsSection'
import { Button } from '@/components/ui/button'

export function FirstBoard() {
  const navigate = useNavigate()
  // Joining a session is a no-session action, so the join row hides once one is active.
  // Signed-out users still see it: the join route owns sign-in.
  const { activeSession } = useSessions()
  const { status, isRestoring } = useAuth()
  const homeImport = useHomeImport()

  return (
    <div className="flex flex-1 flex-col gap-3">
      {/* A session started on another device: resuming it adds its board and opens it. */}
      <ResumeSessionsSection />
      <div className="flex flex-col items-center gap-3 rounded-xl border border-dashed px-6 py-10 text-center">
        <SquarePlus className="size-8 text-muted-foreground" />
        <div>
          <h1 className="text-base font-semibold">Add your first board</h1>
          <p className="mt-1 text-sm text-muted-foreground">
            Pick the board you climb on, its angle and its hold sets.
          </p>
        </div>
        <Button size="lg" onClick={() => void navigate({ to: '/boards/add' })}>
          Add a board
        </Button>
      </div>
      {!activeSession && <JoinSessionRow />}
      {status === 'signedOut' && !isRestoring && <ImportTeaserRow />}
      <HomeImport view={homeImport} />
    </div>
  )
}
