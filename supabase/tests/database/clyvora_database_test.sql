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
    SELECT pg_catalog.count(*) = 20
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
        'set_organization_member_role', 'can_comment_on_project',
        'set_project_member_comment_permission'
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
  AND has_function_privilege('authenticated', 'public.can_comment_on_project(uuid, uuid)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.set_project_member_comment_permission(uuid, uuid, uuid, boolean)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.get_project_progress(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'public.organization_user_has_role(uuid, uuid, text)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.is_organization_member(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.has_organization_permission(uuid, text)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.is_project_member(uuid, uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.create_organization(text, text)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.reassign_task(uuid, uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.create_project(uuid, text, text, text, text, uuid, date, date, uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.set_project_manager(uuid, uuid, uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.set_project_owner(uuid, uuid, uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.set_organization_member_role(uuid, uuid, text)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.can_comment_on_project(uuid, uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.set_project_member_comment_permission(uuid, uuid, uuid, boolean)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.organization_user_has_role(uuid, uuid, text)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.get_project_progress(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'public.set_updated_at()', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'public.prevent_organization_reassignment()', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'public.validate_task_parent()', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'public.clear_non_viewer_comment_permission()', 'EXECUTE'),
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
        ('project_memberships', 'project_memberships_clear_non_viewer_comment_permission'),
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
        AND expected.trigger_name = actual.trigger_name) = 16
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
  27::bigint,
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
  27::bigint,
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
SELECT extensions.ok(
  NOT public.organization_user_has_permission(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.admin_a')::uuid,
    'employees:manage'
  )
  AND NOT public.organization_user_has_permission(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.admin_a')::uuid,
    'projects:manage'
  )
  AND NOT public.organization_user_has_permission(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.admin_a')::uuid,
    'tasks:manage'
  )
  AND NOT public.organization_user_has_permission(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.admin_a')::uuid,
    'organization:manage'
  ),
  'Admin starts without default role permissions'
);
DO $owner_grants_admin_permissions$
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
$owner_grants_admin_permissions$;
SET LOCAL ROLE authenticated;
SELECT public.set_organization_member_permission(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'employees:manage',
  'grant'
);
SELECT public.set_organization_member_permission(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'projects:manage',
  'grant'
);
SELECT public.set_organization_member_permission(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'tasks:manage',
  'grant'
);
SELECT public.set_organization_member_permission(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'organization:manage',
  'grant'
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
  'An Admin can perform explicitly granted operations but still cannot manage memberships'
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
  'An individually authorized Admin can transfer a standalone task within the tenant'
);
SELECT extensions.is(
  (SELECT project_id FROM public.tasks
   WHERE id = current_setting('clyvora.test.task_standalone')::uuid),
  current_setting('clyvora.test.project_destination')::uuid,
  'The authorized transfer updates the task project'
);
RESET ROLE;
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_activity
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND project_id = current_setting('clyvora.test.project_destination')::uuid
     AND task_id = current_setting('clyvora.test.task_standalone')::uuid
     AND actor_user_id = current_setting('clyvora.test.admin_a')::uuid
     AND event_type = 'project_changed'
     AND old_value = current_setting('clyvora.test.project_source')
     AND new_value = current_setting('clyvora.test.project_destination')),
  1::bigint,
  'Task project transfers record the persisted source and destination once'
);
SET LOCAL ROLE authenticated;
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
DO $phase7_contributor_comment_claims$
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
$phase7_contributor_comment_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$INSERT INTO public.task_comments
      (organization_id, project_id, task_id, body)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_child')::uuid,
      'Viewer cannot modify own comment'
    )$$,
  'A Contributor can add a comment before becoming a Viewer'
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
SELECT extensions.throws_ok(
  $$INSERT INTO public.task_comments
      (organization_id, project_id, task_id, body)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_child')::uuid,
      'Viewer cannot post comments'
    )$$,
  '42501'::char(5),
  NULL::text,
  'A Viewer cannot insert task comments'
);
WITH updated AS (
  UPDATE public.task_comments
  SET body = 'Viewer modified own comment'
  WHERE body = 'Viewer cannot modify own comment'
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'A Viewer cannot edit their existing comments'
);
WITH deleted AS (
  DELETE FROM public.task_comments
  WHERE body = 'Viewer cannot modify own comment'
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted),
  0::bigint,
  'A Viewer cannot delete their existing comments'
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
DELETE FROM public.task_comments
WHERE body = 'Viewer cannot modify own comment';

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
SELECT public.set_organization_member_permission(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'employees:manage',
  'default'
);
SELECT public.set_organization_member_permission(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'projects:manage',
  'default'
);
SELECT public.set_organization_member_permission(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'tasks:manage',
  'default'
);
SELECT public.set_organization_member_permission(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'organization:manage',
  'default'
);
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
DO $phase7_demoted_team_leader_claims$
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
$phase7_demoted_team_leader_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.ok(
  NOT public.can_manage_project_tasks(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_source')::uuid
  )
  AND NOT public.can_coordinate_project(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_source')::uuid
  )
  AND NOT public.can_manage_project_membership(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_source')::uuid,
    current_setting('clyvora.test.orphan')::uuid,
    'contributor',
    'viewer'
  ),
  'A demoted Team Leader keeps the project role but loses Team Leader management permissions'
);
RESET ROLE;
DO $phase7_restore_owner_claims$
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
$phase7_restore_owner_claims$;
SET LOCAL ROLE authenticated;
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
  AND pg_catalog.has_function_privilege(
    'anon',
    'public.get_organization_invitation(text)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'anon',
    'public.accept_organization_invitation(text)',
    'EXECUTE'
  ),
  'Invitation writes remain restricted while token-based preview and authenticated acceptance are separately permitted'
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
SET LOCAL ROLE anon;
SELECT extensions.is(
  (SELECT invited_email
   FROM public.get_organization_invitation(
     current_setting('clyvora.test.invitation_token')
   )),
  current_setting('clyvora.test.orphan_email'),
  'An unauthenticated invitee can validate and preview a tokenized invitation'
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
SELECT extensions.is(
  (SELECT invited_email
   FROM public.get_organization_invitation(
     current_setting('clyvora.test.invitation_token')
   )),
  current_setting('clyvora.test.orphan_email'),
  'A valid one-time invitation token permits a limited preview before sign-in'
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
SELECT extensions.throws_ok(
  $$SELECT * FROM public.get_organization_invitation(
      current_setting('clyvora.test.invitation_token')
    )$$,
  '42501'::char(5),
  'This invitation has already been accepted.'::text,
  'A consumed invitation clearly reports that it was already accepted'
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
  '{"full_name":"New Invited User"}'::jsonb,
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
  false,
  'An invited account with a password no longer needs password setup'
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
SELECT extensions.is(
  (SELECT display_name
   FROM public.profiles
   WHERE user_id = current_setting('clyvora.test.new_invited_user')::uuid),
  'New Invited User'::text,
  'New invitee name is saved to the organization member profile'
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
RESET ROLE;
DO $owner_grants_admin_task_management$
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
$owner_grants_admin_task_management$;
SET LOCAL ROLE authenticated;
SELECT public.set_organization_member_permission(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'tasks:manage',
  'grant'
);
RESET ROLE;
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
  'This invitation was revoked by the organization.'::text,
  'A revoked invitation is clearly identified and cannot be inspected'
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
SELECT extensions.is(
  (SELECT invited_email
   FROM public.get_organization_invitation(
     current_setting('clyvora.test.unconfirmed_token')
   )),
  'unconfirmed-invite@example.test',
  'An unconfirmed account may preview but cannot accept an invitation'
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
  'This invitation has expired.'::text,
  'An expired invitation is clearly identified and cannot be inspected'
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

-- ── E. Task comments, activity, and dependency schema tests ──────────────────
-- These tests run as the owner of org_a who is already authenticated.
RESET ROLE;
DO $phase6_comment_test_claims$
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
$phase6_comment_test_claims$;
SET LOCAL ROLE authenticated;

-- RLS enabled on new tables
SELECT extensions.ok(
  (
    SELECT pg_catalog.bool_and(relation.relrowsecurity)
    FROM pg_catalog.pg_class AS relation
    JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = relation.relnamespace
    WHERE namespace.nspname = 'public'
      AND relation.relname = ANY (ARRAY[
        'task_comments', 'task_activity', 'task_dependencies',
        'task_dependency_project_locks'
      ])
  ),
  'RLS is enabled on task comments, activity, dependencies, and lock rows'
);
SELECT extensions.ok(
  NOT pg_catalog.has_table_privilege(
    'authenticated', 'public.task_activity', 'INSERT'
  )
  AND NOT pg_catalog.has_table_privilege(
    'authenticated', 'public.task_activity', 'UPDATE'
  )
  AND NOT pg_catalog.has_table_privilege(
    'authenticated', 'public.task_activity', 'DELETE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated', 'public.audit_task_mutation()', 'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated', 'public.audit_task_comment_mutation()', 'EXECUTE'
  ),
  'Authenticated clients can read activity but cannot write rows or invoke audit triggers'
);

-- Owner can insert a comment on a task they can read
SELECT extensions.lives_ok(
  $$INSERT INTO public.task_comments
      (organization_id, project_id, task_id, body)
    SELECT
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_root')::uuid,
      'First comment on root task'$$,
  'An authorized project member can add a comment using authenticated authorship'
);
SELECT extensions.is(
  (SELECT user_id
   FROM public.task_comments
   WHERE body = 'First comment on root task'),
  current_setting('clyvora.test.owner_a')::uuid,
  'Comment authorship defaults to the current authenticated user'
);

SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_comments
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND task_id = current_setting('clyvora.test.task_root')::uuid),
  1::bigint,
  'The inserted comment is readable by the author'
);

SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_activity
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND task_id = current_setting('clyvora.test.task_root')::uuid
     AND event_type = 'comment_added'),
  1::bigint,
  'A task comment creates exactly one database-generated activity row'
);

SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_activity
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND task_id = current_setting('clyvora.test.task_root')::uuid
     AND event_type = 'created'
     AND new_value = 'Hierarchy root'),
  1::bigint,
  'Task creation is audited exactly once from the inserted task row'
);

SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_activity
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND task_id = current_setting('clyvora.test.task_root')::uuid
     AND actor_user_id = current_setting('clyvora.test.owner_a')::uuid
     AND event_type = 'comment_added'
     AND new_value = 'First comment on root task'),
  1::bigint,
  'Comment activity uses the authenticated actor and persisted comment body'
);
UPDATE public.task_comments
SET body = 'Edited root task comment'
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND task_id = current_setting('clyvora.test.task_root')::uuid
  AND user_id = current_setting('clyvora.test.owner_a')::uuid;
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_activity
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND task_id = current_setting('clyvora.test.task_root')::uuid
     AND actor_user_id = current_setting('clyvora.test.owner_a')::uuid
     AND event_type = 'comment_edited'
     AND old_value = 'First comment on root task'
     AND new_value = 'Edited root task comment'),
  1::bigint,
  'Comment edits are audited from persisted comment values'
);

-- Task activity is captured from the actual old/new row images.
UPDATE public.tasks
SET title = 'Audited standalone task',
    status = 'in_progress'
WHERE id = current_setting('clyvora.test.task_standalone')::uuid;

SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_activity
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND task_id = current_setting('clyvora.test.task_standalone')::uuid
     AND actor_user_id = current_setting('clyvora.test.owner_a')::uuid
     AND event_type = 'title_changed'
     AND old_value = 'Standalone task'
     AND new_value = 'Audited standalone task'),
  1::bigint,
  'Task title audit values come from the persisted task update'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_activity
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND task_id = current_setting('clyvora.test.task_standalone')::uuid
     AND event_type = 'status_changed'
     AND old_value = 'todo'
     AND new_value = 'in_progress'),
  1::bigint,
  'Task status changes are captured once by the database trigger'
);

-- Deleted task audit rows survive after the task row is removed.
DO $task_delete_audit_test$
DECLARE
  v_task_id uuid;
BEGIN
  INSERT INTO public.tasks (
    organization_id, project_id, title
  )
  VALUES (
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_source')::uuid,
    'Task deletion audit test'
  )
  RETURNING id INTO v_task_id;
  PERFORM set_config('clyvora.test.task_delete_audit', v_task_id::text, true);
  DELETE FROM public.tasks WHERE id = v_task_id;
END;
$task_delete_audit_test$;
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_activity
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND task_id = current_setting('clyvora.test.task_delete_audit')::uuid
     AND event_type = 'deleted'
     AND old_value = 'Task deletion audit test'),
  1::bigint,
  'Task deletion activity remains after task deletion'
);

-- Authenticated clients cannot insert activity rows directly
SELECT extensions.throws_ok(
  $$INSERT INTO public.task_activity
      (organization_id, project_id, task_id, actor_user_id, event_type)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_root')::uuid,
      current_setting('clyvora.test.owner_a')::uuid,
      'created'
    )$$,
  '42501'::char(5),
  NULL::text,
  'Authenticated clients cannot insert task_activity rows directly'
);
SELECT extensions.ok(
  pg_catalog.to_regprocedure(
    'public.log_task_activity(uuid,uuid,uuid,text,text,text)'
  ) IS NULL,
  'The caller-controlled activity logger is no longer available'
);

-- Task dependency can be created between two tasks in the same project
SELECT extensions.lives_ok(
  $$INSERT INTO public.task_dependencies
      (organization_id, project_id, task_id, depends_on_id)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_assigned')::uuid,
      current_setting('clyvora.test.task_root')::uuid
    )$$,
  'A task manager can create a dependency between two tasks in the same project'
);

-- Self-dependency is rejected by CHECK constraint
SELECT extensions.throws_ok(
  $$INSERT INTO public.task_dependencies
      (organization_id, project_id, task_id, depends_on_id)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_root')::uuid,
      current_setting('clyvora.test.task_root')::uuid
    )$$,
  '23514'::char(5),
  NULL::text,
  'A task cannot depend on itself'
);

-- A direct two-task cycle is rejected.
SELECT extensions.throws_ok(
  $$INSERT INTO public.task_dependencies
      (organization_id, project_id, task_id, depends_on_id)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_root')::uuid,
      current_setting('clyvora.test.task_assigned')::uuid
    )$$,
  '23514'::char(5),
  NULL::text,
  'A direct dependency cycle is rejected'
);

SELECT extensions.lives_ok(
  $$INSERT INTO public.task_dependencies
      (organization_id, project_id, task_id, depends_on_id)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_child')::uuid,
      current_setting('clyvora.test.task_assigned')::uuid
    )$$,
  'A valid edge in an indirect dependency chain is accepted'
);

-- task_assigned -> task_root; task_child -> task_assigned.
SELECT extensions.throws_ok(
  $$INSERT INTO public.task_dependencies
      (organization_id, project_id, task_id, depends_on_id)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_root')::uuid,
      current_setting('clyvora.test.task_child')::uuid
    )$$,
  '23514'::char(5),
  NULL::text,
  'An indirect dependency cycle is rejected'
);

-- Cross-project dependency is rejected by composite FK
SELECT extensions.throws_ok(
  $$INSERT INTO public.task_dependencies
      (organization_id, project_id, task_id, depends_on_id)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_root')::uuid,
      current_setting('clyvora.test.task_destination_parent')::uuid
    )$$,
  '23503'::char(5),
  NULL::text,
  'A task dependency cannot reference a task in a different project'
);

-- Non-manager cannot create dependency (tasks_manage RLS policy)
RESET ROLE;
DO $phase6_member_dep_claims$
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
$phase6_member_dep_claims$;
SET LOCAL ROLE authenticated;

SELECT extensions.throws_ok(
  $$INSERT INTO public.task_dependencies
      (organization_id, project_id, task_id, depends_on_id)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_assigned')::uuid,
      current_setting('clyvora.test.task_standalone')::uuid
    )$$,
  '42501'::char(5),
  NULL::text,
  'An Employee cannot create task dependencies'
);

-- Cross-organization comment attempt is rejected
SELECT extensions.throws_ok(
  $$INSERT INTO public.task_comments
      (organization_id, project_id, task_id, user_id, body)
    VALUES (
      current_setting('clyvora.test.org_b')::uuid,
      current_setting('clyvora.test.project_b')::uuid,
      current_setting('clyvora.test.task_b')::uuid,
      current_setting('clyvora.test.member_a')::uuid,
      'Cross-org comment attempt'
    )$$,
  '42501'::char(5),
  NULL::text,
  'A member cannot comment on tasks in another organization'
);

SELECT extensions.throws_ok(
  $$SELECT public.log_task_activity(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_root')::uuid,
      'deleted',
      NULL,
      'Forged deletion'
    )$$,
  '42883'::char(5),
  NULL::text,
  'Authenticated clients cannot invoke the removed caller-controlled logger'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_activity
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND task_id = current_setting('clyvora.test.task_destination_parent')::uuid),
  0::bigint,
  'A project member cannot read activity for a task outside their project'
);

SELECT extensions.lives_ok(
  $$INSERT INTO public.task_comments
      (organization_id, project_id, task_id, user_id, body)
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid,
      current_setting('clyvora.test.task_root')::uuid,
      current_setting('clyvora.test.member_a')::uuid,
      'Former project member comment'
    )$$,
  'A project member can create a comment before access is revoked'
);

-- Role-specific task management: organization Owner, individually authorized
-- Admin, project Owner, project Manager, and assigned Team Leader can reassign
-- tasks. Contributors and Viewers cannot use the management path.
RESET ROLE;
INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.orphan')::uuid,
  role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('clyvora.test.org_a')::uuid
  AND role.role_key = 'member'
ON CONFLICT (organization_id, user_id) DO NOTHING;
INSERT INTO public.project_memberships (
  organization_id, project_id, user_id, project_role
)
VALUES (
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.project_source')::uuid,
  current_setting('clyvora.test.orphan')::uuid,
  'manager'
);
UPDATE public.project_memberships
SET project_role = 'owner'
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND project_id = current_setting('clyvora.test.project_source')::uuid
  AND user_id = current_setting('clyvora.test.member_a')::uuid;

DO $phase6_owner_reassignment_claims$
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
$phase6_owner_reassignment_claims$;
SET LOCAL ROLE authenticated;
WITH updated AS (
  UPDATE public.tasks
  SET assignee_user_id = current_setting('clyvora.test.admin_a')::uuid
  WHERE id = current_setting('clyvora.test.task_assigned')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  1::bigint,
  'Organization Owner can reassign a task'
);

RESET ROLE;
DO $phase6_admin_reassignment_claims$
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
$phase6_admin_reassignment_claims$;
SET LOCAL ROLE authenticated;
WITH updated AS (
  UPDATE public.tasks
  SET assignee_user_id = current_setting('clyvora.test.member_a')::uuid
  WHERE id = current_setting('clyvora.test.task_assigned')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  1::bigint,
  'Organization Admin can reassign a task'
);

RESET ROLE;
DO $phase6_demote_admin_claims$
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
$phase6_demote_admin_claims$;
SET LOCAL ROLE authenticated;
SELECT public.set_organization_member_role(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'member'
);
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT public.set_organization_member_permission(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'tasks:manage',
  'default'
);
RESET ROLE;
UPDATE public.project_memberships
SET project_role = 'manager'
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND project_id = current_setting('clyvora.test.project_source')::uuid
  AND user_id = current_setting('clyvora.test.orphan')::uuid;

DO $phase6_project_owner_claims$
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
$phase6_project_owner_claims$;
SET LOCAL ROLE authenticated;
WITH updated AS (
  UPDATE public.tasks
  SET assignee_user_id = current_setting('clyvora.test.orphan')::uuid
  WHERE id = current_setting('clyvora.test.task_assigned')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  1::bigint,
  'A Project Owner who is an Employee can reassign a task'
);

RESET ROLE;
DO $phase6_project_manager_claims$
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
$phase6_project_manager_claims$;
SET LOCAL ROLE authenticated;
WITH updated AS (
  UPDATE public.tasks
  SET assignee_user_id = current_setting('clyvora.test.member_a')::uuid
  WHERE id = current_setting('clyvora.test.task_assigned')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  1::bigint,
  'A Project Manager who is an Employee can reassign a task'
);

RESET ROLE;
UPDATE public.project_memberships
SET project_role = 'contributor'
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND project_id = current_setting('clyvora.test.project_source')::uuid
  AND user_id = current_setting('clyvora.test.admin_a')::uuid;
DO $phase6_contributor_claims$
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
$phase6_contributor_claims$;
SET LOCAL ROLE authenticated;
WITH updated AS (
  UPDATE public.tasks
  SET assignee_user_id = current_setting('clyvora.test.owner_a')::uuid
  WHERE id = current_setting('clyvora.test.task_assigned')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'A Contributor cannot reassign a task'
);

RESET ROLE;
DO $phase6_promote_team_leader_claims$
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
$phase6_promote_team_leader_claims$;
SET LOCAL ROLE authenticated;
SELECT public.set_organization_member_role(
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.admin_a')::uuid,
  'team_leader'
);
RESET ROLE;
UPDATE public.project_memberships
SET project_role = 'team_leader'
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND project_id = current_setting('clyvora.test.project_source')::uuid
  AND user_id = current_setting('clyvora.test.admin_a')::uuid;
DO $phase6_team_leader_claims$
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
$phase6_team_leader_claims$;
SET LOCAL ROLE authenticated;
WITH updated AS (
  UPDATE public.tasks
  SET assignee_user_id = current_setting('clyvora.test.owner_a')::uuid
  WHERE id = current_setting('clyvora.test.task_assigned')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  1::bigint,
  'An organization Team Leader with the project Team Leader role can reassign tasks'
);

RESET ROLE;
UPDATE public.project_memberships
SET project_role = 'viewer'
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND project_id = current_setting('clyvora.test.project_source')::uuid
  AND user_id = current_setting('clyvora.test.admin_a')::uuid;
SET LOCAL ROLE authenticated;
WITH updated AS (
  UPDATE public.tasks
  SET assignee_user_id = current_setting('clyvora.test.owner_a')::uuid
  WHERE id = current_setting('clyvora.test.task_assigned')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'A Viewer cannot reassign a task even when their organization role is Team Leader'
);

-- Revoking project membership removes authorship-only comment mutation access.
RESET ROLE;
UPDATE public.project_memberships
SET project_role = 'contributor'
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND project_id = current_setting('clyvora.test.project_source')::uuid
  AND user_id = current_setting('clyvora.test.member_a')::uuid;
RESET ROLE;
DO $phase6_remove_comment_author_access_claims$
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
$phase6_remove_comment_author_access_claims$;
SET LOCAL ROLE authenticated;
DELETE FROM public.project_memberships
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND project_id = current_setting('clyvora.test.project_source')::uuid
  AND user_id = current_setting('clyvora.test.member_a')::uuid;
RESET ROLE;
DO $phase6_former_comment_author_claims$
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
$phase6_former_comment_author_claims$;
SET LOCAL ROLE authenticated;
WITH updated AS (
  UPDATE public.task_comments
  SET body = 'Former member modified comment'
  WHERE body = 'Former project member comment'
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated),
  0::bigint,
  'A former project member cannot edit their comment'
);
WITH deleted AS (
  DELETE FROM public.task_comments
  WHERE body = 'Former project member comment'
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted),
  0::bigint,
  'A former project member cannot delete their comment'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_comments
   WHERE body = 'Former project member comment'),
  0::bigint,
  'A former project member cannot read comments after project access is revoked'
);

RESET ROLE;
DO $phase6_owner_delete_comment_claims$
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
$phase6_owner_delete_comment_claims$;
SET LOCAL ROLE authenticated;
DELETE FROM public.task_comments
WHERE body = 'Former project member comment';
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_activity
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND task_id = current_setting('clyvora.test.task_root')::uuid
     AND actor_user_id = current_setting('clyvora.test.owner_a')::uuid
     AND event_type = 'comment_deleted'
     AND old_value = 'Former project member comment'),
  1::bigint,
  'Authorized comment deletion is audited by the database trigger'
);

RESET ROLE;
SELECT extensions.ok(
  EXISTS (
    SELECT 1
    FROM storage.buckets
    WHERE id = 'task-attachments'
      AND public = false
      AND file_size_limit = 10485760
      AND allowed_mime_types @> ARRAY['application/pdf']::text[]
      AND allowed_mime_types @> ARRAY['image/png']::text[]
  ),
  'Task attachments use a private bucket with a server-side size and MIME allowlist'
);
SELECT extensions.ok(
  (
    SELECT relrowsecurity
    FROM pg_catalog.pg_class
    WHERE oid = 'storage.objects'::regclass
  )
  AND EXISTS (
    SELECT 1
    FROM pg_catalog.pg_policies
    WHERE schemaname = 'storage'
      AND tablename = 'objects'
      AND policyname = 'task_attachments_storage_read'
  )
  AND EXISTS (
    SELECT 1
    FROM pg_catalog.pg_policies
    WHERE schemaname = 'storage'
      AND tablename = 'objects'
      AND policyname = 'task_attachments_storage_insert'
  )
  AND EXISTS (
    SELECT 1
    FROM pg_catalog.pg_policies
    WHERE schemaname = 'storage'
      AND tablename = 'objects'
      AND policyname = 'task_attachments_storage_delete'
  )
  AND EXISTS (
    SELECT 1
    FROM pg_catalog.pg_trigger
    WHERE tgrelid = 'storage.objects'::regclass
      AND tgname = 'task_attachments_storage_cleanup'
      AND NOT tgisinternal
  ),
  'Storage access has task-scoped RLS policies and metadata cleanup on object deletion'
);

INSERT INTO public.project_memberships (
  organization_id, project_id, user_id, project_role
)
VALUES (
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.project_source')::uuid,
  current_setting('clyvora.test.member_a')::uuid,
  'contributor'
);
SET LOCAL ROLE authenticated;
UPDATE public.tasks
SET assignee_user_id = current_setting('clyvora.test.member_a')::uuid
WHERE id = current_setting('clyvora.test.task_assigned')::uuid;
RESET ROLE;
DO $phase6_attachment_assignee_claims$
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
$phase6_attachment_assignee_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.ok(
  public.can_upload_task_attachment(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_source')::uuid,
    current_setting('clyvora.test.task_assigned')::uuid
  ),
  'An assigned Employee with tasks:update_assigned can upload to their task'
);
RESET ROLE;
UPDATE public.project_memberships
SET project_role = 'viewer'
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND project_id = current_setting('clyvora.test.project_source')::uuid
  AND user_id = current_setting('clyvora.test.member_a')::uuid;
SET LOCAL ROLE authenticated;
SELECT extensions.ok(
  NOT public.can_upload_task_attachment(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_source')::uuid,
    current_setting('clyvora.test.task_assigned')::uuid
  ),
  'An assigned Viewer cannot upload task attachments'
);
RESET ROLE;
UPDATE public.tasks
SET assignee_user_id = current_setting('clyvora.test.owner_a')::uuid
WHERE id = current_setting('clyvora.test.task_assigned')::uuid;
DELETE FROM public.project_memberships
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND project_id = current_setting('clyvora.test.project_source')::uuid
  AND user_id = current_setting('clyvora.test.member_a')::uuid;

DO $task_attachment_seed_object$
DECLARE
  v_path text := pg_catalog.format(
    '%s/%s/%s',
    current_setting('clyvora.test.org_a'),
    current_setting('clyvora.test.task_standalone'),
    gen_random_uuid()
  );
  v_owner uuid := current_setting('clyvora.test.owner_a')::uuid;
BEGIN
  PERFORM set_config('clyvora.test.attachment_path', v_path, true);
  INSERT INTO storage.objects (
    bucket_id, name, owner, owner_id, metadata
  )
  VALUES (
    'task-attachments',
    v_path,
    v_owner,
    v_owner::text,
    pg_catalog.jsonb_build_object('size', '128', 'mimetype', 'application/pdf')
  );
END;
$task_attachment_seed_object$;

DO $phase6_attachment_owner_claims$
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
$phase6_attachment_owner_claims$;
SET LOCAL ROLE authenticated;

SELECT extensions.ok(
  public.can_read_task_attachment(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_destination')::uuid,
    current_setting('clyvora.test.task_standalone')::uuid
  )
  AND public.can_upload_task_attachment(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_destination')::uuid,
    current_setting('clyvora.test.task_standalone')::uuid
  ),
  'An organization Owner can read and upload task attachments in the authorized project'
);
SELECT extensions.ok(
  NOT public.can_read_task_attachment(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_b')::uuid,
    current_setting('clyvora.test.task_b')::uuid
  )
  AND NOT public.can_upload_task_attachment(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_b')::uuid,
    current_setting('clyvora.test.task_b')::uuid
  )
  AND NOT public.task_attachment_storage_access(
    'not-a-uuid/' || current_setting('clyvora.test.task_standalone') || '/bad-path',
    'read'
  ),
  'Attachment authorization rejects cross-organization tasks and malformed paths'
);
SELECT extensions.ok(
  NOT public.task_attachment_storage_access(
    current_setting('clyvora.test.attachment_path'),
    'read'
  ),
  'An uploaded but unregistered Storage object is not downloadable'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.task_attachments (
      organization_id, project_id, task_id, storage_path,
      file_name, mime_type, file_size
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_destination')::uuid,
      current_setting('clyvora.test.task_standalone')::uuid,
      current_setting('clyvora.test.org_a') || '/' ||
        current_setting('clyvora.test.task_standalone') || '/missing-object',
      'missing.pdf',
      'application/pdf',
      128
    )$$,
  '23503'::char(5),
  NULL::text,
  'Attachment metadata cannot be forged without an uploaded Storage object'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.task_attachments (
      organization_id, project_id, task_id, storage_path,
      file_name, mime_type, file_size
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_destination')::uuid,
      current_setting('clyvora.test.task_standalone')::uuid,
      current_setting('clyvora.test.attachment_path'),
      'wrong-size.pdf',
      'application/pdf',
      127
    )$$,
  '23514'::char(5),
  NULL::text,
  'Attachment metadata cannot claim a different file size than Storage recorded'
);
SELECT extensions.lives_ok(
  $$INSERT INTO public.task_attachments (
      organization_id, project_id, task_id, storage_path,
      file_name, mime_type, file_size
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_destination')::uuid,
      current_setting('clyvora.test.task_standalone')::uuid,
      current_setting('clyvora.test.attachment_path'),
      'specification.pdf',
      'application/pdf',
      128
    )$$,
  'An authorized task manager can register a file with matching Storage metadata'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_attachments
   WHERE storage_path = current_setting('clyvora.test.attachment_path')),
  1::bigint,
  'Attachment metadata is visible to an authorized task reader'
);
SELECT extensions.ok(
  public.task_attachment_storage_access(
    current_setting('clyvora.test.attachment_path'),
    'read'
  )
  AND public.task_attachment_storage_access(
    current_setting('clyvora.test.attachment_path'),
    'delete'
  ),
  'Storage download and deletion checks authorize the current task manager'
);
SELECT extensions.throws_ok(
  $$DELETE FROM public.task_attachments
    WHERE storage_path = current_setting('clyvora.test.attachment_path')$$,
  '42501'::char(5),
  NULL::text,
  'Authenticated clients cannot delete attachment metadata without deleting its Storage object'
);
SELECT extensions.throws_ok(
  $$DELETE FROM public.tasks
    WHERE id = current_setting('clyvora.test.task_standalone')::uuid$$,
  '23503'::char(5),
  NULL::text,
  'Task deletion is blocked until its attachment object and metadata are cleaned up'
);
SELECT extensions.is(
  public.reassign_task(
    current_setting('clyvora.test.task_standalone')::uuid,
    current_setting('clyvora.test.project_source')::uuid
  ),
  current_setting('clyvora.test.task_standalone')::uuid,
  'A task with attachments can still be transferred between authorized projects'
);
SELECT extensions.is(
  (SELECT project_id FROM public.task_attachments
   WHERE storage_path = current_setting('clyvora.test.attachment_path')),
  current_setting('clyvora.test.project_source')::uuid,
  'Attachment metadata follows a task project transfer without changing its storage key'
);
SELECT extensions.ok(
  public.task_attachment_storage_access(
    current_setting('clyvora.test.attachment_path'),
    'read'
  ),
  'Storage authorization resolves the task project after a project transfer'
);

RESET ROLE;
DO $phase6_attachment_former_member_claims$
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
$phase6_attachment_former_member_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.ok(
  NOT public.can_read_task_attachment(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_source')::uuid,
    current_setting('clyvora.test.task_standalone')::uuid
  )
  AND NOT public.can_upload_task_attachment(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_source')::uuid,
    current_setting('clyvora.test.task_standalone')::uuid
  )
  AND NOT public.task_attachment_storage_access(
    current_setting('clyvora.test.attachment_path'),
    'read'
  )
  AND NOT public.task_attachment_storage_access(
    current_setting('clyvora.test.attachment_path'),
    'delete'
  ),
  'A former project member cannot read, upload, download, or delete task attachments'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_attachments
   WHERE storage_path = current_setting('clyvora.test.attachment_path')),
  0::bigint,
  'Former project members cannot read attachment metadata'
);

RESET ROLE;
DO $phase6_attachment_cleanup_unauthorized_claims$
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
$phase6_attachment_cleanup_unauthorized_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.begin_project_attachment_cleanup(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid
    )$$,
  '42501'::char(5),
  NULL::text,
  'A former project member cannot start attachment cleanup'
);
SELECT extensions.throws_ok(
  $$SELECT public.delete_project_after_attachment_cleanup(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid
    )$$,
  '42501'::char(5),
  NULL::text,
  'A former project member cannot invoke project deletion'
);

RESET ROLE;
DO $phase6_attachment_cleanup_owner_claims$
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
$phase6_attachment_cleanup_owner_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$SELECT public.begin_project_attachment_cleanup(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid
    )$$,
  'An authorized project owner can lock attachment uploads before deletion'
);
SELECT extensions.ok(
  NOT public.can_upload_task_attachment(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.project_source')::uuid,
    current_setting('clyvora.test.task_standalone')::uuid
  )
  AND NOT public.task_attachment_storage_access(
    current_setting('clyvora.test.attachment_path'),
    'upload'
  ),
  'Attachment uploads are rejected after project cleanup is locked'
);
SELECT extensions.throws_ok(
  $$SELECT public.delete_project_after_attachment_cleanup(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.project_source')::uuid
    )$$,
  '23503'::char(5),
  NULL::text,
  'Project deletion is blocked while task attachments remain in Storage'
);

RESET ROLE;
SELECT pg_catalog.set_config('storage.allow_delete_query', 'true', true);
DELETE FROM storage.objects
WHERE bucket_id = 'task-attachments'
  AND name = current_setting('clyvora.test.attachment_path');
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_attachments
   WHERE storage_path = current_setting('clyvora.test.attachment_path')),
  0::bigint,
  'Storage object deletion removes its attachment metadata in the same transaction'
);

RESET ROLE;
CREATE TEMP TABLE phase7_task_role_matrix (
  organization_role text NOT NULL,
  project_role text NOT NULL,
  allowed boolean NOT NULL,
  expected boolean NOT NULL
);
DO $phase7_task_role_matrix$
DECLARE
  v_org_id uuid := current_setting('clyvora.test.org_a')::uuid;
  v_user_id uuid := current_setting('clyvora.test.member_a')::uuid;
  v_owner_id uuid := current_setting('clyvora.test.owner_a')::uuid;
  v_project_id uuid;
  v_org_role text;
  v_project_role text;
  v_role_id uuid;
  v_expected boolean;
  v_employee_owner_id uuid;
BEGIN
  INSERT INTO public.projects (organization_id, name)
  VALUES (v_org_id, 'Phase 7 role matrix')
  RETURNING id INTO v_project_id;
  PERFORM set_config('clyvora.test.phase7_matrix_project', v_project_id::text, true);

  INSERT INTO public.project_memberships (
    organization_id, project_id, user_id, project_role
  )
  VALUES (v_org_id, v_project_id, v_user_id, 'contributor');

  SELECT employee.id INTO v_employee_owner_id
  FROM public.employees AS employee
  WHERE employee.organization_id = v_org_id
    AND employee.user_id = v_owner_id;
  PERFORM set_config(
    'clyvora.test.employee_owner', v_employee_owner_id::text, true
  );

  SELECT role.id INTO v_role_id
  FROM public.organization_roles AS role
  WHERE role.organization_id = v_org_id
    AND role.role_key = 'member';
  UPDATE public.organization_memberships
  SET role_id = v_role_id
  WHERE organization_id = v_org_id
    AND user_id = v_owner_id;

  FOR v_org_role IN
    SELECT pg_catalog.unnest(
      ARRAY['owner', 'admin', 'manager', 'team_leader', 'member']::text[]
    )
  LOOP
    SELECT role.id INTO v_role_id
    FROM public.organization_roles AS role
    WHERE role.organization_id = v_org_id
      AND role.role_key = v_org_role;
    UPDATE public.organization_memberships
    SET role_id = v_role_id
    WHERE organization_id = v_org_id
      AND user_id = v_user_id;

    FOR v_project_role IN
      SELECT pg_catalog.unnest(
        CASE
          WHEN v_org_role = 'team_leader' THEN
            ARRAY['owner', 'manager', 'team_leader', 'contributor', 'viewer']::text[]
          ELSE
            ARRAY['owner', 'manager', 'contributor', 'viewer']::text[]
        END
      )
    LOOP
      UPDATE public.project_memberships
      SET project_role = v_project_role
      WHERE organization_id = v_org_id
        AND project_id = v_project_id
        AND user_id = v_user_id;

      PERFORM set_config('request.jwt.claim.sub', v_user_id::text, true);
      PERFORM set_config(
        'request.jwt.claims',
        pg_catalog.jsonb_build_object(
          'sub', v_user_id, 'role', 'authenticated'
        )::text,
        true
      );

      v_expected :=
        v_org_role = 'owner'
        OR v_project_role IN ('owner', 'manager')
        OR (
          v_org_role = 'team_leader'
          AND v_project_role = 'team_leader'
        );
      INSERT INTO phase7_task_role_matrix (
        organization_role, project_role, allowed, expected
      )
      VALUES (
        v_org_role,
        v_project_role,
        public.can_manage_project_tasks(v_org_id, v_project_id),
        v_expected
      );
    END LOOP;
  END LOOP;

  SELECT role.id INTO v_role_id
  FROM public.organization_roles AS role
  WHERE role.organization_id = v_org_id
    AND role.role_key = 'member';
  UPDATE public.organization_memberships
  SET role_id = v_role_id
  WHERE organization_id = v_org_id
    AND user_id = v_user_id;

  SELECT role.id INTO v_role_id
  FROM public.organization_roles AS role
  WHERE role.organization_id = v_org_id
    AND role.role_key = 'owner';
  UPDATE public.organization_memberships
  SET role_id = v_role_id
  WHERE organization_id = v_org_id
    AND user_id = v_owner_id;

  UPDATE public.project_memberships
  SET project_role = 'contributor'
  WHERE organization_id = v_org_id
    AND project_id = v_project_id
    AND user_id = v_user_id;
END;
$phase7_task_role_matrix$;
SELECT extensions.ok(
  (SELECT pg_catalog.count(*) = 21 FROM phase7_task_role_matrix),
  'Task role matrix includes only the 21 valid organization/project-role pairs'
);
SELECT extensions.ok(
  allowed = expected,
  pg_catalog.format(
    'Task management role matrix: organization %s, project %s',
    organization_role,
    project_role
  )
)
FROM phase7_task_role_matrix
ORDER BY organization_role, project_role;

UPDATE public.projects
SET department_id = current_setting('clyvora.test.department_a')::uuid
WHERE id = current_setting('clyvora.test.phase7_matrix_project')::uuid;
UPDATE public.organization_memberships
SET role_id = (
  SELECT role.id
  FROM public.organization_roles AS role
  WHERE role.organization_id = current_setting('clyvora.test.org_a')::uuid
    AND role.role_key = 'manager'
)
WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
  AND user_id = current_setting('clyvora.test.member_a')::uuid;
INSERT INTO public.department_management_assignments (
  organization_id, department_id, user_id, assigned_by
)
VALUES (
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.department_a')::uuid,
  current_setting('clyvora.test.member_a')::uuid,
  current_setting('clyvora.test.owner_a')::uuid
);
DO $phase7_manager_employee_fixtures$
DECLARE
  v_org_id uuid := current_setting('clyvora.test.org_a')::uuid;
  v_department_id uuid := current_setting('clyvora.test.department_a')::uuid;
  v_linked_employee_id uuid;
  v_unlinked_employee_id uuid;
BEGIN
  INSERT INTO public.employees (
    organization_id, employee_number, user_id, department_id, first_name, last_name
  )
  VALUES (
    v_org_id, 'PHASE7-LINKED', current_setting('clyvora.test.orphan')::uuid,
    v_department_id, 'Linked', 'Employee'
  )
  RETURNING id INTO v_linked_employee_id;
  INSERT INTO public.employees (
    organization_id, employee_number, department_id, first_name, last_name
  )
  VALUES (
    v_org_id, 'PHASE7-UNLINKED', v_department_id, 'Unlinked', 'Employee'
  )
  RETURNING id INTO v_unlinked_employee_id;

  PERFORM set_config(
    'clyvora.test.phase7_linked_employee', v_linked_employee_id::text, true
  );
  PERFORM set_config(
    'clyvora.test.phase7_unlinked_employee', v_unlinked_employee_id::text, true
  );
END;
$phase7_manager_employee_fixtures$;
DO $phase7_manager_claims$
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
$phase7_manager_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.ok(
  public.can_manage_project_tasks(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.phase7_matrix_project')::uuid
  )
  AND public.can_manage_project_membership(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.phase7_matrix_project')::uuid,
    current_setting('clyvora.test.orphan')::uuid,
    'contributor',
    'viewer'
  ),
  'A Manager assigned to a project department can manage its tasks and contributor/viewer assignments'
);
SELECT extensions.throws_ok(
  $$SELECT public.terminate_employee(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.phase7_linked_employee')::uuid,
      'PHASE7-LINKED', 'Linked', 'Employee', NULL,
      current_setting('clyvora.test.department_a')::uuid, NULL, NULL
    )$$,
  '42501'::char(5),
  NULL::text,
  'A department Manager cannot revoke a linked member account'
);
SELECT extensions.lives_ok(
  $$SELECT public.terminate_employee(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.phase7_unlinked_employee')::uuid,
      'PHASE7-UNLINKED', 'Unlinked', 'Employee', NULL,
      current_setting('clyvora.test.department_a')::uuid, NULL, NULL
    )$$,
  'A department Manager can terminate an unlinked employee within their assigned department'
);
RESET ROLE;
SELECT extensions.is(
  (SELECT employment_status
   FROM public.employees
   WHERE id = current_setting('clyvora.test.phase7_unlinked_employee')::uuid),
  'terminated'::text,
  'Assigned-department termination preserves the unlinked HR record'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND user_id = current_setting('clyvora.test.orphan')::uuid),
  1::bigint,
  'A department Manager cannot remove a linked member through HR termination'
);

SELECT extensions.ok(
  NOT pg_catalog.has_column_privilege(
    'authenticated', 'public.employees', 'user_id', 'UPDATE'
  ),
  'Authenticated clients cannot clear employee account links directly'
);
INSERT INTO public.project_memberships (
  organization_id, project_id, user_id, project_role
)
VALUES (
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.project_source')::uuid,
  current_setting('clyvora.test.member_a')::uuid,
  'contributor'
)
ON CONFLICT (organization_id, project_id, user_id)
DO UPDATE SET project_role = 'contributor';
UPDATE public.tasks
SET assignee_user_id = current_setting('clyvora.test.member_a')::uuid
WHERE id = current_setting('clyvora.test.task_assigned')::uuid;
UPDATE public.projects
SET archived_at = pg_catalog.now(),
    archived_by = current_setting('clyvora.test.member_a')::uuid
WHERE id = current_setting('clyvora.test.project_source')::uuid;
INSERT INTO public.department_management_assignments (
  organization_id, department_id, user_id, assigned_by
)
VALUES (
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.department_a')::uuid,
  current_setting('clyvora.test.orphan')::uuid,
  current_setting('clyvora.test.member_a')::uuid
)
ON CONFLICT (organization_id, department_id, user_id)
DO UPDATE SET assigned_by = EXCLUDED.assigned_by;
DO $phase7_attachment_task$
DECLARE
  v_task_id uuid;
BEGIN
  INSERT INTO public.tasks (
    organization_id, project_id, assignee_user_id, title
  )
  VALUES (
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.phase7_matrix_project')::uuid,
    current_setting('clyvora.test.member_a')::uuid,
    'Termination attachment task'
  )
  RETURNING id INTO v_task_id;
  PERFORM set_config(
    'clyvora.test.termination_attachment_task', v_task_id::text, true
  );
END;
$phase7_attachment_task$;
INSERT INTO public.organization_invitations (
  organization_id, invited_email, role_key, token_hash, invited_by
)
VALUES (
  current_setting('clyvora.test.org_a')::uuid,
  'terminated-' || pg_catalog.gen_random_uuid()::text || '@example.test',
  'member',
  pg_catalog.md5(pg_catalog.gen_random_uuid()::text)
    || pg_catalog.md5(pg_catalog.gen_random_uuid()::text),
  current_setting('clyvora.test.member_a')::uuid
);
INSERT INTO public.task_comments (
  organization_id, project_id, task_id, user_id, body
)
VALUES (
  current_setting('clyvora.test.org_a')::uuid,
  current_setting('clyvora.test.project_source')::uuid,
  current_setting('clyvora.test.task_root')::uuid,
  current_setting('clyvora.test.member_a')::uuid,
  'Termination removes former member comment'
);
DO $phase7_attachment_path$
DECLARE
  v_path text := pg_catalog.format(
    '%s/%s/%s',
    current_setting('clyvora.test.org_a'),
    current_setting('clyvora.test.termination_attachment_task'),
    pg_catalog.gen_random_uuid()
  );
BEGIN
  PERFORM set_config('clyvora.test.termination_attachment_path', v_path, true);
  PERFORM set_config(
    'request.jwt.claim.sub', current_setting('clyvora.test.owner_a'), true
  );
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', current_setting('clyvora.test.owner_a'),
      'role', 'authenticated'
    )::text,
    true
  );
  INSERT INTO storage.objects (
    bucket_id, name, owner, owner_id, metadata
  )
  VALUES (
    'task-attachments',
    v_path,
    current_setting('clyvora.test.owner_a')::uuid,
    current_setting('clyvora.test.owner_a'),
    pg_catalog.jsonb_build_object('size', '1', 'mimetype', 'application/pdf')
  );
  INSERT INTO public.task_attachments (
    organization_id, project_id, task_id, uploaded_by, storage_path,
    file_name, mime_type, file_size
  )
  VALUES (
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.phase7_matrix_project')::uuid,
    current_setting('clyvora.test.termination_attachment_task')::uuid,
    current_setting('clyvora.test.owner_a')::uuid,
    v_path,
    'termination-test.pdf',
    'application/pdf',
    1
  );
END;
$phase7_attachment_path$;

DO $phase7_owner_claims$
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
$phase7_owner_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$INSERT INTO public.task_comments (
      organization_id, project_id, task_id, body
    )
    VALUES (
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.phase7_matrix_project')::uuid,
      current_setting('clyvora.test.termination_attachment_task')::uuid,
      'Organization Owner can comment without project membership'
    )$$,
  'An organization Owner with task-management access can comment without project membership'
);
SELECT extensions.throws_ok(
  $$UPDATE public.employees
    SET employment_status = 'terminated'
    WHERE id = current_setting('clyvora.test.employee_owner')::uuid$$,
  '23514'::char(5),
  NULL::text,
  'A direct status update cannot terminate a linked organization member'
);
SELECT extensions.throws_ok(
  $$SELECT public.terminate_employee(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.employee_owner')::uuid,
      'TEST-A-002', 'Owner', 'Alpha', NULL,
      current_setting('clyvora.test.department_a')::uuid, NULL, NULL
    )$$,
  '42501'::char(5),
  NULL::text,
  'An organization Owner must transfer ownership before termination'
);
SELECT extensions.throws_ok(
  $$SELECT public.terminate_employee(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.employee_b')::uuid,
      'TEST-B-001', 'Owner', 'Beta', NULL,
      current_setting('clyvora.test.department_a')::uuid, NULL, NULL
    )$$,
  '42501'::char(5),
  NULL::text,
  'An organization Owner cannot terminate an employee from another tenant'
);
RESET ROLE;
DO $phase7_employee_claims$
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
$phase7_employee_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.terminate_employee(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.employee_owner')::uuid,
      'TEST-A-002', 'Owner', 'Alpha', NULL,
      current_setting('clyvora.test.department_a')::uuid, NULL, NULL
    )$$,
  '42501'::char(5),
  NULL::text,
  'An Employee cannot terminate another organization member'
);
RESET ROLE;
DO $phase7_owner_termination_claims$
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
$phase7_owner_termination_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$SELECT public.terminate_employee(
      current_setting('clyvora.test.org_a')::uuid,
      current_setting('clyvora.test.employee_a')::uuid,
      'TEST-A-001', 'Member', 'Alpha',
      'member-a-' || current_setting('clyvora.test.member_a') || '@example.test',
      current_setting('clyvora.test.department_a')::uuid, NULL, NULL
    )$$,
  'An authorized organization Owner can terminate and deprovision an Employee atomically'
);
RESET ROLE;
SELECT extensions.is(
  (SELECT employment_status
   FROM public.employees
   WHERE id = current_setting('clyvora.test.employee_a')::uuid),
  'terminated'::text,
  'Termination preserves the employee record with terminated status'
);
SELECT extensions.is(
  (SELECT user_id
   FROM public.employees
   WHERE id = current_setting('clyvora.test.employee_a')::uuid),
  NULL::uuid,
  'Termination removes the employee-to-account link'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND user_id = current_setting('clyvora.test.member_a')::uuid),
  0::bigint,
  'Termination revokes organization membership'
);
SELECT extensions.is(
  (SELECT assignee_user_id
   FROM public.tasks
   WHERE id = current_setting('clyvora.test.task_assigned')::uuid),
  NULL::uuid,
  'Termination clears task assignments before project membership removal'
);
SELECT extensions.is(
  (SELECT assignee_user_id
   FROM public.tasks
   WHERE id = current_setting('clyvora.test.termination_attachment_task')::uuid),
  NULL::uuid,
  'Termination unassigns tasks across all project memberships'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.project_memberships
   WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
     AND user_id = current_setting('clyvora.test.member_a')::uuid),
  0::bigint,
  'Termination removes all project memberships'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_comments
   WHERE body = 'Termination removes former member comment'),
  0::bigint,
  'Termination removes comments through the membership cascade'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_activity
   WHERE task_id = current_setting('clyvora.test.task_root')::uuid
     AND event_type = 'comment_deleted'
     AND old_value = 'Termination removes former member comment'),
  1::bigint,
  'Cascaded comment removal is retained in the task audit log'
);
SELECT extensions.is(
  (SELECT archived_by
   FROM public.projects
   WHERE id = current_setting('clyvora.test.project_source')::uuid),
  NULL::uuid,
  'Termination preserves archived projects while clearing removed-member attribution'
);
SELECT extensions.ok(
  EXISTS (
    SELECT 1
    FROM public.organization_invitations
    WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
      AND invited_by IS NULL
  ),
  'Termination preserves invitations and nulls the removed inviter reference'
);
SELECT extensions.ok(
  EXISTS (
    SELECT 1
    FROM public.department_management_assignments
    WHERE organization_id = current_setting('clyvora.test.org_a')::uuid
      AND user_id = current_setting('clyvora.test.orphan')::uuid
      AND assigned_by IS NULL
  ),
  'Termination preserves department assignments and nulls the removed assigner reference'
);
SELECT extensions.ok(
  EXISTS (
    SELECT 1
    FROM public.task_attachments
    WHERE storage_path = current_setting('clyvora.test.termination_attachment_path')
  ),
  'Termination preserves task attachment metadata for authorized project managers'
);
DO $phase7_former_member_claims$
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
$phase7_former_member_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.ok(
  NOT public.has_organization_permission(
    current_setting('clyvora.test.org_a')::uuid, 'tasks:read'
  )
  AND NOT public.can_read_task_attachment(
    current_setting('clyvora.test.org_a')::uuid,
    current_setting('clyvora.test.phase7_matrix_project')::uuid,
    current_setting('clyvora.test.termination_attachment_task')::uuid
  )
  AND NOT public.task_attachment_storage_access(
    current_setting('clyvora.test.termination_attachment_path'), 'read'
  ),
  'A terminated former member cannot access task or attachment data'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.tasks
   WHERE id = current_setting('clyvora.test.task_assigned')::uuid),
  0::bigint,
  'A terminated former member cannot read formerly assigned tasks'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.task_attachments
   WHERE storage_path = current_setting('clyvora.test.termination_attachment_path')),
  0::bigint,
  'A terminated former member cannot read attachment metadata'
);
RESET ROLE;

SELECT * FROM extensions.finish();
ROLLBACK;