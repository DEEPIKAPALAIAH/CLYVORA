export const employmentStatuses = ['active', 'on_leave', 'terminated'] as const
export type EmploymentStatus = (typeof employmentStatuses)[number]
