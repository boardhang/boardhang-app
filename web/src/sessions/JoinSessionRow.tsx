// The "Join a session" row: opens the join dialog (scan a friend's QR code, or paste their
// link). Shown on Home and on the first-run page. `ScanToJoinButton` owns the dialog, so
// this is only the row's look.

import { ChevronRight, ScanQrCode } from 'lucide-react'
import { ScanToJoinButton } from './ScanToJoin'

export function JoinSessionRow() {
  return (
    <ScanToJoinButton
      variant="outline"
      className="h-auto min-h-14 w-full justify-start gap-3 rounded-xl px-3 py-2.5 text-left font-normal"
    >
      <span className="flex size-9 shrink-0 items-center justify-center rounded-lg bg-muted">
        <ScanQrCode className="size-5" />
      </span>
      <span className="min-w-0 flex-1">
        <span className="block text-sm font-medium">Join a session</span>
        <span className="block truncate text-xs text-muted-foreground">Scan a friend's QR code or paste their link</span>
      </span>
      <ChevronRight className="size-4 text-muted-foreground" />
    </ScanToJoinButton>
  )
}
