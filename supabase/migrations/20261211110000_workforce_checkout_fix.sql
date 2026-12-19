CREATE OR REPLACE FUNCTION public.end_attendance(p_organization_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid := public.current_workforce_employee(p_organization_id);
  v_day public.attendance_days%ROWTYPE;
  v_now timestamptz := pg_catalog.clock_timestamp();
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

  v_worked_seconds := GREATEST(
    0, FLOOR(EXTRACT(EPOCH FROM (v_now - v_day.check_in_at)))::integer
      - v_day.break_seconds
  );
  UPDATE public.attendance_days AS day
  SET check_out_at = v_now,
      worked_seconds = v_worked_seconds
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
