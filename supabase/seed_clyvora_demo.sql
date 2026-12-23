-- ============================================================================
-- CLYVORA Demo Data Seed Script
-- Purpose: Populate realistic demo data for testing the Task Monitoring Agent
--          and Automatic Report Generation Agent.
-- Safety:
--   - Non-destructive: does NOT delete or overwrite existing organization data.
--   - Idempotent: safe to run multiple times (checks [DEMO] markers / keys).
--   - Auth-safe: does NOT create auth.users or invent auth user IDs.
--   - Org-safe: requires an explicit v_org_id UUID before execution.
--
-- PRE-EXECUTION VALIDATION (run this first to find your organization ID):
-- SELECT id AS organization_id, name AS organization_name, created_at
-- FROM public.organizations
-- ORDER BY created_at DESC;
-- ============================================================================

DO $$
DECLARE
  -- REQUIRED: Replace NULL with your verified organization UUID from the query above.
  v_org_id uuid := '8cdfd1a3-e080-4954-9b4b-40dbadc6f1a0';
  v_org_name text;
  v_owner_user_id uuid;

  -- Existing org members array for safe task assignment distribution
  v_member_ids uuid[];
  v_member_count integer := 0;

  -- Departments
  v_dept_eng uuid;
  v_dept_mkt uuid;
  v_dept_hr  uuid;
  v_dept_fin uuid;

  -- Project Leads (Employees)
  v_emp_ananya uuid;
  v_emp_arjun  uuid;
  v_emp_sneha  uuid;
  v_emp_meera  uuid;

  -- Projects
  v_proj_platform uuid;
  v_proj_portal   uuid;
  v_proj_mkt      uuid;
  v_proj_ems      uuid;
BEGIN
  -- ==========================================================================
  -- 1. Organization Safety: require explicit v_org_id and verify it exists
  -- ==========================================================================
  IF v_org_id IS NULL THEN
    RAISE EXCEPTION 'v_org_id is NULL. Set v_org_id to your verified organization UUID before running this script.';
  END IF;

  SELECT name INTO v_org_name
  FROM public.organizations
  WHERE id = v_org_id;

  IF v_org_name IS NULL THEN
    RAISE EXCEPTION 'Organization % does not exist in public.organizations.', v_org_id;
  END IF;

  -- Resolve an existing owner/admin user_id for project_memberships (optional)
  SELECT om.user_id INTO v_owner_user_id
  FROM public.organization_memberships om
  JOIN public.organization_roles r
    ON r.organization_id = om.organization_id
   AND r.id = om.role_id
  WHERE om.organization_id = v_org_id
    AND r.role_key IN ('owner', 'admin')
  ORDER BY om.created_at ASC
  LIMIT 1;

  -- Use only the resolved owner/admin account for demo task assignments (if found)
  v_member_ids := CASE
    WHEN v_owner_user_id IS NOT NULL THEN ARRAY[v_owner_user_id]
    ELSE ARRAY[]::uuid[]
  END;
  v_member_count := coalesce(array_length(v_member_ids, 1), 0);

  -- ==========================================================================
  -- 2. Departments (Engineering, Marketing, HR, Finance)
  -- ==========================================================================
  INSERT INTO public.departments (organization_id, name, description)
  VALUES
    (v_org_id, 'Engineering', '[DEMO] Software engineering, QA, and platform architecture'),
    (v_org_id, 'Marketing',   '[DEMO] Digital marketing, content, and SEO growth'),
    (v_org_id, 'HR',          '[DEMO] People operations, hiring, and employee experience'),
    (v_org_id, 'Finance',     '[DEMO] Accounting, budgeting, and financial operations')
  ON CONFLICT (organization_id, (pg_catalog.lower(name))) DO NOTHING;

  SELECT id INTO v_dept_eng FROM public.departments WHERE organization_id = v_org_id AND lower(name) = 'engineering';
  SELECT id INTO v_dept_mkt FROM public.departments WHERE organization_id = v_org_id AND lower(name) = 'marketing';
  SELECT id INTO v_dept_hr  FROM public.departments WHERE organization_id = v_org_id AND lower(name) = 'hr';
  SELECT id INTO v_dept_fin FROM public.departments WHERE organization_id = v_org_id AND lower(name) = 'finance';

  IF v_dept_eng IS NULL OR v_dept_mkt IS NULL OR v_dept_hr IS NULL OR v_dept_fin IS NULL THEN
    RAISE EXCEPTION 'Failed to resolve all four demo department IDs for organization %.', v_org_id;
  END IF;

  -- ==========================================================================
  -- 3. Employees (15 fictional employees; user_id left NULL to avoid fake auth IDs)
  --    Note: public.employees has no designation column; designations are
  --    documented below and in README_DEMO_SEED.md.
  -- ==========================================================================
  INSERT INTO public.employees (
    organization_id, employee_number, department_id, first_name, last_name, work_email, employment_status, hired_on
  )
  VALUES
    (v_org_id, 'DEMO-EMP-001', v_dept_eng, 'Arjun',   'Kumar',    'arjun.kumar@demo.clyvora.local',    'active', current_date - 420), -- Senior Developer
    (v_org_id, 'DEMO-EMP-002', v_dept_eng, 'Priya',   'Sharma',   'priya.sharma@demo.clyvora.local',   'active', current_date - 360), -- Frontend Developer
    (v_org_id, 'DEMO-EMP-003', v_dept_eng, 'Rahul',   'Verma',    'rahul.verma@demo.clyvora.local',    'active', current_date - 310), -- Backend Developer
    (v_org_id, 'DEMO-EMP-004', v_dept_eng, 'Nithya',  'Raj',      'nithya.raj@demo.clyvora.local',     'active', current_date - 280), -- UI/UX Designer
    (v_org_id, 'DEMO-EMP-005', v_dept_eng, 'Karthik', 'M',        'karthik.m@demo.clyvora.local',      'active', current_date - 250), -- QA Engineer
    (v_org_id, 'DEMO-EMP-006', v_dept_mkt, 'Sneha',   'Reddy',    'sneha.reddy@demo.clyvora.local',    'active', current_date - 400), -- Marketing Manager
    (v_org_id, 'DEMO-EMP-007', v_dept_mkt, 'Aditya',  'Rao',      'aditya.rao@demo.clyvora.local',     'active', current_date - 210), -- Digital Marketing Executive
    (v_org_id, 'DEMO-EMP-008', v_dept_mkt, 'Divya',   'S',        'divya.s@demo.clyvora.local',        'active', current_date - 190), -- Content Writer
    (v_org_id, 'DEMO-EMP-009', v_dept_hr,  'Meera',   'Krishnan', 'meera.krishnan@demo.clyvora.local', 'active', current_date - 450), -- HR Manager
    (v_org_id, 'DEMO-EMP-010', v_dept_hr,  'Sanjay',  'Kumar',    'sanjay.kumar@demo.clyvora.local',   'active', current_date - 180), -- HR Executive
    (v_org_id, 'DEMO-EMP-011', v_dept_fin, 'Kavya',   'Nair',     'kavya.nair@demo.clyvora.local',     'active', current_date - 390), -- Finance Manager
    (v_org_id, 'DEMO-EMP-012', v_dept_fin, 'Vikram',  'Singh',    'vikram.singh@demo.clyvora.local',   'active', current_date - 220), -- Accountant
    (v_org_id, 'DEMO-EMP-013', v_dept_eng, 'Ananya',  'Das',      'ananya.das@demo.clyvora.local',     'active', current_date - 480), -- Project Manager
    (v_org_id, 'DEMO-EMP-014', v_dept_eng, 'Manoj',   'B',        'manoj.b@demo.clyvora.local',        'active', current_date - 340), -- Team Lead
    (v_org_id, 'DEMO-EMP-015', v_dept_mkt, 'Harish',  'Patel',    'harish.patel@demo.clyvora.local',   'active', current_date - 160)  -- SEO Specialist
  ON CONFLICT (organization_id, employee_number) DO NOTHING;

  SELECT id INTO v_emp_ananya FROM public.employees WHERE organization_id = v_org_id AND employee_number = 'DEMO-EMP-013';
  SELECT id INTO v_emp_arjun  FROM public.employees WHERE organization_id = v_org_id AND employee_number = 'DEMO-EMP-001';
  SELECT id INTO v_emp_sneha  FROM public.employees WHERE organization_id = v_org_id AND employee_number = 'DEMO-EMP-006';
  SELECT id INTO v_emp_meera  FROM public.employees WHERE organization_id = v_org_id AND employee_number = 'DEMO-EMP-009';

  IF v_emp_ananya IS NULL OR v_emp_arjun IS NULL OR v_emp_sneha IS NULL OR v_emp_meera IS NULL THEN
    RAISE EXCEPTION 'Failed to resolve all four demo project lead employee IDs for organization %.', v_org_id;
  END IF;

  -- ==========================================================================
  -- 4. Projects (4 demo projects, prefixed with [DEMO] to avoid colliding with
  --    unrelated existing projects)
  -- ==========================================================================
  INSERT INTO public.projects (organization_id, name, description, status, priority, department_id, lead_employee_id, starts_on, ends_on)
  SELECT v_org_id, '[DEMO] CLYVORA Platform Development', '[DEMO] Core multi-tenant platform, AI agents, and API hardening.', 'active', 'urgent', v_dept_eng, v_emp_ananya, current_date - 45, current_date + 4
  WHERE NOT EXISTS (SELECT 1 FROM public.projects WHERE organization_id = v_org_id AND name = '[DEMO] CLYVORA Platform Development');

  INSERT INTO public.projects (organization_id, name, description, status, priority, department_id, lead_employee_id, starts_on, ends_on)
  SELECT v_org_id, '[DEMO] Customer Portal Launch', '[DEMO] Self-service customer onboarding, billing, and status portal.', 'active', 'high', v_dept_eng, v_emp_arjun, current_date - 30, current_date + 6
  WHERE NOT EXISTS (SELECT 1 FROM public.projects WHERE organization_id = v_org_id AND name = '[DEMO] Customer Portal Launch');

  INSERT INTO public.projects (organization_id, name, description, status, priority, department_id, lead_employee_id, starts_on, ends_on)
  SELECT v_org_id, '[DEMO] Digital Marketing Campaign', '[DEMO] Q4 product launch campaign, SEO, and paid acquisition.', 'active', 'normal', v_dept_mkt, v_emp_sneha, current_date - 20, current_date + 25
  WHERE NOT EXISTS (SELECT 1 FROM public.projects WHERE organization_id = v_org_id AND name = '[DEMO] Digital Marketing Campaign');

  INSERT INTO public.projects (organization_id, name, description, status, priority, department_id, lead_employee_id, starts_on, ends_on)
  SELECT v_org_id, '[DEMO] Employee Management System', '[DEMO] Workforce attendance, leave tracking, and HR analytics.', 'planned', 'normal', v_dept_hr, v_emp_meera, current_date - 10, current_date + 40
  WHERE NOT EXISTS (SELECT 1 FROM public.projects WHERE organization_id = v_org_id AND name = '[DEMO] Employee Management System');

  SELECT id INTO v_proj_platform FROM public.projects WHERE organization_id = v_org_id AND name = '[DEMO] CLYVORA Platform Development' LIMIT 1;
  SELECT id INTO v_proj_portal   FROM public.projects WHERE organization_id = v_org_id AND name = '[DEMO] Customer Portal Launch' LIMIT 1;
  SELECT id INTO v_proj_mkt      FROM public.projects WHERE organization_id = v_org_id AND name = '[DEMO] Digital Marketing Campaign' LIMIT 1;
  SELECT id INTO v_proj_ems      FROM public.projects WHERE organization_id = v_org_id AND name = '[DEMO] Employee Management System' LIMIT 1;

  IF v_proj_platform IS NULL OR v_proj_portal IS NULL OR v_proj_mkt IS NULL OR v_proj_ems IS NULL THEN
    RAISE EXCEPTION 'Failed to resolve all four demo project IDs for organization %.', v_org_id;
  END IF;

  -- ==========================================================================
  -- 5. Project Memberships
  --    Insert project membership ONLY for the resolved owner/admin account.
  -- ==========================================================================
  IF v_owner_user_id IS NOT NULL THEN
    INSERT INTO public.project_memberships (organization_id, project_id, user_id, project_role)
    VALUES
      (v_org_id, v_proj_platform, v_owner_user_id, 'owner'),
      (v_org_id, v_proj_portal,   v_owner_user_id, 'owner'),
      (v_org_id, v_proj_mkt,      v_owner_user_id, 'owner'),
      (v_org_id, v_proj_ems,      v_owner_user_id, 'owner')
    ON CONFLICT (organization_id, project_id, user_id) DO NOTHING;
  END IF;

  -- ==========================================================================
  -- 6. Tasks (40 realistic tasks across projects, statuses, priorities, & AI scenarios)
  --    Assignee behavior:
  --      - Assigned demo tasks use only the existing owner/admin account.
  --      - If no owner/admin exists, tasks remain unassigned (NULL).
  --      - Fictional employee names in descriptions are illustrative only.
  --      - Limitation: Fictional employees (user_id IS NULL) cannot receive real
  --        task assignments without authenticated user accounts; workload reports
  --        will use actual linked user assignments unless the application supports
  --        employee-level assignment.
  -- ==========================================================================
  INSERT INTO public.tasks (
    organization_id, project_id, title, description, status, priority, assignee_user_id, due_at, position, updated_at
  )
  SELECT
    v_org_id,
    t.project_id,
    t.title,
    t.description,
    t.status,
    t.priority,
    CASE
      WHEN t.assign_flag AND v_member_count > 0
        THEN v_member_ids[1 + ((t.rn - 1) % v_member_count)]
      ELSE NULL
    END,
    t.due_at,
    t.position,
    t.updated_at
  FROM (
    VALUES
      -- Project 1: CLYVORA Platform Development (10 tasks)
      (1,  v_proj_platform, '[DEMO] Finalize multi-tenant RLS audit', '[DEMO | Owner: Arjun Kumar] Complete security review of all tenant-isolated tables.', 'done', 'urgent', true, now() - interval '10 days', 1, now() - interval '8 days'),
      (2,  v_proj_platform, '[DEMO] Deploy task-monitor-agent Edge Function', '[DEMO | Owner: Manoj B] Verify cron secret and notification dispatch.', 'done', 'high', true, now() - interval '6 days', 2, now() - interval '5 days'),
      (3,  v_proj_platform, '[DEMO] Fix webhook retry backoff', '[DEMO | Owner: Rahul Verma] Overdue: exponential backoff for failed webhook deliveries.', 'in_progress', 'urgent', true, now() - interval '3 days', 3, now() - interval '1 day'),
      (4,  v_proj_platform, '[DEMO] Resolve Redis cache invalidation race', '[DEMO | Owner: Arjun Kumar] Overdue high-priority task causing stale org settings.', 'todo', 'high', false, now() - interval '2 days', 4, now() - interval '2 days'),
      (5,  v_proj_platform, '[DEMO] Migrate legacy billing webhooks', '[DEMO | Owner: Rahul Verma] Blocked waiting on Stripe sandbox credentials.', 'blocked', 'urgent', true, now() + interval '3 days', 5, now() - interval '1 day'),
      (6,  v_proj_platform, '[DEMO] Optimize Postgres task_activity index', '[DEMO | Owner: Arjun Kumar] No recent updates for > 3 days (stale task scenario).', 'in_progress', 'normal', true, now() + interval '5 days', 6, now() - interval '5 days'),
      (7,  v_proj_platform, '[DEMO] Add rate limiting to AI assistant endpoint', '[DEMO | Owner: Manoj B] Prevent burst usage per organization.', 'in_progress', 'high', true, now() + interval '2 days', 7, now() - interval '4 hours'),
      (8,  v_proj_platform, '[DEMO] Write load tests for report-generation-agent', '[DEMO | Owner: Karthik M] Simulate 1,000 tasks per organization.', 'todo', 'normal', false, now() + interval '4 days', 8, now() - interval '1 day'),
      (9,  v_proj_platform, '[DEMO] Update API OpenAPI specification', '[DEMO | Owner: Priya Sharma] Document new /agents endpoints.', 'todo', 'low', false, now() + interval '7 days', 9, now() - interval '1 day'),
      (10, v_proj_platform, '[DEMO] Deprecate v1 XML export endpoint', '[DEMO | Owner: Ananya Das] Cancelled in favor of JSON report export.', 'cancelled', 'low', false, now() - interval '5 days', 10, now() - interval '5 days'),

      -- Project 2: Customer Portal Launch (10 tasks)
      (11, v_proj_portal, '[DEMO] Design customer onboarding wireframe', '[DEMO | Owner: Nithya Raj] Figma handoff approved by product.', 'done', 'high', true, now() - interval '12 days', 1, now() - interval '11 days'),
      (12, v_proj_portal, '[DEMO] Build SSO login flow', '[DEMO | Owner: Priya Sharma] OAuth2 + PKCE integration.', 'done', 'urgent', true, now() - interval '7 days', 2, now() - interval '6 days'),
      (13, v_proj_portal, '[DEMO] Fix mobile responsive layout on /billing', '[DEMO | Owner: Priya Sharma] Overdue UI bug reported by QA.', 'in_progress', 'high', true, now() - interval '1 day', 3, now() - interval '1 day'),
      (14, v_proj_portal, '[DEMO] Configure custom domain SSL certificates', '[DEMO | Owner: Rahul Verma] Blocked on DNS TXT verification from ops.', 'blocked', 'urgent', true, now() + interval '2 days', 4, now() - interval '2 days'),
      (15, v_proj_portal, '[DEMO] Implement invoice PDF download', '[DEMO | Owner: Kavya Nair] Stale task: no update in 6 days.', 'in_progress', 'normal', true, now() + interval '4 days', 5, now() - interval '6 days'),
      (16, v_proj_portal, '[DEMO] Add empty-state illustrations', '[DEMO | Owner: Nithya Raj] Polishing dashboard cards.', 'done', 'low', true, now() - interval '3 days', 6, now() - interval '3 days'),
      (17, v_proj_portal, '[DEMO] QA regression suite for portal', '[DEMO | Owner: Karthik M] Run end-to-end Playwright suite.', 'todo', 'high', false, now() + interval '3 days', 7, now() - interval '12 hours'),
      (18, v_proj_portal, '[DEMO] Accessibility WCAG AA audit', '[DEMO | Owner: Nithya Raj] Check keyboard navigation and contrast.', 'todo', 'normal', false, now() + interval '5 days', 8, now() - interval '1 day'),
      (19, v_proj_portal, '[DEMO] Prepare customer launch announcement email', '[DEMO | Owner: Divya S] Draft copy for existing customers.', 'in_progress', 'normal', true, now() + interval '2 days', 9, now() - interval '6 hours'),
      (20, v_proj_portal, '[DEMO] Legacy IE11 polyfill support', '[DEMO | Owner: Priya Sharma] Cancelled per browser support policy.', 'cancelled', 'low', false, now() - interval '8 days', 10, now() - interval '8 days'),

      -- Project 3: Digital Marketing Campaign (10 tasks)
      (21, v_proj_mkt, '[DEMO] Define Q4 campaign messaging pillars', '[DEMO | Owner: Sneha Reddy] Approved by marketing leadership.', 'done', 'high', true, now() - interval '14 days', 1, now() - interval '13 days'),
      (22, v_proj_mkt, '[DEMO] Publish product launch blog post', '[DEMO | Owner: Divya S] Live on company blog.', 'done', 'normal', true, now() - interval '5 days', 2, now() - interval '5 days'),
      (23, v_proj_mkt, '[DEMO] Launch LinkedIn sponsored ads', '[DEMO | Owner: Aditya Rao] Overdue: ad creatives pending final sign-off.', 'todo', 'high', false, now() - interval '2 days', 3, now() - interval '2 days'),
      (24, v_proj_mkt, '[DEMO] Set up Google Analytics 4 conversion goals', '[DEMO | Owner: Harish Patel] Blocked awaiting GTM container access.', 'blocked', 'high', true, now() + interval '5 days', 4, now() - interval '1 day'),
      (25, v_proj_mkt, '[DEMO] Optimize landing page SEO metadata', '[DEMO | Owner: Harish Patel] Stale: no update in 4 days.', 'in_progress', 'normal', true, now() + interval '10 days', 5, now() - interval '4 days'),
      (26, v_proj_mkt, '[DEMO] Record 90-second product walkthrough video', '[DEMO | Owner: Aditya Rao] Script finalized, recording scheduled.', 'in_progress', 'normal', true, now() + interval '8 days', 6, now() - interval '1 day'),
      (27, v_proj_mkt, '[DEMO] Design social media carousel assets', '[DEMO | Owner: Nithya Raj] 5 slides for Instagram and LinkedIn.', 'done', 'low', true, now() - interval '2 days', 7, now() - interval '2 days'),
      (28, v_proj_mkt, '[DEMO] Coordinate partner co-marketing webinar', '[DEMO | Owner: Sneha Reddy] Outreach to 3 integration partners.', 'todo', 'normal', false, now() + interval '14 days', 8, now() - interval '1 day'),
      (29, v_proj_mkt, '[DEMO] Audit competitor keyword rankings', '[DEMO | Owner: Harish Patel] Monthly SEO benchmark.', 'todo', 'low', false, now() + interval '18 days', 9, now() - interval '1 day'),
      (30, v_proj_mkt, '[DEMO] Print conference flyers', '[DEMO | Owner: Sneha Reddy] Cancelled: event moved to virtual.', 'cancelled', 'low', false, now() - interval '4 days', 10, now() - interval '4 days'),

      -- Project 4: Employee Management System (10 tasks)
      (31, v_proj_ems, '[DEMO] Gather HR leave policy requirements', '[DEMO | Owner: Meera Krishnan] Documented annual, sick, and casual leave rules.', 'done', 'normal', true, now() - interval '9 days', 1, now() - interval '9 days'),
      (32, v_proj_ems, '[DEMO] Design attendance check-in/out schema', '[DEMO | Owner: Arjun Kumar] Time zone integrity verified.', 'done', 'high', true, now() - interval '4 days', 2, now() - interval '4 days'),
      (33, v_proj_ems, '[DEMO] Finalize payroll export CSV format', '[DEMO | Owner: Vikram Singh] Overdue: finance sign-off delayed.', 'in_progress', 'urgent', true, now() - interval '1 day', 3, now() - interval '1 day'),
      (34, v_proj_ems, '[DEMO] Integrate biometric device webhook', '[DEMO | Owner: Rahul Verma] Blocked on vendor API documentation.', 'blocked', 'normal', true, now() + interval '12 days', 4, now() - interval '2 days'),
      (35, v_proj_ems, '[DEMO] Build manager leave approval queue', '[DEMO | Owner: Sanjay Kumar] Stale: no update in 5 days.', 'in_progress', 'high', true, now() + interval '15 days', 5, now() - interval '5 days'),
      (36, v_proj_ems, '[DEMO] Create employee onboarding checklist', '[DEMO | Owner: Sanjay Kumar] Standardize first-week HR tasks.', 'todo', 'normal', false, now() + interval '20 days', 6, now() - interval '1 day'),
      (37, v_proj_ems, '[DEMO] Configure holiday calendar for 2027', '[DEMO | Owner: Meera Krishnan] Import regional public holidays.', 'todo', 'low', false, now() + interval '25 days', 7, now() - interval '1 day'),
      (38, v_proj_ems, '[DEMO] Implement department attendance summary view', '[DEMO | Owner: Priya Sharma] Rollup by department.', 'in_progress', 'normal', true, now() + interval '18 days', 8, now() - interval '8 hours'),
      (39, v_proj_ems, '[DEMO] Review GDPR data retention policy', '[DEMO | Owner: Meera Krishnan] Legal and HR alignment.', 'todo', 'high', false, now() + interval '22 days', 9, now() - interval '1 day'),
      (40, v_proj_ems, '[DEMO] Legacy spreadsheet import tool', '[DEMO | Owner: Vikram Singh] Cancelled: replaced by direct CSV upload.', 'cancelled', 'low', false, now() - interval '6 days', 10, now() - interval '6 days')
  ) AS t(rn, project_id, title, description, status, priority, assign_flag, due_at, position, updated_at)
  WHERE NOT EXISTS (
    SELECT 1 FROM public.tasks existing
    WHERE existing.organization_id = v_org_id
      AND existing.project_id = t.project_id
      AND existing.title = t.title
  );
END $$;

-- ============================================================================
-- VALIDATION QUERIES (run separately after seeding)
-- ============================================================================
-- 1. Summary counts for the target organization (replace <ORG_UUID> with v_org_id):
-- SELECT
--   o.id AS organization_id,
--   o.name AS organization_name,
--   (SELECT count(*) FROM public.departments d WHERE d.organization_id = o.id AND lower(d.name) IN ('engineering', 'marketing', 'hr', 'finance')) AS demo_departments,
--   (SELECT count(*) FROM public.employees e WHERE e.organization_id = o.id AND e.employee_number LIKE 'DEMO-EMP-%') AS demo_employees,
--   (SELECT count(*) FROM public.projects p WHERE p.organization_id = o.id AND p.name LIKE '[DEMO]%') AS demo_projects,
--   (SELECT count(*) FROM public.tasks t WHERE t.organization_id = o.id AND t.title LIKE '[DEMO]%') AS demo_tasks,
--   (SELECT count(*) FROM public.tasks t WHERE t.organization_id = o.id AND t.title LIKE '[DEMO]%' AND t.assignee_user_id IS NULL) AS unassigned_demo_tasks
-- FROM public.organizations o
-- WHERE o.id = '<ORG_UUID>';
--
-- 2. Task assignment distribution:
-- SELECT assignee_user_id, status, count(*)
-- FROM public.tasks
-- WHERE title LIKE '[DEMO]%'
-- GROUP BY assignee_user_id, status
-- ORDER BY assignee_user_id NULLS LAST, status;
