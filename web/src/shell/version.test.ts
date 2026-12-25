import { describe, expect, it } from 'vitest'
import { versionLabel } from './version'

describe('versionLabel', () => {
  it('names the release and its commit', () => {
    expect(versionLabel('1.2.0', 'abc1234', false)).toBe('Version 1.2.0 (abc1234)')
  })

  it('marks a build that is not the live one', () => {
    expect(versionLabel('1.2.0', 'abc1234', true)).toBe('Version 1.2.0 (test build abc1234)')
    expect(versionLabel('1.2.0', '', true)).toBe('Version 1.2.0 (test build)')
  })
})
