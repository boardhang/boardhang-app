import { act, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { toast } from 'sonner'
import { isIosLike } from '@/lib/pwa'
import { downloadFile } from '../logbook/downloadFile'
import { CatalogDataSection } from './CatalogDataSection'
import { beginCatalogDownload, endCatalogDownload } from './catalogDownload'
import { countSlab, rebuildSlab, syncWholeSlab, type SyncResult } from './catalogSync'

// The sync layer is exercised in catalogSync.test.ts (against fake-indexeddb); here we only
// care that the section reports counts and drives a rebuild or an export of one board+angle.
vi.mock('./catalogSync', () => ({ countSlab: vi.fn(), rebuildSlab: vi.fn(), syncWholeSlab: vi.fn() }))
vi.mock('../logbook/downloadFile', () => ({ downloadFile: vi.fn() }))
vi.mock('@/lib/pwa', () => ({ isIosLike: vi.fn() }))
vi.mock('sonner', () => ({ toast: vi.fn() }))

const count = vi.mocked(countSlab)
const rebuild = vi.mocked(rebuildSlab)
const sync = vi.mocked(syncWholeSlab)
const download = vi.mocked(downloadFile)

/** Set the added boards, via boardStore's localStorage: 7 has one angle, 5 has two. */
function ownBoards(ids: string) {
  localStorage.setItem('addedBoards', ids)
  window.dispatchEvent(new StorageEvent('storage'))
}

const result = (n: number, over: Partial<SyncResult> = {}): SyncResult => ({
  synced: true,
  problems: Array.from({ length: n }, (_, i) => ({
    source_catalog_id: `p${i}`,
    layout_id: 7,
    angle: 40,
    name: 'P',
    grade: '6B',
    user_grade: null,
    setter: 's',
    stars: 0,
    repeats: 0,
    is_benchmark: false,
    method: null,
    holds: [],
  })),
  ...over,
})

function deferred<T>() {
  let resolve!: (value: T) => void
  let reject!: (error: Error) => void
  const promise = new Promise<T>((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

const button = (name: string | RegExp) => screen.getByRole('button', { name })
const openRow = (name: RegExp) => fireEvent.click(button(name))
const MINI = /^Mini MoonBoard 2025/

async function confirmRebuild() {
  fireEvent.click(button(/^Rebuild/))
  await screen.findByRole('heading', { name: /^Rebuild .*\?$/ })
  fireEvent.click(button('Rebuild'))
}

beforeEach(() => {
  vi.resetAllMocks()
  localStorage.clear()
  count.mockResolvedValue(0)
  rebuild.mockResolvedValue(result(3))
  sync.mockResolvedValue(result(2))
  download.mockResolvedValue(true)
  vi.mocked(isIosLike).mockReturnValue(false)
})

describe('CatalogDataSection', () => {
  it('renders nothing until the user owns a board', () => {
    ownBoards('')
    const { container } = render(<CatalogDataSection />)
    expect(container).toBeEmptyDOMElement()
  })

  it('shows what is held for every owned board and angle', async () => {
    count.mockImplementation(async (id, angle) => (id === 7 ? 1500 : angle === 40 ? 150 : 0))
    ownBoards('7|5')
    render(<CatalogDataSection />)
    // A short slab, the case Rebuild exists for, is visible as a number, not a guess.
    expect(await screen.findByText('40° · 1,500 problems')).toBeInTheDocument()
    expect(await screen.findByText('40° · 150 problems')).toBeInTheDocument()
    expect(await screen.findByText('25° · not downloaded yet')).toBeInTheDocument()
  })
})

describe('exporting', () => {
  it('saves only the board and angle that was opened, and updates its count', async () => {
    ownBoards('7|5')
    render(<CatalogDataSection />)
    openRow(/^MoonBoard Masters 2019 ?25°/)
    fireEvent.click(button(/^Export as CSV/))
    await waitFor(() => expect(toast).toHaveBeenCalledWith('MoonBoard Masters 2019 25° exported', expect.anything()))
    expect(sync.mock.calls).toEqual([[5, 25]])
    expect(download).toHaveBeenCalledTimes(1)
    const [filename, csv] = download.mock.calls[0]
    expect(filename).toMatch(/^boardhang-moonboard-masters-2019-25deg-.*\.csv$/)
    expect(csv.startsWith('\uFEFFboard,')).toBe(true) // for Excel
    expect(csv).toContain('MoonBoard Masters 2019,')
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    expect(screen.getByText('25° · 2 problems')).toBeInTheDocument()
  })

  it('saves nothing when the list may be short, and allows another try', async () => {
    sync.mockResolvedValueOnce(result(1, { synced: false, error: 'offline' }))
    ownBoards('7')
    render(<CatalogDataSection />)
    openRow(MINI)
    fireEvent.click(button(/^Export as CSV/))
    expect(await screen.findByRole('alert')).toHaveTextContent(/every problem, so nothing was saved/)
    expect(download).not.toHaveBeenCalled()
    fireEvent.click(button('Try again'))
    await waitFor(() => expect(download).toHaveBeenCalledTimes(1))
  })

  it('says so when the export throws', async () => {
    sync.mockRejectedValue(new Error('boom'))
    ownBoards('7')
    render(<CatalogDataSection />)
    openRow(MINI)
    fireEvent.click(button(/^Export as CSV/))
    expect(await screen.findByRole('alert')).toHaveTextContent(/export this board/)
    fireEvent.click(button('Back'))
    expect(button(/^Export as CSV/)).toBeEnabled()
  })

  it('goes on when the sheet is closed, and picks up where it was when opened again', async () => {
    vi.mocked(isIosLike).mockReturnValue(true)
    const pull = deferred<SyncResult>()
    sync.mockReturnValue(pull.promise)
    ownBoards('7')
    render(<CatalogDataSection />)
    openRow(MINI)
    fireEvent.click(button(/^Export as CSV/))
    expect(screen.getByText('Downloading problems…')).toBeInTheDocument()
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    expect(screen.getByText('40° · downloading…')).toBeInTheDocument()
    await act(async () => pull.resolve(result(2)))
    expect(screen.getByText('40° · file ready to save')).toBeInTheDocument()
    openRow(MINI)
    expect(button('Save file')).toBeEnabled()
  })

  it('downloads nothing once the user has left Settings, and frees the download', async () => {
    const pull = deferred<SyncResult>()
    sync.mockReturnValue(pull.promise)
    ownBoards('7')
    const { unmount } = render(<CatalogDataSection />)
    openRow(MINI)
    fireEvent.click(button(/^Export as CSV/))
    unmount()
    expect(beginCatalogDownload()).toBe(false)
    await act(async () => pull.resolve(result(2)))
    expect(download).not.toHaveBeenCalled()
    expect(beginCatalogDownload()).toBe(true)
    endCatalogDownload()
  })
})

describe('exporting on iOS', () => {
  async function prepare() {
    vi.mocked(isIosLike).mockReturnValue(true)
    ownBoards('7')
    render(<CatalogDataSection />)
    openRow(MINI)
    fireEvent.click(button(/^Export as CSV/))
    return screen.findByRole('button', { name: 'Save file' })
  }

  it('waits for a second tap, and saves from the tap itself', async () => {
    const save = await prepare()
    expect(download).not.toHaveBeenCalled()
    fireEvent.click(save)
    expect(download).toHaveBeenCalledTimes(1) // synchronously, or the share sheet is refused
    await waitFor(() => expect(toast).toHaveBeenCalledWith('Mini MoonBoard 2025 40° exported', expect.anything()))
  })

  it('keeps the file when the share sheet is closed without saving', async () => {
    download.mockResolvedValueOnce(false)
    fireEvent.click(await prepare())
    await waitFor(() => expect(button('Save file')).toBeEnabled())
    expect(toast).not.toHaveBeenCalled()
  })

  it("keeps a board's unsaved file while another board is exported", async () => {
    vi.mocked(isIosLike).mockReturnValue(true)
    ownBoards('5')
    render(<CatalogDataSection />)
    for (const angle of [25, 40]) {
      openRow(new RegExp(`^MoonBoard Masters 2019 ?${angle}°`))
      fireEvent.click(button(/^Export as CSV/))
      await screen.findByRole('button', { name: 'Save file' })
      fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
      await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    }
    expect(screen.getByText('25° · file ready to save')).toBeInTheDocument()
    expect(screen.getByText('40° · file ready to save')).toBeInTheDocument()
    openRow(/^MoonBoard Masters 2019 ?25°/)
    fireEvent.click(button('Save file'))
    expect(download.mock.calls[0][0]).toContain('-25deg-')
    expect(await screen.findByText('25° · 2 problems')).toBeInTheDocument()
    expect(screen.getByText('40° · file ready to save')).toBeInTheDocument()
  })

  it('saves once per tap, and says so when saving fails', async () => {
    const save = await prepare()
    const saving = deferred<boolean>()
    download.mockReturnValueOnce(saving.promise)
    fireEvent.click(save)
    fireEvent.click(save)
    expect(download).toHaveBeenCalledTimes(1)
    await act(async () => saving.reject(new Error('boom')))
    expect(screen.getByRole('alert')).toHaveTextContent(/save the file/)
    expect(button('Save file')).toBeEnabled()
  })
})

describe('rebuilding', () => {
  it('names the board, and touches nothing when cancelled', async () => {
    ownBoards('5')
    render(<CatalogDataSection />)
    openRow(/^MoonBoard Masters 2019 ?25°/)
    fireEvent.click(button(/^Rebuild/))
    expect(
      await screen.findByRole('heading', { name: 'Rebuild MoonBoard Masters 2019 25°?' }),
    ).toBeInTheDocument()
    fireEvent.click(button('Cancel'))
    await waitFor(() => expect(screen.queryByRole('heading', { name: /\?$/ })).toBeNull())
    expect(rebuild).not.toHaveBeenCalled()
    expect(button(/^Export as CSV/)).toBeInTheDocument() // the sheet is still open
  })

  it('rebuilds only that board and angle, and holds off an export meanwhile', async () => {
    const pull = deferred<SyncResult>()
    rebuild.mockReturnValue(pull.promise)
    ownBoards('5')
    render(<CatalogDataSection />)
    openRow(/^MoonBoard Masters 2019 ?40°/)
    await confirmRebuild()
    expect(rebuild.mock.calls).toEqual([[5, 40]])
    expect(beginCatalogDownload()).toBe(false)
    await act(async () => pull.resolve(result(3)))
    expect(toast).toHaveBeenCalledWith('MoonBoard Masters 2019 40° rebuilt: 3 problems', expect.anything())
    expect(screen.getByText('40° · 3 problems')).toBeInTheDocument()
  })

  it('surfaces why it failed instead of silently leaving the board short', async () => {
    rebuild.mockResolvedValue(result(0, { synced: false, error: 'QuotaExceededError' }))
    ownBoards('7')
    render(<CatalogDataSection />)
    openRow(MINI)
    await confirmRebuild()
    expect(await screen.findByRole('alert')).toHaveTextContent('QuotaExceededError')
    expect(screen.getByText('40° · download failed')).toBeInTheDocument()
  })

  it('tries again from what the failed download got, without deleting it', async () => {
    rebuild.mockResolvedValue(result(2, { synced: false, error: 'offline' }))
    sync.mockResolvedValue(result(3))
    ownBoards('7')
    render(<CatalogDataSection />)
    openRow(MINI)
    await confirmRebuild()
    fireEvent.click(await screen.findByRole('button', { name: 'Try again' }))
    expect(await screen.findByText('40° · 3 problems')).toBeInTheDocument()
    expect(sync.mock.calls).toEqual([[7, 40]])
    expect(rebuild).toHaveBeenCalledTimes(1)
    expect(toast).toHaveBeenCalledWith('Mini MoonBoard 2025 40° rebuilt: 3 problems', expect.anything())
  })

  it('drops the old count at once, and counts again when the rebuild throws', async () => {
    const pull = deferred<SyncResult>()
    rebuild.mockReturnValue(pull.promise)
    count.mockResolvedValueOnce(3405)
    ownBoards('7')
    render(<CatalogDataSection />)
    await screen.findByText('40° · 3,405 problems')
    openRow(MINI)
    await confirmRebuild()
    expect(screen.queryByText(/3,405 problems/)).toBeNull()
    count.mockResolvedValueOnce(12)
    await act(async () => pull.reject(new Error('boom')))
    fireEvent.click(button('Back'))
    expect(screen.getByText('40° · 12 problems')).toBeInTheDocument()
  })

  it('says nothing of a failure when another download of the board took over', async () => {
    rebuild.mockResolvedValue(result(3, { synced: false, superseded: true, error: 'started over' }))
    ownBoards('7')
    render(<CatalogDataSection />)
    openRow(MINI)
    await confirmRebuild()
    expect(await screen.findByText('40° · 3 problems')).toBeInTheDocument()
    expect(screen.queryByRole('alert')).toBeNull()
    expect(toast).not.toHaveBeenCalled()
  })

  it('starts nothing while another download is running, and says why', () => {
    ownBoards('7')
    render(<CatalogDataSection />)
    openRow(MINI)
    act(() => void beginCatalogDownload())
    expect(button(/^Rebuild/)).toBeDisabled()
    expect(button(/^Export as CSV/)).toBeDisabled()
    expect(screen.getByText(/Another download is running/)).toBeInTheDocument()
    act(() => endCatalogDownload())
    expect(button(/^Rebuild/)).toBeEnabled()
  })
})
