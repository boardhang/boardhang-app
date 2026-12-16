import { act, renderHook } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { classifyLocationError, describeNearMeIssue, useNearMe } from './useNearMe'

type Success = (position: { coords: { latitude: number; longitude: number } }) => void
type Failure = (error: { code: number }) => void

const original = Object.getOwnPropertyDescriptor(navigator, 'geolocation')
let getCurrentPosition: ReturnType<typeof vi.fn>

function installGeolocation(value: unknown) {
  Object.defineProperty(navigator, 'geolocation', { value, configurable: true })
}

beforeEach(() => {
  getCurrentPosition = vi.fn()
  installGeolocation({ getCurrentPosition })
})

afterEach(() => {
  if (original) Object.defineProperty(navigator, 'geolocation', original)
  else delete (navigator as { geolocation?: unknown }).geolocation
})

const succeed = (lat: number, lng: number) =>
  act(() => (getCurrentPosition.mock.calls.at(-1)![0] as Success)({ coords: { latitude: lat, longitude: lng } }))
const fail = (code: number) => act(() => (getCurrentPosition.mock.calls.at(-1)![1] as Failure)({ code }))

describe('useNearMe', () => {
  it('asks for nothing until the button is tapped', () => {
    renderHook(() => useNearMe(() => {}))
    expect(getCurrentPosition).not.toHaveBeenCalled()
  })

  it('is busy while the request is pending, then hands back the position', () => {
    const found = vi.fn()
    const { result } = renderHook(() => useNearMe(found))
    act(() => result.current.locate())
    expect(result.current.locating).toBe(true)
    succeed(59.33, 18.06)
    expect(result.current.locating).toBe(false)
    expect(result.current.issue).toBeNull()
    expect(found).toHaveBeenCalledWith({ lat: 59.33, lng: 18.06 })
  })

  it.each([
    [1, 'denied'],
    [2, 'unavailable'],
    [3, 'timeout'],
  ] as const)('turns error code %i into "%s"', (code, issue) => {
    const { result } = renderHook(() => useNearMe(() => {}))
    act(() => result.current.locate())
    fail(code)
    expect(result.current.issue).toBe(issue)
    expect(result.current.locating).toBe(false)
  })

  it('reports an unsupported browser without calling anything', () => {
    installGeolocation(undefined)
    const { result } = renderHook(() => useNearMe(() => {}))
    act(() => result.current.locate())
    expect(result.current.issue).toBe('unsupported')
    expect(result.current.locating).toBe(false)
  })

  it('shows the denial again on a second tap, without throwing', () => {
    const { result } = renderHook(() => useNearMe(() => {}))
    act(() => result.current.locate())
    fail(1)
    act(() => result.current.locate())
    expect(result.current.issue).toBeNull() // cleared while it asks again
    fail(1)
    expect(result.current.issue).toBe('denied')
  })
})

describe('the messages', () => {
  it('has its own sentence for each failure', () => {
    const texts = (['denied', 'unavailable', 'timeout', 'unsupported'] as const).map(describeNearMeIssue)
    expect(new Set(texts).size).toBe(4)
    expect(describeNearMeIssue('denied')).toMatch(/will not ask again/)
    expect(describeNearMeIssue('denied')).toMatch(/search for a city/)
  })

  it('classifies an unknown error as unavailable', () => {
    expect(classifyLocationError(new Error('boom'))).toBe('unavailable')
    expect(classifyLocationError(null)).toBe('unavailable')
  })
})
