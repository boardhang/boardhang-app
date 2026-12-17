// Generates the small board pictures a gym page shows beside each board.
//
// Each picture is one board's art from the app, every hold set on: the background
// (web/public/boards/<background>.png) with each overlay in web/public/boards/<folder>/
// stacked on it, shrunk to THUMB_WIDTH and saved as WebP. One file per board, named by
// its layout id, so the page needs one small image per board instead of the app's
// full-size layers.
//
// Dev-only, run manually after the app's board art changes (sharp is a committed
// devDependency):
//   cd site && node scripts/generate-board-thumbs.mjs
//
// Output (committed): public/board-thumbs/<layoutId>.webp (not under /boards/, which next.config.ts redirects to the app)

import { mkdirSync, readdirSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import sharp from 'sharp'

const dir = path.dirname(fileURLToPath(import.meta.url))
const artDir = path.resolve(dir, '../../web/public/boards')
const outDir = path.resolve(dir, '../public/board-thumbs')

// Three times the 56px the page draws it at, for sharp phone screens.
const THUMB_WIDTH = 168

// The app's boards (web/src/board/boards.ts): layout id, art folder and background.
const BOARDS = [
  { layoutId: 7, folder: 'minimoonboard2025', background: 'minimoonboard-bg' },
  { layoutId: 6, folder: 'minimoonboard2020', background: 'minimoonboard-bg' },
  { layoutId: 5, folder: 'moonboardmasters2019', background: 'moonboard-bg' },
  { layoutId: 3, folder: 'moonboard2024', background: 'moonboard-bg' },
  { layoutId: 4, folder: 'moonboardmasters2017', background: 'moonboard-bg' },
  { layoutId: 2, folder: 'moonboard2016', background: 'moonboard-bg' },
]

mkdirSync(outDir, { recursive: true })

for (const board of BOARDS) {
  const overlays = readdirSync(path.join(artDir, board.folder))
    .filter((name) => name.endsWith('.png'))
    .sort()
    .map((name) => ({ input: path.join(artDir, board.folder, name) }))
  // Composite at full size first, then shrink, so the overlays line up exactly.
  const full = await sharp(path.join(artDir, `${board.background}.png`))
    .composite(overlays)
    .png()
    .toBuffer()
  const out = path.join(outDir, `${board.layoutId}.webp`)
  await sharp(full).resize({ width: THUMB_WIDTH }).webp({ quality: 80 }).toFile(out)
  console.log(`${board.folder}: ${overlays.length} hold sets -> ${path.relative(process.cwd(), out)}`)
}
