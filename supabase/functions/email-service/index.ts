import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import {
  EmailDeliveryError,
  escapeEmailHtml,
  getEmailProviderStatus,
  sendEmail,
} from '../_shared/email.ts'
import { resolveAppUrl } from '../_shared/appUrl.ts'

const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i

function jsonResponse(body: Record<string, unknown>, status: number, origin: string) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json',
      'Access-Control-Allow-Origin': origin,
      'Access-Control-Allow-Headers':
        'authorization, x-client-info, apikey, content-type',
      'Access-Control-Allow-Methods': 'POST, OPTIONS',
      Vary: 'Origin',
    },
  })
}

function safeError(error: unknown) {
  return error instanceof EmailDeliveryError
    ? error.message
    : 'The email service could not complete the request.'
}

async function authorizedOrganization(
  client: ReturnType<typeof createClient>,
  organizationId: string,
) {
  const { data, error } = await client.rpc('has_organization_permission', {
    p_organization_id: organizationId,
    p_permission_key: 'memberships:manage',
  })
  if (error) throw new Error('Organization email settings could not be verified.')
  return data === true
}

async function deliveryStatus(
  admin: ReturnType<typeof createClient>,
  organizationId: string,
) {
  const { data, error } = await admin
    .from('email_delivery_attempts')
    .select('event_type, status, provider, error_message, created_at, completed_at')
    .eq('organization_id', organizationId)
    .order('created_at', { ascending: false })
    .limit(1)
  if (error) throw new Error('Email delivery status could not be loaded.')
  return data?.[0] ?? null
}

async function processPendingJobs(
  admin: ReturnType<typeof createClient>,
  userId: string | null,
  appUrl: string,
  limit = 10,
) {
  const providerStatus = getEmailProviderStatus()
  if (!providerStatus.configured) {
    return { configured: false, processed: 0, delivered: 0, failed: 0 }
  }

  const { data, error } = await admin.rpc('claim_email_delivery_jobs', {
    p_recipient_user_id: userId,
    p_limit: limit,
  })
  if (error) throw new Error('Pending email notifications could not be claimed.')

  let delivered = 0
  let failed = 0
  for (const job of data ?? []) {
    let deliveryError: string | null = null
    let provider: string | null = providerStatus.provider
    try {
      const targetUrl = new URL(job.target_path, appUrl).toString()
      const subject = `CLYVORA: ${job.title}`
      const text = `${job.body}\n\nOpen CLYVORA: ${targetUrl}`
      const html = `<p>${escapeEmailHtml(job.body)}</p><p><a href="${escapeEmailHtml(targetUrl)}">Open CLYVORA</a></p>`
      const result = await sendEmail({
        to: job.recipient_email,
        subject,
        text,
        html,
        messageId: `<${job.job_id}@clyvora>`,
      })
      provider = result.provider
      delivered += 1
    } catch (error: unknown) {
      deliveryError = safeError(error)
      provider =
        error instanceof EmailDeliveryError ? error.provider : providerStatus.provider
      failed += 1
    }

    const { error: recordError } = await admin.rpc(
      'record_email_delivery_result',
      {
        p_attempt_id: job.attempt_id,
        p_success: deliveryError === null,
        p_provider: provider,
        p_error_message: deliveryError,
      },
    )
    if (recordError) {
      console.error('Email delivery result could not be recorded.')
      throw new Error('Email delivery status could not be recorded.')
    }
  }
  return {
    configured: true,
    processed: (data ?? []).length,
    delivered,
    failed,
  }
}

async function constantTimeEqual(left: string, right: string) {
  const encoder = new TextEncoder()
  const [leftHash, rightHash] = await Promise.all([
    crypto.subtle.digest('SHA-256', encoder.encode(left)),
    crypto.subtle.digest('SHA-256', encoder.encode(right)),
  ])
  const leftBytes = new Uint8Array(leftHash)
  const rightBytes = new Uint8Array(rightHash)
  let difference = 0
  for (let index = 0; index < leftBytes.length; index += 1) {
    difference |= leftBytes[index] ^ rightBytes[index]
  }
  return difference === 0 && left.length === right.length
}

Deno.serve(async (request) => {
  let origin: string
  try {
    origin = resolveAppUrl(
      Deno.env.get('APP_URL'),
      Deno.env.get('SUPABASE_URL'),
    )
  } catch {
    return new Response('Email service is not configured.', { status: 500 })
  }
  const requestOrigin = request.headers.get('origin')
  if (requestOrigin && requestOrigin !== origin) {
    return new Response('Origin is not allowed.', { status: 403 })
  }
  if (request.method === 'OPTIONS') {
    return new Response('ok', {
      headers: {
        'Access-Control-Allow-Origin': origin,
        'Access-Control-Allow-Headers':
          'authorization, x-client-info, apikey, content-type',
        'Access-Control-Allow-Methods': 'POST, OPTIONS',
        Vary: 'Origin',
      },
    })
  }
  if (request.method !== 'POST') {
    return jsonResponse({ message: 'Method not allowed.' }, 405, origin)
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL')
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY')
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return jsonResponse({ message: 'Email service is not configured.' }, 500, origin)
  }

  let body: Record<string, unknown>
  try {
    const value: unknown = await request.json()
    if (typeof value !== 'object' || value === null || Array.isArray(value)) {
      return jsonResponse({ message: 'The email request is invalid.' }, 400, origin)
    }
    body = value as Record<string, unknown>
  } catch {
    return jsonResponse({ message: 'The email request is invalid.' }, 400, origin)
  }

  const action = typeof body.action === 'string' ? body.action : ''
  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  })
  if (action === 'scheduled') {
    const expectedSecret = Deno.env.get('EMAIL_DISPATCH_CRON_SECRET') ?? ''
    const providedSecret = request.headers.get('x-email-dispatch-secret') ?? ''
    if (
      expectedSecret.length < 32 ||
      !(await constantTimeEqual(providedSecret, expectedSecret))
    ) {
      return jsonResponse({ message: 'Scheduled email processing is unauthorized.' }, 401, origin)
    }
    try {
      const result = await processPendingJobs(admin, null, origin, 20)
      return jsonResponse(result, 200, origin)
    } catch {
      console.error('Scheduled email processing failed.')
      return jsonResponse({ message: 'Scheduled email processing failed.' }, 500, origin)
    }
  }

  const authorization = request.headers.get('authorization')
  const bearerMatch = authorization?.match(/^Bearer\s+(.+)$/i)
  if (!bearerMatch) {
    return jsonResponse({ message: 'Authentication is required.' }, 401, origin)
  }
  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { autoRefreshToken: false, persistSession: false },
  })
  const { data: userData, error: userError } = await userClient.auth.getUser(
    bearerMatch[1],
  )
  if (userError || !userData.user) {
    return jsonResponse({ message: 'Authentication is required.' }, 401, origin)
  }

  try {
    if (action === 'process') {
      const result = await processPendingJobs(admin, userData.user.id, origin)
      return jsonResponse(result, 200, origin)
    }

    if (action === 'retry') {
      const jobId = typeof body.job_id === 'string' ? body.job_id : ''
      if (!uuidPattern.test(jobId)) {
        return jsonResponse({ message: 'Choose a valid email delivery to retry.' }, 400, origin)
      }
      const { error } = await userClient.rpc('retry_email_delivery', {
        p_job_id: jobId,
      })
      if (error) {
        return jsonResponse({ message: 'This email delivery cannot be retried.' }, 403, origin)
      }
      const result = await processPendingJobs(admin, userData.user.id, origin)
      return jsonResponse(result, 200, origin)
    }

    const organizationId =
      typeof body.organization_id === 'string' ? body.organization_id : ''
    if (!uuidPattern.test(organizationId)) {
      return jsonResponse({ message: 'Choose a valid organization.' }, 400, origin)
    }
    if (!(await authorizedOrganization(userClient, organizationId))) {
      return jsonResponse({ message: 'Organization email settings are restricted.' }, 403, origin)
    }

    if (action === 'status') {
      return jsonResponse(
        {
          ...getEmailProviderStatus(),
          lastAttempt: await deliveryStatus(admin, organizationId),
        },
        200,
        origin,
      )
    }

    if (action === 'test') {
      if (!userData.user.email) {
        return jsonResponse({ message: 'Your account does not have a usable email address.' }, 400, origin)
      }
      const idempotencyKey = `email-test:${crypto.randomUUID()}`
      const provider = getEmailProviderStatus()
      const { data: attempt, error: insertError } = await admin
        .from('email_delivery_attempts')
        .insert({
          organization_id: organizationId,
          recipient_user_id: userData.user.id,
          requested_by: userData.user.id,
          event_type: 'email_test',
          idempotency_key: idempotencyKey,
          provider: provider.provider,
          status: 'sending',
        })
        .select('id')
        .single()
      if (insertError || !attempt) {
        throw new Error('The test email attempt could not be recorded.')
      }

      let result: { status: 'delivered' | 'failed'; message: string }
      try {
        if (!provider.configured) {
          throw new EmailDeliveryError(
            'No email provider is configured or its configuration is incomplete.',
            provider.provider,
          )
        }
        await sendEmail({
          to: userData.user.email,
          subject: 'CLYVORA email configuration test',
          text: 'This test message confirms that the CLYVORA email provider can deliver email.',
          html: '<p>This test message confirms that the CLYVORA email provider can deliver email.</p>',
          messageId: `<${attempt.id}@clyvora>`,
        })
        result = { status: 'delivered', message: 'The test email was delivered to your account email.' }
      } catch (error: unknown) {
        result = { status: 'failed', message: safeError(error) }
      }

      const { error: updateError } = await admin
        .from('email_delivery_attempts')
        .update({
          status: result.status,
          error_message: result.status === 'failed' ? result.message : null,
          completed_at: new Date().toISOString(),
        })
        .eq('id', attempt.id)
      if (updateError) {
        throw new Error('The test email result could not be recorded.')
      }
      return jsonResponse(result, 200, origin)
    }

    return jsonResponse({ message: 'Choose a supported email service action.' }, 400, origin)
  } catch (error: unknown) {
    console.error('Email service request failed.')
    return jsonResponse({ message: safeError(error) }, 500, origin)
  }
})
