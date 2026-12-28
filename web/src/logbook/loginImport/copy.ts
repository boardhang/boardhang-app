// Every word the import by login shows, in one place, with the small formatting it needs.

import type { ImportJob, ImportOverview, LoginImportState, SendRefusal } from './loginImportStore'

export const PRIVACY_URL = 'https://boardhang.app/privacy'

export const HEADLINE = 'Your MoonBoard climbs are on the way'
export const CLOSE_NOTE = 'You can close the app; we’ll tell you here when it’s done.'
export const WAITING_NOTE = `Usually a few minutes, sometimes up to a day. ${CLOSE_NOTE}`

export function stageLine(job: ImportJob): string {
  if (job.status === 'queued') return 'Waiting to start'
  if (job.stage === 'reading') return 'Reading your logbook'
  if (job.stage === 'saving') return 'Saving your ascents'
  return 'Signing in to MoonBoard'
}

export const FORM_TITLE = 'Import with your MoonBoard login'
export const PROMISE =
  'This adds your MoonBoard climbs to your Boardhang logbook. It never changes climbs you logged in Boardhang, and you can remove the imported climbs again with one button.'

/** What has to be said before someone hands over a login. `text` shows on request. */
export const POINTS: { lead: string; text: string }[] = [
  {
    lead: 'One sign-in, then your login is deleted.',
    text: 'An import service signs in to your MoonBoard account once, reads your logbook, signs out and deletes your login.',
  },
  {
    lead: 'We try your password once.',
    text: 'Three wrong passwords lock a MoonBoard account for a while, so check yours in the MoonBoard app first. If it’s wrong, we stop and tell you.',
  },
  {
    lead: 'You can cancel until the import starts.',
    text: 'Canceling deletes your login.',
  },
  {
    lead: 'Your MoonBoard comments stay private.',
    text: 'They come along as notes only you can see.',
  },
  {
    lead: 'Boardhang isn’t endorsed by Moon Climbing.',
    text: 'Moon could block this, or lock your account.',
  },
]

/** The sign-in someone passes on the way to the form. Two logins follow each other there. */
export const SIGN_IN_TITLE = 'First, your Boardhang account'
export const SIGN_IN_INTRO =
  'Your climbs are saved to it. Next, you enter your MoonBoard login to bring them across.'

export const FULL_NOTE = 'Today’s imports are all taken. Check back tomorrow.'

export const RESULT_TITLE = 'Your MoonBoard climbs are in'
export const RESULT_NOTE =
  'Already there: you’d logged them in Boardhang too, or imported them before, so we kept what you had. Waiting: on problems Boardhang doesn’t have yet; they show up on their own. Left out: boards Boardhang doesn’t have, such as Moon Spray.'

export const REMOVE_BUSY = 'Not while an import is running'

export interface Note {
  title: string
  body: string
}

const SWITCHED_OFF: Note = {
  title: 'The login import is switched off right now',
  body: 'Nothing was sent, and we didn’t keep your login.',
}

function pausedNote(until: string): Note {
  return {
    title: `Sending is paused until ${formatUntil(until)}`,
    body: 'MoonBoard turned your login down twice. One more wrong try would lock your MoonBoard account, so we wait 24 hours. Check your login in the MoonBoard app in the meantime.',
  }
}

function tooManyNote(until: string): Note {
  return { title: 'That’s 5 imports in 24 hours', body: `You can send again ${formatUntil(until)}.` }
}

function refusalNote(reason: SendRefusal): Note | null {
  switch (reason) {
    case 'not_invited':
    case 'switched_off':
      return SWITCHED_OFF
    case 'update_app':
      return {
        title: 'Reload Boardhang and try again',
        body: 'This version is out of date. Nothing was sent, and we didn’t keep your login.',
      }
    case 'full':
      return {
        title: 'Someone just took today’s last import',
        body: 'Yours wasn’t sent, and we didn’t keep your login. Check back tomorrow.',
      }
    case 'too_long':
      return {
        title: 'That login is too long to send',
        body: 'Nothing was sent. Check for something extra in the username or the password.',
      }
    case 'seal_failed':
      return {
        title: 'We couldn’t lock your login',
        body: 'This browser couldn’t encrypt it, so nothing was sent.',
      }
    case 'not_sent':
      return {
        title: 'Your import wasn’t sent',
        body: 'We got no answer, and we didn’t keep your login. Send it again when you like.',
      }
    // The status row (open_request) and the two limits below say these.
    case 'open_request':
    case 'paused':
    case 'too_many':
      return null
  }
}

/** Why an ended request didn't bring anything, or null for one that did. */
export function endingNote(job: ImportJob): Note | null {
  switch (job.status) {
    case 'failed':
      if (job.code === 'login_rejected') {
        return {
          title: 'MoonBoard said your username or password is wrong',
          body: 'Nothing was imported. Check it by signing in to the MoonBoard app, then send again.',
        }
      }
      if (job.code === 'login_unclear') {
        return {
          title: 'We couldn’t tell if the sign-in worked',
          body: 'Nothing was imported, and your login is deleted. Before you send again, check that your login works in the MoonBoard app.',
        }
      }
      if (job.code === 'logbook_empty') {
        return {
          title: 'We found no climbs in that logbook',
          body: 'Nothing was imported, and your login is deleted. Do you see your climbs in the MoonBoard app with this login? If not, they may be on another account.',
        }
      }
      if (job.code === 'login_not_entered') {
        return {
          title: 'We couldn’t enter your login',
          body: 'It has a character our import service can’t enter, so no sign-in was tried. Your login is deleted. If it’s in your username, use your MoonBoard email instead. If it’s in your password, change that with MoonBoard first.',
        }
      }
      return {
        title: 'Something went wrong on our side',
        body: 'Nothing was imported, and your login is deleted. We’ve been told about it. Send again when you like; it may wait until we’ve fixed the cause.',
      }
    case 'expired':
      return {
        title: 'Your import didn’t run within 24 hours',
        body: 'Nothing was imported, and your login is deleted. Send it again when you like.',
      }
    case 'canceled':
      return {
        title: 'We canceled your import',
        body: 'We had to stop imports for a while. Nothing was imported, and your login is deleted.',
      }
    default:
      return null
  }
}

/** The card on the logbook for an ending the person has not seen. */
export function noticeFor(job: ImportJob): Note & { action: string } {
  if (job.status !== 'succeeded') {
    return {
      title:
        job.code === 'logbook_empty'
          ? 'Your MoonBoard import found no climbs'
          : 'Your MoonBoard import didn’t run',
      body: 'Nothing was imported, and your login is deleted.',
      action: 'See why',
    }
  }
  const added = `${formatCount(job.counts?.added ?? 0)} added.`
  const waiting = job.counts?.waiting ?? 0
  return {
    title: RESULT_TITLE,
    body:
      waiting === 0
        ? added
        : `${added} ${formatCount(waiting)} ${waiting === 1 ? 'is' : 'are'} waiting for problems Boardhang doesn’t have yet.`,
    action: 'See the details',
  }
}

/** The notes above the list: what became of the last try, and what stops the next one.
 *  `ended` is the request whose ending this visit is about. */
export function notesFor(state: LoginImportState, ended: ImportJob | null): Note[] {
  const { overview, send } = state
  if (overview?.open_job) return []
  const refused = send.phase === 'refused' ? send : null
  const until = (reason: SendRefusal, known: string | null | undefined) =>
    known ?? (refused?.reason === reason ? refused.until : null)
  const paused = until('paused', overview?.paused_until)
  const tooMany = until('too_many', overview?.too_many_until)

  const notes: (Note | null)[] = []
  const refusal = refused && refusalNote(refused.reason)
  if (refusal) notes.push(refusal)
  // The pause says what happened to the sign-in, so the sign-in's own note would repeat it.
  else if (ended && !(paused && (ended.code === 'login_rejected' || ended.code === 'login_unclear'))) notes.push(endingNote(ended))
  if (paused) notes.push(pausedNote(paused))
  else if (tooMany) notes.push(tooManyNote(tooMany))
  return notes.filter((n) => n !== null)
}

// ─── Numbers and dates ────────────────────────────────────────────────────────

export const formatCount = (n: number) => n.toLocaleString('en-US')

export function formatDate(iso: string): string {
  return new Date(iso).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' })
}

/** "today, 14:20", "tomorrow, 09:05" or a date, in the person's own time zone. */
export function formatUntil(iso: string, now: Date = new Date()): string {
  const at = new Date(iso)
  const time = at.toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' })
  const tomorrow = new Date(now)
  tomorrow.setDate(now.getDate() + 1)
  if (at.toDateString() === now.toDateString()) return `today, ${time}`
  if (at.toDateString() === tomorrow.toDateString()) return `tomorrow, ${time}`
  return `${formatDate(iso)}, ${time}`
}

const climbs = (n: number) => `${formatCount(n)} imported climb${n === 1 ? '' : 's'}`

export function removeQuestion({ imported_count, waiting_count }: ImportOverview): string {
  const waiting = `${formatCount(waiting_count)} still waiting`
  const what =
    imported_count === 0
      ? `the ${waiting}`
      : waiting_count === 0
        ? climbs(imported_count)
        : `${climbs(imported_count)} and the ${waiting}`
  return `This removes ${what}. Climbs you logged in Boardhang stay. You can import again afterwards.`
}

export const removedMessage = (n: number) =>
  n === 0 ? 'Waiting climbs removed.' : `${climbs(n)} removed.`
