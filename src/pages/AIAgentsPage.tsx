import { useCallback, useEffect, useState } from 'react'
import { Activity, AlertTriangle, Bot, CheckCircle2, Clock3, Download, FileBarChart2, Play, RefreshCw, ShieldAlert } from 'lucide-react'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import { downloadReportCsv, downloadReportPdf } from '../lib/reportDownload'
import { supabase } from '../lib/supabase'

type AgentRun = { id: string; agent_key: string; status: string; trigger_source: string; started_at: string; finished_at: string | null; summary: string | null; error_message: string | null }
type AgentAlert = { id: string; severity: string; alert_type: string; title: string; details: string; detected_at: string }
type AutomatedReport = { id: string; report_type: string; title: string; summary: string; generated_at: string; metrics: Record<string, unknown> }

function formatDate(value: string) {
  return new Date(value).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' })
}
function metric(value: unknown) { return typeof value === 'number' ? value : 0 }

export default function AIAgentsPage() {
  const { selectedOrganization } = useOrganizationAccess()
  const organizationId = selectedOrganization?.id
  const [runs, setRuns] = useState<AgentRun[]>([])
  const [alerts, setAlerts] = useState<AgentAlert[]>([])
  const [reports, setReports] = useState<AutomatedReport[]>([])
  const [loading, setLoading] = useState(true)
  const [running, setRunning] = useState<'task_monitor' | 'report_generator' | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const [expandedReport, setExpandedReport] = useState<string | null>(null)

  const loadData = useCallback(async () => {
    if (!organizationId) { setLoading(false); return }
    setLoading(true)
    setError(null)
    const [runResult, alertResult, reportResult] = await Promise.all([
      supabase.from('agent_runs').select('id, agent_key, status, trigger_source, started_at, finished_at, summary, error_message').eq('organization_id', organizationId).order('started_at', { ascending: false }).limit(12),
      supabase.from('agent_alerts').select('id, severity, alert_type, title, details, detected_at').eq('organization_id', organizationId).order('detected_at', { ascending: false }).limit(20),
      supabase.from('automated_reports').select('id, report_type, title, summary, generated_at, metrics').eq('organization_id', organizationId).order('generated_at', { ascending: false }).limit(10),
    ])
    const failure = runResult.error ?? alertResult.error ?? reportResult.error
    if (failure) setError(failure.message)
    setRuns((runResult.data ?? []) as AgentRun[])
    setAlerts((alertResult.data ?? []) as AgentAlert[])
    setReports((reportResult.data ?? []) as AutomatedReport[])
    setLoading(false)
  }, [organizationId])

  useEffect(() => { void loadData() }, [loadData])

  async function runAgent(agent: 'task_monitor' | 'report_generator', reportType?: 'daily' | 'weekly' | 'on_demand') {
    if (!organizationId || running) return
    setRunning(agent)
    setError(null)
    setNotice(null)
    const functionName = agent === 'task_monitor' ? 'task-monitor-agent' : 'report-generation-agent'
    const { data, error: invokeError } = await supabase.functions.invoke(functionName, {
      body: { organization_id: organizationId, report_type: reportType ?? 'on_demand' },
    })
    if (invokeError) {
      setError(invokeError.message || 'The agent could not be started. Check its Edge Function deployment and permissions.')
    } else if (data?.error) {
      setError(String(data.error))
    } else {
      setNotice(agent === 'task_monitor' ? 'Task monitoring completed. New alerts are now listed below.' : 'Your project health report has been generated and saved.')
      await loadData()
    }
    setRunning(null)
  }

  if (!organizationId) return <main className="dashboard-content"><p>Select an organization to open AI agents.</p></main>

  return (
    <main className="dashboard-content workforce-page ai-agents-page">
      <header className="management-header">
        <div>
          <span className="eyebrow">AUTOMATED WORK INTELLIGENCE</span>
          <h1><Bot size={25} /> AI Agents</h1>
          <p>Monitor delivery risks and generate project health reports from your organization’s live task data.</p>
        </div>
        <button className="secondary-button" type="button" onClick={() => void loadData()} disabled={loading || Boolean(running)}><RefreshCw size={15} /> Refresh</button>
      </header>
      <div className="ai-agent-disclaimer"><ShieldAlert size={17} /><span>Agents analyse existing CLYVORA records. They do not edit tasks or change project data. Runs are recorded for review.</span></div>
      {error && <div className="dashboard-error" role="alert">{error}</div>}
      {notice && <p className="form-alert success" role="status">{notice}</p>}

      <section className="ai-agent-grid">
        <article className="management-panel ai-agent-card">
          <div className="ai-agent-card-icon"><Activity size={20} /></div>
          <div className="ai-agent-card-copy"><span className="eyebrow">AGENT 01</span><h2>Task Monitoring Agent</h2><p>Checks overdue, blocked and stalled tasks, plus projects approaching their deadlines.</p></div>
          <ul><li>Overdue task detection</li><li>Blocked and stalled task alerts</li><li>Project deadline risk checks</li></ul>
          <button className="primary-button" type="button" onClick={() => void runAgent('task_monitor')} disabled={Boolean(running)}><Play size={15} /> {running === 'task_monitor' ? 'Monitoring…' : 'Run monitoring now'}</button>
        </article>
        <article className="management-panel ai-agent-card">
          <div className="ai-agent-card-icon"><FileBarChart2 size={20} /></div>
          <div className="ai-agent-card-copy"><span className="eyebrow">AGENT 02</span><h2>Report Generation Agent</h2><p>Calculates completion, open work, overdue items, blockers and project-level progress.</p></div>
          <ul><li>Organization-wide task summary</li><li>Project-by-project progress</li><li>Actionable delivery insights</li></ul>
          <div className="ai-agent-report-actions">
            <button className="primary-button" type="button" onClick={() => void runAgent('report_generator', 'daily')} disabled={Boolean(running)}><Play size={15} /> {running === 'report_generator' ? 'Generating…' : 'Generate daily report'}</button>
            <button className="secondary-button" type="button" onClick={() => void runAgent('report_generator', 'weekly')} disabled={Boolean(running)}>Generate weekly</button>
          </div>
        </article>
      </section>

      <section className="management-panel workforce-section">
        <div className="ai-agent-section-heading"><h2><AlertTriangle size={18} /> Monitoring alerts</h2><span>{alerts.length} recent</span></div>
        {loading ? <p className="workforce-muted">Loading agent activity…</p> : alerts.length === 0 ? <p className="workforce-muted">No alerts yet. Run the Task Monitoring Agent to check current tasks.</p> : <div className="ai-agent-list">{alerts.map((alert) => <article className="ai-agent-list-item" key={alert.id}><span className={`ai-agent-severity ${alert.severity}`}>{alert.severity}</span><div><strong>{alert.title}</strong><p>{alert.details}</p><small>{formatDate(alert.detected_at)}</small></div></article>)}</div>}
      </section>

      <section className="management-panel workforce-section">
        <div className="ai-agent-section-heading"><h2><FileBarChart2 size={18} /> Generated reports</h2><span>{reports.length} saved</span></div>
        {loading ? <p className="workforce-muted">Loading reports…</p> : reports.length === 0 ? <p className="workforce-muted">No reports generated yet. Run the Report Generation Agent to create the first report.</p> : <div className="ai-agent-list">{reports.map((report) => <article className="ai-agent-report" key={report.id}><div className="ai-agent-report-header" style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: '0.75rem', flexWrap: 'wrap' }}><button type="button" className="ai-agent-report-toggle" onClick={() => setExpandedReport(expandedReport === report.id ? null : report.id)}><span><strong>{report.title}</strong><small>{formatDate(report.generated_at)}</small></span><span>{expandedReport === report.id ? 'Hide details' : 'View report'}</span></button><div style={{ display: 'flex', gap: '0.5rem' }}><button type="button" className="secondary-button" onClick={() => downloadReportPdf(report, selectedOrganization?.name ?? 'Organization')} aria-label={`Download ${report.title} as PDF`}><Download size={14} /> PDF</button><button type="button" className="secondary-button" onClick={() => downloadReportCsv(report, selectedOrganization?.name ?? 'Organization')} aria-label={`Download ${report.title} as CSV`}><Download size={14} /> CSV</button></div></div><p>{report.summary}</p>{expandedReport === report.id && <div className="ai-agent-report-metrics"><div><strong>{metric(report.metrics.total_tasks)}</strong><small>Total tasks</small></div><div><strong>{metric(report.metrics.completed_tasks)}</strong><small>Completed</small></div><div><strong>{metric(report.metrics.overdue_tasks)}</strong><small>Overdue</small></div><div><strong>{metric(report.metrics.blocked_tasks)}</strong><small>Blocked</small></div><div><strong>{metric(report.metrics.completion_percent)}%</strong><small>Completion</small></div>{Array.isArray(report.metrics.insights) && <ul>{(report.metrics.insights as string[]).map((insight) => <li key={insight}>{insight}</li>)}</ul>}</div>}</article>)}</div>}
      </section>

      <section className="management-panel workforce-section">
        <div className="ai-agent-section-heading"><h2><Clock3 size={18} /> Recent agent runs</h2><span>{runs.length} recorded</span></div>
        {loading ? <p className="workforce-muted">Loading run history…</p> : runs.length === 0 ? <p className="workforce-muted">No agent runs recorded yet.</p> : <div className="ai-agent-list">{runs.map((run) => <article className="ai-agent-run" key={run.id}><span className={`ai-agent-run-status ${run.status}`}>{run.status === 'succeeded' ? <CheckCircle2 size={15} /> : run.status === 'failed' ? <AlertTriangle size={15} /> : <Clock3 size={15} />}{run.status}</span><div><strong>{run.agent_key === 'task_monitor' ? 'Task Monitoring Agent' : 'Report Generation Agent'}</strong><p>{run.summary ?? run.error_message ?? 'Run started'}</p><small>{formatDate(run.started_at)} · {run.trigger_source}</small></div></article>)}</div>}
      </section>
    </main>
  )
}
