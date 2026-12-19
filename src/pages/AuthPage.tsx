import { useEffect, useRef, useState, type FormEvent } from 'react'
import { z } from 'zod'
import {
  ArrowRight,
  CheckCircle2,
  Eye,
  EyeOff,
  LockKeyhole,
  ShieldCheck,
  TriangleAlert,
} from 'lucide-react'
import { Link, useLocation, useNavigate } from 'react-router-dom'
import { useAuth } from '../auth/useAuth'
import { Brand } from '../components/Brand'
import { supabase } from '../lib/supabase'
import {
  createAuthPath,
  getSafeInternalReturnPath,
  isSafeInvitationReturnPath,
} from '../lib/invitationRegistration'

type AuthPageProps = {
  mode: 'login' | 'signup'
}

const signUpSchema = z.object({
  fullName: z.string().trim().min(2, 'Enter your full name.').max(120),
  email: z.string().trim().email('Enter a valid work email address.').max(254),
  password: z
    .string()
    .min(8, 'Use at least 8 characters.')
    .max(128, 'Password must be 128 characters or fewer.'),
})

const signInSchema = z.object({
  email: z.string().trim().email('Enter a valid email address.').max(254),
  password: z.string().min(1, 'Enter your password.'),
})

function fieldErrorsFrom(error: z.ZodError) {
  return error.issues.reduce<Record<string, string>>((errors, issue) => {
    const field = issue.path[0]
    if (typeof field === 'string' && !errors[field]) {
      errors[field] = issue.message
    }
    return errors
  }, {})
}

function errorCode(error: unknown) {
  if (typeof error !== 'object' || error === null || !('code' in error)) {
    return null
  }
  return typeof error.code === 'string' ? error.code.toLowerCase() : null
}

function isNetworkError(error: unknown) {
  if (error instanceof TypeError) return true
  if (typeof error !== 'object' || error === null) return false
  const name = 'name' in error ? error.name : null
  const message = 'message' in error ? error.message : null
  return (
    name === 'AuthRetryableFetchError' ||
    (typeof message === 'string' &&
      /network|fetch|timed?\s*out|connection/i.test(message))
  )
}

function signInErrorMessage(error: unknown) {
  const code = errorCode(error)
  if (
    code === 'invalid_credentials' ||
    code === 'user_not_found' ||
    code === 'invalid_login_credentials' ||
    code === 'email_not_confirmed'
  ) {
    return 'Sign-in could not be completed. Check your details; if email confirmation is pending, check your inbox.'
  }
  if (
    code?.includes('refresh_token') ||
    code === 'session_not_found' ||
    code === 'session_expired' ||
    code === 'jwt_expired'
  ) {
    return 'Your session has expired. Sign in again to continue.'
  }
  if (isNetworkError(error)) {
    return 'Unable to reach the authentication service. Check your connection and try again.'
  }
  return 'Sign-in could not be completed. Check your details and try again.'
}

function signUpErrorMessage(error: unknown) {
  if (isNetworkError(error)) {
    return 'Unable to reach the authentication service. Check your connection and try again.'
  }
  return 'Account creation could not be completed. Check your details and try again. If you already have an account, sign in.'
}

function resendErrorMessage(error: unknown) {
  if (isNetworkError(error)) {
    return 'Unable to reach the authentication service. Check your connection and try again.'
  }
  return 'The confirmation request could not be completed. Please try again later.'
}

function sessionErrorMessage(message: string) {
  if (/refresh.?token|session.*expired|jwt.*expired/i.test(message)) {
    return 'Your previous session expired. Please sign in again.'
  }
  if (/network|fetch|connection|timed?\s*out/i.test(message)) {
    return 'Unable to restore your session because the authentication service could not be reached.'
  }
  return 'Your session could not be restored. Please sign in again.'
}

function isRateLimitError(error: unknown) {
  if (typeof error !== 'object' || error === null) return false
  const status = 'status' in error ? error.status : undefined
  const code = 'code' in error ? error.code : undefined
  const message = 'message' in error ? error.message : undefined

  return (
    status === 429 ||
    (typeof code === 'string' && code.toLowerCase().includes('rate_limit')) ||
    (typeof message === 'string' &&
      /rate.?limit|too many requests/i.test(message))
  )
}

export default function AuthPage({ mode }: AuthPageProps) {
  const isSignUp = mode === 'signup'
  const navigate = useNavigate()
  const location = useLocation()
  const { error: sessionError } = useAuth()
  const returnToState = (location.state as { from?: unknown } | null)?.from
  const returnTo = getSafeInternalReturnPath(location.search, returnToState)
  const isInvitationReturn = isSafeInvitationReturnPath(returnTo)
  const [fullName, setFullName] = useState('')
  const [email, setEmail] = useState(() => {
    const state = location.state as { email?: unknown } | null
    return typeof state?.email === 'string' ? state.email : ''
  })
  const [password, setPassword] = useState('')
  const [showPassword, setShowPassword] = useState(false)
  const [isSubmitting, setIsSubmitting] = useState(false)
  const [confirmationCanResend, setConfirmationCanResend] = useState(false)
  const [isResending, setIsResending] = useState(false)
  const [resendCooldown, setResendCooldown] = useState(0)
  const [fieldErrors, setFieldErrors] = useState<Record<string, string>>({})
  const [formError, setFormError] = useState<string | null>(null)
  const [resendFeedback, setResendFeedback] = useState<{
    type: 'success' | 'error'
    message: string
  } | null>(null)
  const [confirmationEmail, setConfirmationEmail] = useState<string | null>(
    null,
  )
  const resendInFlight = useRef(false)
  const resendCooldownUntil = useRef(0)
  const submitInFlight = useRef(false)

  useEffect(() => {
    if (resendCooldown <= 0) return
    const timeout = window.setTimeout(
      () => setResendCooldown((remaining) => Math.max(remaining - 1, 0)),
      1000,
    )
    return () => window.clearTimeout(timeout)
  }, [resendCooldown])

  async function handleResendConfirmation() {
    if (
      resendInFlight.current ||
      Date.now() < resendCooldownUntil.current ||
      resendCooldown > 0
    ) {
      return
    }
    setResendFeedback(null)

    const result = signInSchema.shape.email.safeParse(email)
    if (!result.success) {
      setFieldErrors((current) => ({
        ...current,
        email: result.error.issues[0]?.message ?? 'Enter a valid email address.',
      }))
      return
    }

    setFieldErrors((current) => {
      const { email: _emailError, ...remaining } = current
      return remaining
    })
    resendInFlight.current = true
    setIsResending(true)

    try {
      const { error } = await supabase.auth.resend({
        type: 'signup',
        email: result.data.toLowerCase(),
        options: {
          emailRedirectTo: isInvitationReturn
            ? new URL(returnTo, window.location.origin).toString()
            : window.location.origin,
        },
      })

      if (error) {
        if (isRateLimitError(error)) {
          setResendFeedback({
            type: 'error',
            message:
              'Too many confirmation emails were requested. Please wait 60 seconds before trying again.',
          })
          return
        }
        setResendFeedback({
          type: 'error',
          message: resendErrorMessage(error),
        })
        return
      }

      setResendFeedback({
        type: 'success',
        message:
          'If this address has a pending confirmation, a new email is on its way. Check your inbox and spam folder.',
      })
    } catch (error: unknown) {
      if (isRateLimitError(error)) {
        setResendFeedback({
          type: 'error',
          message:
            'Too many confirmation emails were requested. Please wait 60 seconds before trying again.',
        })
      } else {
        setResendFeedback({
          type: 'error',
          message: resendErrorMessage(error),
        })
      }
    } finally {
      resendCooldownUntil.current = Date.now() + 60_000
      setResendCooldown(60)
      resendInFlight.current = false
      setIsResending(false)
    }
  }

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (submitInFlight.current || isSubmitting) return
    setFieldErrors({})
    setFormError(null)
    setResendFeedback(null)
    setConfirmationEmail(null)
    setConfirmationCanResend(false)

    if (isSignUp) {
      const result = signUpSchema.safeParse({ fullName, email, password })
      if (!result.success) {
        setFieldErrors(fieldErrorsFrom(result.error))
        return
      }

      submitInFlight.current = true
      setIsSubmitting(true)
      try {
        const { data, error } = await supabase.auth.signUp({
          email: result.data.email.toLowerCase(),
          password: result.data.password,
          options: {
            emailRedirectTo: isInvitationReturn
              ? new URL(returnTo, window.location.origin).toString()
              : window.location.origin,
            data: { full_name: result.data.fullName },
          },
        })
        if (error) {
          setFormError(signUpErrorMessage(error))
          return
        }
        if (!data.session) {
          setConfirmationEmail(result.data.email)
          setConfirmationCanResend(
            data.user?.email_confirmed_at == null &&
              (data.user?.identities?.length ?? 0) > 0,
          )
          return
        }
        navigate(returnTo, {
          replace: true,
          state: { authNotice: 'Account created successfully.' },
        })
      } catch (error: unknown) {
        setFormError(signUpErrorMessage(error))
      } finally {
        submitInFlight.current = false
        setIsSubmitting(false)
      }
      return
    }

    const result = signInSchema.safeParse({ email, password })
    if (!result.success) {
      setFieldErrors(fieldErrorsFrom(result.error))
      return
    }

    submitInFlight.current = true
    setIsSubmitting(true)
    try {
      const { error } = await supabase.auth.signInWithPassword({
        email: result.data.email.toLowerCase(),
        password: result.data.password,
      })
      if (error) {
        if (errorCode(error) === 'email_not_confirmed') {
          setPassword('')
          setConfirmationEmail(result.data.email)
          setConfirmationCanResend(true)
          return
        }
        setFormError(signInErrorMessage(error))
        return
      }
      setPassword('')
      navigate(returnTo, {
        replace: true,
        state: { authNotice: 'Signed in successfully.' },
      })
    } catch (error: unknown) {
      setFormError(signInErrorMessage(error))
    } finally {
      submitInFlight.current = false
      setIsSubmitting(false)
    }
  }

  return (
    <div className="auth-layout">
      <aside className="auth-aside">
        <Brand inverse />
        <div className="auth-aside-copy">
          <h1>Secure organization workspace</h1>
          <p>Manage people, projects, and priorities in one place.</p>
        </div>
      </aside>

      <main className="auth-main">
        <div className="mobile-brand">
          <Brand />
        </div>
        <section className="auth-card" aria-labelledby="auth-heading">
          {confirmationEmail ? (
            <div className="confirmation-panel">
              <CheckCircle2 size={28} aria-hidden="true" />
              <h3>Check your inbox</h3>
              <p>
                If email confirmation is required, check{' '}
                <strong>{confirmationEmail}</strong> for a confirmation link.
                {isInvitationReturn
                  ? ' Your email remains unverified until Supabase confirms it, then you can return to this invitation.'
                  : ' Your email remains unverified until Supabase confirms it. Return to sign in after confirming to continue.'}
              </p>
              {confirmationCanResend && (
                <div className="resend-confirmation">
                  <button
                    className="resend-button"
                    type="button"
                    onClick={() => void handleResendConfirmation()}
                    disabled={isResending || resendCooldown > 0}
                  >
                    {isResending
                      ? 'Sending confirmation email...'
                      : resendCooldown > 0
                        ? `Resend available in ${resendCooldown}s`
                        : 'Resend confirmation email'}
                  </button>
                  {resendFeedback && (
                    <div
                      className={`form-alert ${
                        resendFeedback.type === 'success' ? 'success' : ''
                      }`}
                      role={resendFeedback.type === 'error' ? 'alert' : 'status'}
                      aria-live="polite"
                    >
                      {resendFeedback.type === 'success' ? (
                        <CheckCircle2 size={17} aria-hidden="true" />
                      ) : (
                        <TriangleAlert size={17} aria-hidden="true" />
                      )}
                      <span>{resendFeedback.message}</span>
                    </div>
                  )}
                </div>
              )}
              <Link
                className="text-link"
                to={createAuthPath('/login', isInvitationReturn ? returnTo : null)}
                state={{
                  email: confirmationEmail,
                  ...(isInvitationReturn ? { from: returnTo } : {}),
                }}
              >
                Continue to sign in
              </Link>
            </div>
          ) : (
            <>
              <span className="eyebrow">
                {isSignUp
                  ? isInvitationReturn
                    ? 'Accept an invitation'
                    : 'Create an organization'
                  : 'Welcome back'}
              </span>
              <h2 id="auth-heading">
                {isSignUp
                  ? isInvitationReturn
                    ? 'Create your CLYVORA account'
                    : 'Create your Owner account'
                  : 'Sign in to CLYVORA'}
              </h2>
              <p className="auth-subtitle">
                {isSignUp
                  ? isInvitationReturn
                    ? 'Use the invited email address. Organization access is granted only after account verification and invitation acceptance.'
                    : 'Create an Owner account, then set up your organization. Team members join by invitation.'
                  : 'One secure sign-in for every organization role. Your membership and access are verified when you continue.'}
              </p>

              {!isSignUp && isInvitationReturn && (
                <div className="auth-invitation-status" role="status">
                  Your invitation is ready. Sign in with the invited email address
                  and we will return you to the secure acceptance step.
                </div>
              )}

              {(formError ?? (sessionError ? sessionErrorMessage(sessionError) : null)) && (
                <div className="form-alert" role="alert">
                  <TriangleAlert size={17} aria-hidden="true" />
                  <span>
                    {formError ??
                      (sessionError ? sessionErrorMessage(sessionError) : '')}
                  </span>
                </div>
              )}

              <form className="auth-form" onSubmit={handleSubmit} noValidate>
                {isSignUp && (
                  <div className="form-field">
                    <label htmlFor="full-name">Full name</label>
                    <input
                      id="full-name"
                      autoComplete="name"
                      value={fullName}
                      onChange={(event) => setFullName(event.target.value)}
                      placeholder="Alex Morgan"
                      aria-invalid={Boolean(fieldErrors.fullName)}
                      aria-describedby={
                        fieldErrors.fullName ? 'full-name-error' : undefined
                      }
                    />
                    {fieldErrors.fullName && (
                      <span className="field-error" id="full-name-error">
                        {fieldErrors.fullName}
                      </span>
                    )}
                  </div>
                )}

                <div className="form-field">
                  <label htmlFor="email">Work email</label>
                  <input
                    id="email"
                    type="email"
                    autoComplete="email"
                    inputMode="email"
                    value={email}
                    readOnly={isSignUp && isInvitationReturn}
                    onChange={(event) => setEmail(event.target.value)}
                    placeholder="you@company.com"
                    aria-invalid={Boolean(fieldErrors.email)}
                    aria-describedby={
                      fieldErrors.email ? 'email-error' : undefined
                    }
                  />
                  {fieldErrors.email && (
                    <span className="field-error" id="email-error">
                      {fieldErrors.email}
                    </span>
                  )}
                </div>

                <div className="form-field">
                  <div className="auth-field-heading">
                    <label htmlFor="password">Password</label>
                    {!isSignUp && (
                      <Link
                        className="auth-forgot-link"
                        to={createAuthPath('/forgot-password', isInvitationReturn ? returnTo : null)}
                        state={{
                          email,
                          ...(isInvitationReturn ? { from: returnTo } : {}),
                        }}
                      >
                        Forgot password?
                      </Link>
                    )}
                  </div>
                  <div className="password-field">
                    <input
                      id="password"
                      type={showPassword ? 'text' : 'password'}
                      autoComplete={isSignUp ? 'new-password' : 'current-password'}
                      value={password}
                      onChange={(event) => setPassword(event.target.value)}
                      placeholder={isSignUp ? 'At least 8 characters' : 'Your password'}
                      aria-invalid={Boolean(fieldErrors.password)}
                      aria-describedby={
                        fieldErrors.password ? 'password-error' : undefined
                      }
                    />
                    <button
                      className="password-toggle"
                      type="button"
                      onClick={() => setShowPassword((visible) => !visible)}
                      aria-label={showPassword ? 'Hide password' : 'Show password'}
                    >
                      {showPassword ? (
                        <EyeOff size={17} aria-hidden="true" />
                      ) : (
                        <Eye size={17} aria-hidden="true" />
                      )}
                    </button>
                  </div>
                  {fieldErrors.password && (
                    <span className="field-error" id="password-error">
                      {fieldErrors.password}
                    </span>
                  )}
                </div>

                <button
                  className="primary-button"
                  type="submit"
                  disabled={isSubmitting}
                >
                  {isSubmitting ? (
                    <>
                      <span className="button-spinner" aria-hidden="true" />
                      {isSignUp ? 'Creating account...' : 'Signing in...'}
                    </>
                  ) : (
                    <>
                      {isSignUp ? 'Create Owner account' : 'Sign in'}
                      <ArrowRight size={17} aria-hidden="true" />
                    </>
                  )}
                </button>
              </form>

              {isSignUp ? (
                <p className="auth-switch">
                  Already have an account?{' '}
                  <Link
                    className="text-link"
                    to={createAuthPath('/login', isInvitationReturn ? returnTo : null)}
                    state={location.state}
                  >
                    Sign in
                  </Link>
                </p>
              ) : (
                <div className="auth-access-options">
                  <Link
                    className="auth-create-organization"
                    to="/signup"
                    state={{ from: '/onboarding' }}
                  >
                    <span>Starting a new organization?</span>
                    <strong>
                      Create an organization <ArrowRight size={15} aria-hidden="true" />
                    </strong>
                  </Link>
                  <p className="auth-invitation-note">
                    Joining an existing organization? Open the secure invitation
                    link sent to your email, then sign in here with that address.
                  </p>
                </div>
              )}

            </>
          )}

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
