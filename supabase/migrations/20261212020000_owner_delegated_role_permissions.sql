BEGIN;

DELETE FROM public.role_permissions AS permission
USING public.organization_roles AS role
WHERE permission.organization_id = role.organization_id
  AND permission.role_id = role.id
  AND role.role_key = 'admin';

CREATE OR REPLACE FUNCTION public.seed_workforce_manager_permissions()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.role_key = 'manager' THEN
    INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
    SELECT NEW.organization_id, NEW.id, permission.permission_key
    FROM public.permissions AS permission
    WHERE permission.permission_key IN (
      'attendance:manage_assigned',
      'leave:manage_assigned',
      'monitoring:read_assigned'
    )
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_organization(p_name text, p_slug text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := (SELECT auth.uid());
  v_organization_id uuid;
  v_role_keys text[] := ARRAY['owner', 'admin', 'manager', 'team_leader', 'member'];
  v_role_names text[] := ARRAY['Owner', 'Admin', 'Manager', 'Team Leader', 'Employee'];
  v_role_key text;
  v_role_id uuid;
  v_total_created integer;
  v_recent_created integer;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to create an organization'
      USING ERRCODE = '28000';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM auth.users AS auth_user
    WHERE auth_user.id = v_user_id
      AND auth_user.email_confirmed_at IS NOT NULL
      AND auth_user.deleted_at IS NULL
      AND (
        auth_user.banned_until IS NULL
        OR auth_user.banned_until <= pg_catalog.now()
      )
  ) THEN
    RAISE EXCEPTION 'A verified, active account is required to create an organization'
      USING ERRCODE = '42501';
  END IF;

  IF p_name IS NULL OR pg_catalog.length(pg_catalog.btrim(p_name)) NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'Organization name must contain 1 to 120 characters'
      USING ERRCODE = '22023';
  END IF;
  IF p_slug IS NULL OR pg_catalog.length(p_slug) NOT BETWEEN 3 AND 63
     OR p_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' THEN
    RAISE EXCEPTION 'Slug must be 3 to 63 lowercase letters, digits, or single hyphens'
      USING ERRCODE = '22023';
  END IF;
  IF p_slug = ANY (ARRAY[
    'admin', 'api', 'app', 'auth', 'billing', 'clyvora', 'dashboard',
    'login', 'onboarding', 'organizations', 'accept-invitation',
    'public', 'settings', 'signup', 'support', 'system', 'www'
  ]) THEN
    RAISE EXCEPTION 'That organization URL is reserved. Choose a different one.'
      USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtext('create_organization:' || v_user_id::text)
  );

  SELECT
    pg_catalog.count(*)::integer,
    pg_catalog.count(*) FILTER (
      WHERE organization.created_at >= pg_catalog.now() - interval '1 hour'
    )::integer
  INTO v_total_created, v_recent_created
  FROM public.organizations AS organization
  WHERE organization.created_by = v_user_id;

  IF v_recent_created >= 2 THEN
    RAISE EXCEPTION 'Organization creation rate limit reached. Please wait before creating another organization.'
      USING ERRCODE = '42501';
  END IF;
  IF v_total_created >= 5 THEN
    RAISE EXCEPTION 'Maximum number of organizations created by this account has been reached.'
      USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.profiles (user_id)
  VALUES (v_user_id)
  ON CONFLICT (user_id) DO NOTHING;

  INSERT INTO public.organizations (name, slug, created_by)
  VALUES (pg_catalog.btrim(p_name), p_slug, v_user_id)
  RETURNING id INTO v_organization_id;

  FOREACH v_role_key IN ARRAY v_role_keys LOOP
    SELECT role.id INTO v_role_id
    FROM public.organization_roles AS role
    WHERE role.organization_id = v_organization_id
      AND role.role_key = v_role_key;
    IF v_role_id IS NULL THEN
      INSERT INTO public.organization_roles (organization_id, role_key, name)
      VALUES (
        v_organization_id,
        v_role_key,
        v_role_names[pg_catalog.array_position(v_role_keys, v_role_key)]
      )
      RETURNING id INTO v_role_id;
    END IF;

    INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
    SELECT v_organization_id, v_role_id, permission.permission_key
    FROM public.permissions AS permission
    WHERE
      v_role_key = 'owner'
      OR (
        v_role_key = 'manager'
        AND permission.permission_key IN (
          'departments:read_assigned',
          'departments:manage_assigned',
          'employees:read_assigned',
          'employees:manage_assigned',
          'projects:read',
          'projects:create_assigned',
          'projects:manage_assigned',
          'tasks:read',
          'tasks:manage_assigned',
          'reports:read_assigned'
        )
      )
      OR (
        v_role_key = 'team_leader'
        AND permission.permission_key IN (
          'projects:read',
          'tasks:read',
          'tasks:manage_assigned',
          'reports:read_assigned'
        )
      )
      OR (
        v_role_key = 'member'
        AND permission.permission_key IN (
          'departments:read',
          'projects:read',
          'tasks:read',
          'tasks:update_assigned'
        )
      )
    ON CONFLICT DO NOTHING;
    v_role_id := NULL;
  END LOOP;

  SELECT role.id INTO v_role_id
  FROM public.organization_roles AS role
  WHERE role.organization_id = v_organization_id
    AND role.role_key = 'owner';

  INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
  VALUES (v_organization_id, v_user_id, v_role_id);

  RETURN v_organization_id;
END;
$function$;

CREATE FUNCTION public.set_organization_role_permission(
  p_organization_id uuid,
  p_role_key text,
  p_permission_key text,
  p_granted boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := (SELECT auth.uid());
  v_actor_role text;
  v_role_id uuid;
BEGIN
  SELECT role.role_key INTO v_actor_role
  FROM public.organization_memberships AS membership
  JOIN public.organization_roles AS role
    ON role.organization_id = membership.organization_id
   AND role.id = membership.role_id
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = v_actor;

  IF v_actor IS NULL OR v_actor_role IS DISTINCT FROM 'owner' THEN
    RAISE EXCEPTION 'Only an Owner can delegate role permissions'
      USING ERRCODE = '42501';
  END IF;
  IF p_role_key NOT IN ('admin', 'manager', 'team_leader', 'member') THEN
    RAISE EXCEPTION 'Only non-Owner role permissions can be delegated'
      USING ERRCODE = '22023';
  END IF;
  IF p_permission_key = 'memberships:manage' THEN
    RAISE EXCEPTION 'Membership and role administration remains Owner-only'
      USING ERRCODE = '42501';
  END IF;
  IF p_granted IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.permissions AS permission
    WHERE permission.permission_key = p_permission_key
  ) THEN
    RAISE EXCEPTION 'The requested permission is unavailable'
      USING ERRCODE = '22023';
  END IF;

  SELECT role.id INTO v_role_id
  FROM public.organization_roles AS role
  WHERE role.organization_id = p_organization_id
    AND role.role_key = p_role_key
  FOR UPDATE;
  IF v_role_id IS NULL THEN
    RAISE EXCEPTION 'The requested organization role is unavailable'
      USING ERRCODE = '22023';
  END IF;

  IF p_granted THEN
    INSERT INTO public.role_permissions (
      organization_id, role_id, permission_key
    )
    VALUES (p_organization_id, v_role_id, p_permission_key)
    ON CONFLICT DO NOTHING;
  ELSE
    DELETE FROM public.role_permissions
    WHERE organization_id = p_organization_id
      AND role_id = v_role_id
      AND permission_key = p_permission_key;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.remove_organization_member(
  p_organization_id uuid,
  p_user_id uuid,
  p_confirm_email text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := (SELECT auth.uid());
  v_actor_role text;
  v_target_role text;
  v_target_email text;
BEGIN
  SELECT role.role_key INTO v_actor_role
  FROM public.organization_memberships AS membership
  JOIN public.organization_roles AS role
    ON role.organization_id = membership.organization_id
   AND role.id = membership.role_id
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = v_actor;

  IF v_actor IS NULL OR v_actor_role IS DISTINCT FROM 'owner'
     OR p_user_id IS NULL OR p_user_id = v_actor THEN
    RAISE EXCEPTION 'Only an Owner can remove another member'
      USING ERRCODE = '42501';
  END IF;

  SELECT role.role_key, account.email::text INTO v_target_role, v_target_email
  FROM public.organization_memberships AS membership
  JOIN public.organization_roles AS role
    ON role.organization_id = membership.organization_id
   AND role.id = membership.role_id
  JOIN auth.users AS account ON account.id = membership.user_id
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = p_user_id
  FOR UPDATE OF membership;

  IF v_target_role IS NULL OR v_target_role = 'owner' THEN
    RAISE EXCEPTION 'This member cannot be removed by the current role'
      USING ERRCODE = '42501';
  END IF;
  IF lower(btrim(p_confirm_email)) IS DISTINCT FROM lower(v_target_email) THEN
    RAISE EXCEPTION 'Confirm the member email to revoke organization access'
      USING ERRCODE = '22023';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.employees
    WHERE organization_id = p_organization_id AND user_id = p_user_id
  ) THEN
    RAISE EXCEPTION 'Use the employee offboarding workflow for linked accounts'
      USING ERRCODE = '23503';
  END IF;

  DELETE FROM public.organization_memberships
  WHERE organization_id = p_organization_id AND user_id = p_user_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.set_organization_role_permission(
  uuid, text, text, boolean
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_organization_role_permission(
  uuid, text, text, boolean
) TO authenticated;

COMMIT;
