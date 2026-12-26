import { describe, expect, it } from 'vitest'
import { endingNote, formatUntil, noticeFor, removeQuestion } from './copy'
import { job } from './testDatabase'
import type { ImportOverview } from './loginImportStore'

describe('formatUntil', () => {
  const now = new Date(2026, 11, 23, 14, 20)
  it.each([
    [new Date(2026, 11, 23, 18, 5), 'today, 18:05'],
    [new Date(2026, 11, 24, 9, 5), 'tomorrow, 09:05'],
    [new Date(2026, 11, 26, 9, 5), '26 Dec 2026, 09:05'],
  ])('says %s in local time', (at, text) => {
    expect(formatUntil(at.toISOString(), now)).toBe(text)
  })
  it('finds tomorrow across the end of a month', () => {
    expect(formatUntil(new Date(2027, 0, 1, 8, 0).toISOString(), new Date(2026, 11, 31, 9))).toBe(
      'tomorrow, 08:00',
    )
  })
})

describe('removeQuestion', () => {
  const ask = (imported_count: number, waiting_count: number) =>
    removeQuestion({ imported_count, waiting_count } as ImportOverview)
  it('names only what there is', () => {
    expect(ask(1104, 17)).toMatch(/^This removes 1,104 imported climbs and the 17 still waiting\./)
    expect(ask(1, 0)).toMatch(/^This removes 1 imported climb\./)
    expect(ask(0, 17)).toMatch(/^This removes the 17 still waiting\./)
  })
})

describe('an ending that is the person’s own matter', () => {
  it.each([
    ['logbook_empty', 'We found no climbs in that logbook', 'Your MoonBoard import found no climbs'],
    ['login_not_entered', 'We couldn’t enter your login', 'Your MoonBoard import didn’t run'],
  ] as const)('%s is not told as our fault', (code, title, notice) => {
    const ended = job({ status: 'failed', code })
    expect(endingNote(ended)?.title).toBe(title)
    expect(noticeFor(ended).title).toBe(notice)
  })
})
