// Pure serialization of catalog problems into a CSV. No DOM, no React: the download side
// effect lives in ../logbook/downloadFile.

import { csvField } from '@/lib/csv'
import { columnLabel } from '../board/geometry'
import type { CatalogHold, CatalogProblem } from './catalogSync'

const CSV_HEADER = [
  'board',
  'angle',
  'name',
  'grade',
  'userGrade',
  'setter',
  'stars',
  'repeats',
  'benchmark',
  'method',
  'holds',
  'id',
] as const

/** Holds in one cell, bottom row first, e.g. `A4:start H10:right D18:end`. */
function holdsCell(holds: CatalogHold[]): string {
  return [...holds]
    .sort((a, b) => a.r - b.r || a.c - b.c)
    .map((h) => `${columnLabel(h.c)}${h.r}:${h.t}`)
    .join(' ')
}

/** One board+angle's problems, with the board's display name. */
export interface CatalogExportSlab {
  boardName: string
  problems: CatalogProblem[]
}

/** Serialize the slabs to one CSV: a header row, then one row per problem. */
export function catalogToCsv(slabs: CatalogExportSlab[]): string {
  const lines = [CSV_HEADER.join(',')]
  for (const { boardName, problems } of slabs) {
    for (const p of problems) {
      lines.push(
        [
          boardName,
          String(p.angle),
          p.name,
          p.grade,
          p.user_grade ?? '',
          p.setter,
          String(p.stars),
          String(p.repeats),
          String(p.is_benchmark),
          p.method ?? '',
          holdsCell(p.holds),
          p.source_catalog_id,
        ]
          .map(csvField)
          .join(','),
      )
    }
  }
  return lines.join('\n') + '\n'
}

/** e.g. `boardhang-catalog-2026-12-26.csv`. Uses the UTC calendar date. */
export function catalogExportFilename(date: Date): string {
  return `boardhang-catalog-${date.toISOString().slice(0, 10)}.csv`
}
