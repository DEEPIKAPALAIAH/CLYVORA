import { z } from 'zod'

export const invitationSignupSchema = z
  .object({
    fullName: z.string().trim().min(2, 'Enter your full name.').max(120),
    password: z.string().min(8, 'Use at least 8 characters.').max(128),
    confirmPassword: z.string(),
  })
  .refine((value) => value.password === value.confirmPassword, {
    message: 'Passwords do not match.',
    path: ['confirmPassword'],
  })

export function createInvitationSignupInput(
  email: string,
  fullName: string,
  password: string,
  acceptanceUrl: string,
) {
  return {
    email: email.trim().toLowerCase(),
    password,
    options: {
      emailRedirectTo: acceptanceUrl,
      data: { full_name: fullName.trim() },
    },
  }
}

export function isPendingSignupSessionReady(
  pendingUserId: string | null,
  sessionUserId: string | null,
) {
  return pendingUserId !== null && pendingUserId === sessionUserId
}

export function getInvitationToken(search: string) {
  const query = search.split('#', 1)[0]
  const token = new URLSearchParams(query.startsWith('?') ? query : `?${query}`).get('token')
  return token && /^[0-9a-f]{64}$/i.test(token) ? token.toLowerCase() : null
}

export function createInvitationAcceptancePath(token: string) {
  if (!/^[0-9a-f]{64}$/i.test(token)) return null
  return `/accept-invitation?token=${encodeURIComponent(token.toLowerCase())}`
}

export function isSafeInvitationReturnPath(value: string | null | undefined) {
  return typeof value === 'string' &&
    /^\/accept-invitation\?token=[0-9a-f]{64}$/i.test(value)
}

export function getSafeInvitationReturnPath(
  search: string,
  stateFrom?: unknown,
) {
  const query = search.split('#', 1)[0]
  const queryReturnTo = new URLSearchParams(
    query.startsWith('?') ? query : `?${query}`,
  ).get('returnTo')
  if (queryReturnTo !== null) {
    return isSafeInvitationReturnPath(queryReturnTo) ? queryReturnTo : null
  }
  if (isSafeInvitationReturnPath(stateFrom as string | undefined)) {
    return stateFrom as string
  }
  return null
}

export function getAuthenticatedGuestRedirectPath(search: string) {
  return getSafeInvitationReturnPath(search) ?? '/app'
}

export function getSafeInternalReturnPath(
  search: string,
  stateFrom?: unknown,
  fallback = '/app',
) {
  const invitationReturn = getSafeInvitationReturnPath(search, stateFrom)
  if (invitationReturn) return invitationReturn
  if (
    typeof stateFrom === 'string' &&
    stateFrom.startsWith('/') &&
    !stateFrom.startsWith('//') &&
    isSafeInvitationReturnPath(stateFrom) === false
  ) {
    return stateFrom
  }
  return fallback
}

export function createAuthPath(
  route: '/login' | '/signup' | '/forgot-password',
  invitationReturnPath: string | null,
) {
  if (
    typeof invitationReturnPath !== 'string' ||
    !isSafeInvitationReturnPath(invitationReturnPath)
  ) {
    return route
  }
  const params = new URLSearchParams()
  params.set('returnTo', invitationReturnPath)
  return `${route}?${params.toString()}`
}

export function createSafeInvitationAcceptanceUrl(origin: string, token: string) {
  const path = createInvitationAcceptancePath(token)
  if (!path) return null
  try {
    const url = new URL(path, origin)
    return url.origin === new URL(origin).origin ? url.toString() : null
  } catch {
    return null
  }
}

export function getDisplayedInvitationStatus(
  status: 'pending' | 'accepted' | 'revoked' | 'expired',
  expiresAt: string,
  now = new Date(),
) {
  if (status !== 'pending') return status
  const expiresAtTime = new Date(expiresAt).getTime()
  return Number.isFinite(expiresAtTime) && expiresAtTime <= now.getTime()
    ? 'expired'
    : 'pending'
}

async function readInvitationErrorBody(error: unknown) {
  if (typeof error !== 'object' || error === null) {
    return { status: 0, message: '', code: '' }
  }
  const candidate = error as {
    context?: Response | { status?: number }
    status?: number
    code?: string
    message?: string
  }
  let status = candidate.status ?? 0
  let message = candidate.message ?? ''
  let code = candidate.code ?? ''
  const context = candidate.context
  if (typeof context === 'object' && context !== null) {
    if ('status' in context && typeof context.status === 'number') status = context.status
    if (context instanceof Response) {
      try {
        const body = await context.clone().json() as {
          message?: unknown
          code?: unknown
        }
        if (typeof body.message === 'string') message = body.message
        if (typeof body.code === 'string') code = body.code
      } catch {
        // Keep the fallback message below when the response is not JSON.
      }
    }
  }
  return { status, message, code }
}

export async function invitationRequestErrorMessage(error: unknown) {
  const { status, message, code } = await readInvitationErrorBody(error)
  const description = `${code} ${message}`.toLowerCase()

  if (
    status === 429 ||
    /rate.?limit|too many requests|rate limit/.test(description)
  ) {
    return 'Invitation rate limit reached. Wait before trying again.'
  }
  if (
    status === 409 ||
    /already (?:a member|has|belongs)|pending invitation|already.*member|23505/.test(description)
  ) {
    return 'This email is already a member or has a pending invitation.'
  }
  if (
    status === 403 ||
    /permission|owner|forbidden|42501/.test(description)
  ) {
    return 'Only an organization owner can send or revoke invitations.'
  }
  if (
    status === 400 ||
    /invalid|valid email|supported organization role|not allowed/.test(description)
  ) {
    return message || 'Enter valid invitation details and try again.'
  }
  if (
    error instanceof TypeError ||
    /network|fetch|timed?\s*out|connection/.test(description)
  ) {
    return 'Unable to reach the invitation service. Check your connection and try again.'
  }
  return message && !/[0-9a-f]{64}/i.test(message)
    ? message
    : 'The invitation could not be sent. Please try again.'
}

type InvitationAcceptanceDependencies = {
  getCurrentUser: () => Promise<{ email?: string | null } | null>
  acceptToken: (token: string) => Promise<string>
}

export async function acceptInvitationWithAuthenticatedUser(
  dependencies: InvitationAcceptanceDependencies,
  token: string,
  invitedEmail: string,
) {
  const user = await dependencies.getCurrentUser()
  if (!user?.email) {
    throw new Error('Sign in with the invited email address to continue.')
  }
  if (user.email.trim().toLowerCase() !== invitedEmail.trim().toLowerCase()) {
    throw new Error('Sign in with the confirmed email address that received this invitation.')
  }
  return dependencies.acceptToken(token)
}
