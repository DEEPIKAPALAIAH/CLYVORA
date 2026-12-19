import assert from 'node:assert/strict'
import test from 'node:test'
import {
  dateKey,
  dateKeysInInclusiveRange,
  dateKeysOverlappingInstantRange,
  parseDateKey,
  shiftDate,
  zonedDayWindows,
} from './calendarDates.ts'

function visibleDays(startDate, count, timeZone = 'UTC') {
  const start = parseDateKey(startDate)
  const dateKeys = Array.from({ length: count }, (_, index) =>
    dateKey(shiftDate(start, index)),
  )
  return zonedDayWindows(dateKeys, timeZone)
}

test('single-day calendar events appear once', () => {
  const days = visibleDays('2024-06-10', 3)
  assert.deepEqual(
    dateKeysOverlappingInstantRange(
      '2024-06-11T10:00:00Z',
      '2024-06-11T11:00:00Z',
      days,
    ),
    ['2024-06-11'],
  )
})

test('leave date ranges include every covered day and the inclusive end date', () => {
  assert.deepEqual(
    dateKeysInInclusiveRange('2024-02-28', '2024-03-01', [
      '2024-02-27',
      '2024-02-28',
      '2024-02-29',
      '2024-03-01',
      '2024-03-02',
    ]),
    ['2024-02-28', '2024-02-29', '2024-03-01'],
  )
})

test('multi-day calendar events appear on every overlapping day', () => {
  assert.deepEqual(
    dateKeysOverlappingInstantRange(
      '2024-06-11T09:00:00Z',
      '2024-06-13T09:00:00Z',
      visibleDays('2024-06-10', 5),
    ),
    ['2024-06-11', '2024-06-12', '2024-06-13'],
  )
})

test('calendar events spanning a month boundary appear on both dates', () => {
  assert.deepEqual(
    dateKeysOverlappingInstantRange(
      '2024-01-31T22:00:00Z',
      '2024-02-01T02:00:00Z',
      visibleDays('2024-01-30', 4),
    ),
    ['2024-01-31', '2024-02-01'],
  )
})

test('events starting before the visible week are included on overlapping days', () => {
  assert.deepEqual(
    dateKeysOverlappingInstantRange(
      '2024-01-07T23:00:00Z',
      '2024-01-09T01:00:00Z',
      visibleDays('2024-01-08', 7),
    ),
    ['2024-01-08', '2024-01-09'],
  )
})

test('events ending after the visible week appear through its final covered day', () => {
  assert.deepEqual(
    dateKeysOverlappingInstantRange(
      '2024-01-13T23:00:00Z',
      '2024-01-16T01:00:00Z',
      visibleDays('2024-01-08', 7),
    ),
    ['2024-01-13', '2024-01-14'],
  )
})

test('event day coverage respects timezone midnights and exclusive timestamp ends', () => {
  const days = visibleDays('2024-01-01', 4, 'America/Los_Angeles')
  assert.deepEqual(
    dateKeysOverlappingInstantRange(
      '2024-01-02T07:30:00Z',
      '2024-01-02T08:30:00Z',
      days,
    ),
    ['2024-01-01', '2024-01-02'],
  )
  assert.deepEqual(
    dateKeysOverlappingInstantRange(
      '2024-01-02T17:00:00Z',
      '2024-01-03T08:00:00Z',
      days,
    ),
    ['2024-01-02'],
  )
})

test('timezone day windows account for daylight-saving transitions', () => {
  const [day] = visibleDays('2024-03-10', 1, 'America/Los_Angeles')
  assert.equal(day.endMs - day.startMs, 23 * 60 * 60 * 1000)
  assert.deepEqual(
    dateKeysOverlappingInstantRange(
      '2024-03-10T07:30:00Z',
      '2024-03-10T08:30:00Z',
      visibleDays('2024-03-09', 3, 'America/Los_Angeles'),
    ),
    ['2024-03-09', '2024-03-10'],
  )
})

test('duplicate visible dates do not duplicate an event occurrence', () => {
  const days = zonedDayWindows(
    ['2024-06-11', '2024-06-11'],
    'UTC',
  )
  assert.deepEqual(
    dateKeysOverlappingInstantRange(
      '2024-06-11T10:00:00Z',
      '2024-06-11T11:00:00Z',
      days,
    ),
    ['2024-06-11'],
  )
})
