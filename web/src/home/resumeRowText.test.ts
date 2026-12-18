import { describe, expect, it } from 'vitest'
import type { Session, SessionMember } from '../sessions/sessionsTypes'
import { resumeRowText } from './resumeRowText'

const session = (name = 'Tuesday crew'): Session => ({
  id: 's1',
  ownerId: 'me',
  name,
  boardLayoutId: 7,
  expiresAt: '2026-12-19T00:00:00Z',
  createdAt: '2026-12-18T19:12:00Z',
  updatedAt: '2026-12-18T19:12:00Z',
  deleted: false,
  litProblemId: null,
  litBy: null,
  litAt: null,
})

const member = (userId: string, displayName: string | null, handle: string | null = null): SessionMember => ({
  userId,
  joinedAt: '2026-12-18T19:12:00Z',
  handle,
  displayName,
  avatarUrl: null,
})

const ME = member('me', 'Paul Bertil')

describe('resumeRowText', () => {
  it('names the others and "you", the board under it, the user’s avatar last', () => {
    const t = resumeRowText(session(), [ME, member('a', 'Anna Berg'), member('l', 'Leo')], 'me', 'MoonBoard 2024')
    expect(t.title).toBe('Anna, Leo and you')
    expect(t.subtitle).toBe('MoonBoard 2024')
    expect(t.avatars.map((m) => m.userId)).toEqual(['a', 'l', 'me'])
    expect(t.extra).toBe(0)
  })

  it('reads "Anna and you" for two', () => {
    expect(resumeRowText(session(), [ME, member('a', 'Anna')], 'me', 'B').title).toBe('Anna and you')
  })

  it('falls back to the handle when a member has no display name', () => {
    expect(resumeRowText(session(), [ME, member('a', null, 'anna_b')], 'me', 'B').title).toBe('anna_b and you')
  })

  it('uses the session name when the user is alone or a member cannot be named', () => {
    expect(resumeRowText(session(), [ME], 'me', 'B').title).toBe('Tuesday crew')
    expect(resumeRowText(session(), [ME, member('x', null)], 'me', 'B').title).toBe('Tuesday crew')
  })

  it('past three members: the session name, the climber count, three avatars and +N', () => {
    const members = [ME, ...['a', 'b', 'c', 'd', 'e', 'f'].map((id) => member(id, id.toUpperCase()))]
    const t = resumeRowText(session(), members, 'me', 'MoonBoard 2024')
    expect(t.title).toBe('Tuesday crew')
    expect(t.subtitle).toBe('7 climbers · MoonBoard 2024')
    expect(t.avatars).toHaveLength(3)
    expect(t.extra).toBe(4)
  })

  it('reads as a plain session until the members are known', () => {
    const t = resumeRowText(session(''), undefined, 'me', 'MoonBoard 2024')
    expect(t).toEqual({ title: 'Session', subtitle: 'MoonBoard 2024', avatars: [], extra: 0 })
  })
})
