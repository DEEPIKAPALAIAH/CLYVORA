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

function errorMessage(error: unknown) {
  return error instanceof Error
    ? error.message
    : 'Something went wrong. Please try again.'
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
  const returnTo =
    typeof returnToState === 'string' &&
    returnToState.startsWith('/') &&
    !returnToState.startsWith('//')
      ? returnToState
      : '/app'
  const [fullName, setFullName] = useState('')
  const [email, setEmail] = useState(() => {
    const state = location.state as { email?: unknown } | null
    return typeof state?.email === 'string' ? state.email : ''
  })
  const [password, setPassword] = useState('')
  const [showPassword, setShowPassword] = useState(false)
  const [isSubmitting, setIsSubmitting] = useState(false)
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
          message: error.message,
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
          message: errorMessage(error),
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
    setFieldErrors({})
    setFormError(null)

    if (isSignUp) {
      const result = signUpSchema.safeParse({ fullName, email, password })
      if (!result.success) {
        setFieldErrors(fieldErrorsFrom(result.error))
        return
      }

      setIsSubmitting(true)
      try {
        const { data, error } = await supabase.auth.signUp({
          email: result.data.email.toLowerCase(),
          password: result.data.password,
          options: {
            emailRedirectTo: window.location.origin,
            data: { full_name: result.data.fullName },
          },
        })
        if (error) {
          setFormError(error.message)
          return
        }
        if (!data.session) {
          setConfirmationEmail(result.data.email)
          return
        }
        navigate(returnTo, { replace: true })
      } catch (error: unknown) {
        setFormError(errorMessage(error))
      } finally {
        setIsSubmitting(false)
      }
      return
    }

    const result = signInSchema.safeParse({ email, password })
    if (!result.success) {
      setFieldErrors(fieldErrorsFrom(result.error))
      return
    }

    setIsSubmitting(true)
    try {
      const { error } = await supabase.auth.signInWithPassword({
        email: result.data.email.toLowerCase(),
        password: result.data.password,
      })
      if (error) {
        setFormError(error.message)
        return
      }
      navigate(returnTo, { replace: true })
    } catch (error: unknown) {
      setFormError(errorMessage(error))
    } finally {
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
                If email confirmation is enabled, check{' '}
                <strong>{confirmationEmail}</strong> for a confirmation link.
                After confirming, sign in to create your organization.
              </p>
              <Link
                className="text-link"
                to="/login"
                state={{ email: confirmationEmail }}
              >
                Continue to sign in
              </Link>
            </div>
          ) : (
            <>
              <span className="eyebrow">
                {isSignUp ? 'Start your workspace' : 'Welcome back'}
              </span>
              <h2 id="auth-heading">
                {isSignUp ? 'Create your account' : 'Sign in to CLYVORA'}
              </h2>
              <p className="auth-subtitle">
                {isSignUp
                  ? 'Create an account to set up your organization.'
                  : 'Enter your details to continue to your workspace.'}
              </p>

              {(formError ?? sessionError) && (
                <div className="form-alert" role="alert">
                  <TriangleAlert size={17} aria-hidden="true" />
                  <span>{formError ?? sessionError}</span>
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
                  <label htmlFor="password">Password</label>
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
                      {isSignUp ? 'Create account' : 'Sign in'}
                      <ArrowRight size={17} aria-hidden="true" />
                    </>
                  )}
                </button>
              </form>

              <p className="auth-switch">
                {isSignUp ? 'Already have an account?' : 'New to CLYVORA?'}{' '}
                <Link
                  className="text-link"
                  to={isSignUp ? '/login' : '/signup'}
                  state={location.state}
                >
                  {isSignUp ? 'Sign in' : 'Create an account'}
                </Link>
              </p>

              {!isSignUp && (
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
