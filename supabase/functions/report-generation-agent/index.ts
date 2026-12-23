import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const corsHeaders = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-agent-cron-secret', 'Access-Control-Allow-Methods': 'POST, OPTIONS' }
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, 'Content-Type': 'application/json' } })

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return json({ error: 'Method not allowed' }, 405)
  const url = Deno.env.get('SUPABASE_URL')!
  const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } })
  const cronSecret = Deno.env.get('AGENT_CRON_SECRET')
  const cronCall = Boolean(cronSecret && req.headers.get('x-agent-cron-secret') === cronSecret)
  let organizationIds: string[] = []
  let initiatedBy: string | null = null
  let triggerSource: 'manual' | 'schedule' = cronCall ? 'schedule' : 'manual'
  let reportType: 'daily' | 'weekly' | 'on_demand' = 'on_demand'
  try {
    const body = await req.json().catch(() => ({}))
    reportType = body.report_type === 'daily' || body.report_type === 'weekly' ? body.report_type : 'on_demand'
    if (cronCall) {
      if (body.organization_id) organizationIds = [String(body.organization_id)]
      else {
        const { data, error } = await admin.from('organizations').select('id')
        if (error) throw error
        organizationIds = (data ?? []).map((row) => row.id)
      }
    } else {
      const authHeader = req.headers.get('Authorization') ?? ''
      if (!authHeader.startsWith('Bearer ')) return json({ error: 'Authentication required' }, 401)
      const caller = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, { global: { headers: { Authorization: authHeader } }, auth: { persistSession: false } })
      const { data: userData, error: userError } = await caller.auth.getUser()
      if (userError || !userData.user) return json({ error: 'Invalid session' }, 401)
      initiatedBy = userData.user.id
      const organizationId = String(body.organization_id ?? '')
      if (!organizationId) return json({ error: 'organization_id is required' }, 400)
      const { data: allowed, error: permissionError } = await caller.rpc('has_organization_permission', { p_organization_id: organizationId, p_permission_key: 'agents:run' })
      if (permissionError) throw permissionError
      if (allowed !== true) return json({ error: 'You do not have permission to run this agent.' }, 403)
      organizationIds = [organizationId]
    }

    const results = []
    for (const organizationId of organizationIds) {
      const { data: run, error: runError } = await admin.from('agent_runs').insert({ organization_id: organizationId, agent_key: 'report_generator', trigger_source: triggerSource, initiated_by: initiatedBy }).select('id').single()
      if (runError) throw runError
      try {
        const { data: tasks, error: taskError } = await admin.from('tasks').select('id, project_id, title, status, priority, due_at, assignee_user_id').eq('organization_id', organizationId).limit(10000)
        if (taskError) throw taskError
        const { data: projects, error: projectError } = await admin.from('projects').select('id, name, status, ends_on').eq('organization_id', organizationId)
        if (projectError) throw projectError
        const all = tasks ?? []
        const completed = all.filter((task) => task.status === 'done').length
        const cancelled = all.filter((task) => task.status === 'cancelled').length
        const overdue = all.filter((task) => task.status !== 'done' && task.status !== 'cancelled' && task.due_at && new Date(task.due_at).getTime() < Date.now()).length
        const blocked = all.filter((task) => task.status === 'blocked').length
        const open = all.filter((task) => !['done', 'cancelled'].includes(task.status)).length
        const activeProjects = (projects ?? []).filter((project) => project.status === 'active').length
        const progress = all.length ? Math.round((completed / all.length) * 100) : 0
        const byProject = (projects ?? []).map((project) => {
          const projectTasks = all.filter((task) => task.project_id === project.id)
          const projectDone = projectTasks.filter((task) => task.status === 'done').length
          return { project_id: project.id, project_name: project.name, status: project.status, total_tasks: projectTasks.length, completed_tasks: projectDone, progress_percent: projectTasks.length ? Math.round(projectDone / projectTasks.length * 100) : 0, blocked_tasks: projectTasks.filter((task) => task.status === 'blocked').length }
        })
        const insights = []
        if (overdue > 0) insights.push(`${overdue} task(s) are overdue and need follow-up.`)
        if (blocked > 0) insights.push(`${blocked} task(s) are blocked; review dependencies and ownership.`)
        if (progress < 50 && all.length > 0) insights.push(`Overall task completion is ${progress}%; review priorities and delivery dates.`)
        if (!insights.length) insights.push('No major task delivery risks were detected in the current snapshot.')
        const summary = `Across ${projects?.length ?? 0} project(s), ${completed} of ${all.length} tasks are complete (${progress}%). ${open} remain open, including ${overdue} overdue and ${blocked} blocked.`
        const today = new Date()
        const end = new Date(Date.UTC(today.getUTCFullYear(), today.getUTCMonth(), today.getUTCDate()))
        const start = new Date(end)
        if (reportType === 'weekly') start.setUTCDate(start.getUTCDate() - 6)
        const { data: report, error: reportError } = await admin.from('automated_reports').insert({ organization_id: organizationId, report_type: reportType, period_start: start.toISOString().slice(0, 10), period_end: end.toISOString().slice(0, 10), title: `${reportType === 'weekly' ? 'Weekly' : reportType === 'daily' ? 'Daily' : 'On-demand'} project health report`, summary, metrics: { total_tasks: all.length, completed_tasks: completed, open_tasks: open, overdue_tasks: overdue, blocked_tasks: blocked, cancelled_tasks: cancelled, completion_percent: progress, active_projects: activeProjects, projects: byProject, insights }, generated_by: initiatedBy }).select('id').single()
        if (reportError) throw reportError
        await admin.from('agent_runs').update({ status: 'succeeded', finished_at: new Date().toISOString(), summary, result: { report_id: report.id, total_tasks: all.length, completion_percent: progress } }).eq('id', run.id)
        results.push({ organization_id: organizationId, run_id: run.id, report_id: report.id, total_tasks: all.length, completion_percent: progress })
      } catch (error) {
        await admin.from('agent_runs').update({ status: 'failed', finished_at: new Date().toISOString(), error_message: error instanceof Error ? error.message.slice(0, 1000) : 'Agent failed' }).eq('id', run.id)
        throw error
      }
    }
    return json({ success: true, results })
  } catch (error) {
    return json({ error: error instanceof Error ? error.message : 'Report generation failed' }, 500)
  }
})
