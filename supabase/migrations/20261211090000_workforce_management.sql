-- Workforce management: attendance, leave, acknowledged work-activity monitoring,
-- and tenant-scoped daily reporting. Existing task audit records remain untouched.

INSERT INTO public.permissions (permission_key, description) VALUES
  ('attendance:manage', 'Review attendance across the organization'),
  ('attendance:manage_assigned', 'Review attendance in assigned departments'),
  ('leave:manage', 'Manage leave policies and requests organization-wide'),
  ('leave:manage_assigned', 'Review leave requests in assigned departments'),
  ('monitoring:manage', 'Configure acknowledged work-activity monitoring'),
  ('monitoring:read', 'Read acknowledged work-activity summaries organization-wide'),
  ('monitoring:read_assigned', 'Read acknowledged work-activity summaries in assigned departments'),
  ('reports:read', 'Read organization workforce reports')
ON CONFLICT (permission_key) DO NOTHING;

INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
SELECT role.organization_id, role.id, permission.permission_key
FROM public.organization_roles AS role
CROSS JOIN public.permissions AS permission
WHERE role.role_key IN ('owner', 'admin')
  AND permission.permission_key IN (
    'attendance:manage', 'leave:manage', 'monitoring:manage',
    'monitoring:read', 'reports:read'
  )
ON CONFLICT DO NOTHING;

INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
SELECT role.organization_id, role.id, permission.permission_key
FROM public.organization_roles AS role
CROSS JOIN public.permissions AS permission
WHERE role.role_key = 'manager'
  AND permission.permission_key IN (
    'attendance:manage_assigned', 'leave:manage_assigned',
    'monitoring:read_assigned'
  )
ON CONFLICT DO NOTHING;

CREATE TABLE public.attendance_policies (
  organization_id uuid PRIMARY KEY REFERENCES public.organizations (id) ON DELETE CASCADE,
  time_zone text NOT NULL DEFAULT 'UTC',
  scheduled_start time NOT NULL DEFAULT time '09:00',
  scheduled_end time NOT NULL DEFAULT time '17:00',
  grace_minutes integer NOT NULL DEFAULT 5 CHECK (grace_minutes BETWEEN 0 AND 240),
  workdays smallint[] NOT NULL DEFAULT ARRAY[1, 2, 3, 4, 5]::smallint[],
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_by uuid,
  CHECK (scheduled_end > scheduled_start),
  CHECK (cardinality(workdays) BETWEEN 1 AND 7),
  CHECK (workdays <@ ARRAY[1, 2, 3, 4, 5, 6, 7]::smallint[])
);

CREATE TABLE public.attendance_policy_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  actor_user_id uuid,
  old_values jsonb NOT NULL,
  new_values jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE TABLE public.attendance_days (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  employee_id uuid NOT NULL,
  work_date date NOT NULL,
  time_zone text NOT NULL,
  scheduled_start_at timestamptz NOT NULL,
  scheduled_end_at timestamptz NOT NULL,
  check_in_at timestamptz,
  check_out_at timestamptz,
  break_started_at timestamptz,
  break_seconds integer NOT NULL DEFAULT 0 CHECK (break_seconds >= 0),
  worked_seconds integer CHECK (worked_seconds IS NULL OR worked_seconds >= 0),
  is_late boolean NOT NULL DEFAULT false,
  is_early_departure boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (organization_id, employee_id, work_date),
  UNIQUE (organization_id, employee_id, id),
  FOREIGN KEY (organization_id, employee_id)
    REFERENCES public.employees (organization_id, id) ON DELETE CASCADE,
  CHECK (check_out_at IS NULL OR check_in_at IS NOT NULL),
  CHECK (break_started_at IS NULL OR check_in_at IS NOT NULL),
  CHECK (check_out_at IS NULL OR check_out_at >= check_in_at)
);

CREATE INDEX attendance_days_org_date_idx
  ON public.attendance_days (organization_id, work_date, employee_id);
CREATE UNIQUE INDEX attendance_days_one_open_idx
  ON public.attendance_days (organization_id, employee_id)
  WHERE check_out_at IS NULL;

CREATE TABLE public.attendance_corrections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  employee_id uuid NOT NULL,
  work_date date NOT NULL,
  requested_check_in_at timestamptz,
  requested_check_out_at timestamptz,
  reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 8 AND 1000),
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'approved', 'rejected')),
  reviewer_user_id uuid,
  review_note text,
  submitted_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  reviewed_at timestamptz,
  FOREIGN KEY (organization_id, employee_id)
    REFERENCES public.employees (organization_id, id) ON DELETE CASCADE,
  CHECK (
    requested_check_in_at IS NOT NULL
    OR requested_check_out_at IS NOT NULL
  ),
  CHECK (
    requested_check_out_at IS NULL
    OR requested_check_in_at IS NULL
    OR requested_check_out_at > requested_check_in_at
  ),
  CHECK (
    (status = 'pending' AND reviewer_user_id IS NULL AND reviewed_at IS NULL)
    OR (status <> 'pending' AND reviewer_user_id IS NOT NULL AND reviewed_at IS NOT NULL)
  )
);

CREATE UNIQUE INDEX attendance_corrections_one_pending_idx
  ON public.attendance_corrections (organization_id, employee_id, work_date)
  WHERE status = 'pending';
CREATE INDEX attendance_corrections_review_idx
  ON public.attendance_corrections (organization_id, status, submitted_at);

CREATE TABLE public.attendance_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  employee_id uuid NOT NULL,
  attendance_day_id uuid,
  correction_id uuid,
  event_type text NOT NULL CHECK (
    event_type IN (
      'checked_in', 'checked_out', 'break_started', 'break_ended',
      'correction_submitted', 'correction_approved', 'correction_rejected'
    )
  ),
  actor_user_id uuid,
  event_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  FOREIGN KEY (organization_id, employee_id)
    REFERENCES public.employees (organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, employee_id, attendance_day_id)
    REFERENCES public.attendance_days (organization_id, employee_id, id)
    ON DELETE CASCADE,
  FOREIGN KEY (correction_id)
    REFERENCES public.attendance_corrections (id) ON DELETE SET NULL
);
CREATE INDEX attendance_events_employee_time_idx
  ON public.attendance_events (organization_id, employee_id, event_at DESC);

CREATE TABLE public.leave_types (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  annual_allowance_days numeric(6, 2) NOT NULL DEFAULT 0
    CHECK (annual_allowance_days BETWEEN 0 AND 366),
  max_consecutive_days integer
    CHECK (max_consecutive_days IS NULL OR max_consecutive_days BETWEEN 1 AND 366),
  is_paid boolean NOT NULL DEFAULT true,
  requires_approval boolean NOT NULL DEFAULT true,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (organization_id, id)
);
CREATE UNIQUE INDEX leave_types_org_name_lower_uidx
  ON public.leave_types (organization_id, pg_catalog.lower(name));

CREATE TABLE public.leave_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  employee_id uuid NOT NULL,
  leave_type_id uuid NOT NULL,
  start_date date NOT NULL,
  end_date date NOT NULL,
  requested_days numeric(6, 2) NOT NULL CHECK (requested_days > 0),
  reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 2000),
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'approved', 'rejected', 'cancelled')),
  submitted_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  reviewer_user_id uuid,
  reviewed_at timestamptz,
  review_note text,
  FOREIGN KEY (organization_id, employee_id)
    REFERENCES public.employees (organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, leave_type_id)
    REFERENCES public.leave_types (organization_id, id) ON DELETE RESTRICT,
  CHECK (end_date >= start_date),
  CHECK (date_part('year', start_date) = date_part('year', end_date)),
  CHECK (
    (status IN ('pending', 'cancelled') AND reviewer_user_id IS NULL AND reviewed_at IS NULL)
    OR (status IN ('approved', 'rejected') AND reviewer_user_id IS NOT NULL AND reviewed_at IS NOT NULL)
  )
);
CREATE INDEX leave_requests_employee_dates_idx
  ON public.leave_requests (organization_id, employee_id, start_date, end_date);
CREATE INDEX leave_requests_review_idx
  ON public.leave_requests (organization_id, status, start_date);

CREATE TABLE public.leave_request_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  leave_request_id uuid NOT NULL REFERENCES public.leave_requests (id) ON DELETE CASCADE,
  employee_id uuid NOT NULL,
  actor_user_id uuid,
  event_type text NOT NULL CHECK (
    event_type IN ('submitted', 'approved', 'rejected', 'cancelled')
  ),
  old_status text,
  new_status text NOT NULL,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, employee_id)
    REFERENCES public.employees (organization_id, id) ON DELETE CASCADE
);
CREATE INDEX leave_request_events_request_idx
  ON public.leave_request_events (organization_id, leave_request_id, created_at);

CREATE TABLE public.work_monitoring_settings (
  organization_id uuid PRIMARY KEY REFERENCES public.organizations (id) ON DELETE CASCADE,
  enabled boolean NOT NULL DEFAULT false,
  notice_version integer NOT NULL DEFAULT 1 CHECK (notice_version > 0),
  notice_text text NOT NULL DEFAULT
    'CLYVORA records task changes already made in the workspace so you and authorized managers can review work-related activity. It does not capture keystrokes, screenshots, browsing, webcam, or microphone data.',
  retention_days integer NOT NULL DEFAULT 90 CHECK (retention_days BETWEEN 30 AND 730),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_by uuid,
  CHECK (length(btrim(notice_text)) BETWEEN 30 AND 2000)
);

CREATE TABLE public.work_monitoring_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  actor_user_id uuid,
  old_values jsonb NOT NULL,
  new_values jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE TABLE public.work_monitoring_acknowledgements (
  organization_id uuid NOT NULL,
  user_id uuid NOT NULL,
  notice_version integer NOT NULL,
  acknowledged_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (organization_id, user_id, notice_version),
  FOREIGN KEY (organization_id, user_id)
    REFERENCES public.organization_memberships (organization_id, user_id)
    ON DELETE CASCADE
);

CREATE TABLE public.work_activity_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  employee_id uuid NOT NULL,
  source_activity_id uuid NOT NULL UNIQUE
    REFERENCES public.task_activity (id) ON DELETE CASCADE,
  event_type text NOT NULL,
  recorded_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, employee_id)
    REFERENCES public.employees (organization_id, id) ON DELETE CASCADE
);
CREATE INDEX work_activity_records_employee_time_idx
  ON public.work_activity_records (organization_id, employee_id, recorded_at DESC);

CREATE FUNCTION public.seed_workforce_organization()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  INSERT INTO public.attendance_policies (organization_id)
  VALUES (NEW.id)
  ON CONFLICT (organization_id) DO NOTHING;

  INSERT INTO public.work_monitoring_settings (organization_id)
  VALUES (NEW.id)
  ON CONFLICT (organization_id) DO NOTHING;

  INSERT INTO public.leave_types (organization_id, name, annual_allowance_days)
  VALUES
    (NEW.id, 'Annual leave', 20),
    (NEW.id, 'Sick leave', 10),
    (NEW.id, 'Personal leave', 3)
  ON CONFLICT DO NOTHING;

  RETURN NEW;
END;
$function$;

CREATE TRIGGER organizations_seed_workforce
  AFTER INSERT ON public.organizations
  FOR EACH ROW EXECUTE FUNCTION public.seed_workforce_organization();

INSERT INTO public.attendance_policies (organization_id)
SELECT id FROM public.organizations
ON CONFLICT (organization_id) DO NOTHING;
INSERT INTO public.work_monitoring_settings (organization_id)
SELECT id FROM public.organizations
ON CONFLICT (organization_id) DO NOTHING;
INSERT INTO public.leave_types (organization_id, name, annual_allowance_days)
SELECT organization.id, defaults.name, defaults.annual_allowance_days
FROM public.organizations AS organization
CROSS JOIN (
  VALUES ('Annual leave', 20::numeric), ('Sick leave', 10::numeric),
         ('Personal leave', 3::numeric)
) AS defaults(name, annual_allowance_days)
ON CONFLICT DO NOTHING;

CREATE FUNCTION public.touch_workforce_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  NEW.updated_at := pg_catalog.now();
  RETURN NEW;
END;
$function$;

CREATE TRIGGER attendance_days_updated_at
  BEFORE UPDATE ON public.attendance_days
  FOR EACH ROW EXECUTE FUNCTION public.touch_workforce_updated_at();
CREATE TRIGGER leave_types_updated_at
  BEFORE UPDATE ON public.leave_types
  FOR EACH ROW EXECUTE FUNCTION public.touch_workforce_updated_at();

CREATE FUNCTION public.audit_attendance_policy_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF TG_OP = 'UPDATE' AND (
    OLD.time_zone IS DISTINCT FROM NEW.time_zone
    OR OLD.scheduled_start IS DISTINCT FROM NEW.scheduled_start
    OR OLD.scheduled_end IS DISTINCT FROM NEW.scheduled_end
    OR OLD.grace_minutes IS DISTINCT FROM NEW.grace_minutes
    OR OLD.workdays IS DISTINCT FROM NEW.workdays
  ) THEN
    INSERT INTO public.attendance_policy_audit (
      organization_id, actor_user_id, old_values, new_values
    )
    VALUES (
      NEW.organization_id, (SELECT auth.uid()),
      pg_catalog.jsonb_build_object(
        'time_zone', OLD.time_zone, 'scheduled_start', OLD.scheduled_start,
        'scheduled_end', OLD.scheduled_end, 'grace_minutes', OLD.grace_minutes,
        'workdays', OLD.workdays
      ),
      pg_catalog.jsonb_build_object(
        'time_zone', NEW.time_zone, 'scheduled_start', NEW.scheduled_start,
        'scheduled_end', NEW.scheduled_end, 'grace_minutes', NEW.grace_minutes,
        'workdays', NEW.workdays
      )
    );
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER attendance_policy_audit_change
  AFTER UPDATE ON public.attendance_policies
  FOR EACH ROW EXECUTE FUNCTION public.audit_attendance_policy_change();

CREATE FUNCTION public.audit_monitoring_settings_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF TG_OP = 'UPDATE' AND (
    OLD.enabled IS DISTINCT FROM NEW.enabled
    OR OLD.notice_version IS DISTINCT FROM NEW.notice_version
    OR OLD.notice_text IS DISTINCT FROM NEW.notice_text
    OR OLD.retention_days IS DISTINCT FROM NEW.retention_days
  ) THEN
    INSERT INTO public.work_monitoring_audit (
      organization_id, actor_user_id, old_values, new_values
    )
    VALUES (
      NEW.organization_id, (SELECT auth.uid()),
      pg_catalog.jsonb_build_object(
        'enabled', OLD.enabled, 'notice_version', OLD.notice_version,
        'notice_text', OLD.notice_text, 'retention_days', OLD.retention_days
      ),
      pg_catalog.jsonb_build_object(
        'enabled', NEW.enabled, 'notice_version', NEW.notice_version,
        'notice_text', NEW.notice_text, 'retention_days', NEW.retention_days
      )
    );
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER monitoring_settings_audit_change
  AFTER UPDATE ON public.work_monitoring_settings
  FOR EACH ROW EXECUTE FUNCTION public.audit_monitoring_settings_change();

CREATE FUNCTION public.can_access_workforce_employee(
  p_organization_id uuid,
  p_employee_id uuid,
  p_module text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.employees AS employee
    WHERE employee.organization_id = p_organization_id
      AND employee.id = p_employee_id
      AND public.is_organization_member(p_organization_id)
      AND (
        employee.user_id = (SELECT auth.uid())
        OR CASE p_module
          WHEN 'attendance' THEN
            public.has_organization_permission(p_organization_id, 'attendance:manage')
            OR (
              public.has_organization_permission(p_organization_id, 'attendance:manage_assigned')
              AND employee.department_id IS NOT NULL
              AND public.is_assigned_department_manager(p_organization_id, employee.department_id)
            )
          WHEN 'leave' THEN
            public.has_organization_permission(p_organization_id, 'leave:manage')
            OR (
              public.has_organization_permission(p_organization_id, 'leave:manage_assigned')
              AND employee.department_id IS NOT NULL
              AND public.is_assigned_department_manager(p_organization_id, employee.department_id)
            )
          WHEN 'monitoring' THEN
            public.has_organization_permission(p_organization_id, 'monitoring:read')
            OR (
              public.has_organization_permission(p_organization_id, 'monitoring:read_assigned')
              AND employee.department_id IS NOT NULL
              AND public.is_assigned_department_manager(p_organization_id, employee.department_id)
            )
          ELSE false
        END
      )
  );
$function$;

CREATE FUNCTION public.current_workforce_employee(p_organization_id uuid)
RETURNS uuid
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_count integer;
  v_employee_id uuid;
BEGIN
  IF NOT public.is_organization_member(p_organization_id) THEN
    RAISE EXCEPTION 'Organization membership is required'
      USING ERRCODE = '42501';
  END IF;

  SELECT pg_catalog.count(*), (pg_catalog.array_agg(employee.id))[1]
  INTO v_count, v_employee_id
  FROM public.employees AS employee
  WHERE employee.organization_id = p_organization_id
    AND employee.user_id = (SELECT auth.uid())
    AND employee.employment_status IN ('active', 'on_leave');

  IF v_count <> 1 THEN
    RAISE EXCEPTION 'An active, uniquely linked employee record is required'
      USING ERRCODE = '22023';
  END IF;
  RETURN v_employee_id;
END;
$function$;

CREATE FUNCTION public.set_attendance_policy(
  p_organization_id uuid,
  p_time_zone text,
  p_scheduled_start time,
  p_scheduled_end time,
  p_grace_minutes integer,
  p_workdays smallint[]
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NOT public.has_organization_permission(p_organization_id, 'attendance:manage') THEN
    RAISE EXCEPTION 'Attendance policy management is not authorized'
      USING ERRCODE = '42501';
  END IF;
  IF p_time_zone IS NULL OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_timezone_names AS zone
    WHERE zone.name = p_time_zone
  ) THEN
    RAISE EXCEPTION 'A valid time zone is required'
      USING ERRCODE = '22023';
  END IF;
  IF p_scheduled_start IS NULL OR p_scheduled_end IS NULL
     OR p_scheduled_end <= p_scheduled_start
     OR p_grace_minutes NOT BETWEEN 0 AND 240
     OR p_workdays IS NULL OR pg_catalog.cardinality(p_workdays) NOT BETWEEN 1 AND 7
     OR NOT (p_workdays <@ ARRAY[1, 2, 3, 4, 5, 6, 7]::smallint[]) THEN
    RAISE EXCEPTION 'The attendance schedule is invalid'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.attendance_policies
  SET time_zone = p_time_zone,
      scheduled_start = p_scheduled_start,
      scheduled_end = p_scheduled_end,
      grace_minutes = p_grace_minutes,
      workdays = p_workdays,
      updated_by = (SELECT auth.uid()),
      updated_at = pg_catalog.now()
  WHERE organization_id = p_organization_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Attendance policy does not exist'
      USING ERRCODE = 'P0002';
  END IF;
END;
$function$;

CREATE FUNCTION public.start_attendance(p_organization_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_policy public.attendance_policies%ROWTYPE;
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_local_date date;
  v_day_id uuid;
BEGIN
  SELECT * INTO STRICT v_policy
  FROM public.attendance_policies AS policy
  WHERE policy.organization_id = p_organization_id;

  v_local_date := (v_now AT TIME ZONE v_policy.time_zone)::date;
  INSERT INTO public.attendance_days (
    organization_id, employee_id, work_date, time_zone,
    scheduled_start_at, scheduled_end_at, check_in_at, is_late
  )
  VALUES (
    p_organization_id, v_employee_id, v_local_date, v_policy.time_zone,
    (v_local_date + v_policy.scheduled_start) AT TIME ZONE v_policy.time_zone,
    (v_local_date + v_policy.scheduled_end) AT TIME ZONE v_policy.time_zone,
    v_now,
    EXTRACT(ISODOW FROM v_local_date)::smallint = ANY(v_policy.workdays)
      AND v_now > (
        v_local_date + v_policy.scheduled_start
        + pg_catalog.make_interval(mins => v_policy.grace_minutes)
      ) AT TIME ZONE v_policy.time_zone
  )
  RETURNING id INTO v_day_id;

  INSERT INTO public.attendance_events (
    organization_id, employee_id, attendance_day_id, event_type, actor_user_id
  )
  VALUES (p_organization_id, v_employee_id, v_day_id, 'checked_in', (SELECT auth.uid()));
  RETURN v_day_id;
END;
$function$;

CREATE FUNCTION public.start_attendance_break(p_organization_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_day public.attendance_days%ROWTYPE;
  v_now timestamptz := pg_catalog.clock_timestamp();
BEGIN
  SELECT * INTO v_day
  FROM public.attendance_days AS day
  WHERE day.organization_id = p_organization_id
    AND day.employee_id = v_employee_id
    AND day.check_out_at IS NULL
  FOR UPDATE;
  IF NOT FOUND OR v_day.break_started_at IS NOT NULL THEN
    RAISE EXCEPTION 'There is no active attendance or a break is already running'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.attendance_days
  SET break_started_at = v_now
  WHERE id = v_day.id;
  INSERT INTO public.attendance_events (
    organization_id, employee_id, attendance_day_id, event_type, actor_user_id
  )
  VALUES (p_organization_id, v_employee_id, v_day.id, 'break_started', (SELECT auth.uid()));
  RETURN v_day.id;
END;
$function$;

CREATE FUNCTION public.end_attendance_break(p_organization_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_day public.attendance_days%ROWTYPE;
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_elapsed integer;
BEGIN
  SELECT * INTO v_day
  FROM public.attendance_days AS day
  WHERE day.organization_id = p_organization_id
    AND day.employee_id = v_employee_id
    AND day.check_out_at IS NULL
  FOR UPDATE;
  IF NOT FOUND OR v_day.break_started_at IS NULL THEN
    RAISE EXCEPTION 'There is no active break to end'
      USING ERRCODE = '22023';
  END IF;

  v_elapsed := GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (v_now - v_day.break_started_at)))::integer);
  UPDATE public.attendance_days
  SET break_started_at = NULL,
      break_seconds = break_seconds + v_elapsed
  WHERE id = v_day.id;
  INSERT INTO public.attendance_events (
    organization_id, employee_id, attendance_day_id, event_type, actor_user_id,
    details
  )
  VALUES (
    p_organization_id, v_employee_id, v_day.id, 'break_ended', (SELECT auth.uid()),
    pg_catalog.jsonb_build_object('elapsed_seconds', v_elapsed)
  );
  RETURN v_day.id;
END;
$function$;

CREATE FUNCTION public.end_attendance(p_organization_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_day public.attendance_days%ROWTYPE;
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_break_seconds integer;
  v_worked_seconds integer;
BEGIN
  SELECT * INTO v_day
  FROM public.attendance_days AS day
  WHERE day.organization_id = p_organization_id
    AND day.employee_id = v_employee_id
    AND day.check_out_at IS NULL
  FOR UPDATE;
  IF NOT FOUND OR v_day.break_started_at IS NOT NULL THEN
    RAISE EXCEPTION 'There is no active attendance or a break is still running'
      USING ERRCODE = '22023';
  END IF;

  v_break_seconds := v_day.break_seconds;
  v_worked_seconds := GREATEST(
    0, FLOOR(EXTRACT(EPOCH FROM (v_now - v_day.check_in_at)))::integer
      - v_break_seconds
  );
  UPDATE public.attendance_days AS day
  SET check_out_at = v_now,
      worked_seconds = v_worked_seconds,
      is_early_departure = EXTRACT(ISODOW FROM day.work_date)::smallint
        = ANY((SELECT policy.workdays FROM public.attendance_policies AS policy
               WHERE policy.organization_id = p_organization_id))
        AND v_now < day.scheduled_end_at
  WHERE day.id = v_day.id;
  INSERT INTO public.attendance_events (
    organization_id, employee_id, attendance_day_id, event_type, actor_user_id,
    details
  )
  VALUES (
    p_organization_id, v_employee_id, v_day.id, 'checked_out', (SELECT auth.uid()),
    pg_catalog.jsonb_build_object('worked_seconds', v_worked_seconds)
  );
  RETURN v_day.id;
END;
$function$;

CREATE FUNCTION public.submit_attendance_correction(
  p_organization_id uuid,
  p_work_date date,
  p_requested_check_in_at timestamptz,
  p_requested_check_out_at timestamptz,
  p_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_id uuid;
BEGIN
  IF p_work_date IS NULL OR p_work_date >= (pg_catalog.now() AT TIME ZONE 'UTC')::date
     OR p_work_date < (pg_catalog.now() AT TIME ZONE 'UTC')::date - 30
     OR (p_requested_check_in_at IS NULL AND p_requested_check_out_at IS NULL)
     OR (p_requested_check_in_at IS NOT NULL
         AND p_requested_check_out_at IS NOT NULL
         AND p_requested_check_out_at <= p_requested_check_in_at)
     OR length(btrim(COALESCE(p_reason, ''))) NOT BETWEEN 8 AND 1000 THEN
    RAISE EXCEPTION 'The attendance correction details are invalid'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.attendance_corrections (
    organization_id, employee_id, work_date, requested_check_in_at,
    requested_check_out_at, reason
  )
  VALUES (
    p_organization_id, v_employee_id, p_work_date, p_requested_check_in_at,
    p_requested_check_out_at, btrim(p_reason)
  )
  RETURNING id INTO v_id;

  INSERT INTO public.attendance_events (
    organization_id, employee_id, correction_id, event_type, actor_user_id
  )
  VALUES (
    p_organization_id, v_employee_id, v_id, 'correction_submitted', (SELECT auth.uid())
  );
  RETURN v_id;
END;
$function$;

CREATE FUNCTION public.review_attendance_correction(
  p_organization_id uuid,
  p_correction_id uuid,
  p_approve boolean,
  p_review_note text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_correction public.attendance_corrections%ROWTYPE;
  v_employee public.employees%ROWTYPE;
  v_policy public.attendance_policies%ROWTYPE;
  v_check_in timestamptz;
  v_check_out timestamptz;
  v_day_id uuid;
  v_now timestamptz := pg_catalog.clock_timestamp();
BEGIN
  SELECT * INTO v_correction
  FROM public.attendance_corrections AS correction
  WHERE correction.organization_id = p_organization_id
    AND correction.id = p_correction_id
  FOR UPDATE;
  IF NOT FOUND OR v_correction.status <> 'pending' THEN
    RAISE EXCEPTION 'Pending attendance correction was not found'
      USING ERRCODE = 'P0002';
  END IF;
  IF NOT public.can_access_workforce_employee(
    p_organization_id, v_correction.employee_id, 'attendance'
  ) OR v_correction.employee_id = (
    SELECT employee.id FROM public.employees AS employee
    WHERE employee.organization_id = p_organization_id
      AND employee.user_id = (SELECT auth.uid())
    LIMIT 1
  ) THEN
    RAISE EXCEPTION 'Attendance correction review is not authorized'
      USING ERRCODE = '42501';
  END IF;
  IF p_review_note IS NOT NULL AND length(p_review_note) > 1000 THEN
    RAISE EXCEPTION 'Review note is too long' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO STRICT v_employee
  FROM public.employees AS employee
  WHERE employee.organization_id = p_organization_id
    AND employee.id = v_correction.employee_id
  FOR UPDATE;
  UPDATE public.attendance_corrections
  SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
      reviewer_user_id = (SELECT auth.uid()),
      reviewed_at = v_now,
      review_note = NULLIF(btrim(p_review_note), '')
  WHERE id = v_correction.id;

  IF p_approve THEN
    SELECT * INTO STRICT v_policy
    FROM public.attendance_policies AS policy
    WHERE policy.organization_id = p_organization_id;
    SELECT day.id, COALESCE(v_correction.requested_check_in_at, day.check_in_at),
           COALESCE(v_correction.requested_check_out_at, day.check_out_at)
    INTO v_day_id, v_check_in, v_check_out
    FROM public.attendance_days AS day
    WHERE day.organization_id = p_organization_id
      AND day.employee_id = v_correction.employee_id
      AND day.work_date = v_correction.work_date
    FOR UPDATE;

    IF v_check_in IS NULL OR v_check_out IS NULL THEN
      RAISE EXCEPTION 'A corrected attendance record must include check-in and check-out'
        USING ERRCODE = '22023';
    END IF;
    IF v_check_out IS NOT NULL AND v_check_out <= v_check_in THEN
      RAISE EXCEPTION 'Corrected check-out must follow check-in'
        USING ERRCODE = '22023';
    END IF;

    IF v_day_id IS NULL THEN
      INSERT INTO public.attendance_days (
        organization_id, employee_id, work_date, time_zone,
        scheduled_start_at, scheduled_end_at, check_in_at, check_out_at,
        worked_seconds, is_late, is_early_departure
      )
      VALUES (
        p_organization_id, v_correction.employee_id, v_correction.work_date,
        v_policy.time_zone,
        (v_correction.work_date + v_policy.scheduled_start) AT TIME ZONE v_policy.time_zone,
        (v_correction.work_date + v_policy.scheduled_end) AT TIME ZONE v_policy.time_zone,
        v_check_in, v_check_out,
        CASE WHEN v_check_out IS NULL THEN NULL ELSE
          GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (v_check_out - v_check_in)))::integer)
        END,
        v_check_in > (
          v_correction.work_date + v_policy.scheduled_start
          + pg_catalog.make_interval(mins => v_policy.grace_minutes)
        ) AT TIME ZONE v_policy.time_zone,
        v_check_out IS NOT NULL AND v_check_out <
          (v_correction.work_date + v_policy.scheduled_end) AT TIME ZONE v_policy.time_zone
      )
      RETURNING id INTO v_day_id;
    ELSE
      UPDATE public.attendance_days AS day
      SET check_in_at = v_check_in,
          check_out_at = v_check_out,
          worked_seconds = CASE WHEN v_check_out IS NULL THEN NULL ELSE
            GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (v_check_out - v_check_in)))::integer
              - day.break_seconds)
          END,
          is_late = v_check_in > (
            day.work_date + v_policy.scheduled_start
            + pg_catalog.make_interval(mins => v_policy.grace_minutes)
          ) AT TIME ZONE v_policy.time_zone,
          is_early_departure = v_check_out IS NOT NULL AND v_check_out <
            (day.work_date + v_policy.scheduled_end) AT TIME ZONE v_policy.time_zone
      WHERE day.id = v_day_id;
    END IF;

    INSERT INTO public.attendance_events (
      organization_id, employee_id, attendance_day_id, correction_id,
      event_type, actor_user_id, details
    )
    VALUES (
      p_organization_id, v_correction.employee_id, v_day_id, v_correction.id,
      'correction_approved', (SELECT auth.uid()),
      pg_catalog.jsonb_build_object(
        'check_in_at', v_check_in, 'check_out_at', v_check_out,
        'reason', v_correction.reason
      )
    );
  ELSE
    INSERT INTO public.attendance_events (
      organization_id, employee_id, correction_id,
      event_type, actor_user_id, details
    )
    VALUES (
      p_organization_id, v_correction.employee_id, v_correction.id,
      'correction_rejected', (SELECT auth.uid()),
      pg_catalog.jsonb_build_object('review_note', p_review_note)
    );
  END IF;
END;
$function$;

CREATE FUNCTION public.leave_weekdays(p_start date, p_end date)
RETURNS integer
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $function$
  SELECT COALESCE(pg_catalog.count(*) FILTER (
    WHERE EXTRACT(ISODOW FROM days.day)::integer BETWEEN 1 AND 5
  ), 0)::integer
  FROM pg_catalog.generate_series(p_start, p_end, interval '1 day') AS days(day);
$function$;

CREATE FUNCTION public.submit_leave_request(
  p_organization_id uuid,
  p_leave_type_id uuid,
  p_start_date date,
  p_end_date date,
  p_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_leave_type public.leave_types%ROWTYPE;
  v_days integer;
  v_used numeric;
  v_pending numeric;
  v_request_id uuid;
BEGIN
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_end_date < p_start_date
     OR date_part('year', p_start_date) <> date_part('year', p_end_date)
     OR p_start_date < (pg_catalog.now() AT TIME ZONE 'UTC')::date
     OR length(btrim(COALESCE(p_reason, ''))) NOT BETWEEN 3 AND 2000 THEN
    RAISE EXCEPTION 'The leave request details are invalid'
      USING ERRCODE = '22023';
  END IF;
  v_days := public.leave_weekdays(p_start_date, p_end_date);
  IF v_days < 1 THEN
    RAISE EXCEPTION 'Leave must include at least one weekday'
      USING ERRCODE = '22023';
  END IF;

  PERFORM 1 FROM public.employees AS employee
  WHERE employee.organization_id = p_organization_id
    AND employee.id = v_employee_id
  FOR UPDATE;

  SELECT * INTO STRICT v_leave_type
  FROM public.leave_types AS leave_type
  WHERE leave_type.organization_id = p_organization_id
    AND leave_type.id = p_leave_type_id
    AND leave_type.is_active;
  IF v_leave_type.max_consecutive_days IS NOT NULL
     AND v_days > v_leave_type.max_consecutive_days THEN
    RAISE EXCEPTION 'The requested leave exceeds the policy limit'
      USING ERRCODE = '22023';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.leave_requests AS request
    WHERE request.organization_id = p_organization_id
      AND request.employee_id = v_employee_id
      AND request.status IN ('pending', 'approved')
      AND request.start_date <= p_end_date
      AND request.end_date >= p_start_date
  ) THEN
    RAISE EXCEPTION 'This request overlaps an existing request'
      USING ERRCODE = '23505';
  END IF;
  SELECT
    COALESCE(sum(request.requested_days) FILTER (WHERE request.status = 'approved'), 0),
    COALESCE(sum(request.requested_days) FILTER (WHERE request.status = 'pending'), 0)
  INTO v_used, v_pending
  FROM public.leave_requests AS request
  WHERE request.organization_id = p_organization_id
    AND request.employee_id = v_employee_id
    AND request.leave_type_id = p_leave_type_id
    AND date_part('year', request.start_date) = date_part('year', p_start_date);
  IF v_used + v_pending + v_days > v_leave_type.annual_allowance_days THEN
    RAISE EXCEPTION 'The request exceeds the available annual leave balance'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.leave_requests (
    organization_id, employee_id, leave_type_id, start_date, end_date,
    requested_days, reason
  )
  VALUES (
    p_organization_id, v_employee_id, p_leave_type_id, p_start_date, p_end_date,
    v_days, btrim(p_reason)
  )
  RETURNING id INTO v_request_id;
  INSERT INTO public.leave_request_events (
    organization_id, leave_request_id, employee_id, actor_user_id,
    event_type, new_status, details
  )
  VALUES (
    p_organization_id, v_request_id, v_employee_id, (SELECT auth.uid()),
    'submitted', 'pending', pg_catalog.jsonb_build_object('requested_days', v_days)
  );
  RETURN v_request_id;
END;
$function$;

CREATE FUNCTION public.review_leave_request(
  p_organization_id uuid,
  p_leave_request_id uuid,
  p_approve boolean,
  p_review_note text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_request public.leave_requests%ROWTYPE;
  v_leave_type public.leave_types%ROWTYPE;
  v_used numeric;
  v_pending numeric;
BEGIN
  SELECT * INTO v_request
  FROM public.leave_requests AS request
  WHERE request.organization_id = p_organization_id
    AND request.id = p_leave_request_id
  FOR UPDATE;
  IF NOT FOUND OR v_request.status <> 'pending' THEN
    RAISE EXCEPTION 'Pending leave request was not found'
      USING ERRCODE = 'P0002';
  END IF;
  IF NOT public.can_access_workforce_employee(
    p_organization_id, v_request.employee_id, 'leave'
  ) OR v_request.employee_id = (
    SELECT employee.id FROM public.employees AS employee
    WHERE employee.organization_id = p_organization_id
      AND employee.user_id = (SELECT auth.uid())
    LIMIT 1
  ) THEN
    RAISE EXCEPTION 'Leave request review is not authorized'
      USING ERRCODE = '42501';
  END IF;
  IF p_review_note IS NOT NULL AND length(p_review_note) > 1000 THEN
    RAISE EXCEPTION 'Review note is too long' USING ERRCODE = '22023';
  END IF;

  PERFORM 1 FROM public.employees AS employee
  WHERE employee.organization_id = p_organization_id
    AND employee.id = v_request.employee_id
  FOR UPDATE;
  IF p_approve THEN
    SELECT * INTO STRICT v_leave_type
    FROM public.leave_types AS leave_type
    WHERE leave_type.organization_id = p_organization_id
      AND leave_type.id = v_request.leave_type_id;
    IF EXISTS (
      SELECT 1 FROM public.leave_requests AS request
      WHERE request.organization_id = p_organization_id
        AND request.employee_id = v_request.employee_id
        AND request.id <> v_request.id
        AND request.status = 'approved'
        AND request.start_date <= v_request.end_date
        AND request.end_date >= v_request.start_date
    ) THEN
      RAISE EXCEPTION 'The leave request now overlaps approved leave'
        USING ERRCODE = '23505';
    END IF;
    SELECT
      COALESCE(sum(request.requested_days) FILTER (WHERE request.status = 'approved'), 0),
      COALESCE(sum(request.requested_days) FILTER (
        WHERE request.status = 'pending' AND request.id <> v_request.id
      ), 0)
    INTO v_used, v_pending
    FROM public.leave_requests AS request
    WHERE request.organization_id = p_organization_id
      AND request.employee_id = v_request.employee_id
      AND request.leave_type_id = v_request.leave_type_id
      AND date_part('year', request.start_date) = date_part('year', v_request.start_date);
    IF v_used + v_pending + v_request.requested_days > v_leave_type.annual_allowance_days THEN
      RAISE EXCEPTION 'The request exceeds the current annual leave balance'
        USING ERRCODE = '22023';
    END IF;
  END IF;

  UPDATE public.leave_requests
  SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
      reviewer_user_id = (SELECT auth.uid()),
      reviewed_at = pg_catalog.now(),
      review_note = NULLIF(btrim(p_review_note), '')
  WHERE id = v_request.id;
  INSERT INTO public.leave_request_events (
    organization_id, leave_request_id, employee_id, actor_user_id,
    event_type, old_status, new_status, details
  )
  VALUES (
    p_organization_id, v_request.id, v_request.employee_id, (SELECT auth.uid()),
    CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    'pending', CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    pg_catalog.jsonb_build_object('review_note', p_review_note)
  );
END;
$function$;

CREATE FUNCTION public.cancel_leave_request(
  p_organization_id uuid,
  p_leave_request_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_request public.leave_requests%ROWTYPE;
BEGIN
  SELECT * INTO v_request
  FROM public.leave_requests AS request
  WHERE request.organization_id = p_organization_id
    AND request.id = p_leave_request_id
    AND request.employee_id = v_employee_id
  FOR UPDATE;
  IF NOT FOUND OR v_request.status NOT IN ('pending', 'approved')
     OR (v_request.status = 'approved'
         AND v_request.start_date <= (pg_catalog.now() AT TIME ZONE 'UTC')::date) THEN
    RAISE EXCEPTION 'This leave request cannot be cancelled'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.leave_requests
  SET status = 'cancelled',
      reviewer_user_id = NULL,
      reviewed_at = NULL,
      review_note = NULL
  WHERE id = v_request.id;
  INSERT INTO public.leave_request_events (
    organization_id, leave_request_id, employee_id, actor_user_id,
    event_type, old_status, new_status
  )
  VALUES (
    p_organization_id, v_request.id, v_employee_id, (SELECT auth.uid()),
    'cancelled', v_request.status, 'cancelled'
  );
END;
$function$;

CREATE FUNCTION public.get_leave_balances(
  p_organization_id uuid,
  p_year integer DEFAULT EXTRACT(YEAR FROM pg_catalog.now())::integer,
  p_employee_id uuid DEFAULT NULL
)
RETURNS TABLE (
  leave_type_id uuid,
  leave_type_name text,
  annual_allowance numeric,
  used_days numeric,
  pending_days numeric,
  remaining_days numeric
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := COALESCE(
    p_employee_id, public.current_workforce_employee(p_organization_id)
  );
BEGIN
  IF p_year NOT BETWEEN 2000 AND 2200 OR NOT public.can_access_workforce_employee(
    p_organization_id, v_employee_id, 'leave'
  ) THEN
    RAISE EXCEPTION 'Leave balance access is not authorized'
      USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT leave_type.id, leave_type.name, leave_type.annual_allowance_days,
    COALESCE(sum(request.requested_days) FILTER (WHERE request.status = 'approved'), 0),
    COALESCE(sum(request.requested_days) FILTER (WHERE request.status = 'pending'), 0),
    leave_type.annual_allowance_days
      - COALESCE(sum(request.requested_days) FILTER (WHERE request.status = 'approved'), 0)
      - COALESCE(sum(request.requested_days) FILTER (WHERE request.status = 'pending'), 0)
  FROM public.leave_types AS leave_type
  LEFT JOIN public.leave_requests AS request
    ON request.organization_id = leave_type.organization_id
   AND request.leave_type_id = leave_type.id
   AND request.employee_id = v_employee_id
   AND date_part('year', request.start_date) = p_year
   AND request.status IN ('approved', 'pending')
  WHERE leave_type.organization_id = p_organization_id
    AND leave_type.is_active
  GROUP BY leave_type.id, leave_type.name, leave_type.annual_allowance_days;
END;
$function$;

CREATE FUNCTION public.set_work_monitoring_settings(
  p_organization_id uuid,
  p_enabled boolean,
  p_notice_text text,
  p_retention_days integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_settings public.work_monitoring_settings%ROWTYPE;
  v_notice_version integer;
BEGIN
  IF NOT public.has_organization_permission(p_organization_id, 'monitoring:manage') THEN
    RAISE EXCEPTION 'Monitoring configuration is not authorized'
      USING ERRCODE = '42501';
  END IF;
  IF length(btrim(COALESCE(p_notice_text, ''))) NOT BETWEEN 30 AND 2000
     OR p_retention_days NOT BETWEEN 30 AND 730 THEN
    RAISE EXCEPTION 'Monitoring notice or retention period is invalid'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO STRICT v_settings
  FROM public.work_monitoring_settings AS settings
  WHERE settings.organization_id = p_organization_id
  FOR UPDATE;
  v_notice_version := v_settings.notice_version
    + CASE WHEN v_settings.notice_text IS DISTINCT FROM btrim(p_notice_text)
      THEN 1 ELSE 0 END;
  UPDATE public.work_monitoring_settings
  SET enabled = p_enabled,
      notice_text = btrim(p_notice_text),
      notice_version = v_notice_version,
      retention_days = p_retention_days,
      updated_by = (SELECT auth.uid()),
      updated_at = pg_catalog.now()
  WHERE organization_id = p_organization_id;
  RETURN v_notice_version;
END;
$function$;

CREATE FUNCTION public.acknowledge_work_monitoring(
  p_organization_id uuid,
  p_notice_version integer
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_settings public.work_monitoring_settings%ROWTYPE;
BEGIN
  IF NOT public.is_organization_member(p_organization_id) THEN
    RAISE EXCEPTION 'Organization membership is required'
      USING ERRCODE = '42501';
  END IF;
  SELECT * INTO STRICT v_settings
  FROM public.work_monitoring_settings AS settings
  WHERE settings.organization_id = p_organization_id;
  IF NOT v_settings.enabled OR p_notice_version <> v_settings.notice_version THEN
    RAISE EXCEPTION 'The current monitoring notice is unavailable'
      USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.work_monitoring_acknowledgements (
    organization_id, user_id, notice_version
  )
  VALUES (p_organization_id, (SELECT auth.uid()), p_notice_version)
  ON CONFLICT DO NOTHING;
END;
$function$;

CREATE FUNCTION public.capture_acknowledged_work_activity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid;
BEGIN
  IF NEW.actor_user_id IS NULL THEN
    RETURN NEW;
  END IF;
  SELECT employee.id INTO v_employee_id
  FROM public.employees AS employee
  JOIN public.work_monitoring_settings AS settings
    ON settings.organization_id = employee.organization_id
   AND settings.enabled
  JOIN public.work_monitoring_acknowledgements AS acknowledgement
    ON acknowledgement.organization_id = employee.organization_id
   AND acknowledgement.user_id = employee.user_id
   AND acknowledgement.notice_version = settings.notice_version
  WHERE employee.organization_id = NEW.organization_id
    AND employee.user_id = NEW.actor_user_id
    AND employee.employment_status IN ('active', 'on_leave')
  LIMIT 1;
  IF v_employee_id IS NOT NULL THEN
    INSERT INTO public.work_activity_records (
      organization_id, employee_id, source_activity_id, event_type, recorded_at
    )
    VALUES (
      NEW.organization_id, v_employee_id, NEW.id, NEW.event_type, NEW.created_at
    )
    ON CONFLICT (source_activity_id) DO NOTHING;
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER task_activity_capture_acknowledged_work
  AFTER INSERT ON public.task_activity
  FOR EACH ROW EXECUTE FUNCTION public.capture_acknowledged_work_activity();

CREATE FUNCTION public.get_work_activity_summary(
  p_organization_id uuid,
  p_from timestamptz,
  p_to timestamptz
)
RETURNS TABLE (
  employee_id uuid,
  employee_name text,
  department_name text,
  recorded_events bigint,
  last_activity_at timestamptz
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
      public.has_organization_permission(p_organization_id, 'monitoring:read_assigned')
      AND public.organization_user_has_role(p_organization_id, (SELECT auth.uid()), 'manager')
    )
  ) THEN
    RAISE EXCEPTION 'Monitoring summaries are not authorized'
      USING ERRCODE = '42501';
  END IF;
  SELECT * INTO STRICT v_settings
  FROM public.work_monitoring_settings AS settings
  WHERE settings.organization_id = p_organization_id;
  IF NOT v_settings.enabled
     OR p_from IS NULL OR p_to IS NULL OR p_to <= p_from
     OR p_to > pg_catalog.clock_timestamp()
     OR p_from < pg_catalog.clock_timestamp()
       - pg_catalog.make_interval(days => v_settings.retention_days) THEN
    RAISE EXCEPTION 'Monitoring is disabled or the requested period is outside retention'
      USING ERRCODE = '22023';
  END IF;

  RETURN QUERY
  SELECT employee.id,
         pg_catalog.concat_ws(' ', employee.first_name, employee.last_name),
         department.name,
         pg_catalog.count(activity.id),
         pg_catalog.max(activity.recorded_at)
  FROM public.employees AS employee
  JOIN public.organization_memberships AS membership
    ON membership.organization_id = employee.organization_id
   AND membership.user_id = employee.user_id
  JOIN public.work_monitoring_acknowledgements AS acknowledgement
    ON acknowledgement.organization_id = membership.organization_id
   AND acknowledgement.user_id = membership.user_id
   AND acknowledgement.notice_version = v_settings.notice_version
  LEFT JOIN public.departments AS department
    ON department.organization_id = employee.organization_id
   AND department.id = employee.department_id
  LEFT JOIN public.work_activity_records AS activity
    ON activity.organization_id = employee.organization_id
   AND activity.employee_id = employee.id
   AND activity.recorded_at >= p_from
   AND activity.recorded_at < p_to
  WHERE employee.organization_id = p_organization_id
    AND (
      public.has_organization_permission(p_organization_id, 'monitoring:read')
      OR public.is_assigned_department_manager(p_organization_id, employee.department_id)
    )
  GROUP BY employee.id, employee.first_name, employee.last_name, department.name
  ORDER BY employee.last_name, employee.first_name;
END;
$function$;

CREATE FUNCTION public.prune_expired_work_activity()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_deleted integer;
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role' THEN
    RAISE EXCEPTION 'Service role is required to prune activity records'
      USING ERRCODE = '42501';
  END IF;
  DELETE FROM public.work_activity_records AS activity
  USING public.work_monitoring_settings AS settings
  WHERE settings.organization_id = activity.organization_id
    AND activity.recorded_at < pg_catalog.clock_timestamp()
      - pg_catalog.make_interval(days => settings.retention_days);
  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  RETURN v_deleted;
END;
$function$;

CREATE FUNCTION public.get_workforce_report(
  p_organization_id uuid,
  p_from date,
  p_to date
)
RETURNS TABLE (
  report_date date,
  check_ins bigint,
  late_arrivals bigint,
  approved_leave_days bigint,
  completed_tasks bigint,
  recorded_work_events bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_all boolean;
  v_manager boolean;
  v_employee_id uuid;
  v_department_ids uuid[];
BEGIN
  IF NOT public.is_organization_member(p_organization_id) THEN
    RAISE EXCEPTION 'Organization membership is required'
      USING ERRCODE = '42501';
  END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from
     OR p_to - p_from > 366 OR p_to > (pg_catalog.now() AT TIME ZONE 'UTC')::date THEN
    RAISE EXCEPTION 'Report date range is invalid or exceeds 366 days'
      USING ERRCODE = '22023';
  END IF;

  v_all := public.has_organization_permission(p_organization_id, 'reports:read');
  v_manager := public.organization_user_has_role(
    p_organization_id, (SELECT auth.uid()), 'manager'
  ) AND public.has_organization_permission(p_organization_id, 'reports:read_assigned');
  IF NOT v_all AND NOT v_manager THEN
    SELECT employee.id INTO v_employee_id
    FROM public.employees AS employee
    WHERE employee.organization_id = p_organization_id
      AND employee.user_id = (SELECT auth.uid())
      AND employee.employment_status IN ('active', 'on_leave')
    LIMIT 1;
    IF v_employee_id IS NULL THEN
      RAISE EXCEPTION 'Workforce report access is not authorized'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  IF v_manager AND NOT v_all THEN
    SELECT COALESCE(pg_catalog.array_agg(assignment.department_id), ARRAY[]::uuid[])
    INTO v_department_ids
    FROM public.department_management_assignments AS assignment
    WHERE assignment.organization_id = p_organization_id
      AND assignment.user_id = (SELECT auth.uid());
  END IF;

  RETURN QUERY
  WITH days AS (
    SELECT generate_series(p_from, p_to, interval '1 day')::date AS day
  )
  SELECT days.day,
    (
      SELECT pg_catalog.count(*)
      FROM public.attendance_days AS attendance
      JOIN public.employees AS employee
        ON employee.organization_id = attendance.organization_id
       AND employee.id = attendance.employee_id
      WHERE attendance.organization_id = p_organization_id
        AND attendance.work_date = days.day
        AND (
          v_all OR (v_manager AND employee.department_id = ANY(v_department_ids))
          OR employee.id = v_employee_id
        )
    ),
    (
      SELECT pg_catalog.count(*)
      FROM public.attendance_days AS attendance
      JOIN public.employees AS employee
        ON employee.organization_id = attendance.organization_id
       AND employee.id = attendance.employee_id
      WHERE attendance.organization_id = p_organization_id
        AND attendance.work_date = days.day AND attendance.is_late
        AND (
          v_all OR (v_manager AND employee.department_id = ANY(v_department_ids))
          OR employee.id = v_employee_id
        )
    ),
    (
      SELECT pg_catalog.count(*)
      FROM public.leave_requests AS request
      JOIN public.employees AS employee
        ON employee.organization_id = request.organization_id
       AND employee.id = request.employee_id
      WHERE request.organization_id = p_organization_id
        AND request.status = 'approved'
        AND days.day BETWEEN request.start_date AND request.end_date
        AND EXTRACT(ISODOW FROM days.day)::integer BETWEEN 1 AND 5
        AND (
          v_all OR (v_manager AND employee.department_id = ANY(v_department_ids))
          OR employee.id = v_employee_id
        )
    ),
    (
      SELECT pg_catalog.count(*)
      FROM public.tasks AS task
      JOIN public.projects AS project
        ON project.organization_id = task.organization_id
       AND project.id = task.project_id
      WHERE task.organization_id = p_organization_id
        AND task.status = 'done' AND task.updated_at::date = days.day
        AND (
          v_all OR (v_manager AND project.department_id = ANY(v_department_ids))
          OR task.assignee_user_id = (SELECT auth.uid())
        )
    ),
    (
      SELECT pg_catalog.count(*)
      FROM public.work_activity_records AS activity
      JOIN public.employees AS employee
        ON employee.organization_id = activity.organization_id
       AND employee.id = activity.employee_id
      JOIN public.work_monitoring_settings AS settings
        ON settings.organization_id = activity.organization_id
       AND settings.enabled
      JOIN public.work_monitoring_acknowledgements AS acknowledgement
        ON acknowledgement.organization_id = employee.organization_id
       AND acknowledgement.user_id = employee.user_id
       AND acknowledgement.notice_version = settings.notice_version
      WHERE activity.organization_id = p_organization_id
        AND activity.recorded_at::date = days.day
        AND activity.recorded_at >= pg_catalog.clock_timestamp()
          - pg_catalog.make_interval(days => settings.retention_days)
        AND (
          v_all OR (v_manager AND employee.department_id = ANY(v_department_ids))
          OR employee.id = v_employee_id
        )
    )
  FROM days
  ORDER BY days.day;
END;
$function$;

ALTER TABLE public.attendance_policies ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance_policy_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance_days ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance_corrections ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.leave_types ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.leave_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.leave_request_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.work_monitoring_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.work_monitoring_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.work_monitoring_acknowledgements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.work_activity_records ENABLE ROW LEVEL SECURITY;

CREATE POLICY attendance_policies_read
  ON public.attendance_policies FOR SELECT TO authenticated
  USING (public.is_organization_member(organization_id));
CREATE POLICY attendance_policy_audit_read
  ON public.attendance_policy_audit FOR SELECT TO authenticated
  USING (public.has_organization_permission(organization_id, 'attendance:manage'));
CREATE POLICY attendance_days_read
  ON public.attendance_days FOR SELECT TO authenticated
  USING (public.can_access_workforce_employee(organization_id, employee_id, 'attendance'));
CREATE POLICY attendance_corrections_read
  ON public.attendance_corrections FOR SELECT TO authenticated
  USING (public.can_access_workforce_employee(organization_id, employee_id, 'attendance'));
CREATE POLICY attendance_events_read
  ON public.attendance_events FOR SELECT TO authenticated
  USING (public.can_access_workforce_employee(organization_id, employee_id, 'attendance'));
CREATE POLICY leave_types_read
  ON public.leave_types FOR SELECT TO authenticated
  USING (public.is_organization_member(organization_id));
CREATE POLICY leave_types_manage
  ON public.leave_types FOR ALL TO authenticated
  USING (public.has_organization_permission(organization_id, 'leave:manage'))
  WITH CHECK (public.has_organization_permission(organization_id, 'leave:manage'));
CREATE POLICY leave_requests_read
  ON public.leave_requests FOR SELECT TO authenticated
  USING (public.can_access_workforce_employee(organization_id, employee_id, 'leave'));
CREATE POLICY leave_request_events_read
  ON public.leave_request_events FOR SELECT TO authenticated
  USING (public.can_access_workforce_employee(organization_id, employee_id, 'leave'));
CREATE POLICY monitoring_settings_read
  ON public.work_monitoring_settings FOR SELECT TO authenticated
  USING (public.is_organization_member(organization_id));
CREATE POLICY monitoring_audit_read
  ON public.work_monitoring_audit FOR SELECT TO authenticated
  USING (public.has_organization_permission(organization_id, 'monitoring:manage'));
CREATE POLICY monitoring_acknowledgements_read
  ON public.work_monitoring_acknowledgements FOR SELECT TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    OR public.has_organization_permission(organization_id, 'monitoring:manage')
  );
CREATE POLICY work_activity_records_read
  ON public.work_activity_records FOR SELECT TO authenticated
  USING (public.can_access_workforce_employee(organization_id, employee_id, 'monitoring'));

REVOKE ALL ON TABLE
  public.attendance_policies, public.attendance_policy_audit,
  public.attendance_days, public.attendance_corrections, public.attendance_events,
  public.leave_types, public.leave_requests, public.leave_request_events,
  public.work_monitoring_settings, public.work_monitoring_audit,
  public.work_monitoring_acknowledgements, public.work_activity_records
FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE
  public.attendance_policies, public.attendance_policy_audit,
  public.attendance_days, public.attendance_corrections, public.attendance_events,
  public.leave_types, public.leave_requests, public.leave_request_events,
  public.work_monitoring_settings, public.work_monitoring_audit,
  public.work_monitoring_acknowledgements, public.work_activity_records
TO authenticated;
GRANT INSERT, UPDATE ON TABLE public.leave_types TO authenticated;

REVOKE ALL ON FUNCTION public.seed_workforce_organization() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.touch_workforce_updated_at() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.audit_attendance_policy_change() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.audit_monitoring_settings_change() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.capture_acknowledged_work_activity() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.can_access_workforce_employee(uuid, uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.current_workforce_employee(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.set_attendance_policy(uuid, text, time, time, integer, smallint[]) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.start_attendance(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.start_attendance_break(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.end_attendance_break(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.end_attendance(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.submit_attendance_correction(uuid, date, timestamptz, timestamptz, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.review_attendance_correction(uuid, uuid, boolean, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.leave_weekdays(date, date) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.submit_leave_request(uuid, uuid, date, date, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.review_leave_request(uuid, uuid, boolean, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.cancel_leave_request(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_leave_balances(uuid, integer, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.set_work_monitoring_settings(uuid, boolean, text, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.acknowledge_work_monitoring(uuid, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_work_activity_summary(uuid, timestamptz, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.prune_expired_work_activity() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_workforce_report(uuid, date, date) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.can_access_workforce_employee(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.current_workforce_employee(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_attendance_policy(uuid, text, time, time, integer, smallint[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.start_attendance(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.start_attendance_break(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.end_attendance_break(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.end_attendance(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.submit_attendance_correction(uuid, date, timestamptz, timestamptz, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.review_attendance_correction(uuid, uuid, boolean, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.submit_leave_request(uuid, uuid, date, date, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.review_leave_request(uuid, uuid, boolean, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_leave_request(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_leave_balances(uuid, integer, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_work_monitoring_settings(uuid, boolean, text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.acknowledge_work_monitoring(uuid, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_work_activity_summary(uuid, timestamptz, timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_workforce_report(uuid, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.prune_expired_work_activity() TO service_role;
