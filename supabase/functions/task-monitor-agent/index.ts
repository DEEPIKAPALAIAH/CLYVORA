
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-agent-cron-secret',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  })

const now = () => new Date()

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }

  if (req.method !== 'POST') {
    return json({ error: 'Method not allowed' }, 405)
  }

  const url = Deno.env.get('SUPABASE_URL')!
  const rawSecretKeys = Deno.env.get('SUPABASE_SECRET_KEYS')
  if (!rawSecretKeys) {
    return json({ error: 'SUPABASE_SECRET_KEYS is missing' }, 500)
  }

  let secretKey: string | undefined
  try {
    const parsedKeys = JSON.parse(rawSecretKeys) as { default?: string }
    secretKey = parsedKeys?.default
  } catch {
    return json({ error: 'SUPABASE_SECRET_KEYS is not valid JSON' }, 500)
  }

  if (!secretKey) {
    return json({ error: 'SUPABASE_SECRET_KEYS.default is missing' }, 500)
  }

  const cronSecret = Deno.env.get('AGENT_CRON_SECRET')
  const authHeader = req.headers.get('Authorization') ?? ''

  const cronCall = Boolean(
    cronSecret &&
    req.headers.get('x-agent-cron-secret') === cronSecret
  )

  const admin = createClient(url, secretKey, {
    auth: { persistSession: false },
  })

  let initiatedBy: string | null = null
  let organizationIds: string[] = []
  const triggerSource: 'manual' | 'schedule' = cronCall
    ? 'schedule'
    : 'manual'

  try {
    const body = await req.json().catch(() => ({}))

    if (cronCall) {
      if (body.organization_id) {
        organizationIds = [String(body.organization_id)]
      } else {
        const { data, error } = await admin
          .from('organizations')
          .select('id')

        if (error) throw error

        organizationIds = (data ?? []).map((row) => row.id)
      }
    } else {
      if (!authHeader.startsWith('Bearer ')) {
        return json({ error: 'Authentication required' }, 401)
      }

      const caller = createClient(
        url,
        Deno.env.get('SUPABASE_ANON_KEY')!,
        {
          global: { headers: { Authorization: authHeader } },
          auth: { persistSession: false },
        }
      )

      const { data: userData, error: userError } =
        await caller.auth.getUser()

      if (userError || !userData.user) {
        return json({ error: 'Invalid session' }, 401)
      }

      initiatedBy = userData.user.id

      const organizationId = String(body.organization_id ?? '')

      if (!organizationId) {
        return json({ error: 'organization_id is required' }, 400)
      }

      const { data: allowed, error: permissionError } =
        await caller.rpc('has_organization_permission', {
          p_organization_id: organizationId,
          p_permission_key: 'agents:run',
        })

      if (permissionError) throw permissionError

      if (allowed !== true) {
        return json({
          error: 'You do not have permission to run this agent.',
        }, 403)
      }

      organizationIds = [organizationId]
    }

    const results = []

    for (const organizationId of organizationIds) {
      const { data: run, error: runError } = await admin
        .from('agent_runs')
        .insert({
          organization_id: organizationId,
          agent_key: 'task_monitor',
          trigger_source: triggerSource,
          initiated_by: initiatedBy,
        })
        .select('id')
        .single()

      if (runError) throw runError

      try {
        const { data: tasks, error: taskError } = await admin
          .from('tasks')
          .select(
            'id, organization_id, project_id, title, status, due_at, updated_at'
          )
          .eq('organization_id', organizationId)
          .in('status', ['todo', 'in_progress', 'blocked'])
          .limit(5000)

        if (taskError) throw taskError

        const { data: projects, error: projectError } = await admin
          .from('projects')
          .select('id, name, ends_on, status')
          .eq('organization_id', organizationId)
          .in('status', ['planned', 'active', 'on_hold'])

        if (projectError) throw projectError

        const projectById = new Map(
          (projects ?? []).map((p) => [p.id, p])
        )

        const { data: adminRoles, error: roleError } = await admin
          .from('organization_roles')
          .select('id')
          .eq('organization_id', organizationId)
          .in('role_key', ['owner', 'admin'])

        if (roleError) throw roleError

        const { data: managers, error: managerError } = await admin
          .from('organization_memberships')
          .select('user_id')
          .eq('organization_id', organizationId)
          .in(
            'role_id',
            (adminRoles ?? []).map((role) => role.id)
          )

        if (managerError) throw managerError

        const notifyManagers = async (
          alertId: string,
          details: string
        ) => {
          for (const manager of managers ?? []) {
            const { error: notificationError } = await admin.rpc(
              'write_notification',
              {
                p_organization_id: organizationId,
                p_recipient_user_id: manager.user_id,
                p_event_type: 'organization_event',
                p_source_type: 'organization_event',
                p_source_event_id: alertId,
                p_title: 'CLYVORA task monitoring alert',
                p_body: details,
                p_target_path: '/app/agents',
              }
            )

            if (notificationError) throw notificationError
          }
        }

        const detected: Array<Record<string, unknown>> = []
        const current = now()

        for (const task of tasks ?? []) {
          const project = projectById.get(task.project_id)

          if (!project) continue

          const due = task.due_at
            ? new Date(task.due_at)
            : null

          const updated = new Date(task.updated_at)

          let alertType: string | null = null
          let severity = 'warning'
          let details = ''

          if (due && due < current) {
            alertType = 'overdue_task'
            severity = 'critical'

            details = `Task “${task.title}” is overdue. Its due date was ${due.toLocaleDateString('en-US')}.`
          } else if (task.status === 'blocked') {
            alertType = 'blocked_task'
            severity = 'critical'

            details = `Task “${task.title}” is currently blocked and may delay ${project.name}.`
          } else if (
            task.status === 'in_progress' &&
            updated.getTime() <
            current.getTime() - 3 * 86400000
          ) {
            alertType = 'stale_task'

            details = `Task “${task.title}” has had no recorded update for more than 3 days.`
          }

          if (!alertType) continue

          const alertKey = `${alertType}:${task.id}`

          const { data: alert, error: alertError } = await admin
            .from('agent_alerts')
            .upsert(
              {
                organization_id: organizationId,
                alert_key: alertKey,
                task_id: task.id,
                project_id: task.project_id,
                severity,
                alert_type: alertType,
                title:
                  alertType === 'overdue_task'
                    ? 'Overdue task detected'
                    : alertType === 'blocked_task'
                      ? 'Blocked task detected'
                      : 'Task may be stalled',
                details,
              },
              {
                onConflict: 'organization_id,alert_key',
                ignoreDuplicates: true,
              }
            )
            .select('id')
            .maybeSingle()

          if (alertError) throw alertError

          if (alert) {
            detected.push({
              id: alert.id,
              type: alertType,
              severity,
              task_id: task.id,
            })

            await notifyManagers(alert.id, details)
          }
        }

        for (const project of projects ?? []) {
          if (!project.ends_on) continue

          const daysLeft = Math.ceil(
            (
              new Date(`${project.ends_on}T00:00:00Z`).getTime() -
              current.getTime()
            ) / 86400000
          )

          if (daysLeft < 0 || daysLeft > 7) continue

          const projectTasks = (tasks ?? []).filter(
            (task) => task.project_id === project.id
          )

          const blocked = projectTasks.filter(
            (task) => task.status === 'blocked'
          ).length

          const alertKey =
            `project_deadline_risk:${project.id}:${project.ends_on}`

          const details =
            `Project “${project.name}” is due in ${daysLeft} day(s) and has ${blocked} blocked and ${projectTasks.length} open task(s). Review the remaining work.`

          const { data: alert, error: alertError } = await admin
            .from('agent_alerts')
            .upsert(
              {
                organization_id: organizationId,
                alert_key: alertKey,
                project_id: project.id,
                severity: 'warning',
                alert_type: 'project_deadline_risk',
                title: 'Project deadline approaching',
                details,
              },
              {
                onConflict: 'organization_id,alert_key',
                ignoreDuplicates: true,
              }
            )
            .select('id')
            .maybeSingle()

          if (alertError) throw alertError

          if (alert) {
            detected.push({
              id: alert.id,
              type: 'project_deadline_risk',
              project_id: project.id,
            })

            await notifyManagers(alert.id, details)
          }
        }

        const summary =
          `Checked ${(tasks ?? []).length} open tasks and ${(projects ?? []).length} active/planned projects; created ${detected.length} new alert(s).`

        const { error: updateError } = await admin
          .from('agent_runs')
          .update({
            status: 'succeeded',
            finished_at: new Date().toISOString(),
            summary,
            result: {
              tasks_checked: (tasks ?? []).length,
              projects_checked: (projects ?? []).length,
              alerts_created: detected.length,
            },
          })
          .eq('id', run.id)

        if (updateError) throw updateError

        results.push({
          organization_id: organizationId,
          run_id: run.id,
          tasks_checked: (tasks ?? []).length,
          alerts_created: detected.length,
        })

      } catch (error) {
        const message = error instanceof Error
          ? error.message
          : JSON.stringify(error)

        console.error(
          'Task monitoring organization error:',
          message
        )

        await admin
          .from('agent_runs')
          .update({
            status: 'failed',
            finished_at: new Date().toISOString(),
            error_message: message.slice(0, 1000),
          })
          .eq('id', run.id)

        throw new Error(message)
      }
    }

    return json({ success: true, results })

  } catch (error) {
    const message = error instanceof Error
      ? error.message
      : JSON.stringify(error)

    console.error('Task monitoring failed:', message)

    return json({ error: message }, 500)
  }
})
