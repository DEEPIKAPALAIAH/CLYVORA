-- Derive comment authorship from the authenticated request, never from a client claim.
BEGIN;

ALTER TABLE public.task_comments
  ALTER COLUMN user_id SET DEFAULT auth.uid();

COMMIT;
