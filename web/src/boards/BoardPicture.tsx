// A board's picture with no problem on it: the background and the chosen hold
// sets' art. Shared by the tiles and the setup fields.

import type { CSSProperties } from 'react'
import type { CatalogBoardDef } from '../board/boards'
import { CatalogBoard } from '../board/CatalogBoard'
import { cn } from '@/lib/utils'

interface BoardPictureProps {
  board: CatalogBoardDef
  /** Hold sets drawn; all of the board's sets when omitted. */
  visibleHoldSetIds?: Set<number>
  className?: string
  /** Sizes the picture's box, e.g. a fixed width (the height follows the board's shape). */
  style?: CSSProperties
}

export function BoardPicture({ board, visibleHoldSetIds, className, style }: BoardPictureProps) {
  return (
    <div className={cn('overflow-hidden rounded-md', className)} style={style}>
      <CatalogBoard board={board} holds={[]} visibleHoldSetIds={visibleHoldSetIds} />
    </div>
  )
}
