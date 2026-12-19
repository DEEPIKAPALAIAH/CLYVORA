import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

function jsonResponse(body: Record<string, unknown>, status: number) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

async function constantTimeEqual(left: string, right: string) {
  const encoder = new TextEncoder()
  const algorithm = { name: 'HMAC', hash: 'SHA-256' } as const
  const expectedKey = await crypto.subtle.importKey(
    'raw',
    encoder.encode(left),
    algorithm,
    false,
    ['verify'],
  )
  const suppliedKey = await crypto.subtle.importKey(
    'raw',
    encoder.encode(right),
    algorithm,
    false,
    ['sign'],
  )
  const message = encoder.encode('ai-retention-cleanup-auth')
  const signature = await crypto.subtle.sign('HMAC', suppliedKey, message)
  return crypto.subtle.verify('HMAC', expectedKey, signature, message)
}

Deno.serve(async (request) => {
  if (request.method !== 'POST') {
    return jsonResponse({ message: 'Method not allowed.' }, 405)
  }
  const expectedSecret = Deno.env.get('AI_RETENTION_CRON_SECRET')
  const suppliedSecret = request.headers.get('x-retention-secret')
  if (!expectedSecret || !suppliedSecret || suppliedSecret.length > 4096
    || !(await constantTimeEqual(expectedSecret, suppliedSecret))) {
    return jsonResponse({ message: 'Not authorized.' }, 401)
  }
  const supabaseUrl = Deno.env.get('SUPABASE_URL')
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
  if (!supabaseUrl || !serviceRoleKey) {
    return jsonResponse({ message: 'Retention cleanup is not configured.' }, 503)
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  })
  const { data: expiredFiles, error: listError } = await admin.rpc('list_expired_ai_files')
  if (listError) {
    console.error('AI retention file listing failed.', listError.code)
    return jsonResponse({ message: 'Expired files could not be enumerated.' }, 500)
  }

  let removed = 0
  let failedBatches = 0
  const paths = (expiredFiles ?? [])
    .map((file: { storage_path?: unknown }) => file.storage_path)
    .filter((path: unknown): path is string => typeof path === 'string')
  for (let offset = 0; offset < paths.length; offset += 100) {
    const batch = paths.slice(offset, offset + 100)
    const { error: removeError } = await admin.storage.from('ai-inputs').remove(batch)
    if (removeError) {
      failedBatches += 1
      console.error('AI retention file removal failed.', removeError.name)
    } else {
      removed += batch.length
    }
  }

  if (failedBatches) {
    return jsonResponse({
      message: 'Some expired files could not be removed; record cleanup was deferred for retry.',
      removed_files: removed,
      failed_batches: failedBatches,
    }, 207)
  }

  const { data: deleted, error: deleteError } = await admin.rpc('delete_expired_ai_jobs')
  if (deleteError) {
    console.error('AI retention record cleanup failed.', deleteError.code)
    return jsonResponse({
      message: 'Expired files were processed, but record cleanup failed.',
      removed_files: removed,
      failed_batches: failedBatches,
    }, 500)
  }
  return jsonResponse({
    removed_files: removed,
    failed_batches: failedBatches,
    deleted_jobs: deleted,
  }, failedBatches ? 207 : 200)
})
