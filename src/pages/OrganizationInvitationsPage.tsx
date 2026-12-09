import { useEffect, useState, type FormEvent } from 'react'
import {
  ArrowRight,
  Check,
  Clipboard,
  Mail,
  ShieldCheck,
  TriangleAlert,
  UsersRound,
} from 'lucide-react'
import { Link, useLocation, useNavigate, useSearchParams } from 'react-router-dom'
import type { ReactNode } from 'react'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import { supabase } from '../lib/supabase'
import { hasOrganizationPermission } from '../lib/organizationManagement'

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
      setError(messageFrom(sendError))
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
              This email already has a CLYVORA account, so no email was sent.
              Share this one-time link only with the invited person. Acceptance
              requires signing in with the invited email.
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
                    {invitation.status === 'accepted'
                      ? `Accepted ${invitation.accepted_at ? dateLabel(invitation.accepted_at) : ''}`
                      : invitation.status === 'pending'
                        ? `Expires ${dateLabel(invitation.expires_at)}`
                        : roleLabel(invitation.status)}
                  </small>
                </div>
                <span className={`invitation-status invitation-status-${invitation.status}`}>
                  {roleLabel(invitation.status)}
                </span>
                {invitation.status === 'pending' && (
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
  const { session } = useAuth()
  const { refreshOrganizations } = useOrganizationAccess()
  const navigate = useNavigate()
  const location = useLocation()
  const [searchParams] = useSearchParams()
  const [token] = useState(() => searchParams.get('token') ?? '')
  const [invitation, setInvitation] = useState<InvitationInfo | null>(null)
  const [password, setPassword] = useState('')
  const [confirmPassword, setConfirmPassword] = useState('')
  const [isLoading, setIsLoading] = useState(true)
  const [isSubmitting, setIsSubmitting] = useState(false)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    if (searchParams.has('token')) {
      navigate('/accept-invitation', { replace: true })
    }
  }, [navigate, searchParams])

  useEffect(() => {
    let active = true
    // Reset the acceptance view while verifying the URL token for this session.
    // oxlint-disable-next-line react/set-state-in-effect
    setIsLoading(true)
    setError(null)
    if (!token || !session?.user.id) {
      setError(
        token
          ? 'Sign in with the invited email address to continue.'
          : 'The invitation link is missing its one-time token.',
      )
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
        if (active) setInvitation(parsed.data[0])
      } catch (loadError: unknown) {
        if (active) setError(messageFrom(loadError))
      } finally {
        if (active) setIsLoading(false)
      }
    })()

    return () => {
      active = false
    }
  }, [session?.user.id, token])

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
      setError('Sign in with the email address that received this invitation.')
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
      const { data: organizationId, error: acceptError } = await supabase.rpc(
        'accept_organization_invitation',
        { p_token: token },
      )
      if (acceptError) throw acceptError
      if (typeof organizationId !== 'string') {
        throw new Error(
          'The invitation was accepted, but the organization identifier was unavailable. Refresh before retrying.',
        )
      }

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
    } catch (acceptError: unknown) {
      setError(messageFrom(acceptError))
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
    navigate('/login', {
      replace: true,
      state: { from: `${location.pathname}?token=${encodeURIComponent(token)}` },
    })
  }

  return (
    <main className="app-content invitation-accept-page">
      <section className="onboarding-card invitation-accept-card">
        <span className="eyebrow">ORGANIZATION INVITATION</span>
        <h1>Join an organization</h1>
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
              Invite sent to {invitation.invited_email}. Expires{' '}
              {dateLabel(invitation.invitation_expires_at)}.
            </p>
            {session?.user.email?.trim().toLowerCase() !==
              invitation.invited_email.toLowerCase() && (
              <Feedback>
                You are signed in as {session?.user.email ?? 'another account'}.
                Use the account that received this invitation.
              </Feedback>
            )}
            {invitation.requires_password_setup && (
              <p className="management-form-note">
                Set a password for your new CLYVORA account before joining.
              </p>
            )}
            {error && <Feedback>{error}</Feedback>}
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
            {session?.user.email?.trim().toLowerCase() !==
              invitation.invited_email.toLowerCase() && (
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
