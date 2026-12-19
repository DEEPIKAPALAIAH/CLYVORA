import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import {
  EmailDeliveryError,
  escapeEmailHtml,
  getEmailProviderStatus,
  sendEmail,
} from '../_shared/email.ts'
import { createInvitationUrl, resolveAppUrl } from '../_shared/appUrl.ts'
import { mapInvitationRpcError } from './errorMapping.ts'

const allowedRoles = new Set(['admin', 'manager', 'team_leader', 'member'])
const emailPattern = /^[^\s@]+@[^\s@]+\.[^\s@]+$/
const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
const encoder = new TextEncoder()

function jsonResponse(
  body: Record<string, unknown>,
  status: number,
  origin: string,
) {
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

function createToken() {
  const bytes = crypto.getRandomValues(new Uint8Array(32))
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('')
}

async function hashToken(token: string) {
  const digest = await crypto.subtle.digest('SHA-256', encoder.encode(token))
  return Array.from(new Uint8Array(digest), (byte) =>
    byte.toString(16).padStart(2, '0'),
  ).join('')
}

Deno.serve(async (request) => {
  let appUrl: string
  let appOrigin: string
  try {
    appUrl = resolveAppUrl(
      Deno.env.get('APP_URL'),
      Deno.env.get('SUPABASE_URL'),
    )
    appOrigin = new URL(appUrl).origin
  } catch {
    return new Response('Invitation service is not configured.', {
      status: 500,
    })
  }

  const requestOrigin = request.headers.get('origin')
  if (requestOrigin && requestOrigin !== appOrigin) {
    return new Response('Origin is not allowed.', { status: 403 })
  }

  if (request.method === 'OPTIONS') {
    return new Response('ok', {
      headers: {
        'Access-Control-Allow-Origin': appOrigin,
        'Access-Control-Allow-Headers':
          'authorization, x-client-info, apikey, content-type',
        'Access-Control-Allow-Methods': 'POST, OPTIONS',
        Vary: 'Origin',
      },
    })
  }
  if (request.method !== 'POST') {
    return jsonResponse({ message: 'Method not allowed.' }, 405, appOrigin)
  }

  const authorization = request.headers.get('authorization')
  const bearerMatch = authorization?.match(/^Bearer\s+(.+)$/i)
  if (!bearerMatch) {
    return jsonResponse({ message: 'Authentication is required.' }, 401, appOrigin)
  }

  let body: Record<string, unknown>
  try {
    const parsed: unknown = await request.json()
    if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
      return jsonResponse({ message: 'The invitation request is invalid.' }, 400, appOrigin)
    }
    body = parsed as Record<string, unknown>
  } catch {
    return jsonResponse({ message: 'The invitation request is invalid.' }, 400, appOrigin)
  }

  const organizationId =
    typeof body.organization_id === 'string' ? body.organization_id : ''
  const email =
    typeof body.email === 'string' ? body.email.trim().toLowerCase() : ''
  const roleKey = typeof body.role_key === 'string' ? body.role_key : ''

  if (
    !uuidPattern.test(organizationId) ||
    email.length > 254 ||
    !emailPattern.test(email) ||
    !allowedRoles.has(roleKey)
  ) {
    return jsonResponse(
      { message: 'Enter a valid email address and organization role.' },
      400,
      appOrigin,
    )
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL')
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY')
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return jsonResponse(
      { message: 'Invitation service is not configured.' },
      500,
      appOrigin,
    )
  }

  try {
    const caller = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authorization } },
      auth: { autoRefreshToken: false, persistSession: false },
    })
    const { data: userData, error: userError } = await caller.auth.getUser(
      bearerMatch[1],
    )
    if (userError || !userData.user) {
      return jsonResponse({ message: 'Authentication is required.' }, 401, appOrigin)
    }

    const { data: canInvite, error: permissionError } = await caller.rpc(
      'has_organization_permission',
      {
        p_organization_id: organizationId,
        p_permission_key: 'memberships:manage',
      },
    )
    if (permissionError || canInvite !== true) {
      return jsonResponse(
        { message: 'Only an organization owner can invite members.' },
        403,
        appOrigin,
      )
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    })
    const token = createToken()
    const tokenHash = await hashToken(token)
    const { data: invitationRows, error: invitationError } = await admin.rpc(
      'create_organization_invitation',
      {
        p_organization_id: organizationId,
        p_invited_email: email,
        p_role_key: roleKey,
        p_token_hash: tokenHash,
        p_invited_by: userData.user.id,
      },
    )
    if (invitationError) {
      const { status, message } = mapInvitationRpcError(invitationError)
      return jsonResponse(
        { message },
        status,
        appOrigin,
      )
    }

    const invitationId = Array.isArray(invitationRows)
      ? invitationRows[0]?.invitation_id
      : undefined
    if (typeof invitationId !== 'string') {
      return jsonResponse(
        { message: 'The invitation could not be created.' },
        500,
        appOrigin,
      )
    }

    const acceptanceUrl = createInvitationUrl(appUrl, token)
    const provider = getEmailProviderStatus()
    const { data: attempt, error: attemptError } = await admin
      .from('email_delivery_attempts')
      .insert({
        organization_id: organizationId,
        requested_by: userData.user.id,
        event_type: 'organization_invitation',
        idempotency_key: `organization-invitation:${invitationId}`,
        provider: provider.provider,
        status: 'sending',
      })
      .select('id')
      .single()

    if (attemptError || !attempt) {
      console.error('Invitation email attempt could not be recorded.')
      return jsonResponse(
        {
          email_sent: false,
          acceptance_url: acceptanceUrl,
          message:
            'The invitation is ready, but its email could not be safely queued. Share this one-time link only with the invited person.',
        },
        200,
        appOrigin,
      )
    }

    let deliveryError: string | null = null
    try {
      if (!provider.configured) {
        throw new EmailDeliveryError(
          'No email provider is configured or its configuration is incomplete.',
          provider.provider,
        )
      }
      const { data: organization, error: organizationError } = await admin
        .from('organizations')
        .select('name')
        .eq('id', organizationId)
        .maybeSingle()
      if (organizationError || !organization?.name) {
        throw new EmailDeliveryError(
          'The invitation email could not be prepared.',
          provider.provider,
        )
      }
      const organizationName = organization.name
      const link = acceptanceUrl
      const text = `You have been invited to join ${organizationName} in CLYVORA. Open this one-time link to continue: ${link}\n\nThe link expires in seven days. The account used to accept must have the invited, confirmed email address.`
      const html = `<p>You have been invited to join ${escapeEmailHtml(organizationName)} in CLYVORA.</p><p><a href="${escapeEmailHtml(link)}">Continue with this one-time invitation</a></p><p>The link expires in seven days. The account used to accept must have the invited, confirmed email address.</p>`
      await sendEmail({
        to: email,
        subject: 'You have a CLYVORA organization invitation',
        text,
        html,
        messageId: `<invitation-${invitationId}@clyvora>`,
      })
    } catch (sendError: unknown) {
      deliveryError = sendError instanceof EmailDeliveryError
        ? sendError.message
        : 'The email provider could not deliver the invitation.'
    }

    const { error: recordError } = await admin
      .from('email_delivery_attempts')
      .update({
        status: deliveryError ? 'failed' : 'delivered',
        error_message: deliveryError,
        completed_at: new Date().toISOString(),
      })
      .eq('id', attempt.id)

    if (recordError) {
      console.error('Invitation email result could not be recorded.')
      return jsonResponse(
        {
          email_sent: false,
          acceptance_url: acceptanceUrl,
          message:
            'The invitation is active, but email delivery status could not be verified. Share this one-time link only with the invited person.',
        },
        200,
        appOrigin,
      )
    }

    return jsonResponse(
      deliveryError
        ? {
            email_sent: false,
            acceptance_url: acceptanceUrl,
            message:
              'The invitation is active, but email could not be delivered. Share this one-time link only with the invited person; the link expires in seven days.',
          }
        : { email_sent: true },
      200,
      appOrigin,
    )
  } catch {
    console.error('Organization invitation request failed.')
    return jsonResponse(
      { message: 'The invitation request could not be completed.' },
      500,
      appOrigin,
    )
  }
})
