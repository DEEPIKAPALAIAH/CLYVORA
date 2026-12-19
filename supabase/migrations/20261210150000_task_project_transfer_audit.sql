-- Add auditable events for the existing reassign_task project-transfer RPC.
BEGIN;

ALTER TABLE public.task_activity
  DROP CONSTRAINT task_activity_event_type_check;

ALTER TABLE public.task_activity
  ADD CONSTRAINT task_activity_event_type_check
  CHECK (event_type IN (
    'created', 'updated', 'deleted',
    'status_changed', 'priority_changed', 'assignee_changed',
    'due_at_changed', 'title_changed', 'description_changed',
    'parent_changed', 'position_changed', 'project_changed',
    'comment_added', 'comment_edited', 'comment_deleted'
  ));

CREATE FUNCTION public.audit_task_project_transfer()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.project_id IS DISTINCT FROM OLD.project_id THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, old_value, new_value
    )
    VALUES (
      NEW.organization_id, NEW.project_id, NEW.id, (SELECT auth.uid()),
      'project_changed', OLD.project_id::text, NEW.project_id::text
    );
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER tasks_audit_project_transfer
  AFTER UPDATE OF project_id ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.audit_task_project_transfer();

REVOKE ALL ON FUNCTION public.audit_task_project_transfer()
  FROM PUBLIC, anon, authenticated;

COMMIT;
