# Task hierarchy concurrency test plan

## Purpose

Validate that concurrent parent changes cannot create an indirect task cycle. The pgTAP suite checks cycle rejection sequentially, but a single transaction cannot create the competing snapshots and lock wait needed to exercise this race.

## Preconditions

- Use only a disposable local Supabase database with the reviewed migration applied.
- Do not use the remote Supabase project.
- Run two independent PostgreSQL sessions at `READ COMMITTED`.
- Use a unique test user, organization, project, and two root tasks. Both sessions use that user's authenticated JWT claims.
- Create and commit fixtures before opening the two race transactions. The owner must be a member of the project and have `tasks:manage`.

Fixture setup should use the existing `create_organization` RPC for onboarding, then create one project, add the owner to `project_memberships`, and create two root tasks (`task_a` and `task_b`). Record their generated IDs for both sessions. Keep fixture setup and cleanup separate from the race transactions.

## Concurrent cycle attempt

1. In Session A, start a transaction and set the test owner's claims. Use the same setup in Session B:

   ```sql
   BEGIN ISOLATION LEVEL READ COMMITTED;
   SET LOCAL ROLE authenticated;
   SELECT set_config('request.jwt.claim.sub', '<owner_uuid>', true);
   SELECT set_config(
     'request.jwt.claims',
     jsonb_build_object('sub', '<owner_uuid>', 'role', 'authenticated')::text,
     true
   );
   SET LOCAL lock_timeout = '30s';
   ```

   In Session A, then run:

   ```sql
   UPDATE public.tasks
   SET parent_task_id = '<task_b_uuid>'
   WHERE id = '<task_a_uuid>';
   ```

   Leave Session A's transaction open so it retains the project-row lock acquired by `validate_task_parent`.

2. In Session B, run the competing update while Session A is still open:

   ```sql
   UPDATE public.tasks
   SET parent_task_id = '<task_a_uuid>'
   WHERE id = '<task_b_uuid>';
   ```

   Confirm Session B waits for the project lock rather than timing out. As the local database owner, `pg_stat_activity` can be used to confirm Session B is waiting on a lock.

3. Commit Session A while Session B is waiting. Capture Session B's result and SQLSTATE. Roll back Session B if it errors.

4. Repeat with the task directions reversed, using fresh root-task fixtures.

Each session must set both `request.jwt.claim.sub` and `request.jwt.claims`, and run the updates as `authenticated`; do not test only as the database owner.

## Expected outcome

For each race, exactly one parent update commits and the competing update is rejected with SQLSTATE `23514` for a detected cycle. A lock timeout, deadlock, unexpected SQLSTATE, or both updates committing is a test failure requiring investigation.

After each race, inspect the committed parent links and run a recursive ancestor walk to confirm there is no cycle. Also confirm one of the two tasks remains a root.

## Cleanup

After recording results, remove the test organization as the local database owner; its dependent application rows should cascade. Then remove only the dedicated test auth user. Delete the organization before its creator user because `organizations.created_by` is `ON DELETE RESTRICT`. Verify the cleanup targets by their recorded test UUIDs; do not use broad deletes.

This plan is not part of the one-transaction pgTAP file and has not been executed.
