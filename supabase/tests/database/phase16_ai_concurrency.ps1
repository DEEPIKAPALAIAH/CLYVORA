$ErrorActionPreference = 'Stop'

$containers = @(& docker ps --filter 'name=supabase_db_CLYVORA' --format '{{.Names}}')
$dockerExitCode = $LASTEXITCODE
if ($dockerExitCode -ne 0 -or $containers.Count -eq 0) {
  throw 'The local CLYVORA Supabase database container is not running.'
}
$containerName = $containers[0].Trim()
$ownerId = [guid]::NewGuid().ToString()
$jobOneId = [guid]::NewGuid().ToString()
$jobTwoId = [guid]::NewGuid().ToString()
$organizationId = $null
$applicationName = 'ai_claim_race_' + [guid]::NewGuid().ToString('N').Substring(0, 8)

function Invoke-LocalPsql([string]$Sql) {
  $output = $Sql | & docker exec -i $containerName psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres -A -t 2>&1
  $exitCode = $LASTEXITCODE
  $text = ($output | Out-String).Trim()
  if ($exitCode -ne 0) {
    throw "Local PostgreSQL command failed: $text"
  }
  return $text
}

function Start-ClaimSession([string]$Application, [string]$JobId) {
  return Start-Job -ArgumentList $containerName, $Application, $JobId, $ownerId -ScriptBlock {
    param($DatabaseContainer, $SessionName, $ProcessingJobId, $ActorId)
    $sql = @"
SELECT pg_catalog.set_config('application_name', '$SessionName', false);
\set VERBOSITY verbose
BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
SELECT pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);
SET LOCAL lock_timeout = '20s';
SELECT public.claim_ai_job_from_edge('$ProcessingJobId'::uuid, '$ActorId'::uuid);
SELECT pg_catalog.pg_sleep(3);
COMMIT;
"@
    $result = $sql | & docker exec -i $DatabaseContainer psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -A -t 2>&1
    [pscustomobject]@{
      ExitCode = $LASTEXITCODE
      Output = ($result | Out-String).Trim()
    }
  }
}

function Wait-ForClaimLock($SessionName, $SessionA, $SessionB) {
  for ($attempt = 0; $attempt -lt 40; $attempt++) {
    $count = Invoke-LocalPsql "SELECT count(*) FROM pg_catalog.pg_stat_activity WHERE application_name = '$SessionName' AND wait_event_type = 'Lock';"
    if ([int]$count -gt 0) { return $true }
    if ($SessionA.State -ne 'Running' -or $SessionB.State -ne 'Running') { return $false }
    Start-Sleep -Milliseconds 100
  }
  return $false
}

try {
  $setupSql = @"
BEGIN;
INSERT INTO auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) VALUES (
  '$ownerId', 'authenticated', 'authenticated',
  'ai-concurrency-$ownerId@example.test', '', pg_catalog.now(),
  '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb,
  pg_catalog.now(), pg_catalog.now()
);
SELECT pg_catalog.set_config('request.jwt.claim.sub', '$ownerId', true);
SELECT pg_catalog.set_config('request.jwt.claims', pg_catalog.jsonb_build_object('sub', '$ownerId', 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
SELECT public.create_organization('Local AI concurrency test', 'ai-race-$($ownerId.Replace('-', '').Substring(0, 12))') AS organization_id \gset
RESET ROLE;
INSERT INTO public.projects (organization_id, name)
VALUES (:'organization_id'::uuid, 'AI concurrency project')
RETURNING id AS project_id \gset
SELECT pg_catalog.set_config('request.jwt.claim.sub', '$ownerId', true);
SELECT pg_catalog.set_config('request.jwt.claims', pg_catalog.jsonb_build_object('sub', '$ownerId', 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
SELECT (public.create_ai_job_idempotent(
  :'organization_id'::uuid, :'project_id'::uuid,
  'image_qa', 'AI concurrency request one', gen_random_uuid(), repeat('a', 64)
)->>'job_id') AS job_one \gset
SELECT (public.create_ai_job_idempotent(
  :'organization_id'::uuid, :'project_id'::uuid,
  'image_qa', 'AI concurrency request two', gen_random_uuid(), repeat('a', 64)
)->>'job_id') AS job_two \gset
RESET ROLE;
UPDATE public.ai_jobs SET status = 'uploaded'
WHERE id IN (:'job_one'::uuid, :'job_two'::uuid);
COMMIT;
\echo ORG=:organization_id
\echo JOB_ONE=:job_one
\echo JOB_TWO=:job_two
"@
  $setupOutput = Invoke-LocalPsql $setupSql
  $organizationMatch = [regex]::Match($setupOutput, 'ORG=([0-9a-fA-F-]{36})')
  $jobOneMatch = [regex]::Match($setupOutput, 'JOB_ONE=([0-9a-fA-F-]{36})')
  $jobTwoMatch = [regex]::Match($setupOutput, 'JOB_TWO=([0-9a-fA-F-]{36})')
  if (-not $organizationMatch.Success -or -not $jobOneMatch.Success -or -not $jobTwoMatch.Success) {
    throw "Could not read the generated AI concurrency fixtures: $setupOutput"
  }
  $organizationId = $organizationMatch.Groups[1].Value
  $jobOneId = $jobOneMatch.Groups[1].Value
  $jobTwoId = $jobTwoMatch.Groups[1].Value

  $sessionAName = $applicationName + '_a'
  $sessionBName = $applicationName + '_b'
  $sessionA = Start-ClaimSession $sessionAName $jobOneId
  Start-Sleep -Milliseconds 250
  $sessionB = Start-ClaimSession $sessionBName $jobTwoId
  try {
    $observedLock = Wait-ForClaimLock $sessionBName $sessionA $sessionB
    Wait-Job -Job @($sessionA, $sessionB) | Out-Null
    $resultA = Receive-Job -Job $sessionA
    $resultB = Receive-Job -Job $sessionB
    if (-not $observedLock) {
      throw 'The competing AI claim did not visibly wait on the shared user quota lock.'
    }
    if ($resultA.ExitCode -ne 0) {
      throw "The first AI claim failed: $($resultA.Output)"
    }
    if ($resultB.ExitCode -eq 0 -or $resultB.Output -notmatch 'AI_USER_CONCURRENCY_LIMIT') {
      throw "The concurrent AI claim was not rejected by the per-user cap: $($resultB.Output)"
    }
  } finally {
    Wait-Job -Job @($sessionA, $sessionB) -ErrorAction SilentlyContinue | Out-Null
    Remove-Job -Job @($sessionA, $sessionB) -Force -ErrorAction SilentlyContinue
  }

  $finalState = Invoke-LocalPsql @"
SELECT count(*) FILTER (WHERE status = 'processing')::text || ':' ||
       count(*) FILTER (WHERE status = 'uploaded')::text
FROM public.ai_jobs
WHERE id IN ('$jobOneId'::uuid, '$jobTwoId'::uuid);
"@
  if ($finalState -notmatch '^(1:1|t\s+1:1)$') {
    throw "Concurrent AI claim left an unexpected job state: $finalState"
  }
  Write-Output 'AI concurrency race passed: concurrent claims serialized; exactly one job entered processing.'
} finally {
  if ($organizationId) {
    Invoke-LocalPsql "DELETE FROM public.organizations WHERE id = '$organizationId'::uuid;"
  } else {
    Invoke-LocalPsql "DELETE FROM public.organizations WHERE created_by = '$ownerId'::uuid;"
  }
  Invoke-LocalPsql "DELETE FROM auth.users WHERE id = '$ownerId'::uuid;"
}
