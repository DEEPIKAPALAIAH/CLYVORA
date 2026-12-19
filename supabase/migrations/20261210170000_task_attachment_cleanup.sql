-- Keep task attachment metadata synchronized with private Storage deletion.
BEGIN;

DROP POLICY task_attachments_delete ON public.task_attachments;
REVOKE DELETE ON TABLE public.task_attachments FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.cleanup_task_attachment_metadata()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF OLD.bucket_id = 'task-attachments' THEN
    DELETE FROM public.task_attachments
    WHERE storage_path = OLD.name;
  END IF;
  RETURN OLD;
END;
$function$;

CREATE TRIGGER task_attachments_storage_cleanup
  AFTER DELETE ON storage.objects
  FOR EACH ROW EXECUTE FUNCTION public.cleanup_task_attachment_metadata();

REVOKE ALL ON FUNCTION public.cleanup_task_attachment_metadata()
  FROM PUBLIC, anon, authenticated;

COMMIT;
