// CSV cell encoding shared by the logbook and catalog exports.

/** RFC-4180 escaping plus formula-injection neutralization. A cell beginning with `=`,
 *  `+`, `-`, `@`, or a leading tab/CR is interpreted as a formula by Excel / Sheets /
 *  LibreOffice; setters and problem names come from the shared catalog (other users'
 *  content), so a crafted value could execute in a victim's spreadsheet. Prefix such a
 *  value with a `'` to force it to text, then apply the RFC-4180 quote rule. Numeric
 *  columns are `String(number)` and never match the trigger. */
export function csvField(value: string): string {
  const guarded = /^[=+\-@\t\r]/.test(value) ? `'${value}` : value
  return /[",\r\n]/.test(guarded) ? `"${guarded.replace(/"/g, '""')}"` : guarded
}
