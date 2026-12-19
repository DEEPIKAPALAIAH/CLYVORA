BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.no_plan();

DO $phase12_users$
DECLARE
  v_owner_a uuid := gen_random_uuid();
  v_owner_b uuid := gen_random_uuid();
  v_admin_a uuid := gen_random_uuid();
  v_member_a uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  SELECT actor.user_id, 'authenticated', 'authenticated',
    actor.label || '-' || actor.user_id::text || '@phase12.test', '',
    v_now, '{"provider":"email","providers":["email"]}'::jsonb,
    '{}'::jsonb, v_now, v_now
  FROM (VALUES
    (v_owner_a, 'owner-a'),
    (v_owner_b, 'owner-b'),
    (v_admin_a, 'admin-a'),
    (v_member_a, 'member-a')
  ) AS actor(user_id, label);
  PERFORM set_config('phase12.owner_a', v_owner_a::text, true);
  PERFORM set_config('phase12.owner_b', v_owner_b::text, true);
  PERFORM set_config('phase12.admin_a', v_admin_a::text, true);
  PERFORM set_config('phase12.member_a', v_member_a::text, true);
END;
$phase12_users$;

DO $phase12_owner_a_claims$
DECLARE
  v_user_id text := current_setting('phase12.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase12_owner_a_claims$;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config(
  'phase12.org_a',
  public.create_organization(
    'Phase 12 Workspace A',
    'phase12-a-' || pg_catalog.replace(gen_random_uuid()::text, '-', '')
  )::text,
  true
);
RESET ROLE;

DO $phase12_owner_b_claims$
DECLARE
  v_user_id text := current_setting('phase12.owner_b');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase12_owner_b_claims$;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config(
  'phase12.org_b',
  public.create_organization(
    'Phase 12 Workspace B',
    'phase12-b-' || pg_catalog.replace(gen_random_uuid()::text, '-', '')
  )::text,
  true
);
RESET ROLE;

INSERT INTO public.profiles (user_id)
VALUES
  (current_setting('phase12.member_a')::uuid),
  (current_setting('phase12.admin_a')::uuid);
INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('phase12.org_a')::uuid,
       current_setting('phase12.member_a')::uuid, role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('phase12.org_a')::uuid
  AND role.role_key = 'member';
INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('phase12.org_a')::uuid,
       current_setting('phase12.admin_a')::uuid, role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('phase12.org_a')::uuid
  AND role.role_key = 'admin';

DO $phase12_project_fixtures$
DECLARE
  v_project_a uuid;
  v_project_b uuid;
  v_task_a uuid;
  v_leave_type uuid;
  v_leave_request uuid;
BEGIN
  INSERT INTO public.projects (organization_id, name)
  VALUES (current_setting('phase12.org_a')::uuid, 'Phase 12 Project A')
  RETURNING id INTO v_project_a;
  INSERT INTO public.projects (organization_id, name)
  VALUES (current_setting('phase12.org_b')::uuid, 'Phase 12 Project B')
  RETURNING id INTO v_project_b;
  INSERT INTO public.project_memberships (
    organization_id, project_id, user_id, project_role
  )
  VALUES (
    current_setting('phase12.org_a')::uuid, v_project_a,
    current_setting('phase12.member_a')::uuid, 'contributor'
  );
  INSERT INTO public.project_memberships (
    organization_id, project_id, user_id, project_role
  )
  VALUES (
    current_setting('phase12.org_a')::uuid, v_project_a,
    current_setting('phase12.admin_a')::uuid, 'contributor'
  );
  INSERT INTO public.organization_memberships (
    organization_id, user_id, role_id
  )
  SELECT current_setting('phase12.org_b')::uuid,
         current_setting('phase12.member_a')::uuid, role.id
  FROM public.organization_roles AS role
  WHERE role.organization_id = current_setting('phase12.org_b')::uuid
    AND role.role_key = 'member';
  INSERT INTO public.project_memberships (
    organization_id, project_id, user_id, project_role
  )
  VALUES (
    current_setting('phase12.org_b')::uuid, v_project_b,
    current_setting('phase12.member_a')::uuid, 'contributor'
  );
  INSERT INTO public.employees (
    organization_id, employee_number, user_id, first_name, last_name
  )
  VALUES (
    current_setting('phase12.org_a')::uuid,
    'PHASE12-LINKED-EMPLOYEE',
    current_setting('phase12.member_a')::uuid,
    'Phase 12', 'Member'
  );
  INSERT INTO public.tasks (
    organization_id, project_id, assignee_user_id, title
  )
  VALUES (
    current_setting('phase12.org_a')::uuid,
    v_project_a,
    current_setting('phase12.member_a')::uuid,
    'Phase 12 assigned task'
  )
  RETURNING id INTO v_task_a;
  UPDATE public.tasks
  SET title = 'Phase 12 assigned task updated'
  WHERE id = v_task_a;
  INSERT INTO public.task_comments (
    organization_id, project_id, task_id, user_id, body
  )
  VALUES (
    current_setting('phase12.org_a')::uuid,
    v_project_a,
    v_task_a,
    current_setting('phase12.owner_a')::uuid,
    'Phase 12 regression comment'
  );
  INSERT INTO public.leave_types (
    organization_id, name, annual_allowance_days
  )
  VALUES (
    current_setting('phase12.org_a')::uuid,
    'Phase 12 Regression Leave',
    20
  )
  RETURNING id INTO v_leave_type;
  INSERT INTO public.leave_requests (
    organization_id, employee_id, leave_type_id,
    start_date, end_date, requested_days, reason, status,
    reviewer_user_id, reviewed_at
  )
  SELECT
    current_setting('phase12.org_a')::uuid,
    employee.id,
    v_leave_type,
    pg_catalog.now()::date + 7,
    pg_catalog.now()::date + 8,
    2,
    'Phase 12 leave notification regression.',
    'approved',
    current_setting('phase12.owner_a')::uuid,
    pg_catalog.clock_timestamp()
  FROM public.employees AS employee
  WHERE employee.organization_id = current_setting('phase12.org_a')::uuid
    AND employee.user_id = current_setting('phase12.member_a')::uuid
  RETURNING id INTO v_leave_request;
  INSERT INTO public.leave_request_events (
    organization_id, leave_request_id, employee_id,
    actor_user_id, event_type, old_status, new_status
  )
  SELECT
    current_setting('phase12.org_a')::uuid,
    v_leave_request,
    employee.id,
    current_setting('phase12.member_a')::uuid,
    'submitted',
    NULL,
    'pending'
  FROM public.employees AS employee
  WHERE employee.organization_id = current_setting('phase12.org_a')::uuid
    AND employee.user_id = current_setting('phase12.member_a')::uuid;
  INSERT INTO public.leave_request_events (
    organization_id, leave_request_id, employee_id,
    actor_user_id, event_type, old_status, new_status
  )
  SELECT
    current_setting('phase12.org_a')::uuid,
    v_leave_request,
    employee.id,
    current_setting('phase12.owner_a')::uuid,
    'approved',
    'pending',
    'approved'
  FROM public.employees AS employee
  WHERE employee.organization_id = current_setting('phase12.org_a')::uuid
    AND employee.user_id = current_setting('phase12.member_a')::uuid;
  PERFORM set_config('phase12.project_a', v_project_a::text, true);
  PERFORM set_config('phase12.project_b', v_project_b::text, true);
  PERFORM set_config('phase12.task_a', v_task_a::text, true);

  INSERT INTO public.organization_calendar_events (
    organization_id, event_type, title, starts_at, ends_at,
    created_by
  )
  VALUES
    (current_setting('phase12.org_a')::uuid, 'meeting', 'Visible A',
     pg_catalog.now(), pg_catalog.now() + interval '1 hour',
     current_setting('phase12.owner_a')::uuid),
    (current_setting('phase12.org_b')::uuid, 'meeting', 'Private B',
     pg_catalog.now(), pg_catalog.now() + interval '1 hour',
     current_setting('phase12.owner_b')::uuid);
END;
$phase12_project_fixtures$;

DO $phase12_owner_a_claims_again$
DECLARE
  v_user_id text := current_setting('phase12.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase12_owner_a_claims_again$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.create_ai_job_idempotent(
    current_setting('phase12.org_b')::uuid,
    current_setting('phase12.project_b')::uuid,
    'image_qa', 'Cross-tenant project access must be denied',
    gen_random_uuid(), repeat('a', 64)
  )$$,
  '42501',
  'AI processing requires access to the selected project',
  'AI jobs cannot be created for another organization'
);
DO $phase12_ai_quota$
DECLARE
  v_index integer;
  v_submission_key uuid := gen_random_uuid();
  v_first jsonb;
  v_duplicate jsonb;
BEGIN
  v_first := public.create_ai_job_idempotent(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid,
    'image_qa',
    'Idempotent AI request',
    v_submission_key,
    repeat('a', 64)
  );
  v_duplicate := public.create_ai_job_idempotent(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid,
    'image_qa',
    'Idempotent AI request',
    v_submission_key,
    repeat('a', 64)
  );
  PERFORM set_config('phase12.ai_idempotency_key', v_submission_key::text, true);
  PERFORM set_config('phase12.ai_idempotency_job', v_first->>'job_id', true);
  IF v_first->>'job_id' <> v_duplicate->>'job_id'
     OR v_duplicate->>'reused' <> 'true' THEN
    RAISE EXCEPTION 'Duplicate AI submissions were not idempotent';
  END IF;

  FOR v_index IN 1..19 LOOP
    PERFORM public.create_ai_job_idempotent(
      current_setting('phase12.org_a')::uuid,
      current_setting('phase12.project_a')::uuid,
      'image_qa',
      'Inspect this authorized test request',
      gen_random_uuid(),
      repeat('a', 64)
    );
  END LOOP;
END;
$phase12_ai_quota$;
SELECT extensions.throws_ok(
  $$SELECT public.create_ai_job_idempotent(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid,
    'image_qa', 'Idempotent AI request',
    current_setting('phase12.ai_idempotency_key')::uuid,
    repeat('b', 64)
  )$$,
  '22023',
  'The submission key was reused for a different AI request',
  'Reusing a key with a different payload fingerprint is rejected'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.ai_jobs
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND created_by = current_setting('phase12.owner_a')::uuid
      AND submission_key = current_setting('phase12.ai_idempotency_key')::uuid
  ),
  1::bigint,
  'Repeating an AI submission key creates only one job'
);
SELECT extensions.throws_ok(
  $$SELECT public.create_ai_job_idempotent(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid,
    'image_qa', 'The twenty-first request must be denied',
    gen_random_uuid(), repeat('a', 64)
  )$$,
  '54000',
  'The daily AI request limit has been reached',
  'The AI request limit is enforced for each organization member'
);
UPDATE public.projects
SET name = 'Phase 12 Project A Updated'
WHERE organization_id = current_setting('phase12.org_a')::uuid
  AND id = current_setting('phase12.project_a')::uuid;
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.notifications
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND recipient_user_id = current_setting('phase12.owner_a')::uuid
      AND event_type = 'leave_submission'
  ),
  1::bigint,
  'Leave submissions generate one notification for the organization Owner'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.organization_calendar_events
    WHERE organization_id = current_setting('phase12.org_b')::uuid
  ),
  0::bigint,
  'Calendar event reads remain isolated from other tenants'
);
SELECT extensions.ok(
  NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.complete_ai_job(uuid,jsonb,text,integer,integer)',
    'EXECUTE'
  ),
  'Authenticated clients cannot invoke the legacy AI completion RPC'
);
SELECT extensions.ok(
  NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.complete_ai_job_from_edge(uuid,uuid,jsonb,text,integer,integer)',
    'EXECUTE'
  ),
  'Authenticated clients cannot forge AI processing completions'
);
SELECT extensions.ok(
  pg_catalog.has_function_privilege(
    'service_role',
    'public.complete_ai_job_from_edge(uuid,uuid,jsonb,text,integer,integer)',
    'EXECUTE'
  ),
  'The server-side processing role can save validated AI proposals'
);
RESET ROLE;

SELECT extensions.is(
  (SELECT requests_per_user_per_hour FROM public.ai_usage_policy WHERE singleton),
  5,
  'The approved default per-user hourly limit is installed'
);
SELECT extensions.is(
  (SELECT requests_per_organization_per_hour FROM public.ai_usage_policy WHERE singleton),
  50,
  'The approved default organization hourly limit is installed'
);
SELECT extensions.is(
  (SELECT concurrent_jobs_per_user FROM public.ai_usage_policy WHERE singleton),
  1,
  'The approved default per-user concurrency limit is installed'
);
SELECT extensions.is(
  (SELECT concurrent_jobs_per_organization FROM public.ai_usage_policy WHERE singleton),
  5,
  'The approved default organization concurrency limit is installed'
);
UPDATE public.ai_usage_policy
SET requests_per_user_per_hour = 2,
    requests_per_organization_per_hour = 1,
    concurrent_jobs_per_user = 1,
    concurrent_jobs_per_organization = 2
WHERE singleton;

DO $phase16_member_a_claims$
DECLARE
  v_user_id text := current_setting('phase12.member_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase16_member_a_claims$;
SET LOCAL ROLE authenticated;
DO $phase16_ai_job_fixtures$
DECLARE
  v_job_id uuid;
BEGIN
  v_job_id := (public.create_ai_job_idempotent(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid,
    'image_qa', 'Authorized request in organization A', gen_random_uuid(),
    repeat('a', 64)
  )->>'job_id')::uuid;
  PERFORM set_config('phase16.ai_job_a', v_job_id::text, true);

  v_job_id := (public.create_ai_job_idempotent(
    current_setting('phase12.org_b')::uuid,
    current_setting('phase12.project_b')::uuid,
    'image_qa', 'Authorized request in organization B', gen_random_uuid(),
    repeat('a', 64)
  )->>'job_id')::uuid;
  PERFORM set_config('phase16.ai_job_b', v_job_id::text, true);

  v_job_id := (public.create_ai_job_idempotent(
    current_setting('phase12.org_b')::uuid,
    current_setting('phase12.project_b')::uuid,
    'image_qa', 'Membership history retention request', gen_random_uuid(),
    repeat('a', 64)
  )->>'job_id')::uuid;
  PERFORM set_config('phase16.ai_job_membership_history', v_job_id::text, true);

  v_job_id := (public.create_ai_job_idempotent(
    current_setting('phase12.org_b')::uuid,
    current_setting('phase12.project_b')::uuid,
    'image_qa', 'Membership revocation active request', gen_random_uuid(),
    repeat('a', 64)
  )->>'job_id')::uuid;
  PERFORM set_config('phase16.ai_job_membership_revoked', v_job_id::text, true);

  v_job_id := (public.create_ai_job_idempotent(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid,
    'image_qa', 'User quota regression request', gen_random_uuid(),
    repeat('a', 64)
  )->>'job_id')::uuid;
  PERFORM set_config('phase16.ai_job_user_limit', v_job_id::text, true);

  v_job_id := (public.create_ai_job_idempotent(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid,
    'image_qa', 'Concurrent user request one', gen_random_uuid(),
    repeat('a', 64)
  )->>'job_id')::uuid;
  PERFORM set_config('phase16.ai_job_concurrent_user_one', v_job_id::text, true);

  v_job_id := (public.create_ai_job_idempotent(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid,
    'image_qa', 'Concurrent user request two', gen_random_uuid(),
    repeat('a', 64)
  )->>'job_id')::uuid;
  PERFORM set_config('phase16.ai_job_concurrent_user_two', v_job_id::text, true);

  v_job_id := (public.create_ai_job_idempotent(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid,
    'image_qa', 'Cancelled upload regression request', gen_random_uuid(),
    repeat('a', 64)
  )->>'job_id')::uuid;
  PERFORM set_config('phase16.ai_job_cancelled', v_job_id::text, true);

  v_job_id := (public.create_ai_job_idempotent(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid,
    'image_qa', 'Project authorization revocation request', gen_random_uuid(),
    repeat('a', 64)
  )->>'job_id')::uuid;
  PERFORM set_config('phase16.ai_job_project_revoked', v_job_id::text, true);
END;
$phase16_ai_job_fixtures$;
RESET ROLE;

DO $phase16_owner_a_grants_admin_project_read$
DECLARE
  v_user_id text := current_setting('phase12.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase16_owner_a_grants_admin_project_read$;
SET LOCAL ROLE authenticated;
SELECT public.set_organization_member_permission(
  current_setting('phase12.org_a')::uuid,
  current_setting('phase12.admin_a')::uuid,
  'projects:read',
  'grant'
);
RESET ROLE;

DO $phase16_admin_a_claims$
DECLARE
  v_user_id text := current_setting('phase12.admin_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase16_admin_a_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.ok(
  public.has_organization_permission(
    current_setting('phase12.org_a')::uuid, 'projects:read'
  )
  AND public.is_project_member(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid
  ),
  'Admin quota access uses explicit organization permission and project membership'
);
SELECT pg_catalog.set_config(
  'phase16.ai_job_org_limit',
  (public.create_ai_job_idempotent(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid,
    'image_qa', 'Organization quota regression request', gen_random_uuid(),
    repeat('a', 64)
  )->>'job_id'),
  true
);
SELECT pg_catalog.set_config(
  'phase16.ai_job_org_concurrent',
  (public.create_ai_job_idempotent(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.project_a')::uuid,
    'image_qa', 'Organization concurrent request', gen_random_uuid(),
    repeat('a', 64)
  )->>'job_id'),
  true
);
RESET ROLE;

DO $phase16_owner_a_claims$
DECLARE
  v_user_id text := current_setting('phase12.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase16_owner_a_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.cancel_ai_job(
    current_setting('phase16.ai_job_cancelled')::uuid
  )$$,
  '42501',
  'Only an unfinished upload can be cancelled',
  'A different organization member cannot cancel another user upload'
);
RESET ROLE;

DO $phase16_member_a_cancel_claims$
DECLARE
  v_user_id text := current_setting('phase12.member_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase16_member_a_cancel_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$SELECT public.cancel_ai_job(
    current_setting('phase16.ai_job_cancelled')::uuid
  )$$,
  'The creator can cancel their own unfinished upload'
);
RESET ROLE;

UPDATE public.ai_jobs
SET status = 'uploaded'
WHERE id IN (
  current_setting('phase16.ai_job_a')::uuid,
  current_setting('phase16.ai_job_b')::uuid,
  current_setting('phase16.ai_job_membership_history')::uuid,
  current_setting('phase16.ai_job_membership_revoked')::uuid,
  current_setting('phase16.ai_job_project_revoked')::uuid,
  current_setting('phase16.ai_job_user_limit')::uuid,
  current_setting('phase16.ai_job_concurrent_user_one')::uuid,
  current_setting('phase16.ai_job_concurrent_user_two')::uuid,
  current_setting('phase16.ai_job_org_limit')::uuid,
  current_setting('phase16.ai_job_org_concurrent')::uuid,
  current_setting('phase12.ai_idempotency_job')::uuid
);

SELECT extensions.ok(
  NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.claim_ai_job_from_edge(uuid,uuid)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.start_ai_job_attempt_from_edge(uuid,uuid)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.renew_ai_job_lease_from_edge(uuid,uuid)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.fail_ai_job_from_edge(uuid,uuid,text)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.fail_ai_job_from_edge(uuid,uuid,text,integer,integer,text)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.record_ai_job_provider_response_from_edge(uuid,uuid,integer,integer,text)',
    'EXECUTE'
  ),
  'Authenticated clients cannot reserve, start, or finish server-side AI processing'
);
SELECT extensions.ok(
  pg_catalog.has_function_privilege(
    'service_role',
    'public.renew_ai_job_lease_from_edge(uuid,uuid)',
    'EXECUTE'
  ),
  'Only the trusted server role can renew AI processing leases'
);
SELECT extensions.ok(
  NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.claim_ai_job(uuid)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.fail_ai_job(uuid,text)',
    'EXECUTE'
  ),
  'Legacy client claim and failure RPCs are no longer executable'
);

SELECT pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
SELECT pg_catalog.set_config(
  'request.jwt.claims', '{"role":"service_role"}', true
);
SET LOCAL ROLE service_role;
SELECT extensions.lives_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_a')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'A trusted processing request can claim an authorized uploaded job'
);
SELECT extensions.throws_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_b')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  '54000',
  'AI_USER_CONCURRENCY_LIMIT',
  'The per-user concurrent job cap is enforced atomically'
);
SELECT extensions.lives_ok(
  $$SELECT public.start_ai_job_attempt_from_edge(
    current_setting('phase16.ai_job_a')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'An authorized provider attempt is recorded before the external call'
);
SELECT extensions.throws_ok(
  $$SELECT public.start_ai_job_attempt_from_edge(
    current_setting('phase16.ai_job_a')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  '55000',
  'AI_DUPLICATE_PROVIDER_ATTEMPT',
  'A duplicate request cannot execute the provider more than once'
);
SELECT extensions.lives_ok(
  $$SELECT public.complete_ai_job_from_edge(
    current_setting('phase16.ai_job_a')::uuid,
    current_setting('phase12.member_a')::uuid,
    '{"summary":"test","answer":"test","tasks":[],"milestones":[],"workflows":[],"design_recommendations":[]}'::jsonb,
    'test-model', 12, 4
  )$$,
  'A successful provider attempt completes and records token usage'
);
SELECT extensions.is(
  (
    SELECT status
    FROM public.ai_processing_attempts
    WHERE job_id = current_setting('phase16.ai_job_a')::uuid
  ),
  'completed',
  'Completed AI attempts remain in the usage ledger'
);
SELECT extensions.is(
  (
    SELECT input_tokens + output_tokens
    FROM public.ai_processing_attempts
    WHERE job_id = current_setting('phase16.ai_job_a')::uuid
  ),
  16,
  'Completed attempt token usage is reportable'
);

SELECT extensions.lives_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_b')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'A completed request releases its concurrent job slot'
);
SELECT extensions.lives_ok(
  $$SELECT public.start_ai_job_attempt_from_edge(
    current_setting('phase16.ai_job_b')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'A second user request within the approved hourly quota is admitted'
);
SELECT extensions.lives_ok(
  $$SELECT public.fail_ai_job_from_edge(
    current_setting('phase16.ai_job_b')::uuid,
    current_setting('phase12.member_a')::uuid,
    'provider_failed'
  )$$,
  'A failed provider request is recorded and releases its concurrent slot'
);
SELECT extensions.is(
  (
    SELECT status
    FROM public.ai_processing_attempts
    WHERE job_id = current_setting('phase16.ai_job_b')::uuid
  ),
  'failed',
  'Failed provider attempts remain counted in the usage ledger'
);

SELECT extensions.lives_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_user_limit')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'A user can claim another job after a failed job releases concurrency'
);
SELECT extensions.throws_ok(
  $$SELECT public.start_ai_job_attempt_from_edge(
    current_setting('phase16.ai_job_user_limit')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  '54000',
  'AI_USER_HOURLY_LIMIT',
  'User hourly quota aggregates attempts across organizations'
);
SELECT extensions.lives_ok(
  $$SELECT public.fail_ai_job_from_edge(
    current_setting('phase16.ai_job_user_limit')::uuid,
    current_setting('phase12.member_a')::uuid,
    'quota_rejected'
  )$$,
  'A request rejected before provider use can be failed without a usage attempt'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.ai_processing_attempts
    WHERE job_id = current_setting('phase16.ai_job_user_limit')::uuid
  ),
  0::bigint,
  'Requests rejected before the provider call do not consume hourly usage'
);

SELECT extensions.lives_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_org_limit')::uuid,
    current_setting('phase12.admin_a')::uuid
  )$$,
  'An authorized Admin can claim a job in the organization'
);
SELECT extensions.throws_ok(
  $$SELECT public.start_ai_job_attempt_from_edge(
    current_setting('phase16.ai_job_org_limit')::uuid,
    current_setting('phase12.admin_a')::uuid
  )$$,
  '54000',
  'AI_ORGANIZATION_HOURLY_LIMIT',
  'The organization hourly quota aggregates requests across its members'
);
SELECT extensions.lives_ok(
  $$SELECT public.fail_ai_job_from_edge(
    current_setting('phase16.ai_job_org_limit')::uuid,
    current_setting('phase12.admin_a')::uuid,
    'quota_rejected'
  )$$,
  'Organization quota rejection releases the processing slot'
);
SELECT extensions.throws_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_org_concurrent')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  '42501',
  'The AI request is unavailable',
  'A service request cannot claim a job on behalf of another user'
);
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);
SELECT pg_catalog.set_config(
  'request.jwt.claims',
  pg_catalog.jsonb_build_object(
    'sub', current_setting('phase12.member_a'), 'role', 'authenticated'
  )::text,
  true
);
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.ai_processing_attempts
    WHERE job_id = current_setting('phase16.ai_job_cancelled')::uuid
  ),
  0::bigint,
  'Cancelled uploads create no provider usage attempt'
);
RESET ROLE;
UPDATE public.ai_usage_policy
SET requests_per_user_per_hour = 100,
    requests_per_organization_per_hour = 100,
    concurrent_jobs_per_user = 10,
    concurrent_jobs_per_organization = 1
WHERE singleton;
SELECT pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
SELECT pg_catalog.set_config(
  'request.jwt.claims', '{"role":"service_role"}', true
);
SET LOCAL ROLE service_role;
SELECT extensions.lives_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_concurrent_user_one')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'The first job reserves an organization concurrency slot'
);
SELECT extensions.throws_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_org_concurrent')::uuid,
    current_setting('phase12.admin_a')::uuid
  )$$,
  '54000',
  'AI_ORGANIZATION_CONCURRENCY_LIMIT',
  'The organization concurrent job cap is enforced across members'
);
SELECT extensions.lives_ok(
  $$SELECT public.start_ai_job_attempt_from_edge(
    current_setting('phase16.ai_job_concurrent_user_one')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'The admitted request records an attempt before failure'
);
SELECT extensions.lives_ok(
  $$SELECT public.fail_ai_job_from_edge(
    current_setting('phase16.ai_job_concurrent_user_one')::uuid,
    current_setting('phase12.member_a')::uuid,
    'provider_timeout',
    31,
    NULL,
    'test-request-id'
  )$$,
  'A failed in-flight request releases its organization concurrency slot'
);
SELECT extensions.is(
  (
    SELECT failure_code
    FROM public.ai_jobs
    WHERE id = current_setting('phase16.ai_job_concurrent_user_one')::uuid
  ),
  'provider_timeout',
  'A bounded provider timeout is persisted as a failed processing attempt'
);
SELECT extensions.is(
  (
    SELECT input_tokens::text || ':' || COALESCE(output_tokens::text, 'unknown')
      || ':' || provider_request_id
    FROM public.ai_processing_attempts
    WHERE job_id = current_setting('phase16.ai_job_concurrent_user_one')::uuid
  ),
  '31:unknown:test-request-id',
  'Failed provider usage preserves known counts and distinguishes unknown from zero'
);
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT extensions.lives_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_concurrent_user_two')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'A new request can claim after the earlier provider attempt releases capacity'
);
RESET ROLE;
UPDATE public.ai_jobs
SET processing_lease_expires_at = pg_catalog.clock_timestamp() + interval '30 seconds'
WHERE id = current_setting('phase16.ai_job_concurrent_user_two')::uuid;
SET LOCAL ROLE service_role;
SELECT extensions.lives_ok(
  $$SELECT public.renew_ai_job_lease_from_edge(
    current_setting('phase16.ai_job_concurrent_user_two')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'An active request can extend its lease after slow file processing'
);
SELECT extensions.is(
  (
    SELECT processing_lease_expires_at > pg_catalog.clock_timestamp() + interval '3 minutes'
    FROM public.ai_jobs
    WHERE id = current_setting('phase16.ai_job_concurrent_user_two')::uuid
  ),
  true,
  'Lease renewal extends active processing beyond a slow file operation'
);
SELECT extensions.lives_ok(
  $$SELECT public.start_ai_job_attempt_from_edge(
    current_setting('phase16.ai_job_concurrent_user_two')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'An admitted request creates a recoverable processing attempt'
);
SELECT extensions.throws_ok(
  $$SELECT public.renew_ai_job_lease_from_edge(
    current_setting('phase16.ai_job_concurrent_user_two')::uuid,
    current_setting('phase12.owner_b')::uuid
  )$$,
  '55000',
  'AI processing lease is no longer active',
  'A user from another organization cannot renew this job'
);
SELECT extensions.throws_ok(
  $$SELECT public.complete_ai_job_from_edge(
    current_setting('phase16.ai_job_concurrent_user_two')::uuid,
    current_setting('phase12.owner_b')::uuid,
    '{"summary":"test","answer":"test","tasks":[],"milestones":[],"workflows":[],"design_recommendations":[]}'::jsonb,
    'test-model', 1, 1
  )$$,
  '42501',
  'AI job cannot be completed by this service request',
  'A user from another organization cannot complete this job'
);
RESET ROLE;
UPDATE public.ai_jobs
SET processing_lease_expires_at = pg_catalog.clock_timestamp() - interval '1 second'
WHERE id = current_setting('phase16.ai_job_concurrent_user_two')::uuid;
SET LOCAL ROLE service_role;
SELECT extensions.throws_ok(
  $$SELECT public.renew_ai_job_lease_from_edge(
    current_setting('phase16.ai_job_concurrent_user_two')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  '55000',
  'AI processing lease is no longer active',
  'An expired lease cannot be renewed by a stale worker'
);
SELECT extensions.throws_ok(
  $$SELECT public.complete_ai_job_from_edge(
    current_setting('phase16.ai_job_concurrent_user_two')::uuid,
    current_setting('phase12.member_a')::uuid,
    '{"summary":"stale","answer":"stale","tasks":[],"milestones":[],"workflows":[],"design_recommendations":[]}'::jsonb,
    'test-model', 1, 1
  )$$,
  '42501',
  'AI job cannot be completed by this service request',
  'An expired worker cannot complete a stale processing job'
);
SELECT extensions.throws_ok(
  $$SELECT public.fail_ai_job_from_edge(
    current_setting('phase16.ai_job_concurrent_user_two')::uuid,
    current_setting('phase12.member_a')::uuid,
    'stale_worker_failure', NULL, NULL, NULL
  )$$,
  '42501',
  'AI job cannot be failed by this service request',
  'An expired worker cannot overwrite the stale processing state'
);
SELECT extensions.is(
  (
    SELECT status
    FROM public.ai_jobs
    WHERE id = current_setting('phase16.ai_job_concurrent_user_two')::uuid
  ),
  'processing',
  'Rejected stale-worker writes leave the active job row unchanged until cleanup'
);
SELECT extensions.lives_ok(
  $$SELECT public.delete_expired_ai_jobs()$$,
  'The trusted retention worker recovers expired processing leases'
);
SELECT extensions.is(
  (
    SELECT job.status || ':' || attempt.status
    FROM public.ai_jobs AS job
    JOIN public.ai_processing_attempts AS attempt ON attempt.job_id = job.id
    WHERE job.id = current_setting('phase16.ai_job_concurrent_user_two')::uuid
  ),
  'failed:unknown',
  'A stale processing job fails and its provider usage remains counted as unknown'
);
SELECT extensions.throws_ok(
  $$SELECT public.complete_ai_job_from_edge(
    current_setting('phase16.ai_job_concurrent_user_two')::uuid,
    current_setting('phase12.member_a')::uuid,
    '{"summary":"stale","answer":"stale","tasks":[],"milestones":[],"workflows":[],"design_recommendations":[]}'::jsonb,
    'test-model', 1, 1
  )$$,
  '42501',
  'AI job cannot be completed by this service request',
  'A stale worker cannot overwrite a job after lease recovery'
);
SELECT extensions.throws_ok(
  $$SELECT public.fail_ai_job_from_edge(
    current_setting('phase16.ai_job_concurrent_user_two')::uuid,
    current_setting('phase12.member_a')::uuid,
    'stale_worker_failure', NULL, NULL, NULL
  )$$,
  '42501',
  'AI job cannot be failed by this service request',
  'A stale worker cannot overwrite the recovered failure state'
);
SELECT extensions.lives_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_org_concurrent')::uuid,
    current_setting('phase12.admin_a')::uuid
  )$$,
  'Expired processing recovery releases the organization concurrency slot'
);
DO $phase16_release_org_concurrent_fixture$
BEGIN
  PERFORM public.fail_ai_job_from_edge(
    current_setting('phase16.ai_job_org_concurrent')::uuid,
    current_setting('phase12.admin_a')::uuid,
    'fixture_cleanup'
  );
END;
$phase16_release_org_concurrent_fixture$;
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT extensions.lives_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_membership_history')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'A member can claim an AI job in the second organization'
);
SELECT extensions.lives_ok(
  $$SELECT public.renew_ai_job_lease_from_edge(
    current_setting('phase16.ai_job_membership_history')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'An active organization member with project access can renew their lease'
);
SELECT extensions.lives_ok(
  $$SELECT public.start_ai_job_attempt_from_edge(
    current_setting('phase16.ai_job_membership_history')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'The cross-organization attempt is retained in the usage ledger'
);
SELECT extensions.lives_ok(
  $$SELECT public.complete_ai_job_from_edge(
    current_setting('phase16.ai_job_membership_history')::uuid,
    current_setting('phase12.member_a')::uuid,
    '{"summary":"test","answer":"test","tasks":[],"milestones":[],"workflows":[],"design_recommendations":[]}'::jsonb,
    'test-model', 3, 2
  )$$,
  'The cross-organization provider response is durably recorded'
);
SELECT extensions.lives_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_membership_revoked')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'A second active job can be claimed before membership revocation'
);
SELECT extensions.lives_ok(
  $$SELECT public.start_ai_job_attempt_from_edge(
    current_setting('phase16.ai_job_membership_revoked')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'The active attempt is retained for explicit authorization-revocation history'
);
RESET ROLE;

DO $phase12_admin_claims$
DECLARE
  v_user_id text := current_setting('phase12.admin_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase12_admin_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT * FROM public.list_organization_members(
      current_setting('phase12.org_a')::uuid
    )$$,
  '42501',
  'Organization member administration is not authorized',
  'An Admin without an explicit organization permission cannot list members'
);
SELECT extensions.throws_ok(
  $$SELECT public.set_organization_member_role(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.member_a')::uuid,
    'admin'
  )$$,
  '42501',
  'Only an Owner can change organization member roles',
  'An Admin cannot change organization roles or grant elevated access'
);
SELECT extensions.throws_ok(
  $$SELECT public.transfer_organization_ownership(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.member_a')::uuid,
    'Phase 12 Workspace A'
  )$$,
  '42501',
  'Only the current organization Owner can transfer ownership',
  'An Admin cannot transfer organization ownership'
);
DO $phase12_owner_a_linked_employee_claims$
DECLARE
  v_user_id text := current_setting('phase12.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase12_owner_a_linked_employee_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.remove_organization_member(
    current_setting('phase12.org_a')::uuid,
    current_setting('phase12.member_a')::uuid,
    'member-a-' || current_setting('phase12.member_a') || '@phase12.test'
  )$$,
  '23503',
  'Use the employee offboarding workflow for linked accounts',
  'A linked employee account must use employee offboarding'
);
SELECT extensions.is(
  (
    SELECT count(*) FROM public.organization_settings
    WHERE organization_id = current_setting('phase12.org_a')::uuid
  ),
  1::bigint,
  'Organization settings are readable to current members'
);
SELECT extensions.throws_ok(
  $$UPDATE public.organization_settings
    SET time_zone = 'Not/A_Time_Zone'
    WHERE organization_id = current_setting('phase12.org_a')::uuid$$,
  '22023',
  'The time zone must be a supported IANA time zone',
  'Organization time zones must be valid IANA names'
);
RESET ROLE;

DO $phase14_remove_member_users$
DECLARE
  v_outsider uuid := gen_random_uuid();
  v_removed_member uuid := gen_random_uuid();
  v_owner_target uuid := gen_random_uuid();
  v_admin_target uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  SELECT actor.user_id, 'authenticated', 'authenticated',
    actor.label || '-' || actor.user_id::text || '@phase12.test', '',
    v_now, '{"provider":"email","providers":["email"]}'::jsonb,
    '{}'::jsonb, v_now, v_now
  FROM (VALUES
    (v_outsider, 'removal-outsider'),
    (v_removed_member, 'removal-removed-member'),
    (v_owner_target, 'removal-owner-target'),
    (v_admin_target, 'removal-admin-target')
  ) AS actor(user_id, label);
  PERFORM set_config('phase12.removal_outsider', v_outsider::text, true);
  PERFORM set_config('phase12.removal_removed_member', v_removed_member::text, true);
  PERFORM set_config('phase12.removal_owner_target', v_owner_target::text, true);
  PERFORM set_config('phase12.removal_admin_target', v_admin_target::text, true);
  PERFORM set_config(
    'phase12.removal_owner_target_email',
    'removal-owner-target-' || v_owner_target::text || '@phase12.test',
    true
  );
  PERFORM set_config(
    'phase12.removal_admin_target_email',
    'removal-admin-target-' || v_admin_target::text || '@phase12.test',
    true
  );
END;
$phase14_remove_member_users$;

INSERT INTO public.profiles (user_id)
VALUES
  (current_setting('phase12.removal_outsider')::uuid),
  (current_setting('phase12.removal_removed_member')::uuid),
  (current_setting('phase12.removal_owner_target')::uuid),
  (current_setting('phase12.removal_admin_target')::uuid);

INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('phase12.org_a')::uuid, actor.user_id, role.id
FROM (
  VALUES
    (current_setting('phase12.removal_removed_member')::uuid),
    (current_setting('phase12.removal_owner_target')::uuid),
    (current_setting('phase12.removal_admin_target')::uuid)
) AS actor(user_id)
JOIN public.organization_roles AS role
  ON role.organization_id = current_setting('phase12.org_a')::uuid
 AND role.role_key = 'member';
DELETE FROM public.organization_memberships
WHERE organization_id = current_setting('phase12.org_a')::uuid
  AND user_id = current_setting('phase12.removal_removed_member')::uuid;
SELECT extensions.is(
  (
    SELECT count(*) FROM public.organization_memberships
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND user_id = current_setting('phase12.removal_removed_member')::uuid
  ),
  0::bigint,
  'The removed-member regression actor no longer belongs to the organization'
);

DO $phase14_nonmember_claims$
DECLARE
  v_user_id text := current_setting('phase12.removal_outsider');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase14_nonmember_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.remove_organization_member(
      current_setting('phase12.org_a')::uuid,
      current_setting('phase12.removal_owner_target')::uuid,
      current_setting('phase12.removal_owner_target_email')
    )$$,
  '42501',
  'Only an Owner can remove another member',
  'An authenticated nonmember cannot remove an organization member'
);
RESET ROLE;
SELECT extensions.is(
  (
    SELECT count(*) FROM public.organization_memberships
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND user_id = current_setting('phase12.removal_owner_target')::uuid
  ),
  1::bigint,
  'A nonmember removal attempt leaves the target membership unchanged'
);

DO $phase14_removed_member_claims$
DECLARE
  v_user_id text := current_setting('phase12.removal_removed_member');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase14_removed_member_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.remove_organization_member(
      current_setting('phase12.org_a')::uuid,
      current_setting('phase12.removal_admin_target')::uuid,
      current_setting('phase12.removal_admin_target_email')
    )$$,
  '42501',
  'Only an Owner can remove another member',
  'A previously removed member cannot remove another organization member'
);
RESET ROLE;
SELECT extensions.is(
  (
    SELECT count(*) FROM public.organization_memberships
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND user_id = current_setting('phase12.removal_admin_target')::uuid
  ),
  1::bigint,
  'A removed-member attempt leaves the target membership unchanged'
);

DO $phase14_cross_organization_claims$
DECLARE
  v_user_id text := current_setting('phase12.owner_b');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase14_cross_organization_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.remove_organization_member(
      current_setting('phase12.org_a')::uuid,
      current_setting('phase12.member_a')::uuid,
      'member-a-' || current_setting('phase12.member_a') || '@phase12.test'
    )$$,
  '42501',
  'Only an Owner can remove another member',
  'An Owner from another organization cannot remove this organization member'
);
RESET ROLE;
SELECT extensions.is(
  (
    SELECT count(*) FROM public.organization_memberships
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND user_id = current_setting('phase12.member_a')::uuid
  ),
  1::bigint,
  'A cross-organization removal attempt leaves the target membership unchanged'
);

DO $phase14_owner_removal_claims$
DECLARE
  v_user_id text := current_setting('phase12.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase14_owner_removal_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$SELECT public.remove_organization_member(
      current_setting('phase12.org_a')::uuid,
      current_setting('phase12.removal_owner_target')::uuid,
      current_setting('phase12.removal_owner_target_email')
    )$$,
  'An Owner can remove an unlinked non-Owner member'
);
RESET ROLE;
SELECT extensions.is(
  (
    SELECT count(*) FROM public.organization_memberships
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND user_id = current_setting('phase12.removal_owner_target')::uuid
  ),
  0::bigint,
  'The authorized Owner removal takes effect'
);

DO $phase14_admin_removal_claims$
DECLARE
  v_user_id text := current_setting('phase12.admin_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase14_admin_removal_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.remove_organization_member(
      current_setting('phase12.org_a')::uuid,
      current_setting('phase12.removal_admin_target')::uuid,
      current_setting('phase12.removal_admin_target_email')
    )$$,
  '42501',
  'Only an Owner can remove another member',
  'An Admin cannot remove an unlinked member without Owner authority'
);
RESET ROLE;
SELECT extensions.is(
  (
    SELECT count(*) FROM public.organization_memberships
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND user_id = current_setting('phase12.removal_admin_target')::uuid
  ),
  1::bigint,
  'The unauthorized Admin removal leaves the target membership unchanged'
);

DO $phase14_admin_owner_protection_claims$
DECLARE
  v_user_id text := current_setting('phase12.admin_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase14_admin_owner_protection_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.remove_organization_member(
      current_setting('phase12.org_a')::uuid,
      current_setting('phase12.owner_a')::uuid,
      'owner-a-' || current_setting('phase12.owner_a') || '@phase12.test'
    )$$,
  '42501',
  'Only an Owner can remove another member',
  'An Admin cannot remove the organization Owner'
);
RESET ROLE;
SELECT extensions.is(
  (
    SELECT count(*) FROM public.organization_memberships
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND user_id = current_setting('phase12.owner_a')::uuid
  ),
  1::bigint,
  'An Admin removal attempt leaves the Owner membership unchanged'
);

DO $phase14_owner_self_removal_claims$
DECLARE
  v_user_id text := current_setting('phase12.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase14_owner_self_removal_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.remove_organization_member(
      current_setting('phase12.org_a')::uuid,
      current_setting('phase12.owner_a')::uuid,
      'owner-a-' || current_setting('phase12.owner_a') || '@phase12.test'
    )$$,
  '42501',
  'Only an Owner can remove another member',
  'An Owner cannot remove their own organization membership'
);
RESET ROLE;
SELECT extensions.is(
  (
    SELECT count(*) FROM public.organization_memberships
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND user_id = current_setting('phase12.owner_a')::uuid
  ),
  1::bigint,
  'An Owner self-removal attempt leaves the Owner membership unchanged'
);

DO $phase12_member_a_claims$
DECLARE
  v_user_id text := current_setting('phase12.member_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase12_member_a_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.notifications
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND event_type = 'project_change'
  ),
  1::bigint,
  'Project updates generate an in-app notification for project members'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.notifications
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND event_type IN (
        'project_change', 'task_assignment', 'task_update',
        'task_comment', 'leave_decision'
      )
  ),
  5::bigint,
  'Project, task, and leave notifications remain visible to the intended recipient'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.notifications
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND recipient_user_id = current_setting('phase12.member_a')::uuid
      AND event_type = 'task_assignment'
  ),
  1::bigint,
  'Task assignment generates one notification for the assignee'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.notifications
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND recipient_user_id = current_setting('phase12.member_a')::uuid
      AND event_type = 'task_update'
  ),
  1::bigint,
  'Task updates generate one notification for the assignee'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.notifications
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND recipient_user_id = current_setting('phase12.member_a')::uuid
      AND event_type = 'task_comment'
  ),
  1::bigint,
  'Task comments generate one notification for the assignee'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.notifications
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND recipient_user_id = current_setting('phase12.member_a')::uuid
      AND event_type = 'leave_decision'
  ),
  1::bigint,
  'Leave decisions generate one notification for the employee'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.notifications
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND recipient_user_id = current_setting('phase12.member_a')::uuid
      AND event_type = 'leave_submission'
  ),
  0::bigint,
  'Leave submission notifications do not leak to the requesting employee'
);
INSERT INTO public.notification_preferences (
  organization_id, user_id, event_type, in_app_enabled, email_enabled
)
VALUES (
  current_setting('phase12.org_a')::uuid,
  current_setting('phase12.member_a')::uuid,
  'task_comment',
  false,
  false
)
ON CONFLICT (organization_id, user_id, event_type)
DO UPDATE SET in_app_enabled = false, email_enabled = false;
UPDATE public.notifications
SET read_at = pg_catalog.now()
WHERE organization_id = current_setting('phase12.org_a')::uuid
  AND recipient_user_id = current_setting('phase12.member_a')::uuid
  AND event_type = 'task_assignment';
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.notifications
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND recipient_user_id = current_setting('phase12.member_a')::uuid
      AND event_type IN (
        'project_change', 'task_assignment', 'task_update',
        'task_comment', 'leave_decision'
      )
      AND read_at IS NULL
  ),
  4::bigint,
  'A recipient can mark one notification as read'
);
UPDATE public.notifications
SET read_at = pg_catalog.now()
WHERE organization_id = current_setting('phase12.org_a')::uuid
  AND recipient_user_id = current_setting('phase12.member_a')::uuid
  AND read_at IS NULL;
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.notifications
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND recipient_user_id = current_setting('phase12.member_a')::uuid
      AND read_at IS NULL
  ),
  0::bigint,
  'A recipient can mark all unread notifications as read'
);
RESET ROLE;

DO $phase12_preference_owner_claims$
DECLARE
  v_user_id text := current_setting('phase12.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase12_preference_owner_claims$;
SET LOCAL ROLE authenticated;
UPDATE public.tasks
SET title = 'Phase 12 preference-controlled update'
WHERE organization_id = current_setting('phase12.org_a')::uuid
  AND id = current_setting('phase12.task_a')::uuid;
INSERT INTO public.task_comments (
  organization_id, project_id, task_id, user_id, body
)
SELECT
  current_setting('phase12.org_a')::uuid,
  project_id,
  id,
  current_setting('phase12.owner_a')::uuid,
  'This comment should be suppressed by the member preference'
FROM public.tasks
WHERE organization_id = current_setting('phase12.org_a')::uuid
  AND id = current_setting('phase12.task_a')::uuid;
RESET ROLE;

DO $phase12_preference_member_claims$
DECLARE
  v_user_id text := current_setting('phase12.member_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase12_preference_member_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.notifications
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND recipient_user_id = current_setting('phase12.member_a')::uuid
      AND event_type = 'task_comment'
  ),
  1::bigint,
  'Disabling in-app task-comment notifications prevents future delivery'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.notifications
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND recipient_user_id = current_setting('phase12.member_a')::uuid
      AND event_type = 'task_update'
  ),
  2::bigint,
  'Preferences suppress only the selected notification type'
);
RESET ROLE;

DO $phase12_calendar_owner_claims$
DECLARE
  v_user_id text := current_setting('phase12.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase12_calendar_owner_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.organization_calendar_events
    WHERE organization_id = current_setting('phase12.org_b')::uuid
  ),
  0::bigint,
  'Calendar RLS hides events belonging to another tenant'
);
RESET ROLE;

SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.ai_processing_attempts
    WHERE job_id = current_setting('phase16.ai_job_membership_history')::uuid
  ),
  1::bigint,
  'The completed AI attempt exists before membership removal'
);
INSERT INTO public.ai_job_files (
  organization_id, job_id, file_name, mime_type, file_size, storage_path,
  retention_expires_at
)
SELECT job.organization_id, job.id, 'retention-test.txt', 'text/plain', 4,
       job.organization_id::text || '/' || job.id::text || '/retention-test',
       pg_catalog.clock_timestamp() + interval '30 days'
FROM public.ai_jobs AS job
WHERE job.id = current_setting('phase16.ai_job_membership_history')::uuid;
DO $phase16_history_removal_claims$
DECLARE
  v_user_id text := current_setting('phase12.owner_b');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase16_history_removal_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$SELECT public.remove_organization_member(
    current_setting('phase12.org_b')::uuid,
    current_setting('phase12.member_a')::uuid,
    'member-a-' || current_setting('phase12.member_a') || '@phase12.test'
  )$$,
  'An Owner can remove a member after their AI processing history is recorded'
);
RESET ROLE;
SELECT extensions.is(
  (
    SELECT count(*) FROM public.ai_jobs
    WHERE id = current_setting('phase16.ai_job_membership_history')::uuid
  ),
  0::bigint,
  'Removing an organization member still revokes access to their AI job'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.ai_processing_attempts
    WHERE job_id = current_setting('phase16.ai_job_membership_history')::uuid
      AND status = 'completed'
      AND input_tokens = 3
      AND output_tokens = 2
  ),
  1::bigint,
  'Provider attempt history survives membership removal'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.ai_usage
    WHERE job_id = current_setting('phase16.ai_job_membership_history')::uuid
      AND input_tokens = 3
      AND output_tokens = 2
  ),
  1::bigint,
  'AI usage history survives membership removal until its retention date'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.ai_storage_cleanup
    WHERE job_id = current_setting('phase16.ai_job_membership_history')::uuid
      AND storage_path LIKE '%/retention-test'
      AND retention_expires_at > pg_catalog.clock_timestamp()
  ),
  1::bigint,
  'Private uploads remain scheduled for deletion after membership removal'
);
SELECT extensions.is(
  public.ai_user_can_read_project(
    current_setting('phase12.org_b')::uuid,
    current_setting('phase12.project_b')::uuid,
    current_setting('phase12.member_a')::uuid
  ),
  false,
  'Removing organization membership revokes the creator project authorization'
);
SELECT extensions.is(
  (
    SELECT status || ':' || failure_code
    FROM public.ai_processing_attempts
    WHERE job_id = current_setting('phase16.ai_job_membership_revoked')::uuid
  ),
  'failed:authorization_revoked',
  'Removing a member marks their in-flight AI attempt failed before job cleanup'
);
SELECT extensions.ok(
  (
    SELECT retention_expires_at > pg_catalog.clock_timestamp()
    FROM public.ai_processing_attempts
    WHERE job_id = current_setting('phase16.ai_job_membership_revoked')::uuid
  ),
  'Authorization-revoked attempt history retains its configured expiration'
);
SELECT pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
SELECT pg_catalog.set_config(
  'request.jwt.claims', '{"role":"service_role"}', true
);
SET LOCAL ROLE service_role;
SELECT extensions.throws_ok(
  $$SELECT public.renew_ai_job_lease_from_edge(
    current_setting('phase16.ai_job_membership_revoked')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  '55000',
  'AI processing lease is no longer active',
  'A removed member cannot renew an in-flight job deleted with their membership'
);
SELECT extensions.throws_ok(
  $$SELECT public.complete_ai_job_from_edge(
    current_setting('phase16.ai_job_membership_revoked')::uuid,
    current_setting('phase12.member_a')::uuid,
    '{"summary":"test","answer":"test","tasks":[],"milestones":[],"workflows":[],"design_recommendations":[]}'::jsonb,
    'test-model', 1, 1
  )$$,
  '42501',
  'AI job cannot be completed by this service request',
  'A removed member cannot complete an in-flight job deleted with their membership'
);
SELECT extensions.lives_ok(
  $$SELECT public.claim_ai_job_from_edge(
    current_setting('phase16.ai_job_project_revoked')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'The project authorization revocation fixture can be claimed before revocation'
);
SELECT extensions.lives_ok(
  $$SELECT public.start_ai_job_attempt_from_edge(
    current_setting('phase16.ai_job_project_revoked')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  'The project authorization revocation fixture reserves a concurrency slot'
);
RESET ROLE;
UPDATE public.tasks
SET assignee_user_id = NULL
WHERE id = current_setting('phase12.task_a')::uuid;
DELETE FROM public.project_memberships
WHERE organization_id = current_setting('phase12.org_a')::uuid
  AND project_id = current_setting('phase12.project_a')::uuid
  AND user_id = current_setting('phase12.member_a')::uuid;
SELECT pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
SELECT pg_catalog.set_config(
  'request.jwt.claims', '{"role":"service_role"}', true
);
SET LOCAL ROLE service_role;
SELECT extensions.throws_ok(
  $$SELECT public.renew_ai_job_lease_from_edge(
    current_setting('phase16.ai_job_project_revoked')::uuid,
    current_setting('phase12.member_a')::uuid
  )$$,
  '42501',
  'AI_AUTHORIZATION_REVOKED',
  'A user without project access cannot renew the processing lease'
);
SELECT extensions.throws_ok(
  $$SELECT public.complete_ai_job_from_edge(
    current_setting('phase16.ai_job_project_revoked')::uuid,
    current_setting('phase12.member_a')::uuid,
    '{"summary":"test","answer":"test","tasks":[],"milestones":[],"workflows":[],"design_recommendations":[]}'::jsonb,
    'test-model', 1, 1
  )$$,
  '42501',
  'AI_AUTHORIZATION_REVOKED',
  'A user without project access cannot complete the job'
);
SELECT extensions.lives_ok(
  $$SELECT public.fail_ai_job_from_edge(
    current_setting('phase16.ai_job_project_revoked')::uuid,
    current_setting('phase12.member_a')::uuid,
    'authorization_revoked', NULL, NULL, NULL
  )$$,
  'The trusted processor can persist authorization-revoked failure without membership access'
);
SELECT extensions.is(
  (
    SELECT job.status || ':' || job.failure_code || ':' || attempt.status
    FROM public.ai_jobs AS job
    JOIN public.ai_processing_attempts AS attempt ON attempt.job_id = job.id
    WHERE job.id = current_setting('phase16.ai_job_project_revoked')::uuid
  ),
  'failed:authorization_revoked:failed',
  'Revoked project access becomes an explicit failure and releases the active slot'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.ai_jobs
    WHERE id = current_setting('phase16.ai_job_project_revoked')::uuid
      AND status = 'processing'
      AND processing_lease_expires_at > pg_catalog.clock_timestamp()
  ),
  0::bigint,
  'Authorization-revoked failure releases its concurrency slot'
);
RESET ROLE;
INSERT INTO public.project_memberships (
  organization_id, project_id, user_id, project_role
)
VALUES (
  current_setting('phase12.org_a')::uuid,
  current_setting('phase12.project_a')::uuid,
  current_setting('phase12.member_a')::uuid,
  'contributor'
);
DO $phase12_owner_transfer_claims$
DECLARE
  v_user_id text := current_setting('phase12.owner_a');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$phase12_owner_transfer_claims$;
SET LOCAL ROLE authenticated;
SELECT public.transfer_organization_ownership(
  current_setting('phase12.org_a')::uuid,
  current_setting('phase12.member_a')::uuid,
  'Phase 12 Workspace A'
);
SELECT extensions.ok(
  EXISTS (
    SELECT 1
    FROM public.organization_memberships AS membership
    JOIN public.organization_roles AS role
      ON role.organization_id = membership.organization_id
     AND role.id = membership.role_id
    WHERE membership.organization_id = current_setting('phase12.org_a')::uuid
      AND membership.user_id = current_setting('phase12.member_a')::uuid
      AND role.role_key = 'owner'
  ),
  'The confirmed Owner workflow transfers ownership'
);
SELECT extensions.ok(
  EXISTS (
    SELECT 1
    FROM public.organization_memberships AS membership
    JOIN public.organization_roles AS role
      ON role.organization_id = membership.organization_id
     AND role.id = membership.role_id
    WHERE membership.organization_id = current_setting('phase12.org_a')::uuid
      AND membership.user_id = current_setting('phase12.owner_a')::uuid
      AND role.role_key = 'admin'
  ),
  'The former Owner retains only the successor Admin role'
);
RESET ROLE;
SELECT extensions.is(
  (
    SELECT count(*) FROM public.organization_admin_audit
    WHERE organization_id = current_setting('phase12.org_a')::uuid
      AND action = 'ownership_transferred'
  ),
  1::bigint,
  'Ownership transfer is auditable'
);
RESET ROLE;
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.organizations AS organization
    LEFT JOIN public.organization_settings AS settings
      ON settings.organization_id = organization.id
    WHERE settings.organization_id IS NULL
  ),
  0::bigint,
  'Every organization has settings available for retention backfills'
);
SELECT extensions.ok(
  public.ai_job_result_is_valid(
    '{"summary":"s","answer":"a","tasks":[],"milestones":[],"workflows":[],"design_recommendations":[]}'::jsonb
  ),
  'SQL result validation accepts the Edge Function proposal shape'
);
SELECT extensions.ok(
  NOT public.ai_job_result_is_valid(
    '{"summary":"s","answer":"a","tasks":[],"milestones":[],"design_recommendations":[]}'::jsonb
  ),
  'SQL result validation rejects proposals missing workflows'
);
SELECT extensions.ok(
  NOT public.ai_job_result_is_valid(
    '{"summary":"s","answer":"a","tasks":[],"milestones":[],"workflows":[{"title":"w","description":"d","steps":[1]}],"design_recommendations":[]}'::jsonb
  ),
  'SQL result validation rejects workflow steps with non-string values'
);
SELECT extensions.ok(
  NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.ai_job_result_is_valid(jsonb)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'service_role',
    'public.ai_job_result_is_valid(jsonb)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.ai_user_can_read_project_for_ai_job(uuid,uuid,uuid)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'service_role',
    'public.ai_user_can_read_project_for_ai_job(uuid,uuid,uuid)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.fail_active_ai_jobs_on_membership_removal()',
    'EXECUTE'
  ),
  'Internal authorization and result-validation helpers are not client callable'
);

UPDATE public.ai_processing_attempts
SET retention_expires_at = pg_catalog.clock_timestamp() - interval '1 second'
WHERE job_id = current_setting('phase16.ai_job_membership_revoked')::uuid;
UPDATE public.ai_usage
SET retention_expires_at = pg_catalog.clock_timestamp() - interval '1 second'
WHERE job_id = current_setting('phase16.ai_job_membership_history')::uuid;
UPDATE public.ai_storage_cleanup
SET retention_expires_at = pg_catalog.clock_timestamp() - interval '1 second'
WHERE job_id = current_setting('phase16.ai_job_membership_history')::uuid;
SELECT pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
SELECT pg_catalog.set_config(
  'request.jwt.claims', '{"role":"service_role"}', true
);
SET LOCAL ROLE service_role;
SELECT extensions.lives_ok(
  $$SELECT public.delete_expired_ai_jobs()$$,
  'Retention cleanup deletes expired usage, attempt, and storage-history records'
);
RESET ROLE;
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.ai_processing_attempts
    WHERE job_id = current_setting('phase16.ai_job_membership_revoked')::uuid
  ),
  0::bigint,
  'Expired authorization-revoked attempts are removed at retention expiry'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.ai_usage
    WHERE job_id = current_setting('phase16.ai_job_membership_history')::uuid
  ),
  0::bigint,
  'Expired AI usage rows are removed at retention expiry'
);
SELECT extensions.is(
  (
    SELECT count(*)
    FROM public.ai_storage_cleanup
    WHERE job_id = current_setting('phase16.ai_job_membership_history')::uuid
  ),
  0::bigint,
  'Expired private-storage cleanup records are removed at retention expiry'
);

SELECT * FROM extensions.finish();
ROLLBACK;
