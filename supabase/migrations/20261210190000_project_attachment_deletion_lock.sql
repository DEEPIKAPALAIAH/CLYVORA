-- Coordinate project deletion with task attachment uploads and cleanup.
BEGIN;

CREATE TABLE public.project_attachment_cleanup_locks (
  organization_id uuid NOT NULL,
  project_id uuid NOT NULL,
  requested_by uuid NOT NULL,
  started_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (organization_id, project_id),
  FOREIGN KEY (organization_id, project_id)
    REFERENCES public.projects (organization_id, id)
    ON DELETE CASCADE
);

ALTER TABLE public.project_attachment_cleanup_locks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.project_attachment_cleanup_locks
  FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.begin_project_attachment_cleanup(
  p_organization_id uuid,
  p_project_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to delete a project'
      USING ERRCODE = '28000';
  END IF;
  IF NOT public.can_manage_project(p_organization_id, p_project_id) THEN
    RAISE EXCEPTION 'Project deletion is not authorized'
      USING ERRCODE = '42501';
  END IF;

  PERFORM 1
  FROM public.projects AS project
  WHERE project.organization_id = p_organization_id
    AND project.id = p_project_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Project is unavailable'
      USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.project_attachment_cleanup_locks (
    organization_id, project_id, requested_by
  )
  VALUES (p_organization_id, p_project_id, (SELECT auth.uid()))
  ON CONFLICT (organization_id, project_id) DO NOTHING;
END;
$function$;

REVOKE ALL ON FUNCTION public.begin_project_attachment_cleanup(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.begin_project_attachment_cleanup(uuid, uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.can_upload_task_attachment(
  p_organization_id uuid,
  p_project_id uuid,
  p_task_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT NOT EXISTS (
    SELECT 1
    FROM public.project_attachment_cleanup_locks AS cleanup
    WHERE cleanup.organization_id = p_organization_id
      AND cleanup.project_id = p_project_id
  )
  AND EXISTS (
    SELECT 1
    FROM public.tasks AS task
    WHERE task.organization_id = p_organization_id
      AND task.project_id = p_project_id
      AND task.id = p_task_id
      AND (
        public.can_manage_project_tasks(p_organization_id, p_project_id)
        OR (
          task.assignee_user_id = (SELECT auth.uid())
          AND public.has_organization_permission(
            p_organization_id, 'tasks:read'
          )
          AND public.has_organization_permission(
            p_organization_id, 'tasks:update_assigned'
          )
          AND public.is_project_member(p_organization_id, p_project_id)
          AND NOT public.has_project_role(
            p_organization_id, p_project_id, ARRAY['viewer']::text[]
          )
        )
      )
  );
$function$;

CREATE OR REPLACE FUNCTION public.guard_task_attachment_storage_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_parts text[];
  v_organization_id uuid;
  v_task_id uuid;
  v_project_id uuid;
BEGIN
  IF NEW.bucket_id <> 'task-attachments' THEN
    RETURN NEW;
  END IF;

  v_parts := pg_catalog.string_to_array(NEW.name, '/');
  IF pg_catalog.cardinality(v_parts) <> 3 THEN
    RETURN NEW;
  END IF;

  BEGIN
    v_organization_id := v_parts[1]::uuid;
    v_task_id := v_parts[2]::uuid;
  EXCEPTION
    WHEN invalid_text_representation THEN
      RETURN NEW;
  END;

  SELECT task.project_id
  INTO v_project_id
  FROM public.tasks AS task
  JOIN public.projects AS project
    ON project.organization_id = task.organization_id
   AND project.id = task.project_id
  WHERE task.organization_id = v_organization_id
    AND task.id = v_task_id
  FOR KEY SHARE OF project;

  IF FOUND AND EXISTS (
    SELECT 1
    FROM public.project_attachment_cleanup_locks AS cleanup
    WHERE cleanup.organization_id = v_organization_id
      AND cleanup.project_id = v_project_id
  ) THEN
    RAISE EXCEPTION 'Task attachment uploads are disabled during project deletion'
      USING ERRCODE = '55000';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER task_attachment_storage_insert_guard
  BEFORE INSERT OR UPDATE ON storage.objects
  FOR EACH ROW EXECUTE FUNCTION public.guard_task_attachment_storage_insert();

REVOKE ALL ON FUNCTION public.guard_task_attachment_storage_insert()
  FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.prevent_project_delete_with_attachments()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.task_attachments AS attachment
    WHERE attachment.organization_id = OLD.organization_id
      AND attachment.project_id = OLD.id
  ) OR EXISTS (
    SELECT 1
    FROM storage.objects AS object
    JOIN public.tasks AS task
      ON task.organization_id = OLD.organization_id
     AND task.project_id = OLD.id
     AND task.id::text = pg_catalog.split_part(object.name, '/', 2)
    WHERE object.bucket_id = 'task-attachments'
      AND pg_catalog.split_part(object.name, '/', 1) = OLD.organization_id::text
  ) THEN
    RAISE EXCEPTION 'Project attachments must be removed before deleting the project'
      USING ERRCODE = '23503';
  END IF;
  RETURN OLD;
END;
$function$;

CREATE TRIGGER projects_require_attachment_cleanup
  BEFORE DELETE ON public.projects
  FOR EACH ROW EXECUTE FUNCTION public.prevent_project_delete_with_attachments();

REVOKE ALL ON FUNCTION public.prevent_project_delete_with_attachments()
  FROM PUBLIC, anon, authenticated;

COMMIT;
