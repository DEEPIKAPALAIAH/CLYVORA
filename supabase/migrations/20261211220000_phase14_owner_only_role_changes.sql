BEGIN;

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
  v_actor uuid := (SELECT auth.uid());
  v_actor_role text;
  v_target_role text;
  v_role_id uuid;
BEGIN
  IF v_actor IS NULL
     OR NOT public.has_organization_permission(
       p_organization_id, 'memberships:manage'
     ) THEN
    RAISE EXCEPTION 'Only an Owner can change organization member roles'
      USING ERRCODE = '42501';
  END IF;
  IF p_user_id IS NULL OR p_user_id = v_actor THEN
    RAISE EXCEPTION 'You cannot change your own organization role'
      USING ERRCODE = '42501';
  END IF;
  IF p_role_key NOT IN ('admin', 'manager', 'team_leader', 'member') THEN
    RAISE EXCEPTION 'Ownership changes require the separate confirmed transfer workflow'
      USING ERRCODE = '22023';
  END IF;

  SELECT role.role_key INTO v_actor_role
  FROM public.organization_memberships AS membership
  JOIN public.organization_roles AS role
    ON role.organization_id = membership.organization_id
   AND role.id = membership.role_id
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = v_actor;
  PERFORM 1 FROM public.organizations
  WHERE id = p_organization_id FOR UPDATE;
  SELECT role.role_key INTO v_target_role
  FROM public.organization_memberships AS membership
  JOIN public.organization_roles AS role
    ON role.organization_id = membership.organization_id
   AND role.id = membership.role_id
  WHERE membership.organization_id = p_organization_id
    AND membership.user_id = p_user_id
  FOR UPDATE OF membership;
  IF v_target_role IS NULL THEN
    RAISE EXCEPTION 'The target member is unavailable'
      USING ERRCODE = '23503';
  END IF;
  IF v_target_role = 'owner' THEN
    RAISE EXCEPTION 'Transfer ownership with the confirmed Owner workflow'
      USING ERRCODE = '42501';
  END IF;

  SELECT role.id INTO v_role_id
  FROM public.organization_roles AS role
  WHERE role.organization_id = p_organization_id
    AND role.role_key = p_role_key;
  IF v_role_id IS NULL THEN
    RAISE EXCEPTION 'The requested organization role is unavailable'
      USING ERRCODE = '22023';
  END IF;
  UPDATE public.organization_memberships
  SET role_id = v_role_id
  WHERE organization_id = p_organization_id AND user_id = p_user_id;
  IF p_role_key <> 'manager' THEN
    DELETE FROM public.department_management_assignments
    WHERE organization_id = p_organization_id AND user_id = p_user_id;
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.set_organization_member_role(uuid, uuid, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_organization_member_role(uuid, uuid, text)
  TO authenticated;

COMMIT;
