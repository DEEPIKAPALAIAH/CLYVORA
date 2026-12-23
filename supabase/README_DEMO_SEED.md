# CLYVORA Demo Data Seed Guide

## Overview
This guide explains how to safely populate demo data in CLYVORA using `supabase/seed_clyvora_demo.sql` to test the **Task Monitoring Agent** (`task-monitor-agent`) and **Automatic Report Generation Agent** (`report-generation-agent`).

## Schema & Safety Notes
- **Organization Isolation**: The script automatically targets the first existing organization in `public.organizations` and does **not** delete or overwrite any existing data.
- **No Fake Auth Users**: `public.employees.user_id` is nullable, so the 15 demo employees are inserted with `user_id = NULL` (no `auth.users` rows or fake UUIDs are created).
- **Task Assignees**: `public.tasks.assignee_user_id` has a composite foreign key to `public.project_memberships (organization_id, project_id, user_id)`. The script assigns tasks to the existing organization member (if one exists) after ensuring their `project_memberships` row exists; otherwise `assignee_user_id` is `NULL`.
- **Designation Note**: `public.employees` does not have a `designation` column in the current schema; demo employees are mapped to their departments and identified by `DEMO-EMP-001` through `DEMO-EMP-015`.
- **Idempotency**: Safe to run multiple times (`ON CONFLICT DO NOTHING` / `WHERE NOT EXISTS`).

## Summary of Created Records
| Table | Count | Details |
| :--- | :--- | :--- |
| `public.departments` | 4 | Engineering, Marketing, HR, Finance |
| `public.employees` | 15 | `DEMO-EMP-001` to `DEMO-EMP-015` |
| `public.projects` | 4 | CLYVORA Platform Development, Customer Portal Launch, Digital Marketing Campaign, Employee Management System |
| `public.tasks` | 40 | 10 per project; covers `todo`, `in_progress`, `blocked`, `done`, `cancelled` and `low`, `normal`, `high`, `urgent` |

## AI Monitoring Scenarios Included
- **Overdue tasks**: Tasks with `due_at < now()` in `todo` / `in_progress`
- **Blocked tasks**: 4 tasks with `status = 'blocked'`
- **Stale tasks**: `in_progress` tasks with `updated_at < now() - interval '3 days'`
- **Project deadline risk**: *CLYVORA Platform Development* (`ends_on` in 4 days) and *Customer Portal Launch* (`ends_on` in 6 days)

## How to Run Safely
1. Open your Supabase Dashboard **SQL Editor** (or run via `psql` against your target database).
2. Paste and execute `supabase/seed_clyvora_demo.sql`.
3. Run the validation query below to verify counts.

## Validation Query
```sql
SELECT
  o.name AS organization_name,
  (SELECT count(*) FROM public.departments d WHERE d.organization_id = o.id) AS departments_count,
  (SELECT count(*) FROM public.employees e WHERE e.organization_id = o.id AND e.employee_number LIKE 'DEMO-EMP-%') AS demo_employees_count,
  (SELECT count(*) FROM public.projects p WHERE p.organization_id = o.id AND p.description LIKE '[DEMO]%') AS demo_projects_count,
  (SELECT count(*) FROM public.tasks t WHERE t.organization_id = o.id AND t.title LIKE '[DEMO]%') AS demo_tasks_count
FROM public.organizations o
ORDER BY o.created_at ASC
LIMIT 1;
```
