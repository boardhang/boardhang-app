// The gym directory's pages, rendered to HTML over a fixture with one gym of each state and
// three gyms with two boards. The pages read the gyms table through `getDirectory()`, which
// is mocked here to build the directory from the fixture, so no test reaches the network.

import type { Metadata } from 'next'
import { renderToStaticMarkup } from 'react-dom/server'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Gym, GymBoard } from './gyms'

/** The app-map switch as the pages see it: the real value, unless a block turns it on to
 *  test the links the pages carry once the app's map ships. */
const appMap = vi.hoisted(() => ({ live: null as boolean | null }))

vi.mock('./gym-indexing', async (importOriginal) => {
  const real = await importOriginal<typeof import('./gym-indexing')>()
  return {
    ...real,
    get APP_MAP_LIVE() {
      return appMap.live ?? real.APP_MAP_LIVE
    },
  }
})

/** Turns the app-map switch on for the tests of the enclosing block. */
function withAppMapLive(): void {
  beforeEach(() => {
    appMap.live = true
  })
  afterEach(() => {
    appMap.live = null
  })
}

/** The gyms `getDirectory()` serves: the fixture below, which a test may add a gym to. */
const table = vi.hoisted(() => ({ gyms: [] as Gym[] }))

vi.mock('./gyms', async (importOriginal) => {
  const real = await importOriginal<typeof import('./gyms')>()
  const base = {
    countrySlug: 'sweden',
    citySlug: 'stockholm',
    country: 'Sweden',
    city: 'Stockholm',
    lat: 59.3,
    lng: 18,
    address: null,
    website: null,
    instagram: null,
    led: null,
    boards: [],
    photos: [],
  }
  /** A photo as the gym read gives it: its address in the bucket, its description, its credit. */
  const photo = (path: string, alt: string, credit: string | null = null) => ({
    src: `https://project.example.test/storage/v1/object/public/gym-photos/${path}`,
    alt,
    credit,
  })
  const sets = { holdSets: [1, 2], holdSetNames: ['Hold Set D', 'Wooden Holds'] }
  /** A MoonBoard 2024 at 25° unless `over` says otherwise. */
  const board = (state: GymBoard['state'], over: Partial<GymBoard> = {}): GymBoard => ({
    layoutId: 3,
    angle: 25,
    boardName: 'MoonBoard 2024',
    holdSets: null,
    state,
    holdSetNames: null,
    ...over,
  })
  const m2017 = { layoutId: 4, angle: 25, boardName: 'MoonBoard Masters 2017' }
  const m2019 = { layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019' }
  const m2016 = { layoutId: 2, boardName: 'MoonBoard 2016' }
  const goteborg = { citySlug: 'goteborg', city: 'Göteborg' }
  const fixture: Gym[] = [
    // A handle and neither an address nor a website.
    {
      ...base,
      id: 'gym-0001',
      slug: 'unconfirmed-gym',
      name: 'Unconfirmed Gym',
      state: 'unconfirmed',
      instagram: 'unconfirmed.gym',
      // The public list says it has LED lights; the page does not repeat it.
      led: true,
    },
    {
      ...base,
      id: 'gym-0002',
      slug: 'reported-gym',
      name: 'Reported Gym',
      state: 'reported',
      boards: [board('reported', sets)],
    },
    {
      ...base,
      id: 'gym-0003',
      slug: 'confirmed-gym',
      name: 'Confirmed Gym',
      state: 'confirmed',
      website: 'https://www.confirmed.example/',
      instagram: 'confirmed_gym',
      boards: [board('confirmed', sets)],
      photos: [
        photo('gym-0003/aaaaaaaaaaaaaaaa.jpg', 'The board at Confirmed Gym'),
        photo('gym-0003/bbbbbbbbbbbbbbbb.jpg', 'The training room', 'Ada Example'),
        photo('gym-0003/cccccccccccccccc.jpg', 'The door', 'Ada Example'),
      ],
    },
    // A closed gym keeps its photos in the table; its page shows none.
    {
      ...base,
      id: 'gym-0004',
      slug: 'closed-gym',
      name: 'Closed Gym',
      state: 'closed',
      photos: [photo('gym-0004/dddddddddddddddd.jpg', 'The board before it went')],
    },
    // A confirmed Stockholm gym the public list says has LED lights.
    {
      ...base,
      id: 'gym-0005',
      slug: 'bare-confirmed-gym',
      name: 'Bare Confirmed Gym',
      state: 'confirmed',
      led: true,
      // A handle no check would let into the list: no row is built from it.
      instagram: 'x/../evil',
      boards: [board('confirmed')],
      photos: [photo('gym-0005/eeeeeeeeeeeeeeee.jpg', 'The only photo', 'Bo Example')],
    },
    {
      ...base,
      id: 'gym-0006',
      slug: 'bare-reported-gym',
      name: 'Bare Reported Gym',
      state: 'reported',
      boards: [board('reported')],
    },
    // A city whose only gym is reported.
    {
      ...base,
      id: 'gym-0007',
      slug: 'lone-gym',
      name: 'Lone Gym',
      state: 'reported',
      citySlug: 'umea',
      city: 'Umeå',
      boards: [board('reported')],
    },
    // A city of gyms with two boards. Both confirmed:
    {
      ...base,
      ...goteborg,
      id: 'gym-0008',
      slug: 'two-boards-gym',
      name: 'Two Boards Gym',
      state: 'confirmed',
      led: true,
      boards: [board('confirmed', m2017), board('confirmed', { ...m2019, ...sets })],
    },
    // One confirmed and one a climber reported. The publish script leaves the second out of
    // the site copy; here it is in, to show the pages leave it out too.
    {
      ...base,
      ...goteborg,
      id: 'gym-0009',
      slug: 'mixed-gym',
      name: 'Mixed Gym',
      state: 'confirmed',
      boards: [board('reported', m2017), board('confirmed', m2019)],
    },
    // A wall that tilts, both angles reported.
    {
      ...base,
      ...goteborg,
      id: 'gym-0010',
      slug: 'tilting-gym',
      name: 'Tilting Gym',
      state: 'reported',
      boards: [board('reported', { ...m2016, angle: 40 }), board('reported', { ...m2016, angle: 25 })],
    },
  ]
  table.gyms = fixture
  // Not cached, unlike the real one: a gym a test adds is read on the next render.
  return { ...real, getDirectory: async () => real.createDirectory(table.gyms) }
})

const gymPage = await import('@/app/gyms/[country]/[city]/[gym]/page')
const cityPage = await import('@/app/gyms/[country]/[city]/page')
const countryPage = await import('@/app/gyms/[country]/page')
const frontPage = await import('@/app/gyms/page')
const { gymSitemapPaths } = await import('./gym-indexing')
const sitemap = await import('@/app/sitemap')
const { getDirectory } = await import('./gyms')
const directory = await getDirectory()
const { hasAppleMaps } = await import('@/components/gym-directions')
const { pinsFor } = await import('@/components/gym-parts')

const NOINDEX = { index: false, follow: true }

/** The text a visitor reads: tags out, entities back. */
function text(html: string): string {
  return html
    .replace(/<[^>]+>/g, ' ')
    .replace(/&#x27;/g, "'")
    .replace(/&amp;/g, '&')
    .replace(/\s+/g, ' ')
}

/** A gym page's own board block. The list of other gyms under it has links of its own. */
function ownBlock(html: string): string {
  return html.slice(html.indexOf('<section'), html.indexOf('</section>'))
}

/** A gym page down to its list of other gyms, the first list after its own board block. */
function aboveTheList(html: string): string {
  const end = html.indexOf('<ul', Math.max(0, html.indexOf('</section>')))
  return end === -1 ? html : html.slice(0, end)
}

/** How a board's row link is named, for a screen reader: which board it opens. */
const OPEN = 'aria-label="Open this board in Boardhang: '

/** How many times `part` is in `whole`. */
function count(whole: string, part: string): number {
  return whole.split(part).length - 1
}

/** The row of the gym with this name in its city's list. */
async function row(name: string, city = 'stockholm'): Promise<string> {
  const params = Promise.resolve({ country: 'sweden', city })
  const html = renderToStaticMarkup(await cityPage.default({ params }))
  return html.split('<li').find((part) => part.includes(`>${name}</a>`)) ?? ''
}

async function gym(slug: string, city = 'stockholm'): Promise<{ html: string; text: string; meta: Metadata }> {
  const params = Promise.resolve({ country: 'sweden', city, gym: slug })
  const html = renderToStaticMarkup(await gymPage.default({ params }))
  return { html, text: text(html), meta: await gymPage.generateMetadata({ params }) }
}

describe('a reported gym page', () => {
  it('shows the board, the angle and the hold sets', async () => {
    const page = await gym('reported-gym')
    expect(page.text).toContain('MoonBoard 2024')
    expect(page.text).toContain('Set at 25°')
    expect(page.text).toContain('Hold sets: Hold Set D, Wooden Holds')
  })

  it('says a climber reported it, and that we have not checked', async () => {
    const page = await gym('reported-gym')
    expect(page.text).toContain('Reported by a climber.')
    expect(page.text).toContain('We have not checked it ourselves yet.')
    // The list of other gyms below may say it; the gym's own block must not.
    const block = ownBlock(page.html)
    expect(block).toContain('Reported by a climber.')
    expect(block).not.toContain('Not confirmed')
  })

  it('opens the board in the app and keeps the "Tell us" link', async () => {
    const page = await gym('reported-gym')
    expect(page.html).toContain('href="https://www.boardhang.app/board/3/catalog?angle=25"')
    expect(page.html).toContain(`${OPEN}MoonBoard 2024 at 25°"`)
    expect(page.text).toContain('Something wrong? Tell us')
    expect(page.html).toMatch(/href="mailto:hello@boardhang\.app\?subject=gym-0002/)
  })

  it('is noindex, and absent from the sitemap', async () => {
    const page = await gym('reported-gym')
    expect(page.meta.robots).toEqual(NOINDEX)
    expect(page.meta.description).toContain('A climber reported that Reported Gym')
    expect(gymSitemapPaths(directory, true)).not.toContain('/gyms/sweden/stockholm/reported-gym')
  })

  it('shows no hold-set line when the hold sets are not known', async () => {
    const page = await gym('bare-reported-gym')
    expect(page.text).toContain('Reported by a climber.')
    expect(page.text).not.toContain('Hold sets')
  })
})

describe('a confirmed gym page', () => {
  it('shows the hold-set names when they are known, and is indexable', async () => {
    const page = await gym('confirmed-gym')
    expect(page.text).toContain('Hold sets: Hold Set D, Wooden Holds')
    expect(count(page.html, OPEN)).toBe(1)
    expect(page.meta.robots).toBeUndefined()
    expect(gymSitemapPaths(directory, true)).toContain('/gyms/sweden/stockholm/confirmed-gym')
  })

  it('shows no hold-set line when they are null', async () => {
    const page = await gym('bare-confirmed-gym')
    expect(page.text).toContain('MoonBoard 2024')
    expect(page.text).not.toContain('Hold sets')
  })

  it('does not carry the reported label in its own board block', async () => {
    const page = await gym('bare-confirmed-gym')
    const block = ownBlock(page.html)
    expect(block).toContain('MoonBoard 2024')
    expect(block).not.toContain('Reported by a climber')
    expect(block).not.toContain('We have not checked')
  })

  it('with one board: a row with its picture, linked and named, and the notes under it', async () => {
    const page = await gym('bare-confirmed-gym')
    const own = aboveTheList(page.html)
    expect(count(own, '<section')).toBe(1)
    expect(count(own, OPEN)).toBe(1)
    expect(own).toContain('src="/board-thumbs/3.webp"')
    const block = text(ownBlock(page.html))
    expect(block).toContain('Open the board to browse its problems')
    expect(block).toContain('Something wrong? Tell us')
    // The LED line is the list's word about the board; a gym with a known board shows the
    // board instead.
    expect(block).not.toContain('LED lights')
    expect(page.text).toContain('MoonBoard in Stockholm, Sweden')
    expect(page.meta.description).toBe(
      'Bare Confirmed Gym in Stockholm, Sweden has a MoonBoard 2024 set at 25°. Open the board in Boardhang to browse its problems and light them.',
    )
  })
})

describe('a gym page with several boards', () => {
  it('two confirmed boards: a row and a link each, with the right board and angle', async () => {
    const page = await gym('two-boards-gym', 'goteborg')
    const own = aboveTheList(page.html)
    expect(count(own, OPEN)).toBe(2)
    expect(own).toContain('src="/board-thumbs/4.webp"')
    expect(own).toContain('src="/board-thumbs/5.webp"')
    expect(own).toContain('href="https://www.boardhang.app/board/4/catalog?angle=25"')
    expect(own).toContain('href="https://www.boardhang.app/board/5/catalog"')
    // Each link says which board it opens.
    expect(own).toContain(`${OPEN}MoonBoard Masters 2017 at 25°"`)
    expect(own).toContain(`${OPEN}MoonBoard Masters 2019 at 40°"`)
    const words = text(own)
    expect(words.indexOf('MoonBoard Masters 2017')).toBeLessThan(words.indexOf('MoonBoard Masters 2019'))
    expect(words).toContain('Set at 25°')
    expect(words).toContain('Set at 40°')
    // The hold sets are the second board's own.
    expect(count(words, 'Hold sets: Hold Set D, Wooden Holds')).toBe(1)
    expect(words).not.toContain('Reported by a climber')
    expect(words).toContain('2 MoonBoards in Göteborg, Sweden')
  })

  it('says what is about the gym once, under the boards: "Tell us", and no LED line', async () => {
    const own = text(aboveTheList((await gym('two-boards-gym', 'goteborg')).html))
    expect(own).not.toContain('LED lights')
    expect(count(own, 'Something wrong? Tell us')).toBe(1)
    expect(count(own, 'Open a board to browse its problems')).toBe(1)
  })

  it('names both boards in its description, and is indexable and in the sitemap', async () => {
    const page = await gym('two-boards-gym', 'goteborg')
    expect(page.meta.description).toBe(
      'Two Boards Gym in Göteborg, Sweden has a MoonBoard Masters 2017 set at 25° and a MoonBoard Masters 2019 set at 40°. Open a board in Boardhang to browse its problems and light them.',
    )
    expect(page.meta.robots).toBeUndefined()
    expect(gymSitemapPaths(directory, true)).toContain('/gyms/sweden/goteborg/two-boards-gym')
  })

  it('AE10: a confirmed gym shows its confirmed board only, and is indexable', async () => {
    const page = await gym('mixed-gym', 'goteborg')
    const own = aboveTheList(page.html)
    expect(count(own, OPEN)).toBe(1)
    expect(own).toContain('href="https://www.boardhang.app/board/5/catalog"')
    expect(own).not.toContain('/board/4/catalog')
    expect(text(own)).not.toContain('Masters 2017')
    expect(text(own)).not.toContain('Reported by a climber')
    expect(text(own)).toContain('MoonBoard in Göteborg, Sweden')
    expect(page.meta.description).toBe(
      'Mixed Gym in Göteborg, Sweden has a MoonBoard Masters 2019 set at 40°. Open the board in Boardhang to browse its problems and light them.',
    )
    expect(page.meta.robots).toBeUndefined()
    expect(gymSitemapPaths(directory, true)).toContain('/gyms/sweden/goteborg/mixed-gym')
  })

  it('two reported boards: a row and the label each, noindex and absent from the sitemap', async () => {
    const page = await gym('tilting-gym', 'goteborg')
    const own = aboveTheList(page.html)
    expect(count(own, OPEN)).toBe(2)
    expect(count(own, 'Reported by a climber.')).toBe(2)
    expect(own).toContain('href="https://www.boardhang.app/board/2/catalog"')
    expect(own).toContain('href="https://www.boardhang.app/board/2/catalog?angle=25"')
    // A wall that tilts is one MoonBoard: the line under the name does not count its angles,
    // and the description names the board once.
    expect(text(own)).toContain('MoonBoard in Göteborg, Sweden')
    expect(text(own)).not.toContain('2 MoonBoards in Göteborg')
    expect(page.meta.description).toBe(
      'A climber reported that Tilting Gym in Göteborg, Sweden has a MoonBoard 2016 set at 40° and 25°. Open the board in Boardhang to browse its problems and light them.',
    )
    // The public list says nothing about LED lights here, so the page does not either.
    expect(text(own)).not.toContain('LED lights')
    expect(page.meta.robots).toEqual(NOINDEX)
    expect(gymSitemapPaths(directory, true)).not.toContain('/gyms/sweden/goteborg/tilting-gym')
  })
})

describe('a gym page’s details', () => {
  it('links the Instagram profile in a row after the website', async () => {
    const { html, text: words } = await gym('confirmed-gym')
    expect(html).toContain('<a href="https://www.instagram.com/confirmed_gym/" rel="nofollow noopener">@confirmed_gym</a>')
    expect(words).toMatch(/Website confirmed\.example Instagram @confirmed_gym/)
  })

  it('shows the list for a handle alone, with that one row', async () => {
    const { html, text: words } = await gym('unconfirmed-gym')
    expect(count(html, '<dl')).toBe(1)
    expect(count(html, '<dt')).toBe(1)
    expect(words).toContain('Instagram @unconfirmed.gym')
    expect(html).toContain('href="https://www.instagram.com/unconfirmed.gym/"')
  })

  it('shows no Instagram row, and no list, for a gym with nothing to list', async () => {
    const { html } = await gym('bare-reported-gym')
    expect(html).not.toContain('<dl')
    expect(html).not.toContain('instagram.com')
  })

  it('shows no Instagram row for a handle that is not a plain handle', async () => {
    const { html, text: words } = await gym('bare-confirmed-gym')
    expect(html).not.toContain('instagram.com')
    expect(words).not.toContain('evil')
    // It was the only detail, so there is no list at all.
    expect(html).not.toContain('<dl')
  })
})

describe('the other two states', () => {
  it('an unconfirmed gym page has the note, no board link, and is noindex', async () => {
    const page = await gym('unconfirmed-gym')
    expect(page.text).toContain('Not confirmed')
    expect(page.text).toContain('Been here? Tell us which board it has')
    expect(page.text).not.toContain('LED')
    expect(ownBlock(page.html)).not.toContain('/catalog')
    expect(page.meta.robots).toEqual(NOINDEX)
  })

  it('a closed gym page has the note, no board link, and is noindex', async () => {
    const page = await gym('closed-gym')
    expect(page.text).toContain('Closed')
    expect(ownBlock(page.html)).not.toContain('https://www.boardhang.app/board/')
    expect(page.meta.robots).toEqual(NOINDEX)
  })
})

describe('the list pages', () => {
  it('a city lists a reported gym with its board and the label, and counts it as known', async () => {
    const params = Promise.resolve({ country: 'sweden', city: 'stockholm' })
    const out = text(renderToStaticMarkup(await cityPage.default({ params })))
    expect(out).toContain('5 gyms in Stockholm, Sweden have a MoonBoard.')
    expect(out).not.toContain('so far')
    expect(out).toContain('MoonBoard 2024 · 25° Reported by a climber')
    // No legend above the map.
    expect(out).not.toContain('Board known: confirmed by us')
    expect(out).not.toContain('Closed Gym')
  })

  it('a city whose only gym is reported is indexable and in the sitemap; the gym is not', async () => {
    const params = Promise.resolve({ country: 'sweden', city: 'umea' })
    const out = text(renderToStaticMarkup(await cityPage.default({ params })))
    expect(out).toContain('1 gym in Umeå, Sweden has a MoonBoard.')
    expect(out).not.toContain('so far')
    expect((await cityPage.generateMetadata({ params })).robots).toBeUndefined()
    const paths = gymSitemapPaths(directory, true)
    expect(paths).toContain('/gyms/sweden/umea')
    expect(paths).not.toContain('/gyms/sweden/umea/lone-gym')
    expect((await gym('lone-gym', 'umea')).meta.robots).toEqual(NOINDEX)
  })

  it('a country counts its gyms and towns; the front page lists it under its continent', async () => {
    const params = Promise.resolve({ country: 'sweden' })
    const country = text(renderToStaticMarkup(await countryPage.default({ params })))
    expect(country).toContain('9 gyms in Sweden have a MoonBoard, in 3 towns and cities.')
    expect(country).not.toContain('so far')
    // Its cities are A to Z, not largest first: Stockholm has the most gyms.
    const at = (name: string) => country.indexOf(name)
    expect(at('Göteborg')).toBeGreaterThan(-1)
    expect(at('Göteborg')).toBeLessThan(at('Stockholm'))
    expect(at('Stockholm')).toBeLessThan(at('Umeå'))
    const front = text(renderToStaticMarkup(await frontPage.default()))
    // The front page lists each country under its continent, with its number of gyms.
    expect(front).toContain('Europe 9 gyms Sweden 9')
  })

  it('a gym with two boards counts once, and has one filled pin', async () => {
    const params = Promise.resolve({ country: 'sweden', city: 'goteborg' })
    const out = text(renderToStaticMarkup(await cityPage.default({ params })))
    expect(out).toContain('3 gyms in Göteborg, Sweden have a MoonBoard.')
    expect(out).not.toContain('so far')
    const city = directory.city('sweden', 'goteborg')
    expect(pinsFor(city?.listed ?? []).map((pin) => pin.filled)).toEqual([true, true, true])
  })

  it('the sitemap holds the four confirmed gym pages and no other gym page', () => {
    const gymPaths = gymSitemapPaths(directory, true).filter((path) => path.split('/').length === 5)
    expect(gymPaths).toEqual([
      '/gyms/sweden/goteborg/mixed-gym',
      '/gyms/sweden/goteborg/two-boards-gym',
      '/gyms/sweden/stockholm/bare-confirmed-gym',
      '/gyms/sweden/stockholm/confirmed-gym',
    ])
  })
})

describe('pages over the gyms table', () => {
  /** What `notFound()` throws, which Next turns into the not-found page. */
  const NOT_FOUND = { digest: 'NEXT_HTTP_ERROR_FALLBACK;404' }

  it('a gym page renders the gym’s name, its boards and their hold sets', async () => {
    const page = await gym('two-boards-gym', 'goteborg')
    expect(page.html).toContain('<h1 class="text-3xl font-semibold">Two Boards Gym</h1>')
    expect(page.text).toContain('MoonBoard Masters 2017')
    expect(page.text).toContain('MoonBoard Masters 2019')
    expect(page.text).toContain('Hold sets: Hold Set D, Wooden Holds')
  })

  it('an address the table does not hold is not found, on every level', async () => {
    const gymParams = Promise.resolve({ country: 'sweden', city: 'stockholm', gym: 'no-such-gym' })
    await expect(gymPage.default({ params: gymParams })).rejects.toMatchObject(NOT_FOUND)
    expect(await gymPage.generateMetadata({ params: gymParams })).toEqual({})
    const cityParams = Promise.resolve({ country: 'sweden', city: 'atlantis' })
    await expect(cityPage.default({ params: cityParams })).rejects.toMatchObject(NOT_FOUND)
    const countryParams = Promise.resolve({ country: 'atlantis' })
    await expect(countryPage.default({ params: countryParams })).rejects.toMatchObject(NOT_FOUND)
  })

  it('a closed gym keeps its page, which says it is closed, and its city page leaves it out', async () => {
    const page = await gym('closed-gym')
    expect(page.text).toContain('Closed Gym')
    expect(text(ownBlock(page.html))).toContain('This gym has closed, or its MoonBoard is gone.')
    const params = Promise.resolve({ country: 'sweden', city: 'stockholm' })
    const city = renderToStaticMarkup(await cityPage.default({ params }))
    expect(city).not.toContain('Closed Gym')
    expect(city).not.toContain('/gyms/sweden/stockholm/closed-gym')
  })

  it('builds a page for every gym the table holds, closed ones included', async () => {
    const params = await gymPage.generateStaticParams()
    expect(params).toHaveLength(directory.gyms.length)
    expect(params).toContainEqual({ country: 'sweden', city: 'stockholm', gym: 'closed-gym' })
    expect(await cityPage.generateStaticParams()).toContainEqual({ country: 'sweden', city: 'umea' })
    expect(await countryPage.generateStaticParams()).toEqual([{ country: 'sweden' }])
  })

  it('renders a gym added to the table after the build, on its first visit', async () => {
    const built = await gymPage.generateStaticParams()
    const added: Gym = {
      ...directory.gyms[0],
      id: 'gym-0099',
      slug: 'new-gym',
      name: 'New Gym',
      state: 'unconfirmed',
      boards: [],
    }
    table.gyms = [...table.gyms, added]
    try {
      const params = { country: 'sweden', city: 'stockholm', gym: 'new-gym' }
      expect(built).not.toContainEqual(params)
      const page = await gym('new-gym')
      expect(page.html).toContain('<h1 class="text-3xl font-semibold">New Gym</h1>')
      expect(page.text).toContain('Not confirmed')
    } finally {
      table.gyms = table.gyms.filter((g) => g.id !== added.id)
    }
  })

  it('the sitemap lists the confirmed gyms’ pages and nothing the index keeps out', async () => {
    const urls = (await sitemap.default()).map((entry) => entry.url)
    const gymUrls = urls.filter((url) => new URL(url).pathname.split('/').length === 5)
    expect(gymUrls.map((url) => new URL(url).pathname)).toEqual([
      '/gyms/sweden/goteborg/mixed-gym',
      '/gyms/sweden/goteborg/two-boards-gym',
      '/gyms/sweden/stockholm/bare-confirmed-gym',
      '/gyms/sweden/stockholm/confirmed-gym',
    ])
    for (const slug of ['unconfirmed-gym', 'reported-gym', 'closed-gym', 'bare-reported-gym']) {
      expect(urls.some((url) => url.endsWith(`/${slug}`))).toBe(false)
    }
    expect(urls.map((url) => new URL(url).pathname)).toEqual(
      expect.arrayContaining(['/gyms', '/gyms/sweden', '/gyms/sweden/stockholm', '/gyms/sweden/umea']),
    )
  })

  it('every page and the sitemap refresh once a day, and an unlisted address may render', () => {
    for (const mod of [gymPage, cityPage, countryPage, frontPage, sitemap]) {
      expect(mod.revalidate).toBe(86400)
      expect(mod).not.toHaveProperty('dynamicParams', false)
    }
  })
})

describe('links into the app, while the app map is not live', () => {
  it('no page links to the app map or the add-board flow', async () => {
    const params = { country: 'sweden', city: 'stockholm' }
    const pages = [
      renderToStaticMarkup(await frontPage.default()),
      renderToStaticMarkup(await countryPage.default({ params: Promise.resolve({ country: 'sweden' }) })),
      renderToStaticMarkup(await cityPage.default({ params: Promise.resolve(params) })),
      ...(await Promise.all(
        ['unconfirmed-gym', 'reported-gym', 'confirmed-gym', 'closed-gym'].map(async (slug) => (await gym(slug)).html),
      )),
    ]
    for (const html of pages) {
      expect(html).not.toContain('/boards/find')
      expect(html).not.toContain('/boards/add')
    }
  })

  it('nothing asks a climber to add a board, since they cannot yet', async () => {
    const params = Promise.resolve({ country: 'sweden', city: 'stockholm' })
    const city = text(renderToStaticMarkup(await cityPage.default({ params })))
    expect(city).not.toContain('Help finish the map')
    expect(city).not.toContain('add its board')
    // The gyms without a known board are still listed, after the ones with one.
    expect(city.indexOf('Confirmed Gym')).toBeLessThan(city.indexOf('Unconfirmed Gym'))
    const below = text((await gym('confirmed-gym')).html)
    expect(below).toContain('Board not known yet (1) From a public list of MoonBoard locations.')
    expect(below).not.toContain('add its board')
    expect((await gym('unconfirmed-gym')).text).not.toContain('Do you climb here?')
  })
})

describe('links into the app, by what the app shows', () => {
  withAppMapLive()

  it('a gym with no board links to the add-board flow with it chosen, and not to the map', async () => {
    const page = await gym('unconfirmed-gym')
    expect(page.html).toContain('href="https://www.boardhang.app/boards/add?gym=gym-0001"')
    expect(page.text).toContain('Do you climb here?')
    expect(page.text).toContain('Add this gym’s board in Boardhang')
    expect(page.text).not.toContain('See it on the map in Boardhang')
    expect(page.html).not.toContain('/boards/find?gym=gym-0001')
  })

  it('a gym with a board links to itself on the map, and not to the add-board flow', async () => {
    // Its own id: the rows of the other gyms under it link to the add-board flow for theirs.
    for (const [slug, id] of [
      ['reported-gym', 'gym-0002'],
      ['confirmed-gym', 'gym-0003'],
    ]) {
      const page = await gym(slug)
      expect(page.text).toContain('See it on the map in Boardhang')
      expect(page.html).toContain(`href="https://www.boardhang.app/boards/find?gym=${id}"`)
      expect(page.html).not.toContain(`/boards/add?gym=${id}`)
    }
  })

  it('a closed gym links to neither', async () => {
    const page = await gym('closed-gym')
    expect(page.html).not.toContain('/boards/add?gym=gym-0004')
    expect(page.html).not.toContain('/boards/find?gym=')
  })
})

describe('a list of gyms', () => {
  withAppMapLive()

  it('on a city page puts the known boards first, then asks for the rest, with real numbers', async () => {
    const params = Promise.resolve({ country: 'sweden', city: 'stockholm' })
    const out = text(renderToStaticMarkup(await cityPage.default({ params })))
    const panel = out.indexOf('Help finish the map of Stockholm')
    expect(panel).toBeGreaterThan(-1)
    for (const name of ['Reported Gym', 'Confirmed Gym', 'Bare Confirmed Gym', 'Bare Reported Gym']) {
      expect(out.lastIndexOf(name)).toBeLessThan(panel)
    }
    expect(out.lastIndexOf('Unconfirmed Gym')).toBeGreaterThan(panel)
    expect(out).toContain('This gym is on a public list of MoonBoards, but nobody has told us which board it has.')
    expect(out).toContain('Board known for 4 of 5 gyms')
    expect(out).not.toContain('Board not known yet (1)')
  })

  it('on a city page with every board known asks for nothing', async () => {
    const params = Promise.resolve({ country: 'sweden', city: 'umea' })
    const out = text(renderToStaticMarkup(await cityPage.default({ params })))
    expect(out).not.toContain('Board not known yet')
    expect(out).not.toContain('Help finish the map')
  })

  it('under a gym page keeps the plain label: the panel belongs to the city page', async () => {
    const out = text((await gym('confirmed-gym')).html)
    expect(out).toContain('Board not known yet (1)')
    expect(out).not.toContain('Help finish the map')
  })
})

describe('a gym in a list', () => {
  withAppMapLive()

  it('is one link to its page', async () => {
    expect(await row('Confirmed Gym')).toContain('href="/gyms/sweden/stockholm/confirmed-gym"')
    expect(await row('Unconfirmed Gym')).toContain('href="/gyms/sweden/stockholm/unconfirmed-gym"')
  })

  it('with a known board says which in a chip, and leaves opening it to the gym page', async () => {
    for (const name of ['Confirmed Gym', 'Reported Gym']) {
      const html = await row(name)
      // "MoonBoard 2024" stays whole: only "MoonBoard Masters" is shortened.
      expect(html).toMatch(/<span[^>]*>MoonBoard 2024 · 25°<\/span>/)
      // The card is one link to the gym's page: no board, add-board or directions link in it.
      expect(html).not.toContain('/catalog')
      expect(html).not.toContain('/boards/add?gym=')
      expect(text(html)).not.toContain('Directions')
    }
  })

  it('with two boards names both, a chip each, in order', async () => {
    const words = text(await row('Two Boards Gym', 'goteborg'))
    expect(words).toContain('Masters 2017 · 25°')
    expect(words).toContain('Masters 2019 · 40°')
    expect(words.indexOf('Masters 2017')).toBeLessThan(words.indexOf('Masters 2019'))
  })

  it('with a confirmed and a reported board names the confirmed one only', async () => {
    const words = text(await row('Mixed Gym', 'goteborg'))
    expect(words).toContain('Masters 2019 · 40°')
    expect(words).not.toContain('Masters 2017')
    expect(words).not.toContain('Reported by a climber')
  })

  it('with two reported boards says once that a climber reported them', async () => {
    const words = text(await row('Tilting Gym', 'goteborg'))
    expect(words).toContain('MoonBoard 2016 · 40°')
    expect(words).toContain('MoonBoard 2016 · 25°')
    expect(count(words, 'Reported by a climber')).toBe(1)
  })

  it('with no known board says so, and links to the add-board flow with it chosen', async () => {
    const html = await row('Unconfirmed Gym')
    expect(text(html)).toContain('Board not known yet')
    expect(text(html)).toContain('Add its board')
    expect(html).toContain('href="https://www.boardhang.app/boards/add?gym=gym-0001"')
    expect(html).not.toContain('/catalog')
  })

  it('says nothing about LED lights', async () => {
    expect(text(await row('Bare Confirmed Gym'))).not.toContain('LED')
  })
})

describe('photos of a gym', () => {
  const BUCKET = 'https://project.example.test/storage/v1/object/public/gym-photos'

  it('a gym with photos shows each one in order, linked to its file in the bucket, with its description', async () => {
    const page = await gym('confirmed-gym')
    const links = [...page.html.matchAll(/<a href="([^"]+gym-photos[^"]+)"/g)].map((match) => match[1])
    expect(links).toEqual([
      `${BUCKET}/gym-0003/aaaaaaaaaaaaaaaa.jpg`,
      `${BUCKET}/gym-0003/bbbbbbbbbbbbbbbb.jpg`,
      `${BUCKET}/gym-0003/cccccccccccccccc.jpg`,
    ])
    expect(page.html).toContain('alt="The board at Confirmed Gym"')
    expect(page.html).toContain('alt="The training room"')
  })

  it('a credit shows once under the gallery, though two photos carry it', async () => {
    const page = await gym('confirmed-gym')
    expect(page.text).toContain('Photos: Ada Example')
    expect(page.text.match(/Ada Example/g)).toHaveLength(1)
  })

  it('the photos come after the board box, as a strip under a heading with the number of photos', async () => {
    const page = await gym('confirmed-gym')
    expect(page.html.indexOf('<figure')).toBeGreaterThan(page.html.indexOf('</section>'))
    expect(page.text).toContain('Photos 3')
    expect(page.html).toContain('snap-start')
  })

  it('a lone photo is as wide as the page, linked to its file, under a heading with no number', async () => {
    const page = await gym('bare-confirmed-gym')
    expect(page.html).toContain(`<a href="${BUCKET}/gym-0005/eeeeeeeeeeeeeeee.jpg"`)
    expect(page.html).toContain('<li class="w-full shrink-0">')
    expect(page.html).not.toContain('snap-start')
    expect(page.text).toContain('Photo: Bo Example')
    expect(page.text).not.toMatch(/Photos? \d/)
  })

  it('a gym with none has no gallery', async () => {
    const page = await gym('reported-gym')
    expect(page.html).not.toContain('<figure')
  })

  it('a closed gym shows no photos, though it has one', async () => {
    const page = await gym('closed-gym')
    expect(page.html).not.toContain('<figure')
    expect(page.html).not.toContain('gym-photos')
  })

  it('a list of gyms shows no photo', async () => {
    for (const html of [
      renderToStaticMarkup(await cityPage.default({ params: Promise.resolve({ country: 'sweden', city: 'stockholm' }) })),
      renderToStaticMarkup(await countryPage.default({ params: Promise.resolve({ country: 'sweden' }) })),
      renderToStaticMarkup(await frontPage.default()),
    ]) {
      expect(html).not.toContain('gym-photos')
    }
  })

  it('a pin on a map carries no photo', () => {
    expect(JSON.stringify(pinsFor(directory.gyms))).not.toContain('gym-photos')
  })
})

describe('directions to a gym', () => {
  it('a listed gym has one button, a link to Google Maps, and a chooser that also offers Apple Maps', async () => {
    for (const slug of ['confirmed-gym', 'reported-gym', 'unconfirmed-gym']) {
      const page = await gym(slug)
      expect(page.text).toContain('Get directions')
      expect(page.html).toContain('href="https://www.google.com/maps/dir/?api=1&amp;destination=59.3,18"')
      expect(page.html).toContain('href="https://maps.apple.com/?daddr=59.3,18&amp;dirflg=d"')
      // The chooser is a dialog, closed until the button opens it on an Apple device.
      expect(page.html).toMatch(/<dialog(?![^>]*\sopen)[^>]*aria-label="Directions to /)
    }
  })

  it('a closed gym has none', async () => {
    const own = aboveTheList((await gym('closed-gym')).html)
    expect(text(own)).not.toContain('irections')
    expect(own).not.toContain('google.com/maps')
    expect(own).not.toContain('maps.apple.com')
  })
})

describe('which devices are offered Apple Maps', () => {
  it('an iPhone, an iPad and a Mac are; Android and Windows are not', () => {
    expect(hasAppleMaps('Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) Safari/604.1')).toBe(true)
    expect(hasAppleMaps('Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) Safari/604.1')).toBe(true)
    expect(hasAppleMaps('Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Safari/605.1.15')).toBe(true)
    expect(hasAppleMaps('Mozilla/5.0 (Linux; Android 15; Pixel 9) Chrome/131.0 Mobile Safari/537.36')).toBe(false)
    expect(hasAppleMaps('Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/131.0 Safari/537.36')).toBe(false)
  })
})
