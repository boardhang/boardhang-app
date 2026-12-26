import { act, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'

vi.mock('./catalogSync', () => ({ syncSlab: vi.fn() }))
vi.mock('../logbook/downloadFile', () => ({ downloadFile: vi.fn(async () => {}) }))
vi.mock('@/lib/pwa', () => ({ isIosLike: vi.fn(() => false) }))

import { isIosLike } from '@/lib/pwa'
import { downloadFile } from '../logbook/downloadFile'
import { CatalogExportSection } from './CatalogExportSection'
import { syncSlab, type SyncResult } from './catalogSync'

const sync = vi.mocked(syncSlab)
const download = vi.mocked(downloadFile)

function ownBoards(ids: string) {
  localStorage.setItem('addedBoards', ids)
  window.dispatchEvent(new StorageEvent('storage'))
}

function slab(layoutId: number, angle: number): SyncResult {
  return {
    synced: true,
    problems: [
      {
        source_catalog_id: `p${layoutId}_${angle}`,
        layout_id: layoutId,
        angle,
        name: 'P',
        grade: '6B',
        user_grade: null,
        setter: 's',
        stars: 0,
        repeats: 0,
        is_benchmark: false,
        method: null,
        holds: [],
      },
    ],
  }
}

const exportButton = () => screen.getByRole('button', { name: 'Export catalog CSV' })

beforeEach(() => {
  vi.clearAllMocks()
  localStorage.clear()
  vi.mocked(isIosLike).mockReturnValue(false)
  sync.mockImplementation(async (layoutId, angle) => slab(layoutId, angle))
})

describe('CatalogExportSection', () => {
  it('renders nothing until the user has a board', () => {
    ownBoards('')
    const { container } = render(<CatalogExportSection />)
    expect(container).toBeEmptyDOMElement()
  })

  it('exports every angle of every added board in one file', async () => {
    ownBoards('7|5')
    render(<CatalogExportSection />)
    fireEvent.click(exportButton())
    await waitFor(() => expect(download).toHaveBeenCalledTimes(1))
    const [filename, csv] = download.mock.calls[0]
    expect(filename).toMatch(/^boardhang-catalog-.*\.csv$/)
    for (const id of ['p7_40', 'p5_40', 'p5_25']) expect(csv).toContain(id)
    await waitFor(() => expect(exportButton()).toBeEnabled())
  })

  it('refuses to export a list that may be short, and allows another try', async () => {
    sync.mockResolvedValue({ ...slab(7, 40), synced: false, error: 'offline' })
    ownBoards('7')
    render(<CatalogExportSection />)
    fireEvent.click(exportButton())
    expect(await screen.findByRole('alert')).toHaveTextContent(/Mini MoonBoard 2025 40°/)
    expect(download).not.toHaveBeenCalled()
    expect(exportButton()).toBeEnabled()
  })

  it('waits for a second tap on iOS, so the share sheet is allowed to open', async () => {
    vi.mocked(isIosLike).mockReturnValue(true)
    ownBoards('7')
    render(<CatalogExportSection />)
    fireEvent.click(exportButton())
    const save = await screen.findByRole('button', { name: 'Save CSV file' })
    expect(download).not.toHaveBeenCalled()
    fireEvent.click(save)
    expect(download).toHaveBeenCalledTimes(1)
  })

  it('downloads nothing once the user has left Settings', async () => {
    let finish!: (r: SyncResult) => void
    sync.mockReturnValue(new Promise((resolve) => (finish = resolve)))
    ownBoards('7')
    const { unmount } = render(<CatalogExportSection />)
    fireEvent.click(exportButton())
    unmount()
    await act(async () => finish(slab(7, 40)))
    expect(download).not.toHaveBeenCalled()
  })
})
