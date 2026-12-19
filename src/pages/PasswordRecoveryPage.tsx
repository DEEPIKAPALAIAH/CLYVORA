import { useState, type FormEvent, type ReactNode } from 'react'
import {
  ArrowLeft,
  ArrowRight,
  CheckCircle2,
  KeyRound,
  LockKeyhole,
  ShieldCheck,
  TriangleAlert,
} from 'lucide-react'
import { Link, useLocation } from 'react-router-dom'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { Brand } from '../components/Brand'
import { supabase } from '../lib/supabase'
import {
  createAuthPath,
  getSafeInvitationReturnPath,
  isSafeInvitationReturnPath,
} from '../lib/invitationRegistration'

const emailSchema = z.string().trim().email('Enter a valid email address.').max(254)
const passwordSchema = z
  .object({
    password: z.string().min(8, 'Use at least 8 characters.').max(128, 'Password must be 128 characters or fewer.'),
    confirmation: z.string(),
  })
  .refine((value) => value.password === value.confirmation, {
    message: 'The passwords do not match.',
    path: ['confirmation'],
  })

function errorCode(error: unknown) {
  if (typeof error !== 'object' || error === null || !('code' in error)) return ''
  return typeof error.code === 'string' ? error.code.toLowerCase() : ''
}

function errorMessage(error: unknown, action: 'send' | 'update') {
  const code = errorCode(error)
  const message = error instanceof Error ? error.message : ''
  const description = `${code} ${message}`.toLowerCase()

  if (/rate.?limit|too many requests/.test(description)) {
    return 'Too many requests were made. Wait a little while, then try again.'
  }
  if (
    action === 'update' &&
    /expired|invalid.*token|token.*invalid|session.*missing|session_not_found|otp_expired|already used/.test(description)
  ) {
    return 'This password-reset link is invalid, expired, or has already been used. Request a new link to continue.'
  }
  if (/weak_password|password.*weak/.test(description)) {
    return 'Choose a stronger password that meets the requirements.'
  }
  if (
    error instanceof TypeError ||
    /network|fetch|timed?\s*out|connection/.test(description)
  ) {
    return 'Unable to reach the authentication service. Check your connection and try again.'
  }
  return action === 'send'
    ? 'The reset email could not be sent. Please try again.'
    : 'Your password could not be updated. Please try again.'
}

function hasAuthCallbackError(search: string, hash: string) {
  return [search, hash.replace(/^#/, '')].some((value) => {
    const params = new URLSearchParams(value)
    return params.has('error') || params.has('error_code') || params.has('error_description')
  })
}

function RecoveryLayout({ children }: { children: ReactNode }) {
  return (
    <div className="auth-layout">
      <aside className="auth-aside">
        <Brand inverse />
        <div className="auth-aside-copy">
          <h1>Secure account recovery</h1>
          <p>Use a private reset link to return to your CLYVORA account.</p>
        </div>
      </aside>
      <main className="auth-main">
        <div className="mobile-brand">
          <Brand />
        </div>
        <section className="auth-card" aria-labelledby="recovery-heading">
          {children}
          <div className="auth-assurance">
            <ShieldCheck size={15} aria-hidden="true" />
            <LockKeyhole size={13} aria-hidden="true" />
            <span>Your account is protected by secure authentication.</span>
          </div>
        </section>
      </main>
    </div>
  )
}

export function ForgotPasswordPage() {
  const location = useLocation()
  const locationState = location.state as
    | { email?: unknown; from?: unknown }
    | null
  const initialEmail = locationState?.email
  const invitationReturn = getSafeInvitationReturnPath(
    location.search,
    locationState?.from,
  )
  const [email, setEmail] = useState(typeof initialEmail === 'string' ? initialEmail : '')
  const [isSending, setIsSending] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [sentTo, setSentTo] = useState<string | null>(null)

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setError(null)
    setSentTo(null)
    const result = emailSchema.safeParse(email)
    if (!result.success) {
      setError(result.error.issues[0]?.message ?? 'Enter a valid email address.')
      return
    }

    setIsSending(true)
    try {
      const redirectUrl = new URL('/reset-password', window.location.origin)
      if (invitationReturn) {
        redirectUrl.searchParams.set('returnTo', invitationReturn)
      }
      const { error: resetError } = await supabase.auth.resetPasswordForEmail(
        result.data.toLowerCase(),
        { redirectTo: redirectUrl.toString() },
      )
      if (resetError) {
        setError(errorMessage(resetError, 'send'))
        return
      }
      setSentTo(result.data)
    } catch (resetError: unknown) {
      setError(errorMessage(resetError, 'send'))
    } finally {
      setIsSending(false)
    }
  }

  return (
    <RecoveryLayout>
      <span className="eyebrow">ACCOUNT RECOVERY</span>
      <h2 id="recovery-heading">Forgot your password?</h2>
      <p className="auth-subtitle">
        Enter the email address for your account and we’ll send a secure reset link.
      </p>
      {error && (
        <div className="form-alert" role="alert">
          <TriangleAlert size={17} aria-hidden="true" />
          <span>{error}</span>
        </div>
      )}
      {sentTo && (
        <div className="form-alert success" role="status" aria-live="polite">
          <CheckCircle2 size={17} aria-hidden="true" />
          <span>
            If an account exists for <strong>{sentTo}</strong>, a reset email has
            been sent. Check your inbox and spam folder.
          </span>
        </div>
      )}
      <form className="auth-form" onSubmit={(event) => void handleSubmit(event)} noValidate>
        <div className="form-field">
          <label htmlFor="recovery-email">Email address</label>
          <input
            id="recovery-email"
            type="email"
            autoComplete="email"
            inputMode="email"
            value={email}
            onChange={(event) => {
              setEmail(event.target.value)
              setError(null)
              setSentTo(null)
            }}
            placeholder="you@company.com"
            aria-invalid={Boolean(error)}
            required
          />
        </div>
        <button className="primary-button" type="submit" disabled={isSending}>
          {isSending ? (
            <>
              <span className="button-spinner" aria-hidden="true" />
              Sending reset link…
            </>
          ) : (
            <>
              Send reset link <KeyRound size={16} aria-hidden="true" />
            </>
          )}
        </button>
      </form>
      <p className="auth-switch">
        <Link
          className="text-link"
          to={createAuthPath('/login', invitationReturn)}
          state={{ email, ...(invitationReturn ? { from: invitationReturn } : {}) }}
        >
          <ArrowLeft size={14} aria-hidden="true" /> Back to sign in
        </Link>
      </p>
    </RecoveryLayout>
  )
}

export function ResetPasswordPage() {
  const { session, isLoading } = useAuth()
  const location = useLocation()
  const [password, setPassword] = useState('')
  const [confirmation, setConfirmation] = useState('')
  const [isUpdating, setIsUpdating] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [linkError, setLinkError] = useState(false)
  const [success, setSuccess] = useState(false)
  const invalidCallback = hasAuthCallbackError(location.search, location.hash)
  const requestedReturnTo = new URLSearchParams(location.search).get('returnTo')
  const invitationReturn =
    isSafeInvitationReturnPath(requestedReturnTo)
      ? requestedReturnTo
      : null
  const linkIsInvalid = !isLoading && (invalidCallback || !session || linkError)

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setError(null)
    const result = passwordSchema.safeParse({ password, confirmation })
    if (!result.success) {
      setError(result.error.issues[0]?.message ?? 'Check your password.')
      return
    }

    setIsUpdating(true)
    try {
      const { error: updateError } = await supabase.auth.updateUser({
        password: result.data.password,
      })
      if (updateError) {
        const message = errorMessage(updateError, 'update')
        setError(message)
        setLinkError(message.startsWith('This password-reset link'))
        return
      }
      setPassword('')
      setConfirmation('')
      setSuccess(true)
    } catch (updateError: unknown) {
      const message = errorMessage(updateError, 'update')
      setError(message)
      setLinkError(message.startsWith('This password-reset link'))
    } finally {
      setIsUpdating(false)
    }
  }

  return (
    <RecoveryLayout>
      <span className="eyebrow">ACCOUNT RECOVERY</span>
      <h2 id="recovery-heading">Set a new password</h2>
      {isLoading ? (
        <div className="loading-panel" role="status" aria-live="polite">
          <span className="loading-spinner" aria-hidden="true" />
          <p>Verifying your password-reset link…</p>
        </div>
      ) : success ? (
        <div className="confirmation-panel">
          <CheckCircle2 size={28} aria-hidden="true" />
          <h3>Password updated</h3>
          <p>Your password has been changed. You can now continue to CLYVORA.</p>
          <Link className="primary-button" to={invitationReturn ?? '/app'}>
            {invitationReturn ? 'Return to invitation' : 'Continue to CLYVORA'}{' '}
            <ArrowRight size={15} aria-hidden="true" />
          </Link>
        </div>
      ) : linkIsInvalid ? (
        <>
          <p className="auth-subtitle">
            This password-reset link is invalid, expired, or has already been used.
          </p>
          <div className="form-alert" role="alert">
            <TriangleAlert size={17} aria-hidden="true" />
            <span>Request a new reset email to securely set your password.</span>
          </div>
          <p className="auth-switch">
            <Link
              className="text-link"
              to={createAuthPath('/forgot-password', invitationReturn)}
            >
              Request a new reset link
            </Link>
          </p>
        </>
      ) : (
        <>
          <p className="auth-subtitle">Choose a new password for your account.</p>
          {error && (
            <div className="form-alert" role="alert">
              <TriangleAlert size={17} aria-hidden="true" />
              <span>{error}</span>
            </div>
          )}
          <form className="auth-form" onSubmit={(event) => void handleSubmit(event)} noValidate>
            <div className="form-field">
              <label htmlFor="new-password">New password</label>
              <input
                id="new-password"
                type="password"
                autoComplete="new-password"
                minLength={8}
                maxLength={128}
                value={password}
                onChange={(event) => {
                  setPassword(event.target.value)
                  setError(null)
                }}
                aria-invalid={Boolean(error)}
                required
              />
              <span className="password-requirement">Use 8–128 characters.</span>
            </div>
            <div className="form-field">
              <label htmlFor="confirm-new-password">Confirm new password</label>
              <input
                id="confirm-new-password"
                type="password"
                autoComplete="new-password"
                minLength={8}
                maxLength={128}
                value={confirmation}
                onChange={(event) => {
                  setConfirmation(event.target.value)
                  setError(null)
                }}
                aria-invalid={Boolean(error && password !== confirmation)}
                required
              />
            </div>
            <button className="primary-button" type="submit" disabled={isUpdating}>
              {isUpdating ? (
                <>
                  <span className="button-spinner" aria-hidden="true" />
                  Updating password…
                </>
              ) : (
                <>
                  Update password <KeyRound size={16} aria-hidden="true" />
                </>
              )}
            </button>
          </form>
        </>
      )}
    </RecoveryLayout>
  )
}
