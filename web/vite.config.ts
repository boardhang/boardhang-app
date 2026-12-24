import { readFileSync } from 'node:fs'
import path from 'node:path'
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import tailwindcss from '@tailwindcss/vite'
import { VitePWA } from 'vite-plugin-pwa'

// The release number (docs/releases.md) and the commit, for the line at the foot of Settings.
const { version } = JSON.parse(
  readFileSync(path.resolve(__dirname, 'package.json'), 'utf8'),
) as { version: string }
const commit = (process.env.VERCEL_GIT_COMMIT_SHA ?? '').slice(0, 7)

// https://vite.dev/config/
export default defineConfig({
  define: {
    __APP_VERSION__: JSON.stringify(version),
    __APP_COMMIT__: JSON.stringify(commit),
    __APP_TEST_BUILD__: JSON.stringify(process.env.VERCEL_ENV !== 'production'),
  },
  resolve: {
    alias: {
      '@': path.resolve(__dirname, './src'),
    },
    // Keep a single React instance so newly-added deps (e.g. @dnd-kit/*) can't be pre-bundled
    // against a second copy — a duplicate React makes hooks throw "Invalid hook call".
    dedupe: ['react', 'react-dom'],
  },
  plugins: [
    react(),
    tailwindcss(),
    {
      // Which build the server has, for browsers without a service worker (appUpdate.ts).
      name: 'version-json',
      generateBundle() {
        this.emitFile({
          type: 'asset',
          fileName: 'version.json',
          source: JSON.stringify({ version, commit }),
        })
      },
    },
    VitePWA({
      // A new version downloads in the background and then waits until the person accepts it
      // in the UpdateBanner, refreshes, or closes the app. src/shell/appUpdate.ts registers the worker.
      registerType: 'prompt',
      injectRegister: false,
      workbox: {
        // The first visit is controlled straight away, so it works offline without a reload.
        clientsClaim: true,
        // History routing: serve the app shell for any client-side route so a
        // deep link (e.g. /board/7/catalog?...) or the OAuth return survives a
        // hard load. The hash fragment (#access_token=…) is client-side only, so
        // detectSessionInUrl still sees it. Hashed build assets are excluded so
        // they resolve to the real file, not index.html.
        navigateFallback: '/index.html',
        // robots.txt / sitemap.xml must resolve to the real static files (crawlers
        // expect text/XML, not the app shell), same as the hashed build assets. /api/
        // is the link-preview functions (og-page, og-image): an installed PWA must never
        // answer one of those navigations with the shell.
        navigateFallbackDenylist: [/^\/assets\//, /^\/robots\.txt$/, /^\/sitemap\.xml$/, /^\/api\//],
        // The ~433 kB QR-decoder WASM is fetched on demand when the scanner opens,
        // never precached — it would bloat every install for a feature most users
        // rarely touch. A CacheFirst runtime route keeps repeat scans decodable
        // (and offline-warm) without paying the download on every open.
        globIgnores: ['**/*.wasm'],
        runtimeCaching: [
          {
            urlPattern: ({ url }) => url.pathname.endsWith('.wasm'),
            handler: 'CacheFirst',
            options: {
              cacheName: 'qr-decoder-wasm',
              expiration: { maxEntries: 4 },
            },
          },
        ],
      },
      manifest: {
        name: 'Boardhang',
        short_name: 'Boardhang',
        description:
          'The MoonBoard app we wished we had. Fast filters that stick, shareable problems, and sessions with friends.',
        theme_color: '#0E1116',
        background_color: '#0E1116',
        display: 'standalone',
        icons: [
          { src: 'favicon.svg', sizes: 'any', type: 'image/svg+xml', purpose: 'any' },
          { src: 'pwa-192.png', sizes: '192x192', type: 'image/png', purpose: 'maskable' },
          { src: 'pwa-512.png', sizes: '512x512', type: 'image/png', purpose: 'maskable' },
        ],
      },
    }),
  ],
})
