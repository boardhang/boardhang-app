// The back arrow on step 1 of adding a board and on the edit page: back in history, so
// the page returns to wherever it was opened from. A deep link has nothing behind it, so
// it goes to `/` instead, which is Home (or the first-run page).

import { useCanGoBack, useNavigate, useRouter } from '@tanstack/react-router'

export function useGoBack(): () => void {
  const router = useRouter()
  const navigate = useNavigate()
  const canGoBack = useCanGoBack()
  return () => {
    if (canGoBack) router.history.back()
    else void navigate({ to: '/', replace: true })
  }
}
