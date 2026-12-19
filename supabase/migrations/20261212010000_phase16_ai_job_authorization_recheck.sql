BEGIN;

CREATE FUNCTION public.ai_user_can_read_project_for_ai_job(
  p_organization_id uuid,
  p_project_id uuid,
  p_user_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_role_id uuid;
  v_department_id uuid;
BEGIN
  SELECT membership.role_id INTO v_role_id
  FROM public.organization_memberships AS membership
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = p_user_id
  FOR SHARE;
  IF NOT FOUND THEN
    RETURN false;
  END IF;

  PERFORM 1
  FROM public.organization_roles AS organization_role
  WHERE organization_role.organization_id = p_organization_id
    AND organization_role.id = v_role_id
  FOR SHARE;
  PERFORM 1
  FROM public.role_permissions AS permission
  WHERE permission.organization_id = p_organization_id
    AND permission.role_id = v_role_id
    AND permission.permission_key IN (
      'projects:read', 'projects:manage', 'projects:manage_assigned'
    )
  FOR SHARE;

  SELECT project.department_id INTO v_department_id
  FROM public.projects AS project
  WHERE project.organization_id = p_organization_id
    AND project.id = p_project_id
  FOR SHARE;
  IF NOT FOUND THEN
    RETURN false;
  END IF;

  PERFORM 1
  FROM public.project_memberships AS membership
  WHERE membership.organization_id = p_organization_id
    AND membership.project_id = p_project_id
    AND membership.user_id = p_user_id
  FOR SHARE;
  IF v_department_id IS NOT NULL THEN
    PERFORM 1
    FROM public.department_management_assignments AS assignment
    WHERE assignment.organization_id = p_organization_id
      AND assignment.department_id = v_department_id
      AND assignment.user_id = p_user_id
    FOR SHARE;
  END IF;

  RETURN public.ai_user_can_read_project(
    p_organization_id, p_project_id, p_user_id
  );
END;
$function$;

CREATE FUNCTION public.ai_job_result_is_valid(p_result jsonb)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $function$
DECLARE
  v_item jsonb;
  v_step jsonb;
BEGIN
  IF p_result IS NULL
     OR pg_catalog.jsonb_typeof(p_result) IS DISTINCT FROM 'object'
     OR pg_catalog.jsonb_typeof(p_result->'summary') IS DISTINCT FROM 'string'
     OR pg_catalog.jsonb_typeof(p_result->'answer') IS DISTINCT FROM 'string'
     OR length(p_result->>'summary') > 2000
     OR length(p_result->>'answer') > 12000
     OR pg_catalog.jsonb_typeof(p_result->'tasks') IS DISTINCT FROM 'array'
     OR pg_catalog.jsonb_typeof(p_result->'milestones') IS DISTINCT FROM 'array'
     OR pg_catalog.jsonb_typeof(p_result->'workflows') IS DISTINCT FROM 'array'
     OR pg_catalog.jsonb_typeof(p_result->'design_recommendations')
       IS DISTINCT FROM 'array' THEN
    RETURN false;
  END IF;
  IF pg_catalog.jsonb_array_length(p_result->'tasks') > 30
     OR pg_catalog.jsonb_array_length(p_result->'milestones') > 20
     OR pg_catalog.jsonb_array_length(p_result->'workflows') > 20
     OR pg_catalog.jsonb_array_length(p_result->'design_recommendations') > 20 THEN
    RETURN false;
  END IF;

  FOR v_item IN SELECT value FROM pg_catalog.jsonb_array_elements(p_result->'tasks')
  LOOP
    IF pg_catalog.jsonb_typeof(v_item) IS DISTINCT FROM 'object'
       OR pg_catalog.jsonb_typeof(v_item->'title') IS DISTINCT FROM 'string'
       OR length(btrim(v_item->>'title')) = 0
       OR length(v_item->>'title') > 240
       OR pg_catalog.jsonb_typeof(v_item->'description') IS DISTINCT FROM 'string'
       OR length(v_item->>'description') > 4000
       OR pg_catalog.jsonb_typeof(v_item->'priority') IS DISTINCT FROM 'string'
       OR v_item->>'priority' NOT IN ('low', 'normal', 'high', 'urgent') THEN
      RETURN false;
    END IF;
  END LOOP;

  FOR v_item IN SELECT value FROM pg_catalog.jsonb_array_elements(p_result->'milestones')
  LOOP
    IF pg_catalog.jsonb_typeof(v_item) IS DISTINCT FROM 'object'
       OR pg_catalog.jsonb_typeof(v_item->'title') IS DISTINCT FROM 'string'
       OR length(btrim(v_item->>'title')) = 0
       OR length(v_item->>'title') > 240
       OR pg_catalog.jsonb_typeof(v_item->'description') IS DISTINCT FROM 'string'
       OR length(v_item->>'description') > 2000
       OR NOT (v_item ? 'date')
       OR (
         pg_catalog.jsonb_typeof(v_item->'date') IS DISTINCT FROM 'null'
         AND (
           pg_catalog.jsonb_typeof(v_item->'date') IS DISTINCT FROM 'string'
           OR (v_item->>'date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
         )
       ) THEN
      RETURN false;
    END IF;
  END LOOP;

  FOR v_item IN SELECT value FROM pg_catalog.jsonb_array_elements(p_result->'workflows')
  LOOP
    IF pg_catalog.jsonb_typeof(v_item) IS DISTINCT FROM 'object'
       OR pg_catalog.jsonb_typeof(v_item->'title') IS DISTINCT FROM 'string'
       OR length(btrim(v_item->>'title')) = 0
       OR length(v_item->>'title') > 240
       OR pg_catalog.jsonb_typeof(v_item->'description') IS DISTINCT FROM 'string'
       OR length(v_item->>'description') > 2000
       OR pg_catalog.jsonb_typeof(v_item->'steps') IS DISTINCT FROM 'array' THEN
      RETURN false;
    END IF;
    IF pg_catalog.jsonb_array_length(v_item->'steps') > 20 THEN
      RETURN false;
    END IF;
    FOR v_step IN
      SELECT value FROM pg_catalog.jsonb_array_elements(v_item->'steps')
    LOOP
      IF pg_catalog.jsonb_typeof(v_step) IS DISTINCT FROM 'string'
         OR length(v_step #>> '{}') > 500 THEN
        RETURN false;
      END IF;
    END LOOP;
  END LOOP;

  FOR v_item IN
    SELECT value FROM pg_catalog.jsonb_array_elements(p_result->'design_recommendations')
  LOOP
    IF pg_catalog.jsonb_typeof(v_item) IS DISTINCT FROM 'object'
       OR pg_catalog.jsonb_typeof(v_item->'title') IS DISTINCT FROM 'string'
       OR length(btrim(v_item->>'title')) = 0
       OR length(v_item->>'title') > 240
       OR pg_catalog.jsonb_typeof(v_item->'description') IS DISTINCT FROM 'string'
       OR length(v_item->>'description') > 3000
       OR pg_catalog.jsonb_typeof(v_item->'category') IS DISTINCT FROM 'string'
       OR length(v_item->>'category') > 80 THEN
      RETURN false;
    END IF;
  END LOOP;

  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.renew_ai_job_lease_from_edge(
  p_job_id uuid,
  p_actor_user_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_job public.ai_jobs%ROWTYPE;
  v_organization_id uuid;
  v_project_id uuid;
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role'
     OR p_actor_user_id IS NULL THEN
    RAISE EXCEPTION 'AI lease renewal is restricted to the trusted processing service'
      USING ERRCODE = '42501';
  END IF;

  SELECT job.organization_id, job.project_id
  INTO v_organization_id, v_project_id
  FROM public.ai_jobs AS job
  WHERE job.id = p_job_id
    AND job.created_by = p_actor_user_id
    AND job.status = 'processing'
    AND job.processing_lease_expires_at > pg_catalog.clock_timestamp();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI processing lease is no longer active'
      USING ERRCODE = '55000';
  END IF;
  IF NOT public.ai_user_can_read_project_for_ai_job(
    v_organization_id, v_project_id, p_actor_user_id
  ) THEN
    RAISE EXCEPTION 'AI_AUTHORIZATION_REVOKED'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_job
  FROM public.ai_jobs AS job
  WHERE job.id = p_job_id
    AND job.organization_id = v_organization_id
    AND job.project_id = v_project_id
    AND job.created_by = p_actor_user_id
    AND job.status = 'processing'
    AND job.processing_lease_expires_at > pg_catalog.clock_timestamp()
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI processing lease is no longer active'
      USING ERRCODE = '55000';
  END IF;

  UPDATE public.ai_jobs
  SET processing_lease_expires_at =
        pg_catalog.clock_timestamp() + interval '4 minutes',
      updated_at = pg_catalog.clock_timestamp()
  WHERE id = p_job_id
    AND created_by = p_actor_user_id
    AND status = 'processing'
    AND processing_lease_expires_at > pg_catalog.clock_timestamp();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI processing lease is no longer active'
      USING ERRCODE = '55000';
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.complete_ai_job_from_edge(
  p_job_id uuid,
  p_actor_user_id uuid,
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
  v_attempt_count integer;
  v_organization_id uuid;
  v_project_id uuid;
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role'
     OR p_actor_user_id IS NULL THEN
    RAISE EXCEPTION 'AI completion is restricted to the trusted processing service'
      USING ERRCODE = '42501';
  END IF;

  SELECT job.organization_id, job.project_id
  INTO v_organization_id, v_project_id
  FROM public.ai_jobs AS job
  WHERE job.id = p_job_id
    AND job.created_by = p_actor_user_id
    AND job.status = 'processing'
    AND job.processing_lease_expires_at > pg_catalog.clock_timestamp();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI job cannot be completed by this service request'
      USING ERRCODE = '42501';
  END IF;
  IF NOT public.ai_user_can_read_project_for_ai_job(
    v_organization_id, v_project_id, p_actor_user_id
  ) THEN
    RAISE EXCEPTION 'AI_AUTHORIZATION_REVOKED'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_job
  FROM public.ai_jobs AS job
  WHERE job.id = p_job_id
    AND job.organization_id = v_organization_id
    AND job.project_id = v_project_id
    AND job.created_by = p_actor_user_id
    AND job.status = 'processing'
    AND job.processing_lease_expires_at > pg_catalog.clock_timestamp()
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI job cannot be completed by this service request'
      USING ERRCODE = '42501';
  END IF;
  IF NOT public.ai_job_result_is_valid(p_result)
     OR p_model IS NULL OR length(p_model) > 100
     OR (p_input_tokens IS NOT NULL
       AND (p_input_tokens < 0 OR p_input_tokens > 1000000))
     OR (p_output_tokens IS NOT NULL
       AND (p_output_tokens < 0 OR p_output_tokens > 1000000)) THEN
    RAISE EXCEPTION 'AI response did not match the required result schema'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.ai_processing_attempts
  SET status = 'completed',
      completed_at = pg_catalog.clock_timestamp(),
      input_tokens = p_input_tokens,
      output_tokens = p_output_tokens
  WHERE job_id = p_job_id
    AND organization_id = v_job.organization_id
    AND user_id = p_actor_user_id
    AND status = 'processing';
  GET DIAGNOSTICS v_attempt_count = ROW_COUNT;
  IF v_attempt_count = 0 THEN
    INSERT INTO public.ai_processing_attempts (
      job_id, organization_id, user_id, status, started_at, completed_at,
      input_tokens, output_tokens, retention_expires_at
    )
    VALUES (
      p_job_id, v_job.organization_id, p_actor_user_id, 'completed',
      v_job.updated_at, pg_catalog.clock_timestamp(),
      p_input_tokens, p_output_tokens,
      pg_catalog.clock_timestamp() + (
        SELECT pg_catalog.make_interval(days => settings.ai_retention_days)
        FROM public.organization_settings AS settings
        WHERE settings.organization_id = v_job.organization_id
      )
    );
  ELSIF v_attempt_count <> 1 THEN
    RAISE EXCEPTION 'AI completion found an invalid provider attempt state'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.ai_jobs
  SET status = 'proposed', result = p_result, model = p_model,
      processing_lease_expires_at = NULL,
      completed_at = pg_catalog.clock_timestamp(),
      updated_at = pg_catalog.clock_timestamp()
  WHERE id = p_job_id;
  INSERT INTO public.ai_usage (
    job_id, organization_id, user_id, model, input_tokens, output_tokens,
    provider_request_id, retention_expires_at
  )
  VALUES (
    p_job_id, v_job.organization_id, p_actor_user_id, p_model,
    p_input_tokens, p_output_tokens,
    (
      SELECT attempt.provider_request_id
      FROM public.ai_processing_attempts AS attempt
      WHERE attempt.job_id = p_job_id
    ),
    (
      SELECT attempt.retention_expires_at
      FROM public.ai_processing_attempts AS attempt
      WHERE attempt.job_id = p_job_id
    )
  );
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type, details
  )
  VALUES (
    v_job.organization_id, p_job_id, p_actor_user_id, 'proposed',
    pg_catalog.jsonb_build_object('model', p_model)
  );
END;
$function$;

CREATE FUNCTION public.fail_active_ai_jobs_on_membership_removal()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  WITH revoked_jobs AS (
    UPDATE public.ai_jobs AS job
    SET status = 'failed',
        failure_code = 'authorization_revoked',
        processing_lease_expires_at = NULL,
        completed_at = pg_catalog.clock_timestamp(),
        updated_at = pg_catalog.clock_timestamp()
    WHERE job.organization_id = OLD.organization_id
      AND job.created_by = OLD.user_id
      AND job.status = 'processing'
    RETURNING job.id
  )
  UPDATE public.ai_processing_attempts AS attempt
  SET status = 'failed',
      failure_code = 'authorization_revoked',
      completed_at = pg_catalog.clock_timestamp()
  FROM revoked_jobs
  WHERE attempt.job_id = revoked_jobs.id
    AND attempt.status = 'processing';

  RETURN OLD;
END;
$function$;

CREATE TRIGGER organization_memberships_fail_active_ai_jobs
BEFORE DELETE ON public.organization_memberships
FOR EACH ROW
EXECUTE FUNCTION public.fail_active_ai_jobs_on_membership_removal();

REVOKE ALL ON FUNCTION public.ai_user_can_read_project_for_ai_job(
  uuid, uuid, uuid
) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.ai_job_result_is_valid(jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fail_active_ai_jobs_on_membership_removal()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.renew_ai_job_lease_from_edge(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.complete_ai_job_from_edge(
  uuid, uuid, jsonb, text, integer, integer
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.renew_ai_job_lease_from_edge(uuid, uuid)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.complete_ai_job_from_edge(
  uuid, uuid, jsonb, text, integer, integer
) TO service_role;

COMMIT;
