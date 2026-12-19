BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.no_plan();

DO $matrix_users$
DECLARE
  v_owner uuid := gen_random_uuid();
  v_admin uuid := gen_random_uuid();
  v_manager uuid := gen_random_uuid();
  v_team_leader uuid := gen_random_uuid();
  v_employee uuid := gen_random_uuid();
  v_target uuid := gen_random_uuid();
  v_uploader uuid := gen_random_uuid();
  v_add_target uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  SELECT
    actor.user_id,
    'authenticated',
    'authenticated',
    actor.role_key || '-' || actor.user_id::text || '@role-matrix.test',
    '',
    v_now,
    '{"provider":"email","providers":["email"]}'::jsonb,
    '{}'::jsonb,
    v_now,
    v_now
  FROM (
    VALUES
      (v_owner, 'owner'),
      (v_admin, 'admin'),
      (v_manager, 'manager'),
      (v_team_leader, 'team-leader'),
      (v_employee, 'employee'),
      (v_target, 'target'),
      (v_uploader, 'uploader'),
      (v_add_target, 'add-target')
  ) AS actor(user_id, role_key);

  PERFORM set_config('phase7.matrix.owner', v_owner::text, true);
  PERFORM set_config('phase7.matrix.admin', v_admin::text, true);
  PERFORM set_config('phase7.matrix.manager', v_manager::text, true);
  PERFORM set_config('phase7.matrix.team_leader', v_team_leader::text, true);
  PERFORM set_config('phase7.matrix.employee', v_employee::text, true);
  PERFORM set_config('phase7.matrix.target', v_target::text, true);
  PERFORM set_config('phase7.matrix.uploader', v_uploader::text, true);
  PERFORM set_config('phase7.matrix.add_target', v_add_target::text, true);
END;
$matrix_users$;

DO $matrix_owner_claims$
DECLARE
  v_user_id text := current_setting('phase7.matrix.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', v_user_id, 'role', 'authenticated'
    )::text,
    true
  );
END;
$matrix_owner_claims$;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config(
  'phase7.matrix.organization',
  public.create_organization(
    'Phase 7 role/action matrix',
    'role-matrix-' || pg_catalog.replace(gen_random_uuid()::text, '-', '')
  )::text,
  true
);
RESET ROLE;

INSERT INTO public.profiles (user_id)
SELECT user_id
FROM (
  VALUES
    (current_setting('phase7.matrix.admin')::uuid),
    (current_setting('phase7.matrix.manager')::uuid),
    (current_setting('phase7.matrix.team_leader')::uuid),
    (current_setting('phase7.matrix.employee')::uuid),
    (current_setting('phase7.matrix.target')::uuid),
    (current_setting('phase7.matrix.uploader')::uuid),
    (current_setting('phase7.matrix.add_target')::uuid)
) AS profile_users(user_id)
ON CONFLICT (user_id) DO NOTHING;

INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT
  current_setting('phase7.matrix.organization')::uuid,
  actor.user_id,
  role.id
FROM (
  VALUES
    (current_setting('phase7.matrix.admin')::uuid, 'admin'),
    (current_setting('phase7.matrix.manager')::uuid, 'manager'),
    (current_setting('phase7.matrix.team_leader')::uuid, 'team_leader'),
    (current_setting('phase7.matrix.employee')::uuid, 'member'),
    (current_setting('phase7.matrix.target')::uuid, 'member'),
    (current_setting('phase7.matrix.uploader')::uuid, 'member'),
    (current_setting('phase7.matrix.add_target')::uuid, 'member')
) AS actor(user_id, role_key)
JOIN public.organization_roles AS role
  ON role.organization_id = current_setting('phase7.matrix.organization')::uuid
 AND role.role_key = actor.role_key;

INSERT INTO public.departments (organization_id, name)
VALUES
  (current_setting('phase7.matrix.organization')::uuid, 'Assigned manager department'),
  (current_setting('phase7.matrix.organization')::uuid, 'Unassigned department');

DO $matrix_department_ids$
DECLARE
  v_assigned_department_id uuid;
  v_unassigned_department_id uuid;
BEGIN
  SELECT department.id
  INTO v_assigned_department_id
  FROM public.departments AS department
  WHERE department.organization_id =
      current_setting('phase7.matrix.organization')::uuid
    AND department.name = 'Assigned manager department';
  SELECT department.id
  INTO v_unassigned_department_id
  FROM public.departments AS department
  WHERE department.organization_id =
      current_setting('phase7.matrix.organization')::uuid
    AND department.name = 'Unassigned department';

  PERFORM set_config(
    'phase7.matrix.assigned_department',
    v_assigned_department_id::text,
    true
  );
  PERFORM set_config(
    'phase7.matrix.unassigned_department',
    v_unassigned_department_id::text,
    true
  );
END;
$matrix_department_ids$;

INSERT INTO public.employees (
  organization_id, employee_number, user_id, department_id,
  first_name, last_name, work_email
)
SELECT
  current_setting('phase7.matrix.organization')::uuid,
  'MATRIX-' || actor.role_key,
  actor.user_id,
  current_setting('phase7.matrix.assigned_department')::uuid,
  actor.role_key,
  'Matrix',
  actor.role_key || '-' || actor.user_id::text || '@role-matrix.test'
FROM (
  VALUES
    (current_setting('phase7.matrix.owner')::uuid, 'owner'),
    (current_setting('phase7.matrix.admin')::uuid, 'admin'),
    (current_setting('phase7.matrix.manager')::uuid, 'manager'),
    (current_setting('phase7.matrix.team_leader')::uuid, 'team-leader'),
    (current_setting('phase7.matrix.employee')::uuid, 'employee'),
    (current_setting('phase7.matrix.target')::uuid, 'target'),
    (current_setting('phase7.matrix.uploader')::uuid, 'uploader'),
    (current_setting('phase7.matrix.add_target')::uuid, 'add-target')
) AS actor(user_id, role_key);

INSERT INTO public.employees (
  organization_id, employee_number, department_id, first_name, last_name
)
VALUES
  (
    current_setting('phase7.matrix.organization')::uuid,
    'MATRIX-UNLINKED-ASSIGNED',
    current_setting('phase7.matrix.assigned_department')::uuid,
    'Unlinked',
    'Assigned'
  ),
  (
    current_setting('phase7.matrix.organization')::uuid,
    'MATRIX-UNLINKED-OTHER',
    current_setting('phase7.matrix.unassigned_department')::uuid,
    'Unlinked',
    'Other'
  );

INSERT INTO public.department_management_assignments (
  organization_id, department_id, user_id, assigned_by
)
VALUES (
  current_setting('phase7.matrix.organization')::uuid,
  current_setting('phase7.matrix.assigned_department')::uuid,
  current_setting('phase7.matrix.manager')::uuid,
  current_setting('phase7.matrix.owner')::uuid
);

CREATE TEMP TABLE phase7_unlinked_termination_cases (
  organization_role text PRIMARY KEY,
  employee_id uuid NOT NULL,
  employee_number text NOT NULL
);
DO $seed_unlinked_termination_cases$
DECLARE
  v_org_id uuid := current_setting('phase7.matrix.organization')::uuid;
  v_role text;
  v_employee_id uuid;
  v_employee_number text;
BEGIN
  FOREACH v_role IN ARRAY
    ARRAY['owner', 'admin', 'manager', 'team_leader', 'member']::text[]
  LOOP
    v_employee_number := 'TERMINATE-UNLINKED-' || v_role;
    INSERT INTO public.employees (
      organization_id, employee_number, department_id, first_name, last_name
    )
    VALUES (
      v_org_id, v_employee_number,
      current_setting('phase7.matrix.assigned_department')::uuid,
      'Unlinked', v_role
    )
    RETURNING id INTO v_employee_id;
    INSERT INTO phase7_unlinked_termination_cases
    VALUES (v_role, v_employee_id, v_employee_number);
  END LOOP;
END;
$seed_unlinked_termination_cases$;

CREATE TEMP TABLE phase7_role_action_cases (
  organization_role text NOT NULL,
  project_role text NOT NULL,
  actor_id uuid NOT NULL,
  project_id uuid NOT NULL,
  destination_project_id uuid NOT NULL,
  task_id uuid NOT NULL,
  dependency_task_id uuid NOT NULL,
  delete_task_id uuid NOT NULL,
  demotion_task_id uuid NOT NULL,
  actor_comment_id uuid NOT NULL,
  attachment_path text NOT NULL,
  PRIMARY KEY (organization_role, project_role)
);

CREATE TEMP TABLE phase7_role_action_results (
  organization_role text NOT NULL,
  project_role text NOT NULL,
  action text NOT NULL,
  actual boolean NOT NULL,
  expected boolean NOT NULL
);
GRANT SELECT ON phase7_role_action_cases TO authenticated;
GRANT SELECT, INSERT ON phase7_role_action_results TO authenticated;
GRANT SELECT ON phase7_unlinked_termination_cases TO authenticated;

DO $matrix_projects$
DECLARE
  v_org_id uuid := current_setting('phase7.matrix.organization')::uuid;
  v_owner_id uuid := current_setting('phase7.matrix.owner')::uuid;
  v_uploader_id uuid := current_setting('phase7.matrix.uploader')::uuid;
  v_target_id uuid := current_setting('phase7.matrix.target')::uuid;
  v_add_target_id uuid := current_setting('phase7.matrix.add_target')::uuid;
  v_actor_id uuid;
  v_project_id uuid;
  v_destination_project_id uuid;
  v_task_id uuid;
  v_dependency_task_id uuid;
  v_delete_task_id uuid;
  v_demotion_task_id uuid;
  v_comment_id uuid;
  v_attachment_path text;
  v_org_role text;
  v_project_role text;
  v_role_id uuid;
BEGIN
  FOR v_org_role IN
    SELECT pg_catalog.unnest(
      ARRAY['owner', 'admin', 'manager', 'team_leader', 'member']::text[]
    )
  LOOP
    v_actor_id := CASE v_org_role
      WHEN 'owner' THEN v_owner_id
      WHEN 'admin' THEN current_setting('phase7.matrix.admin')::uuid
      WHEN 'manager' THEN current_setting('phase7.matrix.manager')::uuid
      WHEN 'team_leader' THEN current_setting('phase7.matrix.team_leader')::uuid
      ELSE current_setting('phase7.matrix.employee')::uuid
    END;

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
      INSERT INTO public.projects (organization_id, name)
      VALUES (
        v_org_id,
        'Matrix ' || v_org_role || '/' || v_project_role
      )
      RETURNING id INTO v_project_id;

      INSERT INTO public.project_memberships (
        organization_id, project_id, user_id, project_role
      )
      VALUES
        (v_org_id, v_project_id, v_actor_id, v_project_role),
        (v_org_id, v_project_id, v_target_id, 'contributor'),
        (v_org_id, v_project_id, v_uploader_id, 'contributor');

      INSERT INTO public.projects (organization_id, name)
      VALUES (
        v_org_id,
        'Matrix destination ' || v_org_role || '/' || v_project_role
      )
      RETURNING id INTO v_destination_project_id;
      INSERT INTO public.project_memberships (
        organization_id, project_id, user_id, project_role
      )
      VALUES (
        v_org_id, v_destination_project_id, v_actor_id, 'contributor'
      );

      INSERT INTO public.tasks (
        organization_id, project_id, assignee_user_id, title
      )
      VALUES (v_org_id, v_project_id, v_actor_id, 'Matrix assigned task')
      RETURNING id INTO v_task_id;

      INSERT INTO public.tasks (organization_id, project_id, title)
      VALUES (v_org_id, v_project_id, 'Matrix dependency task')
      RETURNING id INTO v_dependency_task_id;

      INSERT INTO public.tasks (organization_id, project_id, title)
      VALUES (v_org_id, v_project_id, 'Matrix deletable task')
      RETURNING id INTO v_delete_task_id;

      INSERT INTO public.tasks (
        organization_id, project_id, assignee_user_id, title
      )
      VALUES (
        v_org_id, v_project_id, v_actor_id, 'Matrix demotion task'
      )
      RETURNING id INTO v_demotion_task_id;

      INSERT INTO public.task_dependencies (
        organization_id, project_id, task_id, depends_on_id
      )
      VALUES (v_org_id, v_project_id, v_task_id, v_dependency_task_id);

      INSERT INTO public.task_comments (
        organization_id, project_id, task_id, user_id, body
      )
      VALUES (
        v_org_id, v_project_id, v_task_id, v_actor_id,
        'Matrix authored comment'
      )
      RETURNING id INTO v_comment_id;

      v_attachment_path := pg_catalog.format(
        '%s/%s/%s',
        v_org_id,
        v_task_id,
        gen_random_uuid()::text
      );
      INSERT INTO storage.objects (
        bucket_id, name, owner, owner_id, metadata
      )
      VALUES (
        'task-attachments',
        v_attachment_path,
        v_uploader_id,
        v_uploader_id::text,
        pg_catalog.jsonb_build_object('size', '24', 'mimetype', 'application/pdf')
      );
      INSERT INTO public.task_attachments (
        organization_id, project_id, task_id, uploaded_by, storage_path,
        file_name, mime_type, file_size
      )
      VALUES (
        v_org_id, v_project_id, v_task_id, v_uploader_id, v_attachment_path,
        'matrix.pdf', 'application/pdf', 24
      );

      INSERT INTO phase7_role_action_cases
      VALUES (
        v_org_role, v_project_role, v_actor_id, v_project_id,
        v_destination_project_id, v_task_id,
        v_dependency_task_id, v_delete_task_id, v_demotion_task_id,
        v_comment_id,
        v_attachment_path
      );
    END LOOP;
  END LOOP;

  SELECT role.id INTO v_role_id
  FROM public.organization_roles AS role
  WHERE role.organization_id = v_org_id
    AND role.role_key = 'member';
  PERFORM set_config(
    'phase7.matrix.employee_role_id', v_role_id::text, true
  );
  PERFORM set_config(
    'phase7.matrix.unlinked_assigned_employee',
    (
      SELECT employee.id::text
      FROM public.employees AS employee
      WHERE employee.organization_id = v_org_id
        AND employee.employee_number = 'MATRIX-UNLINKED-ASSIGNED'
    ),
    true
  );
  PERFORM set_config(
    'phase7.matrix.unlinked_other_employee',
    (
      SELECT employee.id::text
      FROM public.employees AS employee
      WHERE employee.organization_id = v_org_id
        AND employee.employee_number = 'MATRIX-UNLINKED-OTHER'
    ),
    true
  );
END;
$matrix_projects$;

SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM phase7_role_action_cases),
  21::bigint,
  'Only valid organization/project-role pairs are created; project Team Leader requires organization Team Leader'
);

SET LOCAL ROLE authenticated;
DO $phase7_role_action_matrix$
DECLARE
  v_org_id uuid := current_setting('phase7.matrix.organization')::uuid;
  v_target_id uuid := current_setting('phase7.matrix.target')::uuid;
  v_uploader_id uuid := current_setting('phase7.matrix.uploader')::uuid;
  v_add_target_id uuid := current_setting('phase7.matrix.add_target')::uuid;
  v_actor_claim text;
  v_case record;
  v_manage_project boolean;
  v_manage_tasks boolean;
  v_manage_members boolean;
  v_can_comment boolean;
  v_can_update_status boolean;
  v_can_upload boolean;
  v_assign_manager_expected boolean;
  v_assign_owner_expected boolean;
  v_actual boolean;
  v_rows bigint;
  v_new_id uuid;
  v_upload_path text;
BEGIN
  PERFORM set_config('storage.allow_delete_query', 'true', true);
  FOR v_case IN SELECT * FROM phase7_role_action_cases
  LOOP
    v_actor_claim := v_case.actor_id::text;
    PERFORM set_config('request.jwt.claim.sub', v_actor_claim, true);
    PERFORM set_config(
      'request.jwt.claims',
      pg_catalog.jsonb_build_object(
        'sub', v_actor_claim, 'role', 'authenticated'
      )::text,
      true
    );

    v_manage_project :=
      v_case.organization_role = 'owner'
      OR v_case.project_role IN ('owner', 'manager');
    v_manage_tasks :=
      v_case.organization_role = 'owner'
      OR v_case.project_role IN ('owner', 'manager')
      OR (
        v_case.organization_role = 'team_leader'
        AND v_case.project_role = 'team_leader'
      );
    v_manage_members :=
      v_case.organization_role = 'owner'
      OR v_case.project_role IN ('owner', 'manager')
      OR (
        v_case.organization_role = 'team_leader'
        AND v_case.project_role = 'team_leader'
      );
    v_assign_manager_expected :=
      v_case.organization_role = 'owner'
      OR v_case.project_role = 'owner';
    v_assign_owner_expected := v_case.organization_role = 'owner';
    v_can_comment :=
      v_case.organization_role <> 'admin'
      AND (v_manage_tasks OR v_case.project_role <> 'viewer');
    v_can_update_status :=
      v_manage_tasks
      OR (
        v_case.organization_role = 'member'
        AND v_case.project_role <> 'viewer'
      );
    v_can_upload := v_can_update_status;

    SELECT pg_catalog.count(*) > 0
    INTO v_actual
    FROM public.projects
    WHERE organization_id = v_org_id
      AND id = v_case.project_id;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'project read', v_actual,
      v_manage_project OR v_case.organization_role <> 'admin'
    );

    SELECT pg_catalog.count(*) > 0
    INTO v_actual
    FROM public.project_memberships
    WHERE organization_id = v_org_id
      AND project_id = v_case.project_id;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'project membership read', v_actual, true
    );

    SELECT pg_catalog.count(*) > 0
    INTO v_actual
    FROM public.tasks
    WHERE organization_id = v_org_id
      AND id = v_case.task_id;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'task read', v_actual,
      v_manage_tasks OR v_case.organization_role <> 'admin'
    );

    UPDATE public.projects
    SET name = name || ' updated'
    WHERE organization_id = v_org_id
      AND id = v_case.project_id;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'project metadata update', v_rows = 1, v_manage_project
    );

    UPDATE public.project_memberships
    SET project_role = 'viewer'
    WHERE organization_id = v_org_id
      AND project_id = v_case.project_id
      AND user_id = v_target_id;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'project membership role update', v_rows = 1, v_manage_members
    );
    IF v_rows = 1 THEN
      UPDATE public.project_memberships
      SET project_role = 'contributor'
      WHERE organization_id = v_org_id
        AND project_id = v_case.project_id
        AND user_id = v_target_id;
    END IF;

    v_actual := false;
    BEGIN
      INSERT INTO public.project_memberships (
        organization_id, project_id, user_id, project_role
      )
      VALUES (v_org_id, v_case.project_id, v_add_target_id, 'contributor');
      v_actual := true;
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'project membership insert', v_actual, v_manage_members
    );
    IF v_actual THEN
      DELETE FROM public.project_memberships
      WHERE organization_id = v_org_id
        AND project_id = v_case.project_id
        AND user_id = v_add_target_id;
    END IF;

    DELETE FROM public.project_memberships
    WHERE organization_id = v_org_id
      AND project_id = v_case.project_id
      AND user_id = v_target_id;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'project membership delete', v_rows = 1, v_manage_members
    );

    v_actual := false;
    BEGIN
      INSERT INTO public.tasks (organization_id, project_id, title)
      VALUES (v_org_id, v_case.project_id, 'Actor-created matrix task')
      RETURNING id INTO v_new_id;
      v_actual := true;
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'task create', v_actual, v_manage_tasks
    );

    v_actual := false;
    BEGIN
      UPDATE public.tasks
      SET title = title || ' manager edit'
      WHERE organization_id = v_org_id
        AND id = v_case.task_id;
      GET DIAGNOSTICS v_rows = ROW_COUNT;
      v_actual := v_rows = 1;
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'task management update', v_actual, v_manage_tasks
    );

    UPDATE public.tasks
    SET status = 'in_progress'
    WHERE organization_id = v_org_id
      AND id = v_case.task_id;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'assigned task status update', v_rows = 1, v_can_update_status
    );

    DELETE FROM public.tasks
    WHERE organization_id = v_org_id
      AND id = v_case.delete_task_id;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'task delete', v_rows = 1, v_manage_tasks
    );

    v_actual := false;
    BEGIN
      INSERT INTO public.task_comments (
        organization_id, project_id, task_id, body
      )
      VALUES (
        v_org_id, v_case.project_id, v_case.task_id,
        'Actor comment ' || v_case.organization_role || '/' || v_case.project_role
      );
      v_actual := true;
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'comment insert', v_actual, v_can_comment
    );

    UPDATE public.task_comments
    SET body = 'Updated matrix comment'
    WHERE id = v_case.actor_comment_id;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'own comment update', v_rows = 1, v_can_comment
    );

    DELETE FROM public.task_comments
    WHERE id = v_case.actor_comment_id;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'own comment delete', v_rows = 1, v_can_comment
    );

    SELECT pg_catalog.count(*) > 0
    INTO v_actual
    FROM public.task_comments
    WHERE organization_id = v_org_id
      AND task_id = v_case.task_id;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'comment read', v_actual, v_case.organization_role <> 'admin'
    );

    v_actual := false;
    BEGIN
      INSERT INTO public.task_dependencies (
        organization_id, project_id, task_id, depends_on_id
      )
      VALUES (
        v_org_id, v_case.project_id, v_case.demotion_task_id,
        v_case.dependency_task_id
      );
      v_actual := true;
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'dependency insert', v_actual, v_manage_tasks
    );
    IF v_actual THEN
      DELETE FROM public.task_dependencies
      WHERE organization_id = v_org_id
        AND project_id = v_case.project_id
        AND task_id = v_case.demotion_task_id
        AND depends_on_id = v_case.dependency_task_id;
      GET DIAGNOSTICS v_rows = ROW_COUNT;
    ELSE
      v_rows := 0;
    END IF;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'dependency delete', v_rows = 1, v_manage_tasks
    );

    SELECT pg_catalog.count(*) > 0
    INTO v_actual
    FROM public.task_dependencies
    WHERE organization_id = v_org_id
      AND project_id = v_case.project_id
      AND task_id = v_case.task_id;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'dependency read', v_actual,
      v_manage_tasks OR v_case.organization_role <> 'admin'
    );

    SELECT pg_catalog.count(*) > 0
    INTO v_actual
    FROM public.task_activity
    WHERE organization_id = v_org_id
      AND project_id = v_case.project_id
      AND task_id = v_case.task_id;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'activity read', v_actual, v_case.organization_role <> 'admin'
    );

    SELECT pg_catalog.count(*) > 0
    INTO v_actual
    FROM public.task_attachments
    WHERE organization_id = v_org_id
      AND project_id = v_case.project_id
      AND task_id = v_case.task_id;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'attachment metadata read', v_actual,
      v_manage_tasks OR v_case.organization_role <> 'admin'
    );

    SELECT pg_catalog.count(*) > 0
    INTO v_actual
    FROM storage.objects
    WHERE bucket_id = 'task-attachments'
      AND name = v_case.attachment_path;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'attachment download through Storage RLS', v_actual,
      v_manage_tasks OR v_case.organization_role <> 'admin'
    );

    v_upload_path := pg_catalog.format(
      '%s/%s/%s',
      v_org_id,
      v_case.task_id,
      gen_random_uuid()::text
    );
    v_actual := false;
    BEGIN
      INSERT INTO storage.objects (
        bucket_id, name, owner, owner_id, metadata
      )
      VALUES (
        'task-attachments',
        v_upload_path,
        v_case.actor_id,
        v_case.actor_id::text,
        pg_catalog.jsonb_build_object('size', '24', 'mimetype', 'application/pdf')
      );
      v_actual := true;
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'attachment upload through Storage RLS', v_actual, v_can_upload
    );
    IF v_actual THEN
      INSERT INTO public.task_attachments (
        organization_id, project_id, task_id, uploaded_by, storage_path,
        file_name, mime_type, file_size
      )
      VALUES (
        v_org_id, v_case.project_id, v_case.task_id, v_case.actor_id,
        v_upload_path, 'actor-upload.pdf', 'application/pdf', 24
      );
      DELETE FROM storage.objects
      WHERE bucket_id = 'task-attachments'
        AND name = v_upload_path;
      GET DIAGNOSTICS v_rows = ROW_COUNT;
    ELSE
      v_rows := 0;
    END IF;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'uploaded attachment deletion through Storage RLS',
      v_rows = 1, v_can_upload
    );

    DELETE FROM storage.objects
    WHERE bucket_id = 'task-attachments'
      AND name = v_case.attachment_path;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'other user attachment deletion through Storage RLS',
      v_rows = 1, v_manage_tasks
    );

    v_actual := false;
    BEGIN
      UPDATE public.tasks
      SET assignee_user_id = v_uploader_id
      WHERE organization_id = v_org_id
        AND id = v_case.task_id;
      GET DIAGNOSTICS v_rows = ROW_COUNT;
      v_actual := v_rows = 1;
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'task assignee reassignment', v_actual, v_manage_tasks
    );
    IF v_actual THEN
      UPDATE public.tasks
      SET assignee_user_id = v_case.actor_id
      WHERE organization_id = v_org_id
        AND id = v_case.task_id;
    END IF;

    v_actual := false;
    BEGIN
      PERFORM public.set_project_manager(
        v_org_id, v_case.project_id, v_target_id
      );
      v_actual := EXISTS (
        SELECT 1
        FROM public.project_memberships AS membership
        WHERE membership.organization_id = v_org_id
          AND membership.project_id = v_case.project_id
          AND membership.user_id = v_target_id
          AND membership.project_role = 'manager'
      );
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'set project manager RPC', v_actual, v_assign_manager_expected
    );

    v_actual := false;
    BEGIN
      PERFORM public.set_project_owner(
        v_org_id, v_case.project_id, v_target_id
      );
      v_actual := EXISTS (
        SELECT 1
        FROM public.project_memberships AS membership
        WHERE membership.organization_id = v_org_id
          AND membership.project_id = v_case.project_id
          AND membership.user_id = v_target_id
          AND membership.project_role = 'owner'
      );
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'set project owner RPC', v_actual, v_assign_owner_expected
    );

    v_actual := false;
    BEGIN
      PERFORM public.reassign_task(
        v_case.demotion_task_id, v_case.destination_project_id
      );
      v_actual := EXISTS (
        SELECT 1
        FROM public.tasks AS task
        WHERE task.organization_id = v_org_id
          AND task.id = v_case.demotion_task_id
          AND task.project_id = v_case.destination_project_id
      );
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_role_action_results
    VALUES (
      v_case.organization_role, v_case.project_role,
      'cross-project task transfer RPC', v_actual,
      v_case.organization_role = 'owner'
    );
  END LOOP;
END;
$phase7_role_action_matrix$;

SELECT extensions.ok(
  actual = expected,
  pg_catalog.format(
    'Role/action matrix: organization %s, project %s, action %s',
    organization_role, project_role, action
  )
)
FROM phase7_role_action_results
ORDER BY organization_role, project_role, action;

RESET ROLE;
DO $matrix_invalid_team_leader_claims$
DECLARE
  v_user_id text := current_setting('phase7.matrix.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', v_user_id, 'role', 'authenticated'
    )::text,
    true
  );
END;
$matrix_invalid_team_leader_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.organization_user_has_role(
      current_setting('phase7.matrix.organization')::uuid,
      current_setting('phase7.matrix.manager')::uuid,
      'manager'
    )$$,
  '42501'::char(5),
  NULL::text,
  'Authenticated clients cannot query arbitrary organization role membership'
);
DELETE FROM public.department_management_assignments
WHERE organization_id = current_setting('phase7.matrix.organization')::uuid
  AND department_id =
      current_setting('phase7.matrix.assigned_department')::uuid
  AND user_id = current_setting('phase7.matrix.manager')::uuid;
INSERT INTO public.department_management_assignments (
  organization_id, department_id, user_id, assigned_by
)
VALUES (
  current_setting('phase7.matrix.organization')::uuid,
  current_setting('phase7.matrix.assigned_department')::uuid,
  current_setting('phase7.matrix.manager')::uuid,
  current_setting('phase7.matrix.owner')::uuid
);
SELECT extensions.ok(
  EXISTS (
    SELECT 1
    FROM public.department_management_assignments AS assignment
    WHERE assignment.organization_id =
        current_setting('phase7.matrix.organization')::uuid
      AND assignment.department_id =
        current_setting('phase7.matrix.assigned_department')::uuid
      AND assignment.user_id = current_setting('phase7.matrix.manager')::uuid
  ),
  'The replacement RLS check still allows assigning an organization Manager'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.department_management_assignments (
      organization_id, department_id, user_id, assigned_by
    )
    VALUES (
      current_setting('phase7.matrix.organization')::uuid,
      current_setting('phase7.matrix.assigned_department')::uuid,
      current_setting('phase7.matrix.employee')::uuid,
      current_setting('phase7.matrix.owner')::uuid
    )$$,
  '42501'::char(5),
  NULL::text,
  'The replacement RLS check rejects assigning an organization Member'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.project_memberships (
      organization_id, project_id, user_id, project_role
    )
    VALUES (
      current_setting('phase7.matrix.organization')::uuid,
      (
        SELECT project_id
        FROM phase7_role_action_cases
        WHERE organization_role = 'owner'
          AND project_role = 'owner'
      ),
      current_setting('phase7.matrix.add_target')::uuid,
      'team_leader'
    )$$,
  '42501'::char(5),
  NULL::text,
  'A project Owner cannot assign project Team Leader to an organization Employee'
);

CREATE TEMP TABLE phase7_organization_action_results (
  organization_role text NOT NULL,
  action text NOT NULL,
  actual boolean NOT NULL,
  expected boolean NOT NULL
);
GRANT SELECT, INSERT ON phase7_organization_action_results TO authenticated;
SET LOCAL ROLE authenticated;

DO $phase7_organization_action_matrix$
DECLARE
  v_org_id uuid := current_setting('phase7.matrix.organization')::uuid;
  v_manager_id uuid := current_setting('phase7.matrix.manager')::uuid;
  v_team_leader_id uuid := current_setting('phase7.matrix.team_leader')::uuid;
  v_employee_id uuid := current_setting('phase7.matrix.employee')::uuid;
  v_target_id uuid := current_setting('phase7.matrix.target')::uuid;
  v_role record;
  v_actor text;
  v_expected boolean;
  v_actual boolean;
  v_rows bigint;
  v_employee_number text;
  v_employee_id_to_terminate uuid;
BEGIN
  FOR v_role IN
    SELECT *
    FROM (
      VALUES
        ('owner', current_setting('phase7.matrix.owner')::uuid),
        ('admin', current_setting('phase7.matrix.admin')::uuid),
        ('manager', v_manager_id),
        ('team_leader', v_team_leader_id),
        ('member', v_employee_id)
    ) AS roles(role_key, user_id)
  LOOP
    v_actor := v_role.user_id::text;
    PERFORM set_config('request.jwt.claim.sub', v_actor, true);
    PERFORM set_config(
      'request.jwt.claims',
      pg_catalog.jsonb_build_object(
        'sub', v_actor, 'role', 'authenticated'
      )::text,
      true
    );
    v_expected := v_role.role_key IN ('owner', 'manager');

    SELECT pg_catalog.count(*) > 0
    INTO v_actual
    FROM public.organization_memberships AS membership
    WHERE membership.organization_id = v_org_id
      AND membership.user_id = v_target_id;
    INSERT INTO phase7_organization_action_results
    VALUES (
      v_role.role_key, 'organization membership read',
      v_actual, true
    );

    SELECT pg_catalog.count(*) > 0
    INTO v_actual
    FROM public.employees AS employee
    WHERE employee.organization_id = v_org_id
      AND employee.user_id = v_role.user_id;
    INSERT INTO phase7_organization_action_results
    VALUES (
      v_role.role_key, 'own employee record read',
      v_actual, true
    );

    SELECT pg_catalog.count(*) > 0
    INTO v_actual
    FROM public.employees AS employee
    WHERE employee.organization_id = v_org_id
      AND employee.employee_number = 'MATRIX-UNLINKED-ASSIGNED';
    INSERT INTO phase7_organization_action_results
    VALUES (
      v_role.role_key, 'assigned department employee read',
      v_actual, v_expected
    );

    SELECT pg_catalog.count(*) > 0
    INTO v_actual
    FROM public.employees AS employee
    WHERE employee.organization_id = v_org_id
      AND employee.employee_number = 'MATRIX-UNLINKED-OTHER';
    INSERT INTO phase7_organization_action_results
    VALUES (
      v_role.role_key, 'unassigned department employee read',
      v_actual, v_role.role_key = 'owner'
    );

    UPDATE public.employees
    SET first_name = first_name || ' updated'
    WHERE organization_id = v_org_id
      AND employee_number = 'MATRIX-UNLINKED-ASSIGNED';
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    INSERT INTO phase7_organization_action_results
    VALUES (
      v_role.role_key, 'employee update in assigned department',
      v_rows = 1, v_expected
    );

    UPDATE public.employees
    SET first_name = first_name || ' updated'
    WHERE organization_id = v_org_id
      AND employee_number = 'MATRIX-UNLINKED-OTHER';
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    INSERT INTO phase7_organization_action_results
    VALUES (
      v_role.role_key, 'employee update outside assigned department',
      v_rows = 1, v_role.role_key = 'owner'
    );

    v_actual := false;
    BEGIN
      PERFORM public.set_organization_member_role(
        v_org_id, v_target_id, 'member'
      );
      v_actual := true;
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_organization_action_results
    VALUES (
      v_role.role_key, 'organization role assignment RPC',
      v_actual, v_role.role_key = 'owner'
    );

    SELECT employee.employee_id, employee.employee_number
    INTO v_employee_id_to_terminate, v_employee_number
    FROM phase7_unlinked_termination_cases AS employee
    WHERE employee.organization_role = v_role.role_key;

    v_actual := false;
    BEGIN
      PERFORM public.terminate_employee(
        v_org_id,
        v_employee_id_to_terminate,
        v_employee_number,
        'Unlinked',
        v_role.role_key,
        NULL,
        current_setting('phase7.matrix.assigned_department')::uuid,
        NULL,
        NULL
      );
      v_actual := true;
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_organization_action_results
    VALUES (
      v_role.role_key, 'unlinked employee termination in assigned department',
      v_actual, v_expected
    );
  END LOOP;
END;
$phase7_organization_action_matrix$;

SELECT extensions.ok(
  actual = expected,
  pg_catalog.format(
    'Organization role/action matrix: role %s, action %s',
    organization_role, action
  )
)
FROM phase7_organization_action_results
ORDER BY organization_role, action;

SELECT extensions.ok(
  NOT pg_catalog.has_table_privilege(
    'authenticated', 'public.organization_memberships', 'INSERT'
  )
  AND NOT pg_catalog.has_table_privilege(
    'authenticated', 'public.organization_memberships', 'UPDATE'
  )
  AND NOT pg_catalog.has_table_privilege(
    'authenticated', 'public.organization_memberships', 'DELETE'
  ),
  'Organization membership writes remain unavailable directly to every authenticated role'
);

DO $phase7_linked_member_revocation_matrix$
DECLARE
  v_org_id uuid := current_setting('phase7.matrix.organization')::uuid;
  v_employee_id uuid := current_setting('phase7.matrix.employee')::uuid;
  v_employee_hr_id uuid;
  v_role record;
  v_actor text;
  v_actual boolean;
BEGIN
  SELECT employee.id INTO v_employee_hr_id
  FROM public.employees AS employee
  WHERE employee.organization_id = v_org_id
    AND employee.user_id = v_employee_id;

  FOR v_role IN
    SELECT *
    FROM (
      VALUES
        ('admin', current_setting('phase7.matrix.admin')::uuid),
        ('manager', current_setting('phase7.matrix.manager')::uuid),
        ('team_leader', current_setting('phase7.matrix.team_leader')::uuid),
        ('member', v_employee_id)
    ) AS roles(role_key, user_id)
  LOOP
    v_actor := v_role.user_id::text;
    PERFORM set_config('request.jwt.claim.sub', v_actor, true);
    PERFORM set_config(
      'request.jwt.claims',
      pg_catalog.jsonb_build_object(
        'sub', v_actor, 'role', 'authenticated'
      )::text,
      true
    );
    v_actual := false;
    BEGIN
      PERFORM public.terminate_employee(
        v_org_id,
        v_employee_hr_id,
        'MATRIX-employee',
        'employee',
        'Matrix',
        NULL,
        current_setting('phase7.matrix.assigned_department')::uuid,
        NULL,
        NULL
      );
      v_actual := true;
    EXCEPTION
      WHEN insufficient_privilege THEN
        v_actual := false;
    END;
    INSERT INTO phase7_organization_action_results
    VALUES (
      v_role.role_key, 'linked member access revocation',
      v_actual, false
    );
  END LOOP;
END;
$phase7_linked_member_revocation_matrix$;

SELECT extensions.ok(
  actual = expected,
  pg_catalog.format(
    'Linked-member revocation is Owner-only: role %s, action %s',
    organization_role, action
  )
)
FROM phase7_organization_action_results
WHERE action = 'linked member access revocation'
ORDER BY organization_role;

DO $phase7_team_leader_demotion$
DECLARE
  v_org_id uuid := current_setting('phase7.matrix.organization')::uuid;
  v_owner_id uuid := current_setting('phase7.matrix.owner')::uuid;
  v_team_leader_id uuid := current_setting('phase7.matrix.team_leader')::uuid;
  v_role record;
  v_actor text;
  v_case record;
  v_rows bigint;
  v_actual boolean;
BEGIN
  PERFORM set_config('storage.allow_delete_query', 'true', true);
  PERFORM set_config('request.jwt.claim.sub', v_owner_id::text, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', v_owner_id, 'role', 'authenticated'
    )::text,
    true
  );
  PERFORM public.set_organization_member_role(
    v_org_id, v_team_leader_id, 'member'
  );

  SELECT *
  INTO v_case
  FROM phase7_role_action_cases
  WHERE organization_role = 'team_leader'
    AND project_role = 'team_leader';

  v_actor := v_team_leader_id::text;
  PERFORM set_config('request.jwt.claim.sub', v_actor, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', v_actor, 'role', 'authenticated'
    )::text,
    true
  );

  SELECT membership.project_role
  INTO v_role
  FROM public.project_memberships AS membership
  WHERE membership.organization_id = v_org_id
    AND membership.project_id = v_case.project_id
    AND membership.user_id = v_team_leader_id;
  INSERT INTO phase7_organization_action_results
  VALUES (
    'team_leader', 'demotion preserves project membership role',
    v_role.project_role = 'team_leader', true
  );

  UPDATE public.projects
  SET name = name || ' demoted'
  WHERE organization_id = v_org_id
    AND id = v_case.project_id;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  INSERT INTO phase7_organization_action_results
  VALUES (
    'team_leader', 'demoted team leader project metadata update',
    v_rows = 1, false
  );

  v_actual := false;
  BEGIN
    INSERT INTO public.tasks (organization_id, project_id, title)
    VALUES (v_org_id, v_case.project_id, 'Demoted TL cannot manage tasks');
    v_actual := true;
  EXCEPTION
    WHEN insufficient_privilege THEN
      v_actual := false;
  END;
  INSERT INTO phase7_organization_action_results
  VALUES (
    'team_leader', 'demoted team leader task create',
    v_actual, false
  );

  UPDATE public.tasks
  SET status = 'in_progress'
  WHERE organization_id = v_org_id
    AND id = v_case.task_id;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  INSERT INTO phase7_organization_action_results
  VALUES (
    'team_leader', 'demoted employee can update own assigned task status',
    v_rows = 1, true
  );

  UPDATE public.project_memberships
  SET project_role = 'viewer'
  WHERE organization_id = v_org_id
    AND project_id = v_case.project_id
    AND user_id = current_setting('phase7.matrix.target')::uuid;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  INSERT INTO phase7_organization_action_results
  VALUES (
    'team_leader', 'demoted team leader project membership management',
    v_rows = 1, false
  );

  INSERT INTO public.task_comments (
    organization_id, project_id, task_id, body
  )
  VALUES (
    v_org_id, v_case.project_id, v_case.task_id,
    'Demoted Team Leader can still comment as a non-Viewer member'
  );
  INSERT INTO phase7_organization_action_results
  VALUES (
    'team_leader', 'demoted team leader comment insert',
    true, true
  );

  PERFORM set_config(
    'phase7.matrix.demoted_attachment_path',
    pg_catalog.format(
      '%s/%s/%s',
      v_org_id, v_case.task_id, gen_random_uuid()::text
    ),
    true
  );
  INSERT INTO storage.objects (
    bucket_id, name, owner, owner_id, metadata
  )
  VALUES (
    'task-attachments',
    current_setting('phase7.matrix.demoted_attachment_path'),
    v_team_leader_id,
    v_team_leader_id::text,
    pg_catalog.jsonb_build_object('size', '24', 'mimetype', 'application/pdf')
  );
  INSERT INTO public.task_attachments (
    organization_id, project_id, task_id, uploaded_by, storage_path,
    file_name, mime_type, file_size
  )
  VALUES (
    v_org_id, v_case.project_id, v_case.task_id, v_team_leader_id,
    current_setting('phase7.matrix.demoted_attachment_path'),
    'demoted-employee.pdf', 'application/pdf', 24
  );
  DELETE FROM storage.objects
  WHERE bucket_id = 'task-attachments'
    AND name = current_setting('phase7.matrix.demoted_attachment_path');
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  INSERT INTO phase7_organization_action_results
  VALUES (
    'team_leader', 'demoted employee upload and delete own attachment',
    v_rows = 1, true
  );
END;
$phase7_team_leader_demotion$;

DO $phase7_project_member_removal$
DECLARE
  v_org_id uuid := current_setting('phase7.matrix.organization')::uuid;
  v_owner_id uuid := current_setting('phase7.matrix.owner')::uuid;
  v_employee_id uuid := current_setting('phase7.matrix.employee')::uuid;
  v_case record;
  v_rows bigint;
  v_actual boolean;
  v_actual_insert boolean;
  v_path text;
BEGIN
  PERFORM set_config('storage.allow_delete_query', 'true', true);
  SELECT *
  INTO v_case
  FROM phase7_role_action_cases
  WHERE organization_role = 'member'
    AND project_role = 'contributor';

  PERFORM set_config('request.jwt.claim.sub', v_owner_id::text, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', v_owner_id, 'role', 'authenticated'
    )::text,
    true
  );
  UPDATE public.tasks
  SET assignee_user_id = NULL
  WHERE organization_id = v_org_id
    AND project_id = v_case.project_id
    AND assignee_user_id = v_employee_id;
  DELETE FROM public.project_memberships
  WHERE organization_id = v_org_id
    AND project_id = v_case.project_id
    AND user_id = v_employee_id;

  PERFORM set_config('request.jwt.claim.sub', v_employee_id::text, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', v_employee_id, 'role', 'authenticated'
    )::text,
    true
  );

  SELECT pg_catalog.count(*) > 0
  INTO v_actual
  FROM public.tasks
  WHERE organization_id = v_org_id
    AND id = v_case.task_id;
  INSERT INTO phase7_organization_action_results
  VALUES ('member', 'former project member task read', v_actual, false);

  SELECT pg_catalog.count(*) > 0
  INTO v_actual
  FROM public.task_comments
  WHERE organization_id = v_org_id
    AND task_id = v_case.task_id;
  INSERT INTO phase7_organization_action_results
  VALUES ('member', 'former project member comment read', v_actual, false);

  UPDATE public.task_comments
  SET body = 'Former project member edit denied'
  WHERE id = v_case.actor_comment_id;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  INSERT INTO phase7_organization_action_results
  VALUES (
    'member', 'former project member comment update',
    v_rows = 1, false
  );

  DELETE FROM public.task_comments
  WHERE id = v_case.actor_comment_id;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  INSERT INTO phase7_organization_action_results
  VALUES (
    'member', 'former project member comment delete',
    v_rows = 1, false
  );

  SELECT pg_catalog.count(*) > 0
  INTO v_actual
  FROM public.task_dependencies
  WHERE organization_id = v_org_id
    AND project_id = v_case.project_id;
  INSERT INTO phase7_organization_action_results
  VALUES ('member', 'former project member dependency read', v_actual, false);

  SELECT pg_catalog.count(*) > 0
  INTO v_actual
  FROM storage.objects
  WHERE bucket_id = 'task-attachments'
    AND name = v_case.attachment_path;
  INSERT INTO phase7_organization_action_results
  VALUES ('member', 'former project member attachment download', v_actual, false);

  v_actual := public.task_attachment_storage_access(
    v_case.attachment_path, 'upload'
  );
  INSERT INTO phase7_organization_action_results
  VALUES ('member', 'former project member attachment upload', v_actual, false);

  v_path := pg_catalog.format(
    '%s/%s/%s',
    v_org_id, v_case.task_id, gen_random_uuid()::text
  );
  v_actual_insert := false;
  BEGIN
    INSERT INTO storage.objects (
      bucket_id, name, owner, owner_id, metadata
    )
    VALUES (
      'task-attachments',
      v_path,
      v_employee_id,
      v_employee_id::text,
      pg_catalog.jsonb_build_object('size', '24', 'mimetype', 'application/pdf')
    );
    v_actual_insert := true;
  EXCEPTION
    WHEN insufficient_privilege THEN
      v_actual_insert := false;
  END;
  INSERT INTO phase7_organization_action_results
  VALUES (
    'member', 'former project member Storage upload policy',
    v_actual_insert, false
  );

  DELETE FROM storage.objects
  WHERE bucket_id = 'task-attachments'
    AND name = v_case.attachment_path;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  INSERT INTO phase7_organization_action_results
  VALUES (
    'member', 'former project member attachment deletion',
    v_rows = 1, false
  );
END;
$phase7_project_member_removal$;

DO $phase7_owner_terminates_member$
DECLARE
  v_org_id uuid := current_setting('phase7.matrix.organization')::uuid;
  v_owner_id uuid := current_setting('phase7.matrix.owner')::uuid;
  v_employee_id uuid := current_setting('phase7.matrix.employee')::uuid;
  v_employee_hr_id uuid;
  v_case record;
  v_result uuid;
  v_rows bigint;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_owner_id::text, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', v_owner_id, 'role', 'authenticated'
    )::text,
    true
  );

  SELECT employee.id INTO v_employee_hr_id
  FROM public.employees AS employee
  WHERE employee.organization_id = v_org_id
    AND employee.user_id = v_employee_id;

  SELECT * INTO v_case
  FROM phase7_role_action_cases
  WHERE organization_role = 'member'
    AND project_role = 'viewer';

  v_result := public.terminate_employee(
    v_org_id,
    v_employee_hr_id,
    'MATRIX-employee',
    'employee',
    'Matrix',
    NULL,
    current_setting('phase7.matrix.assigned_department')::uuid,
    NULL,
    NULL
  );
  INSERT INTO phase7_organization_action_results
  VALUES (
    'owner', 'linked employee termination RPC', v_result = v_employee_hr_id, true
  );

  PERFORM set_config('request.jwt.claim.sub', v_employee_id::text, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', v_employee_id, 'role', 'authenticated'
    )::text,
    true
  );

  INSERT INTO phase7_organization_action_results
  VALUES (
    'member', 'former organization member has no tasks:read permission',
    NOT public.has_organization_permission(v_org_id, 'tasks:read'), true
  );
  INSERT INTO phase7_organization_action_results
  VALUES (
    'member', 'former organization member task read',
    NOT EXISTS (
      SELECT 1 FROM public.tasks
      WHERE organization_id = v_org_id AND id = v_case.task_id
    ),
    true
  );
  INSERT INTO phase7_organization_action_results
  VALUES (
    'member', 'former organization member comment read',
    NOT EXISTS (
      SELECT 1 FROM public.task_comments
      WHERE organization_id = v_org_id AND task_id = v_case.task_id
    ),
    true
  );
  INSERT INTO phase7_organization_action_results
  VALUES (
    'member', 'former organization member dependency read',
    NOT EXISTS (
      SELECT 1 FROM public.task_dependencies
      WHERE organization_id = v_org_id AND project_id = v_case.project_id
    ),
    true
  );
  INSERT INTO phase7_organization_action_results
  VALUES (
    'member', 'former organization member attachment access',
    NOT public.can_read_task_attachment(
      v_org_id, v_case.project_id, v_case.task_id
    )
    AND NOT public.task_attachment_storage_access(
      v_case.attachment_path, 'read'
    )
    AND NOT public.task_attachment_storage_access(
      v_case.attachment_path, 'delete'
    ),
    true
  );
  INSERT INTO phase7_organization_action_results
  VALUES (
    'member', 'former organization member attachment metadata read',
    NOT EXISTS (
      SELECT 1
      FROM public.task_attachments
      WHERE storage_path = v_case.attachment_path
    ),
    true
  );
  INSERT INTO phase7_organization_action_results
  VALUES (
    'member', 'former organization member Storage download',
    NOT EXISTS (
      SELECT 1
      FROM storage.objects
      WHERE bucket_id = 'task-attachments'
        AND name = v_case.attachment_path
    ),
    true
  );
  DELETE FROM storage.objects
  WHERE bucket_id = 'task-attachments'
    AND name = v_case.attachment_path;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  INSERT INTO phase7_organization_action_results
  VALUES (
    'member', 'former organization member Storage deletion',
    v_rows = 1, false
  );
END;
$phase7_owner_terminates_member$;

SELECT extensions.ok(
  actual = expected,
  pg_catalog.format(
    'Lifecycle and organization authorization: role %s, action %s',
    organization_role, action
  )
)
FROM phase7_organization_action_results
ORDER BY organization_role, action;

SELECT * FROM extensions.finish();
ROLLBACK;
