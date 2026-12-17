import { describe, expect, it } from 'vitest'
import {
  appAddBoardUrl,
  appMapGymUrl,
  appMapRegionUrl,
  appMapUrl,
  boardKnown,
  boardKnownCount,
  boardLine,
  boardsInWords,
  boardTypeCount,
  boardUrl,
  createDirectory,
  directory,
  holdSetLine,
  instagramUrl,
  inWords,
  regionView,
  shownBoards,
  tellUsHref,
  tellUsLabel,
  type Gym,
  type GymBoard,
} from './gyms'

function gym(n: number, over: Partial<Gym> = {}): Gym {
  return {
    id: `gym-${String(n).padStart(4, '0')}`,
    slug: `gym-${n}`,
    countrySlug: 'sweden',
    citySlug: 'stockholm',
    name: `Gym ${n}`,
    country: 'Sweden',
    city: 'Stockholm',
    lat: 59.3,
    lng: 18,
    address: null,
    website: null,
    instagram: null,
    led: null,
    state: 'unconfirmed',
    boards: [],
    ...over,
  }
}

function board(over: Partial<GymBoard> = {}): GymBoard {
  return {
    layoutId: 3,
    angle: 40,
    boardName: 'MoonBoard 2024',
    holdSets: null,
    state: 'confirmed',
    holdSetNames: null,
    ...over,
  }
}

const confirmed = (n: number, over: Partial<Gym> = {}) => gym(n, { state: 'confirmed', boards: [board()], ...over })
const reported = (n: number, over: Partial<Gym> = {}) =>
  gym(n, { state: 'reported', boards: [board({ state: 'reported' })], ...over })

describe('createDirectory', () => {
  const dir = createDirectory([
    gym(1),
    confirmed(2),
    gym(3, { state: 'closed' }),
    gym(4, { citySlug: 'umea', city: 'Umeå' }),
    gym(5, { countrySlug: 'norway', country: 'Norway', citySlug: 'oslo', city: 'Oslo', state: 'closed' }),
  ])

  it('groups gyms by country and city, names sorted', () => {
    expect(dir.countries.map((c) => c.name)).toEqual(['Norway', 'Sweden'])
    expect(dir.country('sweden')?.cities.map((c) => c.name)).toEqual(['Stockholm', 'Umeå'])
    expect(dir.city('sweden', 'stockholm')?.path).toBe('/gyms/sweden/stockholm')
  })

  it('leaves closed gyms out of lists and counts but keeps their page', () => {
    expect(dir.listed.map((g) => g.id)).toEqual(['gym-0001', 'gym-0002', 'gym-0004'])
    expect(dir.city('sweden', 'stockholm')?.listed.map((g) => g.id)).toEqual(['gym-0001', 'gym-0002'])
    expect(dir.gym('sweden', 'stockholm', 'gym-3')?.state).toBe('closed')
    expect(dir.country('norway')?.listed).toEqual([])
    expect(dir.city('norway', 'oslo')?.gyms).toHaveLength(1)
  })

  it('finds nothing for an address that is not in the data', () => {
    expect(dir.country('finland')).toBeUndefined()
    expect(dir.city('sweden', 'oslo')).toBeUndefined()
    expect(dir.gym('sweden', 'stockholm', 'nope')).toBeUndefined()
    expect(dir.gym('norway', 'stockholm', 'gym-1')).toBeUndefined()
  })

  it('finds a gym through its frozen slugs after its display city was corrected', () => {
    const moved = createDirectory([gym(1), gym(2), gym(3, { city: 'Solna', name: 'Renamed Gym' })])
    const found = moved.gym('sweden', 'stockholm', 'gym-3')
    expect(found?.city).toBe('Solna')
    expect(moved.gymPath(found as Gym)).toBe('/gyms/sweden/stockholm/gym-3')
    // The page for the address keeps the name most of its gyms carry.
    expect(moved.city('sweden', 'stockholm')?.name).toBe('Stockholm')
    expect(moved.city('sweden', 'solna')).toBeUndefined()
  })
})

describe('the committed list', () => {
  it('gives every gym a page address that finds it again', () => {
    expect(directory.gyms.length).toBeGreaterThan(600)
    for (const g of directory.gyms) {
      expect(directory.gym(g.countrySlug, g.citySlug, g.slug)?.id).toBe(g.id)
    }
  })
})

describe('the committed list', () => {
  it('gives every gym one of the four states, and a board to every reported or confirmed one', () => {
    for (const g of directory.gyms) {
      expect(['unconfirmed', 'reported', 'confirmed', 'closed']).toContain(g.state)
      expect(shownBoards(g).length > 0, g.id).toBe(boardKnown(g))
      expect(shownBoards(g), g.id).toEqual(g.boards)
      for (const b of g.boards) {
        expect(b.boardName, g.id).toBeTruthy()
        expect(b.holdSetNames?.length ?? 0, g.id).toBe(b.holdSets?.length ?? 0)
      }
    }
  })

  it('holds no board a climber reported for a confirmed gym', () => {
    for (const g of directory.gyms) {
      if (g.state === 'confirmed') expect(g.boards.map((b) => b.state), g.id).not.toContain('reported')
    }
  })

  it('holds no Instagram handle the site would not link', () => {
    for (const g of directory.gyms) {
      if (g.instagram !== null) expect(instagramUrl(g.instagram), g.id).not.toBeNull()
    }
  })
})

describe('shownBoards', () => {
  const m2017 = board({ layoutId: 4, angle: 25, boardName: 'MoonBoard Masters 2017' })
  const m2019 = board({ layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019' })

  it('is every board of a gym whose boards are all confirmed, or all reported, in the stored order', () => {
    expect(shownBoards(confirmed(1, { boards: [m2017, m2019] }))).toEqual([m2017, m2019])
    const both = [{ ...m2017, state: 'reported' as const }, { ...m2019, state: 'reported' as const }]
    expect(shownBoards(reported(1, { boards: both }))).toEqual(both)
  })

  it('AE10: leaves a board a climber reported out of a confirmed gym', () => {
    const mixed = confirmed(1, { boards: [{ ...m2017, state: 'reported' }, m2019] })
    expect(shownBoards(mixed)).toEqual([m2019])
  })

  it('is nothing for a gym whose board is not known, whatever the record holds', () => {
    expect(shownBoards(gym(1))).toEqual([])
    expect(shownBoards(gym(1, { boards: [m2019] }))).toEqual([])
    expect(shownBoards(gym(1, { state: 'closed', boards: [m2019] }))).toEqual([])
  })

  it('counts a gym with two boards once among the gyms whose board is known', () => {
    expect(boardKnownCount([confirmed(1, { boards: [m2017, m2019] }), gym(2)])).toBe(1)
  })

  it('names a board as one line', () => {
    expect(boardLine(m2017)).toBe('MoonBoard Masters 2017 · 25°')
  })
})

describe('boards in words', () => {
  const m2017 = board({ layoutId: 4, angle: 25, boardName: 'MoonBoard Masters 2017' })
  const m2019 = board({ layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019' })
  const tilting = [
    board({ layoutId: 2, angle: 40, boardName: 'MoonBoard 2016' }),
    board({ layoutId: 2, angle: 25, boardName: 'MoonBoard 2016' }),
  ]

  it('joins one, two and three things', () => {
    expect(inWords([])).toBe('')
    expect(inWords(['a'])).toBe('a')
    expect(inWords(['a', 'b'])).toBe('a and b')
    expect(inWords(['a', 'b', 'c'])).toBe('a, b and c')
  })

  it('names each board with its angle', () => {
    expect(boardsInWords([m2019])).toBe('a MoonBoard Masters 2019 set at 40°')
    expect(boardsInWords([m2017, m2019])).toBe('a MoonBoard Masters 2017 set at 25° and a MoonBoard Masters 2019 set at 40°')
    expect(boardsInWords([...tilting, board(), m2017, m2019])).toBe(
      'a MoonBoard 2016 set at 40° and 25°, a MoonBoard 2024 set at 40°, a MoonBoard Masters 2017 set at 25° and a MoonBoard Masters 2019 set at 40°',
    )
  })

  it('counts a wall that tilts as one board type, named once with both angles', () => {
    expect(boardTypeCount(tilting)).toBe(1)
    expect(boardsInWords(tilting)).toBe('a MoonBoard 2016 set at 40° and 25°')
    expect(boardTypeCount([m2017, m2019])).toBe(2)
    expect(boardTypeCount([])).toBe(0)
  })
})

describe('a reported gym', () => {
  const dir = createDirectory([gym(1), reported(2), confirmed(3), gym(4, { state: 'closed' })])

  it('is listed like any gym that is not closed', () => {
    expect(dir.listed.map((g) => g.state)).toEqual(['unconfirmed', 'reported', 'confirmed'])
  })

  it('counts as a gym whose board is known, together with the confirmed ones', () => {
    expect(boardKnown(reported(2))).toBe(true)
    expect(boardKnown(confirmed(3))).toBe(true)
    expect(boardKnown(gym(1))).toBe(false)
    expect(boardKnown(gym(4, { state: 'closed' }))).toBe(false)
    expect(boardKnownCount(dir.listed)).toBe(2)
    expect(boardKnownCount([gym(1)])).toBe(0)
  })

  it('reads as a correction in the "Tell us" link, and can be opened on the app map', () => {
    expect(tellUsLabel(reported(2))).toBe('Something wrong? Tell us')
    expect(appMapGymUrl(reported(2), true)).toBe('https://www.boardhang.app/boards/find?gym=gym-0002')
  })
})

describe('holdSetLine', () => {
  const sets = { holdSets: [1, 2, 5], holdSetNames: ['Original School Holds', 'Hold Set A', 'Wooden Holds'] }

  it('names the hold sets of a confirmed and of a reported board, in the order of the record', () => {
    expect(holdSetLine(board(sets))).toBe('Original School Holds, Hold Set A, Wooden Holds')
    expect(holdSetLine(board({ state: 'reported', ...sets }))).toBe('Original School Holds, Hold Set A, Wooden Holds')
  })

  it('is nothing when the hold sets are not known', () => {
    expect(holdSetLine(board())).toBeNull()
    expect(holdSetLine(board({ state: 'reported' }))).toBeNull()
    expect(holdSetLine(board({ holdSets: [], holdSetNames: [] }))).toBeNull()
  })
})

describe('tellUsHref', () => {
  it('encodes a name with & and non-Latin characters; the subject is the id then the name', () => {
    const href = tellUsHref(gym(7, { name: 'Rock & 闷头 Klättring' }))
    expect(href.startsWith('mailto:hello@boardhang.app?subject=')).toBe(true)
    expect(href).not.toContain('Rock & ')
    const query = new URLSearchParams(href.slice(href.indexOf('?') + 1))
    expect(query.get('subject')).toBe('gym-0007 Rock & 闷头 Klättring')
    expect(query.get('body')).toContain('Gym: Rock & 闷头 Klättring, Stockholm, Sweden (gym-0007)')
    expect([...query.keys()]).toEqual(['subject', 'body'])
  })

  it('does not ask which board a closed gym has', () => {
    const body = new URLSearchParams(tellUsHref(gym(3, { state: 'closed' })).split('?')[1]).get('body')
    expect(body).toContain('(gym-0003)')
    expect(body).not.toContain('Which MoonBoard')
    expect(tellUsLabel(gym(3, { state: 'closed' }))).toBe('Something wrong? Tell us')
  })

  it('reads as a lead on an unconfirmed gym and as a correction on a confirmed one', () => {
    expect(tellUsLabel(gym(1))).toBe('Been here? Tell us which board it has')
    expect(tellUsLabel(confirmed(1))).toBe('Something wrong? Tell us')
  })
})

describe('boardUrl', () => {
  it('omits angle for the default angle and includes it otherwise', () => {
    expect(boardUrl(board())).toBe('https://www.boardhang.app/board/3/catalog')
    expect(boardUrl(board({ angle: 25 }))).toBe('https://www.boardhang.app/board/3/catalog?angle=25')
  })

  it('opens a reported board with the same link a confirmed one gets', () => {
    expect(boardUrl(board({ state: 'reported' }))).toBe('https://www.boardhang.app/board/3/catalog')
    expect(boardUrl(board({ state: 'reported', angle: 25 }))).toBe('https://www.boardhang.app/board/3/catalog?angle=25')
  })

  it('opens each of two boards on its own board and angle', () => {
    const boards = [board({ layoutId: 4, angle: 25 }), board({ layoutId: 5, angle: 40 })]
    expect(boards.map(boardUrl)).toEqual([
      'https://www.boardhang.app/board/4/catalog?angle=25',
      'https://www.boardhang.app/board/5/catalog',
    ])
  })
})

describe('instagramUrl', () => {
  const thirty = 'a'.repeat(30)

  it('is the profile of a plain handle', () => {
    expect(instagramUrl('blocschmiede')).toBe('https://www.instagram.com/blocschmiede/')
    expect(instagramUrl('a')).toBe('https://www.instagram.com/a/')
    expect(instagramUrl('_boulder.halle_9')).toBe('https://www.instagram.com/_boulder.halle_9/')
    expect(instagramUrl(thirty)).toBe(`https://www.instagram.com/${thirty}/`)
  })

  it('is nothing for a gym with no handle', () => {
    expect(instagramUrl(null)).toBeNull()
    expect(instagramUrl('')).toBeNull()
  })

  it('refuses anything that is not a plain handle, so a bad record cannot become another link', () => {
    for (const bad of [
      `${thirty}a`,
      'Name',
      '.name',
      'name.',
      'na/me',
      'x/../evil',
      'na me',
      ' name',
      '@name',
      'name?x=1',
      'name#x',
      'https://www.instagram.com/name/',
    ]) {
      expect(instagramUrl(bad), JSON.stringify(bad)).toBeNull()
    }
  })

  it('refuses a handle with a line break after it', () => {
    expect(instagramUrl('name\n')).toBeNull()
    expect(instagramUrl('name\r\n')).toBeNull()
    expect(instagramUrl('name\nother')).toBeNull()
  })
})

describe('map links', () => {
  it('return nothing while the app map is not live', () => {
    expect(appMapUrl(false)).toBeNull()
    expect(appMapGymUrl(confirmed(1), false)).toBeNull()
    expect(appMapRegionUrl([confirmed(1)], false)).toBeNull()
    expect(appAddBoardUrl(gym(1), false)).toBeNull()
  })

  it('are on in this build', () => {
    expect(appMapUrl()).toBe('https://www.boardhang.app/boards/find')
    expect(appMapGymUrl(confirmed(1))).toBe('https://www.boardhang.app/boards/find?gym=gym-0001')
    expect(appMapRegionUrl([confirmed(1)])).toMatch(/\/boards\/find\?ll=59\.3,18&z=12$/)
    expect(appAddBoardUrl(gym(1))).toBe('https://www.boardhang.app/boards/add?gym=gym-0001')
  })

  it('open the map on a gym, or on a region by centre and zoom', () => {
    expect(appMapUrl(true)).toBe('https://www.boardhang.app/boards/find')
    expect(appMapGymUrl(confirmed(12), true)).toBe('https://www.boardhang.app/boards/find?gym=gym-0012')
    expect(appMapGymUrl(reported(12), true)).toBe('https://www.boardhang.app/boards/find?gym=gym-0012')
    expect(appMapGymUrl(gym(12, { state: 'closed' }), true)).toBeNull()
    expect(appMapRegionUrl([confirmed(1, { lat: 59.3, lng: 18.06 })], true)).toBe(
      'https://www.boardhang.app/boards/find?ll=59.3,18.06&z=12',
    )
    expect(appMapRegionUrl([], true)).toBeNull()
  })

  it('leave out a gym with no known board: the app map does not show it', () => {
    expect(appMapGymUrl(gym(12), true)).toBeNull()
    expect(appMapRegionUrl([gym(1), gym(2)], true)).toBeNull()
    // The region is that of the gyms with a board, not of all of them.
    expect(appMapRegionUrl([confirmed(1, { lat: 59.3, lng: 18.06 }), gym(2, { lat: 10, lng: 10 })], true)).toBe(
      'https://www.boardhang.app/boards/find?ll=59.3,18.06&z=12',
    )
  })

  it('link a gym with no board to the add-board flow with it chosen, and no other gym', () => {
    expect(appAddBoardUrl(gym(7), true)).toBe('https://www.boardhang.app/boards/add?gym=gym-0007')
    expect(appAddBoardUrl(confirmed(7), true)).toBeNull()
    expect(appAddBoardUrl(reported(7), true)).toBeNull()
    expect(appAddBoardUrl(gym(7, { state: 'closed' }), true)).toBeNull()
  })

  it('zooms out as the gyms spread', () => {
    const city = regionView([gym(1, { lat: 59.3, lng: 18.0 }), gym(2, { lat: 59.35, lng: 18.1 })])
    const country = regionView([gym(1, { lat: 55.6, lng: 13.0 }), gym(2, { lat: 67.85, lng: 20.2 })])
    const world = regionView([gym(1, { lat: -37, lng: -122 }), gym(2, { lat: 60, lng: 140 })])
    expect(city.zoom).toBeGreaterThan(country.zoom)
    expect(country.zoom).toBeGreaterThan(world.zoom)
    expect(world.zoom).toBe(1)
    expect(country).toMatchObject({ lat: 61.725, lng: 16.6 })
  })
})
