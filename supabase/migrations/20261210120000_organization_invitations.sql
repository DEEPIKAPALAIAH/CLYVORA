BEGIN;

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

CREATE TABLE public.organization_invitations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL
    REFERENCES public.organizations (id) ON DELETE CASCADE,
  invited_email text NOT NULL
    CHECK (
      invited_email = pg_catalog.lower(pg_catalog.btrim(invited_email))
      AND pg_catalog.length(invited_email) BETWEEN 3 AND 254
      AND invited_email ~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
    ),
  role_key text NOT NULL
    CHECK (role_key IN ('admin', 'manager', 'team_leader', 'member')),
  token_hash text NOT NULL UNIQUE
    CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  requires_password_setup boolean NOT NULL DEFAULT true,
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'accepted', 'revoked', 'expired')),
  invited_by uuid NOT NULL,
  accepted_by uuid,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  expires_at timestamptz NOT NULL
    DEFAULT (pg_catalog.now() + interval '7 days'),
  accepted_at timestamptz,
  revoked_at timestamptz,
  UNIQUE (organization_id, id),
  FOREIGN KEY (organization_id, invited_by)
    REFERENCES public.organization_memberships (organization_id, user_id)
    ON DELETE RESTRICT,
  CHECK (expires_at > created_at),
  CHECK (
    (status = 'accepted'
      AND accepted_by IS NOT NULL
      AND accepted_at IS NOT NULL
      AND revoked_at IS NULL)
    OR (status = 'revoked'
      AND accepted_by IS NULL
      AND accepted_at IS NULL
      AND revoked_at IS NOT NULL)
    OR (status IN ('pending', 'expired')
      AND accepted_by IS NULL
      AND accepted_at IS NULL
      AND revoked_at IS NULL)
  )
);

CREATE UNIQUE INDEX organization_invitations_pending_email_uidx
  ON public.organization_invitations (organization_id, invited_email)
  WHERE status = 'pending';
CREATE INDEX organization_invitations_pending_expiry_idx
  ON public.organization_invitations (organization_id, expires_at)
  WHERE status = 'pending';

ALTER TABLE public.organization_invitations ENABLE ROW LEVEL SECURITY;

CREATE POLICY organization_invitations_read_managers
  ON public.organization_invitations FOR SELECT TO authenticated
  USING (
    public.has_organization_permission(
      organization_id, 'memberships:manage'
    )
  );

REVOKE ALL ON TABLE public.organization_invitations
  FROM PUBLIC, anon, authenticated;
GRANT SELECT (
  id, organization_id, invited_email, role_key, status,
  invited_by, created_at, expires_at, accepted_at, revoked_at
)
  ON TABLE public.organization_invitations TO authenticated;

CREATE FUNCTION public.create_organization_invitation(
  p_organization_id uuid,
  p_invited_email text,
  p_role_key text,
  p_token_hash text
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
  v_actor_id uuid := (SELECT auth.uid());
  v_email text := pg_catalog.lower(pg_catalog.btrim(p_invited_email));
  v_requires_password_setup boolean;
BEGIN
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to invite an organization member'
      USING ERRCODE = '28000';
  END IF;
  IF NOT public.has_organization_permission(
    p_organization_id, 'memberships:manage'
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
  );

  RETURN QUERY
  INSERT INTO public.organization_invitations (
    organization_id, invited_email, role_key, token_hash,
    requires_password_setup, invited_by
  )
  VALUES (
    p_organization_id, v_email, p_role_key, p_token_hash,
    v_requires_password_setup, v_actor_id
  )
  RETURNING id, expires_at;
END;
$function$;

CREATE FUNCTION public.mark_organization_invitation_existing_account(
  p_organization_id uuid,
  p_invitation_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to update an invitation'
      USING ERRCODE = '28000';
  END IF;
  IF NOT public.has_organization_permission(
    p_organization_id, 'memberships:manage'
  ) THEN
    RAISE EXCEPTION 'Only an organization owner can update invitations'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.organization_invitations
  SET requires_password_setup = false
  WHERE organization_id = p_organization_id
    AND id = p_invitation_id
    AND status = 'pending';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pending invitation is unavailable'
      USING ERRCODE = '42501';
  END IF;
END;
$function$;

CREATE FUNCTION public.revoke_organization_invitation(
  p_organization_id uuid,
  p_invitation_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to revoke an invitation'
      USING ERRCODE = '28000';
  END IF;
  IF NOT public.has_organization_permission(
    p_organization_id, 'memberships:manage'
  ) THEN
    RAISE EXCEPTION 'Only an organization owner can revoke invitations'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.organization_invitations
  SET status = 'revoked',
      revoked_at = pg_catalog.now()
  WHERE organization_id = p_organization_id
    AND id = p_invitation_id
    AND status = 'pending';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pending invitation is unavailable'
      USING ERRCODE = '42501';
  END IF;
END;
$function$;

CREATE FUNCTION public.get_organization_invitation(p_token text)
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
  WHERE invitation.token_hash = v_token_hash
    AND invitation.status = 'pending'
    AND invitation.expires_at > pg_catalog.now();

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invitation is invalid, expired, or unavailable for this account'
      USING ERRCODE = '42501';
  END IF;
END;
$function$;

CREATE FUNCTION public.accept_organization_invitation(p_token text)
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
  v_email_confirmed boolean;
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
    auth_user.email_confirmed_at IS NOT NULL,
    auth_user.encrypted_password
  INTO
    v_invitation_id,
    v_organization_id,
    v_role_key,
    v_requires_password_setup,
    v_email_confirmed,
    v_encrypted_password
  FROM public.organization_invitations AS invitation
  JOIN auth.users AS auth_user
    ON auth_user.id = v_actor_id
   AND pg_catalog.lower(auth_user.email) = invitation.invited_email
  WHERE invitation.token_hash = v_token_hash
    AND invitation.status = 'pending'
    AND invitation.expires_at > pg_catalog.now()
  FOR UPDATE OF invitation;

  IF NOT FOUND OR NOT v_email_confirmed THEN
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

REVOKE ALL ON FUNCTION public.create_organization_invitation(uuid, text, text, text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.mark_organization_invitation_existing_account(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.revoke_organization_invitation(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_organization_invitation(text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.accept_organization_invitation(text)
  FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.create_organization_invitation(uuid, text, text, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.mark_organization_invitation_existing_account(uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_organization_invitation(uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_organization_invitation(text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.accept_organization_invitation(text)
  TO authenticated;

COMMIT;
