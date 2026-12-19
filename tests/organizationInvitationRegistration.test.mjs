import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'
import {
  acceptInvitationWithAuthenticatedUser,
  createInvitationAcceptancePath,
  createAuthPath,
  createInvitationSignupInput,
  getAuthenticatedGuestRedirectPath,
  getDisplayedInvitationStatus,
  getInvitationToken,
  getSafeInvitationReturnPath,
  getSafeInternalReturnPath,
  invitationRequestErrorMessage,
  isSafeInvitationReturnPath,
  invitationSignupSchema,
  isPendingSignupSessionReady,
} from '../src/lib/invitationRegistration.ts'
import { mapInvitationRpcError } from '../supabase/functions/invite-organization-member/errorMapping.ts'

test('new invitee registration validates the full name and confirmed password', () => {
  const valid = invitationSignupSchema.safeParse({
    fullName: '  Alex Morgan  ',
    password: 'a-secure-password',
    confirmPassword: 'a-secure-password',
  })
  assert.equal(valid.success, true)
  assert.equal(valid.data.fullName, 'Alex Morgan')

  const mismatch = invitationSignupSchema.safeParse({
    fullName: 'Alex Morgan',
    password: 'a-secure-password',
    confirmPassword: 'a-different-password',
  })
  assert.equal(mismatch.success, false)
  assert.equal(mismatch.error.issues[0]?.path[0], 'confirmPassword')
})

test('new invitee signup uses the invited email and returns to the tokenized acceptance step', () => {
  const input = createInvitationSignupInput(
    '  EMPLOYEE@EXAMPLE.TEST ',
    ' Alex Morgan ',
    'a-secure-password',
    'https://clyvora.example/accept-invitation?token=0123456789abcdef',
  )

  assert.deepEqual(input, {
    email: 'employee@example.test',
    password: 'a-secure-password',
    options: {
      emailRedirectTo:
        'https://clyvora.example/accept-invitation?token=0123456789abcdef',
      data: { full_name: 'Alex Morgan' },
    },
  })
})

test('a newly created invitee accepts with their authenticated user and original invitation token', async () => {
  const calls = []
  const invitedEmail = 'employee@example.test'
  const token = 'a'.repeat(64)
  let createdAccount

  const signupInput = createInvitationSignupInput(
    invitedEmail,
    'Alex Morgan',
    'a-secure-password',
    `https://clyvora.example/accept-invitation?token=${token}`,
  )
  createdAccount = {
    id: 'new-user-id',
    email: signupInput.email,
    email_confirmed_at: new Date().toISOString(),
  }
  calls.push(['signup', signupInput.email])

  assert.equal(isPendingSignupSessionReady(createdAccount.id, null), false)
  assert.deepEqual(calls, [['signup', invitedEmail]])

  const organizationId = isPendingSignupSessionReady(
    createdAccount.id,
    createdAccount.id,
  )
    ? await acceptInvitationWithAuthenticatedUser(
        {
          getCurrentUser: async () => createdAccount,
          acceptToken: async (acceptanceToken) => {
            calls.push(['accept', acceptanceToken])
            return 'organization-id'
          },
        },
        token,
        invitedEmail,
      )
    : null

  assert.equal(organizationId, 'organization-id')
  assert.deepEqual(calls, [
    ['signup', invitedEmail],
    ['accept', token],
  ])
})

test('an unauthenticated or mismatched account cannot invoke invitation acceptance', async () => {
  let rpcCalled = false
  const acceptToken = async () => {
    rpcCalled = true
    return 'organization-id'
  }
  const token = 'b'.repeat(64)

  await assert.rejects(
    acceptInvitationWithAuthenticatedUser(
      { getCurrentUser: async () => null, acceptToken },
      token,
      'employee@example.test',
    ),
    /Sign in with the invited email address/,
  )
  await assert.rejects(
    acceptInvitationWithAuthenticatedUser(
      {
        getCurrentUser: async () => ({ email: 'other@example.test' }),
        acceptToken,
      },
      token,
      'employee@example.test',
    ),
    /confirmed email address/,
  )
  assert.equal(rpcCalled, false)
})

test('invitation token is preserved and only a 64-character hex token is accepted', () => {
  const token = 'a'.repeat(64)
  assert.equal(getInvitationToken(`?token=${token}#confirmation`), token)
  assert.equal(getInvitationToken('?token=not-a-valid-token'), null)
  assert.equal(getInvitationToken(''), null)
  assert.equal(
    createInvitationAcceptancePath(token),
    `/accept-invitation?token=${token}`,
  )
  assert.equal(createInvitationAcceptancePath('short-token'), null)
  assert.equal(
    isSafeInvitationReturnPath(`/accept-invitation?token=${token}`),
    true,
  )
  assert.equal(
    isSafeInvitationReturnPath('https://evil.example/accept-invitation?token=' + token),
    false,
  )
  assert.equal(
    isSafeInvitationReturnPath(`/accept-invitation?token=${token}&next=/app`),
    false,
  )
})

test('active invitation token follows the current URL query after route changes', async () => {
  const firstToken = 'a'.repeat(64)
  const nextToken = 'b'.repeat(64)
  const pageSource = await readFile(
    new URL('../src/pages/OrganizationInvitationsPage.tsx', import.meta.url),
    'utf8',
  )

  assert.equal(getInvitationToken(`?token=${firstToken}`), firstToken)
  assert.equal(getInvitationToken(`?token=${nextToken}`), nextToken)
  assert.equal(getInvitationToken('?token=invalid'), null)
  assert.match(
    pageSource,
    /const token = useMemo\([\s\S]*?getInvitationToken\(location\.search\)[\s\S]*?\[location\.search\]/,
  )
  assert.doesNotMatch(pageSource, /const \[token\]\s*=\s*useState/)
})

test('a failed invitation lookup cannot display a preview from the previous token', async () => {
  const pageSource = await readFile(
    new URL('../src/pages/OrganizationInvitationsPage.tsx', import.meta.url),
    'utf8',
  )

  assert.match(
    pageSource,
    /const \[invitationPreview, setInvitationPreview\] = useState<\{[\s\S]*?token: string[\s\S]*?invitation: InvitationInfo[\s\S]*?\} \| null>\(null\)/,
  )
  assert.match(
    pageSource,
    /const invitation =\s*invitationPreview\?\.token === token\s*\? invitationPreview\.invitation\s*: null/,
  )
  assert.match(
    pageSource,
    /setIsLoading\(true\)\s*setError\(null\)\s*setInvitationPreview\(null\)/,
  )
  assert.match(
    pageSource,
    /setInvitationPreview\(\{ token, invitation: parsed\.data\[0\] \}\)/,
  )
  assert.doesNotMatch(pageSource, /setInvitation\(parsed\.data\[0\]\)/)
})

test('expired invitations are displayed as expired without changing stored status', () => {
  const now = new Date('2026-12-13T14:00:00.000Z')
  assert.equal(
    getDisplayedInvitationStatus(
      'pending',
      '2026-12-13T13:59:59.000Z',
      now,
    ),
    'expired',
  )
  assert.equal(
    getDisplayedInvitationStatus(
      'pending',
      '2026-12-13T14:00:01.000Z',
      now,
    ),
    'pending',
  )
  assert.equal(
    getDisplayedInvitationStatus(
      'revoked',
      '2026-12-13T13:59:59.000Z',
      now,
    ),
    'revoked',
  )
})

test('invitation RPC rate limits preserve their 403 message without misclassifying permission errors', () => {
  assert.deepEqual(
    mapInvitationRpcError({
      code: '42501',
      message:
        'Invitation rate limit reached for this organization. Please try again later.',
    }),
    {
      status: 403,
      message:
        'Invitation rate limit reached for this organization. Please try again later.',
    },
  )
  assert.deepEqual(
    mapInvitationRpcError({
      code: '42501',
      message: 'Only an organization owner can invite members.',
    }),
    {
      status: 403,
      message: 'Only an organization owner can invite members.',
    },
  )
})

test('invitation request failures map to clear user-facing messages', async () => {
  assert.equal(
    await invitationRequestErrorMessage({
      status: 409,
      message: 'This email is already a member or has a pending invitation.',
    }),
    'This email is already a member or has a pending invitation.',
  )
  assert.equal(
    await invitationRequestErrorMessage({
      status: 403,
      message: 'Only an organization owner can invite members.',
    }),
    'Only an organization owner can send or revoke invitations.',
  )
  assert.equal(
    await invitationRequestErrorMessage({
      status: 429,
      message: 'Invitation rate limit reached for this organization.',
    }),
    'Invitation rate limit reached. Wait before trying again.',
  )
  assert.equal(
    await invitationRequestErrorMessage({
      status: 400,
      message: 'Enter a valid email address and organization role.',
    }),
    'Enter a valid email address and organization role.',
  )
})

test('HTTP 403 FunctionsHttpError responses classify invitation rate limits before owner permissions', async () => {
  const response = new Response(
    JSON.stringify({
      message:
        'Invitation rate limit reached for this organization. Please try again later.',
    }),
    {
      status: 403,
      headers: { 'Content-Type': 'application/json' },
    },
  )

  assert.equal(
    await invitationRequestErrorMessage({
      context: response,
      message: 'Edge Function returned a non-2xx status code',
    }),
    'Invitation rate limit reached. Wait before trying again.',
  )

  assert.equal(
    await invitationRequestErrorMessage({
      context: new Response(
        JSON.stringify({ message: 'Only an organization owner can invite members.' }),
        { status: 403, headers: { 'Content-Type': 'application/json' } },
      ),
      message: 'Edge Function returned a non-2xx status code',
    }),
    'Only an organization owner can send or revoke invitations.',
  )
})

test('login, switch-account, confirmation and recovery return paths survive refresh data loss', () => {
  const token = 'b'.repeat(64)
  const acceptancePath = `/accept-invitation?token=${token}`

  assert.equal(
    createAuthPath('/login', acceptancePath),
    `/login?returnTo=%2Faccept-invitation%3Ftoken%3D${token}`,
  )
  assert.equal(
    getSafeInvitationReturnPath(
      `?returnTo=${encodeURIComponent(acceptancePath)}#confirmation`,
    ),
    acceptancePath,
  )
  assert.equal(
    getSafeInvitationReturnPath(
      '',
      acceptancePath,
    ),
    acceptancePath,
  )
  assert.equal(
    getSafeInternalReturnPath(
      `?returnTo=${encodeURIComponent(acceptancePath)}#access_token=example`,
    ),
    acceptancePath,
  )
  assert.equal(
    getSafeInternalReturnPath('', '/onboarding'),
    '/onboarding',
  )
})

test('authenticated login preserves only a validated invitation return path', async () => {
  const token = 'e'.repeat(64)
  const invitationPath = `/accept-invitation?token=${token}`
  const appSource = await readFile(
    new URL('../src/App.tsx', import.meta.url),
    'utf8',
  )

  assert.equal(
    getAuthenticatedGuestRedirectPath(
      `?returnTo=${encodeURIComponent(invitationPath)}`,
    ),
    invitationPath,
  )
  assert.equal(
    getAuthenticatedGuestRedirectPath('?returnTo=https%3A%2F%2Fevil.example'),
    '/app',
  )
  assert.equal(getAuthenticatedGuestRedirectPath(''), '/app')
  assert.match(
    appSource,
    /getAuthenticatedGuestRedirectPath\(location\.search\)/,
  )
})

test('password recovery and auth callback return paths reject malformed or external paths', () => {
  const token = 'c'.repeat(64)
  const acceptancePath = `/accept-invitation?token=${token}`

  assert.equal(
    createAuthPath('/forgot-password', acceptancePath),
    `/forgot-password?returnTo=%2Faccept-invitation%3Ftoken%3D${token}`,
  )
  assert.equal(
    getSafeInvitationReturnPath(
      `?returnTo=${encodeURIComponent(acceptancePath)}&code=example`,
    ),
    acceptancePath,
  )
  assert.equal(
    getSafeInvitationReturnPath(
      '?returnTo=https%3A%2F%2Fevil.example%2Faccept-invitation',
      acceptancePath,
    ),
    null,
  )
  assert.equal(
    getSafeInvitationReturnPath(
      '',
      'https://evil.example/accept-invitation',
    ),
    null,
  )
  assert.equal(
    getSafeInvitationReturnPath(
      '',
      `/accept-invitation?token=${token}&next=/app`,
    ),
    null,
  )
  assert.equal(
    getSafeInvitationReturnPath(
      '?returnTo=%2Faccept-invitation%3Ftoken%3Dshort',
    ),
    null,
  )
})

test('requesting another reset from an invitation callback preserves its validated return path', async () => {
  const token = 'd'.repeat(64)
  const invitationReturn = `/accept-invitation?token=${token}`
  const retryPath = createAuthPath('/forgot-password', invitationReturn)
  const pageSource = await readFile(
    new URL('../src/pages/PasswordRecoveryPage.tsx', import.meta.url),
    'utf8',
  )

  assert.equal(
    retryPath,
    `/forgot-password?returnTo=%2Faccept-invitation%3Ftoken%3D${token}`,
  )
  assert.equal(
    getSafeInvitationReturnPath(new URL(retryPath, 'https://clyvora.example').search),
    invitationReturn,
  )
  assert.match(
    pageSource,
    /<Link\s+className="text-link"\s+to=\{createAuthPath\('\/forgot-password', invitationReturn\)\}/,
  )
})
