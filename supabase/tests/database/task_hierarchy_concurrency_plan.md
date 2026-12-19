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

## Task dependency concurrency test

The dependency trigger serializes validation by incrementing the project's
private `task_dependency_project_locks.lock_version` row before checking graph
reachability. This row update is transactional: concurrent inserts for one
project must wait for one another. Under `READ COMMITTED`, the second check
sees the first committed edge and rejects an opposing edge with SQLSTATE
`23514`. Under `REPEATABLE READ` or `SERIALIZABLE`, a transaction with a stale
snapshot must instead abort with SQLSTATE `40001` when it attempts to update
the changed lock row. Either outcome must prevent both edges from committing.

The pgTAP file covers self, direct, and indirect cycles sequentially. Use two
independent local database sessions to verify the concurrent case:

1. Prepare and commit two root tasks in a disposable local project, and record
   the exact organization, project, owner, and task IDs. Both sessions must
   use the same authenticated project Owner claims and a `30s` lock timeout.
2. In Session A, begin a `READ COMMITTED` transaction and insert
   `task_a -> task_b` into `public.task_dependencies`. Leave the transaction
   open.
3. In Session B, begin a `READ COMMITTED` transaction and insert the opposing
   edge `task_b -> task_a`. Confirm it waits on the project lock row.
4. Commit Session A. Session B must fail with SQLSTATE `23514`; roll back its
   transaction and confirm exactly one edge committed.
5. Repeat with fresh tasks and reverse the session order.
6. Repeat once with Session B at `REPEATABLE READ`, establishing its snapshot
   before Session A commits. The second insert must fail with SQLSTATE `40001`
   (serialization failure), not commit a cycle.
7. Query the graph recursively as the local database owner and verify no cycle
   exists. Clean up only the exact disposable organization and user IDs recorded
   for this test.

Do not run this procedure against a linked or production database. A lock
timeout, deadlock, unexpected SQLSTATE, or both edges committing is a failure.

## Execution record

The task-dependency races were executed against the local PostgreSQL 17.12
instance with two independent `psql` sessions per race. Both sessions used
authenticated project Owner claims. In both `READ COMMITTED` directions, the
competing session was observed waiting on a database lock; after the first
transaction committed, the opposing edge failed with SQLSTATE `23514` and
exactly one edge remained. With a stale `REPEATABLE READ` snapshot, the
opposing insert failed with SQLSTATE `40001`. A recursive graph query found no
committed cycle, and the exact temporary organization and auth user were
removed. This verifies the concurrent dependency check locally, not the
separate parent-task hierarchy race described above.
