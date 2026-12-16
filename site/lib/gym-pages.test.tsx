// The gym directory's pages, rendered to HTML over a fixture with one gym of each state.
// The committed list has no reported gym and no hold sets yet, so only a fixture can show
// what those pages say, and what they tell search engines.

import type { Metadata } from 'next'
import { renderToStaticMarkup } from 'react-dom/server'
import { describe, expect, it, vi } from 'vitest'
import type { Gym } from './gyms'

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
    led: null,
    layoutId: null,
    angle: null,
    boardName: null,
    holdSets: null,
    holdSetNames: null,
  }
  const board = { layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' }
  const sets = { holdSets: [1, 2], holdSetNames: ['Hold Set D', 'Wooden Holds'] }
  const fixture: Gym[] = [
    { ...base, id: 'gym-0001', slug: 'unconfirmed-gym', name: 'Unconfirmed Gym', state: 'unconfirmed' },
    { ...base, ...board, ...sets, id: 'gym-0002', slug: 'reported-gym', name: 'Reported Gym', state: 'reported' },
    { ...base, ...board, ...sets, id: 'gym-0003', slug: 'confirmed-gym', name: 'Confirmed Gym', state: 'confirmed' },
    { ...base, id: 'gym-0004', slug: 'closed-gym', name: 'Closed Gym', state: 'closed' },
    // The one gym the public list says has LED lights.
    {
      ...base,
      ...board,
      id: 'gym-0005',
      slug: 'bare-confirmed-gym',
      name: 'Bare Confirmed Gym',
      state: 'confirmed',
      led: true,
    },
    { ...base, ...board, id: 'gym-0006', slug: 'bare-reported-gym', name: 'Bare Reported Gym', state: 'reported' },
    // A city whose only gym is reported.
    {
      ...base,
      ...board,
      id: 'gym-0007',
      slug: 'lone-gym',
      name: 'Lone Gym',
      state: 'reported',
      citySlug: 'umea',
      city: 'Umeå',
    },
  ]
  return { ...real, directory: real.createDirectory(fixture) }
})

vi.mock('./gym-photos', async (importOriginal) => {
  const real = await importOriginal<typeof import('./gym-photos')>()
  const table: Record<string, { file: string; alt: string; credit?: string }[]> = {
    'gym-0003': [
      { file: 'board.jpg', alt: 'The board at Confirmed Gym' },
      { file: 'room.jpg', alt: 'The training room', credit: 'Ada Example' },
    ],
    'gym-0004': [{ file: 'old.jpg', alt: 'The board before it went' }],
  }
  return {
    ...real,
    photosFor: (id: string) =>
      (table[id] ?? []).map((photo) => ({
        src: real.photoSrc(id, photo.file),
        alt: photo.alt,
        credit: photo.credit ?? null,
      })),
  }
})

const gymPage = await import('@/app/gyms/[country]/[city]/[gym]/page')
const cityPage = await import('@/app/gyms/[country]/[city]/page')
const countryPage = await import('@/app/gyms/[country]/page')
const frontPage = await import('@/app/gyms/page')
const { gymSitemapPaths } = await import('./gym-indexing')
const { directory } = await import('./gyms')
const { hasAppleMaps } = await import('@/components/gym-directions')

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

/** A gym page down to its list of other gyms, which is the page's first list. */
function aboveTheList(html: string): string {
  return html.slice(0, html.indexOf('<ul'))
}

/** The row of the gym with this name in Stockholm's list. */
async function row(name: string): Promise<string> {
  const params = Promise.resolve({ country: 'sweden', city: 'stockholm' })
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
    expect(page.text).toContain('Open this board in Boardhang')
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
    expect(page.text).toContain('Open this board in Boardhang')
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
})

describe('the other two states', () => {
  it('an unconfirmed gym page has the note, no board link, and is noindex', async () => {
    const page = await gym('unconfirmed-gym')
    expect(page.text).toContain('Not confirmed')
    expect(page.text).toContain('Been here? Tell us which board it has')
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
    expect(out).toContain('5 gyms in Stockholm, Sweden have a MoonBoard. Board known for 4 so far.')
    expect(out).toContain('MoonBoard 2024 · 25° · Reported by a climber')
    // No legend above the map.
    expect(out).not.toContain('Board known: confirmed by us')
    expect(out).not.toContain('Closed Gym')
  })

  it('a city whose only gym is reported is indexable and in the sitemap; the gym is not', async () => {
    const params = Promise.resolve({ country: 'sweden', city: 'umea' })
    const out = text(renderToStaticMarkup(await cityPage.default({ params })))
    expect(out).toContain('1 gym in Umeå, Sweden has a MoonBoard. Board known for 1 so far.')
    expect((await cityPage.generateMetadata({ params })).robots).toBeUndefined()
    const paths = gymSitemapPaths(directory, true)
    expect(paths).toContain('/gyms/sweden/umea')
    expect(paths).not.toContain('/gyms/sweden/umea/lone-gym')
    expect((await gym('lone-gym', 'umea')).meta.robots).toEqual(NOINDEX)
  })

  it('a country counts reported and confirmed gyms together; the front page lists it under its continent', async () => {
    const params = Promise.resolve({ country: 'sweden' })
    const country = text(renderToStaticMarkup(await countryPage.default({ params })))
    expect(country).toContain('Board known for 5 so far.')
    const front = text(renderToStaticMarkup(frontPage.default()))
    // The front page lists each country under its continent, with its number of gyms.
    expect(front).toContain('Europe 6 gyms Sweden 6')
  })

  it('the sitemap holds the two confirmed gym pages and no other gym page', () => {
    const gymPaths = gymSitemapPaths(directory, true).filter((path) => path.split('/').length === 5)
    expect(gymPaths).toEqual(['/gyms/sweden/stockholm/bare-confirmed-gym', '/gyms/sweden/stockholm/confirmed-gym'])
  })
})

describe('links into the app, by what the app shows', () => {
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
  it('puts the gyms with a known board first and the rest under their own label', async () => {
    const params = Promise.resolve({ country: 'sweden', city: 'stockholm' })
    const out = text(renderToStaticMarkup(await cityPage.default({ params })))
    const label = out.indexOf('Board not known yet (1)')
    expect(label).toBeGreaterThan(-1)
    for (const name of ['Reported Gym', 'Confirmed Gym', 'Bare Confirmed Gym', 'Bare Reported Gym']) {
      expect(out.lastIndexOf(name)).toBeLessThan(label)
    }
    expect(out.lastIndexOf('Unconfirmed Gym')).toBeGreaterThan(label)
  })

  it('has no label when every gym has a board', async () => {
    const params = Promise.resolve({ country: 'sweden', city: 'umea' })
    const out = text(renderToStaticMarkup(await cityPage.default({ params })))
    expect(out).not.toContain('Board not known yet')
  })
})

describe('a gym in a list', () => {
  it('is one link to its page', async () => {
    expect(await row('Confirmed Gym')).toContain('href="/gyms/sweden/stockholm/confirmed-gym"')
    expect(await row('Unconfirmed Gym')).toContain('href="/gyms/sweden/stockholm/unconfirmed-gym"')
  })

  it('with a known board says which, and opens it in the app', async () => {
    for (const name of ['Confirmed Gym', 'Reported Gym']) {
      const html = await row(name)
      expect(text(html)).toContain('MoonBoard 2024 · 25°')
      expect(text(html)).toContain('Open board')
      expect(html).toContain('href="https://www.boardhang.app/board/3/catalog?angle=25"')
      expect(html).not.toContain('/boards/add?gym=')
    }
  })

  it('with no known board says so, and links to the add-board flow with it chosen', async () => {
    const html = await row('Unconfirmed Gym')
    expect(text(html)).toContain('Board not known yet')
    expect(text(html)).toContain('Add its board')
    expect(html).toContain('href="https://www.boardhang.app/boards/add?gym=gym-0001"')
    expect(html).not.toContain('/catalog')
  })

  it('has directions to its pin, with the chooser of the gym page', async () => {
    for (const name of ['Confirmed Gym', 'Unconfirmed Gym']) {
      const html = await row(name)
      expect(text(html)).toContain('Directions')
      expect(html).toContain('href="https://www.google.com/maps/dir/?api=1&amp;destination=59.3,18"')
      expect(html).toContain('href="https://maps.apple.com/?daddr=59.3,18&amp;dirflg=d"')
      expect(html).toMatch(new RegExp(`<dialog(?![^>]*\\sopen)[^>]*aria-label="Directions to ${name}"`))
    }
  })

  it('says LED only where the public list says yes', async () => {
    expect(text(await row('Bare Confirmed Gym'))).toContain('LED')
    expect(text(await row('Confirmed Gym'))).not.toContain('LED')
  })
})

describe('photos of a gym', () => {
  it('a gym with photos shows each one, linked to its file, with its description and the credit', async () => {
    const page = await gym('confirmed-gym')
    expect(page.html).toContain('href="/gym-photos/gym-0003/board.jpg"')
    expect(page.html).toContain('href="/gym-photos/gym-0003/room.jpg"')
    expect(page.html).toContain('alt="The board at Confirmed Gym"')
    expect(page.html).toContain('alt="The training room"')
    expect(page.text).toContain('Photos: Ada Example')
  })

  it('the photos come after the board box, under their own heading with the number of photos', async () => {
    const page = await gym('confirmed-gym')
    expect(page.html.indexOf('<figure')).toBeGreaterThan(page.html.indexOf('</section>'))
    expect(page.text).toContain('Photos 2')
  })

  it('a gym with none has no gallery', async () => {
    const page = await gym('bare-confirmed-gym')
    expect(page.html).not.toContain('<figure')
  })

  it('a closed gym shows no photos', async () => {
    const page = await gym('closed-gym')
    expect(page.html).not.toContain('/gym-photos/gym-0004/')
  })

  it('a list of gyms shows no photo', async () => {
    const params = Promise.resolve({ country: 'sweden', city: 'stockholm' })
    const html = renderToStaticMarkup(await cityPage.default({ params }))
    expect(html).not.toContain('gym-photos')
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
