-- CLYVORA initial multi-tenant schema.
-- Apply only through the reviewed Supabase migration workflow.

CREATE TABLE public.permissions (
  permission_key text PRIMARY KEY,
  description text NOT NULL
);

INSERT INTO public.permissions (permission_key, description) VALUES
  ('organization:manage', 'Update organization details'),
  ('memberships:manage', 'Manage organization memberships and roles'),
  ('departments:read', 'Read departments'),
  ('departments:manage', 'Manage departments'),
  ('employees:read', 'Read employee records'),
  ('employees:manage', 'Manage employee records'),
  ('projects:read', 'Read assigned projects'),
  ('projects:manage', 'Manage all projects and project memberships'),
  ('tasks:read', 'Read tasks in assigned projects'),
  ('tasks:manage', 'Manage tasks in assigned projects');

CREATE TABLE public.profiles (
  user_id uuid PRIMARY KEY REFERENCES auth.users (id) ON DELETE CASCADE,
  display_name text CHECK (display_name IS NULL OR length(display_name) <= 120),
  avatar_url text,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE TABLE public.organizations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  slug text NOT NULL UNIQUE
    CHECK (length(slug) BETWEEN 3 AND 63)
    CHECK (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  created_by uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE TABLE public.organization_roles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  role_key text NOT NULL CHECK (role_key IN ('owner', 'admin', 'member')),
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (organization_id, id),
  UNIQUE (organization_id, role_key)
);

CREATE TABLE public.role_permissions (
  organization_id uuid NOT NULL,
  role_id uuid NOT NULL,
  permission_key text NOT NULL REFERENCES public.permissions (permission_key) ON DELETE RESTRICT,
  PRIMARY KEY (organization_id, role_id, permission_key),
  FOREIGN KEY (organization_id, role_id)
    REFERENCES public.organization_roles (organization_id, id) ON DELETE CASCADE
);

CREATE TABLE public.organization_memberships (
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles (user_id) ON DELETE CASCADE,
  role_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (organization_id, user_id),
  FOREIGN KEY (organization_id, role_id)
    REFERENCES public.organization_roles (organization_id, id) ON DELETE RESTRICT
);

CREATE INDEX organization_memberships_user_org_idx
  ON public.organization_memberships (user_id, organization_id);
CREATE INDEX organization_memberships_org_role_idx
  ON public.organization_memberships (organization_id, role_id);

CREATE TABLE public.departments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  description text,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (organization_id, id)
);

CREATE UNIQUE INDEX departments_organization_name_lower_uidx
  ON public.departments (organization_id, pg_catalog.lower(name));

CREATE TABLE public.employees (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  employee_number text NOT NULL CHECK (length(btrim(employee_number)) BETWEEN 1 AND 50),
  user_id uuid,
  department_id uuid,
  manager_employee_id uuid,
  first_name text NOT NULL CHECK (length(btrim(first_name)) BETWEEN 1 AND 120),
  last_name text NOT NULL CHECK (length(btrim(last_name)) BETWEEN 1 AND 120),
  work_email text,
  employment_status text NOT NULL DEFAULT 'active'
    CHECK (employment_status IN ('active', 'on_leave', 'terminated')),
  hired_on date,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (organization_id, id),
  UNIQUE (organization_id, employee_number),
  FOREIGN KEY (organization_id, user_id)
    REFERENCES public.organization_memberships (organization_id, user_id) ON DELETE RESTRICT,
  FOREIGN KEY (organization_id, department_id)
    REFERENCES public.departments (organization_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (organization_id, manager_employee_id)
    REFERENCES public.employees (organization_id, id),
  CHECK (manager_employee_id IS NULL OR manager_employee_id <> id)
);

CREATE UNIQUE INDEX employees_organization_work_email_lower_uidx
  ON public.employees (organization_id, pg_catalog.lower(work_email))
  WHERE work_email IS NOT NULL;
CREATE INDEX employees_organization_department_idx
  ON public.employees (organization_id, department_id);
CREATE INDEX employees_organization_manager_idx
  ON public.employees (organization_id, manager_employee_id);
CREATE INDEX employees_organization_user_idx
  ON public.employees (organization_id, user_id)
  WHERE user_id IS NOT NULL;

CREATE TABLE public.projects (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 160),
  description text,
  status text NOT NULL DEFAULT 'planned'
    CHECK (status IN ('planned', 'active', 'on_hold', 'completed', 'archived')),
  lead_employee_id uuid,
  starts_on date,
  ends_on date,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (organization_id, id),
  FOREIGN KEY (organization_id, lead_employee_id)
    REFERENCES public.employees (organization_id, id),
  CHECK (ends_on IS NULL OR starts_on IS NULL OR ends_on >= starts_on)
);

CREATE INDEX projects_organization_status_idx
  ON public.projects (organization_id, status);
CREATE INDEX projects_organization_lead_idx
  ON public.projects (organization_id, lead_employee_id)
  WHERE lead_employee_id IS NOT NULL;

CREATE TABLE public.project_memberships (
  organization_id uuid NOT NULL,
  project_id uuid NOT NULL,
  user_id uuid NOT NULL,
  project_role text NOT NULL DEFAULT 'contributor'
    CHECK (project_role IN ('lead', 'contributor', 'viewer')),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (organization_id, project_id, user_id),
  FOREIGN KEY (organization_id, project_id)
    REFERENCES public.projects (organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, user_id)
    REFERENCES public.organization_memberships (organization_id, user_id) ON DELETE CASCADE
);

CREATE INDEX project_memberships_organization_user_idx
  ON public.project_memberships (organization_id, user_id, project_id);

CREATE TABLE public.tasks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  project_id uuid NOT NULL,
  parent_task_id uuid,
  title text NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 240),
  description text,
  status text NOT NULL DEFAULT 'todo'
    CHECK (status IN ('todo', 'in_progress', 'blocked', 'done', 'cancelled')),
  priority text NOT NULL DEFAULT 'normal'
    CHECK (priority IN ('low', 'normal', 'high', 'urgent')),
  assignee_user_id uuid,
  due_at timestamptz,
  position integer NOT NULL DEFAULT 0 CHECK (position >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (organization_id, project_id, id),
  FOREIGN KEY (organization_id, project_id)
    REFERENCES public.projects (organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, project_id, parent_task_id)
    REFERENCES public.tasks (organization_id, project_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, project_id, assignee_user_id)
    REFERENCES public.project_memberships (organization_id, project_id, user_id),
  CHECK (parent_task_id IS NULL OR parent_task_id <> id)
);

CREATE INDEX tasks_organization_project_status_idx
  ON public.tasks (organization_id, project_id, status);
CREATE INDEX tasks_organization_parent_idx
  ON public.tasks (organization_id, project_id, parent_task_id)
  WHERE parent_task_id IS NOT NULL;
CREATE INDEX tasks_organization_assignee_idx
  ON public.tasks (organization_id, assignee_user_id, status)
  WHERE assignee_user_id IS NOT NULL;
CREATE INDEX tasks_organization_due_at_idx
  ON public.tasks (organization_id, due_at)
  WHERE due_at IS NOT NULL;

CREATE FUNCTION public.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  NEW.updated_at := pg_catalog.now();
  RETURN NEW;
END;
$function$;

CREATE FUNCTION public.prevent_organization_reassignment()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NEW.organization_id IS DISTINCT FROM OLD.organization_id THEN
    RAISE EXCEPTION 'organization_id cannot be changed'
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE FUNCTION public.validate_task_parent()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_cycle_detected boolean;
BEGIN
  IF NEW.parent_task_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF NEW.parent_task_id = NEW.id THEN
    RAISE EXCEPTION 'A task cannot be its own parent'
      USING ERRCODE = '23514';
  END IF;

  PERFORM 1
  FROM public.projects AS project
  WHERE project.organization_id = NEW.organization_id
    AND project.id = NEW.project_id
  FOR UPDATE;

  IF NOT EXISTS (
    SELECT 1
    FROM public.tasks AS parent
    WHERE parent.organization_id = NEW.organization_id
      AND parent.project_id = NEW.project_id
      AND parent.id = NEW.parent_task_id
  ) THEN
    RAISE EXCEPTION 'Parent task must belong to the same organization and project'
      USING ERRCODE = '23503';
  END IF;

  WITH RECURSIVE ancestors (task_id, parent_task_id) AS (
    SELECT parent.id, parent.parent_task_id
    FROM public.tasks AS parent
    WHERE parent.organization_id = NEW.organization_id
      AND parent.project_id = NEW.project_id
      AND parent.id = NEW.parent_task_id
    UNION
    SELECT parent.id, parent.parent_task_id
    FROM public.tasks AS parent
    JOIN ancestors AS ancestor
      ON parent.id = ancestor.parent_task_id
    WHERE parent.organization_id = NEW.organization_id
      AND parent.project_id = NEW.project_id
  )
  SELECT EXISTS (
    SELECT 1
    FROM ancestors
    WHERE task_id = NEW.id
  )
  INTO v_cycle_detected;

  IF v_cycle_detected THEN
    RAISE EXCEPTION 'Task hierarchy cannot contain a cycle'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE TRIGGER profiles_set_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER organizations_set_updated_at
  BEFORE UPDATE ON public.organizations
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER departments_set_updated_at
  BEFORE UPDATE ON public.departments
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER employees_set_updated_at
  BEFORE UPDATE ON public.employees
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER projects_set_updated_at
  BEFORE UPDATE ON public.projects
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER tasks_set_updated_at
  BEFORE UPDATE ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE TRIGGER organization_roles_prevent_reassignment
  BEFORE UPDATE ON public.organization_roles
  FOR EACH ROW EXECUTE FUNCTION public.prevent_organization_reassignment();
CREATE TRIGGER role_permissions_prevent_reassignment
  BEFORE UPDATE ON public.role_permissions
  FOR EACH ROW EXECUTE FUNCTION public.prevent_organization_reassignment();
CREATE TRIGGER organization_memberships_prevent_reassignment
  BEFORE UPDATE ON public.organization_memberships
  FOR EACH ROW EXECUTE FUNCTION public.prevent_organization_reassignment();
CREATE TRIGGER departments_prevent_reassignment
  BEFORE UPDATE ON public.departments
  FOR EACH ROW EXECUTE FUNCTION public.prevent_organization_reassignment();
CREATE TRIGGER employees_prevent_reassignment
  BEFORE UPDATE ON public.employees
  FOR EACH ROW EXECUTE FUNCTION public.prevent_organization_reassignment();
CREATE TRIGGER projects_prevent_reassignment
  BEFORE UPDATE ON public.projects
  FOR EACH ROW EXECUTE FUNCTION public.prevent_organization_reassignment();
CREATE TRIGGER project_memberships_prevent_reassignment
  BEFORE UPDATE ON public.project_memberships
  FOR EACH ROW EXECUTE FUNCTION public.prevent_organization_reassignment();
CREATE TRIGGER tasks_prevent_reassignment
  BEFORE UPDATE ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.prevent_organization_reassignment();
CREATE TRIGGER tasks_validate_parent
  BEFORE INSERT OR UPDATE OF organization_id, project_id, parent_task_id
  ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.validate_task_parent();

CREATE FUNCTION public.is_organization_member(p_organization_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.organization_memberships AS membership
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = (SELECT auth.uid())
  );
$function$;

CREATE FUNCTION public.has_organization_permission(
  p_organization_id uuid,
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
    JOIN public.role_permissions AS role_permission
      ON role_permission.organization_id = membership.organization_id
     AND role_permission.role_id = membership.role_id
    WHERE membership.organization_id = p_organization_id
      AND membership.user_id = (SELECT auth.uid())
      AND role_permission.permission_key = p_permission_key
  );
$function$;

CREATE FUNCTION public.is_project_member(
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
    FROM public.project_memberships AS project_membership
    WHERE project_membership.organization_id = p_organization_id
      AND project_membership.project_id = p_project_id
      AND project_membership.user_id = (SELECT auth.uid())
  );
$function$;

CREATE FUNCTION public.create_organization(p_name text, p_slug text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := (SELECT auth.uid());
  v_organization_id uuid;
  v_owner_role_id uuid;
  v_admin_role_id uuid;
  v_member_role_id uuid;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to create an organization'
      USING ERRCODE = '28000';
  END IF;

  IF p_name IS NULL OR length(btrim(p_name)) NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'Organization name must contain 1 to 120 characters'
      USING ERRCODE = '22023';
  END IF;

  IF p_slug IS NULL
     OR length(p_slug) NOT BETWEEN 3 AND 63
     OR p_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' THEN
    RAISE EXCEPTION 'Slug must be 3 to 63 lowercase letters, digits, or single hyphens'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.profiles (user_id)
  VALUES (v_user_id)
  ON CONFLICT (user_id) DO NOTHING;

  INSERT INTO public.organizations (name, slug, created_by)
  VALUES (btrim(p_name), p_slug, v_user_id)
  RETURNING id INTO v_organization_id;

  INSERT INTO public.organization_roles (organization_id, role_key, name)
  VALUES (v_organization_id, 'owner', 'Owner')
  RETURNING id INTO v_owner_role_id;

  INSERT INTO public.organization_roles (organization_id, role_key, name)
  VALUES (v_organization_id, 'admin', 'Administrator')
  RETURNING id INTO v_admin_role_id;

  INSERT INTO public.organization_roles (organization_id, role_key, name)
  VALUES (v_organization_id, 'member', 'Member')
  RETURNING id INTO v_member_role_id;

  INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
  SELECT v_organization_id, v_owner_role_id, permission.permission_key
  FROM public.permissions AS permission;

  INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
  SELECT v_organization_id, v_admin_role_id, permission.permission_key
  FROM public.permissions AS permission
  WHERE permission.permission_key NOT IN (
    'organization:manage',
    'memberships:manage'
  );

  INSERT INTO public.role_permissions (organization_id, role_id, permission_key)
  SELECT v_organization_id, v_member_role_id, permission.permission_key
  FROM public.permissions AS permission
  WHERE permission.permission_key IN (
    'departments:read',
    'employees:read',
    'projects:read',
    'tasks:read'
  );

  INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
  VALUES (v_organization_id, v_user_id, v_owner_role_id);

  RETURN v_organization_id;
END;
$function$;

CREATE FUNCTION public.reassign_task(
  p_task_id uuid,
  p_destination_project_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_organization_id uuid;
  v_source_project_id uuid;
  v_parent_task_id uuid;
  v_assignee_user_id uuid;
BEGIN
  SELECT
    task.organization_id,
    task.project_id,
    task.parent_task_id,
    task.assignee_user_id
  INTO
    v_organization_id,
    v_source_project_id,
    v_parent_task_id,
    v_assignee_user_id
  FROM public.tasks AS task
  WHERE task.id = p_task_id
    AND public.has_organization_permission(task.organization_id, 'tasks:manage')
    AND public.has_organization_permission(task.organization_id, 'projects:manage')
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Task not found or project transfer is not authorized'
      USING ERRCODE = '42501';
  END IF;

  IF p_destination_project_id IS NULL
     OR p_destination_project_id = v_source_project_id THEN
    RAISE EXCEPTION 'A different destination project is required'
      USING ERRCODE = '22023';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.projects AS destination
    WHERE destination.id = p_destination_project_id
      AND destination.organization_id = v_organization_id
  ) THEN
    RAISE EXCEPTION 'Destination project is unavailable for this organization'
      USING ERRCODE = '42501';
  END IF;

  IF v_parent_task_id IS NOT NULL OR EXISTS (
    SELECT 1
    FROM public.tasks AS child
    WHERE child.organization_id = v_organization_id
      AND child.project_id = v_source_project_id
      AND child.parent_task_id = p_task_id
  ) THEN
    RAISE EXCEPTION 'Only standalone tasks can be transferred between projects'
      USING ERRCODE = '22023';
  END IF;

  IF v_assignee_user_id IS NOT NULL AND NOT EXISTS (
    SELECT 1
    FROM public.project_memberships AS destination_membership
    WHERE destination_membership.organization_id = v_organization_id
      AND destination_membership.project_id = p_destination_project_id
      AND destination_membership.user_id = v_assignee_user_id
  ) THEN
    RAISE EXCEPTION 'The task assignee must belong to the destination project'
      USING ERRCODE = '23503';
  END IF;

  UPDATE public.tasks
  SET project_id = p_destination_project_id
  WHERE id = p_task_id
    AND organization_id = v_organization_id
    AND project_id = v_source_project_id;

  RETURN p_task_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.set_updated_at() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.prevent_organization_reassignment() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.validate_task_parent() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.is_organization_member(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.has_organization_permission(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.is_project_member(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_organization(text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.reassign_task(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_organization_member(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.has_organization_permission(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_project_member(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_organization(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.reassign_task(uuid, uuid) TO authenticated;

ALTER TABLE public.permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organization_roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organization_memberships ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.departments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.employees ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.projects ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.project_memberships ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tasks ENABLE ROW LEVEL SECURITY;

CREATE POLICY permissions_read_authenticated
  ON public.permissions FOR SELECT TO authenticated
  USING ((SELECT auth.uid()) IS NOT NULL);

CREATE POLICY profiles_read_self_or_colleague
  ON public.profiles FOR SELECT TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    OR EXISTS (
      SELECT 1
      FROM public.organization_memberships AS viewer_membership
      JOIN public.organization_memberships AS profile_membership
        ON profile_membership.organization_id = viewer_membership.organization_id
      WHERE viewer_membership.user_id = (SELECT auth.uid())
        AND profile_membership.user_id = profiles.user_id
    )
  );

CREATE POLICY profiles_insert_self
  ON public.profiles FOR INSERT TO authenticated
  WITH CHECK (user_id = (SELECT auth.uid()));

CREATE POLICY profiles_update_self
  ON public.profiles FOR UPDATE TO authenticated
  USING (user_id = (SELECT auth.uid()))
  WITH CHECK (user_id = (SELECT auth.uid()));

CREATE POLICY organizations_read_members
  ON public.organizations FOR SELECT TO authenticated
  USING (public.is_organization_member(id));

CREATE POLICY organizations_update_managers
  ON public.organizations FOR UPDATE TO authenticated
  USING (public.has_organization_permission(id, 'organization:manage'))
  WITH CHECK (public.has_organization_permission(id, 'organization:manage'));

CREATE POLICY organization_roles_read_members
  ON public.organization_roles FOR SELECT TO authenticated
  USING (public.is_organization_member(organization_id));

CREATE POLICY role_permissions_read_members
  ON public.role_permissions FOR SELECT TO authenticated
  USING (public.is_organization_member(organization_id));

CREATE POLICY organization_memberships_read_members
  ON public.organization_memberships FOR SELECT TO authenticated
  USING (public.is_organization_member(organization_id));

CREATE POLICY departments_read
  ON public.departments FOR SELECT TO authenticated
  USING (public.has_organization_permission(organization_id, 'departments:read'));

CREATE POLICY departments_manage
  ON public.departments FOR ALL TO authenticated
  USING (public.has_organization_permission(organization_id, 'departments:manage'))
  WITH CHECK (public.has_organization_permission(organization_id, 'departments:manage'));

CREATE POLICY employees_read
  ON public.employees FOR SELECT TO authenticated
  USING (public.has_organization_permission(organization_id, 'employees:read'));

CREATE POLICY employees_manage
  ON public.employees FOR ALL TO authenticated
  USING (public.has_organization_permission(organization_id, 'employees:manage'))
  WITH CHECK (public.has_organization_permission(organization_id, 'employees:manage'));

CREATE POLICY projects_read_assigned_or_managed
  ON public.projects FOR SELECT TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'projects:read')
    AND (
      public.is_project_member(organization_id, id)
      OR public.has_organization_permission(organization_id, 'projects:manage')
    )
  );

CREATE POLICY projects_manage
  ON public.projects FOR ALL TO authenticated
  USING (public.has_organization_permission(organization_id, 'projects:manage'))
  WITH CHECK (public.has_organization_permission(organization_id, 'projects:manage'));

CREATE POLICY project_memberships_read_assigned_or_managed
  ON public.project_memberships FOR SELECT TO authenticated
  USING (
    public.is_project_member(organization_id, project_id)
    OR public.has_organization_permission(organization_id, 'projects:manage')
  );

CREATE POLICY project_memberships_manage
  ON public.project_memberships FOR ALL TO authenticated
  USING (public.has_organization_permission(organization_id, 'projects:manage'))
  WITH CHECK (public.has_organization_permission(organization_id, 'projects:manage'));

CREATE POLICY tasks_read_assigned_or_managed
  ON public.tasks FOR SELECT TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'tasks:read')
    AND (
      public.is_project_member(organization_id, project_id)
      OR public.has_organization_permission(organization_id, 'projects:manage')
    )
  );

CREATE POLICY tasks_manage
  ON public.tasks FOR ALL TO authenticated
  USING (
    public.has_organization_permission(organization_id, 'tasks:manage')
    AND (
      public.is_project_member(organization_id, project_id)
      OR public.has_organization_permission(organization_id, 'projects:manage')
    )
  )
  WITH CHECK (
    public.has_organization_permission(organization_id, 'tasks:manage')
    AND (
      public.is_project_member(organization_id, project_id)
      OR public.has_organization_permission(organization_id, 'projects:manage')
    )
  );

REVOKE ALL ON TABLE
  public.permissions,
  public.profiles,
  public.organizations,
  public.organization_roles,
  public.role_permissions,
  public.organization_memberships,
  public.departments,
  public.employees,
  public.projects,
  public.project_memberships,
  public.tasks
FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE
  public.permissions,
  public.organizations,
  public.organization_roles,
  public.role_permissions,
  public.organization_memberships,
  public.departments,
  public.employees,
  public.projects,
  public.project_memberships,
  public.tasks
TO authenticated;

GRANT SELECT, INSERT ON TABLE public.profiles TO authenticated;
GRANT UPDATE (display_name, avatar_url, updated_at) ON TABLE public.profiles TO authenticated;
GRANT UPDATE (name) ON TABLE public.organizations TO authenticated;

GRANT INSERT, UPDATE, DELETE ON TABLE
  public.departments,
  public.employees,
  public.projects,
  public.project_memberships
TO authenticated;

GRANT INSERT, DELETE ON TABLE public.tasks TO authenticated;
GRANT UPDATE (
  parent_task_id,
  title,
  description,
  status,
  priority,
  assignee_user_id,
  due_at,
  position,
  updated_at
) ON TABLE public.tasks TO authenticated;

GRANT USAGE ON SCHEMA public TO authenticated;
