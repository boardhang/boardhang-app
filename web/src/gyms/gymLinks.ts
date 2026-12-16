// Where a gym's sheet can send the user: an email to us, and the gym's board in the app.

import { boardByLayoutId, defaultAngle } from '../board/boards'
import { getAddedBoardIds, setAngle } from '../board/boardStore'
import { CATALOG_SEARCH_DEFAULTS, filtersToSearch } from '../catalog/catalogSearch'
import { loadSeed } from '../catalog/filterSeed'
import { hasSetup, type Gym } from './gymsStore'

/** The public contact address, the same one the content site shows (site/lib/urls.ts). */
export const CONTACT_EMAIL = 'hello@boardhang.app'

/** The link text: a lead on a gym with no known board, a correction on one with a setup,
 *  reported or confirmed. */
export function tellUsLabel(gym: Gym): string {
  return hasSetup(gym) ? 'Something wrong? Tell us' : 'Been here? Tell us which board it has'
}

/** A mail draft to the contact address. The subject is the gym's id followed by its name,
 *  the same format the content site uses, so a message can be matched to its line in
 *  gym-data/gyms.json. */
export function tellUsHref(gym: Gym): string {
  const subject = `${gym.id} ${gym.name}`
  const body =
    `Gym: ${gym.name}, ${gym.city}, ${gym.country} (${gym.id})\n\n` +
    'Which MoonBoard does it have (2016, Masters 2017, Masters 2019, 2024, Mini)?\n\n' +
    'What angle is it set at?\n\n' +
    'Anything else (board gone, gym closed, pin in the wrong place)?\n'
  return `mailto:${CONTACT_EMAIL}?subject=${encodeURIComponent(subject)}&body=${encodeURIComponent(body)}`
}

/**
 * The navigation target for "Open this board": the gym's board at the gym's angle, exactly
 * as a board link does it. `angle` is 0 (stripped from the URL) at the board's default.
 * Null when the gym has no setup or its board is not in the registry.
 *
 * For a board the user has added, the gym's angle is written to the board store first.
 * The catalog would do that anyway (it mirrors `?angle` into the store), except after an
 * angle edit in the same page load, when it restores the stored angle instead
 * (boards/angleEdited.ts). Writing first makes the two agree, so the link wins.
 */
export function openBoardTarget(gym: Gym) {
  if (!hasSetup(gym)) return null
  const board = boardByLayoutId(gym.layoutId)
  if (!board || !board.angles.includes(gym.angle)) return null
  if (getAddedBoardIds().includes(board.layoutId)) setAngle(board.layoutId, gym.angle)
  return {
    to: '/board/$layoutId/catalog' as const,
    params: { layoutId: String(board.layoutId) },
    search: {
      ...CATALOG_SEARCH_DEFAULTS,
      ...filtersToSearch(loadSeed(board.layoutId, gym.angle)),
      angle: gym.angle === defaultAngle(board) ? 0 : gym.angle,
    },
  }
}

/** A web address without its scheme, for display. */
export function displayUrl(url: string): string {
  return url.replace(/^https?:\/\/(www\.)?/, '').replace(/\/$/, '')
}
