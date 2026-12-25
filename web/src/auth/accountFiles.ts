// Removes everything a person has uploaded, as the first step of deleting their account.
// Files do not go with the account, and only the Storage API deletes a file and not just its
// row. `delete_user()` (supabase/migrations/0026) refuses while any are left in these buckets,
// so a new bucket with a folder per person is added both here and there.

import type { SupabaseClient } from '@supabase/supabase-js'
import { BUCKET as LOGBOOK_IMPORTS_BUCKET } from '../logbook/moonboardUploads'
import { AVATARS_BUCKET } from './avatarStorage'

const ACCOUNT_BUCKETS = [AVATARS_BUCKET, LOGBOOK_IMPORTS_BUCKET]

const PAGE_SIZE = 100

/** Delete every file under `{userId}/` in each bucket. Throws on the first one that fails, so
 *  the caller keeps the account and can try again. */
export async function removeAccountFiles(client: SupabaseClient, userId: string): Promise<void> {
  for (const bucket of ACCOUNT_BUCKETS) {
    const files = client.storage.from(bucket)
    // Always the first page: what it listed last time has been removed since.
    for (;;) {
      const { data: listed, error: listError } = await files.list(userId, { limit: PAGE_SIZE })
      if (listError) throw listError
      if (listed.length === 0) break
      const { data: removed, error: removeError } = await files.remove(
        listed.map((file) => `${userId}/${file.name}`),
      )
      if (removeError) throw removeError
      // A file the policies keep is left out of the answer, without an error. Without this the
      // loop would list it forever.
      if (removed.length === 0) throw new Error(`Couldn't remove the files in ${bucket}.`)
    }
  }
}
