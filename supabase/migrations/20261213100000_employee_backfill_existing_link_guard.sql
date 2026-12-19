BEGIN;

-- Re-run the shared guarded backfill for records added since the earlier migration.
SELECT public.backfill_accepted_invitation_employee_links();

COMMIT;
