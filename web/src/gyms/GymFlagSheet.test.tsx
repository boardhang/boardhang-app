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
  layoutId: 3,
  angle: 25,
  boardName: 'MoonBoard 2024',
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

/** The flag sheet behind its action, as the gym sheet mounts it. */
function Harness({ onSent = () => {} }: { onSent?: () => void }) {
  const [open, setOpen] = useState(false)
  const action = useRef<HTMLButtonElement>(null)
  return (
    <>
      <button ref={action} type="button" onClick={() => setOpen(true)}>
        This is not correct
      </button>
      <GymFlagSheet gym={KARBIN} open={open} onOpenChange={setOpen} onSent={onSent} returnFocusTo={action} />
    </>
  )
}

const action = () => screen.getByRole('button', { name: 'This is not correct', hidden: true })
const dialog = () => screen.queryByRole('dialog', { name: 'What is not correct?' })

async function openSheet(props: Parameters<typeof Harness>[0] = {}) {
  render(<Harness {...props} />)
  fireEvent.click(action())
  return within(await screen.findByRole('dialog', { name: 'What is not correct?' }))
}

const boards = () => within(screen.getByRole('group', { name: 'The right board' }))
const angles = () => within(screen.getByRole('group', { name: 'The right angle' }))
const board = (name: string) => boards().getByRole('button', { name })
const angleNames = () => angles().getAllByRole('button').map((b) => b.textContent)
const note = () => screen.getByRole('textbox', { name: 'Note' })
const send = () => screen.getByRole('button', { name: /^Send/ })
const sentArgs = () => h.rpc.at(-1)!.args

describe('GymFlagSheet', () => {
  it('opens with both pickers empty, an empty note and "Send"', async () => {
    await openSheet()
    expect(screen.getByRole('dialog')).toHaveTextContent(
      'Karbin is listed with a MoonBoard 2024 at 25°. Tell us what it has if you know. Every field is optional.',
    )
    expect(boards().getAllByRole('button')).toHaveLength(6)
    for (const b of boards().getAllByRole('button')) expect(b).toHaveAttribute('aria-pressed', 'false')
    for (const a of angles().getAllByRole('button')) expect(a).toHaveAttribute('aria-pressed', 'false')
    expect(note()).toHaveValue('')
    expect(send()).toBeEnabled()
  })

  it('"Send" with nothing filled in sends a flag with no suggestion and no note', async () => {
    await openSheet()
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(h.rpc[0].fn).toBe('flag_gym_setup')
    expect(sentArgs()).toMatchObject({
      p_gym_id: 'gym-0002',
      p_layout_id: null,
      p_angle: null,
      p_hold_sets: null,
      p_note: null,
    })
  })

  it('sends the chosen board and angle and the note', async () => {
    await openSheet()
    fireEvent.click(board('MoonBoard Masters 2019'))
    fireEvent.click(angles().getByRole('button', { name: '25°' }))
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

  it('cannot take a note past 280 characters', async () => {
    await openSheet()
    expect(note()).toHaveAttribute('maxlength', '280')
    fireEvent.change(note(), { target: { value: 'x'.repeat(300) } })
    expect(note()).toHaveValue('x'.repeat(280))
    expect(screen.getByText('280/280')).toBeInTheDocument()
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs().p_note).toBe('x'.repeat(280))
  })

  it('keeps the angle picker disabled until a board is chosen', async () => {
    const sheet = await openSheet()
    expect(angleNames()).toEqual(['40°', '25°'])
    for (const a of angles().getAllByRole('button')) expect(a).toBeDisabled()
    expect(sheet.getByText('Choose a board first.')).toBeInTheDocument()
  })

  it('offers only 40 for a Mini, and 40 and 25 for a full-size board', async () => {
    const sheet = await openSheet()
    fireEvent.click(board('Mini MoonBoard 2025'))
    expect(angleNames()).toEqual(['40°'])
    expect(angles().getByRole('button', { name: '40°' })).toBeEnabled()
    expect(sheet.queryByText('Choose a board first.')).toBeNull()
    fireEvent.click(board('MoonBoard 2016'))
    expect(angleNames()).toEqual(['40°', '25°'])
    for (const a of angles().getAllByRole('button')) expect(a).toBeEnabled()
  })

  it('drops a chosen angle the next board does not have, and all of it when the board is unchosen', async () => {
    await openSheet()
    fireEvent.click(board('MoonBoard 2016'))
    fireEvent.click(angles().getByRole('button', { name: '25°' }))
    // A Mini has one angle, so it is taken: the server refuses a board without an angle.
    fireEvent.click(board('Mini MoonBoard 2020'))
    expect(angles().getByRole('button', { name: '40°' })).toHaveAttribute('aria-pressed', 'true')
    fireEvent.click(board('Mini MoonBoard 2020')) // unchoose
    for (const a of angles().getAllByRole('button')) {
      expect(a).toBeDisabled()
      expect(a).toHaveAttribute('aria-pressed', 'false')
    }
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_layout_id: null, p_angle: null })
  })

  it('asks for the angle of a board that has two, and does not send without it', async () => {
    const sheet = await openSheet()
    fireEvent.click(board('MoonBoard 2016'))
    expect(sheet.getByText('Choose its angle too.')).toBeInTheDocument()
    expect(send()).toBeDisabled()
    fireEvent.click(send())
    expect(h.rpc).toHaveLength(0)
    fireEvent.click(angles().getByRole('button', { name: '25°' }))
    expect(sheet.queryByText('Choose its angle too.')).toBeNull()
    fireEvent.click(send())
    await waitFor(() => expect(h.rpc).toHaveLength(1))
    expect(sentArgs()).toMatchObject({ p_layout_id: 2, p_angle: 25 })
  })

  it('disables "Send" and shows progress while the call runs, and sends once', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    await openSheet()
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

  it('on sent closes, confirms, and remembers the gym for the page load', async () => {
    const onSent = vi.fn()
    await openSheet({ onSent })
    expect(hasFlaggedGym('gym-0002')).toBe(false)
    fireEvent.click(send())
    await waitFor(() => expect(dialog()).toBeNull())
    expect(toast.success).toHaveBeenCalledWith('Thanks. We will check the setup listed for Karbin.')
    expect(onSent).toHaveBeenCalledTimes(1)
    expect(hasFlaggedGym('gym-0002')).toBe(true)
    expect(hasFlaggedGym('gym-0005')).toBe(false)
  })

  it('on already sent closes with its own line and remembers the gym', async () => {
    h.answer = { result: 'already_sent' }
    const onSent = vi.fn()
    await openSheet({ onSent })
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
  ])('on %s shows its line and stays open, with what was typed', async (_name, answer, line) => {
    h.answer = answer
    const onSent = vi.fn()
    const sheet = await openSheet({ onSent })
    fireEvent.change(note(), { target: { value: 'Wrong board' } })
    fireEvent.click(send())
    expect(await sheet.findByRole('alert')).toHaveTextContent(line)
    expect(dialog()).not.toBeNull()
    expect(note()).toHaveValue('Wrong board')
    expect(send()).toBeEnabled()
    expect(onSent).not.toHaveBeenCalled()
    expect(hasFlaggedGym('gym-0002')).toBe(false)
    expect(toast.success).not.toHaveBeenCalled()
    expect(toast.info).not.toHaveBeenCalled()
  })

  it('sends nothing on a build where sending is off, and says it was not sent', async () => {
    localStorage.removeItem(GYM_REPORTS_DEV_KEY)
    const sheet = await openSheet()
    fireEvent.click(send())
    expect(await sheet.findByRole('alert')).toHaveTextContent('Not sent.')
    expect(h.rpc).toHaveLength(0)
  })

  it('starts empty again on the next visit', async () => {
    h.answer = { result: 'limit' }
    const sheet = await openSheet()
    fireEvent.click(board('MoonBoard 2016'))
    fireEvent.click(angles().getByRole('button', { name: '40°' }))
    fireEvent.change(note(), { target: { value: 'Wrong board' } })
    fireEvent.click(send())
    await sheet.findByRole('alert')
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(dialog()).toBeNull())
    fireEvent.click(action())
    await screen.findByRole('dialog', { name: 'What is not correct?' })
    expect(note()).toHaveValue('')
    expect(board('MoonBoard 2016')).toHaveAttribute('aria-pressed', 'false')
    expect(screen.queryByRole('alert')).toBeNull()
  })

  it('an answer that comes after the sheet was closed leaves the next visit clean', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.answer = { result: 'limit' }
    await openSheet()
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
    await screen.findByRole('dialog', { name: 'What is not correct?' })
    expect(screen.queryByRole('alert')).toBeNull()
    expect(note()).toHaveValue('')
    expect(send()).toBeEnabled()
  })

  it('an answer for an earlier visit does not close a sheet that was opened again', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    const onSent = vi.fn()
    await openSheet({ onSent })
    fireEvent.click(send())
    await screen.findByRole('button', { name: 'Sending' })
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(dialog()).toBeNull())
    fireEvent.click(action())
    await screen.findByRole('dialog', { name: 'What is not correct?' })
    await act(async () => {
      release()
      await h.hold
    })
    await act(async () => {})

    // The flag did go out: it is remembered and confirmed, whatever the sheet shows now.
    expect(hasFlaggedGym('gym-0002')).toBe(true)
    expect(toast.success).toHaveBeenCalledWith('Thanks. We will check the setup listed for Karbin.')
    expect(onSent).toHaveBeenCalledTimes(1)
    expect(dialog()).not.toBeNull()
  })

  it('moves focus in on open and back to the action on close', async () => {
    await openSheet()
    await waitFor(() => expect(screen.getByRole('dialog')).toContainElement(document.activeElement as HTMLElement))
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(dialog()).toBeNull())
    await waitFor(() => expect(action()).toHaveFocus())
  })

  it('has a note field that does not zoom the page on an iPhone', async () => {
    await openSheet()
    expect(note().className).toMatch(/\btext-base\b/)
    expect(note().className).toMatch(/\bmd:text-sm\b/)
  })

  it('takes one history entry while open and closes on Back', async () => {
    await openSheet()
    expect(window.history.state).toMatchObject({ gymFlag: true })
    act(() => {
      window.history.replaceState({ ...window.history.state, gymFlag: undefined }, '')
      window.dispatchEvent(new PopStateEvent('popstate'))
    })
    await waitFor(() => expect(dialog()).toBeNull())
  })

  it('pops its own history entry when it is closed from its own controls', async () => {
    await openSheet()
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(window.history.back).toHaveBeenCalledTimes(1))
  })
})
