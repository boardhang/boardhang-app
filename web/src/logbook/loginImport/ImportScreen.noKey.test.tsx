// The import screen in a build that carries no key to lock a login with. In its own file,
// because the store reads that once, when it loads.

import { act, cleanup, screen } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'

vi.mock('../../supabase/client', async () => (await import('./testDatabase')).fakeClientModule)
vi.mock('./seal', () => ({
  SEAL_USERNAME_MAX: 254,
  SEAL_PASSWORD_MAX: 128,
  loginSealer: { configured: false },
}))

import { renderWithRouter } from '../../test/renderWithRouter'
import { syncLoginImportIdentity } from './loginImportStore'
import { db, overview, resetDatabase } from './testDatabase'

beforeEach(resetDatabase)
afterEach(() => {
  act(() => syncLoginImportIdentity(null))
  cleanup()
})

it("shows today's screen although the import is available", async () => {
  db.overview = overview()
  renderWithRouter('/logbook/import')
  expect(await screen.findByRole('tab', { name: 'Request' })).toBeInTheDocument()
})

it('has the login row off for someone with imported climbs', async () => {
  db.overview = overview({ imported_count: 3 })
  renderWithRouter('/logbook/import')
  const login = await screen.findByRole('button', { name: /^Import again/ })
  expect(login).toBeDisabled()
  expect(login).toHaveTextContent('Not available right now')
})
