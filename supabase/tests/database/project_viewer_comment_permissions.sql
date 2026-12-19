BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.no_plan();

DO $create_users$
DECLARE
  v_owner uuid := gen_random_uuid();
  v_manager uuid := gen_random_uuid();
  v_viewer uuid := gen_random_uuid();
  v_contributor uuid := gen_random_uuid();
  v_unassigned uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  SELECT actor.user_id, 'authenticated', 'authenticated',
         actor.label || '-' || actor.user_id::text || '@viewer-comments.test',
         '', v_now, '{"provider":"email","providers":["email"]}'::jsonb,
         '{}'::jsonb, v_now, v_now
  FROM (
    VALUES
      (v_owner, 'owner'),
      (v_manager, 'manager'),
      (v_viewer, 'viewer'),
      (v_contributor, 'contributor'),
      (v_unassigned, 'unassigned')
  ) AS actor(user_id, label);

  PERFORM set_config('viewer_comments.owner', v_owner::text, true);
  PERFORM set_config('viewer_comments.manager', v_manager::text, true);
  PERFORM set_config('viewer_comments.viewer', v_viewer::text, true);
  PERFORM set_config('viewer_comments.contributor', v_contributor::text, true);
  PERFORM set_config('viewer_comments.unassigned', v_unassigned::text, true);
END;
$create_users$;

INSERT INTO public.profiles (user_id)
VALUES
  (current_setting('viewer_comments.manager')::uuid),
  (current_setting('viewer_comments.viewer')::uuid),
  (current_setting('viewer_comments.contributor')::uuid),
  (current_setting('viewer_comments.unassigned')::uuid)
ON CONFLICT (user_id) DO NOTHING;

DO $owner_claims$
DECLARE
  v_user_id text := current_setting('viewer_comments.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_claims$;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config(
  'viewer_comments.organization',
  public.create_organization(
    'Viewer comment permissions',
    'viewer-comments-' || pg_catalog.replace(gen_random_uuid()::text, '-', '')
  )::text,
  true
);
RESET ROLE;

INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('viewer_comments.organization')::uuid,
       member.user_id,
       role.id
FROM (
  VALUES
    (current_setting('viewer_comments.manager')::uuid, 'manager'),
    (current_setting('viewer_comments.viewer')::uuid, 'member'),
    (current_setting('viewer_comments.contributor')::uuid, 'member'),
    (current_setting('viewer_comments.unassigned')::uuid, 'member')
) AS member(user_id, role_key)
JOIN public.organization_roles AS role
  ON role.organization_id = current_setting('viewer_comments.organization')::uuid
 AND role.role_key = member.role_key;

WITH first_project AS (
  INSERT INTO public.projects (organization_id, name)
  VALUES (
    current_setting('viewer_comments.organization')::uuid,
    'Viewer comments project'
  )
  RETURNING id
)
SELECT pg_catalog.set_config(
  'viewer_comments.project', first_project.id::text, true
)
FROM first_project;

WITH second_project AS (
  INSERT INTO public.projects (organization_id, name)
  VALUES (
    current_setting('viewer_comments.organization')::uuid,
    'Viewer comments isolated project'
  )
  RETURNING id
)
SELECT pg_catalog.set_config(
  'viewer_comments.other_project', second_project.id::text, true
)
FROM second_project;

INSERT INTO public.project_memberships (
  organization_id, project_id, user_id, project_role
)
VALUES
  (
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.project')::uuid,
    current_setting('viewer_comments.owner')::uuid,
    'owner'
  ),
  (
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.project')::uuid,
    current_setting('viewer_comments.manager')::uuid,
    'manager'
  ),
  (
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.project')::uuid,
    current_setting('viewer_comments.viewer')::uuid,
    'viewer'
  ),
  (
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.project')::uuid,
    current_setting('viewer_comments.contributor')::uuid,
    'contributor'
  ),
  (
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.other_project')::uuid,
    current_setting('viewer_comments.owner')::uuid,
    'contributor'
  ),
  (
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.other_project')::uuid,
    current_setting('viewer_comments.manager')::uuid,
    'contributor'
  ),
  (
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.other_project')::uuid,
    current_setting('viewer_comments.viewer')::uuid,
    'viewer'
  );

WITH first_task AS (
  INSERT INTO public.tasks (
    organization_id, project_id, assignee_user_id, title
  )
  VALUES (
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.project')::uuid,
    current_setting('viewer_comments.viewer')::uuid,
    'Viewer assigned task'
  )
  RETURNING id
)
SELECT pg_catalog.set_config(
  'viewer_comments.task', first_task.id::text, true
)
FROM first_task;

WITH second_task AS (
  INSERT INTO public.tasks (organization_id, project_id, title)
  VALUES (
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.other_project')::uuid,
    'Isolated project task'
  )
  RETURNING id
)
SELECT pg_catalog.set_config(
  'viewer_comments.other_task', second_task.id::text, true
)
FROM second_task;

INSERT INTO public.task_comments (
  organization_id, project_id, task_id, user_id, body
)
VALUES (
  current_setting('viewer_comments.organization')::uuid,
  current_setting('viewer_comments.project')::uuid,
  current_setting('viewer_comments.task')::uuid,
  current_setting('viewer_comments.contributor')::uuid,
  'A different member''s comment'
);

DO $viewer_claims$
DECLARE
  v_user_id text := current_setting('viewer_comments.viewer');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$viewer_claims$;
SET LOCAL ROLE authenticated;

SELECT extensions.is(
  public.can_comment_on_project(
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.project')::uuid
  ),
  false,
  'Viewer comment access is disabled by default'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.task_comments (
      organization_id, project_id, task_id, user_id, body
    )
    VALUES (
      current_setting('viewer_comments.organization')::uuid,
      current_setting('viewer_comments.project')::uuid,
      current_setting('viewer_comments.task')::uuid,
      current_setting('viewer_comments.viewer')::uuid,
      'Denied before project permission is enabled'
    )$$,
  '42501'::char(5),
  NULL::text,
  'A Viewer cannot comment until the project permission is enabled'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.task_comments (
      organization_id, project_id, task_id, user_id, body
    )
    VALUES (
      current_setting('viewer_comments.organization')::uuid,
      current_setting('viewer_comments.other_project')::uuid,
      current_setting('viewer_comments.other_task')::uuid,
      current_setting('viewer_comments.viewer')::uuid,
      'Denied in another project'
    )$$,
  '42501'::char(5),
  NULL::text,
  'Viewer comment access does not cross projects'
);
RESET ROLE;

DO $manager_claims$
DECLARE
  v_user_id text := current_setting('viewer_comments.manager');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$manager_claims$;
SET LOCAL ROLE authenticated;
SELECT public.set_project_member_comment_permission(
  current_setting('viewer_comments.organization')::uuid,
  current_setting('viewer_comments.project')::uuid,
  current_setting('viewer_comments.viewer')::uuid,
  true
);
SELECT public.set_project_member_comment_permission(
  current_setting('viewer_comments.organization')::uuid,
  current_setting('viewer_comments.project')::uuid,
  current_setting('viewer_comments.viewer')::uuid,
  false
);
SELECT public.set_project_member_comment_permission(
  current_setting('viewer_comments.organization')::uuid,
  current_setting('viewer_comments.project')::uuid,
  current_setting('viewer_comments.viewer')::uuid,
  true
);
SELECT extensions.throws_ok(
  $$SELECT public.set_project_member_comment_permission(
      current_setting('viewer_comments.organization')::uuid,
      current_setting('viewer_comments.other_project')::uuid,
      current_setting('viewer_comments.viewer')::uuid,
      true
    )$$,
  '42501'::char(5),
  'Only a project Owner or Manager can change Viewer comment access',
  'A project Manager cannot change Viewer access in a different project'
);
RESET ROLE;

DO $contributor_claims$
DECLARE
  v_user_id text := current_setting('viewer_comments.contributor');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$contributor_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.set_project_member_comment_permission(
      current_setting('viewer_comments.organization')::uuid,
      current_setting('viewer_comments.project')::uuid,
      current_setting('viewer_comments.viewer')::uuid,
      false
    )$$,
  '42501'::char(5),
  'Only a project Owner or Manager can change Viewer comment access',
  'A project Contributor cannot change Viewer comment access'
);
RESET ROLE;

DO $owner_claims_again$
DECLARE
  v_user_id text := current_setting('viewer_comments.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_claims_again$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.set_project_member_comment_permission(
      current_setting('viewer_comments.organization')::uuid,
      current_setting('viewer_comments.other_project')::uuid,
      current_setting('viewer_comments.viewer')::uuid,
      true
    )$$,
  '42501'::char(5),
  'Only a project Owner or Manager can change Viewer comment access',
  'Organization Owner status alone cannot grant project Viewer comments'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.project_memberships (
      organization_id, project_id, user_id, project_role, can_comment
    )
    VALUES (
      current_setting('viewer_comments.organization')::uuid,
      current_setting('viewer_comments.project')::uuid,
      current_setting('viewer_comments.unassigned')::uuid,
      'viewer',
      true
    )$$,
  '42501'::char(5),
  NULL::text,
  'Clients cannot set Viewer comment permission during membership insertion'
);
SELECT extensions.throws_ok(
  $$UPDATE public.project_memberships
    SET can_comment = true
    WHERE organization_id = current_setting('viewer_comments.organization')::uuid
      AND project_id = current_setting('viewer_comments.project')::uuid
      AND user_id = current_setting('viewer_comments.viewer')::uuid$$,
  '42501'::char(5),
  NULL::text,
  'Clients cannot update the comment permission column directly'
);
SELECT public.set_project_member_comment_permission(
  current_setting('viewer_comments.organization')::uuid,
  current_setting('viewer_comments.project')::uuid,
  current_setting('viewer_comments.viewer')::uuid,
  false
);
SELECT public.set_project_member_comment_permission(
  current_setting('viewer_comments.organization')::uuid,
  current_setting('viewer_comments.project')::uuid,
  current_setting('viewer_comments.viewer')::uuid,
  true
);
RESET ROLE;

DO $viewer_claims_again$
DECLARE
  v_user_id text := current_setting('viewer_comments.viewer');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$viewer_claims_again$;
SET LOCAL ROLE authenticated;
SELECT extensions.ok(
  public.can_comment_on_project(
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.project')::uuid
  )
  AND NOT public.can_comment_on_project(
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.other_project')::uuid
  ),
  'The project Owner and Manager grants are scoped to one project'
);

WITH inserted_comment AS (
  INSERT INTO public.task_comments (
    organization_id, project_id, task_id, user_id, body
  )
  VALUES (
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.project')::uuid,
    current_setting('viewer_comments.task')::uuid,
    current_setting('viewer_comments.viewer')::uuid,
    'Viewer comment'
  )
  RETURNING id
)
SELECT pg_catalog.set_config(
  'viewer_comments.own_comment', inserted_comment.id::text, true
)
FROM inserted_comment;

WITH updated_comment AS (
  UPDATE public.task_comments
  SET body = 'Viewer edited their comment'
  WHERE id = current_setting('viewer_comments.own_comment')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated_comment),
  1::bigint,
  'A Viewer with project permission can edit their own comment'
);
WITH updated_comment AS (
  UPDATE public.task_comments
  SET body = 'Unauthorized edit'
  WHERE id = (
    SELECT comment.id
    FROM public.task_comments AS comment
    WHERE comment.task_id = current_setting('viewer_comments.task')::uuid
      AND comment.user_id = current_setting('viewer_comments.contributor')::uuid
  )
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated_comment),
  0::bigint,
  'A Viewer cannot edit another member''s comment'
);
WITH deleted_comment AS (
  DELETE FROM public.task_comments
  WHERE id = (
    SELECT comment.id
    FROM public.task_comments AS comment
    WHERE comment.task_id = current_setting('viewer_comments.task')::uuid
      AND comment.user_id = current_setting('viewer_comments.contributor')::uuid
  )
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted_comment),
  0::bigint,
  'A Viewer cannot delete another member''s comment'
);
WITH deleted_comment AS (
  DELETE FROM public.task_comments
  WHERE id = current_setting('viewer_comments.own_comment')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM deleted_comment),
  1::bigint,
  'A Viewer with project permission can delete their own comment'
);
WITH updated_task AS (
  UPDATE public.tasks
  SET status = 'done'
  WHERE id = current_setting('viewer_comments.task')::uuid
  RETURNING id
)
SELECT extensions.is(
  (SELECT pg_catalog.count(*) FROM updated_task),
  0::bigint,
  'Viewer comment access does not grant task editing'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.tasks (organization_id, project_id, title)
    VALUES (
      current_setting('viewer_comments.organization')::uuid,
      current_setting('viewer_comments.project')::uuid,
      'Viewer-created task'
    )$$,
  '42501'::char(5),
  NULL::text,
  'Viewer comment access does not grant task creation'
);
SELECT extensions.is(
  public.can_upload_task_attachment(
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.project')::uuid,
    current_setting('viewer_comments.task')::uuid
  ),
  false,
  'Viewer comment access does not grant task attachment uploads'
);
SELECT extensions.throws_ok(
  $$INSERT INTO storage.objects (
      bucket_id, name, owner, owner_id, metadata
    )
    VALUES (
      'task-attachments',
      pg_catalog.format(
        '%s/%s/%s',
        current_setting('viewer_comments.organization'),
        current_setting('viewer_comments.task'),
        gen_random_uuid()::text
      ),
      current_setting('viewer_comments.viewer')::uuid,
      current_setting('viewer_comments.viewer'),
      pg_catalog.jsonb_build_object('size', '24', 'mimetype', 'application/pdf')
    )$$,
  '42501'::char(5),
  NULL::text,
  'Viewer comment access does not grant Storage upload access'
);
RESET ROLE;

DO $owner_role_reset_claims$
DECLARE
  v_user_id text := current_setting('viewer_comments.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_role_reset_claims$;
SET LOCAL ROLE authenticated;
UPDATE public.project_memberships
SET project_role = 'contributor'
WHERE organization_id = current_setting('viewer_comments.organization')::uuid
  AND project_id = current_setting('viewer_comments.project')::uuid
  AND user_id = current_setting('viewer_comments.viewer')::uuid;
UPDATE public.project_memberships
SET project_role = 'viewer'
WHERE organization_id = current_setting('viewer_comments.organization')::uuid
  AND project_id = current_setting('viewer_comments.project')::uuid
  AND user_id = current_setting('viewer_comments.viewer')::uuid;
RESET ROLE;

DO $viewer_final_claims$
DECLARE
  v_user_id text := current_setting('viewer_comments.viewer');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$viewer_final_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.ok(
  NOT public.can_comment_on_project(
    current_setting('viewer_comments.organization')::uuid,
    current_setting('viewer_comments.project')::uuid
  )
  AND NOT (
    SELECT membership.can_comment
    FROM public.project_memberships AS membership
    WHERE membership.organization_id =
        current_setting('viewer_comments.organization')::uuid
      AND membership.project_id =
        current_setting('viewer_comments.project')::uuid
      AND membership.user_id = current_setting('viewer_comments.viewer')::uuid
  ),
  'Changing the Viewer role away and back does not restore comment access'
);

SELECT * FROM extensions.finish();
ROLLBACK;
