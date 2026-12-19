BEGIN;

REVOKE ALL ON FUNCTION public.organization_user_has_role(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;

DROP POLICY department_management_assignments_insert
  ON public.department_management_assignments;
CREATE POLICY department_management_assignments_insert
  ON public.department_management_assignments FOR INSERT TO authenticated
  WITH CHECK (
    public.has_organization_permission(organization_id, 'departments:manage')
    AND assigned_by = (SELECT auth.uid())
    AND EXISTS (
      SELECT 1
      FROM public.organization_memberships AS target_membership
      JOIN public.organization_roles AS target_role
        ON target_role.organization_id = target_membership.organization_id
       AND target_role.id = target_membership.role_id
      WHERE target_membership.organization_id =
              department_management_assignments.organization_id
        AND target_membership.user_id =
              department_management_assignments.user_id
        AND target_role.role_key = 'manager'
    )
  );

ALTER TABLE public.project_memberships
  ADD COLUMN can_comment boolean NOT NULL DEFAULT false,
  ADD CONSTRAINT project_memberships_comment_viewer_only
    CHECK (NOT can_comment OR project_role = 'viewer');

CREATE FUNCTION public.clear_non_viewer_comment_permission()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NEW.project_role <> 'viewer' THEN
    NEW.can_comment := false;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER project_memberships_clear_non_viewer_comment_permission
  BEFORE INSERT OR UPDATE ON public.project_memberships
  FOR EACH ROW EXECUTE FUNCTION public.clear_non_viewer_comment_permission();

REVOKE ALL ON FUNCTION public.clear_non_viewer_comment_permission()
  FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.can_comment_on_project(
  p_organization_id uuid,
  p_project_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT public.has_organization_permission(
    p_organization_id, 'tasks:read'
  )
  AND EXISTS (
    SELECT 1
    FROM public.project_memberships AS membership
    WHERE membership.organization_id = p_organization_id
      AND membership.project_id = p_project_id
      AND membership.user_id = (SELECT auth.uid())
      AND membership.project_role = 'viewer'
      AND membership.can_comment
  );
$function$;

REVOKE ALL ON FUNCTION public.can_comment_on_project(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.can_comment_on_project(uuid, uuid)
  TO authenticated;

CREATE FUNCTION public.set_project_member_comment_permission(
  p_organization_id uuid,
  p_project_id uuid,
  p_user_id uuid,
  p_can_comment boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'Authentication is required'
      USING ERRCODE = '28000';
  END IF;
  IF p_user_id IS NULL OR p_can_comment IS NULL THEN
    RAISE EXCEPTION 'A member and comment permission value are required'
      USING ERRCODE = '22023';
  END IF;
  IF NOT public.has_project_role(
    p_organization_id,
    p_project_id,
    ARRAY['owner', 'manager']::text[]
  ) THEN
    RAISE EXCEPTION 'Only a project Owner or Manager can change Viewer comment access'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.project_memberships
  SET can_comment = p_can_comment
  WHERE organization_id = p_organization_id
    AND project_id = p_project_id
    AND user_id = p_user_id
    AND project_role = 'viewer';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'The target is not a Viewer on this project'
      USING ERRCODE = '42501';
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION
  public.set_project_member_comment_permission(uuid, uuid, uuid, boolean)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.set_project_member_comment_permission(uuid, uuid, uuid, boolean)
  TO authenticated;

DROP POLICY project_memberships_insert ON public.project_memberships;
CREATE POLICY project_memberships_insert
  ON public.project_memberships FOR INSERT TO authenticated
  WITH CHECK (
    NOT can_comment
    AND public.can_manage_project_membership(
      organization_id, project_id, user_id, NULL, project_role
    )
  );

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
      OR public.can_comment_on_project(organization_id, project_id)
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
      (
        user_id = (SELECT auth.uid())
        AND (
          NOT public.has_project_role(
            organization_id, project_id, ARRAY['viewer']::text[]
          )
          OR public.can_comment_on_project(organization_id, project_id)
          OR public.can_manage_project_tasks(organization_id, project_id)
        )
      )
      OR (
        public.can_manage_project_tasks(organization_id, project_id)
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
      (
        user_id = (SELECT auth.uid())
        AND (
          NOT public.has_project_role(
            organization_id, project_id, ARRAY['viewer']::text[]
          )
          OR public.can_comment_on_project(organization_id, project_id)
          OR public.can_manage_project_tasks(organization_id, project_id)
        )
      )
      OR (
        public.can_manage_project_tasks(organization_id, project_id)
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
      (
        user_id = (SELECT auth.uid())
        AND (
          NOT public.has_project_role(
            organization_id, project_id, ARRAY['viewer']::text[]
          )
          OR public.can_comment_on_project(organization_id, project_id)
          OR public.can_manage_project_tasks(organization_id, project_id)
        )
      )
      OR (
        public.can_manage_project_tasks(organization_id, project_id)
        AND NOT public.has_project_role(
          organization_id, project_id, ARRAY['viewer']::text[]
        )
      )
    )
  );

COMMIT;
