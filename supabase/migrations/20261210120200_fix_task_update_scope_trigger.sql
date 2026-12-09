BEGIN;

CREATE OR REPLACE FUNCTION public.enforce_task_update_scope()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF CURRENT_USER <> 'authenticated' THEN
    RETURN NEW;
  END IF;

  IF public.can_manage_project_tasks(OLD.organization_id, OLD.project_id) THEN
    RETURN NEW;
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
     OR NEW.project_id IS DISTINCT FROM OLD.project_id
     OR NEW.parent_task_id IS DISTINCT FROM OLD.parent_task_id
     OR NEW.title IS DISTINCT FROM OLD.title
     OR NEW.priority IS DISTINCT FROM OLD.priority
     OR NEW.assignee_user_id IS DISTINCT FROM OLD.assignee_user_id
     OR NEW.due_at IS DISTINCT FROM OLD.due_at
     OR NEW.position IS DISTINCT FROM OLD.position
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'Assigned members can update only task status and description'
      USING ERRCODE = '42501';
  END IF;

  IF (NEW.status = 'cancelled' AND OLD.status IS DISTINCT FROM 'cancelled')
     OR (OLD.status = 'cancelled' AND NEW.status IS DISTINCT FROM OLD.status) THEN
    RAISE EXCEPTION 'Only project task managers can cancel or reopen cancelled tasks'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.enforce_task_update_scope()
  FROM PUBLIC, anon, authenticated;

COMMIT;
