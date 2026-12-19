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
  v_invited_email text;
  v_invitation_status text;
  v_invitation_expires_at timestamptz;
  v_role_key text;
  v_requires_password_setup boolean;
  v_role_id uuid;
  v_account_eligible boolean;
  v_encrypted_password text;
  v_display_name text;
  v_employee_id uuid;
  v_employee_user_id uuid;
  v_employment_status text;
  v_match_count bigint;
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

  -- Read token metadata without locking; multi-row locks follow employee then invitation.
  SELECT
    invitation.id,
    invitation.organization_id,
    invitation.invited_email,
    invitation.status,
    invitation.expires_at,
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
    v_invited_email,
    v_invitation_status,
    v_invitation_expires_at,
    v_requires_password_setup,
    v_account_eligible,
    v_encrypted_password,
    v_display_name
  FROM public.organization_invitations AS invitation
  JOIN auth.users AS auth_user
    ON auth_user.id = v_actor_id
   AND pg_catalog.lower(auth_user.email) = invitation.invited_email
  WHERE invitation.token_hash = v_token_hash;

  IF NOT FOUND OR NOT COALESCE(v_account_eligible, false) THEN
    RAISE EXCEPTION 'Invitation is invalid, expired, or unavailable for this account'
      USING ERRCODE = '42501';
  END IF;
  IF v_invitation_status <> 'pending'
     OR v_invitation_expires_at <= pg_catalog.now() THEN
    IF v_invitation_status = 'pending' THEN
      UPDATE public.organization_invitations
      SET status = 'expired'
      WHERE id = v_invitation_id
        AND status = 'pending'
        AND expires_at <= pg_catalog.now();
    END IF;
    RAISE EXCEPTION 'Invitation is invalid, expired, or unavailable for this account'
      USING ERRCODE = '42501';
  END IF;
  IF v_requires_password_setup
     AND COALESCE(v_encrypted_password, '') = '' THEN
    RAISE EXCEPTION 'Set a password before accepting this invitation'
      USING ERRCODE = '42501';
  END IF;

  SELECT pg_catalog.count(*)
  INTO v_match_count
  FROM public.employees AS employee
  WHERE employee.organization_id = v_organization_id
    AND employee.work_email IS NOT NULL
    AND pg_catalog.lower(employee.work_email) = v_invited_email;

  IF v_match_count = 0 THEN
    RAISE EXCEPTION 'Create an employee record with the invited email before accepting this invitation'
      USING ERRCODE = '23514';
  END IF;
  IF v_match_count > 1 THEN
    RAISE EXCEPTION 'More than one employee record matches this invitation email'
      USING ERRCODE = '23505';
  END IF;

  -- Lock employee before invitation, matching terminate_employee's lock order.
  SELECT employee.id, employee.user_id, employee.employment_status
  INTO v_employee_id, v_employee_user_id, v_employment_status
  FROM public.employees AS employee
  WHERE employee.organization_id = v_organization_id
    AND employee.work_email IS NOT NULL
    AND pg_catalog.lower(employee.work_email) = v_invited_email
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'The employee record changed while the invitation was being accepted; retry after confirming its work email'
      USING ERRCODE = '23514';
  END IF;
  IF v_employment_status = 'terminated' THEN
    RAISE EXCEPTION 'A terminated employee record cannot be linked to a new organization account'
      USING ERRCODE = '23514';
  END IF;
  IF v_employee_user_id IS NOT NULL
     AND v_employee_user_id IS DISTINCT FROM v_actor_id THEN
    RAISE EXCEPTION 'This employee record is already linked to another account'
      USING ERRCODE = '23505';
  END IF;

  SELECT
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
    v_role_key,
    v_requires_password_setup,
    v_account_eligible,
    v_encrypted_password,
    v_display_name
  FROM public.organization_invitations AS invitation
  JOIN auth.users AS auth_user
    ON auth_user.id = v_actor_id
   AND pg_catalog.lower(auth_user.email) = invitation.invited_email
  WHERE invitation.id = v_invitation_id
    AND invitation.token_hash = v_token_hash
    AND invitation.organization_id = v_organization_id
    AND invitation.invited_email = v_invited_email
    AND invitation.status = 'pending'
    AND invitation.expires_at > pg_catalog.now()
  FOR UPDATE OF invitation;

  IF NOT FOUND OR NOT COALESCE(v_account_eligible, false) THEN
    UPDATE public.organization_invitations
    SET status = 'expired'
    WHERE id = v_invitation_id
      AND status = 'pending'
      AND expires_at <= pg_catalog.now();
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

CREATE FUNCTION public.link_employee_on_invitation_acceptance()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_employee_id uuid;
  v_employee_user_id uuid;
  v_employment_status text;
  v_match_count bigint;
BEGIN
  IF OLD.status = 'accepted' OR NEW.status <> 'accepted' THEN
    RETURN NEW;
  END IF;
  IF NEW.accepted_by IS NULL THEN
    RAISE EXCEPTION 'An accepted invitation must identify its authenticated user'
      USING ERRCODE = '23514';
  END IF;

  SELECT pg_catalog.count(*)
  INTO v_match_count
  FROM public.employees AS employee
  WHERE employee.organization_id = NEW.organization_id
    AND employee.work_email IS NOT NULL
    AND pg_catalog.lower(employee.work_email) = NEW.invited_email;

  IF v_match_count = 0 THEN
    RAISE EXCEPTION 'Create an employee record with the invited email before accepting this invitation'
      USING ERRCODE = '23514';
  END IF;
  IF v_match_count > 1 THEN
    RAISE EXCEPTION 'More than one employee record matches this invitation email'
      USING ERRCODE = '23505';
  END IF;

  SELECT employee.id, employee.user_id, employee.employment_status
  INTO v_employee_id, v_employee_user_id, v_employment_status
  FROM public.employees AS employee
  WHERE employee.organization_id = NEW.organization_id
    AND employee.work_email IS NOT NULL
    AND pg_catalog.lower(employee.work_email) = NEW.invited_email
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'The employee record changed while the invitation was being accepted; retry after confirming its work email'
      USING ERRCODE = '23514';
  END IF;
  IF v_employment_status = 'terminated' THEN
    RAISE EXCEPTION 'A terminated employee record cannot be linked to a new organization account'
      USING ERRCODE = '23514';
  END IF;
  IF v_employee_user_id IS NOT NULL
     AND v_employee_user_id IS DISTINCT FROM NEW.accepted_by THEN
    RAISE EXCEPTION 'This employee record is already linked to another account'
      USING ERRCODE = '23505';
  END IF;

  UPDATE public.employees
  SET user_id = NEW.accepted_by
  WHERE organization_id = NEW.organization_id
    AND id = v_employee_id
    AND user_id IS NULL;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.link_employee_on_invitation_acceptance()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER organization_invitations_link_employee
  AFTER UPDATE OF status ON public.organization_invitations
  FOR EACH ROW
  WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status = 'accepted')
  EXECUTE FUNCTION public.link_employee_on_invitation_acceptance();

CREATE FUNCTION public.backfill_accepted_invitation_employee_links()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  WITH eligible_memberships AS (
    SELECT
      invitation.organization_id,
      invitation.invited_email,
      invitation.accepted_by
    FROM public.organization_invitations AS invitation
    JOIN public.organization_memberships AS membership
      ON membership.organization_id = invitation.organization_id
     AND membership.user_id = invitation.accepted_by
    WHERE invitation.status = 'accepted'
      AND invitation.accepted_by IS NOT NULL
  ),
  unambiguous_keys AS (
    SELECT membership.organization_id, membership.invited_email
    FROM eligible_memberships AS membership
    GROUP BY membership.organization_id, membership.invited_email
    HAVING pg_catalog.count(*) = 1
  ),
  accepted_memberships AS (
    SELECT
      membership.organization_id,
      membership.invited_email,
      membership.accepted_by
    FROM eligible_memberships AS membership
    JOIN unambiguous_keys AS unique_key
      ON unique_key.organization_id = membership.organization_id
     AND unique_key.invited_email = membership.invited_email
  )
  UPDATE public.employees AS employee
  SET user_id = accepted_membership.accepted_by
  FROM accepted_memberships AS accepted_membership
  WHERE employee.organization_id = accepted_membership.organization_id
    AND employee.work_email IS NOT NULL
    AND pg_catalog.lower(employee.work_email) = accepted_membership.invited_email
    AND employee.user_id IS NULL
    AND employee.employment_status <> 'terminated'
    AND NOT EXISTS (
      SELECT 1
      FROM public.employees AS linked_employee
      WHERE linked_employee.organization_id =
        accepted_membership.organization_id
        AND linked_employee.user_id = accepted_membership.accepted_by
    );
  RETURN;
END;
$function$;

REVOKE ALL ON FUNCTION public.backfill_accepted_invitation_employee_links()
  FROM PUBLIC, anon, authenticated;

SELECT public.backfill_accepted_invitation_employee_links();

COMMIT;
