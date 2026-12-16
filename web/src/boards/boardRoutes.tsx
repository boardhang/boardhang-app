// Route components for the add and edit pages. The pages take their board (and, in the
// add flow, the chosen gym) as props; these read them off the URL. Each route's `beforeLoad` has already bounced an unknown
// layout id. Keyed by board, so a param change remounts the page with fresh state (a
// draft, an open remove confirm).

import { useParams, useSearch } from '@tanstack/react-router'
import { boardByLayoutId } from '../board/boards'
import { AddBoardPick } from './AddBoardPick'
import { AddBoardSetup } from './AddBoardSetup'
import { EditBoard } from './EditBoard'

export function AddBoardPickRoute() {
  const { gym } = useSearch({ from: '/boards/add' })
  return <AddBoardPick gymId={gym} />
}

export function AddBoardSetupRoute() {
  const { layoutId } = useParams({ from: '/boards/add/$layoutId' })
  const { gym } = useSearch({ from: '/boards/add/$layoutId' })
  const board = boardByLayoutId(Number(layoutId))!
  return <AddBoardSetup key={board.layoutId} board={board} gymId={gym} />
}

export function EditBoardRoute() {
  const { layoutId } = useParams({ from: '/boards/$layoutId/edit' })
  const board = boardByLayoutId(Number(layoutId))!
  return <EditBoard key={board.layoutId} board={board} />
}
