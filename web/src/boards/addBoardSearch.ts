// The add-board routes' URL search-param schema (`/boards/add` and `/boards/add/$layoutId`).
// Mirrors logbookSearch.ts: the strip middleware on each route removes the param at its
// default, so the plain add flow keeps a clean URL.
//
//   ?gym={id}   the gym the board is at. "I climb here" on a gym's sheet opens
//               `/boards/add?gym={id}`; step 1 carries it to step 2, whose gym row starts
//               on that gym. An id that is not on the gym list shows no gym.

export interface AddBoardSearch {
  /** The chosen gym's id; `''`/absent = none. */
  gym?: string
}

export const ADD_BOARD_SEARCH_DEFAULTS: Required<AddBoardSearch> = {
  gym: '',
}

/** Longer than any gym id; a longer value is not one. */
const MAX_GYM_ID_LENGTH = 64

/** Coerce a raw parsed search object into the typed schema: both routes' `validateSearch`. */
export function validateAddBoardSearch(raw: Record<string, unknown>): AddBoardSearch {
  return {
    gym: typeof raw.gym === 'string' && raw.gym.length <= MAX_GYM_ID_LENGTH ? raw.gym : '',
  }
}

/** The search to navigate to an add route with: the gym when one is chosen, else nothing,
 *  so a plain add navigates exactly as it did before the gym step existed. */
export function addBoardSearch(gymId: string | null | undefined): { search?: AddBoardSearch } {
  return gymId ? { search: { gym: gymId } } : {}
}
