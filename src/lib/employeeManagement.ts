import { z } from 'zod'
import {
  employmentStatuses,
  type EmploymentStatus,
} from './employeeTypes.ts'
import type {
  DepartmentRecord,
  EmployeeRecord,
} from './organizationManagement'

export const employeeFormSchema = z.object({
  employee_number: z.string().trim().min(1, 'Enter an employee number.').max(50),
  first_name: z.string().trim().min(1, 'Enter a first name.').max(120),
  last_name: z.string().trim().min(1, 'Enter a last name.').max(120),
  work_email: z
    .string()
    .trim()
    .max(254, 'Work email must be 254 characters or fewer.')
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
    .refine((value) => {
      if (!value) return true
      if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false
      const date = new Date(`${value}T00:00:00.000Z`)
      return (
        Number.isFinite(date.getTime()) &&
        date.toISOString().slice(0, 10) === value
      )
    }, 'Enter a valid hire date.')
    .transform((value) => value || null),
})

export type EmployeeDraft = {
  employee_number: string
  first_name: string
  last_name: string
  work_email: string
  department_id: string
  manager_employee_id: string
  employment_status: EmploymentStatus
  hired_on: string
}

export type EmployeeFormData = z.output<typeof employeeFormSchema>

export const emptyEmployeeDraft: EmployeeDraft = {
  employee_number: '',
  first_name: '',
  last_name: '',
  work_email: '',
  department_id: '',
  manager_employee_id: '',
  employment_status: 'active',
  hired_on: '',
}

export const organizationRoleKeys = [
  'owner',
  'admin',
  'manager',
  'team_leader',
  'member',
] as const

export type OrganizationRoleKey = (typeof organizationRoleKeys)[number]

export type EmployeeApplicationRole =
  | OrganizationRoleKey
  | 'unlinked'
  | 'unavailable'

export function getAvailableManagers(
  employees: EmployeeRecord[],
  employeeId?: string,
) {
  return employees.filter(
    (employee) =>
      employee.id !== employeeId &&
      employee.employment_status !== 'terminated',
  )
}

export function getEmployeeRelationshipErrors(
  values: EmployeeFormData,
  employees: EmployeeRecord[],
  departments: DepartmentRecord[],
  employeeId?: string,
) {
  const errors: Record<string, string> = {}

  if (
    values.department_id &&
    !departments.some((department) => department.id === values.department_id)
  ) {
    errors.department_id = 'Choose a department from this organization.'
  }

  if (values.manager_employee_id === employeeId && employeeId) {
    errors.manager_employee_id = 'An employee cannot be their own manager.'
  } else if (
    values.manager_employee_id &&
    !getAvailableManagers(employees, employeeId).some(
      (employee) => employee.id === values.manager_employee_id,
    )
  ) {
    errors.manager_employee_id =
      'Choose an eligible manager from this organization.'
  }

  return errors
}

export function getEmployeeApplicationRole(
  userId: string | null,
  roleByUserId: Record<string, OrganizationRoleKey>,
): EmployeeApplicationRole {
  if (!userId) return 'unlinked'
  return roleByUserId[userId] ?? 'unavailable'
}

export function createEmployeeSavePayload(values: EmployeeFormData) {
  return {
    employee_number: values.employee_number,
    first_name: values.first_name,
    last_name: values.last_name,
    work_email: values.work_email,
    department_id: values.department_id,
    manager_employee_id: values.manager_employee_id,
    employment_status: values.employment_status,
    hired_on: values.hired_on,
  }
}
