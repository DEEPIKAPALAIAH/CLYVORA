BEGIN;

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
     OR p_event_type NOT IN (
       'task_assignment', 'task_update', 'task_comment', 'project_change',
       'leave_submission', 'leave_decision'
     )
     OR p_source_type NOT IN (
       'task_activity', 'project_update', 'leave_request_event'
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

CREATE OR REPLACE FUNCTION public.create_ai_job(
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
  v_actor uuid := (SELECT auth.uid());
BEGIN
  IF v_actor IS NULL
     OR NOT public.is_organization_member(p_organization_id)
     OR NOT public.can_read_project(p_organization_id, p_project_id) THEN
    RAISE EXCEPTION 'AI processing requires access to the selected project'
      USING ERRCODE = '42501';
  END IF;
  IF p_intent NOT IN ('project_extraction', 'image_qa', 'design_review')
     OR p_question IS NULL OR length(btrim(p_question)) NOT BETWEEN 1 AND 4000 THEN
    RAISE EXCEPTION 'The AI request is invalid'
      USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      p_organization_id::text || ':' || v_actor::text, 0
    )
  );
  IF (
    SELECT count(*)
    FROM public.ai_jobs AS job
    WHERE job.organization_id = p_organization_id
      AND job.created_by = v_actor
      AND job.created_at > pg_catalog.clock_timestamp() - interval '1 day'
  ) >= 20 THEN
    RAISE EXCEPTION 'The daily AI request limit has been reached'
      USING ERRCODE = '54000';
  END IF;

  INSERT INTO public.ai_jobs (
    organization_id, project_id, created_by, intent, question
  )
  VALUES (
    p_organization_id, p_project_id, v_actor, p_intent, btrim(p_question)
  )
  RETURNING id INTO v_job_id;
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type
  )
  VALUES (p_organization_id, v_job_id, v_actor, 'created');
  RETURN v_job_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.delete_expired_ai_jobs()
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
      - pg_catalog.make_interval(days => settings.ai_retention_days)
    AND NOT EXISTS (
      SELECT 1
      FROM public.ai_job_files AS file
      JOIN storage.objects AS object
        ON object.bucket_id = 'ai-inputs'
       AND object.name = file.storage_path
      WHERE file.organization_id = job.organization_id
        AND file.job_id = job.id
    );
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$function$;

CREATE FUNCTION public.validate_organization_time_zone()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_timezone_names AS zone
    WHERE zone.name = NEW.time_zone
  ) THEN
    RAISE EXCEPTION 'The time zone must be a supported IANA time zone'
      USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER organization_settings_validate_time_zone
  BEFORE INSERT OR UPDATE OF time_zone ON public.organization_settings
  FOR EACH ROW EXECUTE FUNCTION public.validate_organization_time_zone();
CREATE TRIGGER organization_calendar_events_validate_time_zone
  BEFORE INSERT OR UPDATE OF time_zone ON public.organization_calendar_events
  FOR EACH ROW EXECUTE FUNCTION public.validate_organization_time_zone();

REVOKE ALL ON FUNCTION public.write_notification(
  uuid, uuid, text, text, uuid, text, text, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_ai_job(uuid, uuid, text, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_ai_job(uuid, uuid, text, text)
  TO authenticated;
REVOKE ALL ON FUNCTION public.delete_expired_ai_jobs()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.delete_expired_ai_jobs()
  TO service_role;
REVOKE ALL ON FUNCTION public.validate_organization_time_zone()
  FROM PUBLIC, anon, authenticated;

COMMIT;
