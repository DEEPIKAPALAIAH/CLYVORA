import { useCallback, useEffect, useMemo, useState } from 'react'
import {
  Activity,
  CalendarDays,
  Check,
  Clock3,
  Download,
  Printer,
  ShieldCheck,
} from 'lucide-react'
import {
  Bar,
  BarChart,
  CartesianGrid,
  Legend,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from 'recharts'
import { Link } from 'react-router-dom'
import { z } from 'zod'
import { strToU8, zipSync } from 'fflate'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import { supabase } from '../lib/supabase'

type WorkforceContext = {
  organizationId: string | undefined
  organizationName: string
  isLoading: boolean
  userId: string | undefined
}

type WorkforceDepartmentOption = {
  id: string
  name: string
}

type WorkforceEmployeeOption = {
  id: string
  first_name: string
  last_name: string
  department_id: string | null
}

function useWorkforceContext(): WorkforceContext {
  const { session } = useAuth()
  const { organizations, selectedOrganization, isLoading } =
    useOrganizationAccess()
  return {
    organizationId: selectedOrganization?.id,
    organizationName: selectedOrganization?.name ?? 'your organization',
    isLoading: isLoading || (!selectedOrganization && organizations.length > 0),
    userId: session?.user.id,
  }
}

async function checkPermission(organizationId: string, permission: string) {
  const { data, error } = await supabase.rpc('has_organization_permission', {
    p_organization_id: organizationId,
    p_permission_key: permission,
  })
  if (error) throw error
  if (typeof data !== 'boolean') {
    throw new Error('The permission response was invalid.')
  }
  return data
}

function errorText(error: unknown) {
  return error instanceof Error
    ? error.message
    : 'The request could not be completed. Please try again.'
}

function localDate(value: string) {
  return new Date(`${value}T00:00:00`).toLocaleDateString(undefined, {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
  })
}

function localTime(value: string | null, timeZone?: string) {
  if (!value) return '—'
  return new Intl.DateTimeFormat(undefined, {
    month: 'short',
    day: 'numeric',
    hour: 'numeric',
    minute: '2-digit',
    ...(timeZone ? { timeZone } : {}),
  }).format(new Date(value))
}

function dateTimeLocalToIso(value: string, timeZone: string) {
  const [datePart, timePart] = value.split('T')
  const [year, month, day] = datePart.split('-').map(Number)
  const [hour, minute] = timePart.split(':').map(Number)
  const wallClockAsUtc = Date.UTC(year, month - 1, day, hour, minute)
  const format = (instant: number) => new Intl.DateTimeFormat('en-CA', {
    timeZone,
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    hourCycle: 'h23',
  }).formatToParts(new Date(instant))
  const parts = format(wallClockAsUtc)
  const part = (items: Intl.DateTimeFormatPart[], type: string) =>
    Number(items.find((entry) => entry.type === type)?.value)
  const representedAsUtc = Date.UTC(
    part(parts, 'year'),
    part(parts, 'month') - 1,
    part(parts, 'day'),
    part(parts, 'hour'),
    part(parts, 'minute'),
  )
  const instant = wallClockAsUtc - (representedAsUtc - wallClockAsUtc)
  const verifiedParts = format(instant)
  const formattedWallClock = (items: Intl.DateTimeFormatPart[]) => {
    const value = (type: string) => items.find((entry) => entry.type === type)?.value ?? ''
    return `${value('year')}-${value('month')}-${value('day')}T${value('hour')}:${value('minute')}`
  }
  if (formattedWallClock(parts) !== `${datePart}T${timePart}`
      || formattedWallClock(verifiedParts) !== `${datePart}T${timePart}`) {
    throw new Error('That local time does not exist in the attendance time zone.')
  }
  return new Date(instant).toISOString()
}

function todayInputDate() {
  const date = new Date()
  const local = new Date(date.getTime() - date.getTimezoneOffset() * 60_000)
  return local.toISOString().slice(0, 10)
}

function utcTodayInputDate() {
  return new Date().toISOString().slice(0, 10)
}

function dateDaysAgo(days: number) {
  const date = new Date(`${utcTodayInputDate()}T00:00:00Z`)
  date.setUTCDate(date.getUTCDate() - days)
  return date.toISOString().slice(0, 10)
}

function PageHeader({
  eyebrow,
  title,
  description,
}: {
  eyebrow: string
  title: string
  description: string
}) {
  return (
    <div className="dashboard-heading">
      <div>
        <span className="dashboard-kicker">{eyebrow}</span>
        <h1>{title}</h1>
        <p>{description}</p>
      </div>
    </div>
  )
}

function LeavePageHeader({
  organizationName,
  showRequestAction,
}: {
  organizationName: string
  showRequestAction: boolean
}) {
  return (
    <div className="dashboard-heading leave-page-heading">
      <div>
        <span className="dashboard-kicker">WORKFORCE</span>
        <h1>Leave management</h1>
        <p>Plan time away, review your leave balance, and follow requests for {organizationName}.</p>
      </div>
      {showRequestAction && (
        <a className="primary-button leave-request-link" href="#leave-request-form">
          <CalendarDays size={16} aria-hidden="true" />
          Request leave
        </a>
      )}
    </div>
  )
}

function PageFeedback({
  error,
  notice,
}: {
  error: string | null
  notice?: string | null
}) {
  return (
    <>
      {error && (
        <div className="dashboard-error" role="alert">
          {error}
        </div>
      )}
      {notice && (
        <div className="workforce-notice" role="status">
          {notice}
        </div>
      )}
    </>
  )
}

type AttendanceRecord = {
  id: string
  employee_id: string
  work_date: string
  time_zone: string
  check_in_at: string | null
  check_out_at: string | null
  break_started_at: string | null
  break_seconds: number
  worked_seconds: number | null
  is_late: boolean
  is_early_departure: boolean
}

type AttendanceCorrection = {
  id: string
  employee_id: string
  work_date: string
  requested_check_in_at: string | null
  requested_check_out_at: string | null
  reason: string
  status: string
  submitted_at: string
}

type AttendanceEvent = {
  id: string
  employee_id: string
  event_type: string
  actor_user_id: string | null
  event_at: string
}

type AttendanceBreak = {
  id: string
  attendance_day_id: string
  started_at: string
  ended_at: string | null
  duration_seconds: number | null
}

type AttendanceAbsence = {
  absence_date: string
  employee_id: string
  employee_name: string
  department_id: string | null
  department_name: string | null
}

type AttendancePolicy = {
  time_zone: string
  scheduled_start: string
  scheduled_end: string
  grace_minutes: number
  workdays: number[]
}

type AttendanceDepartmentPolicy = AttendancePolicy & {
  department_id: string
}

const attendanceRowSchema = z.object({
  id: z.string().uuid(),
  employee_id: z.string().uuid(),
  work_date: z.string(),
  time_zone: z.string(),
  check_in_at: z.string().nullable(),
  check_out_at: z.string().nullable(),
  break_started_at: z.string().nullable(),
  break_seconds: z.number(),
  worked_seconds: z.number().nullable(),
  is_late: z.boolean(),
  is_early_departure: z.boolean(),
})

const correctionSchema = z.object({
  id: z.string().uuid(),
  employee_id: z.string().uuid(),
  work_date: z.string(),
  requested_check_in_at: z.string().nullable(),
  requested_check_out_at: z.string().nullable(),
  reason: z.string(),
  status: z.string(),
  submitted_at: z.string(),
})
const attendanceEventSchema = z.object({
  id: z.string().uuid(),
  employee_id: z.string().uuid(),
  event_type: z.string(),
  actor_user_id: z.string().uuid().nullable(),
  event_at: z.string(),
})
const attendanceBreakSchema = z.object({
  id: z.string().uuid(),
  attendance_day_id: z.string().uuid(),
  started_at: z.string(),
  ended_at: z.string().nullable(),
  duration_seconds: z.number().nullable(),
})
const attendanceAbsenceSchema = z.object({
  absence_date: z.string(),
  employee_id: z.string().uuid(),
  employee_name: z.string(),
  department_id: z.string().uuid().nullable(),
  department_name: z.string().nullable(),
})

export function AttendancePage() {
  const context = useWorkforceContext()
  const [records, setRecords] = useState<AttendanceRecord[]>([])
  const [corrections, setCorrections] = useState<AttendanceCorrection[]>([])
  const [events, setEvents] = useState<AttendanceEvent[]>([])
  const [breaks, setBreaks] = useState<AttendanceBreak[]>([])
  const [absences, setAbsences] = useState<AttendanceAbsence[]>([])
  const [employees, setEmployees] = useState<WorkforceEmployeeOption[]>([])
  const [departmentOptions, setDepartmentOptions] = useState<WorkforceDepartmentOption[]>([])
  const [departmentPolicies, setDepartmentPolicies] = useState<AttendanceDepartmentPolicy[]>([])
  const [assignedDepartmentIds, setAssignedDepartmentIds] = useState<string[]>([])
  const [departmentScheduleId, setDepartmentScheduleId] = useState('')
  const [policy, setPolicy] = useState<AttendancePolicy | null>(null)
  const [canManage, setCanManage] = useState(false)
  const [canReview, setCanReview] = useState(false)
  const [employeeId, setEmployeeId] = useState<string | null>(null)
  const [loadedKey, setLoadedKey] = useState('')
  const [refreshVersion, setRefreshVersion] = useState(0)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const [correctionDate, setCorrectionDate] = useState(todayInputDate())
  const [correctionIn, setCorrectionIn] = useState('')
  const [correctionOut, setCorrectionOut] = useState('')
  const [correctionReason, setCorrectionReason] = useState('')
  const [employeeFilter, setEmployeeFilter] = useState('')
  const [departmentFilter, setDepartmentFilter] = useState('')
  const [timeZoneInput, setTimeZoneInput] = useState('UTC')
  const [startInput, setStartInput] = useState('09:00')
  const [endInput, setEndInput] = useState('17:00')
  const [graceInput, setGraceInput] = useState('5')
  const [workdaysInput, setWorkdaysInput] = useState<number[]>([1, 2, 3, 4, 5])
  const [departmentTimeZoneInput, setDepartmentTimeZoneInput] = useState('UTC')
  const [departmentStartInput, setDepartmentStartInput] = useState('09:00')
  const [departmentEndInput, setDepartmentEndInput] = useState('17:00')
  const [departmentGraceInput, setDepartmentGraceInput] = useState('5')
  const [departmentWorkdaysInput, setDepartmentWorkdaysInput] = useState<number[]>([1, 2, 3, 4, 5])

  const organizationId = context.organizationId
  const userId = context.userId
  const requestKey = `${organizationId ?? ''}:${userId ?? ''}`
  function selectDepartmentSchedule(departmentId: string) {
    const selected = departmentPolicies.find((entry) => entry.department_id === departmentId)
    setDepartmentScheduleId(departmentId)
    setDepartmentTimeZoneInput(selected?.time_zone ?? policy?.time_zone ?? 'UTC')
    setDepartmentStartInput((selected?.scheduled_start ?? policy?.scheduled_start ?? '09:00').slice(0, 5))
    setDepartmentEndInput((selected?.scheduled_end ?? policy?.scheduled_end ?? '17:00').slice(0, 5))
    setDepartmentGraceInput(String(selected?.grace_minutes ?? policy?.grace_minutes ?? 5))
    setDepartmentWorkdaysInput(selected?.workdays ?? policy?.workdays ?? [1, 2, 3, 4, 5])
  }

  const currentRecord = useMemo(
    () => records.find((record) => record.employee_id === employeeId && !record.check_out_at) ?? null,
    [employeeId, records],
  )
  const employeeNames = useMemo(
    () => new Map(employees.map((employee) => [
      employee.id,
      `${employee.first_name} ${employee.last_name}`,
    ])),
    [employees],
  )
  const employeeById = useMemo(
    () => new Map(employees.map((employee) => [employee.id, employee])),
    [employees],
  )
  const departments = useMemo(
    () => departmentOptions.filter((department) =>
      employees.some((employee) => employee.department_id === department.id),
    ),
    [departmentOptions, employees],
  )
  const visibleAttendance = records.filter((record) => {
    const employee = employeeById.get(record.employee_id)
    return (!employeeFilter || record.employee_id === employeeFilter)
      && (!departmentFilter || employee?.department_id === departmentFilter)
  })
  const visibleCorrections = corrections.filter((correction) => {
    const employee = employeeById.get(correction.employee_id)
    return (!employeeFilter || correction.employee_id === employeeFilter)
      && (!departmentFilter || employee?.department_id === departmentFilter)
  })
  const breakCountByDay = useMemo(() => {
    const counts = new Map<string, number>()
    for (const breakPeriod of breaks) {
      counts.set(
        breakPeriod.attendance_day_id,
        (counts.get(breakPeriod.attendance_day_id) ?? 0) + 1,
      )
    }
    return counts
  }, [breaks])
  const manageableDepartments = canManage
    ? departments
    : departments.filter((department) => assignedDepartmentIds.includes(department.id))

  useEffect(() => {
    if (!organizationId || !userId) return
    let active = true
    async function load() {
      try {
        const [attendanceResult, correctionResult, eventsResult, policyResult, selfResult, employeesResult, departmentsResult, breaksResult, absenceResult, departmentPolicyResult, assignmentsResult] =
          await Promise.all([
            supabase
              .from('attendance_days')
              .select(
                'id, employee_id, work_date, time_zone, check_in_at, check_out_at, break_started_at, break_seconds, worked_seconds, is_late, is_early_departure',
              )
              .eq('organization_id', organizationId!)
              .order('work_date', { ascending: false })
              .limit(180),
            supabase
              .from('attendance_corrections')
              .select(
                'id, employee_id, work_date, requested_check_in_at, requested_check_out_at, reason, status, submitted_at',
              )
              .eq('organization_id', organizationId!)
              .order('submitted_at', { ascending: false })
              .limit(50),
            supabase
              .from('attendance_events')
              .select('id, employee_id, event_type, actor_user_id, event_at')
              .eq('organization_id', organizationId!)
              .order('event_at', { ascending: false })
              .limit(300),
            supabase
              .from('attendance_policies')
              .select('time_zone, scheduled_start, scheduled_end, grace_minutes, workdays')
              .eq('organization_id', organizationId!)
              .maybeSingle(),
            supabase.rpc('current_workforce_employee', {
              p_organization_id: organizationId!,
            }),
            supabase
              .from('employees')
              .select('id, first_name, last_name, department_id')
              .eq('organization_id', organizationId!)
              .order('last_name'),
            supabase
              .from('departments')
              .select('id, name')
              .eq('organization_id', organizationId!)
              .order('name'),
            supabase
              .from('attendance_breaks')
              .select('id, attendance_day_id, started_at, ended_at, duration_seconds')
              .eq('organization_id', organizationId!)
              .order('started_at', { ascending: false })
              .limit(600),
            supabase.rpc('get_workforce_attendance_absences', {
              p_organization_id: organizationId!,
              p_from: dateDaysAgo(29),
              p_to: utcTodayInputDate(),
              p_department_id: null,
            }),
            supabase
              .from('attendance_department_policies')
              .select('department_id, time_zone, scheduled_start, scheduled_end, grace_minutes, workdays')
              .eq('organization_id', organizationId!),
            supabase
              .from('department_management_assignments')
              .select('department_id')
              .eq('organization_id', organizationId!)
              .eq('user_id', userId!),
          ])
        if (attendanceResult.error) throw attendanceResult.error
        if (correctionResult.error) throw correctionResult.error
        if (eventsResult.error) throw eventsResult.error
        if (policyResult.error) throw policyResult.error
        if (selfResult.error) {
          throw new Error('Your employee record could not be verified. Refresh the page and try again.')
        }
        if (employeesResult.error) throw employeesResult.error
        if (departmentsResult.error) throw departmentsResult.error
        if (breaksResult.error) throw breaksResult.error
        if (absenceResult.error) throw absenceResult.error
        if (departmentPolicyResult.error) throw departmentPolicyResult.error
        if (assignmentsResult.error) throw assignmentsResult.error
        const parsedAttendance = z.array(attendanceRowSchema).safeParse(
          attendanceResult.data ?? [],
        )
        const parsedCorrections = z.array(correctionSchema).safeParse(
          correctionResult.data ?? [],
        )
        const parsedEvents = z.array(attendanceEventSchema).safeParse(
          eventsResult.data ?? [],
        )
        const parsedBreaks = z.array(attendanceBreakSchema).safeParse(breaksResult.data ?? [])
        const parsedAbsences = z.array(attendanceAbsenceSchema).safeParse(absenceResult.data ?? [])
        if (!parsedAttendance.success || !parsedCorrections.success || !parsedEvents.success
          || !parsedBreaks.success || !parsedAbsences.success) {
          throw new Error('Attendance data failed validation.')
        }
        if (active) {
          setRecords(parsedAttendance.data)
          setCorrections(parsedCorrections.data)
          setEvents(parsedEvents.data)
          setBreaks(parsedBreaks.data)
          setAbsences(parsedAbsences.data)
          setEmployees(employeesResult.data ?? [])
          setDepartmentOptions(departmentsResult.data ?? [])
          setDepartmentPolicies(departmentPolicyResult.data ?? [])
          setAssignedDepartmentIds((assignmentsResult.data ?? []).map((assignment) => assignment.department_id))
          setPolicy(policyResult.data as AttendancePolicy | null)
          setEmployeeId(selfResult.data)
          if (policyResult.data) {
            setTimeZoneInput(policyResult.data.time_zone)
            setStartInput(policyResult.data.scheduled_start.slice(0, 5))
            setEndInput(policyResult.data.scheduled_end.slice(0, 5))
            setGraceInput(String(policyResult.data.grace_minutes))
            setWorkdaysInput(policyResult.data.workdays)
          }
          setLoadedKey(requestKey)
        }
        const [manage, review] = await Promise.all([
          checkPermission(organizationId!, 'attendance:manage'),
          checkPermission(organizationId!, 'attendance:manage_assigned'),
        ])
        if (active) {
          setCanManage(manage)
          setCanReview(manage || review)
        }
      } catch (loadError: unknown) {
        if (active) setError(errorText(loadError))
      }
    }
    void load()
    return () => {
      active = false
    }
  }, [organizationId, requestKey, refreshVersion, userId])

  const run = useCallback(
    async (operation: () => Promise<unknown>, success: string) => {
      setBusy(true)
      setError(null)
      setNotice(null)
      try {
        await operation()
        setNotice(success)
        setRefreshVersion((value) => value + 1)
      } catch (operationError: unknown) {
        setError(errorText(operationError))
      } finally {
        setBusy(false)
      }
    },
    [],
  )

  async function attendanceAction(
    procedure: string,
    success: string,
  ) {
    if (!organizationId) return
    await run(async () => {
      const { error: rpcError } = await supabase.rpc(procedure, {
        p_organization_id: organizationId,
      })
      if (rpcError) throw rpcError
    }, success)
  }

  async function submitCorrection(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!organizationId) return
    await run(async () => {
      const { error: rpcError } = await supabase.rpc(
        'submit_attendance_correction',
        {
          p_organization_id: organizationId,
          p_work_date: correctionDate,
          p_requested_check_in_at: correctionIn
            ? dateTimeLocalToIso(correctionIn, policy?.time_zone ?? 'UTC')
            : null,
          p_requested_check_out_at: correctionOut
            ? dateTimeLocalToIso(correctionOut, policy?.time_zone ?? 'UTC')
            : null,
          p_reason: correctionReason,
        },
      )
      if (rpcError) throw rpcError
      setCorrectionIn('')
      setCorrectionOut('')
      setCorrectionReason('')
    }, 'Correction request submitted for review.')
  }

  async function savePolicy(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!organizationId || !policy) return
    await run(async () => {
      const { error: rpcError } = await supabase.rpc('set_attendance_policy', {
        p_organization_id: organizationId,
        p_time_zone: timeZoneInput,
        p_scheduled_start: startInput,
        p_scheduled_end: endInput,
        p_grace_minutes: Number(graceInput),
        p_workdays: workdaysInput,
      })
      if (rpcError) throw rpcError
    }, 'Working schedule saved.')
  }

  async function saveDepartmentPolicy(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!organizationId || !departmentScheduleId) return
    await run(async () => {
      const { error: rpcError } = await supabase.rpc('set_department_attendance_policy', {
        p_organization_id: organizationId,
        p_department_id: departmentScheduleId,
        p_time_zone: departmentTimeZoneInput,
        p_scheduled_start: departmentStartInput,
        p_scheduled_end: departmentEndInput,
        p_grace_minutes: Number(departmentGraceInput),
        p_workdays: departmentWorkdaysInput,
      })
      if (rpcError) throw rpcError
    }, 'Department schedule saved. It takes effect the next local day.')
  }

  async function reviewCorrection(id: string, approve: boolean) {
    if (!organizationId) return
    await run(async () => {
      const { error: rpcError } = await supabase.rpc(
        'review_attendance_correction',
        {
          p_organization_id: organizationId,
          p_correction_id: id,
          p_approve: approve,
          p_review_note: null,
        },
      )
      if (rpcError) throw rpcError
    }, approve ? 'Correction approved.' : 'Correction declined.')
  }

  if (context.isLoading) return <div className="dashboard-content">Loading attendance…</div>

  return (
    <main className="dashboard-content workforce-page">
      <PageHeader
        eyebrow="WORKFORCE"
        title="Attendance"
        description={`Check in, review working time, and request corrections for ${context.organizationName}. Times are recorded by the server and displayed in your local time.`}
      />
      <PageFeedback error={error} notice={notice} />
      {!employeeId && (
        <div className="workforce-notice">
          Your account is not linked to one active employee record. Ask an organization administrator to link it before using attendance actions.
        </div>
      )}
      <section className="workforce-grid">
        <article className="management-panel workforce-card">
          <div className="workforce-card-heading">
            <Clock3 size={19} />
            <div>
              <h2>Today</h2>
              <p>{policy ? `${policy.scheduled_start.slice(0, 5)}–${policy.scheduled_end.slice(0, 5)} · ${policy.time_zone}` : 'Schedule unavailable'}</p>
            </div>
          </div>
          <div className="workforce-actions">
            {!currentRecord ? (
              <button
                className="primary-button"
                type="button"
                disabled={busy || !employeeId}
                onClick={() => void attendanceAction('start_attendance', 'Check-in recorded.')}
              >
                Check in
              </button>
            ) : (
              <>
                <span className="workforce-status">
                  Checked in {localTime(currentRecord.check_in_at)}
                </span>
                {!currentRecord.break_started_at ? (
                  <button
                    className="button-secondary"
                    type="button"
                    disabled={busy}
                    onClick={() => void attendanceAction('start_attendance_break', 'Break started.')}
                  >
                    Start break
                  </button>
                ) : (
                  <button
                    className="button-secondary"
                    type="button"
                    disabled={busy}
                    onClick={() => void attendanceAction('end_attendance_break', 'Break ended.')}
                  >
                    End break
                  </button>
                )}
                <button
                  className="primary-button"
                  type="button"
                  disabled={busy || Boolean(currentRecord.break_started_at)}
                  onClick={() => void attendanceAction('end_attendance', 'Check-out recorded.')}
                >
                  Check out
                </button>
              </>
            )}
          </div>
          {currentRecord?.is_late && <span className="workforce-tag">Late arrival</span>}
        </article>

        <article className="management-panel workforce-card">
          <div className="workforce-card-heading">
            <CalendarDays size={19} />
            <div>
              <h2>Request a correction</h2>
              <p>For attendance in the last 30 days. Enter times in {policy?.time_zone ?? 'the organization time zone'}; a manager must review them.</p>
            </div>
          </div>
          <form className="workforce-form" onSubmit={(event) => void submitCorrection(event)}>
            <label className="form-field">
              <span>Work date</span>
              <input
                type="date"
                value={correctionDate}
                max={todayInputDate()}
                onChange={(event) => setCorrectionDate(event.target.value)}
                required
              />
            </label>
            <div className="workforce-form-row">
              <label className="form-field">
                <span>Correct check-in</span>
                <input
                  type="datetime-local"
                  value={correctionIn}
                  onChange={(event) => setCorrectionIn(event.target.value)}
                />
              </label>
              <label className="form-field">
                <span>Correct check-out</span>
                <input
                  type="datetime-local"
                  value={correctionOut}
                  onChange={(event) => setCorrectionOut(event.target.value)}
                />
              </label>
            </div>
            <label className="form-field">
              <span>Reason</span>
              <textarea
                value={correctionReason}
                onChange={(event) => setCorrectionReason(event.target.value)}
                minLength={8}
                maxLength={1000}
                required
              />
            </label>
            <button className="primary-button" type="submit" disabled={busy || !employeeId}>
              Submit correction
            </button>
          </form>
        </article>

        {canManage && policy && (
          <article className="management-panel workforce-card">
            <div className="workforce-card-heading">
              <ShieldCheck size={19} />
              <div>
                <h2>Working schedule</h2>
                <p>Default schedule. Changes take effect the next local day to preserve absence history.</p>
              </div>
            </div>
            <form className="workforce-form" onSubmit={(event) => void savePolicy(event)}>
              <label className="form-field">
                <span>IANA time zone</span>
                <input value={timeZoneInput} onChange={(event) => setTimeZoneInput(event.target.value)} required />
              </label>
              <div className="workforce-form-row">
                <label className="form-field">
                  <span>Start</span>
                  <input type="time" value={startInput} onChange={(event) => setStartInput(event.target.value)} required />
                </label>
                <label className="form-field">
                  <span>End</span>
                  <input type="time" value={endInput} onChange={(event) => setEndInput(event.target.value)} required />
                </label>
              </div>
              <label className="form-field">
                <span>Late grace period (minutes)</span>
                <input type="number" min="0" max="240" value={graceInput} onChange={(event) => setGraceInput(event.target.value)} required />
              </label>
              <fieldset className="workforce-weekdays">
                <legend>Scheduled workdays</legend>
                {['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].map((day, index) => {
                  const dayNumber = index + 1
                  return (
                    <label key={day}>
                      <input
                        type="checkbox"
                        checked={workdaysInput.includes(dayNumber)}
                        onChange={(event) => setWorkdaysInput((current) =>
                          event.target.checked
                            ? [...current, dayNumber].sort()
                            : current.filter((value) => value !== dayNumber),
                        )}
                      />
                      {day}
                    </label>
                  )
                })}
              </fieldset>
              <button className="primary-button" type="submit" disabled={busy}>Save schedule</button>
            </form>
          </article>
        )}
        {canReview && manageableDepartments.length > 0 && (
          <article className="management-panel workforce-card">
            <div className="workforce-card-heading">
              <ShieldCheck size={19} />
              <div>
                <h2>Department schedule</h2>
                <p>Overrides the default schedule from the next local day.</p>
              </div>
            </div>
            <form className="workforce-form" onSubmit={(event) => void saveDepartmentPolicy(event)}>
              <label className="form-field">
                <span>Department</span>
                <select
                  value={departmentScheduleId}
                  onChange={(event) => selectDepartmentSchedule(event.target.value)}
                  required
                >
                  <option value="">Select a department</option>
                  {manageableDepartments.map((department) => (
                    <option value={department.id} key={department.id}>{department.name}</option>
                  ))}
                </select>
              </label>
              <label className="form-field">
                <span>IANA time zone</span>
                <input value={departmentTimeZoneInput} onChange={(event) => setDepartmentTimeZoneInput(event.target.value)} required />
              </label>
              <div className="workforce-form-row">
                <label className="form-field">
                  <span>Start</span>
                  <input type="time" value={departmentStartInput} onChange={(event) => setDepartmentStartInput(event.target.value)} required />
                </label>
                <label className="form-field">
                  <span>End</span>
                  <input type="time" value={departmentEndInput} onChange={(event) => setDepartmentEndInput(event.target.value)} required />
                </label>
              </div>
              <label className="form-field">
                <span>Late grace period (minutes)</span>
                <input type="number" min="0" max="240" value={departmentGraceInput} onChange={(event) => setDepartmentGraceInput(event.target.value)} required />
              </label>
              <fieldset className="workforce-weekdays">
                <legend>Scheduled workdays</legend>
                {['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].map((day, index) => {
                  const dayNumber = index + 1
                  return (
                    <label key={day}>
                      <input
                        type="checkbox"
                        checked={departmentWorkdaysInput.includes(dayNumber)}
                        onChange={(event) => setDepartmentWorkdaysInput((current) =>
                          event.target.checked
                            ? [...current, dayNumber].sort()
                            : current.filter((value) => value !== dayNumber),
                        )}
                      />
                      {day}
                    </label>
                  )
                })}
              </fieldset>
              <button className="primary-button" type="submit" disabled={busy || !departmentScheduleId}>Save department schedule</button>
            </form>
          </article>
        )}
      </section>

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading">
          <h2>Attendance history</h2>
          <span>{loadedKey === requestKey ? `${records.length} records` : 'Loading…'}</span>
        </div>
        <div className="workforce-filters">
          <label className="form-field">
            <span>Employee</span>
            <select value={employeeFilter} onChange={(event) => setEmployeeFilter(event.target.value)}>
              <option value="">All visible employees</option>
              {employees.map((employee) => (
                <option value={employee.id} key={employee.id}>
                  {employee.first_name} {employee.last_name}
                </option>
              ))}
            </select>
          </label>
          <label className="form-field">
            <span>Department</span>
            <select value={departmentFilter} onChange={(event) => setDepartmentFilter(event.target.value)}>
              <option value="">All visible departments</option>
              {departments.map((department) => (
                <option value={department.id} key={department.id}>{department.name}</option>
              ))}
            </select>
          </label>
        </div>
        <div className="workforce-table-wrap">
          <table className="workforce-table">
            <thead>
              <tr><th>Date</th><th>Employee</th><th>Check-in</th><th>Check-out</th><th>Break periods</th><th>Work time</th><th>Status</th></tr>
            </thead>
            <tbody>
              {visibleAttendance.map((record) => (
                <tr key={record.id}>
                  <td>{localDate(record.work_date)}</td>
                  <td>{record.employee_id === employeeId ? 'You' : employeeNames.get(record.employee_id) ?? `Employee ${record.employee_id.slice(0, 8)}`}</td>
                  <td>{localTime(record.check_in_at, record.time_zone)}</td>
                  <td>{localTime(record.check_out_at, record.time_zone)}</td>
                  <td>
                    <details>
                      <summary>{breakCountByDay.get(record.id) ?? 0} · {Math.floor(record.break_seconds / 60)}m</summary>
                      {breaks.filter((entry) => entry.attendance_day_id === record.id).map((entry) => (
                        <small className="workforce-break-period" key={entry.id}>
                          {localTime(entry.started_at, record.time_zone)} – {entry.ended_at ? localTime(entry.ended_at, record.time_zone) : 'In progress'}
                        </small>
                      ))}
                    </details>
                  </td>
                  <td>{record.worked_seconds === null ? 'In progress' : `${Math.floor(record.worked_seconds / 3600)}h ${Math.floor((record.worked_seconds % 3600) / 60)}m`}</td>
                  <td>{record.is_late ? 'Late' : record.is_early_departure ? 'Early departure' : 'Recorded'}</td>
                </tr>
              ))}
              {loadedKey === requestKey && visibleAttendance.length === 0 && (
                <tr><td colSpan={7}>No attendance records in your authorized scope yet.</td></tr>
              )}
            </tbody>
          </table>
        </div>
      </section>

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading">
          <h2>Scheduled absences</h2>
          <span>Derived for the last 30 days from effective schedules, holidays, and recorded attendance</span>
        </div>
        {absences.length ? (
          <div className="workforce-list">
            {absences.map((absence) => (
              <article className="workforce-list-row" key={`${absence.absence_date}:${absence.employee_id}`}>
                <div>
                  <strong>{localDate(absence.absence_date)} · No check-in</strong>
                  <small>{absence.employee_id === employeeId ? 'You' : absence.employee_name} · {absence.department_name ?? 'No department'}</small>
                </div>
                <CalendarDays size={16} aria-hidden="true" />
              </article>
            ))}
          </div>
        ) : (
          <p className="workforce-muted">No scheduled absences in the selected recent period.</p>
        )}
      </section>

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading">
          <h2>Correction requests</h2>
          <span>{canReview ? 'Authorized review queue' : 'Your requests'}</span>
        </div>
        {visibleCorrections.length === 0 ? (
          <p className="workforce-muted">No correction requests are visible.</p>
        ) : (
          <div className="workforce-list">
            {visibleCorrections.map((correction) => (
              <article className="workforce-list-row" key={correction.id}>
                <div>
                  <strong>{localDate(correction.work_date)} · {correction.status}</strong>
                  <small>{correction.employee_id === employeeId ? 'You' : employeeNames.get(correction.employee_id) ?? `Employee ${correction.employee_id.slice(0, 8)}`} · {correction.reason}</small>
                  <small>{localTime(correction.requested_check_in_at)} – {localTime(correction.requested_check_out_at)}</small>
                </div>
                {canReview && correction.status === 'pending' && correction.employee_id !== employeeId && (
                  <div className="workforce-actions">
                    <button className="button-secondary" type="button" disabled={busy} onClick={() => void reviewCorrection(correction.id, false)}>Decline</button>
                    <button className="primary-button" type="button" disabled={busy} onClick={() => void reviewCorrection(correction.id, true)}>Approve</button>
                  </div>
                )}
              </article>
            ))}
          </div>
        )}
      </section>

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading">
          <h2>Attendance audit history</h2>
          <span>Recorded check-in, break, checkout, and correction events</span>
        </div>
        {events.length ? (
          <div className="workforce-list">
            {events.map((entry) => (
              <article className="workforce-list-row" key={entry.id}>
                <div>
                  <strong>{entry.event_type.replaceAll('_', ' ')}</strong>
                  <small>{entry.employee_id === employeeId ? 'You' : employeeNames.get(entry.employee_id) ?? `Employee ${entry.employee_id.slice(0, 8)}`} · {localTime(entry.event_at)}</small>
                </div>
                <Clock3 size={16} aria-hidden="true" />
              </article>
            ))}
          </div>
        ) : (
          <p className="workforce-muted">No audit events are visible in this scope.</p>
        )}
      </section>
    </main>
  )
}

type LeaveType = {
  id: string
  name: string
  annual_allowance_days: number
  max_consecutive_days: number | null
  accrual_method: 'annual' | 'monthly'
  prorate_by_hire_date: boolean
  carryover_limit_days: number
  carryover_expiry_months: number
  is_paid: boolean
  is_active: boolean
}

type LeaveHoliday = {
  holiday_date: string
  name: string
}

type LeaveBalanceEvent = {
  leave_type_id: string
  amount_days: number
  source_year: number
  target_year: number
  expires_on: string | null
}

type LeaveRequest = {
  id: string
  employee_id: string
  leave_type_id: string
  start_date: string
  end_date: string
  requested_days: number
  reason: string
  status: string
  submitted_at: string
}

type LeaveRequestEvent = {
  id: string
  employee_id: string
  actor_user_id: string | null
  event_type: string
  old_status: string | null
  new_status: string
  created_at: string
}

type LeaveBalance = {
  leave_type_id: string
  leave_type_name: string
  annual_allowance: number
  used_days: number
  pending_days: number
  remaining_days: number
}

type LeaveEmployeeOption = {
  id: string
  first_name: string
  last_name: string
}

function formatLeaveDays(value: number) {
  return new Intl.NumberFormat(undefined, { maximumFractionDigits: 2 }).format(value)
}

const leaveTypeSchema = z.object({
  id: z.string().uuid(),
  name: z.string(),
  annual_allowance_days: z.number(),
  max_consecutive_days: z.number().nullable(),
  accrual_method: z.enum(['annual', 'monthly']),
  prorate_by_hire_date: z.boolean(),
  carryover_limit_days: z.number(),
  carryover_expiry_months: z.number(),
  is_paid: z.boolean(),
  is_active: z.boolean(),
})
const leaveHolidaySchema = z.object({
  holiday_date: z.string(),
  name: z.string(),
})
const leaveBalanceEventSchema = z.object({
  leave_type_id: z.string().uuid(),
  amount_days: z.number(),
  source_year: z.number(),
  target_year: z.number(),
  expires_on: z.string().nullable(),
})
const leaveRequestSchema = z.object({
  id: z.string().uuid(),
  employee_id: z.string().uuid(),
  leave_type_id: z.string().uuid(),
  start_date: z.string(),
  end_date: z.string(),
  requested_days: z.number(),
  reason: z.string(),
  status: z.string(),
  submitted_at: z.string(),
})
const leaveBalanceSchema = z.object({
  leave_type_id: z.string().uuid(),
  leave_type_name: z.string(),
  annual_allowance: z.number(),
  used_days: z.number(),
  pending_days: z.number(),
  remaining_days: z.number(),
})
const leaveEventSchema = z.object({
  id: z.string().uuid(),
  employee_id: z.string().uuid(),
  actor_user_id: z.string().uuid().nullable(),
  event_type: z.string(),
  old_status: z.string().nullable(),
  new_status: z.string(),
  created_at: z.string(),
})

export function LeavePage() {
  const context = useWorkforceContext()
  const [types, setTypes] = useState<LeaveType[]>([])
  const [requests, setRequests] = useState<LeaveRequest[]>([])
  const [leaveEvents, setLeaveEvents] = useState<LeaveRequestEvent[]>([])
  const [holidays, setHolidays] = useState<LeaveHoliday[]>([])
  const [carryoverEvents, setCarryoverEvents] = useState<LeaveBalanceEvent[]>([])
  const [employees, setEmployees] = useState<LeaveEmployeeOption[]>([])
  const [balances, setBalances] = useState<LeaveBalance[]>([])
  const [employeeId, setEmployeeId] = useState<string | null>(null)
  const [canManage, setCanManage] = useState(false)
  const [canReview, setCanReview] = useState(false)
  const [permissionsKey, setPermissionsKey] = useState('')
  const [requestType, setRequestType] = useState('')
  const [startDate, setStartDate] = useState('')
  const [endDate, setEndDate] = useState('')
  const [reason, setReason] = useState('')
  const [requestValidationError, setRequestValidationError] = useState<string | null>(null)
  const [newTypeName, setNewTypeName] = useState('')
  const [newTypeAllowance, setNewTypeAllowance] = useState('10')
  const [holidayDate, setHolidayDate] = useState('')
  const [holidayName, setHolidayName] = useState('')
  const [policyEdits, setPolicyEdits] = useState<Record<string, {
    allowance: string
    maxConsecutive: string
    accrualMethod: 'annual' | 'monthly'
    prorateByHireDate: boolean
    carryoverLimit: string
    carryoverExpiry: string
    isPaid: boolean
  }>>({})
  const [loadedKey, setLoadedKey] = useState('')
  const [refreshVersion, setRefreshVersion] = useState(0)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const requestKey = `${context.organizationId ?? ''}:${context.userId ?? ''}`

  useEffect(() => {
    if (!context.organizationId || !context.userId) return
    let active = true
    async function load() {
      try {
        const organizationId = context.organizationId!
        const [typeResult, requestResult, eventsResult, balanceResult, selfResult, employeesResult, holidayResult, balanceEventResult] =
          await Promise.all([
            supabase
              .from('leave_types')
              .select('id, name, annual_allowance_days, max_consecutive_days, accrual_method, prorate_by_hire_date, carryover_limit_days, carryover_expiry_months, is_paid, is_active')
              .eq('organization_id', organizationId)
              .eq('is_active', true)
              .order('name'),
            supabase
              .from('leave_requests')
              .select('id, employee_id, leave_type_id, start_date, end_date, requested_days, reason, status, submitted_at')
              .eq('organization_id', organizationId)
              .order('start_date', { ascending: false })
              .limit(200),
            supabase
              .from('leave_request_events')
              .select('id, employee_id, actor_user_id, event_type, old_status, new_status, created_at')
              .eq('organization_id', organizationId)
              .order('created_at', { ascending: false })
              .limit(200),
            supabase.rpc('get_leave_balances', {
              p_organization_id: organizationId,
              p_year: new Date().getFullYear(),
            }),
            supabase.rpc('current_workforce_employee', {
              p_organization_id: organizationId,
            }),
            supabase
              .from('employees')
              .select('id, first_name, last_name')
              .eq('organization_id', organizationId),
            supabase
              .from('organization_holidays')
              .select('holiday_date, name')
              .eq('organization_id', organizationId)
              .order('holiday_date'),
            supabase
              .from('leave_balance_events')
              .select('leave_type_id, amount_days, source_year, target_year, expires_on')
              .eq('organization_id', organizationId)
              .order('target_year', { ascending: false }),
          ])
        if (typeResult.error) throw typeResult.error
        if (requestResult.error) throw requestResult.error
        if (eventsResult.error) throw eventsResult.error
        if (employeesResult.error) throw employeesResult.error
        if (holidayResult.error) throw holidayResult.error
        if (balanceEventResult.error) throw balanceEventResult.error
        if (selfResult.error) {
          throw new Error('Your employee record could not be verified. Refresh the page and try again.')
        }
        if (balanceResult.error) throw balanceResult.error
        const parsedTypes = z.array(leaveTypeSchema).safeParse(typeResult.data ?? [])
        const parsedRequests = z.array(leaveRequestSchema).safeParse(requestResult.data ?? [])
        const parsedEvents = z.array(leaveEventSchema).safeParse(eventsResult.data ?? [])
        const parsedBalances = z.array(leaveBalanceSchema).safeParse(balanceResult.data ?? [])
        const parsedHolidays = z.array(leaveHolidaySchema).safeParse(holidayResult.data ?? [])
        const parsedCarryover = z.array(leaveBalanceEventSchema).safeParse(balanceEventResult.data ?? [])
        if (!parsedTypes.success || !parsedRequests.success || !parsedEvents.success || !parsedBalances.success
          || !parsedHolidays.success || !parsedCarryover.success) {
          throw new Error('Leave data failed validation.')
        }
        if (active) {
          setTypes(parsedTypes.data)
          setPolicyEdits(Object.fromEntries(parsedTypes.data.map((type) => [
            type.id,
            {
              allowance: String(type.annual_allowance_days),
              maxConsecutive: type.max_consecutive_days === null ? '' : String(type.max_consecutive_days),
              accrualMethod: type.accrual_method,
              prorateByHireDate: type.prorate_by_hire_date,
              carryoverLimit: String(type.carryover_limit_days),
              carryoverExpiry: String(type.carryover_expiry_months),
              isPaid: type.is_paid,
            },
          ])))
          setRequests(parsedRequests.data)
          setLeaveEvents(parsedEvents.data)
          setHolidays(parsedHolidays.data)
          setCarryoverEvents(parsedCarryover.data)
          setEmployees(employeesResult.data ?? [])
          setBalances(parsedBalances.data)
          setEmployeeId(selfResult.data)
          setLoadedKey(requestKey)
          if (!parsedTypes.data.some((type) => type.id === requestType)) {
            setRequestType(parsedTypes.data[0]?.id ?? '')
          }
        }
        const [manage, assigned] = await Promise.all([
          checkPermission(organizationId, 'leave:manage'),
          checkPermission(organizationId, 'leave:manage_assigned'),
        ])
        if (active) {
          setCanManage(manage)
          setCanReview(manage || assigned)
          setPermissionsKey(requestKey)
        }
      } catch (loadError: unknown) {
        if (active) setError(errorText(loadError))
      }
    }
    void load()
    return () => { active = false }
  }, [context.organizationId, context.userId, refreshVersion, requestKey, requestType])

  const run = useCallback(
    async (operation: () => Promise<unknown>, success: string) => {
      setBusy(true)
      setError(null)
      setNotice(null)
      try {
        await operation()
        setNotice(success)
        setRefreshVersion((value) => value + 1)
      } catch (operationError: unknown) {
        setError(errorText(operationError))
      } finally {
        setBusy(false)
      }
    },
    [],
  )

  async function submitRequest(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!context.organizationId) return
    if (!startDate || !endDate) {
      setRequestValidationError('Choose a start date and an end date.')
      return
    }
    if (dateRangeError) {
      setRequestValidationError(null)
      return
    }
    if (reason.trim().length < 3) {
      setRequestValidationError('Enter a reason with at least 3 non-space characters.')
      return
    }
    setRequestValidationError(null)
    await run(async () => {
      const { error: rpcError } = await supabase.rpc('submit_leave_request', {
        p_organization_id: context.organizationId!,
        p_leave_type_id: requestType,
        p_start_date: startDate,
        p_end_date: endDate,
        p_reason: reason,
      })
      if (rpcError) throw rpcError
      setReason('')
    }, 'Leave request submitted. Your balance reserves pending requests.')
  }

  async function reviewRequest(id: string, approve: boolean) {
    if (!context.organizationId) return
    await run(async () => {
      const { error: rpcError } = await supabase.rpc('review_leave_request', {
        p_organization_id: context.organizationId!,
        p_leave_request_id: id,
        p_approve: approve,
        p_review_note: null,
      })
      if (rpcError) throw rpcError
    }, approve ? 'Leave request approved.' : 'Leave request rejected.')
  }

  async function cancelRequest(id: string) {
    if (!context.organizationId) return
    await run(async () => {
      const { error: rpcError } = await supabase.rpc('cancel_leave_request', {
        p_organization_id: context.organizationId!,
        p_leave_request_id: id,
      })
      if (rpcError) throw rpcError
    }, 'Leave request cancelled.')
  }

  async function addLeaveType(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!context.organizationId) return
    await run(async () => {
      const allowance = Number(newTypeAllowance)
      if (!Number.isFinite(allowance) || allowance < 0 || allowance > 366) {
        throw new Error('Annual allowance must be between 0 and 366 days.')
      }
      const { error: insertError } = await supabase.from('leave_types').insert({
        organization_id: context.organizationId,
        name: newTypeName.trim(),
        annual_allowance_days: allowance,
      })
      if (insertError) throw insertError
      setNewTypeName('')
    }, 'Leave policy created.')
  }

  async function saveLeaveType(event: React.FormEvent<HTMLFormElement>, type: LeaveType) {
    event.preventDefault()
    if (!context.organizationId) return
    const values = policyEdits[type.id]
    if (!values) return
    await run(async () => {
      const allowance = Number(values.allowance)
      const maxDays = values.maxConsecutive === '' ? null : Number(values.maxConsecutive)
      const carryoverLimit = Number(values.carryoverLimit)
      const carryoverExpiry = Number(values.carryoverExpiry)
      if (!Number.isFinite(allowance) || allowance < 0 || allowance > 366
          || (maxDays !== null && (!Number.isInteger(maxDays) || maxDays < 1 || maxDays > 366))
          || !Number.isFinite(carryoverLimit) || carryoverLimit < 0 || carryoverLimit > 366
          || !Number.isInteger(carryoverExpiry) || carryoverExpiry < 0 || carryoverExpiry > 12) {
        throw new Error('Review the accrual, allowance, consecutive-day, and carryover values.')
      }
      const { error: updateError } = await supabase
        .from('leave_types')
        .update({
          annual_allowance_days: allowance,
          max_consecutive_days: maxDays,
          accrual_method: values.accrualMethod,
          prorate_by_hire_date: values.prorateByHireDate,
          carryover_limit_days: carryoverLimit,
          carryover_expiry_months: carryoverExpiry,
          is_paid: values.isPaid,
        })
        .eq('organization_id', context.organizationId)
        .eq('id', type.id)
      if (updateError) throw updateError
    }, 'Leave policy updated.')
  }

  async function saveHoliday(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!context.organizationId) return
    await run(async () => {
      const { error: rpcError } = await supabase.rpc('add_organization_holiday', {
        p_organization_id: context.organizationId!,
        p_holiday_date: holidayDate,
        p_name: holidayName.trim(),
      })
      if (rpcError) throw rpcError
      setHolidayDate('')
      setHolidayName('')
    }, 'Organization holiday saved. Leave calculations will exclude it.')
  }

  async function deleteHoliday(date: string) {
    if (!context.organizationId) return
    await run(async () => {
      const { error: rpcError } = await supabase.rpc('delete_organization_holiday', {
        p_organization_id: context.organizationId!,
        p_holiday_date: date,
      })
      if (rpcError) throw rpcError
    }, 'Organization holiday removed.')
  }

  async function closePreviousLeaveYear() {
    if (!context.organizationId) return
    const sourceYear = new Date().getFullYear() - 1
    await run(async () => {
      const { error: rpcError } = await supabase.rpc('close_leave_year', {
        p_organization_id: context.organizationId!,
        p_source_year: sourceYear,
      })
      if (rpcError) throw rpcError
    }, `Leave carryover for ${sourceYear} has been calculated and recorded.`)
  }

  const upcomingCalendar = useMemo(() => {
    const start = new Date(`${utcTodayInputDate()}T00:00:00Z`)
    return Array.from({ length: 30 }, (_, index) => {
      const day = new Date(start)
      day.setUTCDate(day.getUTCDate() + index)
      const date = day.toISOString().slice(0, 10)
      const entries = requests.filter((request) =>
        request.status === 'approved'
        && request.start_date <= date
        && request.end_date >= date,
      )
      return {
        date,
        label: day.toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric', timeZone: 'UTC' }),
        entries,
        holiday: holidays.find((entry) => entry.holiday_date === date) ?? null,
      }
    })
  }, [holidays, requests])
  const visibleRequests = requests
  const dataReady = loadedKey === requestKey
  const permissionsReady = permissionsKey === requestKey
  const canManageCurrentOrganization = permissionsReady && canManage
  const canReviewCurrentOrganization = permissionsReady && canReview
  const dateRangeError = startDate && endDate
    ? endDate < startDate
      ? 'Choose an end date that is the same day as or later than the start date.'
      : startDate.slice(0, 4) !== endDate.slice(0, 4)
        ? 'A leave request must stay within one calendar year.'
        : null
    : null
  const ownPendingRequestCount = requests.filter((request) =>
    request.employee_id === employeeId && request.status === 'pending',
  ).length
  const leaveSummary = useMemo(
    () => balances.reduce((summary, balance) => ({
      entitlement: summary.entitlement + balance.annual_allowance,
      used: summary.used + balance.used_days,
      available: summary.available + balance.remaining_days,
      pending: summary.pending + balance.pending_days,
    }), { entitlement: 0, used: 0, available: 0, pending: 0 }),
    [balances],
  )

  if (context.isLoading) return <div className="dashboard-content">Loading leave…</div>
  if (!context.organizationId) {
    return (
      <main className="dashboard-content workforce-page leave-management-page">
        <LeavePageHeader organizationName={context.organizationName} showRequestAction={false} />
        <div className="workforce-notice" role="status">Select an organization to view leave information.</div>
      </main>
    )
  }
  if (!dataReady) {
    return (
      <main className="dashboard-content workforce-page leave-management-page">
        <LeavePageHeader organizationName={context.organizationName} showRequestAction={false} />
        <PageFeedback error={error} notice={null} />
        {!error && <div className="workforce-notice" role="status">Loading leave information…</div>}
      </main>
    )
  }

  return (
    <main className="dashboard-content workforce-page leave-management-page">
      <LeavePageHeader organizationName={context.organizationName} showRequestAction={Boolean(employeeId)} />
      <PageFeedback error={error} notice={notice} />
      {!permissionsReady && !error && (
        <div className="workforce-notice" role="status">Checking leave permissions…</div>
      )}
      {balances.length > 0 ? (
        <>
          <section className="workforce-balance-grid leave-summary-grid" aria-label="Leave balance summary">
            <article className="stat-card leave-summary-card">
              <span className="leave-summary-label"><CalendarDays size={16} aria-hidden="true" /> Total entitlement</span>
              <strong className="stat-value">{formatLeaveDays(leaveSummary.entitlement)} <span className="leave-summary-unit">days</span></strong>
              <span className="stat-note">Accrued leave plus eligible carryover</span>
            </article>
            <article className="stat-card leave-summary-card">
              <span className="leave-summary-label"><Check size={16} aria-hidden="true" /> Used leave</span>
              <strong className="stat-value">{formatLeaveDays(leaveSummary.used)} <span className="leave-summary-unit">days</span></strong>
              <span className="stat-note">Approved weekdays</span>
            </article>
            <article className="stat-card leave-summary-card">
              <span className="leave-summary-label"><ShieldCheck size={16} aria-hidden="true" /> Available leave</span>
              <strong className="stat-value">{formatLeaveDays(leaveSummary.available)} <span className="leave-summary-unit">days</span></strong>
              <span className="stat-note">After approved and pending requests</span>
            </article>
            <article className="stat-card leave-summary-card">
              <span className="leave-summary-label"><Clock3 size={16} aria-hidden="true" /> Pending requests</span>
              <strong className="stat-value">{ownPendingRequestCount}</strong>
              <span className="stat-note">{formatLeaveDays(leaveSummary.pending)} days reserved this year</span>
            </article>
          </section>
          <section className="leave-type-balances" aria-labelledby="leave-type-balances-title">
            <div className="workforce-section-heading">
              <h2 id="leave-type-balances-title">Balance by leave type</h2>
              <span>Current calendar year</span>
            </div>
            <div className="leave-type-balance-grid">
              {balances.map((balance) => (
                <article className="leave-type-balance-card" key={balance.leave_type_id}>
                  <strong>{balance.leave_type_name}</strong>
                  <span>{formatLeaveDays(balance.remaining_days)} days available</span>
                  <small>{formatLeaveDays(balance.used_days)} used · {formatLeaveDays(balance.pending_days)} pending of {formatLeaveDays(balance.annual_allowance)} total</small>
                </article>
              ))}
            </div>
          </section>
        </>
      ) : (
        <div className="workforce-notice" role="status">No leave balances are available for this account.</div>
      )}

      <section className={`workforce-grid leave-workflow-grid${canManageCurrentOrganization ? ' has-policy' : ''}`}>
        <article className="management-panel workforce-card leave-request-card">
          <div className="workforce-card-heading">
            <CalendarDays size={19} />
            <div><h2>Request leave</h2><p>Weekdays exclude organization holidays; pending requests reserve the balance.</p></div>
          </div>
          <form className="workforce-form" id="leave-request-form" onSubmit={(event) => void submitRequest(event)}>
            <label className="form-field">
              <span>Leave type</span>
              <select value={requestType} onChange={(event) => {
                setRequestType(event.target.value)
                setRequestValidationError(null)
              }} required>
                {types.map((type) => <option value={type.id} key={type.id}>{type.name}</option>)}
              </select>
            </label>
            <div className="workforce-form-row">
              <label className="form-field"><span>Start date</span><input type="date" min={todayInputDate()} value={startDate} onChange={(event) => {
                setStartDate(event.target.value)
                setRequestValidationError(null)
              }} required /></label>
              <label className="form-field">
                <span>End date</span>
                <input
                  type="date"
                  min={startDate || todayInputDate()}
                  max={startDate ? `${startDate.slice(0, 4)}-12-31` : undefined}
                  value={endDate}
                  onChange={(event) => {
                    setEndDate(event.target.value)
                    setRequestValidationError(null)
                  }}
                  aria-invalid={Boolean(dateRangeError)}
                  aria-describedby={dateRangeError ? 'leave-request-date-validation' : undefined}
                  required
                />
              </label>
            </div>
            {dateRangeError && <p className="leave-validation-message" id="leave-request-date-validation" role="alert">{dateRangeError}</p>}
            <label className="form-field">
              <span>Reason (visible to authorized reviewers)</span>
              <textarea value={reason} onChange={(event) => {
                setReason(event.target.value)
                setRequestValidationError(null)
              }} minLength={3} maxLength={2000} aria-invalid={Boolean(requestValidationError)} aria-describedby={requestValidationError ? 'leave-request-validation' : undefined} required />
            </label>
            {requestValidationError && <p className="leave-validation-message" id="leave-request-validation" role="alert">{requestValidationError}</p>}
            {!employeeId && <p className="workforce-muted">Your account needs an employee profile before you can request leave.</p>}
            <button className="primary-button" type="submit" disabled={busy || !employeeId || !types.length || Boolean(dateRangeError)}>Submit request</button>
          </form>
        </article>

        {canManageCurrentOrganization && (
          <article className="management-panel workforce-card leave-policy-card">
            <div className="workforce-card-heading">
              <ShieldCheck size={19} />
              <div><h2>Leave policy</h2><p>Configure accrual, hire-date proration, and carryover rules.</p></div>
            </div>
            <form className="workforce-form" onSubmit={(event) => void addLeaveType(event)}>
              <label className="form-field"><span>New leave type</span><input value={newTypeName} onChange={(event) => setNewTypeName(event.target.value)} minLength={1} maxLength={80} required /></label>
              <label className="form-field"><span>Annual allowance (weekdays)</span><input type="number" min="0" max="366" step="0.5" value={newTypeAllowance} onChange={(event) => setNewTypeAllowance(event.target.value)} required /></label>
              <button className="primary-button" type="submit" disabled={busy}>Add leave type</button>
            </form>
            <div className="workforce-policy-list">
              {types.map((type) => {
                const values = policyEdits[type.id]
                if (!values) return null
                return (
                  <form
                    className="workforce-policy-row"
                    key={type.id}
                    onSubmit={(event) => void saveLeaveType(event, type)}
                  >
                    <strong>{type.name}</strong>
                    <label className="form-field">
                      <span>Annual allowance</span>
                      <input
                        type="number"
                        min="0"
                        max="366"
                        step="0.5"
                        value={values.allowance}
                        onChange={(event) => setPolicyEdits((current) => ({
                          ...current,
                          [type.id]: { ...values, allowance: event.target.value },
                        }))}
                      />
                    </label>
                    <label className="form-field">
                      <span>Maximum consecutive weekdays (optional)</span>
                      <input
                        type="number"
                        min="1"
                        max="366"
                        value={values.maxConsecutive}
                        onChange={(event) => setPolicyEdits((current) => ({
                          ...current,
                          [type.id]: { ...values, maxConsecutive: event.target.value },
                        }))}
                      />
                    </label>
                    <label className="form-field">
                      <span>Accrual</span>
                      <select
                        value={values.accrualMethod}
                        onChange={(event) => setPolicyEdits((current) => ({
                          ...current,
                          [type.id]: {
                            ...values,
                            accrualMethod: event.target.value as 'annual' | 'monthly',
                          },
                        }))}
                      >
                        <option value="annual">Annual entitlement</option>
                        <option value="monthly">Monthly accrual</option>
                      </select>
                    </label>
                    <label className="workforce-checkbox">
                      <input
                        type="checkbox"
                        checked={values.prorateByHireDate}
                        onChange={(event) => setPolicyEdits((current) => ({
                          ...current,
                          [type.id]: { ...values, prorateByHireDate: event.target.checked },
                        }))}
                      />
                      Prorate from hire date
                    </label>
                    <div className="workforce-form-row">
                      <label className="form-field">
                        <span>Carryover limit (days)</span>
                        <input
                          type="number"
                          min="0"
                          max="366"
                          step="0.5"
                          value={values.carryoverLimit}
                          onChange={(event) => setPolicyEdits((current) => ({
                            ...current,
                            [type.id]: { ...values, carryoverLimit: event.target.value },
                          }))}
                        />
                      </label>
                      <label className="form-field">
                        <span>Carryover expiry (months; 0 = none)</span>
                        <input
                          type="number"
                          min="0"
                          max="12"
                          value={values.carryoverExpiry}
                          onChange={(event) => setPolicyEdits((current) => ({
                            ...current,
                            [type.id]: { ...values, carryoverExpiry: event.target.value },
                          }))}
                        />
                      </label>
                    </div>
                    <label className="workforce-checkbox">
                      <input
                        type="checkbox"
                        checked={values.isPaid}
                        onChange={(event) => setPolicyEdits((current) => ({
                          ...current,
                          [type.id]: { ...values, isPaid: event.target.checked },
                        }))}
                      />
                      Paid leave
                    </label>
                    <button className="button-secondary" type="submit" disabled={busy}>Save policy</button>
                  </form>
                )
              })}
            </div>
            <button className="button-secondary" type="button" disabled={busy} onClick={() => void closePreviousLeaveYear()}>
              Close previous leave year and record carryover
            </button>
          </article>
        )}
      </section>

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading">
          <h2>Organization holiday calendar</h2>
          <span>Holiday dates are excluded from leave entitlement usage</span>
        </div>
        {canManageCurrentOrganization && (
          <form className="workforce-form-row leave-holiday-form" onSubmit={(event) => void saveHoliday(event)}>
            <label className="form-field"><span>Date</span><input type="date" value={holidayDate} onChange={(event) => setHolidayDate(event.target.value)} required /></label>
            <label className="form-field"><span>Holiday name</span><input value={holidayName} onChange={(event) => setHolidayName(event.target.value)} minLength={1} maxLength={120} required /></label>
            <button className="primary-button" type="submit" disabled={busy}>Save holiday</button>
          </form>
        )}
        {holidays.length ? (
          <div className="workforce-list">
            {holidays.map((holiday) => (
              <article className="workforce-list-row" key={holiday.holiday_date}>
                <div><strong>{localDate(holiday.holiday_date)} · {holiday.name}</strong></div>
                {canManageCurrentOrganization && <button className="button-secondary" type="button" disabled={busy} onClick={() => void deleteHoliday(holiday.holiday_date)}>Remove</button>}
              </article>
            ))}
          </div>
        ) : <p className="workforce-muted">No organization holidays have been configured.</p>}
      </section>

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading">
          <h2>Carryover audit ledger</h2>
          <span>Recorded when an authorized administrator closes a completed leave year</span>
        </div>
        {carryoverEvents.length ? (
          <div className="workforce-list">
            {carryoverEvents.map((entry, index) => {
              const leaveType = types.find((type) => type.id === entry.leave_type_id)
              return (
                <article className="workforce-list-row" key={`${entry.leave_type_id}:${entry.source_year}:${index}`}>
                  <div>
                    <strong>{leaveType?.name ?? 'Leave'} · {entry.amount_days} days</strong>
                    <small>{entry.source_year} to {entry.target_year} · {entry.expires_on ? `expires ${localDate(entry.expires_on)}` : 'no expiry'}</small>
                  </div>
                  <CalendarDays size={16} aria-hidden="true" />
                </article>
              )
            })}
          </div>
        ) : <p className="workforce-muted">No carryover entries have been recorded.</p>}
      </section>

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading">
          <h2>Upcoming approved leave</h2>
          <span>Next 30 days · visible within your authorized scope</span>
        </div>
        <div className="workforce-calendar">
          {upcomingCalendar.map((day) => (
            <article className={`${day.entries.length ? 'workforce-calendar-day has-leave' : 'workforce-calendar-day'}${day.holiday ? ' has-holiday' : ''}`} key={day.date}>
              <strong>{day.label}</strong>
              {day.holiday && <small className="workforce-holiday-label">{day.holiday.name} · holiday</small>}
              {day.entries.length ? day.entries.map((request) => {
                const employee = employees.find((entry) => entry.id === request.employee_id)
                const leaveType = types.find((type) => type.id === request.leave_type_id)
                return (
                  <small key={request.id}>
                    {request.employee_id === employeeId ? 'You' : employee ? `${employee.first_name} ${employee.last_name}` : 'Approved leave'}
                    {leaveType ? ` · ${leaveType.name}` : ''}
                  </small>
                )
              }) : <small>No leave</small>}
            </article>
          ))}
        </div>
      </section>

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading">
          <h2>{canReviewCurrentOrganization ? 'Leave requests and approvals' : 'Leave history'}</h2>
          <span>{loadedKey === requestKey ? `${visibleRequests.length} records` : 'Loading…'}</span>
        </div>
        {visibleRequests.length === 0 ? (
          <p className="workforce-muted">No requests are visible yet.</p>
        ) : (
          <div className="workforce-list">
            {visibleRequests.map((request) => {
              const leaveType = types.find((type) => type.id === request.leave_type_id)
              const ownRequest = request.employee_id === employeeId
              const employee = employees.find((entry) => entry.id === request.employee_id)
              return (
                <article className="workforce-list-row leave-request-row" key={request.id}>
                  <div className="leave-request-main">
                    <div className="leave-request-heading">
                      <strong>{leaveType?.name ?? 'Leave'}</strong>
                      <span className={`leave-status leave-status-${['pending', 'approved', 'rejected', 'cancelled'].includes(request.status) ? request.status : 'unknown'}`}>
                        {request.status.replaceAll('_', ' ')}
                      </span>
                    </div>
                    <small className="leave-request-meta">
                      {ownRequest ? 'You' : employee ? `${employee.first_name} ${employee.last_name}` : 'Employee'}
                      {' · '}{localDate(request.start_date)} – {localDate(request.end_date)} · {formatLeaveDays(request.requested_days)} weekdays
                    </small>
                    {request.reason.trim() && <small className="leave-request-reason">{request.reason}</small>}
                  </div>
                  <div className="workforce-actions leave-request-actions">
                    {canReviewCurrentOrganization && request.status === 'pending' && !ownRequest && (
                      <>
                        <button className="button-secondary" type="button" disabled={busy} onClick={() => void reviewRequest(request.id, false)}>Reject</button>
                        <button className="primary-button" type="button" disabled={busy} onClick={() => void reviewRequest(request.id, true)}>Approve</button>
                      </>
                    )}
                    {ownRequest && (request.status === 'pending' || (request.status === 'approved' && request.start_date > todayInputDate())) && (
                      <button className="button-secondary" type="button" disabled={busy} onClick={() => void cancelRequest(request.id)}>Cancel</button>
                    )}
                  </div>
                </article>
              )
            })}
          </div>
        )}
        <p className="workforce-muted">Review actions and balance updates run in a database transaction. Leave notifications remain available in-app; optional email delivery is configured separately.</p>
      </section>

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading">
          <h2>Leave audit history</h2>
          <span>Append-only request and decision events</span>
        </div>
        {leaveEvents.length ? (
          <div className="workforce-list">
            {leaveEvents.map((entry) => {
              const employee = employees.find((candidate) => candidate.id === entry.employee_id)
              return (
                <article className="workforce-list-row" key={entry.id}>
                  <div>
                    <strong>{entry.event_type} · {entry.new_status}</strong>
                    <small>{entry.employee_id === employeeId ? 'You' : employee ? `${employee.first_name} ${employee.last_name}` : `Employee ${entry.employee_id.slice(0, 8)}`} · {localTime(entry.created_at)}</small>
                  </div>
                  <CalendarDays size={16} aria-hidden="true" />
                </article>
              )
            })}
          </div>
        ) : (
          <p className="workforce-muted">No leave audit events are visible in this scope.</p>
        )}
      </section>
    </main>
  )
}

type MonitoringSettings = {
  enabled: boolean
  track_work_sessions: boolean
  notice_version: number
  notice_text: string
  retention_days: number
}

type WorkSummary = {
  employee_id: string
  employee_name: string
  department_name: string | null
  recorded_events: number
  last_activity_at: string | null
}

type WorkActivity = {
  id: string
  event_type: string
  recorded_at: string
}

type WorkSession = {
  id: string
  started_at: string
  ended_at: string | null
}

type WorkSessionEvent = {
  id: string
  work_session_id: string
  event_type: 'started' | 'ended'
  event_at: string
}

type WorkSessionSummary = {
  employee_id: string
  employee_name: string
  department_name: string | null
  session_count: number
  total_seconds: number
  last_session_at: string | null
}

type MonitoringAudit = {
  id: string
  actor_user_id: string | null
  old_values: Record<string, unknown>
  new_values: Record<string, unknown>
  created_at: string
}

const workSummarySchema = z.object({
  employee_id: z.string().uuid(),
  employee_name: z.string(),
  department_name: z.string().nullable(),
  recorded_events: z.number(),
  last_activity_at: z.string().nullable(),
})
const workActivitySchema = z.object({
  id: z.string().uuid(),
  event_type: z.string(),
  recorded_at: z.string(),
})
const workSessionSchema = z.object({
  id: z.string().uuid(),
  started_at: z.string(),
  ended_at: z.string().nullable(),
})
const workSessionEventSchema = z.object({
  id: z.string().uuid(),
  work_session_id: z.string().uuid(),
  event_type: z.enum(['started', 'ended']),
  event_at: z.string(),
})
const workSessionSummarySchema = z.object({
  employee_id: z.string().uuid(),
  employee_name: z.string(),
  department_name: z.string().nullable(),
  session_count: z.number(),
  total_seconds: z.number(),
  last_session_at: z.string().nullable(),
})
const monitoringAuditSchema = z.object({
  id: z.string().uuid(),
  actor_user_id: z.string().uuid().nullable(),
  old_values: z.record(z.string(), z.unknown()),
  new_values: z.record(z.string(), z.unknown()),
  created_at: z.string(),
})

export function MonitoringPage() {
  const context = useWorkforceContext()
  const [settings, setSettings] = useState<MonitoringSettings | null>(null)
  const [employeeId, setEmployeeId] = useState<string | null>(null)
  const [acknowledged, setAcknowledged] = useState(false)
  const [canManage, setCanManage] = useState(false)
  const [canRead, setCanRead] = useState(false)
  const [summary, setSummary] = useState<WorkSummary[]>([])
  const [activity, setActivity] = useState<WorkActivity[]>([])
  const [workSessions, setWorkSessions] = useState<WorkSession[]>([])
  const [workSessionEvents, setWorkSessionEvents] = useState<WorkSessionEvent[]>([])
  const [sessionSummary, setSessionSummary] = useState<WorkSessionSummary[]>([])
  const [audit, setAudit] = useState<MonitoringAudit[]>([])
  const [noticeInput, setNoticeInput] = useState('')
  const [retentionInput, setRetentionInput] = useState('90')
  const [enabledInput, setEnabledInput] = useState(false)
  const [trackSessionsInput, setTrackSessionsInput] = useState(false)
  const [loadedKey, setLoadedKey] = useState('')
  const [refreshVersion, setRefreshVersion] = useState(0)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const requestKey = `${context.organizationId ?? ''}:${context.userId ?? ''}`
  const activeWorkSession = workSessions.find((session) => session.ended_at === null) ?? null

  useEffect(() => {
    if (!context.organizationId || !context.userId) return
    let active = true
    async function load() {
      try {
        const organizationId = context.organizationId!
        const [settingsResult, selfResult, manage, read, assignedRead] =
          await Promise.all([
            supabase
              .from('work_monitoring_settings')
              .select('enabled, track_work_sessions, notice_version, notice_text, retention_days')
              .eq('organization_id', organizationId)
              .maybeSingle(),
            supabase.rpc('current_workforce_employee', { p_organization_id: organizationId }),
            checkPermission(organizationId, 'monitoring:manage'),
            checkPermission(organizationId, 'monitoring:read'),
            checkPermission(organizationId, 'monitoring:read_assigned'),
          ])
        if (settingsResult.error) throw settingsResult.error
        if (selfResult.error) {
          throw new Error('Your employee record could not be verified. Monitoring data may be incomplete. Refresh the page and try again.')
        }
        const currentSettings = settingsResult.data as MonitoringSettings | null
        let hasAcknowledged = false
        let ownActivity: WorkActivity[] = []
        let ownSessions: WorkSession[] = []
        let ownSessionEvents: WorkSessionEvent[] = []
        let auditRows: MonitoringAudit[] = []
        let teamSessions: WorkSessionSummary[] = []
        if (manage) {
          const auditResult = await supabase
            .from('work_monitoring_audit')
            .select('id, actor_user_id, old_values, new_values, created_at')
            .eq('organization_id', organizationId)
            .order('created_at', { ascending: false })
            .limit(50)
          if (auditResult.error) throw auditResult.error
          const parsed = z.array(monitoringAuditSchema).safeParse(auditResult.data ?? [])
          if (!parsed.success) throw new Error('Monitoring configuration audit data failed validation.')
          auditRows = parsed.data
        }
        if (currentSettings && currentSettings.enabled) {
          const acknowledgementResult = await supabase
            .from('work_monitoring_acknowledgements')
            .select('notice_version')
            .eq('organization_id', organizationId)
            .eq('user_id', context.userId!)
            .eq('notice_version', currentSettings.notice_version)
            .maybeSingle()
          if (acknowledgementResult.error) throw acknowledgementResult.error
          hasAcknowledged = Boolean(acknowledgementResult.data)
        }
        if (!selfResult.error && selfResult.data) {
          const activityResult = await supabase
            .from('work_activity_records')
            .select('id, event_type, recorded_at')
            .eq('organization_id', organizationId)
            .eq('employee_id', selfResult.data)
            .order('recorded_at', { ascending: false })
            .limit(100)
          if (activityResult.error) throw activityResult.error
          const parsed = z.array(workActivitySchema).safeParse(activityResult.data ?? [])
          if (!parsed.success) throw new Error('Work activity data failed validation.')
          ownActivity = parsed.data
          const [sessionResult, sessionEventsResult] = await Promise.all([
            supabase
              .from('work_sessions')
              .select('id, started_at, ended_at')
              .eq('organization_id', organizationId)
              .eq('employee_id', selfResult.data)
              .order('started_at', { ascending: false })
              .limit(100),
            supabase
              .from('work_session_events')
              .select('id, work_session_id, event_type, event_at')
              .eq('organization_id', organizationId)
              .eq('employee_id', selfResult.data)
              .order('event_at', { ascending: false })
              .limit(100),
          ])
          if (sessionResult.error) throw sessionResult.error
          if (sessionEventsResult.error) throw sessionEventsResult.error
          const parsedSessions = z.array(workSessionSchema).safeParse(sessionResult.data ?? [])
          const parsedSessionEvents = z.array(workSessionEventSchema).safeParse(sessionEventsResult.data ?? [])
          if (!parsedSessions.success || !parsedSessionEvents.success) {
            throw new Error('Work-session data failed validation.')
          }
          ownSessions = parsedSessions.data
          ownSessionEvents = parsedSessionEvents.data
        }
        let teamSummary: WorkSummary[] = []
        if ((read || assignedRead) && currentSettings?.enabled) {
          const end = new Date()
          end.setTime(end.getTime() - 5000)
          const retentionWindowDays = Math.min(30, (currentSettings?.retention_days ?? 30) - 1)
          const start = new Date(end.getTime() - retentionWindowDays * 24 * 60 * 60 * 1000)
          const summaryResult = await supabase.rpc('get_work_activity_summary', {
            p_organization_id: organizationId,
            p_from: start.toISOString(),
            p_to: end.toISOString(),
          })
          if (summaryResult.error) throw summaryResult.error
          const parsed = z.array(workSummarySchema).safeParse(summaryResult.data ?? [])
          if (!parsed.success) throw new Error('Monitoring summary failed validation.')
          teamSummary = parsed.data
        }
        if (read || assignedRead) {
          if (currentSettings?.enabled && currentSettings.track_work_sessions) {
            const end = new Date(Date.now() - 1000)
            const start = new Date(end.getTime() - Math.min(30, currentSettings.retention_days - 1) * 86400000)
            const sessionSummaryResult = await supabase.rpc('get_work_session_summary', {
              p_organization_id: organizationId,
              p_from: start.toISOString(),
              p_to: end.toISOString(),
            })
            if (sessionSummaryResult.error) throw sessionSummaryResult.error
            const parsedSessionSummary = z.array(workSessionSummarySchema).safeParse(sessionSummaryResult.data ?? [])
            if (!parsedSessionSummary.success) throw new Error('Work-session summary failed validation.')
            teamSessions = parsedSessionSummary.data
          }
        }
        if (active) {
          setSettings(currentSettings)
          setEmployeeId(selfResult.data)
          setAcknowledged(hasAcknowledged)
          setCanManage(manage)
          setCanRead(read || assignedRead)
          setActivity(ownActivity)
          setWorkSessions(ownSessions)
          setWorkSessionEvents(ownSessionEvents)
          setSessionSummary(teamSessions)
          setAudit(auditRows)
          setSummary(teamSummary)
          setNoticeInput(currentSettings?.notice_text ?? '')
          setRetentionInput(String(currentSettings?.retention_days ?? 90))
          setEnabledInput(currentSettings?.enabled ?? false)
          setTrackSessionsInput(currentSettings?.track_work_sessions ?? false)
          setLoadedKey(requestKey)
        }
      } catch (loadError: unknown) {
        if (active) setError(errorText(loadError))
      }
    }
    void load()
    return () => { active = false }
  }, [context.organizationId, context.userId, refreshVersion, requestKey])

  const run = useCallback(
    async (operation: () => Promise<unknown>, success: string) => {
      setBusy(true)
      setError(null)
      setNotice(null)
      try {
        await operation()
        setNotice(success)
        setRefreshVersion((value) => value + 1)
      } catch (operationError: unknown) {
        setError(errorText(operationError))
      } finally {
        setBusy(false)
      }
    },
    [],
  )

  async function acknowledge() {
    if (!context.organizationId || !settings) return
    await run(async () => {
      const { error: rpcError } = await supabase.rpc('acknowledge_work_monitoring', {
        p_organization_id: context.organizationId!,
        p_notice_version: settings.notice_version,
      })
      if (rpcError) throw rpcError
    }, 'Monitoring notice acknowledged.')
  }

  async function saveSettings(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!context.organizationId) return
    await run(async () => {
      const sessionNotice = trackSessionsInput
        && !noticeInput.toLowerCase().includes('work session')
        ? `${noticeInput.trim()}\n\nWork-session tracking records server timestamps only when an employee explicitly starts and ends a work session.`
        : noticeInput
      const { error: rpcError } = await supabase.rpc('set_work_monitoring_controls', {
        p_organization_id: context.organizationId!,
        p_enabled: enabledInput,
        p_track_work_sessions: trackSessionsInput,
        p_notice_text: sessionNotice,
        p_retention_days: Number(retentionInput),
      })
      if (rpcError) throw rpcError
    }, 'Monitoring settings saved. Employees must acknowledge the current notice before new activity is recorded.')
  }

  async function startWorkSession() {
    if (!context.organizationId) return
    await run(async () => {
      const { error: rpcError } = await supabase.rpc('start_work_session', {
        p_organization_id: context.organizationId!,
      })
      if (rpcError) throw rpcError
    }, 'Work session started. Only this start time is recorded.')
  }

  async function endWorkSession(id: string) {
    if (!context.organizationId) return
    await run(async () => {
      const { error: rpcError } = await supabase.rpc('end_work_session', {
        p_organization_id: context.organizationId!,
        p_work_session_id: id,
      })
      if (rpcError) throw rpcError
    }, 'Work session ended. Only this end time is recorded.')
  }

  if (context.isLoading) return <div className="dashboard-content">Loading monitoring settings…</div>

  return (
    <main className="dashboard-content workforce-page">
      <PageHeader
        eyebrow="TRANSPARENT WORK ACTIVITY"
        title="Work activity"
        description="Only work-related task changes already recorded in CLYVORA are summarized. No keystrokes, screenshots, browsing, webcam, microphone, or screen-time data is collected."
      />
      <PageFeedback error={error} notice={notice} />
      {settings?.enabled ? (
        <section className="management-panel workforce-card workforce-privacy">
          <div className="workforce-card-heading">
            <ShieldCheck size={20} />
            <div>
              <h2>Organization notice · version {settings.notice_version}</h2>
              <p>{settings.notice_text}</p>
              <small>Retention window: {settings.retention_days} days. Only events recorded after acknowledgement are included.</small>
            </div>
          </div>
          {!acknowledged && (
            <button className="primary-button" type="button" disabled={busy} onClick={() => void acknowledge()}>
              <Check size={16} /> Acknowledge notice
            </button>
          )}
        </section>
      ) : (
        <div className="workforce-notice">
          Work-activity summaries are disabled for this organization. Attendance, leave, and task audit records continue to follow their separate policies.
        </div>
      )}

      {canManage && (
        <section className="management-panel workforce-card">
          <div className="workforce-card-heading">
            <ShieldCheck size={19} />
            <div><h2>Administrator controls</h2><p>Enable only with a clear notice. Changing the notice requires renewed acknowledgement.</p></div>
          </div>
          <form className="workforce-form" onSubmit={(event) => void saveSettings(event)}>
            <label className="workforce-checkbox">
              <input type="checkbox" checked={enabledInput} onChange={(event) => setEnabledInput(event.target.checked)} />
              <span>Enable acknowledged work-activity summaries</span>
            </label>
            <label className="workforce-checkbox">
              <input
                type="checkbox"
                checked={trackSessionsInput}
                onChange={(event) => setTrackSessionsInput(event.target.checked)}
              />
              <span>Offer explicit work-session start/stop tracking</span>
            </label>
            <p className="workforce-muted">
              This records only server timestamps when employees start and end a session. It records no location, screen, typing, browsing, or other activity.
            </p>
            <label className="form-field"><span>Employee notice</span><textarea value={noticeInput} onChange={(event) => setNoticeInput(event.target.value)} minLength={30} maxLength={2000} required /></label>
            <label className="form-field"><span>Retention (30–730 days)</span><input type="number" min="30" max="730" value={retentionInput} onChange={(event) => setRetentionInput(event.target.value)} required /></label>
            <button className="primary-button" type="submit" disabled={busy}>Save monitoring controls</button>
          </form>
        </section>
      )}

      {(workSessions.length > 0 || (settings?.enabled && settings.track_work_sessions)) && (
        <section className="management-panel workforce-section">
          <div className="workforce-section-heading">
            <h2>Work sessions</h2>
            <span>Explicit start and stop times only · not a productivity measure</span>
          </div>
          {activeWorkSession ? (
            <div className="workforce-actions">
              <button
                className="primary-button"
                type="button"
                disabled={busy || !employeeId}
                onClick={() => void endWorkSession(activeWorkSession.id)}
              >
                End work session
              </button>
            </div>
          ) : !settings?.enabled || !settings.track_work_sessions ? (
            <p className="workforce-muted">Work-session tracking is currently disabled. Your retained session history remains visible to you.</p>
          ) : !acknowledged ? (
            <p className="workforce-muted">Acknowledge the current organization notice above before starting a session.</p>
          ) : !employeeId ? (
            <p className="workforce-muted">An active employee record is required to track your sessions.</p>
          ) : (
            <div className="workforce-actions">
              <button className="primary-button" type="button" disabled={busy} onClick={() => void startWorkSession()}>
                Start work session
              </button>
            </div>
          )}
          {workSessions.length ? (
            <div className="workforce-list">
              {workSessions.map((session) => (
                <article className="workforce-list-row" key={session.id}>
                  <div>
                    <strong>{session.ended_at ? 'Session completed' : 'Session in progress'}</strong>
                    <small>{localTime(session.started_at)} – {session.ended_at ? localTime(session.ended_at) : 'Now'}</small>
                  </div>
                  <Clock3 size={16} aria-hidden="true" />
                </article>
              ))}
            </div>
          ) : <p className="workforce-muted">No work sessions have been recorded.</p>}
          {workSessionEvents.length > 0 && (
            <details className="workforce-session-audit">
              <summary>Session audit history ({workSessionEvents.length})</summary>
              <div className="workforce-list">
                {workSessionEvents.map((entry) => (
                  <article className="workforce-list-row" key={entry.id}>
                    <div><strong>Session {entry.event_type}</strong><small>{localTime(entry.event_at)}</small></div>
                  </article>
                ))}
              </div>
            </details>
          )}
        </section>
      )}

      {canRead && settings?.enabled && settings.track_work_sessions && (
        <section className="management-panel workforce-section">
          <div className="workforce-section-heading">
            <h2>Authorized team session summary</h2>
            <span>Actual acknowledged start/stop intervals within retention</span>
          </div>
          {sessionSummary.length ? (
            <div className="workforce-list">
              {sessionSummary.map((entry) => (
                <article className="workforce-list-row" key={entry.employee_id}>
                  <div>
                    <strong>{entry.employee_name}</strong>
                    <small>{entry.department_name ?? 'No department'} · {entry.session_count} sessions</small>
                    <small>{Math.floor(entry.total_seconds / 3600)}h {Math.floor((entry.total_seconds % 3600) / 60)}m recorded · last started {localTime(entry.last_session_at)}</small>
                  </div>
                  <Clock3 size={16} aria-label="Recorded work session" />
                </article>
              ))}
            </div>
          ) : <p className="workforce-muted">No acknowledged team sessions are available.</p>}
          <p className="workforce-muted">Recorded duration is not a measure or inference of productivity.</p>
        </section>
      )}

      {canManage && (
        <section className="management-panel workforce-section">
          <div className="workforce-section-heading">
            <h2>Monitoring configuration audit</h2>
            <span>Latest 50 changes</span>
          </div>
          {audit.length ? (
            <div className="workforce-list">
              {audit.map((entry) => (
                <article className="workforce-list-row" key={entry.id}>
                  <div>
                    <strong>Settings changed · {localTime(entry.created_at)}</strong>
                    <small>Actor: {entry.actor_user_id ?? 'system'}</small>
                    <code>{JSON.stringify(entry.old_values)} → {JSON.stringify(entry.new_values)}</code>
                  </div>
                </article>
              ))}
            </div>
          ) : (
            <p className="workforce-muted">No configuration changes have been recorded.</p>
          )}
        </section>
      )}

      {(canRead && settings?.enabled) && (
        <section className="management-panel workforce-section">
          <div className="workforce-section-heading">
            <h2>Authorized team summary</h2>
            <span>Recorded events only · last 30 days</span>
          </div>
          {summary.length ? (
            <div className="workforce-list">
              {summary.map((entry) => (
                <article className="workforce-list-row" key={entry.employee_id}>
                  <div>
                    <strong>{entry.employee_name}</strong>
                    <small>{entry.department_name ?? 'No department'} · {entry.recorded_events} recorded task events</small>
                    <small>Last recorded: {localTime(entry.last_activity_at)}</small>
                  </div>
                  <Activity size={17} aria-label="Recorded work activity" />
                </article>
              ))}
              {summary.length === 0 && <p className="workforce-muted">No acknowledged team activity is available.</p>}
            </div>
          ) : (
            <p className="workforce-muted">No acknowledged team activity is available.</p>
          )}
          <p className="workforce-muted">Event counts are a record of changes, not a measure or inference of productivity.</p>
        </section>
      )}

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading">
          <h2>Your recorded activity</h2>
          <span>{loadedKey === requestKey ? `${activity.length} events` : 'Loading…'}</span>
        </div>
        {activity.length ? (
          <div className="workforce-list">
            {activity.map((entry) => (
              <article className="workforce-list-row" key={entry.id}>
                <div><strong>{entry.event_type.replaceAll('_', ' ')}</strong><small>{localTime(entry.recorded_at)}</small></div>
                <Activity size={16} aria-hidden="true" />
              </article>
            ))}
          </div>
        ) : (
          <p className="workforce-muted">{employeeId ? 'No activity was recorded for you during the enabled monitoring period.' : 'An employee record is needed to show your personal activity.'}</p>
        )}
      </section>
    </main>
  )
}

type ReportRow = {
  report_date: string
  check_ins: number
  late_arrivals: number
  approved_leave_days: number
  completed_tasks: number
  recorded_work_events: number
}

const reportSchema = z.object({
  report_date: z.string(),
  check_ins: z.number(),
  late_arrivals: z.number(),
  approved_leave_days: z.number(),
  completed_tasks: z.number(),
  recorded_work_events: z.number(),
})

function csvCell(value: string | number) {
  const text = String(value)
  return `"${text.replaceAll('"', '""')}"`
}

function xmlCell(value: string | number, column: number, row: number) {
  let name = ''
  for (let index = column; index > 0; index = Math.floor((index - 1) / 26)) {
    name = String.fromCharCode(65 + ((index - 1) % 26)) + name
  }
  const reference = `${name}${row}`
  if (typeof value === 'number' && Number.isFinite(value)) {
    return `<c r="${reference}"><v>${value}</v></c>`
  }
  const escaped = String(value)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;')
  return `<c r="${reference}" t="inlineStr"><is><t xml:space="preserve">${escaped}</t></is></c>`
}

function excelWorkbook(rows: Array<Array<string | number>>) {
  const sheetRows = rows.map((row, rowIndex) =>
    `<row r="${rowIndex + 1}">${row.map((cell, cellIndex) => xmlCell(cell, cellIndex + 1, rowIndex + 1)).join('')}</row>`,
  ).join('')
  const files: Record<string, Uint8Array> = {
    '[Content_Types].xml': strToU8(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      + '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      + '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      + '<Default Extension="xml" ContentType="application/xml"/>'
      + '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
      + '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
      + '</Types>',
    ),
    '_rels/.rels': strToU8(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      + '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      + '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
      + '</Relationships>',
    ),
    'xl/workbook.xml': strToU8(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      + '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
      + 'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
      + '<sheets><sheet name="Workforce report" sheetId="1" r:id="rId1"/></sheets></workbook>',
    ),
    'xl/_rels/workbook.xml.rels': strToU8(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      + '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      + '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
      + '</Relationships>',
    ),
    'xl/worksheets/sheet1.xml': strToU8(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      + '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
      + `<sheetData>${sheetRows}</sheetData></worksheet>`,
    ),
  }
  return zipSync(files, { level: 6 })
}

function downloadExcel(rows: Array<Array<string | number>>, filename: string) {
  const workbook = excelWorkbook(rows)
  const url = URL.createObjectURL(new Blob([workbook], {
    type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  }))
  const anchor = document.createElement('a')
  anchor.href = url
  anchor.download = filename
  anchor.click()
  URL.revokeObjectURL(url)
}

type ReportDepartmentOption = { id: string; name: string }
type ReportEmployeeOption = { id: string; first_name: string; last_name: string }
type ReportProjectOption = { id: string; name: string }
type ProjectReportRow = {
  project_id: string
  project_name: string
  tasks_created: number
  completed_during_period: number
  currently_open: number
  currently_overdue: number
  task_changes: number
}

const projectReportSchema = z.object({
  project_id: z.string().uuid(),
  project_name: z.string(),
  tasks_created: z.number(),
  completed_during_period: z.number(),
  currently_open: z.number(),
  currently_overdue: z.number(),
  task_changes: z.number(),
})

export function ReportsPage() {
  const context = useWorkforceContext()
  const [reportScope, setReportScope] = useState<'organization' | 'department' | 'employee' | 'project'>('organization')
  const [scopeId, setScopeId] = useState('')
  const [departments, setDepartments] = useState<ReportDepartmentOption[]>([])
  const [employees, setEmployees] = useState<ReportEmployeeOption[]>([])
  const [projects, setProjects] = useState<ReportProjectOption[]>([])
  const [fromDate, setFromDate] = useState(() => {
    const date = new Date(`${utcTodayInputDate()}T00:00:00Z`)
    date.setUTCDate(date.getUTCDate() - 29)
    return date.toISOString().slice(0, 10)
  })
  const [toDate, setToDate] = useState(utcTodayInputDate())
  const [rows, setRows] = useState<ReportRow[]>([])
  const [projectReport, setProjectReport] = useState<ProjectReportRow | null>(null)
  const [loadedKey, setLoadedKey] = useState('')
  const [error, setError] = useState<string | null>(null)
  const requestKey = `${context.organizationId ?? ''}:${context.userId ?? ''}:${reportScope}:${scopeId}:${fromDate}:${toDate}`

  useEffect(() => {
    if (!context.organizationId || !context.userId) return
    let active = true
    async function loadOptions() {
      try {
        const [departmentResult, employeeResult, projectResult] = await Promise.all([
          supabase.from('departments').select('id, name')
            .eq('organization_id', context.organizationId!).order('name'),
          supabase.from('employees').select('id, first_name, last_name')
            .eq('organization_id', context.organizationId!).order('last_name'),
          supabase.from('projects').select('id, name')
            .eq('organization_id', context.organizationId!).order('name'),
        ])
        if (departmentResult.error) throw departmentResult.error
        if (employeeResult.error) throw employeeResult.error
        if (projectResult.error) throw projectResult.error
        const departmentRows = z.array(z.object({ id: z.string().uuid(), name: z.string() }))
          .safeParse(departmentResult.data ?? [])
        const employeeRows = z.array(z.object({
          id: z.string().uuid(), first_name: z.string(), last_name: z.string(),
        })).safeParse(employeeResult.data ?? [])
        const projectRows = z.array(z.object({ id: z.string().uuid(), name: z.string() }))
          .safeParse(projectResult.data ?? [])
        if (!departmentRows.success || !employeeRows.success || !projectRows.success) {
          throw new Error('Report filters failed validation.')
        }
        if (active) {
          setDepartments(departmentRows.data)
          setEmployees(employeeRows.data)
          setProjects(projectRows.data)
        }
      } catch (loadError: unknown) {
        if (active) setError(errorText(loadError))
      }
    }
    void loadOptions()
    return () => { active = false }
  }, [context.organizationId, context.userId])

  useEffect(() => {
    if (!context.organizationId || !context.userId) return
    if (reportScope !== 'organization' && !scopeId) return
    let active = true
    async function load() {
      try {
        if (reportScope === 'project') {
          const { data, error: rpcError } = await supabase.rpc('get_workforce_project_report', {
            p_organization_id: context.organizationId!,
            p_project_id: scopeId,
            p_from: fromDate,
            p_to: toDate,
          })
          if (rpcError) throw rpcError
          const parsed = z.array(projectReportSchema).safeParse(data ?? [])
          if (!parsed.success) throw new Error('Project report data failed validation.')
          if (active) {
            setProjectReport(parsed.data[0] ?? null)
            setRows([])
            setLoadedKey(requestKey)
            setError(null)
          }
          return
        }
        const result = reportScope === 'organization'
          ? await supabase.rpc('get_workforce_report', {
            p_organization_id: context.organizationId!,
            p_from: fromDate,
            p_to: toDate,
          })
          : await supabase.rpc('get_workforce_scoped_report', {
            p_organization_id: context.organizationId!,
            p_scope: reportScope,
            p_scope_id: scopeId,
            p_from: fromDate,
            p_to: toDate,
          })
        if (result.error) throw result.error
        const parsed = z.array(reportSchema).safeParse(result.data ?? [])
        if (!parsed.success) throw new Error('Report data failed validation.')
        if (active) {
          setRows(parsed.data)
          setProjectReport(null)
          setLoadedKey(requestKey)
          setError(null)
        }
      } catch (loadError: unknown) {
        if (active) setError(errorText(loadError))
      }
    }
    void load()
    return () => { active = false }
  }, [context.organizationId, context.userId, fromDate, reportScope, requestKey, scopeId, toDate])

  const visibleRows = useMemo(
    () => loadedKey === requestKey ? rows : [],
    [loadedKey, requestKey, rows],
  )
  const visibleProjectReport = loadedKey === requestKey ? projectReport : null
  const totals = useMemo(
    () => visibleRows.reduce(
      (summary, row) => ({
        checkIns: summary.checkIns + row.check_ins,
        late: summary.late + row.late_arrivals,
        leave: summary.leave + row.approved_leave_days,
        tasks: summary.tasks + row.completed_tasks,
        events: summary.events + row.recorded_work_events,
      }),
      { checkIns: 0, late: 0, leave: 0, tasks: 0, events: 0 },
    ),
    [visibleRows],
  )

  const exportRows = useMemo((): Array<Array<string | number>> => {
    if (visibleProjectReport) {
      return [
        ['Project', 'Tasks created in range', 'Completed in range', 'Currently open', 'Currently overdue', 'Task changes in range'],
        [
          visibleProjectReport.project_name,
          visibleProjectReport.tasks_created,
          visibleProjectReport.completed_during_period,
          visibleProjectReport.currently_open,
          visibleProjectReport.currently_overdue,
          visibleProjectReport.task_changes,
        ],
      ]
    }
    return [
      ['Date', 'Check-ins', 'Late arrivals', 'Approved leave weekdays', 'Tasks completed', 'Acknowledged work events'],
      ...[...visibleRows].reverse().map((row) => [
        row.report_date,
        row.check_ins,
        row.late_arrivals,
        row.approved_leave_days,
        row.completed_tasks,
        row.recorded_work_events,
      ]),
    ]
  }, [visibleProjectReport, visibleRows])

  function exportCsv() {
    const content = exportRows.map((row) => row.map(csvCell).join(',')).join('\r\n')
    const url = URL.createObjectURL(new Blob([content], { type: 'text/csv;charset=utf-8' }))
    const anchor = document.createElement('a')
    anchor.href = url
    anchor.download = `clyvora-${reportScope}-report-${fromDate}-${toDate}.csv`
    anchor.click()
    URL.revokeObjectURL(url)
  }

  function exportXlsx() {
    downloadExcel(exportRows, `clyvora-${reportScope}-report-${fromDate}-${toDate}.xlsx`)
  }

  if (context.isLoading) return <div className="dashboard-content">Loading reports…</div>

  return (
    <main className="dashboard-content workforce-page">
      <PageHeader
        eyebrow="REPORTING"
        title="Reports & analytics"
        description={`Workforce metrics from actual ${context.organizationName} records, restricted to your authorized organization, department, or employee scope. No productivity score is inferred.`}
      />
      <PageFeedback error={error} />
      <section className="management-panel workforce-report-toolbar">
        <label className="form-field">
          <span>Report scope</span>
          <select
            value={reportScope}
            onChange={(event) => {
              setReportScope(event.target.value as typeof reportScope)
              setScopeId('')
            }}
          >
            <option value="organization">Organization</option>
            <option value="department">Department</option>
            <option value="employee">Employee</option>
            <option value="project">Project</option>
          </select>
        </label>
        {reportScope !== 'organization' && (
          <label className="form-field">
            <span>{reportScope === 'department' ? 'Department' : reportScope === 'employee' ? 'Employee' : 'Project'}</span>
            <select value={scopeId} onChange={(event) => setScopeId(event.target.value)} required>
              <option value="">Select {reportScope}</option>
              {reportScope === 'department' && departments.map((department) => (
                <option value={department.id} key={department.id}>{department.name}</option>
              ))}
              {reportScope === 'employee' && employees.map((employee) => (
                <option value={employee.id} key={employee.id}>{employee.first_name} {employee.last_name}</option>
              ))}
              {reportScope === 'project' && projects.map((project) => (
                <option value={project.id} key={project.id}>{project.name}</option>
              ))}
            </select>
          </label>
        )}
        <label className="form-field"><span>From</span><input type="date" value={fromDate} max={toDate} onChange={(event) => setFromDate(event.target.value)} /></label>
        <label className="form-field"><span>Through</span><input type="date" value={toDate} min={fromDate} max={utcTodayInputDate()} onChange={(event) => setToDate(event.target.value)} /></label>
        <span>{loadedKey === requestKey ? (reportScope === 'project' ? 'Project summary' : `${visibleRows.length} days`) : scopeId || reportScope === 'organization' ? 'Loading…' : 'Choose a report scope'}</span>
        <button className="button-secondary" type="button" onClick={exportCsv} disabled={!visibleRows.length && !visibleProjectReport}><Download size={15} /> Export CSV</button>
        <button className="button-secondary" type="button" onClick={exportXlsx} disabled={!visibleRows.length && !visibleProjectReport}><Download size={15} /> Export Excel</button>
        <button className="button-secondary" type="button" onClick={() => window.print()}><Printer size={15} /> Print</button>
      </section>

      {reportScope === 'project' ? (
        <section className="workforce-balance-grid">
          {visibleProjectReport ? (
            <>
              <article className="stat-card"><span className="stat-topline">Tasks created in range</span><strong className="stat-value">{visibleProjectReport.tasks_created}</strong></article>
              <article className="stat-card"><span className="stat-topline">Completed in range</span><strong className="stat-value">{visibleProjectReport.completed_during_period}</strong></article>
              <article className="stat-card"><span className="stat-topline">Currently open</span><strong className="stat-value">{visibleProjectReport.currently_open}</strong></article>
              <article className="stat-card"><span className="stat-topline">Currently overdue</span><strong className="stat-value">{visibleProjectReport.currently_overdue}</strong></article>
              <article className="stat-card"><span className="stat-topline">Task changes in range</span><strong className="stat-value">{visibleProjectReport.task_changes}</strong></article>
            </>
          ) : <div className="workforce-notice">{scopeId ? 'No project report is available for this scope.' : 'Select an authorized project to view its report.'}</div>}
          <p className="workforce-muted">Project metrics are actual task records and audit transitions. “Currently open” and “currently overdue” describe present status; they are not historical estimates.</p>
        </section>
      ) : (
        <>
          <section className="workforce-balance-grid">
            <article className="stat-card"><span className="stat-topline">Check-ins</span><strong className="stat-value">{totals.checkIns}</strong><span className="stat-note">Attendance records in scope</span></article>
            <article className="stat-card"><span className="stat-topline">Late arrivals</span><strong className="stat-value">{totals.late}</strong><span className="stat-note">Based on saved work schedules</span></article>
            <article className="stat-card"><span className="stat-topline">Leave weekdays</span><strong className="stat-value">{totals.leave}</strong><span className="stat-note">Approved non-holiday weekdays</span></article>
            <article className="stat-card"><span className="stat-topline">Tasks completed</span><strong className="stat-value">{totals.tasks}</strong><span className="stat-note">Task records marked done</span></article>
          </section>
          <section className="management-panel workforce-chart-card">
            <div className="workforce-section-heading">
              <h2>Daily workforce activity</h2>
              <span>Actual counts; activity events are not productivity scores.</span>
            </div>
            <div className="workforce-chart">
              <ResponsiveContainer width="100%" height="100%">
                <BarChart data={visibleRows} margin={{ top: 16, right: 12, left: 0, bottom: 8 }}>
                  <CartesianGrid stroke="rgba(209,174,131,0.12)" vertical={false} />
                  <XAxis dataKey="report_date" tickFormatter={(value: string) => value.slice(5)} stroke="#9e8d78" />
                  <YAxis allowDecimals={false} stroke="#9e8d78" />
                  <Tooltip />
                  <Legend />
                  <Bar dataKey="check_ins" name="Check-ins" fill="#c09a6b" radius={[4, 4, 0, 0]} />
                  <Bar dataKey="approved_leave_days" name="Leave weekdays" fill="#8a7258" radius={[4, 4, 0, 0]} />
                  <Bar dataKey="completed_tasks" name="Tasks completed" fill="#e0c49f" radius={[4, 4, 0, 0]} />
                </BarChart>
              </ResponsiveContainer>
            </div>
          </section>
          <section className="management-panel workforce-section">
            <div className="workforce-section-heading"><h2>Daily detail</h2><span>Scope enforced by the report RPC</span></div>
            <div className="workforce-table-wrap">
              <table className="workforce-table">
                <thead><tr><th>Date</th><th>Check-ins</th><th>Late</th><th>Leave weekdays</th><th>Tasks completed</th><th>Recorded events</th></tr></thead>
                <tbody>
                  {[...visibleRows].reverse().map((row) => (
                    <tr key={row.report_date}><td>{localDate(row.report_date)}</td><td>{row.check_ins}</td><td>{row.late_arrivals}</td><td>{row.approved_leave_days}</td><td>{row.completed_tasks}</td><td>{row.recorded_work_events}</td></tr>
                  ))}
                  {loadedKey === requestKey && visibleRows.length === 0 && (
                    <tr><td colSpan={6}>{scopeId || reportScope === 'organization' ? 'No report rows are available in this scope and date range.' : `Select a ${reportScope} to view its report.`}</td></tr>
                  )}
                </tbody>
              </table>
            </div>
          </section>
          <p className="workforce-muted">Metric definitions: check-ins count attendance records; late arrivals use each record’s saved local schedule; leave counts approved non-holiday weekdays; completed tasks count task records marked done on that date; recorded events count acknowledged task-audit events retained by the organization setting.</p>
        </>
      )}
    </main>
  )
}

export function WorkforceDashboardSummary() {
  const context = useWorkforceContext()
  const [summary, setSummary] = useState<ReportRow | null>(null)
  const [loadedKey, setLoadedKey] = useState('')
  const [summaryError, setSummaryError] = useState(false)
  const requestKey = `${context.organizationId ?? ''}:${context.userId ?? ''}`

  useEffect(() => {
    if (!context.organizationId || !context.userId) return
    let active = true
    async function load() {
      const end = utcTodayInputDate()
      const start = new Date(`${end}T00:00:00Z`)
      start.setUTCDate(start.getUTCDate() - 6)
      const { data, error: rpcError } = await supabase.rpc('get_workforce_report', {
        p_organization_id: context.organizationId!,
        p_from: start.toISOString().slice(0, 10),
        p_to: end,
      })
      if (rpcError) {
        if (active) {
          setSummaryError(true)
          setLoadedKey(requestKey)
        }
        return
      }
      const parsed = z.array(reportSchema).safeParse(data ?? [])
      if (active && parsed.success) {
        const latest = parsed.data.at(-1) ?? null
        setSummary(latest)
        setSummaryError(false)
        setLoadedKey(requestKey)
      } else if (active) {
        setSummaryError(true)
        setLoadedKey(requestKey)
      }
    }
    void load()
    return () => { active = false }
  }, [context.organizationId, context.userId, requestKey])

  if (loadedKey !== requestKey) return null
  if (summaryError) {
    return (
      <div className="workforce-notice" role="status">
        Workforce pulse is unavailable for this role. Authorized reports remain available in Reports &amp; Analytics.
      </div>
    )
  }
  if (!summary) return null
  return (
    <section className="workforce-dashboard-summary">
      <div>
        <span className="panel-eyebrow">WORKFORCE PULSE</span>
        <strong>{summary.check_ins} check-ins today</strong>
        <small>{summary.late_arrivals} late · {summary.approved_leave_days} leave weekdays · {summary.completed_tasks} completed tasks</small>
      </div>
      <Link className="panel-link" to="/app/reports">View reports</Link>
    </section>
  )
}
