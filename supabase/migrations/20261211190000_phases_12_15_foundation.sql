BEGIN;

CREATE TABLE public.notification_preferences (
  organization_id uuid NOT NULL,
  user_id uuid NOT NULL,
  event_type text NOT NULL CHECK (event_type IN (
    'task_assignment', 'task_update', 'task_comment', 'project_change',
    'leave_submission', 'leave_decision'
  )),
  in_app_enabled boolean NOT NULL DEFAULT true,
  email_enabled boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (organization_id, user_id, event_type),
  FOREIGN KEY (organization_id, user_id)
    REFERENCES public.organization_memberships (organization_id, user_id)
    ON DELETE CASCADE
);

CREATE TABLE public.notifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  recipient_user_id uuid NOT NULL,
  event_type text NOT NULL CHECK (event_type IN (
    'task_assignment', 'task_update', 'task_comment', 'project_change',
    'leave_submission', 'leave_decision'
  )),
  source_type text NOT NULL CHECK (source_type IN (
    'task_activity', 'project_update', 'leave_request_event'
  )),
  source_event_id uuid NOT NULL,
  title text NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 160),
  body text NOT NULL CHECK (length(body) <= 500),
  target_path text NOT NULL CHECK (target_path LIKE '/app/%'),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  read_at timestamptz,
  FOREIGN KEY (organization_id, recipient_user_id)
    REFERENCES public.organization_memberships (organization_id, user_id)
    ON DELETE CASCADE,
  UNIQUE (organization_id, recipient_user_id, source_type, source_event_id)
);
CREATE INDEX notifications_unread_recipient_idx
  ON public.notifications (organization_id, recipient_user_id, created_at DESC)
  WHERE read_at IS NULL;
CREATE INDEX notifications_recipient_history_idx
  ON public.notifications (organization_id, recipient_user_id, created_at DESC);

ALTER TABLE public.notification_preferences ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;
CREATE POLICY notification_preferences_self_read
  ON public.notification_preferences FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid())
    AND public.is_organization_member(organization_id));
CREATE POLICY notification_preferences_self_insert
  ON public.notification_preferences FOR INSERT TO authenticated
  WITH CHECK (user_id = (SELECT auth.uid())
    AND public.is_organization_member(organization_id));
CREATE POLICY notification_preferences_self_update
  ON public.notification_preferences FOR UPDATE TO authenticated
  USING (user_id = (SELECT auth.uid())
    AND public.is_organization_member(organization_id))
  WITH CHECK (user_id = (SELECT auth.uid())
    AND public.is_organization_member(organization_id));
CREATE POLICY notifications_recipient_read
  ON public.notifications FOR SELECT TO authenticated
  USING (recipient_user_id = (SELECT auth.uid())
    AND public.is_organization_member(organization_id));
CREATE POLICY notifications_recipient_mark_read
  ON public.notifications FOR UPDATE TO authenticated
  USING (recipient_user_id = (SELECT auth.uid())
    AND public.is_organization_member(organization_id))
  WITH CHECK (recipient_user_id = (SELECT auth.uid())
    AND public.is_organization_member(organization_id));
REVOKE ALL ON public.notification_preferences, public.notifications
  FROM PUBLIC, anon;
REVOKE INSERT, DELETE ON public.notifications FROM authenticated;
REVOKE UPDATE ON public.notifications FROM authenticated;
GRANT SELECT, INSERT ON public.notification_preferences TO authenticated;
GRANT UPDATE (in_app_enabled, email_enabled, updated_at)
  ON public.notification_preferences TO authenticated;
GRANT SELECT ON public.notifications TO authenticated;
GRANT UPDATE (read_at) ON public.notifications TO authenticated;
CREATE FUNCTION public.touch_notification_preference()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  NEW.updated_at := pg_catalog.clock_timestamp();
  RETURN NEW;
END;
$function$;
CREATE TRIGGER notification_preferences_touch_updated_at
  BEFORE UPDATE ON public.notification_preferences
  FOR EACH ROW EXECUTE FUNCTION public.touch_notification_preference();

CREATE FUNCTION public.write_notification(
  p_organization_id uuid,
  p_recipient_user_id uuid,
  p_event_type text,
  p_source_type text,
  p_source_event_id uuid,
  p_title text,
  p_body text,
  p_target_path text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF p_recipient_user_id IS NULL
     OR NOT EXISTS (
       SELECT 1
       FROM public.organization_memberships AS membership
       WHERE membership.organization_id = p_organization_id
         AND membership.user_id = p_recipient_user_id
     )
     OR EXISTS (
       SELECT 1
       FROM public.notification_preferences AS preference
       WHERE preference.organization_id = p_organization_id
         AND preference.user_id = p_recipient_user_id
         AND preference.event_type = p_event_type
         AND NOT preference.in_app_enabled
     ) THEN
    RETURN;
  END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      p_organization_id::text || ':' || (SELECT auth.uid())::text, 0
    )
  );
  IF (
    SELECT count(*) FROM public.ai_jobs AS job
    WHERE job.organization_id = p_organization_id
      AND job.created_by = (SELECT auth.uid())
      AND job.created_at > pg_catalog.clock_timestamp() - interval '1 day'
  ) >= 20 THEN
    RAISE EXCEPTION 'The daily AI request limit has been reached'
      USING ERRCODE = '54000';
  END IF;

  INSERT INTO public.notifications (
    organization_id, recipient_user_id, event_type, source_type,
    source_event_id, title, body, target_path
  )
  VALUES (
    p_organization_id, p_recipient_user_id, p_event_type, p_source_type,
    p_source_event_id, left(btrim(p_title), 160), left(btrim(p_body), 500),
    p_target_path
  )
  ON CONFLICT (
    organization_id, recipient_user_id, source_type, source_event_id
  ) DO NOTHING;
END;
$function$;

CREATE FUNCTION public.notify_from_task_activity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_assignee uuid;
  v_title text;
  v_event_type text;
BEGIN
  SELECT task.assignee_user_id, task.title
  INTO v_assignee, v_title
  FROM public.tasks AS task
  WHERE task.organization_id = NEW.organization_id
    AND task.project_id = NEW.project_id
    AND task.id = NEW.task_id;

  IF v_assignee IS NULL OR v_assignee = NEW.actor_user_id THEN
    RETURN NEW;
  END IF;

  v_event_type := CASE
    WHEN NEW.event_type = 'assignee_changed'
      OR (NEW.event_type = 'created' AND v_assignee IS NOT NULL)
      THEN 'task_assignment'
    WHEN NEW.event_type = 'comment_added' THEN 'task_comment'
    ELSE 'task_update'
  END;
  PERFORM public.write_notification(
    NEW.organization_id, v_assignee, v_event_type, 'task_activity', NEW.id,
    CASE v_event_type
      WHEN 'task_assignment' THEN 'Task assigned to you'
      WHEN 'task_comment' THEN 'New task comment'
      ELSE 'Task updated'
    END,
    COALESCE(v_title, 'A task you follow was updated'),
    '/app/tasks'
  );
  RETURN NEW;
END;
$function$;
CREATE TRIGGER task_activity_create_notification
  AFTER INSERT ON public.task_activity
  FOR EACH ROW EXECUTE FUNCTION public.notify_from_task_activity();

CREATE FUNCTION public.notify_from_project_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_event_id uuid := gen_random_uuid();
  v_actor uuid := (SELECT auth.uid());
  v_member record;
BEGIN
  IF NEW.name IS NOT DISTINCT FROM OLD.name
     AND NEW.description IS NOT DISTINCT FROM OLD.description
     AND NEW.status IS NOT DISTINCT FROM OLD.status
     AND NEW.lead_employee_id IS NOT DISTINCT FROM OLD.lead_employee_id
     AND NEW.starts_on IS NOT DISTINCT FROM OLD.starts_on
     AND NEW.ends_on IS NOT DISTINCT FROM OLD.ends_on
     AND NEW.department_id IS NOT DISTINCT FROM OLD.department_id
     AND NEW.priority IS NOT DISTINCT FROM OLD.priority THEN
    RETURN NEW;
  END IF;

  FOR v_member IN
    SELECT DISTINCT membership.user_id
    FROM public.project_memberships AS membership
    WHERE membership.organization_id = NEW.organization_id
      AND membership.project_id = NEW.id
      AND membership.user_id IS DISTINCT FROM v_actor
    UNION
    SELECT employee.user_id
    FROM public.employees AS employee
    WHERE employee.organization_id = NEW.organization_id
      AND employee.id = NEW.lead_employee_id
      AND employee.user_id IS NOT NULL
      AND employee.user_id IS DISTINCT FROM v_actor
  LOOP
    PERFORM public.write_notification(
      NEW.organization_id, v_member.user_id, 'project_change',
      'project_update', v_event_id, 'Project updated', NEW.name,
      '/app/projects/' || NEW.id::text
    );
  END LOOP;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER projects_create_notifications
  AFTER UPDATE OF name, description, status, lead_employee_id,
    starts_on, ends_on, department_id, priority
  ON public.projects
  FOR EACH ROW EXECUTE FUNCTION public.notify_from_project_update();

CREATE FUNCTION public.notify_from_leave_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_user_id uuid;
  v_employee_name text;
  v_department_id uuid;
  v_recipient record;
  v_event_type text;
BEGIN
  SELECT employee.user_id, employee.first_name || ' ' || employee.last_name,
         employee.department_id
  INTO v_employee_user_id, v_employee_name, v_department_id
  FROM public.employees AS employee
  WHERE employee.organization_id = NEW.organization_id
    AND employee.id = NEW.employee_id;

  IF NEW.event_type = 'submitted' THEN
    FOR v_recipient IN
      SELECT assignment.user_id
      FROM public.department_management_assignments AS assignment
      WHERE assignment.organization_id = NEW.organization_id
        AND assignment.department_id = v_department_id
      UNION
      SELECT membership.user_id
      FROM public.organization_memberships AS membership
      JOIN public.organization_roles AS role
        ON role.organization_id = membership.organization_id
       AND role.id = membership.role_id
      WHERE membership.organization_id = NEW.organization_id
        AND role.role_key IN ('owner', 'admin')
    LOOP
      PERFORM public.write_notification(
        NEW.organization_id, v_recipient.user_id, 'leave_submission',
        'leave_request_event', NEW.id, 'Leave request submitted',
        COALESCE(v_employee_name, 'An employee') || ' submitted a leave request.',
        '/app/leave'
      );
    END LOOP;
  ELSIF v_employee_user_id IS NOT NULL THEN
    v_event_type := 'leave_decision';
    PERFORM public.write_notification(
      NEW.organization_id, v_employee_user_id, v_event_type,
      'leave_request_event', NEW.id,
      CASE NEW.event_type
        WHEN 'approved' THEN 'Leave request approved'
        WHEN 'rejected' THEN 'Leave request declined'
        ELSE 'Leave request updated'
      END,
      'Your leave request status is ' || NEW.new_status || '.',
      '/app/leave'
    );
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER leave_events_create_notifications
  AFTER INSERT ON public.leave_request_events
  FOR EACH ROW EXECUTE FUNCTION public.notify_from_leave_event();

REVOKE ALL ON FUNCTION public.write_notification(
  uuid, uuid, text, text, uuid, text, text, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.notify_from_task_activity()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.notify_from_project_update()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.notify_from_leave_event()
  FROM PUBLIC, anon, authenticated;

DO $publication$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_publication
    WHERE pubname = 'supabase_realtime'
  ) AND NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_publication_tables
    WHERE pubname = 'supabase_realtime'
      AND schemaname = 'public'
      AND tablename = 'notifications'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.notifications;
  END IF;
END;
$publication$;

CREATE TABLE public.organization_calendar_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  event_type text NOT NULL CHECK (event_type IN ('meeting', 'organization_event')),
  title text NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 160),
  description text CHECK (description IS NULL OR length(description) <= 4000),
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  time_zone text NOT NULL DEFAULT 'UTC',
  all_day boolean NOT NULL DEFAULT false,
  department_id uuid,
  project_id uuid,
  employee_id uuid,
  created_by uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, department_id)
    REFERENCES public.departments (organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, project_id)
    REFERENCES public.projects (organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, employee_id)
    REFERENCES public.employees (organization_id, id) ON DELETE CASCADE,
  CHECK (ends_at > starts_at),
  CHECK (time_zone ~ '^[A-Za-z0-9_+/-]{1,64}$')
);
CREATE INDEX organization_calendar_events_range_idx
  ON public.organization_calendar_events (organization_id, starts_at, ends_at);
CREATE INDEX organization_calendar_events_project_idx
  ON public.organization_calendar_events (organization_id, project_id, starts_at)
  WHERE project_id IS NOT NULL;
CREATE INDEX organization_calendar_events_department_idx
  ON public.organization_calendar_events (organization_id, department_id, starts_at)
  WHERE department_id IS NOT NULL;

CREATE FUNCTION public.can_read_calendar_event(
  p_organization_id uuid,
  p_department_id uuid,
  p_project_id uuid,
  p_employee_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT public.is_organization_member(p_organization_id)
    AND (p_project_id IS NULL
      OR public.can_read_project(p_organization_id, p_project_id))
    AND (p_department_id IS NULL
      OR public.has_organization_permission(p_organization_id, 'employees:read')
      OR public.is_assigned_department_manager(p_organization_id, p_department_id)
      OR EXISTS (
        SELECT 1 FROM public.employees AS employee
        WHERE employee.organization_id = p_organization_id
          AND employee.department_id = p_department_id
          AND employee.user_id = (SELECT auth.uid())
      ))
    AND (p_employee_id IS NULL
      OR public.has_organization_permission(p_organization_id, 'employees:read')
      OR EXISTS (
        SELECT 1 FROM public.employees AS employee
        WHERE employee.organization_id = p_organization_id
          AND employee.id = p_employee_id
          AND employee.user_id = (SELECT auth.uid())
      )
      OR public.is_assigned_department_manager(
        p_organization_id,
        (SELECT employee.department_id FROM public.employees AS employee
          WHERE employee.organization_id = p_organization_id
            AND employee.id = p_employee_id)
      ))
$function$;

CREATE FUNCTION public.can_manage_calendar_event(
  p_organization_id uuid,
  p_department_id uuid,
  p_project_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT public.has_organization_permission(p_organization_id, 'organization:manage')
    OR (p_project_id IS NOT NULL
      AND public.can_manage_project(p_organization_id, p_project_id))
    OR (p_department_id IS NOT NULL
      AND public.has_organization_permission(
        p_organization_id, 'departments:manage_assigned'
      )
      AND public.is_assigned_department_manager(
        p_organization_id, p_department_id
      ))
$function$;

CREATE FUNCTION public.set_calendar_event_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  NEW.updated_at := pg_catalog.clock_timestamp();
  RETURN NEW;
END;
$function$;
CREATE FUNCTION public.prevent_calendar_event_reassignment()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NEW.organization_id IS DISTINCT FROM OLD.organization_id
     OR NEW.created_by IS DISTINCT FROM OLD.created_by THEN
    RAISE EXCEPTION 'Calendar events cannot be moved between tenants or creators'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER organization_calendar_events_prevent_reassignment
  BEFORE UPDATE ON public.organization_calendar_events
  FOR EACH ROW EXECUTE FUNCTION public.prevent_calendar_event_reassignment();
CREATE TRIGGER organization_calendar_events_set_updated_at
  BEFORE UPDATE ON public.organization_calendar_events
  FOR EACH ROW EXECUTE FUNCTION public.set_calendar_event_updated_at();

ALTER TABLE public.organization_calendar_events ENABLE ROW LEVEL SECURITY;
CREATE POLICY calendar_events_read_authorized
  ON public.organization_calendar_events FOR SELECT TO authenticated
  USING (public.can_read_calendar_event(
    organization_id, department_id, project_id, employee_id
  ));
CREATE POLICY calendar_events_insert_authorized
  ON public.organization_calendar_events FOR INSERT TO authenticated
  WITH CHECK (
    created_by = (SELECT auth.uid())
    AND public.can_manage_calendar_event(
      organization_id, department_id, project_id
    )
  );
CREATE POLICY calendar_events_update_authorized
  ON public.organization_calendar_events FOR UPDATE TO authenticated
  USING (public.can_manage_calendar_event(
    organization_id, department_id, project_id
  ))
  WITH CHECK (public.can_manage_calendar_event(
    organization_id, department_id, project_id
  ));
CREATE POLICY calendar_events_delete_authorized
  ON public.organization_calendar_events FOR DELETE TO authenticated
  USING (public.can_manage_calendar_event(
    organization_id, department_id, project_id
  ));
REVOKE ALL ON public.organization_calendar_events FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.organization_calendar_events TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_read_calendar_event(uuid, uuid, uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_manage_calendar_event(uuid, uuid, uuid)
  TO authenticated;

CREATE TABLE public.organization_settings (
  organization_id uuid PRIMARY KEY
    REFERENCES public.organizations (id) ON DELETE CASCADE,
  time_zone text NOT NULL DEFAULT 'UTC'
    CHECK (time_zone ~ '^[A-Za-z0-9_+/-]{1,64}$'),
  locale text NOT NULL DEFAULT 'en'
    CHECK (locale ~ '^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),
  ai_retention_days integer NOT NULL DEFAULT 30
    CHECK (ai_retention_days BETWEEN 1 AND 365),
  updated_by uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
INSERT INTO public.organization_settings (organization_id)
SELECT organization.id
FROM public.organizations AS organization
ON CONFLICT (organization_id) DO NOTHING;

CREATE TABLE public.organization_admin_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  actor_user_id uuid,
  action text NOT NULL CHECK (action IN (
    'organization_updated', 'settings_updated', 'member_role_changed',
    'member_removed', 'ownership_transferred', 'employee_account_linked'
  )),
  target_user_id uuid,
  old_values jsonb NOT NULL DEFAULT '{}'::jsonb,
  new_values jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX organization_admin_audit_org_time_idx
  ON public.organization_admin_audit (organization_id, created_at DESC);
ALTER TABLE public.organization_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organization_admin_audit ENABLE ROW LEVEL SECURITY;
CREATE POLICY organization_settings_read_members
  ON public.organization_settings FOR SELECT TO authenticated
  USING (public.is_organization_member(organization_id));
CREATE POLICY organization_settings_manage
  ON public.organization_settings FOR ALL TO authenticated
  USING (public.has_organization_permission(organization_id, 'organization:manage'))
  WITH CHECK (public.has_organization_permission(organization_id, 'organization:manage'));
CREATE POLICY organization_admin_audit_read
  ON public.organization_admin_audit FOR SELECT TO authenticated
  USING (public.has_organization_permission(organization_id, 'organization:manage'));
REVOKE ALL ON public.organization_settings, public.organization_admin_audit
  FROM PUBLIC, anon, authenticated;
GRANT SELECT, UPDATE ON public.organization_settings TO authenticated;
GRANT SELECT ON public.organization_admin_audit TO authenticated;

CREATE FUNCTION public.audit_organization_profile_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF (NEW.name, NEW.slug) IS DISTINCT FROM (OLD.name, OLD.slug)
     AND EXISTS (SELECT 1 FROM public.organizations WHERE id = NEW.id) THEN
    INSERT INTO public.organization_admin_audit (
      organization_id, actor_user_id, action, old_values, new_values
    )
    VALUES (
      NEW.id, (SELECT auth.uid()), 'organization_updated',
      pg_catalog.jsonb_build_object('name', OLD.name, 'slug', OLD.slug),
      pg_catalog.jsonb_build_object('name', NEW.name, 'slug', NEW.slug)
    );
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER organizations_audit_profile
  AFTER UPDATE OF name, slug ON public.organizations
  FOR EACH ROW EXECUTE FUNCTION public.audit_organization_profile_change();

CREATE FUNCTION public.audit_organization_settings_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF (NEW.time_zone, NEW.locale, NEW.ai_retention_days)
       IS DISTINCT FROM (OLD.time_zone, OLD.locale, OLD.ai_retention_days)
     AND EXISTS (
       SELECT 1 FROM public.organizations WHERE id = NEW.organization_id
     ) THEN
    INSERT INTO public.organization_admin_audit (
      organization_id, actor_user_id, action, old_values, new_values
    )
    VALUES (
      NEW.organization_id, (SELECT auth.uid()), 'settings_updated',
      pg_catalog.jsonb_build_object(
        'time_zone', OLD.time_zone, 'locale', OLD.locale,
        'ai_retention_days', OLD.ai_retention_days
      ),
      pg_catalog.jsonb_build_object(
        'time_zone', NEW.time_zone, 'locale', NEW.locale,
        'ai_retention_days', NEW.ai_retention_days
      )
    );
  END IF;
  RETURN NEW;
END;
$function$;
CREATE FUNCTION public.set_organization_settings_metadata()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  NEW.updated_by := (SELECT auth.uid());
  NEW.updated_at := pg_catalog.clock_timestamp();
  RETURN NEW;
END;
$function$;
CREATE TRIGGER organization_settings_set_metadata
  BEFORE UPDATE ON public.organization_settings
  FOR EACH ROW EXECUTE FUNCTION public.set_organization_settings_metadata();
CREATE TRIGGER organization_settings_audit
  AFTER UPDATE ON public.organization_settings
  FOR EACH ROW EXECUTE FUNCTION public.audit_organization_settings_change();

CREATE FUNCTION public.seed_organization_settings()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  INSERT INTO public.organization_settings (organization_id)
  VALUES (NEW.id)
  ON CONFLICT (organization_id) DO NOTHING;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER organizations_seed_settings
  AFTER INSERT ON public.organizations
  FOR EACH ROW EXECUTE FUNCTION public.seed_organization_settings();

CREATE FUNCTION public.audit_organization_membership_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_old_role text;
  v_new_role text;
  v_action text;
  v_org uuid := CASE WHEN TG_OP = 'DELETE'
    THEN OLD.organization_id ELSE NEW.organization_id END;
  v_user uuid := CASE WHEN TG_OP = 'DELETE'
    THEN OLD.user_id ELSE NEW.user_id END;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.organizations WHERE id = v_org) THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  IF TG_OP <> 'INSERT' THEN
    SELECT role.role_key INTO v_old_role
    FROM public.organization_roles AS role
    WHERE role.organization_id = OLD.organization_id AND role.id = OLD.role_id;
  END IF;
  IF TG_OP <> 'DELETE' THEN
    SELECT role.role_key INTO v_new_role
    FROM public.organization_roles AS role
    WHERE role.organization_id = NEW.organization_id AND role.id = NEW.role_id;
  END IF;
  v_action := CASE WHEN TG_OP = 'DELETE'
    THEN 'member_removed' ELSE 'member_role_changed' END;
  INSERT INTO public.organization_admin_audit (
    organization_id, actor_user_id, action, target_user_id, old_values, new_values
  )
  VALUES (
    v_org, (SELECT auth.uid()), v_action, v_user,
    pg_catalog.jsonb_build_object('role', v_old_role),
    pg_catalog.jsonb_build_object('role', v_new_role)
  );
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER organization_memberships_audit
  AFTER INSERT OR UPDATE OF role_id OR DELETE ON public.organization_memberships
  FOR EACH ROW EXECUTE FUNCTION public.audit_organization_membership_change();

CREATE FUNCTION public.audit_employee_account_link()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.user_id IS DISTINCT FROM OLD.user_id
     AND EXISTS (
       SELECT 1 FROM public.organizations WHERE id = NEW.organization_id
     ) THEN
    INSERT INTO public.organization_admin_audit (
      organization_id, actor_user_id, action, target_user_id, old_values, new_values
    )
    VALUES (
      NEW.organization_id, (SELECT auth.uid()), 'employee_account_linked',
      COALESCE(NEW.user_id, OLD.user_id),
      pg_catalog.jsonb_build_object('employee_id', NEW.id, 'user_id', OLD.user_id),
      pg_catalog.jsonb_build_object('employee_id', NEW.id, 'user_id', NEW.user_id)
    );
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER employees_audit_account_link
  AFTER UPDATE OF user_id ON public.employees
  FOR EACH ROW EXECUTE FUNCTION public.audit_employee_account_link();
REVOKE ALL ON FUNCTION public.audit_organization_profile_change()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.audit_organization_settings_change()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.audit_organization_membership_change()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.audit_employee_account_link()
  FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.list_organization_members(p_organization_id uuid)
RETURNS TABLE (
  user_id uuid,
  email text,
  display_name text,
  role_key text,
  joined_at timestamptz,
  employee_id uuid,
  employee_name text,
  employment_status text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NOT public.has_organization_permission(
    p_organization_id, 'organization:manage'
  ) THEN
    RAISE EXCEPTION 'Organization member administration is not authorized'
      USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT membership.user_id, account.email::text, profile.display_name,
         role.role_key, membership.created_at, employee.id,
         CASE WHEN employee.id IS NULL THEN NULL
           ELSE employee.first_name || ' ' || employee.last_name END,
         employee.employment_status
  FROM public.organization_memberships AS membership
  JOIN public.organization_roles AS role
    ON role.organization_id = membership.organization_id
   AND role.id = membership.role_id
  LEFT JOIN auth.users AS account ON account.id = membership.user_id
  LEFT JOIN public.profiles AS profile ON profile.user_id = membership.user_id
  LEFT JOIN LATERAL (
    SELECT person.id, person.first_name, person.last_name,
           person.employment_status
    FROM public.employees AS person
    WHERE person.organization_id = membership.organization_id
      AND person.user_id = membership.user_id
    ORDER BY person.created_at
    LIMIT 1
  ) AS employee ON true
  WHERE membership.organization_id = p_organization_id
  ORDER BY role.role_key, account.email;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_organization_member_role(
  p_organization_id uuid,
  p_user_id uuid,
  p_role_key text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := (SELECT auth.uid());
  v_actor_role text;
  v_target_role text;
  v_role_id uuid;
BEGIN
  IF v_actor IS NULL OR NOT public.is_organization_member(p_organization_id) THEN
    RAISE EXCEPTION 'Authentication and organization membership are required'
      USING ERRCODE = '42501';
  END IF;
  SELECT role.role_key INTO v_actor_role
  FROM public.organization_memberships AS membership
  JOIN public.organization_roles AS role
    ON role.organization_id = membership.organization_id
   AND role.id = membership.role_id
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = v_actor;
  IF v_actor_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only an Owner or Admin can manage organization roles'
      USING ERRCODE = '42501';
  END IF;
  IF p_user_id = v_actor THEN
    RAISE EXCEPTION 'You cannot change your own organization role'
      USING ERRCODE = '42501';
  END IF;
  IF p_role_key NOT IN ('admin', 'manager', 'team_leader', 'member') THEN
    RAISE EXCEPTION 'Ownership changes require the separate confirmed transfer workflow'
      USING ERRCODE = '22023';
  END IF;

  PERFORM 1 FROM public.organizations
  WHERE id = p_organization_id FOR UPDATE;
  SELECT role.role_key INTO v_target_role
  FROM public.organization_memberships AS membership
  JOIN public.organization_roles AS role
    ON role.organization_id = membership.organization_id
   AND role.id = membership.role_id
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = p_user_id
  FOR UPDATE OF membership;
  IF v_target_role IS NULL THEN
    RAISE EXCEPTION 'The target member is unavailable'
      USING ERRCODE = '23503';
  END IF;
  IF v_target_role = 'owner' THEN
    RAISE EXCEPTION 'Transfer ownership with the confirmed Owner workflow'
      USING ERRCODE = '42501';
  END IF;
  IF v_actor_role = 'admin'
     AND (v_target_role = 'admin' OR p_role_key IN ('admin', 'owner')) THEN
    RAISE EXCEPTION 'Admins cannot grant or change elevated Admin or Owner roles'
      USING ERRCODE = '42501';
  END IF;

  SELECT role.id INTO v_role_id
  FROM public.organization_roles AS role
  WHERE role.organization_id = p_organization_id
    AND role.role_key = p_role_key;
  IF v_role_id IS NULL THEN
    RAISE EXCEPTION 'The requested organization role is unavailable'
      USING ERRCODE = '22023';
  END IF;
  UPDATE public.organization_memberships
  SET role_id = v_role_id
  WHERE organization_id = p_organization_id AND user_id = p_user_id;
  IF p_role_key <> 'manager' THEN
    DELETE FROM public.department_management_assignments
    WHERE organization_id = p_organization_id AND user_id = p_user_id;
  END IF;
END;
$function$;

CREATE FUNCTION public.transfer_organization_ownership(
  p_organization_id uuid,
  p_new_owner_user_id uuid,
  p_confirm_organization_name text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := (SELECT auth.uid());
  v_owner_role_id uuid;
  v_admin_role_id uuid;
  v_name text;
BEGIN
  SELECT organization.name INTO v_name
  FROM public.organizations AS organization
  WHERE organization.id = p_organization_id
  FOR UPDATE;
  IF NOT FOUND OR NOT public.organization_user_has_role(
    p_organization_id, v_actor, 'owner'
  ) THEN
    RAISE EXCEPTION 'Only the current organization Owner can transfer ownership'
      USING ERRCODE = '42501';
  END IF;
  IF p_new_owner_user_id IS NULL OR p_new_owner_user_id = v_actor
     OR p_confirm_organization_name IS DISTINCT FROM v_name THEN
    RAISE EXCEPTION 'Select another member and confirm the exact organization name'
      USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.organization_memberships
    WHERE organization_id = p_organization_id
      AND user_id = p_new_owner_user_id
  ) THEN
    RAISE EXCEPTION 'The new Owner must already be an organization member'
      USING ERRCODE = '23503';
  END IF;
  SELECT id INTO v_owner_role_id
  FROM public.organization_roles
  WHERE organization_id = p_organization_id AND role_key = 'owner';
  SELECT id INTO v_admin_role_id
  FROM public.organization_roles
  WHERE organization_id = p_organization_id AND role_key = 'admin';
  UPDATE public.organization_memberships
  SET role_id = v_admin_role_id
  WHERE organization_id = p_organization_id AND role_id = v_owner_role_id;
  UPDATE public.organization_memberships
  SET role_id = v_owner_role_id
  WHERE organization_id = p_organization_id
    AND user_id = p_new_owner_user_id;
  INSERT INTO public.organization_admin_audit (
    organization_id, actor_user_id, action, target_user_id, old_values, new_values
  )
  VALUES (
    p_organization_id, v_actor, 'ownership_transferred', p_new_owner_user_id,
    pg_catalog.jsonb_build_object('owner_user_id', v_actor),
    pg_catalog.jsonb_build_object('owner_user_id', p_new_owner_user_id)
  );
END;
$function$;

CREATE FUNCTION public.remove_organization_member(
  p_organization_id uuid,
  p_user_id uuid,
  p_confirm_email text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := (SELECT auth.uid());
  v_actor_role text;
  v_target_role text;
  v_target_email text;
BEGIN
  SELECT role.role_key INTO v_actor_role
  FROM public.organization_memberships AS membership
  JOIN public.organization_roles AS role
    ON role.organization_id = membership.organization_id
   AND role.id = membership.role_id
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = v_actor;
  IF v_actor_role NOT IN ('owner', 'admin')
     OR p_user_id IS NULL OR p_user_id = v_actor THEN
    RAISE EXCEPTION 'Only an Owner or Admin can remove another member'
      USING ERRCODE = '42501';
  END IF;
  SELECT role.role_key, account.email::text INTO v_target_role, v_target_email
  FROM public.organization_memberships AS membership
  JOIN public.organization_roles AS role
    ON role.organization_id = membership.organization_id
   AND role.id = membership.role_id
  JOIN auth.users AS account ON account.id = membership.user_id
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = p_user_id
  FOR UPDATE OF membership;
  IF v_target_role IS NULL OR v_target_role = 'owner'
     OR (v_actor_role = 'admin' AND v_target_role = 'admin') THEN
    RAISE EXCEPTION 'This member cannot be removed by the current role'
      USING ERRCODE = '42501';
  END IF;
  IF lower(btrim(p_confirm_email)) IS DISTINCT FROM lower(v_target_email) THEN
    RAISE EXCEPTION 'Confirm the member email to revoke organization access'
      USING ERRCODE = '22023';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.employees
    WHERE organization_id = p_organization_id AND user_id = p_user_id
  ) THEN
    RAISE EXCEPTION 'Use the employee offboarding workflow for linked accounts'
      USING ERRCODE = '23503';
  END IF;
  DELETE FROM public.organization_memberships
  WHERE organization_id = p_organization_id AND user_id = p_user_id;
END;
$function$;

CREATE UNIQUE INDEX employees_organization_user_uidx
  ON public.employees (organization_id, user_id)
  WHERE user_id IS NOT NULL;
CREATE FUNCTION public.set_employee_account_link(
  p_organization_id uuid,
  p_employee_id uuid,
  p_user_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NOT public.has_organization_permission(
    p_organization_id, 'employees:manage'
  ) THEN
    RAISE EXCEPTION 'Employee account linking requires employee management access'
      USING ERRCODE = '42501';
  END IF;
  IF p_user_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.organization_memberships AS membership
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = p_user_id
  ) THEN
    RAISE EXCEPTION 'The linked account must belong to this organization'
      USING ERRCODE = '23503';
  END IF;
  UPDATE public.employees
  SET user_id = p_user_id, updated_at = pg_catalog.now()
  WHERE organization_id = p_organization_id AND id = p_employee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee record is unavailable'
      USING ERRCODE = '23503';
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.list_organization_members(uuid)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.transfer_organization_ownership(uuid, uuid, text)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.remove_organization_member(uuid, uuid, text)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_employee_account_link(uuid, uuid, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_organization_members(uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.transfer_organization_ownership(uuid, uuid, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.remove_organization_member(uuid, uuid, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_employee_account_link(uuid, uuid, uuid)
  TO authenticated;
REVOKE ALL ON FUNCTION public.set_organization_member_role(uuid, uuid, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_organization_member_role(uuid, uuid, text)
  TO authenticated;

INSERT INTO storage.buckets (
  id, name, public, file_size_limit, allowed_mime_types
)
VALUES (
  'ai-inputs', 'ai-inputs', false, 10485760,
  ARRAY[
    'image/jpeg', 'image/png', 'image/webp',
    'application/pdf', 'text/plain', 'text/csv'
  ]::text[]
)
ON CONFLICT (id) DO UPDATE
SET public = false, file_size_limit = 10485760,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

CREATE TABLE public.ai_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  project_id uuid NOT NULL,
  created_by uuid NOT NULL,
  intent text NOT NULL CHECK (intent IN (
    'project_extraction', 'image_qa', 'design_review'
  )),
  question text NOT NULL CHECK (length(btrim(question)) BETWEEN 1 AND 4000),
  status text NOT NULL DEFAULT 'uploading' CHECK (status IN (
    'uploading', 'uploaded', 'processing', 'proposed', 'failed', 'applied', 'rejected'
  )),
  result jsonb,
  failure_code text,
  model text,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  completed_at timestamptz,
  applied_at timestamptz,
  FOREIGN KEY (organization_id, project_id)
    REFERENCES public.projects (organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, created_by)
    REFERENCES public.organization_memberships (organization_id, user_id)
    ON DELETE CASCADE,
  UNIQUE (organization_id, id)
);
CREATE INDEX ai_jobs_creator_idx
  ON public.ai_jobs (organization_id, created_by, created_at DESC);
CREATE TABLE public.ai_job_files (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  job_id uuid NOT NULL REFERENCES public.ai_jobs (id) ON DELETE CASCADE,
  file_name text NOT NULL CHECK (length(file_name) BETWEEN 1 AND 180),
  mime_type text NOT NULL CHECK (mime_type IN (
    'image/jpeg', 'image/png', 'image/webp',
    'application/pdf', 'text/plain', 'text/csv'
  )),
  file_size integer NOT NULL CHECK (file_size BETWEEN 1 AND 10485760),
  storage_path text NOT NULL UNIQUE,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, job_id)
    REFERENCES public.ai_jobs (organization_id, id) ON DELETE CASCADE
);
CREATE INDEX ai_job_files_job_idx
  ON public.ai_job_files (organization_id, job_id);
CREATE TABLE public.ai_job_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  job_id uuid NOT NULL REFERENCES public.ai_jobs (id) ON DELETE CASCADE,
  actor_user_id uuid,
  event_type text NOT NULL CHECK (event_type IN (
    'created', 'uploaded', 'processing', 'proposed', 'proposal_edited',
    'failed', 'approved', 'rejected'
  )),
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, job_id)
    REFERENCES public.ai_jobs (organization_id, id) ON DELETE CASCADE
);
CREATE TABLE public.ai_usage (
  job_id uuid PRIMARY KEY REFERENCES public.ai_jobs (id) ON DELETE CASCADE,
  organization_id uuid NOT NULL,
  user_id uuid NOT NULL,
  model text NOT NULL,
  input_tokens integer NOT NULL CHECK (input_tokens >= 0),
  output_tokens integer NOT NULL CHECK (output_tokens >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, user_id)
    REFERENCES public.organization_memberships (organization_id, user_id)
    ON DELETE CASCADE,
  FOREIGN KEY (organization_id, job_id)
    REFERENCES public.ai_jobs (organization_id, id) ON DELETE CASCADE
);
ALTER TABLE public.ai_jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ai_job_files ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ai_job_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ai_usage ENABLE ROW LEVEL SECURITY;
CREATE POLICY ai_jobs_creator_read
  ON public.ai_jobs FOR SELECT TO authenticated
  USING (created_by = (SELECT auth.uid())
    AND public.is_organization_member(organization_id));
CREATE POLICY ai_job_files_creator_read
  ON public.ai_job_files FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.ai_jobs AS job
    WHERE job.organization_id = ai_job_files.organization_id
      AND job.id = ai_job_files.job_id
      AND job.created_by = (SELECT auth.uid())
  ));
CREATE POLICY ai_job_events_creator_read
  ON public.ai_job_events FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.ai_jobs AS job
    WHERE job.organization_id = ai_job_events.organization_id
      AND job.id = ai_job_events.job_id
      AND job.created_by = (SELECT auth.uid())
  ));
CREATE POLICY ai_usage_creator_read
  ON public.ai_usage FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid())
    AND public.is_organization_member(organization_id));
REVOKE ALL ON public.ai_jobs, public.ai_job_files,
  public.ai_job_events, public.ai_usage FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.ai_jobs, public.ai_job_files,
  public.ai_job_events, public.ai_usage TO authenticated;

CREATE POLICY ai_inputs_read_owner
  ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'ai-inputs' AND EXISTS (
    SELECT 1
    FROM public.ai_job_files AS file
    JOIN public.ai_jobs AS job
      ON job.organization_id = file.organization_id AND job.id = file.job_id
    WHERE file.storage_path = name
      AND job.created_by = (SELECT auth.uid())
      AND job.status <> 'uploading'
  ));
CREATE POLICY ai_inputs_insert_registered
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'ai-inputs' AND EXISTS (
    SELECT 1
    FROM public.ai_job_files AS file
    JOIN public.ai_jobs AS job
      ON job.organization_id = file.organization_id AND job.id = file.job_id
    WHERE file.storage_path = name
      AND job.created_by = (SELECT auth.uid())
      AND job.status = 'uploading'
  ));
CREATE POLICY ai_inputs_delete_owner
  ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'ai-inputs' AND EXISTS (
    SELECT 1
    FROM public.ai_job_files AS file
    JOIN public.ai_jobs AS job
      ON job.organization_id = file.organization_id AND job.id = file.job_id
    WHERE file.storage_path = name
      AND job.created_by = (SELECT auth.uid())
      AND job.status IN ('uploading', 'failed', 'rejected')
  ));

CREATE FUNCTION public.create_ai_job(
  p_organization_id uuid,
  p_project_id uuid,
  p_intent text,
  p_question text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_job_id uuid;
BEGIN
  IF NOT public.is_organization_member(p_organization_id)
     OR NOT public.can_read_project(p_organization_id, p_project_id) THEN
    RAISE EXCEPTION 'AI processing requires access to the selected project'
      USING ERRCODE = '42501';
  END IF;
  IF p_intent NOT IN ('project_extraction', 'image_qa', 'design_review')
     OR p_question IS NULL OR length(btrim(p_question)) NOT BETWEEN 1 AND 4000 THEN
    RAISE EXCEPTION 'The AI request is invalid'
      USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.ai_jobs (
    organization_id, project_id, created_by, intent, question
  )
  VALUES (
    p_organization_id, p_project_id, (SELECT auth.uid()), p_intent, btrim(p_question)
  )
  RETURNING id INTO v_job_id;
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type
  )
  VALUES (p_organization_id, v_job_id, (SELECT auth.uid()), 'created');
  RETURN v_job_id;
END;
$function$;

CREATE FUNCTION public.register_ai_job_file(
  p_job_id uuid,
  p_file_name text,
  p_mime_type text,
  p_file_size integer
)
RETURNS TABLE (file_id uuid, storage_path text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_job public.ai_jobs%ROWTYPE;
  v_file_id uuid := gen_random_uuid();
  v_safe_name text;
  v_count integer;
  v_total bigint;
BEGIN
  SELECT * INTO v_job
  FROM public.ai_jobs AS job
  WHERE job.id = p_job_id
    AND job.created_by = (SELECT auth.uid())
    AND job.status = 'uploading'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI upload is unavailable'
      USING ERRCODE = '42501';
  END IF;
  IF p_file_name IS NULL OR length(p_file_name) NOT BETWEEN 1 AND 180
     OR p_mime_type NOT IN (
       'image/jpeg', 'image/png', 'image/webp',
       'application/pdf', 'text/plain', 'text/csv'
     )
     OR p_file_size IS NULL OR p_file_size NOT BETWEEN 1 AND 10485760 THEN
    RAISE EXCEPTION 'File type, name, or size is not allowed'
      USING ERRCODE = '22023';
  END IF;
  SELECT count(*)::integer, COALESCE(sum(file.file_size), 0)::bigint
  INTO v_count, v_total
  FROM public.ai_job_files AS file
  WHERE file.job_id = p_job_id;
  IF v_count >= 5 OR v_total + p_file_size > 26214400 THEN
    RAISE EXCEPTION 'A request can include at most five files and 25 MiB total'
      USING ERRCODE = '22023';
  END IF;
  v_safe_name := regexp_replace(p_file_name, '[^A-Za-z0-9._-]', '_', 'g');
  INSERT INTO public.ai_job_files (
    id, organization_id, job_id, file_name, mime_type, file_size, storage_path
  )
  VALUES (
    v_file_id, v_job.organization_id, v_job.id, p_file_name, p_mime_type,
    p_file_size,
    v_job.organization_id::text || '/' || v_job.id::text || '/'
      || v_file_id::text || '-' || v_safe_name
  );
  RETURN QUERY SELECT v_file_id,
    v_job.organization_id::text || '/' || v_job.id::text || '/'
      || v_file_id::text || '-' || v_safe_name;
END;
$function$;

CREATE FUNCTION public.finalize_ai_job_upload(p_job_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_job public.ai_jobs%ROWTYPE;
  v_file_count integer;
  v_uploaded_count integer;
BEGIN
  SELECT * INTO v_job
  FROM public.ai_jobs AS job
  WHERE job.id = p_job_id AND job.created_by = (SELECT auth.uid())
    AND job.status = 'uploading'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI upload is unavailable'
      USING ERRCODE = '42501';
  END IF;
  SELECT count(*)::integer,
         count(object.id)::integer
  INTO v_file_count, v_uploaded_count
  FROM public.ai_job_files AS file
  LEFT JOIN storage.objects AS object
    ON object.bucket_id = 'ai-inputs' AND object.name = file.storage_path
  WHERE file.job_id = p_job_id;
  IF v_file_count NOT BETWEEN 1 AND 5 OR v_uploaded_count <> v_file_count THEN
    RAISE EXCEPTION 'All registered files must finish uploading before processing'
      USING ERRCODE = '22023';
  END IF;
  UPDATE public.ai_jobs SET status = 'uploaded', updated_at = pg_catalog.now()
  WHERE id = p_job_id;
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type,
    details
  )
  VALUES (
    v_job.organization_id, p_job_id, (SELECT auth.uid()), 'uploaded',
    pg_catalog.jsonb_build_object('file_count', v_file_count)
  );
END;
$function$;

CREATE FUNCTION public.claim_ai_job(p_job_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_job public.ai_jobs%ROWTYPE;
BEGIN
  SELECT * INTO v_job FROM public.ai_jobs
  WHERE id = p_job_id AND created_by = (SELECT auth.uid())
    AND status = 'uploaded'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI job is unavailable or already claimed'
      USING ERRCODE = '42501';
  END IF;
  UPDATE public.ai_jobs SET status = 'processing', updated_at = pg_catalog.now()
  WHERE id = p_job_id;
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type
  )
  VALUES (v_job.organization_id, p_job_id, (SELECT auth.uid()), 'processing');
  RETURN pg_catalog.jsonb_build_object(
    'id', v_job.id, 'organization_id', v_job.organization_id,
    'project_id', v_job.project_id, 'intent', v_job.intent,
    'question', v_job.question
  );
END;
$function$;

CREATE FUNCTION public.complete_ai_job(
  p_job_id uuid,
  p_result jsonb,
  p_model text,
  p_input_tokens integer,
  p_output_tokens integer
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_job public.ai_jobs%ROWTYPE;
BEGIN
  SELECT * INTO v_job FROM public.ai_jobs
  WHERE id = p_job_id AND created_by = (SELECT auth.uid())
    AND status = 'processing'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI job cannot be completed by this user'
      USING ERRCODE = '42501';
  END IF;
  IF p_result IS NULL OR pg_catalog.jsonb_typeof(p_result) <> 'object'
     OR pg_catalog.jsonb_typeof(p_result->'summary') <> 'string'
     OR pg_catalog.jsonb_typeof(p_result->'answer') <> 'string'
     OR pg_catalog.jsonb_typeof(p_result->'tasks') <> 'array'
     OR pg_catalog.jsonb_typeof(p_result->'milestones') <> 'array'
     OR pg_catalog.jsonb_typeof(p_result->'design_recommendations') <> 'array'
     OR pg_catalog.jsonb_array_length(p_result->'tasks') > 30
     OR pg_catalog.jsonb_array_length(p_result->'milestones') > 20
     OR pg_catalog.jsonb_array_length(p_result->'design_recommendations') > 20
     OR p_model IS NULL OR length(p_model) > 100
     OR p_input_tokens IS NULL OR p_input_tokens < 0 OR p_input_tokens > 1000000
     OR p_output_tokens IS NULL OR p_output_tokens < 0 OR p_output_tokens > 1000000 THEN
    RAISE EXCEPTION 'AI response did not match the required result schema'
      USING ERRCODE = '22023';
  END IF;
  UPDATE public.ai_jobs
  SET status = 'proposed', result = p_result, model = p_model,
      completed_at = pg_catalog.now(), updated_at = pg_catalog.now()
  WHERE id = p_job_id;
  INSERT INTO public.ai_usage (
    job_id, organization_id, user_id, model, input_tokens, output_tokens
  )
  VALUES (
    p_job_id, v_job.organization_id, (SELECT auth.uid()), p_model,
    p_input_tokens, p_output_tokens
  );
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type,
    details
  )
  VALUES (
    v_job.organization_id, p_job_id, (SELECT auth.uid()), 'proposed',
    pg_catalog.jsonb_build_object('model', p_model)
  );
END;
$function$;

CREATE FUNCTION public.fail_ai_job(p_job_id uuid, p_failure_code text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_org uuid;
BEGIN
  UPDATE public.ai_jobs
  SET status = 'failed',
      failure_code = left(COALESCE(p_failure_code, 'processing_failed'), 80),
      updated_at = pg_catalog.now()
  WHERE id = p_job_id AND created_by = (SELECT auth.uid())
    AND status = 'processing'
  RETURNING organization_id INTO v_org;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI job cannot be failed by this user'
      USING ERRCODE = '42501';
  END IF;
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type,
    details
  )
  VALUES (
    v_org, p_job_id, (SELECT auth.uid()), 'failed',
    pg_catalog.jsonb_build_object('failure_code', left(COALESCE(p_failure_code, 'processing_failed'), 80))
  );
END;
$function$;

CREATE FUNCTION public.apply_ai_task_proposal(
  p_job_id uuid,
  p_confirmed boolean
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_job public.ai_jobs%ROWTYPE;
  v_task jsonb;
  v_count integer := 0;
  v_title text;
  v_priority text;
BEGIN
  SELECT * INTO v_job FROM public.ai_jobs
  WHERE id = p_job_id AND created_by = (SELECT auth.uid())
    AND status = 'proposed'
  FOR UPDATE;
  IF NOT FOUND OR p_confirmed IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'An explicit confirmation is required to apply this proposal'
      USING ERRCODE = '42501';
  END IF;
  IF NOT public.can_manage_project_tasks(
    v_job.organization_id, v_job.project_id
  ) THEN
    RAISE EXCEPTION 'You cannot create tasks in the selected project'
      USING ERRCODE = '42501';
  END IF;
  IF pg_catalog.jsonb_typeof(v_job.result->'tasks') <> 'array'
     OR pg_catalog.jsonb_array_length(v_job.result->'tasks') > 30 THEN
    RAISE EXCEPTION 'AI task proposals are invalid'
      USING ERRCODE = '22023';
  END IF;
  FOR v_task IN SELECT value FROM pg_catalog.jsonb_array_elements(v_job.result->'tasks')
  LOOP
    v_title := btrim(v_task->>'title');
    v_priority := COALESCE(v_task->>'priority', 'normal');
    IF v_title IS NULL OR length(v_title) NOT BETWEEN 1 AND 240
       OR COALESCE(length(v_task->>'description'), 0) > 4000
       OR v_priority NOT IN ('low', 'normal', 'high', 'urgent') THEN
      RAISE EXCEPTION 'An AI task proposal did not pass validation'
        USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.tasks (
      organization_id, project_id, title, description, status, priority
    )
    VALUES (
      v_job.organization_id, v_job.project_id, v_title,
      NULLIF(btrim(v_task->>'description'), ''), 'todo', v_priority
    );
    v_count := v_count + 1;
  END LOOP;
  UPDATE public.ai_jobs
  SET status = 'applied', applied_at = pg_catalog.now(),
      updated_at = pg_catalog.now()
  WHERE id = p_job_id;
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type,
    details
  )
  VALUES (
    v_job.organization_id, p_job_id, (SELECT auth.uid()), 'approved',
    pg_catalog.jsonb_build_object('created_task_count', v_count)
  );
  RETURN v_count;
END;
$function$;

CREATE FUNCTION public.revise_ai_task_proposal(
  p_job_id uuid,
  p_tasks jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_job public.ai_jobs%ROWTYPE;
  v_task jsonb;
  v_title text;
  v_priority text;
BEGIN
  SELECT * INTO v_job FROM public.ai_jobs
  WHERE id = p_job_id AND created_by = (SELECT auth.uid())
    AND status = 'proposed'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI proposal is unavailable'
      USING ERRCODE = '42501';
  END IF;
  IF p_tasks IS NULL OR pg_catalog.jsonb_typeof(p_tasks) <> 'array'
     OR pg_catalog.jsonb_array_length(p_tasks) > 30 THEN
    RAISE EXCEPTION 'Edited task proposals are invalid'
      USING ERRCODE = '22023';
  END IF;
  FOR v_task IN SELECT value FROM pg_catalog.jsonb_array_elements(p_tasks)
  LOOP
    v_title := btrim(v_task->>'title');
    v_priority := COALESCE(v_task->>'priority', 'normal');
    IF v_title IS NULL OR length(v_title) NOT BETWEEN 1 AND 240
       OR COALESCE(length(v_task->>'description'), 0) > 4000
       OR v_priority NOT IN ('low', 'normal', 'high', 'urgent') THEN
      RAISE EXCEPTION 'An edited task proposal did not pass validation'
        USING ERRCODE = '22023';
    END IF;
  END LOOP;
  UPDATE public.ai_jobs
  SET result = result || pg_catalog.jsonb_build_object('tasks', p_tasks),
      updated_at = pg_catalog.now()
  WHERE id = p_job_id;
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type, details
  )
  VALUES (
    v_job.organization_id, p_job_id, (SELECT auth.uid()), 'proposal_edited',
    pg_catalog.jsonb_build_object('task_count', pg_catalog.jsonb_array_length(p_tasks))
  );
END;
$function$;

CREATE FUNCTION public.reject_ai_proposal(p_job_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_org uuid;
BEGIN
  UPDATE public.ai_jobs
  SET status = 'rejected', updated_at = pg_catalog.now()
  WHERE id = p_job_id AND created_by = (SELECT auth.uid())
    AND status = 'proposed'
  RETURNING organization_id INTO v_org;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI proposal is unavailable'
      USING ERRCODE = '42501';
  END IF;
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type
  )
  VALUES (v_org, p_job_id, (SELECT auth.uid()), 'rejected');
END;
$function$;

CREATE FUNCTION public.cancel_ai_job(p_job_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  DELETE FROM public.ai_jobs
  WHERE id = p_job_id
    AND created_by = (SELECT auth.uid())
    AND status = 'uploading';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Only an unfinished upload can be cancelled'
      USING ERRCODE = '42501';
  END IF;
END;
$function$;

CREATE FUNCTION public.list_expired_ai_files()
RETURNS TABLE (job_id uuid, storage_path text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role' THEN
    RAISE EXCEPTION 'AI retention cleanup requires service role'
      USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT file.job_id, file.storage_path
  FROM public.ai_job_files AS file
  JOIN public.ai_jobs AS job
    ON job.organization_id = file.organization_id AND job.id = file.job_id
  JOIN public.organization_settings AS settings
    ON settings.organization_id = job.organization_id
  WHERE job.created_at < pg_catalog.clock_timestamp()
    - pg_catalog.make_interval(days => settings.ai_retention_days);
END;
$function$;

CREATE FUNCTION public.delete_expired_ai_jobs()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_count integer;
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role' THEN
    RAISE EXCEPTION 'AI retention cleanup requires service role'
      USING ERRCODE = '42501';
  END IF;
  DELETE FROM public.ai_jobs AS job
  USING public.organization_settings AS settings
  WHERE settings.organization_id = job.organization_id
    AND job.created_at < pg_catalog.clock_timestamp()
      - pg_catalog.make_interval(days => settings.ai_retention_days);
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$function$;

REVOKE ALL ON FUNCTION public.create_ai_job(uuid, uuid, text, text)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.register_ai_job_file(uuid, text, text, integer)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.finalize_ai_job_upload(uuid)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.claim_ai_job(uuid)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.complete_ai_job(uuid, jsonb, text, integer, integer)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fail_ai_job(uuid, text)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.apply_ai_task_proposal(uuid, boolean)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revise_ai_task_proposal(uuid, jsonb)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.reject_ai_proposal(uuid)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.cancel_ai_job(uuid)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_expired_ai_files()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.delete_expired_ai_jobs()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_ai_job(uuid, uuid, text, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.register_ai_job_file(uuid, text, text, integer)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_ai_job_upload(uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.claim_ai_job(uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.complete_ai_job(uuid, jsonb, text, integer, integer)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.fail_ai_job(uuid, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_ai_task_proposal(uuid, boolean)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.revise_ai_task_proposal(uuid, jsonb)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.reject_ai_proposal(uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_ai_job(uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_expired_ai_files()
  TO service_role;
GRANT EXECUTE ON FUNCTION public.delete_expired_ai_jobs()
  TO service_role;

COMMIT;
