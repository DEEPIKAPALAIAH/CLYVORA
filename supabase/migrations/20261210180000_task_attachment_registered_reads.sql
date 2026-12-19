-- Downloads require both current task access and a registered attachment row.
BEGIN;

CREATE OR REPLACE FUNCTION public.task_attachment_storage_access(
  p_name text,
  p_action text
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_parts text[];
  v_organization_id uuid;
  v_task_id uuid;
  v_project_id uuid;
  v_uploaded_by uuid;
BEGIN
  IF p_name IS NULL
     OR p_action IS NULL
     OR p_action NOT IN ('read', 'upload', 'delete') THEN
    RETURN false;
  END IF;

  v_parts := pg_catalog.string_to_array(p_name, '/');
  IF pg_catalog.cardinality(v_parts) <> 3
     OR v_parts[1] = ''
     OR v_parts[2] = ''
     OR v_parts[3] = '' THEN
    RETURN false;
  END IF;

  BEGIN
    v_organization_id := v_parts[1]::uuid;
    v_task_id := v_parts[2]::uuid;
  EXCEPTION
    WHEN invalid_text_representation THEN
      RETURN false;
  END;

  SELECT task.project_id
  INTO v_project_id
  FROM public.tasks AS task
  WHERE task.organization_id = v_organization_id
    AND task.id = v_task_id;

  IF NOT FOUND THEN
    RETURN false;
  END IF;

  IF p_action = 'read' THEN
    RETURN public.can_read_task_attachment(
        v_organization_id, v_project_id, v_task_id
      )
      AND EXISTS (
        SELECT 1
        FROM public.task_attachments AS attachment
        WHERE attachment.storage_path = p_name
      );
  END IF;

  IF p_action = 'upload' THEN
    RETURN public.can_upload_task_attachment(
      v_organization_id, v_project_id, v_task_id
    );
  END IF;

  SELECT attachment.uploaded_by
  INTO v_uploaded_by
  FROM public.task_attachments AS attachment
  WHERE attachment.storage_path = p_name;

  IF FOUND AND public.can_delete_task_attachment(
    v_organization_id, v_project_id, v_task_id, v_uploaded_by
  ) THEN
    RETURN true;
  END IF;

  RETURN public.can_manage_project_tasks(v_organization_id, v_project_id)
    OR (
      public.can_read_task_attachment(
        v_organization_id, v_project_id, v_task_id
      )
      AND EXISTS (
        SELECT 1
        FROM storage.objects AS object
        WHERE object.bucket_id = 'task-attachments'
          AND object.name = p_name
          AND (
            object.owner_id = (SELECT auth.uid())::text
            OR object.owner = (SELECT auth.uid())
          )
      )
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.task_attachment_storage_access(text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.task_attachment_storage_access(text, text)
  TO authenticated;

COMMIT;
