# CLYVORA AI Agents – setup and test

## What is included

- `task-monitor-agent`: checks open tasks for overdue, blocked and stale work, plus projects due within seven days. New findings are saved as idempotent alerts and sent to Owner/Admin notification inboxes.
- `report-generation-agent`: saves daily, weekly or on-demand project health snapshots with task counts, completion percentage, project progress and rule-based delivery insights.
- `agent_runs`, `agent_alerts` and `automated_reports`: organization-scoped tables. Authenticated users can read only when they have `agents:read` or the report permission where applicable. Writes are reserved for the Edge Functions' service role.
- `/app/agents`: dashboard to run both agents and review alerts, reports and execution history.

The report agent currently creates verified, rule-based insights from database metrics. It does not invent narrative or require an external LLM API key. The monitoring agent never changes task or project records.

## Apply the database migration

From the project root, after checking the migration file:

```powershell
npx supabase db push --project-ref YOUR_SUPABASE_PROJECT_REF
```

For a local Supabase stack, use `npx supabase start` and `npx supabase db reset` instead. Do not run both paths against production unintentionally.

## Deploy the two Edge Functions

```powershell
npx supabase functions deploy task-monitor-agent --project-ref YOUR_SUPABASE_PROJECT_REF
npx supabase functions deploy report-generation-agent --project-ref YOUR_SUPABASE_PROJECT_REF
```

The functions use the Supabase-provided `SUPABASE_URL`, `SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY` environment variables. The service-role key is never used in the browser.

## Test manually first

1. Sign in as an organization Owner or Admin.
2. Open **AI Agents** in the CLYVORA sidebar.
3. Run **Task Monitoring Agent**.
4. Generate a daily report, then inspect the alerts, saved report and recent runs.
5. Try with a non-Owner/Admin account; the Edge Function should reject the run unless `agents:run` has explicitly been granted.

## Enable automatic schedules (after manual tests pass)

The functions support scheduled calls, but schedules are not active merely because the functions are deployed. The scheduler calls the functions through the Supabase gateway using a key stored in Vault; the function separately checks `AGENT_CRON_SECRET`. Set a private cron secret first. In PowerShell:

```powershell
$AgentCronSecret = node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"
npx supabase secrets set "AGENT_CRON_SECRET=$AgentCronSecret" --project-ref YOUR_SUPABASE_PROJECT_REF
$AgentCronSecret
```

Copy the printed value privately. In Supabase Dashboard > SQL Editor, create three Vault secrets (replace the placeholders with your actual project URL, the copied cron secret, and the project's Supabase secret/service-role API key). The service key is stored in Vault, not in source code or the browser:

```sql
select vault.create_secret('https://YOUR_PROJECT_REF.supabase.co', 'clyvora_project_url');
select vault.create_secret('PASTE_THE_PRIVATE_CRON_SECRET_HERE', 'clyvora_agent_cron_secret');
select vault.create_secret('PASTE_THE_SUPABASE_SECRET_KEY_HERE', 'clyvora_supabase_secret_key');
```

Then run `supabase/ai-agents-scheduler.sql` in SQL Editor. It schedules task monitoring every 15 minutes, a daily report at 01:00 UTC, and a weekly report on Monday at 01:15 UTC. Adjust the UTC times if needed. Do not paste the secret into source files or commit it.

## Important

- New Owner/Admin role permissions are added by the migration. Existing organizations receive those permissions through the migration's role-permission seed.
- Alerts are de-duplicated by organization and alert key, so the same unchanged condition does not create a new alert every 15 minutes.
- A build of the full uploaded project currently reports existing TypeScript errors in `src/pages/WorkforcePages.tsx` around Zod optional fields. The new AI Agents page did not appear in that error list. Resolve those pre-existing errors and rerun `npm.cmd run build` before deployment.
