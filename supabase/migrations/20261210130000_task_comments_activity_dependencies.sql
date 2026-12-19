-- Phase 6: task comments, activity history, and task dependencies.
-- Applied after: 20261210120300_fix_invitation_oauth_password_logic.sql
-- No previously applied migrations are modified.

BEGIN;

-- ─────────────────────────────────────────────────────────────
-- 1. Task comments
-- ─────────────────────────────────────────────────────────────
CREATE TABLE public.task_comments (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  project_id      uuid NOT NULL,
  task_id         uuid NOT NULL,
  user_id         uuid NOT NULL,
  body            text NOT NULL
    CHECK (pg_catalog.length(pg_catalog.btrim(body)) BETWEEN 1 AND 10000),
  created_at      timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at      timestamptz NOT NULL DEFAULT pg_catalog.now(),

  FOREIGN KEY (organization_id, project_id, task_id)
    REFERENCES public.tasks (organization_id, project_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, user_id)
    REFERENCES public.organization_memberships (organization_id, user_id)
    ON DELETE CASCADE
);

CREATE INDEX task_comments_task_idx
  ON public.task_comments (organization_id, project_id, task_id, created_at);

CREATE TRIGGER task_comments_set_updated_at
  BEFORE UPDATE ON public.task_comments
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE TRIGGER task_comments_prevent_reassignment
  BEFORE UPDATE ON public.task_comments
  FOR EACH ROW EXECUTE FUNCTION public.prevent_organization_reassignment();

ALTER TABLE public.task_comments ENABLE ROW LEVEL SECURITY;

-- Members who can read the task can read its comments
CREATE POLICY task_comments_read
  ON public.task_comments FOR SELECT TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'tasks:read')
    AND (
      public.is_project_member(organization_id, project_id)
      OR public.can_read_project(organization_id, project_id)
    )
  );

-- Any project member who can see the task can add a comment
CREATE POLICY task_comments_insert
  ON public.task_comments FOR INSERT TO authenticated
  WITH CHECK (
    user_id = (SELECT auth.uid())
    AND public.has_organization_permission(organization_id, 'tasks:read')
    AND public.is_project_member(organization_id, project_id)
  );

-- Authors can edit their own comments; task managers can edit any comment
CREATE POLICY task_comments_update
  ON public.task_comments FOR UPDATE TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    OR public.can_manage_project_tasks(organization_id, project_id)
  )
  WITH CHECK (
    user_id = (SELECT auth.uid())
    OR public.can_manage_project_tasks(organization_id, project_id)
  );

-- Authors can delete their own comments; task managers can delete any comment
CREATE POLICY task_comments_delete
  ON public.task_comments FOR DELETE TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    OR public.can_manage_project_tasks(organization_id, project_id)
  );

REVOKE ALL ON TABLE public.task_comments FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, DELETE ON TABLE public.task_comments TO authenticated;
GRANT UPDATE (body, updated_at) ON TABLE public.task_comments TO authenticated;

-- ─────────────────────────────────────────────────────────────
-- 2. Task activity / audit log
-- ─────────────────────────────────────────────────────────────
CREATE TABLE public.task_activity (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  project_id      uuid NOT NULL,
  task_id         uuid NOT NULL,
  actor_user_id   uuid,          -- NULL for system events (cascade deletes etc.)
  event_type      text NOT NULL
    CHECK (event_type IN (
      'created', 'updated', 'deleted',
      'status_changed', 'priority_changed', 'assignee_changed',
      'due_at_changed', 'title_changed', 'description_changed',
      'parent_changed', 'position_changed',
      'comment_added', 'comment_edited', 'comment_deleted'
    )),
  old_value       text,
  new_value       text,
  created_at      timestamptz NOT NULL DEFAULT pg_catalog.now(),

  FOREIGN KEY (organization_id, project_id, task_id)
    REFERENCES public.tasks (organization_id, project_id, id) ON DELETE CASCADE
  -- actor_user_id intentionally not FK'd: actor may be deleted later
);

CREATE INDEX task_activity_task_idx
  ON public.task_activity (organization_id, project_id, task_id, created_at);

ALTER TABLE public.task_activity ENABLE ROW LEVEL SECURITY;

-- Read access mirrors task read access
CREATE POLICY task_activity_read
  ON public.task_activity FOR SELECT TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'tasks:read')
    AND (
      public.is_project_member(organization_id, project_id)
      OR public.can_read_project(organization_id, project_id)
    )
  );

-- Only service-role (via SECURITY DEFINER function below) may insert activity
-- rows; authenticated clients have no direct write access.

REVOKE ALL ON TABLE public.task_activity FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.task_activity TO authenticated;

-- Function called by application code to log activity (runs as SECURITY DEFINER
-- so it bypasses the no-INSERT grant while still constraining what can be written)
CREATE FUNCTION public.log_task_activity(
  p_organization_id uuid,
  p_project_id      uuid,
  p_task_id         uuid,
  p_event_type      text,
  p_old_value       text DEFAULT NULL,
  p_new_value       text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := (SELECT auth.uid());
BEGIN
  -- Caller must be an org member with tasks:read to prevent spurious log entries
  IF NOT public.has_organization_permission(p_organization_id, 'tasks:read') THEN
    RETURN;
  END IF;

  INSERT INTO public.task_activity (
    organization_id, project_id, task_id,
    actor_user_id, event_type, old_value, new_value
  )
  VALUES (
    p_organization_id, p_project_id, p_task_id,
    v_actor, p_event_type, p_old_value, p_new_value
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.log_task_activity(uuid, uuid, uuid, text, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_task_activity(uuid, uuid, uuid, text, text, text)
  TO authenticated;

-- ─────────────────────────────────────────────────────────────
-- 3. Task dependencies
-- ─────────────────────────────────────────────────────────────
CREATE TABLE public.task_dependencies (
  organization_id  uuid NOT NULL,
  project_id       uuid NOT NULL,
  task_id          uuid NOT NULL,
  depends_on_id    uuid NOT NULL,
  created_at       timestamptz NOT NULL DEFAULT pg_catalog.now(),

  PRIMARY KEY (organization_id, project_id, task_id, depends_on_id),

  -- Both tasks must be in the same project (enforced via composite FK)
  FOREIGN KEY (organization_id, project_id, task_id)
    REFERENCES public.tasks (organization_id, project_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, project_id, depends_on_id)
    REFERENCES public.tasks (organization_id, project_id, id) ON DELETE CASCADE,

  CHECK (task_id <> depends_on_id)
);

CREATE INDEX task_dependencies_depends_on_idx
  ON public.task_dependencies (organization_id, project_id, depends_on_id);

ALTER TABLE public.task_dependencies ENABLE ROW LEVEL SECURITY;

CREATE POLICY task_dependencies_read
  ON public.task_dependencies FOR SELECT TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'tasks:read')
    AND public.is_project_member(organization_id, project_id)
  );

CREATE POLICY task_dependencies_manage
  ON public.task_dependencies FOR ALL TO authenticated
  USING (public.can_manage_project_tasks(organization_id, project_id))
  WITH CHECK (public.can_manage_project_tasks(organization_id, project_id));

REVOKE ALL ON TABLE public.task_dependencies FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, DELETE ON TABLE public.task_dependencies TO authenticated;

-- Cycle detection for task dependencies
CREATE FUNCTION public.validate_task_dependency()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_cycle boolean;
BEGIN
  -- Walk the dependency graph from depends_on_id to see if NEW.task_id
  -- is already reachable (which would create a cycle).
  WITH RECURSIVE reachable (task_id) AS (
    SELECT dep.depends_on_id
    FROM   public.task_dependencies AS dep
    WHERE  dep.organization_id = NEW.organization_id
      AND  dep.project_id      = NEW.project_id
      AND  dep.task_id         = NEW.depends_on_id
    UNION
    SELECT dep.depends_on_id
    FROM   public.task_dependencies AS dep
    JOIN   reachable AS r ON dep.task_id = r.task_id
    WHERE  dep.organization_id = NEW.organization_id
      AND  dep.project_id      = NEW.project_id
  )
  SELECT EXISTS (SELECT 1 FROM reachable WHERE task_id = NEW.task_id)
  INTO   v_cycle;

  IF v_cycle THEN
    RAISE EXCEPTION 'Task dependency cannot create a circular dependency'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE TRIGGER task_dependencies_validate_cycle
  BEFORE INSERT ON public.task_dependencies
  FOR EACH ROW EXECUTE FUNCTION public.validate_task_dependency();

REVOKE ALL ON FUNCTION public.validate_task_dependency()
  FROM PUBLIC, anon, authenticated;

COMMIT;
