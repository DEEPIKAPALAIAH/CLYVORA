$ErrorActionPreference = 'Stop'

$containers = @(& docker ps --filter 'name=supabase_db_CLYVORA' --format '{{.Names}}')
$dockerExitCode = $LASTEXITCODE
if ($dockerExitCode -ne 0 -or $containers.Count -eq 0) {
  throw 'The local CLYVORA Supabase database container is not running.'
}
$containerName = $containers[0].Trim()
$ownerId = [guid]::NewGuid().ToString()
$employeeOneId = [guid]::NewGuid().ToString()
$employeeTwoId = [guid]::NewGuid().ToString()
$requestOneId = [guid]::NewGuid().ToString()
$requestTwoId = [guid]::NewGuid().ToString()
$requestThreeId = [guid]::NewGuid().ToString()
$organizationId = $null

function Invoke-LocalPsql([string]$Sql) {
  $output = $Sql | & docker exec -i $containerName psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres -A -t 2>&1
  $exitCode = $LASTEXITCODE
  $text = ($output | Out-String).Trim()
  if ($exitCode -ne 0) {
    throw "Local PostgreSQL command failed: $text"
  }
  return $text
}

function Start-ApprovalSession([string]$Sql) {
  return Start-Job -ArgumentList $containerName, $Sql -ScriptBlock {
    param($DatabaseContainer, $Statement)
    $result = $Statement | & docker exec -i $DatabaseContainer psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -A -t 2>&1
    $status = $LASTEXITCODE
    [pscustomobject]@{
      ExitCode = $status
      Output = ($result | Out-String).Trim()
    }
  }
}

function Get-LastBoolean([string]$Output) {
  $values = @($Output -split "`r?`n" | Where-Object { $_ -match '^(true|false|t|f)$' })
  if ($values.Count -eq 0) {
    return ''
  }
  return $values[$values.Count - 1]
}

function Wait-ForApprovalLock([string]$ApplicationName, $SessionA, $SessionB) {
  for ($attempt = 0; $attempt -lt 30; $attempt++) {
    $count = Invoke-LocalPsql "SELECT count(*) FROM pg_catalog.pg_stat_activity WHERE application_name = '$ApplicationName' AND wait_event_type = 'Lock';"
    if ([int]$count -gt 0) {
      return $true
    }
    if ($SessionA.State -ne 'Running' -or $SessionB.State -ne 'Running') {
      return $false
    }
    Start-Sleep -Milliseconds 100
  }
  return $false
}

function Invoke-ApprovalRace(
  [string]$ApplicationPrefix,
  [string]$FirstRequestId,
  [string]$SecondRequestId,
  [bool]$ExpectSecondFailure
) {
  $applicationName = $ApplicationPrefix + '_' + [guid]::NewGuid().ToString('N').Substring(0, 8)
  $sessionA = @"
SELECT pg_catalog.set_config('application_name', '$($applicationName)_a', false);
\set VERBOSITY verbose
BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '$ownerId', true);
SELECT pg_catalog.set_config('request.jwt.claims', pg_catalog.jsonb_build_object('sub', '$ownerId', 'role', 'authenticated')::text, true);
SET LOCAL lock_timeout = '20s';
SELECT public.review_leave_request('$organizationId'::uuid, '$FirstRequestId'::uuid, true, 'Concurrent regression test');
SELECT pg_catalog.pg_sleep(3);
COMMIT;
"@
  $sessionB = @"
SELECT pg_catalog.set_config('application_name', '$($applicationName)_b', false);
\set VERBOSITY verbose
BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '$ownerId', true);
SELECT pg_catalog.set_config('request.jwt.claims', pg_catalog.jsonb_build_object('sub', '$ownerId', 'role', 'authenticated')::text, true);
SET LOCAL lock_timeout = '20s';
SELECT public.review_leave_request('$organizationId'::uuid, '$SecondRequestId'::uuid, true, 'Concurrent regression test');
COMMIT;
"@

  $jobA = Start-ApprovalSession $sessionA
  Start-Sleep -Milliseconds 300
  $jobB = Start-ApprovalSession $sessionB
  try {
    $observedLock = Wait-ForApprovalLock ($applicationName + '_b') $jobA $jobB
    Wait-Job -Job @($jobA, $jobB) | Out-Null
    $resultA = Receive-Job -Job $jobA
    $resultB = Receive-Job -Job $jobB
    if (-not $observedLock) {
      throw "The competing $ApplicationPrefix approval did not visibly wait on a database lock."
    }
    if ($resultA.ExitCode -ne 0) {
      throw "The first $ApplicationPrefix approval failed: $($resultA.Output)"
    }
    if ($ExpectSecondFailure) {
      if ($resultB.ExitCode -eq 0 -or $resultB.Output -notmatch 'P0002') {
        throw "The duplicate approval did not fail with SQLSTATE P0002: $($resultB.Output)"
      }
    } elseif ($resultB.ExitCode -ne 0) {
      throw "The second $ApplicationPrefix approval failed: $($resultB.Output)"
    }
    Write-Output "$ApplicationPrefix race: lock wait observed; session A exit $($resultA.ExitCode); session B exit $($resultB.ExitCode)."
  } finally {
    Wait-Job -Job @($jobA, $jobB) -ErrorAction SilentlyContinue | Out-Null
    Remove-Job -Job @($jobA, $jobB) -Force -ErrorAction SilentlyContinue
  }
}

try {
  $setupSql = @"
BEGIN;
INSERT INTO auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) VALUES (
  '$ownerId', 'authenticated', 'authenticated',
  'leave-concurrency-$ownerId@example.test', '', pg_catalog.now(),
  '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb,
  pg_catalog.now(), pg_catalog.now()
);
SELECT pg_catalog.set_config('request.jwt.claim.sub', '$ownerId', true);
SELECT pg_catalog.set_config('request.jwt.claims', pg_catalog.jsonb_build_object('sub', '$ownerId', 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
SELECT public.create_organization('Local leave concurrency test', 'leave-race-$($ownerId.Replace('-', '').Substring(0, 12))') AS organization_id \gset
RESET ROLE;
INSERT INTO public.employees (id, organization_id, employee_number, first_name, last_name)
VALUES
  ('$employeeOneId', :'organization_id'::uuid, 'LR-ONE-$($ownerId.Substring(0, 8))', 'Race', 'One'),
  ('$employeeTwoId', :'organization_id'::uuid, 'LR-TWO-$($ownerId.Substring(0, 8))', 'Race', 'Two');
SELECT id AS single_day_type_id FROM public.leave_types
WHERE organization_id = :'organization_id'::uuid AND name = 'Annual leave' \gset
UPDATE public.leave_types SET annual_allowance_days = 1, accrual_method = 'annual',
  prorate_by_hire_date = false WHERE id = :'single_day_type_id'::uuid;
INSERT INTO public.leave_types (organization_id, name, annual_allowance_days)
VALUES (:'organization_id'::uuid, 'Concurrent test 2-day', 2)
RETURNING id AS two_day_type_id \gset
WITH weekdays AS (
  SELECT series.day::date AS leave_date,
         pg_catalog.row_number() OVER (ORDER BY series.day) AS day_number
  FROM pg_catalog.generate_series(
    current_date + 1,
    pg_catalog.make_date(EXTRACT(YEAR FROM current_date)::integer, 12, 31),
    interval '1 day'
  ) AS series(day)
  WHERE EXTRACT(ISODOW FROM series.day)::integer BETWEEN 1 AND 5
)
INSERT INTO public.leave_requests (
  id, organization_id, employee_id, leave_type_id,
  start_date, end_date, requested_days, reason
)
SELECT '$requestOneId', :'organization_id'::uuid, '$employeeOneId',
       :'single_day_type_id'::uuid, weekdays.leave_date, weekdays.leave_date,
       1, 'Concurrent duplicate approval test.'
FROM weekdays WHERE day_number = 1;
WITH weekdays AS (
  SELECT series.day::date AS leave_date,
         pg_catalog.row_number() OVER (ORDER BY series.day) AS day_number
  FROM pg_catalog.generate_series(
    current_date + 1,
    pg_catalog.make_date(EXTRACT(YEAR FROM current_date)::integer, 12, 31),
    interval '1 day'
  ) AS series(day)
  WHERE EXTRACT(ISODOW FROM series.day)::integer BETWEEN 1 AND 5
)
INSERT INTO public.leave_requests (
  id, organization_id, employee_id, leave_type_id,
  start_date, end_date, requested_days, reason
)
SELECT request_data.request_id, :'organization_id'::uuid, '$employeeTwoId',
       :'two_day_type_id'::uuid, weekdays.leave_date, weekdays.leave_date,
       1, 'Concurrent balance update test.'
FROM (VALUES ('$requestTwoId'::uuid, 2), ('$requestThreeId'::uuid, 3))
  AS request_data(request_id, day_number)
JOIN weekdays USING (day_number);
COMMIT;
\echo ORG=:organization_id
"@
  $setupOutput = Invoke-LocalPsql $setupSql
  $organizationMatch = [regex]::Match($setupOutput, 'ORG=([0-9a-fA-F-]{36})')
  if (-not $organizationMatch.Success) {
    throw "Could not read the generated test organization ID: $setupOutput"
  }
  $organizationId = $organizationMatch.Groups[1].Value

  Invoke-ApprovalRace 'leave_duplicate' $requestOneId $requestOneId $true
  Invoke-ApprovalRace 'leave_balance' $requestTwoId $requestThreeId $false

  $duplicateStatus = Invoke-LocalPsql @"
SELECT (SELECT status = 'approved' FROM public.leave_requests WHERE id = '$requestOneId'::uuid)
  AND (SELECT count(*) = 1 FROM public.leave_request_events WHERE leave_request_id = '$requestOneId'::uuid AND event_type = 'approved');
"@
  if ((Get-LastBoolean $duplicateStatus) -ne 't') {
    throw "The duplicate request was not approved exactly once: $duplicateStatus"
  }
  $duplicateBalance = Invoke-LocalPsql @"
BEGIN;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '$ownerId', true);
SELECT pg_catalog.set_config('request.jwt.claims', pg_catalog.jsonb_build_object('sub', '$ownerId', 'role', 'authenticated')::text, true);
SELECT (used_days = 1 AND pending_days = 0 AND remaining_days = 0)::text
FROM public.get_leave_balances('$organizationId'::uuid, EXTRACT(YEAR FROM current_date)::integer, '$employeeOneId'::uuid)
WHERE leave_type_name = 'Annual leave';
ROLLBACK;
"@
  if ((Get-LastBoolean $duplicateBalance) -ne 'true') {
    throw "Duplicate approval changed the one-day balance incorrectly: $duplicateBalance"
  }

  $distinctStatus = Invoke-LocalPsql @"
SELECT (SELECT count(*) = 2 FROM public.leave_requests
        WHERE id IN ('$requestTwoId'::uuid, '$requestThreeId'::uuid) AND status = 'approved')
   AND (SELECT count(*) = 2 FROM public.leave_request_events
        WHERE leave_request_id IN ('$requestTwoId'::uuid, '$requestThreeId'::uuid) AND event_type = 'approved');
"@
  if ((Get-LastBoolean $distinctStatus) -ne 't') {
    throw "The two distinct requests were not approved exactly once each: $distinctStatus"
  }
  $distinctBalance = Invoke-LocalPsql @"
BEGIN;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '$ownerId', true);
SELECT pg_catalog.set_config('request.jwt.claims', pg_catalog.jsonb_build_object('sub', '$ownerId', 'role', 'authenticated')::text, true);
SELECT (used_days = 2 AND pending_days = 0 AND remaining_days = 0)::text
FROM public.get_leave_balances('$organizationId'::uuid, EXTRACT(YEAR FROM current_date)::integer, '$employeeTwoId'::uuid)
WHERE leave_type_name = 'Concurrent test 2-day';
ROLLBACK;
"@
  if ((Get-LastBoolean $distinctBalance) -ne 'true') {
    throw "Concurrent approvals produced an inconsistent two-day balance: $distinctBalance"
  }

  Write-Output 'Leave concurrency checks passed: duplicate approval consumed one balance once; two concurrent distinct approvals consumed exactly two available days.'
} finally {
  if ($organizationId) {
    Invoke-LocalPsql "DELETE FROM public.organizations WHERE id = '$organizationId'::uuid;"
  } else {
    Invoke-LocalPsql "DELETE FROM public.organizations WHERE created_by = '$ownerId'::uuid;"
  }
  Invoke-LocalPsql "DELETE FROM auth.users WHERE id = '$ownerId'::uuid;"
}
