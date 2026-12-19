import { z } from 'zod'
import { supabase } from './supabase'

export const projectStatuses = [
  'planned',
  'active',
  'on_hold',
  'completed',
  'cancelled',
] as const
export type ProjectStatus = (typeof projectStatuses)[number]

export const projectPriorities = ['low', 'normal', 'high', 'urgent'] as const
export type ProjectPriority = (typeof projectPriorities)[number]

export const projectRoles = [
  'owner',
  'manager',
  'team_leader',
  'lead',
  'contributor',
  'viewer',
] as const
export type ProjectRole = (typeof projectRoles)[number]

export const projectSchema = z.object({
  id: z.string().uuid(),
  organization_id: z.string().uuid(),
  name: z.string(),
  description: z.string().nullable(),
  status: z.enum([...projectStatuses, 'archived']),
  priority: z.enum(projectPriorities),
  department_id: z.string().uuid().nullable(),
  lead_employee_id: z.string().uuid().nullable(),
  starts_on: z.string().nullable(),
  ends_on: z.string().nullable(),
  archived_at: z.string().nullable(),
  archived_by: z.string().uuid().nullable(),
  created_at: z.string(),
  updated_at: z.string(),
})

export const projectProgressSchema = z.object({
  project_id: z.string().uuid(),
  total_tasks: z.number(),
  completed_tasks: z.number(),
  progress: z.number().int().min(0).max(100),
})

export const projectMemberSchema = z.object({
  organization_id: z.string().uuid(),
  project_id: z.string().uuid(),
  user_id: z.string().uuid(),
  project_role: z.enum(projectRoles),
  can_comment: z.boolean(),
  created_at: z.string(),
})

export const projectPersonSchema = z.object({
  user_id: z.string().uuid(),
  role_id: z.string().uuid(),
  role_key: z.enum(['owner', 'admin', 'manager', 'team_leader', 'member']),
  display_name: z.string().nullable(),
})

export type ProjectRecord = z.infer<typeof projectSchema>
export type ProjectProgress = z.infer<typeof projectProgressSchema>
export type ProjectMemberRecord = z.infer<typeof projectMemberSchema>
export type ProjectPerson = z.infer<typeof projectPersonSchema>

export function projectErrorMessage(error: unknown) {
  if (
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    error.code === '23505'
  ) {
    return 'That project already has a person assigned to this unique role.'
  }
  if (
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    error.code === '23503'
  ) {
    return 'Choose a department or person from this organization.'
  }
  return error instanceof Error
    ? error.message
    : 'The project request could not be completed.'
}

export async function loadProjectProgress(organizationId: string) {
  const { data, error } = await supabase.rpc('get_project_progress', {
    p_organization_id: organizationId,
  })
  if (error) throw error
  const parsed = z.array(projectProgressSchema).safeParse(data ?? [])
  if (!parsed.success) {
    throw new Error('Project progress data did not match the expected format.')
  }
  return new Map(parsed.data.map((entry) => [entry.project_id, entry]))
}

export async function hasProjectPermission(
  organizationId: string,
  permissionKey:
    | 'projects:manage'
    | 'projects:create_assigned'
    | 'memberships:manage'
    | 'tasks:read',
) {
  const { data, error } = await supabase.rpc('has_organization_permission', {
    p_organization_id: organizationId,
    p_permission_key: permissionKey,
  })
  if (error) throw error
  if (typeof data !== 'boolean') {
    throw new Error('The project permission response was invalid.')
  }
  return data
}

export async function canManageProject(
  organizationId: string,
  projectId: string,
) {
  const { data, error } = await supabase.rpc('can_manage_project', {
    p_organization_id: organizationId,
    p_project_id: projectId,
  })
  if (error) throw error
  if (typeof data !== 'boolean') {
    throw new Error('The project authorization response was invalid.')
  }
  return data
}

export async function canManageProjectTasks(
  organizationId: string,
  projectId: string,
) {
  const { data, error } = await supabase.rpc('can_manage_project_tasks', {
    p_organization_id: organizationId,
    p_project_id: projectId,
  })
  if (error) throw error
  if (typeof data !== 'boolean') {
    throw new Error('The task authorization response was invalid.')
  }
  return data
}

export async function canManageProjectMemberships(
  organizationId: string,
  projectId: string,
) {
  const { data, error } = await supabase.rpc(
    'can_manage_project_membership',
    {
      p_organization_id: organizationId,
      p_project_id: projectId,
      p_user_id: null,
      p_old_role: null,
      p_new_role: null,
    },
  )
  if (error) throw error
  if (typeof data !== 'boolean') {
    throw new Error('The project membership authorization response was invalid.')
  }
  return data
}

export async function setProjectMemberCommentPermission(
  organizationId: string,
  projectId: string,
  userId: string,
  canComment: boolean,
) {
  const { error } = await supabase.rpc(
    'set_project_member_comment_permission',
    {
      p_organization_id: organizationId,
      p_project_id: projectId,
      p_user_id: userId,
      p_can_comment: canComment,
    },
  )
  if (error) throw error
}

export async function deleteProjectWithAttachments(
  organizationId: string,
  projectId: string,
) {
  const { data, error } = await supabase.functions.invoke<{ deleted: boolean }>(
    'delete-project',
    { body: { organization_id: organizationId, project_id: projectId } },
  )
  if (error) throw error
  if (data?.deleted !== true) {
    throw new Error('The project deletion response was invalid.')
  }
}

export async function loadOrganizationProjectPeople(organizationId: string) {
  const { data: memberships, error: membershipError } = await supabase
    .from('organization_memberships')
    .select('user_id, role_id')
    .eq('organization_id', organizationId)
  if (membershipError) throw membershipError

  const membershipRows = z
    .array(z.object({ user_id: z.string().uuid(), role_id: z.string().uuid() }))
    .parse(memberships ?? [])
  if (membershipRows.length === 0) return []

  const roleIds = [...new Set(membershipRows.map((row) => row.role_id))]
  const userIds = [...new Set(membershipRows.map((row) => row.user_id))]
  const [roleResult, profileResult] = await Promise.all([
    supabase
      .from('organization_roles')
      .select('id, role_key')
      .eq('organization_id', organizationId)
      .in('id', roleIds),
    supabase.from('profiles').select('user_id, display_name').in('user_id', userIds),
  ])
  if (roleResult.error) throw roleResult.error
  if (profileResult.error) throw profileResult.error

  const roles = z
    .array(
      z.object({
        id: z.string().uuid(),
        role_key: z.enum(['owner', 'admin', 'manager', 'team_leader', 'member']),
      }),
    )
    .parse(roleResult.data ?? [])
  const profiles = z
    .array(
      z.object({
        user_id: z.string().uuid(),
        display_name: z.string().nullable(),
      }),
    )
    .parse(profileResult.data ?? [])
  const roleById = new Map(roles.map((role) => [role.id, role.role_key]))
  const nameByUserId = new Map(
    profiles.map((profile) => [profile.user_id, profile.display_name]),
  )

  return membershipRows.map((membership) => {
    const roleKey = roleById.get(membership.role_id)
    if (!roleKey) {
      throw new Error('An organization member has an invalid role assignment.')
    }
    return {
      user_id: membership.user_id,
      role_id: membership.role_id,
      role_key: roleKey,
      display_name: nameByUserId.get(membership.user_id) ?? null,
    }
  })
}

