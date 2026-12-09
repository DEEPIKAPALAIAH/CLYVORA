# CLYVORA database

This directory contains the PostgreSQL schema and deployment guidance for CLYVORA. The initial migration is designed for Supabase Auth and Postgres Row Level Security (RLS). The migrations have been applied to the local development database, and the latest local pgTAP run passed all 165 assertions. This is local validation only and does not establish production readiness.

## Data model

- `organizations` is the tenant boundary. Every tenant-owned row carries an `organization_id`.
- `profiles` extends `auth.users` with user-editable profile fields. One profile can participate in multiple organizations.
- `organization_roles` and `role_permissions` define an organization-scoped RBAC catalog. `permissions` is a shared, seeded permission catalog.
- `organization_memberships` associates a profile with one role in an organization.
- `departments` and `employees` are tenant-scoped. An employee may optionally map to an organization member; department and manager references are constrained to the same organization.
- `department_management_assignments` scopes Managers to departments; its composite foreign keys require both the department and assigned Manager to belong to the same organization.
- `projects` and `project_memberships` are tenant-scoped. Projects include a department, priority, business status, and separate archive metadata. Project membership references an existing organization membership.
- `tasks` reference a project and optional parent task in the same organization and project. An assignee must be a member of that project. Parent validation rejects self-parenting and cycles.

Composite foreign keys deliberately include `organization_id` (and, where needed, `project_id`) so that a row cannot reference a parent record in another tenant. Tenant IDs are immutable after insert. Indexes support common tenant-first lookups, membership checks, status filters, and case-insensitive duplicate detection.

## Authorization model

RLS is enabled on every application table in the migration. Client access requires the Supabase `authenticated` role; the `anon` role receives no table grants.

| Data | Read | Write |
| --- | --- | --- |
| Organizations | Organization members | `organization:manage` |
| Profiles | Self and colleagues sharing an organization | Own profile only |
| Roles, role permissions, memberships | Organization members | No direct client writes |
| Departments, employees | Organization read permission; Managers are limited to assigned departments | Owner/Admin organization-wide; Managers only within assigned departments |
| Projects | Project members; Owner/Admin organization-wide; Managers within assigned departments/projects | Owner/Admin organization-wide; project Owner/Manager; assigned Department Manager |
| Project memberships | Project members and authorized project managers | Owner/Admin; project Owner/Manager; Team Leader can maintain contributor/viewer assignments only |
| Tasks | Project members within their organization RLS scope | Owner/Admin, project Owner/Manager, assigned Team Leader; Employee can update only their own assigned tasks, never as a Viewer |

Organization roles are `owner`, `admin`, `manager`, `team_leader`, and `member` (displayed as Employee). Owner has full control. Admin has organization operational/settings permissions but cannot manage memberships, transfer organization ownership, or change organization roles. Manager's department scope is explicitly recorded in `department_management_assignments`. Team Leader has no organization-wide management rights. Employee receives read access and may update only their own assigned tasks in a project where they are a non-Viewer member.

Organization roles and project roles are separate. Project roles are `owner`, `manager`, `team_leader`, `lead`, `contributor`, and `viewer`. A project Team Leader assignment is valid only when the target also has the organization Team Leader role. Legacy `lead` memberships and `lead_employee_id` values are preserved but do not grant new project-management authority. Existing projects are not automatically assigned a project Owner or Manager; an organization Owner/Admin must explicitly establish those assignments when needed. New projects are created through `public.create_project(...)`, which validates the caller, department scope, organization membership of the optional manager, and creates the project-owner membership atomically.

Project statuses are Planning (`planned`), Active (`active`), On Hold (`on_hold`), Completed (`completed`), and Cancelled (`cancelled`). Archiving is a separate lifecycle state (`archived`) with `archived_at` and `archived_by`; the existing archive status and project membership records are retained. The `public.get_project_progress(p_organization_id)` function is the shared source for progress: count non-cancelled leaf tasks only, excluding parent tasks with eligible children. Projects with no eligible tasks have 0% progress. The function runs as the caller and its results remain constrained by project/task RLS.

The RLS helper functions are `SECURITY DEFINER`, use an empty `search_path`, and are granted only to `authenticated`. They return authorization checks rather than arbitrary rows. Direct client inserts/updates/deletes to roles and organization memberships are intentionally not granted; this prevents a client from assigning itself an elevated role. `service_role` bypasses RLS, so its secret must remain server-side and must never be embedded in the browser app.

Tasks cannot be moved between projects through direct table updates. The `public.reassign_task(p_task_id, p_destination_project_id)` RPC requires both `tasks:manage` and `projects:manage`, verifies that the destination is in the task's existing organization, and checks that any assignee belongs to the destination project. It transfers only a standalone task (no parent and no subtasks); moving a task tree requires a separately designed atomic workflow. This restriction prevents partial tree moves and cross-organization reassignment.

Parent-task changes are checked by a trigger that locks the project while validating the ancestor chain. The composite foreign key independently requires parent and child to share both organization and project.

## Organization onboarding and role assignments

An authenticated client creates a tenant by calling `public.create_organization(p_name, p_slug)` through Supabase RPC. The function validates the name and slug, creates the organization, seeds the five built-in roles and their permissions, creates the caller's profile if needed, and inserts the caller as the initial owner in one transaction. Any failure rolls the transaction back. A globally unique, lowercase slug is required.

`public.set_organization_member_role(...)` is the controlled organization-role workflow. It requires the caller to have membership-management permission, rejects self-role changes, and handles owner transfer through the database function rather than direct membership updates. Direct client writes to organization role and membership tables remain unavailable. Project Owner, Manager, and organization-role assignment workflows use separate restricted RPCs.

The onboarding RPC currently permits any authenticated user to create an organization; add product-specific eligibility and rate limits before exposing it broadly.

## Organization invitations

Only an organization Owner can invite members. The `/app/members` page offers the non-owner organization roles (Admin, Manager, Team Leader, and Employee); invitation acceptance cannot create an Owner or grant project membership. Project roles remain separately managed on each project.

The browser calls the `invite-organization-member` Edge Function with the current user JWT. The function revalidates the caller and membership-management permission, creates the invitation through a restricted RPC, and uses Supabase Auth's server-side invitation API. The service-role key is read only from the Edge Function environment and is never part of the browser bundle. The database stores only a SHA-256 token digest, expires invitations after seven days, enforces one pending invitation per organization/email, and accepts only when the authenticated account has the invited, confirmed email. New accounts must set a password before acceptance. Invitation acceptance, cancellation and membership insertion are transactional and tenant-scoped.

If the email already belongs to a Supabase Auth account, Auth cannot send a second account invitation. The Owner receives a one-time acceptance link to deliver directly; the recipient must sign in as the exact invited email. Revoke the invitation if that link was shared incorrectly. The raw link is shown only in the Owner's current browser state and is not stored in the database.

For local development, Supabase's local SMTP capture is enabled in `config.jsonc`; inspect the message in the local email testing UI. The Edge Function uses `http://localhost:5173` as its local redirect default. Before deployment, configure the non-secret `APP_URL` Edge Function variable to the exact HTTPS application origin, allow that URL in Supabase Auth redirect settings, configure production Auth SMTP, and deploy the function. Do not put a service-role key in `src/.env.local`, any Vite variable, or frontend code.

### Production Auth requirements

Local development keeps `auth.email.enable_confirmations = false` and `minimum_password_length = 6` in `config.jsonc` for local Mailpit testing convenience only. Before any non-local or production deployment:

- Enable email confirmation (`enable_confirmations = true`) so unverified accounts cannot satisfy `email_confirmed_at IS NOT NULL` checks during onboarding or invitation acceptance.
- Enforce `minimum_password_length >= 8` and `password_requirements` (at minimum `letters_digits`) in Supabase Auth settings to match frontend Zod password rules.
- Set `site_url` and `additional_redirect_urls` to exact HTTPS production origins, matching the Edge Function's `APP_URL` environment variable.
- Keep `create_organization_invitation` and `mark_organization_invitation_existing_account` restricted to `service_role` (invoked only by `invite-organization-member` after verifying caller JWT and `memberships:manage`).

## Browser authentication and onboarding

The React client uses Supabase email/password authentication. Auth state is restored on application load and observed through Supabase Auth events; the Supabase client keeps sessions persistent and refreshes tokens. Sign-up email links return to the current app origin. Local Auth redirects are allow-listed for Vite's `http://localhost:5173` and `http://127.0.0.1:5173` development origins. Update the Auth redirect allow-list for the deployed app domain before enabling hosted email confirmation. The Vite configuration loads the existing `src/.env.local` file, which should contain only the public `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` values. Never place a service-role key in the browser app.

Sign-up stores the supplied full name in Supabase Auth user metadata. Organization onboarding creates or updates the caller's own `profiles.display_name` under the profile RLS policy, then calls `public.create_organization(p_name, p_slug)`; it does not directly insert organizations, roles, permissions, or memberships. The RPC creates the owner membership atomically. If email confirmation is enabled, the user must confirm and sign in before onboarding.

For organization selection, the client reads the current user's memberships and then fetches the corresponding organizations. Both reads remain subject to the migration's RLS policies. The selected organization is UI state only; it is not an authorization claim, and database access must continue to rely on RLS.

## Migration workflow

1. Review the SQL and architecture decisions in this directory.
2. Install/use the Supabase CLI for the project and link the intended Supabase project only after approval.
3. Validate locally first (for example, run Supabase local development and `supabase db reset`, then `supabase db lint` if supported by the installed CLI). Add authenticated-user tests for cross-tenant reads/writes, project scoping, onboarding, role escalation, cross-project transfer authorization, and self/indirect/cross-tenant task-parent attempts before production.
4. Review the generated diff and test results. Apply to a non-production project before production deployment.
5. Apply the migration using the approved Supabase workflow. Do not paste database credentials or service-role keys into source control, chat, or client-side environment variables.

The initial, Phase 6 project-management, and organization-invitation migrations have been applied to the local database. The local pgTAP suite covers tenant isolation, project lifecycle/permissions, task behavior, and invitation authorization and acceptance; the latest run passed 165 assertions. No remote migration was performed. Before production use, verify behavior against the actual Supabase/PostgreSQL version, test every RLS policy under representative JWT claims, review SQL grants and `SECURITY DEFINER` ownership, configure Auth SMTP and the invitation redirect URL, and establish backup/rollback procedures. This schema and client flow are not a production security certification.
