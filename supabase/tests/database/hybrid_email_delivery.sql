BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.no_plan();

DO $hybrid_email_user$
DECLARE
  v_user_id uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES (
    v_user_id, 'authenticated', 'authenticated',
    'hybrid-' || v_user_id::text || '@example.test', 'hashed-password',
    v_now, '{"provider":"email","providers":["email"]}'::jsonb,
    '{}'::jsonb, v_now, v_now
  );
  PERFORM set_config('hybrid_email.user_id', v_user_id::text, true);
END;
$hybrid_email_user$;

DO $hybrid_email_claims$
DECLARE
  v_user_id text := current_setting('hybrid_email.user_id');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$hybrid_email_claims$;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config(
  'hybrid_email.organization_id',
  public.create_organization(
    'Hybrid Email Test',
    'hybrid-email-' || pg_catalog.replace(gen_random_uuid()::text, '-', '')
  )::text,
  true
);
RESET ROLE;

SELECT extensions.ok(
  NOT pg_catalog.has_table_privilege(
    'authenticated', 'public.email_delivery_jobs', 'INSERT'
  )
  AND NOT pg_catalog.has_table_privilege(
    'authenticated', 'public.email_delivery_attempts', 'INSERT'
  )
  AND pg_catalog.has_any_column_privilege(
    'authenticated', 'public.email_delivery_jobs', 'SELECT'
  )
  AND NOT pg_catalog.has_table_privilege(
    'authenticated', 'public.email_delivery_jobs', 'UPDATE'
  ),
  'Recipients can read delivery state but cannot create or alter delivery records'
);
SELECT extensions.ok(
  pg_catalog.has_function_privilege(
    'service_role',
    'public.claim_email_delivery_jobs(uuid, integer)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.claim_email_delivery_jobs(uuid, integer)',
    'EXECUTE'
  )
  AND pg_catalog.has_function_privilege(
    'authenticated',
    'public.retry_email_delivery(uuid)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'anon',
    'public.retry_email_delivery(uuid)',
    'EXECUTE'
  ),
  'Only the server can claim jobs; authenticated recipients can request their own retry'
);

INSERT INTO public.notification_preferences (
  organization_id, user_id, event_type, email_enabled
)
VALUES (
  current_setting('hybrid_email.organization_id')::uuid,
  current_setting('hybrid_email.user_id')::uuid,
  'task_update',
  false
);

INSERT INTO public.notifications (
  organization_id, recipient_user_id, event_type, source_type,
  source_event_id, title, body, target_path
)
VALUES (
  current_setting('hybrid_email.organization_id')::uuid,
  current_setting('hybrid_email.user_id')::uuid,
  'task_update', 'task_activity', gen_random_uuid(),
  'Task updated', 'In-app fallback remains available.',
  '/app/tasks'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.notifications
   WHERE organization_id = current_setting('hybrid_email.organization_id')::uuid),
  1::bigint,
  'Business notifications remain in-app when email preferences are off'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.email_delivery_jobs
   WHERE organization_id = current_setting('hybrid_email.organization_id')::uuid),
  0::bigint,
  'No email job is created when the recipient has disabled email'
);

UPDATE public.notification_preferences
SET email_enabled = true
WHERE organization_id = current_setting('hybrid_email.organization_id')::uuid
  AND user_id = current_setting('hybrid_email.user_id')::uuid
  AND event_type = 'task_update';

INSERT INTO public.notifications (
  organization_id, recipient_user_id, event_type, source_type,
  source_event_id, title, body, target_path
)
VALUES (
  current_setting('hybrid_email.organization_id')::uuid,
  current_setting('hybrid_email.user_id')::uuid,
  'task_update', 'task_activity', gen_random_uuid(),
  'Task assigned', 'A task has changed.',
  '/app/tasks'
);
SELECT pg_catalog.set_config(
  'hybrid_email.job_id',
  (
    SELECT id::text
    FROM public.email_delivery_jobs
    WHERE organization_id = current_setting('hybrid_email.organization_id')::uuid
  ),
  true
);
SELECT extensions.is(
  (SELECT count(*) FROM public.email_delivery_jobs
   WHERE organization_id = current_setting('hybrid_email.organization_id')::uuid),
  1::bigint,
  'An eligible notification creates exactly one email job'
);

INSERT INTO public.notification_preferences (
  organization_id, user_id, event_type, in_app_enabled, email_enabled
)
VALUES (
  current_setting('hybrid_email.organization_id')::uuid,
  current_setting('hybrid_email.user_id')::uuid,
  'employee_event',
  false,
  true
);
SELECT pg_catalog.set_config(
  'hybrid_email.email_only_source_id',
  gen_random_uuid()::text,
  true
);
SELECT public.write_notification(
  current_setting('hybrid_email.organization_id')::uuid,
  current_setting('hybrid_email.user_id')::uuid,
  'employee_event',
  'employee_event',
  current_setting('hybrid_email.email_only_source_id')::uuid,
  'Employee updated',
  'An employee record changed.',
  '/app/employees'
);
SELECT extensions.is(
  (SELECT in_app_visible FROM public.notifications
   WHERE organization_id = current_setting('hybrid_email.organization_id')::uuid
     AND source_event_id =
       current_setting('hybrid_email.email_only_source_id')::uuid
     AND event_type = 'employee_event'),
  false,
  'Email-only preferences keep the notification out of the in-app inbox'
);
SELECT extensions.is(
  (SELECT count(*)
   FROM public.email_delivery_jobs AS job
   JOIN public.notifications AS notification
     ON notification.id = job.notification_id
   WHERE job.organization_id = current_setting('hybrid_email.organization_id')::uuid
     AND notification.source_event_id =
       current_setting('hybrid_email.email_only_source_id')::uuid
     AND notification.event_type = 'employee_event'),
  1::bigint,
  'Email-only preferences still enqueue the business notification'
);

UPDATE public.notification_preferences
SET email_enabled = false
WHERE organization_id = current_setting('hybrid_email.organization_id')::uuid
  AND user_id = current_setting('hybrid_email.user_id')::uuid
  AND event_type = 'task_update';
SELECT extensions.is(
  (SELECT status FROM public.email_delivery_jobs
   WHERE id = current_setting('hybrid_email.job_id')::uuid),
  'cancelled',
  'Disabling email cancels queued jobs without removing in-app notifications'
);

UPDATE public.notification_preferences
SET email_enabled = true
WHERE organization_id = current_setting('hybrid_email.organization_id')::uuid
  AND user_id = current_setting('hybrid_email.user_id')::uuid
  AND event_type = 'task_update';
UPDATE public.email_delivery_jobs
SET status = 'failed', attempt_count = 5
WHERE id = current_setting('hybrid_email.job_id')::uuid;

SET LOCAL ROLE authenticated;
SELECT extensions.lives_ok(
  $$SELECT public.retry_email_delivery(
      current_setting('hybrid_email.job_id')::uuid
    )$$,
  'A recipient can retry their own failed email when email preference is enabled'
);
SELECT extensions.is(
  (SELECT status FROM public.email_delivery_jobs
   WHERE id = current_setting('hybrid_email.job_id')::uuid),
  'queued',
  'Retry requeues the existing idempotent job'
);
SELECT extensions.lives_ok(
  $$UPDATE public.notifications
    SET dismissed_at = pg_catalog.now()
    WHERE id = (
      SELECT notification_id
      FROM public.email_delivery_jobs
      WHERE id = current_setting('hybrid_email.job_id')::uuid
    )$$,
  'A recipient can dismiss their in-app fallback'
);
RESET ROLE;

SELECT * FROM extensions.finish();
ROLLBACK;
