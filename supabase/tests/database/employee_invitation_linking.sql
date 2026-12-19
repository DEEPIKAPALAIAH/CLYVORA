BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.no_plan();

DO $create_test_users$
DECLARE
  v_owner_id uuid := gen_random_uuid();
  v_invitee_id uuid := gen_random_uuid();
  v_late_invitee_id uuid := gen_random_uuid();
  v_backfill_invitee_id uuid := gen_random_uuid();
  v_terminated_invitee_id uuid := gen_random_uuid();
  v_conflict_invitee_id uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES
    (v_owner_id, 'authenticated', 'authenticated',
      'employee-link-owner-' || v_owner_id::text || '@example.test',
      'stored-password-hash', v_now,
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_invitee_id, 'authenticated', 'authenticated',
      'employee-link-invitee-' || v_invitee_id::text || '@example.test',
      'stored-password-hash', v_now,
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_late_invitee_id, 'authenticated', 'authenticated',
      'employee-link-late-' || v_late_invitee_id::text || '@example.test',
      'stored-password-hash', v_now,
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_backfill_invitee_id, 'authenticated', 'authenticated',
      'employee-link-backfill-' || v_backfill_invitee_id::text || '@example.test',
      'stored-password-hash', v_now,
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_terminated_invitee_id, 'authenticated', 'authenticated',
      'employee-link-terminated-' || v_terminated_invitee_id::text || '@example.test',
      'stored-password-hash', v_now,
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    (v_conflict_invitee_id, 'authenticated', 'authenticated',
      'employee-link-conflict-' || v_conflict_invitee_id::text || '@example.test',
      'stored-password-hash', v_now,
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);

  PERFORM set_config('clyvora.employee_link.owner', v_owner_id::text, true);
  PERFORM set_config('clyvora.employee_link.invitee', v_invitee_id::text, true);
  PERFORM set_config(
    'clyvora.employee_link.late_invitee',
    v_late_invitee_id::text,
    true
  );
  PERFORM set_config(
    'clyvora.employee_link.backfill_invitee',
    v_backfill_invitee_id::text,
    true
  );
  PERFORM set_config(
    'clyvora.employee_link.terminated_invitee',
    v_terminated_invitee_id::text,
    true
  );
  PERFORM set_config(
    'clyvora.employee_link.conflict_invitee',
    v_conflict_invitee_id::text,
    true
  );
  PERFORM set_config(
    'clyvora.employee_link.email',
    'employee-link-invitee-' || v_invitee_id::text || '@example.test',
    true
  );
  PERFORM set_config(
    'clyvora.employee_link.late_email',
    'employee-link-late-' || v_late_invitee_id::text || '@example.test',
    true
  );
  PERFORM set_config(
    'clyvora.employee_link.terminated_email',
    'employee-link-terminated-' || v_terminated_invitee_id::text || '@example.test',
    true
  );
  PERFORM set_config(
    'clyvora.employee_link.conflict_email',
    'employee-link-conflict-' || v_conflict_invitee_id::text || '@example.test',
    true
  );
END;
$create_test_users$;

DO $owner_claims$
DECLARE
  v_user_id text := current_setting('clyvora.employee_link.owner');
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id, true);
  PERFORM set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object(
      'sub', v_user_id,
      'role', 'authenticated'
    )::text,
    true
  );
END;
$owner_claims$;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config(
  'clyvora.employee_link.organization',
  public.create_organization(
    'Employee Invitation Link Test',
    'employee-link-' || pg_catalog.replace(gen_random_uuid()::text, '-', '')
  )::text,
  true
);
INSERT INTO public.employees (
  organization_id, employee_number, first_name, last_name, work_email
)
VALUES (
  current_setting('clyvora.employee_link.organization')::uuid,
  'EMP-LINK-1',
  'Invitee',
  'Employee',
  current_setting('clyvora.employee_link.email')
);
SET LOCAL ROLE service_role;
INSERT INTO public.employees (
  organization_id, employee_number, first_name, last_name, work_email,
  employment_status, user_id
)
VALUES
  (
    current_setting('clyvora.employee_link.organization')::uuid,
    'EMP-LINK-TERMINATED',
    'Terminated',
    'Employee',
    current_setting('clyvora.employee_link.terminated_email'),
    'terminated',
    NULL
  ),
  (
    current_setting('clyvora.employee_link.organization')::uuid,
    'EMP-LINK-CONFLICT',
    'Linked',
    'Employee',
    current_setting('clyvora.employee_link.conflict_email'),
    'active',
    current_setting('clyvora.employee_link.owner')::uuid
  );
INSERT INTO public.profiles (user_id)
VALUES (current_setting('clyvora.employee_link.backfill_invitee')::uuid)
ON CONFLICT (user_id) DO NOTHING;
INSERT INTO public.organization_memberships (
  organization_id, user_id, role_id
)
SELECT
  current_setting('clyvora.employee_link.organization')::uuid,
  current_setting('clyvora.employee_link.backfill_invitee')::uuid,
  role.id
FROM public.organization_roles AS role
WHERE role.organization_id =
  current_setting('clyvora.employee_link.organization')::uuid
  AND role.role_key = 'member';
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT public.create_organization_invitation(
  current_setting('clyvora.employee_link.organization')::uuid,
  current_setting('clyvora.employee_link.email'),
  'member',
  pg_catalog.encode(
    extensions.digest(
      pg_catalog.convert_to(pg_catalog.repeat('a', 64), 'UTF8'),
      'sha256'
    ),
    'hex'
  ),
  current_setting('clyvora.employee_link.owner')::uuid
);
SELECT public.create_organization_invitation(
  current_setting('clyvora.employee_link.organization')::uuid,
  current_setting('clyvora.employee_link.late_email'),
  'team_leader',
  pg_catalog.encode(
    extensions.digest(
      pg_catalog.convert_to(pg_catalog.repeat('b', 64), 'UTF8'),
      'sha256'
    ),
    'hex'
  ),
  current_setting('clyvora.employee_link.owner')::uuid
);
SELECT public.create_organization_invitation(
  current_setting('clyvora.employee_link.organization')::uuid,
  current_setting('clyvora.employee_link.terminated_email'),
  'member',
  pg_catalog.encode(
    extensions.digest(
      pg_catalog.convert_to(pg_catalog.repeat('c', 64), 'UTF8'),
      'sha256'
    ),
    'hex'
  ),
  current_setting('clyvora.employee_link.owner')::uuid
);
SELECT public.create_organization_invitation(
  current_setting('clyvora.employee_link.organization')::uuid,
  current_setting('clyvora.employee_link.conflict_email'),
  'member',
  pg_catalog.encode(
    extensions.digest(
      pg_catalog.convert_to(pg_catalog.repeat('d', 64), 'UTF8'),
      'sha256'
    ),
    'hex'
  ),
  current_setting('clyvora.employee_link.owner')::uuid
);
RESET ROLE;

SELECT pg_catalog.set_config(
  'request.jwt.claim.sub',
  current_setting('clyvora.employee_link.invitee'),
  true
);
SELECT pg_catalog.set_config(
  'request.jwt.claims',
  pg_catalog.jsonb_build_object(
    'sub', current_setting('clyvora.employee_link.invitee'),
    'role', 'authenticated'
  )::text,
  true
);
SELECT extensions.is(
  (SELECT employee.user_id
   FROM public.employees AS employee
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.work_email = current_setting('clyvora.employee_link.email')),
  NULL::uuid,
  'employee record is not linked before the invitation is accepted'
);
SELECT extensions.is(
  public.is_organization_member(
    current_setting('clyvora.employee_link.organization')::uuid
  ) AND EXISTS (
    SELECT 1
    FROM public.organization_memberships AS membership
    WHERE membership.organization_id =
      current_setting('clyvora.employee_link.organization')::uuid
      AND membership.user_id =
        current_setting('clyvora.employee_link.invitee')::uuid
  ),
  false,
  'invitee has no organization access before acceptance'
);

SELECT pg_catalog.set_config(
  'request.jwt.claim.sub',
  current_setting('clyvora.employee_link.invitee'),
  true
);
SET LOCAL ROLE authenticated;
SELECT public.accept_organization_invitation(pg_catalog.repeat('a', 64));
RESET ROLE;

SELECT extensions.is(
  (SELECT employee.user_id
   FROM public.employees AS employee
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.work_email = current_setting('clyvora.employee_link.email')),
  current_setting('clyvora.employee_link.invitee')::uuid,
  'acceptance links the employee to the authenticated invitee'
);
SELECT extensions.is(
  (SELECT organization_role.role_key
   FROM public.organization_memberships AS membership
   JOIN public.organization_roles AS organization_role
     ON organization_role.organization_id = membership.organization_id
    AND organization_role.id = membership.role_id
   WHERE membership.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND membership.user_id =
       current_setting('clyvora.employee_link.invitee')::uuid),
  'member',
  'the linked employee displays the role assigned by organization membership'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.employees AS employee
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.work_email = current_setting('clyvora.employee_link.email')),
  1::bigint,
  'acceptance does not create a duplicate employee record'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_memberships AS membership
   WHERE membership.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND membership.user_id =
       current_setting('clyvora.employee_link.invitee')::uuid),
  1::bigint,
  'acceptance creates exactly one organization membership'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_admin_audit AS audit
   WHERE audit.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND audit.action = 'employee_account_linked'
     AND audit.new_values ->> 'employee_id' = (
       SELECT employee.id::text
       FROM public.employees AS employee
       WHERE employee.organization_id =
         current_setting('clyvora.employee_link.organization')::uuid
         AND employee.work_email =
           current_setting('clyvora.employee_link.email')
     )),
  1::bigint,
  'account linking writes exactly one employee-link audit record'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.notifications AS notification
   JOIN public.employees AS employee
     ON notification.target_path = '/app/employees/' || employee.id::text
   WHERE notification.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND notification.event_type = 'employee_event'
     AND employee.work_email =
       current_setting('clyvora.employee_link.email')),
  1::bigint,
  'acceptance emits one legitimate notification for the account link'
);

SELECT pg_catalog.set_config(
  'request.jwt.claim.sub',
  current_setting('clyvora.employee_link.late_invitee'),
  true
);
SELECT pg_catalog.set_config(
  'request.jwt.claims',
  pg_catalog.jsonb_build_object(
    'sub', current_setting('clyvora.employee_link.late_invitee'),
    'role', 'authenticated'
  )::text,
  true
);
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.accept_organization_invitation(pg_catalog.repeat('b', 64))$$,
  '23514'::char(5),
  NULL::text,
  'an invitation cannot be accepted until its matching employee record exists'
);
RESET ROLE;
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_memberships AS membership
   WHERE membership.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND membership.user_id =
       current_setting('clyvora.employee_link.late_invitee')::uuid),
  0::bigint,
  'failed acceptance leaves no organization membership'
);
SELECT extensions.is(
  (SELECT invitation.status
   FROM public.organization_invitations AS invitation
   WHERE invitation.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND invitation.invited_email =
       current_setting('clyvora.employee_link.late_email')
     AND invitation.token_hash = pg_catalog.encode(
       extensions.digest(
         pg_catalog.convert_to(pg_catalog.repeat('b', 64), 'UTF8'),
         'sha256'
       ),
       'hex'
     )),
  'pending',
  'failed acceptance leaves the invitation available for retry'
);

SET LOCAL ROLE service_role;
INSERT INTO public.employees (
  organization_id, employee_number, first_name, last_name, work_email
)
VALUES (
  current_setting('clyvora.employee_link.organization')::uuid,
  'EMP-LINK-2',
  'Late',
  'Employee',
  current_setting('clyvora.employee_link.late_email')
);
RESET ROLE;
SELECT extensions.is(
  (SELECT employee.user_id
   FROM public.employees AS employee
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.work_email =
       current_setting('clyvora.employee_link.late_email')),
  NULL::uuid,
  'employee records added after failed acceptance remain unlinked until retry'
);

SET LOCAL ROLE authenticated;
SELECT public.accept_organization_invitation(pg_catalog.repeat('b', 64));
RESET ROLE;
SELECT extensions.is(
  (SELECT employee.user_id
   FROM public.employees AS employee
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.work_email =
       current_setting('clyvora.employee_link.late_email')),
  current_setting('clyvora.employee_link.late_invitee')::uuid,
  'retrying acceptance after employee creation links the correct account'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.notifications AS notification
   JOIN public.employees AS employee
     ON notification.target_path = '/app/employees/' || employee.id::text
   WHERE notification.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND notification.event_type = 'employee_event'
     AND employee.work_email =
       current_setting('clyvora.employee_link.late_email')),
  2::bigint,
  'employee creation and account linking each emit one notification'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.notifications AS notification
   JOIN public.employees AS employee
     ON notification.target_path = '/app/employees/' || employee.id::text
   WHERE notification.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND notification.event_type = 'employee_event'
     AND notification.title = 'Employee record created'
     AND employee.work_email =
       current_setting('clyvora.employee_link.late_email')),
  1::bigint,
  'employee creation notification is preserved once'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.notifications AS notification
   JOIN public.employees AS employee
     ON notification.target_path = '/app/employees/' || employee.id::text
   WHERE notification.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND notification.event_type = 'employee_event'
     AND notification.title = 'Employee record updated'
     AND employee.work_email =
       current_setting('clyvora.employee_link.late_email')),
  1::bigint,
  'account-link notification is preserved once'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_admin_audit AS audit
   WHERE audit.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND audit.action = 'employee_account_linked'
     AND audit.new_values ->> 'employee_id' = (
       SELECT employee.id::text
       FROM public.employees AS employee
       WHERE employee.organization_id =
         current_setting('clyvora.employee_link.organization')::uuid
         AND employee.work_email =
           current_setting('clyvora.employee_link.late_email')
     )),
  1::bigint,
  'retry acceptance retains exactly one account-link audit record'
);

SELECT pg_catalog.set_config(
  'request.jwt.claim.sub',
  current_setting('clyvora.employee_link.terminated_invitee'),
  true
);
SELECT pg_catalog.set_config(
  'request.jwt.claims',
  pg_catalog.jsonb_build_object(
    'sub', current_setting('clyvora.employee_link.terminated_invitee'),
    'role', 'authenticated'
  )::text,
  true
);
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.accept_organization_invitation(pg_catalog.repeat('c', 64))$$,
  '23514'::char(5),
  NULL::text,
  'terminated employees cannot be linked during acceptance'
);
RESET ROLE;
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_memberships AS membership
   WHERE membership.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND membership.user_id =
       current_setting('clyvora.employee_link.terminated_invitee')::uuid),
  0::bigint,
  'terminated employee rejection rolls back membership creation'
);
SELECT extensions.is(
  (SELECT invitation.status
   FROM public.organization_invitations AS invitation
   WHERE invitation.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND invitation.invited_email =
       current_setting('clyvora.employee_link.terminated_email')),
  'pending',
  'terminated employee rejection leaves the invitation pending'
);

SELECT pg_catalog.set_config(
  'request.jwt.claim.sub',
  current_setting('clyvora.employee_link.conflict_invitee'),
  true
);
SELECT pg_catalog.set_config(
  'request.jwt.claims',
  pg_catalog.jsonb_build_object(
    'sub', current_setting('clyvora.employee_link.conflict_invitee'),
    'role', 'authenticated'
  )::text,
  true
);
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.accept_organization_invitation(pg_catalog.repeat('d', 64))$$,
  '23505'::char(5),
  NULL::text,
  'an employee already linked to another account cannot be reassigned by acceptance'
);
RESET ROLE;
SELECT extensions.is(
  (SELECT employee.user_id
   FROM public.employees AS employee
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.work_email =
       current_setting('clyvora.employee_link.conflict_email')),
  current_setting('clyvora.employee_link.owner')::uuid,
  'a conflicting employee account link is preserved'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_memberships AS membership
   WHERE membership.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND membership.user_id =
       current_setting('clyvora.employee_link.conflict_invitee')::uuid),
  0::bigint,
  'conflicting employee link rejection rolls back membership creation'
);
SELECT extensions.is(
  (SELECT invitation.status
   FROM public.organization_invitations AS invitation
   WHERE invitation.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND invitation.invited_email =
       current_setting('clyvora.employee_link.conflict_email')),
  'pending',
  'conflicting employee link rejection leaves the invitation pending'
);

SELECT pg_catalog.set_config(
  'request.jwt.claim.sub',
  current_setting('clyvora.employee_link.owner'),
  true
);
SELECT pg_catalog.set_config(
  'request.jwt.claims',
  pg_catalog.jsonb_build_object(
    'sub', current_setting('clyvora.employee_link.owner'),
    'role', 'authenticated'
  )::text,
  true
);
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config(
  'clyvora.employee_link.other_organization',
  public.create_organization(
    'Employee Invitation Link Isolation Test',
    'employee-link-isolation-' ||
      pg_catalog.replace(gen_random_uuid()::text, '-', '')
  )::text,
  true
);
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT public.create_organization_invitation(
  current_setting('clyvora.employee_link.other_organization')::uuid,
  current_setting('clyvora.employee_link.email'),
  'member',
  pg_catalog.encode(
    extensions.digest(
      pg_catalog.convert_to(pg_catalog.repeat('e', 64), 'UTF8'),
      'sha256'
    ),
    'hex'
  ),
  current_setting('clyvora.employee_link.owner')::uuid
);
RESET ROLE;
SELECT pg_catalog.set_config(
  'request.jwt.claim.sub',
  current_setting('clyvora.employee_link.invitee'),
  true
);
SELECT pg_catalog.set_config(
  'request.jwt.claims',
  pg_catalog.jsonb_build_object(
    'sub', current_setting('clyvora.employee_link.invitee'),
    'role', 'authenticated'
  )::text,
  true
);
SET LOCAL ROLE authenticated;
SELECT extensions.throws_ok(
  $$SELECT public.accept_organization_invitation(pg_catalog.repeat('e', 64))$$,
  '23514'::char(5),
  NULL::text,
  'an employee email in another organization cannot satisfy the match'
);
RESET ROLE;
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_memberships AS membership
   WHERE membership.organization_id =
     current_setting('clyvora.employee_link.other_organization')::uuid
     AND membership.user_id =
       current_setting('clyvora.employee_link.invitee')::uuid),
  0::bigint,
  'cross-organization match failure grants no membership'
);
SELECT extensions.is(
  (SELECT employee.user_id
   FROM public.employees AS employee
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.work_email = current_setting('clyvora.employee_link.email')),
  current_setting('clyvora.employee_link.invitee')::uuid,
  'cross-organization acceptance does not alter the original employee link'
);

SET LOCAL ROLE service_role;
INSERT INTO public.employees (
  organization_id, employee_number, first_name, last_name, work_email
)
VALUES
  (
    current_setting('clyvora.employee_link.organization')::uuid,
    'EMP-LINK-BACKFILL-1',
    'Unique',
    'History',
    'employee-link-backfill-unique@example.test'
  ),
  (
    current_setting('clyvora.employee_link.organization')::uuid,
    'EMP-LINK-BACKFILL-2',
    'Ambiguous',
    'History',
    'employee-link-backfill-ambiguous@example.test'
  ),
  (
    current_setting('clyvora.employee_link.organization')::uuid,
    'EMP-LINK-BACKFILL-CONFLICT',
    'Already',
    'Linked',
    'employee-link-backfill-conflict@example.test'
  );
INSERT INTO public.organization_invitations (
  organization_id, invited_email, role_key, token_hash, status,
  invited_by, accepted_by, accepted_at
)
VALUES
  (
    current_setting('clyvora.employee_link.organization')::uuid,
    'employee-link-backfill-unique@example.test',
    'member',
    pg_catalog.repeat('f', 64),
    'accepted',
    current_setting('clyvora.employee_link.owner')::uuid,
    current_setting('clyvora.employee_link.backfill_invitee')::uuid,
    pg_catalog.now()
  ),
  (
    current_setting('clyvora.employee_link.organization')::uuid,
    'employee-link-backfill-ambiguous@example.test',
    'member',
    pg_catalog.repeat('1', 64),
    'accepted',
    current_setting('clyvora.employee_link.owner')::uuid,
    current_setting('clyvora.employee_link.owner')::uuid,
    pg_catalog.now()
  ),
  (
    current_setting('clyvora.employee_link.organization')::uuid,
    'employee-link-backfill-ambiguous@example.test',
    'member',
    pg_catalog.repeat('2', 64),
    'accepted',
    current_setting('clyvora.employee_link.owner')::uuid,
    current_setting('clyvora.employee_link.invitee')::uuid,
    pg_catalog.now()
  ),
  (
    current_setting('clyvora.employee_link.organization')::uuid,
    'employee-link-backfill-conflict@example.test',
    'member',
    pg_catalog.repeat('3', 64),
    'accepted',
    current_setting('clyvora.employee_link.owner')::uuid,
    current_setting('clyvora.employee_link.invitee')::uuid,
    pg_catalog.now()
  );
RESET ROLE;

-- Exercise the same backfill routine invoked by both invitation migrations.
SELECT public.backfill_accepted_invitation_employee_links();

SELECT extensions.is(
  (SELECT employee.user_id
   FROM public.employees AS employee
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.work_email =
       'employee-link-backfill-unique@example.test'),
  current_setting('clyvora.employee_link.backfill_invitee')::uuid,
  'backfill links a single accepted invitation with a current membership'
);
SELECT extensions.is(
  (SELECT employee.user_id
   FROM public.employees AS employee
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.work_email =
       'employee-link-backfill-ambiguous@example.test'),
  NULL::uuid,
  'backfill leaves multiple accepted invitation matches unlinked'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_admin_audit AS audit
   JOIN public.employees AS employee
     ON audit.new_values ->> 'employee_id' = employee.id::text
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.work_email =
       'employee-link-backfill-unique@example.test'
     AND audit.action = 'employee_account_linked'),
  1::bigint,
  'unambiguous backfill emits one account-link audit event'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.notifications AS notification
   JOIN public.employees AS employee
     ON notification.target_path = '/app/employees/' || employee.id::text
   WHERE notification.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND notification.event_type = 'employee_event'
     AND notification.title = 'Employee record updated'
     AND employee.work_email =
       'employee-link-backfill-unique@example.test'),
  1::bigint,
  'unambiguous backfill emits one employee update notification'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.organization_admin_audit AS audit
   JOIN public.employees AS employee
     ON audit.new_values ->> 'employee_id' = employee.id::text
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.work_email =
       'employee-link-backfill-ambiguous@example.test'
     AND audit.action = 'employee_account_linked'),
  0::bigint,
  'ambiguous backfill emits no account-link audit event'
);
SELECT extensions.is(
  (SELECT employee.user_id
   FROM public.employees AS employee
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.work_email =
       'employee-link-backfill-conflict@example.test'),
  NULL::uuid,
  'backfill leaves an employee unlinked when the accepted account is already assigned'
);
SELECT extensions.is(
  (SELECT pg_catalog.count(*)
   FROM public.employees AS employee
   WHERE employee.organization_id =
     current_setting('clyvora.employee_link.organization')::uuid
     AND employee.user_id =
       current_setting('clyvora.employee_link.invitee')::uuid),
  1::bigint,
  'backfill preserves the existing employee link without creating a duplicate'
);

SELECT * FROM extensions.finish();
ROLLBACK;
