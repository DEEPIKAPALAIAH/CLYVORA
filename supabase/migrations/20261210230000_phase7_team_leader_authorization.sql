BEGIN;

CREATE OR REPLACE FUNCTION public.can_manage_project_membership(
  p_organization_id uuid,
  p_project_id uuid,
  p_user_id uuid,
  p_old_role text,
  p_new_role text
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_org_owner boolean;
  v_org_admin boolean;
  v_project_owner boolean;
  v_project_manager boolean;
  v_project_team_leader boolean;
  v_department_manager boolean;
BEGIN
  IF p_old_role = 'owner' OR p_new_role = 'owner' THEN
    RETURN false;
  END IF;

  IF p_new_role = 'team_leader'
     AND p_user_id IS NOT NULL
     AND NOT public.organization_user_has_role(
       p_organization_id, p_user_id, 'team_leader'
     ) THEN
    RETURN false;
  END IF;

  v_org_owner := public.has_organization_permission(
    p_organization_id, 'memberships:manage'
  );
  v_org_admin := public.has_organization_permission(
    p_organization_id, 'projects:manage'
  );
  IF v_org_owner THEN
    RETURN true;
  END IF;

  v_project_owner := public.has_project_role(
    p_organization_id, p_project_id, ARRAY['owner']::text[]
  );
  v_project_manager := public.has_project_role(
    p_organization_id, p_project_id, ARRAY['manager']::text[]
  );
  v_project_team_leader :=
    public.has_project_role(
      p_organization_id, p_project_id, ARRAY['team_leader']::text[]
    )
    AND public.organization_user_has_role(
      p_organization_id, (SELECT auth.uid()), 'team_leader'
    );
  SELECT EXISTS (
    SELECT 1
    FROM public.projects AS project
    WHERE project.organization_id = p_organization_id
      AND project.id = p_project_id
      AND project.department_id IS NOT NULL
      AND public.has_organization_permission(
        p_organization_id, 'projects:manage_assigned'
      )
      AND public.is_assigned_department_manager(
        p_organization_id, project.department_id
      )
  )
  INTO v_department_manager;

  IF v_org_admin OR v_project_owner THEN
    RETURN p_old_role IS DISTINCT FROM 'owner'
      AND p_new_role IS DISTINCT FROM 'owner';
  END IF;

  IF v_project_manager OR v_project_team_leader OR v_department_manager THEN
    RETURN (p_old_role IS NULL OR p_old_role IN ('contributor', 'viewer'))
      AND (p_new_role IS NULL OR p_new_role IN ('contributor', 'viewer'));
  END IF;

  RETURN false;
END;
$function$;

CREATE OR REPLACE FUNCTION public.can_manage_project_tasks(
  p_organization_id uuid,
  p_project_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT (
      public.has_organization_permission(p_organization_id, 'tasks:manage')
      AND (
        public.is_project_member(p_organization_id, p_project_id)
        OR public.has_organization_permission(
          p_organization_id, 'projects:manage'
        )
      )
    )
    OR public.can_manage_project(p_organization_id, p_project_id)
    OR (
      public.has_organization_permission(
        p_organization_id, 'tasks:manage_assigned'
      )
      AND public.organization_user_has_role(
        p_organization_id, (SELECT auth.uid()), 'team_leader'
      )
      AND public.has_project_role(
        p_organization_id, p_project_id, ARRAY['team_leader']::text[]
      )
    );
$function$;

CREATE OR REPLACE FUNCTION public.can_coordinate_project(
  p_organization_id uuid,
  p_project_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT public.can_manage_project(p_organization_id, p_project_id)
    OR (
      public.organization_user_has_role(
        p_organization_id, (SELECT auth.uid()), 'team_leader'
      )
      AND public.has_project_role(
        p_organization_id, p_project_id, ARRAY['team_leader']::text[]
      )
    );
$function$;

COMMIT;
