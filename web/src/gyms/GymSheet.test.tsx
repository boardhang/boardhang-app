import { useState } from 'react'
import { act, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useHistoryBackClose } from '../beta/useHistoryBackClose'
import { addBoard, getAngle, setAngle } from '../board/boardStore'
import { boardByLayoutId } from '../board/boards'
import { markAngleEdited, resetAngleEdited } from '../boards/angleEdited'
import type { Gym } from './gymsStore'

const h = vi.hoisted(() => ({
  navigate: vi.fn(),
  flag: vi.fn(async (): Promise<{ result: string }> => ({ result: 'sent' })),
}))
vi.mock('@tanstack/react-router', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  useNavigate: () => h.navigate,
}))
vi.mock('./gymReports', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  flagGymSetup: h.flag,
}))
vi.mock('sonner', () => ({
  toast: { success: vi.fn(), info: vi.fn(), error: vi.fn() },
}))

import { toast } from 'sonner'
import { resetFlaggedGyms } from './gymReports'
import { GymSheet } from './GymSheet'

const UNCONFIRMED: Gym = { id: 'gym-0007', name: 'Rock & Klätter', city: 'Umeå', country: 'Sweden', lat: 63.8, lng: 20.3 }
const AT_25: Gym = {
  id: 'gym-0002',
  name: 'Karbin',
  city: 'Stockholm',
  country: 'Sweden',
  lat: 59.34,
  lng: 18.05,
  website: 'https://www.example.com/karbin/',
  layoutId: 3,
  angle: 25,
  boardName: 'MoonBoard 2024',
}
const AT_40: Gym = { ...AT_25, id: 'gym-0005', name: 'The School Room', angle: 40, website: undefined }
const REPORTED: Gym = { ...AT_25, id: 'gym-0006', name: 'Klatreverket', state: 'reported', website: undefined }

beforeEach(() => {
  h.navigate.mockClear()
  localStorage.clear()
  window.dispatchEvent(new StorageEvent('storage')) // reset the boardStore snapshot
  resetAngleEdited()
  resetFlaggedGyms()
  h.flag.mockReset()
  h.flag.mockResolvedValue({ result: 'sent' })
  vi.mocked(toast.success).mockClear()
  vi.mocked(toast.info).mockClear()
  // history.back() is mocked: jsdom's real traversal is async and would fire stray
  // popstates into later tests (see useHistoryBackClose.test.ts).
  vi.spyOn(window.history, 'back').mockImplementation(() => {})
})
afterEach(() => {
  vi.restoreAllMocks()
  window.history.replaceState({}, '')
})

const FLAG_TITLE = 'What is not correct?'
const flagAction = () => screen.getByRole('button', { name: 'This is not correct', hidden: true })
const flagDialog = () => screen.queryByRole('dialog', { name: FLAG_TITLE })
const gymDialog = (name: string) => screen.queryByRole('dialog', { name, hidden: true })

async function openFlagSheet() {
  fireEvent.click(await screen.findByRole('button', { name: 'This is not correct' }))
  return screen.findByRole('dialog', { name: FLAG_TITLE })
}

/** Go back one history entry, as the browser would: the entry under the top one lacks `key`. */
function back(key: string) {
  act(() => {
    window.history.replaceState({ ...window.history.state, [key]: undefined }, '')
    window.dispatchEvent(new PopStateEvent('popstate'))
  })
}

/** The gym sheet over a page that holds it in one history entry, as the map page does. */
function Page({ gym }: { gym: Gym }) {
  const [open, setOpen] = useState(true)
  useHistoryBackClose(open, () => setOpen(false), 'gymSheet')
  return <GymSheet gym={open ? gym : null} onClose={() => setOpen(false)} />
}

const target = () => h.navigate.mock.calls.at(-1)![0] as { to: string; params: unknown; search: { angle: number } }

describe('GymSheet', () => {
  it('is closed with no gym', () => {
    render(<GymSheet gym={null} onClose={() => {}} />)
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('shows an unconfirmed gym with the note and the lead link, and no board button', async () => {
    render(<GymSheet gym={UNCONFIRMED} onClose={() => {}} />)
    const sheet = await screen.findByRole('dialog', { name: 'Rock & Klätter' })
    expect(sheet).toHaveTextContent('Umeå, Sweden')
    expect(sheet).toHaveTextContent('Not confirmed')
    expect(sheet).toHaveTextContent('Nobody has checked which board it has, or that it is still there.')
    expect(screen.getByRole('link', { name: 'Been here? Tell us which board it has' })).toBeInTheDocument()
    expect(sheet).toHaveTextContent('or write to hello@boardhang.app')
    expect(screen.queryByRole('button', { name: 'Open this board' })).toBeNull()
    // No website on record: no website row.
    expect(screen.getAllByRole('link')).toHaveLength(1)
  })

  it('passes on the list’s LED flag only when it says yes', async () => {
    const { unmount } = render(<GymSheet gym={{ ...UNCONFIRMED, led: true }} onClose={() => {}} />)
    expect(await screen.findByRole('dialog')).toHaveTextContent('LED lights: yes, according to the public list.')
    unmount()
    render(<GymSheet gym={{ ...UNCONFIRMED, led: false }} onClose={() => {}} />)
    expect(await screen.findByRole('dialog')).not.toHaveTextContent('LED lights')
  })

  it('writes a mail draft that carries the gym id and survives an & in the name', async () => {
    render(<GymSheet gym={UNCONFIRMED} onClose={() => {}} />)
    const link = await screen.findByRole('link', { name: /Tell us/ })
    const href = link.getAttribute('href')!
    expect(href.startsWith('mailto:hello@boardhang.app?subject=')).toBe(true)
    expect(href).not.toContain('Rock & ')
    const query = new URLSearchParams(href.slice(href.indexOf('?') + 1))
    expect(query.get('subject')).toBe('gym-0007 Rock & Klätter')
    expect(query.get('body')).toContain('Gym: Rock & Klätter, Umeå, Sweden (gym-0007)')
  })

  it('shows a confirmed gym with its board, the correction link and its website', async () => {
    render(<GymSheet gym={AT_25} onClose={() => {}} />)
    const sheet = await screen.findByRole('dialog', { name: 'Karbin' })
    expect(sheet).toHaveTextContent('MoonBoard 2024')
    expect(sheet).toHaveTextContent('Set at 25°')
    expect(sheet).not.toHaveTextContent('Not confirmed')
    expect(sheet).not.toHaveTextContent('Reported by a climber')
    expect(sheet).not.toHaveTextContent('Hold sets')
    expect(screen.getByRole('link', { name: 'Something wrong? Tell us' })).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'example.com/karbin' })).toHaveAttribute(
      'href',
      'https://www.example.com/karbin/',
    )
  })

  it('shows a reported gym with its board, "Reported by a climber" and the correction link', async () => {
    render(<GymSheet gym={REPORTED} onClose={() => {}} />)
    const sheet = await screen.findByRole('dialog', { name: 'Klatreverket' })
    expect(sheet).toHaveTextContent('MoonBoard 2024')
    expect(sheet).toHaveTextContent('Set at 25°')
    expect(sheet).toHaveTextContent('Reported by a climber')
    expect(sheet).not.toHaveTextContent('Not confirmed')
    expect(screen.getByRole('link', { name: 'Something wrong? Tell us' })).toBeInTheDocument()
  })

  it('opens a reported gym’s board like a confirmed one', async () => {
    render(<GymSheet gym={REPORTED} onClose={() => {}} />)
    fireEvent.click(await screen.findByRole('button', { name: 'Open this board' }))
    expect(target()).toMatchObject({ to: '/board/$layoutId/catalog', params: { layoutId: '3' } })
    expect(target().search.angle).toBe(25)
  })

  it('names the hold sets when they are known, reported or confirmed, and leaves out an id the board lacks', async () => {
    const { unmount } = render(<GymSheet gym={{ ...AT_25, holdSets: [5, 7, 17] }} onClose={() => {}} />)
    expect(await screen.findByRole('dialog')).toHaveTextContent('Hold sets: Hold Set D, Hold Set F')
    expect(screen.getByRole('dialog')).not.toHaveTextContent('Hold Set A')
    unmount()
    render(<GymSheet gym={{ ...REPORTED, holdSets: [8] }} onClose={() => {}} />)
    expect(await screen.findByRole('dialog')).toHaveTextContent('Hold sets: Wooden Holds')
  })

  it('opens the board at a non-default angle with that angle', async () => {
    render(<GymSheet gym={AT_25} onClose={() => {}} />)
    fireEvent.click(await screen.findByRole('button', { name: 'Open this board' }))
    expect(target()).toMatchObject({ to: '/board/$layoutId/catalog', params: { layoutId: '3' } })
    expect(target().search.angle).toBe(25)
  })

  it('opens the board at its default angle with no angle parameter', async () => {
    render(<GymSheet gym={AT_40} onClose={() => {}} />)
    fireEvent.click(await screen.findByRole('button', { name: 'Open this board' }))
    // 0 is the route's "default angle" value; its strip middleware drops it from the URL.
    expect(target().search.angle).toBe(0)
  })

  it('leaves the store alone for a board the user has not added', async () => {
    render(<GymSheet gym={AT_25} onClose={() => {}} />)
    fireEvent.click(await screen.findByRole('button', { name: 'Open this board' }))
    expect(localStorage.length).toBe(0)
  })

  it('takes the gym’s angle as the saved angle of an added board, even after an angle edit', async () => {
    const board = boardByLayoutId(3)!
    addBoard(3)
    setAngle(3, 40)
    markAngleEdited(3) // the catalog would now restore the stored angle over a differing ?angle
    render(<GymSheet gym={AT_25} onClose={() => {}} />)
    fireEvent.click(await screen.findByRole('button', { name: 'Open this board' }))
    // Stored angle and ?angle agree, so the catalog has nothing to restore.
    expect(getAngle(board)).toBe(25)
    expect(target().search.angle).toBe(25)
  })

  it('offers no board button for a board the app does not have', async () => {
    render(<GymSheet gym={{ ...AT_25, layoutId: 99 }} onClose={() => {}} />)
    fireEvent.click(await screen.findByRole('button', { name: 'Open this board' }))
    expect(h.navigate).not.toHaveBeenCalled()
  })

  it('"I climb here" on an unconfirmed gym starts the add-board flow with that gym chosen', async () => {
    render(<GymSheet gym={UNCONFIRMED} onClose={() => {}} />)
    fireEvent.click(await screen.findByRole('button', { name: 'I climb here' }))
    expect(h.navigate).toHaveBeenCalledTimes(1)
    expect(h.navigate).toHaveBeenCalledWith({ to: '/boards/add', search: { gym: 'gym-0007' } })
    expect(localStorage.length).toBe(0) // the tap itself sends and saves nothing
  })

  it('has no "I climb here" for a reported or a confirmed gym', async () => {
    const { unmount } = render(<GymSheet gym={REPORTED} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Klatreverket' })
    expect(screen.queryByRole('button', { name: 'I climb here' })).toBeNull()
    unmount()
    render(<GymSheet gym={AT_25} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Karbin' })
    expect(screen.queryByRole('button', { name: 'I climb here' })).toBeNull()
  })

  it('has "This is not correct" on a reported and a confirmed gym, and not on an unconfirmed one', async () => {
    const { unmount } = render(<GymSheet gym={REPORTED} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Klatreverket' })
    expect(flagAction()).toBeEnabled()
    unmount()
    const confirmed = render(<GymSheet gym={AT_25} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Karbin' })
    expect(flagAction()).toBeEnabled()
    confirmed.unmount()
    render(<GymSheet gym={UNCONFIRMED} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Rock & Klätter' })
    expect(screen.queryByRole('button', { name: 'This is not correct' })).toBeNull()
  })

  it('opens the flag sheet over the gym sheet and sends nothing until "Send"', async () => {
    render(<GymSheet gym={AT_25} onClose={() => {}} />)
    await openFlagSheet()
    expect(gymDialog('Karbin')).not.toBeNull()
    expect(h.flag).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole('button', { name: 'Send' }))
    await waitFor(() => expect(h.flag).toHaveBeenCalledTimes(1))
    expect(h.flag).toHaveBeenCalledWith('gym-0002', { suggestion: { layoutId: null, angle: null }, note: '' })
  })

  it.each([
    ['sent', 'success', 'Thanks. We will check the setup listed for Karbin.'],
    ['already-sent', 'info', 'You have already told us about Karbin.'],
  ] as const)('after %s the flag sheet closes, a message shows and the action reads "Sent"', async (result, kind, line) => {
    h.flag.mockResolvedValue({ result })
    const onClose = vi.fn()
    render(<GymSheet gym={AT_25} onClose={onClose} />)
    await openFlagSheet()
    fireEvent.click(screen.getByRole('button', { name: 'Send' }))
    await waitFor(() => expect(flagDialog()).toBeNull())
    expect(toast[kind]).toHaveBeenCalledWith(line)
    expect(gymDialog('Karbin')).not.toBeNull()
    expect(onClose).not.toHaveBeenCalled()
    const sent = await screen.findByRole('button', { name: 'Sent' })
    expect(sent).toHaveAttribute('aria-disabled', 'true')
    expect(screen.queryByRole('button', { name: 'This is not correct' })).toBeNull()
    await waitFor(() => expect(sent).toHaveFocus())
    fireEvent.click(sent)
    expect(flagDialog()).toBeNull()
    expect(h.flag).toHaveBeenCalledTimes(1)
  })

  it('still reads "Sent" when the same gym is opened again, and not for another gym', async () => {
    const { unmount } = render(<GymSheet gym={AT_25} onClose={() => {}} />)
    await openFlagSheet()
    fireEvent.click(screen.getByRole('button', { name: 'Send' }))
    await screen.findByRole('button', { name: 'Sent' })
    unmount()
    const again = render(<GymSheet gym={AT_25} onClose={() => {}} />)
    expect(await screen.findByRole('button', { name: 'Sent' })).toHaveAttribute('aria-disabled', 'true')
    again.rerender(<GymSheet gym={AT_40} onClose={() => {}} />)
    expect(await screen.findByRole('button', { name: 'This is not correct' })).toBeEnabled()
    expect(screen.queryByRole('button', { name: 'Sent' })).toBeNull()
  })

  it('leaves the flag sheet open and the action as it was when the limit is reached', async () => {
    h.flag.mockResolvedValue({ result: 'limit' })
    render(<GymSheet gym={AT_25} onClose={() => {}} />)
    const flag = await openFlagSheet()
    fireEvent.click(screen.getByRole('button', { name: 'Send' }))
    await waitFor(() =>
      expect(flag).toHaveTextContent('Not sent. Too many have been sent today. Try again tomorrow.'),
    )
    expect(flagDialog()).not.toBeNull()
    fireEvent.keyDown(flag, { key: 'Escape' })
    await waitFor(() => expect(flagDialog()).toBeNull())
    expect(flagAction()).toBeEnabled()
    expect(screen.queryByRole('button', { name: 'Sent' })).toBeNull()
  })

  it('does not change the gym’s shown setup after a flag that suggests another one', async () => {
    render(<GymSheet gym={REPORTED} onClose={() => {}} />)
    await openFlagSheet()
    fireEvent.click(screen.getByRole('button', { name: 'Mini MoonBoard 2025' }))
    fireEvent.click(screen.getByRole('button', { name: '40°' }))
    fireEvent.click(screen.getByRole('button', { name: 'Send' }))
    await waitFor(() => expect(flagDialog()).toBeNull())
    expect(h.flag).toHaveBeenCalledWith('gym-0006', { suggestion: { layoutId: 7, angle: 40 }, note: '' })
    const sheet = screen.getByRole('dialog', { name: 'Klatreverket' })
    expect(sheet).toHaveTextContent('MoonBoard 2024')
    expect(sheet).toHaveTextContent('Set at 25°')
    expect(sheet).toHaveTextContent('Reported by a climber')
    expect(sheet).not.toHaveTextContent('Mini MoonBoard 2025')
    expect(localStorage.length).toBe(0)
  })

  it('Escape in the flag sheet closes it and leaves the gym sheet open', async () => {
    const onClose = vi.fn()
    render(<GymSheet gym={AT_25} onClose={onClose} />)
    const flag = await openFlagSheet()
    fireEvent.keyDown(flag, { key: 'Escape' })
    await waitFor(() => expect(flagDialog()).toBeNull())
    expect(onClose).not.toHaveBeenCalled()
    expect(gymDialog('Karbin')).not.toBeNull()
    await waitFor(() => expect(flagAction()).toHaveFocus())
  })

  it('Back closes the flag sheet and leaves the gym sheet open; a second Back closes the gym sheet', async () => {
    render(<Page gym={AT_25} />)
    await openFlagSheet()
    expect(window.history.state).toMatchObject({ gymSheet: true, gymFlag: true })
    back('gymFlag')
    await waitFor(() => expect(flagDialog()).toBeNull())
    expect(gymDialog('Karbin')).not.toBeNull()
    expect(flagAction()).toBeEnabled()
    back('gymSheet')
    await waitFor(() => expect(gymDialog('Karbin')).toBeNull())
  })

  it('asks to close when the sheet is dismissed', async () => {
    const onClose = vi.fn()
    render(<GymSheet gym={UNCONFIRMED} onClose={onClose} />)
    const sheet = await screen.findByRole('dialog')
    fireEvent.keyDown(sheet, { key: 'Escape' })
    expect(onClose).toHaveBeenCalled()
  })
})
