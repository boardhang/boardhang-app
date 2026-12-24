import { readFileSync } from 'node:fs'
import path from 'node:path'
import { act, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

declare const __APP_VERSION__: string
declare const __APP_COMMIT__: string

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
const setController = (worker: FakeWorker) =>
  Object.assign(navigator.serviceWorker, { controller: worker })
const banner = () => screen.queryByRole('button', { name: /New version ready/ })

// The store is module state, so each test loads a fresh copy.
async function start() {
  vi.resetModules()
  const store = await import('./appUpdate')
  const { UpdateBanner } = await import('./UpdateBanner')
  render(<UpdateBanner />)
  await act(() => store.initAppUpdate())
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
    value: {
      register: vi.fn(async () => registration),
      getRegistration: vi.fn(async () => registration),
    },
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

describe('the switch-on-refresh script in index.html', () => {
  const html = readFileSync(path.resolve(__dirname, '../../index.html'), 'utf8')
  const code = /<script id="switch-on-refresh">([\s\S]*?)<\/script>/.exec(html)![1]
  async function run() {
    const reload = vi.fn()
    new Function('location', code)({ reload })
    await vi.advanceTimersByTimeAsync(0)
    return reload
  }

  it('switches to a waiting version, then reloads into it', async () => {
    openedBy('reload')
    registration.active = new FakeWorker('activated')
    const waiting = (registration.waiting = new FakeWorker('installed'))
    const reload = await run()
    expect(waiting.postMessage).toHaveBeenCalledWith({ type: 'SKIP_WAITING' })
    waiting.become('activating')
    expect(reload).not.toHaveBeenCalled()
    waiting.become('activated')
    expect(reload).toHaveBeenCalledOnce()
  })

  it('never reloads late', async () => {
    openedBy('reload')
    registration.active = new FakeWorker('activated')
    const waiting = (registration.waiting = new FakeWorker('installed'))
    const reload = await run()
    vi.advanceTimersByTime(5000)
    waiting.become('activated')
    expect(reload).not.toHaveBeenCalled()
  })

  it('does nothing when the page was opened, not refreshed', async () => {
    openedBy('navigate')
    registration.active = new FakeWorker('activated')
    const waiting = (registration.waiting = new FakeWorker('installed'))
    await run()
    expect(waiting.postMessage).not.toHaveBeenCalled()
  })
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

  it('leaves the switch on refresh to index.html, and offers the version if that stalls', async () => {
    openedBy('reload')
    registration.active = new FakeWorker('activated')
    const waiting = (registration.waiting = new FakeWorker('installed'))
    await start()
    expect(waiting.postMessage).not.toHaveBeenCalled()
    expect(banner()).toBeNull()
    act(() => void vi.advanceTimersByTime(5000))
    expect(banner()).toBeInTheDocument()
  })

  it('offers a version that the refresh is already switching to, if that stalls', async () => {
    openedBy('reload')
    const switching = (registration.active = new FakeWorker('activating'))
    setController(switching)
    const store = await start()
    expect(banner()).toBeNull()
    act(() => void vi.advanceTimersByTime(5000))
    expect(banner()).toBeInTheDocument()
    const reload = vi.fn()
    store.applyUpdate(vi.fn(), reload)
    expect(reload).toHaveBeenCalledOnce()
  })

  it('says nothing when a refresh interrupts the first install', async () => {
    openedBy('reload')
    registration.active = new FakeWorker('activating')
    await start()
    act(() => void vi.advanceTimersByTime(5000))
    expect(banner()).toBeNull()
  })

  it('lets the person tap Update again when the switch stalls', async () => {
    registration.active = new FakeWorker('activated')
    await start()
    const worker = downloadNewVersion()
    fireEvent.click(banner()!)
    expect(banner()).toBeDisabled()
    expect(banner()).toHaveTextContent('Updating…')
    act(() => void vi.advanceTimersByTime(5000))
    fireEvent.click(banner()!)
    expect(worker.postMessage).toHaveBeenCalledTimes(2)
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

  describe('in a browser without a service worker', () => {
    const fetchVersion = vi.fn()
    const serve = (version: string) =>
      fetchVersion.mockImplementation(async () => Response.json({ version, commit: __APP_COMMIT__ }))
    const comeBackAfter = async (minutes: number) => {
      vi.advanceTimersByTime(minutes * 60 * 1000)
      await act(async () => {
        document.dispatchEvent(new Event('visibilitychange'))
        await vi.advanceTimersByTimeAsync(0)
      })
    }

    beforeEach(() => {
      delete (navigator as { serviceWorker?: unknown }).serviceWorker
      vi.stubGlobal('fetch', fetchVersion)
      serve(__APP_VERSION__)
    })
    afterEach(() => {
      vi.unstubAllGlobals()
      fetchVersion.mockReset()
    })

    it('offers a version that appears on the server, and reloads into it', async () => {
      const store = await start()
      await comeBackAfter(11)
      expect(banner()).toBeNull()
      serve('99.0.0')
      await comeBackAfter(11)
      expect(banner()).toBeInTheDocument()
      const reload = vi.fn()
      store.applyUpdate(vi.fn(), reload)
      await vi.advanceTimersByTimeAsync(0)
      expect(reload).toHaveBeenCalledOnce()
    })

    it('keeps the running app when the server cannot be reached on Update', async () => {
      serve('99.0.0')
      const store = await start()
      await act(() => vi.advanceTimersByTimeAsync(0))
      expect(banner()).toBeInTheDocument()
      const reload = vi.fn()
      const onStalled = vi.fn()

      fetchVersion.mockRejectedValue(new TypeError('offline'))
      store.applyUpdate(onStalled, reload)
      await vi.advanceTimersByTimeAsync(0)
      expect(onStalled).toHaveBeenCalledOnce()

      // A signal too weak to answer: give up after five seconds.
      fetchVersion.mockImplementation(
        (_url: string, { signal }: RequestInit) =>
          new Promise((_, reject) => signal!.addEventListener('abort', () => reject(signal!.reason))),
      )
      store.applyUpdate(onStalled, reload)
      await vi.advanceTimersByTimeAsync(5000)
      expect(onStalled).toHaveBeenCalledTimes(2)
      expect(reload).not.toHaveBeenCalled()
    })

    it('says nothing when the server cannot be reached', async () => {
      fetchVersion.mockRejectedValue(new TypeError('offline'))
      await start()
      await comeBackAfter(11)
      expect(banner()).toBeNull()
    })

    it('does the same when the browser refuses the service worker', async () => {
      const register = vi.fn().mockRejectedValue(new Error('blocked'))
      Object.defineProperty(navigator, 'serviceWorker', { value: { register }, configurable: true })
      serve('99.0.0')
      await start()
      await comeBackAfter(11)
      expect(banner()).toBeInTheDocument()
    })
  })
})
