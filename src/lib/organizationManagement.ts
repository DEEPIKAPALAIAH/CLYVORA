import { z } from 'zod'
import { supabase } from './supabase'
import { employmentStatuses } from './employeeTypes'

export { employmentStatuses } from './employeeTypes'
export type { EmploymentStatus } from './employeeTypes'

const pageSize = 500

const employeeSchema = z.object({
  id: z.string().uuid(),
  organization_id: z.string().uuid(),
  employee_number: z.string(),
  user_id: z.string().uuid().nullable(),
  department_id: z.string().uuid().nullable(),
  manager_employee_id: z.string().uuid().nullable(),
  first_name: z.string(),
  last_name: z.string(),
  work_email: z.string().nullable(),
  employment_status: z.enum(employmentStatuses),
  hired_on: z.string().nullable(),
  created_at: z.string(),
  updated_at: z.string(),
})

const departmentSchema = z.object({
  id: z.string().uuid(),
  organization_id: z.string().uuid(),
  name: z.string(),
  description: z.string().nullable(),
  created_at: z.string(),
  updated_at: z.string(),
})

const departmentEmployeeSchema = z.object({
  id: z.string().uuid(),
  department_id: z.string().uuid().nullable(),
})

export type EmployeeRecord = z.infer<typeof employeeSchema>
export type DepartmentRecord = z.infer<typeof departmentSchema>

export function getManagementErrorMessage(error: unknown) {
  return error instanceof Error
    ? error.message
    : 'The request could not be completed. Please try again.'
}

export class UnexpectedOrganizationPermissionResponseError extends Error {
  readonly responseType: string

  constructor(responseType: string) {
    super('The organization permission response was invalid.')
    this.name = 'UnexpectedOrganizationPermissionResponseError'
    this.responseType = responseType
  }
}

export async function hasOrganizationPermission(
  organizationId: string,
  permissionKey:
    | 'employees:manage'
    | 'employees:manage_assigned'
    | 'departments:manage'
    | 'memberships:manage',
) {
  const { data, error } = await supabase.rpc(
    'has_organization_permission',
    {
      p_organization_id: organizationId,
      p_permission_key: permissionKey,
    },
  )

  if (error) throw error
  if (typeof data !== 'boolean') {
    const responseType =
      data === null ? 'null' : Array.isArray(data) ? 'array' : typeof data
    throw new UnexpectedOrganizationPermissionResponseError(responseType)
  }
  return data
}

export async function loadEmployees(
  organizationId: string,
  departmentId?: string,
) {
  const rows: EmployeeRecord[] = []

  for (let from = 0; ; from += pageSize) {
    let query = supabase
      .from('employees')
      .select(
        'id, organization_id, employee_number, user_id, department_id, manager_employee_id, first_name, last_name, work_email, employment_status, hired_on, created_at, updated_at',
      )
      .eq('organization_id', organizationId)
      .order('last_name', { ascending: true })
      .order('first_name', { ascending: true })
      .order('id', { ascending: true })
    if (departmentId) query = query.eq('department_id', departmentId)
    const { data, error } = await query.range(from, from + pageSize - 1)

    if (error) throw error

    const parsed = z.array(employeeSchema).safeParse(data ?? [])
    if (!parsed.success) {
      throw new Error('Employee data did not match the expected format.')
    }

    rows.push(...parsed.data)
    if (parsed.data.length < pageSize) return rows
  }
}

export async function loadDepartments(organizationId: string) {
  const rows: DepartmentRecord[] = []

  for (let from = 0; ; from += pageSize) {
    const { data, error } = await supabase
      .from('departments')
      .select('id, organization_id, name, description, created_at, updated_at')
      .eq('organization_id', organizationId)
      .order('name', { ascending: true })
      .range(from, from + pageSize - 1)

    if (error) throw error

    const parsed = z.array(departmentSchema).safeParse(data ?? [])
    if (!parsed.success) {
      throw new Error('Department data did not match the expected format.')
    }

    rows.push(...parsed.data)
    if (parsed.data.length < pageSize) return rows
  }
}

export async function loadDepartmentEmployeeCounts(organizationId: string) {
  const counts: Record<string, number> = {}

  for (let from = 0; ; from += pageSize) {
    const { data, error } = await supabase
      .from('employees')
      .select('id, department_id')
      .eq('organization_id', organizationId)
      .order('id', { ascending: true })
      .range(from, from + pageSize - 1)

    if (error) throw error

    const parsed = z.array(departmentEmployeeSchema).safeParse(data ?? [])
    if (!parsed.success) {
      throw new Error('Employee department data was invalid.')
    }

    for (const employee of parsed.data) {
      if (employee.department_id) {
        counts[employee.department_id] =
          (counts[employee.department_id] ?? 0) + 1
      }
    }

    if (parsed.data.length < pageSize) return counts
  }
}
