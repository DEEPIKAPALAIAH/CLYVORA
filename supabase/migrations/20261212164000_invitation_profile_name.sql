BEGIN;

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
  v_display_name text;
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
    auth_user.encrypted_password,
    pg_catalog.left(
      pg_catalog.btrim(auth_user.raw_user_meta_data ->> 'full_name'),
      120
    )
  INTO
    v_invitation_id,
    v_organization_id,
    v_role_key,
    v_requires_password_setup,
    v_account_eligible,
    v_encrypted_password,
    v_display_name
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

  INSERT INTO public.profiles (user_id, display_name)
  VALUES (v_actor_id, NULLIF(v_display_name, ''))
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

COMMIT;
