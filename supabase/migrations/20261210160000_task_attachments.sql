-- Private, task-scoped file storage with tenant-aware metadata and RLS.
BEGIN;

INSERT INTO storage.buckets (
  id, name, public, file_size_limit, allowed_mime_types
)
VALUES (
  'task-attachments',
  'task-attachments',
  false,
  10485760,
  ARRAY[
    'application/pdf',
    'image/gif',
    'image/jpeg',
    'image/png',
    'image/webp',
    'text/csv',
    'text/plain',
    'application/msword',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/vnd.ms-excel',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
  ]::text[]
)
ON CONFLICT (id) DO UPDATE
SET name = EXCLUDED.name,
    public = false,
    file_size_limit = EXCLUDED.file_size_limit,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

CREATE TABLE public.task_attachments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  project_id uuid NOT NULL,
  task_id uuid NOT NULL,
  uploaded_by uuid NOT NULL DEFAULT auth.uid(),
  storage_path text NOT NULL UNIQUE,
  file_name text NOT NULL
    CHECK (pg_catalog.length(pg_catalog.btrim(file_name)) BETWEEN 1 AND 255),
  mime_type text NOT NULL
    CHECK (mime_type IN (
      'application/pdf',
      'image/gif',
      'image/jpeg',
      'image/png',
      'image/webp',
      'text/csv',
      'text/plain',
      'application/msword',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'application/vnd.ms-excel',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
    )),
  file_size bigint NOT NULL CHECK (file_size BETWEEN 1 AND 10485760),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, project_id, task_id)
    REFERENCES public.tasks (organization_id, project_id, id)
    ON UPDATE CASCADE ON DELETE RESTRICT,
  CHECK (
    pg_catalog.cardinality(pg_catalog.string_to_array(storage_path, '/')) = 3
    AND pg_catalog.split_part(storage_path, '/', 1) = organization_id::text
    AND pg_catalog.split_part(storage_path, '/', 2) = task_id::text
    AND pg_catalog.split_part(storage_path, '/', 3) <> ''
  )
);

CREATE INDEX task_attachments_task_idx
  ON public.task_attachments (organization_id, project_id, task_id, created_at DESC);

CREATE FUNCTION public.can_read_task_attachment(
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
  SELECT EXISTS (
    SELECT 1
    FROM public.tasks AS task
    WHERE task.organization_id = p_organization_id
      AND task.project_id = p_project_id
      AND task.id = p_task_id
      AND (
        public.can_manage_project_tasks(p_organization_id, p_project_id)
        OR (
          public.has_organization_permission(
            p_organization_id, 'tasks:read'
          )
          AND (
            public.is_project_member(p_organization_id, p_project_id)
            OR public.can_read_project(p_organization_id, p_project_id)
          )
        )
      )
  );
$function$;

CREATE FUNCTION public.can_upload_task_attachment(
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
  SELECT EXISTS (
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

CREATE FUNCTION public.can_delete_task_attachment(
  p_organization_id uuid,
  p_project_id uuid,
  p_task_id uuid,
  p_uploaded_by uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.tasks AS task
    WHERE task.organization_id = p_organization_id
      AND task.project_id = p_project_id
      AND task.id = p_task_id
      AND (
        public.can_manage_project_tasks(p_organization_id, p_project_id)
        OR (
          p_uploaded_by = (SELECT auth.uid())
          AND public.can_read_task_attachment(
            p_organization_id, p_project_id, p_task_id
          )
        )
      )
  );
$function$;

CREATE FUNCTION public.task_attachment_storage_access(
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

CREATE FUNCTION public.validate_task_attachment_metadata()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_metadata jsonb;
  v_actual_size text;
  v_actual_mime text;
BEGIN
  IF pg_catalog.cardinality(
       pg_catalog.string_to_array(NEW.storage_path, '/')
     ) <> 3
     OR pg_catalog.split_part(NEW.storage_path, '/', 1)
       <> NEW.organization_id::text
     OR pg_catalog.split_part(NEW.storage_path, '/', 2)
       <> NEW.task_id::text
     OR pg_catalog.split_part(NEW.storage_path, '/', 3) = '' THEN
    RAISE EXCEPTION 'Attachment storage path does not match its task'
      USING ERRCODE = '23514';
  END IF;

  IF NOT public.can_upload_task_attachment(
    NEW.organization_id, NEW.project_id, NEW.task_id
  ) THEN
    RAISE EXCEPTION 'You cannot upload attachments to this task'
      USING ERRCODE = '42501';
  END IF;

  SELECT object.metadata
  INTO v_metadata
  FROM storage.objects AS object
  WHERE object.bucket_id = 'task-attachments'
    AND object.name = NEW.storage_path;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'The uploaded storage object was not found'
      USING ERRCODE = '23503';
  END IF;

  v_actual_size := COALESCE(
    v_metadata ->> 'size',
    v_metadata ->> 'contentLength'
  );
  v_actual_mime := pg_catalog.lower(
    COALESCE(
      v_metadata ->> 'mimetype',
      v_metadata ->> 'contentType',
      ''
    )
  );

  IF v_actual_size IS NULL
     OR v_actual_size !~ '^[0-9]+$'
     OR v_actual_size::bigint <> NEW.file_size
     OR v_actual_mime <> pg_catalog.lower(NEW.mime_type) THEN
    RAISE EXCEPTION 'Attachment metadata does not match the stored file'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE TRIGGER task_attachments_validate_storage_object
  BEFORE INSERT ON public.task_attachments
  FOR EACH ROW EXECUTE FUNCTION public.validate_task_attachment_metadata();

ALTER TABLE public.task_attachments ENABLE ROW LEVEL SECURITY;

CREATE POLICY task_attachments_read
  ON public.task_attachments FOR SELECT TO authenticated
  USING (
    public.can_read_task_attachment(
      organization_id, project_id, task_id
    )
  );

CREATE POLICY task_attachments_insert
  ON public.task_attachments FOR INSERT TO authenticated
  WITH CHECK (
    uploaded_by = (SELECT auth.uid())
    AND public.can_upload_task_attachment(
      organization_id, project_id, task_id
    )
  );

CREATE POLICY task_attachments_delete
  ON public.task_attachments FOR DELETE TO authenticated
  USING (
    public.can_delete_task_attachment(
      organization_id, project_id, task_id, uploaded_by
    )
  );

REVOKE ALL ON TABLE public.task_attachments FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, DELETE ON TABLE public.task_attachments TO authenticated;

REVOKE ALL ON FUNCTION public.can_read_task_attachment(uuid, uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.can_upload_task_attachment(uuid, uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.can_delete_task_attachment(uuid, uuid, uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.task_attachment_storage_access(text, text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.validate_task_attachment_metadata()
  FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.can_read_task_attachment(uuid, uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_upload_task_attachment(uuid, uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_delete_task_attachment(uuid, uuid, uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.task_attachment_storage_access(text, text)
  TO authenticated;

CREATE POLICY task_attachments_storage_read
  ON storage.objects FOR SELECT TO authenticated
  USING (
    bucket_id = 'task-attachments'
    AND public.task_attachment_storage_access(name, 'read')
  );

CREATE POLICY task_attachments_storage_insert
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'task-attachments'
    AND public.task_attachment_storage_access(name, 'upload')
  );

CREATE POLICY task_attachments_storage_delete
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'task-attachments'
    AND public.task_attachment_storage_access(name, 'delete')
  );

COMMIT;
