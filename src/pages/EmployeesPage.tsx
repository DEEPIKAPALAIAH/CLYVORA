import { useEffect, useMemo, useState, type FormEvent } from 'react'
import {
  ArrowLeft,
  ArrowRight,
  BriefcaseBusiness,
  CalendarDays,
  Mail,
  Plus,
  Search,
  UsersRound,
} from 'lucide-react'
import { Link, Navigate, useNavigate, useParams } from 'react-router-dom'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import {
  createEmployeeSavePayload,
  emptyEmployeeDraft,
  employeeFormSchema,
  getAvailableManagers,
  getEmployeeApplicationRole,
  getEmployeeRelationshipErrors,
  organizationRoleKeys,
  type EmployeeApplicationRole,
  type EmployeeDraft,
  type EmployeeFormData,
  type OrganizationRoleKey,
} from '../lib/employeeManagement'
import {
  employmentStatuses,
  getManagementErrorMessage,
  hasOrganizationPermission,
  loadDepartments,
  loadEmployees,
  type DepartmentRecord,
  type EmployeeRecord,
  type EmploymentStatus,
} from '../lib/organizationManagement'
import { supabase } from '../lib/supabase'

const organizationQueryPageSize = 500

function fieldErrorsFrom(error: z.ZodError) {
  return error.issues.reduce<Record<string, string>>((errors, issue) => {
    const field = issue.path[0]
    if (typeof field === 'string' && !errors[field]) {
      errors[field] = issue.message
    }
    return errors
  }, {})
}

function databaseErrorMessage(error: unknown) {
  const message =
    typeof error === 'object' &&
    error !== null &&
    'message' in error &&
    typeof error.message === 'string'
      ? error.message
      : null
  if (
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    error.code === '23505'
  ) {
    if (message && /already linked|more than one employee record/i.test(message)) {
      return message
    }
    return 'That employee number or work email is already used in this organization.'
  }
  if (
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    error.code === '23503'
  ) {
    return 'Choose a department and manager from this organization.'
  }
  if (
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    error.code === '23514' &&
    message
  ) {
    return message
  }
  return getManagementErrorMessage(error)
}

function employeeName(employee: Pick<EmployeeRecord, 'first_name' | 'last_name'>) {
  return `${employee.first_name} ${employee.last_name}`
}

function statusLabel(status: EmploymentStatus) {
  return status === 'on_leave'
    ? 'On leave'
    : status.charAt(0).toUpperCase() + status.slice(1)
}

const roleLabels: Record<OrganizationRoleKey, string> = {
  owner: 'Owner',
  admin: 'Admin',
  manager: 'Manager',
  team_leader: 'Team Leader',
  member: 'Employee',
}

const roleAccessDescriptions: Record<OrganizationRoleKey, string> = {
  owner: 'Full organization access, including membership and role administration.',
  admin: 'Organization access granted by the Owner; membership and role administration remain Owner-only.',
  manager: 'Manager permissions, including assigned-department access where configured.',
  team_leader: 'Team and project access granted by organization permissions.',
  member: 'Employee access to organization features granted to members.',
}

function roleLabel(role: EmployeeApplicationRole) {
  if (role === 'unlinked') return 'No linked account'
  if (role === 'unavailable') return 'Role unavailable'
  return roleLabels[role]
}

const employeeInvitationSchema = z.object({
  invited_email: z.string().email(),
  status: z.enum(['pending', 'accepted', 'revoked', 'expired']),
  created_at: z.string(),
  expires_at: z.string(),
})

type EmployeeInvitation = z.infer<typeof employeeInvitationSchema>

async function loadEmployeeInvitationStatuses(organizationId: string) {
  const canManageMemberships = await hasOrganizationPermission(
    organizationId,
    'memberships:manage',
  )
  if (!canManageMemberships) return null

  const statuses: Record<string, EmployeeInvitation> = {}
  for (let from = 0; ; from += organizationQueryPageSize) {
    const { data, error } = await supabase
      .from('organization_invitations')
      .select('invited_email, status, created_at, expires_at')
      .eq('organization_id', organizationId)
      .order('created_at', { ascending: false })
      .order('id', { ascending: false })
      .range(from, from + organizationQueryPageSize - 1)
    if (error) throw error

    const parsed = z.array(employeeInvitationSchema).safeParse(data ?? [])
    if (!parsed.success) {
      throw new Error('Employee invitation data did not match the expected format.')
    }

    for (const invitation of parsed.data) {
      const email = invitation.invited_email.trim().toLowerCase()
      if (!statuses[email]) statuses[email] = invitation
    }
    if (parsed.data.length < organizationQueryPageSize) return statuses
  }
}

function employeeAccountStatus(
  employee: EmployeeRecord,
  invitationStatuses: Record<string, EmployeeInvitation> | null,
) {
  if (!employee.work_email) {
    return employee.user_id ? 'Linked account' : 'No account or invitation email'
  }
  if (employee.user_id && !invitationStatuses) return 'Linked account'
  if (!invitationStatuses) return 'Invitation status restricted'

  const invitation = invitationStatuses[employee.work_email.trim().toLowerCase()]
  if (employee.user_id) {
    return invitation?.status === 'accepted'
      ? 'Linked account · invitation accepted'
      : 'Linked account'
  }
  if (!invitation) return 'No invitation'
  if (
    invitation.status === 'pending' &&
    new Date(invitation.expires_at).getTime() <= Date.now()
  ) {
    return 'Invitation expired'
  }
  if (invitation.status === 'accepted') return 'Invitation accepted'
  if (invitation.status === 'pending') return 'Invitation pending'
  return `Invitation ${invitation.status}`
}

async function loadApplicationRoles(organizationId: string) {
  const { data: rolesData, error: rolesError } = await supabase
    .from('organization_roles')
    .select('id, role_key')
    .eq('organization_id', organizationId)
  if (rolesError) throw rolesError
  const roles = z.array(z.object({
    id: z.string().uuid(),
    role_key: z.enum(organizationRoleKeys),
  })).safeParse(rolesData ?? [])
  if (!roles.success) {
    throw new Error('Organization role data did not match the expected format.')
  }

  const memberships: { user_id: string; role_id: string }[] = []
  for (let from = 0; ; from += organizationQueryPageSize) {
    const { data, error } = await supabase
      .from('organization_memberships')
      .select('user_id, role_id')
      .eq('organization_id', organizationId)
      .order('user_id', { ascending: true })
      .range(from, from + organizationQueryPageSize - 1)
    if (error) throw error

    const parsed = z.array(z.object({
      user_id: z.string().uuid(),
      role_id: z.string().uuid(),
    })).safeParse(data ?? [])
    if (!parsed.success) {
      throw new Error('Organization role data did not match the expected format.')
    }
    memberships.push(...parsed.data)
    if (parsed.data.length < organizationQueryPageSize) break
  }

  const roleKeysById = new Map(roles.data.map((role) => [role.id, role.role_key]))
  const roleByUserId: Record<string, OrganizationRoleKey> = {}
  for (const membership of memberships) {
    const role = roleKeysById.get(membership.role_id)
    if (role) roleByUserId[membership.user_id] = role
  }
  return roleByUserId
}

function ManagementLoading() {
  return (
    <main className="dashboard-content management-state" aria-live="polite">
      <span className="loading-spinner" aria-hidden="true" />
      <p>Loading employee records…</p>
    </main>
  )
}

function ManagementError({ children }: { children: string }) {
  return (
    <div className="dashboard-error" role="alert">
      {children}
    </div>
  )
}

async function canManageEmployeeRecords(
  organizationId: string,
  departments: DepartmentRecord[],
): Promise<boolean> {
  const [canManageAll, canManageAssigned] = await Promise.all([
    hasOrganizationPermission(organizationId, 'employees:manage'),
    hasOrganizationPermission(organizationId, 'employees:manage_assigned'),
  ])
  return canManageAll || (canManageAssigned && departments.length > 0)
}

export function EmployeesPage() {
  const {
    organizations,
    selectedOrganization,
    isLoading: organizationsLoading,
  } = useOrganizationAccess()
  const [state, setState] = useState<{
    organizationId: string
    employees: EmployeeRecord[]
    departments: DepartmentRecord[]
    applicationRoles: Record<string, OrganizationRoleKey>
    invitationStatuses: Record<string, EmployeeInvitation> | null
    canManage: boolean
    error: string | null
  } | null>(null)
  const [search, setSearch] = useState('')
  const [departmentFilter, setDepartmentFilter] = useState('all')
  const [managerFilter, setManagerFilter] = useState('all')
  const [statusFilter, setStatusFilter] = useState('all')
  const [roleFilter, setRoleFilter] = useState('all')
  const [page, setPage] = useState(1)
  const pageSize = 25

  useEffect(() => {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return

    let active = true
    async function loadPage(targetOrganizationId: string) {
      try {
        const [
          employees,
          departments,
          applicationRoles,
          invitationStatuses,
        ] = await Promise.all([
          loadEmployees(targetOrganizationId),
          loadDepartments(targetOrganizationId),
          loadApplicationRoles(targetOrganizationId),
          loadEmployeeInvitationStatuses(targetOrganizationId),
        ])
        const canManage = await canManageEmployeeRecords(
          targetOrganizationId,
          departments,
        )
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            employees,
            departments,
            applicationRoles,
            invitationStatuses,
            canManage,
            error: null,
          })
        }
      } catch (error: unknown) {
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            employees: [],
            departments: [],
            applicationRoles: {},
            invitationStatuses: null,
            canManage: false,
            error: getManagementErrorMessage(error),
          })
        }
      }
    }

    void loadPage(organizationId)
    return () => {
      active = false
    }
  }, [selectedOrganization?.id])

  const currentState =
    state?.organizationId === selectedOrganization?.id ? state : null
  const departmentNames = useMemo(
    () =>
      new Map(
        (currentState?.departments ?? []).map((department) => [
          department.id,
          department.name,
        ]),
      ),
    [currentState?.departments],
  )
  const employeeNames = useMemo(
    () =>
      new Map(
        (currentState?.employees ?? []).map((employee) => [
          employee.id,
          employeeName(employee),
        ]),
      ),
    [currentState?.employees],
  )
  const managerIds = useMemo(
    () =>
      new Set(
        (currentState?.employees ?? [])
          .map((employee) => employee.manager_employee_id)
          .filter((employeeId): employeeId is string => Boolean(employeeId)),
      ),
    [currentState?.employees],
  )
  const directoryManagers = useMemo(
    () =>
      (currentState?.employees ?? []).filter((employee) =>
        managerIds.has(employee.id),
      ),
    [currentState?.employees, managerIds],
  )
  const filteredEmployees = useMemo(() => {
    const query = search.trim().toLocaleLowerCase()
    return (currentState?.employees ?? []).filter((employee) => {
      const matchesSearch =
        !query ||
        [
          employee.first_name,
          employee.last_name,
          employeeName(employee),
          employee.employee_number,
          employee.work_email ?? '',
          employee.manager_employee_id
            ? employeeNames.get(employee.manager_employee_id) ?? ''
            : '',
        ].some((value) => value.toLocaleLowerCase().includes(query))
      const matchesDepartment =
        departmentFilter === 'all' ||
        employee.department_id === departmentFilter
      const matchesManager =
        managerFilter === 'all' ||
        employee.manager_employee_id === managerFilter
      const matchesStatus =
        statusFilter === 'all' ||
        employee.employment_status === statusFilter
      const role = getEmployeeApplicationRole(
        employee.user_id,
        currentState?.applicationRoles ?? {},
      )
      const matchesRole =
        roleFilter === 'all' ||
        (roleFilter === 'unlinked'
          ? role === 'unlinked'
          : role === roleFilter)
      return (
        matchesSearch &&
        matchesDepartment &&
        matchesManager &&
        matchesStatus &&
        matchesRole
      )
    })
  }, [
    currentState,
    departmentFilter,
    employeeNames,
    managerFilter,
    roleFilter,
    search,
    statusFilter,
  ])

  if (organizationsLoading) return <ManagementLoading />
  if (!organizations.length) return <Navigate to="/onboarding" replace />
  if (!selectedOrganization) return <Navigate to="/organizations" replace />
  if (!currentState) return <ManagementLoading />

  const pageCount = Math.max(1, Math.ceil(filteredEmployees.length / pageSize))
  const visibleEmployees = filteredEmployees.slice(
    (page - 1) * pageSize,
    page * pageSize,
  )

  function resetPage() {
    setPage(1)
  }

  return (
    <main className="dashboard-content management-page">
      <header className="management-header">
        <div>
          <span className="dashboard-kicker">PEOPLE</span>
          <h1>Employees</h1>
          <p>Directory records for {selectedOrganization.name}.</p>
        </div>
        {currentState.canManage && (
          <Link className="primary-button management-add-button" to="/app/employees/new">
            <Plus size={17} aria-hidden="true" />
            Add employee
          </Link>
        )}
      </header>

      {currentState.error && (
        <ManagementError>{currentState.error}</ManagementError>
      )}

      <section className="management-panel">
        <div className="management-toolbar">
          <label className="management-search">
            <Search size={17} aria-hidden="true" />
            <span className="sr-only">Search employees</span>
            <input
              type="search"
              placeholder="Search name, employee number or email"
              value={search}
              onChange={(event) => {
                setSearch(event.target.value)
                resetPage()
              }}
            />
          </label>
          <label className="management-filter">
            <span className="sr-only">Filter by department</span>
            <select
              value={departmentFilter}
              onChange={(event) => {
                setDepartmentFilter(event.target.value)
                resetPage()
              }}
            >
              <option value="all">All departments</option>
              {currentState.departments.map((department) => (
                <option key={department.id} value={department.id}>
                  {department.name}
                </option>
              ))}
            </select>
          </label>
          <label className="management-filter">
            <span className="sr-only">Filter by reporting manager</span>
            <select
              value={managerFilter}
              onChange={(event) => {
                setManagerFilter(event.target.value)
                resetPage()
              }}
            >
              <option value="all">All managers</option>
              {directoryManagers.map((employee) => (
                <option key={employee.id} value={employee.id}>
                  {employeeName(employee)}
                </option>
              ))}
            </select>
          </label>
          <label className="management-filter">
            <span className="sr-only">Filter by employment status</span>
            <select
              value={statusFilter}
              onChange={(event) => {
                setStatusFilter(event.target.value)
                resetPage()
              }}
            >
              <option value="all">All statuses</option>
              {employmentStatuses.map((status) => (
                <option key={status} value={status}>
                  {statusLabel(status)}
                </option>
              ))}
            </select>
          </label>
          <label className="management-filter">
            <span className="sr-only">Filter by application role</span>
            <select
              value={roleFilter}
              onChange={(event) => {
                setRoleFilter(event.target.value)
                resetPage()
              }}
            >
              <option value="all">All application roles</option>
              <option value="unlinked">No linked account</option>
              {organizationRoleKeys.map((role) => (
                <option key={role} value={role}>{roleLabels[role]}</option>
              ))}
            </select>
          </label>
        </div>

        {filteredEmployees.length === 0 ? (
          <div className="management-empty">
            <UsersRound size={25} aria-hidden="true" />
            <h2>
              {currentState.employees.length
                ? 'No employees match these filters'
                : 'No employee records yet'}
            </h2>
            <p>
              {currentState.employees.length
                ? 'Try another name, department or status.'
                : 'Employee directory records added to this organization will appear here.'}
            </p>
            {currentState.employees.length > 0 && (
              <button
                className="button-secondary"
                type="button"
                onClick={() => {
                  setSearch('')
                  setDepartmentFilter('all')
                  setManagerFilter('all')
                  setStatusFilter('all')
                  setRoleFilter('all')
                  resetPage()
                }}
              >
                Clear filters
              </button>
            )}
            {!currentState.employees.length && currentState.canManage && (
              <Link className="primary-button management-add-button" to="/app/employees/new">
                <Plus size={16} aria-hidden="true" />
                Add first employee
              </Link>
            )}
          </div>
        ) : (
          <>
            <div className="management-result-count">
              Showing {visibleEmployees.length} of {filteredEmployees.length} employees
            </div>
            <div className="management-table-wrap">
              <table className="management-table">
                <thead>
                  <tr>
                    <th>Employee</th>
                    <th>Employee number</th>
                    <th>Department</th>
                    <th>Manager</th>
                    <th>Application role</th>
                    <th>Account / invitation</th>
                    <th>Status</th>
                    <th aria-label="Actions" />
                  </tr>
                </thead>
                <tbody>
                  {visibleEmployees.map((employee) => (
                    <tr key={employee.id}>
                      <td>
                        <Link
                          className="management-person-link"
                          to={`/app/employees/${employee.id}`}
                        >
                          <span className="management-avatar">
                            {employee.first_name.slice(0, 1).toUpperCase()}
                            {employee.last_name.slice(0, 1).toUpperCase()}
                          </span>
                          <span>
                            <strong>{employeeName(employee)}</strong>
                            <small>{employee.work_email ?? 'No work email'}</small>
                          </span>
                        </Link>
                      </td>
                      <td>{employee.employee_number}</td>
                      <td>
                        {employee.department_id ? (
                          <Link to={`/app/departments/${employee.department_id}`}>
                            {departmentNames.get(employee.department_id) ??
                              'Department'}
                          </Link>
                        ) : (
                          <span className="management-muted">Unassigned</span>
                        )}
                      </td>
                      <td>
                        {employee.manager_employee_id
                          ? employeeNames.get(employee.manager_employee_id) ??
                            'Manager'
                          : <span className="management-muted">Unassigned</span>}
                      </td>
                      <td>
                        <span className={`management-role${employee.user_id ? '' : ' role-unlinked'}`}>
                          {roleLabel(
                            getEmployeeApplicationRole(
                              employee.user_id,
                              currentState.applicationRoles,
                            ),
                          )}
                        </span>
                      </td>
                      <td>
                        <span className="employee-account-status">
                          {employeeAccountStatus(
                            employee,
                            currentState.invitationStatuses,
                          )}
                        </span>
                      </td>
                      <td>
                        <span
                          className={`management-status status-${employee.employment_status}`}
                        >
                          {statusLabel(employee.employment_status)}
                        </span>
                      </td>
                      <td>
                        <Link
                          className="management-row-action"
                          to={`/app/employees/${employee.id}`}
                        >
                          View <ArrowRight size={14} aria-hidden="true" />
                        </Link>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <div className="management-card-list">
              {visibleEmployees.map((employee) => (
                <Link
                  className="employee-directory-card"
                  key={employee.id}
                  to={`/app/employees/${employee.id}`}
                >
                  <span className="management-avatar">
                    {employee.first_name.slice(0, 1).toUpperCase()}
                    {employee.last_name.slice(0, 1).toUpperCase()}
                  </span>
                  <span className="employee-directory-copy">
                    <strong>{employeeName(employee)}</strong>
                    <small>{employee.employee_number}</small>
                    <small>{employee.work_email ?? 'No work email'}</small>
                    <small>
                      {employee.department_id
                        ? departmentNames.get(employee.department_id) ??
                          'Department'
                        : 'Unassigned department'}
                    </small>
                    <small>
                      Application role: {roleLabel(
                        getEmployeeApplicationRole(
                          employee.user_id,
                          currentState.applicationRoles,
                        ),
                      )}
                    </small>
                    <small>
                      Reporting manager: {employee.manager_employee_id
                        ? employeeNames.get(employee.manager_employee_id) ?? 'Unavailable'
                        : 'Unassigned'}
                    </small>
                    <small>
                      {employeeAccountStatus(
                        employee,
                        currentState.invitationStatuses,
                      )}
                    </small>
                  </span>
                  <span
                    className={`management-status status-${employee.employment_status}`}
                  >
                    {statusLabel(employee.employment_status)}
                  </span>
                </Link>
              ))}
            </div>
            {pageCount > 1 && (
              <nav className="management-pagination" aria-label="Employee pages">
                <button
                  className="button-secondary"
                  type="button"
                  disabled={page === 1}
                  onClick={() => setPage((current) => current - 1)}
                >
                  Previous
                </button>
                <span>
                  Page {page} of {pageCount}
                </span>
                <button
                  className="button-secondary"
                  type="button"
                  disabled={page === pageCount}
                  onClick={() => setPage((current) => current + 1)}
                >
                  Next
                </button>
              </nav>
            )}
          </>
        )}
      </section>
    </main>
  )
}

export function EmployeeDetailsPage() {
  const { employeeId } = useParams()
  const {
    organizations,
    selectedOrganization,
    isLoading: organizationsLoading,
  } = useOrganizationAccess()
  const [state, setState] = useState<{
    organizationId: string
    employee: EmployeeRecord | null
    employees: EmployeeRecord[]
    departments: DepartmentRecord[]
    applicationRoles: Record<string, OrganizationRoleKey>
    invitationStatuses: Record<string, EmployeeInvitation> | null
    canManage: boolean
    error: string | null
  } | null>(null)

  useEffect(() => {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return

    let active = true
    async function loadDetails(
      targetOrganizationId: string,
      targetEmployeeId: string | undefined,
    ) {
      try {
        const [
          employees,
          departments,
          applicationRoles,
          invitationStatuses,
        ] = await Promise.all([
          loadEmployees(targetOrganizationId),
          loadDepartments(targetOrganizationId),
          loadApplicationRoles(targetOrganizationId),
          loadEmployeeInvitationStatuses(targetOrganizationId),
        ])
        const canManage = await canManageEmployeeRecords(
          targetOrganizationId,
          departments,
        )
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            employee:
              employees.find((employee) => employee.id === targetEmployeeId) ??
              null,
            employees,
            departments,
            applicationRoles,
            invitationStatuses,
            canManage,
            error: null,
          })
        }
      } catch (error: unknown) {
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            employee: null,
            employees: [],
            departments: [],
            applicationRoles: {},
            invitationStatuses: null,
            canManage: false,
            error: getManagementErrorMessage(error),
          })
        }
      }
    }

    void loadDetails(organizationId, employeeId)
    return () => {
      active = false
    }
  }, [employeeId, selectedOrganization?.id])

  if (organizationsLoading) return <ManagementLoading />
  if (!organizations.length) return <Navigate to="/onboarding" replace />
  if (!selectedOrganization) return <Navigate to="/organizations" replace />
  if (state?.organizationId !== selectedOrganization.id) return <ManagementLoading />
  if (state.error) {
    return (
      <main className="dashboard-content management-page">
        <ManagementError>{state.error}</ManagementError>
      </main>
    )
  }
  if (!state.employee) {
    return (
      <main className="dashboard-content management-page">
        <div className="management-empty">
          <UsersRound size={25} aria-hidden="true" />
          <h1>Employee not found</h1>
          <p>This employee record is not available in the selected organization.</p>
          <Link className="button-secondary" to="/app/employees">
            <ArrowLeft size={15} aria-hidden="true" />
            Back to employees
          </Link>
        </div>
      </main>
    )
  }

  const { employee } = state
  const department = state.departments.find(
    (item) => item.id === employee.department_id,
  )
  const manager = state.employees.find(
    (item) => item.id === employee.manager_employee_id,
  )
  const applicationRole = getEmployeeApplicationRole(
    employee.user_id,
    state.applicationRoles,
  )

  return (
    <main className="dashboard-content management-page">
      <Link className="management-back-link" to="/app/employees">
        <ArrowLeft size={15} aria-hidden="true" />
        Employees
      </Link>
      <header className="employee-profile-header">
        <span className="management-avatar management-avatar-large">
          {employee.first_name.slice(0, 1).toUpperCase()}
          {employee.last_name.slice(0, 1).toUpperCase()}
        </span>
        <div className="employee-profile-heading">
          <span className="dashboard-kicker">EMPLOYEE PROFILE</span>
          <h1>{employeeName(employee)}</h1>
          <span
            className={`management-status status-${employee.employment_status}`}
          >
            {statusLabel(employee.employment_status)}
          </span>
        </div>
        {state.canManage && (
          <Link
            className="button-secondary management-edit-button"
            to={`/app/employees/${employee.id}/edit`}
          >
            Edit employee
          </Link>
        )}
      </header>

      <section className="management-detail-grid">
        <article className="management-panel employee-detail-panel">
          <div className="panel-heading">
            <div>
              <span className="panel-eyebrow">EMPLOYMENT</span>
              <h2>Employee details</h2>
            </div>
          </div>
          <dl className="management-detail-list">
            <div>
              <dt>Employee number</dt>
              <dd>{employee.employee_number}</dd>
            </div>
            <div>
              <dt>Work email</dt>
              <dd>
                {employee.work_email ? (
                  <a href={`mailto:${employee.work_email}`}>
                    <Mail size={15} aria-hidden="true" />
                    {employee.work_email}
                  </a>
                ) : (
                  'Not provided'
                )}
              </dd>
            </div>
            <div>
              <dt>Department</dt>
              <dd>
                {department ? (
                  <Link to={`/app/departments/${department.id}`}>
                    <BriefcaseBusiness size={15} aria-hidden="true" />
                    {department.name}
                  </Link>
                ) : (
                  'Unassigned'
                )}
              </dd>
            </div>
            <div>
              <dt>Manager</dt>
              <dd>
                {manager ? (
                  <Link to={`/app/employees/${manager.id}`}>
                    <UsersRound size={15} aria-hidden="true" />
                    {employeeName(manager)}
                  </Link>
                ) : (
                  'Unassigned'
                )}
              </dd>
            </div>
            <div>
              <dt>Application role</dt>
              <dd>
                <span className={`management-role${applicationRole === 'unlinked' ? ' role-unlinked' : ''}`}>
                  {roleLabel(applicationRole)}
                </span>
                {applicationRole !== 'unlinked' &&
                  applicationRole !== 'unavailable' && (
                  <small className="application-role-description">
                    {roleAccessDescriptions[applicationRole]}
                  </small>
                )}
              </dd>
            </div>
            <div>
              <dt>Account / invitation</dt>
              <dd>
                {employeeAccountStatus(employee, state.invitationStatuses)}
              </dd>
            </div>
            <div>
              <dt>Hire date</dt>
              <dd>
                {employee.hired_on ? (
                  <>
                    <CalendarDays size={15} aria-hidden="true" />
                    {new Date(`${employee.hired_on}T00:00:00`).toLocaleDateString(
                      undefined,
                      { year: 'numeric', month: 'long', day: 'numeric' },
                    )}
                  </>
                ) : (
                  'Not provided'
                )}
              </dd>
            </div>
          </dl>
        </article>
        <aside className="management-panel employee-account-note">
          <span className="panel-eyebrow">DIRECTORY RECORD</span>
          <h2>Employee profile</h2>
          <p>
            {employee.user_id
              ? 'This employee profile is linked to an organization membership. The application role shown above comes from that membership.'
              : 'This directory record must have the invited email and exist before acceptance. The membership role and employee link are applied atomically when the invitation is accepted.'}
          </p>
        </aside>
      </section>
    </main>
  )
}

export function EmployeeFormPage() {
  const { employeeId } = useParams()
  const { session } = useAuth()
  const isEditing = Boolean(employeeId)
  const {
    organizations,
    selectedOrganization,
    isLoading: organizationsLoading,
  } = useOrganizationAccess()
  const navigate = useNavigate()
  const [state, setState] = useState<{
    organizationId: string
    employee: EmployeeRecord | null
    employees: EmployeeRecord[]
    departments: DepartmentRecord[]
    applicationRoles: Record<string, OrganizationRoleKey>
    canManage: boolean
    canManageRoles: boolean
    error: string | null
  } | null>(null)
  const [draft, setDraft] = useState<EmployeeDraft>(emptyEmployeeDraft)
  const [applicationRole, setApplicationRole] = useState<OrganizationRoleKey | ''>('')
  const [fieldErrors, setFieldErrors] = useState<Record<string, string>>({})
  const [formError, setFormError] = useState<string | null>(null)
  const [isSaving, setIsSaving] = useState(false)
  const [pendingTermination, setPendingTermination] =
    useState<EmployeeFormData | null>(null)

  useEffect(() => {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return

    let active = true
    async function loadForm(
      targetOrganizationId: string,
      targetEmployeeId: string | undefined,
    ) {
      try {
        const [employees, departments, applicationRoles] = await Promise.all([
          loadEmployees(targetOrganizationId),
          loadDepartments(targetOrganizationId),
          loadApplicationRoles(targetOrganizationId),
        ])
        const [canManage, canManageRoles] = await Promise.all([
          canManageEmployeeRecords(targetOrganizationId, departments),
          hasOrganizationPermission(targetOrganizationId, 'memberships:manage'),
        ])
        const employee = targetEmployeeId
          ? employees.find((item) => item.id === targetEmployeeId) ?? null
          : null
        if (targetEmployeeId && !employee) {
          throw new Error('This employee record is not available in this organization.')
        }
        if (!active) return

        setState({
          organizationId: targetOrganizationId,
          employee,
          employees,
          departments,
          applicationRoles,
          canManage,
          canManageRoles,
          error: null,
        })
        if (employee) {
          setApplicationRole(
            employee.user_id
              ? applicationRoles[employee.user_id] ?? ''
              : '',
          )
          setDraft({
            employee_number: employee.employee_number,
            first_name: employee.first_name,
            last_name: employee.last_name,
            work_email: employee.work_email ?? '',
            department_id: employee.department_id ?? '',
            manager_employee_id: employee.manager_employee_id ?? '',
            employment_status: employee.employment_status,
            hired_on: employee.hired_on ?? '',
          })
        } else {
          setDraft(emptyEmployeeDraft)
          setApplicationRole('')
        }
      } catch (error: unknown) {
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            employee: null,
            employees: [],
            departments: [],
            applicationRoles: {},
            canManage: false,
            canManageRoles: false,
            error: getManagementErrorMessage(error),
          })
        }
      }
    }

    void loadForm(organizationId, employeeId)
    return () => {
      active = false
    }
  }, [employeeId, selectedOrganization?.id])

  const currentState =
    state?.organizationId === selectedOrganization?.id ? state : null

  async function saveEmployee(values: EmployeeFormData) {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return

    setIsSaving(true)
    setFormError(null)
    const payload = createEmployeeSavePayload(values)

    try {
      let employeeRecordId = employeeId
      if (employeeId) {
        if (values.employment_status === 'terminated') {
          const { error } = await supabase.rpc('terminate_employee', {
            p_organization_id: organizationId,
            p_employee_id: employeeId,
            p_employee_number: values.employee_number,
            p_first_name: values.first_name,
            p_last_name: values.last_name,
            p_work_email: values.work_email,
            p_department_id: values.department_id,
            p_manager_employee_id: values.manager_employee_id,
            p_hired_on: values.hired_on,
          })
          if (error) throw error
        } else {
          const { data, error } = await supabase
            .from('employees')
            .update(payload)
            .eq('organization_id', organizationId)
            .eq('id', employeeId)
            .select('id')
            .maybeSingle()
          if (error) throw error
          if (!data) {
            throw new Error('The employee could not be found or you lack permission to edit it.')
          }
          employeeRecordId = data.id
        }
      } else {
        const { data, error } = await supabase
          .from('employees')
          .insert({ ...payload, organization_id: organizationId })
          .select('id')
          .single()
        if (error) throw error
        employeeRecordId = data.id
      }

      const linkedUserId = currentState?.employee?.user_id
      const currentRole = linkedUserId
        ? currentState?.applicationRoles[linkedUserId] ?? ''
        : ''
      if (
        linkedUserId &&
        values.employment_status !== 'terminated' &&
        applicationRole &&
        applicationRole !== currentRole
      ) {
        const { error: roleError } = await supabase.rpc(
          'set_organization_member_role',
          {
            p_organization_id: organizationId,
            p_user_id: linkedUserId,
            p_role_key: applicationRole,
          },
        )
        if (roleError) {
          throw new Error(
            `Employee details were saved, but the application role could not be updated: ${getManagementErrorMessage(roleError)}`,
          )
        }
      }

      navigate(`/app/employees/${employeeRecordId}`, { replace: true })
    } catch (error: unknown) {
      setFormError(databaseErrorMessage(error))
    } finally {
      setIsSaving(false)
    }
  }

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setFieldErrors({})
    setFormError(null)
    const result = employeeFormSchema.safeParse(draft)
    if (!result.success) {
      setFieldErrors(fieldErrorsFrom(result.error))
      return
    }
    const relationshipErrors = getEmployeeRelationshipErrors(
      result.data,
      currentState?.employees ?? [],
      currentState?.departments ?? [],
      currentState?.employee?.id,
    )
    if (Object.keys(relationshipErrors).length) {
      setFieldErrors(relationshipErrors)
      return
    }

    if (
      result.data.employment_status === 'terminated' &&
      currentState?.employee?.employment_status !== 'terminated'
    ) {
      setPendingTermination(result.data)
      return
    }
    void saveEmployee(result.data)
  }

  if (organizationsLoading) return <ManagementLoading />
  if (!organizations.length) return <Navigate to="/onboarding" replace />
  if (!selectedOrganization) return <Navigate to="/organizations" replace />
  if (!currentState) return <ManagementLoading />
  if (currentState.error) {
    return (
      <main className="dashboard-content management-page">
        <ManagementError>{currentState.error}</ManagementError>
      </main>
    )
  }
  if (!currentState.canManage) {
    return (
      <main className="dashboard-content management-page">
        <ManagementError>
          Your organization role does not allow employee changes.
        </ManagementError>
        <Link className="button-secondary management-back-button" to="/app/employees">
          <ArrowLeft size={15} aria-hidden="true" />
          Back to employees
        </Link>
      </main>
    )
  }
  if (isEditing && !currentState.employee) {
    return (
      <main className="dashboard-content management-page">
        <ManagementError>
          This employee record is not available in this organization.
        </ManagementError>
      </main>
    )
  }

  const availableManagers = getAvailableManagers(
    currentState.employees,
    currentState.employee?.id,
  )
  const linkedUserId = currentState.employee?.user_id ?? null
  const currentApplicationRole = linkedUserId
    ? currentState.applicationRoles[linkedUserId] ?? ''
    : ''
  const canEditApplicationRole =
    Boolean(linkedUserId) &&
    linkedUserId !== session?.user.id &&
    currentState.canManageRoles &&
    currentState.employee?.employment_status !== 'terminated' &&
    currentApplicationRole !== 'owner' &&
    currentApplicationRole !== 'admin'

  return (
    <main className="dashboard-content management-page">
      <Link className="management-back-link" to={isEditing ? `/app/employees/${employeeId}` : '/app/employees'}>
        <ArrowLeft size={15} aria-hidden="true" />
        {isEditing ? 'Employee profile' : 'Employees'}
      </Link>
      <header className="management-header">
        <div>
          <span className="dashboard-kicker">PEOPLE</span>
          <h1>{isEditing ? 'Edit employee' : 'Add employee'}</h1>
          <p>
            {isEditing
              ? 'Update this organization directory record.'
              : 'Create a directory record for this organization.'}
          </p>
        </div>
      </header>

      <form className="management-panel management-form" onSubmit={handleSubmit}>
        {formError && <ManagementError>{formError}</ManagementError>}
        <div className="management-form-grid">
          <div className="form-field">
            <label htmlFor="employee-number">Employee number</label>
            <input
              id="employee-number"
              autoComplete="off"
              maxLength={50}
              required
              value={draft.employee_number}
              aria-invalid={Boolean(fieldErrors.employee_number)}
              onChange={(event) =>
                setDraft((current) => ({
                  ...current,
                  employee_number: event.target.value,
                }))
              }
            />
            {fieldErrors.employee_number && (
              <span className="field-error">{fieldErrors.employee_number}</span>
            )}
          </div>
          <div className="form-field">
            <label htmlFor="employee-first-name">First name</label>
            <input
              id="employee-first-name"
              autoComplete="given-name"
              maxLength={120}
              required
              value={draft.first_name}
              aria-invalid={Boolean(fieldErrors.first_name)}
              onChange={(event) =>
                setDraft((current) => ({
                  ...current,
                  first_name: event.target.value,
                }))
              }
            />
            {fieldErrors.first_name && (
              <span className="field-error">{fieldErrors.first_name}</span>
            )}
          </div>
          <div className="form-field">
            <label htmlFor="employee-last-name">Last name</label>
            <input
              id="employee-last-name"
              autoComplete="family-name"
              maxLength={120}
              required
              value={draft.last_name}
              aria-invalid={Boolean(fieldErrors.last_name)}
              onChange={(event) =>
                setDraft((current) => ({
                  ...current,
                  last_name: event.target.value,
                }))
              }
            />
            {fieldErrors.last_name && (
              <span className="field-error">{fieldErrors.last_name}</span>
            )}
          </div>
          <div className="form-field">
            <label htmlFor="employee-work-email">Work email</label>
            <input
              id="employee-work-email"
              type="email"
              autoComplete="email"
              maxLength={254}
              value={draft.work_email}
              aria-invalid={Boolean(fieldErrors.work_email)}
              onChange={(event) =>
                setDraft((current) => ({
                  ...current,
                  work_email: event.target.value,
                }))
              }
            />
            {fieldErrors.work_email && (
              <span className="field-error">{fieldErrors.work_email}</span>
            )}
            <span className="form-hint">
              Create this record before the invitee accepts, using the same
              email address as the invitation.
            </span>
          </div>
          <div className="form-field">
            <label htmlFor="employee-department">Department</label>
            <select
              id="employee-department"
              value={draft.department_id}
              aria-invalid={Boolean(fieldErrors.department_id)}
              onChange={(event) =>
                setDraft((current) => ({
                  ...current,
                  department_id: event.target.value,
                }))
              }
            >
              <option value="">Unassigned</option>
              {currentState.departments.map((department) => (
                <option key={department.id} value={department.id}>
                  {department.name}
                </option>
              ))}
            </select>
            {!currentState.departments.length && (
              <span className="form-hint">
                No departments are set up for this organization yet.
              </span>
            )}
            {fieldErrors.department_id && (
              <span className="field-error">{fieldErrors.department_id}</span>
            )}
          </div>
          <div className="form-field">
            <label htmlFor="employee-manager">Reporting manager</label>
            <select
              id="employee-manager"
              value={draft.manager_employee_id}
              aria-invalid={Boolean(fieldErrors.manager_employee_id)}
              onChange={(event) =>
                setDraft((current) => ({
                  ...current,
                  manager_employee_id: event.target.value,
                }))
              }
            >
              <option value="">Unassigned</option>
              {availableManagers.map((employee) => (
                <option key={employee.id} value={employee.id}>
                  {employeeName(employee)} · {employee.employee_number}
                </option>
              ))}
            </select>
            {fieldErrors.manager_employee_id && (
              <span className="field-error">{fieldErrors.manager_employee_id}</span>
            )}
            <span className="form-hint">
              Reporting relationship only. Choose an active or on-leave employee
              in this organization; application access is controlled separately.
            </span>
            {!availableManagers.length && (
              <span className="form-hint">
                No eligible employees are available as managers yet.
              </span>
            )}
          </div>
          <div className="form-field application-role-field">
            <label htmlFor="employee-application-role">
              Application role (organization access)
            </label>
            {linkedUserId ? (
              <select
                id="employee-application-role"
                value={applicationRole}
                disabled={!canEditApplicationRole}
                onChange={(event) =>
                  setApplicationRole(event.target.value as OrganizationRoleKey)
                }
              >
                {!applicationRole && (
                  <option value="">No application role</option>
                )}
                {applicationRole && !canEditApplicationRole && (
                  <option value={applicationRole}>
                    {roleLabel(applicationRole)}
                  </option>
                )}
                {canEditApplicationRole && (
                  <>
                    <option value="member">Employee</option>
                    <option value="team_leader">Team Leader</option>
                    <option value="manager">Manager</option>
                  </>
                )}
              </select>
            ) : (
              <div className="form-readonly-value">
                No linked organization account
              </div>
            )}
            <span className="form-hint">
              {linkedUserId
                ? currentState.canManageRoles
                  ? linkedUserId === session?.user.id
                    ? 'You cannot change your own organization role.'
                    : currentApplicationRole === 'owner'
                    ? 'Owner access cannot be assigned here; use the confirmed ownership-transfer workflow.'
                    : currentApplicationRole === 'admin'
                      ? 'Admin is an existing elevated role and cannot be changed from this employee form.'
                      : currentApplicationRole
                        ? roleAccessDescriptions[currentApplicationRole]
                        : 'This account has no organization role available to display.'
                  : 'Only an Owner can change organization roles. Access follows organization permission settings.'
                : 'The role comes from organization membership. The employee links to it when the invitation is accepted, provided this matching record already exists.'}
            </span>
          </div>
          <div className="form-field">
            <label htmlFor="employee-status">Employment status</label>
            <select
              id="employee-status"
              value={draft.employment_status}
              onChange={(event) =>
                setDraft((current) => ({
                  ...current,
                  employment_status: event.target.value as EmploymentStatus,
                }))
              }
            >
              {employmentStatuses.map((status) => (
                <option key={status} value={status}>
                  {statusLabel(status)}
                </option>
              ))}
            </select>
          </div>
          <div className="form-field">
            <label htmlFor="employee-hired-on">Hire date</label>
            <input
              id="employee-hired-on"
              type="date"
              value={draft.hired_on}
              aria-invalid={Boolean(fieldErrors.hired_on)}
              onChange={(event) =>
                setDraft((current) => ({
                  ...current,
                  hired_on: event.target.value,
                }))
              }
            />
            {fieldErrors.hired_on && (
              <span className="field-error">{fieldErrors.hired_on}</span>
            )}
          </div>
        </div>

        <p className="management-form-note">
          {isEditing && linkedUserId
            ? 'The directory record and application role are saved separately. Role changes are verified by the organization role permission in the database.'
            : 'This creates or updates a directory record only. It does not create an authentication account, organization membership, or login access, and does not send an invitation.'}
        </p>
        <div className="management-form-actions">
          <Link
            className="button-secondary"
            to={isEditing ? `/app/employees/${employeeId}` : '/app/employees'}
          >
            Cancel
          </Link>
          <button className="primary-button" type="submit" disabled={isSaving}>
            {isSaving ? 'Saving…' : isEditing ? 'Save changes' : 'Add employee'}
          </button>
        </div>
      </form>

      {pendingTermination && (
        <div className="management-modal-backdrop">
          <section
            className="management-modal"
            role="alertdialog"
            aria-modal="true"
            aria-labelledby="termination-title"
            aria-describedby="termination-description"
          >
            <span className="dashboard-kicker">CONFIRM STATUS CHANGE</span>
            <h2 id="termination-title">Mark this employee as terminated?</h2>
            <p id="termination-description">
              The directory record will remain. Terminating a linked account
              requires an organization Owner; access and project assignments
              will be revoked, but the account will remain active elsewhere.
            </p>
            <div className="management-form-actions">
              <button
                className="button-secondary"
                type="button"
                onClick={() => setPendingTermination(null)}
                disabled={isSaving}
              >
                Cancel
              </button>
              <button
                className="management-danger-button"
                type="button"
                onClick={() => {
                  const pending = pendingTermination
                  setPendingTermination(null)
                  void saveEmployee(pending)
                }}
                disabled={isSaving}
              >
                Confirm termination
              </button>
            </div>
          </section>
        </div>
      )}
    </main>
  )
}
