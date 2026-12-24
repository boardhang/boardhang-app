// The client calls as the new account from the moment it signs in, so the import store must
// have let go of the old account before the slower clean-up of other caches is done.

import { cleanup, render, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'

vi.mock('../supabase/client', async () =>
  (await import('../logbook/loginImport/testDatabase')).fakeClientModule,
)
vi.mock('../lists/listsStore', async (original) => ({
  ...(await original<object>()),
  syncListsIdentity: () => new Promise(() => {}),
}))

import { getLoginImportState, syncLoginImportIdentity } from '../logbook/loginImport/loginImportStore'
import { resetDatabase } from '../logbook/loginImport/testDatabase'
import { AuthProvider } from './AuthProvider'

afterEach(() => {
  cleanup()
  syncLoginImportIdentity(null)
})

it('points the import store at the new account without waiting for the lists', async () => {
  resetDatabase()
  syncLoginImportIdentity('someone-else')
  render(<AuthProvider>{null}</AuthProvider>)
  await waitFor(() => expect(getLoginImportState().userId).toBe('user-1'))
})
