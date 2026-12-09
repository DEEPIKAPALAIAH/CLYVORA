BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.no_plan();

DO $create_users$
DECLARE
  v_owner_a uuid := gen_random_uuid();
  v_owner_b uuid := gen_random_uuid();
  v_admin_a uuid := gen_random_uuid();
  v_member_a uuid := gen_random_uuid();
  v_orphan uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES
    (v_owner_a, 'authenticated', 'authenticated',
      'owner-a-' || v_owner_a::text || '@example.test', '',
      v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_owner_b, 'authenticated', 'authenticated',
      'owner-b-' || v_owner_b::text || '@example.test', '',
      v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_admin_a, 'authenticated', 'authenticated',
      'admin-a-' || v_admin_a::text || '@example.test', '',
      v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_member_a, 'authenticated', 'authenticated',
      'member-a-' || v_member_a::text || '@example.test', '',
      v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_orphan, 'authenticated', 'authenticated',
      'orphan-' || v_orphan::text || '@example.test', '',
      v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);

  PERFORM set_config('clyvora.test.owner_a', v_owner_a::text, true);
  PERFORM set_config('clyvora.test.owner_b', v_owner_b::text, true);
  PERFORM set_config('clyvora.test.admin_a', v_admin_a::text, true);
  PERFORM set_config('clyvora.test.member_a', v_member_a::text, true);
  PERFORM set_config('clyvora.test.orphan', v_orphan::text, true);
  PERFORM set_config(
    'clyvora.test.owner_a_email',
    'owner-a-' || v_owner_a::text || '@example.test',
    true
  );
  PERFORM set_config(
    'clyvora.test.orphan_email',
    'orphan-' || v_orphan::text || '@example.test',
    true
  );
END;
$create_users$;

-- Seed an OAuth identity for the orphan user so it represents an existing
-- Google/SSO account with no encrypted_password (the case fixed by migration
-- 20261210120300).  The identity row is what create_organization_invitation
-- now checks to distinguish OAuth accounts from email-only stub accounts.
INSERT INTO auth.identities (
  id, user_id, provider_id, provider, identity_data,
  created_at, updated_at, last_sign_in_at
)
VALUES (
  gen_random_uuid(),
  current_setting('clyvora.test.orphan')::uuid,
  'google|orphan-' || current_setting('clyvora.test.orphan'),
  'google',
  pg_catalog.jsonb_build_object(
    'sub',   'google|orphan-' || current_setting('clyvora.test.orphan'),
    'email', current_setting('clyvora.test.orphan_email')
  ),
  pg_catalog.now(),
  pg_catalog.now(),
  pg_catalog.now()
);

DO $owner_a_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_a_claims$;
SET LOCAL ROLE authenticated;
DO $create_org_a$
DECLARE
  v_organization_id uuid;
  v_slug text := 'pgtap-a-' || pg_catalog.replace(gen_random_uuid()::text, '-', '');
BEGIN
  v_organization_id := public.create_organization('pgTAP Organization A', v_slug);
  PERFORM set_config('clyvora.test.org_a', v_organization_id::text, true);
END;
$create_org_a$;
RESET ROLE;

DO $owner_b_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_b');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_b_claims$;
SET LOCAL ROLE authenticated;
DO $create_org_b$
DECLARE
  v_organization_id uuid;
  v_slug text := 'pgtap-b-' || pg_catalog.replace(gen_random_uuid()::text, '-', '');
BEGIN
  v_organization_id := public.create_organization('pgTAP Organization B', v_slug);
  PERFORM set_config('clyvora.test.org_b', v_organization_id::text, true);
END;
$create_org_b$;
RESET ROLE;

INSERT INTO public.profiles (user_id)
VALUES
  (current_setting('clyvora.test.admin_a')::uuid),
  (current_setting('clyvora.test.member_a')::uuid),
  (current_setting('clyvora.test.orphan')::uuid);

INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('clyvora.test.org_a')::uuid, current_setting('clyvora.test.admin_a')::uuid, role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('clyvora.test.org_a')::uuid
  AND role.role_key = 'admin';
INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('clyvora.test.org_a')::uuid, current_setting('clyvora.test.member_a')::uuid, role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('clyvora.test.org_a')::uuid
  AND role.role_key = 'member';

DO $create_fixtures$
DECLARE
  v_org_a uuid := current_setting('clyvora.test.org_a')::uuid;
  v_org_b uuid := current_setting('clyvora.test.org_b')::uuid;
  v_owner_a uuid := current_setting('clyvora.test.owner_a')::uuid;
  v_owner_b uuid := current_setting('clyvora.test.owner_b')::uuid;
  v_admin_a uuid := current_setting('clyvora.test.admin_a')::uuid;
  v_member_a uuid := current_setting('clyvora.test.member_a')::uuid;
  v_department_a uuid;
  v_department_b uuid;
  v_employee_a uuid;
  v_employee_b uuid;
  v_project_source uuid;
  v_project_destination uuid;
  v_project_b uuid;
  v_task_root uuid;
  v_task_child uuid;
  v_task_destination_parent uuid;
  v_task_standalone uuid;
  v_task_assigned uuid;
  v_task_b uuid;
BEGIN
  INSERT INTO public.departments (organization_id, name)
  VALUES (v_org_a, 'Test Department A')
  RETURNING id INTO v_department_a;
  INSERT INTO public.departments (organization_id, name)
  VALUES (v_org_b, 'Test Department B')
  RETURNING id INTO v_department_b;

  INSERT INTO public.employees (
    organization_id, employee_number, user_id, department_id, first_name, last_name, work_email
  )
  VALUES (
    v_org_a, 'TEST-A-001', v_member_a, v_department_a, 'Member', 'Alpha',
    'member-a-' || v_member_a::text || '@example.test'
  )
  RETURNING id INTO v_employee_a;
  INSERT INTO public.employees (
    organization_id, employee_number, user_id, department_id, first_name, last_name, work_email
  )
  VALUES (
    v_org_a, 'TEST-A-002', v_owner_a, v_department_a, 'Owner', 'Alpha',
    'owner-a-' || v_owner_a::text || '@example.test'
  );
  INSERT INTO public.employees (
    organization_id, employee_number, user_id, department_id, first_name, last_name, work_email
  )
  VALUES (
    v_org_b, 'TEST-B-001', v_owner_b, v_department_b, 'Owner', 'Beta',
    'owner-b-' || v_owner_b::text || '@example.test'
  )
  RETURNING id INTO v_employee_b;

  INSERT INTO public.projects (organization_id, name, lead_employee_id)
  VALUES (v_org_a, 'Test Project Source', v_employee_a)
  RETURNING id INTO v_project_source;
  INSERT INTO public.projects (organization_id, name)
  VALUES (v_org_a, 'Test Project Destination')
  RETURNING id INTO v_project_destination;
  INSERT INTO public.projects (organization_id, name, lead_employee_id)
  VALUES (v_org_b, 'Test Project B', v_employee_b)
  RETURNING id INTO v_project_b;

  INSERT INTO public.project_memberships (organization_id, project_id, user_id)
  VALUES
    (v_org_a, v_project_source, v_owner_a),
    (v_org_a, v_project_source, v_admin_a),
    (v_org_a, v_project_source, v_member_a),
    (v_org_a, v_project_destination, v_owner_a),
    (v_org_a, v_project_destination, v_admin_a),
    (v_org_b, v_project_b, v_owner_b);

  INSERT INTO public.tasks (organization_id, project_id, title)
  VALUES (v_org_a, v_project_source, 'Hierarchy root')
  RETURNING id INTO v_task_root;
  INSERT INTO public.tasks (organization_id, project_id, parent_task_id, title)
  VALUES (v_org_a, v_project_source, v_task_root, 'Hierarchy child')
  RETURNING id INTO v_task_child;
  INSERT INTO public.tasks (organization_id, project_id, title)
  VALUES (v_org_a, v_project_destination, 'Destination parent')
  RETURNING id INTO v_task_destination_parent;
  INSERT INTO public.tasks (organization_id, project_id, title)
  VALUES (v_org_a, v_project_source, 'Standalone task')
  RETURNING id INTO v_task_standalone;
  INSERT INTO public.tasks (organization_id, project_id, assignee_user_id, title)
  VALUES (v_org_a, v_project_source, v_member_a, 'Assigned standalone task')
  RETURNING id INTO v_task_assigned;
  INSERT INTO public.tasks (organization_id, project_id, title)
  VALUES (v_org_b, v_project_b, 'Tenant B task')
  RETURNING id INTO v_task_b;

  PERFORM set_config('clyvora.test.department_a', v_department_a::text, true);
  PERFORM set_config('clyvora.test.department_b', v_department_b::text, true);
  PERFORM set_config('clyvora.test.employee_a', v_employee_a::text, true);
  PERFORM set_config('clyvora.test.employee_b', v_employee_b::text, true);
  PERFORM set_config('clyvora.test.project_source', v_project_source::text, true);
  PERFORM set_config('clyvora.test.project_destination', v_project_destination::text, true);
  PERFORM set_config('clyvora.test.project_b', v_project_b::text, true);
  PERFORM set_config('clyvora.test.task_root', v_task_root::text, true);
  PERFORM set_config('clyvora.test.task_child', v_task_child::text, true);
  PERFORM set_config('clyvora.test.task_destination_parent', v_task_destination_parent::text, true);
  PERFORM set_config('clyvora.test.task_standalone', v_task_standalone::text, true);
  PERFORM set_config('clyvora.test.task_assigned', v_task_assigned::text, true);
  PERFORM set_config('clyvora.test.task_b', v_task_b::text, true);
END;
$create_fixtures$;

SELECT extensions.ok(
  (
    SELECT pg_catalog.count(*) = 12
    FROM pg_catalog.pg_class AS relation
    JOIN pg_catalog.pg_namespace AS namespace
      ON namespace.oid = relation.relnamespace
    WHERE namespace.nspname = 'public'
      AND relation.relname = ANY (ARRAY[
        'permissions', 'profiles', 'organizations', 'organization_roles',
        'role_permissions', 'organization_memberships', 'departments',
        'employees', 'projects', 'project_memberships', 'tasks',
        'department_management_assignments'
      ])
      AND relation.relrowsecurity
  ),
  'RLS is enabled on all application tables, including department assignments'
);
SELECT extensions.ok(
  (
    WITH expected_policies (table_name, policy_name) AS (
      VALUES
        ('permissions', 'permissions_read_authenticated'),
        ('profiles', 'profiles_read_self_or_colleague'),
        ('profiles', 'profiles_insert_self'),
        ('profiles', 'profiles_update_self'),
        ('organizations', 'organizations_read_members'),
        ('organizations', 'organizations_update_managers'),
        ('organization_roles', 'organization_roles_read_members'),
        ('role_permissions', 'role_permissions_read_members'),
        ('organization_memberships', 'organization_memberships_read_members'),
        ('departments', 'departments_read'),
        ('departments', 'departments_manage'),
        ('employees', 'employees_read'),
        ('employees', 'employees_manage'),
        ('projects', 'projects_read_assigned_or_managed'),
        ('projects', 'projects_manage'),
        ('project_memberships', 'project_memberships_read_assigned_or_managed'),
        ('project_memberships', 'project_memberships_insert'),
        ('project_memberships', 'project_memberships_update'),
        ('project_memberships', 'project_memberships_delete'),
        ('tasks', 'tasks_read_assigned_or_managed'),
        ('tasks', 'tasks_manage'),
        ('tasks', 'tasks_update_assigned'),
        ('department_management_assignments', 'department_management_assignments_read'),
        ('department_management_assignments', 'department_management_assignments_insert'),
        ('department_management_assignments', 'department_management_assignments_delete')
    ),
    actual_policies AS (
      SELECT tablename::text AS table_name, policyname::text AS policy_name
      FROM pg_catalog.pg_policies
      WHERE schemaname = 'public'
        AND tablename = ANY (ARRAY[
          'permissions', 'profiles', 'organizations', 'organization_roles',
          'role_permissions', 'organization_memberships', 'departments',
          'employees', 'projects', 'project_memberships', 'tasks',
          'department_management_assignments'
        ])
    )
    SELECT
      (SELECT pg_catalog.count(*) FROM actual_policies) = 25
      AND NOT EXISTS (
        SELECT 1
        FROM expected_policies AS expected
        WHERE NOT EXISTS (
          SELECT 1
          FROM actual_policies AS actual
          WHERE actual.table_name = expected.table_name
            AND actual.policy_name = expected.policy_name
        )
      )
  ),
  'The expected RLS policy names are installed on their intended tables'
);
SELECT extensions.ok(
  (
    SELECT pg_catalog.count(*) = 18
      AND pg_catalog.bool_and(
        function_role.rolname NOT IN ('anon', 'authenticated')
        AND (
          function_role.rolsuper
          OR (
            NOT EXISTS (
              SELECT 1
              FROM pg_catalog.pg_class AS app_table
              JOIN pg_catalog.pg_namespace AS app_namespace
                ON app_namespace.oid = app_table.relnamespace
              WHERE app_namespace.nspname = 'public'
                AND app_table.relname = ANY (ARRAY[
                  'permissions', 'profiles', 'organizations', 'organization_roles',
                  'role_permissions', 'organization_memberships', 'departments',
                  'employees', 'projects', 'project_memberships', 'tasks',
                  'department_management_assignments'
                ])
                AND (
                  app_table.relowner <> p.proowner
                  OR app_table.relforcerowsecurity
                )
            )
          )
        )
        AND COALESCE(
          pg_catalog.array_to_string(p.proconfig, ','),
          ''
        ) LIKE '%search_path=""%'
      )
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS namespace
      ON namespace.oid = p.pronamespace
    JOIN pg_catalog.pg_roles AS function_role
      ON function_role.oid = p.proowner
    WHERE namespace.nspname = 'public'
      AND p.prosecdef
      AND p.proname = ANY (ARRAY[
        'validate_task_parent', 'is_organization_member',
        'has_organization_permission', 'is_project_member',
        'create_organization', 'reassign_task',
        'organization_user_has_role', 'has_project_role',
        'is_assigned_department_manager', 'can_manage_project',
        'can_coordinate_project', 'can_manage_project_membership',
        'can_manage_project_tasks', 'can_read_project', 'create_project',
        'set_project_manager', 'set_project_owner',
        'set_organization_member_role'
      ])
  ),
  'SECURITY DEFINER functions have trusted owners and an empty search_path'
);
SELECT extensions.ok(
  has_function_privilege('authenticated', 'public.is_organization_member(uuid)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.has_organization_permission(uuid, text)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.is_project_member(uuid, uuid)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.create_organization(text, text)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.reassign_task(uuid, uuid)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.create_project(uuid, text, text, text, text, uuid, date, date, uuid)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.set_project_manager(uuid, uuid, uuid)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.set_project_owner(uuid, uuid, uuid)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.set_organization_member_role(uuid, uuid, text)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.get_project_progress(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.is_organization_member(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.has_organization_permission(uuid, text)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.is_project_member(uuid, uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.create_organization(text, text)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.reassign_task(uuid, uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.create_project(uuid, text, text, text, text, uuid, date, date, uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.set_project_manager(uuid, uuid, uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.set_project_owner(uuid, uuid, uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.set_organization_member_role(uuid, uuid, text)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.get_project_progress(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'public.set_updated_at()', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'public.prevent_organization_reassignment()', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'public.validate_task_parent()', 'EXECUTE'),
  'Function execute grants match the intended authenticated and trigger-only callers'
);
SELECT extensions.ok(
  NOT EXISTS (
    SELECT 1
    FROM pg_catalog.unnest(ARRAY[
      'permissions', 'profiles', 'organizations', 'organization_roles',
      'role_permissions', 'organization_memberships', 'departments',
      'employees', 'projects', 'project_memberships', 'tasks',
      'department_management_assignments'
    ]) AS app_table(table_name)
    WHERE has_table_privilege('anon', 'public.' || app_table.table_name, 'SELECT')
  ),
  'The anon role has no SELECT privilege on application tables'
);
SELECT extensions.ok(
  (
    WITH expected_triggers (table_name, trigger_name) AS (
      VALUES
        ('profiles', 'profiles_set_updated_at'),
        ('organizations', 'organizations_set_updated_at'),
        ('departments', 'departments_set_updated_at'),
        ('employees', 'employees_set_updated_at'),
        ('projects', 'projects_set_updated_at'),
        ('tasks', 'tasks_set_updated_at'),
        ('organization_roles', 'organization_roles_prevent_reassignment'),
        ('role_permissions', 'role_permissions_prevent_reassignment'),
        ('organization_memberships', 'organization_memberships_prevent_reassignment'),
        ('departments', 'departments_prevent_reassignment'),
        ('employees', 'employees_prevent_reassignment'),
        ('projects', 'projects_prevent_reassignment'),
        ('project_memberships', 'project_memberships_prevent_reassignment'),
        ('tasks', 'tasks_prevent_reassignment'),
        ('tasks', 'tasks_validate_parent')
    ),
    actual_triggers AS (
      SELECT relation.relname::text AS table_name, trg.tgname::text AS trigger_name
      FROM pg_catalog.pg_trigger AS trg
      JOIN pg_catalog.pg_class AS relation
        ON relation.oid = trg.tgrelid
      JOIN pg_catalog.pg_namespace AS namespace
        ON namespace.oid = relation.relnamespace
      WHERE namespace.nspname = 'public'
        AND NOT trg.tgisinternal
        AND trg.tgenabled = 'O'
    )
    SELECT
      (SELECT pg_catalog.count(*)
       FROM actual_triggers AS actual
       JOIN expected_triggers AS expected
         ON expected.table_name = actual.table_name
        AND expected.trigger_name = actual.trigger_name) = 15
      AND NOT EXISTS (
        SELECT 1
        FROM expected_triggers AS expected
        WHERE NOT EXISTS (
          SELECT 1
          FROM actual_triggers AS actual
          WHERE actual.table_name = expected.table_name
            AND actual.trigger_name = expected.trigger_name
        )
      )
  ),
  'Expected updated-at, tenant-ID, and task-parent triggers are enabled'
);

DO $owner_a_claims_again$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_a_claims_again$;
SET LOCAL ROLE authenticated;

SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.permissions),
  19::bigint,
  'Authenticated users can read the permission catalog'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.organizations
    WHERE id IN (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.org_b')::uuid
    )
  ),
  1::bigint,
  'Organization reads are limited to the caller membership'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.profiles
    WHERE user_id = current_setting('clyvora.test.owner_b')::uuid
  ),
  0::bigint,
  'Profiles from another organization are not visible'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.profiles
    WHERE user_id = current_setting('clyvora.test.member_a')::uuid
  ),
  1::bigint,
  'A colleague profile in a shared organization is visible'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.organization_roles
    WHERE organization_id = current_setting('clyvora.test.org_b')::uuid
  ),
  0::bigint,
  'Roles from another organization are not visible'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.role_permissions
    WHERE organization_id = current_setting('clyvora.test.org_b')::uuid
  ),
  0::bigint,
  'Role permissions from another organization are not visible'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.organization_memberships
    WHERE organization_id = current_setting('clyvora.test.org_b')::uuid
  ),
  0::bigint,
  'Memberships from another organization are not visible'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.departments
    WHERE organization_id = current_setting('clyvora.test.org_b')::uuid
  ),
  0::bigint,
  'Departments from another organization are not visible'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.employees
    WHERE organization_id = current_setting('clyvora.test.org_b')::uuid
  ),
  0::bigint,
  'Employees from another organization are not visible'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.projects
    WHERE organization_id = current_setting('clyvora.test.org_b')::uuid
  ),
  0::bigint,
  'Projects from another organization are not visible'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.project_memberships
    WHERE organization_id = current_setting('clyvora.test.org_b')::uuid
  ),
  0::bigint,
  'Project memberships from another organization are not visible'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.tasks
    WHERE organization_id = current_setting('clyvora.test.org_b')::uuid
  ),
  0::bigint,
  'Tasks from another organization are not visible'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.organization_roles
    WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  ),
  5::bigint,
  'Onboarding creates the five organization roles'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.role_permissions AS rp
    JOIN public.organization_roles AS r
      ON r.organization_id = rp.organization_id
     AND r.id = rp.role_id
    WHERE rp.organization_id = current_setting('clyvora.test.org_a')::uuid
      AND r.role_key = 'owner'
  ),
  19::bigint,
  'Onboarding grants the owner every seeded permission'
);
SELECT extensions.is(
  (
    SELECT r.role_key
    FROM public.organization_memberships AS m
    JOIN public.organization_roles AS r
      ON r.organization_id = m.organization_id
     AND r.id = m.role_id
    WHERE m.organization_id = current_setting('clyvora.test.org_a')::uuid
      AND m.user_id = current_setting('clyvora.test.owner_a')::uuid
  ),
  'owner'::text,
  'The onboarding caller receives the owner membership'
);
SELECT extensions.ok(
  public.has_organization_permission(
    current_setting('clyvora.test.org_a')::uuid, 'organization:manage'
  )
  AND public.has_organization_permission(
    current_setting('clyvora.test.org_a')::uuid, 'memberships:manage'
  ),
  'Owner permissions include organization and membership management'
);

-- Use the four-argument overload to assert SQLSTATE without depending on localized error text.
SELECT extensions.throws_ok(
  $$INSERT INTO public.permissions (permission_key, description)
    VALUES ('test:unauthorized', 'must be denied')$$,
  '42501'::char(5),
  NULL::text,
  'Authenticated clients cannot modify the permission catalog'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.organization_roles (organization_id, role_key, name)
    VALUES (current_setting('clyvora.test.org_a')::uuid, 'owner', 'Escalated')$$,
  '42501'::char(5),
  NULL::text,
  'An owner cannot directly insert an elevated role'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
    SELECT current_setting('clyvora.test.org_a')::uuid,
           current_setting('clyvora.test.orphan')::uuid,
           id
    FROM public.organization_roles
    WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
      AND role_key = 'owner'$$,
  '42501'::char(5),
  NULL::text,
  'Clients cannot directly create owner memberships'
);
SELECT extensions.throws_ok(
  $$UPDATE public.organization_memberships
    SET role_id = (
      SELECT id FROM public.organization_roles
      WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
        AND role_key = 'owner'
    )
    WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
      AND user_id = current_setting('clyvora.test.member_a')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'Clients cannot promote a member by changing its role'
);
SELECT extensions.throws_ok(
  $$DELETE FROM public.organization_memberships
    WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
      AND user_id = current_setting('clyvora.test.member_a')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'Clients cannot directly remove organization memberships'
);
WITH updated AS (
  UPDATE public.organizations
  SET name = 'Changed by non-member'
  WHERE id = current_setting('clyvora.test.org_b')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'The owner of one organization cannot update another organization'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.profiles (user_id)
    VALUES (current_setting('clyvora.test.owner_b')::uuid)$$,
  '42501'::char(5),
  NULL::text,
  'A user cannot create another users profile'
);
SELECT extensions.throws_ok(
  $$SELECT public.create_organization('Invalid organization', 'INVALID SLUG')$$,
  '22023'::char(5),
  'Slug must be 3 to 63 lowercase letters, digits, or single hyphens',
  'Organization onboarding rejects invalid slugs'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
    SELECT current_setting('clyvora.test.org_a')::uuid, id, 'organization:manage'
    FROM public.organization_roles
    WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
      AND role_key = 'member'$$,
  '42501'::char(5),
  NULL::text,
  'Clients cannot grant permissions to a role'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.organizations (name, slug, created_by)
    VALUES ('Direct insert', 'direct-insert-test', current_setting('clyvora.test.owner_a')::uuid)$$,
  '42501'::char(5),
  NULL::text,
  'Organization creation is available only through the onboarding RPC'
);
SELECT extensions.throws_ok(
  $$DELETE FROM public.organizations
    WHERE id = current_setting('clyvora.test.org_a')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'Organization deletion is not granted to clients'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.departments (organization_id, name)
    VALUES (current_setting('clyvora.test.org_b')::uuid, 'Unauthorized department')$$,
  '42501'::char(5),
  NULL::text,
  'A tenant manager cannot insert a department into another organization'
);
SELECT extensions.throws_ok(
  $$UPDATE public.departments
    SET organization_id = current_setting('clyvora.test.org_b')::uuid
    WHERE id = current_setting('clyvora.test.department_a')::uuid$$,
  '23514'::char(5),
  'organization_id cannot be changed',
  'Tenant ID reassignment is rejected by the immutability trigger'
);
UPDATE public.departments
SET description = 'Updated by owner',
    updated_at = '2000-01-01 00:00:00+00'
WHERE id = current_setting('clyvora.test.department_a')::uuid;
SELECT extensions.is(
  (
    SELECT updated_at
    FROM public.departments
    WHERE id = current_setting('clyvora.test.department_a')::uuid
  ),
  pg_catalog.transaction_timestamp(),
  'The updated-at trigger overwrites a caller-supplied timestamp'
);

RESET ROLE;
DO $member_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.member_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$member_claims$;
SET LOCAL ROLE authenticated;

SELECT extensions.ok(
  NOT public.has_organization_permission(
    current_setting('clyvora.test.org_a')::uuid, 'employees:read'
  )
  AND public.has_organization_permission(
    current_setting('clyvora.test.org_a')::uuid, 'departments:read'
  )
  AND NOT public.has_organization_permission(
    current_setting('clyvora.test.org_a')::uuid, 'employees:manage'
  ),
  'Member permissions retain departments:read and exclude org-wide employee reads and management'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.employees
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid),
  1::bigint,
  'A member can read only their own linked employee record in their organization'
);
SELECT extensions.is(
  (SELECT id FROM public.employees
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid),
  current_setting('clyvora.test.employee_a')::uuid,
  'The visible employee row for a member is strictly their own record'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.employees
   WHERE id = current_setting('clyvora.test.employee_b')::uuid),
  0::bigint,
  'A member cannot read another organizations employee record'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.employees (
      organization_id, employee_number, first_name, last_name
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid, 'MEMBER-INSERT', 'Unauthorized', 'Employee'
    )$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot insert employee records'
);
WITH updated AS (
  UPDATE public.employees
  SET first_name = 'Unauthorized update'
  WHERE id = current_setting('clyvora.test.employee_a')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'A member cannot update employee records'
);
WITH deleted AS (
  DELETE FROM public.employees
  WHERE id = current_setting('clyvora.test.employee_a')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted),
  0::bigint,
  'A member cannot delete employee records'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.departments
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid),
  1::bigint,
  'A member can read departments in their organization'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.departments (organization_id, name)
    VALUES (current_setting('clyvora.test.org_a')::uuid, 'Member Insert')$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot insert departments'
);
WITH updated AS (
  UPDATE public.departments SET name = 'Member update'
  WHERE id = current_setting('clyvora.test.department_a')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'A member cannot update departments'
);
WITH deleted AS (
  DELETE FROM public.departments
  WHERE id = current_setting('clyvora.test.department_a')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted),
  0::bigint,
  'A member cannot delete departments'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.projects
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid),
  1::bigint,
  'A member sees only projects to which they belong'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*) FROM public.project_memberships
    WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
      AND project_id = current_setting('clyvora.test.project_source')::uuid
  ),
  3::bigint,
  'A project member can read memberships for their assigned project'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.project_memberships
   WHERE project_id = current_setting('clyvora.test.project_destination')::uuid),
  0::bigint,
  'A project member cannot read memberships for an unassigned project'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.projects (organization_id, name)
    VALUES (current_setting('clyvora.test.org_a')::uuid, 'Member Project')$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot create projects'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.project_memberships (organization_id, project_id, user_id)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_destination')::uuid,
      current_setting('clyvora.test.member_a')::uuid
    )$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot add themselves to another project'
);
WITH updated AS (
  UPDATE public.project_memberships SET project_role = 'viewer'
  WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
    AND project_id = current_setting('clyvora.test.project_source')::uuid
    AND user_id = current_setting('clyvora.test.member_a')::uuid
  RETURNING user_id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'A member cannot alter project membership roles'
);
WITH deleted AS (
  DELETE FROM public.project_memberships
  WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
    AND project_id = current_setting('clyvora.test.project_source')::uuid
    AND user_id = current_setting('clyvora.test.member_a')::uuid
  RETURNING user_id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted),
  0::bigint,
  'A member cannot directly remove project memberships'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*) FROM public.tasks
    WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
      AND project_id = current_setting('clyvora.test.project_source')::uuid
  ),
  4::bigint,
  'A member can read tasks in their assigned project'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.tasks
   WHERE project_id = current_setting('clyvora.test.project_destination')::uuid),
  0::bigint,
  'A member cannot read tasks in an unassigned project'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.tasks (organization_id, project_id, title)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid, 'Member task'
    )$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot create tasks without task-management permission'
);
WITH updated AS (
  UPDATE public.tasks SET title = 'Member update'
  WHERE id = current_setting('clyvora.test.task_root')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'A member cannot update tasks without task-management permission'
);
WITH deleted AS (
  DELETE FROM public.tasks
  WHERE id = current_setting('clyvora.test.task_root')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted),
  0::bigint,
  'A member cannot delete tasks without task-management permission'
);
SELECT extensions.lives_ok(
  $$UPDATE public.tasks
    SET status = 'in_progress',
        description = 'Member progress update'
    WHERE id = current_setting('clyvora.test.task_assigned')::uuid$$,
  'A non-viewer member can update status and description on their assigned task'
);
SELECT extensions.throws_ok(
  $$UPDATE public.tasks
    SET status = 'cancelled'
    WHERE id = current_setting('clyvora.test.task_assigned')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot cancel their assigned task'
);
SELECT extensions.throws_ok(
  $$UPDATE public.tasks
    SET title = 'Tampered title'
    WHERE id = current_setting('clyvora.test.task_assigned')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot change the title of their assigned task'
);
SELECT extensions.throws_ok(
  $$UPDATE public.tasks
    SET priority = 'urgent'
    WHERE id = current_setting('clyvora.test.task_assigned')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot change the priority of their assigned task'
);
SELECT extensions.throws_ok(
  $$UPDATE public.tasks
    SET position = 99
    WHERE id = current_setting('clyvora.test.task_assigned')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot change the position of their assigned task'
);
SELECT extensions.throws_ok(
  $$UPDATE public.tasks
    SET due_at = pg_catalog.now() + interval '30 days'
    WHERE id = current_setting('clyvora.test.task_assigned')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot change the due date of their assigned task'
);
SELECT extensions.throws_ok(
  $$UPDATE public.tasks
    SET parent_task_id = current_setting('clyvora.test.task_root')::uuid
    WHERE id = current_setting('clyvora.test.task_assigned')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot change parent_task_id on their assigned task'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.organization_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid),
  3::bigint,
  'A member can read memberships in their own organization'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.profiles
   WHERE user_id = current_setting('clyvora.test.owner_b')::uuid),
  0::bigint,
  'A member cannot read a profile outside their organizations'
);
UPDATE public.profiles
SET display_name = 'Updated member profile',
    updated_at = '2000-01-01 00:00:00+00'
WHERE user_id = current_setting('clyvora.test.member_a')::uuid;
SELECT extensions.is(
  (SELECT updated_at FROM public.profiles
   WHERE user_id = current_setting('clyvora.test.member_a')::uuid),
  pg_catalog.transaction_timestamp(),
  'The profile updated-at trigger overwrites a caller-supplied timestamp'
);
WITH updated AS (
  UPDATE public.profiles SET display_name = 'Unauthorized profile update'
  WHERE user_id = current_setting('clyvora.test.owner_a')::uuid
  RETURNING user_id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'A member cannot update another users profile'
);
SELECT extensions.ok(
  NOT public.has_organization_permission(
    current_setting('clyvora.test.org_a')::uuid, 'memberships:manage'
  ),
  'A member cannot manage organization memberships'
);
SELECT extensions.throws_ok(
  $$SELECT public.reassign_task(
      current_setting('clyvora.test.task_standalone')::uuid,
      current_setting('clyvora.test.project_destination')::uuid
    )$$,
  '42501'::char(5),
  'Task not found or project transfer is not authorized',
  'A member cannot transfer a project task'
);

RESET ROLE;
DO $admin_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.admin_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$admin_claims$;
SET LOCAL ROLE authenticated;

SELECT extensions.ok(
  public.has_organization_permission(
    current_setting('clyvora.test.org_a')::uuid, 'employees:manage'
  )
  AND public.has_organization_permission(
    current_setting('clyvora.test.org_a')::uuid, 'projects:manage'
  )
  AND public.has_organization_permission(
    current_setting('clyvora.test.org_a')::uuid, 'tasks:manage'
  )
  AND public.has_organization_permission(
    current_setting('clyvora.test.org_a')::uuid, 'organization:manage'
  )
  AND NOT public.has_organization_permission(
    current_setting('clyvora.test.org_a')::uuid, 'memberships:manage'
  ),
  'Admin can manage operations and organization settings but not memberships'
);
SELECT extensions.lives_ok(
  $$INSERT INTO public.tasks (
      organization_id, project_id, parent_task_id, title
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_root')::uuid,
      'Authenticated manager subtask'
    )$$,
  'An authenticated manager can create a valid subtask through its trigger'
);
SELECT extensions.is(
  public.reassign_task(
    current_setting('clyvora.test.task_standalone')::uuid,
    current_setting('clyvora.test.project_destination')::uuid
  ),
  current_setting('clyvora.test.task_standalone')::uuid,
  'An admin can transfer a standalone task within the tenant'
);
SELECT extensions.is(
  (SELECT project_id FROM public.tasks
   WHERE id = current_setting('clyvora.test.task_standalone')::uuid),
  current_setting('clyvora.test.project_destination')::uuid,
  'The authorized transfer updates the task project'
);
SELECT extensions.throws_ok(
  $$SELECT public.reassign_task(
      current_setting('clyvora.test.task_assigned')::uuid,
      current_setting('clyvora.test.project_destination')::uuid
    )$$,
  '23503'::char(5),
  'The task assignee must belong to the destination project',
  'Transfer rejects an assignee who is not a destination project member'
);
SELECT extensions.throws_ok(
  $$SELECT public.reassign_task(
      current_setting('clyvora.test.task_root')::uuid,
      current_setting('clyvora.test.project_destination')::uuid
    )$$,
  '22023'::char(5),
  'Only standalone tasks can be transferred between projects',
  'Transfer rejects a task with subtasks'
);
SELECT extensions.throws_ok(
  $$SELECT public.reassign_task(
      current_setting('clyvora.test.task_child')::uuid,
      current_setting('clyvora.test.project_destination')::uuid
    )$$,
  '22023'::char(5),
  'Only standalone tasks can be transferred between projects',
  'Transfer rejects a subtask with a parent'
);
SELECT extensions.throws_ok(
  $$SELECT public.reassign_task(
      current_setting('clyvora.test.task_assigned')::uuid,
      current_setting('clyvora.test.project_b')::uuid
    )$$,
  '42501'::char(5),
  'Destination project is unavailable for this organization',
  'Transfer cannot move a task to another organization'
);
SELECT extensions.throws_ok(
  $$UPDATE public.tasks
    SET project_id = current_setting('clyvora.test.project_destination')::uuid
    WHERE id = current_setting('clyvora.test.task_assigned')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'Clients cannot bypass the transfer RPC with a direct project_id update'
);
SELECT extensions.throws_ok(
  $$UPDATE public.organization_memberships
    SET role_id = (
      SELECT id FROM public.organization_roles
      WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
        AND role_key = 'owner'
    )
    WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
      AND user_id = current_setting('clyvora.test.member_a')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'An admin cannot promote a member by changing its role'
);
WITH updated AS (
  UPDATE public.organizations SET name = 'Admin can update organization settings'
  WHERE id = current_setting('clyvora.test.org_a')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  1::bigint,
  'An admin can update organization settings'
);
UPDATE public.employees
SET first_name = 'Admin Updated'
WHERE id = current_setting('clyvora.test.employee_a')::uuid;
SELECT extensions.is(
  (SELECT first_name FROM public.employees
   WHERE id = current_setting('clyvora.test.employee_a')::uuid),
  'Admin Updated'::text,
  'An admin can manage employee records in their organization'
);

RESET ROLE;
DO $owner_b_claims_again$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_b');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_b_claims_again$;
SET LOCAL ROLE authenticated;

SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.organizations
   WHERE id = current_setting('clyvora.test.org_a')::uuid),
  0::bigint,
  'A second organizations owner cannot read the first organization'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.departments
   WHERE id = current_setting('clyvora.test.department_a')::uuid),
  0::bigint,
  'A second organizations owner cannot read the first department'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.employees
   WHERE id = current_setting('clyvora.test.employee_a')::uuid),
  0::bigint,
  'A second organizations owner cannot read the first employee'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.projects
   WHERE id = current_setting('clyvora.test.project_source')::uuid),
  0::bigint,
  'A second organizations owner cannot read the first project'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.project_memberships
   WHERE project_id = current_setting('clyvora.test.project_source')::uuid),
  0::bigint,
  'A second organizations owner cannot read first-tenant project memberships'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.tasks
   WHERE id = current_setting('clyvora.test.task_root')::uuid),
  0::bigint,
  'A second organizations owner cannot read the first organizations task'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.employees (
      organization_id, employee_number, first_name, last_name
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid, 'CROSS-TENANT', 'Unauthorized', 'Employee'
    )$$,
  '42501'::char(5),
  NULL::text,
  'A second organizations owner cannot insert an employee into the first organization'
);
WITH updated AS (
  UPDATE public.tasks SET title = 'Unauthorized cross-tenant update'
  WHERE id = current_setting('clyvora.test.task_root')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'A second organizations owner cannot update the first organizations task'
);
WITH deleted AS (
  DELETE FROM public.tasks
  WHERE id = current_setting('clyvora.test.task_root')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted),
  0::bigint,
  'A second organizations owner cannot delete the first organizations task'
);
SELECT extensions.throws_ok(
  $$SELECT public.reassign_task(
      current_setting('clyvora.test.task_assigned')::uuid,
      current_setting('clyvora.test.project_b')::uuid
    )$$,
  '42501'::char(5),
  'Task not found or project transfer is not authorized',
  'A user cannot transfer another organizations task'
);

RESET ROLE;
SELECT extensions.lives_ok(
  $$INSERT INTO public.tasks (organization_id, project_id, parent_task_id, title)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_child')::uuid,
      'Valid grandchild'
    )$$,
  'A valid nested subtask can be created'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.tasks (
      id, organization_id, project_id, parent_task_id, title
    )
    SELECT id, organization_id, project_id, id, 'Self-parent'
    FROM public.tasks
    WHERE id = current_setting('clyvora.test.task_root')::uuid$$,
  '23514'::char(5),
  'A task cannot be its own parent',
  'A task cannot be its own parent'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.tasks (organization_id, project_id, parent_task_id, title)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_b')::uuid,
      'Cross-tenant parent'
    )$$,
  '23503'::char(5),
  'Parent task must belong to the same organization and project',
  'A task cannot reference a parent from another organization'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.tasks (organization_id, project_id, parent_task_id, title)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_destination_parent')::uuid,
      'Cross-project parent'
    )$$,
  '23503'::char(5),
  'Parent task must belong to the same organization and project',
  'A task cannot reference a parent from another project'
);
SELECT extensions.throws_ok(
  $$UPDATE public.tasks
    SET parent_task_id = current_setting('clyvora.test.task_child')::uuid
    WHERE id = current_setting('clyvora.test.task_root')::uuid$$,
  '23514'::char(5),
  'Task hierarchy cannot contain a cycle',
  'Indirect task-parent cycles are rejected'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.tasks (organization_id, project_id, title)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_b')::uuid,
      'Cross-tenant project'
    )$$,
  '23503'::char(5),
  NULL::text,
  'A task cannot reference a project from another organization'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.orphan')::uuid,
      (SELECT id FROM public.organization_roles
       WHERE organization_id = current_setting('clyvora.test.org_b')::uuid
         AND role_key = 'admin')
    )$$,
  '23503'::char(5),
  NULL::text,
  'Membership role foreign keys cannot cross organizations'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
    SELECT current_setting('clyvora.test.org_a')::uuid, id, 'organization:manage'
    FROM public.organization_roles
    WHERE organization_id = current_setting('clyvora.test.org_b')::uuid
      AND role_key = 'admin'$$,
  '23503'::char(5),
  NULL::text,
  'Role permission foreign keys cannot cross organizations'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.employees (
      organization_id, employee_number, user_id, department_id, first_name, last_name
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid, 'CROSS-USER',
      current_setting('clyvora.test.owner_b')::uuid,
      current_setting('clyvora.test.department_a')::uuid, 'Cross', 'User'
    )$$,
  '23503'::char(5),
  NULL::text,
  'An employee cannot reference a membership from another organization'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.employees (
      organization_id, employee_number, department_id, first_name, last_name
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid, 'CROSS-DEPARTMENT',
      current_setting('clyvora.test.department_b')::uuid, 'Cross', 'Department'
    )$$,
  '23503'::char(5),
  NULL::text,
  'An employee cannot reference a department from another organization'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.employees (
      organization_id, employee_number, manager_employee_id, first_name, last_name
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid, 'CROSS-MANAGER',
      current_setting('clyvora.test.employee_b')::uuid, 'Cross', 'Manager'
    )$$,
  '23503'::char(5),
  NULL::text,
  'An employee manager must belong to the same organization'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.projects (organization_id, name, lead_employee_id)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      'Cross-tenant lead',
      current_setting('clyvora.test.employee_b')::uuid
    )$$,
  '23503'::char(5),
  NULL::text,
  'A project lead must belong to the same organization'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.project_memberships (organization_id, project_id, user_id)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_b')::uuid,
      current_setting('clyvora.test.owner_a')::uuid
    )$$,
  '23503'::char(5),
  NULL::text,
  'Project and organization identifiers must belong to the same tenant'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.project_memberships (organization_id, project_id, user_id)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.owner_b')::uuid
    )$$,
  '23503'::char(5),
  NULL::text,
  'Project membership requires an organization membership in the same tenant'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.tasks (organization_id, project_id, assignee_user_id, title)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.owner_b')::uuid,
      'Cross-tenant assignee'
    )$$,
  '23503'::char(5),
  NULL::text,
  'Task assignees must belong to the same project and organization'
);

RESET ROLE;
DO $owner_a_viewer_setup_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_a_viewer_setup_claims$;
SET LOCAL ROLE authenticated;
UPDATE public.project_memberships
SET project_role = 'viewer'
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND project_id = current_setting('clyvora.test.project_source')::uuid
  AND user_id = current_setting('clyvora.test.member_a')::uuid;
RESET ROLE;
DO $member_viewer_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.member_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$member_viewer_claims$;
SET LOCAL ROLE authenticated;
WITH updated AS (
  UPDATE public.tasks SET title = 'Viewer cannot update assigned task'
  WHERE id = current_setting('clyvora.test.task_assigned')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'A Viewer cannot modify a task even when it is assigned to them'
);
RESET ROLE;
DO $owner_a_viewer_restore_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_a_viewer_restore_claims$;
SET LOCAL ROLE authenticated;
UPDATE public.project_memberships
SET project_role = 'contributor'
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND project_id = current_setting('clyvora.test.project_source')::uuid
  AND user_id = current_setting('clyvora.test.member_a')::uuid;

RESET ROLE;
DO $member_self_escalation_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.member_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$member_self_escalation_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.set_organization_member_role(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.member_a')::uuid,
      'admin'
    )$$,
  '42501'::char(5),
  NULL::text,
  'An employee cannot promote their own organization role'
);

RESET ROLE;
DO $owner_a_phase6_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_a_phase6_claims$;
SET LOCAL ROLE authenticated;

SELECT extensions.ok(
  (SELECT pg_catalog.count(*) = 0
   FROM public.project_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND project_id = current_setting('clyvora.test.project_source')::uuid
     AND project_role IN ('owner', 'manager')),
  'Legacy lead_employee_id and lead memberships do not grant new project roles'
);
SELECT extensions.lives_ok(
  $$SELECT public.set_organization_member_role(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.member_a')::uuid,
      'manager'
    )$$,
  'An organization owner can assign the Manager role to another member'
);
SELECT extensions.lives_ok(
  $$INSERT INTO public.department_management_assignments (
      organization_id, department_id, user_id, assigned_by
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.department_a')::uuid,
      current_setting('clyvora.test.member_a')::uuid,
      current_setting('clyvora.test.owner_a')::uuid
    )$$,
  'An organization owner can scope a Manager to a department'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.department_management_assignments (
      organization_id, department_id, user_id, assigned_by
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.department_a')::uuid,
      current_setting('clyvora.test.admin_a')::uuid,
      current_setting('clyvora.test.owner_a')::uuid
    )$$,
  '42501'::char(5),
  NULL::text,
  'A non-Manager cannot receive a department-manager assignment'
);

RESET ROLE;
DO $owner_b_assignment_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_b');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_b_assignment_claims$;
SET LOCAL ROLE authenticated;
WITH deleted AS (
  DELETE FROM public.department_management_assignments
  WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
    AND department_id = current_setting('clyvora.test.department_a')::uuid
    AND user_id = current_setting('clyvora.test.member_a')::uuid
  RETURNING user_id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted),
  0::bigint,
  'Another organization owner cannot remove the department assignment'
);
RESET ROLE;
DO $owner_a_assignment_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_a_assignment_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.department_management_assignments
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND department_id = current_setting('clyvora.test.department_a')::uuid
     AND user_id = current_setting('clyvora.test.member_a')::uuid),
  1::bigint,
  'The department assignment remains after a cross-organization delete attempt'
);
RESET ROLE;
DO $orphan_assignment_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.orphan');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$orphan_assignment_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$INSERT INTO public.department_management_assignments (
      organization_id, department_id, user_id, assigned_by
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.department_a')::uuid,
      current_setting('clyvora.test.member_a')::uuid,
      current_setting('clyvora.test.orphan')::uuid
    )$$,
  '42501'::char(5),
  NULL::text,
  'A non-member cannot assign a Manager to a department'
);
RESET ROLE;
DO $manager_phase6_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.member_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$manager_phase6_claims$;
SET LOCAL ROLE authenticated;
WITH deleted AS (
  DELETE FROM public.department_management_assignments
  WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
    AND department_id = current_setting('clyvora.test.department_a')::uuid
    AND user_id = current_setting('clyvora.test.member_a')::uuid
  RETURNING user_id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted),
  0::bigint,
  'An assigned Manager cannot remove their own department assignment'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.department_management_assignments
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND department_id = current_setting('clyvora.test.department_a')::uuid
     AND user_id = current_setting('clyvora.test.member_a')::uuid),
  1::bigint,
  'The assigned Manager can read but cannot change their assignment'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.departments
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid),
  1::bigint,
  'A Manager can read departments assigned to them'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.departments
   WHERE organization_id = current_setting('clyvora.test.org_b')::uuid),
  0::bigint,
  'A department Manager cannot read another organization'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.project_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND project_id = current_setting('clyvora.test.project_destination')::uuid),
  0::bigint,
  'Department-scoped Managers cannot inspect unassigned legacy project memberships'
);
DO $create_assigned_project$
DECLARE
  v_project_id uuid;
BEGIN
  v_project_id := public.create_project(
    current_setting('clyvora.test.org_a')::uuid,
    'Phase 6 scoped project',
    'Created by the department-scoped Manager',
    'active',
    'high',
    current_setting('clyvora.test.department_a')::uuid,
    DATE '2026-01-01',
    DATE '2026-12-31',
    current_setting('clyvora.test.member_a')::uuid
  );
  PERFORM set_config('clyvora.test.project_phase6', v_project_id::text, true);
END;
$create_assigned_project$;
SELECT extensions.is(
  (SELECT project_role
   FROM public.project_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND project_id = current_setting('clyvora.test.project_phase6')::uuid
     AND user_id = current_setting('clyvora.test.member_a')::uuid),
  'owner'::text,
  'A project creator is atomically assigned the project-owner role'
);
SELECT extensions.throws_ok(
  $$SELECT public.create_project(
      current_setting('clyvora.test.org_a')::uuid,
      'Invalid date range',
      NULL,
      'planned',
      'normal',
      current_setting('clyvora.test.department_a')::uuid,
      DATE '2026-12-31',
      DATE '2026-01-01',
      NULL
    )$$,
  '22023'::char(5),
  NULL::text,
  'Project creation rejects deadlines before start dates'
);
SELECT extensions.throws_ok(
  $$SELECT public.create_project(
      current_setting('clyvora.test.org_a')::uuid,
      'Cross-tenant department',
      NULL,
      'planned',
      'normal',
      current_setting('clyvora.test.department_b')::uuid,
      NULL,
      NULL,
      NULL
    )$$,
  '42501'::char(5),
  NULL::text,
  'A department Manager cannot create a project outside their assigned department'
);
SELECT extensions.lives_ok(
  $$SELECT public.set_project_manager(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_phase6')::uuid,
      current_setting('clyvora.test.owner_a')::uuid
    )$$,
  'A project owner can assign a project manager without changing organization roles'
);
SELECT extensions.is(
  (SELECT project_role
   FROM public.project_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND project_id = current_setting('clyvora.test.project_phase6')::uuid
     AND user_id = current_setting('clyvora.test.owner_a')::uuid),
  'manager'::text,
  'Project manager assignment is stored separately from organization roles'
);
SELECT extensions.lives_ok(
  $$INSERT INTO public.project_memberships (
      organization_id, project_id, user_id, project_role
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_phase6')::uuid,
      current_setting('clyvora.test.admin_a')::uuid,
      'contributor'
    )$$,
  'A project owner can add an organization member as a contributor'
);
SELECT extensions.is(
  (SELECT project_role
   FROM public.project_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND project_id = current_setting('clyvora.test.project_phase6')::uuid
     AND user_id = current_setting('clyvora.test.admin_a')::uuid),
  'contributor'::text,
  'A project contributor assignment is persisted independently of organization role'
);
WITH deleted AS (
  DELETE FROM public.project_memberships
  WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
    AND project_id = current_setting('clyvora.test.project_phase6')::uuid
    AND user_id = current_setting('clyvora.test.admin_a')::uuid
  RETURNING user_id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted),
  1::bigint,
  'A project owner can remove a project contributor'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.project_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND project_id = current_setting('clyvora.test.project_phase6')::uuid
     AND user_id = current_setting('clyvora.test.admin_a')::uuid),
  0::bigint,
  'Removed project contributor membership is no longer visible'
);
SELECT extensions.ok(
  NOT public.can_manage_project_membership(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_phase6')::uuid,
    current_setting('clyvora.test.admin_a')::uuid,
    NULL,
    'team_leader'
  ),
  'A project owner cannot assign Team Leader project permissions to a different organization role'
);
DO $create_progress_tasks$
DECLARE
  v_org_id uuid := current_setting('clyvora.test.org_a')::uuid;
  v_project_id uuid := current_setting('clyvora.test.project_phase6')::uuid;
  v_root_id uuid;
BEGIN
  INSERT INTO public.tasks (organization_id, project_id, title, status)
  VALUES (v_org_id, v_project_id, 'Parent excluded from progress', 'todo')
  RETURNING id INTO v_root_id;
  INSERT INTO public.tasks (
    organization_id, project_id, parent_task_id, title, status
  )
  VALUES (v_org_id, v_project_id, v_root_id, 'Completed leaf', 'done');
  INSERT INTO public.tasks (organization_id, project_id, title, status)
  VALUES
    (v_org_id, v_project_id, 'Cancelled leaf excluded', 'cancelled'),
    (v_org_id, v_project_id, 'Open leaf', 'todo');
END;
$create_progress_tasks$;
SELECT extensions.is(
  (SELECT total_tasks
   FROM public.get_project_progress(current_setting('clyvora.test.org_a')::uuid)
   WHERE project_id = current_setting('clyvora.test.project_phase6')::uuid),
  2::bigint,
  'Progress counts non-cancelled leaf tasks and excludes their parent'
);
SELECT extensions.is(
  (SELECT completed_tasks
   FROM public.get_project_progress(current_setting('clyvora.test.org_a')::uuid)
   WHERE project_id = current_setting('clyvora.test.project_phase6')::uuid),
  1::bigint,
  'Progress counts only completed eligible leaf tasks'
);
SELECT extensions.is(
  (SELECT progress
   FROM public.get_project_progress(current_setting('clyvora.test.org_a')::uuid)
   WHERE project_id = current_setting('clyvora.test.project_phase6')::uuid),
  50,
  'Shared project progress uses the completed eligible-task ratio'
);
SELECT extensions.throws_ok(
  $$SELECT public.set_organization_member_role(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.owner_a')::uuid,
      'admin'
    )$$,
  '42501'::char(5),
  NULL::text,
  'A Project Manager cannot change organization membership roles'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.project_memberships (
      organization_id, project_id, user_id, project_role
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_phase6')::uuid,
      current_setting('clyvora.test.admin_a')::uuid,
      'owner'
    )$$,
  '42501'::char(5),
  NULL::text,
  'A Project Manager cannot promote another project member to owner'
);

RESET ROLE;
DO $owner_assign_team_leader_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_assign_team_leader_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$SELECT public.set_organization_member_role(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.admin_a')::uuid,
      'team_leader'
    )$$,
  'An organization owner can assign the Team Leader organization role'
);
INSERT INTO public.project_memberships (
  organization_id, project_id, user_id, project_role
)
VALUES (
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.project_phase6')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'team_leader'
);

RESET ROLE;
DO $team_leader_phase6_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.admin_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$team_leader_phase6_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$INSERT INTO public.tasks (
      organization_id, project_id, title, status
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_phase6')::uuid,
      'Team Leader managed task',
      'todo'
    )$$,
  'A Team Leader assigned to a project can manage its tasks'
);
WITH updated AS (
  UPDATE public.projects SET name = 'Team Leader cannot edit project metadata'
  WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
    AND id = current_setting('clyvora.test.project_phase6')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'A Team Leader cannot edit project metadata without project-manager authority'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.project_memberships (
      organization_id, project_id, user_id, project_role
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_phase6')::uuid,
      current_setting('clyvora.test.admin_a')::uuid,
      'owner'
    )$$,
  '42501'::char(5),
  NULL::text,
  'A Team Leader cannot promote themselves to project owner'
);
SELECT extensions.throws_ok(
  $$SELECT public.set_project_owner(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_phase6')::uuid,
      current_setting('clyvora.test.admin_a')::uuid
    )$$,
  '42501'::char(5),
  NULL::text,
  'A Team Leader cannot transfer project ownership'
);

RESET ROLE;
DO $owner_a_remove_assignment_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_a_remove_assignment_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$SELECT public.set_project_owner(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_phase6')::uuid,
      current_setting('clyvora.test.admin_a')::uuid
    )$$,
  'An organization owner can transfer project ownership'
);
SELECT extensions.is(
  (SELECT project_role
   FROM public.project_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND project_id = current_setting('clyvora.test.project_phase6')::uuid
     AND user_id = current_setting('clyvora.test.member_a')::uuid),
  'contributor'::text,
  'The previous project owner membership is demoted to contributor after transfer'
);
SELECT extensions.is(
  (SELECT project_role
   FROM public.project_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND project_id = current_setting('clyvora.test.project_phase6')::uuid
     AND user_id = current_setting('clyvora.test.admin_a')::uuid),
  'owner'::text,
  'The new project owner membership receives the owner role'
);
SELECT extensions.throws_ok(
  $$SELECT public.set_project_owner(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_phase6')::uuid,
      current_setting('clyvora.test.owner_b')::uuid
    )$$,
  '42501'::char(5),
  NULL::text,
  'Project ownership cannot be transferred to a member of another organization'
);
WITH deleted AS (
  DELETE FROM public.department_management_assignments
  WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
    AND department_id = current_setting('clyvora.test.department_a')::uuid
    AND user_id = current_setting('clyvora.test.member_a')::uuid
  RETURNING user_id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted),
  1::bigint,
  'The organization owner can remove the department Manager assignment'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.department_management_assignments
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND department_id = current_setting('clyvora.test.department_a')::uuid
     AND user_id = current_setting('clyvora.test.member_a')::uuid),
  0::bigint,
  'The Manager assignment is removed from the organization scope'
);

SELECT extensions.lives_ok(
  $$SELECT public.set_organization_member_role(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.member_a')::uuid,
      'manager'
    )$$,
  'Re-assign Manager role before testing demotion cleanup'
);
INSERT INTO public.department_management_assignments (
  organization_id, department_id, user_id, assigned_by
)
VALUES (
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.department_a')::uuid,
  current_setting('clyvora.test.member_a')::uuid,
  current_setting('clyvora.test.owner_a')::uuid
);
SELECT extensions.lives_ok(
  $$SELECT public.set_organization_member_role(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.member_a')::uuid,
      'member'
    )$$,
  'Owner can demote a Manager to member'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM public.department_management_assignments
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND user_id = current_setting('clyvora.test.member_a')::uuid),
  0::bigint,
  'Demoting a Manager automatically removes department management assignments'
);
SELECT extensions.is(
  (SELECT project_role FROM public.project_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND project_id = current_setting('clyvora.test.project_phase6')::uuid
     AND user_id = current_setting('clyvora.test.member_a')::uuid),
  'contributor'::text,
  'Demoting an organization member preserves their project role'
);
SELECT extensions.lives_ok(
  $$SELECT public.set_organization_member_role(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.admin_a')::uuid,
      'team_leader'
    )$$,
  'Assign team_leader org role before testing project_role preservation'
);
UPDATE public.project_memberships
SET project_role = 'team_leader'
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND project_id = current_setting('clyvora.test.project_source')::uuid
  AND user_id = current_setting('clyvora.test.admin_a')::uuid;
SELECT extensions.lives_ok(
  $$SELECT public.set_organization_member_role(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.admin_a')::uuid,
      'member'
    )$$,
  'Owner can demote a Team Leader to member'
);
SELECT extensions.is(
  (SELECT project_role FROM public.project_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND project_id = current_setting('clyvora.test.project_source')::uuid
     AND user_id = current_setting('clyvora.test.admin_a')::uuid),
  'team_leader'::text,
  'Demoting a Team Leader preserves independent project_role including team_leader'
);
SELECT extensions.lives_ok(
  $$SELECT public.set_organization_member_role(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.admin_a')::uuid,
      'admin'
    )$$,
  'Restore admin role on admin_a for subsequent tests'
);

SELECT extensions.ok(
  (SELECT relrowsecurity
   FROM pg_catalog.pg_class
   WHERE oid = 'public.organization_invitations'::pg_catalog.regclass),
  'Organization invitations have row-level security enabled'
);
SELECT extensions.ok(
  NOT pg_catalog.has_table_privilege(
    'authenticated', 'public.organization_invitations', 'INSERT'
  )
  AND NOT pg_catalog.has_table_privilege(
    'authenticated', 'public.organization_invitations', 'UPDATE'
  )
  AND NOT pg_catalog.has_table_privilege(
    'authenticated', 'public.organization_invitations', 'DELETE'
  )
  AND NOT pg_catalog.has_column_privilege(
    'authenticated', 'public.organization_invitations', 'token_hash', 'SELECT'
  ),
  'Authenticated clients cannot write invitation rows or read token hashes'
);
SELECT extensions.ok(
  NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.create_organization_invitation(uuid, text, text, text, uuid)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.mark_organization_invitation_existing_account(uuid, uuid)',
    'EXECUTE'
  )
  AND pg_catalog.has_function_privilege(
    'service_role',
    'public.create_organization_invitation(uuid, text, text, text, uuid)',
    'EXECUTE'
  )
  AND pg_catalog.has_function_privilege(
    'service_role',
    'public.mark_organization_invitation_existing_account(uuid, uuid)',
    'EXECUTE'
  )
  AND pg_catalog.has_function_privilege(
    'authenticated',
    'public.revoke_organization_invitation(uuid, uuid)',
    'EXECUTE'
  )
  AND pg_catalog.has_function_privilege(
    'authenticated',
    'public.get_organization_invitation(text)',
    'EXECUTE'
  )
  AND pg_catalog.has_function_privilege(
    'authenticated',
    'public.accept_organization_invitation(text)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'anon',
    'public.create_organization_invitation(uuid, text, text, text, uuid)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'anon',
    'public.mark_organization_invitation_existing_account(uuid, uuid)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'anon',
    'public.revoke_organization_invitation(uuid, uuid)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'anon',
    'public.get_organization_invitation(text)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'anon',
    'public.accept_organization_invitation(text)',
    'EXECUTE'
  ),
  'Invitation creation and existing-account helpers are restricted to service_role while inspection, acceptance, and revocation remain authenticated-only'
);

SELECT pg_catalog.set_config(
  'clyvora.test.invitation_token',
  pg_catalog.repeat('a', 64),
  true
);
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config(
  'clyvora.test.invitation_id',
  (
    SELECT invitation.invitation_id::text
    FROM public.create_organization_invitation(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.orphan_email'),
      'member',
      pg_catalog.encode(
        extensions.digest(
          pg_catalog.convert_to(
            current_setting('clyvora.test.invitation_token'), 'UTF8'
          ),
          'sha256'
        ),
        'hex'
      ),
      current_setting('clyvora.test.owner_a')::uuid
    ) AS invitation
  ),
  true
);
RESET ROLE;
DO $owner_a_read_invite_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_a_read_invite_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_invitations
   WHERE id = current_setting('clyvora.test.invitation_id')::uuid
     AND status = 'pending'),
  1::bigint,
  'The organization owner can create a pending invitation for a non-member'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND user_id = current_setting('clyvora.test.orphan')::uuid),
  0::bigint,
  'Creating an invitation does not grant organization membership before acceptance'
);

RESET ROLE;
SET LOCAL ROLE service_role;
SELECT extensions.throws_ok(
  $$SELECT * FROM public.create_organization_invitation(
      current_setting('clyvora.test.org_a')::uuid,
      'blocked-owner@example.test',
      'owner',
      pg_catalog.repeat('c', 64),
      current_setting('clyvora.test.owner_a')::uuid
    )$$,
  '22023'::char(5),
  NULL::text,
  'An organization owner cannot invite a new Owner role'
);
SELECT extensions.throws_ok(
  $$SELECT * FROM public.create_organization_invitation(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.owner_a_email'),
      'member',
      pg_catalog.repeat('d', 64),
      current_setting('clyvora.test.owner_a')::uuid
    )$$,
  '23505'::char(5),
  NULL::text,
  'An organization member cannot receive a duplicate invitation'
);

SELECT extensions.throws_ok(
  $$SELECT * FROM public.create_organization_invitation(
      current_setting('clyvora.test.org_a')::uuid,
      'admin-cannot-invite@example.test',
      'member',
      pg_catalog.repeat('e', 64),
      current_setting('clyvora.test.admin_a')::uuid
    )$$,
  '42501'::char(5),
  NULL::text,
  'An organization Admin cannot invite members without membership-management permission'
);

RESET ROLE;
DO $wrong_invitation_account_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.member_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$wrong_invitation_account_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT * FROM public.get_organization_invitation(
      current_setting('clyvora.test.invitation_token')
    )$$,
  '42501'::char(5),
  NULL::text,
  'An account other than the invited email cannot inspect an invitation'
);
SELECT extensions.throws_ok(
  $$SELECT public.accept_organization_invitation(
      current_setting('clyvora.test.invitation_token')
    )$$,
  '42501'::char(5),
  NULL::text,
  'An account other than the invited email cannot accept an invitation'
);

RESET ROLE;
DO $orphan_invitation_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.orphan');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$orphan_invitation_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (SELECT invited_email
   FROM public.get_organization_invitation(
     current_setting('clyvora.test.invitation_token')
   )),
  current_setting('clyvora.test.orphan_email'),
  'The intended account can inspect its invitation'
);
SELECT extensions.is(
  (SELECT requires_password_setup
   FROM public.get_organization_invitation(
     current_setting('clyvora.test.invitation_token')
   )),
  false,
  'An existing authenticated account is not forced to reset its password'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_invitations
   WHERE id = current_setting('clyvora.test.invitation_id')::uuid),
  0::bigint,
  'An invitee cannot read invitation records directly'
);
SELECT extensions.is(
  public.accept_organization_invitation(
    current_setting('clyvora.test.invitation_token')
  ),
  current_setting('clyvora.test.org_a')::uuid,
  'The invited account can accept into the correct organization'
);
SELECT extensions.is(
  (SELECT role.role_key
   FROM public.organization_memberships AS membership
   JOIN public.organization_roles AS role
     ON role.organization_id = membership.organization_id
    AND role.id = membership.role_id
   WHERE membership.organization_id = current_setting('clyvora.test.org_a')::uuid
     AND membership.user_id = current_setting('clyvora.test.orphan')::uuid),
  'member'::text,
  'Invitation acceptance grants only the role selected by the owner'
);
SELECT extensions.throws_ok(
  $$SELECT public.accept_organization_invitation(
      current_setting('clyvora.test.invitation_token')
    )$$,
  '42501'::char(5),
  NULL::text,
  'An accepted invitation cannot be replayed'
);

-- ── OAuth / password-setup account-state tests ───────────────────────────────
-- These four blocks exercise the corrected requires_password_setup logic from
-- migration 20261210120300. All four account states must behave correctly:
--   1. New invitee       (no row in auth.users)                     → true
--   2. Password account  (encrypted_password <> '')                  → false
--   3. OAuth account     (non-email identity, no password)           → false  ← was broken
--   4. Email stub        (email identity only, encrypted_password='')→ true

-- State 3 — OAuth account (the previously failing case).
-- The orphan user already has a Google identity row (inserted after $create_users$).
-- Its invitation was just accepted above; create a fresh one to test the flag value
-- at creation time for a *different* OAuth user so we do not reuse the accepted token.
RESET ROLE;
DO $oauth_account_setup$
DECLARE
  v_oauth_user uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  -- Insert an OAuth user: no encrypted_password, confirmed email, Google identity.
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES (
    v_oauth_user, 'authenticated', 'authenticated',
    'oauth-invite@example.test', '',
    v_now,
    '{"provider":"google","providers":["google"]}'::jsonb,
    '{}'::jsonb,
    v_now, v_now
  );
  INSERT INTO auth.identities (
    id, user_id, provider_id, provider, identity_data,
    created_at, updated_at, last_sign_in_at
  )
  VALUES (
    gen_random_uuid(),
    v_oauth_user,
    'google|oauth-invite',
    'google',
    pg_catalog.jsonb_build_object(
      'sub',   'google|oauth-invite',
      'email', 'oauth-invite@example.test'
    ),
    v_now, v_now, v_now
  );
  PERFORM set_config('clyvora.test.oauth_user', v_oauth_user::text, true);
END;
$oauth_account_setup$;

-- State 2 — Password-based existing account.
DO $password_account_setup$
DECLARE
  v_pw_user uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES (
    v_pw_user, 'authenticated', 'authenticated',
    'pw-invite@example.test', 'stored-password-hash',
    v_now,
    '{"provider":"email","providers":["email"]}'::jsonb,
    '{}'::jsonb,
    v_now, v_now
  );
  PERFORM set_config('clyvora.test.pw_user', v_pw_user::text, true);
END;
$password_account_setup$;

-- State 4 — Email-only stub (simulates inviteUserByEmail stub, no OAuth identity).
DO $stub_account_setup$
DECLARE
  v_stub2_user uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES (
    v_stub2_user, 'authenticated', 'authenticated',
    'stub2-invite@example.test', '',
    v_now,
    '{"provider":"email","providers":["email"]}'::jsonb,
    '{}'::jsonb,
    v_now, v_now
  );
  PERFORM set_config('clyvora.test.stub2_user', v_stub2_user::text, true);
END;
$stub_account_setup$;

SET LOCAL ROLE service_role;

-- State 1: New invitee — no auth.users row exists at invitation time.
-- create_organization_invitation returns (invitation_id, invitation_expires_at).
-- requires_password_setup is written to the table row; read it back using the
-- returned invitation_id. These assertions run as service_role, which can read
-- all columns including requires_password_setup (excluded from authenticated grants).
SELECT pg_catalog.set_config(
  'clyvora.test.acct_state_new_token',
  pg_catalog.repeat('n', 64),
  true
);
SELECT pg_catalog.set_config(
  'clyvora.test.acct_state_new_id',
  (SELECT invitation.invitation_id::text
   FROM public.create_organization_invitation(
     current_setting('clyvora.test.org_a')::uuid,
     'brand-new-invitee@example.test',
     'member',
     pg_catalog.encode(
       extensions.digest(
         pg_catalog.convert_to(
           current_setting('clyvora.test.acct_state_new_token'), 'UTF8'
         ),
         'sha256'
       ),
       'hex'
     ),
     current_setting('clyvora.test.owner_a')::uuid
   ) AS invitation),
  true
);
SELECT extensions.is(
  (SELECT requires_password_setup
   FROM public.organization_invitations
   WHERE id = current_setting('clyvora.test.acct_state_new_id')::uuid),
  true,
  'State 1: a brand-new invitee with no auth.users row requires password setup'
);

-- State 2: Existing password account.
SELECT pg_catalog.set_config(
  'clyvora.test.acct_state_pw_token',
  pg_catalog.repeat('p', 64),
  true
);
SELECT pg_catalog.set_config(
  'clyvora.test.acct_state_pw_id',
  (SELECT invitation.invitation_id::text
   FROM public.create_organization_invitation(
     current_setting('clyvora.test.org_a')::uuid,
     'pw-invite@example.test',
     'member',
     pg_catalog.encode(
       extensions.digest(
         pg_catalog.convert_to(
           current_setting('clyvora.test.acct_state_pw_token'), 'UTF8'
         ),
         'sha256'
       ),
       'hex'
     ),
     current_setting('clyvora.test.owner_a')::uuid
   ) AS invitation),
  true
);
SELECT extensions.is(
  (SELECT requires_password_setup
   FROM public.organization_invitations
   WHERE id = current_setting('clyvora.test.acct_state_pw_id')::uuid),
  false,
  'State 2: an existing password-based account does not require password setup'
);

-- State 3: Existing OAuth account (non-email identity, no password).
SELECT pg_catalog.set_config(
  'clyvora.test.acct_state_oauth_token',
  pg_catalog.repeat('o', 64),
  true
);
SELECT pg_catalog.set_config(
  'clyvora.test.acct_state_oauth_id',
  (SELECT invitation.invitation_id::text
   FROM public.create_organization_invitation(
     current_setting('clyvora.test.org_a')::uuid,
     'oauth-invite@example.test',
     'member',
     pg_catalog.encode(
       extensions.digest(
         pg_catalog.convert_to(
           current_setting('clyvora.test.acct_state_oauth_token'), 'UTF8'
         ),
         'sha256'
       ),
       'hex'
     ),
     current_setting('clyvora.test.owner_a')::uuid
   ) AS invitation),
  true
);
SELECT extensions.is(
  (SELECT requires_password_setup
   FROM public.organization_invitations
   WHERE id = current_setting('clyvora.test.acct_state_oauth_id')::uuid),
  false,
  'State 3: an existing OAuth account without a password does not require password setup'
);

-- State 4: Email-only stub (no OAuth identity, no password).
SELECT pg_catalog.set_config(
  'clyvora.test.acct_state_stub_token',
  pg_catalog.repeat('s', 64),
  true
);
SELECT pg_catalog.set_config(
  'clyvora.test.acct_state_stub_id',
  (SELECT invitation.invitation_id::text
   FROM public.create_organization_invitation(
     current_setting('clyvora.test.org_a')::uuid,
     'stub2-invite@example.test',
     'member',
     pg_catalog.encode(
       extensions.digest(
         pg_catalog.convert_to(
           current_setting('clyvora.test.acct_state_stub_token'), 'UTF8'
         ),
         'sha256'
       ),
       'hex'
     ),
     current_setting('clyvora.test.owner_a')::uuid
   ) AS invitation),
  true
);
SELECT extensions.is(
  (SELECT requires_password_setup
   FROM public.organization_invitations
   WHERE id = current_setting('clyvora.test.acct_state_stub_id')::uuid),
  true,
  'State 4: an email-only stub account without a password or OAuth identity requires password setup'
);

RESET ROLE;
-- ── End account-state tests ──────────────────────────────────────────────────

DO $owner_a_password_invitation_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_a');
  v_new_user_id uuid := gen_random_uuid();
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
  PERFORM set_config('clyvora.test.new_invited_user', v_new_user_id::text, true);
END;
$owner_a_password_invitation_claims$;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config(
  'clyvora.test.password_invitation_token',
  pg_catalog.repeat('b', 64),
  true
);
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config(
  'clyvora.test.password_invitation_id',
  (
    SELECT invitation.invitation_id::text
    FROM public.create_organization_invitation(
      current_setting('clyvora.test.org_a')::uuid,
      'new-invited-user@example.test',
      'team_leader',
      pg_catalog.encode(
        extensions.digest(
          pg_catalog.convert_to(
            current_setting('clyvora.test.password_invitation_token'), 'UTF8'
          ),
          'sha256'
        ),
        'hex'
      ),
      current_setting('clyvora.test.owner_a')::uuid
    ) AS invitation
  ),
  true
);
RESET ROLE;
INSERT INTO auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
VALUES (
  current_setting('clyvora.test.new_invited_user')::uuid,
  'authenticated',
  'authenticated',
  'new-invited-user@example.test',
  '',
  pg_catalog.now(),
  '{"provider":"email","providers":["email"]}'::jsonb,
  '{}'::jsonb,
  pg_catalog.now(),
  pg_catalog.now()
);
DO $new_invited_user_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.new_invited_user');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$new_invited_user_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.accept_organization_invitation(
      current_setting('clyvora.test.password_invitation_token')
    )$$,
  '42501'::char(5),
  NULL::text,
  'A new invited account must set a password before joining'
);
RESET ROLE;
UPDATE auth.users
SET encrypted_password = 'test-password-hash'
WHERE id = current_setting('clyvora.test.new_invited_user')::uuid;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (SELECT requires_password_setup
   FROM public.get_organization_invitation(
     current_setting('clyvora.test.password_invitation_token')
   )),
  true,
  'A new account invitation requires password setup'
);
SELECT extensions.is(
  public.accept_organization_invitation(
    current_setting('clyvora.test.password_invitation_token')
  ),
  current_setting('clyvora.test.org_a')::uuid,
  'A new invited account can join after setting a password'
);
SELECT extensions.is(
  (SELECT role.role_key
   FROM public.organization_memberships AS membership
   JOIN public.organization_roles AS role
     ON role.organization_id = membership.organization_id
    AND role.id = membership.role_id
   WHERE membership.organization_id = current_setting('clyvora.test.org_a')::uuid
     AND membership.user_id = current_setting('clyvora.test.new_invited_user')::uuid),
  'team_leader'::text,
  'Invitation acceptance grants the selected non-owner organization role'
);

RESET ROLE;
DO $owner_a_revoke_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_a_revoke_claims$;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config(
  'clyvora.test.revoked_invitation_token',
  pg_catalog.repeat('f', 64),
  true
);
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config(
  'clyvora.test.revoked_invitation_id',
  (
    SELECT invitation.invitation_id::text
    FROM public.create_organization_invitation(
      current_setting('clyvora.test.org_a')::uuid,
      'revoked-invite@example.test',
      'member',
      pg_catalog.encode(
        extensions.digest(
          pg_catalog.convert_to(
            current_setting('clyvora.test.revoked_invitation_token'), 'UTF8'
          ),
          'sha256'
        ),
        'hex'
      ),
      current_setting('clyvora.test.owner_a')::uuid
    ) AS invitation
  ),
  true
);
RESET ROLE;
DO $owner_a_revoke_exec_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_a_revoke_exec_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$SELECT public.revoke_organization_invitation(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.revoked_invitation_id')::uuid
    )$$,
  'The organization owner can revoke a pending invitation'
);
SELECT extensions.is(
  (SELECT status
   FROM public.organization_invitations
   WHERE id = current_setting('clyvora.test.revoked_invitation_id')::uuid),
  'revoked'::text,
  'Revocation invalidates the pending invitation'
);

RESET ROLE;
DO $owner_b_invitation_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.owner_b');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_b_invitation_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.revoke_organization_invitation(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.revoked_invitation_id')::uuid
    )$$,
  '42501'::char(5),
  NULL::text,
  'An owner of another organization cannot revoke the invitation'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_invitations
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid),
  0::bigint,
  'An owner of another organization cannot list tenant invitations'
);

-- Regression tests for Stage 2 security hardening:
-- A. Structural checks for new trigger and hardened SECURITY DEFINER functions.
RESET ROLE;
SELECT extensions.ok(
  EXISTS (
    SELECT 1
    FROM pg_catalog.pg_trigger AS trg
    JOIN pg_catalog.pg_class AS relation
      ON relation.oid = trg.tgrelid
    JOIN pg_catalog.pg_namespace AS namespace
      ON namespace.oid = relation.relnamespace
    WHERE namespace.nspname = 'public'
      AND relation.relname = 'tasks'
      AND trg.tgname = 'tasks_enforce_update_scope'
      AND NOT trg.tgisinternal
      AND trg.tgenabled = 'O'
  ),
  'The tasks_enforce_update_scope trigger is enabled on public.tasks'
);
SELECT extensions.ok(
  (
    SELECT pg_catalog.count(*) = 5
      AND pg_catalog.bool_and(
        COALESCE(pg_catalog.array_to_string(p.proconfig, ','), '') LIKE '%search_path=""%'
      )
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS namespace
      ON namespace.oid = p.pronamespace
    WHERE namespace.nspname = 'public'
      AND p.prosecdef
      AND p.proname = ANY (ARRAY[
        'create_organization_invitation',
        'mark_organization_invitation_existing_account',
        'revoke_organization_invitation',
        'get_organization_invitation',
        'accept_organization_invitation'
      ])
  )
  AND EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS namespace
      ON namespace.oid = p.pronamespace
    WHERE namespace.nspname = 'public'
      AND NOT p.prosecdef
      AND p.proname = 'enforce_task_update_scope'
      AND COALESCE(pg_catalog.array_to_string(p.proconfig, ','), '') LIKE '%search_path=""%'
  ),
  'Hardened trigger and invitation SECURITY DEFINER functions pin empty search_path'
);

-- B. Manager task cancellation and member block on reopening cancelled tasks.
DO $admin_cancel_task_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.admin_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$admin_cancel_task_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$UPDATE public.tasks
    SET status = 'cancelled', priority = 'high'
    WHERE id = current_setting('clyvora.test.task_assigned')::uuid$$,
  'A task manager can cancel and update protected fields on tasks'
);
RESET ROLE;
DO $member_cancelled_task_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.member_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$member_cancelled_task_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$UPDATE public.tasks
    SET status = 'in_progress'
    WHERE id = current_setting('clyvora.test.task_assigned')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot reopen a cancelled task'
);

-- C. Revoked, expired, unconfirmed, and passwordless re-invitation edge cases.
RESET ROLE;
DO $revoked_unconfirmed_setup$
DECLARE
  v_revoked_user uuid := gen_random_uuid();
  v_unconfirmed_user uuid := gen_random_uuid();
  v_expired_user uuid := gen_random_uuid();
  v_stub_user uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES
    (v_revoked_user, 'authenticated', 'authenticated',
      'revoked-invite@example.test', 'pw-hash', v_now,
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_unconfirmed_user, 'authenticated', 'authenticated',
      'unconfirmed-invite@example.test', 'pw-hash', NULL,
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_expired_user, 'authenticated', 'authenticated',
      'expired-invite@example.test', 'pw-hash', v_now,
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_stub_user, 'authenticated', 'authenticated',
      'stub-reinvite@example.test', '', v_now,
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);

  PERFORM set_config('clyvora.test.revoked_user', v_revoked_user::text, true);
  PERFORM set_config('clyvora.test.unconfirmed_user', v_unconfirmed_user::text, true);
  PERFORM set_config('clyvora.test.expired_user', v_expired_user::text, true);
  PERFORM set_config('clyvora.test.stub_user', v_stub_user::text, true);
END;
$revoked_unconfirmed_setup$;

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config(
  'clyvora.test.unconfirmed_token',
  pg_catalog.repeat('1', 64),
  true
);
SELECT * FROM public.create_organization_invitation(
  current_setting('clyvora.test.org_a')::uuid,
  'unconfirmed-invite@example.test',
  'member',
  pg_catalog.encode(
    extensions.digest(
      pg_catalog.convert_to(current_setting('clyvora.test.unconfirmed_token'), 'UTF8'),
      'sha256'
    ),
    'hex'
  ),
  current_setting('clyvora.test.owner_a')::uuid
);
SELECT pg_catalog.set_config(
  'clyvora.test.expired_token',
  pg_catalog.repeat('2', 64),
  true
);
SELECT pg_catalog.set_config(
  'clyvora.test.expired_invitation_id',
  (
    SELECT invitation.invitation_id::text
    FROM public.create_organization_invitation(
      current_setting('clyvora.test.org_a')::uuid,
      'expired-invite@example.test',
      'member',
      pg_catalog.encode(
        extensions.digest(
          pg_catalog.convert_to(current_setting('clyvora.test.expired_token'), 'UTF8'),
          'sha256'
        ),
        'hex'
      ),
      current_setting('clyvora.test.owner_a')::uuid
    ) AS invitation
  ),
  true
);
SELECT pg_catalog.set_config(
  'clyvora.test.stub_token',
  pg_catalog.repeat('3', 64),
  true
);
SELECT pg_catalog.set_config(
  'clyvora.test.stub_invitation_id',
  (
    SELECT invitation.invitation_id::text
    FROM public.create_organization_invitation(
      current_setting('clyvora.test.org_a')::uuid,
      'stub-reinvite@example.test',
      'member',
      pg_catalog.encode(
        extensions.digest(
          pg_catalog.convert_to(current_setting('clyvora.test.stub_token'), 'UTF8'),
          'sha256'
        ),
        'hex'
      ),
      current_setting('clyvora.test.owner_a')::uuid
    ) AS invitation
  ),
  true
);
SELECT public.mark_organization_invitation_existing_account(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.stub_invitation_id')::uuid
);
RESET ROLE;
UPDATE public.organization_invitations
SET created_at = pg_catalog.now() - interval '8 days',
    expires_at = pg_catalog.now() - interval '1 day'
WHERE id = current_setting('clyvora.test.expired_invitation_id')::uuid;

DO $revoked_invitee_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.revoked_user');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$revoked_invitee_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT * FROM public.get_organization_invitation(
      current_setting('clyvora.test.revoked_invitation_token')
    )$$,
  '42501'::char(5),
  NULL::text,
  'A revoked invitation cannot be inspected'
);
SELECT extensions.throws_ok(
  $$SELECT public.accept_organization_invitation(
      current_setting('clyvora.test.revoked_invitation_token')
    )$$,
  '42501'::char(5),
  NULL::text,
  'A revoked invitation cannot be accepted'
);

RESET ROLE;
DO $unconfirmed_invitee_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.unconfirmed_user');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$unconfirmed_invitee_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT * FROM public.get_organization_invitation(
      current_setting('clyvora.test.unconfirmed_token')
    )$$,
  '42501'::char(5),
  NULL::text,
  'An unconfirmed account cannot inspect an invitation'
);
SELECT extensions.throws_ok(
  $$SELECT public.accept_organization_invitation(
      current_setting('clyvora.test.unconfirmed_token')
    )$$,
  '42501'::char(5),
  NULL::text,
  'An unconfirmed account cannot accept an invitation'
);
SELECT extensions.throws_ok(
  $$SELECT public.create_organization('Unconfirmed Org', 'unconfirmed-org-test')$$,
  '42501'::char(5),
  NULL::text,
  'An unconfirmed account cannot create an organization'
);

RESET ROLE;
DO $expired_invitee_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.expired_user');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$expired_invitee_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT * FROM public.get_organization_invitation(
      current_setting('clyvora.test.expired_token')
    )$$,
  '42501'::char(5),
  NULL::text,
  'An expired invitation cannot be inspected'
);
SELECT extensions.throws_ok(
  $$SELECT public.accept_organization_invitation(
      current_setting('clyvora.test.expired_token')
    )$$,
  '42501'::char(5),
  NULL::text,
  'An expired invitation cannot be accepted'
);

RESET ROLE;
DO $stub_invitee_claims$
DECLARE
  v_user_id text := current_setting('clyvora.test.stub_user');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$stub_invitee_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (SELECT requires_password_setup
   FROM public.get_organization_invitation(
     current_setting('clyvora.test.stub_token')
   )),
  true,
  'A passwordless existing stub account still requires password setup after existing-account check'
);
SELECT extensions.throws_ok(
  $$SELECT public.accept_organization_invitation(
      current_setting('clyvora.test.stub_token')
    )$$,
  '42501'::char(5),
  NULL::text,
  'A passwordless existing stub account cannot accept without setting a password'
);

-- D. Organization creation reserved slug and burst rate limiting.
SELECT extensions.throws_ok(
  $$SELECT public.create_organization('Reserved Admin Org', 'admin')$$,
  '22023'::char(5),
  NULL::text,
  'Reserved organization slugs are rejected'
);
SELECT extensions.lives_ok(
  $$SELECT public.create_organization('Rate Limit Org 1', 'rate-limit-org-1-' || pg_catalog.replace(gen_random_uuid()::text, '-', ''))$$,
  'A verified account can create its first organization'
);
SELECT extensions.lives_ok(
  $$SELECT public.create_organization('Rate Limit Org 2', 'rate-limit-org-2-' || pg_catalog.replace(gen_random_uuid()::text, '-', ''))$$,
  'A verified account can create a second organization within the burst limit'
);
SELECT extensions.throws_ok(
  $$SELECT public.create_organization('Rate Limit Org 3', 'rate-limit-org-3-' || pg_catalog.replace(gen_random_uuid()::text, '-', ''))$$,
  '42501'::char(5),
  NULL::text,
  'Organization creation rejects exceeding the hourly rate limit'
);

SELECT * FROM extensions.finish();
ROLLBACK;
