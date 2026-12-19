-- Phase 6 security hardening. This migration is additive and follows
-- 20261210130000_task_comments_activity_dependencies.sql.

BEGIN;

-- Activity rows are an audit record and must survive task deletion.
ALTER TABLE public.task_activity
  DROP CONSTRAINT task_activity_organization_id_project_id_task_id_fkey;
ALTER TABLE public.task_activity
  ADD CONSTRAINT task_activity_organization_id_fkey
  FOREIGN KEY (organization_id)
  REFERENCES public.organizations (id) ON DELETE CASCADE;

-- The prior client-callable logger accepted caller-supplied event data. Replace
-- it with trigger-only functions whose inputs come from database row images.
DROP FUNCTION public.log_task_activity(uuid, uuid, uuid, text, text, text);

CREATE FUNCTION public.audit_task_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := (SELECT auth.uid());
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, new_value
    )
    VALUES (
      NEW.organization_id, NEW.project_id, NEW.id, v_actor,
      'created', NEW.title
    );
    RETURN NEW;
  END IF;

  IF TG_OP = 'DELETE' THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, old_value
    )
    VALUES (
      OLD.organization_id, OLD.project_id, OLD.id, v_actor,
      'deleted', OLD.title
    );
    RETURN OLD;
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, old_value, new_value
    )
    VALUES (
      NEW.organization_id, NEW.project_id, NEW.id, v_actor,
      'status_changed', OLD.status::text, NEW.status::text
    );
  END IF;
  IF NEW.priority IS DISTINCT FROM OLD.priority THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, old_value, new_value
    )
    VALUES (
      NEW.organization_id, NEW.project_id, NEW.id, v_actor,
      'priority_changed', OLD.priority::text, NEW.priority::text
    );
  END IF;
  IF NEW.assignee_user_id IS DISTINCT FROM OLD.assignee_user_id THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, old_value, new_value
    )
    VALUES (
      NEW.organization_id, NEW.project_id, NEW.id, v_actor,
      'assignee_changed', OLD.assignee_user_id::text, NEW.assignee_user_id::text
    );
  END IF;
  IF NEW.due_at IS DISTINCT FROM OLD.due_at THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, old_value, new_value
    )
    VALUES (
      NEW.organization_id, NEW.project_id, NEW.id, v_actor,
      'due_at_changed', OLD.due_at::text, NEW.due_at::text
    );
  END IF;
  IF NEW.title IS DISTINCT FROM OLD.title THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, old_value, new_value
    )
    VALUES (
      NEW.organization_id, NEW.project_id, NEW.id, v_actor,
      'title_changed', OLD.title, NEW.title
    );
  END IF;
  IF NEW.description IS DISTINCT FROM OLD.description THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, old_value, new_value
    )
    VALUES (
      NEW.organization_id, NEW.project_id, NEW.id, v_actor,
      'description_changed', OLD.description, NEW.description
    );
  END IF;
  IF NEW.parent_task_id IS DISTINCT FROM OLD.parent_task_id THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, old_value, new_value
    )
    VALUES (
      NEW.organization_id, NEW.project_id, NEW.id, v_actor,
      'parent_changed', OLD.parent_task_id::text, NEW.parent_task_id::text
    );
  END IF;
  IF NEW.position IS DISTINCT FROM OLD.position THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, old_value, new_value
    )
    VALUES (
      NEW.organization_id, NEW.project_id, NEW.id, v_actor,
      'position_changed', OLD.position::text, NEW.position::text
    );
  END IF;

  RETURN NEW;
END;
$function$;

CREATE TRIGGER tasks_write_activity
  AFTER INSERT OR UPDATE OR DELETE ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.audit_task_mutation();

CREATE FUNCTION public.audit_task_comment_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := (SELECT auth.uid());
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, new_value
    )
    VALUES (
      NEW.organization_id, NEW.project_id, NEW.task_id, v_actor,
      'comment_added', NEW.body
    );
    RETURN NEW;
  END IF;

  IF TG_OP = 'DELETE' THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, old_value
    )
    VALUES (
      OLD.organization_id, OLD.project_id, OLD.task_id, v_actor,
      'comment_deleted', OLD.body
    );
    RETURN OLD;
  END IF;

  IF NEW.body IS DISTINCT FROM OLD.body THEN
    INSERT INTO public.task_activity (
      organization_id, project_id, task_id, actor_user_id,
      event_type, old_value, new_value
    )
    VALUES (
      NEW.organization_id, NEW.project_id, NEW.task_id, v_actor,
      'comment_edited', OLD.body, NEW.body
    );
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER task_comments_write_activity
  AFTER INSERT OR UPDATE OR DELETE ON public.task_comments
  FOR EACH ROW EXECUTE FUNCTION public.audit_task_comment_mutation();

REVOKE ALL ON FUNCTION public.audit_task_mutation()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.audit_task_comment_mutation()
  FROM PUBLIC, anon, authenticated;

-- Require current task-read and project access as well as authorship or
-- management authority for comment modifications.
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
      user_id = (SELECT auth.uid())
      OR public.can_manage_project_tasks(organization_id, project_id)
    )
  )
  WITH CHECK (
    public.has_organization_permission(organization_id, 'tasks:read')
    AND (
      public.is_project_member(organization_id, project_id)
      OR public.can_read_project(organization_id, project_id)
    )
    AND (
      user_id = (SELECT auth.uid())
      OR public.can_manage_project_tasks(organization_id, project_id)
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
      user_id = (SELECT auth.uid())
      OR public.can_manage_project_tasks(organization_id, project_id)
    )
  );

-- A versioned row lock serializes dependency graph validation per project.
-- Updating the row also causes stale REPEATABLE READ snapshots to abort safely.
CREATE TABLE public.task_dependency_project_locks (
  organization_id uuid NOT NULL,
  project_id uuid NOT NULL,
  lock_version bigint NOT NULL DEFAULT 0,
  PRIMARY KEY (organization_id, project_id),
  FOREIGN KEY (organization_id, project_id)
    REFERENCES public.projects (organization_id, id) ON DELETE CASCADE
);

INSERT INTO public.task_dependency_project_locks (organization_id, project_id)
SELECT organization_id, id
FROM public.projects;

ALTER TABLE public.task_dependency_project_locks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.task_dependency_project_locks
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.validate_task_dependency()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_cycle boolean;
BEGIN
  UPDATE public.task_dependency_project_locks
  SET lock_version = lock_version + 1
  WHERE organization_id = NEW.organization_id
    AND project_id = NEW.project_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Task dependency project lock is missing'
      USING ERRCODE = '23503';
  END IF;

  WITH RECURSIVE reachable (task_id) AS (
    SELECT dep.depends_on_id
    FROM public.task_dependencies AS dep
    WHERE dep.organization_id = NEW.organization_id
      AND dep.project_id = NEW.project_id
      AND dep.task_id = NEW.depends_on_id
    UNION
    SELECT dep.depends_on_id
    FROM public.task_dependencies AS dep
    JOIN reachable AS reachable_task
      ON dep.task_id = reachable_task.task_id
    WHERE dep.organization_id = NEW.organization_id
      AND dep.project_id = NEW.project_id
  )
  SELECT EXISTS (
    SELECT 1 FROM reachable WHERE task_id = NEW.task_id
  )
  INTO v_cycle;

  IF v_cycle THEN
    RAISE EXCEPTION 'Task dependency cannot create a circular dependency'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE FUNCTION public.create_task_dependency_project_lock()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  INSERT INTO public.task_dependency_project_locks (organization_id, project_id)
  VALUES (NEW.organization_id, NEW.id)
  ON CONFLICT (organization_id, project_id) DO NOTHING;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER projects_create_task_dependency_lock
  AFTER INSERT ON public.projects
  FOR EACH ROW EXECUTE FUNCTION public.create_task_dependency_project_lock();

REVOKE ALL ON FUNCTION public.validate_task_dependency()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_task_dependency_project_lock()
  FROM PUBLIC, anon, authenticated;

COMMIT;
