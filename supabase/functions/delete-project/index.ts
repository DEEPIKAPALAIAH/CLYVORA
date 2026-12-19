import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { resolveAppUrl } from '../_shared/appUrl.ts'

const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
const attachmentBucket = 'task-attachments'
const pageSize = 1000

function jsonResponse(body: Record<string, unknown>, status: number, origin: string) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json',
      'Access-Control-Allow-Origin': origin,
      'Access-Control-Allow-Headers':
        'authorization, x-client-info, apikey, content-type',
      'Access-Control-Allow-Methods': 'POST, OPTIONS',
      Vary: 'Origin',
    },
  })
}

Deno.serve(async (request) => {
  let appOrigin: string
  try {
    appOrigin = resolveAppUrl(
      Deno.env.get('APP_URL'),
      Deno.env.get('SUPABASE_URL'),
    )
  } catch {
    return new Response('Project deletion service is not configured.', {
      status: 500,
    })
  }

  const requestOrigin = request.headers.get('origin')
  if (requestOrigin && requestOrigin !== appOrigin) {
    return new Response('Origin is not allowed.', { status: 403 })
  }
  if (request.method === 'OPTIONS') {
    return new Response('ok', {
      headers: {
        'Access-Control-Allow-Origin': appOrigin,
        'Access-Control-Allow-Headers':
          'authorization, x-client-info, apikey, content-type',
        'Access-Control-Allow-Methods': 'POST, OPTIONS',
        Vary: 'Origin',
      },
    })
  }
  if (request.method !== 'POST') {
    return jsonResponse({ message: 'Method not allowed.' }, 405, appOrigin)
  }

  const authorization = request.headers.get('authorization')
  const bearerMatch = authorization?.match(/^Bearer\s+(.+)$/i)
  if (!bearerMatch) {
    return jsonResponse({ message: 'Authentication is required.' }, 401, appOrigin)
  }

  let body: Record<string, unknown>
  try {
    const parsed: unknown = await request.json()
    if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
      return jsonResponse({ message: 'The project request is invalid.' }, 400, appOrigin)
    }
    body = parsed as Record<string, unknown>
  } catch {
    return jsonResponse({ message: 'The project request is invalid.' }, 400, appOrigin)
  }

  const organizationId =
    typeof body.organization_id === 'string' ? body.organization_id : ''
  const projectId = typeof body.project_id === 'string' ? body.project_id : ''
  if (!uuidPattern.test(organizationId) || !uuidPattern.test(projectId)) {
    return jsonResponse({ message: 'The project request is invalid.' }, 400, appOrigin)
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL')
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY')
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return jsonResponse(
      { message: 'Project deletion service is not configured.' },
      500,
      appOrigin,
    )
  }

  const caller = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { autoRefreshToken: false, persistSession: false },
  })
  const { data: userData, error: userError } = await caller.auth.getUser(
    bearerMatch[1],
  )
  if (userError || !userData.user) {
    return jsonResponse({ message: 'Authentication is required.' }, 401, appOrigin)
  }

  const { data: canManage, error: permissionError } = await caller.rpc(
    'can_manage_project',
    {
      p_organization_id: organizationId,
      p_project_id: projectId,
    },
  )
  if (permissionError) {
    console.error('Project deletion permission check failed.', permissionError.code)
    return jsonResponse({ message: 'Project deletion could not be authorized.' }, 500, appOrigin)
  }
  if (canManage !== true) {
    return jsonResponse({ message: 'You cannot delete this project.' }, 403, appOrigin)
  }

  const { error: cleanupLockError } = await caller.rpc(
    'begin_project_attachment_cleanup',
    {
      p_organization_id: organizationId,
      p_project_id: projectId,
    },
  )
  if (cleanupLockError) {
    console.error('Project attachment cleanup could not be locked.', cleanupLockError.code)
    return jsonResponse(
      { message: 'Project attachment cleanup could not be started.' },
      cleanupLockError.code === '42501' ? 403 : 500,
      appOrigin,
    )
  }

  const { data: project, error: projectError } = await caller
    .from('projects')
    .select('id')
    .eq('organization_id', organizationId)
    .eq('id', projectId)
    .maybeSingle()
  if (projectError) {
    console.error('Project lookup failed.', projectError.code)
    return jsonResponse({ message: 'The project could not be verified.' }, 500, appOrigin)
  }
  if (!project) {
    return jsonResponse({ message: 'The project is unavailable.' }, 404, appOrigin)
  }

  const taskIds: string[] = []
  for (let offset = 0; ; offset += pageSize) {
    const { data: tasks, error: tasksError } = await caller
      .from('tasks')
      .select('id')
      .eq('organization_id', organizationId)
      .eq('project_id', projectId)
      .order('id')
      .range(offset, offset + pageSize - 1)
    if (tasksError) {
      console.error('Project task enumeration failed.', tasksError.code)
      return jsonResponse({ message: 'Project attachments could not be enumerated.' }, 500, appOrigin)
    }
    taskIds.push(...(tasks ?? []).map((task) => task.id))
    if (!tasks || tasks.length < pageSize) break
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  })
  const objectPaths: string[] = []
  for (const taskId of taskIds) {
    for (let offset = 0; ; offset += pageSize) {
      const { data: objects, error: listError } = await admin.storage
        .from(attachmentBucket)
        .list(`${organizationId}/${taskId}`, {
          limit: pageSize,
          offset,
          sortBy: { column: 'name', order: 'asc' },
        })
      if (listError) {
        console.error('Project attachment listing failed.', listError.name)
        return jsonResponse({ message: 'Project attachments could not be listed.' }, 502, appOrigin)
      }
      objectPaths.push(
        ...(objects ?? [])
          .filter((object) => object.id !== null)
          .map((object) => `${organizationId}/${taskId}/${object.name}`),
      )
      if (!objects || objects.length < pageSize) break
    }
  }

  for (let offset = 0; offset < objectPaths.length; offset += 100) {
    const { error: removeError } = await admin.storage
      .from(attachmentBucket)
      .remove(objectPaths.slice(offset, offset + 100))
    if (removeError) {
      console.error('Project attachment cleanup failed.', removeError.name)
      return jsonResponse(
        { message: 'Some attachments could not be removed; retry project deletion.' },
        502,
        appOrigin,
      )
    }
  }

  const { data: remainingAttachments, error: remainingError } = await caller
    .from('task_attachments')
    .select('id')
    .eq('organization_id', organizationId)
    .eq('project_id', projectId)
    .limit(1)
  if (remainingError) {
    console.error('Project attachment verification failed.', remainingError.code)
    return jsonResponse({ message: 'Attachment cleanup could not be verified.' }, 500, appOrigin)
  }
  if (remainingAttachments?.length) {
    return jsonResponse(
      { message: 'Some attachments remain; retry project deletion.' },
      409,
      appOrigin,
    )
  }

  const { data: deleted, error: deleteError } = await caller.rpc(
    'delete_project_after_attachment_cleanup',
    {
      p_organization_id: organizationId,
      p_project_id: projectId,
    },
  )
  if (deleteError) {
    console.error('Project deletion failed.', deleteError.code)
    return jsonResponse(
      { message: 'The project could not be deleted after attachment cleanup.' },
      deleteError.code === '23503' ? 409 : 500,
      appOrigin,
    )
  }
  if (deleted !== true) {
    return jsonResponse({ message: 'The project could not be deleted.' }, 409, appOrigin)
  }

  return jsonResponse({ deleted: true }, 200, appOrigin)
})
