ALTER TABLE public.attendance_days
  ADD COLUMN workdays smallint[] NOT NULL DEFAULT ARRAY[1, 2, 3, 4, 5]::smallint[],
  ADD COLUMN grace_minutes integer NOT NULL DEFAULT 5
    CHECK (grace_minutes BETWEEN 0 AND 240),
  ADD CONSTRAINT attendance_days_workdays_check
    CHECK (
      pg_catalog.cardinality(workdays) BETWEEN 1 AND 7
      AND workdays <@ ARRAY[1, 2, 3, 4, 5, 6, 7]::smallint[]
    );

UPDATE public.attendance_days AS attendance
SET workdays = policy.workdays,
    grace_minutes = policy.grace_minutes
FROM public.attendance_policies AS policy
WHERE policy.organization_id = attendance.organization_id;

CREATE FUNCTION public.classify_attendance_day()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_policy public.attendance_policies%ROWTYPE;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT * INTO STRICT v_policy
    FROM public.attendance_policies AS policy
    WHERE policy.organization_id = NEW.organization_id;
    NEW.workdays := v_policy.workdays;
    NEW.grace_minutes := v_policy.grace_minutes;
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

CREATE TRIGGER attendance_days_classify
  BEFORE INSERT OR UPDATE OF check_in_at, check_out_at, work_date,
    scheduled_start_at, scheduled_end_at, workdays, grace_minutes
  ON public.attendance_days
  FOR EACH ROW EXECUTE FUNCTION public.classify_attendance_day();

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

REVOKE ALL ON FUNCTION public.classify_attendance_day() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.submit_attendance_correction(uuid, date, timestamptz, timestamptz, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_attendance_correction(uuid, date, timestamptz, timestamptz, text)
  TO authenticated;
