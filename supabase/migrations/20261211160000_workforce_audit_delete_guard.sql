BEGIN;

CREATE OR REPLACE FUNCTION public.audit_leave_policy_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_org_id uuid;
  v_subject_id text;
  v_old jsonb;
  v_new jsonb;
  v_action text;
BEGIN
  IF TG_OP = 'DELETE' AND NOT EXISTS (
    SELECT 1 FROM public.organizations AS organization
    WHERE organization.id = OLD.organization_id
  ) THEN
    RETURN OLD;
  END IF;
  IF TG_OP = 'DELETE' THEN
    v_org_id := OLD.organization_id;
    v_subject_id := OLD.id::text;
    v_old := pg_catalog.to_jsonb(OLD);
    v_action := 'deleted';
  ELSIF TG_OP = 'INSERT' THEN
    v_org_id := NEW.organization_id;
    v_subject_id := NEW.id::text;
    v_new := pg_catalog.to_jsonb(NEW);
    v_action := 'created';
  ELSE
    v_org_id := NEW.organization_id;
    v_subject_id := NEW.id::text;
    v_old := pg_catalog.to_jsonb(OLD);
    v_new := pg_catalog.to_jsonb(NEW);
    v_action := 'updated';
  END IF;
  INSERT INTO public.leave_policy_audit (
    organization_id, actor_user_id, subject_type, subject_id, action,
    old_values, new_values
  )
  VALUES (
    v_org_id, (SELECT auth.uid()), 'leave_type', v_subject_id, v_action,
    v_old, v_new
  );
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.audit_organization_holiday_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_org_id uuid;
  v_subject_id text;
  v_old jsonb;
  v_new jsonb;
  v_action text;
BEGIN
  IF TG_OP = 'DELETE' AND NOT EXISTS (
    SELECT 1 FROM public.organizations AS organization
    WHERE organization.id = OLD.organization_id
  ) THEN
    RETURN OLD;
  END IF;
  IF TG_OP = 'DELETE' THEN
    v_org_id := OLD.organization_id;
    v_subject_id := OLD.holiday_date::text;
    v_old := pg_catalog.to_jsonb(OLD);
    v_action := 'deleted';
  ELSIF TG_OP = 'INSERT' THEN
    v_org_id := NEW.organization_id;
    v_subject_id := NEW.holiday_date::text;
    v_new := pg_catalog.to_jsonb(NEW);
    v_action := 'created';
  ELSE
    v_org_id := NEW.organization_id;
    v_subject_id := NEW.holiday_date::text;
    v_old := pg_catalog.to_jsonb(OLD);
    v_new := pg_catalog.to_jsonb(NEW);
    v_action := 'updated';
  END IF;
  INSERT INTO public.leave_policy_audit (
    organization_id, actor_user_id, subject_type, subject_id, action,
    old_values, new_values
  )
  VALUES (
    v_org_id, (SELECT auth.uid()), 'holiday', v_subject_id, v_action,
    v_old, v_new
  );
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;

COMMIT;
