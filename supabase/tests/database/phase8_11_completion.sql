BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.no_plan();

DO $completion_users$
DECLARE
  v_owner uuid := gen_random_uuid();
  v_manager uuid := gen_random_uuid();
  v_employee uuid := gen_random_uuid();
  v_outsider uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  SELECT user_id, 'authenticated', 'authenticated',
         'workforce-completion-' || user_id::text || '@example.test', '',
         v_now, '{"provider":"email","providers":["email"]}'::jsonb,
         '{}'::jsonb, v_now, v_now
  FROM (VALUES (v_owner), (v_manager), (v_employee), (v_outsider)) AS users(user_id);
  INSERT INTO public.profiles (user_id)
  VALUES (v_manager), (v_employee), (v_outsider);
  PERFORM set_config('completion.owner', v_owner::text, true);
  PERFORM set_config('completion.manager', v_manager::text, true);
  PERFORM set_config('completion.employee', v_employee::text, true);
  PERFORM set_config('completion.outsider', v_outsider::text, true);
END;
$completion_users$;

DO $completion_owner_claims$
DECLARE
  v_user_id text := current_setting('completion.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$completion_owner_claims$;
SET LOCAL ROLE authenticated;
DO $completion_create_org$
DECLARE
  v_organization_id uuid;
BEGIN
  v_organization_id := public.create_organization(
    'Workforce completion tests',
    'workforce-completion-' || pg_catalog.replace(gen_random_uuid()::text, '-', '')
  );
  PERFORM set_config('completion.organization', v_organization_id::text, true);
END;
$completion_create_org$;
RESET ROLE;

INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('completion.organization')::uuid,
       current_setting('completion.manager')::uuid, role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('completion.organization')::uuid
  AND role.role_key = 'manager';
INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('completion.organization')::uuid,
       current_setting('completion.employee')::uuid, role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('completion.organization')::uuid
  AND role.role_key = 'member';

DO $completion_fixtures$
DECLARE
  v_org uuid := current_setting('completion.organization')::uuid;
  v_owner uuid := current_setting('completion.owner')::uuid;
  v_employee uuid := current_setting('completion.employee')::uuid;
  v_manager uuid := current_setting('completion.manager')::uuid;
  v_department_a uuid;
  v_department_b uuid;
  v_employee_id uuid;
  v_other_employee_id uuid;
  v_project_id uuid;
  v_task_id uuid;
  v_leave_type_id uuid;
  v_absence_date date;
  v_holiday_date date;
BEGIN
  INSERT INTO public.departments (organization_id, name)
  VALUES (v_org, 'Completion Department A') RETURNING id INTO v_department_a;
  INSERT INTO public.departments (organization_id, name)
  VALUES (v_org, 'Completion Department B') RETURNING id INTO v_department_b;
  INSERT INTO public.employees (
    organization_id, employee_number, user_id, department_id,
    first_name, last_name, hired_on
  )
  VALUES (
    v_org, 'COMP-EMPLOYEE', v_employee, v_department_a,
    'Completion', 'Employee', current_date - interval '6 months'
  )
  RETURNING id INTO v_employee_id;
  INSERT INTO public.employees (
    organization_id, employee_number, department_id,
    first_name, last_name, hired_on
  )
  VALUES (
    v_org, 'COMP-OTHER', v_department_b,
    'Other', 'Employee', current_date - interval '2 years'
  )
  RETURNING id INTO v_other_employee_id;
  INSERT INTO public.employees (
    organization_id, employee_number, user_id, department_id,
    first_name, last_name
  )
  VALUES (v_org, 'COMP-MANAGER', v_manager, v_department_a, 'Work', 'Manager');
  INSERT INTO public.department_management_assignments (
    organization_id, department_id, user_id, assigned_by
  )
  VALUES (v_org, v_department_a, v_manager, v_owner);

  INSERT INTO public.projects (organization_id, department_id, name)
  VALUES (v_org, v_department_a, 'Completion project')
  RETURNING id INTO v_project_id;
  INSERT INTO public.project_memberships (
    organization_id, project_id, user_id, project_role
  )
  VALUES (v_org, v_project_id, v_employee, 'contributor');
  INSERT INTO public.tasks (organization_id, project_id, title)
  VALUES (v_org, v_project_id, 'Completion task')
  RETURNING id INTO v_task_id;

  SELECT id INTO v_leave_type_id
  FROM public.leave_types
  WHERE organization_id = v_org AND name = 'Annual leave';
  UPDATE public.leave_types
  SET annual_allowance_days = 12,
      accrual_method = 'monthly',
      prorate_by_hire_date = true,
      carryover_limit_days = 5,
      carryover_expiry_months = 3
  WHERE organization_id = v_org AND id = v_leave_type_id;

  SELECT max(series.day)::date INTO v_absence_date
  FROM pg_catalog.generate_series(current_date - 14, current_date - 1, interval '1 day') AS series(day)
  WHERE EXTRACT(ISODOW FROM series.day)::integer BETWEEN 1 AND 5;
  INSERT INTO public.attendance_schedule_history (
    organization_id, department_id, effective_date, time_zone,
    scheduled_start, scheduled_end, grace_minutes, workdays, actor_user_id
  )
  VALUES (
    v_org, v_department_b, v_absence_date - 1, 'UTC',
    time '00:01', time '00:02', 0, ARRAY[1,2,3,4,5]::smallint[], v_owner
  );

  SELECT min(series.day)::date INTO v_holiday_date
  FROM pg_catalog.generate_series(current_date + 1, current_date + 20, interval '1 day') AS series(day)
  WHERE EXTRACT(ISODOW FROM series.day)::integer BETWEEN 1 AND 5;
  PERFORM set_config('completion.department_a', v_department_a::text, true);
  PERFORM set_config('completion.department_b', v_department_b::text, true);
  PERFORM set_config('completion.employee_id', v_employee_id::text, true);
  PERFORM set_config('completion.other_employee_id', v_other_employee_id::text, true);
  PERFORM set_config('completion.project', v_project_id::text, true);
  PERFORM set_config('completion.task', v_task_id::text, true);
  PERFORM set_config('completion.leave_type', v_leave_type_id::text, true);
  PERFORM set_config('completion.absence_date', v_absence_date::text, true);
  PERFORM set_config('completion.holiday_date', v_holiday_date::text, true);
END;
$completion_fixtures$;

DO $completion_manager_claims$
DECLARE
  v_user_id text := current_setting('completion.manager');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$completion_manager_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.set_department_attendance_policy(%L::uuid, %L::uuid, %L, %L::time, %L::time, 5, ARRAY[1,2,3,4,5]::smallint[])',
    current_setting('completion.organization'), current_setting('completion.department_a'),
    'UTC', '08:00', '16:00'
  ),
  'An assigned Department Manager can configure its department schedule'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.set_department_attendance_policy(%L::uuid, %L::uuid, %L, %L::time, %L::time, 5, ARRAY[1,2,3,4,5]::smallint[])',
    current_setting('completion.organization'), current_setting('completion.department_b'),
    'UTC', '08:00', '16:00'
  ),
  '42501'::char(5),
  NULL::text,
  'A Department Manager cannot configure an unassigned department schedule'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.get_workforce_scoped_report(%L::uuid, %L, %L::uuid, current_date - 2, current_date)',
    current_setting('completion.organization'), 'department', current_setting('completion.department_b')
  ),
  '42501'::char(5),
  NULL::text,
  'A Department Manager cannot read a report for an unassigned department'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.get_workforce_scoped_report(
    current_setting('completion.organization')::uuid,
    'department',
    current_setting('completion.department_a')::uuid,
    current_date - 2,
    current_date
  )),
  3::bigint,
  'A Department Manager can read a daily report for an assigned department'
);
RESET ROLE;

DO $completion_owner_holiday$
DECLARE
  v_user_id text := current_setting('completion.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$completion_owner_holiday$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.add_organization_holiday(%L::uuid, %L::date, %L)',
    current_setting('completion.organization'), current_setting('completion.holiday_date'),
    'Completion test holiday'
  ),
  'An organization administrator can add a holiday to the tenant calendar'
);
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.set_work_monitoring_controls(%L::uuid, true, true, %L, 90)',
    current_setting('completion.organization'),
    'Work sessions record explicit server timestamps only. No private activity is collected.'
  ),
  'An administrator can enable disclosed work sessions and require renewed acknowledgement'
);
SELECT set_config(
  'completion.notice_version',
  (SELECT notice_version::text FROM public.work_monitoring_settings
   WHERE organization_id = current_setting('completion.organization')::uuid),
  true
);
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.close_leave_year(%L::uuid, (EXTRACT(YEAR FROM current_date)::integer - 1))',
    current_setting('completion.organization')
  ),
  'An authorized administrator can close a completed leave year'
);
SELECT extensions.is(
  (SELECT amount_days FROM public.leave_balance_events
   WHERE organization_id = current_setting('completion.organization')::uuid
     AND employee_id = current_setting('completion.other_employee_id')::uuid
     AND leave_type_id = current_setting('completion.leave_type')::uuid
     AND target_year = EXTRACT(YEAR FROM current_date)::integer),
  5::numeric,
  'Year closing records carryover up to the configured cap'
);
SELECT extensions.is(
  (SELECT expires_on FROM public.leave_balance_events
   WHERE organization_id = current_setting('completion.organization')::uuid
     AND employee_id = current_setting('completion.other_employee_id')::uuid
     AND leave_type_id = current_setting('completion.leave_type')::uuid
     AND target_year = EXTRACT(YEAR FROM current_date)::integer),
  pg_catalog.make_date(EXTRACT(YEAR FROM current_date)::integer, 3, 31),
  'Carryover expiry follows the configured calendar-month rule'
);
RESET ROLE;

DO $completion_employee_claims$
DECLARE
  v_user_id text := current_setting('completion.employee');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$completion_employee_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.set_department_attendance_policy(%L::uuid, %L::uuid, %L, %L::time, %L::time, 5, ARRAY[1,2,3,4,5]::smallint[])',
    current_setting('completion.organization'), current_setting('completion.department_a'),
    'UTC', '08:00', '16:00'
  ),
  '42501'::char(5),
  NULL::text,
  'An Employee cannot configure a department attendance schedule'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.add_organization_holiday(%L::uuid, current_date + 4, %L)',
    current_setting('completion.organization'), 'Unauthorized holiday'
  ),
  '42501'::char(5),
  NULL::text,
  'An Employee cannot modify the organization holiday calendar'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.submit_leave_request(%L::uuid, %L::uuid, %L::date, %L::date, %L)',
    current_setting('completion.organization'), current_setting('completion.leave_type'),
    current_setting('completion.holiday_date'), current_setting('completion.holiday_date'),
    'This should be rejected as a holiday.'
  ),
  '22023'::char(5),
  NULL::text,
  'Holiday dates are excluded from leave requests'
);
SELECT extensions.is(
  (SELECT annual_allowance FROM public.get_leave_balances(
    current_setting('completion.organization')::uuid,
    EXTRACT(YEAR FROM current_date)::integer,
    current_setting('completion.employee_id')::uuid
  ) WHERE leave_type_name = 'Annual leave') < 12
  AND
  (SELECT annual_allowance FROM public.get_leave_balances(
    current_setting('completion.organization')::uuid,
    EXTRACT(YEAR FROM current_date)::integer,
    current_setting('completion.employee_id')::uuid
  ) WHERE leave_type_name = 'Annual leave') > 0,
  true,
  'Monthly accrual is prorated from the employee hire date'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.close_leave_year(%L::uuid, (EXTRACT(YEAR FROM current_date)::integer - 1))',
    current_setting('completion.organization')
  ),
  '42501'::char(5),
  NULL::text,
  'An Employee cannot close the organization leave year'
);
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.acknowledge_work_monitoring(%L::uuid, %L::integer)',
    current_setting('completion.organization'), current_setting('completion.notice_version')
  ),
  'An Employee can acknowledge the current work-session notice'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT * FROM public.get_work_session_summary(%L::uuid, now() - interval ''1 day'', now() - interval ''1 second'')',
    current_setting('completion.organization')
  ),
  '42501'::char(5),
  NULL::text,
  'An Employee cannot read organization-wide work-session summaries'
);
RESET ROLE;

DO $completion_owner_monitoring_claims$
DECLARE
  v_user_id text := current_setting('completion.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$completion_owner_monitoring_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (SELECT total_seconds FROM public.get_work_session_summary(
    current_setting('completion.organization')::uuid,
    now() - interval '1 day',
    now() - interval '1 second'
  ) WHERE employee_id = current_setting('completion.employee_id')::uuid),
  0::bigint,
  'An acknowledged employee with no sessions has zero recorded duration'
);
RESET ROLE;

DO $completion_employee_work_session_claims$
DECLARE
  v_user_id text := current_setting('completion.employee');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$completion_employee_work_session_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.start_work_session(%L::uuid)',
    current_setting('completion.organization')
  ),
  'An Employee can start an explicitly disclosed work session'
);
SELECT set_config(
  'completion.work_session',
  (SELECT id::text FROM public.work_sessions
   WHERE organization_id = current_setting('completion.organization')::uuid
     AND employee_id = current_setting('completion.employee_id')::uuid
   ORDER BY started_at DESC LIMIT 1),
  true
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.start_work_session(%L::uuid)',
    current_setting('completion.organization')
  ),
  '23505'::char(5),
  NULL::text,
  'An Employee cannot create concurrent open work sessions'
);
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.end_work_session(%L::uuid, %L::uuid)',
    current_setting('completion.organization'), current_setting('completion.work_session')
  ),
  'An Employee can end their own work session'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.work_session_events
   WHERE organization_id = current_setting('completion.organization')::uuid
     AND employee_id = current_setting('completion.employee_id')::uuid),
  2::bigint,
  'Work-session start and end are preserved in an append-only audit history'
);
RESET ROLE;

DO $completion_owner_monitoring_claims$
DECLARE
  v_user_id text := current_setting('completion.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$completion_owner_monitoring_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT * FROM public.get_work_session_summary(%L::uuid, now() - interval ''1 day'', now() - interval ''1 second'')',
    current_setting('completion.organization')
  ),
  'An Owner can read valid work-session summaries with bigint duration totals'
);
RESET ROLE;

DO $completion_employee_reports_claims$
DECLARE
  v_user_id text := current_setting('completion.employee');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$completion_employee_reports_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.get_workforce_scoped_report(
    current_setting('completion.organization')::uuid,
    'employee',
    current_setting('completion.employee_id')::uuid,
    current_date - 2,
    current_date
  )),
  3::bigint,
  'An Employee can read their own employee-level workforce report'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT * FROM public.get_workforce_scoped_report(%L::uuid, %L, %L::uuid, current_date - 2, current_date)',
    current_setting('completion.organization'), 'department', current_setting('completion.department_a')
  ),
  '42501'::char(5),
  NULL::text,
  'An Employee cannot read department-wide workforce reports'
);
SELECT extensions.is(
  (SELECT tasks_created FROM public.get_workforce_project_report(
    current_setting('completion.organization')::uuid,
    current_setting('completion.project')::uuid,
    current_date,
    current_date
  )),
  1::bigint,
  'An authorized project member can read actual project task metrics'
);
RESET ROLE;

DO $completion_attendance_claims$
DECLARE
  v_user_id text := current_setting('completion.employee');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$completion_attendance_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.start_attendance(%L::uuid)',
    current_setting('completion.organization')
  ),
  'An Employee can check in for a work session'
);
SELECT set_config(
  'completion.attendance_day',
  (SELECT id::text FROM public.attendance_days
   WHERE organization_id = current_setting('completion.organization')::uuid
     AND employee_id = current_setting('completion.employee_id')::uuid
     AND check_out_at IS NULL
   LIMIT 1),
  true
);
SELECT extensions.lives_ok(
  pg_catalog.format('SELECT public.start_attendance_break(%L::uuid)', current_setting('completion.organization')),
  'An Employee can start the first break period'
);
SELECT extensions.throws_ok(
  pg_catalog.format('SELECT public.start_attendance_break(%L::uuid)', current_setting('completion.organization')),
  '22023'::char(5),
  NULL::text,
  'A second break cannot start before the active break ends'
);
SELECT extensions.lives_ok(
  pg_catalog.format('SELECT public.end_attendance_break(%L::uuid)', current_setting('completion.organization')),
  'An Employee can end the first break period'
);
SELECT extensions.lives_ok(
  pg_catalog.format('SELECT public.start_attendance_break(%L::uuid)', current_setting('completion.organization')),
  'An Employee can start a second break period in the same attendance'
);
SELECT extensions.lives_ok(
  pg_catalog.format('SELECT public.end_attendance_break(%L::uuid)', current_setting('completion.organization')),
  'An Employee can end the second break period'
);
SELECT extensions.lives_ok(
  pg_catalog.format('SELECT public.end_attendance(%L::uuid)', current_setting('completion.organization')),
  'An Employee can check out after multiple completed breaks'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.attendance_breaks
   WHERE organization_id = current_setting('completion.organization')::uuid
     AND attendance_day_id = current_setting('completion.attendance_day')::uuid),
  2::bigint,
  'Each break interval is stored separately and linked to its attendance'
);
RESET ROLE;

DO $completion_owner_absence_claims$
DECLARE
  v_user_id text := current_setting('completion.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$completion_owner_absence_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.get_workforce_attendance_absences(
    current_setting('completion.organization')::uuid,
    current_setting('completion.absence_date')::date,
    current_setting('completion.absence_date')::date,
    current_setting('completion.department_b')::uuid
  ) WHERE employee_id = current_setting('completion.other_employee_id')::uuid),
  1::bigint,
  'An Owner sees absences derived from the effective department schedule and attendance'
);
SELECT extensions.is(
  (SELECT tasks_created FROM public.get_workforce_project_report(
    current_setting('completion.organization')::uuid,
    current_setting('completion.project')::uuid,
    current_date,
    current_date
  )),
  1::bigint,
  'An organization Owner can read project metrics when project policy grants visibility'
);
RESET ROLE;

DO $completion_outsider_claims$
DECLARE
  v_user_id text := current_setting('completion.outsider');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$completion_outsider_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.start_work_session(%L::uuid)',
    current_setting('completion.organization')
  ),
  '42501'::char(5),
  NULL::text,
  'A non-member cannot start a work session in another tenant'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT * FROM public.get_workforce_project_report(%L::uuid, %L::uuid, current_date, current_date)',
    current_setting('completion.organization'), current_setting('completion.project')
  ),
  '42501'::char(5),
  NULL::text,
  'A non-member cannot read another tenant project report'
);
RESET ROLE;

SELECT * FROM extensions.finish();
ROLLBACK;
