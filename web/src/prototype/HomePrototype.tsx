// PROTOTYPE — throwaway. Lives only on the `prototype/home-tab` branch; never merge.
//
// Question: what should the new Home tab show?
// Three variants on /prototype/home, switchable via `?variant=A|B|C`, each drawn in two
// states via `?state=new|board`:
//   new   — a signed-out visitor with no board added (today's "Add your first board" page)
//   board — a signed-in climber with a board
// All people, problems and numbers are example data. Nothing here reads or writes the
// backend; buttons that would start something only navigate or do nothing.

import { useEffect } from 'react'
import { useNavigate, useSearch } from '@tanstack/react-router'
import {
  Bluetooth,
  Bookmark,
  Check,
  ChevronLeft,
  ChevronRight,
  Dices,
  Play,
  ScanQrCode,
  Sparkles,
  Star,
  Target,
  Trophy,
  UserRound,
} from 'lucide-react'
import { BOARDS, boardByLayoutId } from '../board/boards'
import { BoardPicture } from '../boards/BoardPicture'
import { Button } from '@/components/ui/button'
import { cn } from '@/lib/utils'

export type HomeVariant = 'A' | 'B' | 'C'
export type HomeState = 'new' | 'board'
export interface HomePrototypeSearch {
  variant: HomeVariant
  state: HomeState
}

export function validateHomePrototypeSearch(s: Record<string, unknown>): HomePrototypeSearch {
  return {
    variant: s.variant === 'B' || s.variant === 'C' ? s.variant : 'A',
    state: s.state === 'board' ? 'board' : 'new',
  }
}

const VARIANTS: { key: HomeVariant; name: string }[] = [
  { key: 'A', name: 'Tonight' },
  { key: 'B', name: 'Your wall' },
  { key: 'C', name: 'Shortcuts' },
]

const board = boardByLayoutId(3) ?? BOARDS[0] // MoonBoard 2024 as the example board

const sectionTitle = 'text-xs font-semibold uppercase tracking-wide text-muted-foreground'
const card = 'rounded-xl border bg-card'

export function HomePrototype() {
  const { variant, state } = useSearch({ strict: false }) as HomePrototypeSearch
  return (
    <div className="flex flex-1 flex-col pb-16">
      {variant === 'A' && (state === 'new' ? <TonightNew /> : <TonightBoard />)}
      {variant === 'B' && (state === 'new' ? <WallNew /> : <WallBoard />)}
      {variant === 'C' && (state === 'new' ? <ShortcutsNew /> : <ShortcutsBoard />)}
      <Switcher variant={variant} state={state} />
    </div>
  )
}

// ── Shared small pieces ──────────────────────────────────────────────────────

function ProblemRow({ name, grade, note }: { name: string; grade: string; note?: string }) {
  return (
    <div className="flex items-center justify-between gap-3 border-b py-2.5 last:border-b-0">
      <div className="min-w-0">
        <div className="truncate text-sm font-medium">{name}</div>
        {note && <div className="text-xs text-muted-foreground">{note}</div>}
      </div>
      <span className="shrink-0 text-sm text-muted-foreground tabular-nums">{grade}</span>
    </div>
  )
}

function JoinRow() {
  return (
    <button type="button" className={cn(card, 'flex items-center gap-3 px-4 py-3 text-left')}>
      <ScanQrCode className="size-5 shrink-0 text-muted-foreground" />
      <div className="min-w-0 flex-1">
        <div className="text-sm font-medium">Join a session</div>
        <div className="text-xs text-muted-foreground">Scan a friend's QR code or paste their link</div>
      </div>
      <ChevronRight className="size-4 text-muted-foreground" />
    </button>
  )
}

function useAddBoard() {
  const navigate = useNavigate()
  return () => void navigate({ to: '/boards/add' })
}

// ── A — Tonight: Home is about the session ───────────────────────────────────

function TonightNew() {
  const addBoard = useAddBoard()
  return (
    <div className="flex flex-1 flex-col gap-4">
      <div className="px-1 pt-4">
        <h1 className="text-2xl leading-tight font-semibold">The MoonBoard app we wished we had</h1>
        <p className="mt-2 text-sm text-muted-foreground">
          Find problems, light them up on your board, and keep a logbook. Free, and it works without
          an account.
        </p>
      </div>
      <Button size="lg" className="h-12 text-base" onClick={addBoard}>
        Add your board
      </Button>
      <JoinRow />
      <div className={cn(card, 'flex items-center gap-3 px-4 py-3')}>
        <UserRound className="size-5 shrink-0 text-muted-foreground" />
        <div className="min-w-0 flex-1">
          <div className="text-sm font-medium">Already have an account?</div>
          <div className="text-xs text-muted-foreground">Sign in to get your boards and logbook back</div>
        </div>
        <Button variant="outline" size="sm">
          Sign in
        </Button>
      </div>
    </div>
  )
}

function TonightBoard() {
  return (
    <div className="flex flex-1 flex-col gap-4">
      <div className="grid grid-cols-2 gap-2">
        <Button size="lg" className="h-14 text-base">
          <Play /> Start session
        </Button>
        <Button size="lg" variant="outline" className="h-14 text-base">
          <ScanQrCode /> Join
        </Button>
      </div>

      <section className="space-y-2">
        <h2 className={sectionTitle}>Last session · Tue 10 Nov</h2>
        <div className={cn(card, 'grid grid-cols-3 gap-2 px-3 py-4 text-center')}>
          {[
            ['6', 'sends'],
            ['7A', 'hardest'],
            ['2', 'benchmarks'],
          ].map(([n, label]) => (
            <div key={label}>
              <div className="text-xl font-semibold tabular-nums">{n}</div>
              <div className="text-xs text-muted-foreground">{label}</div>
            </div>
          ))}
        </div>
      </section>

      <section className="space-y-1">
        <h2 className={sectionTitle}>Still to send</h2>
        <div>
          <ProblemRow name="Left Hand Path" grade="7A" note="4 tries last session" />
          <ProblemRow name="North Rail" grade="7A+" note="2 tries last session" />
          <ProblemRow name="Tuesday Project" grade="7B" note="On your Projects list" />
        </div>
      </section>

      <button type="button" className={cn(card, 'flex items-center gap-3 px-4 py-3 text-left')}>
        <Sparkles className="size-5 shrink-0 text-primary" />
        <div className="min-w-0 flex-1 text-sm font-medium">3 new benchmarks on {board.name}</div>
        <ChevronRight className="size-4 text-muted-foreground" />
      </button>
    </div>
  )
}

// ── B — Your wall: Home is the board itself ──────────────────────────────────

function WallNew() {
  const navigate = useNavigate()
  return (
    <div className="flex flex-1 flex-col gap-4">
      <div className="px-1 pt-2">
        <h1 className="text-xl font-semibold">Which board do you climb on?</h1>
        <p className="mt-1 text-sm text-muted-foreground">Pick it to see its problems. You can add more later.</p>
      </div>
      <div className="grid grid-cols-3 gap-2">
        {BOARDS.map((b) => (
          <button
            key={b.layoutId}
            type="button"
            className="flex flex-col rounded-xl border p-1.5 text-left hover:bg-muted"
            onClick={() =>
              void navigate({ to: '/boards/add/$layoutId', params: { layoutId: String(b.layoutId) } })
            }
          >
            <div className="flex w-full flex-1 items-center">
              <BoardPicture board={b} className="w-full" />
            </div>
            <div className="mt-1.5 text-xs font-medium">{b.name.replace('MoonBoard', 'MB')}</div>
          </button>
        ))}
      </div>
      <JoinRow />
    </div>
  )
}

function WallBoard() {
  return (
    <div className="flex flex-1 flex-col gap-4">
      <div className={cn(card, 'flex gap-3 p-3')}>
        <BoardPicture board={board} className="w-28 shrink-0" />
        <div className="flex min-w-0 flex-1 flex-col">
          <div className="text-base font-semibold">{board.name}</div>
          <div className="text-sm text-muted-foreground">40° · all hold sets</div>
          <div className="mt-3 text-sm">
            <span className="font-semibold tabular-nums">117</span>
            <span className="text-muted-foreground"> of 308 benchmarks</span>
          </div>
          <div className="mt-1.5 h-1.5 overflow-hidden rounded-full bg-muted">
            <div className="h-full w-[38%] rounded-full bg-primary" />
          </div>
          <div className="mt-1 text-xs font-medium text-primary">3 new benchmarks</div>
          <Button className="mt-auto self-start">Find problems</Button>
        </div>
      </div>

      <section className="space-y-1">
        <h2 className={sectionTitle}>Pick up where you left off</h2>
        <div>
          <ProblemRow name="Slow Burner" grade="6C+" note="Viewed yesterday" />
          <ProblemRow name="Left Hand Path" grade="7A" note="4 tries, not sent" />
          <ProblemRow name="Paper Wings" grade="6B+" note="Sent on Tue 10 Nov" />
          <ProblemRow name="North Rail" grade="7A+" note="2 tries, not sent" />
        </div>
      </section>

      <div className="grid grid-cols-2 gap-2">
        <Button variant="outline" size="lg">
          <Play /> Start session
        </Button>
        <Button variant="outline" size="lg">
          <ScanQrCode /> Join
        </Button>
      </div>
    </div>
  )
}

// ── C — Shortcuts: Home is a launcher ────────────────────────────────────────

function ShortcutsNew() {
  const addBoard = useAddBoard()
  const steps = [
    {
      icon: <Target className="size-5" />,
      title: 'Add your board',
      text: 'Pick the board, its angle and its hold sets.',
      action: (
        <Button size="sm" onClick={addBoard}>
          Add
        </Button>
      ),
    },
    {
      icon: <Bluetooth className="size-5" />,
      title: 'Light up the holds',
      text: 'Connect to the LEDs over Bluetooth. On iPhone this needs the Bluefy browser.',
      action: null,
    },
    {
      icon: <UserRound className="size-5" />,
      title: 'Sign in to keep your sends',
      text: 'Optional. Your logbook and lists follow you to any device.',
      action: (
        <Button size="sm" variant="outline">
          Sign in
        </Button>
      ),
    },
  ]
  return (
    <div className="flex flex-1 flex-col gap-4">
      <div className="px-1 pt-2">
        <h1 className="text-xl font-semibold">Get set up</h1>
        <p className="mt-1 text-sm text-muted-foreground">Three steps. Only the first one is needed.</p>
      </div>
      <ol className={cn(card, 'divide-y')}>
        {steps.map((s, i) => (
          <li key={s.title} className="flex items-center gap-3 px-4 py-3.5">
            <span className="flex size-9 shrink-0 items-center justify-center rounded-full bg-muted text-muted-foreground">
              {s.icon}
            </span>
            <div className="min-w-0 flex-1">
              <div className="text-sm font-medium">
                {i + 1}. {s.title}
              </div>
              <div className="text-xs text-muted-foreground">{s.text}</div>
            </div>
            {s.action}
          </li>
        ))}
      </ol>
      <JoinRow />
    </div>
  )
}

function ShortcutsBoard() {
  const tiles = [
    { n: '3', label: 'New benchmarks', icon: <Sparkles className="size-4" />, hot: true },
    { n: '191', label: 'Benchmarks to send', icon: <Trophy className="size-4" /> },
    { n: '48', label: 'Unsent, 6C to 7A', icon: <Target className="size-4" /> },
    { n: '8', label: 'Projects list', icon: <Bookmark className="size-4" /> },
    { n: '12', label: 'Favorites', icon: <Star className="size-4" /> },
    { n: '?', label: 'Surprise me', icon: <Dices className="size-4" /> },
  ]
  return (
    <div className="flex flex-1 flex-col gap-4">
      <div className="grid grid-cols-2 gap-2">
        {tiles.map((t) => (
          <button key={t.label} type="button" className={cn(card, 'flex flex-col gap-4 p-3.5 text-left')}>
            <span className={cn('text-2xl font-semibold tabular-nums', t.hot && 'text-primary')}>{t.n}</span>
            <span className="flex items-center gap-1.5 text-sm text-muted-foreground">
              {t.icon}
              {t.label}
            </span>
          </button>
        ))}
      </div>
      <div className={cn(card, 'flex items-center gap-3 px-4 py-3')}>
        <Check className="size-5 shrink-0 text-muted-foreground" />
        <div className="min-w-0 flex-1 text-sm">
          <span className="font-medium">Last session:</span>{' '}
          <span className="text-muted-foreground">6 sends, hardest 7A · Tue 10 Nov</span>
        </div>
      </div>
      <div className="mt-auto grid grid-cols-2 gap-2">
        <Button size="lg">
          <Play /> Start session
        </Button>
        <Button size="lg" variant="outline">
          <ScanQrCode /> Join
        </Button>
      </div>
    </div>
  )
}

// ── The floating switcher (not part of the design) ───────────────────────────

function Switcher({ variant, state }: HomePrototypeSearch) {
  const navigate = useNavigate()
  const idx = VARIANTS.findIndex((v) => v.key === variant)
  const go = (next: Partial<HomePrototypeSearch>) =>
    void navigate({ to: '/prototype/home', search: { variant, state, ...next }, replace: true })
  const step = (d: number) => go({ variant: VARIANTS[(idx + d + VARIANTS.length) % VARIANTS.length].key })

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const t = e.target as HTMLElement | null
      if (t && (t.tagName === 'INPUT' || t.tagName === 'TEXTAREA' || t.isContentEditable)) return
      if (e.key === 'ArrowLeft') step(-1)
      if (e.key === 'ArrowRight') step(1)
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  })

  return (
    <div className="fixed bottom-20 left-1/2 z-50 flex -translate-x-1/2 items-center gap-1 rounded-full bg-yellow-300 px-1.5 py-1 text-xs font-semibold whitespace-nowrap text-black shadow-lg">
      <button type="button" aria-label="Previous variant" className="p-1.5" onClick={() => step(-1)}>
        <ChevronLeft className="size-4" />
      </button>
      <span>
        {variant} — {VARIANTS[idx].name}
      </span>
      <button type="button" aria-label="Next variant" className="p-1.5" onClick={() => step(1)}>
        <ChevronRight className="size-4" />
      </button>
      <button
        type="button"
        className="rounded-full bg-black px-2.5 py-1.5 text-yellow-300"
        onClick={() => go({ state: state === 'new' ? 'board' : 'new' })}
      >
        {state === 'new' ? 'New visitor' : 'Has a board'}
      </button>
    </div>
  )
}
