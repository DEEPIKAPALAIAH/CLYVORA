-- OPTIONAL: run only after both Edge Functions are deployed and the three
-- Vault secrets below have been created in Supabase Dashboard > SQL Editor.
-- Required Vault secret names:
--   clyvora_project_url       = https://YOUR_PROJECT_REF.supabase.co
--   clyvora_agent_cron_secret = same value configured as AGENT_CRON_SECRET
--   clyvora_supabase_secret_key = the project's Supabase secret/service-role API key
-- The cron secret must be generated privately; never commit its value here.

create extension if not exists pg_cron with schema pg_catalog;
create extension if not exists pg_net with schema extensions;

select cron.schedule(
  'clyvora-task-monitor-every-15-minutes',
  '*/15 * * * *',
  $$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'clyvora_project_url') || '/functions/v1/task-monitor-agent',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-agent-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'clyvora_agent_cron_secret'),
      'apikey', (select decrypted_secret from vault.decrypted_secrets where name = 'clyvora_supabase_secret_key')
    ),
    body := '{}'::jsonb
  );
  $$
);

select cron.schedule(
  'clyvora-daily-project-report',
  '0 1 * * *',
  $$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'clyvora_project_url') || '/functions/v1/report-generation-agent',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-agent-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'clyvora_agent_cron_secret'),
      'apikey', (select decrypted_secret from vault.decrypted_secrets where name = 'clyvora_supabase_secret_key')
    ),
    body := '{"report_type":"daily"}'::jsonb
  );
  $$
);

select cron.schedule(
  'clyvora-weekly-project-report',
  '15 1 * * 1',
  $$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'clyvora_project_url') || '/functions/v1/report-generation-agent',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-agent-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'clyvora_agent_cron_secret'),
      'apikey', (select decrypted_secret from vault.decrypted_secrets where name = 'clyvora_supabase_secret_key')
    ),
    body := '{"report_type":"weekly"}'::jsonb
  );
  $$
);
