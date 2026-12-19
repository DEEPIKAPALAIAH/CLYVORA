import assert from 'node:assert/strict'
import test from 'node:test'
import {
  createEmployeeSavePayload,
  employeeFormSchema,
  getAvailableManagers,
  getEmployeeApplicationRole,
  getEmployeeRelationshipErrors,
} from './employeeManagement.ts'

const employeeValues = {
  employee_number: 'EMP-12',
  first_name: 'Alex',
  last_name: 'Morgan',
  work_email: 'alex@example.test',
  department_id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  manager_employee_id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
  employment_status: 'active',
  hired_on: '2026-04-15',
}

test('manager choices exclude the employee and terminated employees', () => {
  const employees = [
    { id: 'employee-self', employment_status: 'active' },
    { id: 'employee-active', employment_status: 'active' },
    { id: 'employee-leave', employment_status: 'on_leave' },
    { id: 'employee-terminated', employment_status: 'terminated' },
  ]

  assert.deepEqual(
    getAvailableManagers(employees, 'employee-self').map(({ id }) => id),
    ['employee-active', 'employee-leave'],
  )
})

test('employee form rejects self, terminated and cross-organization relationship ids', () => {
  const parsed = employeeFormSchema.parse(employeeValues)
  const employees = [
    { id: 'employee-self', employment_status: 'active' },
    {
      id: employeeValues.manager_employee_id,
      employment_status: 'terminated',
    },
  ]
  const departments = [
    { id: employeeValues.department_id },
  ]

  assert.match(
    getEmployeeRelationshipErrors(
      { ...parsed, manager_employee_id: 'employee-self' },
      employees,
      departments,
      'employee-self',
    ).manager_employee_id,
    /cannot be their own manager/,
  )
  assert.match(
    getEmployeeRelationshipErrors(parsed, employees, departments)
      .manager_employee_id,
    /eligible manager from this organization/,
  )
  assert.match(
    getEmployeeRelationshipErrors(
      { ...parsed, department_id: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc' },
      employees,
      departments,
    ).department_id,
    /department from this organization/,
  )
})

test('employee save payload preserves selected manager, department, status and date', () => {
  const parsed = employeeFormSchema.parse(employeeValues)

  assert.deepEqual(createEmployeeSavePayload(parsed), {
    ...employeeValues,
    work_email: 'alex@example.test',
  })
})

test('application role comes from membership mapping, not reporting manager', () => {
  const roleByUserId = { 'user-123': 'team_leader' }

  assert.equal(getEmployeeApplicationRole('user-123', roleByUserId), 'team_leader')
  assert.equal(getEmployeeApplicationRole(null, roleByUserId), 'unlinked')
  assert.equal(getEmployeeApplicationRole('user-missing', roleByUserId), 'unavailable')
})

test('hire date validation rejects impossible calendar dates', () => {
  assert.equal(
    employeeFormSchema.safeParse({
      ...employeeValues,
      hired_on: '2026-02-31',
    }).success,
    false,
  )
})
