BEGIN;

-- 1. Enforce field-level scope on employee task updates (tasks_update_assigned).
CREATE FUNCTION public.enforce_task_update_scope()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF pg_catalog.current_user <> 'authenticated' THEN
    RETURN NEW;
  END IF;

  IF public.can_manage_project_tasks(OLD.organization_id, OLD.project_id) THEN
    RETURN NEW;
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
     OR NEW.project_id IS DISTINCT FROM OLD.project_id
     OR NEW.parent_task_id IS DISTINCT FROM OLD.parent_task_id
     OR NEW.title IS DISTINCT FROM OLD.title
     OR NEW.priority IS DISTINCT FROM OLD.priority
     OR NEW.assignee_user_id IS DISTINCT FROM OLD.assignee_user_id
     OR NEW.due_at IS DISTINCT FROM OLD.due_at
     OR NEW.position IS DISTINCT FROM OLD.position
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'Assigned members can update only task status and description'
      USING ERRCODE = '42501';
  END IF;

  IF (NEW.status = 'cancelled' AND OLD.status IS DISTINCT FROM 'cancelled')
     OR (OLD.status = 'cancelled' AND NEW.status IS DISTINCT FROM OLD.status) THEN
    RAISE EXCEPTION 'Only project task managers can cancel or reopen cancelled tasks'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE TRIGGER tasks_enforce_update_scope
  BEFORE UPDATE ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.enforce_task_update_scope();

REVOKE ALL ON FUNCTION public.enforce_task_update_scope()
  FROM PUBLIC, anon, authenticated;

-- 2. Restrict member employee visibility to their own linked record while keeping departments:read.
DELETE FROM public.role_permissions AS role_permission
USING public.organization_roles AS role
WHERE role_permission.organization_id = role.organization_id
  AND role_permission.role_id = role.id
  AND role.role_key = 'member'
  AND role_permission.permission_key = 'employees:read';

DROP POLICY employees_read ON public.employees;
CREATE POLICY employees_read
  ON public.employees FOR SELECT TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'employees:read')
    OR (
      public.has_organization_permission(
        organization_id, 'employees:read_assigned'
      )
      AND department_id IS NOT NULL
      AND public.is_assigned_department_manager(organization_id, department_id)
    )
    OR (
      public.is_organization_member(organization_id)
      AND user_id = (SELECT auth.uid())
    )
  );

-- 3. Harden create_organization against unverified accounts, reserved slugs, and burst/quota abuse,
--    and seed member roles without organization-wide employees:read.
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
        v_role_key = 'admin'
        AND permission.permission_key <> 'memberships:manage'
      )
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

-- 4. Clean up department_management_assignments on role change away from manager,
--    while preserving independent project_memberships.project_role values.
CREATE OR REPLACE FUNCTION public.set_organization_member_role(
  p_organization_id uuid,
  p_user_id uuid,
  p_role_key text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid := (SELECT auth.uid());
  v_role_id uuid;
  v_owner_role_id uuid;
  v_admin_role_id uuid;
BEGIN
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to manage organization roles'
      USING ERRCODE = '28000';
  END IF;
  IF NOT public.has_organization_permission(
    p_organization_id, 'memberships:manage'
  ) THEN
    RAISE EXCEPTION 'Only an organization owner can change membership roles'
      USING ERRCODE = '42501';
  END IF;
  IF p_user_id = v_actor_id THEN
    RAISE EXCEPTION 'A user cannot change their own organization role'
      USING ERRCODE = '42501';
  END IF;
  IF p_role_key NOT IN ('owner', 'admin', 'manager', 'team_leader', 'member') THEN
    RAISE EXCEPTION 'Organization role is invalid'
      USING ERRCODE = '22023';
  END IF;

  PERFORM 1
  FROM public.organizations AS organization
  WHERE organization.id = p_organization_id
  FOR UPDATE;

  IF NOT EXISTS (
    SELECT 1 FROM public.organization_memberships AS membership
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = p_user_id
  ) THEN
    RAISE EXCEPTION 'User is not a member of this organization'
      USING ERRCODE = '23503';
  END IF;

  SELECT role.id INTO v_role_id
  FROM public.organization_roles AS role
  WHERE role.organization_id = p_organization_id
    AND role.role_key = p_role_key;
  IF v_role_id IS NULL THEN
    RAISE EXCEPTION 'Organization role is unavailable'
      USING ERRCODE = '22023';
  END IF;

  IF p_role_key = 'owner' THEN
    SELECT role.id INTO v_owner_role_id
    FROM public.organization_roles AS role
    WHERE role.organization_id = p_organization_id
      AND role.role_key = 'owner';
    SELECT role.id INTO v_admin_role_id
    FROM public.organization_roles AS role
    WHERE role.organization_id = p_organization_id
      AND role.role_key = 'admin';
    UPDATE public.organization_memberships
    SET role_id = v_admin_role_id
    WHERE organization_id = p_organization_id
      AND role_id = v_owner_role_id;
  END IF;

  UPDATE public.organization_memberships
  SET role_id = v_role_id
  WHERE organization_id = p_organization_id
    AND user_id = p_user_id;

  IF p_role_key <> 'manager' THEN
    DELETE FROM public.department_management_assignments
    WHERE organization_id = p_organization_id
      AND user_id = p_user_id;
  END IF;
END;
$function$;

-- 5. Lock down Edge-Function-only invitation RPCs to service_role and harden invitation checks.
DROP FUNCTION public.create_organization_invitation(uuid, text, text, text);

CREATE FUNCTION public.create_organization_invitation(
  p_organization_id uuid,
  p_invited_email text,
  p_role_key text,
  p_token_hash text,
  p_invited_by uuid
)
RETURNS TABLE (
  invitation_id uuid,
  invitation_expires_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_email text := pg_catalog.lower(pg_catalog.btrim(p_invited_email));
  v_requires_password_setup boolean;
  v_recent_invites integer;
BEGIN
  IF p_invited_by IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to invite an organization member'
      USING ERRCODE = '28000';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.organization_memberships AS membership
    JOIN public.role_permissions AS role_permission
      ON role_permission.organization_id = membership.organization_id
     AND role_permission.role_id = membership.role_id
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = p_invited_by
      AND role_permission.permission_key = 'memberships:manage'
  ) THEN
    RAISE EXCEPTION 'Only an organization owner can invite members'
      USING ERRCODE = '42501';
  END IF;

  IF v_email IS NULL
     OR pg_catalog.length(v_email) NOT BETWEEN 3 AND 254
     OR v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' THEN
    RAISE EXCEPTION 'A valid email address is required'
      USING ERRCODE = '22023';
  END IF;
  IF p_role_key IS NULL
     OR p_role_key NOT IN ('admin', 'manager', 'team_leader', 'member')
     OR NOT EXISTS (
       SELECT 1
       FROM public.organization_roles AS role
       WHERE role.organization_id = p_organization_id
         AND role.role_key = p_role_key
     ) THEN
    RAISE EXCEPTION 'Choose a supported organization role; Owner cannot be invited'
      USING ERRCODE = '22023';
  END IF;
  IF p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'A valid invitation token hash is required'
      USING ERRCODE = '22023';
  END IF;

  SELECT pg_catalog.count(*)::integer
  INTO v_recent_invites
  FROM public.organization_invitations AS invitation
  WHERE invitation.organization_id = p_organization_id
    AND invitation.created_at >= pg_catalog.now() - interval '1 hour';

  IF v_recent_invites >= 25 THEN
    RAISE EXCEPTION 'Invitation rate limit reached for this organization. Please try again later.'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.organization_invitations AS invitation
  SET status = 'expired'
  WHERE invitation.organization_id = p_organization_id
    AND invitation.invited_email = v_email
    AND invitation.status = 'pending'
    AND invitation.expires_at <= pg_catalog.now();

  IF EXISTS (
    SELECT 1
    FROM public.organization_memberships AS membership
    JOIN auth.users AS auth_user ON auth_user.id = membership.user_id
    WHERE membership.organization_id = p_organization_id
      AND pg_catalog.lower(auth_user.email) = v_email
  ) THEN
    RAISE EXCEPTION 'This email already belongs to an organization member'
      USING ERRCODE = '23505';
  END IF;

  v_requires_password_setup := NOT EXISTS (
    SELECT 1
    FROM auth.users AS auth_user
    WHERE pg_catalog.lower(auth_user.email) = v_email
      AND auth_user.deleted_at IS NULL
      AND COALESCE(auth_user.encrypted_password, '') <> ''
  );

  RETURN QUERY
  INSERT INTO public.organization_invitations (
    organization_id, invited_email, role_key, token_hash,
    requires_password_setup, invited_by
  )
  VALUES (
    p_organization_id, v_email, p_role_key, p_token_hash,
    v_requires_password_setup, p_invited_by
  )
  RETURNING id, expires_at;
END;
$function$;

CREATE OR REPLACE FUNCTION public.mark_organization_invitation_existing_account(
  p_organization_id uuid,
  p_invitation_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_invited_email text;
BEGIN
  SELECT invitation.invited_email
  INTO v_invited_email
  FROM public.organization_invitations AS invitation
  WHERE invitation.organization_id = p_organization_id
    AND invitation.id = p_invitation_id
    AND invitation.status = 'pending'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pending invitation is unavailable'
      USING ERRCODE = '42501';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM auth.users AS auth_user
    WHERE pg_catalog.lower(auth_user.email) = v_invited_email
      AND auth_user.deleted_at IS NULL
      AND COALESCE(auth_user.encrypted_password, '') <> ''
  ) THEN
    UPDATE public.organization_invitations
    SET requires_password_setup = false
    WHERE organization_id = p_organization_id
      AND id = p_invitation_id
      AND status = 'pending';
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_organization_invitation(p_token text)
RETURNS TABLE (
  organization_name text,
  invited_email text,
  role_key text,
  requires_password_setup boolean,
  invitation_expires_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid := (SELECT auth.uid());
  v_token_hash text;
BEGIN
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Sign in with the invited email address to continue'
      USING ERRCODE = '28000';
  END IF;
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'Invitation is invalid, expired, or unavailable'
      USING ERRCODE = '42501';
  END IF;

  v_token_hash := pg_catalog.encode(
    extensions.digest(
      pg_catalog.convert_to(p_token, 'UTF8'),
      'sha256'
    ),
    'hex'
  );

  RETURN QUERY
  SELECT
    organization.name,
    invitation.invited_email,
    invitation.role_key,
    invitation.requires_password_setup,
    invitation.expires_at
  FROM public.organization_invitations AS invitation
  JOIN public.organizations AS organization
    ON organization.id = invitation.organization_id
  JOIN auth.users AS auth_user
    ON auth_user.id = v_actor_id
   AND pg_catalog.lower(auth_user.email) = invitation.invited_email
   AND auth_user.email_confirmed_at IS NOT NULL
   AND auth_user.deleted_at IS NULL
   AND (
     auth_user.banned_until IS NULL
     OR auth_user.banned_until <= pg_catalog.now()
   )
  WHERE invitation.token_hash = v_token_hash
    AND invitation.status = 'pending'
    AND invitation.expires_at > pg_catalog.now();

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invitation is invalid, expired, or unavailable for this account'
      USING ERRCODE = '42501';
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.accept_organization_invitation(p_token text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid := (SELECT auth.uid());
  v_token_hash text;
  v_invitation_id uuid;
  v_organization_id uuid;
  v_role_key text;
  v_requires_password_setup boolean;
  v_role_id uuid;
  v_account_eligible boolean;
  v_encrypted_password text;
BEGIN
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Sign in with the invited email address to continue'
      USING ERRCODE = '28000';
  END IF;
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'Invitation is invalid, expired, or unavailable'
      USING ERRCODE = '42501';
  END IF;

  v_token_hash := pg_catalog.encode(
    extensions.digest(
      pg_catalog.convert_to(p_token, 'UTF8'),
      'sha256'
    ),
    'hex'
  );

  UPDATE public.organization_invitations
  SET status = 'expired'
  WHERE token_hash = v_token_hash
    AND status = 'pending'
    AND expires_at <= pg_catalog.now();

  SELECT
    invitation.id,
    invitation.organization_id,
    invitation.role_key,
    invitation.requires_password_setup,
    (
      auth_user.email_confirmed_at IS NOT NULL
      AND auth_user.deleted_at IS NULL
      AND (
        auth_user.banned_until IS NULL
        OR auth_user.banned_until <= pg_catalog.now()
      )
    ),
    auth_user.encrypted_password
  INTO
    v_invitation_id,
    v_organization_id,
    v_role_key,
    v_requires_password_setup,
    v_account_eligible,
    v_encrypted_password
  FROM public.organization_invitations AS invitation
  JOIN auth.users AS auth_user
    ON auth_user.id = v_actor_id
   AND pg_catalog.lower(auth_user.email) = invitation.invited_email
  WHERE invitation.token_hash = v_token_hash
    AND invitation.status = 'pending'
    AND invitation.expires_at > pg_catalog.now()
  FOR UPDATE OF invitation;

  IF NOT FOUND OR NOT COALESCE(v_account_eligible, false) THEN
    RAISE EXCEPTION 'Invitation is invalid, expired, or unavailable for this account'
      USING ERRCODE = '42501';
  END IF;
  IF v_requires_password_setup
     AND COALESCE(v_encrypted_password, '') = '' THEN
    RAISE EXCEPTION 'Set a password before accepting this invitation'
      USING ERRCODE = '42501';
  END IF;

  SELECT role.id INTO v_role_id
  FROM public.organization_roles AS role
  WHERE role.organization_id = v_organization_id
    AND role.role_key = v_role_key;

  IF v_role_id IS NULL THEN
    RAISE EXCEPTION 'The invited organization role is unavailable'
      USING ERRCODE = '22023';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.organization_memberships AS membership
    WHERE membership.organization_id = v_organization_id
      AND membership.user_id = v_actor_id
  ) THEN
    RAISE EXCEPTION 'This account already belongs to the organization'
      USING ERRCODE = '23505';
  END IF;

  INSERT INTO public.profiles (user_id)
  VALUES (v_actor_id)
  ON CONFLICT (user_id) DO NOTHING;

  INSERT INTO public.organization_memberships (
    organization_id, user_id, role_id
  )
  VALUES (v_organization_id, v_actor_id, v_role_id);

  UPDATE public.organization_invitations
  SET status = 'accepted',
      accepted_by = v_actor_id,
      accepted_at = pg_catalog.now()
  WHERE id = v_invitation_id;

  RETURN v_organization_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.create_organization_invitation(uuid, text, text, text, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.mark_organization_invitation_existing_account(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_organization_invitation(uuid, text, text, text, uuid)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.mark_organization_invitation_existing_account(uuid, uuid)
  TO service_role;

COMMIT;
