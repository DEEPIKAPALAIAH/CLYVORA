CREATE OR REPLACE FUNCTION public.get_work_session_summary(
  p_organization_id uuid,
  p_from timestamptz,
  p_to timestamptz
)
RETURNS TABLE (
  employee_id uuid,
  employee_name text,
  department_name text,
  session_count bigint,
  total_seconds bigint,
  last_session_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_settings public.work_monitoring_settings%ROWTYPE;
BEGIN
  IF NOT (
    public.has_organization_permission(p_organization_id, 'monitoring:read')
    OR (
      public.organization_user_has_role(p_organization_id, (SELECT auth.uid()), 'manager')
      AND public.has_organization_permission(p_organization_id, 'monitoring:read_assigned')
    )
  ) THEN
    RAISE EXCEPTION 'Work-session summaries are not authorized' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO STRICT v_settings
  FROM public.work_monitoring_settings AS settings
  WHERE settings.organization_id = p_organization_id;
  IF NOT v_settings.enabled OR NOT v_settings.track_work_sessions
     OR p_from IS NULL OR p_to IS NULL OR p_to <= p_from
     OR p_to > pg_catalog.clock_timestamp()
     OR p_from < pg_catalog.clock_timestamp()
       - pg_catalog.make_interval(days => v_settings.retention_days) THEN
    RAISE EXCEPTION 'Work sessions are disabled or outside the retention window'
      USING ERRCODE = '22023';
  END IF;
  RETURN QUERY
  SELECT employee.id,
         pg_catalog.concat_ws(' ', employee.first_name, employee.last_name),
         department.name,
         pg_catalog.count(session.id),
         COALESCE(pg_catalog.sum(
           CASE WHEN session.id IS NOT NULL THEN GREATEST(
             0, FLOOR(EXTRACT(EPOCH FROM (
               LEAST(COALESCE(session.ended_at, p_to), p_to)
               - GREATEST(session.started_at, p_from)
             )))::bigint
           ) ELSE 0 END
         ), 0)::bigint,
         pg_catalog.max(session.started_at)
  FROM public.employees AS employee
  JOIN public.work_monitoring_acknowledgements AS acknowledgement
    ON acknowledgement.organization_id = employee.organization_id
   AND acknowledgement.user_id = employee.user_id
   AND acknowledgement.notice_version = v_settings.notice_version
  LEFT JOIN public.departments AS department
    ON department.organization_id = employee.organization_id
   AND department.id = employee.department_id
  LEFT JOIN public.work_sessions AS session
    ON session.organization_id = employee.organization_id
   AND session.employee_id = employee.id
   AND session.started_at < p_to
   AND COALESCE(session.ended_at, p_to) > p_from
  WHERE employee.organization_id = p_organization_id
    AND (
      public.has_organization_permission(p_organization_id, 'monitoring:read')
      OR public.is_assigned_department_manager(p_organization_id, employee.department_id)
    )
  GROUP BY employee.id, employee.first_name, employee.last_name, department.name
  ORDER BY employee.last_name, employee.first_name;
END;
$function$;
