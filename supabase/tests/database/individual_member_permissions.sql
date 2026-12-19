BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.no_plan();

DO $create_users$
DECLARE
  v_owner uuid := gen_random_uuid();
  v_admin uuid := gen_random_uuid();
  v_member uuid := gen_random_uuid();
  v_teammate uuid := gen_random_uuid();
  v_foreign_member uuid := gen_random_uuid();
  v_late_member uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES
    (v_owner, 'authenticated', 'authenticated',
      'permission-owner-' || v_owner::text || '@example.test', '',
      v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_admin, 'authenticated', 'authenticated',
      'permission-admin-' || v_admin::text || '@example.test', '',
      v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_member, 'authenticated', 'authenticated',
      'permission-member-' || v_member::text || '@example.test', '',
      v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_teammate, 'authenticated', 'authenticated',
      'permission-teammate-' || v_teammate::text || '@example.test', '',
      v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_foreign_member, 'authenticated', 'authenticated',
      'permission-foreign-' || v_foreign_member::text || '@example.test', '',
      v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_late_member, 'authenticated', 'authenticated',
      'permission-late-' || v_late_member::text || '@example.test', '',
      v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);

  PERFORM set_config('member_permissions.owner', v_owner::text, true);
  PERFORM set_config('member_permissions.admin', v_admin::text, true);
  PERFORM set_config('member_permissions.member', v_member::text, true);
  PERFORM set_config('member_permissions.teammate', v_teammate::text, true);
  PERFORM set_config('member_permissions.foreign_member', v_foreign_member::text, true);
  PERFORM set_config('member_permissions.late_member', v_late_member::text, true);
END;
$create_users$;

DO $owner_claims$
DECLARE
  v_user_id text := current_setting('member_permissions.owner');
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
  'member_permissions.org_a',
  public.create_organization(
    'Individual permissions A',
    'member-permissions-a-' || pg_catalog.replace(gen_random_uuid()::text, '-', '')
  )::text,
  true
);
SELECT pg_catalog.set_config(
  'member_permissions.org_b',
  public.create_organization(
    'Individual permissions B',
    'member-permissions-b-' || pg_catalog.replace(gen_random_uuid()::text, '-', '')
  )::text,
  true
);
RESET ROLE;

SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.role_permissions AS permission
    JOIN public.organization_roles AS organization_role
      ON organization_role.organization_id = permission.organization_id
     AND organization_role.id = permission.role_id
    WHERE permission.organization_id = current_setting('member_permissions.org_a')::uuid
      AND organization_role.role_key = 'manager'
  ),
  13::bigint,
  'Manager retains the established scoped role defaults'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.role_permissions AS permission
    JOIN public.organization_roles AS organization_role
      ON organization_role.organization_id = permission.organization_id
     AND organization_role.id = permission.role_id
    WHERE permission.organization_id = current_setting('member_permissions.org_a')::uuid
      AND organization_role.role_key = 'admin'
  ),
  0::bigint,
  'Admin has no default role permissions'
);
SELECT extensions.ok(
  EXISTS (
    SELECT 1
    FROM public.role_permissions AS permission
    JOIN public.organization_roles AS organization_role
      ON organization_role.organization_id = permission.organization_id
     AND organization_role.id = permission.role_id
    WHERE permission.organization_id = current_setting('member_permissions.org_a')::uuid
      AND organization_role.role_key = 'manager'
      AND permission.permission_key = 'leave:manage_assigned'
  ),
  'Manager retains assigned leave-review as a role default'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.role_permissions AS permission
    JOIN public.organization_roles AS organization_role
      ON organization_role.organization_id = permission.organization_id
     AND organization_role.id = permission.role_id
    WHERE permission.organization_id = current_setting('member_permissions.org_a')::uuid
      AND organization_role.role_key = 'member'
  ),
  4::bigint,
  'Employee inherits only the selected basic read and assigned-task defaults'
);

INSERT INTO public.profiles (user_id)
VALUES
  (current_setting('member_permissions.admin')::uuid),
  (current_setting('member_permissions.member')::uuid),
  (current_setting('member_permissions.teammate')::uuid),
  (current_setting('member_permissions.foreign_member')::uuid);

INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('member_permissions.org_a')::uuid, target.user_id, role.id
FROM (
  VALUES
    (current_setting('member_permissions.admin')::uuid, 'admin'),
    (current_setting('member_permissions.member')::uuid, 'member'),
    (current_setting('member_permissions.teammate')::uuid, 'member')
) AS target(user_id, role_key)
JOIN public.organization_roles AS role
  ON role.organization_id = current_setting('member_permissions.org_a')::uuid
 AND role.role_key = target.role_key;

INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('member_permissions.org_b')::uuid,
       current_setting('member_permissions.foreign_member')::uuid,
       role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('member_permissions.org_b')::uuid
  AND role.role_key = 'member';

SELECT extensions.ok(
  NOT public.organization_user_has_permission(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.admin')::uuid,
    'projects:manage'
  )
  AND NOT public.organization_user_has_permission(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.admin')::uuid,
    'tasks:read'
  )
  AND NOT public.organization_user_has_permission(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.admin')::uuid,
    'memberships:manage'
  ),
  'Admin defaults grant no project, task-read, or membership-management permissions'
);

INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
SELECT role.organization_id, role.id, 'monitoring:manage'
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('member_permissions.org_a')::uuid
  AND role.role_key = 'member';
SELECT public.migrate_legacy_role_permissions_to_member_overrides();

SELECT extensions.ok(
  public.organization_user_has_permission(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.member')::uuid,
    'monitoring:manage'
  )
  AND public.organization_user_has_permission(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.teammate')::uuid,
    'monitoring:manage'
  ),
  'Legacy non-default role grants are preserved for existing members individually'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.role_permissions AS permission
    JOIN public.organization_roles AS role
      ON role.organization_id = permission.organization_id
     AND role.id = permission.role_id
    WHERE permission.organization_id = current_setting('member_permissions.org_a')::uuid
      AND role.role_key = 'member'
      AND permission.permission_key = 'monitoring:manage'
  ),
  0::bigint,
  'The migrated non-default grant no longer remains role-wide'
);

INSERT INTO public.profiles (user_id)
VALUES (current_setting('member_permissions.late_member')::uuid);
INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT current_setting('member_permissions.org_a')::uuid,
       current_setting('member_permissions.late_member')::uuid,
       role.id
FROM public.organization_roles AS role
WHERE role.organization_id = current_setting('member_permissions.org_a')::uuid
  AND role.role_key = 'member';

SELECT extensions.ok(
  NOT public.organization_user_has_permission(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.late_member')::uuid,
    'monitoring:manage'
  ),
  'A new member does not inherit a migrated non-default role grant'
);

WITH inserted_project AS (
  INSERT INTO public.projects (organization_id, name)
  VALUES (
    current_setting('member_permissions.org_a')::uuid,
    'Individual permission AI test'
  )
  RETURNING id
)
SELECT pg_catalog.set_config(
  'member_permissions.project', inserted_project.id::text, true
)
FROM inserted_project;
INSERT INTO public.project_memberships (
  organization_id, project_id, user_id, project_role
)
VALUES (
  current_setting('member_permissions.org_a')::uuid,
  current_setting('member_permissions.project')::uuid,
  current_setting('member_permissions.member')::uuid,
  'contributor'
);

SET LOCAL ROLE authenticated;
SELECT public.set_organization_member_permission(
  current_setting('member_permissions.org_a')::uuid,
  current_setting('member_permissions.member')::uuid,
  'employees:manage',
  'grant'
);
SELECT public.set_organization_member_permission(
  current_setting('member_permissions.org_a')::uuid,
  current_setting('member_permissions.member')::uuid,
  'projects:read',
  'deny'
);
SELECT public.set_organization_member_permission(
  current_setting('member_permissions.org_a')::uuid,
  current_setting('member_permissions.teammate')::uuid,
  'tasks:manage',
  'grant'
);
SELECT public.set_organization_member_permission(
  current_setting('member_permissions.org_a')::uuid,
  current_setting('member_permissions.teammate')::uuid,
  'projects:manage',
  'grant'
);
SELECT public.set_organization_member_permission(
  current_setting('member_permissions.org_a')::uuid,
  current_setting('member_permissions.admin')::uuid,
  'projects:read',
  'grant'
);
SELECT public.set_organization_member_permission(
  current_setting('member_permissions.org_b')::uuid,
  current_setting('member_permissions.foreign_member')::uuid,
  'projects:manage',
  'grant'
);
RESET ROLE;

SELECT extensions.ok(
  public.organization_user_has_permission(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.admin')::uuid,
    'projects:read'
  )
  AND NOT public.organization_user_has_permission(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.admin')::uuid,
    'projects:manage'
  )
  AND NOT public.organization_user_has_permission(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.admin')::uuid,
    'memberships:manage'
  ),
  'An explicit Admin grant adds only the selected individual permission'
);

SELECT extensions.is(
  public.ai_user_can_read_project(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.project')::uuid,
    current_setting('member_permissions.member')::uuid
  ),
  false,
  'AI project authorization honors an individual denial'
);
SELECT extensions.is(
  public.ai_user_can_read_project_for_ai_job(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.project')::uuid,
    current_setting('member_permissions.member')::uuid
  ),
  false,
  'AI job rechecks honor an individual denial'
);
SELECT extensions.ok(
  public.ai_user_can_read_project(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.project')::uuid,
    current_setting('member_permissions.teammate')::uuid
  )
  AND public.ai_user_can_read_project_for_ai_job(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.project')::uuid,
    current_setting('member_permissions.teammate')::uuid
  ),
  'AI and AI job rechecks honor an individual project-management grant'
);

SELECT extensions.ok(
  public.has_organization_permission(
    current_setting('member_permissions.org_a')::uuid, 'memberships:manage'
  ),
  'Owner retains membership-management authority'
);
SELECT extensions.ok(
  public.has_organization_permission(
    current_setting('member_permissions.org_a')::uuid, 'organization:manage'
  ),
  'Owner permissions remain implicit'
);
SELECT extensions.ok(
  NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.organization_user_has_permission(uuid, uuid, text)',
    'EXECUTE'
  )
  AND NOT pg_catalog.has_function_privilege(
    'authenticated',
    'public.migrate_legacy_role_permissions_to_member_overrides()',
    'EXECUTE'
  ),
  'Internal permission helpers are not executable by clients'
);
SELECT extensions.is(
  pg_catalog.to_regprocedure(
    'public.set_organization_role_permission(uuid, text, text, boolean)'
  )::text,
  NULL::text,
  'The role-wide permission RPC has been removed'
);

DO $member_claims$
DECLARE
  v_user_id text := current_setting('member_permissions.member');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$member_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.ok(
  public.has_organization_permission(
    current_setting('member_permissions.org_a')::uuid, 'employees:manage'
  ),
  'A member-level grant adds a permission absent from the role default'
);
SELECT extensions.ok(
  NOT public.has_organization_permission(
    current_setting('member_permissions.org_a')::uuid, 'projects:read'
  ),
  'An individual denial overrides an allowed role default'
);
SELECT extensions.ok(
  NOT public.has_organization_permission(
    current_setting('member_permissions.org_a')::uuid, 'memberships:manage'
  ),
  'Membership management remains Owner-only'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.organization_member_permission_overrides
    WHERE organization_id = current_setting('member_permissions.org_a')::uuid
      AND user_id = current_setting('member_permissions.member')::uuid
  ),
  3::bigint,
  'A member can read only their own permission overrides'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.organization_member_permission_overrides
    WHERE organization_id = current_setting('member_permissions.org_a')::uuid
      AND user_id = current_setting('member_permissions.teammate')::uuid
  ),
  0::bigint,
  'A member cannot read another member''s permission overrides'
);
SELECT extensions.is(
  (
    SELECT pg_catalog.count(*)
    FROM public.organization_member_permission_overrides
    WHERE organization_id = current_setting('member_permissions.org_b')::uuid
  ),
  0::bigint,
  'A member cannot read overrides from another organization'
);
SELECT extensions.throws_ok(
  $$SELECT public.set_organization_member_permission(
      current_setting('member_permissions.org_a')::uuid,
      current_setting('member_permissions.teammate')::uuid,
      'projects:manage',
      'grant'
    )$$,
  '42501'::char(5),
  'Only an Owner can change individual member permissions',
  'A non-Owner cannot grant another member a permission'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.organization_member_permission_overrides (
      organization_id, user_id, permission_key, effect
    )
    VALUES (
      current_setting('member_permissions.org_a')::uuid,
      current_setting('member_permissions.member')::uuid,
      'projects:manage',
      'grant'
    )$$,
  '42501'::char(5),
  NULL::text,
  'Members cannot write permission overrides directly'
);
SELECT extensions.throws_ok(
  $$UPDATE public.organization_member_permission_overrides
    SET effect = 'grant'
    WHERE organization_id = current_setting('member_permissions.org_a')::uuid
      AND user_id = current_setting('member_permissions.member')::uuid
      AND permission_key = 'projects:read'$$,
  '42501'::char(5),
  NULL::text,
  'Members cannot update permission overrides directly'
);
SELECT extensions.throws_ok(
  $$DELETE FROM public.organization_member_permission_overrides
    WHERE organization_id = current_setting('member_permissions.org_a')::uuid
      AND user_id = current_setting('member_permissions.member')::uuid
      AND permission_key = 'projects:read'$$,
  '42501'::char(5),
  NULL::text,
  'Members cannot delete permission overrides directly'
);
RESET ROLE;

DO $owner_reset_claims$
DECLARE
  v_user_id text := current_setting('member_permissions.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_reset_claims$;
SET LOCAL ROLE authenticated;
SELECT public.set_organization_member_permission(
  current_setting('member_permissions.org_a')::uuid,
  current_setting('member_permissions.member')::uuid,
  'projects:read',
  'default'
);
SELECT public.set_organization_member_permission(
  current_setting('member_permissions.org_a')::uuid,
  current_setting('member_permissions.member')::uuid,
  'employees:manage',
  'default'
);
SELECT public.set_organization_member_permission(
  current_setting('member_permissions.org_a')::uuid,
  current_setting('member_permissions.admin')::uuid,
  'projects:read',
  'default'
);
RESET ROLE;

DO $member_rechecks$
DECLARE
  v_user_id text := current_setting('member_permissions.member');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$member_rechecks$;
SELECT extensions.ok(
  public.has_organization_permission(
    current_setting('member_permissions.org_a')::uuid, 'projects:read'
  ),
  'Resetting a denial restores the role default'
);
SELECT extensions.ok(
  NOT public.has_organization_permission(
    current_setting('member_permissions.org_a')::uuid, 'employees:manage'
  ),
  'Resetting a grant removes the individual permission'
);
SELECT extensions.ok(
  NOT public.organization_user_has_permission(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.admin')::uuid,
    'projects:read'
  ),
  'Resetting an Admin override restores the no-default-permissions design'
);
SELECT extensions.ok(
  public.ai_user_can_read_project(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.project')::uuid,
    current_setting('member_permissions.member')::uuid
  )
  AND public.ai_user_can_read_project_for_ai_job(
    current_setting('member_permissions.org_a')::uuid,
    current_setting('member_permissions.project')::uuid,
    current_setting('member_permissions.member')::uuid
  ),
  'AI authorization returns to role-default access after resetting the denial'
);

DO $owner_denial_claims$
DECLARE
  v_user_id text := current_setting('member_permissions.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('sub', v_user_id, 'role', 'authenticated')::text,
    true
  );
END;
$owner_denial_claims$;
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.set_organization_member_permission(
      current_setting('member_permissions.org_a')::uuid,
      current_setting('member_permissions.member')::uuid,
      'memberships:manage',
      'grant'
    )$$,
  '42501'::char(5),
  'The requested permission cannot be delegated',
  'Membership management cannot be delegated'
);
SELECT extensions.throws_ok(
  $$SELECT public.set_organization_member_permission(
      current_setting('member_permissions.org_a')::uuid,
      current_setting('member_permissions.owner')::uuid,
      'projects:manage',
      'grant'
    )$$,
  '42501'::char(5),
  'An Owner cannot change their own individual permissions',
  'An Owner cannot change their own permissions'
);
SELECT extensions.throws_ok(
  $$SELECT public.set_organization_member_permission(
      current_setting('member_permissions.org_a')::uuid,
      current_setting('member_permissions.foreign_member')::uuid,
      'projects:manage',
      'grant'
    )$$,
  '23503'::char(5),
  'The target is not a member of this organization',
  'A permission cannot target a member from another organization'
);
RESET ROLE;

SELECT * FROM extensions.finish();
ROLLBACK;
