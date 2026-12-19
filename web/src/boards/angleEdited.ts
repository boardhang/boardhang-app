// "The user just set this board's angle" — on its edit page, or by adding the board —
// a mark the catalog reads.
//
// The catalog treats `?angle` as the truth and mirrors it into the board store. That
// is right for a deep link, and wrong for browser Back onto a catalog history entry
// that still carries an older angle: the mirror would silently undo the user's choice.
// Back reaches such an entry from the edit page, and after adding a board whose
// catalog was shown earlier at another angle (its preview, or a time it was added
// before). So the edit page and the add flow mark the board here, and the catalog,
// finding the mark with a URL angle that differs from the stored one, moves its URL
// to the stored angle instead.
//
// The mark lasts for the page load and is never cleared: there can be several older
// catalog entries for the board in history, and each one is corrected as Back reaches
// it. That is safe because no link inside the app carries an angle other than the
// stored one, so within a page load a differing `?angle` on a marked board can only be
// a stale history entry. A pasted or shared link is a fresh page load with no marks,
// so its `?angle` still wins.
//
// Module state on purpose: it is about this page load's history entries, so it must
// not outlive them in localStorage.

const edited = new Set<number>()

/** The user set this board's angle: on its edit page, or by adding the board. */
export function markAngleEdited(layoutId: number): void {
  edited.add(layoutId)
}

/** Whether the user set the board's stored angle during this page load. */
export function isAngleEdited(layoutId: number): boolean {
  return edited.has(layoutId)
}

/** Test-only: forget every mark. */
export function resetAngleEdited(): void {
  edited.clear()
}
