BEGIN;

ALTER TABLE public.ai_jobs
  ADD COLUMN submission_key uuid,
  ADD COLUMN submission_fingerprint text,
  ADD COLUMN processing_lease_expires_at timestamptz;

CREATE UNIQUE INDEX ai_jobs_submission_key_idx
  ON public.ai_jobs (organization_id, created_by, submission_key)
  WHERE submission_key IS NOT NULL;

CREATE TABLE public.ai_usage_policy (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  requests_per_user_per_hour integer NOT NULL CHECK (requests_per_user_per_hour > 0),
  requests_per_organization_per_hour integer NOT NULL
    CHECK (requests_per_organization_per_hour > 0),
  concurrent_jobs_per_user integer NOT NULL CHECK (concurrent_jobs_per_user > 0),
  concurrent_jobs_per_organization integer NOT NULL
    CHECK (concurrent_jobs_per_organization > 0),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

INSERT INTO public.ai_usage_policy (
  singleton,
  requests_per_user_per_hour,
  requests_per_organization_per_hour,
  concurrent_jobs_per_user,
  concurrent_jobs_per_organization
)
VALUES (true, 5, 50, 1, 5);

ALTER TABLE public.ai_usage_policy ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ai_usage_policy FROM PUBLIC, anon, authenticated;
GRANT SELECT, UPDATE ON public.ai_usage_policy TO service_role;

CREATE TABLE public.ai_processing_attempts (
  job_id uuid PRIMARY KEY,
  organization_id uuid NOT NULL,
  user_id uuid NOT NULL,
  status text NOT NULL CHECK (
    status IN ('processing', 'completed', 'failed', 'unknown')
  ),
  started_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  completed_at timestamptz,
  retention_expires_at timestamptz NOT NULL,
  input_tokens integer CHECK (input_tokens IS NULL OR input_tokens >= 0),
  output_tokens integer CHECK (output_tokens IS NULL OR output_tokens >= 0),
  provider_request_id text,
  failure_code text CHECK (failure_code IS NULL OR length(failure_code) <= 80),
  CHECK (provider_request_id IS NULL OR length(provider_request_id) <= 200)
);

CREATE INDEX ai_processing_attempts_user_started_idx
  ON public.ai_processing_attempts (user_id, started_at DESC);
CREATE INDEX ai_processing_attempts_organization_started_idx
  ON public.ai_processing_attempts (organization_id, started_at DESC);
CREATE INDEX ai_processing_attempts_retention_expires_idx
  ON public.ai_processing_attempts (retention_expires_at);

ALTER TABLE public.ai_processing_attempts ENABLE ROW LEVEL SECURITY;
CREATE POLICY ai_processing_attempts_creator_read
  ON public.ai_processing_attempts FOR SELECT TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    AND public.is_organization_member(organization_id)
  );
REVOKE ALL ON public.ai_processing_attempts FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.ai_processing_attempts TO authenticated;

ALTER TABLE public.ai_usage
  DROP CONSTRAINT ai_usage_job_id_fkey,
  DROP CONSTRAINT ai_usage_organization_id_user_id_fkey,
  DROP CONSTRAINT ai_usage_organization_id_job_id_fkey,
  ALTER COLUMN input_tokens DROP NOT NULL,
  ALTER COLUMN output_tokens DROP NOT NULL,
  ADD COLUMN provider_request_id text,
  ADD COLUMN retention_expires_at timestamptz,
  ADD CONSTRAINT ai_usage_input_tokens_nonnegative
    CHECK (input_tokens IS NULL OR input_tokens >= 0),
  ADD CONSTRAINT ai_usage_output_tokens_nonnegative
    CHECK (output_tokens IS NULL OR output_tokens >= 0),
  ADD CONSTRAINT ai_usage_provider_request_id_length
    CHECK (provider_request_id IS NULL OR length(provider_request_id) <= 200);

INSERT INTO public.organization_settings (organization_id)
SELECT organization.id
FROM public.organizations AS organization
ON CONFLICT (organization_id) DO NOTHING;

UPDATE public.ai_usage AS usage
SET retention_expires_at = job.created_at
  + pg_catalog.make_interval(days => settings.ai_retention_days)
FROM public.ai_jobs AS job
JOIN public.organization_settings AS settings
  ON settings.organization_id = job.organization_id
WHERE job.id = usage.job_id;

ALTER TABLE public.ai_usage
  ALTER COLUMN retention_expires_at SET NOT NULL;
CREATE INDEX ai_usage_retention_expires_idx
  ON public.ai_usage (retention_expires_at);

ALTER TABLE public.ai_job_files
  ADD COLUMN retention_expires_at timestamptz;

UPDATE public.ai_job_files AS file
SET retention_expires_at = job.created_at
  + pg_catalog.make_interval(days => settings.ai_retention_days)
FROM public.ai_jobs AS job
JOIN public.organization_settings AS settings
  ON settings.organization_id = job.organization_id
WHERE job.id = file.job_id;

ALTER TABLE public.ai_job_files
  ALTER COLUMN retention_expires_at SET NOT NULL;
CREATE INDEX ai_job_files_retention_expires_idx
  ON public.ai_job_files (retention_expires_at);

CREATE TABLE public.ai_storage_cleanup (
  job_id uuid NOT NULL,
  storage_path text PRIMARY KEY,
  retention_expires_at timestamptz NOT NULL
);
ALTER TABLE public.ai_storage_cleanup ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ai_storage_cleanup FROM PUBLIC, anon, authenticated;

ALTER TABLE public.ai_jobs
  ADD CONSTRAINT ai_jobs_submission_fingerprint_format
    CHECK (
      submission_fingerprint IS NULL
      OR submission_fingerprint ~ '^[0-9a-f]{64}$'
    );

UPDATE public.ai_jobs
SET processing_lease_expires_at = pg_catalog.clock_timestamp() + interval '4 minutes'
WHERE status = 'processing';

CREATE INDEX ai_jobs_processing_creator_idx
  ON public.ai_jobs (created_by)
  WHERE status = 'processing';
CREATE INDEX ai_jobs_processing_organization_idx
  ON public.ai_jobs (organization_id)
  WHERE status = 'processing';

CREATE FUNCTION public.ai_user_can_read_project(
  p_organization_id uuid,
  p_project_id uuid,
  p_user_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.organization_memberships AS membership
    JOIN public.role_permissions AS read_permission
      ON read_permission.organization_id = membership.organization_id
     AND read_permission.role_id = membership.role_id
     AND read_permission.permission_key = 'projects:read'
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = p_user_id
      AND (
        EXISTS (
          SELECT 1
          FROM public.project_memberships AS project_membership
          WHERE project_membership.organization_id = p_organization_id
            AND project_membership.project_id = p_project_id
            AND project_membership.user_id = p_user_id
        )
        OR EXISTS (
          SELECT 1
          FROM public.role_permissions AS manage_permission
          WHERE manage_permission.organization_id = membership.organization_id
            AND manage_permission.role_id = membership.role_id
            AND manage_permission.permission_key = 'projects:manage'
        )
        OR EXISTS (
          SELECT 1
          FROM public.project_memberships AS project_membership
          WHERE project_membership.organization_id = p_organization_id
            AND project_membership.project_id = p_project_id
            AND project_membership.user_id = p_user_id
            AND project_membership.project_role IN ('owner', 'manager')
        )
        OR EXISTS (
          SELECT 1
          FROM public.projects AS project
          JOIN public.department_management_assignments AS assignment
            ON assignment.organization_id = project.organization_id
           AND assignment.department_id = project.department_id
           AND assignment.user_id = p_user_id
          JOIN public.organization_roles AS organization_role
            ON organization_role.organization_id = membership.organization_id
           AND organization_role.id = membership.role_id
          JOIN public.role_permissions AS manage_assigned_permission
            ON manage_assigned_permission.organization_id = membership.organization_id
           AND manage_assigned_permission.role_id = membership.role_id
           AND manage_assigned_permission.permission_key = 'projects:manage_assigned'
          WHERE project.organization_id = p_organization_id
            AND project.id = p_project_id
            AND project.department_id IS NOT NULL
            AND organization_role.role_key = 'manager'
        )
      )
  );
$function$;

CREATE FUNCTION public.create_ai_job_idempotent(
  p_organization_id uuid,
  p_project_id uuid,
  p_intent text,
  p_question text,
  p_submission_key uuid,
  p_submission_fingerprint text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := (SELECT auth.uid());
  v_job public.ai_jobs%ROWTYPE;
  v_job_id uuid;
BEGIN
  IF v_actor IS NULL
     OR NOT public.is_organization_member(p_organization_id)
     OR NOT public.can_read_project(p_organization_id, p_project_id) THEN
    RAISE EXCEPTION 'AI processing requires access to the selected project'
      USING ERRCODE = '42501';
  END IF;
  IF p_intent NOT IN ('project_extraction', 'image_qa', 'design_review')
     OR p_question IS NULL OR length(btrim(p_question)) NOT BETWEEN 1 AND 4000
     OR p_submission_key IS NULL
     OR p_submission_fingerprint IS NULL
     OR p_submission_fingerprint !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'The AI request is invalid'
      USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      p_organization_id::text || ':' || v_actor::text, 0
    )
  );

  SELECT * INTO v_job
  FROM public.ai_jobs AS job
  WHERE job.organization_id = p_organization_id
    AND job.created_by = v_actor
    AND job.submission_key = p_submission_key
  FOR UPDATE;
  IF FOUND THEN
    IF v_job.project_id <> p_project_id
       OR v_job.intent <> p_intent
       OR v_job.question <> btrim(p_question)
       OR v_job.submission_fingerprint IS DISTINCT FROM p_submission_fingerprint THEN
      RAISE EXCEPTION 'The submission key was reused for a different AI request'
        USING ERRCODE = '22023';
    END IF;
    RETURN pg_catalog.jsonb_build_object(
      'job_id', v_job.id,
      'reused', true,
      'status', v_job.status,
      'files', COALESCE((
        SELECT pg_catalog.jsonb_agg(
          pg_catalog.jsonb_build_object(
            'file_id', file.id,
            'file_name', file.file_name,
            'mime_type', file.mime_type,
            'file_size', file.file_size,
            'storage_path', file.storage_path,
            'uploaded', object.id IS NOT NULL
          )
          ORDER BY file.created_at, file.id
        )
        FROM public.ai_job_files AS file
        LEFT JOIN storage.objects AS object
          ON object.bucket_id = 'ai-inputs'
         AND object.name = file.storage_path
        WHERE file.organization_id = v_job.organization_id
          AND file.job_id = v_job.id
      ), '[]'::jsonb)
    );
  END IF;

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
    organization_id, project_id, created_by, intent, question,
    submission_key, submission_fingerprint
  )
  VALUES (
    p_organization_id, p_project_id, v_actor, p_intent,
    btrim(p_question), p_submission_key, p_submission_fingerprint
  )
  RETURNING id INTO v_job_id;
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type
  )
  VALUES (p_organization_id, v_job_id, v_actor, 'created');

  RETURN pg_catalog.jsonb_build_object(
    'job_id', v_job_id,
    'reused', false,
    'status', 'uploading',
    'files', '[]'::jsonb
  );
END;
$function$;

CREATE FUNCTION public.claim_ai_job_from_edge(
  p_job_id uuid,
  p_actor_user_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_job public.ai_jobs%ROWTYPE;
  v_user_lock bigint;
  v_organization_lock bigint;
  v_user_concurrent integer;
  v_organization_concurrent integer;
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role'
     OR p_actor_user_id IS NULL THEN
    RAISE EXCEPTION 'AI processing requires the trusted processing service'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_job
  FROM public.ai_jobs AS job
  WHERE job.id = p_job_id
    AND job.created_by = p_actor_user_id;
  IF NOT FOUND
     OR NOT public.ai_user_can_read_project(
       v_job.organization_id, v_job.project_id, p_actor_user_id
     ) THEN
    RAISE EXCEPTION 'The AI request is unavailable'
      USING ERRCODE = '42501';
  END IF;

  v_user_lock := pg_catalog.hashtextextended(
    'ai-user:' || p_actor_user_id::text, 0
  );
  v_organization_lock := pg_catalog.hashtextextended(
    'ai-organization:' || v_job.organization_id::text, 0
  );
  IF v_user_lock < v_organization_lock THEN
    PERFORM pg_catalog.pg_advisory_xact_lock(v_user_lock);
    PERFORM pg_catalog.pg_advisory_xact_lock(v_organization_lock);
  ELSIF v_user_lock > v_organization_lock THEN
    PERFORM pg_catalog.pg_advisory_xact_lock(v_organization_lock);
    PERFORM pg_catalog.pg_advisory_xact_lock(v_user_lock);
  ELSE
    PERFORM pg_catalog.pg_advisory_xact_lock(v_user_lock);
  END IF;

  WITH stale_jobs AS (
    UPDATE public.ai_jobs AS job
    SET status = 'failed',
        failure_code = 'processing_lease_expired',
        processing_lease_expires_at = NULL,
        completed_at = pg_catalog.clock_timestamp(),
        updated_at = pg_catalog.clock_timestamp()
    WHERE job.status = 'processing'
      AND job.processing_lease_expires_at <= pg_catalog.clock_timestamp()
      AND (
        job.created_by = p_actor_user_id
        OR job.organization_id = v_job.organization_id
      )
    RETURNING job.id, job.organization_id, job.created_by
  ),
  stale_attempts AS (
    UPDATE public.ai_processing_attempts AS attempt
    SET status = 'unknown',
        failure_code = 'processing_lease_expired',
        completed_at = pg_catalog.clock_timestamp()
    FROM stale_jobs
    WHERE attempt.job_id = stale_jobs.id
      AND attempt.status = 'processing'
    RETURNING attempt.job_id
  )
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type, details
  )
  SELECT stale_jobs.organization_id, stale_jobs.id, stale_jobs.created_by,
         'failed',
         pg_catalog.jsonb_build_object(
           'failure_code', 'processing_lease_expired'
         )
  FROM stale_jobs;

  SELECT * INTO v_job
  FROM public.ai_jobs AS job
  WHERE job.id = p_job_id
    AND job.created_by = p_actor_user_id
  FOR UPDATE;
  IF NOT FOUND OR v_job.status <> 'uploaded' THEN
    RAISE EXCEPTION 'The AI request is unavailable or already claimed'
      USING ERRCODE = '55000';
  END IF;

  SELECT policy.concurrent_jobs_per_user,
         policy.concurrent_jobs_per_organization
  INTO v_user_concurrent, v_organization_concurrent
  FROM public.ai_usage_policy AS policy
  WHERE policy.singleton;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI usage policy is unavailable'
      USING ERRCODE = '55000';
  END IF;

  IF (
    SELECT count(*)
    FROM public.ai_jobs AS job
    WHERE job.created_by = p_actor_user_id
      AND job.status = 'processing'
      AND job.processing_lease_expires_at > pg_catalog.clock_timestamp()
  ) >= v_user_concurrent THEN
    RAISE EXCEPTION 'AI_USER_CONCURRENCY_LIMIT'
      USING ERRCODE = '54000';
  END IF;
  IF (
    SELECT count(*)
    FROM public.ai_jobs AS job
    WHERE job.organization_id = v_job.organization_id
      AND job.status = 'processing'
      AND job.processing_lease_expires_at > pg_catalog.clock_timestamp()
  ) >= v_organization_concurrent THEN
    RAISE EXCEPTION 'AI_ORGANIZATION_CONCURRENCY_LIMIT'
      USING ERRCODE = '54000';
  END IF;

  UPDATE public.ai_jobs
  SET status = 'processing',
      processing_lease_expires_at =
        pg_catalog.clock_timestamp() + interval '4 minutes',
      updated_at = pg_catalog.clock_timestamp()
  WHERE id = p_job_id;
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type
  )
  VALUES (
    v_job.organization_id, p_job_id, p_actor_user_id, 'processing'
  );
  RETURN pg_catalog.jsonb_build_object(
    'id', v_job.id,
    'organization_id', v_job.organization_id,
    'project_id', v_job.project_id,
    'intent', v_job.intent,
    'question', v_job.question,
    'submission_fingerprint', v_job.submission_fingerprint
  );
END;
$function$;

CREATE FUNCTION public.start_ai_job_attempt_from_edge(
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
  v_user_lock bigint;
  v_organization_lock bigint;
  v_user_hourly integer;
  v_organization_hourly integer;
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role'
     OR p_actor_user_id IS NULL THEN
    RAISE EXCEPTION 'AI processing requires the trusted processing service'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_job
  FROM public.ai_jobs AS job
  WHERE job.id = p_job_id
    AND job.created_by = p_actor_user_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The AI request is unavailable'
      USING ERRCODE = '42501';
  END IF;

  v_user_lock := pg_catalog.hashtextextended(
    'ai-user:' || p_actor_user_id::text, 0
  );
  v_organization_lock := pg_catalog.hashtextextended(
    'ai-organization:' || v_job.organization_id::text, 0
  );
  IF v_user_lock < v_organization_lock THEN
    PERFORM pg_catalog.pg_advisory_xact_lock(v_user_lock);
    PERFORM pg_catalog.pg_advisory_xact_lock(v_organization_lock);
  ELSIF v_user_lock > v_organization_lock THEN
    PERFORM pg_catalog.pg_advisory_xact_lock(v_organization_lock);
    PERFORM pg_catalog.pg_advisory_xact_lock(v_user_lock);
  ELSE
    PERFORM pg_catalog.pg_advisory_xact_lock(v_user_lock);
  END IF;

  SELECT * INTO v_job
  FROM public.ai_jobs AS job
  WHERE job.id = p_job_id
    AND job.created_by = p_actor_user_id
    AND job.status = 'processing'
    AND job.processing_lease_expires_at > pg_catalog.clock_timestamp()
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The AI request is unavailable or already attempted'
      USING ERRCODE = '55000';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.ai_processing_attempts AS attempt
    WHERE attempt.job_id = p_job_id
  ) THEN
    RAISE EXCEPTION 'AI_DUPLICATE_PROVIDER_ATTEMPT'
      USING ERRCODE = '55000';
  END IF;

  SELECT policy.requests_per_user_per_hour,
         policy.requests_per_organization_per_hour
  INTO v_user_hourly, v_organization_hourly
  FROM public.ai_usage_policy AS policy
  WHERE policy.singleton;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI usage policy is unavailable'
      USING ERRCODE = '55000';
  END IF;

  IF (
    SELECT count(*)
    FROM public.ai_processing_attempts AS attempt
    WHERE attempt.user_id = p_actor_user_id
      AND attempt.started_at > pg_catalog.clock_timestamp() - interval '1 hour'
  ) >= v_user_hourly THEN
    RAISE EXCEPTION 'AI_USER_HOURLY_LIMIT'
      USING ERRCODE = '54000';
  END IF;
  IF (
    SELECT count(*)
    FROM public.ai_processing_attempts AS attempt
    WHERE attempt.organization_id = v_job.organization_id
      AND attempt.started_at > pg_catalog.clock_timestamp() - interval '1 hour'
  ) >= v_organization_hourly THEN
    RAISE EXCEPTION 'AI_ORGANIZATION_HOURLY_LIMIT'
      USING ERRCODE = '54000';
  END IF;

  INSERT INTO public.ai_processing_attempts (
    job_id, organization_id, user_id, status, retention_expires_at
  )
  VALUES (
    p_job_id, v_job.organization_id, p_actor_user_id, 'processing',
    pg_catalog.clock_timestamp() + (
      SELECT pg_catalog.make_interval(days => settings.ai_retention_days)
      FROM public.organization_settings AS settings
      WHERE settings.organization_id = v_job.organization_id
    )
  );
  UPDATE public.ai_jobs
  SET processing_lease_expires_at =
        pg_catalog.clock_timestamp() + interval '4 minutes',
      updated_at = pg_catalog.clock_timestamp()
  WHERE id = p_job_id;
END;
$function$;

CREATE FUNCTION public.renew_ai_job_lease_from_edge(
  p_job_id uuid,
  p_actor_user_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role'
     OR p_actor_user_id IS NULL THEN
    RAISE EXCEPTION 'AI lease renewal is restricted to the trusted processing service'
      USING ERRCODE = '42501';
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

CREATE FUNCTION public.record_ai_job_provider_response_from_edge(
  p_job_id uuid,
  p_actor_user_id uuid,
  p_input_tokens integer,
  p_output_tokens integer,
  p_provider_request_id text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role'
     OR p_actor_user_id IS NULL THEN
    RAISE EXCEPTION 'AI usage recording requires the trusted processing service'
      USING ERRCODE = '42501';
  END IF;
  IF (p_input_tokens IS NOT NULL
      AND (p_input_tokens < 0 OR p_input_tokens > 1000000))
     OR (p_output_tokens IS NOT NULL
      AND (p_output_tokens < 0 OR p_output_tokens > 1000000))
     OR (p_provider_request_id IS NOT NULL
      AND length(p_provider_request_id) > 200) THEN
    RAISE EXCEPTION 'AI provider usage data is invalid'
      USING ERRCODE = '22023';
  END IF;
  UPDATE public.ai_processing_attempts AS attempt
  SET input_tokens = p_input_tokens,
      output_tokens = p_output_tokens,
      provider_request_id = p_provider_request_id
  FROM public.ai_jobs AS job
  WHERE attempt.job_id = p_job_id
    AND attempt.user_id = p_actor_user_id
    AND attempt.status = 'processing'
    AND job.id = attempt.job_id
    AND job.created_by = p_actor_user_id
    AND job.status = 'processing'
    AND job.processing_lease_expires_at > pg_catalog.clock_timestamp();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI provider usage could not be recorded for this job'
      USING ERRCODE = '42501';
  END IF;
END;
$function$;

CREATE FUNCTION public.fail_ai_job_from_edge(
  p_job_id uuid,
  p_actor_user_id uuid,
  p_failure_code text,
  p_input_tokens integer,
  p_output_tokens integer,
  p_provider_request_id text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_organization_id uuid;
  v_failure_code text := left(
    COALESCE(p_failure_code, 'processing_failed'), 80
  );
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role'
     OR p_actor_user_id IS NULL THEN
    RAISE EXCEPTION 'AI failure handling is restricted to the trusted processing service'
      USING ERRCODE = '42501';
  END IF;
  IF (p_input_tokens IS NOT NULL
      AND (p_input_tokens < 0 OR p_input_tokens > 1000000))
     OR (p_output_tokens IS NOT NULL
      AND (p_output_tokens < 0 OR p_output_tokens > 1000000))
     OR (p_provider_request_id IS NOT NULL
      AND length(p_provider_request_id) > 200) THEN
    RAISE EXCEPTION 'AI provider usage data is invalid'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.ai_jobs
  SET status = 'failed',
      failure_code = v_failure_code,
      processing_lease_expires_at = NULL,
      updated_at = pg_catalog.clock_timestamp()
  WHERE id = p_job_id
    AND created_by = p_actor_user_id
    AND status = 'processing'
    AND processing_lease_expires_at > pg_catalog.clock_timestamp()
  RETURNING organization_id INTO v_organization_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI job cannot be failed by this service request'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.ai_processing_attempts
  SET status = 'failed',
      input_tokens = COALESCE(p_input_tokens, input_tokens),
      output_tokens = COALESCE(p_output_tokens, output_tokens),
      provider_request_id = COALESCE(
        p_provider_request_id, provider_request_id
      ),
      failure_code = v_failure_code,
      completed_at = pg_catalog.clock_timestamp()
  WHERE job_id = p_job_id
    AND user_id = p_actor_user_id
    AND status = 'processing';
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type, details
  )
  VALUES (
    v_organization_id, p_job_id, p_actor_user_id, 'failed',
    pg_catalog.jsonb_build_object('failure_code', v_failure_code)
  );
END;
$function$;

CREATE FUNCTION public.fail_ai_job_from_edge(
  p_job_id uuid,
  p_actor_user_id uuid,
  p_failure_code text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  PERFORM public.fail_ai_job_from_edge(
    p_job_id, p_actor_user_id, p_failure_code, NULL, NULL, NULL
  );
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
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role'
     OR p_actor_user_id IS NULL THEN
    RAISE EXCEPTION 'AI completion is restricted to the trusted processing service'
      USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_job
  FROM public.ai_jobs AS job
  WHERE job.id = p_job_id
    AND job.created_by = p_actor_user_id
    AND job.status = 'processing'
    AND job.processing_lease_expires_at > pg_catalog.clock_timestamp()
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI job cannot be completed by this service request'
      USING ERRCODE = '42501';
  END IF;
  IF p_result IS NULL
     OR pg_catalog.jsonb_typeof(p_result) <> 'object'
     OR pg_catalog.jsonb_typeof(p_result->'summary') <> 'string'
     OR pg_catalog.jsonb_typeof(p_result->'answer') <> 'string'
     OR pg_catalog.jsonb_typeof(p_result->'tasks') <> 'array'
     OR pg_catalog.jsonb_typeof(p_result->'milestones') <> 'array'
     OR pg_catalog.jsonb_typeof(p_result->'design_recommendations') <> 'array'
     OR pg_catalog.jsonb_array_length(p_result->'tasks') > 30
     OR pg_catalog.jsonb_array_length(p_result->'milestones') > 20
     OR pg_catalog.jsonb_array_length(p_result->'design_recommendations') > 20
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

CREATE FUNCTION public.record_ai_storage_cleanup()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  INSERT INTO public.ai_storage_cleanup (
    job_id, storage_path, retention_expires_at
  )
  VALUES (
    OLD.job_id, OLD.storage_path, OLD.retention_expires_at
  )
  ON CONFLICT (storage_path) DO UPDATE
  SET retention_expires_at = EXCLUDED.retention_expires_at;
  RETURN OLD;
END;
$function$;

CREATE TRIGGER ai_job_files_record_storage_cleanup
AFTER DELETE ON public.ai_job_files
FOR EACH ROW EXECUTE FUNCTION public.record_ai_storage_cleanup();
REVOKE ALL ON FUNCTION public.record_ai_storage_cleanup()
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.register_ai_job_file(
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
  v_storage_path text;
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
  v_storage_path := v_job.organization_id::text || '/' || v_job.id::text || '/'
    || v_file_id::text || '-' || v_safe_name;
  INSERT INTO public.ai_job_files (
    id, organization_id, job_id, file_name, mime_type, file_size, storage_path,
    retention_expires_at
  )
  SELECT v_file_id, v_job.organization_id, v_job.id, p_file_name, p_mime_type,
         p_file_size, v_storage_path,
         v_job.created_at + pg_catalog.make_interval(
           days => settings.ai_retention_days
         )
  FROM public.organization_settings AS settings
  WHERE settings.organization_id = v_job.organization_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI retention settings are unavailable'
      USING ERRCODE = '55000';
  END IF;
  RETURN QUERY SELECT v_file_id, v_storage_path;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_expired_ai_files()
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
  WHERE file.retention_expires_at <= pg_catalog.clock_timestamp()
  UNION
  SELECT cleanup.job_id, cleanup.storage_path
  FROM public.ai_storage_cleanup AS cleanup
  WHERE cleanup.retention_expires_at <= pg_catalog.clock_timestamp();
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

  WITH stale_jobs AS (
    UPDATE public.ai_jobs AS job
    SET status = 'failed',
        failure_code = 'processing_lease_expired',
        processing_lease_expires_at = NULL,
        completed_at = pg_catalog.clock_timestamp(),
        updated_at = pg_catalog.clock_timestamp()
    WHERE job.status = 'processing'
      AND job.processing_lease_expires_at <= pg_catalog.clock_timestamp()
    RETURNING job.id, job.organization_id, job.created_by
  ),
  stale_attempts AS (
    UPDATE public.ai_processing_attempts AS attempt
    SET status = 'unknown',
        failure_code = 'processing_lease_expired',
        completed_at = pg_catalog.clock_timestamp()
    FROM stale_jobs
    WHERE attempt.job_id = stale_jobs.id
      AND attempt.status = 'processing'
    RETURNING attempt.job_id
  )
  INSERT INTO public.ai_job_events (
    organization_id, job_id, actor_user_id, event_type, details
  )
  SELECT stale_jobs.organization_id, stale_jobs.id, stale_jobs.created_by,
         'failed',
         pg_catalog.jsonb_build_object(
           'failure_code', 'processing_lease_expired'
         )
  FROM stale_jobs;

  DELETE FROM public.ai_usage AS usage
  WHERE usage.retention_expires_at <= pg_catalog.clock_timestamp();
  DELETE FROM public.ai_processing_attempts AS attempt
  WHERE attempt.retention_expires_at <= pg_catalog.clock_timestamp();
  DELETE FROM public.ai_storage_cleanup AS cleanup
  WHERE cleanup.retention_expires_at <= pg_catalog.clock_timestamp();

  DELETE FROM public.ai_jobs AS job
  USING public.organization_settings AS settings
  WHERE settings.organization_id = job.organization_id
    AND job.created_at < pg_catalog.clock_timestamp()
      - pg_catalog.make_interval(days => settings.ai_retention_days);
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$function$;

REVOKE ALL ON FUNCTION public.ai_user_can_read_project(uuid, uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_ai_job(uuid, uuid, text, text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.claim_ai_job(uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fail_ai_job(uuid, text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.complete_ai_job(
  uuid, jsonb, text, integer, integer
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.complete_ai_job_from_edge(
  uuid, uuid, jsonb, text, integer, integer
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_ai_job_idempotent(
  uuid, uuid, text, text, uuid, text
) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.claim_ai_job_from_edge(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.start_ai_job_attempt_from_edge(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.renew_ai_job_lease_from_edge(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fail_ai_job_from_edge(
  uuid, uuid, text, integer, integer, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fail_ai_job_from_edge(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.record_ai_job_provider_response_from_edge(
  uuid, uuid, integer, integer, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.complete_ai_job_from_edge(
  uuid, uuid, jsonb, text, integer, integer
) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.create_ai_job_idempotent(
  uuid, uuid, text, text, uuid, text
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.claim_ai_job_from_edge(uuid, uuid)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.start_ai_job_attempt_from_edge(uuid, uuid)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.renew_ai_job_lease_from_edge(uuid, uuid)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.fail_ai_job_from_edge(
  uuid, uuid, text, integer, integer, text
) TO service_role;
GRANT EXECUTE ON FUNCTION public.fail_ai_job_from_edge(uuid, uuid, text)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.record_ai_job_provider_response_from_edge(
  uuid, uuid, integer, integer, text
) TO service_role;
GRANT EXECUTE ON FUNCTION public.delete_expired_ai_jobs()
  TO service_role;
GRANT EXECUTE ON FUNCTION public.complete_ai_job_from_edge(
  uuid, uuid, jsonb, text, integer, integer
) TO service_role;

COMMIT;
