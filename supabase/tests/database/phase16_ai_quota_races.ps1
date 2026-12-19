$ErrorActionPreference = 'Stop'

$containers = @(& docker ps --filter 'name=supabase_db_CLYVORA' --format '{{.Names}}')
if ($LASTEXITCODE -ne 0 -or $containers.Count -eq 0) {
  throw 'The local CLYVORA Supabase database container is not running.'
}
$containerName = $containers[0].Trim()
$ownerId = [guid]::NewGuid().ToString()
$memberId = [guid]::NewGuid().ToString()
$organizationA = $null
$organizationB = $null
$jobIds = @()
$applicationName = 'ai_quota_race_' + [guid]::NewGuid().ToString('N').Substring(0, 8)

function Invoke-LocalPsql([string]$Sql) {
  $output = $Sql | & docker exec -i $containerName psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres -A -t 2>&1
  $exitCode = $LASTEXITCODE
  $text = ($output | Out-String).Trim()
  if ($exitCode -ne 0) {
    throw "Local PostgreSQL command failed: $text"
  }
  return $text
}

function Start-AttemptSession([string]$Application, [string]$JobId, [string]$ActorId) {
  return Start-Job -ArgumentList $containerName, $Application, $JobId, $ActorId -ScriptBlock {
    param($DatabaseContainer, $SessionName, $ProcessingJobId, $Actor)
    $sql = @"
SELECT pg_catalog.set_config('application_name', '$SessionName', false);
\set VERBOSITY verbose
BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
SELECT pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);
SET LOCAL lock_timeout = '20s';
SELECT public.claim_ai_job_from_edge('$ProcessingJobId'::uuid, '$Actor'::uuid);
SELECT public.start_ai_job_attempt_from_edge('$ProcessingJobId'::uuid, '$Actor'::uuid);
SELECT pg_catalog.pg_sleep(2);
COMMIT;
"@
    $result = $sql | & docker exec -i $DatabaseContainer psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -A -t 2>&1
    [pscustomobject]@{
      ExitCode = $LASTEXITCODE
      Output = ($result | Out-String).Trim()
    }
  }
}

function Wait-ForQuotaLock([string]$SessionName, $SessionA, $SessionB) {
  for ($attempt = 0; $attempt -lt 40; $attempt++) {
    $count = Invoke-LocalPsql "SELECT count(*) FROM pg_catalog.pg_stat_activity WHERE application_name = '$SessionName' AND wait_event_type = 'Lock';"
    if ([int]$count -gt 0) { return $true }
    if ($SessionA.State -ne 'Running' -or $SessionB.State -ne 'Running') { return $false }
    Start-Sleep -Milliseconds 100
  }
  return $false
}

function Assert-QuotaRace(
  [string]$Name,
  [string]$JobOne,
  [string]$ActorOne,
  [string]$JobTwo,
  [string]$ActorTwo,
  [string]$ExpectedCode
) {
  $sessionAName = $applicationName + '_' + $Name + '_a'
  $sessionBName = $applicationName + '_' + $Name + '_b'
  $sessionA = Start-AttemptSession $sessionAName $JobOne $ActorOne
  Start-Sleep -Milliseconds 250
  $sessionB = Start-AttemptSession $sessionBName $JobTwo $ActorTwo
  try {
    $observedLock = Wait-ForQuotaLock $sessionBName $sessionA $sessionB
    Wait-Job -Job @($sessionA, $sessionB) | Out-Null
    $resultA = Receive-Job -Job $sessionA
    $resultB = Receive-Job -Job $sessionB
    if (-not $observedLock) {
      throw "The competing $Name request did not wait on its shared quota lock."
    }
    if ($resultA.ExitCode -ne 0) {
      throw "The first $Name request failed: $($resultA.Output)"
    }
    if ($resultB.ExitCode -eq 0 -or $resultB.Output -notmatch $ExpectedCode) {
      throw "The $Name race did not reject the second request with $ExpectedCode`: $($resultB.Output)"
    }
  } finally {
    Wait-Job -Job @($sessionA, $sessionB) -ErrorAction SilentlyContinue | Out-Null
    Remove-Job -Job @($sessionA, $sessionB) -Force -ErrorAction SilentlyContinue
  }
}

$originalPolicy = $null
try {
  $originalPolicy = Invoke-LocalPsql @"
SELECT requests_per_user_per_hour::text || ':' ||
       requests_per_organization_per_hour::text || ':' ||
       concurrent_jobs_per_user::text || ':' ||
       concurrent_jobs_per_organization::text
FROM public.ai_usage_policy WHERE singleton;
"@

  $setupSql = @"
BEGIN;
INSERT INTO auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) VALUES
  ('$ownerId', 'authenticated', 'authenticated',
   'ai-quota-owner-$ownerId@example.test', '', pg_catalog.now(),
   '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb,
   pg_catalog.now(), pg_catalog.now()),
  ('$memberId', 'authenticated', 'authenticated',
   'ai-quota-member-$memberId@example.test', '', pg_catalog.now(),
   '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb,
   pg_catalog.now(), pg_catalog.now());
SELECT pg_catalog.set_config('request.jwt.claim.sub', '$ownerId', true);
SELECT pg_catalog.set_config('request.jwt.claims', pg_catalog.jsonb_build_object('sub', '$ownerId', 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
SELECT public.create_organization('AI quota race A', 'ai-quota-a-$($ownerId.Replace('-', '').Substring(0, 12))') AS org_a \gset
SELECT public.create_organization('AI quota race B', 'ai-quota-b-$($ownerId.Replace('-', '').Substring(0, 12))') AS org_b \gset
RESET ROLE;
INSERT INTO public.profiles (user_id) VALUES ('$memberId');
INSERT INTO public.organization_memberships (organization_id, user_id, role_id)
SELECT :'org_a'::uuid, '$memberId'::uuid, role.id
FROM public.organization_roles AS role
WHERE role.organization_id = :'org_a'::uuid AND role.role_key = 'member';
INSERT INTO public.projects (organization_id, name)
VALUES (:'org_a'::uuid, 'AI quota race project A') RETURNING id AS project_a \gset
INSERT INTO public.projects (organization_id, name)
VALUES (:'org_b'::uuid, 'AI quota race project B') RETURNING id AS project_b \gset
INSERT INTO public.project_memberships (organization_id, project_id, user_id, project_role)
VALUES (:'org_a'::uuid, :'project_a'::uuid, '$memberId'::uuid, 'contributor');

SELECT pg_catalog.set_config('request.jwt.claim.sub', '$ownerId', true);
SELECT pg_catalog.set_config('request.jwt.claims', pg_catalog.jsonb_build_object('sub', '$ownerId', 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
SELECT (public.create_ai_job_idempotent(:'org_a'::uuid, :'project_a'::uuid, 'image_qa', 'User quota race in organization A', gen_random_uuid(), repeat('a', 64))->>'job_id') AS user_job_a \gset
SELECT (public.create_ai_job_idempotent(:'org_b'::uuid, :'project_b'::uuid, 'image_qa', 'User quota race in organization B', gen_random_uuid(), repeat('a', 64))->>'job_id') AS user_job_b \gset
SELECT (public.create_ai_job_idempotent(:'org_a'::uuid, :'project_a'::uuid, 'image_qa', 'Organization quota race for owner', gen_random_uuid(), repeat('a', 64))->>'job_id') AS org_job_owner \gset
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '$memberId', true);
SELECT pg_catalog.set_config('request.jwt.claims', pg_catalog.jsonb_build_object('sub', '$memberId', 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
SELECT (public.create_ai_job_idempotent(:'org_a'::uuid, :'project_a'::uuid, 'image_qa', 'Organization quota race for member', gen_random_uuid(), repeat('a', 64))->>'job_id') AS org_job_member \gset
RESET ROLE;
UPDATE public.ai_jobs SET status = 'uploaded'
WHERE id IN (:'user_job_a'::uuid, :'user_job_b'::uuid, :'org_job_owner'::uuid, :'org_job_member'::uuid);
COMMIT;
\echo ORG_A=:org_a
\echo ORG_B=:org_b
\echo USER_JOB_A=:user_job_a
\echo USER_JOB_B=:user_job_b
\echo ORG_JOB_OWNER=:org_job_owner
\echo ORG_JOB_MEMBER=:org_job_member
"@
  $setupOutput = Invoke-LocalPsql $setupSql
  foreach ($entry in @(
    @{ Pattern = 'ORG_A=([0-9a-fA-F-]{36})'; Name = 'organizationA' },
    @{ Pattern = 'ORG_B=([0-9a-fA-F-]{36})'; Name = 'organizationB' },
    @{ Pattern = 'USER_JOB_A=([0-9a-fA-F-]{36})'; Name = 'userJobA' },
    @{ Pattern = 'USER_JOB_B=([0-9a-fA-F-]{36})'; Name = 'userJobB' },
    @{ Pattern = 'ORG_JOB_OWNER=([0-9a-fA-F-]{36})'; Name = 'orgJobOwner' },
    @{ Pattern = 'ORG_JOB_MEMBER=([0-9a-fA-F-]{36})'; Name = 'orgJobMember' }
  )) {
    $match = [regex]::Match($setupOutput, $entry.Pattern)
    if (-not $match.Success) { throw "Missing $($entry.Name) from test fixtures: $setupOutput" }
    Set-Variable -Name $entry.Name -Value $match.Groups[1].Value
  }
  $jobIds = @($userJobA, $userJobB, $orgJobOwner, $orgJobMember)

  Invoke-LocalPsql @"
UPDATE public.ai_usage_policy
SET requests_per_user_per_hour = 1,
    requests_per_organization_per_hour = 100,
    concurrent_jobs_per_user = 10,
    concurrent_jobs_per_organization = 10
WHERE singleton;
"@ | Out-Null
  Assert-QuotaRace 'user_hourly' $userJobB $ownerId $userJobA $ownerId 'AI_USER_HOURLY_LIMIT'

  Invoke-LocalPsql @"
UPDATE public.ai_usage_policy
SET requests_per_user_per_hour = 100,
    requests_per_organization_per_hour = 1
WHERE singleton;
"@ | Out-Null
  Assert-QuotaRace 'organization_hourly' $orgJobOwner $ownerId $orgJobMember $memberId 'AI_ORGANIZATION_HOURLY_LIMIT'
  Write-Output 'AI quota races passed: user hourly requests serialize across organizations; organization requests serialize across users.'
} finally {
  if ($jobIds.Count -gt 0) {
    $ids = ($jobIds | ForEach-Object { "'$_'::uuid" }) -join ','
    Invoke-LocalPsql "DELETE FROM public.ai_processing_attempts WHERE job_id IN ($ids); DELETE FROM public.ai_usage WHERE job_id IN ($ids);" | Out-Null
  }
  if ($organizationA -and $organizationB) {
    Invoke-LocalPsql "DELETE FROM public.organizations WHERE id IN ('$organizationA'::uuid, '$organizationB'::uuid);" | Out-Null
  } else {
    Invoke-LocalPsql "DELETE FROM public.organizations WHERE created_by = '$ownerId'::uuid;" | Out-Null
  }
  Invoke-LocalPsql "DELETE FROM auth.users WHERE id IN ('$ownerId'::uuid, '$memberId'::uuid);" | Out-Null
  if ($originalPolicy) {
    $limits = $originalPolicy -split ':'
    Invoke-LocalPsql "UPDATE public.ai_usage_policy SET requests_per_user_per_hour = $($limits[0]), requests_per_organization_per_hour = $($limits[1]), concurrent_jobs_per_user = $($limits[2]), concurrent_jobs_per_organization = $($limits[3]) WHERE singleton;" | Out-Null
  }
}
