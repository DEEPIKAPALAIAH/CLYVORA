-- Delete projects only through a permission-checked RPC after attachment cleanup.
BEGIN;

CREATE FUNCTION public.delete_project_after_attachment_cleanup(
  p_organization_id uuid,
  p_project_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_deleted_project_id uuid;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to delete a project'
      USING ERRCODE = '28000';
  END IF;
  IF NOT public.can_manage_project(p_organization_id, p_project_id) THEN
    RAISE EXCEPTION 'Project deletion is not authorized'
      USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.project_attachment_cleanup_locks AS cleanup
    WHERE cleanup.organization_id = p_organization_id
      AND cleanup.project_id = p_project_id
  ) THEN
    RAISE EXCEPTION 'Project attachment cleanup has not been started'
      USING ERRCODE = '55000';
  END IF;

  DELETE FROM public.projects AS project
  WHERE project.organization_id = p_organization_id
    AND project.id = p_project_id
  RETURNING project.id INTO v_deleted_project_id;

  RETURN v_deleted_project_id IS NOT NULL;
END;
$function$;

REVOKE ALL ON FUNCTION public.delete_project_after_attachment_cleanup(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.delete_project_after_attachment_cleanup(uuid, uuid)
  TO authenticated;

COMMIT;
