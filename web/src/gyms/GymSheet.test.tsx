import { useState } from 'react'
import { act, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useHistoryBackClose } from '../beta/useHistoryBackClose'
import { addBoard, getAngle, setAngle } from '../board/boardStore'
import { BOARDS, boardByLayoutId } from '../board/boards'
import { markAngleEdited, resetAngleEdited } from '../boards/angleEdited'
import type { Gym, GymBoard } from './gymsStore'

const h = vi.hoisted(() => ({
  navigate: vi.fn(),
  flag: vi.fn(async (): Promise<{ result: string }> => ({ result: 'sent' })),
  // What `useAuth()` gives the sheet. A test changes it with `setAuth`.
  auth: { status: 'signedOut', isRestoring: false } as { status: string; isRestoring: boolean },
  authListeners: new Set<() => void>(),
}))

/** Change what `useAuth()` gives, as a sign-in or a finished restore does. */
function setAuth(next: { status: string; isRestoring?: boolean }) {
  h.auth = { isRestoring: false, ...next }
  act(() => h.authListeners.forEach((listener) => listener()))
}
const SIGNED_IN = { status: 'signedInWithProfile' }

// The app's sign-in state, as a store a test can change while the sheet is mounted.
vi.mock('../auth/AuthProvider', async () => {
  const { useSyncExternalStore } = await import('react')
  const subscribe = (listener: () => void) => {
    h.authListeners.add(listener)
    return () => h.authListeners.delete(listener)
  }
  return { useAuth: () => useSyncExternalStore(subscribe, () => h.auth) }
})

// The sign-in dialog, cut down to what the sheet relies on: it is a dialog with the given
// title, it can be dismissed, and it closes itself once the session lands.
vi.mock('../auth/SignInDialog', async () => {
  const { useEffect } = await import('react')
  const { useAuth } = (await import('../auth/AuthProvider')) as unknown as { useAuth: () => { status: string } }
  return {
    SignInDialog: ({ open, onOpenChange, title }: { open: boolean; onOpenChange: (open: boolean) => void; title: string }) => {
      const { status } = useAuth()
      useEffect(() => {
        if (open && status !== 'signedOut') onOpenChange(false)
      }, [open, status, onOpenChange])
      return open ? (
        <div role="dialog" aria-label={title}>
          <button type="button" onClick={() => onOpenChange(false)}>
            Not now
          </button>
        </div>
      ) : null
    },
  }
})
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

/** A MoonBoard 2024 at an angle, as a gym lists it. */
function b24(angle: number, over: Partial<GymBoard> = {}): GymBoard {
  return { layoutId: 3, angle, boardName: 'MoonBoard 2024', ...over }
}

const UNCONFIRMED: Gym = { id: 'gym-0007', name: 'Rock & Klätter', city: 'Umeå', country: 'Sweden', lat: 63.8, lng: 20.3 }
const AT_25: Gym = {
  id: 'gym-0002',
  name: 'Karbin',
  city: 'Stockholm',
  country: 'Sweden',
  lat: 59.34,
  lng: 18.05,
  website: 'https://www.example.com/karbin/',
  boards: [b24(25)],
}
const AT_40: Gym = { ...AT_25, id: 'gym-0005', name: 'The School Room', boards: [b24(40)], website: undefined }
const REPORTED: Gym = {
  ...AT_25,
  id: 'gym-0006',
  name: 'Klatreverket',
  state: 'reported',
  boards: [b24(25, { state: 'reported' })],
  website: undefined,
}
/** A board from a later version of the app: this one does not have it. */
const UNKNOWN_BOARD: Gym = { ...AT_25, boards: [{ layoutId: 99, angle: 25, boardName: 'MoonBoard 2031' }] }
/** Two boards: the first a climber's report with known hold sets, the second confirmed. */
const TWO: Gym = {
  id: 'gym-0334',
  name: 'Blocschokolade',
  city: 'Trier',
  country: 'Germany',
  lat: 49.75,
  lng: 6.64,
  led: true,
  boards: [
    { layoutId: 4, angle: 25, boardName: 'MoonBoard Masters 2017', holdSets: [11, 12], state: 'reported' },
    { layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019' },
  ],
}
/** One wall that tilts: the same board at two angles. */
const TILT: Gym = { ...AT_25, id: 'gym-0010', name: 'Kipphalle', website: undefined, boards: [b24(40), b24(25)] }

beforeEach(() => {
  h.navigate.mockClear()
  h.auth = { status: 'signedOut', isRestoring: false }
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

// The flag sheet opens on a question; each answer is a step with its own title.
const FLAG_TITLE = 'What is wrong?'
const FLAG_TITLES = /^(What is wrong\?|Which board does it have\?|The board is gone or the gym is closed|Something else)$/
const WRONG_BOARD = 'The board or the angle is wrong'
const SOMETHING_ELSE = 'Something else'
const FLAG_ACTION = 'Something not right? Tell us'
const FLAG_SENT = 'Thanks, sent'
const flagAction = () => screen.getByRole('button', { name: FLAG_ACTION, hidden: true })
/** The hold sets drawn on the board's picture, by id. */
const drawnHoldSets = () => [...document.querySelectorAll('[data-holdset]')].map((el) => Number(el.getAttribute('data-holdset')))
const flagDialog = () => screen.queryByRole('dialog', { name: FLAG_TITLES })
const gymDialog = (name: string) => screen.queryByRole('dialog', { name, hidden: true })

const FLAG_NOTE = 'The lights are out'

/** Open the flag sheet and answer its question, which shows the step with "Send". Under
 *  "Something else" a note is written too: a flag that says nothing cannot be sent. */
async function openFlagSheet(answer = SOMETHING_ELSE) {
  fireEvent.click(await screen.findByRole('button', { name: FLAG_ACTION }))
  const sheet = await screen.findByRole('dialog', { name: FLAG_TITLE })
  fireEvent.click(screen.getByRole('button', { name: answer }))
  await screen.findByRole('button', { name: 'Send' })
  if (answer === SOMETHING_ELSE) fireEvent.change(screen.getByRole('textbox'), { target: { value: FLAG_NOTE } })
  return sheet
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

  it('passes on the list’s LED flag in the board box: yes, no as "not listed", and nothing when not known', async () => {
    const yes = render(<GymSheet gym={{ ...AT_25, led: true }} onClose={() => {}} />)
    const lit = await screen.findByRole('dialog')
    expect(lit).toHaveTextContent('LED lights')
    expect(lit).not.toHaveTextContent('No LED lights listed')
    expect(lit).not.toHaveTextContent('according to the public list')
    yes.unmount()
    const no = render(<GymSheet gym={{ ...AT_25, led: false }} onClose={() => {}} />)
    expect(await screen.findByRole('dialog')).toHaveTextContent('No LED lights listed')
    no.unmount()
    render(<GymSheet gym={AT_25} onClose={() => {}} />)
    expect(await screen.findByRole('dialog')).not.toHaveTextContent('LED')
  })

  it('says nothing about LED for a gym with no board, whatever the list says', async () => {
    const { unmount } = render(<GymSheet gym={{ ...UNCONFIRMED, led: true }} onClose={() => {}} />)
    expect(await screen.findByRole('dialog')).not.toHaveTextContent('LED')
    unmount()
    render(<GymSheet gym={{ ...UNCONFIRMED, led: false }} onClose={() => {}} />)
    expect(await screen.findByRole('dialog')).not.toHaveTextContent('LED')
  })

  it('pictures the board with all its hold sets, or only the gym’s when they are known', async () => {
    const all = boardByLayoutId(3)!.holdSets.map((s) => s.id).sort((a, b) => a - b)
    const unknown = render(<GymSheet gym={AT_25} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Karbin' })
    expect(drawnHoldSets().sort((a, b) => a - b)).toEqual(all)
    unknown.unmount()
    const known = render(<GymSheet gym={{ ...AT_25, boards: [b24(25, { holdSets: [5, 7] })] }} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Karbin' })
    expect(drawnHoldSets().sort((a, b) => a - b)).toEqual([5, 7])
    expect(all.length).toBeGreaterThan(2)
    known.unmount()
    // No picture without a board: an unconfirmed gym, or a board the app does not have.
    const none = render(<GymSheet gym={UNCONFIRMED} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Rock & Klätter' })
    expect(drawnHoldSets()).toEqual([])
    none.unmount()
    render(<GymSheet gym={UNKNOWN_BOARD} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Karbin' })
    expect(drawnHoldSets()).toEqual([])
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

  it('shows a confirmed gym with its board, the correction action and its website, and no email line', async () => {
    render(<GymSheet gym={AT_25} onClose={() => {}} />)
    const sheet = await screen.findByRole('dialog', { name: 'Karbin' })
    expect(sheet).toHaveTextContent('MoonBoard 2024')
    expect(sheet).toHaveTextContent('Set at 25°')
    expect(sheet).not.toHaveTextContent('Not confirmed')
    expect(sheet).not.toHaveTextContent('Reported by a climber')
    expect(sheet).not.toHaveTextContent('Hold sets')
    expect(flagAction()).toBeEnabled()
    expect(screen.getByRole('link', { name: 'example.com/karbin' })).toHaveAttribute(
      'href',
      'https://www.example.com/karbin/',
    )
    // The flag action stands in for the email line: the website is the only link.
    expect(screen.getAllByRole('link')).toHaveLength(1)
    expect(sheet).not.toHaveTextContent('or write to')
  })

  it('links the gym’s Instagram profile under its website', async () => {
    render(<GymSheet gym={{ ...AT_25, instagram: 'blocschmiede' }} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Karbin' })
    const profile = screen.getByRole('link', { name: '@blocschmiede' })
    expect(profile).toHaveAttribute('href', 'https://www.instagram.com/blocschmiede/')
    expect(profile).toHaveAttribute('target', '_blank')
    expect(profile).toHaveAttribute('rel', 'noreferrer')
    // Under the website link.
    const links = screen.getAllByRole('link')
    expect(links.map((l) => l.textContent)).toEqual(['example.com/karbin', '@blocschmiede'])
  })

  it('links the profile of a gym with a handle and no website', async () => {
    render(<GymSheet gym={{ ...AT_40, instagram: 'school_room' }} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'The School Room' })
    expect(screen.getByRole('link', { name: '@school_room' })).toHaveAttribute(
      'href',
      'https://www.instagram.com/school_room/',
    )
    expect(screen.getAllByRole('link')).toHaveLength(1)
  })

  it.each(['x/../evil', '@name', 'Name', 'name\n', '..', ''])(
    'shows no Instagram link for a handle of %j, and the rest of the sheet',
    async (handle) => {
      render(<GymSheet gym={{ ...AT_25, instagram: handle }} onClose={() => {}} />)
      const sheet = await screen.findByRole('dialog', { name: 'Karbin' })
      expect(sheet).toHaveTextContent('MoonBoard 2024')
      expect(screen.getAllByRole('link').map((l) => l.textContent)).toEqual(['example.com/karbin'])
      expect(sheet).not.toHaveTextContent('@')
    },
  )

  it('shows a reported gym with its board, "Reported by a climber" and the correction action', async () => {
    render(<GymSheet gym={REPORTED} onClose={() => {}} />)
    const sheet = await screen.findByRole('dialog', { name: 'Klatreverket' })
    expect(sheet).toHaveTextContent('MoonBoard 2024')
    expect(sheet).toHaveTextContent('Set at 25°')
    expect(sheet).toHaveTextContent('Reported by a climber')
    expect(sheet).not.toHaveTextContent('Not confirmed')
    expect(flagAction()).toBeEnabled()
    expect(screen.queryByRole('link')).toBeNull()
    expect(sheet).not.toHaveTextContent('or write to')
  })

  it('opens a reported gym’s board like a confirmed one', async () => {
    render(<GymSheet gym={REPORTED} onClose={() => {}} />)
    fireEvent.click(await screen.findByRole('button', { name: 'Open this board' }))
    expect(target()).toMatchObject({ to: '/board/$layoutId/catalog', params: { layoutId: '3' } })
    expect(target().search.angle).toBe(25)
  })

  it('names the hold sets when they are known, reported or confirmed, and leaves out an id the board lacks', async () => {
    const { unmount } = render(
      <GymSheet gym={{ ...AT_25, boards: [b24(25, { holdSets: [5, 7, 17] })] }} onClose={() => {}} />,
    )
    expect(await screen.findByRole('dialog')).toHaveTextContent('Hold sets: Hold Set D, Hold Set F')
    expect(screen.getByRole('dialog')).not.toHaveTextContent('Hold Set A')
    unmount()
    render(<GymSheet gym={{ ...REPORTED, boards: [b24(25, { holdSets: [8], state: 'reported' })] }} onClose={() => {}} />)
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
    render(<GymSheet gym={UNKNOWN_BOARD} onClose={() => {}} />)
    fireEvent.click(await screen.findByRole('button', { name: 'Open this board' }))
    expect(h.navigate).not.toHaveBeenCalled()
  })

  describe('with several boards', () => {
    const openButtons = () => screen.getAllByRole('button', { name: /^Open this board/ })

    it('shows every board in a box of its own, with "Reported by a climber" on the reported one', async () => {
      render(<GymSheet gym={TWO} onClose={() => {}} />)
      const sheet = await screen.findByRole('dialog', { name: 'Blocschokolade' })
      const boxes = [...sheet.querySelectorAll('.rounded-xl.border')].map((box) => box.textContent)
      expect(boxes).toHaveLength(2)
      expect(boxes[0]).toContain('MoonBoard Masters 2017')
      expect(boxes[0]).toContain('Set at 25°')
      expect(boxes[0]).toContain('Hold sets: Hold Set A, Hold Set B')
      expect(boxes[0]).toContain('Reported by a climber')
      expect(boxes[1]).toContain('MoonBoard Masters 2019')
      expect(boxes[1]).toContain('Set at 40°')
      expect(boxes[1]).not.toContain('Reported by a climber')
      expect(boxes[1]).not.toContain('Hold sets')
      expect(sheet).not.toHaveTextContent('Not confirmed')
    })

    it('pictures each board with its own hold sets', async () => {
      render(<GymSheet gym={TWO} onClose={() => {}} />)
      await screen.findByRole('dialog', { name: 'Blocschokolade' })
      const all2019 = boardByLayoutId(5)!.holdSets.map((s) => s.id)
      expect(drawnHoldSets().sort((a, b) => a - b)).toEqual([11, 12, ...all2019].sort((a, b) => a - b))
    })

    it('has "Open this board" on each, which opens that board at that angle', async () => {
      render(<GymSheet gym={TWO} onClose={() => {}} />)
      await screen.findByRole('dialog', { name: 'Blocschokolade' })
      expect(openButtons().map((b) => b.getAttribute('aria-label'))).toEqual([
        'Open this board: MoonBoard Masters 2017 at 25°',
        'Open this board: MoonBoard Masters 2019 at 40°',
      ])
      expect(openButtons().map((b) => b.textContent)).toEqual(['Open this board', 'Open this board'])
      fireEvent.click(openButtons()[0])
      expect(target()).toMatchObject({ to: '/board/$layoutId/catalog', params: { layoutId: '4' } })
      expect(target().search.angle).toBe(25)
      fireEvent.click(openButtons()[1])
      expect(target()).toMatchObject({ to: '/board/$layoutId/catalog', params: { layoutId: '5' } })
      // 40° is that board's default angle: no angle parameter.
      expect(target().search.angle).toBe(0)
      expect(h.navigate).toHaveBeenCalledTimes(2)
    })

    it('opens one board type at the angle of the box that was tapped', async () => {
      addBoard(3)
      render(<GymSheet gym={TILT} onClose={() => {}} />)
      await screen.findByRole('dialog', { name: 'Kipphalle' })
      fireEvent.click(screen.getByRole('button', { name: 'Open this board: MoonBoard 2024 at 25°' }))
      expect(target().search.angle).toBe(25)
      expect(getAngle(boardByLayoutId(3)!)).toBe(25)
      fireEvent.click(screen.getByRole('button', { name: 'Open this board: MoonBoard 2024 at 40°' }))
      expect(target().search.angle).toBe(0)
      expect(getAngle(boardByLayoutId(3)!)).toBe(40)
    })

    it('shows the LED badge and "Something not right? Tell us" once', async () => {
      const { unmount } = render(<GymSheet gym={TWO} onClose={() => {}} />)
      const sheet = await screen.findByRole('dialog', { name: 'Blocschokolade' })
      expect(sheet.textContent?.match(/LED lights/g)).toHaveLength(1)
      // The badge is the gym's, so it is outside the boxes.
      expect([...sheet.querySelectorAll('.rounded-xl.border')].some((box) => box.textContent?.includes('LED'))).toBe(false)
      expect(screen.getAllByRole('button', { name: FLAG_ACTION })).toHaveLength(1)
      expect(screen.queryByRole('button', { name: 'I climb here' })).toBeNull()
      expect(sheet).not.toHaveTextContent('or write to')
      unmount()
      render(<GymSheet gym={{ ...TWO, led: false }} onClose={() => {}} />)
      const unlit = await screen.findByRole('dialog', { name: 'Blocschokolade' })
      expect(unlit.textContent?.match(/No LED lights listed/g)).toHaveLength(1)
    })

    it('says nothing about LED when the list does not', async () => {
      render(<GymSheet gym={TILT} onClose={() => {}} />)
      expect(await screen.findByRole('dialog', { name: 'Kipphalle' })).not.toHaveTextContent('LED')
    })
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

  it('has "Something not right? Tell us" under "Open this board" on a reported and a confirmed gym, and not on an unconfirmed one', async () => {
    const { unmount } = render(<GymSheet gym={REPORTED} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Klatreverket' })
    expect(flagAction()).toBeEnabled()
    unmount()
    const confirmed = render(<GymSheet gym={AT_25} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Karbin' })
    expect(flagAction()).toBeEnabled()
    const openBoard = screen.getByRole('button', { name: 'Open this board' })
    expect(openBoard.compareDocumentPosition(flagAction()) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    confirmed.unmount()
    render(<GymSheet gym={UNCONFIRMED} onClose={() => {}} />)
    await screen.findByRole('dialog', { name: 'Rock & Klätter' })
    expect(screen.queryByRole('button', { name: FLAG_ACTION })).toBeNull()
    expect(screen.queryByRole('button', { name: /Tell us/ })).toBeNull()
  })

  describe('"Another board here? Add it"', () => {
    const ADD_ACTION = 'Another board here? Add it'
    const ADD_TITLE = 'Which board is also here?'
    const SIGN_IN_TITLE = 'Sign in to add a board'
    const addAction = () => screen.queryByRole('button', { name: ADD_ACTION, hidden: true })
    const addSheet = () => screen.queryByRole('dialog', { name: ADD_TITLE })
    const signIn = () => screen.queryByRole('dialog', { name: SIGN_IN_TITLE })
    /** Every board type there is, each listed once. */
    const EVERY_TYPE: Gym = {
      ...AT_25,
      id: 'gym-0600',
      name: 'Alle Wände',
      boards: [...BOARDS]
        .sort((a, b) => a.layoutId - b.layoutId)
        .map((b) => ({ layoutId: b.layoutId, angle: b.angles[0], boardName: b.name })),
    }

    it('is on the sheet of a gym that lists a board, reported or confirmed, between the boards and "Tell us"', async () => {
      const reported = render(<GymSheet gym={REPORTED} onClose={() => {}} />)
      await screen.findByRole('dialog', { name: 'Klatreverket' })
      expect(addAction()).toBeEnabled()
      reported.unmount()
      render(<GymSheet gym={TWO} onClose={() => {}} />)
      await screen.findByRole('dialog', { name: 'Blocschokolade' })
      expect(screen.getAllByRole('button', { name: ADD_ACTION })).toHaveLength(1)
      const lastBoard = screen.getByRole('button', { name: 'Open this board: MoonBoard Masters 2019 at 40°' })
      expect(lastBoard.compareDocumentPosition(addAction()!) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
      expect(addAction()!.compareDocumentPosition(flagAction()) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    })

    it('is absent on a gym with no board, which has "I climb here" for this', async () => {
      render(<GymSheet gym={UNCONFIRMED} onClose={() => {}} />)
      await screen.findByRole('dialog', { name: 'Rock & Klätter' })
      expect(addAction()).toBeNull()
      expect(screen.getByRole('button', { name: 'I climb here' })).toBeInTheDocument()
    })

    it('is absent on a gym with every board type listed', async () => {
      expect(EVERY_TYPE.boards).toHaveLength(BOARDS.length)
      render(<GymSheet gym={EVERY_TYPE} onClose={() => {}} />)
      await screen.findByRole('dialog', { name: 'Alle Wände' })
      expect(addAction()).toBeNull()
      expect(flagAction()).toBeEnabled()
    })

    it('is there for a gym that has one type at both angles and lacks the others', async () => {
      render(<GymSheet gym={TILT} onClose={() => {}} />)
      await screen.findByRole('dialog', { name: 'Kipphalle' })
      expect(addAction()).toBeEnabled()
    })

    it('signed in: opens the sheet that asks which board', async () => {
      setAuth(SIGNED_IN)
      render(<GymSheet gym={AT_25} onClose={() => {}} />)
      fireEvent.click(await screen.findByRole('button', { name: ADD_ACTION }))
      expect(await screen.findByRole('dialog', { name: ADD_TITLE })).toHaveTextContent('Listed now: MoonBoard 2024 at 25°')
      expect(signIn()).toBeNull()
      expect(gymDialog('Karbin')).not.toBeNull()
    })

    it('signed out: opens sign-in first, and goes on to the sheet when the session lands', async () => {
      render(<GymSheet gym={AT_25} onClose={() => {}} />)
      fireEvent.click(await screen.findByRole('button', { name: ADD_ACTION }))
      expect(await screen.findByRole('dialog', { name: SIGN_IN_TITLE })).toBeInTheDocument()
      expect(addSheet()).toBeNull()

      setAuth(SIGNED_IN)
      expect(await screen.findByRole('dialog', { name: ADD_TITLE })).toBeInTheDocument()
      await waitFor(() => expect(signIn()).toBeNull())
    })

    it('signed out: a sign-in that is dismissed opens nothing, also when the climber signs in later', async () => {
      render(<GymSheet gym={AT_25} onClose={() => {}} />)
      fireEvent.click(await screen.findByRole('button', { name: ADD_ACTION }))
      await screen.findByRole('dialog', { name: SIGN_IN_TITLE })
      fireEvent.click(screen.getByRole('button', { name: 'Not now' }))
      expect(signIn()).toBeNull()
      expect(addSheet()).toBeNull()

      setAuth(SIGNED_IN) // from the header, say: not for this
      await act(async () => {})
      expect(addSheet()).toBeNull()
      // The action itself still works.
      fireEvent.click(addAction()!)
      expect(await screen.findByRole('dialog', { name: ADD_TITLE })).toBeInTheDocument()
    })

    it('a tap while the session is being restored waits: signed in opens the sheet with no sign-in', async () => {
      h.auth = { status: 'signedOut', isRestoring: true }
      render(<GymSheet gym={AT_25} onClose={() => {}} />)
      fireEvent.click(await screen.findByRole('button', { name: ADD_ACTION }))
      await act(async () => {})
      expect(signIn()).toBeNull()
      expect(addSheet()).toBeNull()

      setAuth(SIGNED_IN)
      expect(await screen.findByRole('dialog', { name: ADD_TITLE })).toBeInTheDocument()
      expect(signIn()).toBeNull()
    })

    it('a tap while the session is being restored waits: signed out opens sign-in, once', async () => {
      h.auth = { status: 'signedOut', isRestoring: true }
      render(<GymSheet gym={AT_25} onClose={() => {}} />)
      fireEvent.click(await screen.findByRole('button', { name: ADD_ACTION }))
      setAuth({ status: 'signedOut' })
      expect(await screen.findByRole('dialog', { name: SIGN_IN_TITLE })).toBeInTheDocument()
      expect(addSheet()).toBeNull()
      // Dismissed, it stays away.
      fireEvent.click(screen.getByRole('button', { name: 'Not now' }))
      await act(async () => {})
      expect(signIn()).toBeNull()
      expect(addSheet()).toBeNull()
    })

    it('Back closes the sheet that asks which board and leaves the gym sheet open', async () => {
      setAuth(SIGNED_IN)
      const onClose = vi.fn()
      render(<GymSheet gym={AT_25} onClose={onClose} />)
      fireEvent.click(await screen.findByRole('button', { name: ADD_ACTION }))
      await screen.findByRole('dialog', { name: ADD_TITLE })
      expect(window.history.state).toMatchObject({ gymAddBoard: true })
      act(() => {
        // jsdom's history traversal is async; replace+dispatch models the browser's Back.
        window.history.replaceState({ ...window.history.state, gymAddBoard: undefined }, '')
        window.dispatchEvent(new PopStateEvent('popstate'))
      })
      await waitFor(() => expect(addSheet()).toBeNull())
      expect(gymDialog('Karbin')).not.toBeNull()
      expect(onClose).not.toHaveBeenCalled()
      await waitFor(() => expect(addAction()).toHaveFocus())
    })

    it('Escape closes it too, and leaves the gym sheet open', async () => {
      setAuth(SIGNED_IN)
      const onClose = vi.fn()
      render(<GymSheet gym={AT_25} onClose={onClose} />)
      fireEvent.click(await screen.findByRole('button', { name: ADD_ACTION }))
      fireEvent.keyDown(await screen.findByRole('dialog', { name: ADD_TITLE }), { key: 'Escape' })
      await waitFor(() => expect(addSheet()).toBeNull())
      expect(gymDialog('Karbin')).not.toBeNull()
      expect(onClose).not.toHaveBeenCalled()
    })
  })

  it('opens the flag sheet over the gym sheet and sends nothing until "Send"', async () => {
    render(<GymSheet gym={AT_25} onClose={() => {}} />)
    const flag = await openFlagSheet()
    expect(flag).toHaveTextContent('Listed now: MoonBoard 2024 at 25°')
    expect(gymDialog('Karbin')).not.toBeNull()
    expect(h.flag).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole('button', { name: 'Send' }))
    await waitFor(() => expect(h.flag).toHaveBeenCalledTimes(1))
    expect(h.flag).toHaveBeenCalledWith('gym-0002', {
      suggestion: { layoutId: null, angle: null },
      note: FLAG_NOTE,
      about: null,
    })
  })

  it.each([
    ['sent', 'success', "Thanks. We'll check Karbin."],
    ['already-sent', 'info', 'You have already told us about Karbin.'],
  ] as const)('after %s the flag sheet closes, a message shows and the action reads "Thanks, sent"', async (result, kind, line) => {
    h.flag.mockResolvedValue({ result })
    const onClose = vi.fn()
    render(<GymSheet gym={AT_25} onClose={onClose} />)
    await openFlagSheet()
    fireEvent.click(screen.getByRole('button', { name: 'Send' }))
    await waitFor(() => expect(flagDialog()).toBeNull())
    expect(toast[kind]).toHaveBeenCalledWith(line)
    expect(gymDialog('Karbin')).not.toBeNull()
    expect(onClose).not.toHaveBeenCalled()
    const sent = await screen.findByRole('button', { name: FLAG_SENT })
    expect(sent).toHaveAttribute('aria-disabled', 'true')
    expect(screen.queryByRole('button', { name: FLAG_ACTION })).toBeNull()
    await waitFor(() => expect(sent).toHaveFocus())
    fireEvent.click(sent)
    expect(flagDialog()).toBeNull()
    expect(h.flag).toHaveBeenCalledTimes(1)
  })

  it('still reads "Thanks, sent" when the same gym is opened again, and not for another gym', async () => {
    const { unmount } = render(<GymSheet gym={AT_25} onClose={() => {}} />)
    await openFlagSheet()
    fireEvent.click(screen.getByRole('button', { name: 'Send' }))
    await screen.findByRole('button', { name: FLAG_SENT })
    unmount()
    const again = render(<GymSheet gym={AT_25} onClose={() => {}} />)
    expect(await screen.findByRole('button', { name: FLAG_SENT })).toHaveAttribute('aria-disabled', 'true')
    again.rerender(<GymSheet gym={AT_40} onClose={() => {}} />)
    expect(await screen.findByRole('button', { name: FLAG_ACTION })).toBeEnabled()
    expect(screen.queryByRole('button', { name: FLAG_SENT })).toBeNull()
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
    expect(screen.queryByRole('button', { name: FLAG_SENT })).toBeNull()
  })

  it('does not change the gym’s shown setup after a flag that suggests another one', async () => {
    render(<GymSheet gym={REPORTED} onClose={() => {}} />)
    await openFlagSheet(WRONG_BOARD)
    // A Mini has one angle, so choosing the board chooses it.
    fireEvent.click(screen.getByRole('button', { name: 'Mini MoonBoard 2025' }))
    fireEvent.click(screen.getByRole('button', { name: 'Send' }))
    await waitFor(() => expect(flagDialog()).toBeNull())
    // The flag is about the gym's one board.
    expect(h.flag).toHaveBeenCalledWith('gym-0006', {
      suggestion: { layoutId: 7, angle: 40 },
      note: '',
      about: { layoutId: 3, angle: 25 },
    })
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
