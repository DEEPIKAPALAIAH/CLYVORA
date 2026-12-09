BEGIN;

-- Fix: create_organization_invitation incorrectly set requires_password_setup = true
-- for existing OAuth/SSO accounts that have no encrypted_password but do have a
-- non-email identity in auth.identities.
--
-- Previous logic (migration 20261210120100):
--   requires_password_setup := NOT EXISTS (
--     SELECT 1 FROM auth.users WHERE email = v_email
--       AND deleted_at IS NULL
--       AND COALESCE(encrypted_password, '') <> ''
--   );
-- This correctly caught email-only stub accounts (created by inviteUserByEmail)
-- but also incorrectly caught OAuth accounts with no stored password.
--
-- Corrected logic: a user does NOT require password setup when they already exist
-- in auth.users (not deleted) AND EITHER have a non-empty password OR have at
-- least one non-email provider identity in auth.identities. Only a genuinely new
-- invitee (no row in auth.users at all) or an email-only stub with no password
-- and no OAuth identity should require password setup.
--
-- Four account states at invitation time:
--   1. New invitee       — not in auth.users                 → requires_password_setup = true
--   2. Password account  — auth.users row, encrypted_password <> '' → false
--   3. OAuth account     — auth.users row, non-email identity        → false
--   4. Email stub        — auth.users row, encrypted_password = '',
--                          identity provider = 'email' only          → true
--
-- mark_organization_invitation_existing_account is unchanged: it already checks
-- encrypted_password <> '' before flipping the flag, so it correctly keeps stubs
-- at true while still allowing a password-based re-invitation to be corrected.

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

  -- An existing account does NOT require password setup when it has either:
  --   (a) a non-empty encrypted_password (email/password account), or
  --   (b) at least one non-email OAuth identity in auth.identities (OAuth/SSO account).
  -- Only a brand-new email that is not in auth.users at all, or an email-only stub
  -- account without a password and without an OAuth identity, requires setup.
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

-- Grants are unchanged from migration 20261210120100: the function remains
-- restricted to service_role only, with no access for anon or authenticated.
REVOKE ALL ON FUNCTION public.create_organization_invitation(uuid, text, text, text, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_organization_invitation(uuid, text, text, text, uuid)
  TO service_role;

COMMIT;
