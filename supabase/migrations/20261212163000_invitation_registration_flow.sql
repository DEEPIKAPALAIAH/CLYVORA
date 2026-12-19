BEGIN;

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
  v_token_hash text;
  v_status text;
  v_expires_at timestamptz;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'This invitation link is invalid.'
      USING ERRCODE = '42501';
  END IF;

  v_token_hash := pg_catalog.encode(
    extensions.digest(pg_catalog.convert_to(p_token, 'UTF8'), 'sha256'),
    'hex'
  );

  SELECT invitation.status, invitation.expires_at
  INTO v_status, v_expires_at
  FROM public.organization_invitations AS invitation
  WHERE invitation.token_hash = v_token_hash;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'This invitation link is invalid.'
      USING ERRCODE = '42501';
  END IF;
  IF v_status = 'accepted' THEN
    RAISE EXCEPTION 'This invitation has already been accepted.'
      USING ERRCODE = '42501';
  END IF;
  IF v_status = 'revoked' THEN
    RAISE EXCEPTION 'This invitation was revoked by the organization.'
      USING ERRCODE = '42501';
  END IF;
  IF v_status = 'expired' OR v_expires_at <= pg_catalog.now() THEN
    RAISE EXCEPTION 'This invitation has expired.'
      USING ERRCODE = '42501';
  END IF;
  IF v_status <> 'pending' THEN
    RAISE EXCEPTION 'This invitation is unavailable.'
      USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT
    organization.name,
    invitation.invited_email,
    invitation.role_key,
    invitation.requires_password_setup AND NOT EXISTS (
      SELECT 1
      FROM auth.users AS auth_user
      WHERE auth_user.id = (SELECT auth.uid())
        AND pg_catalog.lower(auth_user.email) = invitation.invited_email
        AND COALESCE(auth_user.encrypted_password, '') <> ''
    ),
    invitation.expires_at
  FROM public.organization_invitations AS invitation
  JOIN public.organizations AS organization
    ON organization.id = invitation.organization_id
  WHERE invitation.token_hash = v_token_hash
    AND invitation.status = 'pending'
    AND invitation.expires_at > pg_catalog.now();
END;
$function$;

REVOKE ALL ON FUNCTION public.get_organization_invitation(text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_organization_invitation(text)
  TO anon, authenticated;

COMMIT;
