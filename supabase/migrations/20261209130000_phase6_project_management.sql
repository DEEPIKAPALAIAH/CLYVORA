ALTER TABLE public.organization_roles
  DROP CONSTRAINT organization_roles_role_key_check,
  ADD CONSTRAINT organization_roles_role_key_check
    CHECK (role_key IN ('owner', 'admin', 'manager', 'team_leader', 'member'));

INSERT INTO public.permissions (permission_key, description) VALUES
  ('departments:read_assigned', 'Read assigned departments'),
  ('departments:manage_assigned', 'Manage assigned departments'),
  ('employees:read_assigned', 'Read employees in assigned departments'),
  ('employees:manage_assigned', 'Manage employees in assigned departments'),
  ('projects:create_assigned', 'Create projects in assigned departments'),
  ('projects:manage_assigned', 'Manage assigned projects'),
  ('tasks:manage_assigned', 'Manage tasks in assigned projects'),
  ('tasks:update_assigned', 'Update tasks assigned to the current user'),
  ('reports:read_assigned', 'Read reports for assigned departments and projects')
ON CONFLICT (permission_key) DO NOTHING;

INSERT INTO public.organization_roles (organization_id, role_key, name)
SELECT organization.id, role.role_key, role.name
FROM public.organizations AS organization
CROSS JOIN (
  VALUES ('manager', 'Manager'), ('team_leader', 'Team Leader')
) AS role(role_key, name)
ON CONFLICT (organization_id, role_key) DO NOTHING;

UPDATE public.organization_roles
SET name = 'Employee'
WHERE role_key = 'member' AND name = 'Member';
UPDATE public.organization_roles
SET name = 'Admin'
WHERE role_key = 'admin' AND name = 'Administrator';

INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
SELECT role.organization_id, role.id, permission.permission_key
FROM public.organization_roles AS role
CROSS JOIN public.permissions AS permission
WHERE role.role_key = 'owner'
ON CONFLICT DO NOTHING;

INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
SELECT role.organization_id, role.id, permission.permission_key
FROM public.organization_roles AS role
CROSS JOIN public.permissions AS permission
WHERE role.role_key = 'admin'
  AND permission.permission_key <> 'memberships:manage'
ON CONFLICT DO NOTHING;

INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
SELECT role.organization_id, role.id, permission.permission_key
FROM public.organization_roles AS role
JOIN public.permissions AS permission
  ON permission.permission_key IN (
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
WHERE role.role_key = 'manager'
ON CONFLICT DO NOTHING;

INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
SELECT role.organization_id, role.id, permission.permission_key
FROM public.organization_roles AS role
JOIN public.permissions AS permission
  ON permission.permission_key IN (
    'projects:read',
    'tasks:read',
    'tasks:manage_assigned',
    'reports:read_assigned'
  )
WHERE role.role_key = 'team_leader'
ON CONFLICT DO NOTHING;

INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
SELECT role.organization_id, role.id, 'tasks:update_assigned'
FROM public.organization_roles AS role
WHERE role.role_key = 'member'
ON CONFLICT DO NOTHING;

CREATE TABLE public.department_management_assignments (
  organization_id uuid NOT NULL,
  department_id uuid NOT NULL,
  user_id uuid NOT NULL,
  assigned_by uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (organization_id, department_id, user_id),
  FOREIGN KEY (organization_id, department_id)
    REFERENCES public.departments (organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, user_id)
    REFERENCES public.organization_memberships (organization_id, user_id)
    ON DELETE CASCADE,
  FOREIGN KEY (organization_id, assigned_by)
    REFERENCES public.organization_memberships (organization_id, user_id)
    ON DELETE RESTRICT
);

CREATE INDEX department_management_assignments_user_idx
  ON public.department_management_assignments
    (organization_id, user_id, department_id);

ALTER TABLE public.projects
  ADD COLUMN department_id uuid,
  ADD COLUMN priority text NOT NULL DEFAULT 'normal',
  ADD COLUMN archived_at timestamptz,
  ADD COLUMN archived_by uuid,
  DROP CONSTRAINT projects_status_check,
  ADD CONSTRAINT projects_status_check
    CHECK (status IN ('planned', 'active', 'on_hold', 'completed', 'cancelled', 'archived')),
  ADD CONSTRAINT projects_priority_check
    CHECK (priority IN ('low', 'normal', 'high', 'urgent')),
  ADD CONSTRAINT projects_department_fkey
    FOREIGN KEY (organization_id, department_id)
    REFERENCES public.departments (organization_id, id) ON DELETE RESTRICT,
  ADD CONSTRAINT projects_archived_by_fkey
    FOREIGN KEY (organization_id, archived_by)
    REFERENCES public.organization_memberships (organization_id, user_id)
    ON DELETE RESTRICT;

CREATE INDEX projects_organization_department_status_idx
  ON public.projects (organization_id, department_id, status);
CREATE INDEX projects_organization_priority_idx
  ON public.projects (organization_id, priority, status);
CREATE INDEX projects_organization_deadline_idx
  ON public.projects (organization_id, ends_on)
  WHERE ends_on IS NOT NULL;
CREATE INDEX projects_organization_updated_idx
  ON public.projects (organization_id, updated_at DESC);

ALTER TABLE public.project_memberships
  DROP CONSTRAINT project_memberships_project_role_check,
  ADD CONSTRAINT project_memberships_project_role_check
    CHECK (
      project_role IN (
        'owner', 'manager', 'team_leader', 'lead', 'contributor', 'viewer'
      )
    );

CREATE UNIQUE INDEX project_memberships_one_owner_uidx
  ON public.project_memberships (organization_id, project_id)
  WHERE project_role = 'owner';
CREATE UNIQUE INDEX project_memberships_one_manager_uidx
  ON public.project_memberships (organization_id, project_id)
  WHERE project_role = 'manager';

CREATE FUNCTION public.set_project_archive_metadata()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NEW.status = 'archived' THEN
    IF TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM 'archived' THEN
      NEW.archived_at := pg_catalog.now();
      NEW.archived_by := (SELECT auth.uid());
    END IF;
  ELSE
    NEW.archived_at := NULL;
    NEW.archived_by := NULL;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER projects_set_archive_metadata
  BEFORE INSERT OR UPDATE OF status ON public.projects
  FOR EACH ROW EXECUTE FUNCTION public.set_project_archive_metadata();

CREATE FUNCTION public.organization_user_has_role(
  p_organization_id uuid,
  p_user_id uuid,
  p_role_key text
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
    JOIN public.organization_roles AS role
      ON role.organization_id = membership.organization_id
     AND role.id = membership.role_id
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = p_user_id
      AND role.role_key = p_role_key
  );
$function$;

CREATE FUNCTION public.has_project_role(
  p_organization_id uuid,
  p_project_id uuid,
  p_project_roles text[]
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.project_memberships AS membership
    WHERE membership.organization_id = p_organization_id
      AND membership.project_id = p_project_id
      AND membership.user_id = (SELECT auth.uid())
      AND membership.project_role = ANY (p_project_roles)
  );
$function$;

CREATE FUNCTION public.is_assigned_department_manager(
  p_organization_id uuid,
  p_department_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT
    public.organization_user_has_role(
      p_organization_id,
      (SELECT auth.uid()),
      'manager'
    )
    AND EXISTS (
      SELECT 1
      FROM public.department_management_assignments AS assignment
      WHERE assignment.organization_id = p_organization_id
        AND assignment.department_id = p_department_id
        AND assignment.user_id = (SELECT auth.uid())
    );
$function$;

CREATE FUNCTION public.can_manage_project(
  p_organization_id uuid,
  p_project_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT
    public.has_organization_permission(p_organization_id, 'projects:manage')
    OR public.has_project_role(
      p_organization_id, p_project_id, ARRAY['owner', 'manager']::text[]
    )
    OR EXISTS (
      SELECT 1
      FROM public.projects AS project
      WHERE project.organization_id = p_organization_id
        AND project.id = p_project_id
        AND project.department_id IS NOT NULL
        AND public.has_organization_permission(
          p_organization_id, 'projects:manage_assigned'
        )
        AND public.is_assigned_department_manager(
          p_organization_id, project.department_id
        )
    );
$function$;

CREATE FUNCTION public.can_coordinate_project(
  p_organization_id uuid,
  p_project_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT public.can_manage_project(p_organization_id, p_project_id)
    OR public.has_project_role(
      p_organization_id, p_project_id, ARRAY['team_leader']::text[]
    );
$function$;

CREATE FUNCTION public.can_manage_project_membership(
  p_organization_id uuid,
  p_project_id uuid,
  p_user_id uuid,
  p_old_role text,
  p_new_role text
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_org_owner boolean;
  v_org_admin boolean;
  v_project_owner boolean;
  v_project_manager boolean;
  v_project_team_leader boolean;
  v_department_manager boolean;
BEGIN
  IF p_old_role = 'owner' OR p_new_role = 'owner' THEN
    RETURN false;
  END IF;

  IF p_new_role = 'team_leader'
     AND p_user_id IS NOT NULL
     AND NOT public.organization_user_has_role(
       p_organization_id, p_user_id, 'team_leader'
     ) THEN
    RETURN false;
  END IF;

  v_org_owner := public.has_organization_permission(
    p_organization_id, 'memberships:manage'
  );
  v_org_admin := public.has_organization_permission(
    p_organization_id, 'projects:manage'
  );
  IF v_org_owner THEN
    RETURN true;
  END IF;

  v_project_owner := public.has_project_role(
    p_organization_id, p_project_id, ARRAY['owner']::text[]
  );
  v_project_manager := public.has_project_role(
    p_organization_id, p_project_id, ARRAY['manager']::text[]
  );
  v_project_team_leader := public.has_project_role(
    p_organization_id, p_project_id, ARRAY['team_leader']::text[]
  );
  SELECT EXISTS (
    SELECT 1
    FROM public.projects AS project
    WHERE project.organization_id = p_organization_id
      AND project.id = p_project_id
      AND project.department_id IS NOT NULL
      AND public.has_organization_permission(
        p_organization_id, 'projects:manage_assigned'
      )
      AND public.is_assigned_department_manager(
        p_organization_id, project.department_id
      )
  )
  INTO v_department_manager;

  IF v_org_admin OR v_project_owner THEN
    RETURN p_old_role IS DISTINCT FROM 'owner'
      AND p_new_role IS DISTINCT FROM 'owner';
  END IF;

  IF v_project_manager OR v_project_team_leader OR v_department_manager THEN
    RETURN (p_old_role IS NULL OR p_old_role IN ('contributor', 'viewer'))
      AND (p_new_role IS NULL OR p_new_role IN ('contributor', 'viewer'));
  END IF;

  RETURN false;
END;
$function$;

CREATE FUNCTION public.can_manage_project_tasks(
  p_organization_id uuid,
  p_project_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT (
      public.has_organization_permission(p_organization_id, 'tasks:manage')
      AND (
        public.is_project_member(p_organization_id, p_project_id)
        OR public.has_organization_permission(
          p_organization_id, 'projects:manage'
        )
      )
    )
    OR public.can_manage_project(p_organization_id, p_project_id)
    OR (
      public.has_organization_permission(
        p_organization_id, 'tasks:manage_assigned'
      )
      AND public.has_project_role(
        p_organization_id, p_project_id, ARRAY['team_leader']::text[]
      )
    );
$function$;

CREATE OR REPLACE FUNCTION public.create_organization(p_name text, p_slug text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := (SELECT auth.uid());
  v_organization_id uuid;
  v_role_ids uuid[];
  v_role_keys text[] := ARRAY['owner', 'admin', 'manager', 'team_leader', 'member'];
  v_role_names text[] := ARRAY['Owner', 'Admin', 'Manager', 'Team Leader', 'Employee'];
  v_role_key text;
  v_role_id uuid;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to create an organization'
      USING ERRCODE = '28000';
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
        v_role_names[array_position(v_role_keys, v_role_key)]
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
          'employees:read',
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

INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
SELECT role.organization_id, role.id, permission.permission_key
FROM public.organization_roles AS role
CROSS JOIN public.permissions AS permission
WHERE role.role_key = 'admin'
  AND permission.permission_key = 'organization:manage'
ON CONFLICT DO NOTHING;

CREATE FUNCTION public.create_project(
  p_organization_id uuid,
  p_name text,
  p_description text,
  p_status text,
  p_priority text,
  p_department_id uuid,
  p_starts_on date,
  p_ends_on date,
  p_project_manager_user_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := (SELECT auth.uid());
  v_project_id uuid;
  v_can_manage_all boolean;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to create a project'
      USING ERRCODE = '28000';
  END IF;
  IF p_name IS NULL OR pg_catalog.length(pg_catalog.btrim(p_name)) NOT BETWEEN 1 AND 160 THEN
    RAISE EXCEPTION 'Project name must contain 1 to 160 characters'
      USING ERRCODE = '22023';
  END IF;
  IF p_status NOT IN ('planned', 'active', 'on_hold', 'completed', 'cancelled') THEN
    RAISE EXCEPTION 'A project cannot be created in the archived state'
      USING ERRCODE = '22023';
  END IF;
  IF p_priority NOT IN ('low', 'normal', 'high', 'urgent') THEN
    RAISE EXCEPTION 'Project priority is invalid'
      USING ERRCODE = '22023';
  END IF;
  IF p_starts_on IS NOT NULL AND p_ends_on IS NOT NULL
     AND p_ends_on < p_starts_on THEN
    RAISE EXCEPTION 'Project deadline cannot be before its start date'
      USING ERRCODE = '22023';
  END IF;

  v_can_manage_all := public.has_organization_permission(
    p_organization_id, 'projects:manage'
  );
  IF NOT v_can_manage_all AND NOT (
    public.has_organization_permission(
      p_organization_id, 'projects:create_assigned'
    )
    AND p_department_id IS NOT NULL
    AND public.is_assigned_department_manager(
      p_organization_id, p_department_id
    )
  ) THEN
    RAISE EXCEPTION 'Project creation is not authorized for this organization or department'
      USING ERRCODE = '42501';
  END IF;
  IF p_project_manager_user_id IS NOT NULL AND NOT EXISTS (
    SELECT 1
    FROM public.organization_memberships AS membership
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = p_project_manager_user_id
  ) THEN
    RAISE EXCEPTION 'Project manager must be an organization member'
      USING ERRCODE = '23503';
  END IF;
  IF p_project_manager_user_id IS NOT NULL
     AND p_project_manager_user_id <> v_user_id
     AND NOT v_can_manage_all THEN
    RAISE EXCEPTION 'Only an organization owner or admin can assign another project manager during creation'
      USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.projects (
    organization_id, name, description, status, priority, department_id,
    starts_on, ends_on
  )
  VALUES (
    p_organization_id,
    pg_catalog.btrim(p_name),
    NULLIF(pg_catalog.btrim(COALESCE(p_description, '')), ''),
    p_status,
    p_priority,
    p_department_id,
    p_starts_on,
    p_ends_on
  )
  RETURNING id INTO v_project_id;

  INSERT INTO public.project_memberships (
    organization_id, project_id, user_id, project_role
  )
  VALUES (p_organization_id, v_project_id, v_user_id, 'owner');
  IF p_project_manager_user_id IS NOT NULL
     AND p_project_manager_user_id <> v_user_id THEN
    INSERT INTO public.project_memberships (
      organization_id, project_id, user_id, project_role
    )
    VALUES (
      p_organization_id, v_project_id, p_project_manager_user_id, 'manager'
    );
  END IF;
  RETURN v_project_id;
END;
$function$;

CREATE FUNCTION public.set_project_manager(
  p_organization_id uuid,
  p_project_id uuid,
  p_user_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_owner_user_id uuid;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to assign a project manager'
      USING ERRCODE = '28000';
  END IF;
  IF NOT (
    public.has_organization_permission(p_organization_id, 'projects:manage')
    OR public.has_project_role(
      p_organization_id, p_project_id, ARRAY['owner']::text[]
    )
  ) THEN
    RAISE EXCEPTION 'Project manager assignment is not authorized'
      USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.projects AS project
    WHERE project.organization_id = p_organization_id
      AND project.id = p_project_id
  ) THEN
    RAISE EXCEPTION 'Project is unavailable in this organization'
      USING ERRCODE = '42501';
  END IF;
  IF p_user_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.organization_memberships AS membership
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = p_user_id
  ) THEN
    RAISE EXCEPTION 'Project manager must be an organization member'
      USING ERRCODE = '23503';
  END IF;

  SELECT membership.user_id INTO v_owner_user_id
  FROM public.project_memberships AS membership
  WHERE membership.organization_id = p_organization_id
    AND membership.project_id = p_project_id
    AND membership.project_role = 'owner';
  UPDATE public.project_memberships
  SET project_role = 'contributor'
  WHERE organization_id = p_organization_id
    AND project_id = p_project_id
    AND project_role = 'manager'
    AND user_id IS DISTINCT FROM p_user_id;

  IF p_user_id IS NULL OR p_user_id = v_owner_user_id THEN
    RETURN;
  END IF;
  INSERT INTO public.project_memberships (
    organization_id, project_id, user_id, project_role
  )
  VALUES (p_organization_id, p_project_id, p_user_id, 'manager')
  ON CONFLICT (organization_id, project_id, user_id)
  DO UPDATE SET project_role = 'manager';
END;
$function$;

CREATE FUNCTION public.set_project_owner(
  p_organization_id uuid,
  p_project_id uuid,
  p_user_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to assign a project owner'
      USING ERRCODE = '28000';
  END IF;
  IF NOT public.has_organization_permission(
    p_organization_id, 'memberships:manage'
  ) THEN
    RAISE EXCEPTION 'Only an organization owner can transfer project ownership'
      USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.organization_memberships AS membership
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = p_user_id
  ) OR NOT EXISTS (
    SELECT 1 FROM public.projects AS project
    WHERE project.organization_id = p_organization_id
      AND project.id = p_project_id
  ) THEN
    RAISE EXCEPTION 'Project and owner must belong to this organization'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.project_memberships
  SET project_role = 'contributor'
  WHERE organization_id = p_organization_id
    AND project_id = p_project_id
    AND project_role = 'owner'
    AND user_id <> p_user_id;
  INSERT INTO public.project_memberships (
    organization_id, project_id, user_id, project_role
  )
  VALUES (p_organization_id, p_project_id, p_user_id, 'owner')
  ON CONFLICT (organization_id, project_id, user_id)
  DO UPDATE SET project_role = 'owner';
END;
$function$;

CREATE FUNCTION public.set_organization_member_role(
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
END;
$function$;

CREATE FUNCTION public.get_project_progress(p_organization_id uuid)
RETURNS TABLE (
  project_id uuid,
  total_tasks bigint,
  completed_tasks bigint,
  progress integer
)
LANGUAGE sql
STABLE
SET search_path = ''
AS $function$
  SELECT
    project.id,
    pg_catalog.count(task.id),
    pg_catalog.count(task.id) FILTER (WHERE task.status = 'done'),
    CASE
      WHEN pg_catalog.count(task.id) = 0 THEN 0
      ELSE pg_catalog.round(
        100.0 * pg_catalog.count(task.id) FILTER (WHERE task.status = 'done')
          / pg_catalog.count(task.id)
      )::integer
    END
  FROM public.projects AS project
  LEFT JOIN public.tasks AS task
    ON task.organization_id = project.organization_id
   AND task.project_id = project.id
   AND task.status <> 'cancelled'
   AND NOT EXISTS (
     SELECT 1
     FROM public.tasks AS child
     WHERE child.organization_id = task.organization_id
       AND child.project_id = task.project_id
       AND child.parent_task_id = task.id
       AND child.status <> 'cancelled'
   )
  WHERE project.organization_id = p_organization_id
  GROUP BY project.id;
$function$;

CREATE OR REPLACE FUNCTION public.is_project_member(
  p_organization_id uuid,
  p_project_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.project_memberships AS membership
    WHERE membership.organization_id = p_organization_id
      AND membership.project_id = p_project_id
      AND membership.user_id = (SELECT auth.uid())
  );
$function$;

CREATE FUNCTION public.can_read_project(
  p_organization_id uuid,
  p_project_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT
    public.has_organization_permission(p_organization_id, 'projects:read')
    AND (
      public.is_project_member(p_organization_id, p_project_id)
      OR public.can_manage_project(p_organization_id, p_project_id)
    );
$function$;

DROP POLICY departments_read ON public.departments;
CREATE POLICY departments_read
  ON public.departments FOR SELECT TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'departments:read')
    OR (
      public.has_organization_permission(
        organization_id, 'departments:read_assigned'
      )
      AND public.is_assigned_department_manager(organization_id, id)
    )
  );

DROP POLICY departments_manage ON public.departments;
CREATE POLICY departments_manage
  ON public.departments FOR ALL TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'departments:manage')
    OR (
      public.has_organization_permission(
        organization_id, 'departments:manage_assigned'
      )
      AND public.is_assigned_department_manager(organization_id, id)
    )
  )
  WITH CHECK (
    public.has_organization_permission(organization_id, 'departments:manage')
    OR (
      public.has_organization_permission(
        organization_id, 'departments:manage_assigned'
      )
      AND public.is_assigned_department_manager(organization_id, id)
    )
  );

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
  );

DROP POLICY employees_manage ON public.employees;
CREATE POLICY employees_manage
  ON public.employees FOR ALL TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'employees:manage')
    OR (
      public.has_organization_permission(
        organization_id, 'employees:manage_assigned'
      )
      AND department_id IS NOT NULL
      AND public.is_assigned_department_manager(organization_id, department_id)
    )
  )
  WITH CHECK (
    public.has_organization_permission(organization_id, 'employees:manage')
    OR (
      public.has_organization_permission(
        organization_id, 'employees:manage_assigned'
      )
      AND department_id IS NOT NULL
      AND public.is_assigned_department_manager(organization_id, department_id)
    )
  );

DROP POLICY projects_read_assigned_or_managed ON public.projects;
CREATE POLICY projects_read_assigned_or_managed
  ON public.projects FOR SELECT TO authenticated
  USING (public.can_read_project(organization_id, id));

DROP POLICY projects_manage ON public.projects;
CREATE POLICY projects_manage
  ON public.projects FOR ALL TO authenticated
  USING (public.can_manage_project(organization_id, id))
  WITH CHECK (
    public.has_organization_permission(organization_id, 'projects:manage')
    OR public.has_project_role(
      organization_id, id, ARRAY['owner', 'manager']::text[]
    )
    OR (
      department_id IS NOT NULL
      AND public.has_organization_permission(
        organization_id, 'projects:manage_assigned'
      )
      AND public.is_assigned_department_manager(organization_id, department_id)
    )
  );

DROP POLICY project_memberships_read_assigned_or_managed
  ON public.project_memberships;
CREATE POLICY project_memberships_read_assigned_or_managed
  ON public.project_memberships FOR SELECT TO authenticated
  USING (
    public.is_project_member(organization_id, project_id)
    OR public.can_manage_project(organization_id, project_id)
  );
DROP POLICY project_memberships_manage ON public.project_memberships;
CREATE POLICY project_memberships_insert
  ON public.project_memberships FOR INSERT TO authenticated
  WITH CHECK (
    public.can_manage_project_membership(
      organization_id, project_id, user_id, NULL, project_role
    )
  );
CREATE POLICY project_memberships_update
  ON public.project_memberships FOR UPDATE TO authenticated
  USING (
    public.can_manage_project_membership(
      organization_id, project_id, user_id, project_role, project_role
    )
  )
  WITH CHECK (
    public.can_manage_project_membership(
      organization_id, project_id, user_id, project_role, project_role
    )
  );
CREATE POLICY project_memberships_delete
  ON public.project_memberships FOR DELETE TO authenticated
  USING (
    public.can_manage_project_membership(
      organization_id, project_id, user_id, project_role, NULL
    )
  );

DROP POLICY tasks_manage ON public.tasks;
CREATE POLICY tasks_manage
  ON public.tasks FOR ALL TO authenticated
  USING (public.can_manage_project_tasks(organization_id, project_id))
  WITH CHECK (public.can_manage_project_tasks(organization_id, project_id));
DROP POLICY tasks_read_assigned_or_managed ON public.tasks;
CREATE POLICY tasks_read_assigned_or_managed
  ON public.tasks FOR SELECT TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'tasks:read')
    AND (
      public.is_project_member(organization_id, project_id)
      OR public.can_read_project(organization_id, project_id)
    )
  );
CREATE POLICY tasks_update_assigned
  ON public.tasks FOR UPDATE TO authenticated
  USING (
    assignee_user_id = (SELECT auth.uid())
    AND public.has_organization_permission(
      organization_id, 'tasks:update_assigned'
    )
    AND public.is_project_member(organization_id, project_id)
    AND NOT public.has_project_role(
      organization_id, project_id, ARRAY['viewer']::text[]
    )
  )
  WITH CHECK (
    assignee_user_id = (SELECT auth.uid())
    AND public.has_organization_permission(
      organization_id, 'tasks:update_assigned'
    )
    AND public.is_project_member(organization_id, project_id)
    AND NOT public.has_project_role(
      organization_id, project_id, ARRAY['viewer']::text[]
    )
  );

ALTER TABLE public.department_management_assignments ENABLE ROW LEVEL SECURITY;
CREATE POLICY department_management_assignments_read
  ON public.department_management_assignments FOR SELECT TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    OR public.has_organization_permission(organization_id, 'departments:manage')
  );
CREATE POLICY department_management_assignments_insert
  ON public.department_management_assignments FOR INSERT TO authenticated
  WITH CHECK (
    public.has_organization_permission(organization_id, 'departments:manage')
    AND assigned_by = (SELECT auth.uid())
    AND public.organization_user_has_role(organization_id, user_id, 'manager')
  );
CREATE POLICY department_management_assignments_delete
  ON public.department_management_assignments FOR DELETE TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'departments:manage')
  );
CREATE TRIGGER department_management_assignments_prevent_reassignment
  BEFORE UPDATE ON public.department_management_assignments
  FOR EACH ROW EXECUTE FUNCTION public.prevent_organization_reassignment();

REVOKE INSERT, UPDATE, DELETE ON TABLE public.projects FROM authenticated;
REVOKE DELETE ON TABLE public.projects FROM authenticated;
GRANT UPDATE (
  name, description, status, priority, department_id, lead_employee_id,
  starts_on, ends_on
) ON TABLE public.projects TO authenticated;

GRANT SELECT, INSERT, DELETE
  ON TABLE public.department_management_assignments TO authenticated;
REVOKE INSERT, UPDATE, DELETE
  ON TABLE public.department_management_assignments FROM authenticated;
GRANT INSERT, DELETE
  ON TABLE public.department_management_assignments TO authenticated;

REVOKE INSERT, UPDATE, DELETE
  ON TABLE public.project_memberships FROM authenticated;
GRANT INSERT, DELETE ON TABLE public.project_memberships TO authenticated;
GRANT UPDATE (project_role)
  ON TABLE public.project_memberships TO authenticated;
REVOKE ALL ON TABLE public.department_management_assignments
  FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, DELETE
  ON TABLE public.department_management_assignments TO authenticated;

REVOKE ALL ON FUNCTION public.set_project_archive_metadata()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.organization_user_has_role(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.has_project_role(uuid, uuid, text[])
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.is_assigned_department_manager(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.can_manage_project(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.can_coordinate_project(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.can_manage_project_membership(uuid, uuid, uuid, text, text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.can_manage_project_tasks(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_project(uuid, text, text, text, text, uuid, date, date, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.set_project_manager(uuid, uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.set_project_owner(uuid, uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.set_organization_member_role(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_project_progress(uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.can_read_project(uuid, uuid)
  FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.organization_user_has_role(uuid, uuid, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.has_project_role(uuid, uuid, text[])
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_assigned_department_manager(uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_manage_project(uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_coordinate_project(uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_manage_project_membership(uuid, uuid, uuid, text, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_manage_project_tasks(uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_project(uuid, text, text, text, text, uuid, date, date, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_project_manager(uuid, uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_project_owner(uuid, uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_organization_member_role(uuid, uuid, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_project_progress(uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_read_project(uuid, uuid)
  TO authenticated;
