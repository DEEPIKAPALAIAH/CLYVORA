import { useEffect, useMemo, useState, type FormEvent } from 'react'
import {
  ArrowLeft,
  ArrowRight,
  Archive,
  BriefcaseBusiness,
  CalendarDays,
  Check,
  ChevronDown,
  CircleAlert,
  Plus,
  Search,
  Trash2,
  UsersRound,
} from 'lucide-react'
import { Link, Navigate, useLocation, useNavigate, useParams } from 'react-router-dom'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import {
  canManageProjectTasks,
  canManageProjectMemberships,
  canManageProject,
  deleteProjectWithAttachments,
  hasProjectPermission,
  loadOrganizationProjectPeople,
  loadProjectProgress,
  projectErrorMessage,
  projectMemberSchema,
  projectPriorities,
  projectSchema,
  projectStatuses,
  setProjectMemberCommentPermission,
  type ProjectMemberRecord,
  type ProjectPerson,
  type ProjectPriority,
  type ProjectRecord,
  type ProjectRole,
} from '../lib/projectManagement'
import {
  createTask,
  projectTaskSchema,
  taskErrorMessage,
  taskStatusLabels,
  taskStatusValues,
  type ProjectTask,
  type TaskStatus,
} from '../lib/taskManagement'
import {
  createTaskDetailPath,
  getTaskIdFromSearch,
} from '../lib/taskNavigation'
import TaskDetailDrawer from './TaskDetailDrawer'
import {
  loadDepartments,
  type DepartmentRecord,
} from '../lib/organizationManagement'
import { supabase } from '../lib/supabase'

const pageSize = 30
const projectTaskPageSize = 50

const projectDraftSchema = z
  .object({
    name: z.string().trim().min(1, 'Enter a project name.').max(160),
    description: z.string().transform((value) => value.trim() || null),
    status: z.enum([...projectStatuses, 'archived']),
    priority: z.enum(projectPriorities),
    department_id: z.union([z.literal(''), z.string().uuid()]).transform((value) => value || null),
    starts_on: z
      .string()
      .refine((value) => !value || /^\d{4}-\d{2}-\d{2}$/.test(value), 'Enter a valid start date.')
      .transform((value) => value || null),
    ends_on: z
      .string()
      .refine((value) => !value || /^\d{4}-\d{2}-\d{2}$/.test(value), 'Enter a valid deadline.')
      .transform((value) => value || null),
  })
  .refine(
    (project) =>
      !project.starts_on ||
      !project.ends_on ||
      project.ends_on >= project.starts_on,
    {
      message: 'The deadline cannot be before the start date.',
      path: ['ends_on'],
    },
  )

type ProjectDraft = z.input<typeof projectDraftSchema>
type ProjectFormData = z.output<typeof projectDraftSchema>

const emptyDraft: ProjectDraft = {
  name: '',
  description: '',
  status: 'planned',
  priority: 'normal',
  department_id: '',
  starts_on: '',
  ends_on: '',
}

function displayStatus(status: string) {
  const labels: Record<string, string> = {
    planned: 'Planning',
    active: 'Active',
    on_hold: 'On hold',
    completed: 'Completed',
    cancelled: 'Cancelled',
    archived: 'Archived',
  }
  return labels[status] ?? status
}

function displayPriority(priority: string) {
  return priority.charAt(0).toUpperCase() + priority.slice(1)
}

function displayRole(role: ProjectRole) {
  const labels: Record<ProjectRole, string> = {
    owner: 'Project owner',
    manager: 'Project manager',
    team_leader: 'Team leader',
    lead: 'Legacy lead',
    contributor: 'Contributor',
    viewer: 'Viewer',
  }
  return labels[role]
}

function personLabel(person: ProjectPerson) {
  return person.display_name?.trim() || `Member ${person.user_id.slice(0, 8)}`
}

function ProjectLoading() {
  return (
    <main className="dashboard-content management-state" aria-live="polite">
      <span className="loading-spinner" aria-hidden="true" />
      <p>Loading project workspace…</p>
    </main>
  )
}

function ProjectError({ children }: { children: string }) {
  return (
    <div className="dashboard-error" role="alert">
      {children}
    </div>
  )
}

function ProjectStatusPill({ status }: { status: ProjectRecord['status'] }) {
  return (
    <span className={`project-status-pill project-status-${status}`}>
      {displayStatus(status)}
    </span>
  )
}

export function ProjectsPage() {
  const {
    organizations,
    selectedOrganization,
    isLoading: organizationsLoading,
  } = useOrganizationAccess()
  const [search, setSearch] = useState('')
  const [statusFilter, setStatusFilter] = useState('open')
  const [priorityFilter, setPriorityFilter] = useState('all')
  const [departmentFilter, setDepartmentFilter] = useState('all')
  const [departments, setDepartments] = useState<DepartmentRecord[]>([])
  const [departmentLoadError, setDepartmentLoadError] = useState<string | null>(null)
  const [sortBy, setSortBy] = useState<'updated_at' | 'name' | 'ends_on'>('updated_at')
  const [page, setPage] = useState(0)
  const [state, setState] = useState<{
    organizationId: string
    projects: ProjectRecord[]
    progress: Map<string, { progress: number; total_tasks: number }>
    count: number
    canCreate: boolean
    error: string | null
  } | null>(null)

  useEffect(() => {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return
    let active = true
    void loadDepartments(organizationId)
      .then((loadedDepartments) => {
        if (active) {
          setDepartments(loadedDepartments)
          setDepartmentLoadError(null)
        }
      })
      .catch((error: unknown) => {
        if (active) {
          setDepartments([])
          setDepartmentLoadError(projectErrorMessage(error))
        }
      })
    return () => {
      active = false
    }
  }, [selectedOrganization?.id])

  useEffect(() => {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return
    let active = true

    async function load(targetOrganizationId: string) {
      try {
        let query = supabase
          .from('projects')
          .select(
            'id, organization_id, name, description, status, priority, department_id, lead_employee_id, starts_on, ends_on, archived_at, archived_by, created_at, updated_at',
            { count: 'exact' },
          )
          .eq('organization_id', targetOrganizationId)
          .order(sortBy, {
            ascending: sortBy !== 'updated_at',
            nullsFirst: false,
          })
        const searchTerm = search.trim()
        if (searchTerm) {
          query = query.ilike(
            'name',
            `%${searchTerm.replace(/[%_]/g, '\\$&')}%`,
          )
        }
        if (statusFilter === 'open') query = query.neq('status', 'archived')
        else if (statusFilter !== 'all') query = query.eq('status', statusFilter)
        if (priorityFilter !== 'all') query = query.eq('priority', priorityFilter)
        if (departmentFilter !== 'all') {
          query =
            departmentFilter === 'none'
              ? query.is('department_id', null)
              : query.eq('department_id', departmentFilter)
        }
        const [projectResult, progress, canCreate, canCreateAssigned] =
          await Promise.all([
            query.range(page * pageSize, page * pageSize + pageSize - 1),
            loadProjectProgress(targetOrganizationId),
            hasProjectPermission(targetOrganizationId, 'projects:manage'),
            hasProjectPermission(targetOrganizationId, 'projects:create_assigned'),
          ])
        if (projectResult.error) throw projectResult.error
        const projects = z.array(projectSchema).safeParse(projectResult.data ?? [])
        if (!projects.success) {
          throw new Error('Project data did not match the expected format.')
        }
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            projects: projects.data,
            progress,
            count: projectResult.count ?? 0,
            canCreate: canCreate || canCreateAssigned,
            error: null,
          })
        }
      } catch (error: unknown) {
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            projects: [],
            progress: new Map(),
            count: 0,
            canCreate: false,
            error: projectErrorMessage(error),
          })
        }
      }
    }

    void load(organizationId)
    return () => {
      active = false
    }
  }, [
    departmentFilter,
    page,
    priorityFilter,
    search,
    selectedOrganization?.id,
    sortBy,
    statusFilter,
  ])

  const currentState =
    state?.organizationId === selectedOrganization?.id ? state : null
  const pageCount = Math.max(1, Math.ceil((currentState?.count ?? 0) / pageSize))

  if (organizationsLoading) return <ProjectLoading />
  if (!organizations.length) return <Navigate to="/onboarding" replace />
  if (!selectedOrganization) return <Navigate to="/organizations" replace />
  if (!currentState) return <ProjectLoading />

  return (
    <main className="dashboard-content management-page project-page">
      <header className="management-header">
        <div>
          <span className="dashboard-kicker">DELIVERY</span>
          <h1>Projects</h1>
          <p>Plan, coordinate and track work for {selectedOrganization.name}.</p>
        </div>
        {currentState.canCreate && (
          <Link className="primary-button management-add-button" to="/app/projects/new">
            <Plus size={17} aria-hidden="true" />
            New project
          </Link>
        )}
      </header>

      {(currentState.error || departmentLoadError) && (
        <ProjectError>
          {currentState.error || departmentLoadError || 'Unable to load project data.'}
        </ProjectError>
      )}

      <section className="management-panel">
        <div className="project-toolbar">
          <label className="management-search">
            <Search size={17} aria-hidden="true" />
            <span className="sr-only">Search projects</span>
            <input
              type="search"
              placeholder="Search projects"
              value={search}
              onChange={(event) => {
                setSearch(event.target.value)
                setPage(0)
              }}
            />
          </label>
          <label className="management-filter">
            <span className="sr-only">Filter project status</span>
            <select
              value={statusFilter}
              onChange={(event) => {
                setStatusFilter(event.target.value)
                setPage(0)
              }}
            >
              <option value="open">Active lifecycle</option>
              <option value="all">All statuses</option>
              <option value="planned">Planning</option>
              <option value="active">Active</option>
              <option value="on_hold">On hold</option>
              <option value="completed">Completed</option>
              <option value="cancelled">Cancelled</option>
              <option value="archived">Archived</option>
            </select>
            <ChevronDown size={15} aria-hidden="true" />
          </label>
            <label className="management-filter">
              <span className="sr-only">Filter project priority</span>
              <select
                value={priorityFilter}
                onChange={(event) => {
                  setPriorityFilter(event.target.value)
                  setPage(0)
                }}
              >
                <option value="all">All priorities</option>
                {projectPriorities.map((priority) => (
                  <option key={priority} value={priority}>
                    {displayPriority(priority)}
                  </option>
                ))}
              </select>
              <ChevronDown size={15} aria-hidden="true" />
            </label>
            <label className="management-filter">
              <span className="sr-only">Filter project department</span>
              <select
                value={departmentFilter}
                onChange={(event) => {
                  setDepartmentFilter(event.target.value)
                  setPage(0)
                }}
              >
                <option value="all">All departments</option>
                <option value="none">No department</option>
                {departments.map((department) => (
                  <option key={department.id} value={department.id}>
                    {department.name}
                  </option>
                ))}
              </select>
              <ChevronDown size={15} aria-hidden="true" />
            </label>
          <label className="management-filter">
            <span className="sr-only">Sort projects</span>
            <select
              value={sortBy}
              onChange={(event) => setSortBy(event.target.value as typeof sortBy)}
            >
              <option value="updated_at">Recently updated</option>
              <option value="name">Name</option>
              <option value="ends_on">Deadline</option>
            </select>
            <ChevronDown size={15} aria-hidden="true" />
          </label>
        </div>

        <p className="management-result-count">
          {currentState.count} {currentState.count === 1 ? 'project' : 'projects'}
        </p>

        {currentState.projects.length ? (
          <div className="project-card-grid">
            {currentState.projects.map((project) => {
              const progress = currentState.progress.get(project.id)
              return (
                <article className="project-card" key={project.id}>
                  <div className="project-card-topline">
                    <span className="project-card-icon">
                      <BriefcaseBusiness size={18} aria-hidden="true" />
                    </span>
                    <ProjectStatusPill status={project.status} />
                  </div>
                  <Link className="project-card-title" to={`/app/projects/${project.id}`}>
                    {project.name}
                  </Link>
                  <p className="project-card-description">
                    {project.description || 'No project description provided.'}
                  </p>
                  <div className="project-card-meta">
                    <span className={`project-priority project-priority-${project.priority}`}>
                      {displayPriority(project.priority)} priority
                    </span>
                    <span>
                      <CalendarDays size={14} aria-hidden="true" />
                      {project.ends_on
                        ? new Date(`${project.ends_on}T00:00:00`).toLocaleDateString()
                        : 'No deadline'}
                    </span>
                  </div>
                  <div className="project-card-progress">
                    <div className="progress-copy">
                      <span>Task progress</span>
                      <strong>{progress?.progress ?? 0}%</strong>
                    </div>
                    <div
                      className="progress-track"
                      role="progressbar"
                      aria-label={`${project.name} progress`}
                      aria-valuemin={0}
                      aria-valuemax={100}
                      aria-valuenow={progress?.progress ?? 0}
                    >
                      <span style={{ width: `${progress?.progress ?? 0}%` }} />
                    </div>
                    <small>
                      {progress?.total_tasks
                        ? `${progress.total_tasks} eligible tasks`
                        : 'No eligible tasks yet'}
                    </small>
                  </div>
                  <Link className="project-card-link" to={`/app/projects/${project.id}`}>
                    View project <ArrowRight size={14} aria-hidden="true" />
                  </Link>
                </article>
              )
            })}
          </div>
        ) : currentState.error ? null : (
          <div className="management-empty">
            <BriefcaseBusiness size={25} aria-hidden="true" />
            <h2>{search || statusFilter !== 'open' ? 'No matching projects' : 'No projects yet'}</h2>
            <p>
              {search || statusFilter !== 'open'
                ? 'Adjust your search or filters to see available projects.'
                : 'Projects created for this organization will appear here. No statistics are shown until work is recorded.'}
            </p>
            {!search && currentState.canCreate && (
              <Link className="primary-button management-add-button" to="/app/projects/new">
                <Plus size={16} aria-hidden="true" />
                Create the first project
              </Link>
            )}
          </div>
        )}

        {currentState.count > pageSize && (
          <div className="management-pagination">
            <button
              className="button-secondary"
              type="button"
              disabled={page === 0}
              onClick={() => setPage((value) => Math.max(0, value - 1))}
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
              onClick={() => setPage((value) => Math.min(pageCount - 1, value + 1))}
            >
              Next
            </button>
          </div>
        )}
      </section>
    </main>
  )
}

export function ProjectFormPage() {
  const { projectId } = useParams()
  const {
    organizations,
    selectedOrganization,
    isLoading: organizationsLoading,
  } = useOrganizationAccess()
  const { session } = useAuth()
  const navigate = useNavigate()
  const [draft, setDraft] = useState<ProjectDraft>(emptyDraft)
  const [managerId, setManagerId] = useState('')
  const [state, setState] = useState<{
    organizationId: string
    project: ProjectRecord | null
    departments: DepartmentRecord[]
    people: ProjectPerson[]
    canEdit: boolean
    canCreate: boolean
    canManageAll: boolean
    canAssignManager: boolean
    error: string | null
  } | null>(null)
  const [formError, setFormError] = useState<string | null>(null)
  const [fieldErrors, setFieldErrors] = useState<Record<string, string>>({})
  const [isSaving, setIsSaving] = useState(false)

  useEffect(() => {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return
    let active = true

    async function load(targetOrganizationId: string, targetProjectId?: string) {
      try {
        const [departments, people, canManageAll, canCreateAssigned] =
          await Promise.all([
            loadDepartments(targetOrganizationId),
            loadOrganizationProjectPeople(targetOrganizationId),
            hasProjectPermission(targetOrganizationId, 'projects:manage'),
            hasProjectPermission(targetOrganizationId, 'projects:create_assigned'),
          ])
        let project: ProjectRecord | null = null
        let canEdit = false
        let canAssignManager = canManageAll
        let assignedManagerId = ''

        if (targetProjectId) {
          const { data, error } = await supabase
            .from('projects')
            .select(
              'id, organization_id, name, description, status, priority, department_id, lead_employee_id, starts_on, ends_on, archived_at, archived_by, created_at, updated_at',
            )
            .eq('organization_id', targetOrganizationId)
            .eq('id', targetProjectId)
            .maybeSingle()
          if (error) throw error
          if (!data) throw new Error('This project is not available in the selected organization.')
          const parsed = projectSchema.safeParse(data)
          if (!parsed.success) throw new Error('Project data did not match the expected format.')
          project = parsed.data
          const [membersResult, canManage] = await Promise.all([
            supabase
              .from('project_memberships')
              .select('organization_id, project_id, user_id, project_role, can_comment, created_at')
              .eq('organization_id', targetOrganizationId)
              .eq('project_id', targetProjectId),
            canManageProject(targetOrganizationId, targetProjectId),
          ])
          if (membersResult.error) throw membersResult.error
          const members = z.array(projectMemberSchema).parse(membersResult.data ?? [])
          const ownMembership = members.find(
            (member) => member.user_id === session?.user.id,
          )
          canEdit = canManage
          canAssignManager =
            canManageAll || ownMembership?.project_role === 'owner'
          assignedManagerId =
            members.find((member) => member.project_role === 'manager')?.user_id ?? ''
          setDraft({
            name: project.name,
            description: project.description ?? '',
            status: project.status,
            priority: project.priority,
            department_id: project.department_id ?? '',
            starts_on: project.starts_on ?? '',
            ends_on: project.ends_on ?? '',
          })
          setManagerId(assignedManagerId)
        } else {
          canEdit = canManageAll || canCreateAssigned
          setDraft(emptyDraft)
          setManagerId('')
        }

        if (active) {
          setState({
            organizationId: targetOrganizationId,
            project,
            departments,
            people,
            canEdit,
            canCreate: canManageAll || canCreateAssigned,
            canManageAll,
            canAssignManager,
            error: null,
          })
        }
      } catch (error: unknown) {
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            project: null,
            departments: [],
            people: [],
            canEdit: false,
            canCreate: false,
            canManageAll: false,
            canAssignManager: false,
            error: projectErrorMessage(error),
          })
        }
      }
    }
    void load(organizationId, projectId)
    return () => {
      active = false
    }
  }, [projectId, selectedOrganization?.id, session?.user.id])

  const currentState =
    state?.organizationId === selectedOrganization?.id ? state : null

  async function save(values: ProjectFormData) {
    const organizationId = selectedOrganization?.id
    if (!organizationId || !session?.user.id) return
    setIsSaving(true)
    setFormError(null)
    try {
      if (projectId) {
        const { data, error } = await supabase
          .from('projects')
          .update({
            name: values.name,
            description: values.description,
            status: values.status,
            priority: values.priority,
            department_id: values.department_id,
            starts_on: values.starts_on,
            ends_on: values.ends_on,
          })
          .eq('organization_id', organizationId)
          .eq('id', projectId)
          .select('id')
          .maybeSingle()
        if (error) throw error
        if (!data) {
          throw new Error('The project was not found or you lack permission to edit it.')
        }
        navigate(`/app/projects/${projectId}`, { replace: true })
        return
      }

      const { data, error } = await supabase.rpc('create_project', {
        p_organization_id: organizationId,
        p_name: values.name,
        p_description: values.description,
        p_status: values.status,
        p_priority: values.priority,
        p_department_id: values.department_id,
        p_starts_on: values.starts_on,
        p_ends_on: values.ends_on,
        p_project_manager_user_id: currentState?.canManageAll
          ? managerId || null
          : session.user.id,
      })
      if (error) throw error
      const createdId = z.string().uuid().safeParse(data)
      if (!createdId.success) {
        throw new Error('The project creation response was invalid.')
      }
      navigate(`/app/projects/${createdId.data}`, { replace: true })
    } catch (error: unknown) {
      setFormError(projectErrorMessage(error))
    } finally {
      setIsSaving(false)
    }
  }

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setFormError(null)
    setFieldErrors({})
    const result = projectDraftSchema.safeParse(draft)
    if (!result.success) {
      setFieldErrors(
        result.error.issues.reduce<Record<string, string>>((errors, issue) => {
          const field = issue.path[0]
          if (typeof field === 'string' && !errors[field]) {
            errors[field] = issue.message
          }
          return errors
        }, {}),
      )
      return
    }
    if (result.data.status === 'archived' && !projectId) {
      setFormError('Create the project first, then archive it from the project page.')
      return
    }
    void save(result.data)
  }

  if (organizationsLoading) return <ProjectLoading />
  if (!organizations.length) return <Navigate to="/onboarding" replace />
  if (!selectedOrganization) return <Navigate to="/organizations" replace />
  if (!currentState) return <ProjectLoading />
  if (currentState.error) {
    return (
      <main className="dashboard-content management-page">
        <ProjectError>{currentState.error}</ProjectError>
      </main>
    )
  }
  if (!currentState.canEdit) {
    return (
      <main className="dashboard-content management-page">
        <div className="management-empty">
          <CircleAlert size={25} aria-hidden="true" />
          <h1>Project access required</h1>
          <p>You do not have permission to create or edit this project.</p>
          <Link className="button-secondary" to="/app/projects">Back to projects</Link>
        </div>
      </main>
    )
  }

  return (
    <main className="dashboard-content management-page project-page">
      <Link className="management-back-link" to={projectId ? `/app/projects/${projectId}` : '/app/projects'}>
        <ArrowLeft size={15} aria-hidden="true" />
        {projectId ? 'Project details' : 'Projects'}
      </Link>
      <header className="management-header">
        <div>
          <span className="dashboard-kicker">PROJECT SETUP</span>
          <h1>{projectId ? 'Edit project' : 'Create a project'}</h1>
          <p>Project access is limited to {selectedOrganization.name}.</p>
        </div>
      </header>
      {formError && <ProjectError>{formError}</ProjectError>}

      <form className="management-panel management-form project-form" onSubmit={submit} noValidate>
        <div className="management-form-grid">
          <div className="form-field">
            <label htmlFor="project-name">Project name</label>
            <input
              id="project-name"
              value={draft.name}
              maxLength={160}
              aria-invalid={Boolean(fieldErrors.name)}
              onChange={(event) => setDraft({ ...draft, name: event.target.value })}
              required
            />
            {fieldErrors.name && <span className="field-error">{fieldErrors.name}</span>}
          </div>
          <div className="form-field">
            <label htmlFor="project-department">Department</label>
            <select
              id="project-department"
              value={draft.department_id}
              onChange={(event) => setDraft({ ...draft, department_id: event.target.value })}
            >
              <option value="">No department</option>
              {currentState.departments.map((department) => (
                <option key={department.id} value={department.id}>{department.name}</option>
              ))}
            </select>
            {fieldErrors.department_id && (
              <span className="field-error">{fieldErrors.department_id}</span>
            )}
            {!currentState.canManageAll && !projectId && (
              <small>Managers can create projects only in an assigned department.</small>
            )}
          </div>
          <div className="form-field project-form-wide">
            <label htmlFor="project-description">Description</label>
            <textarea
              id="project-description"
              rows={4}
              value={draft.description}
              onChange={(event) => setDraft({ ...draft, description: event.target.value })}
            />
          </div>
          <div className="form-field">
            <label htmlFor="project-status">Status</label>
            <select
              id="project-status"
              value={draft.status}
              onChange={(event) => setDraft({ ...draft, status: event.target.value as ProjectDraft['status'] })}
            >
              {projectStatuses.map((status) => (
                <option key={status} value={status}>{displayStatus(status)}</option>
              ))}
              {draft.status === 'archived' && <option value="archived">Archived</option>}
            </select>
          </div>
          <div className="form-field">
            <label htmlFor="project-priority">Priority</label>
            <select
              id="project-priority"
              value={draft.priority}
              onChange={(event) => setDraft({ ...draft, priority: event.target.value as ProjectPriority })}
            >
              {projectPriorities.map((priority) => (
                <option key={priority} value={priority}>{displayPriority(priority)}</option>
              ))}
            </select>
          </div>
          <div className="form-field">
            <label htmlFor="project-start">Start date</label>
            <input
              id="project-start"
              type="date"
              value={draft.starts_on}
              onChange={(event) => setDraft({ ...draft, starts_on: event.target.value })}
            />
          </div>
          <div className="form-field">
            <label htmlFor="project-deadline">Deadline</label>
            <input
              id="project-deadline"
              type="date"
              value={draft.ends_on}
              aria-invalid={Boolean(fieldErrors.ends_on)}
              onChange={(event) => setDraft({ ...draft, ends_on: event.target.value })}
            />
            {fieldErrors.ends_on && <span className="field-error">{fieldErrors.ends_on}</span>}
          </div>
          {!projectId && currentState.canAssignManager && (
            <div className="form-field project-form-wide">
              <label htmlFor="project-manager">Project manager</label>
              <select
                id="project-manager"
                value={managerId}
                onChange={(event) => setManagerId(event.target.value)}
              >
                <option value="">Project owner manages the project</option>
                {currentState.people.map((person) => (
                  <option key={person.user_id} value={person.user_id}>
                    {personLabel(person)} · {person.role_key.replace('_', ' ')}
                  </option>
                ))}
              </select>
            </div>
          )}
        </div>
        <div className="management-form-actions">
          <Link className="button-secondary" to={projectId ? `/app/projects/${projectId}` : '/app/projects'}>
            Cancel
          </Link>
          <button className="primary-button management-add-button" type="submit" disabled={isSaving}>
            {isSaving ? 'Saving…' : projectId ? 'Save changes' : 'Create project'}
          </button>
        </div>
      </form>
    </main>
  )
}

export function ProjectDetailsPage() {
  const { projectId } = useParams()
  const location = useLocation()
  const navigate = useNavigate()
  const { session } = useAuth()
  const {
    organizations,
    selectedOrganization,
    isLoading: organizationsLoading,
  } = useOrganizationAccess()
  const [refresh, setRefresh] = useState(0)
  const [state, setState] = useState<{
    organizationId: string
    project: ProjectRecord | null
    members: ProjectMemberRecord[]
    people: ProjectPerson[]
    departments: DepartmentRecord[]
    progress: { progress: number; total_tasks: number; completed_tasks: number }
    canEdit: boolean
    canManageTasks: boolean
    canManageTeam: boolean
    canManageAll: boolean
    canManageOrganization: boolean
    canReadTasks: boolean
    error: string | null
  } | null>(null)
  const [memberId, setMemberId] = useState('')
  const [memberRole, setMemberRole] = useState<'team_leader' | 'contributor' | 'viewer'>('contributor')
  const [roleDrafts, setRoleDrafts] = useState<Record<string, ProjectRole>>({})
  const [managerChoice, setManagerChoice] = useState('')
  const [ownerChoice, setOwnerChoice] = useState('')
  const [isSaving, setIsSaving] = useState(false)
  const [errorMessage, setErrorMessage] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const [archiveConfirmation, setArchiveConfirmation] = useState(false)
  const [deleteConfirmation, setDeleteConfirmation] = useState(false)
  const [taskStatusFilter, setTaskStatusFilter] = useState<TaskStatus | 'all'>('all')
  const [taskPage, setTaskPage] = useState(0)
  const openTaskId = getTaskIdFromSearch(location.search)
  const [showCreateTask, setShowCreateTask] = useState(false)
  const [newTaskTitle, setNewTaskTitle] = useState('')
  const [taskCreateError, setTaskCreateError] = useState<string | null>(null)
  const [taskCreateSaving, setTaskCreateSaving] = useState(false)
  const [taskState, setTaskState] = useState<{
    organizationId: string
    projectId: string
    statusFilter: TaskStatus | 'all'
    page: number
    tasks: ProjectTask[]
    count: number
    error: string | null
  } | null>(null)

  function openTask(taskId: string) {
    if (!projectId) return
    const target = createTaskDetailPath(projectId, taskId)
    if (target) navigate(target, { replace: true })
  }

  function closeTask() {
    const search = new URLSearchParams(location.search)
    search.delete('task')
    navigate(
      {
        pathname: location.pathname,
        search: search.toString() ? `?${search.toString()}` : '',
      },
      { replace: true },
    )
  }

  useEffect(() => {
    const organizationId = selectedOrganization?.id
    if (!organizationId || !projectId) return
    let active = true

    async function load(targetOrganizationId: string, targetProjectId: string) {
      try {
        const [projectResult, people, departments, progressMap, canManageAll, canManageOrganization, canReadTasks] =
          await Promise.all([
            supabase
              .from('projects')
              .select(
                'id, organization_id, name, description, status, priority, department_id, lead_employee_id, starts_on, ends_on, archived_at, archived_by, created_at, updated_at',
              )
              .eq('organization_id', targetOrganizationId)
              .eq('id', targetProjectId)
              .maybeSingle(),
            loadOrganizationProjectPeople(targetOrganizationId),
            loadDepartments(targetOrganizationId),
            loadProjectProgress(targetOrganizationId),
            hasProjectPermission(targetOrganizationId, 'projects:manage'),
            hasProjectPermission(targetOrganizationId, 'memberships:manage'),
            hasProjectPermission(targetOrganizationId, 'tasks:read'),
          ])
        if (projectResult.error) throw projectResult.error
        if (!projectResult.data) {
          throw new Error('This project is not available in the selected organization.')
        }
        const parsedProject = projectSchema.safeParse(projectResult.data)
        if (!parsedProject.success) throw new Error('Project data did not match the expected format.')

        const { data: memberData, error: memberError } = await supabase
          .from('project_memberships')
          .select('organization_id, project_id, user_id, project_role, can_comment, created_at')
          .eq('organization_id', targetOrganizationId)
          .eq('project_id', targetProjectId)
          .order('created_at', { ascending: true })
        if (memberError) throw memberError
        const members = z.array(projectMemberSchema).parse(memberData ?? [])
        const [canEdit, canManageTasks, canManageTeam] = await Promise.all([
          canManageProject(targetOrganizationId, targetProjectId),
          canManageProjectTasks(targetOrganizationId, targetProjectId),
          canManageProjectMemberships(targetOrganizationId, targetProjectId),
        ])
        const manager = members.find((member) => member.project_role === 'manager')
        const owner = members.find((member) => member.project_role === 'owner')
        const progress = progressMap.get(targetProjectId)

        if (active) {
          setState({
            organizationId: targetOrganizationId,
            project: parsedProject.data,
            members,
            people,
            departments,
            progress: progress ?? { progress: 0, total_tasks: 0, completed_tasks: 0 },
            canEdit,
            canManageTasks,
            canManageTeam,
            canManageAll,
            canManageOrganization,
            canReadTasks,
            error: null,
          })
          setManagerChoice(manager?.user_id ?? '')
          setOwnerChoice(owner?.user_id ?? '')
        }
      } catch (error: unknown) {
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            project: null,
            members: [],
            people: [],
            departments: [],
            progress: { progress: 0, total_tasks: 0, completed_tasks: 0 },
            canEdit: false,
            canManageTasks: false,
            canManageTeam: false,
            canManageAll: false,
            canManageOrganization: false,
            canReadTasks: false,
            error: projectErrorMessage(error),
          })
        }
      }
    }
    void load(organizationId, projectId)
    return () => {
      active = false
    }
  }, [projectId, refresh, selectedOrganization?.id, session?.user.id])

  useEffect(() => {
    const organizationId = selectedOrganization?.id
    if (!organizationId || !projectId) return
    const targetOrganizationId = organizationId
    const targetProjectId = projectId
    let active = true

    async function loadProjectTasks() {
      try {
        let query = supabase
          .from('tasks')
          .select(
            'id, title, status, priority, assignee_user_id, due_at, project_id, parent_task_id, updated_at',
            { count: 'exact' },
          )
          .eq('organization_id', targetOrganizationId)
          .eq('project_id', targetProjectId)
          .order('due_at', { ascending: true, nullsFirst: false })
          .order('created_at', { ascending: false })
        if (taskStatusFilter !== 'all') {
          query = query.eq('status', taskStatusFilter)
        }
        const { data, count, error } = await query.range(
          taskPage * projectTaskPageSize,
          taskPage * projectTaskPageSize + projectTaskPageSize - 1,
        )
        if (error) throw error
        const parsed = z.array(projectTaskSchema).safeParse(data ?? [])
        if (!parsed.success) {
          throw new Error('Project task data did not match the expected format.')
        }
        if (active) {
          setTaskState({
            organizationId: targetOrganizationId,
            projectId: targetProjectId,
            statusFilter: taskStatusFilter,
            page: taskPage,
            tasks: parsed.data,
            count: count ?? 0,
            error: null,
          })
        }
      } catch (error: unknown) {
        if (active) {
          setTaskState({
            organizationId: targetOrganizationId,
            projectId: targetProjectId,
            statusFilter: taskStatusFilter,
            page: taskPage,
            tasks: [],
            count: 0,
            error: projectErrorMessage(error),
          })
        }
      }
    }

    void loadProjectTasks()
    return () => {
      active = false
    }
  }, [
    projectId,
    refresh,
    selectedOrganization?.id,
    taskPage,
    taskStatusFilter,
  ])

  const currentState =
    state?.organizationId === selectedOrganization?.id ? state : null
  const loadedTaskState = taskState
  const currentTaskState =
    loadedTaskState !== null &&
    loadedTaskState.organizationId === selectedOrganization?.id &&
    loadedTaskState.projectId === projectId &&
    loadedTaskState.statusFilter === taskStatusFilter &&
    loadedTaskState.page === taskPage
      ? loadedTaskState
      : null
  const projectTaskPageCount = Math.max(
    1,
    Math.ceil((currentTaskState?.count ?? 0) / projectTaskPageSize),
  )
  const project = currentState?.project
  const actorProjectRole = currentState?.members.find(
    (member) => member.user_id === session?.user.id,
  )?.project_role
  const actorMembership = currentState?.members.find(
    (member) => member.user_id === session?.user.id,
  )
  const canManageTeam = Boolean(currentState?.canManageTeam)
  const canAssignManager =
    Boolean(currentState?.canManageAll) || actorProjectRole === 'owner'
  const currentOwner = currentState?.members.find(
    (member) => member.project_role === 'owner',
  )
  const currentManager = currentState?.members.find(
    (member) => member.project_role === 'manager',
  )
  const memberByUser = useMemo(
    () => new Map((currentState?.people ?? []).map((person) => [person.user_id, person])),
    [currentState?.people],
  )
  const assignedUserIds = new Set((currentState?.members ?? []).map((member) => member.user_id))
  const unassignedPeople = (currentState?.people ?? []).filter(
    (person) => !assignedUserIds.has(person.user_id),
  )
  const canAssignTeamLeader =
    currentState?.canManageAll || actorProjectRole === 'owner'
  const canManageViewerComments =
    actorProjectRole === 'owner' || actorProjectRole === 'manager'

  async function refreshProject(message?: string) {
    setErrorMessage(null)
    setNotice(message ?? null)
    setRefresh((value) => value + 1)
  }

  async function addMember(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!currentState || !project || !memberId) return
    setIsSaving(true)
    setErrorMessage(null)
    try {
      const { error } = await supabase.from('project_memberships').insert({
        organization_id: currentState.organizationId,
        project_id: project.id,
        user_id: memberId,
        project_role: memberRole,
      })
      if (error) throw error
      setMemberId('')
      setMemberRole('contributor')
      await refreshProject('Project member added.')
    } catch (error: unknown) {
      setErrorMessage(projectErrorMessage(error))
    } finally {
      setIsSaving(false)
    }
  }

  async function saveMemberRole(userId: string, previousRole: ProjectRole) {
    if (!currentState || !project) return
    const nextRole = roleDrafts[userId] ?? previousRole
    if (nextRole === previousRole) return
    setIsSaving(true)
    setErrorMessage(null)
    try {
      const { error } = await supabase
        .from('project_memberships')
        .update({ project_role: nextRole })
        .eq('organization_id', currentState.organizationId)
        .eq('project_id', project.id)
        .eq('user_id', userId)
      if (error) throw error
      setRoleDrafts((value) => {
        const next = { ...value }
        delete next[userId]
        return next
      })
      await refreshProject('Project role updated.')
    } catch (error: unknown) {
      setErrorMessage(projectErrorMessage(error))
    } finally {
      setIsSaving(false)
    }
  }

  async function saveViewerCommentPermission(
    userId: string,
    canComment: boolean,
  ) {
    if (!currentState || !project) return
    setIsSaving(true)
    setErrorMessage(null)
    try {
      await setProjectMemberCommentPermission(
        currentState.organizationId,
        project.id,
        userId,
        canComment,
      )
      await refreshProject(
        canComment
          ? 'Viewer comment access enabled.'
          : 'Viewer comment access disabled.',
      )
    } catch (error: unknown) {
      setErrorMessage(projectErrorMessage(error))
    } finally {
      setIsSaving(false)
    }
  }

  async function removeMember(member: ProjectMemberRecord) {
    if (!currentState || !project) return
    setIsSaving(true)
    setErrorMessage(null)
    try {
      const { error } = await supabase
        .from('project_memberships')
        .delete()
        .eq('organization_id', currentState.organizationId)
        .eq('project_id', project.id)
        .eq('user_id', member.user_id)
      if (error) throw error
      await refreshProject('Project member removed.')
    } catch (error: unknown) {
      setErrorMessage(projectErrorMessage(error))
    } finally {
      setIsSaving(false)
    }
  }

  async function saveManager() {
    if (!currentState || !project) return
    setIsSaving(true)
    setErrorMessage(null)
    try {
      const { error } = await supabase.rpc('set_project_manager', {
        p_organization_id: currentState.organizationId,
        p_project_id: project.id,
        p_user_id: managerChoice || null,
      })
      if (error) throw error
      await refreshProject('Project manager assignment updated.')
    } catch (error: unknown) {
      setErrorMessage(projectErrorMessage(error))
    } finally {
      setIsSaving(false)
    }
  }

  async function saveOwner() {
    if (!currentState || !project || !ownerChoice) return
    setIsSaving(true)
    setErrorMessage(null)
    try {
      const { error } = await supabase.rpc('set_project_owner', {
        p_organization_id: currentState.organizationId,
        p_project_id: project.id,
        p_user_id: ownerChoice,
      })
      if (error) throw error
      await refreshProject('Project ownership transferred.')
    } catch (error: unknown) {
      setErrorMessage(projectErrorMessage(error))
    } finally {
      setIsSaving(false)
    }
  }

  async function setArchived(archive: boolean) {
    if (!currentState || !project) return
    setIsSaving(true)
    setErrorMessage(null)
    try {
      const { error } = await supabase
        .from('projects')
        .update({ status: archive ? 'archived' : 'planned' })
        .eq('organization_id', currentState.organizationId)
        .eq('id', project.id)
      if (error) throw error
      setArchiveConfirmation(false)
      await refreshProject(archive ? 'Project archived.' : 'Project restored to Planning.')
    } catch (error: unknown) {
      setErrorMessage(projectErrorMessage(error))
    } finally {
      setIsSaving(false)
    }
  }

  async function deleteCurrentProject() {
    if (!currentState || !project) return
    setIsSaving(true)
    setErrorMessage(null)
    try {
      await deleteProjectWithAttachments(currentState.organizationId, project.id)
      navigate('/app/projects', { replace: true })
    } catch (error: unknown) {
      setErrorMessage(projectErrorMessage(error))
    } finally {
      setIsSaving(false)
    }
  }

  if (organizationsLoading) return <ProjectLoading />
  if (!organizations.length) return <Navigate to="/onboarding" replace />
  if (!selectedOrganization) return <Navigate to="/organizations" replace />
  if (!currentState) return <ProjectLoading />
  if (currentState.error || !project) {
    return (
      <main className="dashboard-content management-page">
        {currentState.error ? (
          <ProjectError>{currentState.error}</ProjectError>
        ) : (
          <div className="management-empty">
            <BriefcaseBusiness size={25} aria-hidden="true" />
            <h1>Project not found</h1>
            <p>This project is not available in the selected organization.</p>
            <Link className="button-secondary" to="/app/projects">Back to projects</Link>
          </div>
        )}
      </main>
    )
  }

  const department = currentState.departments.find(
    (item) => item.id === project.department_id,
  )
  const ownerPerson = currentOwner
    ? memberByUser.get(currentOwner.user_id)
    : undefined
  const managerPerson = currentManager
    ? memberByUser.get(currentManager.user_id)
    : ownerPerson
  const showArchiveControl = currentState.canEdit

  return (
    <main className="dashboard-content management-page project-page">
      <Link className="management-back-link" to="/app/projects">
        <ArrowLeft size={15} aria-hidden="true" />
        Projects
      </Link>

      {errorMessage && <ProjectError>{errorMessage}</ProjectError>}
      {notice && <div className="project-success" role="status"><Check size={15} />{notice}</div>}

      <header className="project-detail-header">
        <div className="project-detail-heading">
          <span className="project-card-icon"><BriefcaseBusiness size={20} aria-hidden="true" /></span>
          <div>
            <span className="dashboard-kicker">PROJECT OVERVIEW</span>
            <h1>{project.name}</h1>
            <p>{project.description || 'No project description provided.'}</p>
          </div>
        </div>
        <div className="project-detail-actions">
          <ProjectStatusPill status={project.status} />
          {currentState.canEdit && (
            <Link className="button-secondary" to={`/app/projects/${project.id}/edit`}>Edit project</Link>
          )}
          {showArchiveControl && (
            <button
              className="button-secondary"
              type="button"
              onClick={() => setArchiveConfirmation(true)}
            >
              <Archive size={15} aria-hidden="true" />
              {project.status === 'archived' ? 'Restore' : 'Archive'}
            </button>
          )}
          {showArchiveControl && (
            <button
              className="management-danger-button"
              type="button"
              onClick={() => setDeleteConfirmation(true)}
            >
              <Trash2 size={15} aria-hidden="true" />
              Delete project
            </button>
          )}
        </div>
      </header>

      <section className="project-detail-grid">
        <article className="project-overview-panel">
          <div className="project-overview-progress">
            <div>
              <span className="panel-eyebrow">TASK-BASED PROGRESS</span>
              <strong>{currentState.progress.progress}%</strong>
              <small>
                {currentState.progress.total_tasks
                  ? `${currentState.progress.completed_tasks} completed of ${currentState.progress.total_tasks} eligible tasks`
                  : 'No eligible tasks yet'}
              </small>
            </div>
            <div className="project-overview-ring" aria-hidden="true">
              <span>{currentState.progress.progress}%</span>
            </div>
          </div>
          <div className="progress-track project-detail-track">
            <span style={{ width: `${currentState.progress.progress}%` }} />
          </div>
          <dl className="project-facts">
            <div>
              <dt>Priority</dt>
              <dd><span className={`project-priority project-priority-${project.priority}`}>{displayPriority(project.priority)}</span></dd>
            </div>
            <div>
              <dt>Department</dt>
              <dd>{department?.name ?? 'Not assigned'}</dd>
            </div>
            <div>
              <dt>Start date</dt>
              <dd>{project.starts_on ? new Date(`${project.starts_on}T00:00:00`).toLocaleDateString() : 'Not set'}</dd>
            </div>
            <div>
              <dt>Deadline</dt>
              <dd>{project.ends_on ? new Date(`${project.ends_on}T00:00:00`).toLocaleDateString() : 'Not set'}</dd>
            </div>
            {project.archived_at && (
              <div>
                <dt>Archived</dt>
                <dd>{new Date(project.archived_at).toLocaleDateString()}</dd>
              </div>
            )}
          </dl>
        </article>

        <article className="project-people-panel">
          <div className="panel-heading">
            <div>
              <span className="panel-eyebrow">RESPONSIBILITY</span>
              <h2>Project leadership</h2>
            </div>
          </div>
          <div className="project-lead-row">
            <span className="management-avatar"><UsersRound size={17} /></span>
            <span><small>Project owner</small><strong>{ownerPerson ? personLabel(ownerPerson) : 'Not assigned'}</strong></span>
          </div>
          <div className="project-lead-row">
            <span className="management-avatar"><UsersRound size={17} /></span>
            <span><small>Project manager</small><strong>{managerPerson ? personLabel(managerPerson) : 'Not assigned'}</strong></span>
          </div>
          {canAssignManager && (
            <div className="project-inline-assignment">
              <label htmlFor="detail-project-manager">Assign project manager</label>
              <div>
                <select
                  id="detail-project-manager"
                  value={managerChoice}
                  onChange={(event) => setManagerChoice(event.target.value)}
                >
                  <option value="">Use project owner</option>
                  {currentState.people.map((person) => (
                    <option key={person.user_id} value={person.user_id}>
                      {personLabel(person)} · {person.role_key.replace('_', ' ')}
                    </option>
                  ))}
                </select>
                <button className="button-secondary" type="button" disabled={isSaving} onClick={() => void saveManager()}>
                  Save
                </button>
              </div>
            </div>
          )}
          {currentState.canManageOrganization && (
            <div className="project-inline-assignment">
              <label htmlFor="detail-project-owner">Transfer project ownership</label>
              <div>
                <select
                  id="detail-project-owner"
                  value={ownerChoice}
                  onChange={(event) => setOwnerChoice(event.target.value)}
                >
                  <option value="">Select an organization member</option>
                  {currentState.people.map((person) => (
                    <option key={person.user_id} value={person.user_id}>
                      {personLabel(person)}
                    </option>
                  ))}
                </select>
                <button className="button-secondary" type="button" disabled={isSaving || !ownerChoice || ownerChoice === currentOwner?.user_id} onClick={() => void saveOwner()}>
                  Transfer
                </button>
              </div>
              <small>Only the organization owner can transfer project ownership.</small>
            </div>
          )}
        </article>
      </section>

      <section className="management-panel project-tasks-panel">
        <div className="panel-heading">
          <div>
            <span className="panel-eyebrow">PROJECT WORK</span>
            <h2>Tasks</h2>
          </div>
          <div className="project-task-toolbar">
            {currentTaskState && (
              <span className="management-count">
                {currentTaskState.count}{' '}
                {currentTaskState.count === 1 ? 'task' : 'tasks'}
              </span>
            )}
            <label className="management-filter">
              <span className="sr-only">Filter project tasks by status</span>
              <select
                value={taskStatusFilter}
                onChange={(event) => {
                  setTaskStatusFilter(event.target.value as TaskStatus | 'all')
                  setTaskPage(0)
                }}
              >
                <option value="all">All statuses</option>
                {taskStatusValues.map((status) => (
                  <option key={status} value={status}>
                    {taskStatusLabels[status]}
                  </option>
                ))}
              </select>
              <ChevronDown size={15} aria-hidden="true" />
            </label>
            {currentState?.canManageTasks && (
              <button
                className="management-add-button primary-button"
                type="button"
                onClick={() => { setShowCreateTask(true); setTaskCreateError(null) }}
              >
                <Plus size={14} aria-hidden="true" /> Add task
              </button>
            )}
          </div>
        </div>

        {/* Quick create task form */}
        {showCreateTask && (
          <form
            className="task-quick-create"
            onSubmit={async (e) => {
              e.preventDefault()
              if (!currentState || !project || !newTaskTitle.trim()) return
              setTaskCreateSaving(true)
              setTaskCreateError(null)
              try {
                await createTask({
                  organization_id: currentState.organizationId,
                  project_id: project.id,
                  title: newTaskTitle,
                })
                setNewTaskTitle('')
                setShowCreateTask(false)
                await refreshProject()
              } catch (err: unknown) {
                setTaskCreateError(taskErrorMessage(err))
              } finally {
                setTaskCreateSaving(false)
              }
            }}
          >
            <input
              type="text"
              placeholder="Task title…"
              value={newTaskTitle}
              maxLength={240}
              onChange={(e) => setNewTaskTitle(e.target.value)}
              autoFocus
              aria-label="New task title"
              required
            />
            <div className="task-quick-create-actions">
              <button className="button-secondary" type="button" disabled={taskCreateSaving} onClick={() => { setShowCreateTask(false); setNewTaskTitle(''); setTaskCreateError(null) }}>Cancel</button>
              <button className="primary-button management-add-button" type="submit" disabled={taskCreateSaving || !newTaskTitle.trim()}>
                {taskCreateSaving ? 'Creating…' : 'Create task'}
              </button>
            </div>
            {taskCreateError && <p className="task-create-error" role="alert">{taskCreateError}</p>}
          </form>
        )}

        {currentTaskState?.error ? (
          <ProjectError>{currentTaskState.error}</ProjectError>
        ) : currentTaskState ? (
          currentTaskState.tasks.length ? (
            <div className="project-task-list">
              {currentTaskState.tasks.map((task) => {
                const assignee = task.assignee_user_id
                  ? memberByUser.get(task.assignee_user_id)
                  : null
                return (
                  <article
                    className="project-task-row project-task-row-clickable"
                    key={task.id}
                    role="button"
                    tabIndex={0}
                    aria-label={`Open task: ${task.title}`}
                    onClick={() => openTask(task.id)}
                    onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); openTask(task.id) } }}
                  >
                    <div className="project-task-main">
                      <strong>{task.title}</strong>
                      <div className="project-task-badges">
                        <span
                          className={`project-task-status project-task-status-${task.status}`}
                        >
                          {taskStatusLabels[task.status]}
                        </span>
                        <span
                          className={`project-priority project-priority-${task.priority}`}
                        >
                          {displayPriority(task.priority)}
                        </span>
                      </div>
                    </div>
                    <span className="project-task-meta">
                      <UsersRound size={14} aria-hidden="true" />
                      {task.assignee_user_id
                        ? assignee
                          ? personLabel(assignee)
                          : `Member ${task.assignee_user_id.slice(0, 8)}`
                        : 'Unassigned'}
                    </span>
                    <span className="project-task-meta">
                      <CalendarDays size={14} aria-hidden="true" />
                      {task.due_at
                        ? new Date(task.due_at).toLocaleDateString()
                        : 'No due date'}
                    </span>
                  </article>
                )
              })}
            </div>
          ) : (
            <div className="management-empty management-empty-compact">
              <Check size={22} aria-hidden="true" />
              <h2>
                {taskStatusFilter === 'all'
                  ? 'No tasks in this project yet'
                  : `No ${taskStatusLabels[taskStatusFilter].toLowerCase()} tasks`}
              </h2>
              <p>
                {taskStatusFilter === 'all'
                  ? 'Tasks created for this project will appear here.'
                  : 'Choose another status to see matching project tasks.'}
              </p>
            </div>
          )
        ) : (
          <div className="management-state management-state-compact" aria-live="polite">
            <span className="loading-spinner" aria-hidden="true" />
            <p>Loading project tasks…</p>
          </div>
        )}

        {currentTaskState &&
          !currentTaskState.error &&
          currentTaskState.count > projectTaskPageSize && (
            <div className="management-pagination">
              <button
                className="button-secondary"
                type="button"
                disabled={taskPage === 0}
                onClick={() => setTaskPage((value) => Math.max(0, value - 1))}
              >
                Previous
              </button>
              <span>
                Page {taskPage + 1} of {projectTaskPageCount}
              </span>
              <button
                className="button-secondary"
                type="button"
                disabled={taskPage + 1 >= projectTaskPageCount}
                onClick={() =>
                  setTaskPage((value) =>
                    Math.min(projectTaskPageCount - 1, value + 1),
                  )
                }
              >
                Next
              </button>
            </div>
          )}
      </section>

      <section className="management-panel project-team-panel">
        <div className="panel-heading">
          <div>
            <span className="panel-eyebrow">COLLABORATION</span>
            <h2>Project team</h2>
          </div>
          <span className="management-count">
            {currentState.members.length} {currentState.members.length === 1 ? 'member' : 'members'}
          </span>
        </div>

        {canManageTeam && unassignedPeople.length > 0 && (
          <form className="project-team-add" onSubmit={(event) => void addMember(event)}>
            <label className="form-field">
              <span>Add organization member</span>
              <select value={memberId} onChange={(event) => setMemberId(event.target.value)} required>
                <option value="">Select a member</option>
                {unassignedPeople.map((person) => (
                  <option key={person.user_id} value={person.user_id}>
                    {personLabel(person)} · {person.role_key.replace('_', ' ')}
                  </option>
                ))}
              </select>
            </label>
            <label className="form-field">
              <span>Project role</span>
              <select
                value={memberRole}
                onChange={(event) => setMemberRole(event.target.value as typeof memberRole)}
              >
                {canAssignTeamLeader &&
                  memberByUser.get(memberId)?.role_key === 'team_leader' && (
                    <option value="team_leader">Team leader</option>
                  )}
                <option value="contributor">Contributor</option>
                <option value="viewer">Viewer</option>
              </select>
            </label>
            <button className="primary-button management-add-button" type="submit" disabled={isSaving || !memberId}>
              <Plus size={15} aria-hidden="true" /> Add member
            </button>
          </form>
        )}

        {currentState.members.length ? (
          <div className="project-team-list">
            {currentState.members.map((member) => {
              const person = memberByUser.get(member.user_id)
              const canChange =
                canManageTeam &&
                member.project_role !== 'owner' &&
                member.project_role !== 'manager' &&
                (currentState.canManageAll ||
                  actorProjectRole === 'owner' ||
                  ['contributor', 'viewer'].includes(member.project_role))
              const currentDraft = roleDrafts[member.user_id] ?? member.project_role
              const canRemove =
                member.project_role !== 'owner' &&
                (currentState.canManageAll ||
                  actorProjectRole === 'owner' ||
                  (canManageTeam &&
                    ['contributor', 'viewer'].includes(member.project_role)))
              return (
                <div className="project-team-row" key={member.user_id}>
                  <span className="management-avatar">
                    {(person?.display_name || member.user_id).slice(0, 1).toUpperCase()}
                  </span>
                  <span className="project-team-person">
                    <strong>{person ? personLabel(person) : `Member ${member.user_id.slice(0, 8)}`}</strong>
                    <small>{person?.role_key === 'member' ? 'Employee' : person?.role_key.replace('_', ' ')}</small>
                  </span>
                  {canChange ? (
                    <div className="project-team-role-control">
                      <select
                        value={currentDraft}
                        onChange={(event) =>
                          setRoleDrafts((value) => ({
                            ...value,
                            [member.user_id]: event.target.value as ProjectRole,
                          }))
                        }
                        aria-label={`Project role for ${person ? personLabel(person) : member.user_id}`}
                      >
                        {canAssignTeamLeader &&
                          person?.role_key === 'team_leader' && (
                            <option value="team_leader">Team leader</option>
                          )}
                        <option value="contributor">Contributor</option>
                        <option value="viewer">Viewer</option>
                        {member.project_role === 'lead' && (
                          <option value="lead">Legacy lead</option>
                        )}
                      </select>
                      <button
                        className="button-secondary"
                        type="button"
                        disabled={isSaving || currentDraft === member.project_role}
                        onClick={() => void saveMemberRole(member.user_id, member.project_role)}
                      >
                        Save
                      </button>
                    </div>
                  ) : (
                    <span className="project-member-role">{displayRole(member.project_role)}</span>
                  )}
                  {canRemove && (
                      <button
                        className="project-member-remove"
                        type="button"
                        disabled={isSaving}
                        onClick={() => void removeMember(member)}
                      >
                        Remove
                      </button>
                    )}
                  {member.project_role === 'viewer' &&
                    canManageViewerComments && (
                      <label className="project-comment-access">
                        <input
                          type="checkbox"
                          checked={member.can_comment}
                          disabled={isSaving}
                          aria-label={`Allow comments for ${person ? personLabel(person) : member.user_id}`}
                          onChange={(event) =>
                            void saveViewerCommentPermission(
                              member.user_id,
                              event.target.checked,
                            )
                          }
                        />
                        <span>Allow comments</span>
                      </label>
                    )}
                </div>
              )
            })}
          </div>
        ) : (
          <div className="management-empty management-empty-compact">
            <UsersRound size={22} aria-hidden="true" />
            <h2>No project team assigned</h2>
            <p>Organization members added to this project will appear here.</p>
          </div>
        )}
        {!canManageTeam && (
          <p className="project-security-note">
            Team assignments are restricted by your organization and project role.
          </p>
        )}
      </section>

      {archiveConfirmation && (
        <div className="project-dialog-backdrop" role="presentation">
          <section className="project-confirm-dialog" role="dialog" aria-modal="true" aria-labelledby="archive-title">
            <span className="project-dialog-icon"><Archive size={19} /></span>
            <h2 id="archive-title">{project.status === 'archived' ? 'Restore this project?' : 'Archive this project?'}</h2>
            <p>
              {project.status === 'archived'
                ? 'The project will return to Planning. Its team and task history will remain intact.'
                : 'The project will be removed from the active lifecycle list. Its team and task history will remain intact.'}
            </p>
            <div className="management-form-actions">
              <button className="button-secondary" type="button" onClick={() => setArchiveConfirmation(false)}>Cancel</button>
              <button
                className="primary-button management-add-button"
                type="button"
                disabled={isSaving}
                onClick={() => void setArchived(project.status !== 'archived')}
              >
                {isSaving ? 'Saving…' : project.status === 'archived' ? 'Restore project' : 'Archive project'}
              </button>
            </div>
          </section>
        </div>
      )}

      {deleteConfirmation && (
        <div className="project-dialog-backdrop" role="presentation">
          <section className="project-confirm-dialog" role="dialog" aria-modal="true" aria-labelledby="delete-project-title">
            <span className="project-dialog-icon"><Trash2 size={19} /></span>
            <h2 id="delete-project-title">Delete this project?</h2>
            <p>
              This permanently deletes the project, its tasks, comments, and task attachments.
              Attachment files are removed from private storage before the project is deleted.
            </p>
            <div className="management-form-actions">
              <button className="button-secondary" type="button" disabled={isSaving} onClick={() => setDeleteConfirmation(false)}>Cancel</button>
              <button
                className="management-danger-button"
                type="button"
                disabled={isSaving}
                onClick={() => void deleteCurrentProject()}
              >
                {isSaving ? 'Deleting…' : 'Delete project'}
              </button>
            </div>
          </section>
        </div>
      )}

      {/* Task detail drawer */}
      {openTaskId && currentState && (
        <TaskDetailDrawer
          key={openTaskId}
          organizationId={currentState.organizationId}
          projectId={project.id}
          taskId={openTaskId}
          allProjectTasks={currentTaskState?.tasks ?? []}
          people={currentState.people}
          canManage={Boolean(currentState.canManageTasks)}
          canComment={
            Boolean(
              currentState.canReadTasks &&
                (currentState.canManageTasks ||
                  (actorProjectRole !== undefined &&
                    actorProjectRole !== 'viewer') ||
                  (actorMembership?.project_role === 'viewer' &&
                    actorMembership.can_comment)))
          }
          isViewer={actorProjectRole === 'viewer'}
          isAssignee={
            (currentTaskState?.tasks ?? []).find((t) => t.id === openTaskId)?.assignee_user_id === session?.user.id
          }
          onClose={closeTask}
          onMutated={() => void refreshProject()}
        />
      )}
    </main>
  )
}
