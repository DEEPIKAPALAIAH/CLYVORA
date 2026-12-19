BEGIN;

ALTER TABLE public.leave_types
  ADD COLUMN accrual_method text NOT NULL DEFAULT 'annual'
    CHECK (accrual_method IN ('annual', 'monthly')),
  ADD COLUMN prorate_by_hire_date boolean NOT NULL DEFAULT false,
  ADD COLUMN carryover_limit_days numeric(6, 2) NOT NULL DEFAULT 0
    CHECK (carryover_limit_days BETWEEN 0 AND 366),
  ADD COLUMN carryover_expiry_months smallint NOT NULL DEFAULT 0
    CHECK (carryover_expiry_months BETWEEN 0 AND 12);

CREATE TABLE public.attendance_department_policies (
  organization_id uuid NOT NULL,
  department_id uuid NOT NULL,
  time_zone text NOT NULL DEFAULT 'UTC',
  scheduled_start time NOT NULL DEFAULT time '09:00',
  scheduled_end time NOT NULL DEFAULT time '17:00',
  grace_minutes integer NOT NULL DEFAULT 5 CHECK (grace_minutes BETWEEN 0 AND 240),
  workdays smallint[] NOT NULL DEFAULT ARRAY[1, 2, 3, 4, 5]::smallint[],
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_by uuid,
  PRIMARY KEY (organization_id, department_id),
  FOREIGN KEY (organization_id, department_id)
    REFERENCES public.departments (organization_id, id) ON DELETE CASCADE,
  CHECK (scheduled_end > scheduled_start),
  CHECK (pg_catalog.cardinality(workdays) BETWEEN 1 AND 7),
  CHECK (workdays <@ ARRAY[1, 2, 3, 4, 5, 6, 7]::smallint[])
);

CREATE TABLE public.attendance_schedule_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  department_id uuid,
  effective_date date NOT NULL,
  time_zone text NOT NULL,
  scheduled_start time NOT NULL,
  scheduled_end time NOT NULL,
  grace_minutes integer NOT NULL CHECK (grace_minutes BETWEEN 0 AND 240),
  workdays smallint[] NOT NULL,
  actor_user_id uuid,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, department_id)
    REFERENCES public.departments (organization_id, id) ON DELETE CASCADE,
  CHECK (scheduled_end > scheduled_start),
  CHECK (pg_catalog.cardinality(workdays) BETWEEN 1 AND 7),
  CHECK (workdays <@ ARRAY[1, 2, 3, 4, 5, 6, 7]::smallint[])
);
CREATE UNIQUE INDEX attendance_schedule_history_org_date_uidx
  ON public.attendance_schedule_history (organization_id, effective_date)
  WHERE department_id IS NULL;
CREATE UNIQUE INDEX attendance_schedule_history_department_date_uidx
  ON public.attendance_schedule_history (organization_id, department_id, effective_date)
  WHERE department_id IS NOT NULL;
CREATE INDEX attendance_schedule_history_lookup_idx
  ON public.attendance_schedule_history
    (organization_id, department_id, effective_date DESC);

CREATE TABLE public.attendance_department_policy_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  department_id uuid NOT NULL,
  actor_user_id uuid,
  old_values jsonb,
  new_values jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, department_id)
    REFERENCES public.departments (organization_id, id) ON DELETE CASCADE
);

CREATE TABLE public.attendance_breaks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  employee_id uuid NOT NULL,
  attendance_day_id uuid NOT NULL,
  started_at timestamptz NOT NULL,
  ended_at timestamptz,
  duration_seconds integer CHECK (duration_seconds IS NULL OR duration_seconds >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, employee_id, attendance_day_id)
    REFERENCES public.attendance_days (organization_id, employee_id, id)
    ON DELETE CASCADE,
  CHECK (
    (ended_at IS NULL AND duration_seconds IS NULL)
    OR (ended_at IS NOT NULL AND ended_at >= started_at AND duration_seconds IS NOT NULL)
  )
);
CREATE UNIQUE INDEX attendance_breaks_one_open_per_day_uidx
  ON public.attendance_breaks (organization_id, employee_id, attendance_day_id)
  WHERE ended_at IS NULL;
CREATE INDEX attendance_breaks_day_idx
  ON public.attendance_breaks (organization_id, attendance_day_id, started_at);

CREATE TABLE public.organization_holidays (
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  holiday_date date NOT NULL,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (organization_id, holiday_date)
);

CREATE TABLE public.leave_policy_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  actor_user_id uuid,
  subject_type text NOT NULL CHECK (subject_type IN ('leave_type', 'holiday')),
  subject_id text NOT NULL,
  action text NOT NULL CHECK (action IN ('created', 'updated', 'deleted')),
  old_values jsonb,
  new_values jsonb,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE TABLE public.leave_balance_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  employee_id uuid NOT NULL,
  leave_type_id uuid NOT NULL,
  event_type text NOT NULL CHECK (event_type = 'carryover'),
  source_year integer NOT NULL CHECK (source_year BETWEEN 2000 AND 2200),
  target_year integer NOT NULL CHECK (target_year = source_year + 1),
  amount_days numeric(6, 2) NOT NULL CHECK (amount_days BETWEEN 0 AND 366),
  expires_on date,
  actor_user_id uuid,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, employee_id)
    REFERENCES public.employees (organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, leave_type_id)
    REFERENCES public.leave_types (organization_id, id) ON DELETE CASCADE,
  UNIQUE (organization_id, employee_id, leave_type_id, event_type, source_year, target_year)
);
CREATE INDEX leave_balance_events_employee_year_idx
  ON public.leave_balance_events
    (organization_id, employee_id, target_year, leave_type_id);

ALTER TABLE public.work_monitoring_settings
  ADD COLUMN track_work_sessions boolean NOT NULL DEFAULT false;

CREATE TABLE public.work_sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  employee_id uuid NOT NULL,
  started_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  ended_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, employee_id)
    REFERENCES public.employees (organization_id, id) ON DELETE CASCADE,
  CHECK (ended_at IS NULL OR ended_at >= started_at)
);
CREATE UNIQUE INDEX work_sessions_one_open_per_employee_uidx
  ON public.work_sessions (organization_id, employee_id)
  WHERE ended_at IS NULL;
CREATE INDEX work_sessions_employee_time_idx
  ON public.work_sessions (organization_id, employee_id, started_at DESC);

CREATE TABLE public.work_session_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  employee_id uuid NOT NULL,
  work_session_id uuid NOT NULL REFERENCES public.work_sessions (id) ON DELETE CASCADE,
  event_type text NOT NULL CHECK (event_type IN ('started', 'ended')),
  actor_user_id uuid,
  event_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  FOREIGN KEY (organization_id, employee_id)
    REFERENCES public.employees (organization_id, id) ON DELETE CASCADE
);
CREATE INDEX work_session_events_employee_time_idx
  ON public.work_session_events (organization_id, employee_id, event_at DESC);

INSERT INTO public.attendance_schedule_history (
  organization_id, effective_date, time_zone, scheduled_start, scheduled_end,
  grace_minutes, workdays, actor_user_id
)
SELECT policy.organization_id,
       (pg_catalog.clock_timestamp() AT TIME ZONE policy.time_zone)::date,
       policy.time_zone, policy.scheduled_start, policy.scheduled_end,
       policy.grace_minutes, policy.workdays, policy.updated_by
FROM public.attendance_policies AS policy
ON CONFLICT (organization_id, effective_date) WHERE department_id IS NULL
DO UPDATE SET time_zone = EXCLUDED.time_zone,
              scheduled_start = EXCLUDED.scheduled_start,
              scheduled_end = EXCLUDED.scheduled_end,
              grace_minutes = EXCLUDED.grace_minutes,
              workdays = EXCLUDED.workdays,
              actor_user_id = EXCLUDED.actor_user_id;

CREATE FUNCTION public.seed_workforce_schedule_history()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  INSERT INTO public.attendance_schedule_history (
    organization_id, effective_date, time_zone, scheduled_start,
    scheduled_end, grace_minutes, workdays
  )
  SELECT policy.organization_id,
         (pg_catalog.clock_timestamp() AT TIME ZONE policy.time_zone)::date,
         policy.time_zone, policy.scheduled_start, policy.scheduled_end,
         policy.grace_minutes, policy.workdays
  FROM public.attendance_policies AS policy
  WHERE policy.organization_id = NEW.id
  ON CONFLICT (organization_id, effective_date) WHERE department_id IS NULL
  DO NOTHING;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER organizations_seed_workforce_schedule_history
  AFTER INSERT ON public.organizations
  FOR EACH ROW EXECUTE FUNCTION public.seed_workforce_schedule_history();

CREATE OR REPLACE FUNCTION public.audit_attendance_policy_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_effective_date date;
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
    v_effective_date := (pg_catalog.clock_timestamp() AT TIME ZONE NEW.time_zone)::date + 1;
    DELETE FROM public.attendance_schedule_history AS history
    WHERE history.organization_id = NEW.organization_id
      AND history.department_id IS NULL
      AND history.effective_date = v_effective_date;
    INSERT INTO public.attendance_schedule_history (
      organization_id, effective_date, time_zone, scheduled_start,
      scheduled_end, grace_minutes, workdays, actor_user_id
    )
    VALUES (
      NEW.organization_id, v_effective_date, NEW.time_zone,
      NEW.scheduled_start, NEW.scheduled_end, NEW.grace_minutes,
      NEW.workdays, (SELECT auth.uid())
    );
  END IF;
  RETURN NEW;
END;
$function$;

CREATE FUNCTION public.audit_attendance_department_policy_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_effective_date date;
BEGIN
  IF TG_OP = 'INSERT' OR (
    OLD.time_zone IS DISTINCT FROM NEW.time_zone
    OR OLD.scheduled_start IS DISTINCT FROM NEW.scheduled_start
    OR OLD.scheduled_end IS DISTINCT FROM NEW.scheduled_end
    OR OLD.grace_minutes IS DISTINCT FROM NEW.grace_minutes
    OR OLD.workdays IS DISTINCT FROM NEW.workdays
  ) THEN
    INSERT INTO public.attendance_department_policy_audit (
      organization_id, department_id, actor_user_id, old_values, new_values
    )
    VALUES (
      NEW.organization_id, NEW.department_id, (SELECT auth.uid()),
      CASE WHEN TG_OP = 'UPDATE' THEN pg_catalog.jsonb_build_object(
        'time_zone', OLD.time_zone, 'scheduled_start', OLD.scheduled_start,
        'scheduled_end', OLD.scheduled_end, 'grace_minutes', OLD.grace_minutes,
        'workdays', OLD.workdays
      ) ELSE NULL END,
      pg_catalog.jsonb_build_object(
        'time_zone', NEW.time_zone, 'scheduled_start', NEW.scheduled_start,
        'scheduled_end', NEW.scheduled_end, 'grace_minutes', NEW.grace_minutes,
        'workdays', NEW.workdays
      )
    );
    v_effective_date := (pg_catalog.clock_timestamp() AT TIME ZONE NEW.time_zone)::date + 1;
    DELETE FROM public.attendance_schedule_history AS history
    WHERE history.organization_id = NEW.organization_id
      AND history.department_id = NEW.department_id
      AND history.effective_date = v_effective_date;
    INSERT INTO public.attendance_schedule_history (
      organization_id, department_id, effective_date, time_zone,
      scheduled_start, scheduled_end, grace_minutes, workdays, actor_user_id
    )
    VALUES (
      NEW.organization_id, NEW.department_id, v_effective_date, NEW.time_zone,
      NEW.scheduled_start, NEW.scheduled_end, NEW.grace_minutes, NEW.workdays,
      (SELECT auth.uid())
    );
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER attendance_department_policy_audit_change
  AFTER INSERT OR UPDATE ON public.attendance_department_policies
  FOR EACH ROW EXECUTE FUNCTION public.audit_attendance_department_policy_change();

CREATE OR REPLACE FUNCTION public.set_attendance_policy(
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
  ) OR p_scheduled_start IS NULL OR p_scheduled_end IS NULL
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
    RAISE EXCEPTION 'Attendance policy does not exist' USING ERRCODE = 'P0002';
  END IF;
END;
$function$;

CREATE FUNCTION public.set_department_attendance_policy(
  p_organization_id uuid,
  p_department_id uuid,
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
  IF NOT (
    public.has_organization_permission(p_organization_id, 'attendance:manage')
    OR (
      public.has_organization_permission(p_organization_id, 'attendance:manage_assigned')
      AND public.is_assigned_department_manager(p_organization_id, p_department_id)
    )
  ) THEN
    RAISE EXCEPTION 'Department attendance schedule management is not authorized'
      USING ERRCODE = '42501';
  END IF;
  IF p_time_zone IS NULL OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_timezone_names AS zone
    WHERE zone.name = p_time_zone
  ) OR p_scheduled_start IS NULL OR p_scheduled_end IS NULL
     OR p_scheduled_end <= p_scheduled_start
     OR p_grace_minutes NOT BETWEEN 0 AND 240
     OR p_workdays IS NULL OR pg_catalog.cardinality(p_workdays) NOT BETWEEN 1 AND 7
     OR NOT (p_workdays <@ ARRAY[1, 2, 3, 4, 5, 6, 7]::smallint[])
     OR NOT EXISTS (
       SELECT 1 FROM public.departments AS department
       WHERE department.organization_id = p_organization_id
         AND department.id = p_department_id
     ) THEN
    RAISE EXCEPTION 'The department attendance schedule is invalid'
      USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.attendance_department_policies (
    organization_id, department_id, time_zone, scheduled_start, scheduled_end,
    grace_minutes, workdays, updated_by
  )
  VALUES (
    p_organization_id, p_department_id, p_time_zone, p_scheduled_start,
    p_scheduled_end, p_grace_minutes, p_workdays, (SELECT auth.uid())
  )
  ON CONFLICT (organization_id, department_id)
  DO UPDATE SET time_zone = EXCLUDED.time_zone,
                scheduled_start = EXCLUDED.scheduled_start,
                scheduled_end = EXCLUDED.scheduled_end,
                grace_minutes = EXCLUDED.grace_minutes,
                workdays = EXCLUDED.workdays,
                updated_by = EXCLUDED.updated_by,
                updated_at = pg_catalog.now();
END;
$function$;

CREATE OR REPLACE FUNCTION public.classify_attendance_day()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_department_id uuid;
  v_time_zone text;
  v_start time;
  v_end time;
  v_grace integer;
  v_workdays smallint[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT employee.department_id INTO v_department_id
    FROM public.employees AS employee
    WHERE employee.organization_id = NEW.organization_id
      AND employee.id = NEW.employee_id;
    IF v_department_id IS NOT NULL THEN
      SELECT history.time_zone, history.scheduled_start, history.scheduled_end,
             history.grace_minutes, history.workdays
      INTO v_time_zone, v_start, v_end, v_grace, v_workdays
      FROM public.attendance_schedule_history AS history
      WHERE history.organization_id = NEW.organization_id
        AND history.department_id = v_department_id
        AND history.effective_date <= NEW.work_date
      ORDER BY history.effective_date DESC
      LIMIT 1;
    END IF;
    IF v_time_zone IS NULL THEN
      SELECT history.time_zone, history.scheduled_start, history.scheduled_end,
             history.grace_minutes, history.workdays
      INTO v_time_zone, v_start, v_end, v_grace, v_workdays
      FROM public.attendance_schedule_history AS history
      WHERE history.organization_id = NEW.organization_id
        AND history.department_id IS NULL
        AND history.effective_date <= NEW.work_date
      ORDER BY history.effective_date DESC
      LIMIT 1;
    END IF;
    IF v_time_zone IS NULL THEN
      SELECT policy.time_zone, policy.scheduled_start, policy.scheduled_end,
             policy.grace_minutes, policy.workdays
      INTO STRICT v_time_zone, v_start, v_end, v_grace, v_workdays
      FROM public.attendance_policies AS policy
      WHERE policy.organization_id = NEW.organization_id;
    END IF;
    NEW.time_zone := v_time_zone;
    NEW.scheduled_start_at := (NEW.work_date + v_start) AT TIME ZONE v_time_zone;
    NEW.scheduled_end_at := (NEW.work_date + v_end) AT TIME ZONE v_time_zone;
    NEW.workdays := v_workdays;
    NEW.grace_minutes := v_grace;
  END IF;
  NEW.is_late := NEW.check_in_at IS NOT NULL
    AND EXTRACT(ISODOW FROM NEW.work_date)::smallint = ANY(NEW.workdays)
    AND NEW.check_in_at > NEW.scheduled_start_at
      + pg_catalog.make_interval(mins => NEW.grace_minutes);
  NEW.is_early_departure := NEW.check_out_at IS NOT NULL
    AND EXTRACT(ISODOW FROM NEW.work_date)::smallint = ANY(NEW.workdays)
    AND NEW.check_out_at < NEW.scheduled_end_at;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_attendance(p_organization_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_policy public.attendance_policies%ROWTYPE;
  v_department_policy public.attendance_department_policies%ROWTYPE;
  v_department_id uuid;
  v_time_zone text;
  v_scheduled_start time;
  v_scheduled_end time;
  v_grace_minutes integer;
  v_workdays smallint[];
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_local_date date;
  v_day_id uuid;
BEGIN
  SELECT employee.department_id INTO v_department_id
  FROM public.employees AS employee
  WHERE employee.organization_id = p_organization_id
    AND employee.id = v_employee_id;
  SELECT * INTO STRICT v_policy
  FROM public.attendance_policies AS policy
  WHERE policy.organization_id = p_organization_id;
  v_time_zone := v_policy.time_zone;
  v_scheduled_start := v_policy.scheduled_start;
  v_scheduled_end := v_policy.scheduled_end;
  v_grace_minutes := v_policy.grace_minutes;
  v_workdays := v_policy.workdays;
  IF v_department_id IS NOT NULL THEN
    SELECT * INTO v_department_policy
    FROM public.attendance_department_policies AS policy
    WHERE policy.organization_id = p_organization_id
      AND policy.department_id = v_department_id;
    IF FOUND THEN
      v_time_zone := v_department_policy.time_zone;
      v_scheduled_start := v_department_policy.scheduled_start;
      v_scheduled_end := v_department_policy.scheduled_end;
      v_grace_minutes := v_department_policy.grace_minutes;
      v_workdays := v_department_policy.workdays;
    END IF;
  END IF;
  v_local_date := (v_now AT TIME ZONE v_time_zone)::date;
  INSERT INTO public.attendance_days (
    organization_id, employee_id, work_date, time_zone,
    scheduled_start_at, scheduled_end_at, check_in_at, is_late,
    workdays, grace_minutes
  )
  VALUES (
    p_organization_id, v_employee_id, v_local_date, v_time_zone,
    (v_local_date + v_scheduled_start) AT TIME ZONE v_time_zone,
    (v_local_date + v_scheduled_end) AT TIME ZONE v_time_zone,
    v_now,
    EXTRACT(ISODOW FROM v_local_date)::smallint = ANY(v_workdays)
      AND v_now > (
        v_local_date + v_scheduled_start
        + pg_catalog.make_interval(mins => v_grace_minutes)
      ) AT TIME ZONE v_time_zone,
    v_workdays, v_grace_minutes
  )
  RETURNING id INTO v_day_id;
  INSERT INTO public.attendance_events (
    organization_id, employee_id, attendance_day_id, event_type, actor_user_id
  )
  VALUES (p_organization_id, v_employee_id, v_day_id, 'checked_in', (SELECT auth.uid()));
  RETURN v_day_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_attendance_break(p_organization_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_day public.attendance_days%ROWTYPE;
  v_break_id uuid;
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
  UPDATE public.attendance_days SET break_started_at = v_now WHERE id = v_day.id;
  INSERT INTO public.attendance_breaks (
    organization_id, employee_id, attendance_day_id, started_at
  )
  VALUES (p_organization_id, v_employee_id, v_day.id, v_now)
  RETURNING id INTO v_break_id;
  INSERT INTO public.attendance_events (
    organization_id, employee_id, attendance_day_id, event_type, actor_user_id,
    details
  )
  VALUES (
    p_organization_id, v_employee_id, v_day.id, 'break_started',
    (SELECT auth.uid()), pg_catalog.jsonb_build_object('break_id', v_break_id)
  );
  RETURN v_day.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.end_attendance_break(p_organization_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_day public.attendance_days%ROWTYPE;
  v_break public.attendance_breaks%ROWTYPE;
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
    RAISE EXCEPTION 'There is no active break to end' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_break
  FROM public.attendance_breaks AS break_period
  WHERE break_period.organization_id = p_organization_id
    AND break_period.employee_id = v_employee_id
    AND break_period.attendance_day_id = v_day.id
    AND break_period.ended_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The active break record is missing' USING ERRCODE = 'P0002';
  END IF;
  v_elapsed := GREATEST(
    0, FLOOR(EXTRACT(EPOCH FROM (v_now - v_break.started_at)))::integer
  );
  UPDATE public.attendance_breaks
  SET ended_at = v_now, duration_seconds = v_elapsed
  WHERE id = v_break.id;
  UPDATE public.attendance_days
  SET break_started_at = NULL, break_seconds = break_seconds + v_elapsed
  WHERE id = v_day.id;
  INSERT INTO public.attendance_events (
    organization_id, employee_id, attendance_day_id, event_type, actor_user_id,
    details
  )
  VALUES (
    p_organization_id, v_employee_id, v_day.id, 'break_ended',
    (SELECT auth.uid()),
    pg_catalog.jsonb_build_object('break_id', v_break.id, 'elapsed_seconds', v_elapsed)
  );
  RETURN v_day.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.submit_attendance_correction(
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
  v_time_zone text;
  v_local_date date;
  v_id uuid;
BEGIN
  SELECT policy.time_zone INTO STRICT v_time_zone
  FROM public.attendance_policies AS policy
  WHERE policy.organization_id = p_organization_id;
  SELECT department_policy.time_zone INTO v_time_zone
  FROM public.employees AS employee
  JOIN public.attendance_department_policies AS department_policy
    ON department_policy.organization_id = employee.organization_id
   AND department_policy.department_id = employee.department_id
  WHERE employee.organization_id = p_organization_id
    AND employee.id = v_employee_id;
  v_time_zone := COALESCE(v_time_zone, 'UTC');
  v_local_date := (pg_catalog.clock_timestamp() AT TIME ZONE v_time_zone)::date;
  IF p_work_date IS NULL OR p_work_date >= v_local_date
     OR p_work_date < v_local_date - 30
     OR (p_requested_check_in_at IS NULL AND p_requested_check_out_at IS NULL)
     OR (p_requested_check_in_at IS NOT NULL
         AND (p_requested_check_in_at AT TIME ZONE v_time_zone)::date <> p_work_date)
     OR (p_requested_check_out_at IS NOT NULL
         AND (p_requested_check_out_at AT TIME ZONE v_time_zone)::date <> p_work_date)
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

CREATE OR REPLACE FUNCTION public.seed_attendance_day_for_approved_correction()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_time_zone text;
  v_start time;
  v_end time;
  v_grace integer;
  v_workdays smallint[];
  v_department_id uuid;
BEGIN
  IF OLD.status <> 'pending' OR NEW.status <> 'approved' OR EXISTS (
    SELECT 1 FROM public.attendance_days AS day
    WHERE day.organization_id = NEW.organization_id
      AND day.employee_id = NEW.employee_id
      AND day.work_date = NEW.work_date
  ) THEN
    RETURN NEW;
  END IF;
  SELECT policy.time_zone, policy.scheduled_start, policy.scheduled_end,
         policy.grace_minutes, policy.workdays
  INTO STRICT v_time_zone, v_start, v_end, v_grace, v_workdays
  FROM public.attendance_policies AS policy
  WHERE policy.organization_id = NEW.organization_id;
  SELECT employee.department_id INTO v_department_id
  FROM public.employees AS employee
  WHERE employee.organization_id = NEW.organization_id
    AND employee.id = NEW.employee_id;
  IF v_department_id IS NOT NULL THEN
    SELECT policy.time_zone, policy.scheduled_start, policy.scheduled_end,
           policy.grace_minutes, policy.workdays
    INTO v_time_zone, v_start, v_end, v_grace, v_workdays
    FROM public.attendance_schedule_history AS policy
    WHERE policy.organization_id = NEW.organization_id
      AND policy.department_id = v_department_id
      AND policy.effective_date <= NEW.work_date
    ORDER BY policy.effective_date DESC
    LIMIT 1;
  END IF;
  IF v_time_zone IS NULL THEN
    SELECT history.time_zone, history.scheduled_start, history.scheduled_end,
           history.grace_minutes, history.workdays
    INTO v_time_zone, v_start, v_end, v_grace, v_workdays
    FROM public.attendance_schedule_history AS history
    WHERE history.organization_id = NEW.organization_id
      AND history.department_id IS NULL
      AND history.effective_date <= NEW.work_date
    ORDER BY history.effective_date DESC
    LIMIT 1;
  END IF;
  INSERT INTO public.attendance_days (
    organization_id, employee_id, work_date, time_zone,
    scheduled_start_at, scheduled_end_at, check_in_at, check_out_at,
    worked_seconds, workdays, grace_minutes
  )
  VALUES (
    NEW.organization_id, NEW.employee_id, NEW.work_date, v_time_zone,
    (NEW.work_date + v_start) AT TIME ZONE v_time_zone,
    (NEW.work_date + v_end) AT TIME ZONE v_time_zone,
    NEW.requested_check_in_at, NEW.requested_check_out_at,
    CASE WHEN NEW.requested_check_in_at IS NULL
              OR NEW.requested_check_out_at IS NULL THEN NULL
      ELSE GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (
        NEW.requested_check_out_at - NEW.requested_check_in_at
      )))::integer)
    END,
    v_workdays, v_grace
  )
  ON CONFLICT (organization_id, employee_id, work_date) DO NOTHING;
  RETURN NEW;
END;
$function$;

CREATE FUNCTION public.get_workforce_attendance_absences(
  p_organization_id uuid,
  p_from date,
  p_to date,
  p_department_id uuid DEFAULT NULL
)
RETURNS TABLE (
  absence_date date,
  employee_id uuid,
  employee_name text,
  department_id uuid,
  department_name text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_all boolean;
  v_manager boolean;
  v_self_id uuid;
BEGIN
  IF NOT public.is_organization_member(p_organization_id) THEN
    RAISE EXCEPTION 'Organization membership is required' USING ERRCODE = '42501';
  END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from OR p_to - p_from > 366 THEN
    RAISE EXCEPTION 'Absence date range is invalid or exceeds 366 days'
      USING ERRCODE = '22023';
  END IF;
  v_all := public.has_organization_permission(p_organization_id, 'attendance:manage');
  v_manager := public.has_organization_permission(
    p_organization_id, 'attendance:manage_assigned'
  ) AND public.organization_user_has_role(
    p_organization_id, (SELECT auth.uid()), 'manager'
  );
  SELECT employee.id INTO v_self_id
  FROM public.employees AS employee
  WHERE employee.organization_id = p_organization_id
    AND employee.user_id = (SELECT auth.uid())
    AND employee.employment_status IN ('active', 'on_leave')
  LIMIT 1;
  IF NOT v_all AND NOT v_manager AND v_self_id IS NULL THEN
    RAISE EXCEPTION 'Attendance absence access is not authorized'
      USING ERRCODE = '42501';
  END IF;
  IF p_department_id IS NOT NULL AND NOT (
    v_all OR (v_manager AND public.is_assigned_department_manager(
      p_organization_id, p_department_id
    ))
  ) THEN
    RAISE EXCEPTION 'Department attendance access is not authorized'
      USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  WITH days AS (
    SELECT series.day::date AS work_date
    FROM pg_catalog.generate_series(p_from, p_to, interval '1 day') AS series(day)
  ),
  eligible AS (
    SELECT employee.id, employee.first_name, employee.last_name, employee.department_id,
           department.name AS department_name
    FROM public.employees AS employee
    LEFT JOIN public.departments AS department
      ON department.organization_id = employee.organization_id
     AND department.id = employee.department_id
    WHERE employee.organization_id = p_organization_id
      AND employee.employment_status = 'active'
      AND (p_department_id IS NULL OR employee.department_id = p_department_id)
      AND (
        v_all
        OR (v_manager AND employee.department_id IS NOT NULL
            AND public.is_assigned_department_manager(
              p_organization_id, employee.department_id
            ))
        OR employee.id = v_self_id
      )
  )
  SELECT days.work_date, eligible.id,
         pg_catalog.concat_ws(' ', eligible.first_name, eligible.last_name),
         eligible.department_id, eligible.department_name
  FROM days
  CROSS JOIN eligible
  LEFT JOIN LATERAL (
    SELECT history.time_zone, history.workdays, history.scheduled_end
    FROM public.attendance_schedule_history AS history
    WHERE history.organization_id = p_organization_id
      AND history.department_id = eligible.department_id
      AND history.effective_date <= days.work_date
    ORDER BY history.effective_date DESC
    LIMIT 1
  ) AS department_schedule ON true
  LEFT JOIN LATERAL (
    SELECT history.time_zone, history.workdays, history.scheduled_end
    FROM public.attendance_schedule_history AS history
    WHERE history.organization_id = p_organization_id
      AND history.department_id IS NULL
      AND history.effective_date <= days.work_date
    ORDER BY history.effective_date DESC
    LIMIT 1
  ) AS organization_schedule ON true
  WHERE days.work_date <= (
      pg_catalog.clock_timestamp()
      AT TIME ZONE COALESCE(department_schedule.time_zone, organization_schedule.time_zone, 'UTC')
    )::date
    AND pg_catalog.clock_timestamp() >= (
      days.work_date + COALESCE(
        department_schedule.scheduled_end, organization_schedule.scheduled_end
      )
    ) AT TIME ZONE COALESCE(
      department_schedule.time_zone, organization_schedule.time_zone, 'UTC'
    )
    AND EXTRACT(ISODOW FROM days.work_date)::smallint = ANY(
      COALESCE(department_schedule.workdays, organization_schedule.workdays)
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.organization_holidays AS holiday
      WHERE holiday.organization_id = p_organization_id
        AND holiday.holiday_date = days.work_date
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.leave_requests AS request
      WHERE request.organization_id = p_organization_id
        AND request.employee_id = eligible.id
        AND request.status = 'approved'
        AND days.work_date BETWEEN request.start_date AND request.end_date
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.attendance_days AS attendance
      WHERE attendance.organization_id = p_organization_id
        AND attendance.employee_id = eligible.id
        AND attendance.work_date = days.work_date
        AND attendance.check_in_at IS NOT NULL
    )
  ORDER BY days.work_date DESC, eligible.last_name, eligible.first_name;
END;
$function$;

CREATE FUNCTION public.leave_workdays(
  p_organization_id uuid,
  p_start date,
  p_end date
)
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT COALESCE(pg_catalog.count(*) FILTER (
    WHERE EXTRACT(ISODOW FROM days.day)::integer BETWEEN 1 AND 5
      AND NOT EXISTS (
        SELECT 1 FROM public.organization_holidays AS holiday
        WHERE holiday.organization_id = p_organization_id
          AND holiday.holiday_date = days.day::date
      )
  ), 0)::integer
  FROM pg_catalog.generate_series(p_start, p_end, interval '1 day') AS days(day);
$function$;

CREATE FUNCTION public.leave_entitlement_days(
  p_organization_id uuid,
  p_employee_id uuid,
  p_leave_type_id uuid,
  p_year integer,
  p_as_of date DEFAULT (pg_catalog.now() AT TIME ZONE 'UTC')::date
)
RETURNS numeric
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_type public.leave_types%ROWTYPE;
  v_hired_on date;
  v_year_start date := pg_catalog.make_date(p_year, 1, 1);
  v_year_end date := pg_catalog.make_date(p_year, 12, 31);
  v_as_of date;
  v_days_in_year numeric;
  v_months numeric;
  v_allowance numeric;
  v_monthly numeric;
BEGIN
  SELECT * INTO STRICT v_type
  FROM public.leave_types AS leave_type
  WHERE leave_type.organization_id = p_organization_id
    AND leave_type.id = p_leave_type_id;
  SELECT employee.hired_on INTO v_hired_on
  FROM public.employees AS employee
  WHERE employee.organization_id = p_organization_id
    AND employee.id = p_employee_id;
  v_days_in_year := v_year_end - v_year_start + 1;
  v_as_of := CASE WHEN p_year > EXTRACT(YEAR FROM p_as_of)::integer
    THEN v_year_end ELSE LEAST(p_as_of, v_year_end) END;
  IF v_hired_on > v_year_end THEN
    RETURN 0;
  END IF;

  IF v_type.accrual_method = 'monthly' THEN
    v_months := CASE
      WHEN p_year > EXTRACT(YEAR FROM p_as_of)::integer THEN 12
      WHEN p_year < EXTRACT(YEAR FROM p_as_of)::integer THEN 12
      ELSE EXTRACT(MONTH FROM v_as_of)::numeric
    END;
    IF v_type.prorate_by_hire_date AND v_hired_on IS NOT NULL
       AND EXTRACT(YEAR FROM v_hired_on)::integer = p_year THEN
      v_months := GREATEST(
        0,
        v_months - EXTRACT(MONTH FROM v_hired_on)::numeric + 1
          - (EXTRACT(DAY FROM v_hired_on)::numeric - 1)
            / EXTRACT(DAY FROM (
              pg_catalog.date_trunc('month', v_hired_on::timestamp)
                + interval '1 month - 1 day'
            )::date)
      );
    END IF;
    v_allowance := v_type.annual_allowance_days * v_months / 12;
  ELSE
    v_allowance := v_type.annual_allowance_days;
    IF v_type.prorate_by_hire_date AND v_hired_on IS NOT NULL
       AND v_hired_on > v_year_start THEN
      IF v_hired_on > v_year_end THEN
        v_allowance := 0;
      ELSE
        v_allowance := v_allowance
          * (v_year_end - GREATEST(v_hired_on, v_year_start) + 1)
          / v_days_in_year;
      END IF;
    END IF;
  END IF;
  RETURN ROUND(GREATEST(0, v_allowance), 2);
END;
$function$;

CREATE FUNCTION public.audit_leave_policy_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_org_id uuid;
  v_subject_id text;
  v_old jsonb;
  v_new jsonb;
  v_action text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_org_id := OLD.organization_id;
    v_subject_id := OLD.id::text;
    v_old := pg_catalog.to_jsonb(OLD);
    v_action := 'deleted';
  ELSIF TG_OP = 'INSERT' THEN
    v_org_id := NEW.organization_id;
    v_subject_id := NEW.id::text;
    v_new := pg_catalog.to_jsonb(NEW);
    v_action := 'created';
  ELSE
    v_org_id := NEW.organization_id;
    v_subject_id := NEW.id::text;
    v_old := pg_catalog.to_jsonb(OLD);
    v_new := pg_catalog.to_jsonb(NEW);
    v_action := 'updated';
  END IF;
  INSERT INTO public.leave_policy_audit (
    organization_id, actor_user_id, subject_type, subject_id, action,
    old_values, new_values
  )
  VALUES (
    v_org_id, (SELECT auth.uid()), 'leave_type', v_subject_id, v_action,
    v_old, v_new
  );
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER leave_types_policy_audit
  AFTER INSERT OR UPDATE OR DELETE ON public.leave_types
  FOR EACH ROW EXECUTE FUNCTION public.audit_leave_policy_change();

CREATE FUNCTION public.audit_organization_holiday_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_org_id uuid;
  v_subject_id text;
  v_old jsonb;
  v_new jsonb;
  v_action text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_org_id := OLD.organization_id;
    v_subject_id := OLD.holiday_date::text;
    v_old := pg_catalog.to_jsonb(OLD);
    v_action := 'deleted';
  ELSIF TG_OP = 'INSERT' THEN
    v_org_id := NEW.organization_id;
    v_subject_id := NEW.holiday_date::text;
    v_new := pg_catalog.to_jsonb(NEW);
    v_action := 'created';
  ELSE
    v_org_id := NEW.organization_id;
    v_subject_id := NEW.holiday_date::text;
    v_old := pg_catalog.to_jsonb(OLD);
    v_new := pg_catalog.to_jsonb(NEW);
    v_action := 'updated';
  END IF;
  INSERT INTO public.leave_policy_audit (
    organization_id, actor_user_id, subject_type, subject_id, action,
    old_values, new_values
  )
  VALUES (
    v_org_id, (SELECT auth.uid()), 'holiday', v_subject_id, v_action,
    v_old, v_new
  );
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER organization_holidays_audit
  AFTER INSERT OR UPDATE OR DELETE ON public.organization_holidays
  FOR EACH ROW EXECUTE FUNCTION public.audit_organization_holiday_change();

CREATE FUNCTION public.add_organization_holiday(
  p_organization_id uuid,
  p_holiday_date date,
  p_name text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NOT public.has_organization_permission(p_organization_id, 'leave:manage') THEN
    RAISE EXCEPTION 'Holiday calendar management is not authorized'
      USING ERRCODE = '42501';
  END IF;
  IF p_holiday_date IS NULL OR length(btrim(COALESCE(p_name, ''))) NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'Holiday details are invalid' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.organization_holidays (
    organization_id, holiday_date, name, created_by
  )
  VALUES (p_organization_id, p_holiday_date, btrim(p_name), (SELECT auth.uid()))
  ON CONFLICT (organization_id, holiday_date)
  DO UPDATE SET name = EXCLUDED.name, created_by = EXCLUDED.created_by;
END;
$function$;

CREATE FUNCTION public.delete_organization_holiday(
  p_organization_id uuid,
  p_holiday_date date
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NOT public.has_organization_permission(p_organization_id, 'leave:manage') THEN
    RAISE EXCEPTION 'Holiday calendar management is not authorized'
      USING ERRCODE = '42501';
  END IF;
  DELETE FROM public.organization_holidays
  WHERE organization_id = p_organization_id
    AND holiday_date = p_holiday_date;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Holiday was not found' USING ERRCODE = 'P0002';
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.submit_leave_request(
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
  v_entitlement numeric;
  v_carryover numeric;
  v_request_id uuid;
BEGIN
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_end_date < p_start_date
     OR date_part('year', p_start_date) <> date_part('year', p_end_date)
     OR p_start_date < (pg_catalog.now() AT TIME ZONE 'UTC')::date
     OR length(btrim(COALESCE(p_reason, ''))) NOT BETWEEN 3 AND 2000 THEN
    RAISE EXCEPTION 'The leave request details are invalid' USING ERRCODE = '22023';
  END IF;
  v_days := public.leave_workdays(p_organization_id, p_start_date, p_end_date);
  IF v_days < 1 THEN
    RAISE EXCEPTION 'Leave must include at least one non-holiday weekday'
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
    AND leave_type.is_active
  FOR SHARE;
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
    RAISE EXCEPTION 'This request overlaps an existing request' USING ERRCODE = '23505';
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
  v_entitlement := public.leave_entitlement_days(
    p_organization_id, v_employee_id, p_leave_type_id,
    date_part('year', p_start_date)::integer, (pg_catalog.now() AT TIME ZONE 'UTC')::date
  );
  SELECT COALESCE(sum(event.amount_days), 0) INTO v_carryover
  FROM public.leave_balance_events AS event
  WHERE event.organization_id = p_organization_id
    AND event.employee_id = v_employee_id
    AND event.leave_type_id = p_leave_type_id
    AND event.target_year = date_part('year', p_start_date)::integer
    AND (event.expires_on IS NULL OR event.expires_on >= (pg_catalog.now() AT TIME ZONE 'UTC')::date);
  IF v_used + v_pending + v_days > v_entitlement + v_carryover THEN
    RAISE EXCEPTION 'The request exceeds the available accrued and carried leave balance'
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
    'submitted', 'pending',
    pg_catalog.jsonb_build_object(
      'requested_days', v_days, 'notification_hook', 'leave_request_events'
    )
  );
  RETURN v_request_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.review_leave_request(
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
  v_entitlement numeric;
  v_carryover numeric;
BEGIN
  SELECT * INTO v_request
  FROM public.leave_requests AS request
  WHERE request.organization_id = p_organization_id
    AND request.id = p_leave_request_id
  FOR UPDATE;
  IF NOT FOUND OR v_request.status <> 'pending' THEN
    RAISE EXCEPTION 'Pending leave request was not found' USING ERRCODE = 'P0002';
  END IF;
  IF NOT public.can_access_workforce_employee(
    p_organization_id, v_request.employee_id, 'leave'
  ) OR v_request.employee_id = (
    SELECT employee.id FROM public.employees AS employee
    WHERE employee.organization_id = p_organization_id
      AND employee.user_id = (SELECT auth.uid())
    LIMIT 1
  ) THEN
    RAISE EXCEPTION 'Leave request review is not authorized' USING ERRCODE = '42501';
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
      AND leave_type.id = v_request.leave_type_id
      AND leave_type.is_active
    FOR SHARE;
    IF v_leave_type.max_consecutive_days IS NOT NULL
       AND v_request.requested_days > v_leave_type.max_consecutive_days THEN
      RAISE EXCEPTION 'The request exceeds the current consecutive-day policy'
        USING ERRCODE = '22023';
    END IF;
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
    v_entitlement := public.leave_entitlement_days(
      p_organization_id, v_request.employee_id, v_request.leave_type_id,
      date_part('year', v_request.start_date)::integer, (pg_catalog.now() AT TIME ZONE 'UTC')::date
    );
    SELECT COALESCE(sum(event.amount_days), 0) INTO v_carryover
    FROM public.leave_balance_events AS event
    WHERE event.organization_id = p_organization_id
      AND event.employee_id = v_request.employee_id
      AND event.leave_type_id = v_request.leave_type_id
      AND event.target_year = date_part('year', v_request.start_date)::integer
      AND (event.expires_on IS NULL OR event.expires_on >= (pg_catalog.now() AT TIME ZONE 'UTC')::date);
    IF v_used + v_pending + v_request.requested_days > v_entitlement + v_carryover THEN
      RAISE EXCEPTION 'The request exceeds the current accrued and carried leave balance'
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
    pg_catalog.jsonb_build_object(
      'review_note', p_review_note, 'notification_hook', 'leave_request_events'
    )
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_leave_balances(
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
    RAISE EXCEPTION 'Leave balance access is not authorized' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT leave_type.id, leave_type.name,
    entitlement.amount + COALESCE(carryover.amount, 0),
    COALESCE(sum(request.requested_days) FILTER (WHERE request.status = 'approved'), 0),
    COALESCE(sum(request.requested_days) FILTER (WHERE request.status = 'pending'), 0),
    entitlement.amount + COALESCE(carryover.amount, 0)
      - COALESCE(sum(request.requested_days) FILTER (WHERE request.status = 'approved'), 0)
      - COALESCE(sum(request.requested_days) FILTER (WHERE request.status = 'pending'), 0)
  FROM public.leave_types AS leave_type
  CROSS JOIN LATERAL (
    SELECT public.leave_entitlement_days(
      p_organization_id, v_employee_id, leave_type.id, p_year,
      (pg_catalog.now() AT TIME ZONE 'UTC')::date
    ) AS amount
  ) AS entitlement
  LEFT JOIN LATERAL (
    SELECT COALESCE(sum(event.amount_days), 0) AS amount
    FROM public.leave_balance_events AS event
    WHERE event.organization_id = p_organization_id
      AND event.employee_id = v_employee_id
      AND event.leave_type_id = leave_type.id
      AND event.target_year = p_year
      AND (event.expires_on IS NULL OR event.expires_on >= (pg_catalog.now() AT TIME ZONE 'UTC')::date)
  ) AS carryover ON true
  LEFT JOIN public.leave_requests AS request
    ON request.organization_id = leave_type.organization_id
   AND request.leave_type_id = leave_type.id
   AND request.employee_id = v_employee_id
   AND date_part('year', request.start_date) = p_year
   AND request.status IN ('approved', 'pending')
  WHERE leave_type.organization_id = p_organization_id
    AND leave_type.is_active
  GROUP BY leave_type.id, leave_type.name, entitlement.amount, carryover.amount;
END;
$function$;

CREATE FUNCTION public.close_leave_year(
  p_organization_id uuid,
  p_source_year integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee record;
  v_type record;
  v_entitlement numeric;
  v_used numeric;
  v_carryover numeric;
  v_expiry date;
  v_target_year integer := p_source_year + 1;
  v_inserted integer := 0;
  v_count integer;
BEGIN
  IF NOT public.has_organization_permission(p_organization_id, 'leave:manage') THEN
    RAISE EXCEPTION 'Leave year closing is not authorized' USING ERRCODE = '42501';
  END IF;
  IF p_source_year NOT BETWEEN 2000 AND 2199
     OR p_source_year >= EXTRACT(YEAR FROM (pg_catalog.now() AT TIME ZONE 'UTC'))::integer THEN
    RAISE EXCEPTION 'Only a completed leave year can be closed' USING ERRCODE = '22023';
  END IF;
  FOR v_employee IN
    SELECT employee.id
    FROM public.employees AS employee
    WHERE employee.organization_id = p_organization_id
      AND employee.employment_status <> 'terminated'
    ORDER BY employee.id
  LOOP
    PERFORM 1 FROM public.employees AS employee
    WHERE employee.organization_id = p_organization_id
      AND employee.id = v_employee.id
    FOR UPDATE;
    IF EXISTS (
      SELECT 1 FROM public.leave_requests AS request
      WHERE request.organization_id = p_organization_id
        AND request.employee_id = v_employee.id
        AND date_part('year', request.start_date) = p_source_year
        AND request.status = 'pending'
    ) THEN
      RAISE EXCEPTION 'Resolve all pending requests before closing leave year %', p_source_year
        USING ERRCODE = '23514';
    END IF;
    FOR v_type IN
      SELECT leave_type.id, leave_type.carryover_limit_days,
             leave_type.carryover_expiry_months
      FROM public.leave_types AS leave_type
      WHERE leave_type.organization_id = p_organization_id
        AND leave_type.carryover_limit_days > 0
      ORDER BY leave_type.id
    LOOP
      v_entitlement := public.leave_entitlement_days(
        p_organization_id, v_employee.id, v_type.id, p_source_year,
        pg_catalog.make_date(p_source_year, 12, 31)
      );
      SELECT COALESCE(sum(request.requested_days), 0) INTO v_used
      FROM public.leave_requests AS request
      WHERE request.organization_id = p_organization_id
        AND request.employee_id = v_employee.id
        AND request.leave_type_id = v_type.id
        AND date_part('year', request.start_date) = p_source_year
        AND request.status = 'approved';
      v_carryover := LEAST(v_type.carryover_limit_days, GREATEST(0, v_entitlement - v_used));
      v_expiry := CASE
        WHEN v_type.carryover_expiry_months = 0 THEN NULL
        ELSE LEAST(
          pg_catalog.make_date(v_target_year, 12, 31),
          (pg_catalog.make_date(v_target_year, 1, 1)
            + pg_catalog.make_interval(months => v_type.carryover_expiry_months))::date - 1
        )
      END;
      INSERT INTO public.leave_balance_events (
        organization_id, employee_id, leave_type_id, event_type,
        source_year, target_year, amount_days, expires_on, actor_user_id
      )
      VALUES (
        p_organization_id, v_employee.id, v_type.id, 'carryover',
        p_source_year, v_target_year, v_carryover, v_expiry, (SELECT auth.uid())
      )
      ON CONFLICT DO NOTHING;
      GET DIAGNOSTICS v_count = ROW_COUNT;
      v_inserted := v_inserted + v_count;
    END LOOP;
  END LOOP;
  RETURN v_inserted;
END;
$function$;

CREATE OR REPLACE FUNCTION public.audit_monitoring_settings_change()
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
    OR OLD.track_work_sessions IS DISTINCT FROM NEW.track_work_sessions
  ) THEN
    INSERT INTO public.work_monitoring_audit (
      organization_id, actor_user_id, old_values, new_values
    )
    VALUES (
      NEW.organization_id, (SELECT auth.uid()),
      pg_catalog.jsonb_build_object(
        'enabled', OLD.enabled, 'notice_version', OLD.notice_version,
        'notice_text', OLD.notice_text, 'retention_days', OLD.retention_days,
        'track_work_sessions', OLD.track_work_sessions
      ),
      pg_catalog.jsonb_build_object(
        'enabled', NEW.enabled, 'notice_version', NEW.notice_version,
        'notice_text', NEW.notice_text, 'retention_days', NEW.retention_days,
        'track_work_sessions', NEW.track_work_sessions
      )
    );
  END IF;
  RETURN NEW;
END;
$function$;

CREATE FUNCTION public.set_work_monitoring_controls(
  p_organization_id uuid,
  p_enabled boolean,
  p_track_work_sessions boolean,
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
  v_version integer;
BEGIN
  IF NOT public.has_organization_permission(p_organization_id, 'monitoring:manage') THEN
    RAISE EXCEPTION 'Monitoring configuration is not authorized' USING ERRCODE = '42501';
  END IF;
  IF p_track_work_sessions AND NOT p_enabled THEN
    RAISE EXCEPTION 'Work-session tracking requires acknowledged monitoring to be enabled'
      USING ERRCODE = '22023';
  END IF;
  IF length(btrim(COALESCE(p_notice_text, ''))) NOT BETWEEN 30 AND 2000
     OR p_retention_days NOT BETWEEN 30 AND 730 THEN
    RAISE EXCEPTION 'Monitoring notice or retention period is invalid'
      USING ERRCODE = '22023';
  END IF;
  IF p_track_work_sessions
     AND pg_catalog.strpos(pg_catalog.lower(p_notice_text), 'work session') = 0 THEN
    RAISE EXCEPTION 'The employee notice must explicitly describe work-session tracking'
      USING ERRCODE = '22023';
  END IF;
  SELECT * INTO STRICT v_settings
  FROM public.work_monitoring_settings AS settings
  WHERE settings.organization_id = p_organization_id
  FOR UPDATE;
  v_version := v_settings.notice_version + CASE
    WHEN v_settings.enabled IS DISTINCT FROM p_enabled
      OR v_settings.track_work_sessions IS DISTINCT FROM p_track_work_sessions
      OR v_settings.notice_text IS DISTINCT FROM btrim(p_notice_text)
    THEN 1 ELSE 0 END;
  UPDATE public.work_monitoring_settings
  SET enabled = p_enabled,
      track_work_sessions = p_track_work_sessions,
      notice_text = btrim(p_notice_text),
      notice_version = v_version,
      retention_days = p_retention_days,
      updated_by = (SELECT auth.uid()),
      updated_at = pg_catalog.now()
  WHERE organization_id = p_organization_id;
  RETURN v_version;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_work_monitoring_settings(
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
  v_track_sessions boolean;
BEGIN
  IF NOT public.has_organization_permission(p_organization_id, 'monitoring:manage') THEN
    RAISE EXCEPTION 'Monitoring configuration is not authorized' USING ERRCODE = '42501';
  END IF;
  SELECT settings.track_work_sessions INTO STRICT v_track_sessions
  FROM public.work_monitoring_settings AS settings
  WHERE settings.organization_id = p_organization_id
  FOR UPDATE;
  RETURN public.set_work_monitoring_controls(
    p_organization_id, p_enabled, v_track_sessions,
    p_notice_text, p_retention_days
  );
END;
$function$;

CREATE FUNCTION public.start_work_session(p_organization_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_settings public.work_monitoring_settings%ROWTYPE;
  v_session_id uuid;
BEGIN
  SELECT * INTO STRICT v_settings
  FROM public.work_monitoring_settings AS settings
  WHERE settings.organization_id = p_organization_id
  FOR SHARE;
  IF NOT v_settings.enabled OR NOT v_settings.track_work_sessions
     OR NOT EXISTS (
       SELECT 1 FROM public.work_monitoring_acknowledgements AS acknowledgement
       WHERE acknowledgement.organization_id = p_organization_id
         AND acknowledgement.user_id = (SELECT auth.uid())
         AND acknowledgement.notice_version = v_settings.notice_version
     ) THEN
    RAISE EXCEPTION 'Current work-session notice acknowledgement is required'
      USING ERRCODE = '42501';
  END IF;
  INSERT INTO public.work_sessions (organization_id, employee_id)
  VALUES (p_organization_id, v_employee_id)
  RETURNING id INTO v_session_id;
  INSERT INTO public.work_session_events (
    organization_id, employee_id, work_session_id, event_type, actor_user_id
  )
  VALUES (
    p_organization_id, v_employee_id, v_session_id, 'started', (SELECT auth.uid())
  );
  RETURN v_session_id;
END;
$function$;

CREATE FUNCTION public.end_work_session(
  p_organization_id uuid,
  p_work_session_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_session public.work_sessions%ROWTYPE;
BEGIN
  SELECT * INTO v_session
  FROM public.work_sessions AS work_session
  WHERE work_session.organization_id = p_organization_id
    AND work_session.employee_id = v_employee_id
    AND work_session.id = p_work_session_id
  FOR UPDATE;
  IF NOT FOUND OR v_session.ended_at IS NOT NULL THEN
    RAISE EXCEPTION 'An active work session was not found' USING ERRCODE = 'P0002';
  END IF;
  UPDATE public.work_sessions
  SET ended_at = pg_catalog.clock_timestamp()
  WHERE id = v_session.id;
  INSERT INTO public.work_session_events (
    organization_id, employee_id, work_session_id, event_type, actor_user_id
  )
  VALUES (
    p_organization_id, v_employee_id, v_session.id, 'ended', (SELECT auth.uid())
  );
END;
$function$;

CREATE FUNCTION public.get_work_session_summary(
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
         COALESCE(pg_catalog.sum(GREATEST(
           0, FLOOR(EXTRACT(EPOCH FROM (
             LEAST(COALESCE(session.ended_at, p_to), p_to)
             - GREATEST(session.started_at, p_from)
           )))::bigint
         )), 0),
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

CREATE OR REPLACE FUNCTION public.prune_expired_work_activity()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_deleted integer := 0;
  v_count integer := 0;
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
  DELETE FROM public.work_sessions AS session
  USING public.work_monitoring_settings AS settings
  WHERE settings.organization_id = session.organization_id
    AND COALESCE(session.ended_at, session.started_at) < pg_catalog.clock_timestamp()
      - pg_catalog.make_interval(days => settings.retention_days);
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_deleted + v_count;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_workforce_report(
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
    RAISE EXCEPTION 'Organization membership is required' USING ERRCODE = '42501';
  END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from
     OR p_to - p_from > 366
     OR p_to > (pg_catalog.now() AT TIME ZONE 'UTC')::date THEN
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
    SELECT pg_catalog.generate_series(p_from, p_to, interval '1 day')::date AS day
  )
  SELECT days.day,
    (SELECT pg_catalog.count(*) FROM public.attendance_days AS attendance
      JOIN public.employees AS employee
        ON employee.organization_id = attendance.organization_id
       AND employee.id = attendance.employee_id
      WHERE attendance.organization_id = p_organization_id
        AND attendance.work_date = days.day
        AND (v_all OR (v_manager AND employee.department_id = ANY(v_department_ids))
          OR employee.id = v_employee_id)),
    (SELECT pg_catalog.count(*) FROM public.attendance_days AS attendance
      JOIN public.employees AS employee
        ON employee.organization_id = attendance.organization_id
       AND employee.id = attendance.employee_id
      WHERE attendance.organization_id = p_organization_id
        AND attendance.work_date = days.day AND attendance.is_late
        AND (v_all OR (v_manager AND employee.department_id = ANY(v_department_ids))
          OR employee.id = v_employee_id)),
    (SELECT pg_catalog.count(*) FROM public.leave_requests AS request
      JOIN public.employees AS employee
        ON employee.organization_id = request.organization_id
       AND employee.id = request.employee_id
      WHERE request.organization_id = p_organization_id
        AND request.status = 'approved'
        AND days.day BETWEEN request.start_date AND request.end_date
        AND EXTRACT(ISODOW FROM days.day)::integer BETWEEN 1 AND 5
        AND NOT EXISTS (
          SELECT 1 FROM public.organization_holidays AS holiday
          WHERE holiday.organization_id = p_organization_id
            AND holiday.holiday_date = days.day
        )
        AND (v_all OR (v_manager AND employee.department_id = ANY(v_department_ids))
          OR employee.id = v_employee_id)),
    (SELECT pg_catalog.count(*) FROM public.tasks AS task
      JOIN public.projects AS project
        ON project.organization_id = task.organization_id
       AND project.id = task.project_id
      WHERE task.organization_id = p_organization_id
        AND task.status = 'done' AND task.updated_at::date = days.day
        AND (v_all OR (v_manager AND project.department_id = ANY(v_department_ids))
          OR task.assignee_user_id = (SELECT auth.uid()))),
    (SELECT pg_catalog.count(*) FROM public.work_activity_records AS activity
      JOIN public.employees AS employee
        ON employee.organization_id = activity.organization_id
       AND employee.id = activity.employee_id
      JOIN public.work_monitoring_settings AS settings
        ON settings.organization_id = activity.organization_id AND settings.enabled
      JOIN public.work_monitoring_acknowledgements AS acknowledgement
        ON acknowledgement.organization_id = employee.organization_id
       AND acknowledgement.user_id = employee.user_id
       AND acknowledgement.notice_version = settings.notice_version
      WHERE activity.organization_id = p_organization_id
        AND activity.recorded_at::date = days.day
        AND activity.recorded_at >= pg_catalog.clock_timestamp()
          - pg_catalog.make_interval(days => settings.retention_days)
        AND (v_all OR (v_manager AND employee.department_id = ANY(v_department_ids))
          OR employee.id = v_employee_id))
  FROM days
  ORDER BY days.day;
END;
$function$;

CREATE FUNCTION public.get_workforce_scoped_report(
  p_organization_id uuid,
  p_scope text,
  p_scope_id uuid,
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
  v_employee_id uuid;
BEGIN
  IF NOT public.is_organization_member(p_organization_id) THEN
    RAISE EXCEPTION 'Organization membership is required' USING ERRCODE = '42501';
  END IF;
  IF p_scope IS NULL OR p_scope NOT IN ('department', 'employee') OR p_scope_id IS NULL
     OR p_from IS NULL OR p_to IS NULL OR p_to < p_from OR p_to - p_from > 366
     OR p_to > (pg_catalog.now() AT TIME ZONE 'UTC')::date THEN
    RAISE EXCEPTION 'Report scope or date range is invalid' USING ERRCODE = '22023';
  END IF;
  v_all := public.has_organization_permission(p_organization_id, 'reports:read');
  IF p_scope = 'department' THEN
    IF NOT v_all AND NOT (
      public.organization_user_has_role(p_organization_id, (SELECT auth.uid()), 'manager')
      AND public.has_organization_permission(p_organization_id, 'reports:read_assigned')
      AND public.is_assigned_department_manager(p_organization_id, p_scope_id)
    ) THEN
      RAISE EXCEPTION 'Department report access is not authorized' USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.departments AS department
      WHERE department.organization_id = p_organization_id AND department.id = p_scope_id
    ) THEN
      RAISE EXCEPTION 'Department was not found' USING ERRCODE = 'P0002';
    END IF;
  ELSE
    IF NOT EXISTS (
      SELECT 1 FROM public.employees AS employee
      WHERE employee.organization_id = p_organization_id AND employee.id = p_scope_id
    ) THEN
      RAISE EXCEPTION 'Employee was not found' USING ERRCODE = 'P0002';
    END IF;
    IF NOT public.can_access_workforce_employee(p_organization_id, p_scope_id, 'attendance')
       AND NOT public.can_access_workforce_employee(p_organization_id, p_scope_id, 'leave')
       AND NOT public.can_access_workforce_employee(p_organization_id, p_scope_id, 'monitoring') THEN
      RAISE EXCEPTION 'Employee report access is not authorized' USING ERRCODE = '42501';
    END IF;
    v_employee_id := p_scope_id;
  END IF;
  RETURN QUERY
  WITH days AS (
    SELECT series.day::date AS day
    FROM pg_catalog.generate_series(p_from, p_to, interval '1 day') AS series(day)
  )
  SELECT days.day,
    (SELECT pg_catalog.count(*) FROM public.attendance_days AS attendance
      JOIN public.employees AS employee
        ON employee.organization_id = attendance.organization_id
       AND employee.id = attendance.employee_id
      WHERE attendance.organization_id = p_organization_id
        AND attendance.work_date = days.day
        AND ((p_scope = 'department' AND employee.department_id = p_scope_id)
          OR (p_scope = 'employee' AND employee.id = v_employee_id))),
    (SELECT pg_catalog.count(*) FROM public.attendance_days AS attendance
      JOIN public.employees AS employee
        ON employee.organization_id = attendance.organization_id
       AND employee.id = attendance.employee_id
      WHERE attendance.organization_id = p_organization_id
        AND attendance.work_date = days.day AND attendance.is_late
        AND ((p_scope = 'department' AND employee.department_id = p_scope_id)
          OR (p_scope = 'employee' AND employee.id = v_employee_id))),
    (SELECT pg_catalog.count(*) FROM public.leave_requests AS request
      JOIN public.employees AS employee
        ON employee.organization_id = request.organization_id
       AND employee.id = request.employee_id
      WHERE request.organization_id = p_organization_id
        AND request.status = 'approved'
        AND days.day BETWEEN request.start_date AND request.end_date
        AND EXTRACT(ISODOW FROM days.day)::integer BETWEEN 1 AND 5
        AND NOT EXISTS (
          SELECT 1 FROM public.organization_holidays AS holiday
          WHERE holiday.organization_id = p_organization_id
            AND holiday.holiday_date = days.day
        )
        AND ((p_scope = 'department' AND employee.department_id = p_scope_id)
          OR (p_scope = 'employee' AND employee.id = v_employee_id))),
    (SELECT pg_catalog.count(*) FROM public.tasks AS task
      JOIN public.projects AS project
        ON project.organization_id = task.organization_id
       AND project.id = task.project_id
      WHERE task.organization_id = p_organization_id
        AND task.status = 'done' AND task.updated_at::date = days.day
        AND ((p_scope = 'department' AND project.department_id = p_scope_id)
          OR (p_scope = 'employee' AND task.assignee_user_id = (
            SELECT employee.user_id FROM public.employees AS employee
            WHERE employee.organization_id = p_organization_id
              AND employee.id = v_employee_id
          )))),
    (SELECT pg_catalog.count(*) FROM public.work_activity_records AS activity
      JOIN public.employees AS employee
        ON employee.organization_id = activity.organization_id
       AND employee.id = activity.employee_id
      JOIN public.work_monitoring_settings AS settings
        ON settings.organization_id = activity.organization_id AND settings.enabled
      JOIN public.work_monitoring_acknowledgements AS acknowledgement
        ON acknowledgement.organization_id = employee.organization_id
       AND acknowledgement.user_id = employee.user_id
       AND acknowledgement.notice_version = settings.notice_version
      WHERE activity.organization_id = p_organization_id
        AND activity.recorded_at::date = days.day
        AND activity.recorded_at >= pg_catalog.clock_timestamp()
          - pg_catalog.make_interval(days => settings.retention_days)
        AND ((p_scope = 'department' AND employee.department_id = p_scope_id)
          OR (p_scope = 'employee' AND employee.id = v_employee_id)))
  FROM days
  ORDER BY days.day;
END;
$function$;

CREATE FUNCTION public.get_workforce_project_report(
  p_organization_id uuid,
  p_project_id uuid,
  p_from date,
  p_to date
)
RETURNS TABLE (
  project_id uuid,
  project_name text,
  tasks_created bigint,
  completed_during_period bigint,
  currently_open bigint,
  currently_overdue bigint,
  task_changes bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NOT public.is_organization_member(p_organization_id)
     OR NOT public.can_read_project(p_organization_id, p_project_id) THEN
    RAISE EXCEPTION 'Project report access is not authorized' USING ERRCODE = '42501';
  END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from
     OR p_to - p_from > 366
     OR p_to > (pg_catalog.now() AT TIME ZONE 'UTC')::date THEN
    RAISE EXCEPTION 'Project report date range is invalid' USING ERRCODE = '22023';
  END IF;
  RETURN QUERY
  SELECT project.id, project.name,
    (SELECT pg_catalog.count(*) FROM public.tasks AS task
      WHERE task.organization_id = p_organization_id
        AND task.project_id = project.id
        AND task.created_at >= p_from::timestamp AT TIME ZONE 'UTC'
        AND task.created_at < (p_to + 1)::timestamp AT TIME ZONE 'UTC'),
    (SELECT pg_catalog.count(*) FROM public.task_activity AS activity
      WHERE activity.organization_id = p_organization_id
        AND activity.project_id = project.id
        AND activity.event_type = 'status_changed'
        AND activity.new_value = 'done'
        AND activity.created_at >= p_from::timestamp AT TIME ZONE 'UTC'
        AND activity.created_at < (p_to + 1)::timestamp AT TIME ZONE 'UTC'),
    (SELECT pg_catalog.count(*) FROM public.tasks AS task
      WHERE task.organization_id = p_organization_id
        AND task.project_id = project.id
        AND task.status IN ('todo', 'in_progress', 'blocked')),
    (SELECT pg_catalog.count(*) FROM public.tasks AS task
      WHERE task.organization_id = p_organization_id
        AND task.project_id = project.id
        AND task.status NOT IN ('done', 'cancelled')
        AND task.due_at < pg_catalog.clock_timestamp()),
    (SELECT pg_catalog.count(*) FROM public.task_activity AS activity
      WHERE activity.organization_id = p_organization_id
        AND activity.project_id = project.id
        AND activity.created_at >= p_from::timestamp AT TIME ZONE 'UTC'
        AND activity.created_at < (p_to + 1)::timestamp AT TIME ZONE 'UTC')
  FROM public.projects AS project
  WHERE project.organization_id = p_organization_id
    AND project.id = p_project_id;
END;
$function$;

ALTER TABLE public.attendance_department_policies ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance_schedule_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance_department_policy_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance_breaks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organization_holidays ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.leave_policy_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.leave_balance_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.work_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.work_session_events ENABLE ROW LEVEL SECURITY;

CREATE POLICY attendance_department_policies_read
  ON public.attendance_department_policies FOR SELECT TO authenticated
  USING (public.is_organization_member(organization_id));
CREATE POLICY attendance_schedule_history_read
  ON public.attendance_schedule_history FOR SELECT TO authenticated
  USING (public.is_organization_member(organization_id));
CREATE POLICY attendance_department_policy_audit_read
  ON public.attendance_department_policy_audit FOR SELECT TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'attendance:manage')
    OR (
      public.has_organization_permission(organization_id, 'attendance:manage_assigned')
      AND public.is_assigned_department_manager(organization_id, department_id)
    )
  );
CREATE POLICY attendance_breaks_read
  ON public.attendance_breaks FOR SELECT TO authenticated
  USING (public.can_access_workforce_employee(organization_id, employee_id, 'attendance'));
CREATE POLICY organization_holidays_read
  ON public.organization_holidays FOR SELECT TO authenticated
  USING (public.is_organization_member(organization_id));
CREATE POLICY leave_policy_audit_read
  ON public.leave_policy_audit FOR SELECT TO authenticated
  USING (public.has_organization_permission(organization_id, 'leave:manage'));
CREATE POLICY leave_balance_events_read
  ON public.leave_balance_events FOR SELECT TO authenticated
  USING (public.can_access_workforce_employee(organization_id, employee_id, 'leave'));
CREATE POLICY work_sessions_read
  ON public.work_sessions FOR SELECT TO authenticated
  USING (
    public.can_access_workforce_employee(organization_id, employee_id, 'monitoring')
    AND (
      EXISTS (
        SELECT 1 FROM public.employees AS employee
        WHERE employee.organization_id = work_sessions.organization_id
          AND employee.id = work_sessions.employee_id
          AND employee.user_id = (SELECT auth.uid())
      )
      OR EXISTS (
        SELECT 1 FROM public.work_monitoring_settings AS settings
        JOIN public.work_monitoring_acknowledgements AS acknowledgement
          ON acknowledgement.organization_id = settings.organization_id
         AND acknowledgement.user_id = (
           SELECT employee.user_id FROM public.employees AS employee
           WHERE employee.organization_id = work_sessions.organization_id
             AND employee.id = work_sessions.employee_id
         )
         AND acknowledgement.notice_version = settings.notice_version
        WHERE settings.organization_id = work_sessions.organization_id
          AND settings.enabled AND settings.track_work_sessions
      )
    )
  );
CREATE POLICY work_session_events_read
  ON public.work_session_events FOR SELECT TO authenticated
  USING (
    public.can_access_workforce_employee(organization_id, employee_id, 'monitoring')
    AND (
      EXISTS (
        SELECT 1 FROM public.employees AS employee
        WHERE employee.organization_id = work_session_events.organization_id
          AND employee.id = work_session_events.employee_id
          AND employee.user_id = (SELECT auth.uid())
      )
      OR EXISTS (
        SELECT 1 FROM public.work_monitoring_settings AS settings
        JOIN public.work_monitoring_acknowledgements AS acknowledgement
          ON acknowledgement.organization_id = settings.organization_id
         AND acknowledgement.user_id = (
           SELECT employee.user_id FROM public.employees AS employee
           WHERE employee.organization_id = work_session_events.organization_id
             AND employee.id = work_session_events.employee_id
         )
         AND acknowledgement.notice_version = settings.notice_version
        WHERE settings.organization_id = work_session_events.organization_id
          AND settings.enabled AND settings.track_work_sessions
      )
    )
  );

REVOKE ALL ON TABLE
  public.attendance_department_policies, public.attendance_schedule_history,
  public.attendance_department_policy_audit, public.attendance_breaks,
  public.organization_holidays, public.leave_policy_audit,
  public.leave_balance_events, public.work_sessions, public.work_session_events
FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE
  public.attendance_department_policies, public.attendance_schedule_history,
  public.attendance_department_policy_audit, public.attendance_breaks,
  public.organization_holidays, public.leave_policy_audit,
  public.leave_balance_events, public.work_sessions, public.work_session_events
TO authenticated;

REVOKE ALL ON FUNCTION public.seed_workforce_schedule_history() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.audit_attendance_department_policy_change() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.audit_leave_policy_change() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.audit_organization_holiday_change() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.set_department_attendance_policy(uuid, uuid, text, time, time, integer, smallint[]) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_workforce_attendance_absences(uuid, date, date, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.leave_workdays(uuid, date, date) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.leave_entitlement_days(uuid, uuid, uuid, integer, date) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.add_organization_holiday(uuid, date, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.delete_organization_holiday(uuid, date) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.close_leave_year(uuid, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.set_work_monitoring_controls(uuid, boolean, boolean, text, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.start_work_session(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.end_work_session(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_work_session_summary(uuid, timestamptz, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_workforce_scoped_report(uuid, text, uuid, date, date) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_workforce_project_report(uuid, uuid, date, date) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.set_department_attendance_policy(uuid, uuid, text, time, time, integer, smallint[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_workforce_attendance_absences(uuid, date, date, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.add_organization_holiday(uuid, date, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.delete_organization_holiday(uuid, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.close_leave_year(uuid, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_work_monitoring_controls(uuid, boolean, boolean, text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.start_work_session(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.end_work_session(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_work_session_summary(uuid, timestamptz, timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_workforce_scoped_report(uuid, text, uuid, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_workforce_project_report(uuid, uuid, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.prune_expired_work_activity() TO service_role;

COMMIT;
