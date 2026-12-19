/**
 * TaskDetailDrawer
 * ----------------
 * A slide-over panel for viewing and editing a single task.
 * Handles: view, edit, delete, comments, activity, subtasks, dependencies, attachments.
 * Opened from ProjectDetailsPage when a task row is clicked.
 *
 * Authorization: mutations are enforced by database and Storage RLS. The UI
 * gates task controls on `canManage` and `isAssignee` permission paths.
 */
import { useEffect, useRef, useState, type FormEvent } from 'react'
import {
  AlertCircle,
  Check,
  Clock,
  Download,
  Link as LinkIcon,
  MessageSquare,
  Paperclip,
  Pencil,
  Plus,
  RefreshCw,
  Trash2,
  Upload,
  X,
} from 'lucide-react'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { supabase } from '../lib/supabase'
import {
  addTaskComment,
  addTaskDependency,
  canUploadTaskAttachments,
  createTask,
  deleteTask,
  deleteTaskAttachment,
  deleteTaskComment,
  downloadTaskAttachment,
  loadTaskActivity,
  loadTaskAttachments,
  loadTaskComments,
  loadTaskDependencies,
  removeTaskDependency,
  TASK_ATTACHMENT_ACCEPT,
  TASK_ATTACHMENT_MAX_SIZE,
  taskErrorMessage,
  taskPriorities,
  taskPriorityLabels,
  taskStatusLabels,
  taskStatusValues,
  uploadTaskAttachment,
  updateTask,
  updateTaskComment,
  type TaskAttachment,
  type ProjectTask,
  type TaskActivity,
  type TaskComment,
  type TaskDependency,
  type TaskPriority,
  type TaskStatus,
} from '../lib/taskManagement'
import type { ProjectPerson } from '../lib/projectManagement'

// ── Types ────────────────────────────────────────────────────────────────────

type TabKey =
  | 'details'
  | 'comments'
  | 'activity'
  | 'subtasks'
  | 'dependencies'
  | 'attachments'

export type TaskDrawerProps = {
  organizationId: string
  projectId: string
  taskId: string
  /** All project tasks — used for subtask/dependency dropdowns */
  allProjectTasks: ProjectTask[]
  /** All people visible in this project */
  people: ProjectPerson[]
  /** Whether the calling user can fully manage this project's tasks */
  canManage: boolean
  /** Whether the calling user can insert comments under the comment RLS policy */
  canComment: boolean
  /** Whether the calling user has a Viewer role on this project */
  isViewer: boolean
  /** Whether the calling user is the assignee (may update status/description only) */
  isAssignee: boolean
  onClose: () => void
  onMutated: () => void
}

// ── Helpers ──────────────────────────────────────────────────────────────────

function personLabel(person: ProjectPerson): string {
  return person.display_name?.trim() || `Member ${person.user_id.slice(0, 8)}`
}

function formatTimestamp(value: string): string {
  return new Date(value).toLocaleString(undefined, {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
    hour: '2-digit',
    minute: '2-digit',
  })
}

function formatDate(value: string | null): string {
  if (!value) return 'No due date'
  return new Date(value).toLocaleDateString(undefined, {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
  })
}

function formatFileSize(size: number): string {
  if (size < 1024) return `${size} B`
  if (size < 1024 * 1024) return `${Math.ceil(size / 1024)} KB`
  return `${(size / (1024 * 1024)).toFixed(1)} MB`
}

function isOverdue(task: ProjectTask): boolean {
  if (!task.due_at) return false
  if (task.status === 'done' || task.status === 'cancelled') return false
  return new Date(task.due_at) < new Date()
}

const activityEventLabels: Record<string, string> = {
  created: 'Task created',
  updated: 'Task updated',
  deleted: 'Task deleted',
  status_changed: 'Status changed',
  priority_changed: 'Priority changed',
  assignee_changed: 'Assignee changed',
  due_at_changed: 'Due date changed',
  title_changed: 'Title changed',
  description_changed: 'Description updated',
  parent_changed: 'Parent task changed',
  position_changed: 'Position changed',
  project_changed: 'Project changed',
  comment_added: 'Comment added',
  comment_edited: 'Comment edited',
  comment_deleted: 'Comment deleted',
}

// Full task schema with all fields we query for the drawer
const fullTaskSchema = z.object({
  id: z.string().uuid(),
  organization_id: z.string().uuid(),
  project_id: z.string().uuid(),
  parent_task_id: z.string().uuid().nullable(),
  title: z.string(),
  description: z.string().nullable(),
  status: z.enum(taskStatusValues),
  priority: z.enum(taskPriorities),
  assignee_user_id: z.string().uuid().nullable(),
  due_at: z.string().nullable(),
  position: z.number(),
  created_at: z.string(),
  updated_at: z.string(),
})
type FullTask = z.infer<typeof fullTaskSchema>
type TaskLoadError = {
  organizationId: string
  taskId: string
  message: string
}

// ── Draft form for task edit / create ────────────────────────────────────────

type TaskDraft = {
  title: string
  description: string
  status: TaskStatus
  priority: TaskPriority
  assignee_user_id: string
  due_at: string
  parent_task_id: string
}

function emptyDraft(task?: FullTask): TaskDraft {
  return {
    title: task?.title ?? '',
    description: task?.description ?? '',
    status: task?.status ?? 'todo',
    priority: task?.priority ?? 'normal',
    assignee_user_id: task?.assignee_user_id ?? '',
    due_at: task?.due_at ? task.due_at.slice(0, 10) : '',
    parent_task_id: task?.parent_task_id ?? '',
  }
}

// ── Tab nav ──────────────────────────────────────────────────────────────────

const TABS: { key: TabKey; label: string }[] = [
  { key: 'details', label: 'Details' },
  { key: 'comments', label: 'Comments' },
  { key: 'subtasks', label: 'Subtasks' },
  { key: 'dependencies', label: 'Dependencies' },
  { key: 'attachments', label: 'Attachments' },
  { key: 'activity', label: 'Activity' },
]

// ── Main component ───────────────────────────────────────────────────────────

export default function TaskDetailDrawer({
  organizationId,
  projectId,
  taskId,
  allProjectTasks,
  people,
  canManage,
  canComment,
  isViewer,
  isAssignee,
  onClose,
  onMutated,
}: TaskDrawerProps) {
  const { session } = useAuth()
  const [tab, setTab] = useState<TabKey>('details')
  const [task, setTask] = useState<FullTask | null>(null)
  const [loadError, setLoadError] = useState<TaskLoadError | null>(null)
  const [editing, setEditing] = useState(false)
  const [draft, setDraft] = useState<TaskDraft>(emptyDraft())
  const [saving, setSaving] = useState(false)
  const [actionError, setActionError] = useState<string | null>(null)
  const [confirmDelete, setConfirmDelete] = useState(false)
  const [notice, setNotice] = useState<string | null>(null)

  // Comments
  const [comments, setComments] = useState<TaskComment[]>([])
  const [commentsLoaded, setCommentsLoaded] = useState(false)
  const [commentsError, setCommentsError] = useState<string | null>(null)
  const [commentBody, setCommentBody] = useState('')
  const [editingCommentId, setEditingCommentId] = useState<string | null>(null)
  const [editingCommentBody, setEditingCommentBody] = useState('')

  // Activity
  const [activity, setActivity] = useState<TaskActivity[]>([])
  const [activityLoaded, setActivityLoaded] = useState(false)
  const [activityError, setActivityError] = useState<string | null>(null)

  // Attachments
  const [attachments, setAttachments] = useState<TaskAttachment[]>([])
  const [attachmentsLoaded, setAttachmentsLoaded] = useState(false)
  const [attachmentError, setAttachmentError] = useState<string | null>(null)
  const [attachmentPermissionError, setAttachmentPermissionError] =
    useState<string | null>(null)
  const [canUploadAttachments, setCanUploadAttachments] = useState(false)
  const [attachmentSaving, setAttachmentSaving] = useState(false)
  const [attachmentBusyId, setAttachmentBusyId] = useState<string | null>(null)
  const downloadUrls = useRef<string[]>([])

  // Subtask form
  const [addingSubtask, setAddingSubtask] = useState(false)
  const [subtaskTitle, setSubtaskTitle] = useState('')

  // Dependencies
  const [dependencies, setDependencies] = useState<TaskDependency[]>([])
  const [depsLoaded, setDepsLoaded] = useState(false)
  const [dependenciesError, setDependenciesError] = useState<string | null>(null)
  const [depChoice, setDepChoice] = useState('')

  const backdropRef = useRef<HTMLDivElement>(null)
  const [taskReloadVersion, setTaskReloadVersion] = useState(0)

  // Load full task
  useEffect(() => {
    let active = true
    async function fetchTask() {
      const { data, error } = await supabase
        .from('tasks')
        .select('id, organization_id, project_id, parent_task_id, title, description, status, priority, assignee_user_id, due_at, position, created_at, updated_at')
        .eq('organization_id', organizationId)
        .eq('project_id', projectId)
        .eq('id', taskId)
        .single()
      if (!active) return
      if (error) {
        setLoadError({
          organizationId,
          taskId,
          message: taskErrorMessage(error),
        })
        return
      }
      const parsed = fullTaskSchema.safeParse(data)
      if (!parsed.success) {
        setLoadError({
          organizationId,
          taskId,
          message: 'Task data did not match the expected format.',
        })
        return
      }
      setLoadError(null)
      setTask(parsed.data)
      setDraft(emptyDraft(parsed.data))
    }
    void fetchTask()
    return () => {
      active = false
    }
  }, [organizationId, projectId, taskId, taskReloadVersion])

  // Load tab data on demand
  useEffect(() => {
    let active = true
    if (tab === 'comments' && !commentsLoaded) {
      void loadTaskComments(organizationId, projectId, taskId)
        .then((loadedComments) => {
          if (active) setComments(loadedComments)
        })
        .catch((error: unknown) => {
          if (active) setCommentsError(taskErrorMessage(error))
        })
        .finally(() => {
          if (active) setCommentsLoaded(true)
        })
    }
    if (tab === 'activity' && !activityLoaded) {
      void loadTaskActivity(organizationId, projectId, taskId)
        .then((loadedActivity) => {
          if (active) setActivity(loadedActivity)
        })
        .catch((error: unknown) => {
          if (active) setActivityError(taskErrorMessage(error))
        })
        .finally(() => {
          if (active) setActivityLoaded(true)
        })
    }
    if (tab === 'dependencies' && !depsLoaded) {
      void loadTaskDependencies(organizationId, projectId, taskId)
        .then((loadedDependencies) => {
          if (active) setDependencies(loadedDependencies)
        })
        .catch((error: unknown) => {
          if (active) setDependenciesError(taskErrorMessage(error))
        })
        .finally(() => {
          if (active) setDepsLoaded(true)
        })
    }
    return () => {
      active = false
    }
  }, [tab, commentsLoaded, activityLoaded, depsLoaded, organizationId, projectId, taskId])

  useEffect(() => {
    if (tab !== 'attachments') return
    let active = true

    async function loadAttachments() {
      try {
        const loadedAttachments = await loadTaskAttachments(
          organizationId,
          projectId,
          taskId,
        )
        if (!active) return
        setAttachments(loadedAttachments)
        setAttachmentsLoaded(true)
        setAttachmentError(null)
      } catch (error: unknown) {
        if (!active) return
        setAttachmentsLoaded(true)
        setAttachmentError(taskErrorMessage(error))
      }
    }

    async function checkUploadPermission() {
      try {
        const allowed = await canUploadTaskAttachments(
          organizationId,
          projectId,
          taskId,
        )
        if (!active) return
        setCanUploadAttachments(allowed)
        setAttachmentPermissionError(null)
      } catch (error: unknown) {
        if (!active) return
        setCanUploadAttachments(false)
        setAttachmentPermissionError(taskErrorMessage(error))
      }
    }

    void loadAttachments()
    void checkUploadPermission()
    return () => {
      active = false
    }
  }, [tab, organizationId, projectId, taskId])

  useEffect(
    () => () => {
      for (const url of downloadUrls.current) URL.revokeObjectURL(url)
    },
    [],
  )

  // Close on Escape
  useEffect(() => {
    function handleKey(e: KeyboardEvent) {
      if (e.key === 'Escape') onClose()
    }
    document.addEventListener('keydown', handleKey)
    return () => document.removeEventListener('keydown', handleKey)
  }, [onClose])

  async function saveEdit() {
    if (!task) return
    setSaving(true)
    setActionError(null)
    try {
      await updateTask({
        organization_id: organizationId,
        project_id: projectId,
        task_id: taskId,
        title: draft.title,
        description: draft.description || null,
        status: draft.status,
        priority: draft.priority,
        assignee_user_id: draft.assignee_user_id || null,
        due_at: draft.due_at ? new Date(draft.due_at).toISOString() : null,
        parent_task_id: draft.parent_task_id || null,
      })
      setEditing(false)
      setNotice('Task updated.')
      onMutated()
      setLoadError(null)
      setTaskReloadVersion((version) => version + 1)
    } catch (e: unknown) {
      setActionError(taskErrorMessage(e))
    } finally {
      setSaving(false)
    }
  }

  async function handleDelete() {
    setSaving(true)
    setActionError(null)
    try {
      await deleteTask(organizationId, taskId)
      onMutated()
      onClose()
    } catch (e: unknown) {
      setActionError(taskErrorMessage(e))
      setSaving(false)
    }
  }

  async function handleUploadAttachment(file: File) {
    setAttachmentError(null)
    setAttachmentSaving(true)
    try {
      const attachment = await uploadTaskAttachment(
        organizationId,
        projectId,
        taskId,
        file,
      )
      setAttachments((current) => [attachment, ...current])
      setAttachmentsLoaded(true)
    } catch (error: unknown) {
      setAttachmentError(taskErrorMessage(error))
    } finally {
      setAttachmentSaving(false)
    }
  }

  async function handleDownloadAttachment(attachment: TaskAttachment) {
    setAttachmentError(null)
    setAttachmentBusyId(attachment.id)
    try {
      const blob = await downloadTaskAttachment(attachment)
      const url = URL.createObjectURL(blob)
      downloadUrls.current.push(url)
      const link = document.createElement('a')
      link.href = url
      link.download = attachment.file_name
      document.body.appendChild(link)
      link.click()
      link.remove()
    } catch (error: unknown) {
      setAttachmentError(taskErrorMessage(error))
    } finally {
      setAttachmentBusyId(null)
    }
  }

  async function handleRemoveAttachment(attachment: TaskAttachment) {
    setAttachmentError(null)
    setAttachmentBusyId(attachment.id)
    try {
      await deleteTaskAttachment(attachment)
      setAttachments((current) =>
        current.filter((item) => item.id !== attachment.id),
      )
    } catch (error: unknown) {
      setAttachmentError(taskErrorMessage(error))
    } finally {
      setAttachmentBusyId(null)
    }
  }

  async function submitComment(e: FormEvent) {
    e.preventDefault()
    if (!commentBody.trim()) return
    setSaving(true)
    setActionError(null)
    try {
      const c = await addTaskComment(organizationId, projectId, taskId, commentBody)
      setComments((prev) => [...prev, c])
      setCommentBody('')
    } catch (err: unknown) {
      setActionError(taskErrorMessage(err))
    } finally {
      setSaving(false)
    }
  }

  async function saveCommentEdit(commentId: string) {
    if (!editingCommentBody.trim()) return
    setSaving(true)
    setActionError(null)
    try {
      await updateTaskComment(organizationId, commentId, editingCommentBody)
      setComments((prev) =>
        prev.map((c) => (c.id === commentId ? { ...c, body: editingCommentBody.trim() } : c)),
      )
      setEditingCommentId(null)
    } catch (err: unknown) {
      setActionError(taskErrorMessage(err))
    } finally {
      setSaving(false)
    }
  }

  async function handleDeleteComment(commentId: string) {
    setSaving(true)
    setActionError(null)
    try {
      await deleteTaskComment(organizationId, commentId)
      setComments((prev) => prev.filter((c) => c.id !== commentId))
    } catch (err: unknown) {
      setActionError(taskErrorMessage(err))
    } finally {
      setSaving(false)
    }
  }

  async function addSubtask(e: FormEvent) {
    e.preventDefault()
    if (!subtaskTitle.trim()) return
    setSaving(true)
    setActionError(null)
    try {
      await createTask({
        organization_id: organizationId,
        project_id: projectId,
        title: subtaskTitle,
        parent_task_id: taskId,
      })
      setSubtaskTitle('')
      setAddingSubtask(false)
      onMutated()
      setNotice('Subtask created.')
    } catch (err: unknown) {
      setActionError(taskErrorMessage(err))
    } finally {
      setSaving(false)
    }
  }

  async function addDependency() {
    if (!depChoice) return
    setSaving(true)
    setActionError(null)
    try {
      await addTaskDependency(organizationId, projectId, taskId, depChoice)
      const newDep = await loadTaskDependencies(organizationId, projectId, taskId)
      setDependencies(newDep)
      setDepChoice('')
    } catch (err: unknown) {
      setActionError(taskErrorMessage(err))
    } finally {
      setSaving(false)
    }
  }

  async function removeDep(dependsOnId: string) {
    setSaving(true)
    setActionError(null)
    try {
      await removeTaskDependency(organizationId, projectId, taskId, dependsOnId)
      setDependencies((prev) => prev.filter((d) => d.depends_on_id !== dependsOnId))
    } catch (err: unknown) {
      setActionError(taskErrorMessage(err))
    } finally {
      setSaving(false)
    }
  }

  const overdue = task ? isOverdue(task) : false
  const subtasks = allProjectTasks.filter((t) => t.parent_task_id === taskId)
  const depTaskIds = new Set(dependencies.map((d) => d.depends_on_id))
  const dependencyChoices = allProjectTasks.filter(
    (t) => t.id !== taskId && !depTaskIds.has(t.id),
  )
  const canEdit = canManage
  const canEditStatus =
    canManage || isAssignee || task?.assignee_user_id === session?.user.id
  const currentLoadError =
    loadError?.organizationId === organizationId && loadError.taskId === taskId
      ? loadError.message
      : null

  if (!task && !currentLoadError) {
    return (
      <div className="task-drawer-backdrop" ref={backdropRef} onClick={(e) => e.target === backdropRef.current && onClose()}>
        <div className="task-drawer" role="dialog" aria-modal="true" aria-label="Task details">
          <div className="task-drawer-header">
            <button className="task-drawer-close" type="button" onClick={onClose} aria-label="Close"><X size={18} /></button>
          </div>
          <div className="task-drawer-body">
            <div className="management-state"><span className="loading-spinner" aria-hidden="true" /><p>Loading task…</p></div>
          </div>
        </div>
      </div>
    )
  }

  if (currentLoadError) {
    return (
      <div className="task-drawer-backdrop" ref={backdropRef} onClick={(e) => e.target === backdropRef.current && onClose()}>
        <div className="task-drawer" role="dialog" aria-modal="true">
          <div className="task-drawer-header">
            <button className="task-drawer-close" type="button" onClick={onClose} aria-label="Close"><X size={18} /></button>
          </div>
          <div className="task-drawer-body">
            <div className="management-empty" role="alert"><AlertCircle size={24} /><h2>Task unavailable</h2><p>{currentLoadError}</p></div>
          </div>
        </div>
      </div>
    )
  }

  return (
    <div
      className="task-drawer-backdrop"
      ref={backdropRef}
      onClick={(e) => { if (e.target === backdropRef.current) onClose() }}
    >
      <div className="task-drawer" role="dialog" aria-modal="true" aria-label={task!.title}>
        {/* ── Header ── */}
        <div className="task-drawer-header">
          <div className="task-drawer-title-row">
            {!editing ? (
              <h2 className={`task-drawer-title${overdue ? ' task-drawer-title-overdue' : ''}`}>
                {overdue && <Clock size={15} aria-label="Overdue" />}
                {task!.title}
              </h2>
            ) : (
              <input
                className="task-drawer-title-input"
                value={draft.title}
                maxLength={240}
                onChange={(e) => setDraft({ ...draft, title: e.target.value })}
                aria-label="Task title"
              />
            )}
            <div className="task-drawer-header-actions">
              {canEdit && !editing && (
                <button className="task-drawer-icon-btn" type="button" onClick={() => { setEditing(true); setActionError(null) }} title="Edit task" aria-label="Edit task">
                  <Pencil size={15} />
                </button>
              )}
              {canEdit && !editing && (
                <button className="task-drawer-icon-btn task-drawer-delete-btn" type="button" onClick={() => setConfirmDelete(true)} title="Delete task" aria-label="Delete task">
                  <Trash2 size={15} />
                </button>
              )}
              <button className="task-drawer-close" type="button" onClick={onClose} aria-label="Close drawer">
                <X size={18} />
              </button>
            </div>
          </div>

          {/* Quick status chip when not editing */}
          {!editing && (
            <div className="task-drawer-chips">
              <span className={`my-task-status my-task-status-${task!.status}`}>{taskStatusLabels[task!.status]}</span>
              <span className={`project-priority project-priority-${task!.priority}`}>{taskPriorityLabels[task!.priority]}</span>
              {task!.parent_task_id && <span className="task-drawer-chip-muted">Subtask</span>}
            </div>
          )}
        </div>

        {/* ── Notice / error ── */}
        {notice && (
          <div className="task-drawer-notice" role="status">
            <Check size={14} /> {notice}
            <button type="button" onClick={() => setNotice(null)} aria-label="Dismiss"><X size={12} /></button>
          </div>
        )}
        {actionError && (
          <div className="task-drawer-error" role="alert">
            <AlertCircle size={14} /> {actionError}
            <button type="button" onClick={() => setActionError(null)} aria-label="Dismiss"><X size={12} /></button>
          </div>
        )}

        {/* ── Delete confirmation ── */}
        {confirmDelete && (
          <div className="task-drawer-confirm">
            <p>Delete <strong>{task!.title}</strong>? This also deletes all subtasks. This cannot be undone.</p>
            <div className="task-drawer-confirm-actions">
              <button className="button-secondary" type="button" disabled={saving} onClick={() => setConfirmDelete(false)}>Cancel</button>
              <button className="management-danger-button" type="button" disabled={saving} onClick={() => void handleDelete()}>
                {saving ? 'Deleting…' : 'Delete task'}
              </button>
            </div>
          </div>
        )}

        {/* ── Tabs ── */}
        <nav className="task-drawer-tabs" aria-label="Task sections">
          {TABS.map((t) => (
            <button
              key={t.key}
              className={`task-drawer-tab${tab === t.key ? ' active' : ''}`}
              type="button"
              onClick={() => { setTab(t.key); setActionError(null) }}
            >
              {t.label}
              {t.key === 'comments' && comments.length > 0 && (
                <span className="task-drawer-tab-count">{comments.length}</span>
              )}
              {t.key === 'subtasks' && subtasks.length > 0 && (
                <span className="task-drawer-tab-count">{subtasks.length}</span>
              )}
              {t.key === 'attachments' && attachments.length > 0 && (
                <span className="task-drawer-tab-count">{attachments.length}</span>
              )}
            </button>
          ))}
        </nav>

        {/* ── Body ── */}
        <div className="task-drawer-body">

          {/* DETAILS TAB */}
          {tab === 'details' && (
            <div className="task-drawer-details">
              {editing ? (
                <div className="task-drawer-edit-form">
                  <div className="form-field">
                    <label htmlFor="td-description">Description</label>
                    <textarea
                      id="td-description"
                      rows={4}
                      value={draft.description}
                      onChange={(e) => setDraft({ ...draft, description: e.target.value })}
                      placeholder="Optional task description…"
                    />
                  </div>
                  <div className="task-drawer-edit-row">
                    <div className="form-field">
                      <label htmlFor="td-status">Status</label>
                      <select id="td-status" value={draft.status} onChange={(e) => setDraft({ ...draft, status: e.target.value as TaskStatus })}>
                        {taskStatusValues.map((s) => <option key={s} value={s}>{taskStatusLabels[s]}</option>)}
                      </select>
                    </div>
                    <div className="form-field">
                      <label htmlFor="td-priority">Priority</label>
                      <select id="td-priority" value={draft.priority} onChange={(e) => setDraft({ ...draft, priority: e.target.value as TaskPriority })}>
                        {taskPriorities.map((p) => <option key={p} value={p}>{taskPriorityLabels[p]}</option>)}
                      </select>
                    </div>
                  </div>
                  <div className="task-drawer-edit-row">
                    <div className="form-field">
                      <label htmlFor="td-assignee">Assignee</label>
                      <select id="td-assignee" value={draft.assignee_user_id} onChange={(e) => setDraft({ ...draft, assignee_user_id: e.target.value })}>
                        <option value="">Unassigned</option>
                        {people.map((p) => <option key={p.user_id} value={p.user_id}>{personLabel(p)}</option>)}
                      </select>
                    </div>
                    <div className="form-field">
                      <label htmlFor="td-due">Due date</label>
                      <input id="td-due" type="date" value={draft.due_at} onChange={(e) => setDraft({ ...draft, due_at: e.target.value })} />
                    </div>
                  </div>
                  <div className="form-field">
                    <label htmlFor="td-parent">Parent task</label>
                    <select id="td-parent" value={draft.parent_task_id} onChange={(e) => setDraft({ ...draft, parent_task_id: e.target.value })}>
                      <option value="">No parent (standalone)</option>
                      {allProjectTasks.filter((t) => t.id !== taskId).map((t) => (
                        <option key={t.id} value={t.id}>{t.title}</option>
                      ))}
                    </select>
                  </div>
                  <div className="task-drawer-edit-actions">
                    <button className="button-secondary" type="button" disabled={saving} onClick={() => { setEditing(false); setDraft(emptyDraft(task ?? undefined)) }}>Cancel</button>
                    <button className="primary-button management-add-button" type="button" disabled={saving || !draft.title.trim()} onClick={() => void saveEdit()}>
                      {saving ? 'Saving…' : 'Save changes'}
                    </button>
                  </div>
                </div>
              ) : (
                <>
                  {/* Status-only edit for assignee */}
                  {!canEdit && canEditStatus && (
                    <div className="task-drawer-status-edit">
                      <label htmlFor="td-status-quick" className="task-drawer-label">Update status</label>
                      <div className="task-drawer-status-row">
                        <select
                          id="td-status-quick"
                          value={task!.status}
                          onChange={async (e) => {
                            const newStatus = e.target.value as TaskStatus
                            setSaving(true); setActionError(null)
                            try {
                              await updateTask(
                                { organization_id: organizationId, project_id: projectId, task_id: taskId, status: newStatus },
                              )
                              setTask((prev) => prev ? { ...prev, status: newStatus } : prev)
                              setNotice('Status updated.')
                              onMutated()
                            } catch (err: unknown) {
                              setActionError(taskErrorMessage(err))
                            } finally { setSaving(false) }
                          }}
                          disabled={saving}
                        >
                          {taskStatusValues.map((s) => <option key={s} value={s}>{taskStatusLabels[s]}</option>)}
                        </select>
                      </div>
                    </div>
                  )}
                  <dl className="task-drawer-fact-list">
                    <div>
                      <dt>Description</dt>
                      <dd>{task!.description || <span className="task-drawer-muted">No description</span>}</dd>
                    </div>
                    <div>
                      <dt>Assignee</dt>
                      <dd>
                        {task!.assignee_user_id
                          ? people.find((p) => p.user_id === task!.assignee_user_id)
                            ? personLabel(people.find((p) => p.user_id === task!.assignee_user_id)!)
                            : `Member ${task!.assignee_user_id.slice(0, 8)}`
                          : <span className="task-drawer-muted">Unassigned</span>}
                      </dd>
                    </div>
                    <div>
                      <dt>Due date</dt>
                      <dd className={overdue ? 'task-drawer-overdue-text' : ''}>
                        {overdue && <AlertCircle size={13} />}
                        {formatDate(task!.due_at)}
                      </dd>
                    </div>
                    <div>
                      <dt>Parent task</dt>
                      <dd>
                        {task!.parent_task_id
                          ? allProjectTasks.find((t) => t.id === task!.parent_task_id)?.title ?? 'Parent task'
                          : <span className="task-drawer-muted">None</span>}
                      </dd>
                    </div>
                    <div>
                      <dt>Created</dt>
                      <dd><span className="task-drawer-muted">{formatTimestamp(task!.created_at)}</span></dd>
                    </div>
                    <div>
                      <dt>Last updated</dt>
                      <dd><span className="task-drawer-muted">{formatTimestamp(task!.updated_at)}</span></dd>
                    </div>
                  </dl>
                </>
              )}
            </div>
          )}

          {/* COMMENTS TAB */}
          {tab === 'comments' && (
            <div className="task-drawer-comments">
              {!commentsLoaded ? (
                <div className="management-state"><span className="loading-spinner" aria-hidden="true" /></div>
              ) : commentsError ? (
                <div className="form-alert" role="alert">
                  <AlertCircle size={16} aria-hidden="true" />
                  <span>{commentsError}</span>
                  <button className="button-secondary" type="button" onClick={() => {
                    setCommentsError(null)
                    setCommentsLoaded(false)
                  }}>Try again</button>
                </div>
              ) : (
                <>
                  <div className="task-comment-list">
                    {comments.length === 0 && (
                      <p className="task-drawer-muted task-drawer-empty-hint">No comments yet.</p>
                    )}
                    {comments.map((c) => {
                      const isOwn = c.user_id === session?.user.id
                      const canModifyOwn = isOwn && canComment
                      const canManageComments = canManage && !isViewer
                      const person = people.find((p) => p.user_id === c.user_id)
                      return (
                        <div key={c.id} className="task-comment-row">
                          <span className="management-avatar task-comment-avatar">
                            {(person?.display_name || c.user_id).slice(0, 1).toUpperCase()}
                          </span>
                          <div className="task-comment-content">
                            <div className="task-comment-meta">
                              <strong>{person ? personLabel(person) : `Member ${c.user_id.slice(0, 8)}`}</strong>
                              <time dateTime={c.created_at}>{formatTimestamp(c.created_at)}</time>
                            </div>
                            {editingCommentId === c.id ? (
                              <div className="task-comment-edit">
                                <textarea
                                  rows={3}
                                  value={editingCommentBody}
                                  onChange={(e) => setEditingCommentBody(e.target.value)}
                                  aria-label="Edit comment"
                                />
                                <div className="task-comment-edit-actions">
                                  <button className="button-secondary" type="button" disabled={saving} onClick={() => setEditingCommentId(null)}>Cancel</button>
                                  <button className="primary-button management-add-button" type="button" disabled={saving || !editingCommentBody.trim()} onClick={() => void saveCommentEdit(c.id)}>Save</button>
                                </div>
                              </div>
                            ) : (
                              <p className="task-comment-body">{c.body}</p>
                            )}
                            {(canModifyOwn || canManageComments) && editingCommentId !== c.id && (
                              <div className="task-comment-actions">
                                {canModifyOwn && (
                                  <button type="button" className="task-comment-action-btn" onClick={() => { setEditingCommentId(c.id); setEditingCommentBody(c.body) }}>Edit</button>
                                )}
                                {canManageComments && (
                                  <button type="button" className="task-comment-action-btn task-comment-action-delete" disabled={saving} onClick={() => void handleDeleteComment(c.id)}>Delete</button>
                                )}
                              </div>
                            )}
                          </div>
                        </div>
                      )
                    })}
                  </div>
                  {canComment ? (
                    <form className="task-comment-form" onSubmit={(e) => void submitComment(e)}>
                      <textarea
                        rows={3}
                        value={commentBody}
                        onChange={(e) => setCommentBody(e.target.value)}
                        placeholder="Add a comment…"
                        aria-label="New comment"
                        maxLength={10000}
                      />
                      <button className="primary-button management-add-button" type="submit" disabled={saving || !commentBody.trim()}>
                        <MessageSquare size={14} /> {saving ? 'Posting…' : 'Post comment'}
                      </button>
                    </form>
                  ) : (
                    <p className="task-drawer-muted">
                      Viewers need project-specific comment access. Task-read access is also required.
                    </p>
                  )}
                </>
              )}
            </div>
          )}

          {/* SUBTASKS TAB */}
          {tab === 'subtasks' && (
            <div className="task-drawer-subtasks">
              {subtasks.length === 0 && !addingSubtask && (
                <p className="task-drawer-muted task-drawer-empty-hint">No subtasks yet.</p>
              )}
              <div className="task-subtask-list">
                {subtasks.map((sub) => (
                  <div key={sub.id} className={`task-subtask-row my-task-status-${sub.status}`}>
                    <span className={`my-task-status my-task-status-${sub.status}`}>{taskStatusLabels[sub.status]}</span>
                    <span className="task-subtask-title">{sub.title}</span>
                    <span className={`project-priority project-priority-${sub.priority}`}>{taskPriorityLabels[sub.priority]}</span>
                  </div>
                ))}
              </div>
              {canManage && (
                addingSubtask ? (
                  <form className="task-subtask-form" onSubmit={(e) => void addSubtask(e)}>
                    <input
                      type="text"
                      placeholder="Subtask title…"
                      value={subtaskTitle}
                      maxLength={240}
                      onChange={(e) => setSubtaskTitle(e.target.value)}
                      autoFocus
                      aria-label="New subtask title"
                    />
                    <div className="task-subtask-form-actions">
                      <button className="button-secondary" type="button" onClick={() => { setAddingSubtask(false); setSubtaskTitle('') }}>Cancel</button>
                      <button className="primary-button management-add-button" type="submit" disabled={saving || !subtaskTitle.trim()}>
                        <Plus size={13} /> Add subtask
                      </button>
                    </div>
                  </form>
                ) : (
                  <button className="task-drawer-add-btn" type="button" onClick={() => setAddingSubtask(true)}>
                    <Plus size={14} /> Add subtask
                  </button>
                )
              )}
            </div>
          )}

          {/* DEPENDENCIES TAB */}
          {tab === 'dependencies' && (
            <div className="task-drawer-deps">
              {!depsLoaded ? (
                <div className="management-state"><span className="loading-spinner" aria-hidden="true" /></div>
              ) : dependenciesError ? (
                <div className="form-alert" role="alert">
                  <AlertCircle size={16} aria-hidden="true" />
                  <span>{dependenciesError}</span>
                  <button className="button-secondary" type="button" onClick={() => {
                    setDependenciesError(null)
                    setDepsLoaded(false)
                  }}>Try again</button>
                </div>
              ) : (
                <>
                  {dependencies.length === 0 && (
                    <p className="task-drawer-muted task-drawer-empty-hint">No dependencies yet.</p>
                  )}
                  <div className="task-dep-list">
                    {dependencies.map((dep) => {
                      const depTask = allProjectTasks.find((t) => t.id === dep.depends_on_id)
                      return (
                        <div key={dep.depends_on_id} className="task-dep-row">
                          <LinkIcon size={13} className="task-dep-icon" aria-hidden="true" />
                          <span className="task-dep-title">{depTask?.title ?? `Task ${dep.depends_on_id.slice(0, 8)}`}</span>
                          {depTask && (
                            <span className={`my-task-status my-task-status-${depTask.status}`}>{taskStatusLabels[depTask.status]}</span>
                          )}
                          {canManage && (
                            <button type="button" className="task-comment-action-btn task-comment-action-delete" disabled={saving} onClick={() => void removeDep(dep.depends_on_id)} aria-label="Remove dependency">
                              <X size={12} />
                            </button>
                          )}
                        </div>
                      )
                    })}
                  </div>
                  {canManage && dependencyChoices.length > 0 && (
                    <div className="task-dep-add">
                      <select value={depChoice} onChange={(e) => setDepChoice(e.target.value)} aria-label="Select task to depend on">
                        <option value="">Select a task this depends on…</option>
                        {dependencyChoices.map((t) => (
                          <option key={t.id} value={t.id}>{t.title}</option>
                        ))}
                      </select>
                      <button className="primary-button management-add-button" type="button" disabled={saving || !depChoice} onClick={() => void addDependency()}>
                        <Plus size={13} /> Add
                      </button>
                    </div>
                  )}
                </>
              )}
            </div>
          )}

          {/* ATTACHMENTS TAB */}
          {tab === 'attachments' && (
            <div className="task-drawer-attachments">
              {attachmentError && (
                <div className="task-drawer-error" role="alert">
                  <AlertCircle size={14} /> {attachmentError}
                </div>
              )}
              {!attachmentsLoaded ? (
                <div className="management-state">
                  <span className="loading-spinner" aria-hidden="true" />
                  <p>Loading attachments…</p>
                </div>
              ) : (
                <>
                  {attachments.length === 0 ? (
                    <p className="task-drawer-muted task-drawer-empty-hint">
                      No attachments yet.
                    </p>
                  ) : (
                    <div className="task-attachment-list">
                      {attachments.map((attachment) => (
                        <div className="task-attachment-row" key={attachment.id}>
                          <Paperclip size={15} aria-hidden="true" />
                          <div className="task-attachment-details">
                            <strong title={attachment.file_name}>
                              {attachment.file_name}
                            </strong>
                            <span>
                              {formatFileSize(attachment.file_size)}
                              {' · '}
                              {formatTimestamp(attachment.created_at)}
                            </span>
                          </div>
                          <div className="task-attachment-actions">
                            <button
                              className="task-comment-action-btn"
                              type="button"
                              disabled={attachmentBusyId === attachment.id}
                              onClick={() => void handleDownloadAttachment(attachment)}
                              aria-label={`Download ${attachment.file_name}`}
                              title="Download attachment"
                            >
                              <Download size={14} />
                            </button>
                            {(canManage ||
                              attachment.uploaded_by === session?.user.id) && (
                              <button
                                className="task-comment-action-btn task-comment-action-delete"
                                type="button"
                                disabled={attachmentBusyId === attachment.id}
                                onClick={() => void handleRemoveAttachment(attachment)}
                                aria-label={`Remove ${attachment.file_name}`}
                                title="Remove attachment"
                              >
                                <Trash2 size={14} />
                              </button>
                            )}
                          </div>
                        </div>
                      ))}
                    </div>
                  )}
                  {canUploadAttachments && (
                    <label className="task-attachment-upload">
                      <input
                        type="file"
                        accept={TASK_ATTACHMENT_ACCEPT}
                        disabled={attachmentSaving}
                        onChange={(event) => {
                          const file = event.target.files?.[0]
                          event.target.value = ''
                          if (file) void handleUploadAttachment(file)
                        }}
                      />
                      <span className="task-drawer-add-btn">
                        <Upload size={14} />
                        {attachmentSaving ? 'Uploading…' : 'Upload attachment'}
                      </span>
                      <span className="task-drawer-muted">
                        PDF, images, text/CSV, Word or Excel files; up to{' '}
                        {formatFileSize(TASK_ATTACHMENT_MAX_SIZE)}.
                      </span>
                    </label>
                  )}
                  {attachmentPermissionError && (
                    <p className="task-drawer-error" role="alert">
                      Upload permission could not be checked:{' '}
                      {attachmentPermissionError}
                    </p>
                  )}
                </>
              )}
            </div>
          )}

          {/* ACTIVITY TAB */}
          {tab === 'activity' && (
            <div className="task-drawer-activity">
              {!activityLoaded ? (
                <div className="management-state"><span className="loading-spinner" aria-hidden="true" /></div>
              ) : activityError ? (
                <div className="form-alert" role="alert">
                  <AlertCircle size={16} aria-hidden="true" />
                  <span>{activityError}</span>
                  <button className="button-secondary" type="button" onClick={() => {
                    setActivityError(null)
                    setActivityLoaded(false)
                  }}>Try again</button>
                </div>
              ) : activity.length === 0 ? (
                <p className="task-drawer-muted task-drawer-empty-hint">No activity recorded yet.</p>
              ) : (
                <div className="task-activity-list">
                  {activity.map((item) => {
                    const person = item.actor_user_id
                      ? people.find((p) => p.user_id === item.actor_user_id)
                      : null
                    return (
                      <div key={item.id} className="task-activity-row">
                        <span className="task-activity-dot" aria-hidden="true" />
                        <div className="task-activity-content">
                          <span className="task-activity-label">
                            {activityEventLabels[item.event_type] ?? item.event_type}
                          </span>
                          {(item.old_value || item.new_value) && (
                            <span className="task-activity-change">
                              {item.old_value && <><span className="task-activity-old">{item.old_value}</span> →</>}
                              {item.new_value && <span className="task-activity-new"> {item.new_value}</span>}
                            </span>
                          )}
                          <span className="task-activity-meta">
                            {person ? personLabel(person) : item.actor_user_id ? `Member ${item.actor_user_id.slice(0, 8)}` : 'System'}
                            {' · '}
                            <time dateTime={item.created_at}>{formatTimestamp(item.created_at)}</time>
                          </span>
                        </div>
                      </div>
                    )
                  })}
                </div>
              )}
              {activityLoaded && !activityError && (
                <button className="task-drawer-add-btn" type="button" onClick={() => {
                  setActivityLoaded(false)
                  setActivityError(null)
                }}>
                  <RefreshCw size={13} /> Refresh
                </button>
              )}
            </div>
          )}
        </div>
      </div>
    </div>
  )
}
