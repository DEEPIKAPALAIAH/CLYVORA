import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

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

function isExistingAccountError(error: {
  code?: string
  message?: string
  status?: number
}) {
  return (
    error.code === 'email_exists' ||
    error.code === 'user_already_exists' ||
    (error.status === 422 &&
      /already (registered|exists)|user exists/i.test(error.message ?? ''))
  )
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
  const appUrl = Deno.env.get('APP_URL') ?? 'http://localhost:5173'
  let appOrigin: string
  try {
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
      const status =
        invitationError.code === '42501'
          ? 403
          : invitationError.code === '23505'
            ? 409
            : 400
      return jsonResponse(
        {
          message:
            invitationError.code === '23505'
              ? 'This email is already a member or has a pending invitation.'
              : invitationError.code === '42501'
                ? 'Only an organization owner can invite members.'
                : 'The invitation details could not be accepted.',
        },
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

    const acceptanceUrl = new URL('/accept-invitation', appUrl)
    acceptanceUrl.searchParams.set('token', token)
    const { error: sendError } = await admin.auth.admin.inviteUserByEmail(
      email,
      { redirectTo: acceptanceUrl.toString() },
    )

    if (sendError && isExistingAccountError(sendError)) {
      const { error: existingAccountError } = await admin.rpc(
        'mark_organization_invitation_existing_account',
        {
          p_organization_id: organizationId,
          p_invitation_id: invitationId,
        },
      )
      if (existingAccountError) {
        console.error('Could not update existing-account invitation state.')
        return jsonResponse(
          { message: 'The invitation could not be prepared.' },
          500,
          appOrigin,
        )
      }
      return jsonResponse(
        {
          email_sent: false,
          acceptance_url: acceptanceUrl.toString(),
          message:
            'This account already exists. Share this one-time link with the invited person; they must sign in with the invited email address.',
        },
        200,
        appOrigin,
      )
    }

    if (sendError) {
      const { error: revokeError } = await caller.rpc(
        'revoke_organization_invitation',
        {
          p_organization_id: organizationId,
          p_invitation_id: invitationId,
        },
      )
      if (revokeError) {
        console.error('Invite email failed and its pending invitation could not be revoked.')
      }
      return jsonResponse(
        {
          message: revokeError
            ? 'The invitation email failed and the pending invitation could not be revoked. Revoke it from the invitations page before retrying.'
            : 'The invitation email could not be sent. Check Auth email configuration and try again.',
        },
        502,
        appOrigin,
      )
    }

    return jsonResponse({ email_sent: true }, 200, appOrigin)
  } catch (error: unknown) {
    console.error(
      'Organization invitation request failed.',
      error instanceof Error ? error.message : 'Unknown error',
    )
    return jsonResponse(
      { message: 'The invitation request could not be completed.' },
      500,
      appOrigin,
    )
  }
})
