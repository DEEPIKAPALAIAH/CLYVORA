BEGIN;

CREATE FUNCTION public.complete_ai_job_from_edge(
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
    p_job_id, v_job.organization_id, p_actor_user_id, p_model,
    p_input_tokens, p_output_tokens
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

REVOKE ALL ON FUNCTION public.complete_ai_job(
  uuid, jsonb, text, integer, integer
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.complete_ai_job_from_edge(
  uuid, uuid, jsonb, text, integer, integer
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.complete_ai_job_from_edge(
  uuid, uuid, jsonb, text, integer, integer
) TO service_role;

COMMIT;
