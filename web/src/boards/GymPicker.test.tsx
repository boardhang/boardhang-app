import { useRef, useState } from 'react'
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Gym } from '../gyms/gymsStore'
import { GYM_PICKER_LIMIT, GymPicker } from './GymPicker'

const IKSU: Gym = { id: 'gym-0003', name: 'IKSU Sport', city: 'Umeå', country: 'Sweden', lat: 63.818, lng: 20.318 }
const ROCK: Gym = { id: 'gym-0007', name: 'Rock & Klätter', city: 'Umeå', country: 'Sweden', lat: 63.8, lng: 20.3 }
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
const REPORTED: Gym = {
  id: 'gym-0006',
  name: 'Klatreverket',
  city: 'Oslo',
  country: 'Norway',
  lat: 59.95,
  lng: 10.78,
  state: 'reported',
  layoutId: 5,
  angle: 40,
  boardName: 'MoonBoard Masters 2019',
}
const GYMS = [IKSU, ROCK, KARBIN, REPORTED]

// history.back() is mocked: jsdom's real traversal is async and would fire stray popstates
// into later tests (see useHistoryBackClose.test.ts).
beforeEach(() => {
  vi.spyOn(window.history, 'back').mockImplementation(() => {})
})
afterEach(() => {
  vi.restoreAllMocks()
  window.history.replaceState({}, '')
})

/** The picker behind a row button, as the setup page mounts it. */
function Harness({ gyms = GYMS, loading = false, onPick = () => {} }: { gyms?: Gym[]; loading?: boolean; onPick?: (gym: Gym) => void }) {
  const [open, setOpen] = useState(false)
  const row = useRef<HTMLButtonElement>(null)
  return (
    <>
      <button ref={row} type="button" onClick={() => setOpen(true)}>
        Choose a gym
      </button>
      <GymPicker open={open} onOpenChange={setOpen} gyms={gyms} loading={loading} onPick={onPick} returnFocusTo={row} />
    </>
  )
}

// `hidden`: while the sheet is open the page behind it is hidden from assistive tech.
const row = () => screen.getByRole('button', { name: 'Choose a gym', hidden: true })

async function openPicker(props: Parameters<typeof Harness>[0] = {}) {
  render(<Harness {...props} />)
  fireEvent.click(row())
  return within(await screen.findByRole('dialog', { name: 'Which gym?' }))
}

const searchBox = () => screen.getByRole('searchbox', { name: 'Search a gym or a city' })
const type = (text: string) => fireEvent.change(searchBox(), { target: { value: text } })
const results = () => screen.queryAllByRole('button').filter((b) => b.hasAttribute('data-gym'))

describe('GymPicker', () => {
  it('opens on a prompt to type, with no list', async () => {
    const sheet = await openPicker()
    expect(sheet.getByText('Type the name of a gym or a city.')).toBeInTheDocument()
    expect(results()).toHaveLength(0)
  })

  it('finds the Umeå gyms for "umea"', async () => {
    await openPicker()
    type('umea')
    expect(results().map((b) => b.getAttribute('data-gym'))).toEqual(['gym-0003', 'gym-0007'])
    expect(screen.queryByText('Type the name of a gym or a city.')).toBeNull()
  })

  it('shows a match’s listed setup when it has one, and whose word it is', async () => {
    await openPicker()
    type('karbin')
    expect(results()[0]).toHaveAccessibleName('Karbin, Stockholm, Sweden. MoonBoard 2024 · 25°')
    type('klatreverket')
    expect(results()[0]).toHaveAccessibleName(
      'Klatreverket, Oslo, Norway. MoonBoard Masters 2019 · 40°. Reported by a climber',
    )
    type('iksu')
    expect(results()[0]).toHaveAccessibleName('IKSU Sport, Umeå, Sweden')
  })

  it('says that only listed gyms can be chosen when nothing matches', async () => {
    const sheet = await openPicker()
    type('zzzz')
    expect(results()).toHaveLength(0)
    expect(sheet.getByText('No gym matches. Only gyms on the list can be chosen')).toBeInTheDocument()
  })

  it('shows placeholders while the list loads', async () => {
    const sheet = await openPicker({ gyms: [], loading: true })
    expect(sheet.getAllByTestId('gym-picker-placeholder').length).toBeGreaterThan(0)
    expect(sheet.queryByText('Type the name of a gym or a city.')).toBeNull()
    type('umea')
    expect(sheet.getAllByTestId('gym-picker-placeholder').length).toBeGreaterThan(0)
    expect(sheet.queryByText(/No gym matches/)).toBeNull()
  })

  it('cuts a long list of matches and says so', async () => {
    const many: Gym[] = Array.from({ length: GYM_PICKER_LIMIT + 5 }, (_, i) => ({
      id: `gym-1${String(i).padStart(3, '0')}`,
      name: `Sydney Wall ${i}`,
      city: 'Sydney',
      country: 'Australia',
      lat: -33.87,
      lng: 151.2,
    }))
    const sheet = await openPicker({ gyms: many })
    type('sydney')
    expect(results()).toHaveLength(GYM_PICKER_LIMIT)
    expect(sheet.getByText(`Showing the first ${GYM_PICKER_LIMIT}. Keep typing to narrow the list.`)).toBeInTheDocument()
  })

  it('hands the picked gym over and closes', async () => {
    const onPick = vi.fn()
    await openPicker({ onPick })
    type('iksu')
    fireEvent.click(results()[0])
    expect(onPick).toHaveBeenCalledWith(IKSU)
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
  })

  it('starts each visit with an empty search', async () => {
    await openPicker()
    type('umea')
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    fireEvent.click(row())
    await screen.findByRole('dialog', { name: 'Which gym?' })
    expect(searchBox()).toHaveValue('')
    expect(results()).toHaveLength(0)
  })

  it('moves focus to the search field on open and back to the row on close', async () => {
    await openPicker()
    await waitFor(() => expect(searchBox()).toHaveFocus())
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    await waitFor(() => expect(row()).toHaveFocus())
  })

  it('has a search field that does not zoom the page on an iPhone', async () => {
    await openPicker()
    expect(searchBox().className).toMatch(/\btext-base\b/)
    expect(searchBox().className).toMatch(/\bmd:text-sm\b/)
  })

  it('takes one history entry while open, and Back closes it', async () => {
    const before = window.history.length
    await openPicker()
    expect(window.history.state?.gymPicker).toBe(true)
    expect(window.history.length).toBe(before + 1)

    // Back: the entry under the sheet's does not carry its key.
    act(() => {
      window.history.replaceState({ ...window.history.state, gymPicker: undefined }, '')
      window.dispatchEvent(new PopStateEvent('popstate'))
    })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
  })

  it('pops its own history entry when it is closed from its own controls', async () => {
    await openPicker()
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(window.history.back).toHaveBeenCalledTimes(1))
  })
})
