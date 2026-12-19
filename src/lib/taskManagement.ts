import { z } from 'zod'
import { supabase } from './supabase'

export const TASK_ATTACHMENT_BUCKET = 'task-attachments'
export const TASK_ATTACHMENT_MAX_SIZE = 10 * 1024 * 1024
export const TASK_ATTACHMENT_MIME_TYPES = [
  'application/pdf',
  'image/gif',
  'image/jpeg',
  'image/png',
  'image/webp',
  'text/csv',
  'text/plain',
  'application/msword',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.ms-excel',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
] as const
export const TASK_ATTACHMENT_ACCEPT = TASK_ATTACHMENT_MIME_TYPES.join(',')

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

export const taskPriorities = ['low', 'normal', 'high', 'urgent'] as const
export type TaskPriority = (typeof taskPriorities)[number]

export const taskPriorityLabels: Record<TaskPriority, string> = {
  low: 'Low',
  normal: 'Normal',
  high: 'High',
  urgent: 'Urgent',
}

export const projectTaskSchema = taskRowSchema.extend({
  priority: z.enum(taskPriorities),
  assignee_user_id: z.string().uuid().nullable(),
  description: z.string().nullable().optional(),
  parent_task_id: z.string().uuid().nullable().optional(),
})

export const myTaskSchema = projectTaskSchema.extend({
  project_name: z.string(),
  description: z.string().nullable(),
  parent_task_id: z.string().uuid().nullable(),
})

export const taskCommentSchema = z.object({
  id: z.string().uuid(),
  organization_id: z.string().uuid(),
  project_id: z.string().uuid(),
  task_id: z.string().uuid(),
  user_id: z.string().uuid(),
  body: z.string(),
  created_at: z.string(),
  updated_at: z.string(),
})

export const taskActivitySchema = z.object({
  id: z.string().uuid(),
  organization_id: z.string().uuid(),
  project_id: z.string().uuid(),
  task_id: z.string().uuid(),
  actor_user_id: z.string().uuid().nullable(),
  event_type: z.string(),
  old_value: z.string().nullable(),
  new_value: z.string().nullable(),
  created_at: z.string(),
})

export const taskDependencySchema = z.object({
  organization_id: z.string().uuid(),
  project_id: z.string().uuid(),
  task_id: z.string().uuid(),
  depends_on_id: z.string().uuid(),
  created_at: z.string(),
})

export const taskAttachmentSchema = z.object({
  id: z.string().uuid(),
  organization_id: z.string().uuid(),
  project_id: z.string().uuid(),
  task_id: z.string().uuid(),
  uploaded_by: z.string().uuid(),
  storage_path: z.string(),
  file_name: z.string(),
  mime_type: z.enum(TASK_ATTACHMENT_MIME_TYPES),
  file_size: z.number().int().min(1).max(TASK_ATTACHMENT_MAX_SIZE),
  created_at: z.string(),
})

export type TaskRow = z.infer<typeof taskRowSchema>
export type ProjectTask = z.infer<typeof projectTaskSchema>
export type MyTask = z.infer<typeof myTaskSchema>
export type TaskComment = z.infer<typeof taskCommentSchema>
export type TaskActivity = z.infer<typeof taskActivitySchema>
export type TaskDependency = z.infer<typeof taskDependencySchema>
export type TaskAttachment = z.infer<typeof taskAttachmentSchema>

export function taskErrorMessage(error: unknown): string {
  if (typeof error === 'object' && error !== null && 'code' in error) {
    const code = (error as { code: string }).code
    if (code === '23514') return 'This change is not allowed due to a task constraint.'
    if (code === '23503') return 'The referenced task, project or assignee does not exist in this organization.'
    if (code === '42501') return 'You do not have permission to perform this action.'
    if (code === '22023') return 'The task data is invalid. Check all required fields.'
  }
  return error instanceof Error
    ? error.message
    : 'The task request could not be completed.'
}

// ─── Task CRUD ─────────────────────────────────────────────────────────────

export type CreateTaskInput = {
  organization_id: string
  project_id: string
  title: string
  description?: string | null
  status?: TaskStatus
  priority?: TaskPriority
  assignee_user_id?: string | null
  due_at?: string | null
  parent_task_id?: string | null
  position?: number
}

export async function createTask(input: CreateTaskInput): Promise<string> {
  const { data, error } = await supabase
    .from('tasks')
    .insert({
      organization_id: input.organization_id,
      project_id: input.project_id,
      title: input.title.trim(),
      description: input.description?.trim() || null,
      status: input.status ?? 'todo',
      priority: input.priority ?? 'normal',
      assignee_user_id: input.assignee_user_id ?? null,
      due_at: input.due_at ?? null,
      parent_task_id: input.parent_task_id ?? null,
      position: input.position ?? 0,
    })
    .select('id')
    .single()
  if (error) throw error
  if (!data?.id) throw new Error('Task was created but returned no ID.')
  return data.id as string
}

export type UpdateTaskInput = {
  organization_id: string
  project_id: string
  task_id: string
  title?: string
  description?: string | null
  status?: TaskStatus
  priority?: TaskPriority
  assignee_user_id?: string | null
  due_at?: string | null
  parent_task_id?: string | null
  position?: number
}

export async function updateTask(input: UpdateTaskInput): Promise<void> {
  const patch: Record<string, unknown> = {}
  if (input.title !== undefined) patch.title = input.title.trim()
  if ('description' in input) patch.description = input.description?.trim() || null
  if (input.status !== undefined) patch.status = input.status
  if (input.priority !== undefined) patch.priority = input.priority
  if ('assignee_user_id' in input) patch.assignee_user_id = input.assignee_user_id
  if ('due_at' in input) patch.due_at = input.due_at
  if ('parent_task_id' in input) patch.parent_task_id = input.parent_task_id
  if (input.position !== undefined) patch.position = input.position

  if (Object.keys(patch).length === 0) return

  const { error } = await supabase
    .from('tasks')
    .update(patch)
    .eq('organization_id', input.organization_id)
    .eq('id', input.task_id)
  if (error) throw error
}
export async function deleteTask(
  organizationId: string,
  taskId: string,
): Promise<void> {
  const { data: rootTask, error: taskLookupError } = await supabase
    .from('tasks')
    .select('id, project_id')
    .eq('organization_id', organizationId)
    .eq('id', taskId)
    .single()
  if (taskLookupError) throw taskLookupError

  const { data: canManage, error: permissionError } = await supabase.rpc(
    'can_manage_project_tasks',
    {
      p_organization_id: organizationId,
      p_project_id: rootTask.project_id,
    },
  )
  if (permissionError) throw permissionError
  if (canManage !== true) {
    throw new Error('You do not have permission to delete this task.')
  }

  const taskIds = new Set<string>([taskId])
  const pendingParents = [taskId]
  while (pendingParents.length > 0) {
    const parentTaskId = pendingParents.pop()
    if (!parentTaskId) continue

    let offset = 0
    while (true) {
      const { data: children, error: childrenError } = await supabase
        .from('tasks')
        .select('id')
        .eq('organization_id', organizationId)
        .eq('project_id', rootTask.project_id)
        .eq('parent_task_id', parentTaskId)
        .range(offset, offset + 999)
      if (childrenError) throw childrenError

      for (const child of children ?? []) {
        const childId = child.id as string
        if (taskIds.has(childId)) continue
        taskIds.add(childId)
        pendingParents.push(childId)
      }

      if (!children || children.length < 1000) break
      offset += 1000
    }
  }

  const descendantIds = [...taskIds]
  const attachmentsToDelete: { id: string; storage_path: string }[] = []
  for (let index = 0; index < descendantIds.length; index += 100) {
    const taskIdBatch = descendantIds.slice(index, index + 100)
    let offset = 0
    while (true) {
      const { data: attachments, error: attachmentsError } = await supabase
        .from('task_attachments')
        .select('id, storage_path')
        .eq('organization_id', organizationId)
        .in('task_id', taskIdBatch)
        .range(offset, offset + 999)
      if (attachmentsError) throw attachmentsError
      attachmentsToDelete.push(...(attachments ?? []))

      if (!attachments || attachments.length < 1000) break
      offset += 1000
    }
  }

  for (const attachment of attachmentsToDelete) {
    const { error: storageError } = await supabase
      .storage
      .from(TASK_ATTACHMENT_BUCKET)
      .remove([attachment.storage_path])
    if (storageError) throw storageError

    const { data: remainingAttachment, error: metadataCheckError } =
      await supabase
        .from('task_attachments')
        .select('id')
        .eq('organization_id', organizationId)
        .eq('id', attachment.id)
        .maybeSingle()
    if (metadataCheckError) throw metadataCheckError
    if (remainingAttachment) {
      throw new Error(
        'An attachment file was removed, but its metadata could not be cleaned up.',
      )
    }
  }

  const { error } = await supabase
    .from('tasks')
    .delete()
    .eq('organization_id', organizationId)
    .eq('id', taskId)
  if (error) throw error
}

export async function canUploadTaskAttachments(
  organizationId: string,
  projectId: string,
  taskId: string,
): Promise<boolean> {
  const { data, error } = await supabase.rpc('can_upload_task_attachment', {
    p_organization_id: organizationId,
    p_project_id: projectId,
    p_task_id: taskId,
  })
  if (error) throw error
  if (typeof data !== 'boolean') {
    throw new Error('The task attachment permission response was invalid.')
  }
  return data
}

export async function loadTaskAttachments(
  organizationId: string,
  projectId: string,
  taskId: string,
): Promise<TaskAttachment[]> {
  const { data, error } = await supabase
    .from('task_attachments')
    .select(
      'id, organization_id, project_id, task_id, uploaded_by, storage_path, file_name, mime_type, file_size, created_at',
    )
    .eq('organization_id', organizationId)
    .eq('project_id', projectId)
    .eq('task_id', taskId)
    .order('created_at', { ascending: false })
  if (error) throw error

  const parsed = z.array(taskAttachmentSchema).safeParse(data ?? [])
  if (!parsed.success) {
    throw new Error('Attachment data did not match the expected format.')
  }
  return parsed.data
}

export async function uploadTaskAttachment(
  organizationId: string,
  projectId: string,
  taskId: string,
  file: File,
): Promise<TaskAttachment> {
  if (file.size < 1 || file.size > TASK_ATTACHMENT_MAX_SIZE) {
    throw new Error('Attachments must be between 1 byte and 10 MB.')
  }
  if (!TASK_ATTACHMENT_MIME_TYPES.some((mimeType) => mimeType === file.type)) {
    throw new Error('This file type is not supported for task attachments.')
  }

  const storagePath = `${organizationId}/${taskId}/${crypto.randomUUID()}`
  const { error: uploadError } = await supabase.storage
    .from(TASK_ATTACHMENT_BUCKET)
    .upload(storagePath, file, { contentType: file.type, upsert: false })
  if (uploadError) throw uploadError

  const { data, error: metadataError } = await supabase
    .from('task_attachments')
    .insert({
      organization_id: organizationId,
      project_id: projectId,
      task_id: taskId,
      storage_path: storagePath,
      file_name: file.name,
      mime_type: file.type,
      file_size: file.size,
    })
    .select(
      'id, organization_id, project_id, task_id, uploaded_by, storage_path, file_name, mime_type, file_size, created_at',
    )
    .single()

  if (metadataError) {
    const { error: cleanupError } = await supabase.storage
      .from(TASK_ATTACHMENT_BUCKET)
      .remove([storagePath])
    if (cleanupError) {
      throw new Error(
        `Attachment metadata could not be saved (${metadataError.message}), and its uploaded file could not be removed (${cleanupError.message}).`,
      )
    }
    throw metadataError
  }

  const parsed = taskAttachmentSchema.safeParse(data)
  if (!parsed.success) {
    throw new Error('Uploaded attachment metadata did not match the expected format.')
  }
  return parsed.data
}

export async function downloadTaskAttachment(
  attachment: TaskAttachment,
): Promise<Blob> {
  const { data, error } = await supabase.storage
    .from(TASK_ATTACHMENT_BUCKET)
    .download(attachment.storage_path)
  if (error) throw error
  if (!data) throw new Error('The attachment download returned no file.')
  return data
}

export async function deleteTaskAttachment(
  attachment: TaskAttachment,
): Promise<void> {
  const { error: storageError } = await supabase.storage
    .from(TASK_ATTACHMENT_BUCKET)
    .remove([attachment.storage_path])
  if (storageError) throw storageError

  const { data, error } = await supabase
    .from('task_attachments')
    .select('id')
    .eq('organization_id', attachment.organization_id)
    .eq('project_id', attachment.project_id)
    .eq('task_id', attachment.task_id)
    .eq('id', attachment.id)
    .maybeSingle()
  if (error) throw error
  if (data) {
    throw new Error(
      'The attachment file was removed, but its metadata could not be cleaned up.',
    )
  }
}

// ─── Comments ─────────────────────────────────────────────────────────────

export async function loadTaskComments(
  organizationId: string,
  projectId: string,
  taskId: string,
): Promise<TaskComment[]> {
  const { data, error } = await supabase
    .from('task_comments')
    .select('id, organization_id, project_id, task_id, user_id, body, created_at, updated_at')
    .eq('organization_id', organizationId)
    .eq('project_id', projectId)
    .eq('task_id', taskId)
    .order('created_at', { ascending: true })
  if (error) throw error
  const parsed = z.array(taskCommentSchema).safeParse(data ?? [])
  if (!parsed.success) throw new Error('Comment data did not match the expected format.')
  return parsed.data
}

export async function addTaskComment(
  organizationId: string,
  projectId: string,
  taskId: string,
  body: string,
): Promise<TaskComment> {
  const { data, error } = await supabase
    .from('task_comments')
    .insert({ organization_id: organizationId, project_id: projectId, task_id: taskId, body: body.trim() })
    .select('id, organization_id, project_id, task_id, user_id, body, created_at, updated_at')
    .single()
  if (error) throw error
  const parsed = taskCommentSchema.safeParse(data)
  if (!parsed.success) throw new Error('Comment could not be parsed.')
  return parsed.data
}

export async function updateTaskComment(
  organizationId: string,
  commentId: string,
  body: string,
): Promise<void> {
  const { error } = await supabase
    .from('task_comments')
    .update({ body: body.trim() })
    .eq('organization_id', organizationId)
    .eq('id', commentId)
  if (error) throw error
}

export async function deleteTaskComment(
  organizationId: string,
  commentId: string,
): Promise<void> {
  const { error } = await supabase
    .from('task_comments')
    .delete()
    .eq('organization_id', organizationId)
    .eq('id', commentId)
  if (error) throw error
}

// ─── Activity ─────────────────────────────────────────────────────────────

export async function loadTaskActivity(
  organizationId: string,
  projectId: string,
  taskId: string,
): Promise<TaskActivity[]> {
  const { data, error } = await supabase
    .from('task_activity')
    .select('id, organization_id, project_id, task_id, actor_user_id, event_type, old_value, new_value, created_at')
    .eq('organization_id', organizationId)
    .eq('project_id', projectId)
    .eq('task_id', taskId)
    .order('created_at', { ascending: false })
    .limit(50)
  if (error) throw error
  const parsed = z.array(taskActivitySchema).safeParse(data ?? [])
  if (!parsed.success) throw new Error('Activity data did not match the expected format.')
  return parsed.data
}

// ─── Dependencies ─────────────────────────────────────────────────────────

export async function loadTaskDependencies(
  organizationId: string,
  projectId: string,
  taskId: string,
): Promise<TaskDependency[]> {
  const { data, error } = await supabase
    .from('task_dependencies')
    .select('organization_id, project_id, task_id, depends_on_id, created_at')
    .eq('organization_id', organizationId)
    .eq('project_id', projectId)
    .eq('task_id', taskId)
    .order('created_at', { ascending: true })
  if (error) throw error
  const parsed = z.array(taskDependencySchema).safeParse(data ?? [])
  if (!parsed.success) throw new Error('Dependency data did not match the expected format.')
  return parsed.data
}

export async function addTaskDependency(
  organizationId: string,
  projectId: string,
  taskId: string,
  dependsOnId: string,
): Promise<void> {
  const { error } = await supabase
    .from('task_dependencies')
    .insert({ organization_id: organizationId, project_id: projectId, task_id: taskId, depends_on_id: dependsOnId })
  if (error) throw error
}

export async function removeTaskDependency(
  organizationId: string,
  projectId: string,
  taskId: string,
  dependsOnId: string,
): Promise<void> {
  const { error } = await supabase
    .from('task_dependencies')
    .delete()
    .eq('organization_id', organizationId)
    .eq('project_id', projectId)
    .eq('task_id', taskId)
    .eq('depends_on_id', dependsOnId)
  if (error) throw error
}
