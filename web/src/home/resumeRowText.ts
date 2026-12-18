// What a "Resume session" row on Home says and which avatars it shows. Pure, so the rule
// is tested on its own:
//
// • up to three members: the other members' first names "and you" as the title
//   ("Anna, Leo and you"), the board name under it;
// • more than three: the session's own name as the title, "7 climbers · <board>" under it,
//   three avatars and a "+4".
//
// The members are not known until their fetch lands; until then (and if it fails) the row
// reads as a plain session: its name over the board name, no avatars.

import type { Session, SessionMember } from '../sessions/sessionsTypes'

export const MAX_AVATARS = 3

export interface ResumeRowText {
  title: string
  subtitle: string
  /** The members to draw, at most MAX_AVATARS, the user last. */
  avatars: SessionMember[]
  /** How many members are not drawn (the "+N"), 0 for none. */
  extra: number
}

/** The member's first name, else their handle, else null. */
function firstName(m: SessionMember): string | null {
  const display = m.displayName?.trim()
  if (display) return display.split(/\s+/)[0]
  return m.handle?.trim() || null
}

/** "Anna", "Anna and Leo", "Anna, Leo and Mia". */
function joinNames(names: string[]): string {
  if (names.length <= 1) return names[0] ?? ''
  return `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}`
}

export function resumeRowText(
  session: Session,
  members: SessionMember[] | undefined,
  selfId: string | null,
  boardName: string,
): ResumeRowText {
  const sessionName = session.name.trim() || 'Session'
  if (!members || members.length === 0) {
    return { title: sessionName, subtitle: boardName, avatars: [], extra: 0 }
  }

  const others = members.filter((m) => m.userId !== selfId)
  const self = members.find((m) => m.userId === selfId)
  // The user's own avatar goes last, so the row leads with who else is there.
  const ordered = self ? [...others, self] : others

  if (members.length > MAX_AVATARS) {
    return {
      title: sessionName,
      subtitle: `${members.length} climbers · ${boardName}`,
      avatars: ordered.slice(0, MAX_AVATARS),
      extra: members.length - MAX_AVATARS,
    }
  }

  const names = others.map(firstName)
  // A member whose profile has no name cannot be named; fall back to the session's name
  // rather than a sentence with a hole in it.
  const title =
    others.length === 0 || names.some((n) => n === null)
      ? sessionName
      : joinNames(self ? [...(names as string[]), 'you'] : (names as string[]))
  return { title, subtitle: boardName, avatars: ordered, extra: 0 }
}
