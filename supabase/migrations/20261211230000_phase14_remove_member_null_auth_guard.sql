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
  IF v_actor IS NULL OR v_actor_role IS NULL
     OR v_actor_role NOT IN ('owner', 'admin')
     OR p_user_id IS NULL OR p_user_id = v_actor THEN
    RAISE EXCEPTION 'Only an Owner or Admin can remove another member'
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
  IF v_target_role IS NULL OR v_target_role = 'owner'
     OR (v_actor_role = 'admin' AND v_target_role = 'admin') THEN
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
