import { useRef, useState, type FormEvent } from 'react'
import { KeyRound, ShieldCheck, TriangleAlert, CheckCircle2 } from 'lucide-react'
import { useAuth } from '../auth/useAuth'
import { supabase } from '../lib/supabase'

function passwordChangeError(error: unknown) {
  const code =
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    typeof error.code === 'string'
      ? error.code.toLowerCase()
      : ''
  const message =
    error instanceof Error ? error.message : ''

  if (/reauthentication_needed|reauthenticate|recent login/i.test(`${code} ${message}`)) {
    return 'For your security, sign out and sign in again before changing your password.'
  }
  if (/weak_password|password.*weak/i.test(`${code} ${message}`)) {
    return 'Choose a stronger password that meets the password requirements.'
  }
  if (
    error instanceof TypeError ||
    /network|fetch|timed?\s*out|connection/i.test(message)
  ) {
    return 'Unable to reach the authentication service. Check your connection and try again.'
  }
  return 'Your password could not be changed. Please try again.'
}

export default function AccountSecurityPage() {
  const { session } = useAuth()
  const [password, setPassword] = useState('')
  const [confirmation, setConfirmation] = useState('')
  const [isSaving, setIsSaving] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [success, setSuccess] = useState<string | null>(null)
  const submitInFlight = useRef(false)

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (submitInFlight.current || isSaving) return
    setError(null)
    setSuccess(null)

    if (password.length < 8 || password.length > 128) {
      setError('Use a password between 8 and 128 characters.')
      return
    }
    if (password !== confirmation) {
      setError('The passwords do not match.')
      return
    }

    submitInFlight.current = true
    setIsSaving(true)
    try {
      const { error: updateError } = await supabase.auth.updateUser({ password })
      if (updateError) {
        setError(passwordChangeError(updateError))
        return
      }
      setPassword('')
      setConfirmation('')
      setSuccess('Your password has been updated.')
    } catch (updateError: unknown) {
      setError(passwordChangeError(updateError))
    } finally {
      submitInFlight.current = false
      setIsSaving(false)
    }
  }

  return (
    <main className="app-content management-page account-security-page">
      <header className="management-header">
        <div>
          <span className="eyebrow">ACCOUNT</span>
          <h1>Account security</h1>
          <p>Update the password used to sign in to CLYVORA.</p>
        </div>
      </header>

      <section className="dashboard-panel account-security-card">
        <div className="account-security-heading">
          <span className="account-security-icon">
            <ShieldCheck size={19} aria-hidden="true" />
          </span>
          <div>
            <h2>Change password</h2>
            <p>{session?.user.email ?? 'Your authenticated account'}</p>
          </div>
        </div>

        {error && (
          <div className="form-alert" role="alert">
            <TriangleAlert size={17} aria-hidden="true" />
            <span>{error}</span>
          </div>
        )}
        {success && (
          <div className="form-alert success" role="status" aria-live="polite">
            <CheckCircle2 size={17} aria-hidden="true" />
            <span>{success}</span>
          </div>
        )}

        <form className="password-change-form" onSubmit={handleSubmit} noValidate>
          <label className="form-field">
            <span>New password</span>
            <input
              type="password"
              autoComplete="new-password"
              minLength={8}
              maxLength={128}
              value={password}
              onChange={(event) => {
                setPassword(event.target.value)
                setSuccess(null)
              }}
              aria-invalid={Boolean(
                error && (password.length < 8 || password.length > 128),
              )}
              required
            />
            <small>Use 8–128 characters.</small>
          </label>
          <label className="form-field">
            <span>Confirm new password</span>
            <input
              type="password"
              autoComplete="new-password"
              minLength={8}
              maxLength={128}
              value={confirmation}
              onChange={(event) => {
                setConfirmation(event.target.value)
                setSuccess(null)
              }}
              aria-invalid={Boolean(
                error && confirmation.length > 0 && password !== confirmation,
              )}
              required
            />
          </label>
          <p className="account-security-note">
            Your password is sent directly to Supabase Auth and is never saved
            in browser storage. If your account requires recent sign-in, sign
            out and authenticate again before retrying.
          </p>
          <button className="primary-button" type="submit" disabled={isSaving}>
            {isSaving ? (
              <>
                <span className="button-spinner" aria-hidden="true" />
                Updating password…
              </>
            ) : (
              <>
                <KeyRound size={17} aria-hidden="true" />
                Update password
              </>
            )}
          </button>
        </form>
      </section>
    </main>
  )
}
