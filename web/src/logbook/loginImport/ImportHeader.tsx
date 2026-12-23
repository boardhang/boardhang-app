import { useNavigate } from '@tanstack/react-router'
import { ChevronLeft } from 'lucide-react'
import { Button } from '@/components/ui/button'

/** The top of the import screen, the same for everyone. */
export function ImportHeader() {
  const navigate = useNavigate()
  return (
    <div className="mb-3 px-1 pt-1">
      <Button
        variant="ghost"
        size="sm"
        className="-ml-2 mb-1 h-7 px-2 text-muted-foreground"
        onClick={() => void navigate({ to: '/logbook' })}
      >
        <ChevronLeft className="size-4" />
        Logbook
      </Button>
      <h1 className="text-lg font-bold tracking-tight">Import from MoonBoard</h1>
    </div>
  )
}
