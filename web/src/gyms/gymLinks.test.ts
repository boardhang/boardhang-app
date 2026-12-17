import { describe, expect, it } from 'vitest'
import { instagramUrl } from './gymLinks'

describe('instagramUrl', () => {
  it('builds the profile address from a handle', () => {
    expect(instagramUrl('blocschmiede')).toBe('https://www.instagram.com/blocschmiede/')
    expect(instagramUrl('karbin.sthlm_2')).toBe('https://www.instagram.com/karbin.sthlm_2/')
    expect(instagramUrl('_under_')).toBe('https://www.instagram.com/_under_/')
  })

  it('takes a handle of one character and one of 30, and refuses one of 31', () => {
    expect(instagramUrl('a')).toBe('https://www.instagram.com/a/')
    expect(instagramUrl('7')).toBe('https://www.instagram.com/7/')
    const thirty = 'a'.repeat(30)
    expect(instagramUrl(thirty)).toBe(`https://www.instagram.com/${thirty}/`)
    expect(instagramUrl('a'.repeat(31))).toBeNull()
  })

  it.each([
    ['upper case', 'Name'],
    ['a leading dot', '.name'],
    ['a trailing dot', 'name.'],
    ['only dots', '..'],
    ['one dot', '.'],
    ['a slash', 'x/../evil'],
    ['a space', 'two words'],
    ['a space at the end', 'name '],
    ['an @', '@name'],
    ['a newline at the end', 'name\n'],
    ['a newline at the start', '\nname'],
    ['a line of its own after another', 'evil/\nname'],
    ['a whole address', 'https://www.instagram.com/name/'],
    ['a query', 'name?x=1'],
    ['a fragment', 'name#x'],
    ['a letter outside a to z', 'näme'],
    ['a hyphen', 'my-gym'],
    ['nothing', ''],
  ])('refuses a handle with %s', (_what, handle) => {
    expect(instagramUrl(handle)).toBeNull()
  })

  it('refuses no handle, and a value that is not text', () => {
    expect(instagramUrl(undefined)).toBeNull()
    // A saved list or a file can hold anything under the key: the list's check does not look at it.
    for (const value of [null, 123, ['name'], { toString: () => 'name' }, true]) {
      expect(instagramUrl(value as unknown as string)).toBeNull()
    }
  })
})
