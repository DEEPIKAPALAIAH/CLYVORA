import { useEffect, useMemo, useRef, useState } from 'react'
import {
  AlertCircle,
  BriefcaseBusiness,
  CalendarDays,
  Check,
  ChevronDown,
  ClipboardCheck,
  Clock,
  Search,
} from 'lucide-react'
import { Link } from 'react-router-dom'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import { supabase } from '../lib/supabase'
import {
  myTaskSchema,
  taskPriorities,
  taskPriorityLabels,
  taskStatusLabels,
  taskStatusValues,
  type MyTask,
  type TaskPriority,
  type TaskStatus,
} from '../lib/taskManagement'

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

const PAGE_SIZE = 25

type SortKey = 'due_at' | 'priority' | 'updated_at'

type StatusFilter = TaskStatus | 'all' | 'overdue'

const statusFilterLabels: Record<StatusFilter, string> = {
  all: 'All tasks',
  overdue: 'Overdue',
  todo: taskStatusLabels.todo,
  in_progress: taskStatusLabels.in_progress,
  blocked: taskStatusLabels.blocked,
  done: taskStatusLabels.done,
  cancelled: taskStatusLabels.cancelled,
}

const priorityOrder: Record<TaskPriority, number> = {
  urgent: 0,
  high: 1,
  normal: 2,
  low: 3,
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

function isOverdue(task: MyTask): boolean {
  if (!task.due_at) return false
  if (task.status === 'done' || task.status === 'cancelled') return false
  return new Date(task.due_at) < new Date()
}

function formatDate(value: string | null): string {
  if (!value) return 'No due date'
  return new Date(value).toLocaleDateString(undefined, {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
  })
}

function displayPriority(priority: TaskPriority): string {
  return taskPriorityLabels[priority]
}

// ---------------------------------------------------------------------------
// Data loading
// ---------------------------------------------------------------------------

type TaskPageState =
  | {
      status: 'error'
      requestKey: string
      organizationId: string
      message: string
    }
  | {
      status: 'ready'
      requestKey: string
      organizationId: string
      userId: string
      statusFilter: StatusFilter
      priorityFilter: TaskPriority | 'all'
      search: string
      sort: SortKey
      page: number
      tasks: MyTask[]
      totalCount: number
    }

async function loadMyTasks(
  organizationId: string,
  userId: string,
  options: {
    statusFilter: StatusFilter
    priorityFilter: TaskPriority | 'all'
    search: string
    sort: SortKey
    page: number
  },
): Promise<{ tasks: MyTask[]; totalCount: number }> {
  // First, load the matching tasks for this user+org
  let query = supabase
    .from('tasks')
    .select(
      'id, title, description, status, priority, assignee_user_id, due_at, parent_task_id, project_id, updated_at',
      { count: 'exact' },
    )
    .eq('organization_id', organizationId)
    .eq('assignee_user_id', userId)

  // Status filter
  const now = new Date().toISOString()
  if (options.statusFilter === 'overdue') {
    query = query
      .lt('due_at', now)
      .not('due_at', 'is', null)
      .neq('status', 'done')
      .neq('status', 'cancelled')
  } else if (options.statusFilter !== 'all') {
    query = query.eq('status', options.statusFilter)
  }

  // Priority filter
  if (options.priorityFilter !== 'all') {
    query = query.eq('priority', options.priorityFilter)
  }

  // Search
  const term = options.search.trim()
  if (term) {
    query = query.ilike('title', `%${term.replace(/[%_]/g, '\\$&')}%`)
  }

  // Sort
  if (options.sort === 'due_at') {
    query = query
      .order('due_at', { ascending: true, nullsFirst: false })
      .order('updated_at', { ascending: false })
  } else if (options.sort === 'priority') {
    // priority sort is done client-side after fetch since postgres text sort
    // doesn't respect urgency > high > normal > low order
    query = query.order('updated_at', { ascending: false })
  } else {
    query = query.order('updated_at', { ascending: false })
  }

  // Pagination
  query = query.range(
    options.page * PAGE_SIZE,
    options.page * PAGE_SIZE + PAGE_SIZE - 1,
  )

  const { data, count, error } = await query
  if (error) throw error

  const totalCount = count ?? 0
  if (!data || data.length === 0) {
    return { tasks: [], totalCount }
  }

  // Collect distinct project IDs to fetch names in one query
  const projectIds = [...new Set(data.map((row) => row.project_id as string))]
  const { data: projectData, error: projectError } = await supabase
    .from('projects')
    .select('id, name')
    .eq('organization_id', organizationId)
    .in('id', projectIds)
  if (projectError) throw projectError

  const projectNames = new Map<string, string>(
    (projectData ?? []).map((p) => [p.id as string, p.name as string]),
  )

  const rawTasks = data.map((row) => ({
    ...row,
    project_name: projectNames.get(row.project_id as string) ?? 'Project',
    description: (row.description as string | null) ?? null,
    parent_task_id: (row.parent_task_id as string | null) ?? null,
  }))

  const parsed = z.array(myTaskSchema).safeParse(rawTasks)
  if (!parsed.success) {
    throw new Error('Task data did not match the expected format.')
  }

  let tasks = parsed.data

  // Client-side priority sort (maintains pagination correctness for this page)
  if (options.sort === 'priority') {
    tasks = [...tasks].sort(
      (a, b) => priorityOrder[a.priority] - priorityOrder[b.priority],
    )
  }

  return { tasks, totalCount }
}

// ---------------------------------------------------------------------------
// Sub-components
// ---------------------------------------------------------------------------

function TasksLoading() {
  return (
    <div className="management-state" aria-live="polite">
      <span className="loading-spinner" aria-hidden="true" />
      <p>Loading your tasks…</p>
    </div>
  )
}

function TasksEmpty({
  statusFilter,
  search,
}: {
  statusFilter: StatusFilter
  search: string
}) {
  const hasFilters = statusFilter !== 'all' || search.trim().length > 0
  return (
    <div className="management-empty">
      <Check size={26} aria-hidden="true" />
      <h2>{hasFilters ? 'No matching tasks' : 'No tasks assigned to you'}</h2>
      <p>
        {hasFilters
          ? 'Try clearing your filters or search to see all assigned tasks.'
          : 'Tasks assigned to you within this organization will appear here.'}
      </p>
    </div>
  )
}

function TaskStatusBadge({ status }: { status: TaskStatus }) {
  return (
    <span className={`my-task-status my-task-status-${status}`}>
      {taskStatusLabels[status]}
    </span>
  )
}

function TaskPriorityBadge({ priority }: { priority: TaskPriority }) {
  return (
    <span className={`project-priority project-priority-${priority}`}>
      {displayPriority(priority)}
    </span>
  )
}

function TaskRow({ task }: { task: MyTask }) {
  const overdue = isOverdue(task)
  const isSubtask = task.parent_task_id !== null

  return (
    <article className={`my-task-row${overdue ? ' my-task-row-overdue' : ''}`}>
      <div className="my-task-main">
        <div className="my-task-title-line">
          {isSubtask && (
            <span className="my-task-subtask-indicator" title="Subtask" aria-label="Subtask">
              ↳
            </span>
          )}
          <strong className="my-task-title">{task.title}</strong>
        </div>
        {task.description && (
          <p className="my-task-description">{task.description}</p>
        )}
        <div className="my-task-badges">
          <TaskStatusBadge status={task.status} />
          <TaskPriorityBadge priority={task.priority} />
        </div>
      </div>

      <Link
        className="my-task-project"
        to={`/app/projects/${task.project_id}`}
        title={`Go to ${task.project_name}`}
      >
        <BriefcaseBusiness size={13} aria-hidden="true" />
        <span>{task.project_name}</span>
      </Link>

      <span className={`my-task-due${overdue ? ' my-task-due-overdue' : ''}`}>
        {overdue ? (
          <AlertCircle size={13} aria-hidden="true" />
        ) : (
          <CalendarDays size={13} aria-hidden="true" />
        )}
        <span>{formatDate(task.due_at)}</span>
      </span>
    </article>
  )
}

// ---------------------------------------------------------------------------
// Main page
// ---------------------------------------------------------------------------

export default function TasksPage() {
  const { session } = useAuth()
  const { selectedOrganization } = useOrganizationAccess()

  // Filters / sort / pagination — kept in stable local state
  const [statusFilter, setStatusFilter] = useState<StatusFilter>('all')
  const [priorityFilter, setPriorityFilter] = useState<TaskPriority | 'all'>('all')
  const [search, setSearch] = useState('')
  const [sort, setSort] = useState<SortKey>('due_at')
  const [page, setPage] = useState(0)

  const [pageState, setPageState] = useState<TaskPageState | null>(null)

  // Debounced search term — only triggers a reload after 300 ms of quiet typing
  const [debouncedSearch, setDebouncedSearch] = useState('')
  const searchDebounce = useRef<number | undefined>(undefined)
  useEffect(() => {
    window.clearTimeout(searchDebounce.current)
    searchDebounce.current = window.setTimeout(() => {
      setDebouncedSearch(search)
    }, 300)
    return () => window.clearTimeout(searchDebounce.current)
  }, [search])

  // Stable ref to avoid stale-closure captures in the effect
  const organizationId = selectedOrganization?.id
  const userId = session?.user.id
  const requestSeq = useRef(0)
  const requestKey = JSON.stringify([
    organizationId,
    userId,
    statusFilter,
    priorityFilter,
    debouncedSearch,
    sort,
    page,
  ])

  useEffect(() => {
    const seq = ++requestSeq.current
    if (!organizationId || !userId) return

    void loadMyTasks(organizationId, userId, {
      statusFilter,
      priorityFilter,
      search: debouncedSearch,
      sort,
      page,
    })
      .then(({ tasks, totalCount }) => {
        if (requestSeq.current !== seq) return
        setPageState({
          status: 'ready',
          requestKey,
          organizationId,
          userId,
          statusFilter,
          priorityFilter,
          search: debouncedSearch,
          sort,
          page,
          tasks,
          totalCount,
        })
      })
      .catch((error: unknown) => {
        if (requestSeq.current !== seq) return
        setPageState({
          status: 'error',
          requestKey,
          organizationId,
          message:
            error instanceof Error
              ? error.message
              : 'Your tasks could not be loaded.',
        })
      })
  }, [organizationId, userId, statusFilter, priorityFilter, debouncedSearch, sort, page, requestKey])

  // Derived values
  const currentPageState =
    pageState?.requestKey === requestKey ? pageState : null
  const totalCount =
    currentPageState?.status === 'ready' ? currentPageState.totalCount : null
  const pageCount =
    totalCount !== null ? Math.max(1, Math.ceil(totalCount / PAGE_SIZE)) : 1

  const overdueCount = useMemo(() => {
    if (currentPageState?.status !== 'ready') return 0
    return currentPageState.tasks.filter(isOverdue).length
  }, [currentPageState])

  const readyState =
    currentPageState?.status === 'ready' ? currentPageState : null

  return (
    <main className="dashboard-content my-tasks-page">
      {/* ── Page header ── */}
      <div className="management-header">
        <div>
          <span className="panel-eyebrow">WORKSPACE</span>
          <h1>My Tasks</h1>
          <p>Tasks assigned to you in {selectedOrganization?.name ?? 'this organization'}.</p>
        </div>
        {overdueCount > 0 && (
          <span className="my-tasks-overdue-badge">
            <Clock size={13} aria-hidden="true" />
            {overdueCount} overdue
          </span>
        )}
      </div>

      {/* ── Toolbar ── */}
      <div className="management-panel my-tasks-panel">
        <div className="my-tasks-toolbar">
          {/* Search */}
          <label className="management-search" aria-label="Search tasks by title">
            <Search size={15} aria-hidden="true" />
            <input
              type="search"
              placeholder="Search tasks…"
              value={search}
              onChange={(event) => {
                setSearch(event.target.value)
                setPage(0)
              }}
              aria-label="Search your tasks by title"
            />
          </label>

          {/* Status */}
          <label className="management-filter">
            <span className="sr-only">Filter by status</span>
            <select
              value={statusFilter}
              onChange={(event) => {
                setStatusFilter(event.target.value as StatusFilter)
                setPage(0)
              }}
            >
              {(
                ['all', 'overdue', ...taskStatusValues] as StatusFilter[]
              ).map((s) => (
                <option key={s} value={s}>
                  {statusFilterLabels[s]}
                </option>
              ))}
            </select>
            <ChevronDown size={14} aria-hidden="true" />
          </label>

          {/* Priority */}
          <label className="management-filter">
            <span className="sr-only">Filter by priority</span>
            <select
              value={priorityFilter}
              onChange={(event) => {
                setPriorityFilter(event.target.value as TaskPriority | 'all')
                setPage(0)
              }}
            >
              <option value="all">All priorities</option>
              {taskPriorities.map((p) => (
                <option key={p} value={p}>
                  {taskPriorityLabels[p]}
                </option>
              ))}
            </select>
            <ChevronDown size={14} aria-hidden="true" />
          </label>

          {/* Sort */}
          <label className="management-filter">
            <span className="sr-only">Sort by</span>
            <select
              value={sort}
              onChange={(event) => {
                setSort(event.target.value as SortKey)
                setPage(0)
              }}
            >
              <option value="due_at">Sort: Due date</option>
              <option value="priority">Sort: Priority</option>
              <option value="updated_at">Sort: Recently updated</option>
            </select>
            <ChevronDown size={14} aria-hidden="true" />
          </label>
        </div>

        {/* Result count */}
        {readyState && (
          <p className="management-result-count">
            {readyState.totalCount === 0
              ? 'No tasks found'
              : readyState.totalCount === 1
                ? '1 task'
                : `${readyState.totalCount.toLocaleString()} tasks`}
            {(readyState.statusFilter !== 'all' ||
              readyState.priorityFilter !== 'all' ||
              readyState.search.trim()) && (
              <span> matching your filters</span>
            )}
          </p>
        )}

        {/* Task list */}
        {currentPageState === null ? (
          <TasksLoading />
        ) : currentPageState.status === 'error' ? (
          <div className="management-empty" role="alert">
            <AlertCircle size={26} aria-hidden="true" />
            <h2>Tasks unavailable</h2>
            <p>{currentPageState.message}</p>
          </div>
        ) : readyState && readyState.tasks.length === 0 ? (
          <TasksEmpty
            statusFilter={readyState.statusFilter}
            search={readyState.search}
          />
        ) : readyState ? (
          <div className="my-task-list" aria-label="Your assigned tasks">
            {readyState.tasks.map((task) => (
              <TaskRow key={task.id} task={task} />
            ))}
          </div>
        ) : (
          <TasksLoading />
        )}

        {/* Pagination */}
        {readyState && readyState.totalCount > PAGE_SIZE && (
          <div className="management-pagination">
            <button
              className="button-secondary"
              type="button"
              disabled={page === 0}
              onClick={() => setPage((p) => Math.max(0, p - 1))}
            >
              Previous
            </button>
            <span>
              Page {page + 1} of {pageCount}
            </span>
            <button
              className="button-secondary"
              type="button"
              disabled={page + 1 >= pageCount}
              onClick={() => setPage((p) => Math.min(pageCount - 1, p + 1))}
            >
              Next
            </button>
          </div>
        )}
      </div>

      {/* ── Empty organisation state ── */}
      {!organizationId && (
        <div className="management-empty">
          <ClipboardCheck size={26} aria-hidden="true" />
          <h2>No organization selected</h2>
          <p>Select an organization from the top bar to view your tasks.</p>
        </div>
      )}
    </main>
  )
}
