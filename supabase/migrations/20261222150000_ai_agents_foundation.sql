-- CLYVORA autonomous task monitoring and automated reporting foundation.
-- Agent writes are performed only by trusted Edge Functions using the service role.

INSERT INTO public.permissions (permission_key, description) VALUES
  ('agents:read', 'View AI agent runs, alerts and generated reports'),
  ('agents:run', 'Run CLYVORA AI agents on demand')
ON CONFLICT (permission_key) DO NOTHING;

INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
SELECT role.organization_id, role.id, permission.permission_key
FROM public.organization_roles AS role
CROSS JOIN public.permissions AS permission
WHERE role.role_key IN ('owner', 'admin')
  AND permission.permission_key IN ('agents:read', 'agents:run')
ON CONFLICT DO NOTHING;

CREATE TABLE public.agent_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  agent_key text NOT NULL CHECK (agent_key IN ('task_monitor', 'report_generator')),
  trigger_source text NOT NULL DEFAULT 'manual' CHECK (trigger_source IN ('manual', 'schedule')),
  status text NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'succeeded', 'failed')),
  started_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  finished_at timestamptz,
  summary text,
  result jsonb NOT NULL DEFAULT '{}'::jsonb,
  error_message text,
  initiated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  CHECK (finished_at IS NULL OR finished_at >= started_at)
);
CREATE INDEX agent_runs_org_started_idx ON public.agent_runs(organization_id, started_at DESC);

CREATE TABLE public.agent_alerts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  alert_key text NOT NULL,
  task_id uuid,
  project_id uuid,
  severity text NOT NULL CHECK (severity IN ('info', 'warning', 'critical')),
  alert_type text NOT NULL CHECK (alert_type IN ('overdue_task', 'blocked_task', 'stale_task', 'project_deadline_risk')),
  title text NOT NULL CHECK (length(title) BETWEEN 1 AND 200),
  details text NOT NULL CHECK (length(details) BETWEEN 1 AND 2000),
  detected_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  acknowledged_at timestamptz,
  UNIQUE (organization_id, alert_key),
  FOREIGN KEY (organization_id, project_id)
    REFERENCES public.projects(organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, project_id, task_id)
    REFERENCES public.tasks(organization_id, project_id, id) ON DELETE CASCADE
);
CREATE INDEX agent_alerts_org_detected_idx ON public.agent_alerts(organization_id, detected_at DESC);

CREATE TABLE public.automated_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  report_type text NOT NULL CHECK (report_type IN ('daily', 'weekly', 'on_demand')),
  period_start date NOT NULL,
  period_end date NOT NULL,
  title text NOT NULL CHECK (length(title) BETWEEN 1 AND 200),
  summary text NOT NULL,
  metrics jsonb NOT NULL DEFAULT '{}'::jsonb,
  generated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  generated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  CHECK (period_end >= period_start)
);
CREATE INDEX automated_reports_org_generated_idx ON public.automated_reports(organization_id, generated_at DESC);

ALTER TABLE public.agent_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.agent_alerts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.automated_reports ENABLE ROW LEVEL SECURITY;

CREATE POLICY agent_runs_read ON public.agent_runs
  FOR SELECT TO authenticated
  USING (public.has_organization_permission(organization_id, 'agents:read'));
CREATE POLICY agent_alerts_read ON public.agent_alerts
  FOR SELECT TO authenticated
  USING (public.has_organization_permission(organization_id, 'agents:read'));
CREATE POLICY automated_reports_read ON public.automated_reports
  FOR SELECT TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'agents:read')
    OR public.has_organization_permission(organization_id, 'reports:read')
  );

REVOKE INSERT, UPDATE, DELETE ON public.agent_runs FROM authenticated, anon;
REVOKE INSERT, UPDATE, DELETE ON public.agent_alerts FROM authenticated, anon;
REVOKE INSERT, UPDATE, DELETE ON public.automated_reports FROM authenticated, anon;
GRANT SELECT ON public.agent_runs, public.agent_alerts, public.automated_reports TO authenticated;
GRANT ALL ON public.agent_runs, public.agent_alerts, public.automated_reports TO service_role;
