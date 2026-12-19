CREATE FUNCTION public.seed_attendance_day_for_approved_correction()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_policy public.attendance_policies%ROWTYPE;
BEGIN
  IF OLD.status <> 'pending' OR NEW.status <> 'approved' THEN
    RETURN NEW;
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.attendance_days AS attendance
    WHERE attendance.organization_id = NEW.organization_id
      AND attendance.employee_id = NEW.employee_id
      AND attendance.work_date = NEW.work_date
  ) THEN
    RETURN NEW;
  END IF;

  SELECT * INTO STRICT v_policy
  FROM public.attendance_policies AS policy
  WHERE policy.organization_id = NEW.organization_id;
  INSERT INTO public.attendance_days (
    organization_id, employee_id, work_date, time_zone,
    scheduled_start_at, scheduled_end_at, check_in_at, check_out_at,
    worked_seconds
  )
  VALUES (
    NEW.organization_id, NEW.employee_id, NEW.work_date, v_policy.time_zone,
    (NEW.work_date + v_policy.scheduled_start) AT TIME ZONE v_policy.time_zone,
    (NEW.work_date + v_policy.scheduled_end) AT TIME ZONE v_policy.time_zone,
    NEW.requested_check_in_at, NEW.requested_check_out_at,
    CASE
      WHEN NEW.requested_check_in_at IS NULL
        OR NEW.requested_check_out_at IS NULL THEN NULL
      ELSE GREATEST(
        0,
        FLOOR(EXTRACT(EPOCH FROM (
          NEW.requested_check_out_at - NEW.requested_check_in_at
        )))::integer
      )
    END
  )
  ON CONFLICT (organization_id, employee_id, work_date) DO NOTHING;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER attendance_correction_seed_day
  BEFORE UPDATE OF status ON public.attendance_corrections
  FOR EACH ROW
  WHEN (OLD.status = 'pending' AND NEW.status = 'approved')
  EXECUTE FUNCTION public.seed_attendance_day_for_approved_correction();

REVOKE ALL ON FUNCTION public.seed_attendance_day_for_approved_correction()
  FROM PUBLIC, anon, authenticated;
