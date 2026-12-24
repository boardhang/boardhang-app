import type { ReactNode, Ref } from 'react'
import { ChevronRight } from 'lucide-react'
import { cn } from '@/lib/utils'

/** The bordered box a group of rows sits in. */
export function ImportRows({ children }: { children: ReactNode }) {
  return (
    <div className="divide-y divide-border overflow-hidden rounded-lg border border-border">
      {children}
    </div>
  )
}

/** One row: a button when it leads somewhere, plain text when it only tells something. */
export function ImportRow({
  title,
  sub,
  onClick,
  disabled,
  destructive,
  ref,
}: {
  title: string
  sub?: string
  onClick?: () => void
  disabled?: boolean
  destructive?: boolean
  ref?: Ref<HTMLButtonElement>
}) {
  const text = (
    <span className="min-w-0 flex-1">
      <span className={cn('block text-sm font-medium', destructive && 'text-destructive')}>{title}</span>
      {sub && <span className="block text-xs text-muted-foreground">{sub}</span>}
    </span>
  )
  if (!onClick) return <div className="px-3 py-3">{text}</div>
  return (
    <button
      ref={ref}
      type="button"
      disabled={disabled}
      onClick={onClick}
      className="flex w-full items-center gap-3 px-3 py-3 text-left hover:bg-muted disabled:opacity-50 disabled:hover:bg-transparent"
    >
      {text}
      <ChevronRight className="size-4 shrink-0 text-muted-foreground" />
    </button>
  )
}
