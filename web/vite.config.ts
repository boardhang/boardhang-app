import path from 'node:path'
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import tailwindcss from '@tailwindcss/vite'
import { VitePWA } from 'vite-plugin-pwa'

// https://vite.dev/config/
export default defineConfig({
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
    VitePWA({
      registerType: 'autoUpdate',
      workbox: {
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
        //
        // The map library (MapLibre GL, src/gyms/mapLibre.ts) is the same: its chunk,
        // stylesheet and worker are named `maplibre-gl-*` by the build and stay out of
        // the precache. Unlike the decoder it gets no runtime cache rule either, so
        // offline the gym map shows its "needs a connection" message. Map tiles are
        // never cached here: the tile host's terms forbid it.
        globIgnores: ['**/*.wasm', '**/maplibre-gl*'],
        runtimeCaching: [
          {
            // The gym list (public/gyms.json): serve the copy at once, refresh it in the
            // background. The gym map works offline after one visit, and a newly
            // confirmed gym shows up on the second open without an app update.
            urlPattern: ({ url, sameOrigin }) => sameOrigin && url.pathname === '/gyms.json',
            handler: 'StaleWhileRevalidate',
            options: { cacheName: 'gym-list' },
          },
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
