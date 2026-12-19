import { useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { ArrowLeft, ArrowRight, CalendarDays, Plus, Trash2 } from 'lucide-react'
import { Link } from 'react-router-dom'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import {
  dateKey,
  dateKeyInZone,
  dateKeysInInclusiveRange,
  dateKeysOverlappingInstantRange,
  parseDateKey,
  shiftDate,
  startOfWeek,
  zonedDayWindows,
  zonedMidnight,
} from '../lib/calendarDates'
import { supabase } from '../lib/supabase'
import { createTaskDetailPath } from '../lib/taskNavigation'

type CalendarView = 'month' | 'week' | 'day'
type CalendarKind =
  | 'task'
  | 'project'
  | 'leave'
  | 'meeting'
  | 'organization_event'

type CalendarItem = {
  id: string
  kind: CalendarKind
  title: string
  detail: string
  date: string
  time?: string
  href?: string
  projectId?: string
  departmentId?: string | null
  employeeId?: string | null
  eventId?: string
}

const projectSchema = z.object({
  id: z.string().uuid(),
  name: z.string(),
  starts_on: z.string().nullable(),
  ends_on: z.string().nullable(),
  department_id: z.string().uuid().nullable(),
})
const taskSchema = z.object({
  id: z.string().uuid(),
  title: z.string(),
  project_id: z.string().uuid(),
  due_at: z.string(),
})
const leaveSchema = z.object({
  id: z.string().uuid(),
  employee_id: z.string().uuid(),
  start_date: z.string(),
  end_date: z.string(),
  status: z.enum(['pending', 'approved']),
  reason: z.string(),
})
const calendarEventSchema = z.object({
  id: z.string().uuid(),
  event_type: z.enum(['meeting', 'organization_event']),
  title: z.string(),
  description: z.string().nullable(),
  starts_at: z.string(),
  ends_at: z.string(),
  project_id: z.string().uuid().nullable(),
  department_id: z.string().uuid().nullable(),
  employee_id: z.string().uuid().nullable(),
})
const departmentSchema = z.object({ id: z.string().uuid(), name: z.string() })
const employeeSchema = z.object({
  id: z.string().uuid(),
  first_name: z.string(),
  last_name: z.string(),
  department_id: z.string().uuid().nullable(),
})

function formatDay(value: string, options: Intl.DateTimeFormatOptions = {}) {
  const date = parseDateKey(value)
  return new Intl.DateTimeFormat(undefined, {
    month: 'short',
    day: 'numeric',
    timeZone: 'UTC',
    ...options,
  }).format(date)
}

function errorText(error: unknown) {
  return error instanceof Error ? error.message : 'Calendar data could not be loaded.'
}

async function permission(organizationId: string, permissionKey: string) {
  const { data, error } = await supabase.rpc('has_organization_permission', {
    p_organization_id: organizationId,
    p_permission_key: permissionKey,
  })
  if (error) throw error
  return data === true
}

export default function CalendarPage() {
  const { selectedOrganization } = useOrganizationAccess()
  const { session } = useAuth()
  const organizationId = selectedOrganization?.id
  const userId = session?.user.id
  const requestKey = organizationId && userId
    ? `${organizationId}:${userId}`
    : null
  const initializedTimeZoneFor = useRef<string | null>(null)
  const [focusDate, setFocusDate] = useState(() => new Date())
  const [calendarTimeZone, setCalendarTimeZone] = useState('UTC')
  const [view, setView] = useState<CalendarView>('month')
  const [items, setItems] = useState<CalendarItem[]>([])
  const [projects, setProjects] = useState<z.infer<typeof projectSchema>[]>([])
  const [departments, setDepartments] = useState<z.infer<typeof departmentSchema>[]>([])
  const [employees, setEmployees] = useState<z.infer<typeof employeeSchema>[]>([])
  const [selectedKind, setSelectedKind] = useState<'all' | CalendarKind>('all')
  const [selectedProject, setSelectedProject] = useState('')
  const [selectedDepartment, setSelectedDepartment] = useState('')
  const [selectedEmployee, setSelectedEmployee] = useState('')
  const [canCreateCalendar, setCanCreateCalendar] = useState(false)
  const [canManageOrganization, setCanManageOrganization] = useState(false)
  const [loadedRequestKey, setLoadedRequestKey] = useState<string | null>(null)
  const [scopedError, setScopedError] = useState<{
    requestKey: string | null
    message: string | null
  } | null>(null)
  const error = scopedError?.requestKey === requestKey
    ? scopedError.message
    : null
  const [notice, setNotice] = useState<string | null>(null)
  const [selectedItem, setSelectedItem] = useState<CalendarItem | null>(null)
  const [eventTitle, setEventTitle] = useState('')
  const [eventDescription, setEventDescription] = useState('')
  const [eventType, setEventType] = useState<'meeting' | 'organization_event'>('meeting')
  const [eventStart, setEventStart] = useState('')
  const [eventEnd, setEventEnd] = useState('')
  const [eventProjectId, setEventProjectId] = useState('')
  const [eventDepartmentId, setEventDepartmentId] = useState('')
  const [savingEvent, setSavingEvent] = useState(false)

  function setError(message: string | null) {
    setScopedError({ requestKey, message })
  }

  const range = useMemo(() => {
    if (view === 'day') {
      const start = parseDateKey(dateKey(focusDate))
      return { start, end: shiftDate(start, 1), days: [start] }
    }
    if (view === 'week') {
      const start = startOfWeek(focusDate)
      return {
        start,
        end: shiftDate(start, 7),
        days: Array.from({ length: 7 }, (_, index) => shiftDate(start, index)),
      }
    }
    const first = new Date(Date.UTC(focusDate.getUTCFullYear(), focusDate.getUTCMonth(), 1))
    const start = startOfWeek(first)
    return {
      start,
      end: shiftDate(start, 42),
      days: Array.from({ length: 42 }, (_, index) => shiftDate(start, index)),
    }
  }, [focusDate, view])
  const fromDate = dateKey(range.start)
  const throughDate = dateKey(shiftDate(range.end, -1))
  const startIso = zonedMidnight(fromDate, calendarTimeZone).toISOString()
  const endIso = zonedMidnight(dateKey(range.end), calendarTimeZone).toISOString()
  const loading = Boolean(organizationId) && (
    !userId || loadedRequestKey !== `${requestKey}:${startIso}:${endIso}`
  )

  useEffect(() => {
    if (!organizationId || !userId) return
    let active = true
    const activeRequestKey = `${organizationId}:${userId}:${startIso}:${endIso}`
    void (async () => {
      try {
        const [
          taskResult,
          projectResult,
          leaveResult,
          eventResult,
          canReadEmployees,
          canReadDepartments,
          organizationManager,
          projectManager,
          assignedProjectManager,
          assignedDepartmentManager,
        ] = await Promise.all([
          supabase
            .from('tasks')
            .select('id, title, project_id, due_at')
            .eq('organization_id', organizationId)
            .gte('due_at', startIso)
            .lt('due_at', endIso)
            .order('due_at')
            .limit(500),
          supabase
            .from('projects')
            .select('id, name, starts_on, ends_on, department_id')
            .eq('organization_id', organizationId)
            .limit(500),
          supabase
            .from('leave_requests')
            .select('id, employee_id, start_date, end_date, status, reason')
            .eq('organization_id', organizationId)
            .lte('start_date', throughDate)
            .gte('end_date', fromDate)
            .in('status', ['pending', 'approved'])
            .limit(500),
          supabase
            .from('organization_calendar_events')
            .select('id, event_type, title, description, starts_at, ends_at, project_id, department_id, employee_id')
            .eq('organization_id', organizationId)
            .gt('ends_at', startIso)
            .lt('starts_at', endIso)
            .order('starts_at')
            .limit(500),
          permission(organizationId, 'employees:read'),
          permission(organizationId, 'departments:read'),
          permission(organizationId, 'organization:manage'),
          permission(organizationId, 'projects:manage'),
          permission(organizationId, 'projects:manage_assigned'),
          permission(organizationId, 'departments:manage_assigned'),
        ])
        const queryError = taskResult.error ?? projectResult.error
          ?? leaveResult.error ?? eventResult.error
        if (queryError) throw queryError
        const parsedTasks = z.array(taskSchema).safeParse(taskResult.data ?? [])
        const parsedProjects = z.array(projectSchema).safeParse(projectResult.data ?? [])
        const parsedLeave = z.array(leaveSchema).safeParse(leaveResult.data ?? [])
        const parsedEvents = z.array(calendarEventSchema).safeParse(eventResult.data ?? [])
        if (!parsedTasks.success || !parsedProjects.success
          || !parsedLeave.success || !parsedEvents.success) {
          throw new Error('Calendar records failed validation.')
        }
        const [departmentResult, employeeResult, settingsResult] = await Promise.all([
          canReadDepartments
            ? supabase.from('departments').select('id, name')
              .eq('organization_id', organizationId).order('name').limit(500)
            : Promise.resolve({ data: [], error: null }),
          canReadEmployees
            ? supabase.from('employees')
              .select('id, first_name, last_name, department_id')
              .eq('organization_id', organizationId).order('last_name').limit(1000)
            : Promise.resolve({ data: [], error: null }),
          supabase.from('organization_settings').select('time_zone')
            .eq('organization_id', organizationId).maybeSingle(),
        ])
        if (departmentResult.error) throw departmentResult.error
        if (employeeResult.error) throw employeeResult.error
        if (settingsResult.error) throw settingsResult.error
        const parsedDepartments = z.array(departmentSchema).safeParse(departmentResult.data ?? [])
        const parsedEmployees = z.array(employeeSchema).safeParse(employeeResult.data ?? [])
        if (!parsedDepartments.success || !parsedEmployees.success) {
          throw new Error('Calendar filter data failed validation.')
        }
        const projectMap = new Map(parsedProjects.data.map((project) => [project.id, project]))
        const employeeMap = new Map(parsedEmployees.data.map((employee) => [
          employee.id,
          `${employee.first_name} ${employee.last_name}`,
        ]))
        const timeZone = settingsResult.data?.time_zone ?? 'UTC'
        const visibleDateKeys = range.days.map(dateKey)
        const dayWindows = zonedDayWindows(visibleDateKeys, timeZone)
        const calendarItems: CalendarItem[] = parsedTasks.data.map((task) => ({
          id: task.id,
          kind: 'task',
          title: task.title,
          detail: `Task deadline · ${projectMap.get(task.project_id)?.name ?? 'Project'}`,
          date: dateKeyInZone(new Date(task.due_at), timeZone),
          time: new Intl.DateTimeFormat(undefined, {
            hour: 'numeric',
            minute: '2-digit',
            timeZone,
          }).format(new Date(task.due_at)),
          href: createTaskDetailPath(task.project_id, task.id) ?? undefined,
          projectId: task.project_id,
          departmentId: projectMap.get(task.project_id)?.department_id,
        }))
        for (const project of parsedProjects.data) {
          if (project.starts_on && project.starts_on >= fromDate && project.starts_on <= throughDate) {
            calendarItems.push({
              id: `${project.id}-start`,
              kind: 'project',
              title: project.name,
              detail: 'Project starts',
              date: project.starts_on,
              href: `/app/projects/${project.id}`,
              projectId: project.id,
              departmentId: project.department_id,
            })
          }
          if (project.ends_on && project.ends_on >= fromDate && project.ends_on <= throughDate) {
            calendarItems.push({
              id: `${project.id}-end`,
              kind: 'project',
              title: project.name,
              detail: 'Project deadline',
              date: project.ends_on,
              href: `/app/projects/${project.id}`,
              projectId: project.id,
              departmentId: project.department_id,
            })
          }
        }
        for (const request of parsedLeave.data) {
          for (const date of dateKeysInInclusiveRange(
            request.start_date,
            request.end_date,
            visibleDateKeys,
          )) {
            calendarItems.push({
              id: request.id,
              kind: 'leave',
              title: employeeMap.get(request.employee_id) ?? 'Leave request',
              detail: `${request.status === 'approved' ? 'Approved leave' : 'Pending leave'} · ${request.start_date}–${request.end_date}`,
              date,
              href: '/app/leave',
              employeeId: request.employee_id,
              departmentId: parsedEmployees.data.find((employee) => employee.id === request.employee_id)?.department_id,
            })
          }
        }
        for (const event of parsedEvents.data) {
          const eventStartDate = dateKeyInZone(new Date(event.starts_at), timeZone)
          const eventTime = new Intl.DateTimeFormat(undefined, {
              hour: 'numeric',
              minute: '2-digit',
              timeZone,
            }).format(new Date(event.starts_at))
          for (const date of dateKeysOverlappingInstantRange(
            event.starts_at,
            event.ends_at,
            dayWindows,
          )) {
            calendarItems.push({
              id: event.id,
              eventId: event.id,
              kind: event.event_type,
              title: event.title,
              detail: event.description ?? event.event_type.replace('_', ' '),
              date,
              time: date === eventStartDate ? eventTime : undefined,
              projectId: event.project_id ?? undefined,
              departmentId: event.department_id,
              employeeId: event.employee_id,
            })
          }
        }
        if (!active) return
        const nextTimeZone = settingsResult.data?.time_zone ?? 'UTC'
        setCalendarTimeZone(nextTimeZone)
        if (initializedTimeZoneFor.current !== organizationId) {
          initializedTimeZoneFor.current = organizationId
          setFocusDate(parseDateKey(dateKeyInZone(new Date(), nextTimeZone)))
        }
        setProjects(parsedProjects.data)
        setDepartments(parsedDepartments.data)
        setEmployees(parsedEmployees.data)
        setCanManageOrganization(organizationManager)
        setCanCreateCalendar(
          organizationManager || projectManager || assignedProjectManager || assignedDepartmentManager,
        )
        setItems(calendarItems)
        setScopedError({ requestKey, message: null })
        setNotice(null)
      } catch (loadError: unknown) {
        if (active) {
          setItems([])
          setProjects([])
          setDepartments([])
          setEmployees([])
          setCanCreateCalendar(false)
          setCanManageOrganization(false)
          setNotice(null)
          setScopedError({
            requestKey,
            message: errorText(loadError),
          })
        }
      } finally {
        if (active) setLoadedRequestKey(activeRequestKey)
      }
    })()
    return () => { active = false }
  }, [organizationId, userId, requestKey, startIso, endIso, fromDate, throughDate, range.days])

  const visibleItems = useMemo(
    () => items.filter((item) =>
      (selectedKind === 'all' || item.kind === selectedKind)
      && (!selectedProject || item.projectId === selectedProject)
      && (!selectedDepartment || item.departmentId === selectedDepartment)
      && (!selectedEmployee || item.employeeId === selectedEmployee),
    ),
    [items, selectedKind, selectedProject, selectedDepartment, selectedEmployee],
  )
  const itemsByDate = useMemo(() => {
    const map = new Map<string, CalendarItem[]>()
    for (const item of visibleItems) {
      map.set(item.date, [...(map.get(item.date) ?? []), item])
    }
    return map
  }, [visibleItems])

  function moveFocus(direction: -1 | 1) {
    if (view === 'month') {
      setFocusDate((current) => new Date(Date.UTC(current.getUTCFullYear(), current.getUTCMonth() + direction, 1)))
    } else {
      setFocusDate((current) => shiftDate(current, direction * (view === 'week' ? 7 : 1)))
    }
  }

  function heading() {
    if (view === 'day') return formatDay(dateKey(focusDate), { year: 'numeric', weekday: 'long' })
    if (view === 'week') {
      return `${formatDay(fromDate)} – ${formatDay(throughDate, { year: 'numeric' })}`
    }
    return new Intl.DateTimeFormat(undefined, {
      month: 'long',
      year: 'numeric',
      timeZone: 'UTC',
    }).format(focusDate)
  }

  async function createEvent(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!organizationId || !userId) return
    if (!canManageOrganization && !eventProjectId && !eventDepartmentId) {
      setError('Choose a project or department scope that you are authorized to manage.')
      return
    }
    if (!eventStart || !eventEnd || new Date(eventEnd) <= new Date(eventStart)) {
      setError('Choose an end time after the start time.')
      return
    }
    setSavingEvent(true)
    setError(null)
    setNotice(null)
    const { error: insertError } = await supabase
      .from('organization_calendar_events')
      .insert({
        organization_id: organizationId,
        created_by: userId,
        event_type: eventType,
        title: eventTitle.trim(),
        description: eventDescription.trim() || null,
        starts_at: new Date(eventStart).toISOString(),
        ends_at: new Date(eventEnd).toISOString(),
        time_zone: Intl.DateTimeFormat().resolvedOptions().timeZone,
        all_day: false,
        project_id: eventProjectId || null,
        department_id: eventDepartmentId || null,
      })
    if (insertError) {
      setError(errorText(insertError))
    } else {
      setNotice('Calendar event created.')
      setEventTitle('')
      setEventDescription('')
      setEventProjectId('')
      setEventDepartmentId('')
      setFocusDate(parseDateKey(dateKeyInZone(new Date(eventStart), calendarTimeZone)))
    }
    setSavingEvent(false)
  }

  async function deleteEvent(item: CalendarItem) {
    if (!organizationId || !item.eventId) return
    if (!window.confirm(`Delete “${item.title}” from the calendar?`)) return
    const { error: deleteError } = await supabase
      .from('organization_calendar_events')
      .delete()
      .eq('organization_id', organizationId)
      .eq('id', item.eventId)
    if (deleteError) setError(errorText(deleteError))
    else {
      setItems((current) => current.filter((entry) => entry.eventId !== item.eventId))
      setSelectedItem(null)
    }
  }

  if (!organizationId) {
    return <main className="dashboard-content"><p>Select an organization to use the calendar.</p></main>
  }

  const showDepartmentFilter = departments.length > 0
  const showEmployeeFilter = employees.length > 0
  const canCreateOrganizationEvent = canManageOrganization

  return (
    <main className="dashboard-content workforce-page calendar-page">
      <header className="management-header">
        <div>
          <span className="eyebrow">WORKSPACE PLANNING</span>
          <h1>Calendar</h1>
          <p>Deadlines, schedules, leave, meetings and organization events visible to your role.</p>
        </div>
        <div className="calendar-view-switch" role="group" aria-label="Calendar view">
          {(['month', 'week', 'day'] as const).map((option) => (
            <button
              className={view === option ? 'active' : ''}
              key={option}
              type="button"
              onClick={() => setView(option)}
              aria-pressed={view === option}
            >
              {option[0]?.toUpperCase()}{option.slice(1)}
            </button>
          ))}
        </div>
      </header>
      {error && <div className="dashboard-error" role="alert">{error}</div>}
      {notice && <p className="form-alert success" role="status">{notice}</p>}

      <section className="management-panel calendar-toolbar">
        <div className="calendar-date-navigation">
          <button type="button" className="button-secondary" aria-label="Previous period" onClick={() => moveFocus(-1)}>
            <ArrowLeft size={16} />
          </button>
          <button type="button" className="button-secondary" onClick={() => setFocusDate(parseDateKey(dateKeyInZone(new Date(), calendarTimeZone)))}>Today</button>
          <button type="button" className="button-secondary" aria-label="Next period" onClick={() => moveFocus(1)}>
            <ArrowRight size={16} />
          </button>
          <h2>{heading()}</h2>
        </div>
        <div className="calendar-filters">
          <label>
            <span>Event type</span>
            <select value={selectedKind} onChange={(event) => setSelectedKind(event.target.value as 'all' | CalendarKind)}>
              <option value="all">All events</option>
              <option value="task">Task deadlines</option>
              <option value="project">Project schedules</option>
              <option value="leave">Leave</option>
              <option value="meeting">Meetings</option>
              <option value="organization_event">Organization events</option>
            </select>
          </label>
          <label>
            <span>Project</span>
            <select value={selectedProject} onChange={(event) => setSelectedProject(event.target.value)}>
              <option value="">All visible projects</option>
              {projects.map((project) => <option key={project.id} value={project.id}>{project.name}</option>)}
            </select>
          </label>
          {showDepartmentFilter && (
            <label>
              <span>Department</span>
              <select value={selectedDepartment} onChange={(event) => setSelectedDepartment(event.target.value)}>
                <option value="">All visible departments</option>
                {departments.map((department) => <option key={department.id} value={department.id}>{department.name}</option>)}
              </select>
            </label>
          )}
          {showEmployeeFilter && (
            <label>
              <span>Employee</span>
              <select value={selectedEmployee} onChange={(event) => setSelectedEmployee(event.target.value)}>
                <option value="">All visible employees</option>
                {employees.map((employee) => (
                  <option key={employee.id} value={employee.id}>{employee.first_name} {employee.last_name}</option>
                ))}
              </select>
            </label>
          )}
        </div>
      </section>

      {loading ? (
        <div className="management-panel"><p>Loading authorized calendar events…</p></div>
      ) : view === 'month' ? (
        <section className="calendar-month-grid" aria-label="Monthly calendar">
          {['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].map((day) => (
            <strong className="calendar-weekday" key={day}>{day}</strong>
          ))}
          {range.days.map((day) => {
            const key = dateKey(day)
            const dayItems = itemsByDate.get(key) ?? []
            return (
              <div
                className={`calendar-day${day.getUTCMonth() !== focusDate.getUTCMonth() ? ' calendar-day-outside' : ''}`}
                key={key}
              >
                <button className="calendar-day-number" type="button" onClick={() => {
                  setFocusDate(day)
                  setView('day')
                }}>
                  {day.getUTCDate()}
                </button>
                {dayItems.slice(0, 4).map((item) => (
                  <button
                    className={`calendar-event calendar-event-${item.kind}`}
                    type="button"
                    key={item.id}
                    onClick={() => setSelectedItem(item)}
                  >
                    {item.time && <time>{item.time}</time>}
                    <span>{item.title}</span>
                  </button>
                ))}
                {dayItems.length > 4 && <small>+{dayItems.length - 4} more</small>}
              </div>
            )
          })}
        </section>
      ) : (
        <section className="management-panel calendar-list-view">
          {range.days.map((day) => {
            const key = dateKey(day)
            const dayItems = itemsByDate.get(key) ?? []
            return (
              <div className="calendar-list-day" key={key}>
                <h2>{formatDay(key, { weekday: 'long', year: 'numeric' })}</h2>
                {dayItems.length ? dayItems.map((item) => (
                  <button
                    className={`calendar-list-event calendar-event-${item.kind}`}
                    type="button"
                    key={item.id}
                    onClick={() => setSelectedItem(item)}
                  >
                    <span>
                      {item.time ?? (
                        item.kind === 'meeting' || item.kind === 'organization_event'
                          ? 'Continues'
                          : 'All day'
                      )}
                    </span>
                    <strong>{item.title}</strong>
                    <small>{item.detail}</small>
                  </button>
                )) : <p className="workforce-muted">No visible events.</p>}
              </div>
            )
          })}
        </section>
      )}

      {canCreateCalendar && (
        <section className="management-panel workforce-section">
          <h2><Plus size={18} /> Add a meeting or organization event</h2>
          <form className="workforce-form" onSubmit={(event) => void createEvent(event)}>
            <label className="form-field">
              <span>Event title</span>
              <input value={eventTitle} onChange={(event) => setEventTitle(event.target.value)} maxLength={160} required />
            </label>
            <label className="form-field">
              <span>Type</span>
              <select value={eventType} onChange={(event) => setEventType(event.target.value as typeof eventType)}>
                <option value="meeting">Meeting</option>
                <option value="organization_event">Organization event</option>
              </select>
            </label>
            <label className="form-field">
              <span>Start (your local time)</span>
              <input type="datetime-local" value={eventStart} onChange={(event) => setEventStart(event.target.value)} required />
            </label>
            <label className="form-field">
              <span>End (your local time)</span>
              <input type="datetime-local" value={eventEnd} onChange={(event) => setEventEnd(event.target.value)} required />
            </label>
            {projects.length > 0 && (
              <label className="form-field">
                <span>Project scope{canManageOrganization ? ' (optional)' : ''}</span>
                <select value={eventProjectId} onChange={(event) => setEventProjectId(event.target.value)}>
                    <option value="">Select a project</option>
                  {projects.map((project) => <option key={project.id} value={project.id}>{project.name}</option>)}
                </select>
              </label>
            )}
            {departments.length > 0 && (
              <label className="form-field">
                <span>Department scope{canManageOrganization ? ' (optional)' : ''}</span>
                <select value={eventDepartmentId} onChange={(event) => setEventDepartmentId(event.target.value)}>
                  <option value="">Select a department</option>
                  {departments.map((department) => <option key={department.id} value={department.id}>{department.name}</option>)}
                </select>
              </label>
            )}
            <label className="form-field workforce-form-wide">
              <span>Description</span>
              <textarea value={eventDescription} onChange={(event) => setEventDescription(event.target.value)} maxLength={4000} />
            </label>
            {!canCreateOrganizationEvent && (
              <p className="workforce-muted workforce-form-wide">
                Project or department scope is required for your role. Database policies validate your access.
              </p>
            )}
            <button className="primary-button workforce-form-wide" type="submit" disabled={savingEvent}>
              <CalendarDays size={16} /> {savingEvent ? 'Saving…' : 'Create event'}
            </button>
          </form>
        </section>
      )}

      {selectedItem && (
        <div className="calendar-detail-backdrop" role="presentation" onClick={() => setSelectedItem(null)}>
          <section className="management-panel calendar-detail" role="dialog" aria-modal="true" aria-labelledby="calendar-detail-title" onClick={(event) => event.stopPropagation()}>
            <button className="calendar-detail-close" type="button" onClick={() => setSelectedItem(null)}>Close</button>
            <span className={`calendar-kind-label calendar-kind-${selectedItem.kind}`}>{selectedItem.kind.replace('_', ' ')}</span>
            <h2 id="calendar-detail-title">{selectedItem.title}</h2>
            <p>{selectedItem.detail}</p>
            <p>{formatDay(selectedItem.date, { year: 'numeric', weekday: 'long' })}{selectedItem.time ? ` · ${selectedItem.time}` : ''}</p>
            {selectedItem.href && <Link className="button-secondary" to={selectedItem.href}>Open related record</Link>}
            {selectedItem.eventId && (
              <button className="button-secondary calendar-delete-event" type="button" onClick={() => void deleteEvent(selectedItem)}>
                <Trash2 size={15} /> Delete event
              </button>
            )}
          </section>
        </div>
      )}
    </main>
  )
}
