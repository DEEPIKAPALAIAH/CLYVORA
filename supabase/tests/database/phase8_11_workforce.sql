BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.no_plan();

DO $workforce_users$
DECLARE
  v_owner uuid := gen_random_uuid();
  v_admin uuid := gen_random_uuid();
  v_employee uuid := gen_random_uuid();
  v_manager uuid := gen_random_uuid();
  v_team_leader uuid := gen_random_uuid();
  v_outsider uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  SELECT user_id, 'authenticated', 'authenticated',
         'workforce-' || user_id::text || '@example.test', '',
         v_now, '{"provider":"email","providers":["email"]}'::jsonb,
         '{}'::jsonb, v_now, v_now
  FROM (VALUES (v_owner), (v_admin), (v_employee), (v_manager), (v_team_leader), (v_outsider)) AS users(user_id);

  PERFORM set_config('workforce.owner', v_owner::text, true);
  PERFORM set_config('workforce.admin', v_admin::text, true);
  PERFORM set_config('workforce.employee', v_employee::text, true);
  PERFORM set_config('workforce.manager', v_manager::text, true);
  PERFORM set_config('workforce.team_leader', v_team_leader::text, true);
  PERFORM set_config('workforce.outsider', v_outsider::text, true);
END;
$workforce_users$;

DO $workforce_owner_claims$
DECLARE
  v_user_id text := current_setting('workforce.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$workforce_owner_claims$;
SET LOCAL ROLE authenticated;
DO $workforce_create_org$
DECLARE
  v_organization_id uuid;
BEGIN
  v_organization_id := public.create_organization(
    'Workforce pgTAP', 'workforce-' || pg_catalog.replace(gen_random_uuid()::text, '-', '')
  );
  PERFORM set_config('workforce.organization', v_organization_id::text, true);
END;
$workforce_create_org$;
RESET ROLE;

INSERT INTO public.profiles (user_id)
VALUES
  (current_setting('workforce.employee')::uuid),
  (current_setting('workforce.manager')::uuid),
  (current_setting('workforce.admin')::uuid),
  (current_setting('workforce.team_leader')::uuid),
  (current_setting('workforce.outsider')::uuid);

INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('workforce.organization')::uuid,
       current_setting('workforce.admin')::uuid, role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('workforce.organization')::uuid
  AND role.role_key = 'admin';
INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('workforce.organization')::uuid,
       current_setting('workforce.employee')::uuid, role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('workforce.organization')::uuid
  AND role.role_key = 'member';
INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('workforce.organization')::uuid,
       current_setting('workforce.manager')::uuid, role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('workforce.organization')::uuid
  AND role.role_key = 'manager';
INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('workforce.organization')::uuid,
       current_setting('workforce.team_leader')::uuid, role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('workforce.organization')::uuid
  AND role.role_key = 'team_leader';

DO $workforce_fixtures$
DECLARE
  v_org uuid := current_setting('workforce.organization')::uuid;
  v_owner uuid := current_setting('workforce.owner')::uuid;
  v_employee uuid := current_setting('workforce.employee')::uuid;
  v_manager uuid := current_setting('workforce.manager')::uuid;
  v_department uuid;
  v_other_department uuid;
  v_project uuid;
  v_task uuid;
  v_leave_type uuid;
  v_manager_role uuid;
  v_other_employee uuid;
  v_start date;
BEGIN
  INSERT INTO public.departments (organization_id, name)
  VALUES (v_org, 'Workforce Department')
  RETURNING id INTO v_department;
  INSERT INTO public.departments (organization_id, name)
  VALUES (v_org, 'Unassigned Department')
  RETURNING id INTO v_other_department;

  INSERT INTO public.employees (
    organization_id, employee_number, user_id, department_id,
    first_name, last_name
  )
  VALUES
    (v_org, 'WF-EMPLOYEE', v_employee, v_department, 'Work', 'Employee'),
    (v_org, 'WF-MANAGER', v_manager, v_department, 'Work', 'Manager'),
    (v_org, 'WF-OTHER', NULL, v_other_department, 'Other', 'Employee');

  SELECT id INTO v_other_employee
  FROM public.employees
  WHERE organization_id = v_org AND employee_number = 'WF-OTHER';

  INSERT INTO public.attendance_days (
    organization_id, employee_id, work_date, time_zone,
    scheduled_start_at, scheduled_end_at, check_in_at, check_out_at,
    worked_seconds
  )
  SELECT v_org, employee.id, current_date - 1, 'UTC',
         (current_date - 1 + time '09:00') AT TIME ZONE 'UTC',
         (current_date - 1 + time '17:00') AT TIME ZONE 'UTC',
         pg_catalog.now() - interval '1 day',
         pg_catalog.now() - interval '1 day' + interval '8 hours',
         28800
  FROM public.employees AS employee
  WHERE employee.organization_id = v_org
    AND employee.employee_number IN ('WF-MANAGER', 'WF-OTHER');

  INSERT INTO public.department_management_assignments (
    organization_id, department_id, user_id, assigned_by
  )
  VALUES (v_org, v_department, v_manager, v_owner);

  INSERT INTO public.projects (organization_id, department_id, name)
  VALUES (v_org, v_department, 'Workforce Test Project')
  RETURNING id INTO v_project;
  INSERT INTO public.tasks (organization_id, project_id, title)
  VALUES (v_org, v_project, 'Workforce test task')
  RETURNING id INTO v_task;

  SELECT id INTO v_leave_type
  FROM public.leave_types
  WHERE organization_id = v_org AND name = 'Annual leave';
  SELECT id INTO v_manager_role
  FROM public.organization_roles
  WHERE organization_id = v_org AND role_key = 'manager';

  SELECT min(day)::date INTO v_start
  FROM pg_catalog.generate_series(
    current_date + 1, current_date + 14, interval '1 day'
  ) AS series(day)
  WHERE EXTRACT(ISODOW FROM day)::integer BETWEEN 1 AND 5;

  PERFORM set_config('workforce.department', v_department::text, true);
  PERFORM set_config('workforce.project', v_project::text, true);
  PERFORM set_config('workforce.task', v_task::text, true);
  PERFORM set_config('workforce.leave_type', v_leave_type::text, true);
  PERFORM set_config('workforce.leave_date', v_start::text, true);
  PERFORM set_config('workforce.manager_role', v_manager_role::text, true);
  PERFORM set_config('workforce.other_employee', v_other_employee::text, true);
END;
$workforce_fixtures$;

SELECT extensions.ok(
  public.has_organization_permission(
    current_setting('workforce.organization')::uuid, 'attendance:manage'
  )
  AND public.has_organization_permission(
    current_setting('workforce.organization')::uuid, 'leave:manage'
  )
  AND public.has_organization_permission(
    current_setting('workforce.organization')::uuid, 'monitoring:manage'
  )
  AND public.has_organization_permission(
    current_setting('workforce.organization')::uuid, 'reports:read'
  ),
  'Owner has organization-wide workforce administration permissions'
);

DO $workforce_admin_claims$
DECLARE
  v_user_id text := current_setting('workforce.admin');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$workforce_admin_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.ok(
  NOT public.has_organization_permission(current_setting('workforce.organization')::uuid, 'attendance:manage')
  AND NOT public.has_organization_permission(current_setting('workforce.organization')::uuid, 'leave:manage')
  AND NOT public.has_organization_permission(current_setting('workforce.organization')::uuid, 'monitoring:manage')
  AND NOT public.has_organization_permission(current_setting('workforce.organization')::uuid, 'reports:read')
  AND NOT public.has_organization_permission(current_setting('workforce.organization')::uuid, 'memberships:manage'),
  'Admin has no seeded workforce or membership-management permissions'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.set_attendance_policy(%L::uuid, %L, %L::time, %L::time, 5, ARRAY[1,2,3,4,5]::smallint[])',
    current_setting('workforce.organization'), 'UTC', '09:00', '17:00'
  ),
  '42501'::char(5),
  NULL::text,
  'An Admin without an explicit grant cannot manage the organization attendance schedule'
);
RESET ROLE;

DO $workforce_team_leader_claims$
DECLARE
  v_user_id text := current_setting('workforce.team_leader');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$workforce_team_leader_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.set_attendance_policy(%L::uuid, %L, %L::time, %L::time, 5, ARRAY[1,2,3,4,5]::smallint[])',
    current_setting('workforce.organization'), 'UTC', '09:00', '17:00'
  ),
  '42501'::char(5),
  NULL::text,
  'A Team Leader does not gain organization-wide attendance policy privileges'
);
SELECT extensions.ok(
  NOT public.has_organization_permission(current_setting('workforce.organization')::uuid, 'attendance:manage_assigned')
  AND NOT public.has_organization_permission(current_setting('workforce.organization')::uuid, 'leave:manage_assigned')
  AND NOT public.has_organization_permission(current_setting('workforce.organization')::uuid, 'monitoring:read_assigned'),
  'Team Leader project-report permissions do not grant employee attendance, leave, or monitoring access'
);
RESET ROLE;

DO $workforce_employee_claims$
DECLARE
  v_user_id text := current_setting('workforce.employee');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$workforce_employee_claims$;
SET LOCAL ROLE authenticated;

SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.start_attendance(%L::uuid)',
    current_setting('workforce.organization')
  ),
  'An employee can check in using server time'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.start_attendance(%L::uuid)',
    current_setting('workforce.organization')
  ),
  '23505'::char(5),
  NULL::text,
  'A duplicate check-in for the same work date is rejected'
);
SELECT extensions.lives_ok(
  pg_catalog.format('SELECT public.start_attendance_break(%L::uuid)', current_setting('workforce.organization')),
  'An employee can start one break during an active attendance'
);
SELECT extensions.lives_ok(
  pg_catalog.format('SELECT public.end_attendance_break(%L::uuid)', current_setting('workforce.organization')),
  'An employee can end an active break'
);
SELECT extensions.lives_ok(
  pg_catalog.format('SELECT public.end_attendance(%L::uuid)', current_setting('workforce.organization')),
  'An employee can check out after ending a break'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.attendance_days
    WHERE organization_id = current_setting('workforce.organization')::uuid
  ),
  1::bigint,
  'An employee can read their own attendance but not another employee record'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.set_attendance_policy(%L::uuid, %L, %L::time, %L::time, 5, ARRAY[1,2,3,4,5]::smallint[])',
    current_setting('workforce.organization'), 'UTC', '09:00', '17:00'
  ),
  '42501'::char(5),
  NULL::text,
  'An employee cannot change the organization attendance policy'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.set_work_monitoring_settings(%L::uuid, true, %L, 90)',
    current_setting('workforce.organization'), 'A clear and detailed employee notice for work activity.'
  ),
  '42501'::char(5),
  NULL::text,
  'An employee cannot configure organization monitoring'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'INSERT INTO public.attendance_days (organization_id, employee_id, work_date, time_zone, scheduled_start_at, scheduled_end_at) VALUES (%L::uuid, public.current_workforce_employee(%L::uuid), current_date, %L, pg_catalog.now(), pg_catalog.now() + interval ''8 hours'')',
    current_setting('workforce.organization'), current_setting('workforce.organization'), 'UTC'
  ),
  '42501'::char(5),
  NULL::text,
  'Employees cannot bypass the attendance RPCs with direct row inserts'
);

SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.submit_attendance_correction(%L::uuid, current_date - 2, (current_date - 2 + time ''09:00'') AT TIME ZONE ''UTC'', (current_date - 2 + time ''17:00'') AT TIME ZONE ''UTC'', %L)',
    current_setting('workforce.organization'), 'Forgot to check in after arriving on site.'
  ),
  'An employee can submit an attendance correction'
);
SELECT set_config(
  'workforce.correction',
  (
    SELECT id::text
    FROM public.attendance_corrections
    WHERE organization_id = current_setting('workforce.organization')::uuid
      AND employee_id = public.current_workforce_employee(
        current_setting('workforce.organization')::uuid
      )
    ORDER BY submitted_at DESC
    LIMIT 1
  ),
  true
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.review_attendance_correction(%L::uuid, %L::uuid, true, NULL)',
    current_setting('workforce.organization'), current_setting('workforce.correction')
  ),
  '42501'::char(5),
  NULL::text,
  'An employee cannot approve their own attendance correction'
);

SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.submit_leave_request(%L::uuid, %L::uuid, %L::date, %L::date, %L)',
    current_setting('workforce.organization'), current_setting('workforce.leave_type'),
    current_setting('workforce.leave_date'), current_setting('workforce.leave_date'),
    'Planned personal time away.'
  ),
  'An employee can request available future leave'
);
SELECT set_config(
  'workforce.leave_request',
  (
    SELECT id::text
    FROM public.leave_requests
    WHERE organization_id = current_setting('workforce.organization')::uuid
      AND employee_id = public.current_workforce_employee(
        current_setting('workforce.organization')::uuid
      )
    ORDER BY submitted_at DESC
    LIMIT 1
  ),
  true
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.submit_leave_request(%L::uuid, %L::uuid, %L::date, %L::date, %L)',
    current_setting('workforce.organization'), current_setting('workforce.leave_type'),
    current_setting('workforce.leave_date'), current_setting('workforce.leave_date'),
    'Duplicate overlapping leave.'
  ),
  '23505'::char(5),
  NULL::text,
  'An employee cannot create an overlapping pending leave request'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.review_leave_request(%L::uuid, %L::uuid, true, NULL)',
    current_setting('workforce.organization'), current_setting('workforce.leave_request')
  ),
  '42501'::char(5),
  NULL::text,
  'An employee cannot approve their own leave request'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'INSERT INTO public.leave_requests (organization_id, employee_id, leave_type_id, start_date, end_date, requested_days, reason) VALUES (%L::uuid, public.current_workforce_employee(%L::uuid), %L::uuid, %L::date, %L::date, 1, %L)',
    current_setting('workforce.organization'), current_setting('workforce.organization'),
    current_setting('workforce.leave_type'), current_setting('workforce.leave_date'),
    current_setting('workforce.leave_date'), 'Direct insert should not work.'
  ),
  '42501'::char(5),
  NULL::text,
  'Employees cannot bypass leave balance checks with direct writes'
);

SELECT extensions.throws_ok(
  $$SELECT public.leave_weekdays(current_date, current_date + 4)$$,
  '42501'::char(5),
  NULL::text,
  'The internal weekday calculation helper is not directly executable by clients'
);
RESET ROLE;
SELECT extensions.is(
  public.leave_weekdays(current_date, current_date + 4),
  (
    SELECT pg_catalog.count(*)::integer
    FROM pg_catalog.generate_series(current_date, current_date + 4, interval '1 day') AS day
    WHERE EXTRACT(ISODOW FROM day)::integer BETWEEN 1 AND 5
  ),
  'Leave day calculation counts weekdays, not calendar days'
);

DO $workforce_owner_again$
DECLARE
  v_user_id text := current_setting('workforce.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$workforce_owner_again$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.set_attendance_policy(%L::uuid, %L, %L::time, %L::time, 5, ARRAY[1,2,3,4,5]::smallint[])',
    current_setting('workforce.organization'), 'America/Los_Angeles', '08:30', '17:30'
  ),
  'An Owner can configure a valid local attendance schedule'
);
SELECT extensions.is(
  (
    SELECT time_zone
    FROM public.attendance_policies
    WHERE organization_id = current_setting('workforce.organization')::uuid
  ),
  'America/Los_Angeles'::text,
  'Schedule time zone is persisted'
);
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.set_work_monitoring_settings(%L::uuid, true, %L, 90)',
    current_setting('workforce.organization'),
    'CLYVORA records task changes for employees after the current notice is acknowledged.'
  ),
  'An Owner can enable monitoring with a clear notice'
);
SELECT set_config(
  'workforce.notice_version',
  (
    SELECT notice_version::text
    FROM public.work_monitoring_settings
    WHERE organization_id = current_setting('workforce.organization')::uuid
  ),
  true
);
RESET ROLE;

DO $workforce_employee_again$
DECLARE
  v_user_id text := current_setting('workforce.employee');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$workforce_employee_again$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.acknowledge_work_monitoring(%L::uuid, %L::integer)',
    current_setting('workforce.organization'), current_setting('workforce.notice_version')
  ),
  'An employee can acknowledge the current monitoring notice'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.acknowledge_work_monitoring(%L::uuid, 1)',
    current_setting('workforce.organization')
  ),
  '22023'::char(5),
  NULL::text,
  'A stale monitoring notice version cannot be acknowledged'
);
RESET ROLE;

INSERT INTO public.task_activity (
  organization_id, project_id, task_id, actor_user_id, event_type, old_value, new_value
)
VALUES (
  current_setting('workforce.organization')::uuid,
  current_setting('workforce.project')::uuid,
  current_setting('workforce.task')::uuid,
  current_setting('workforce.employee')::uuid,
  'status_changed', 'todo', 'in_progress'
);

DO $workforce_employee_report$
DECLARE
  v_user_id text := current_setting('workforce.employee');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$workforce_employee_report$;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.work_activity_records
   WHERE organization_id = current_setting('workforce.organization')::uuid),
  1::bigint,
  'Only post-acknowledgement task activity is copied to monitoring records'
);
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT * FROM public.get_work_activity_summary(%L::uuid, pg_catalog.now() - interval ''1 day'', pg_catalog.now())',
    current_setting('workforce.organization')
  ),
  '42501'::char(5),
  NULL::text,
  'An employee cannot view coworkers work-activity summaries'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.get_workforce_report(
    current_setting('workforce.organization')::uuid, current_date - 7, current_date
  )),
  8::bigint,
  'An employee can read daily workforce metrics for their own scope'
);
RESET ROLE;

DO $workforce_manager_claims$
DECLARE
  v_user_id text := current_setting('workforce.manager');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$workforce_manager_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.ok(
  public.has_organization_permission(
    current_setting('workforce.organization')::uuid, 'attendance:manage_assigned'
  )
  AND public.has_organization_permission(
    current_setting('workforce.organization')::uuid, 'leave:manage_assigned'
  )
  AND public.has_organization_permission(
    current_setting('workforce.organization')::uuid, 'monitoring:read_assigned'
  ),
  'New organizations grant only assigned-department workforce access to Managers'
);
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.review_attendance_correction(%L::uuid, %L::uuid, true, %L)',
    current_setting('workforce.organization'), current_setting('workforce.correction'),
    'Verified with the employee.'
  ),
  'An assigned Department Manager can approve an employee correction'
);
SELECT extensions.lives_ok(
  pg_catalog.format(
    'SELECT public.review_leave_request(%L::uuid, %L::uuid, true, %L)',
    current_setting('workforce.organization'), current_setting('workforce.leave_request'),
    'Approved within the assigned department.'
  ),
  'An assigned Department Manager can approve an employee leave request'
);
SELECT extensions.is(
  (
    SELECT used_days
    FROM public.get_leave_balances(
      current_setting('workforce.organization')::uuid,
      EXTRACT(YEAR FROM current_date)::integer,
      (
        SELECT id FROM public.employees
        WHERE organization_id = current_setting('workforce.organization')::uuid
          AND user_id = current_setting('workforce.employee')::uuid
      )
    )
    WHERE leave_type_name = 'Annual leave'
  ),
  1::numeric,
  'Approved leave is counted in the employee balance'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.get_work_activity_summary(
    current_setting('workforce.organization')::uuid,
    pg_catalog.now() - interval '1 day',
    pg_catalog.now()
  )),
  1::bigint,
  'An assigned Department Manager can see acknowledged summaries for the assigned department'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.attendance_days
   WHERE organization_id = current_setting('workforce.organization')::uuid),
  3::bigint,
  'An assigned Department Manager cannot read attendance from an unassigned department'
);
RESET ROLE;

DO $workforce_owner_reporting$
DECLARE
  v_user_id text := current_setting('workforce.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$workforce_owner_reporting$;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.attendance_days
   WHERE organization_id = current_setting('workforce.organization')::uuid),
  4::bigint,
  'Owner can read organization attendance across departments'
);
RESET ROLE;

DO $workforce_outsider_claims$
DECLARE
  v_user_id text := current_setting('workforce.outsider');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$workforce_outsider_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT * FROM public.get_workforce_report(%L::uuid, current_date - 1, current_date)',
    current_setting('workforce.organization')
  ),
  '42501'::char(5),
  NULL::text,
  'A non-member cannot query another organization workforce report'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.attendance_days
   WHERE organization_id = current_setting('workforce.organization')::uuid),
  0::bigint,
  'A non-member cannot read tenant attendance records'
);
RESET ROLE;

DO $workforce_remove_member$
BEGIN
  UPDATE public.employees
  SET user_id = NULL
  WHERE organization_id = current_setting('workforce.organization')::uuid
    AND user_id = current_setting('workforce.employee')::uuid;
  DELETE FROM public.organization_memberships
  WHERE organization_id = current_setting('workforce.organization')::uuid
    AND user_id = current_setting('workforce.employee')::uuid;
END;
$workforce_remove_member$;
DO $workforce_former_member_claims$
DECLARE
  v_user_id text := current_setting('workforce.employee');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$workforce_former_member_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  pg_catalog.format(
    'SELECT public.current_workforce_employee(%L::uuid)',
    current_setting('workforce.organization')
  ),
  '42501'::char(5),
  NULL::text,
  'A former organization member cannot continue using attendance RPCs'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.attendance_days
   WHERE organization_id = current_setting('workforce.organization')::uuid),
  0::bigint,
  'A former organization member cannot read retained attendance history'
);
RESET ROLE;

SELECT * FROM extensions.finish();
ROLLBACK;
