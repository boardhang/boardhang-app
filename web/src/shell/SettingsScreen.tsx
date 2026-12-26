// Settings — global, non-board-scoped app configuration. Reached from the bottom
// nav's Settings tab (`/settings`). Holds Appearance (theme) and per-surface climb
// preview toggles; laid out as labeled Card rows so more settings can slot in later.

import {
  BookOpen,
  ChevronRight,
  Download,
  ExternalLink,
  Info,
  Monitor,
  Moon,
  Sun,
} from 'lucide-react'
import { Link } from '@tanstack/react-router'
import { Card, CardContent } from '@/components/ui/card'
import { Switch } from '@/components/ui/switch'
import { ToggleGroup, ToggleGroupItem } from '@/components/ui/toggle-group'
import { CatalogCacheSection } from '../catalog/CatalogCacheSection'
import { CatalogExportSection } from '../catalog/CatalogExportSection'
import {
  setShowPreviews,
  useShowPreviews,
  type PreviewSurface,
} from '../catalog/previewsStore'
import { SettingsRemoveRow } from '../logbook/loginImport/SettingsRemoveRow'
import { LogbookExportSection } from '../logbook/LogbookExportSection'
import { useAuth } from '../auth/AuthProvider'
import { BleLabSection } from './BleLabSection'
import { setTheme, useTheme, type Theme } from './themeStore'
import { versionLabel } from './version'

const THEME_OPTIONS: { value: Theme; label: string; icon: typeof Sun }[] = [
  { value: 'light', label: 'Light', icon: Sun },
  { value: 'dark', label: 'Dark', icon: Moon },
  { value: 'system', label: 'System', icon: Monitor },
]

// The project site is a separate origin (the app is on www, the content site on the
// apex — see docs/content-site.md). These open in a new tab: in an installed
// standalone PWA, navigating the window to another origin strands the user with no
// back affordance.
const SITE_LINKS: { href: string; label: string; detail: string; icon: typeof Info }[] = [
  {
    href: 'https://boardhang.app/guides',
    label: 'Guides',
    detail: 'Where to browse MoonBoard problems, and how the board works.',
    icon: BookOpen,
  },
  {
    href: 'https://boardhang.app/about',
    label: 'About Boardhang',
    detail: 'Who makes it, where the catalog comes from, and how to reach us.',
    icon: Info,
  },
]

const PREVIEW_OPTIONS: { surface: PreviewSurface; label: string; detail: string }[] = [
  { surface: 'catalog', label: 'Catalog', detail: 'Rows in the problem catalog and recents.' },
  { surface: 'logbook', label: 'Logbook', detail: 'Rows in your logbook sessions.' },
  { surface: 'lists', label: 'Lists', detail: 'Rows inside a list.' },
  {
    surface: 'lastOpened',
    label: 'Last opened bar',
    detail: 'The latest-problem bar above the bottom navigation.',
  },
]

function PreviewToggleRow({ surface, label, detail }: (typeof PREVIEW_OPTIONS)[number]) {
  const on = useShowPreviews(surface)
  return (
    <div className="flex items-center gap-3">
      <div className="min-w-0 flex-1">
        <div className="text-sm font-medium">{label}</div>
        <div className="mt-0.5 text-xs text-muted-foreground">{detail}</div>
      </div>
      <Switch
        aria-label={`Show climb previews in ${label.toLowerCase()}`}
        checked={on}
        onCheckedChange={(checked) => setShowPreviews(surface, checked)}
      />
    </div>
  )
}

export function SettingsScreen() {
  const theme = useTheme()
  // Owner-only debug surface; everyone else never sees the card or reads its storage.
  const { isAdmin } = useAuth()

  return (
    <div className="space-y-4">
      <h1 className="text-2xl font-semibold tracking-tight">Settings</h1>

      <Card>
        <CardContent className="space-y-3">
          <div>
            <h2 className="text-sm font-medium">Appearance</h2>
            <p className="text-sm text-muted-foreground">
              Choose a light or dark theme, or follow your device setting.
            </p>
          </div>
          <ToggleGroup
            aria-label="Appearance"
            variant="outline"
            spacing={0}
            value={[theme]}
            // Single-select base-ui group returns a one-item array; ignore an empty
            // array so the active theme can't be toggled off (one is always chosen).
            onValueChange={(value) => {
              const next = value[0] as Theme | undefined
              if (next) setTheme(next)
            }}
            className="w-full"
          >
            {THEME_OPTIONS.map(({ value, label, icon: Icon }) => (
              <ToggleGroupItem key={value} value={value} className="flex-1 gap-1.5">
                <Icon className="size-4" />
                {label}
              </ToggleGroupItem>
            ))}
          </ToggleGroup>
        </CardContent>
      </Card>

      <Card>
        <CardContent className="space-y-3">
          <div>
            <h2 className="text-sm font-medium">Climb previews</h2>
            <p className="text-sm text-muted-foreground">
              Show a board thumbnail of each problem, per screen.
            </p>
          </div>
          {PREVIEW_OPTIONS.map((option) => (
            <PreviewToggleRow key={option.surface} {...option} />
          ))}
        </CardContent>
      </Card>

      <CatalogCacheSection />

      <CatalogExportSection />

      <LogbookExportSection />

      <Card className="py-0">
        <CardContent className="divide-y p-0">
          <Link
            to="/logbook/import"
            className="flex items-center gap-3 px-4 py-3 transition-colors hover:bg-accent/50"
          >
            <Download className="size-5 shrink-0 text-muted-foreground" />
            <div className="min-w-0 flex-1">
              <div className="text-sm font-medium">Import from MoonBoard</div>
              <div className="mt-0.5 text-xs text-muted-foreground">
                Bring your logbook over from the official MoonBoard app.
              </div>
            </div>
            <ChevronRight className="size-4 shrink-0 text-muted-foreground" />
          </Link>
          <SettingsRemoveRow />
        </CardContent>
      </Card>

      <Card className="py-0">
        <CardContent className="divide-y p-0">
          {SITE_LINKS.map(({ href, label, detail, icon: Icon }) => (
            <a
              key={href}
              href={href}
              target="_blank"
              rel="noopener"
              className="flex items-center gap-3 px-4 py-3 transition-colors hover:bg-accent/50"
            >
              <Icon className="size-5 shrink-0 text-muted-foreground" />
              <div className="min-w-0 flex-1">
                <div className="text-sm font-medium">{label}</div>
                <div className="mt-0.5 text-xs text-muted-foreground">{detail}</div>
              </div>
              <ExternalLink className="size-4 shrink-0 text-muted-foreground" />
            </a>
          ))}
        </CardContent>
      </Card>

      {isAdmin && <BleLabSection />}

      <p className="text-center text-xs text-muted-foreground">{versionLabel()}</p>
    </div>
  )
}
