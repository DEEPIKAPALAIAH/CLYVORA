import { useEffect, useMemo, useState, type FormEvent } from 'react'
import {
  ArrowLeft,
  ArrowRight,
  Building2,
  Plus,
  Search,
  UserRoundCog,
  UsersRound,
} from 'lucide-react'
import { Link, Navigate, useNavigate, useParams } from 'react-router-dom'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import {
  getManagementErrorMessage,
  hasOrganizationPermission,
  loadDepartments,
  loadDepartmentEmployeeCounts,
  loadEmployees,
  type DepartmentRecord,
  type EmployeeRecord,
} from '../lib/organizationManagement'
import {
  loadOrganizationProjectPeople,
  projectErrorMessage,
  type ProjectPerson,
} from '../lib/projectManagement'
import { supabase } from '../lib/supabase'

const departmentFormSchema = z.object({
  name: z.string().trim().min(1, 'Enter a department name.').max(120),
  description: z.string().transform((value) => value.trim() || null),
})
const departmentManagerAssignmentSchema = z.object({
  user_id: z.string().uuid(),
})

type DepartmentFormData = z.output<typeof departmentFormSchema>

function ManagementLoading() {
  return (
    <main className="dashboard-content management-state" aria-live="polite">
      <span className="loading-spinner" aria-hidden="true" />
      <p>Loading department records…</p>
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

function DepartmentAvatar({ name }: { name: string }) {
  return (
    <span className="department-avatar">
      <Building2 size={20} aria-hidden="true" />
      <span>{name.slice(0, 1).toUpperCase()}</span>
    </span>
  )
}

export function DepartmentsPage() {
  const {
    organizations,
    selectedOrganization,
    isLoading: organizationsLoading,
  } = useOrganizationAccess()
  const [state, setState] = useState<{
    organizationId: string
    departments: DepartmentRecord[]
    employeeCounts: Record<string, number>
    canManage: boolean
    error: string | null
  } | null>(null)
  const [search, setSearch] = useState('')

  useEffect(() => {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return

    let active = true
    async function loadPage(targetOrganizationId: string) {
      try {
        const [departments, employeeCounts, canManage] = await Promise.all([
          loadDepartments(targetOrganizationId),
          loadDepartmentEmployeeCounts(targetOrganizationId),
          hasOrganizationPermission(targetOrganizationId, 'departments:manage'),
        ])
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            departments,
            employeeCounts,
            canManage,
            error: null,
          })
        }
      } catch (error: unknown) {
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            departments: [],
            employeeCounts: {},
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
  const filteredDepartments = useMemo(() => {
    const query = search.trim().toLocaleLowerCase()
    return (currentState?.departments ?? []).filter(
      (department) =>
        !query ||
        department.name.toLocaleLowerCase().includes(query) ||
        (department.description ?? '').toLocaleLowerCase().includes(query),
    )
  }, [currentState?.departments, search])

  if (organizationsLoading) return <ManagementLoading />
  if (!organizations.length) return <Navigate to="/onboarding" replace />
  if (!selectedOrganization) return <Navigate to="/organizations" replace />
  if (!currentState) return <ManagementLoading />

  return (
    <main className="dashboard-content management-page">
      <header className="management-header">
        <div>
          <span className="dashboard-kicker">PEOPLE</span>
          <h1>Departments</h1>
          <p>Department structure for {selectedOrganization.name}.</p>
        </div>
        {currentState.canManage && (
          <Link className="primary-button management-add-button" to="/app/departments/new">
            <Plus size={17} aria-hidden="true" />
            Add department
          </Link>
        )}
      </header>

      {currentState.error && (
        <ManagementError>{currentState.error}</ManagementError>
      )}

      <section className="management-panel">
        <label className="management-search department-search">
          <Search size={17} aria-hidden="true" />
          <span className="sr-only">Search departments</span>
          <input
            type="search"
            placeholder="Search departments"
            value={search}
            onChange={(event) => setSearch(event.target.value)}
          />
        </label>

        {currentState.error ? null : filteredDepartments.length ? (
          <div className="department-card-grid">
            {filteredDepartments.map((department) => (
              <article className="department-management-card" key={department.id}>
                <Link
                  className="department-card-main"
                  to={`/app/departments/${department.id}`}
                >
                  <DepartmentAvatar name={department.name} />
                  <span className="department-management-copy">
                    <strong>{department.name}</strong>
                    <small>
                      {department.description || 'No description provided'}
                    </small>
                  </span>
                  <ArrowRight size={16} aria-hidden="true" />
                </Link>
                <div className="department-card-footer">
                  <span>
                    <UsersRound size={15} aria-hidden="true" />
                    {currentState.employeeCounts[department.id] ?? 0}{' '}
                    {(currentState.employeeCounts[department.id] ?? 0) === 1
                      ? 'employee'
                      : 'employees'}
                  </span>
                  {currentState.canManage && (
                    <Link to={`/app/departments/${department.id}/edit`}>
                      Edit department
                    </Link>
                  )}
                </div>
              </article>
            ))}
          </div>
        ) : (
          <div className="management-empty">
            <Building2 size={25} aria-hidden="true" />
            <h2>
              {currentState.departments.length
                ? 'No departments match your search'
                : 'No departments yet'}
            </h2>
            <p>
              {currentState.departments.length
                ? 'Try another department name or description.'
                : 'Departments created for this organization will appear here.'}
            </p>
            {!currentState.departments.length && currentState.canManage && (
              <Link className="primary-button management-add-button" to="/app/departments/new">
                <Plus size={16} aria-hidden="true" />
                Create first department
              </Link>
            )}
          </div>
        )}
      </section>
    </main>
  )
}

export function DepartmentDetailsPage() {
  const { departmentId } = useParams()
  const { session } = useAuth()
  const {
    organizations,
    selectedOrganization,
    isLoading: organizationsLoading,
  } = useOrganizationAccess()
  const [state, setState] = useState<{
    organizationId: string
    department: DepartmentRecord | null
    employees: EmployeeRecord[]
    managerAssignments: string[]
    managerOptions: ProjectPerson[]
    canManage: boolean
    error: string | null
  } | null>(null)
  const [managerToAssign, setManagerToAssign] = useState('')
  const [managerError, setManagerError] = useState<string | null>(null)
  const [isSavingManager, setIsSavingManager] = useState(false)
  const [managerRefresh, setManagerRefresh] = useState(0)

  useEffect(() => {
    const organizationId = selectedOrganization?.id
    if (!organizationId || !departmentId) return

    let active = true
    async function loadDetails(
      targetOrganizationId: string,
      targetDepartmentId: string,
    ) {
      try {
        const [departments, employees, canManage, managerOptions, assignmentResult] =
          await Promise.all([
          loadDepartments(targetOrganizationId),
          loadEmployees(targetOrganizationId, targetDepartmentId),
          hasOrganizationPermission(targetOrganizationId, 'departments:manage'),
          loadOrganizationProjectPeople(targetOrganizationId),
          supabase
            .from('department_management_assignments')
            .select('user_id')
            .eq('organization_id', targetOrganizationId)
            .eq('department_id', targetDepartmentId),
        ])
        if (assignmentResult.error) throw assignmentResult.error
        const assignments = departmentManagerAssignmentSchema
          .array()
          .safeParse(assignmentResult.data ?? [])
        if (!assignments.success) {
          throw new Error('Department manager assignment data was invalid.')
        }
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            department:
              departments.find(
                (department) => department.id === targetDepartmentId,
              ) ?? null,
            employees,
            managerAssignments: assignments.data.map(
              (assignment) => assignment.user_id,
            ),
            managerOptions: managerOptions.filter(
              (person) => person.role_key === 'manager',
            ),
            canManage,
            error: null,
          })
        }
      } catch (error: unknown) {
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            department: null,
            employees: [],
            managerAssignments: [],
            managerOptions: [],
            canManage: false,
            error: getManagementErrorMessage(error),
          })
        }
      }
    }

    void loadDetails(organizationId, departmentId)
    return () => {
      active = false
    }
  }, [departmentId, managerRefresh, selectedOrganization?.id])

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
  if (!state.department) {
    return (
      <main className="dashboard-content management-page">
        <div className="management-empty">
          <Building2 size={25} aria-hidden="true" />
          <h1>Department not found</h1>
          <p>This department is not available in the selected organization.</p>
          <Link className="button-secondary" to="/app/departments">
            <ArrowLeft size={15} aria-hidden="true" />
            Back to departments
          </Link>
        </div>
      </main>
    )
  }

  const department = state.department
  const employees = state.employees
  const organization = selectedOrganization
  const unassignedManagers = state.managerOptions.filter(
    (manager) => !state.managerAssignments.includes(manager.user_id),
  )

  async function assignManager() {
    setManagerError(null)
    if (!session?.user.id) {
      setManagerError('Your session has expired. Sign in again before assigning a manager.')
      return
    }
    setIsSavingManager(true)
    try {
      const { error } = await supabase
        .from('department_management_assignments')
        .insert({
          organization_id: organization.id,
          department_id: department.id,
          user_id: managerToAssign,
          assigned_by: session.user.id,
        })
      if (error) throw error
      setManagerToAssign('')
      setManagerRefresh((value) => value + 1)
    } catch (error: unknown) {
      setManagerError(projectErrorMessage(error))
    } finally {
      setIsSavingManager(false)
    }
  }

  async function removeManager(userId: string) {
    setManagerError(null)
    setIsSavingManager(true)
    try {
      const { error } = await supabase
        .from('department_management_assignments')
        .delete()
        .eq('organization_id', organization.id)
        .eq('department_id', department.id)
        .eq('user_id', userId)
      if (error) throw error
      setManagerRefresh((value) => value + 1)
    } catch (error: unknown) {
      setManagerError(projectErrorMessage(error))
    } finally {
      setIsSavingManager(false)
    }
  }

  return (
    <main className="dashboard-content management-page">
      <Link className="management-back-link" to="/app/departments">
        <ArrowLeft size={15} aria-hidden="true" />
        Departments
      </Link>
      <header className="department-profile-header">
        <DepartmentAvatar name={department.name} />
        <div className="employee-profile-heading">
          <span className="dashboard-kicker">DEPARTMENT</span>
          <h1>{department.name}</h1>
          <p>{department.description || 'No description provided.'}</p>
        </div>
        {state.canManage && (
          <Link
            className="button-secondary management-edit-button"
            to={`/app/departments/${department.id}/edit`}
          >
            Edit department
          </Link>
        )}
      </header>

      <div className="management-info-note">
        Department head assignment is not available in the current database schema.
      </div>

      <section className="management-panel department-managers-panel">
        <div className="panel-heading">
          <div>
            <span className="panel-eyebrow">ACCESS SCOPE</span>
            <h2>Department managers</h2>
          </div>
          <span className="management-count">
            {state.managerAssignments.length}{' '}
            {state.managerAssignments.length === 1 ? 'manager' : 'managers'}
          </span>
        </div>
        {managerError && <ManagementError>{managerError}</ManagementError>}
        {state.canManage && (
          <form
            className="project-team-add"
            onSubmit={(event) => {
              event.preventDefault()
              void assignManager()
            }}
          >
            <label className="form-field">
              <span>Assign a Manager</span>
              <select
                value={managerToAssign}
                onChange={(event) => setManagerToAssign(event.target.value)}
                required
              >
                <option value="">Select an organization Manager</option>
                {unassignedManagers.map((manager) => (
                  <option key={manager.user_id} value={manager.user_id}>
                    {manager.display_name?.trim() ||
                      `Member ${manager.user_id.slice(0, 8)}`}
                  </option>
                ))}
              </select>
            </label>
            <button
              className="primary-button management-add-button"
              type="submit"
              disabled={isSavingManager || !managerToAssign}
            >
              <UserRoundCog size={15} aria-hidden="true" />
              Assign Manager
            </button>
          </form>
        )}
        {state.managerAssignments.length ? (
          <div className="department-employee-list">
            {state.managerAssignments.map((userId) => {
              const manager = state.managerOptions.find(
                (person) => person.user_id === userId,
              )
              return (
                <div className="department-employee-row" key={userId}>
                  <span className="management-avatar">
                    {(manager?.display_name || userId).slice(0, 1).toUpperCase()}
                  </span>
                  <span>
                    <strong>
                      {manager?.display_name?.trim() ||
                        `Member ${userId.slice(0, 8)}`}
                    </strong>
                    <small>Manager · Assigned department scope</small>
                  </span>
                  {state.canManage && (
                    <button
                      className="project-member-remove"
                      type="button"
                      disabled={isSavingManager}
                      onClick={() => void removeManager(userId)}
                    >
                      Remove access
                    </button>
                  )}
                </div>
              )
            })}
          </div>
        ) : (
          <div className="management-empty management-empty-compact">
            <UserRoundCog size={22} aria-hidden="true" />
            <h2>No Managers assigned</h2>
            <p>Managers assigned to this department receive scoped employee and project access.</p>
          </div>
        )}
      </section>

      <section className="management-panel department-employee-panel">
        <div className="panel-heading">
          <div>
            <span className="panel-eyebrow">TEAM</span>
            <h2>Employees</h2>
          </div>
          <span className="management-count">
            {employees.length} {employees.length === 1 ? 'employee' : 'employees'}
          </span>
        </div>
        {employees.length ? (
          <div className="department-employee-list">
            {employees.map((employee) => (
              <Link
                className="department-employee-row"
                key={employee.id}
                to={`/app/employees/${employee.id}`}
              >
                <span className="management-avatar">
                  {employee.first_name.slice(0, 1).toUpperCase()}
                  {employee.last_name.slice(0, 1).toUpperCase()}
                </span>
                <span>
                  <strong>{employee.first_name} {employee.last_name}</strong>
                  <small>
                    {employee.employee_number}
                    {employee.work_email ? ` · ${employee.work_email}` : ''}
                  </small>
                </span>
                <span className={`management-status status-${employee.employment_status}`}>
                  {employee.employment_status === 'on_leave'
                    ? 'On leave'
                    : employee.employment_status}
                </span>
              </Link>
            ))}
          </div>
        ) : (
          <div className="management-empty management-empty-compact">
            <UsersRound size={22} aria-hidden="true" />
            <h2>No employees assigned</h2>
            <p>Employees assigned to this department will appear here.</p>
            {state.canManage && (
              <Link className="button-secondary" to="/app/employees/new">
                Assign an employee
              </Link>
            )}
          </div>
        )}
      </section>
    </main>
  )
}

export function DepartmentFormPage() {
  const { departmentId } = useParams()
  const isEditing = Boolean(departmentId)
  const {
    organizations,
    selectedOrganization,
    isLoading: organizationsLoading,
  } = useOrganizationAccess()
  const navigate = useNavigate()
  const [state, setState] = useState<{
    organizationId: string
    department: DepartmentRecord | null
    canManage: boolean
    error: string | null
  } | null>(null)
  const [name, setName] = useState('')
  const [description, setDescription] = useState('')
  const [nameError, setNameError] = useState<string | null>(null)
  const [formError, setFormError] = useState<string | null>(null)
  const [isSaving, setIsSaving] = useState(false)

  useEffect(() => {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return

    let active = true
    async function loadForm(
      targetOrganizationId: string,
      targetDepartmentId: string | undefined,
    ) {
      try {
        const [departments, canManage] = await Promise.all([
          loadDepartments(targetOrganizationId),
          hasOrganizationPermission(targetOrganizationId, 'departments:manage'),
        ])
        const department = targetDepartmentId
          ? departments.find((item) => item.id === targetDepartmentId) ?? null
          : null
        if (targetDepartmentId && !department) {
          throw new Error('This department is not available in this organization.')
        }
        if (!active) return
        setState({
          organizationId: targetOrganizationId,
          department,
          canManage,
          error: null,
        })
        setName(department?.name ?? '')
        setDescription(department?.description ?? '')
      } catch (error: unknown) {
        if (active) {
          setState({
            organizationId: targetOrganizationId,
            department: null,
            canManage: false,
            error: getManagementErrorMessage(error),
          })
        }
      }
    }

    void loadForm(organizationId, departmentId)
    return () => {
      active = false
    }
  }, [departmentId, selectedOrganization?.id])

  const currentState =
    state?.organizationId === selectedOrganization?.id ? state : null

  async function saveDepartment(values: DepartmentFormData) {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return

    setIsSaving(true)
    setFormError(null)
    try {
      let savedDepartmentId = departmentId
      if (departmentId) {
        const { data, error } = await supabase
          .from('departments')
          .update({ name: values.name, description: values.description })
          .eq('organization_id', organizationId)
          .eq('id', departmentId)
          .select('id')
          .maybeSingle()
        if (error) throw error
        if (!data) {
          throw new Error('The department could not be found or you lack permission to edit it.')
        }
        savedDepartmentId = data.id
      } else {
        const { data, error } = await supabase
          .from('departments')
          .insert({
            organization_id: organizationId,
            name: values.name,
            description: values.description,
          })
          .select('id')
          .single()
        if (error) throw error
        savedDepartmentId = data.id
      }

      navigate(`/app/departments/${savedDepartmentId}`, { replace: true })
    } catch (error: unknown) {
      if (
        typeof error === 'object' &&
        error !== null &&
        'code' in error &&
        error.code === '23505'
      ) {
        setFormError('A department with this name already exists in this organization.')
      } else {
        setFormError(getManagementErrorMessage(error))
      }
    } finally {
      setIsSaving(false)
    }
  }

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setNameError(null)
    setFormError(null)
    const result = departmentFormSchema.safeParse({ name, description })
    if (!result.success) {
      const nameIssue = result.error.issues.find(
        (issue) => issue.path[0] === 'name',
      )
      if (nameIssue) setNameError(nameIssue.message)
      return
    }
    void saveDepartment(result.data)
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
          Your organization role does not allow department changes.
        </ManagementError>
        <Link className="button-secondary management-back-button" to="/app/departments">
          <ArrowLeft size={15} aria-hidden="true" />
          Back to departments
        </Link>
      </main>
    )
  }
  if (isEditing && !currentState.department) {
    return (
      <main className="dashboard-content management-page">
        <ManagementError>
          This department is not available in this organization.
        </ManagementError>
      </main>
    )
  }

  return (
    <main className="dashboard-content management-page">
      <Link
        className="management-back-link"
        to={isEditing ? `/app/departments/${departmentId}` : '/app/departments'}
      >
        <ArrowLeft size={15} aria-hidden="true" />
        {isEditing ? 'Department details' : 'Departments'}
      </Link>
      <header className="management-header">
        <div>
          <span className="dashboard-kicker">PEOPLE</span>
          <h1>{isEditing ? 'Edit department' : 'Create department'}</h1>
          <p>
            {isEditing
              ? 'Update this organization department.'
              : 'Add a department to this organization.'}
          </p>
        </div>
      </header>

      <form className="management-panel management-form" onSubmit={handleSubmit}>
        {formError && <ManagementError>{formError}</ManagementError>}
        <div className="form-field">
          <label htmlFor="department-name">Department name</label>
          <input
            id="department-name"
            autoComplete="organization-title"
            maxLength={120}
            required
            value={name}
            aria-invalid={Boolean(nameError)}
            onChange={(event) => setName(event.target.value)}
          />
          {nameError && <span className="field-error">{nameError}</span>}
        </div>
        <div className="form-field">
          <label htmlFor="department-description">Description</label>
          <textarea
            id="department-description"
            rows={5}
            value={description}
            onChange={(event) => setDescription(event.target.value)}
          />
        </div>
        <div className="management-info-note">
          Department head assignment is not available in the current database schema.
        </div>
        <div className="management-form-actions">
          <Link
            className="button-secondary"
            to={isEditing ? `/app/departments/${departmentId}` : '/app/departments'}
          >
            Cancel
          </Link>
          <button className="primary-button" type="submit" disabled={isSaving}>
            {isSaving
              ? 'Saving…'
              : isEditing
                ? 'Save changes'
                : 'Create department'}
          </button>
        </div>
      </form>
    </main>
  )
}
