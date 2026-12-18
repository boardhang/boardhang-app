import { fileURLToPath } from 'node:url'
import { defineConfig } from 'vitest/config'

// Unit tests for the pure functions in lib/, and lib/gym-pages.test.tsx, which renders the
// directory pages over a fixture. That the real pages build is proved by `next build`.
//
// `server-only` throws on import anywhere but a React Server Components build, which is how it
// stops a client component from pulling in lib/gyms-source.ts. Vitest is not such a build, so
// here it resolves to the package's own empty module, as Next does for a server component.
export default defineConfig({
  resolve: {
    alias: {
      '@': fileURLToPath(new URL('.', import.meta.url)),
      'server-only': fileURLToPath(new URL('./node_modules/server-only/empty.js', import.meta.url)),
    },
  },
  test: {
    include: ['lib/**/*.test.{ts,tsx}'],
  },
})
