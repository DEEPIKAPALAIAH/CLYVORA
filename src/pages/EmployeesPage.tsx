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
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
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

const employeeFormSchema = z.object({
  employee_number: z.string().trim().min(1, 'Enter an employee number.').max(50),
  first_name: z.string().trim().min(1, 'Enter a first name.').max(120),
  last_name: z.string().trim().min(1, 'Enter a last name.').max(120),
  work_email: z
    .string()
    .trim()
    .refine(
      (value) => !value || z.string().email().safeParse(value).success,
      'Enter a valid work email.',
    )
    .transform((value) => value || null),
  department_id: z
    .union([z.literal(''), z.string().uuid()])
    .transform((value) => value || null),
  manager_employee_id: z
    .union([z.literal(''), z.string().uuid()])
    .transform((value) => value || null),
  employment_status: z.enum(employmentStatuses),
  hired_on: z
    .string()
    .refine(
      (value) => !value || /^\d{4}-\d{2}-\d{2}$/.test(value),
      'Enter a valid hire date.',
    )
    .transform((value) => value || null),
})

type EmployeeDraft = {
  employee_number: string
  first_name: string
  last_name: string
  work_email: string
  department_id: string
  manager_employee_id: string
  employment_status: EmploymentStatus
  hired_on: string
}

type EmployeeFormData = z.output<typeof employeeFormSchema>

const emptyDraft: EmployeeDraft = {
  employee_number: '',
  first_name: '',
  last_name: '',
  work_email: '',
  department_id: '',
  manager_employee_id: '',
  employment_status: 'active',
  hired_on: '',
}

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
  if (
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    error.code === '23505'
  ) {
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
    canManage: boolean
    error: string | null
  } | null>(null)
  const [search, setSearch] = useState('')
  const [departmentFilter, setDepartmentFilter] = useState('all')
  const [statusFilter, setStatusFilter] = useState('all')
  const [page, setPage] = useState(1)
  const pageSize = 25

  useEffect(() => {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return

    let active = true
    async function loadPage(targetOrganizationId: string) {
      try {
        const [employees, departments, canManage] = await Promise.all([
          loadEmployees(targetOrganizationId),
          loadDepartments(targetOrganizationId),
          hasOrganizationPermission(targetOrganizationId, 'employees:manage'),
        ])
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            employees,
            departments,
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
        ].some((value) => value.toLocaleLowerCase().includes(query))
      const matchesDepartment =
        departmentFilter === 'all' ||
        employee.department_id === departmentFilter
      const matchesStatus =
        statusFilter === 'all' ||
        employee.employment_status === statusFilter
      return matchesSearch && matchesDepartment && matchesStatus
    })
  }, [currentState?.employees, departmentFilter, search, statusFilter])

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
                  setStatusFilter('all')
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
        const [employees, departments, canManage] = await Promise.all([
          loadEmployees(targetOrganizationId),
          loadDepartments(targetOrganizationId),
          hasOrganizationPermission(targetOrganizationId, 'employees:manage'),
        ])
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            employee:
              employees.find((employee) => employee.id === targetEmployeeId) ??
              null,
            employees,
            departments,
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
            This record is part of the organization directory. It does not create
            or invite a login account.
          </p>
        </aside>
      </section>
    </main>
  )
}

export function EmployeeFormPage() {
  const { employeeId } = useParams()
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
    canManage: boolean
    error: string | null
  } | null>(null)
  const [draft, setDraft] = useState<EmployeeDraft>(emptyDraft)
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
        const [employees, departments, canManage] = await Promise.all([
          loadEmployees(targetOrganizationId),
          loadDepartments(targetOrganizationId),
          hasOrganizationPermission(targetOrganizationId, 'employees:manage'),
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
          canManage,
          error: null,
        })
        if (employee) {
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
          setDraft(emptyDraft)
        }
      } catch (error: unknown) {
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            employee: null,
            employees: [],
            departments: [],
            canManage: false,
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
    const payload = {
      employee_number: values.employee_number,
      first_name: values.first_name,
      last_name: values.last_name,
      work_email: values.work_email,
      department_id: values.department_id,
      manager_employee_id: values.manager_employee_id,
      employment_status: values.employment_status,
      hired_on: values.hired_on,
    }

    try {
      let employeeRecordId = employeeId
      if (employeeId) {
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
      } else {
        const { data, error } = await supabase
          .from('employees')
          .insert({ ...payload, organization_id: organizationId })
          .select('id')
          .single()
        if (error) throw error
        employeeRecordId = data.id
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

  const availableManagers = currentState.employees.filter(
    (employee) => employee.id !== employeeId,
  )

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
            {fieldErrors.department_id && (
              <span className="field-error">{fieldErrors.department_id}</span>
            )}
          </div>
          <div className="form-field">
            <label htmlFor="employee-manager">Manager</label>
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
            <span className="form-hint">
              This is the employee reporting relationship, not an application role.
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
          This creates or updates an employee directory record only. It does not
          create an authentication account or send an invitation.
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
              The directory record will remain in the organization and can be
              reactivated later. No login account will be created or removed.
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
