import { useEffect, useRef, useState } from 'react'
import {
  Activity,
  ArrowRight,
  BriefcaseBusiness,
  CalendarDays,
  CheckCircle2,
  CircleAlert,
  Clock3,
  UsersRound,
} from 'lucide-react'
import {
  Area,
  AreaChart,
  CartesianGrid,
  Cell,
  Pie,
  PieChart,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from 'recharts'
import { Link, Navigate, useLocation } from 'react-router-dom'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import { loadProjectProgress } from '../lib/projectManagement'
import { supabase } from '../lib/supabase'
import { createTaskDetailPath } from '../lib/taskNavigation'
import { WorkforceDashboardSummary } from './WorkforcePages'
import {
  taskRowSchema,
  taskStatusLabels,
  taskStatusValues,
  type TaskRow,
  type TaskStatus,
} from '../lib/taskManagement'

const projectRowSchema = z.object({
  id: z.string().uuid(),
  name: z.string(),
  status: z.enum(['planned', 'active', 'on_hold', 'completed', 'cancelled', 'archived']),
  ends_on: z.string().nullable(),
  updated_at: z.string(),
})
const employeeRowSchema = z.object({
  id: z.string().uuid(),
  first_name: z.string(),
  last_name: z.string(),
  employment_status: z.enum(['active', 'on_leave', 'terminated']),
  department_id: z.string().uuid().nullable(),
  updated_at: z.string(),
})
const departmentRowSchema = z.object({
  id: z.string().uuid(),
  name: z.string(),
})

type ProjectRow = z.infer<typeof projectRowSchema>
type EmployeeRow = z.infer<typeof employeeRowSchema>
type DepartmentRow = z.infer<typeof departmentRowSchema>

type MetricState = {
  organizationId: string
  roleKey: 'owner' | 'admin' | 'manager' | 'team_leader' | 'member'
  roleName: string
  employees: number
  departments: DepartmentRow[]
  employeeByDepartment: Record<string, number>
  activeProjects: number
  projects: ProjectRow[]
  projectProgress: { id: string; name: string; progress: number; total: number }[]
  taskCounts: Record<TaskStatus, number>
  overdueTasks: number
  weeklyCompleted: { day: string; completed: number }[]
  recentTasks: TaskRow[]
  upcomingTasks: TaskRow[]
  recentEmployees: EmployeeRow[]
}

type DashboardState =
  | { status: 'loading' }
  | { status: 'error'; organizationId: string; message: string }
  | { status: 'ready'; data: MetricState }

const chartColors = ['#D1AE83', '#B58A5A', '#E8D8C3', '#A98A67', '#76543A']

function getErrorMessage(error: unknown) {
  return error instanceof Error
    ? error.message
    : 'Dashboard data could not be loaded.'
}

function validateRows<T>(
  schema: z.ZodType<T>,
  rows: unknown,
  label: string,
): T {
  const parsed = schema.safeParse(rows)
  if (!parsed.success) {
    throw new Error(`${label} did not match the expected data format.`)
  }
  return parsed.data
}

async function countTasks(
  organizationId: string,
  userId: string,
  personalOnly: boolean,
  filters: {
    status?: TaskStatus
    projectId?: string
    excludeClosed?: boolean
    dueBefore?: string
    updatedAfter?: string
    updatedBefore?: string
  } = {},
) {
  let query = supabase
    .from('tasks')
    .select('id', { count: 'exact', head: true })
    .eq('organization_id', organizationId)

  if (personalOnly) query = query.eq('assignee_user_id', userId)
  if (filters.status) query = query.eq('status', filters.status)
  if (filters.projectId) query = query.eq('project_id', filters.projectId)
  if (filters.excludeClosed) {
    query = query.neq('status', 'done').neq('status', 'cancelled')
  }
  if (filters.dueBefore) {
    query = query.lt('due_at', filters.dueBefore).not('due_at', 'is', null)
  }
  if (filters.updatedAfter) query = query.gte('updated_at', filters.updatedAfter)
  if (filters.updatedBefore) query = query.lt('updated_at', filters.updatedBefore)

  const { count, error } = await query
  if (error) throw error
  return count ?? 0
}

async function loadDashboard(
  organizationId: string,
  userId: string,
): Promise<MetricState> {
  const { data: membership, error: membershipError } = await supabase
    .from('organization_memberships')
    .select('role_id')
    .eq('organization_id', organizationId)
    .eq('user_id', userId)
    .maybeSingle()

  if (membershipError) throw membershipError
  if (!membership) {
    throw new Error('Your membership for this organization could not be verified.')
  }

  const { data: role, error: roleError } = await supabase
    .from('organization_roles')
    .select('role_key, name')
    .eq('organization_id', organizationId)
    .eq('id', membership.role_id)
    .maybeSingle()

  if (roleError) throw roleError
  if (
    !role ||
    !['owner', 'admin', 'manager', 'team_leader', 'member'].includes(role.role_key)
  ) {
    throw new Error('Your organization role could not be verified.')
  }

  const personalOnly = role.role_key === 'member'
  const today = new Date()
  const todayStart = new Date(today)
  todayStart.setHours(0, 0, 0, 0)
  const weekStart = new Date(todayStart)
  weekStart.setDate(weekStart.getDate() - 6)
  const weekDays = Array.from({ length: 7 }, (_, index) => {
    const start = new Date(weekStart)
    start.setDate(start.getDate() + index)
    const end = new Date(start)
    end.setDate(end.getDate() + 1)
    return {
      start: start.toISOString(),
      end: end.toISOString(),
      day: start.toLocaleDateString(undefined, { weekday: 'short' }),
    }
  })

  const [
    employeeCountResult,
    activeProjectCountResult,
    taskStatusResults,
    overdueTasks,
    weeklyResults,
    projectRowsResult,
    recentTaskRowsResult,
    upcomingTaskRowsResult,
    departmentRowsResult,
    recentEmployeeRowsResult,
  ] = await Promise.all([
    supabase
      .from('employees')
      .select('id', { count: 'exact', head: true })
      .eq('organization_id', organizationId),
    supabase
      .from('projects')
      .select('id', { count: 'exact', head: true })
      .eq('organization_id', organizationId)
      .eq('status', 'active'),
    Promise.all(
      taskStatusValues.map((status) =>
        countTasks(organizationId, userId, personalOnly, { status }),
      ),
    ),
    countTasks(organizationId, userId, personalOnly, {
      excludeClosed: true,
      dueBefore: new Date().toISOString(),
    }),
    Promise.all(
      weekDays.map(({ start, end }) =>
        countTasks(organizationId, userId, personalOnly, {
          status: 'done',
          updatedAfter: start,
          updatedBefore: end,
        }),
      ),
    ),
    supabase
      .from('projects')
      .select('id, name, status, ends_on, updated_at')
      .eq('organization_id', organizationId)
      .order('ends_on', { ascending: true, nullsFirst: false })
      .limit(50),
    (() => {
      let query = supabase
        .from('tasks')
        .select('id, title, status, project_id, updated_at, due_at')
        .eq('organization_id', organizationId)
        .order('updated_at', { ascending: false })
        .limit(6)
      if (personalOnly) query = query.eq('assignee_user_id', userId)
      return query
    })(),
    (() => {
      let query = supabase
        .from('tasks')
        .select('id, title, status, project_id, updated_at, due_at')
        .eq('organization_id', organizationId)
        .gte('due_at', new Date().toISOString())
        .not('status', 'in', '(done,cancelled)')
        .order('due_at', { ascending: true })
        .limit(6)
      if (personalOnly) query = query.eq('assignee_user_id', userId)
      return query
    })(),
    supabase
      .from('departments')
      .select('id, name')
      .eq('organization_id', organizationId)
      .order('name', { ascending: true })
      .limit(12),
    supabase
      .from('employees')
      .select('id, first_name, last_name, employment_status, department_id, updated_at')
      .eq('organization_id', organizationId)
      .order('updated_at', { ascending: false })
      .limit(5),
  ])

  if (employeeCountResult.error) throw employeeCountResult.error
  if (activeProjectCountResult.error) throw activeProjectCountResult.error
  if (projectRowsResult.error) throw projectRowsResult.error
  if (recentTaskRowsResult.error) throw recentTaskRowsResult.error
  if (upcomingTaskRowsResult.error) throw upcomingTaskRowsResult.error
  if (departmentRowsResult.error) throw departmentRowsResult.error
  if (recentEmployeeRowsResult.error) throw recentEmployeeRowsResult.error

  const projects = validateRows(
    z.array(projectRowSchema),
    projectRowsResult.data ?? [],
    'Project data',
  )
  const recentTasks = validateRows(
    z.array(taskRowSchema),
    recentTaskRowsResult.data ?? [],
    'Task data',
  )
  const upcomingTasks = validateRows(
    z.array(taskRowSchema),
    upcomingTaskRowsResult.data ?? [],
    'Upcoming task data',
  )
  const departments = validateRows(
    z.array(departmentRowSchema),
    departmentRowsResult.data ?? [],
    'Department data',
  )
  const recentEmployees = validateRows(
    z.array(employeeRowSchema),
    recentEmployeeRowsResult.data ?? [],
    'Employee data',
  )
  const taskCounts = Object.fromEntries(
    taskStatusValues.map((status, index) => [status, taskStatusResults[index]]),
  ) as Record<TaskStatus, number>

  const activeProjects = projects.filter((project) => project.status === 'active')
  const progressByProject = await loadProjectProgress(organizationId)
  const projectProgress = activeProjects.slice(0, 4).map((project) => {
    const progress = progressByProject.get(project.id)
    return {
      id: project.id,
      name: project.name,
      total: progress?.total_tasks ?? 0,
      progress: progress?.progress ?? 0,
    }
  })

  const departmentPairs = await Promise.all(
    departments.slice(0, 5).map(async (department) => {
      const { count, error } = await supabase
        .from('employees')
        .select('id', { count: 'exact', head: true })
        .eq('organization_id', organizationId)
        .eq('department_id', department.id)
      if (error) throw error
      return [department.id, count ?? 0] as const
    }),
  )

  return {
    organizationId,
    roleKey: role.role_key,
    roleName: role.name,
    employees: employeeCountResult.count ?? 0,
    departments,
    employeeByDepartment: Object.fromEntries(departmentPairs),
    activeProjects: activeProjectCountResult.count ?? 0,
    projects,
    projectProgress,
    taskCounts,
    overdueTasks,
    weeklyCompleted: weekDays.map((day, index) => ({
      day: day.day,
      completed: weeklyResults[index],
    })),
    recentTasks,
    upcomingTasks,
    recentEmployees,
  }
}

function formatStatus(status: string) {
  return status.replaceAll('_', ' ').replace(/\b\w/g, (letter) => letter.toUpperCase())
}

function formatDeadlineDate(
  value: string,
  options: Intl.DateTimeFormatOptions,
) {
  const dateOnly = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value)
  const date = dateOnly
    ? new Date(Number(dateOnly[1]), Number(dateOnly[2]) - 1, Number(dateOnly[3]))
    : new Date(value)
  return Number.isNaN(date.getTime())
    ? ''
    : date.toLocaleDateString(undefined, options)
}

function formatDate(value: string | null) {
  if (!value) return 'No date set'
  return new Date(value).toLocaleDateString(undefined, {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
  })
}

function StatCard({
  label,
  value,
  note,
  icon: Icon,
  tone,
}: {
  label: string
  value: string | number
  note: string
  icon: typeof UsersRound
  tone: 'gold' | 'bronze' | 'ivory'
}) {
  const isZeroValue = value === 0 || value === '0'

  return (
    <article className={`stat-card stat-${tone}${isZeroValue ? ' is-zero' : ''}`}>
      <div className="stat-topline">
        <span>{label}</span>
        <span className="stat-icon">
          <Icon size={17} strokeWidth={1.8} />
        </span>
      </div>
      <div className="stat-value-line">
        <strong className="stat-value">{value}</strong>
        {isZeroValue && <span className="stat-zero-state">No records yet</span>}
      </div>
      <span className="stat-note">{note}</span>
    </article>
  )
}

function EmptyChart({ children }: { children: string }) {
  return (
    <div className="chart-empty">
      <Activity size={20} aria-hidden="true" />
      <span>{children}</span>
    </div>
  )
}

function DashboardLoading() {
  return (
    <main className="dashboard-content dashboard-state" aria-live="polite">
      <img className="loading-emblem" src="/clyvora-emblem.svg" alt="" />
      <span className="loading-spinner" aria-hidden="true" />
      <p>Loading your organization dashboard…</p>
    </main>
  )
}

export default function DashboardPage() {
  const { session } = useAuth()
  const { organizations, selectedOrganization, isLoading: orgLoading } =
    useOrganizationAccess()
  const [state, setState] = useState<DashboardState>({ status: 'loading' })
  const [refresh, setRefresh] = useState(0)
  const requestId = useRef(0)

  useEffect(() => {
    if (!selectedOrganization || !session?.user.id) return

    let active = true
    const currentRequest = ++requestId.current

    void loadDashboard(selectedOrganization.id, session.user.id)
      .then((data) => {
        if (active && currentRequest === requestId.current) {
          setState({ status: 'ready', data })
        }
      })
      .catch((error: unknown) => {
        if (active && currentRequest === requestId.current) {
          setState({
            status: 'error',
            organizationId: selectedOrganization.id,
            message: getErrorMessage(error),
          })
        }
      })

    return () => {
      active = false
    }
  }, [selectedOrganization, session?.user.id, refresh])

  if (orgLoading) return <DashboardLoading />
  if (!organizations.length) return <Navigate to="/onboarding" replace />
  if (!selectedOrganization) return <Navigate to="/organizations" replace />
  if (
    state.status === 'error' &&
    state.organizationId === selectedOrganization.id
  ) {
    return (
      <main className="dashboard-content dashboard-state">
        <CircleAlert className="state-icon" size={30} aria-hidden="true" />
        <h1>Dashboard unavailable</h1>
        <p>{state.message}</p>
        <button
          className="button-secondary"
          type="button"
          onClick={() => {
            setState({ status: 'loading' })
            setRefresh((value) => value + 1)
          }}
        >
          Try again
        </button>
      </main>
    )
  }

  if (
    state.status === 'loading' ||
    state.status === 'error' ||
    state.data.organizationId !== selectedOrganization.id
  ) {
    return <DashboardLoading />
  }

  const data = state.data
  const isOrganizationWide =
    data.roleKey === 'owner' || data.roleKey === 'admin'
  const openTasks =
    data.taskCounts.todo +
    data.taskCounts.in_progress +
    data.taskCounts.blocked
  const taskChartData = taskStatusValues.map((status) => ({
    name: taskStatusLabels[status],
    value: data.taskCounts[status],
  }))
  const projectNames = new Map(
    data.projects.map((project) => [project.id, project.name]),
  )
  const activityUpdates = data.recentTasks.map((task) => ({
    ...task,
    projectName: projectNames.get(task.project_id) ?? 'Project',
  }))
  const upcomingDeadlines = [
    ...data.projects
      .filter(
        (project) =>
          project.ends_on &&
          project.ends_on >= new Date().toISOString().slice(0, 10) &&
          !['completed', 'cancelled', 'archived'].includes(project.status),
      )
      .map((project) => ({
        id: `project-${project.id}`,
        title: project.name,
        type: 'Project deadline',
        date: project.ends_on,
        to: `/app/projects/${project.id}`,
      })),
    ...data.upcomingTasks.map((task) => ({
      id: `task-${task.id}`,
      title: task.title,
      type: 'Task due',
      date: task.due_at,
      to: createTaskDetailPath(task.project_id, task.id) ?? '/app/tasks',
    })),
  ]
    .sort((left, right) => (left.date ?? '').localeCompare(right.date ?? ''))
    .slice(0, 5)

  const metrics = [
    {
      label: isOrganizationWide
        ? 'Total employees'
        : data.roleKey === 'manager'
          ? 'Department employees'
          : 'Accessible employees',
      value:
        data.roleKey === 'team_leader'
          ? '—'
          : data.employees.toLocaleString(),
      note: isOrganizationWide
        ? 'Across this organization'
        : data.roleKey === 'manager'
          ? 'Within assigned departments'
          : data.roleKey === 'team_leader'
            ? 'Employee records are outside your role scope'
            : 'Available within your organization access',
      icon: UsersRound,
      tone: 'gold' as const,
    },
    {
      label: isOrganizationWide ? 'Active projects' : 'Accessible projects',
      value: data.activeProjects.toLocaleString(),
      note: isOrganizationWide
        ? 'Currently in progress'
        : data.roleKey === 'manager'
          ? 'Assigned departments and projects'
          : 'Available through your project access',
      icon: BriefcaseBusiness,
      tone: 'bronze' as const,
    },
    {
      label: 'Completed tasks',
      value: data.taskCounts.done.toLocaleString(),
      note: 'In your authorized task scope',
      icon: CheckCircle2,
      tone: 'ivory' as const,
    },
    {
      label:
        data.roleKey === 'team_leader'
          ? 'Team open tasks'
          : isOrganizationWide || data.roleKey === 'manager'
            ? 'Pending tasks'
            : 'My open tasks',
      value: openTasks.toLocaleString(),
      note: 'To do, in progress, or blocked',
      icon: Activity,
      tone: 'gold' as const,
    },
    {
      label: 'Overdue tasks',
      value: data.overdueTasks.toLocaleString(),
      note: 'Open tasks past their due date',
      icon: Clock3,
      tone: 'bronze' as const,
    },
    {
      label: 'Attendance today',
      value: 'View details',
      note: 'Attendance and leave metrics',
      icon: CalendarDays,
      tone: 'ivory' as const,
    },
  ]

  return (
    <main className="dashboard-content">
      <section className="dashboard-heading">
        <div>
          <span className="dashboard-kicker">
            {isOrganizationWide
              ? 'ORGANIZATION OVERVIEW'
              : data.roleKey === 'manager'
                ? 'DEPARTMENT OVERVIEW'
                : data.roleKey === 'team_leader'
                  ? 'TEAM OVERVIEW'
                  : 'PERSONAL OVERVIEW'}
          </span>
          <h1>{selectedOrganization.name}</h1>
          <p>
            {isOrganizationWide
              ? 'A live view of the people, projects, and work in your organization.'
              : data.roleKey === 'manager'
                ? 'A live view of your assigned departments, projects, and team activity.'
                : data.roleKey === 'team_leader'
                  ? 'Your assigned project team, tasks, and delivery activity.'
                  : 'Your tasks and assigned project activity, limited to your organization access.'}
          </p>
        </div>
        <div className="dashboard-role">
          <span className="role-dot" />
          {data.roleName}
        </div>
      </section>

      <section className="stat-grid" aria-label="Organization key metrics">
        {metrics.map((metric) => (
          <StatCard key={metric.label} {...metric} />
        ))}
      </section>
      <WorkforceDashboardSummary />

      <section className="dashboard-chart-grid" aria-label="Work analytics">
        <article className="dashboard-panel project-progress-panel">
          <div className="panel-heading">
            <div>
              <span className="panel-eyebrow">DELIVERY</span>
              <h2>Project progress</h2>
            </div>
            <Link to="/app/projects" className="panel-link">
              All projects <ArrowRight size={14} />
            </Link>
          </div>
          {data.projectProgress.length ? (
            <div className="project-progress-list">
              {data.projectProgress.map((project) => (
                <div className="project-progress-item" key={project.id}>
                  <div className="progress-copy">
                    <strong>{project.name}</strong>
                    <span>
                      {project.total === 0
                        ? 'No tasks yet'
                        : `${project.progress}% · ${project.total} tasks`}
                    </span>
                  </div>
                  <div
                    className="progress-track"
                    role="progressbar"
                    aria-label={`${project.name} progress`}
                    aria-valuemin={0}
                    aria-valuemax={100}
                    aria-valuenow={project.progress}
                  >
                    <span style={{ width: `${project.progress}%` }} />
                  </div>
                </div>
              ))}
            </div>
          ) : (
            <EmptyChart>
              No active projects yet. Projects available to your organization will appear here.
            </EmptyChart>
          )}
        </article>

        <article className="dashboard-panel task-distribution-panel">
          <div className="panel-heading">
            <div>
              <span className="panel-eyebrow">WORKLOAD</span>
              <h2>Task status</h2>
            </div>
            <Link to="/app/tasks" className="panel-link">
              My tasks <ArrowRight size={14} />
            </Link>
          </div>
          {taskChartData.some((item) => item.value > 0) ? (
            <div className="task-chart-layout">
              <div className="task-donut">
                <ResponsiveContainer width="100%" height="100%">
                  <PieChart>
                    <Pie
                      data={taskChartData}
                      dataKey="value"
                      nameKey="name"
                      innerRadius="68%"
                      outerRadius="92%"
                      paddingAngle={3}
                      stroke="none"
                    >
                      {taskChartData.map((item, index) => (
                        <Cell
                          key={item.name}
                          fill={chartColors[index % chartColors.length]}
                        />
                      ))}
                    </Pie>
                    <Tooltip
                      contentStyle={{
                        background: '#291B13',
                        border: '1px solid rgba(209, 174, 131, 0.32)',
                        borderRadius: 9,
                        color: '#F3E7D5',
                      }}
                    />
                  </PieChart>
                </ResponsiveContainer>
                <span className="donut-total">
                  <strong>
                    {Object.values(data.taskCounts)
                      .reduce((sum, value) => sum + value, 0)
                      .toLocaleString()}
                  </strong>
                  <small>TASKS</small>
                </span>
              </div>
              <div className="chart-legend">
                {taskChartData.map((item, index) => (
                  <div key={item.name}>
                    <span
                      className="legend-dot"
                      style={{ backgroundColor: chartColors[index] }}
                    />
                    <span>{item.name}</span>
                    <strong>{item.value.toLocaleString()}</strong>
                  </div>
                ))}
              </div>
            </div>
          ) : (
            <EmptyChart>
              No tasks are visible in your current access scope. Available tasks will appear here.
            </EmptyChart>
          )}
        </article>

        <article className="dashboard-panel weekly-panel">
          <div className="panel-heading">
            <div>
              <span className="panel-eyebrow">LAST 7 DAYS</span>
              <h2>Task completion</h2>
            </div>
            <span className="chart-caption">Based on task update timestamps</span>
          </div>
          <div className="weekly-chart">
            {data.weeklyCompleted.every((item) => item.completed === 0) ? (
              <EmptyChart>No task completions recorded in the last seven days.</EmptyChart>
            ) : (
              <ResponsiveContainer width="100%" height="100%">
                <AreaChart
                  data={data.weeklyCompleted}
                  margin={{ top: 12, right: 12, left: -20, bottom: 0 }}
                >
                  <defs>
                    <linearGradient id="completedFill" x1="0" y1="0" x2="0" y2="1">
                      <stop offset="0%" stopColor="#B58A5A" stopOpacity={0.28} />
                      <stop offset="95%" stopColor="#B58A5A" stopOpacity={0} />
                    </linearGradient>
                  </defs>
                  <CartesianGrid
                    stroke="rgba(209, 174, 131, 0.16)"
                    strokeDasharray="3 5"
                    vertical={false}
                  />
                  <XAxis
                    dataKey="day"
                    tick={{ fill: '#B9A995', fontSize: 11 }}
                    axisLine={false}
                    tickLine={false}
                  />
                  <YAxis
                    allowDecimals={false}
                    tick={{ fill: '#B9A995', fontSize: 11 }}
                    axisLine={false}
                    tickLine={false}
                  />
                  <Tooltip
                    contentStyle={{
                      background: '#291B13',
                      border: '1px solid rgba(209, 174, 131, 0.32)',
                      borderRadius: 9,
                      color: '#F3E7D5',
                    }}
                  />
                  <Area
                    type="monotone"
                    dataKey="completed"
                    name="Task updates completed"
                    stroke="#D1AE83"
                    strokeWidth={2}
                    fill="url(#completedFill)"
                  />
                </AreaChart>
              </ResponsiveContainer>
            )}
          </div>
        </article>

        <article className="dashboard-panel attendance-panel">
          <div className="panel-heading">
            <div>
              <span className="panel-eyebrow">PEOPLE</span>
              <h2>Attendance overview</h2>
            </div>
            <Link to="/app/attendance" className="panel-link">
              Open attendance <ArrowRight size={14} />
            </Link>
          </div>
          <div className="unavailable-data">
            <Clock3 size={24} aria-hidden="true" />
            <strong>Check-in and correction tools</strong>
            <p>Open Attendance to record work time and review correction requests.</p>
          </div>
        </article>
      </section>

      <section className="dashboard-lower-grid" aria-label="Recent organization activity">
        <article className="dashboard-panel activity-panel" id="activity">
          <div className="panel-heading">
            <div>
              <span className="panel-eyebrow">LIVE DATA</span>
              <h2>Recent task updates</h2>
            </div>
            <Link to="/app/tasks" className="panel-link">
              View tasks <ArrowRight size={14} />
            </Link>
          </div>
          {activityUpdates.length ? (
            <div className="activity-list">
              {activityUpdates.map((task) => (
                <div className="activity-item" key={task.id}>
                  <span className={`activity-status status-${task.status}`}>
                    {task.status === 'done' ? (
                      <CheckCircle2 size={15} />
                    ) : (
                      <Activity size={15} />
                    )}
                  </span>
                  <span className="activity-copy">
                    <strong>{task.title}</strong>
                    <small>
                      {task.projectName} · {formatStatus(task.status)}
                    </small>
                  </span>
                  <time dateTime={task.updated_at}>
                    {new Date(task.updated_at).toLocaleDateString(undefined, {
                      month: 'short',
                      day: 'numeric',
                    })}
                  </time>
                </div>
              ))}
            </div>
          ) : (
            <EmptyChart>
              No task updates are available in your access scope yet.
            </EmptyChart>
          )}
        </article>

        <article className="dashboard-panel deadlines-panel">
          <div className="panel-heading">
            <div>
              <span className="panel-eyebrow">COMING UP</span>
              <h2>Upcoming deadlines</h2>
            </div>
            <CalendarDays size={17} className="muted-icon" />
          </div>
          {upcomingDeadlines.length ? (
            <div className="deadline-list">
            {upcomingDeadlines.map((deadline) => (
              <Link
                className="deadline-item"
                key={deadline.id}
                to={deadline.to}
                aria-label={`${deadline.type}: ${deadline.title}`}
              >
                  <span className="deadline-date">
                  <small>{deadline.date ? formatDeadlineDate(deadline.date, { month: 'short' }) : ''}</small>
                  <strong>{deadline.date ? formatDeadlineDate(deadline.date, { day: '2-digit' }) || '—' : '—'}</strong>
                  </span>
                  <span className="deadline-copy">
                    <strong>{deadline.title}</strong>
                    <small>{deadline.type}</small>
                  </span>
                  <ArrowRight size={14} aria-hidden="true" />
              </Link>
              ))}
            </div>
          ) : (
            <EmptyChart>No upcoming deadlines are currently recorded.</EmptyChart>
          )}
        </article>

        <article className="dashboard-panel departments-panel">
          <div className="panel-heading">
            <div>
              <span className="panel-eyebrow">PEOPLE</span>
              <h2>Department overview</h2>
            </div>
            <Link to="/app/departments" className="panel-link">
              Departments <ArrowRight size={14} />
            </Link>
          </div>
          {data.departments.length ? (
            <div className="department-list">
              {data.departments.slice(0, 5).map((department) => (
                <div className="department-item" key={department.id}>
                  <span>{department.name}</span>
                  <strong>
                    {(data.employeeByDepartment[department.id] ?? 0).toLocaleString()}
                  </strong>
                </div>
              ))}
            </div>
          ) : (
            <EmptyChart>No departments are recorded yet.</EmptyChart>
          )}
          <span className="panel-footnote">
            Employee totals include records visible under your organization role.
          </span>
        </article>

        <article className="dashboard-panel approvals-panel">
          <div className="panel-heading">
            <div>
              <span className="panel-eyebrow">TIME AWAY</span>
              <h2>Leave management</h2>
            </div>
            <Link to="/app/leave" className="panel-link">Open leave <ArrowRight size={14} /></Link>
          </div>
          <div className="unavailable-data approvals-empty">
            <CalendarDays size={22} aria-hidden="true" />
            <strong>Leave requests and balances</strong>
            <p>Submit requests, review balances, and approve leave where your role permits.</p>
          </div>
        </article>
      </section>

      <p className="dashboard-data-note">
        Metrics are live database counts limited by your selected organization
        and PostgreSQL row-level security. Workforce reporting contains
        factual attendance, leave, task, and acknowledged activity records.
      </p>
    </main>
  )
}

export function DashboardSectionPage() {
  const { session } = useAuth()
  const {
    organizations,
    selectedOrganization,
    isLoading: organizationsLoading,
  } = useOrganizationAccess()
  const location = useLocation()
  const section = location.pathname.split('/').filter(Boolean).at(-1) ?? ''
  const userId = session?.user.id
  const organizationId = selectedOrganization?.id
  const requestKey = `${section}:${organizationId ?? ''}:${userId ?? ''}`
  const [result, setResult] = useState<{
    key: string
    records: { id: string; title: string; detail: string; status: string }[]
    error: string | null
  } | null>(null)
  const available = ['tasks', 'projects', 'employees', 'departments'].includes(
    section,
  )

  useEffect(() => {
    let active = true
    if (!available || !organizationId || !userId) return

    async function fetchSection() {
      try {
        let rows: { id: string; title: string; detail: string; status: string }[] =
          []
        if (section === 'tasks') {
          const { data, error: queryError } = await supabase
            .from('tasks')
            .select('id, title, status, due_at, project_id')
            .eq('organization_id', organizationId)
            .eq('assignee_user_id', userId)
            .order('due_at', { ascending: true, nullsFirst: false })
            .limit(50)
          if (queryError) throw queryError
          const parsed = z
            .array(
              z.object({
                id: z.string().uuid(),
                title: z.string(),
                status: z.enum(taskStatusValues),
                due_at: z.string().nullable(),
                project_id: z.string().uuid(),
              }),
            )
            .safeParse(data ?? [])
          if (!parsed.success) throw new Error('Task data is invalid.')
          rows = parsed.data.map((task) => ({
            id: task.id,
            title: task.title,
            detail: task.due_at ? `Due ${formatDate(task.due_at)}` : 'No due date',
            status: formatStatus(task.status),
          }))
        } else if (section === 'projects') {
          const { data, error: queryError } = await supabase
            .from('projects')
            .select('id, name, status, ends_on')
            .eq('organization_id', organizationId)
            .order('updated_at', { ascending: false })
            .limit(50)
          if (queryError) throw queryError
          const parsed = z
            .array(
              z.object({
                id: z.string().uuid(),
                name: z.string(),
                status: z.string(),
                ends_on: z.string().nullable(),
              }),
            )
            .safeParse(data ?? [])
          if (!parsed.success) throw new Error('Project data is invalid.')
          rows = parsed.data.map((project) => ({
            id: project.id,
            title: project.name,
            detail: project.ends_on
              ? `Deadline ${formatDate(project.ends_on)}`
              : 'No deadline',
            status: formatStatus(project.status),
          }))
        } else if (section === 'employees') {
          const { data, error: queryError } = await supabase
            .from('employees')
            .select('id, first_name, last_name, employment_status, work_email')
            .eq('organization_id', organizationId)
            .order('last_name', { ascending: true })
            .limit(50)
          if (queryError) throw queryError
          const parsed = z
            .array(
              z.object({
                id: z.string().uuid(),
                first_name: z.string(),
                last_name: z.string(),
                employment_status: z.string(),
                work_email: z.string().nullable(),
              }),
            )
            .safeParse(data ?? [])
          if (!parsed.success) throw new Error('Employee data is invalid.')
          rows = parsed.data.map((employee) => ({
            id: employee.id,
            title: `${employee.first_name} ${employee.last_name}`,
            detail: employee.work_email ?? 'No work email on record',
            status: formatStatus(employee.employment_status),
          }))
        } else if (section === 'departments') {
          const { data, error: queryError } = await supabase
            .from('departments')
            .select('id, name, description')
            .eq('organization_id', organizationId)
            .order('name', { ascending: true })
            .limit(50)
          if (queryError) throw queryError
          const parsed = z
            .array(
              z.object({
                id: z.string().uuid(),
                name: z.string(),
                description: z.string().nullable(),
              }),
            )
            .safeParse(data ?? [])
          if (!parsed.success) throw new Error('Department data is invalid.')
          rows = parsed.data.map((department) => ({
            id: department.id,
            title: department.name,
            detail: department.description ?? 'No description',
            status: 'Department',
          }))
        } else {
          throw new Error(
            'This feature does not have a corresponding data model in the current database schema.',
          )
        }

        if (active) setResult({ key: requestKey, records: rows, error: null })
      } catch (loadError: unknown) {
        if (active) {
          setResult({
            key: requestKey,
            records: [],
            error: getErrorMessage(loadError),
          })
        }
      }
    }

    void fetchSection()
    return () => {
      active = false
    }
  }, [available, organizationId, requestKey, section, userId])

  const title =
    navigationLabels[section] ?? 'Workspace section'

  if (organizationsLoading) return <DashboardLoading />
  if (!organizations.length) return <Navigate to="/onboarding" replace />
  if (!selectedOrganization) return <Navigate to="/organizations" replace />

  if (!available) {
    return (
      <main className="dashboard-content section-unavailable">
        <span className="dashboard-kicker">CLYVORA WORKSPACE</span>
        <h1>{title}</h1>
        <p>
          This section is not available yet. The current database does not
          include the records needed for this feature.
        </p>
        <Link className="button-secondary" to="/app">
          Return to dashboard
        </Link>
      </main>
    )
  }

  const currentResult = result?.key === requestKey ? result : null
  const loading = !currentResult
  const error = currentResult?.error ?? null
  const records = currentResult?.records ?? []

  return (
    <main className="dashboard-content section-content">
      <div className="dashboard-heading">
        <div>
          <span className="dashboard-kicker">CLYVORA WORKSPACE</span>
          <h1>{title}</h1>
          <p>
            Records for {selectedOrganization?.name ?? 'your organization'},
            scoped to your membership and database access policies.
          </p>
        </div>
        <span className="section-record-count">
          {loading ? 'Loading…' : `${records.length} records`}
        </span>
      </div>
      {error && <div className="dashboard-error" role="alert">{error}</div>}
      {loading ? (
        <div className="dashboard-panel section-empty">
          <img className="loading-emblem" src="/clyvora-emblem.svg" alt="" />
          <span>Loading authorized records…</span>
        </div>
      ) : records.length ? (
        <div className="dashboard-panel section-record-list">
          {records.map((record) => (
            <article key={record.id} className="section-record-row">
              <span className="record-avatar">
                {record.title.slice(0, 1).toUpperCase()}
              </span>
              <span className="section-record-copy">
                <strong>{record.title}</strong>
                <small>{record.detail}</small>
              </span>
              <span className="record-status">{record.status}</span>
            </article>
          ))}
        </div>
      ) : (
        <div className="dashboard-panel section-empty">
          No {title.toLowerCase()} are visible in this organization yet.
        </div>
      )}
    </main>
  )
}

const navigationLabels: Record<string, string> = {
  tasks: 'My Tasks',
  projects: 'Projects',
  employees: 'Employees',
  departments: 'Departments',
  attendance: 'Attendance',
  leave: 'Leave Management',
  calendar: 'Calendar',
  reports: 'Reports & Analytics',
  settings: 'Settings',
}
