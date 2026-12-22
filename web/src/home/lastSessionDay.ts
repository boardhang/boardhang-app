// The day a Home "Last session" heading names: "today", "yesterday", else "Tue 16 Dec".

import { localDayKey } from '../logbook/sessions'

const dayFormatter = new Intl.DateTimeFormat(undefined, { weekday: 'short', day: 'numeric', month: 'short' })

/** "today", "yesterday", else "Tue 16 Dec". */
export function lastSessionDay(date: Date, now = new Date()): string {
  const key = localDayKey(date)
  if (key === localDayKey(now)) return 'today'
  const yesterday = new Date(now)
  yesterday.setDate(now.getDate() - 1)
  if (key === localDayKey(yesterday)) return 'yesterday'
  return dayFormatter.format(date)
}
