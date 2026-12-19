BEGIN;

ALTER TABLE public.notification_preferences
  DROP CONSTRAINT notification_preferences_event_type_check,
  ADD CONSTRAINT notification_preferences_event_type_check
    CHECK (event_type IN (
      'task_assignment', 'task_update', 'task_comment', 'project_change',
      'leave_submission', 'leave_decision', 'employee_event',
      'organization_event'
    ));

ALTER TABLE public.notifications
  DROP CONSTRAINT notifications_event_type_check,
  ADD CONSTRAINT notifications_event_type_check
    CHECK (event_type IN (
      'task_assignment', 'task_update', 'task_comment', 'project_change',
      'leave_submission', 'leave_decision', 'employee_event',
      'organization_event'
    )),
  DROP CONSTRAINT notifications_source_type_check,
  ADD CONSTRAINT notifications_source_type_check
    CHECK (source_type IN (
      'task_activity', 'project_update', 'leave_request_event',
      'employee_event', 'organization_event'
    )),
  ADD COLUMN dismissed_at timestamptz,
  ADD COLUMN in_app_visible boolean NOT NULL DEFAULT true;

CREATE TABLE public.email_delivery_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  recipient_user_id uuid NOT NULL,
  notification_id uuid NOT NULL UNIQUE
    REFERENCES public.notifications (id) ON DELETE CASCADE,
  status text NOT NULL DEFAULT 'queued'
    CHECK (status IN ('queued', 'sending', 'delivered', 'failed', 'cancelled')),
  attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  retry_count integer NOT NULL DEFAULT 0 CHECK (retry_count >= 0),
  available_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  last_attempt_at timestamptz,
  last_error text CHECK (last_error IS NULL OR length(last_error) <= 500),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (organization_id, recipient_user_id)
    REFERENCES public.organization_memberships (organization_id, user_id)
    ON DELETE CASCADE
);
CREATE INDEX email_delivery_jobs_queue_idx
  ON public.email_delivery_jobs (available_at, created_at)
  WHERE status = 'queued';
CREATE INDEX email_delivery_jobs_recipient_idx
  ON public.email_delivery_jobs (
    organization_id, recipient_user_id, created_at DESC
  );

CREATE TABLE public.email_delivery_attempts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  job_id uuid REFERENCES public.email_delivery_jobs (id) ON DELETE CASCADE,
  organization_id uuid NOT NULL
    REFERENCES public.organizations (id) ON DELETE CASCADE,
  recipient_user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  requested_by uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  event_type text NOT NULL CHECK (event_type IN (
    'task_assignment', 'task_update', 'task_comment', 'project_change',
    'leave_submission', 'leave_decision', 'employee_event',
    'organization_event', 'organization_invitation', 'email_test'
  )),
  idempotency_key text NOT NULL UNIQUE
    CHECK (length(idempotency_key) BETWEEN 1 AND 160),
  provider text,
  status text NOT NULL CHECK (status IN ('sending', 'delivered', 'failed')),
  error_message text CHECK (
    error_message IS NULL OR length(error_message) <= 500
  ),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  completed_at timestamptz
);
CREATE INDEX email_delivery_attempts_org_recent_idx
  ON public.email_delivery_attempts (organization_id, created_at DESC);
CREATE INDEX email_delivery_attempts_job_recent_idx
  ON public.email_delivery_attempts (job_id, created_at DESC)
  WHERE job_id IS NOT NULL;

ALTER TABLE public.email_delivery_jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.email_delivery_attempts ENABLE ROW LEVEL SECURITY;
CREATE POLICY email_delivery_jobs_recipient_read
  ON public.email_delivery_jobs FOR SELECT TO authenticated
  USING (
    recipient_user_id = (SELECT auth.uid())
    AND public.is_organization_member(organization_id)
  );
CREATE POLICY email_delivery_attempts_owner_read
  ON public.email_delivery_attempts FOR SELECT TO authenticated
  USING (
    requested_by = (SELECT auth.uid())
    OR (
      recipient_user_id = (SELECT auth.uid())
      AND public.is_organization_member(organization_id)
    )
  );
REVOKE ALL ON public.email_delivery_jobs, public.email_delivery_attempts
  FROM PUBLIC, anon, authenticated;
GRANT SELECT (
  id, organization_id, recipient_user_id, notification_id, status,
  attempt_count, available_at, last_attempt_at, last_error, created_at,
  updated_at
) ON public.email_delivery_jobs TO authenticated;
GRANT UPDATE (dismissed_at) ON public.notifications TO authenticated;
GRANT SELECT (
  id, job_id, organization_id, recipient_user_id, requested_by, event_type,
  provider, status, error_message, created_at, completed_at
) ON public.email_delivery_attempts TO authenticated;
GRANT ALL ON public.email_delivery_jobs, public.email_delivery_attempts
  TO service_role;

CREATE OR REPLACE FUNCTION public.write_notification(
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
     OR p_event_type IS NULL
     OR p_event_type NOT IN (
       'task_assignment', 'task_update', 'task_comment', 'project_change',
       'leave_submission', 'leave_decision', 'employee_event',
       'organization_event'
     )
     OR p_source_type IS NULL
     OR p_source_type NOT IN (
       'task_activity', 'project_update', 'leave_request_event',
       'employee_event', 'organization_event'
     )
     OR p_source_event_id IS NULL
     OR p_target_path IS NULL
     OR p_target_path NOT LIKE '/app/%'
     OR NOT EXISTS (
       SELECT 1
       FROM public.organization_memberships AS membership
       WHERE membership.organization_id = p_organization_id
         AND membership.user_id = p_recipient_user_id
     )
     OR (
       NOT COALESCE((
         SELECT preference.in_app_enabled
         FROM public.notification_preferences AS preference
         WHERE preference.organization_id = p_organization_id
           AND preference.user_id = p_recipient_user_id
           AND preference.event_type = p_event_type
       ), true)
       AND NOT COALESCE((
         SELECT preference.email_enabled
         FROM public.notification_preferences AS preference
         WHERE preference.organization_id = p_organization_id
           AND preference.user_id = p_recipient_user_id
           AND preference.event_type = p_event_type
       ), false)
     ) THEN
    RETURN;
  END IF;

  INSERT INTO public.notifications (
    organization_id, recipient_user_id, event_type, source_type,
    source_event_id, title, body, target_path, in_app_visible
  )
  VALUES (
    p_organization_id, p_recipient_user_id, p_event_type, p_source_type,
    p_source_event_id, left(btrim(p_title), 160), left(btrim(p_body), 500),
    p_target_path, COALESCE((
      SELECT preference.in_app_enabled
      FROM public.notification_preferences AS preference
      WHERE preference.organization_id = p_organization_id
        AND preference.user_id = p_recipient_user_id
        AND preference.event_type = p_event_type
    ), true)
  )
  ON CONFLICT (
    organization_id, recipient_user_id, source_type, source_event_id
  ) DO NOTHING;
END;
$function$;

CREATE FUNCTION public.enqueue_notification_email()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  INSERT INTO public.email_delivery_jobs (
    organization_id, recipient_user_id, notification_id
  )
  SELECT NEW.organization_id, NEW.recipient_user_id, NEW.id
  FROM public.notification_preferences AS preference
  WHERE preference.organization_id = NEW.organization_id
    AND preference.user_id = NEW.recipient_user_id
    AND preference.event_type = NEW.event_type
    AND preference.email_enabled
  ON CONFLICT (notification_id) DO NOTHING;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER notifications_enqueue_email
  AFTER INSERT ON public.notifications
  FOR EACH ROW EXECUTE FUNCTION public.enqueue_notification_email();

CREATE FUNCTION public.sync_email_delivery_preference()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.email_enabled IS NOT DISTINCT FROM OLD.email_enabled THEN
    RETURN NEW;
  END IF;

  IF NEW.email_enabled THEN
    UPDATE public.email_delivery_jobs AS job
    SET status = 'queued',
        available_at = pg_catalog.now(),
        last_error = NULL,
        updated_at = pg_catalog.now()
    FROM public.notifications AS notification
    WHERE notification.id = job.notification_id
      AND notification.organization_id = NEW.organization_id
      AND notification.recipient_user_id = NEW.user_id
      AND notification.event_type = NEW.event_type
      AND job.status = 'cancelled';
  ELSE
    UPDATE public.email_delivery_jobs AS job
    SET status = 'cancelled',
        last_error = 'Email notifications are disabled for this event.',
        updated_at = pg_catalog.now()
    FROM public.notifications AS notification
    WHERE notification.id = job.notification_id
      AND notification.organization_id = NEW.organization_id
      AND notification.recipient_user_id = NEW.user_id
      AND notification.event_type = NEW.event_type
      AND job.status = 'queued';
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER notification_preferences_sync_email_jobs
  AFTER UPDATE OF email_enabled ON public.notification_preferences
  FOR EACH ROW EXECUTE FUNCTION public.sync_email_delivery_preference();

CREATE FUNCTION public.notify_from_employee_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_event_id uuid := gen_random_uuid();
  v_actor uuid := (SELECT auth.uid());
  v_member record;
  v_employee_name text;
BEGIN
  IF TG_OP = 'UPDATE'
     AND NEW.first_name IS NOT DISTINCT FROM OLD.first_name
     AND NEW.last_name IS NOT DISTINCT FROM OLD.last_name
     AND NEW.department_id IS NOT DISTINCT FROM OLD.department_id
     AND NEW.user_id IS NOT DISTINCT FROM OLD.user_id
     AND NEW.employment_status IS NOT DISTINCT FROM OLD.employment_status
     AND NEW.work_email IS NOT DISTINCT FROM OLD.work_email
     AND NEW.manager_employee_id IS NOT DISTINCT FROM OLD.manager_employee_id THEN
    RETURN NEW;
  END IF;

  v_employee_name := btrim(NEW.first_name || ' ' || NEW.last_name);
  FOR v_member IN
    SELECT membership.user_id
    FROM public.organization_memberships AS membership
    JOIN public.organization_roles AS role
      ON role.organization_id = membership.organization_id
     AND role.id = membership.role_id
    WHERE membership.organization_id = NEW.organization_id
      AND role.role_key IN ('owner', 'admin')
      AND membership.user_id IS DISTINCT FROM v_actor
  LOOP
    PERFORM public.write_notification(
      NEW.organization_id, v_member.user_id, 'employee_event',
      'employee_event', v_event_id,
      CASE
        WHEN TG_OP = 'INSERT' THEN 'Employee record created'
        ELSE 'Employee record updated'
      END,
      v_employee_name || ' has an employee record update.',
      '/app/employees/' || NEW.id::text
    );
  END LOOP;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER employees_create_notifications
  AFTER INSERT OR UPDATE ON public.employees
  FOR EACH ROW EXECUTE FUNCTION public.notify_from_employee_event();

CREATE FUNCTION public.notify_from_organization_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_event_id uuid := gen_random_uuid();
  v_actor uuid := (SELECT auth.uid());
  v_member record;
  v_organization_id uuid;
  v_title text;
  v_body text;
  v_target_path text;
  v_subject_user_id uuid;
  v_admin_recipients_only boolean := false;
BEGIN
  IF TG_TABLE_NAME = 'organizations' THEN
    IF TG_OP = 'UPDATE'
       AND NEW.name IS NOT DISTINCT FROM OLD.name
       AND NEW.slug IS NOT DISTINCT FROM OLD.slug THEN
      RETURN NEW;
    END IF;
    v_organization_id := NEW.id;
    v_title := 'Organization settings updated';
    v_body := 'Organization profile changed.';
    v_target_path := '/app/settings';
  ELSIF TG_TABLE_NAME = 'organization_memberships' THEN
    IF TG_OP = 'UPDATE' AND NEW.role_id IS NOT DISTINCT FROM OLD.role_id THEN
      RETURN NEW;
    END IF;
    v_organization_id := NEW.organization_id;
    v_subject_user_id := NEW.user_id;
    v_admin_recipients_only := true;
    v_title := 'Organization membership updated';
    v_body := 'A member joined or their organization role changed.';
    v_target_path := '/app/settings';
  ELSIF TG_TABLE_NAME = 'organization_settings' THEN
    IF TG_OP = 'UPDATE'
       AND NEW.time_zone IS NOT DISTINCT FROM OLD.time_zone
       AND NEW.locale IS NOT DISTINCT FROM OLD.locale THEN
      RETURN NEW;
    END IF;
    v_organization_id := NEW.organization_id;
    v_title := 'Organization settings updated';
    v_body := 'Organization profile or settings changed.';
    v_target_path := '/app/settings';
  ELSE
    IF TG_OP = 'UPDATE'
       AND NEW.title IS NOT DISTINCT FROM OLD.title
       AND NEW.description IS NOT DISTINCT FROM OLD.description
       AND NEW.starts_at IS NOT DISTINCT FROM OLD.starts_at
       AND NEW.ends_at IS NOT DISTINCT FROM OLD.ends_at THEN
      RETURN NEW;
    END IF;
    IF NEW.event_type <> 'organization_event'
       OR NEW.department_id IS NOT NULL
       OR NEW.project_id IS NOT NULL
       OR NEW.employee_id IS NOT NULL THEN
      RETURN NEW;
    END IF;
    v_organization_id := NEW.organization_id;
    v_title := 'Organization event updated';
    v_body := NEW.title;
    v_target_path := '/app/calendar';
  END IF;

  FOR v_member IN
    SELECT membership.user_id
    FROM public.organization_memberships AS membership
    LEFT JOIN public.organization_roles AS role
      ON role.organization_id = membership.organization_id
     AND role.id = membership.role_id
    WHERE membership.organization_id = v_organization_id
      AND membership.user_id IS DISTINCT FROM v_actor
      AND (
        NOT v_admin_recipients_only
        OR membership.user_id = v_subject_user_id
        OR role.role_key IN ('owner', 'admin')
      )
  LOOP
    PERFORM public.write_notification(
      v_organization_id, v_member.user_id, 'organization_event',
      'organization_event', v_event_id,
      v_title, v_body, v_target_path
    );
  END LOOP;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER organizations_create_notifications
  AFTER UPDATE ON public.organizations
  FOR EACH ROW EXECUTE FUNCTION public.notify_from_organization_event();
CREATE TRIGGER organization_memberships_create_notifications
  AFTER INSERT OR UPDATE ON public.organization_memberships
  FOR EACH ROW EXECUTE FUNCTION public.notify_from_organization_event();
CREATE TRIGGER organization_settings_create_notifications
  AFTER UPDATE ON public.organization_settings
  FOR EACH ROW EXECUTE FUNCTION public.notify_from_organization_event();
CREATE TRIGGER organization_calendar_events_create_notifications
  AFTER INSERT OR UPDATE ON public.organization_calendar_events
  FOR EACH ROW EXECUTE FUNCTION public.notify_from_organization_event();

CREATE OR REPLACE FUNCTION public.get_organization_invitation(p_token text)
RETURNS TABLE (
  organization_name text,
  invited_email text,
  role_key text,
  requires_password_setup boolean,
  invitation_expires_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_token_hash text;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'Invitation is invalid, expired, or unavailable'
      USING ERRCODE = '42501';
  END IF;

  v_token_hash := pg_catalog.encode(
    extensions.digest(pg_catalog.convert_to(p_token, 'UTF8'), 'sha256'),
    'hex'
  );
  RETURN QUERY
  SELECT organization.name,
    invitation.invited_email,
    invitation.role_key,
    invitation.requires_password_setup AND NOT EXISTS (
      SELECT 1
      FROM auth.users AS auth_user
      WHERE auth_user.id = (SELECT auth.uid())
        AND pg_catalog.lower(auth_user.email) = invitation.invited_email
        AND COALESCE(auth_user.encrypted_password, '') <> ''
    ),
    invitation.expires_at
  FROM public.organization_invitations AS invitation
  JOIN public.organizations AS organization
    ON organization.id = invitation.organization_id
  WHERE invitation.token_hash = v_token_hash
    AND invitation.status = 'pending'
    AND invitation.expires_at > pg_catalog.now();

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invitation is invalid, expired, or unavailable'
      USING ERRCODE = '42501';
  END IF;
END;
$function$;

CREATE FUNCTION public.claim_email_delivery_jobs(
  p_recipient_user_id uuid,
  p_limit integer DEFAULT 10
)
RETURNS TABLE (
  attempt_id uuid,
  job_id uuid,
  notification_id uuid,
  organization_id uuid,
  event_type text,
  title text,
  body text,
  target_path text,
  recipient_email text,
  attempt_count integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role' THEN
    RAISE EXCEPTION 'Email job processing requires service role'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.email_delivery_attempts AS attempt
  SET status = 'failed',
      error_message = 'The previous email attempt timed out.',
      completed_at = pg_catalog.now()
  FROM public.email_delivery_jobs AS job
  WHERE attempt.job_id = job.id
    AND attempt.status = 'sending'
    AND job.status = 'sending'
    AND job.last_attempt_at < pg_catalog.now() - interval '10 minutes';

  UPDATE public.email_delivery_jobs AS job
  SET status = CASE WHEN job.attempt_count >= 5 THEN 'failed' ELSE 'queued' END,
      available_at = pg_catalog.now(),
      last_error = 'The previous email attempt timed out.',
      updated_at = pg_catalog.now()
  WHERE job.status = 'sending'
    AND job.last_attempt_at < pg_catalog.now() - interval '10 minutes';

  RETURN QUERY
  WITH candidates AS (
    SELECT job.id
    FROM public.email_delivery_jobs AS job
    WHERE (
        p_recipient_user_id IS NULL
        OR job.recipient_user_id = p_recipient_user_id
      )
      AND job.status = 'queued'
      AND job.available_at <= pg_catalog.now()
      AND job.attempt_count < 5
      AND EXISTS (
        SELECT 1
        FROM public.notifications AS notification
        JOIN public.notification_preferences AS preference
          ON preference.organization_id = notification.organization_id
         AND preference.user_id = notification.recipient_user_id
         AND preference.event_type = notification.event_type
         AND preference.email_enabled
        WHERE notification.id = job.notification_id
      )
    ORDER BY job.available_at, job.created_at
    LIMIT LEAST(GREATEST(COALESCE(p_limit, 10), 1), 20)
    FOR UPDATE SKIP LOCKED
  ), claimed AS (
    UPDATE public.email_delivery_jobs AS job
    SET status = 'sending',
        attempt_count = job.attempt_count + 1,
        last_attempt_at = pg_catalog.now(),
        last_error = NULL,
        updated_at = pg_catalog.now()
    FROM candidates
    WHERE job.id = candidates.id
    RETURNING job.id, job.organization_id, job.recipient_user_id,
      job.notification_id, job.attempt_count, job.retry_count
  ), new_attempts AS (
    INSERT INTO public.email_delivery_attempts (
      job_id, organization_id, recipient_user_id, event_type,
      idempotency_key, status
    )
    SELECT claimed.id, claimed.organization_id, claimed.recipient_user_id,
      notification.event_type,
      'notification:' || claimed.id::text || ':'
        || claimed.retry_count::text || ':' || claimed.attempt_count::text,
      'sending'
    FROM claimed
    JOIN public.notifications AS notification
      ON notification.id = claimed.notification_id
    RETURNING id, job_id
  )
  SELECT new_attempts.id, claimed.id, claimed.notification_id,
    claimed.organization_id, notification.event_type, notification.title,
    notification.body, notification.target_path, auth_user.email::text,
    claimed.attempt_count
  FROM claimed
  JOIN new_attempts ON new_attempts.job_id = claimed.id
  JOIN public.notifications AS notification
    ON notification.id = claimed.notification_id
  JOIN auth.users AS auth_user
    ON auth_user.id = claimed.recipient_user_id;
END;
$function$;

CREATE FUNCTION public.record_email_delivery_result(
  p_attempt_id uuid,
  p_success boolean,
  p_provider text,
  p_error_message text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_job_id uuid;
  v_attempt_count integer;
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role'
     OR p_attempt_id IS NULL
     OR p_success IS NULL THEN
    RAISE EXCEPTION 'Email delivery update requires service role'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.email_delivery_attempts
  SET status = CASE WHEN p_success THEN 'delivered' ELSE 'failed' END,
      provider = NULLIF(left(btrim(COALESCE(p_provider, '')), 40), ''),
      error_message = CASE WHEN p_success THEN NULL
        ELSE left(btrim(COALESCE(p_error_message, 'Email delivery failed.')), 500)
      END,
      completed_at = pg_catalog.now()
  WHERE id = p_attempt_id
    AND status = 'sending'
    AND job_id IS NOT NULL
  RETURNING job_id INTO v_job_id;

  IF v_job_id IS NULL THEN
    RAISE EXCEPTION 'Email delivery attempt is unavailable'
      USING ERRCODE = 'P0002';
  END IF;

  SELECT job.attempt_count
  INTO v_attempt_count
  FROM public.email_delivery_jobs AS job
  WHERE job.id = v_job_id;

  UPDATE public.email_delivery_jobs AS job
  SET status = CASE
        WHEN p_success THEN 'delivered'
        WHEN v_attempt_count >= 5 THEN 'failed'
        ELSE 'queued'
      END,
      available_at = CASE WHEN p_success OR v_attempt_count >= 5
        THEN job.available_at
        ELSE pg_catalog.now()
          + pg_catalog.make_interval(secs => LEAST(3600, 30 * (2 ^ v_attempt_count)::integer))
      END,
      last_error = CASE WHEN p_success THEN NULL
        ELSE left(btrim(COALESCE(p_error_message, 'Email delivery failed.')), 500)
      END,
      updated_at = pg_catalog.now()
  WHERE job.id = v_job_id;
END;
$function$;

CREATE FUNCTION public.retry_email_delivery(p_job_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to retry email delivery'
      USING ERRCODE = '28000';
  END IF;

  UPDATE public.email_delivery_jobs AS job
  SET status = 'queued',
      attempt_count = 0,
      retry_count = job.retry_count + 1,
      available_at = pg_catalog.now(),
      last_error = NULL,
      updated_at = pg_catalog.now()
  WHERE job.id = p_job_id
    AND job.recipient_user_id = (SELECT auth.uid())
    AND job.status = 'failed'
    AND EXISTS (
      SELECT 1
      FROM public.notifications AS notification
      JOIN public.notification_preferences AS preference
        ON preference.organization_id = notification.organization_id
       AND preference.user_id = notification.recipient_user_id
       AND preference.event_type = notification.event_type
       AND preference.email_enabled
      WHERE notification.id = job.notification_id
    );

  IF NOT FOUND THEN
    RAISE EXCEPTION 'This email cannot be retried'
      USING ERRCODE = '42501';
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.enqueue_notification_email()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.sync_email_delivery_preference()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.notify_from_employee_event()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.notify_from_organization_event()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.claim_email_delivery_jobs(uuid, integer)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.record_email_delivery_result(
  uuid, boolean, text, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.retry_email_delivery(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_email_delivery_jobs(uuid, integer)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.record_email_delivery_result(
  uuid, boolean, text, text
) TO service_role;
GRANT EXECUTE ON FUNCTION public.retry_email_delivery(uuid)
  TO authenticated;
REVOKE ALL ON FUNCTION public.get_organization_invitation(text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_organization_invitation(text)
  TO anon, authenticated;

COMMIT;
