export type ReportProjectMetric = {
  project_id?: string
  project_name?: string
  status?: string
  total_tasks?: number
  completed_tasks?: number
  progress_percent?: number
  blocked_tasks?: number
}

export type DownloadableReport = {
  id: string
  report_type: string
  title: string
  summary: string
  generated_at: string
  metrics: Record<string, unknown>
}

function escapeCsvCell(value: unknown): string {
  const str = value === null || value === undefined ? '' : String(value)
  if (/[",\r\n]/.test(str)) {
    return `"${str.replace(/"/g, '""')}"`
  }
  return str
}

function escapeHtml(value: unknown): string {
  const str = value === null || value === undefined ? '' : String(value)
  return str
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;')
}

function num(value: unknown): number {
  return typeof value === 'number' && Number.isFinite(value) ? value : 0
}

function getProjects(metrics: Record<string, unknown>): ReportProjectMetric[] {
  return Array.isArray(metrics.projects) ? (metrics.projects as ReportProjectMetric[]) : []
}

function getInsights(metrics: Record<string, unknown>): string[] {
  const raw = Array.isArray(metrics.insights)
    ? metrics.insights
    : Array.isArray(metrics.recommendations)
      ? metrics.recommendations
      : []
  return raw.filter((item): item is string => typeof item === 'string' && item.trim().length > 0)
}

function sanitizeFilename(name: string): string {
  return name.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '') || 'clyvora-report'
}

export function downloadReportCsv(report: DownloadableReport, organizationName: string) {
  const m = report.metrics ?? {}
  const projects = getProjects(m)
  const insights = getInsights(m)
  const rows: string[][] = [
    ['CLYVORA Automated Report'],
    ['Organization', organizationName],
    ['Title', report.title],
    ['Report Type', report.report_type],
    ['Generated At', new Date(report.generated_at).toISOString()],
    ['Summary', report.summary],
    [],
    ['Metric', 'Value'],
    ['Total Tasks', String(num(m.total_tasks))],
    ['Completed Tasks', String(num(m.completed_tasks))],
    ['Open Tasks', String(num(m.open_tasks))],
    ['Overdue Tasks', String(num(m.overdue_tasks))],
    ['Blocked Tasks', String(num(m.blocked_tasks))],
    ['Cancelled Tasks', String(num(m.cancelled_tasks))],
    ['Completion Percent', `${num(m.completion_percent)}%`],
    ['Active Projects', String(num(m.active_projects))],
  ]

  if (projects.length > 0) {
    rows.push([], ['Project Name', 'Status', 'Total Tasks', 'Completed Tasks', 'Progress %', 'Blocked Tasks'])
    for (const p of projects) {
      rows.push([
        p.project_name ?? 'Untitled Project',
        p.status ?? '',
        String(num(p.total_tasks)),
        String(num(p.completed_tasks)),
        `${num(p.progress_percent)}%`,
        String(num(p.blocked_tasks)),
      ])
    }
  }

  if (insights.length > 0) {
    rows.push([], ['AI Recommendations / Insights'])
    for (const insight of insights) {
      rows.push([insight])
    }
  }

  const csvContent = rows.map((row) => row.map(escapeCsvCell).join(',')).join('\r\n')
  const blob = new Blob([csvContent], { type: 'text/csv;charset=utf-8;' })
  const url = URL.createObjectURL(blob)
  const link = document.createElement('a')
  const datePart = report.generated_at.slice(0, 10)
  link.href = url
  link.download = `${sanitizeFilename(report.title)}-${datePart}.csv`
  document.body.appendChild(link)
  link.click()
  document.body.removeChild(link)
  URL.revokeObjectURL(url)
}

export function downloadReportPdf(report: DownloadableReport, organizationName: string) {
  const m = report.metrics ?? {}
  const projects = getProjects(m)
  const insights = getInsights(m)
  const generatedLabel = new Date(report.generated_at).toLocaleString([], {
    dateStyle: 'medium',
    timeStyle: 'short',
  })

  const projectRowsHtml = projects.length > 0
    ? projects.map((p) => `
      <tr>
        <td>${escapeHtml(p.project_name ?? 'Untitled Project')}</td>
        <td>${escapeHtml(p.status ?? '—')}</td>
        <td>${num(p.total_tasks)}</td>
        <td>${num(p.completed_tasks)}</td>
        <td>${num(p.progress_percent)}%</td>
        <td>${num(p.blocked_tasks)}</td>
      </tr>
    `).join('')
    : '<tr><td colspan="6">No project breakdown recorded for this report.</td></tr>'

  const insightsHtml = insights.length > 0
    ? `<ul>${insights.map((item) => `<li>${escapeHtml(item)}</li>`).join('')}</ul>`
    : '<p class="muted">No additional AI recommendations recorded.</p>'

  const html = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>${escapeHtml(report.title)} — CLYVORA</title>
  <style>
    @page { size: A4; margin: 16mm; }
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; color: #18181b; margin: 0; line-height: 1.5; }
    .header { background: #111216; color: #f4f1ea; padding: 20px 24px; border-bottom: 3px solid #c8a45d; border-radius: 6px; margin-bottom: 20px; }
    .brand { font-size: 12px; letter-spacing: 0.18em; text-transform: uppercase; color: #c8a45d; font-weight: 700; }
    h1 { margin: 6px 0 4px; font-size: 22px; color: #ffffff; }
    .meta { font-size: 12px; color: #c7c3b8; }
    h2 { font-size: 14px; text-transform: uppercase; letter-spacing: 0.08em; color: #7a5c1e; border-bottom: 1px solid #e4dfd3; padding-bottom: 4px; margin: 20px 0 10px; }
    .grid { display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px; margin-bottom: 14px; }
    .card { border: 1px solid #e4dfd3; border-radius: 6px; padding: 10px 12px; background: #faf9f6; }
    .card strong { display: block; font-size: 18px; color: #111216; }
    .card span { font-size: 11px; color: #6b675e; text-transform: uppercase; }
    table { width: 100%; border-collapse: collapse; font-size: 12px; }
    th, td { text-align: left; padding: 8px 10px; border-bottom: 1px solid #e4dfd3; }
    th { background: #f4f1ea; color: #3f3c35; font-weight: 600; }
    ul { margin: 6px 0 0; padding-left: 18px; }
    li { margin-bottom: 4px; font-size: 13px; }
    .muted { color: #6b675e; font-size: 13px; }
  </style>
</head>
<body>
  <div class="header">
    <div class="brand">CLYVORA · Automated Project Intelligence</div>
    <h1>${escapeHtml(report.title)}</h1>
    <div class="meta">Organization: ${escapeHtml(organizationName)} · Type: ${escapeHtml(report.report_type)} · Generated: ${escapeHtml(generatedLabel)}</div>
  </div>

  <h2>Project Health Summary</h2>
  <p>${escapeHtml(report.summary)}</p>

  <h2>Task Statistics &amp; Completion Metrics</h2>
  <div class="grid">
    <div class="card"><strong>${num(m.total_tasks)}</strong><span>Total Tasks</span></div>
    <div class="card"><strong>${num(m.completed_tasks)}</strong><span>Completed</span></div>
    <div class="card"><strong>${num(m.completion_percent)}%</strong><span>Completion</span></div>
    <div class="card"><strong>${num(m.open_tasks)}</strong><span>Open Tasks</span></div>
    <div class="card"><strong>${num(m.overdue_tasks)}</strong><span>Overdue (Risk)</span></div>
    <div class="card"><strong>${num(m.blocked_tasks)}</strong><span>Blocked (Risk)</span></div>
  </div>

  <h2>Project Breakdown</h2>
  <table>
    <thead>
      <tr><th>Project</th><th>Status</th><th>Total</th><th>Done</th><th>Progress</th><th>Blocked</th></tr>
    </thead>
    <tbody>${projectRowsHtml}</tbody>
  </table>

  <h2>AI Recommendations &amp; Risks</h2>
  ${insightsHtml}
</body>
</html>`

  const printWindow = window.open('', '_blank', 'width=900,height=700')
  if (!printWindow) return
  printWindow.document.open()
  printWindow.document.write(html)
  printWindow.document.close()
  printWindow.focus()
  setTimeout(() => {
    printWindow.print()
  }, 250)
}
