import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import {
  ArrowRight,
  Check,
  CheckCircle2,
  Clipboard,
  KeyRound,
  Mail,
  ShieldCheck,
  TriangleAlert,
  UsersRound,
} from 'lucide-react'
import { Link, useLocation, useNavigate } from 'react-router-dom'
import type { ReactNode } from 'react'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import { supabase } from '../lib/supabase'
import { hasOrganizationPermission } from '../lib/organizationManagement'
import {
  acceptInvitationWithAuthenticatedUser,
  createInvitationSignupInput,
  createInvitationAcceptancePath,
  createAuthPath,
  getDisplayedInvitationStatus,
  getInvitationToken,
  invitationRequestErrorMessage,
  invitationSignupSchema,
  isPendingSignupSessionReady,
} from '../lib/invitationRegistration'

const inviteRoles = ['admin', 'manager', 'team_leader', 'member'] as const
const inviteSchema = z.object({
  email: z.string().trim().email('Enter a valid email address.').max(254),
  roleKey: z.enum(inviteRoles),
})
const invitationSchema = z.object({
  id: z.string().uuid(),
  invited_email: z.string().email(),
  role_key: z.enum(inviteRoles),
  status: z.enum(['pending', 'accepted', 'revoked', 'expired']),
  created_at: z.string(),
  expires_at: z.string(),
  accepted_at: z.string().nullable(),
})
const inviteResponseSchema = z.object({
  email_sent: z.boolean(),
  acceptance_url: z.string().url().optional(),
  message: z.string().optional(),
})
const invitationInfoSchema = z.object({
  organization_name: z.string(),
  invited_email: z.string().email(),
  role_key: z.enum(inviteRoles),
  requires_password_setup: z.boolean(),
  invitation_expires_at: z.string(),
})
const passwordSchema = z
  .object({
    password: z.string().min(8, 'Use at least 8 characters.').max(128),
    confirmPassword: z.string(),
  })
  .refine((value) => value.password === value.confirmPassword, {
    message: 'Passwords do not match.',
    path: ['confirmPassword'],
  })

type Invitation = z.infer<typeof invitationSchema>
type InvitationInfo = z.infer<typeof invitationInfoSchema>

function messageFrom(error: unknown) {
  return error instanceof Error
    ? error.message
    : 'The invitation request could not be completed.'
}

function invitationMessageFrom(error: unknown) {
  const message = messageFrom(error)
  if (/already been accepted|already used/i.test(message)) {
    return 'This invitation has already been accepted.'
  }
  if (/revoked/i.test(message)) {
    return 'This invitation was revoked by the organization.'
  }
  if (/expired/i.test(message)) {
    return 'This invitation has expired. Ask the organization owner for a new invitation.'
  }
  if (/invalid|unavailable/i.test(message)) {
    return 'This invitation link is invalid or unavailable. Ask the organization owner for a new invitation.'
  }
  if (/email.*match|invited email|account/i.test(message)) {
    return 'Sign in with the confirmed email address that received this invitation.'
  }
  return message
}

function roleLabel(roleKey: string) {
  if (roleKey === 'member') return 'Employee'
  return roleKey
    .split('_')
    .map((part) => part.charAt(0).toUpperCase() + part.slice(1))
    .join(' ')
}

function dateLabel(value: string) {
  const date = new Date(value)
  return Number.isNaN(date.getTime())
    ? 'Unknown date'
    : new Intl.DateTimeFormat(undefined, {
        dateStyle: 'medium',
        timeStyle: 'short',
      }).format(date)
}

function Feedback({
  children,
  success = false,
}: {
  children: ReactNode
  success?: boolean
}) {
  return (
    <div className={`form-alert${success ? ' success' : ''}`} role={success ? 'status' : 'alert'}>
      {success ? (
        <Check size={17} aria-hidden="true" />
      ) : (
        <TriangleAlert size={17} aria-hidden="true" />
      )}
      <span>{children}</span>
    </div>
  )
}

export function OrganizationInvitationsPage() {
  const { selectedOrganization } = useOrganizationAccess()
  const [email, setEmail] = useState('')
  const [roleKey, setRoleKey] = useState<(typeof inviteRoles)[number]>('member')
  const [invitations, setInvitations] = useState<Invitation[]>([])
  const [isLoading, setIsLoading] = useState(true)
  const [isSubmitting, setIsSubmitting] = useState(false)
  const [access, setAccess] = useState<'loading' | 'allowed' | 'denied'>('loading')
  const [error, setError] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const [acceptanceUrl, setAcceptanceUrl] = useState<string | null>(null)

  function displayedInvitationStatus(invitation: Invitation) {
    return getDisplayedInvitationStatus(
      invitation.status,
      invitation.expires_at,
    )
  }

  useEffect(() => {
    let active = true
    const organizationId = selectedOrganization?.id
    // Load state is scoped to the currently selected organization.
    // oxlint-disable-next-line react/set-state-in-effect
    setAccess('loading')
    setIsLoading(true)
    setError(null)
    setInvitations([])
    if (!organizationId) {
      setAccess('denied')
      setIsLoading(false)
      return
    }

    void (async () => {
      try {
        const allowed = await hasOrganizationPermission(
          organizationId,
          'memberships:manage',
        )
        if (!active) return
        if (!allowed) {
          setAccess('denied')
          setIsLoading(false)
          return
        }

        setAccess('allowed')
        const { data, error: listError } = await supabase
          .from('organization_invitations')
          .select(
            'id, invited_email, role_key, status, created_at, expires_at, accepted_at',
          )
          .eq('organization_id', organizationId)
          .order('created_at', { ascending: false })
        if (listError) throw listError
        const parsed = z.array(invitationSchema).safeParse(data ?? [])
        if (!parsed.success) {
          throw new Error('Invitation records did not match the expected format.')
        }
        if (active) setInvitations(parsed.data)
      } catch (loadError: unknown) {
        if (active) {
          setAccess('denied')
          setError(messageFrom(loadError))
        }
      } finally {
        if (active) setIsLoading(false)
      }
    })()

    return () => {
      active = false
    }
  }, [selectedOrganization?.id])

  async function reloadInvitations() {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return
    const { data, error: listError } = await supabase
      .from('organization_invitations')
      .select(
        'id, invited_email, role_key, status, created_at, expires_at, accepted_at',
      )
      .eq('organization_id', organizationId)
      .order('created_at', { ascending: false })
    if (listError) throw listError
    const parsed = z.array(invitationSchema).safeParse(data ?? [])
    if (!parsed.success) {
      throw new Error('Invitation records did not match the expected format.')
    }
    setInvitations(parsed.data)
  }

  async function sendInvitation(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setError(null)
    setNotice(null)
    setAcceptanceUrl(null)
    const parsedInput = inviteSchema.safeParse({ email, roleKey })
    if (!parsedInput.success) {
      setError(parsedInput.error.issues[0]?.message ?? 'Check the invitation details.')
      return
    }
    const organizationId = selectedOrganization?.id
    if (!organizationId) {
      setError('Select an organization before inviting a member.')
      return
    }

    setIsSubmitting(true)
    try {
      const { data, error: invokeError } = await supabase.functions.invoke(
        'invite-organization-member',
        {
          body: {
            organization_id: organizationId,
            email: parsedInput.data.email.toLowerCase(),
            role_key: parsedInput.data.roleKey,
          },
        },
      )
      if (invokeError) throw invokeError
      const response = inviteResponseSchema.safeParse(data)
      if (!response.success) {
        throw new Error('The invitation service returned an invalid response.')
      }

      setEmail('')
      setNotice(
        response.data.email_sent
          ? `Invitation email sent to ${parsedInput.data.email}.`
          : response.data.message ??
              'Create a secure link and deliver it to the invited person.',
      )
      setAcceptanceUrl(response.data.acceptance_url ?? null)
      await reloadInvitations()
    } catch (sendError: unknown) {
      setError(await invitationRequestErrorMessage(sendError))
    } finally {
      setIsSubmitting(false)
    }
  }

  async function revokeInvitation(invitationId: string) {
    const organizationId = selectedOrganization?.id
    if (!organizationId) return
    setError(null)
    setNotice(null)
    setIsSubmitting(true)
    try {
      const { error: revokeError } = await supabase.rpc(
        'revoke_organization_invitation',
        {
          p_organization_id: organizationId,
          p_invitation_id: invitationId,
        },
      )
      if (revokeError) throw revokeError
      setNotice('Invitation revoked.')
      await reloadInvitations()
    } catch (revokeError: unknown) {
      setError(messageFrom(revokeError))
    } finally {
      setIsSubmitting(false)
    }
  }

  async function copyInvitationLink() {
    if (!acceptanceUrl) return
    try {
      await navigator.clipboard.writeText(acceptanceUrl)
      setNotice('One-time invitation link copied. Share it only with the invited person.')
    } catch (copyError: unknown) {
      setError(
        copyError instanceof Error
          ? copyError.message
          : 'The invitation link could not be copied.',
      )
    }
  }

  if (access === 'loading' || isLoading) {
    return (
      <main className="app-content management-page">
        <div className="loading-panel" aria-live="polite">
          <span className="loading-spinner" aria-hidden="true" />
          <p>Loading organization invitations...</p>
        </div>
      </main>
    )
  }

  if (access === 'denied') {
    return (
      <main className="app-content management-page">
        <section className="management-panel">
          <span className="panel-eyebrow">ORGANIZATION ACCESS</span>
          <h1>Invitations are restricted</h1>
          {error ? (
            <Feedback>{error}</Feedback>
          ) : (
            <p>Only the organization Owner can invite or remove members.</p>
          )}
        </section>
      </main>
    )
  }

  return (
    <main className="app-content management-page invitation-page">
      <header className="management-header">
        <div>
          <span className="eyebrow">ORGANIZATION ACCESS</span>
          <h1>Members &amp; invitations</h1>
          <p>
            Invite people into {selectedOrganization?.name ?? 'this organization'}.
            Organization Owners control membership and organization roles.
          </p>
        </div>
        <span className="management-count">
          {invitations.length} {invitations.length === 1 ? 'invitation' : 'invitations'}
        </span>
      </header>

      {error && <Feedback>{error}</Feedback>}
      {notice && <Feedback success>{notice}</Feedback>}

      <section className="management-panel invitation-create-panel">
        <div className="management-section-heading">
          <div>
            <span className="panel-eyebrow">SECURE INVITATION</span>
            <h2>Invite an organization member</h2>
          </div>
          <ShieldCheck size={20} aria-hidden="true" />
        </div>
        <p className="management-form-note">
          Invitations expire after seven days. Owner cannot be assigned through an
          invitation. Project roles are assigned separately on each project.
          Create a matching employee record with this work email before the invitee
          accepts; acceptance is blocked until that record exists.
        </p>
        <form className="management-form invitation-form" onSubmit={(event) => void sendInvitation(event)}>
          <div className="management-form-grid">
            <div className="form-field">
              <label htmlFor="invitation-email">Work email</label>
              <input
                id="invitation-email"
                type="email"
                autoComplete="email"
                maxLength={254}
                value={email}
                onChange={(event) => setEmail(event.target.value)}
                placeholder="colleague@company.com"
                required
              />
            </div>
            <div className="form-field">
              <label htmlFor="invitation-role">Organization role</label>
              <select
                id="invitation-role"
                value={roleKey}
                onChange={(event) =>
                  setRoleKey(event.target.value as (typeof inviteRoles)[number])
                }
              >
                {inviteRoles.map((role) => (
                  <option key={role} value={role}>
                    {roleLabel(role)}
                  </option>
                ))}
              </select>
            </div>
          </div>
          <div className="management-form-actions">
            <button
              className="primary-button"
              type="submit"
              disabled={isSubmitting || !email.trim()}
            >
              <Mail size={16} aria-hidden="true" />
              {isSubmitting ? 'Preparing invitation...' : 'Send invitation'}
              {!isSubmitting && <ArrowRight size={16} aria-hidden="true" />}
            </button>
          </div>
        </form>

        {acceptanceUrl && (
          <div className="invitation-link-callout">
            <p>
              Email delivery is unavailable. The invitation remains active;
              share this one-time link only with the invited person. Account
              creation and acceptance still require the invited email address.
            </p>
            <div className="invitation-link-control">
              <input
                aria-label="One-time invitation link"
                readOnly
                value={acceptanceUrl}
                onFocus={(event) => event.currentTarget.select()}
              />
              <button
                className="button-secondary"
                type="button"
                onClick={() => void copyInvitationLink()}
              >
                <Clipboard size={15} aria-hidden="true" />
                Copy link
              </button>
            </div>
          </div>
        )}
      </section>

      <section className="management-panel">
        <div className="management-section-heading">
          <div>
            <span className="panel-eyebrow">INVITATION HISTORY</span>
            <h2>Organization invitations</h2>
          </div>
          <span className="management-count">{invitations.length}</span>
        </div>
        {invitations.length ? (
          <div className="invitation-list">
            {invitations.map((invitation) => (
              (() => {
                const displayedStatus = displayedInvitationStatus(invitation)
                return (
                  <article className="invitation-row" key={invitation.id}>
                    <span className="management-avatar">
                      <UsersRound size={17} aria-hidden="true" />
                    </span>
                    <div className="invitation-row-copy">
                      <strong>{invitation.invited_email}</strong>
                      <span>
                        {roleLabel(invitation.role_key)} · Created {dateLabel(invitation.created_at)}
                      </span>
                      <small>
                        {displayedStatus === 'accepted'
                          ? `Accepted ${invitation.accepted_at ? dateLabel(invitation.accepted_at) : ''}`
                          : displayedStatus === 'pending'
                            ? `Expires ${dateLabel(invitation.expires_at)}`
                            : displayedStatus === 'expired'
                              ? `Expired ${dateLabel(invitation.expires_at)}`
                              : roleLabel(displayedStatus)}
                      </small>
                    </div>
                    <span className={`invitation-status invitation-status-${displayedStatus}`}>
                      {roleLabel(displayedStatus)}
                    </span>
                    {displayedStatus === 'pending' && (
                      <button
                        className="project-member-remove"
                        type="button"
                        disabled={isSubmitting}
                        onClick={() => void revokeInvitation(invitation.id)}
                      >
                        Revoke
                      </button>
                    )}
                  </article>
                )
              })()
            ))}
          </div>
        ) : (
          <div className="management-empty management-empty-compact">
            <Mail size={22} aria-hidden="true" />
            <h2>No invitations yet</h2>
            <p>New invitations and their status will appear here.</p>
          </div>
        )}
      </section>
    </main>
  )
}

export function AcceptOrganizationInvitationPage() {
  const { session, isLoading: isAuthLoading } = useAuth()
  const { refreshOrganizations } = useOrganizationAccess()
  const location = useLocation()
  const navigate = useNavigate()
  const token = useMemo(
    () => getInvitationToken(location.search) ?? '',
    [location.search],
  )
  const acceptancePath = createInvitationAcceptancePath(token) ?? '/accept-invitation'
  const [invitationPreview, setInvitationPreview] = useState<{
    token: string
    invitation: InvitationInfo
  } | null>(null)
  const invitation =
    invitationPreview?.token === token ? invitationPreview.invitation : null
  const [fullName, setFullName] = useState('')
  const [password, setPassword] = useState('')
  const [confirmPassword, setConfirmPassword] = useState('')
  const [isLoading, setIsLoading] = useState(true)
  const [isSubmitting, setIsSubmitting] = useState(false)
  const [confirmationSent, setConfirmationSent] = useState(false)
  const [pendingSignupUserId, setPendingSignupUserId] = useState<string | null>(
    null,
  )
  const [error, setError] = useState<string | null>(null)
  const signupAcceptanceStarted = useRef<string | null>(null)

  useEffect(() => {
    if (isAuthLoading) return

    let active = true
    // Reset the acceptance view while verifying the URL token for this session.
    // oxlint-disable-next-line react/set-state-in-effect
    setIsLoading(true)
    setError(null)
    setInvitationPreview(null)
    setConfirmationSent(false)
    setPendingSignupUserId(null)
    signupAcceptanceStarted.current = null
    if (!token) {
      setError('The invitation link is missing its one-time token.')
      setIsLoading(false)
      return
    }

    void (async () => {
      try {
        const { data, error: invitationError } = await supabase.rpc(
          'get_organization_invitation',
          { p_token: token },
        )
        if (invitationError) throw invitationError
        const parsed = z.array(invitationInfoSchema).safeParse(data ?? [])
        if (!parsed.success || !parsed.data[0]) {
          throw new Error('This invitation is invalid, expired, or unavailable.')
        }
        if (active) {
          setInvitationPreview({ token, invitation: parsed.data[0] })
        }
      } catch (loadError: unknown) {
        if (active) setError(invitationMessageFrom(loadError))
      } finally {
        if (active) setIsLoading(false)
      }
    })()

    return () => {
      active = false
    }
  }, [isAuthLoading, session?.user.id, token])

  const completeAcceptance = useCallback(async () => {
    if (!invitation) {
      throw new Error('The invitation is unavailable. Reopen the link from the invitation email.')
    }

    const organizationId = await acceptInvitationWithAuthenticatedUser(
      {
        getCurrentUser: async () => {
          const { data, error: userError } = await supabase.auth.getUser()
          if (userError) throw userError
          return data.user
        },
        acceptToken: async (invitationToken) => {
          const { data, error: acceptError } = await supabase.rpc(
            'accept_organization_invitation',
            { p_token: invitationToken },
          )
          if (acceptError) {
            const { error: validationError } = await supabase.rpc(
              'get_organization_invitation',
              { p_token: invitationToken },
            )
            if (validationError) throw validationError
            throw acceptError
          }
          if (typeof data !== 'string') {
            throw new Error(
              'The invitation was accepted, but the organization identifier was unavailable. Refresh before retrying.',
            )
          }
          return data
        },
      },
      token,
      invitation.invited_email,
    )

    const refreshed = await refreshOrganizations(organizationId)
    if (refreshed.error) {
      throw new Error(
        `The invitation was accepted, but organization access could not be refreshed: ${refreshed.error}. Reload before continuing.`,
      )
    }
    if (!refreshed.organizations.some((organization) => organization.id === organizationId)) {
      throw new Error(
        'The invitation was accepted, but membership could not be verified. Reload before continuing.',
      )
    }
    navigate('/app', { replace: true })
  }, [invitation, navigate, refreshOrganizations, token])

  useEffect(() => {
    if (
      !isPendingSignupSessionReady(
        pendingSignupUserId,
        session?.user.id ?? null,
      ) ||
      signupAcceptanceStarted.current === pendingSignupUserId
    ) {
      return
    }

    signupAcceptanceStarted.current = pendingSignupUserId
    void (async () => {
      try {
        await completeAcceptance()
      } catch (acceptError: unknown) {
        signupAcceptanceStarted.current = null
        setPendingSignupUserId(null)
        setError(invitationMessageFrom(acceptError))
      } finally {
        setIsSubmitting(false)
      }
    })()
  }, [completeAcceptance, pendingSignupUserId, session?.user.id])

  async function registerInvitee(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setError(null)
    if (!token || !invitation || invitation.requires_password_setup !== true) {
      setError('This invitation is unavailable for new account registration.')
      return
    }

    const result = invitationSignupSchema.safeParse({
      fullName,
      password,
      confirmPassword,
    })
    if (!result.success) {
      setError(result.error.issues[0]?.message ?? 'Check your account details.')
      return
    }

    setIsSubmitting(true)
    let waitingForSession = false
    try {
      const signupInput = createInvitationSignupInput(
        invitation.invited_email,
        result.data.fullName,
        result.data.password,
        new URL(acceptancePath, window.location.origin).toString(),
      )
      const { data, error: signupError } =
        await supabase.auth.signUp(signupInput)
      if (signupError) throw signupError
      setPassword('')
      setConfirmPassword('')

      if (!data.session) {
        setConfirmationSent(true)
        return
      }
      if (
        data.session.user.email?.trim().toLowerCase() !==
        invitation.invited_email.toLowerCase()
      ) {
        throw new Error('Sign in with the confirmed email address that received this invitation.')
      }
      waitingForSession = true
      setPendingSignupUserId(data.session.user.id)
    } catch (signupError: unknown) {
      setError(invitationMessageFrom(signupError))
    } finally {
      if (!waitingForSession) setIsSubmitting(false)
    }
  }

  async function acceptInvitation(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setError(null)
    if (!token || !invitation) {
      setError('The invitation is unavailable. Reopen the link from the invitation email.')
      return
    }
    if (
      session?.user.email?.trim().toLowerCase() !==
      invitation.invited_email.toLowerCase()
    ) {
      setError('Sign in with the confirmed email address that received this invitation.')
      return
    }

    if (invitation.requires_password_setup) {
      const passwordResult = passwordSchema.safeParse({
        password,
        confirmPassword,
      })
      if (!passwordResult.success) {
        setError(passwordResult.error.issues[0]?.message ?? 'Check your password.')
        return
      }
    }

    setIsSubmitting(true)
    try {
      if (invitation.requires_password_setup) {
        const { error: passwordError } = await supabase.auth.updateUser({
          password,
        })
        if (passwordError) throw passwordError
      }
      await completeAcceptance()
    } catch (acceptError: unknown) {
      setError(invitationMessageFrom(acceptError))
    } finally {
      setIsSubmitting(false)
    }
  }

  async function switchAccount() {
    const { error: signOutError } = await supabase.auth.signOut()
    if (signOutError) {
      setError(signOutError.message)
      return
    }
    navigate(createAuthPath('/login', acceptancePath), {
      replace: true,
      state: { from: acceptancePath },
    })
  }

  return (
    <main className="app-content invitation-accept-page">
      <section className="onboarding-card invitation-accept-card">
        <span className="eyebrow">ORGANIZATION INVITATION</span>
        <h1>
          {!session && invitation?.requires_password_setup
            ? 'Accept invitation / create account'
            : 'Join an organization'}
        </h1>
        {isLoading ? (
          <div className="loading-panel" aria-live="polite">
            <span className="loading-spinner" aria-hidden="true" />
            <p>Verifying your invitation...</p>
          </div>
        ) : invitation ? (
          <>
            <p>
              You have been invited to join{' '}
              <strong>{invitation.organization_name}</strong> as{' '}
              <strong>{roleLabel(invitation.role_key)}</strong>.
            </p>
            <p className="management-form-note">
              Invitation for {invitation.invited_email}. Expires{' '}
              {dateLabel(invitation.invitation_expires_at)}.
            </p>
            {!session && (
              <>
                {invitation.requires_password_setup ? (
                  confirmationSent ? (
                    <div className="confirmation-panel" role="status" aria-live="polite">
                      <CheckCircle2 size={28} aria-hidden="true" />
                      <h2>Verify your email</h2>
                      <p>
                        If email confirmation is required, check{' '}
                        <strong>{invitation.invited_email}</strong> for a
                        confirmation link. It will return you to this invitation;
                        sign in with the same address if prompted.
                      </p>
                      <Link
                        className="button-secondary"
                        to={createAuthPath('/login', acceptancePath)}
                        state={{ email: invitation.invited_email, from: acceptancePath }}
                      >
                        Sign in
                      </Link>
                    </div>
                  ) : (
                    <>
                      <p className="management-form-note">
                        Create your account with the invited email address. Your
                        organization access is granted only after verification and
                        secure invitation acceptance.
                      </p>
                      {error && <Feedback>{error}</Feedback>}
                      <form
                        className="organization-form invitation-accept-form"
                        onSubmit={(event) => void registerInvitee(event)}
                      >
                        <div className="form-field">
                          <label htmlFor="invite-full-name">Full name</label>
                          <input
                            id="invite-full-name"
                            autoComplete="name"
                            maxLength={120}
                            value={fullName}
                            onChange={(event) => setFullName(event.target.value)}
                            required
                          />
                        </div>
                        <div className="form-field">
                          <label htmlFor="invite-email">Invited email address</label>
                          <input
                            id="invite-email"
                            type="email"
                            autoComplete="email"
                            value={invitation.invited_email}
                            readOnly
                          />
                        </div>
                        <div className="form-field">
                          <label htmlFor="invite-password">Create password</label>
                          <input
                            id="invite-password"
                            type="password"
                            autoComplete="new-password"
                            minLength={8}
                            maxLength={128}
                            value={password}
                            onChange={(event) => setPassword(event.target.value)}
                            required
                          />
                        </div>
                        <div className="form-field">
                          <label htmlFor="invite-confirm-password">Confirm password</label>
                          <input
                            id="invite-confirm-password"
                            type="password"
                            autoComplete="new-password"
                            minLength={8}
                            maxLength={128}
                            value={confirmPassword}
                            onChange={(event) => setConfirmPassword(event.target.value)}
                            required
                          />
                        </div>
                        <button
                          className="primary-button"
                          type="submit"
                          disabled={isSubmitting}
                        >
                          {isSubmitting ? 'Creating account...' : 'Create account and accept'}
                          {!isSubmitting && <KeyRound size={16} aria-hidden="true" />}
                        </button>
                      </form>
                      <p className="auth-switch">
                        Already have an account?{' '}
                        <Link
                          className="text-link"
                          to={createAuthPath('/login', acceptancePath)}
                          state={{ email: invitation.invited_email, from: acceptancePath }}
                        >
                          Sign in
                        </Link>
                      </p>
                    </>
                  )
                ) : (
                  <>
                    <p className="management-form-note">
                      Sign in with the invited email address to continue. Only
                      the organization-assigned role can be granted.
                    </p>
                    <Link
                      className="primary-button"
                      to={createAuthPath('/login', acceptancePath)}
                      state={{ email: invitation.invited_email, from: acceptancePath }}
                    >
                      Sign in <ArrowRight size={15} aria-hidden="true" />
                    </Link>
                  </>
                )}
              </>
            )}
            {session && session.user.email?.trim().toLowerCase() !== invitation.invited_email.toLowerCase() && (
              <Feedback>
                You are signed in as {session?.user.email ?? 'another account'}.
                Use the account that received this invitation.
              </Feedback>
            )}
            {session && invitation.requires_password_setup && (
              <p className="management-form-note">
                Set a password for your new CLYVORA account before joining.
              </p>
            )}
            {session && error && <Feedback>{error}</Feedback>}
            {session && (
            <form
              className="organization-form invitation-accept-form"
              onSubmit={(event) => void acceptInvitation(event)}
            >
              {invitation.requires_password_setup && (
                <>
                  <div className="form-field">
                    <label htmlFor="invite-password">Create password</label>
                    <input
                      id="invite-password"
                      type="password"
                      autoComplete="new-password"
                      minLength={8}
                      maxLength={128}
                      value={password}
                      onChange={(event) => setPassword(event.target.value)}
                      required
                    />
                  </div>
                  <div className="form-field">
                    <label htmlFor="invite-confirm-password">Confirm password</label>
                    <input
                      id="invite-confirm-password"
                      type="password"
                      autoComplete="new-password"
                      minLength={8}
                      maxLength={128}
                      value={confirmPassword}
                      onChange={(event) => setConfirmPassword(event.target.value)}
                      required
                    />
                  </div>
                </>
              )}
              <button
                className="primary-button"
                type="submit"
                disabled={
                  isSubmitting ||
                  session?.user.email?.trim().toLowerCase() !==
                    invitation.invited_email.toLowerCase()
                }
              >
                {isSubmitting ? 'Accepting invitation...' : 'Accept invitation'}
                {!isSubmitting && <ArrowRight size={17} aria-hidden="true" />}
              </button>
            </form>
            )}
            {session && session.user.email?.trim().toLowerCase() !== invitation.invited_email.toLowerCase() && (
              <button
                className="text-link invitation-switch-account"
                type="button"
                onClick={() => void switchAccount()}
              >
                Sign out and switch account
              </button>
            )}
          </>
        ) : (
          <>
            <Feedback>{error ?? 'This invitation is invalid or expired.'}</Feedback>
            <Link className="text-link" to="/app">
              Return to CLYVORA <ArrowRight size={15} aria-hidden="true" />
            </Link>
          </>
        )}
      </section>
    </main>
  )
}
