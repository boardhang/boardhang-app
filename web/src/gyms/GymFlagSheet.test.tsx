import { useRef, useState } from 'react'
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { toast } from 'sonner'
import { GYM_REPORTS_DEV_KEY, hasFlaggedGym, resetFlaggedGyms } from './gymReports'
import type { Gym } from './gymsStore'

// ── The fake Supabase client ───────────────────────────────────────────────────────────
// Every test here goes through the real gymReports module; only the client under it is
// faked. `answer` is what `flag_gym_setup` returns as `data`. With `hold` set, a call
// waits until the test lets it go.
const h = vi.hoisted(() => ({
  answer: { result: 'sent' } as unknown,
  hold: null as Promise<void> | null,
  rpc: [] as { fn: string; args: Record<string, unknown> }[],
}))

vi.mock('../supabase/client', () => ({
  supabase: {
    // As supabase-js has it: `rpc(…)` is a builder, sent once it is awaited.
    rpc: (fn: string, args: Record<string, unknown>) => ({
      abortSignal: async () => {
        h.rpc.push({ fn, args })
        if (h.hold) await h.hold
        return { data: h.answer, error: null }
      },
    }),
  },
  isConfigured: true,
}))

vi.mock('sonner', () => ({
  toast: { success: vi.fn(), info: vi.fn(), error: vi.fn() },
}))

import { GymFlagSheet } from './GymFlagSheet'

const KARBIN: Gym = {
  id: 'gym-0002',
  name: 'Karbin',
  city: 'Stockholm',
  country: 'Sweden',
  lat: 59.34,
  lng: 18.05,
  boards: [{ layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' }],
}

// history.back() is mocked: jsdom's real traversal is async and would fire stray popstates
// into later tests (see useHistoryBackClose.test.ts).
beforeEach(() => {
  localStorage.clear()
  localStorage.setItem(GYM_REPORTS_DEV_KEY, '1') // sending is off outside production without it
  resetFlaggedGyms()
  h.answer = { result: 'sent' }
  h.hold = null
  h.rpc = []
  vi.mocked(toast.success).mockClear()
  vi.mocked(toast.info).mockClear()
  vi.mocked(toast.error).mockClear()
  vi.spyOn(window.history, 'back').mockImplementation(() => {})
})
afterEach(() => {
  vi.restoreAllMocks()
  window.history.replaceState({}, '')
})

// A Mini has one angle, and a gym with no board is what a flag can meet after a change.
const MINI: Gym = {
  ...KARBIN,
  id: 'gym-0008',
  name: 'Blocket',
  boards: [{ layoutId: 7, angle: 40, boardName: 'Mini MoonBoard 2025' }],
}
const NO_BOARD: Gym = { id: 'gym-0009', name: 'Väggen', city: 'Lund', country: 'Sweden', lat: 55.7, lng: 13.19 }
// Two boards, the first a climber's report. And a gym whose second board is a Mini.
const TWO: Gym = {
  ...KARBIN,
  id: 'gym-0334',
  name: 'Blocschokolade',
  boards: [
    { layoutId: 4, angle: 25, boardName: 'MoonBoard Masters 2017', state: 'reported' },
    { layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019' },
  ],
}
const WITH_MINI: Gym = {
  ...KARBIN,
  id: 'gym-0400',
  name: 'Kletterhalle',
  boards: [
    { layoutId: 3, angle: 40, boardName: 'MoonBoard 2024' },
    { layoutId: 7, angle: 40, boardName: 'Mini MoonBoard 2025' },
  ],
}

/** The flag sheet behind its action, as the gym sheet mounts it. */
function Harness({ gym = KARBIN, onSent = () => {} }: { gym?: Gym; onSent?: () => void }) {
  const [open, setOpen] = useState(false)
  const action = useRef<HTMLButtonElement>(null)
  return (
    <>
      <button ref={action} type="button" onClick={() => setOpen(true)}>
        Something not right? Tell us
      </button>
      <GymFlagSheet gym={gym} open={open} onOpenChange={setOpen} onSent={onSent} returnFocusTo={action} />
    </>
  )
}

const QUESTION = 'What is wrong?'
/** Each answer to the question: the words on its row, and the title of its step. */
const STEPS = {
  setup: { row: 'The board or the angle is wrong', title: 'Which board does it have?' },
  gone: { row: 'The board is gone or the gym is closed', title: 'The board is gone or the gym is closed' },
  other: { row: 'Something else', title: 'Something else' },
} as const
type Step = keyof typeof STEPS

const action = () => screen.getByRole('button', { name: 'Something not right? Tell us', hidden: true })
const dialog = () => screen.queryByRole('dialog')
const row = (step: Step) => screen.getByRole('button', { name: STEPS[step].row })
const back = () => screen.getByRole('button', { name: 'Back' })

/** Open the sheet: it shows the question. */
async function openSheet(props: Parameters<typeof Harness>[0] = {}) {
  render(<Harness {...props} />)
  fireEvent.click(action())
  return within(await screen.findByRole('dialog', { name: QUESTION }))
}

/** Answer the question that is showing. */
async function answer(step: Step) {
  fireEvent.click(row(step))
  return within(await screen.findByRole('dialog', { name: STEPS[step].title }))
}

/** Open the sheet and answer the question. */
async function openStep(step: Step, props: Parameters<typeof Harness>[0] = {}) {
  await openSheet(props)
  return answer(step)
}

/** Open the sheet on "Something else" with a note written: a flag that can be sent. */
async function openReady(props: Parameters<typeof Harness>[0] = {}) {
  const sheet = await openStep('other', props)
  fireEvent.change(screen.getByRole('textbox'), { target: { value: READY_NOTE } })
  return sheet
}

/** Close the sheet from its own controls and open it again: the next visit. */
async function reopen() {
  fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
  await waitFor(() => expect(dialog()).toBeNull())
  fireEvent.click(action())
  return within(await screen.findByRole('dialog', { name: QUESTION }))
}

const boards = () => within(screen.getByRole('group', { name: 'The right board' }))
const angles = () => within(screen.getByRole('group', { name: 'The right angle' }))
const board = (name: string) => boards().getByRole('button', { name })
const angle = (name: string) => angles().getByRole('button', { name })
const pressedBoards = () =>
  boards()
    .getAllByRole('button')
    .filter((b) => b.getAttribute('aria-pressed') === 'true')
    .map((b) => b.getAttribute('aria-label'))
const pressedAngles = () =>
  angles()
    .getAllByRole('button')
    .filter((b) => b.getAttribute('aria-pressed') === 'true')
    .map((b) => b.getAttribute('aria-label'))
const note = () => screen.getByRole('textbox')
const send = () => screen.getByRole('button', { name: /^Send/ })
const sentArgs = () => h.rpc.at(-1)!.args

const READY_NOTE = 'The lights are out'
/** The step that asks which of a gym's boards a flag is about. */
const WHICH = 'Which board?'
const M17 = 'MoonBoard Masters 2017 at 25°'
const M19 = 'MoonBoard Masters 2019 at 40°'
const WHOLE_GYM = 'The whole gym'
/** What the call says the flag is about: a board's type and angle, or nothing. */
const sentAbout = () => [sentArgs().p_about_layout_id, sentArgs().p_about_angle]
const NEEDS_ANGLE = 'Choose the angle to send.'
const NEEDS_BOARD_OR_NOTE = 'Choose a board or write a note to send.'
const NEEDS_NOTE = 'Write a note to send.'
const SAME_AS_LISTED = 'That is what is listed now. Choose another board or angle.'

describe('the question', () => {
  it('opens on "What is wrong?" with what is listed and three answers, and nothing to send yet', async () => {
    const sheet = await openSheet()
    expect(screen.getByRole('dialog')).toHaveTextContent('Listed now: MoonBoard 2024 at 25°')
    expect(sheet.getAllByRole('button').map((b) => b.textContent)).toEqual([
      'The board or the angle is wrong',
      'The board is gone or the gym is closed',
      'Something else',
    ])
    expect(sheet.queryByRole('button', { name: /^Send/ })).toBeNull()
    expect(sheet.queryByRole('button', { name: 'Back' })).toBeNull()
    expect(sheet.queryByRole('textbox')).toBeNull()
    expect(sheet.queryByRole('group')).toBeNull()
    expect(h.rpc).toHaveLength(0)
  })

  it('says so when the gym has no board listed', async () => {
    await openSheet({ gym: NO_BOARD })
    expect(screen.getByRole('dialog')).toHaveTextContent('Väggen has no board listed.')
    expect(screen.getByRole('dialog')).not.toHaveTextContent('Listed now')
  })

  it.each(['setup', 'gone', 'other'] as const)('the "%s" answer shows its step, with "Back" and focus on the new title', async (step) => {
    await openStep(step)
    const title = screen.getByRole('heading', { name: STEPS[step].title })
    await waitFor(() => expect(title).toHaveFocus())
    // What is listed stays in sight on every step.
    expect(screen.getByRole('dialog')).toHaveTextContent('Listed now: MoonBoard 2024 at 25°')
    expect(back()).toBeInTheDocument()
    expect(send()).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: STEPS.other.row })).toBeNull()
    expect(screen.queryByRole('group', { name: 'The right board' }) !== null).toBe(step === 'setup')
    expect(h.rpc).toHaveLength(0)
  })

  it('"Back" returns to the question, with focus on its title', async () => {
    await openReady()
    fireEvent.click(back())
    await screen.findByRole('dialog', { name: QUESTION })
    await waitFor(() => expect(screen.getByRole('heading', { name: QUESTION })).toHaveFocus())
    expect(row('setup')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: /^Send/ })).toBeNull()
  })

  it('"Back" clears the board, the angle, the note and the not-sent line', async () => {
    h.answer = { result: 'limit' }
    const sheet = await openStep('setup')
    fireEvent.click(board('MoonBoard Masters 2019'))
    fireEvent.click(angle('40°'))
    fireEvent.change(note(), { target: { value: 'Wrong board' } })
    fireEvent.click(send())
    await sheet.findByRole('alert')
    fireEvent.click(back())
    await screen.findByRole('dialog', { name: QUESTION })
    expect(screen.queryByRole('alert')).toBeNull()

    // The same answer again starts as it did the first time.
    await answer('setup')
    expect(pressedBoards()).toEqual(['MoonBoard 2024, listed now'])
    expect(pressedAngles()).toEqual([])
    expect(note()).toHaveValue('')
    expect(screen.queryByRole('alert')).toBeNull()
  })

  it('"Back" from "gone" does not carry its note into another answer', async () => {
    await openStep('gone')
    expect(note()).toHaveValue('Board gone or gym closed. ')
    fireEvent.click(back())
    await answer('other')
    expect(note()).toHaveValue('')
    fireEvent.click(back())
    // Nor a board chosen under "setup" into a note-only answer.
    await answer('setup')
    fireEvent.click(board('MoonBoard 2016'))
    fireEvent.click(angle('40°'))
    fireEvent.click(back())
    await answer('other')
    expect(note()).toHaveValue('')
    fireEvent.change(note(), { target: { value: 'Only this' } })
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_layout_id: null, p_angle: null, p_note: 'Only this' })
  })
})

describe('the board or the angle is wrong', () => {
  it('offers every board as a picture tile and marks the one listed now', async () => {
    await openStep('setup')
    expect(
      boards()
        .getAllByRole('button')
        .map((b) => b.getAttribute('aria-label')),
    ).toEqual([
      'Mini MoonBoard 2025',
      'Mini MoonBoard 2020',
      'MoonBoard Masters 2019',
      'MoonBoard 2024, listed now',
      'MoonBoard Masters 2017',
      'MoonBoard 2016',
    ])
    expect(board('MoonBoard 2024, listed now')).toHaveTextContent('Listed now')
    expect(board('MoonBoard 2016')).not.toHaveTextContent('Listed now')
    // Each tile is the board's picture.
    for (const tile of boards().getAllByRole('button')) expect(tile.querySelector('img')).not.toBeNull()
  })

  it('starts with the listed board chosen and its angle not, so "Send" waits for the angle', async () => {
    const sheet = await openStep('setup')
    expect(pressedBoards()).toEqual(['MoonBoard 2024, listed now'])
    expect(angles().getAllByRole('button').map((b) => b.getAttribute('aria-label'))).toEqual(['40°', '25°, listed now'])
    expect(pressedAngles()).toEqual([])
    expect(note()).toHaveValue('')
    expect(send()).toBeDisabled()
    expect(sheet.getByText(NEEDS_ANGLE)).toBeInTheDocument()
    expect(send()).toHaveAccessibleDescription(NEEDS_ANGLE)
    fireEvent.click(send())
    expect(h.rpc).toHaveLength(0)
  })

  it('does not start with a listed board chosen when it has one angle, or when no board is listed', async () => {
    const mini = render(<Harness gym={MINI} />)
    fireEvent.click(action())
    await screen.findByRole('dialog', { name: QUESTION })
    await answer('setup')
    expect(board('Mini MoonBoard 2025, listed now')).toBeInTheDocument()
    expect(pressedBoards()).toEqual([])
    expect(screen.queryByRole('group', { name: 'The right angle' })).toBeNull()
    expect(send()).toHaveAccessibleDescription(NEEDS_BOARD_OR_NOTE)
    mini.unmount()

    await openStep('setup', { gym: NO_BOARD })
    expect(pressedBoards()).toEqual([])
    expect(boards().queryByRole('button', { name: /listed now/ })).toBeNull()
    expect(send()).toHaveAccessibleDescription(NEEDS_BOARD_OR_NOTE)
  })

  it('does not send with no board chosen and no note; either one is enough', async () => {
    const sheet = await openStep('setup')
    fireEvent.click(board('MoonBoard 2024, listed now')) // un-choose the listed board
    expect(send()).toBeDisabled()
    expect(sheet.getByText(NEEDS_BOARD_OR_NOTE)).toBeInTheDocument()
    expect(send()).toHaveAccessibleDescription(NEEDS_BOARD_OR_NOTE)
    fireEvent.click(send())
    expect(h.rpc).toHaveLength(0)
    // Spaces are not a note.
    fireEvent.change(note(), { target: { value: '   \n ' } })
    expect(send()).toBeDisabled()
    expect(sheet.getByText(NEEDS_BOARD_OR_NOTE)).toBeInTheDocument()
    // A board alone.
    fireEvent.change(note(), { target: { value: '' } })
    fireEvent.click(board('Mini MoonBoard 2020'))
    expect(send()).toBeEnabled()
    expect(sheet.queryByText(NEEDS_BOARD_OR_NOTE)).toBeNull()
    // A note alone.
    fireEvent.click(board('Mini MoonBoard 2020'))
    expect(send()).toBeDisabled()
    fireEvent.change(note(), { target: { value: 'It is a spray wall now' } })
    expect(send()).toBeEnabled()
    expect(send()).not.toHaveAccessibleDescription()
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_layout_id: null, p_angle: null, p_note: 'It is a spray wall now' })
  })

  it('still asks for the angle, or says it is what is listed, when a note is written', async () => {
    const sheet = await openStep('setup')
    fireEvent.change(note(), { target: { value: 'Not sure about the angle' } })
    expect(send()).toBeDisabled()
    expect(sheet.getByText(NEEDS_ANGLE)).toBeInTheDocument()
    fireEvent.click(angle('25°, listed now'))
    expect(send()).toBeDisabled()
    expect(sheet.getByText(SAME_AS_LISTED)).toBeInTheDocument()
  })

  it('does not send the board and angle that are listed now', async () => {
    const sheet = await openStep('setup')
    fireEvent.click(angle('25°, listed now'))
    expect(pressedAngles()).toEqual(['25°, listed now'])
    expect(send()).toBeDisabled()
    expect(sheet.getByText(SAME_AS_LISTED)).toBeInTheDocument()
    expect(send()).toHaveAccessibleDescription(SAME_AS_LISTED)
    expect(sheet.queryByText(NEEDS_ANGLE)).toBeNull()
    fireEvent.click(send())
    expect(h.rpc).toHaveLength(0)

    // The other angle of the same board is something to tell us.
    fireEvent.click(angle('40°'))
    expect(pressedAngles()).toEqual(['40°'])
    expect(sheet.queryByText(SAME_AS_LISTED)).toBeNull()
    expect(send()).toBeEnabled()
    expect(send()).not.toHaveAccessibleDescription()
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(h.rpc[0].fn).toBe('flag_gym_setup')
    expect(sentArgs()).toMatchObject({ p_gym_id: 'gym-0002', p_layout_id: 3, p_angle: 40, p_hold_sets: null, p_note: null })
  })

  it('does not send a listed one-angle board either', async () => {
    const sheet = await openStep('setup', { gym: MINI })
    fireEvent.click(board('Mini MoonBoard 2025, listed now'))
    expect(sheet.getByText('Mini MoonBoard 2025 is always 40°.')).toBeInTheDocument()
    expect(send()).toBeDisabled()
    expect(sheet.getByText(SAME_AS_LISTED)).toBeInTheDocument()
    fireEvent.click(board('Mini MoonBoard 2020'))
    expect(send()).toBeEnabled()
  })

  it('sends the chosen board and angle and the note', async () => {
    await openStep('setup')
    fireEvent.click(board('MoonBoard Masters 2019'))
    fireEvent.click(angle('25°'))
    fireEvent.change(note(), { target: { value: '  They changed it in the spring.  ' } })
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({
      p_gym_id: 'gym-0002',
      p_layout_id: 5,
      p_angle: 25,
      p_note: 'They changed it in the spring.',
    })
  })

  it('asks for the angle of a board that has two, and marks no angle of another board as listed', async () => {
    const sheet = await openStep('setup')
    fireEvent.click(board('MoonBoard 2016'))
    expect(pressedBoards()).toEqual(['MoonBoard 2016'])
    expect(angles().getAllByRole('button').map((b) => b.getAttribute('aria-label'))).toEqual(['40°', '25°'])
    expect(sheet.getByText(NEEDS_ANGLE)).toBeInTheDocument()
    expect(send()).toBeDisabled()
    // The listed angle on another board is not the listing.
    fireEvent.click(angle('25°'))
    expect(sheet.queryByText(NEEDS_ANGLE)).toBeNull()
    expect(sheet.queryByText(SAME_AS_LISTED)).toBeNull()
    // Tapping the chosen angle un-chooses it.
    fireEvent.click(angle('25°'))
    expect(pressedAngles()).toEqual([])
    expect(send()).toBeDisabled()
    fireEvent.click(angle('25°'))
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_layout_id: 2, p_angle: 25 })
  })

  it('takes the one angle of a Mini, with no angle to choose', async () => {
    const sheet = await openStep('setup')
    fireEvent.click(board('Mini MoonBoard 2025'))
    expect(screen.queryByRole('group', { name: 'The right angle' })).toBeNull()
    expect(sheet.getByText('Mini MoonBoard 2025 is always 40°.')).toBeInTheDocument()
    expect(send()).toBeEnabled()
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_layout_id: 7, p_angle: 40 })
  })

  it('keeps a chosen angle the next board has too, and drops it with the board', async () => {
    const sheet = await openStep('setup')
    fireEvent.click(board('MoonBoard 2016'))
    fireEvent.click(angle('40°'))
    fireEvent.click(board('MoonBoard Masters 2017'))
    expect(pressedAngles()).toEqual(['40°'])
    // A Mini takes its own angle; a full board after it keeps that one, as it has it.
    fireEvent.click(board('Mini MoonBoard 2020'))
    fireEvent.click(board('MoonBoard Masters 2019'))
    expect(pressedAngles()).toEqual(['40°'])
    // Tapping the chosen board un-chooses it: no board and no angle.
    fireEvent.click(board('MoonBoard Masters 2019'))
    expect(pressedBoards()).toEqual([])
    expect(screen.queryByRole('group', { name: 'The right angle' })).toBeNull()
    expect(sheet.queryByText(NEEDS_ANGLE)).toBeNull()
    expect(sheet.getByText(NEEDS_BOARD_OR_NOTE)).toBeInTheDocument()
    // The angle went with the board: the next board asks for it again.
    fireEvent.click(board('MoonBoard 2016'))
    expect(pressedAngles()).toEqual([])
    fireEvent.click(board('MoonBoard 2016'))
    fireEvent.change(note(), { target: { value: 'No board I know' } })
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_layout_id: null, p_angle: null })
  })

  it('labels the note "Add a note"', async () => {
    await openStep('setup')
    expect(note()).toHaveAccessibleName('Add a note (optional)')
    expect(note()).toHaveAttribute('placeholder', 'Anything that helps us check')
  })
})

describe('the board is gone or the gym is closed', () => {
  it('has only a note, which starts with what the answer says', async () => {
    const sheet = await openStep('gone')
    expect(sheet.queryByRole('group')).toBeNull()
    expect(note()).toHaveAccessibleName('Tell us more (optional)')
    expect(note()).toHaveAttribute('placeholder', 'When did it go, if you know')
    expect(note()).toHaveValue('Board gone or gym closed. ')
    expect(sheet.getByText('26/280')).toBeInTheDocument()
    expect(send()).toBeEnabled()
  })

  it('sends that note and no board when nothing is added', async () => {
    await openStep('gone')
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(h.rpc[0].fn).toBe('flag_gym_setup')
    expect(sentArgs()).toMatchObject({
      p_gym_id: 'gym-0002',
      p_layout_id: null,
      p_angle: null,
      p_hold_sets: null,
      p_note: 'Board gone or gym closed.',
    })
  })

  it('does not send once the note is emptied', async () => {
    const sheet = await openStep('gone')
    expect(sheet.queryByText(NEEDS_NOTE)).toBeNull()
    fireEvent.change(note(), { target: { value: ' ' } })
    expect(send()).toBeDisabled()
    expect(sheet.getByText(NEEDS_NOTE)).toBeInTheDocument()
    expect(send()).toHaveAccessibleDescription(NEEDS_NOTE)
    fireEvent.click(send())
    expect(h.rpc).toHaveLength(0)
  })

  it('sends what the climber adds after it', async () => {
    await openStep('gone')
    fireEvent.change(note(), { target: { value: `${(note() as HTMLTextAreaElement).value}Taken down in March.` } })
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_layout_id: null, p_angle: null, p_note: 'Board gone or gym closed. Taken down in March.' })
  })
})

describe('something else', () => {
  it('has only an empty note', async () => {
    const sheet = await openStep('other')
    expect(sheet.queryByRole('group')).toBeNull()
    expect(note()).toHaveAccessibleName('What is not right? (optional)')
    expect(note()).toHaveAttribute('placeholder', 'Like the lights, the address or the hold sets')
    expect(note()).toHaveValue('')
    expect(sheet.getByText('0/280')).toBeInTheDocument()
  })

  it('does not send a flag that says nothing: "Send" waits for a note', async () => {
    const sheet = await openStep('other')
    expect(send()).toBeDisabled()
    expect(sheet.getByText(NEEDS_NOTE)).toBeInTheDocument()
    expect(send()).toHaveAccessibleDescription(NEEDS_NOTE)
    fireEvent.click(send())
    // Spaces are not a note.
    fireEvent.change(note(), { target: { value: '  \n  ' } })
    expect(send()).toBeDisabled()
    fireEvent.click(send())
    expect(h.rpc).toHaveLength(0)

    fireEvent.change(note(), { target: { value: ' The address is wrong ' } })
    expect(send()).toBeEnabled()
    expect(sheet.queryByText(NEEDS_NOTE)).toBeNull()
    expect(send()).not.toHaveAccessibleDescription()
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(h.rpc[0].fn).toBe('flag_gym_setup')
    expect(sentArgs()).toMatchObject({
      p_gym_id: 'gym-0002',
      p_layout_id: null,
      p_angle: null,
      p_hold_sets: null,
      p_note: 'The address is wrong',
    })
  })

  it('cannot take a note past 280 characters', async () => {
    await openReady()
    expect(note()).toHaveAttribute('maxlength', '280')
    fireEvent.change(note(), { target: { value: 'x'.repeat(300) } })
    expect(note()).toHaveValue('x'.repeat(280))
    expect(screen.getByText('280/280')).toBeInTheDocument()
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs().p_note).toBe('x'.repeat(280))
  })

  it('has a note field that does not zoom the page on an iPhone', async () => {
    await openReady()
    expect(note().className).toMatch(/\btext-base\b/)
    expect(note().className).toMatch(/\bmd:text-sm\b/)
  })
})

describe('a gym with one board', () => {
  it('asks nothing more: "the board or the angle is wrong" is about that board', async () => {
    await openStep('setup')
    expect(screen.queryByRole('dialog', { name: WHICH })).toBeNull()
    fireEvent.click(angle('40°'))
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_gym_id: 'gym-0002', p_layout_id: 3, p_angle: 40 })
    expect(sentAbout()).toEqual([3, 25])
  })

  it.each(['gone', 'other'] as const)('"%s" names no board', async (step) => {
    await openStep(step)
    fireEvent.change(note(), { target: { value: READY_NOTE } })
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentAbout()).toEqual([null, null])
  })

  it('a gym with no board names none either', async () => {
    await openStep('setup', { gym: NO_BOARD })
    fireEvent.click(board('MoonBoard 2016'))
    fireEvent.click(angle('40°'))
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentAbout()).toEqual([null, null])
  })
})

describe('a gym with several boards', () => {
  const whichRows = () =>
    within(screen.getByRole('dialog', { name: WHICH }))
      .getAllByRole('button')
      .map((b) => b.textContent)
      .filter((text) => text !== 'Back')
  /** Open the sheet on TWO, answer the question, and land on "Which board?". */
  async function openWhich(step: 'setup' | 'gone', gym: Gym = TWO) {
    await openSheet({ gym })
    fireEvent.click(row(step))
    return within(await screen.findByRole('dialog', { name: WHICH }))
  }
  /** Answer "Which board?" and land on the step's form. */
  async function choose(step: 'setup' | 'gone', name: string) {
    fireEvent.click(screen.getByRole('button', { name }))
    return within(await screen.findByRole('dialog', { name: STEPS[step].title }))
  }

  it('the question names every board listed', async () => {
    await openSheet({ gym: TWO })
    expect(screen.getByRole('dialog')).toHaveTextContent(`Listed now: ${M17}, ${M19}`)
  })

  it('"the board or the angle is wrong" asks which board, with nothing to send yet', async () => {
    const sheet = await openWhich('setup')
    await waitFor(() => expect(screen.getByRole('heading', { name: WHICH })).toHaveFocus())
    expect(whichRows()).toEqual([M17, M19])
    expect(sheet.queryByRole('button', { name: WHOLE_GYM })).toBeNull()
    expect(sheet.queryByRole('button', { name: /^Send/ })).toBeNull()
    expect(sheet.queryByRole('textbox')).toBeNull()
    expect(sheet.queryByRole('group')).toBeNull()
    expect(back()).toBeInTheDocument()
    // Each row is the board's picture and its name.
    for (const name of [M17, M19]) expect(sheet.getByRole('button', { name }).querySelector('img')).not.toBeNull()
    expect(h.rpc).toHaveLength(0)
  })

  it('the call carries the chosen board as what the flag is about', async () => {
    await openWhich('setup')
    await choose('setup', M19)
    await waitFor(() => expect(screen.getByRole('heading', { name: STEPS.setup.title })).toHaveFocus())
    expect(screen.getByRole('dialog')).toHaveTextContent(`About ${M19}`)
    // "Only the angle is wrong": the board in question starts chosen, its angle does not.
    expect(pressedBoards()).toEqual(['MoonBoard Masters 2019, listed now'])
    expect(pressedAngles()).toEqual([])
    expect(send()).toHaveAccessibleDescription(NEEDS_ANGLE)
    fireEvent.click(angle('25°'))
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_gym_id: 'gym-0334', p_layout_id: 5, p_angle: 25, p_note: null })
    expect(sentAbout()).toEqual([5, 40])
  })

  it('the other board can be the one, with another board as the right one', async () => {
    await openWhich('setup')
    await choose('setup', M17)
    expect(pressedBoards()).toEqual(['MoonBoard Masters 2017, listed now'])
    // Both of the gym's boards are marked as listed, whichever the flag is about.
    expect(board('MoonBoard Masters 2019, listed now')).toBeInTheDocument()
    fireEvent.click(board('MoonBoard 2016'))
    fireEvent.click(angle('40°'))
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_layout_id: 2, p_angle: 40 })
    expect(sentAbout()).toEqual([4, 25])
  })

  it('does not send a board and angle the gym lists, whichever board the flag is about', async () => {
    await openWhich('setup')
    const sheet = await choose('setup', M17)
    fireEvent.click(board('MoonBoard Masters 2019, listed now'))
    fireEvent.click(angle('40°, listed now'))
    expect(send()).toBeDisabled()
    expect(sheet.getByText(SAME_AS_LISTED)).toBeInTheDocument()
  })

  it('a board with one angle does not start chosen', async () => {
    await openWhich('setup', WITH_MINI)
    await choose('setup', 'Mini MoonBoard 2025 at 40°')
    expect(pressedBoards()).toEqual([])
    fireEvent.change(note(), { target: { value: 'It is the 2020 Mini' } })
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_layout_id: null, p_angle: null, p_note: 'It is the 2020 Mini' })
    expect(sentAbout()).toEqual([7, 40])
  })

  it('"the board is gone or the gym is closed" asks the same, with "the whole gym" as one more choice', async () => {
    const sheet = await openWhich('gone')
    expect(whichRows()).toEqual([M17, M19, WHOLE_GYM])
    expect(sheet.queryByRole('textbox')).toBeNull()
    await choose('gone', M17)
    expect(screen.getByRole('dialog')).toHaveTextContent(`About ${M17}`)
    expect(note()).toHaveValue('Board gone or gym closed. ')
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({
      p_gym_id: 'gym-0334',
      p_layout_id: null,
      p_angle: null,
      p_note: 'Board gone or gym closed.',
    })
    expect(sentAbout()).toEqual([4, 25])
  })

  it('"the whole gym" sends no board', async () => {
    await openWhich('gone')
    await choose('gone', WHOLE_GYM)
    expect(screen.getByRole('dialog')).toHaveTextContent('About the whole gym')
    expect(note()).toHaveValue('Board gone or gym closed. ')
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_layout_id: null, p_angle: null, p_note: 'Board gone or gym closed.' })
    expect(sentAbout()).toEqual([null, null])
  })

  it('"something else" asks nothing more and names no board', async () => {
    await openSheet({ gym: TWO })
    await answer('other')
    expect(screen.queryByRole('dialog', { name: WHICH })).toBeNull()
    // What is listed stays in sight.
    expect(screen.getByRole('dialog')).toHaveTextContent(`Listed now: ${M17}, ${M19}`)
    fireEvent.change(note(), { target: { value: READY_NOTE } })
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentAbout()).toEqual([null, null])
  })

  it('"Back" goes one step at a time: to "Which board?", then to the question', async () => {
    await openWhich('setup')
    await choose('setup', M19)
    fireEvent.click(angle('25°'))
    fireEvent.change(note(), { target: { value: 'Tilted last week' } })
    fireEvent.click(back())
    await screen.findByRole('dialog', { name: WHICH })
    await waitFor(() => expect(screen.getByRole('heading', { name: WHICH })).toHaveFocus())

    // Another board: nothing of the first one's board and angle is left; the note is.
    await choose('setup', M17)
    expect(pressedBoards()).toEqual(['MoonBoard Masters 2017, listed now'])
    expect(pressedAngles()).toEqual([])
    expect(note()).toHaveValue('Tilted last week')

    fireEvent.click(back())
    await screen.findByRole('dialog', { name: WHICH })
    fireEvent.click(back())
    await screen.findByRole('dialog', { name: QUESTION })
    // From the question everything starts over, the board asked about too.
    await answer('other')
    expect(note()).toHaveValue('')
    fireEvent.change(note(), { target: { value: READY_NOTE } })
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentAbout()).toEqual([null, null])
  })

  it('a not-sent line stays on the form, and does not follow "Back" to "Which board?"', async () => {
    h.answer = { result: 'limit' }
    await openWhich('gone')
    const sheet = await choose('gone', M19)
    fireEvent.click(send())
    expect(await sheet.findByRole('alert')).toHaveTextContent('Not sent.')
    expect(screen.getByRole('dialog', { name: STEPS.gone.title })).toHaveTextContent(`About ${M19}`)
    fireEvent.click(back())
    await screen.findByRole('dialog', { name: WHICH })
    expect(screen.queryByRole('alert')).toBeNull()
    await choose('gone', WHOLE_GYM)
    expect(screen.queryByRole('alert')).toBeNull()
  })

  it('the next visit asks again', async () => {
    await openWhich('setup')
    await choose('setup', M19)
    await reopen()
    fireEvent.click(row('setup'))
    await screen.findByRole('dialog', { name: WHICH })
    expect(whichRows()).toEqual([M17, M19])
  })

  it('takes no history entry of its own', async () => {
    await openSheet({ gym: TWO })
    const entries = window.history.length
    fireEvent.click(row('gone'))
    await screen.findByRole('dialog', { name: WHICH })
    await choose('gone', M17)
    expect(window.history.length).toBe(entries)
  })
})

describe('sending', () => {
  it('disables "Send" and shows progress while the call runs, and sends once', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    await openReady()
    fireEvent.click(send())
    const busy = await screen.findByRole('button', { name: 'Sending' })
    expect(busy).toBeDisabled()
    fireEvent.click(busy)
    expect(h.rpc).toHaveLength(1)
    expect(dialog()).not.toBeNull()
    await act(async () => {
      release()
      await h.hold
    })
    await waitFor(() => expect(dialog()).toBeNull())
    expect(h.rpc).toHaveLength(1)
  })

  it('disables "Back" while the call runs, so a not-sent line stays with the step it is about', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.answer = { result: 'limit' }
    const sheet = await openReady()
    expect(back()).toBeEnabled()
    fireEvent.click(send())
    await screen.findByRole('button', { name: 'Sending' })
    expect(back()).toBeDisabled()
    fireEvent.click(back())
    expect(screen.getByRole('dialog', { name: STEPS.other.title })).toBeInTheDocument()
    expect(note()).toHaveValue(READY_NOTE)
    await act(async () => {
      release()
      await h.hold
    })
    expect(await sheet.findByRole('alert')).toHaveTextContent('Not sent. Too many have been sent today.')
    expect(note()).toHaveValue(READY_NOTE)
    // Free again once the answer is in, and the line does not follow to another answer.
    expect(back()).toBeEnabled()
    fireEvent.click(back())
    await answer('gone')
    expect(screen.queryByRole('alert')).toBeNull()
  })

  it('on sent closes, confirms, and remembers the gym for the page load', async () => {
    const onSent = vi.fn()
    await openReady({ onSent })
    expect(hasFlaggedGym('gym-0002')).toBe(false)
    fireEvent.click(send())
    await waitFor(() => expect(dialog()).toBeNull())
    expect(toast.success).toHaveBeenCalledWith("Thanks. We'll check Karbin.")
    expect(onSent).toHaveBeenCalledTimes(1)
    expect(hasFlaggedGym('gym-0002')).toBe(true)
    expect(hasFlaggedGym('gym-0005')).toBe(false)
  })

  it('on already sent closes with its own line and remembers the gym', async () => {
    h.answer = { result: 'already_sent' }
    const onSent = vi.fn()
    await openReady({ onSent })
    fireEvent.click(send())
    await waitFor(() => expect(dialog()).toBeNull())
    expect(toast.info).toHaveBeenCalledWith('You have already told us about Karbin.')
    expect(toast.success).not.toHaveBeenCalled()
    expect(onSent).toHaveBeenCalledTimes(1)
    expect(hasFlaggedGym('gym-0002')).toBe(true)
  })

  it.each([
    ['limit', { result: 'limit' }, 'Not sent. Too many have been sent today. Try again tomorrow.'],
    ['unavailable', null, 'Not sent. Check your connection and try again.'],
    ['invalid', { result: 'invalid' }, 'Not sent. That board and angle do not go together.'],
    ['no setup', { result: 'no_setup' }, 'Not sent. This gym no longer has a board listed.'],
  ])('on %s shows its line and stays on the step, with what was filled in', async (_name, answered, line) => {
    h.answer = answered
    const onSent = vi.fn()
    const sheet = await openStep('setup', { onSent })
    fireEvent.click(board('MoonBoard 2016'))
    fireEvent.click(angle('40°'))
    fireEvent.change(note(), { target: { value: 'Wrong board' } })
    fireEvent.click(send())
    expect(await sheet.findByRole('alert')).toHaveTextContent(line)
    expect(screen.getByRole('dialog', { name: STEPS.setup.title })).toBeInTheDocument()
    expect(pressedBoards()).toEqual(['MoonBoard 2016'])
    expect(pressedAngles()).toEqual(['40°'])
    expect(note()).toHaveValue('Wrong board')
    expect(send()).toBeEnabled()
    expect(onSent).not.toHaveBeenCalled()
    expect(hasFlaggedGym('gym-0002')).toBe(false)
    expect(toast.success).not.toHaveBeenCalled()
    expect(toast.info).not.toHaveBeenCalled()
  })

  it('clears the not-sent line when it is sent again', async () => {
    h.answer = { result: 'limit' }
    const sheet = await openReady()
    fireEvent.click(send())
    await sheet.findByRole('alert')
    h.answer = { result: 'sent' }
    fireEvent.click(send())
    await waitFor(() => expect(dialog()).toBeNull())
    expect(h.rpc).toHaveLength(2)
    expect(toast.success).toHaveBeenCalledTimes(1)
  })

  it('sends nothing on a build where sending is off, and says it was not sent', async () => {
    localStorage.removeItem(GYM_REPORTS_DEV_KEY)
    const sheet = await openReady()
    fireEvent.click(send())
    expect(await sheet.findByRole('alert')).toHaveTextContent('Not sent.')
    expect(h.rpc).toHaveLength(0)
  })
})

describe('the next visit', () => {
  it('starts on the question again, with nothing left of what was filled in', async () => {
    h.answer = { result: 'limit' }
    const sheet = await openStep('setup')
    fireEvent.click(board('MoonBoard 2016'))
    fireEvent.click(angle('40°'))
    fireEvent.change(note(), { target: { value: 'Wrong board' } })
    fireEvent.click(send())
    await sheet.findByRole('alert')

    const again = await reopen()
    expect(again.getAllByRole('button').map((b) => b.textContent)).toEqual([STEPS.setup.row, STEPS.gone.row, STEPS.other.row])
    expect(again.queryByRole('button', { name: 'Back' })).toBeNull()
    expect(again.queryByRole('button', { name: /^Send/ })).toBeNull()
    expect(screen.queryByRole('alert')).toBeNull()
    await answer('setup')
    expect(pressedBoards()).toEqual(['MoonBoard 2024, listed now'])
    expect(pressedAngles()).toEqual([])
    expect(note()).toHaveValue('')
    expect(screen.queryByRole('alert')).toBeNull()
  })

  it('does not keep the "gone" note', async () => {
    await openStep('gone')
    await reopen()
    await answer('other')
    expect(note()).toHaveValue('')
  })

  it('starts on the question after a flag was sent from a step', async () => {
    await openStep('gone')
    fireEvent.click(send())
    await waitFor(() => expect(dialog()).toBeNull())
    fireEvent.click(action())
    await screen.findByRole('dialog', { name: QUESTION })
    expect(row('gone')).toBeInTheDocument()
  })

  it('an answer that comes after the sheet was closed leaves the next visit clean', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.answer = { result: 'limit' }
    await openReady()
    fireEvent.change(note(), { target: { value: 'Wrong board' } })
    fireEvent.click(send())
    await screen.findByRole('button', { name: 'Sending' })
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(dialog()).toBeNull())
    await act(async () => {
      release()
      await h.hold
    })
    await act(async () => {})

    fireEvent.click(action())
    await screen.findByRole('dialog', { name: QUESTION })
    expect(screen.queryByRole('alert')).toBeNull()
    await answer('other')
    expect(screen.queryByRole('alert')).toBeNull()
    expect(note()).toHaveValue('')
    // Not left on "Sending", and "Back" is free.
    expect(screen.getByRole('button', { name: 'Send' })).toBeInTheDocument()
    expect(back()).toBeEnabled()
  })

  it('a sheet closed while the call runs opens again ready to send, not left on "Sending"', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.answer = { result: 'limit' }
    await openReady()
    fireEvent.click(send())
    await screen.findByRole('button', { name: 'Sending' })
    await reopen()
    await answer('other')
    // The earlier call is still out, and this visit does not wait for it.
    expect(screen.getByRole('button', { name: 'Send' })).toBeInTheDocument()
    expect(back()).toBeEnabled()
    fireEvent.change(note(), { target: { value: 'Wrong board' } })
    expect(send()).toBeEnabled()
    await act(async () => {
      release()
      await h.hold
    })
  })

  it('the earlier answer does not end the wait of a send made on the next visit', async () => {
    let releaseFirst = () => {}
    let releaseSecond = () => {}
    const first = new Promise<void>((resolve) => (releaseFirst = resolve))
    h.hold = first
    h.answer = { result: 'limit' }
    await openReady()
    fireEvent.click(send())
    await screen.findByRole('button', { name: 'Sending' })
    const sheet = await reopen()
    await answer('other')
    fireEvent.change(note(), { target: { value: 'Wrong board' } })

    const second = new Promise<void>((resolve) => (releaseSecond = resolve))
    h.hold = second
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(2))
    await act(async () => {
      releaseFirst()
      await first
    })
    await act(async () => {})
    // The first answer is for a visit that is over: this one is still waiting for its own.
    expect(screen.getByRole('button', { name: 'Sending' })).toBeDisabled()
    expect(back()).toBeDisabled()
    expect(screen.queryByRole('alert')).toBeNull()

    await act(async () => {
      releaseSecond()
      await second
    })
    expect(await screen.findByRole('alert')).toHaveTextContent('Not sent. Too many have been sent today.')
    expect(screen.getByRole('button', { name: 'Send' })).toBeEnabled()
    expect(sheet).toBeDefined()
  })

  it('an answer for an earlier visit does not close a sheet that was opened again, or move it off its step', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    const onSent = vi.fn()
    await openReady({ onSent })
    fireEvent.click(send())
    await screen.findByRole('button', { name: 'Sending' })
    await reopen()
    await answer('gone')
    await act(async () => {
      release()
      await h.hold
    })
    await act(async () => {})

    // The flag did go out: it is remembered and confirmed, whatever the sheet shows now.
    expect(hasFlaggedGym('gym-0002')).toBe(true)
    expect(toast.success).toHaveBeenCalledWith("Thanks. We'll check Karbin.")
    expect(onSent).toHaveBeenCalledTimes(1)
    expect(screen.getByRole('dialog', { name: STEPS.gone.title })).toBeInTheDocument()
    expect(note()).toHaveValue('Board gone or gym closed. ')
  })
})

describe('focus and history', () => {
  it('moves focus to the title on open and back to the action on close', async () => {
    await openSheet()
    await waitFor(() => expect(screen.getByRole('heading', { name: QUESTION })).toHaveFocus())
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(dialog()).toBeNull())
    await waitFor(() => expect(action()).toHaveFocus())
  })

  it('returns focus to the action when closed from a step', async () => {
    await openStep('setup')
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(dialog()).toBeNull())
    await waitFor(() => expect(action()).toHaveFocus())
  })

  it('takes one history entry while open, whatever the step, and closes on Back', async () => {
    await openSheet()
    expect(window.history.state).toMatchObject({ gymFlag: true })
    const entries = window.history.length
    await answer('setup')
    fireEvent.click(back())
    await answer('other')
    // The steps are not history entries: the browser's Back closes the sheet from any of them.
    expect(window.history.length).toBe(entries)
    act(() => {
      window.history.replaceState({ ...window.history.state, gymFlag: undefined }, '')
      window.dispatchEvent(new PopStateEvent('popstate'))
    })
    await waitFor(() => expect(dialog()).toBeNull())
  })

  it('pops its own history entry when it is closed from its own controls', async () => {
    await openReady()
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(window.history.back).toHaveBeenCalledTimes(1))
  })
})
