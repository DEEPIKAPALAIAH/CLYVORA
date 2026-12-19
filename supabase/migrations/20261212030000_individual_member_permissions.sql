BEGIN;

CREATE TABLE public.organization_member_permission_overrides (
  organization_id uuid NOT NULL,
  user_id uuid NOT NULL,
  permission_key text NOT NULL,
  effect text NOT NULL CHECK (effect IN ('grant', 'deny')),
  updated_by uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (organization_id, user_id, permission_key),
  FOREIGN KEY (organization_id, user_id)
    REFERENCES public.organization_memberships (organization_id, user_id)
    ON DELETE CASCADE,
  FOREIGN KEY (permission_key)
    REFERENCES public.permissions (permission_key)
    ON DELETE RESTRICT
);

ALTER TABLE public.organization_member_permission_overrides ENABLE ROW LEVEL SECURITY;

CREATE POLICY organization_member_permission_overrides_read
  ON public.organization_member_permission_overrides
  FOR SELECT TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    OR public.has_organization_permission(
      organization_id, 'memberships:manage'
    )
  );

REVOKE ALL ON TABLE public.organization_member_permission_overrides
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.organization_member_permission_overrides
  TO authenticated;

CREATE FUNCTION public.organization_user_has_permission(
  p_organization_id uuid,
  p_user_id uuid,
  p_permission_key text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.organization_memberships AS membership
    JOIN public.organization_roles AS organization_role
      ON organization_role.organization_id = membership.organization_id
     AND organization_role.id = membership.role_id
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = p_user_id
      AND CASE
        WHEN p_permission_key = 'memberships:manage'
          THEN organization_role.role_key = 'owner'
        WHEN organization_role.role_key = 'owner'
          THEN true
        ELSE COALESCE(
          (
            SELECT permission_override.effect = 'grant'
            FROM public.organization_member_permission_overrides AS permission_override
            WHERE permission_override.organization_id = membership.organization_id
              AND permission_override.user_id = membership.user_id
              AND permission_override.permission_key = p_permission_key
          ),
          EXISTS (
            SELECT 1
            FROM public.role_permissions AS role_permission
            WHERE role_permission.organization_id = membership.organization_id
              AND role_permission.role_id = membership.role_id
              AND role_permission.permission_key = p_permission_key
          )
        )
      END
  );
$function$;

CREATE FUNCTION public.migrate_legacy_role_permissions_to_member_overrides()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
INSERT INTO public.organization_member_permission_overrides (
  organization_id, user_id, permission_key, effect, updated_by, updated_at
)
SELECT
  membership.organization_id,
  membership.user_id,
  role_permission.permission_key,
  'grant',
  NULL,
  pg_catalog.now()
FROM public.role_permissions AS role_permission
JOIN public.organization_roles AS organization_role
  ON organization_role.organization_id = role_permission.organization_id
 AND organization_role.id = role_permission.role_id
JOIN public.organization_memberships AS membership
  ON membership.organization_id = role_permission.organization_id
 AND membership.role_id = role_permission.role_id
WHERE organization_role.role_key <> 'owner'
  AND role_permission.permission_key <> 'memberships:manage'
  AND NOT (
    (
      organization_role.role_key = 'manager'
      AND role_permission.permission_key IN (
        'departments:read_assigned',
        'departments:manage_assigned',
        'employees:read_assigned',
        'employees:manage_assigned',
        'projects:read',
        'projects:create_assigned',
        'projects:manage_assigned',
        'tasks:read',
        'tasks:manage_assigned',
        'reports:read_assigned',
        'attendance:manage_assigned',
        'leave:manage_assigned',
        'monitoring:read_assigned'
      )
    )
    OR (
      organization_role.role_key = 'team_leader'
      AND role_permission.permission_key IN (
        'projects:read', 'tasks:read', 'tasks:manage_assigned', 'reports:read_assigned'
      )
    )
    OR (
      organization_role.role_key = 'member'
      AND role_permission.permission_key IN (
        'departments:read', 'projects:read', 'tasks:read', 'tasks:update_assigned'
      )
    )
  )
ON CONFLICT (organization_id, user_id, permission_key) DO NOTHING;

DELETE FROM public.role_permissions AS role_permission
USING public.organization_roles AS organization_role
WHERE organization_role.organization_id = role_permission.organization_id
  AND organization_role.id = role_permission.role_id
  AND organization_role.role_key <> 'owner'
  AND NOT (
    (
      organization_role.role_key = 'manager'
      AND role_permission.permission_key IN (
        'departments:read_assigned',
        'departments:manage_assigned',
        'employees:read_assigned',
        'employees:manage_assigned',
        'projects:read',
        'projects:create_assigned',
        'projects:manage_assigned',
        'tasks:read',
        'tasks:manage_assigned',
        'reports:read_assigned',
        'attendance:manage_assigned',
        'leave:manage_assigned',
        'monitoring:read_assigned'
      )
    )
    OR (
      organization_role.role_key = 'team_leader'
      AND role_permission.permission_key IN (
        'projects:read', 'tasks:read', 'tasks:manage_assigned', 'reports:read_assigned'
      )
    )
    OR (
      organization_role.role_key = 'member'
      AND role_permission.permission_key IN (
        'departments:read', 'projects:read', 'tasks:read', 'tasks:update_assigned'
      )
    )
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.migrate_legacy_role_permissions_to_member_overrides()
  FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
SELECT role.organization_id, role.id, permission.permission_key
FROM public.organization_roles AS role
JOIN public.permissions AS permission
  ON permission.permission_key = 'leave:manage_assigned'
WHERE role.role_key = 'manager'
ON CONFLICT DO NOTHING;

SELECT public.migrate_legacy_role_permissions_to_member_overrides();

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
          'reports:read_assigned',
          'attendance:manage_assigned',
          'leave:manage_assigned',
          'monitoring:read_assigned'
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

CREATE OR REPLACE FUNCTION public.has_organization_permission(
  p_organization_id uuid,
  p_permission_key text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT public.organization_user_has_permission(
    p_organization_id,
    (SELECT auth.uid()),
    p_permission_key
  );
$function$;

CREATE FUNCTION public.set_organization_member_permission(
  p_organization_id uuid,
  p_user_id uuid,
  p_permission_key text,
  p_effect text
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
BEGIN
  SELECT organization_role.role_key INTO v_actor_role
  FROM public.organization_memberships AS membership
  JOIN public.organization_roles AS organization_role
    ON organization_role.organization_id = membership.organization_id
   AND organization_role.id = membership.role_id
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = v_actor
  FOR SHARE OF membership;

  IF v_actor IS NULL OR v_actor_role IS DISTINCT FROM 'owner' THEN
    RAISE EXCEPTION 'Only an Owner can change individual member permissions'
      USING ERRCODE = '42501';
  END IF;
  IF p_user_id IS NULL OR p_user_id = v_actor THEN
    RAISE EXCEPTION 'An Owner cannot change their own individual permissions'
      USING ERRCODE = '42501';
  END IF;
  IF p_permission_key IS NULL
     OR p_permission_key = 'memberships:manage'
     OR NOT EXISTS (
       SELECT 1
       FROM public.permissions AS permission
       WHERE permission.permission_key = p_permission_key
     ) THEN
    RAISE EXCEPTION 'The requested permission cannot be delegated'
      USING ERRCODE = '42501';
  END IF;
  IF p_effect IS NULL OR p_effect NOT IN ('grant', 'deny', 'default') THEN
    RAISE EXCEPTION 'Permission effect must be grant, deny, or default'
      USING ERRCODE = '22023';
  END IF;

  SELECT organization_role.role_key INTO v_target_role
  FROM public.organization_memberships AS membership
  JOIN public.organization_roles AS organization_role
    ON organization_role.organization_id = membership.organization_id
   AND organization_role.id = membership.role_id
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = p_user_id
  FOR UPDATE OF membership;

  IF v_target_role IS NULL THEN
    RAISE EXCEPTION 'The target is not a member of this organization'
      USING ERRCODE = '23503';
  END IF;
  IF v_target_role = 'owner' THEN
    RAISE EXCEPTION 'An Owner cannot receive individual permission overrides'
      USING ERRCODE = '42501';
  END IF;

  IF p_effect = 'default' THEN
    DELETE FROM public.organization_member_permission_overrides
    WHERE organization_id = p_organization_id
      AND user_id = p_user_id
      AND permission_key = p_permission_key;
  ELSE
    INSERT INTO public.organization_member_permission_overrides (
      organization_id, user_id, permission_key, effect, updated_by, updated_at
    )
    VALUES (
      p_organization_id,
      p_user_id,
      p_permission_key,
      p_effect,
      v_actor,
      pg_catalog.now()
    )
    ON CONFLICT (organization_id, user_id, permission_key)
    DO UPDATE SET
      effect = EXCLUDED.effect,
      updated_by = EXCLUDED.updated_by,
      updated_at = EXCLUDED.updated_at;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.ai_user_can_read_project(
  p_organization_id uuid,
  p_project_id uuid,
  p_user_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT public.organization_user_has_permission(
    p_organization_id, p_user_id, 'projects:read'
  ) AND EXISTS (
    SELECT 1
    FROM public.organization_memberships AS membership
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = p_user_id
      AND (
        EXISTS (
          SELECT 1
          FROM public.project_memberships AS project_membership
          WHERE project_membership.organization_id = p_organization_id
            AND project_membership.project_id = p_project_id
            AND project_membership.user_id = p_user_id
        )
        OR public.organization_user_has_permission(
          p_organization_id, p_user_id, 'projects:manage'
        )
        OR EXISTS (
          SELECT 1
          FROM public.project_memberships AS project_membership
          WHERE project_membership.organization_id = p_organization_id
            AND project_membership.project_id = p_project_id
            AND project_membership.user_id = p_user_id
            AND project_membership.project_role IN ('owner', 'manager')
        )
        OR EXISTS (
          SELECT 1
          FROM public.projects AS project
          JOIN public.department_management_assignments AS assignment
            ON assignment.organization_id = project.organization_id
           AND assignment.department_id = project.department_id
           AND assignment.user_id = p_user_id
          JOIN public.organization_roles AS organization_role
            ON organization_role.organization_id = membership.organization_id
           AND organization_role.id = membership.role_id
          WHERE project.organization_id = p_organization_id
            AND project.id = p_project_id
            AND project.department_id IS NOT NULL
            AND organization_role.role_key = 'manager'
            AND public.organization_user_has_permission(
              p_organization_id, p_user_id, 'projects:manage_assigned'
            )
        )
      )
  );
$function$;

CREATE OR REPLACE FUNCTION public.ai_user_can_read_project_for_ai_job(
  p_organization_id uuid,
  p_project_id uuid,
  p_user_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_role_id uuid;
  v_department_id uuid;
BEGIN
  SELECT membership.role_id INTO v_role_id
  FROM public.organization_memberships AS membership
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = p_user_id
  FOR SHARE;
  IF NOT FOUND THEN
    RETURN false;
  END IF;

  PERFORM 1
  FROM public.organization_roles AS organization_role
  WHERE organization_role.organization_id = p_organization_id
    AND organization_role.id = v_role_id
  FOR SHARE;
  PERFORM 1
  FROM public.role_permissions AS permission
  WHERE permission.organization_id = p_organization_id
    AND permission.role_id = v_role_id
    AND permission.permission_key IN (
      'projects:read', 'projects:manage', 'projects:manage_assigned'
    )
  FOR SHARE;
  PERFORM 1
  FROM public.organization_member_permission_overrides AS permission_override
  WHERE permission_override.organization_id = p_organization_id
    AND permission_override.user_id = p_user_id
    AND permission_override.permission_key IN (
      'projects:read', 'projects:manage', 'projects:manage_assigned'
    )
  FOR SHARE;

  SELECT project.department_id INTO v_department_id
  FROM public.projects AS project
  WHERE project.organization_id = p_organization_id
    AND project.id = p_project_id
  FOR SHARE;
  IF NOT FOUND THEN
    RETURN false;
  END IF;

  PERFORM 1
  FROM public.project_memberships AS membership
  WHERE membership.organization_id = p_organization_id
    AND membership.project_id = p_project_id
    AND membership.user_id = p_user_id
  FOR SHARE;
  IF v_department_id IS NOT NULL THEN
    PERFORM 1
    FROM public.department_management_assignments AS assignment
    WHERE assignment.organization_id = p_organization_id
      AND assignment.department_id = v_department_id
      AND assignment.user_id = p_user_id
    FOR SHARE;
  END IF;

  RETURN public.ai_user_can_read_project(
    p_organization_id, p_project_id, p_user_id
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_organization_invitation(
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

  IF NOT public.organization_user_has_permission(
    p_organization_id, p_invited_by, 'memberships:manage'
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
      AND (
        COALESCE(auth_user.encrypted_password, '') <> ''
        OR EXISTS (
          SELECT 1
          FROM auth.identities AS identity
          WHERE identity.user_id = auth_user.id
            AND identity.provider <> 'email'
        )
      )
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

DROP FUNCTION IF EXISTS public.set_organization_role_permission(
  uuid, text, text, boolean
);

REVOKE ALL ON FUNCTION public.organization_user_has_permission(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_organization(text, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_organization(text, text)
  TO authenticated;
REVOKE ALL ON FUNCTION public.create_organization_invitation(
  uuid, text, text, text, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_organization_invitation(
  uuid, text, text, text, uuid
) TO service_role;
REVOKE ALL ON FUNCTION public.set_organization_member_permission(
  uuid, uuid, text, text
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_organization_member_permission(
  uuid, uuid, text, text
) TO authenticated;

COMMIT;
