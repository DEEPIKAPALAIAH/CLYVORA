import { z } from 'zod'

export const taskStatusValues = [
  'todo',
  'in_progress',
  'blocked',
  'done',
  'cancelled',
] as const
export type TaskStatus = (typeof taskStatusValues)[number]

export const taskStatusLabels: Record<TaskStatus, string> = {
  todo: 'To do',
  in_progress: 'In progress',
  blocked: 'Blocked',
  done: 'Completed',
  cancelled: 'Cancelled',
}

export const taskRowSchema = z.object({
  id: z.string().uuid(),
  title: z.string(),
  status: z.enum(taskStatusValues),
  project_id: z.string().uuid(),
  updated_at: z.string(),
  due_at: z.string().nullable(),
})

export const projectTaskSchema = taskRowSchema.extend({
  priority: z.enum(['low', 'normal', 'high', 'urgent']),
  assignee_user_id: z.string().uuid().nullable(),
})

export type TaskRow = z.infer<typeof taskRowSchema>
export type ProjectTask = z.infer<typeof projectTaskSchema>
