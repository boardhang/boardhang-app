// Tells someone once, at the top of the logbook and on Home, how an import ended that they did not see
// end. The X marks it seen. The button only leads to the import screen: that screen explains
// the ending and marks it seen itself, and it needs it still unseen to do so.

import { useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { X } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { Card, CardContent } from '@/components/ui/card'
import { noticeFor } from './copy'
import { markLoginImportSeen } from './loginImportStore'
import { useLoginImport } from './useLoginImport'
import { cn } from '@/lib/utils'

export function ImportNoticeCard({ className = 'mb-4 shrink-0' }: { className?: string }) {
  const navigate = useNavigate()
  const { overview } = useLoginImport()
  // Gone at the tap. If the mark does not get through, the card is back on the next visit.
  const [dismissed, setDismissed] = useState<string | null>(null)
  const job = overview?.unseen
  const notice = job && job.id !== dismissed ? noticeFor(job) : null

  return (
    // Always here, so that a card that appears while the screen is open is read out. Out of
    // the flow while empty, so that it adds no gap.
    <div role="status" className={notice ? undefined : 'sr-only'}>
      {job && notice && (
        <Card className={cn('border-primary/30', className)}>
          <CardContent className="flex flex-col gap-2 text-sm">
            <div className="flex items-start gap-3">
              <p className="min-w-0 flex-1 font-medium">{notice.title}</p>
              <Button
                variant="ghost"
                size="icon-sm"
                aria-label="Dismiss import notice"
                className="-mt-1 -mr-1 shrink-0"
                onClick={() => {
                  setDismissed(job.id)
                  void markLoginImportSeen(job.id)
                }}
              >
                <X />
              </Button>
            </div>
            <div className="flex items-center gap-3">
              <p className="min-w-0 flex-1 text-xs text-muted-foreground">{notice.body}</p>
              <Button
                size="sm"
                variant="outline"
                className="shrink-0"
                onClick={() => void navigate({ to: '/logbook/import' })}
              >
                {notice.action}
              </Button>
            </div>
          </CardContent>
        </Card>
      )}
    </div>
  )
}
