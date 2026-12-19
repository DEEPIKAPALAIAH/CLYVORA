BEGIN;

DROP POLICY task_comments_insert ON public.task_comments;
CREATE POLICY task_comments_insert
  ON public.task_comments FOR INSERT TO authenticated
  WITH CHECK (
    user_id = (SELECT auth.uid())
    AND public.has_organization_permission(organization_id, 'tasks:read')
    AND (
      (
        public.is_project_member(organization_id, project_id)
        AND NOT public.has_project_role(
          organization_id, project_id, ARRAY['viewer']::text[]
        )
      )
      OR public.can_manage_project_tasks(organization_id, project_id)
    )
  );

DROP POLICY task_comments_update ON public.task_comments;
CREATE POLICY task_comments_update
  ON public.task_comments FOR UPDATE TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'tasks:read')
    AND (
      public.is_project_member(organization_id, project_id)
      OR public.can_read_project(organization_id, project_id)
    )
    AND (
      public.can_manage_project_tasks(organization_id, project_id)
      OR (
        user_id = (SELECT auth.uid())
        AND NOT public.has_project_role(
          organization_id, project_id, ARRAY['viewer']::text[]
        )
      )
    )
  )
  WITH CHECK (
    public.has_organization_permission(organization_id, 'tasks:read')
    AND (
      public.is_project_member(organization_id, project_id)
      OR public.can_read_project(organization_id, project_id)
    )
    AND (
      public.can_manage_project_tasks(organization_id, project_id)
      OR (
        user_id = (SELECT auth.uid())
        AND NOT public.has_project_role(
          organization_id, project_id, ARRAY['viewer']::text[]
        )
      )
    )
  );

DROP POLICY task_comments_delete ON public.task_comments;
CREATE POLICY task_comments_delete
  ON public.task_comments FOR DELETE TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'tasks:read')
    AND (
      public.is_project_member(organization_id, project_id)
      OR public.can_read_project(organization_id, project_id)
    )
    AND (
      public.can_manage_project_tasks(organization_id, project_id)
      OR (
        user_id = (SELECT auth.uid())
        AND NOT public.has_project_role(
          organization_id, project_id, ARRAY['viewer']::text[]
        )
      )
    )
  );

ALTER TABLE public.department_management_assignments
  ALTER COLUMN assigned_by DROP NOT NULL;
ALTER TABLE public.organization_invitations
  ALTER COLUMN invited_by DROP NOT NULL;

REVOKE UPDATE ON TABLE public.employees
  FROM PUBLIC, anon, authenticated;
GRANT UPDATE (
  employee_number, department_id, manager_employee_id,
  first_name, last_name, work_email, employment_status, hired_on
) ON TABLE public.employees TO authenticated;

CREATE FUNCTION public.prevent_termination_with_active_membership()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.employment_status = 'terminated'
     AND NEW.user_id IS NOT NULL
     AND EXISTS (
       SELECT 1
       FROM public.organization_memberships AS membership
       WHERE membership.organization_id = NEW.organization_id
         AND membership.user_id = NEW.user_id
     ) THEN
    RAISE EXCEPTION 'Use the authorized employee termination operation'
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER employees_prevent_termination_with_active_membership
  BEFORE INSERT OR UPDATE OF employment_status, user_id ON public.employees
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_termination_with_active_membership();

REVOKE ALL ON FUNCTION public.prevent_termination_with_active_membership()
  FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.terminate_employee(
  p_organization_id uuid,
  p_employee_id uuid,
  p_employee_number text,
  p_first_name text,
  p_last_name text,
  p_work_email text,
  p_department_id uuid,
  p_manager_employee_id uuid,
  p_hired_on date
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid := (SELECT auth.uid());
  v_employee_user_id uuid;
  v_old_department_id uuid;
  v_member_role_key text;
BEGIN
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to terminate an employee'
      USING ERRCODE = '28000';
  END IF;

  SELECT employee.user_id, employee.department_id
  INTO v_employee_user_id, v_old_department_id
  FROM public.employees AS employee
  WHERE employee.organization_id = p_organization_id
    AND employee.id = p_employee_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee is not available in this organization'
      USING ERRCODE = '42501';
  END IF;

  IF NOT (
    public.has_organization_permission(p_organization_id, 'employees:manage')
    OR (
      public.has_organization_permission(
        p_organization_id, 'employees:manage_assigned'
      )
      AND v_old_department_id IS NOT NULL
      AND public.is_assigned_department_manager(
        p_organization_id, v_old_department_id
      )
    )
  ) OR NOT (
    public.has_organization_permission(p_organization_id, 'employees:manage')
    OR (
      public.has_organization_permission(
        p_organization_id, 'employees:manage_assigned'
      )
      AND p_department_id IS NOT NULL
      AND public.is_assigned_department_manager(
        p_organization_id, p_department_id
      )
    )
  ) THEN
    RAISE EXCEPTION 'You do not have permission to edit this employee'
      USING ERRCODE = '42501';
  END IF;

  IF v_employee_user_id IS NOT NULL THEN
    SELECT role.role_key
    INTO v_member_role_key
    FROM public.organization_memberships AS membership
    JOIN public.organization_roles AS role
      ON role.organization_id = membership.organization_id
     AND role.id = membership.role_id
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = v_employee_user_id
    FOR UPDATE OF membership;

    IF v_member_role_key = 'owner' THEN
      RAISE EXCEPTION 'Transfer organization ownership before terminating its owner'
        USING ERRCODE = '42501';
    END IF;
    IF v_employee_user_id = v_actor_id THEN
      RAISE EXCEPTION 'You cannot terminate your own organization access'
        USING ERRCODE = '42501';
    END IF;

    UPDATE public.tasks AS task
    SET assignee_user_id = NULL
    WHERE task.organization_id = p_organization_id
      AND task.assignee_user_id = v_employee_user_id
      AND EXISTS (
        SELECT 1
        FROM public.project_memberships AS project_membership
        WHERE project_membership.organization_id = task.organization_id
          AND project_membership.project_id = task.project_id
          AND project_membership.user_id = v_employee_user_id
      );

    UPDATE public.projects
    SET archived_by = NULL
    WHERE organization_id = p_organization_id
      AND archived_by = v_employee_user_id;

    UPDATE public.department_management_assignments
    SET assigned_by = NULL
    WHERE organization_id = p_organization_id
      AND assigned_by = v_employee_user_id;

    UPDATE public.organization_invitations
    SET invited_by = NULL
    WHERE organization_id = p_organization_id
      AND invited_by = v_employee_user_id;

    UPDATE public.employees
    SET user_id = NULL
    WHERE organization_id = p_organization_id
      AND id = p_employee_id;

    DELETE FROM public.organization_memberships
    WHERE organization_id = p_organization_id
      AND user_id = v_employee_user_id;
  END IF;

  UPDATE public.employees
  SET employee_number = p_employee_number,
      first_name = p_first_name,
      last_name = p_last_name,
      work_email = p_work_email,
      department_id = p_department_id,
      manager_employee_id = p_manager_employee_id,
      employment_status = 'terminated',
      hired_on = p_hired_on
  WHERE organization_id = p_organization_id
    AND id = p_employee_id;

  RETURN p_employee_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.terminate_employee(
  uuid, uuid, text, text, text, text, uuid, uuid, date
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.terminate_employee(
  uuid, uuid, text, text, text, text, uuid, uuid, date
) TO authenticated;

COMMIT;
