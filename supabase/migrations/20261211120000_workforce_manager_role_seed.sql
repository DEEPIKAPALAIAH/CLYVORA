CREATE FUNCTION public.seed_workforce_manager_permissions()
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

CREATE TRIGGER organization_roles_seed_workforce_manager
  AFTER INSERT ON public.organization_roles
  FOR EACH ROW EXECUTE FUNCTION public.seed_workforce_manager_permissions();

INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
SELECT role.organization_id, role.id, permission.permission_key
FROM public.organization_roles AS role
CROSS JOIN public.permissions AS permission
WHERE role.role_key = 'manager'
  AND permission.permission_key IN (
    'attendance:manage_assigned',
    'leave:manage_assigned',
    'monitoring:read_assigned'
  )
ON CONFLICT DO NOTHING;

REVOKE ALL ON FUNCTION public.seed_workforce_manager_permissions()
  FROM PUBLIC, anon, authenticated;
