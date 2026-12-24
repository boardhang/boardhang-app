import { act, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const h = vi.hoisted(() => ({ state: 'disconnected' }))
vi.mock('../ble/useBle', () => ({ useBle: () => ({ state: h.state }) }))

class FakeWorker extends EventTarget {
  postMessage = vi.fn()
  state: string
  constructor(state: string) {
    super()
    this.state = state
  }
  become(state: string) {
    this.state = state
    act(() => {
      this.dispatchEvent(new Event('statechange'))
    })
  }
}

class FakeRegistration extends EventTarget {
  active: FakeWorker | null = null
  waiting: FakeWorker | null = null
  installing: FakeWorker | null = null
  update = vi.fn().mockResolvedValue(undefined)
}

let registration: FakeRegistration
const banner = () => screen.queryByRole('region', { name: 'New version' })

// The store is module state, so each test loads a fresh copy.
async function start(reload = vi.fn()) {
  vi.resetModules()
  const store = await import('./appUpdate')
  const { UpdateBanner } = await import('./UpdateBanner')
  render(<UpdateBanner />)
  await act(() => store.initAppUpdate(reload))
  return store
}

function downloadNewVersion(): FakeWorker {
  const worker = new FakeWorker('installing')
  registration.installing = worker
  registration.dispatchEvent(new Event('updatefound'))
  worker.become('installed')
  return worker
}

beforeEach(() => {
  vi.useFakeTimers()
  h.state = 'disconnected'
  registration = new FakeRegistration()
  Object.defineProperty(navigator, 'serviceWorker', {
    value: { register: vi.fn(async () => registration) },
    configurable: true,
  })
})

let navigationSpy: { mockRestore: () => void } | undefined
function openedBy(type: 'navigate' | 'reload') {
  navigationSpy = vi
    .spyOn(performance, 'getEntriesByType')
    .mockReturnValue([{ type } as unknown as PerformanceEntry])
}

afterEach(() => {
  navigationSpy?.mockRestore()
  navigationSpy = undefined
  vi.useRealTimers()
  delete (navigator as { serviceWorker?: unknown }).serviceWorker
})

describe('app update', () => {
  it('says nothing on the first install', async () => {
    await start()
    downloadNewVersion()
    expect(banner()).toBeNull()
  })

  it('offers a version that downloads while the app is open', async () => {
    registration.active = new FakeWorker('activated')
    await start()
    expect(banner()).toBeNull()
    downloadNewVersion()
    expect(banner()).toBeInTheDocument()
  })

  it('offers a version that was already waiting when the app opened', async () => {
    registration.active = new FakeWorker('activated')
    registration.waiting = new FakeWorker('installed')
    await start()
    expect(banner()).toBeInTheDocument()
  })

  it('only offers a waiting version when the page was opened, not refreshed', async () => {
    openedBy('navigate')
    registration.active = new FakeWorker('activated')
    const waiting = (registration.waiting = new FakeWorker('installed'))
    await start()
    expect(waiting.postMessage).not.toHaveBeenCalled()
    expect(banner()).toBeInTheDocument()
  })

  it('switches to a waiting version on refresh, without the banner', async () => {
    openedBy('reload')
    registration.active = new FakeWorker('activated')
    const waiting = (registration.waiting = new FakeWorker('installed'))
    const reload = vi.fn()
    await start(reload)
    expect(waiting.postMessage).toHaveBeenCalledWith({ type: 'SKIP_WAITING' })
    expect(banner()).toBeNull()
    expect(reload).not.toHaveBeenCalled()
    waiting.become('activated')
    expect(reload).toHaveBeenCalledOnce()
  })

  it('falls back to the banner when the switch on refresh stalls, and never reloads late', async () => {
    openedBy('reload')
    registration.active = new FakeWorker('activated')
    const waiting = (registration.waiting = new FakeWorker('installed'))
    const reload = vi.fn()
    await start(reload)
    act(() => void vi.advanceTimersByTime(5000))
    expect(banner()).toBeInTheDocument()
    waiting.become('activated')
    expect(reload).not.toHaveBeenCalled()
  })

  it('lets the person tap Update again when the switch stalls', async () => {
    registration.active = new FakeWorker('activated')
    await start()
    const worker = downloadNewVersion()
    fireEvent.click(screen.getByRole('button', { name: 'Update' }))
    expect(screen.getByRole('button', { name: 'Updating…' })).toBeDisabled()
    act(() => void vi.advanceTimersByTime(5000))
    fireEvent.click(screen.getByRole('button', { name: 'Update' }))
    expect(worker.postMessage).toHaveBeenCalledTimes(2)
  })

  it('hides when dismissed and returns for the next version', async () => {
    registration.active = new FakeWorker('activated')
    await start()
    downloadNewVersion()
    fireEvent.click(screen.getByRole('button', { name: 'Dismiss new version banner' }))
    expect(banner()).toBeNull()
    downloadNewVersion()
    expect(banner()).toBeInTheDocument()
  })

  it('reloads only after the accepted version has taken over', async () => {
    registration.active = new FakeWorker('activated')
    const store = await start()
    const worker = downloadNewVersion()
    const reload = vi.fn()
    store.applyUpdate(vi.fn(), reload)
    expect(worker.postMessage).toHaveBeenCalledWith({ type: 'SKIP_WAITING' })
    worker.become('activating')
    expect(reload).not.toHaveBeenCalled()
    worker.become('activated')
    expect(reload).toHaveBeenCalledOnce()
  })

  it('just reloads when another tab already applied the version', async () => {
    registration.active = new FakeWorker('activated')
    const store = await start()
    downloadNewVersion().become('activated')
    const reload = vi.fn()
    store.applyUpdate(vi.fn(), reload)
    expect(reload).toHaveBeenCalledOnce()
  })

  it('mentions the board only while one is connected', async () => {
    h.state = 'connected'
    registration.active = new FakeWorker('activated')
    await start()
    downloadNewVersion()
    expect(banner()).toHaveTextContent('connect to your board again')
  })

  it('looks for a new version hourly, and on return after ten minutes away', async () => {
    await start()
    document.dispatchEvent(new Event('visibilitychange'))
    expect(registration.update).not.toHaveBeenCalled()
    vi.advanceTimersByTime(11 * 60 * 1000)
    document.dispatchEvent(new Event('visibilitychange'))
    expect(registration.update).toHaveBeenCalledTimes(1)
    vi.advanceTimersByTime(60 * 60 * 1000)
    expect(registration.update).toHaveBeenCalledTimes(2)
  })
})
