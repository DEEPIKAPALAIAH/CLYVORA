export type ZonedDayWindow = {
  date: string
  startMs: number
  endMs: number
}

export function dateKey(date: Date) {
  return `${date.getUTCFullYear()}-${String(date.getUTCMonth() + 1).padStart(2, '0')}-${String(date.getUTCDate()).padStart(2, '0')}`
}

export function parseDateKey(value: string) {
  const [year, month, day] = value.split('-').map(Number)
  return new Date(Date.UTC(year, month - 1, day))
}

export function shiftDate(date: Date, days: number) {
  const shifted = new Date(date)
  shifted.setUTCDate(shifted.getUTCDate() + days)
  return shifted
}

export function startOfWeek(date: Date) {
  const start = new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate()))
  start.setUTCDate(start.getUTCDate() - ((start.getUTCDay() + 6) % 7))
  return start
}

export function dateKeyInZone(date: Date, timeZone: string) {
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone,
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).formatToParts(date)
  const values = Object.fromEntries(parts.map((part) => [part.type, part.value]))
  return `${values.year}-${values.month}-${values.day}`
}

export function zonedMidnight(value: string, timeZone: string) {
  const [year, month, day] = value.split('-').map(Number)
  const target = Date.UTC(year, month - 1, day)
  let guess = target
  for (let attempt = 0; attempt < 3; attempt += 1) {
    const parts = new Intl.DateTimeFormat('en-CA', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      second: '2-digit',
      hourCycle: 'h23',
    }).formatToParts(new Date(guess))
    const values = Object.fromEntries(parts.map((part) => [part.type, Number(part.value)]))
    const observed = Date.UTC(
      values.year,
      values.month - 1,
      values.day,
      values.hour,
      values.minute,
      values.second,
    )
    guess += target - observed
  }
  return new Date(guess)
}

export function zonedDayWindows(dateKeys: readonly string[], timeZone: string): ZonedDayWindow[] {
  return [...new Set(dateKeys)].map((date) => {
    const startMs = zonedMidnight(date, timeZone).getTime()
    const nextDate = dateKey(shiftDate(parseDateKey(date), 1))
    const endMs = zonedMidnight(nextDate, timeZone).getTime()
    if (startMs >= endMs) {
      throw new RangeError(`Calendar day boundaries are invalid for ${date} in ${timeZone}.`)
    }
    return { date, startMs, endMs }
  })
}

export function dateKeysInInclusiveRange(
  startDate: string,
  endDate: string,
  visibleDateKeys: readonly string[],
) {
  if (startDate > endDate) {
    throw new RangeError('Calendar date range ends before it starts.')
  }
  const seen = new Set<string>()
  return visibleDateKeys.filter((date) => {
    if (date < startDate || date > endDate || seen.has(date)) return false
    seen.add(date)
    return true
  })
}

export function dateKeysOverlappingInstantRange(
  startsAt: string,
  endsAt: string,
  dayWindows: readonly ZonedDayWindow[],
) {
  const startMs = Date.parse(startsAt)
  const endMs = Date.parse(endsAt)
  if (!Number.isFinite(startMs) || !Number.isFinite(endMs) || endMs <= startMs) {
    throw new RangeError('Calendar event has an invalid time range.')
  }
  return dayWindows
    .filter((day) => startMs < day.endMs && endMs > day.startMs)
    .map((day) => day.date)
}
