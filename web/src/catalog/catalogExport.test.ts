import { describe, expect, it } from 'vitest'
import { catalogExportFilename, catalogToCsv } from './catalogExport'
import type { CatalogProblem } from './catalogSync'

function problem(over: Partial<CatalogProblem> = {}): CatalogProblem {
  return {
    source_catalog_id: 'id-1',
    layout_id: 7,
    angle: 40,
    name: 'Warm Up',
    grade: '6B',
    user_grade: null,
    setter: 'anna',
    stars: 4,
    repeats: 24,
    is_benchmark: true,
    method: null,
    holds: [
      { c: 10, r: 12, t: 'end' },
      { c: 0, r: 4, t: 'start' },
    ],
    ...over,
  }
}

describe('catalogToCsv', () => {
  it('writes a header and one row per problem, with holds as board coordinates', () => {
    expect(catalogToCsv([{ boardName: 'Mini', problems: [problem()] }])).toBe(
      'board,angle,name,grade,userGrade,setter,stars,repeats,benchmark,method,holds,id\n' +
        'Mini,40,Warm Up,6B,,anna,4,24,true,,A4:start K12:end,id-1\n',
    )
  })

  it('puts every slab under a single header', () => {
    const csv = catalogToCsv([
      { boardName: 'One', problems: [problem()] },
      { boardName: 'Two', problems: [problem({ angle: 25 }), problem()] },
    ])
    expect(csv.trimEnd().split('\n').map((l) => l.split(',').slice(0, 2).join())).toEqual([
      'board,angle',
      'One,40',
      'Two,25',
      'Two,40',
    ])
  })

  it('quotes delimiters and neutralizes formulas in names and setters', () => {
    const csv = catalogToCsv([
      { boardName: 'Mini', problems: [problem({ name: 'Say "hi", ok', setter: '=HYPERLINK(1)' })] },
    ])
    expect(csv).toContain('"Say ""hi"", ok"')
    expect(csv).toContain(",'=HYPERLINK(1),")
  })
})

it('dates the filename', () => {
  expect(catalogExportFilename(new Date('2026-12-26T10:00:00Z'))).toBe('boardhang-catalog-2026-12-26.csv')
})
