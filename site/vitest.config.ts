import { fileURLToPath } from 'node:url'
import { defineConfig } from 'vitest/config'

// Unit tests for the pure functions in lib/, and lib/gym-pages.test.tsx, which renders the
// directory pages over a fixture. That the real pages build is proved by `next build`.
export default defineConfig({
  resolve: {
    alias: { '@': fileURLToPath(new URL('.', import.meta.url)) },
  },
  test: {
    include: ['lib/**/*.test.{ts,tsx}'],
  },
})
