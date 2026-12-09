import { useState, type FormEvent } from 'react'
import {
  ArrowRight,
  Building2,
  Check,
  ChevronRight,
  RefreshCw,
  TriangleAlert,
} from 'lucide-react'
import { Link, Navigate, useNavigate } from 'react-router-dom'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import { supabase } from '../lib/supabase'

const organizationSchema = z.object({
  name: z.string().trim().min(2, 'Enter an organization name.').max(120),
  slug: z
    .string()
    .trim()
    .min(3, 'Use at least 3 characters.')
    .max(63, 'Use 63 characters or fewer.')
    .regex(
      /^[a-z0-9]+(?:-[a-z0-9]+)*$/,
      'Use lowercase letters, numbers, and single hyphens only.',
    ),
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

function exceptionMessage(error: unknown) {
  return error instanceof Error
    ? error.message
    : 'Something went wrong. Please try again.'
}

function Feedback({
  children,
  success = false,
}: {
  children: string
  success?: boolean
}) {
  return (
    <div className={`form-alert${success ? ' success' : ''}`} role="alert">
      {success ? (
        <Check size={17} aria-hidden="true" />
      ) : (
        <TriangleAlert size={17} aria-hidden="true" />
      )}
      <span>{children}</span>
    </div>
  )
}

export function OrganizationSelectPage() {
  const {
    organizations,
    selectedOrganizationId,
    isLoading,
    error,
    refreshOrganizations,
    selectOrganization,
  } = useOrganizationAccess()
  const navigate = useNavigate()

  if (isLoading) {
    return (
      <main className="status-page" aria-live="polite">
        <span className="loading-spinner" aria-hidden="true" />
        <p>Loading your organizations...</p>
      </main>
    )
  }

  if (error) {
    return (
      <main className="status-page">
        <Feedback>{error}</Feedback>
        <button
          className="secondary-button"
          type="button"
          onClick={() => void refreshOrganizations()}
        >
          <RefreshCw size={16} aria-hidden="true" />
          Try again
        </button>
      </main>
    )
  }

  if (organizations.length === 0) {
    return <Navigate to="/onboarding" replace />
  }

  if (organizations.length === 1) {
    return <Navigate to="/app" replace />
  }

  function chooseOrganization(organizationId: string) {
    if (selectOrganization(organizationId)) {
      navigate('/app')
    }
  }

  return (
    <main className="app-content">
      <section className="organization-card">
        <span className="eyebrow">Organization access</span>
        <h1>Choose a workspace</h1>
        <p>Select the organization you want to open. You can switch at any time.</p>

        <div className="organization-list">
          {organizations.map((organization) => {
            const selected = organization.id === selectedOrganizationId
            return (
              <button
                className={`organization-option${selected ? ' selected' : ''}`}
                key={organization.id}
                type="button"
                onClick={() => chooseOrganization(organization.id)}
                aria-pressed={selected}
              >
                <span className="organization-option-icon">
                  <Building2 size={20} aria-hidden="true" />
                </span>
                <span className="organization-option-copy">
                  <strong>{organization.name}</strong>
                  <span>{organization.slug}</span>
                </span>
                {selected ? (
                  <Check size={18} aria-label="Currently selected" />
                ) : (
                  <ChevronRight size={18} aria-hidden="true" />
                )}
              </button>
            )
          })}
        </div>

        <Link className="text-link" to="/onboarding">
          Create another organization <ArrowRight size={15} aria-hidden="true" />
        </Link>
      </section>
    </main>
  )
}

export function OrganizationOnboardingPage() {
  const { session } = useAuth()
  const { refreshOrganizations } = useOrganizationAccess()
  const navigate = useNavigate()
  const [name, setName] = useState('')
  const [slug, setSlug] = useState('')
  const [slugWasEdited, setSlugWasEdited] = useState(false)
  const [fieldErrors, setFieldErrors] = useState<Record<string, string>>({})
  const [formError, setFormError] = useState<string | null>(null)
  const [isSubmitting, setIsSubmitting] = useState(false)

  function updateName(value: string) {
    setName(value)
    if (!slugWasEdited) {
      setSlug(
        value
          .toLowerCase()
          .trim()
          .replace(/[^a-z0-9]+/g, '-')
          .replace(/^-|-$/g, '')
          .slice(0, 63),
      )
    }
  }

  async function saveProfileName(userId: string, displayName: string) {
    const { data: profile, error: selectError } = await supabase
      .from('profiles')
      .select('user_id')
      .eq('user_id', userId)
      .maybeSingle()

    if (selectError) throw selectError

    const result = profile
      ? await supabase
          .from('profiles')
          .update({ display_name: displayName || null })
          .eq('user_id', userId)
      : await supabase
          .from('profiles')
          .insert({ user_id: userId, display_name: displayName || null })

    if (result.error) throw result.error
  }

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setFieldErrors({})
    setFormError(null)

    const result = organizationSchema.safeParse({
      name,
      slug: slug.trim().toLowerCase(),
    })
    if (!result.success) {
      setFieldErrors(fieldErrorsFrom(result.error))
      return
    }
    if (!session?.user) {
      setFormError('Your sign-in session expired. Sign in again to continue.')
      return
    }

    setIsSubmitting(true)
    try {
      const metadataName = session.user.user_metadata?.full_name
      const displayName =
        typeof metadataName === 'string' ? metadataName.trim() : ''
      await saveProfileName(session.user.id, displayName)

      const { data: organizationId, error } = await supabase.rpc(
        'create_organization',
        {
          p_name: result.data.name,
          p_slug: result.data.slug,
        },
      )

      if (error) {
        setFormError(
          error.code === '23505'
            ? 'That organization URL is already in use. Choose a different one.'
            : error.message,
        )
        return
      }

      if (typeof organizationId !== 'string') {
        setFormError(
          'The organization was submitted, but the server did not return its identifier. Refresh and check your organization list before retrying.',
        )
        return
      }

      const refreshResult = await refreshOrganizations(organizationId)
      if (refreshResult.error) {
        setFormError(
          `Your organization was created, but its list could not be refreshed: ${refreshResult.error}. Refresh this page before trying again.`,
        )
        return
      }
      if (!refreshResult.organizations.some((organization) => organization.id === organizationId)) {
        setFormError(
          'Your organization was created, but your membership could not be verified. Refresh the page before trying again.',
        )
        return
      }

      navigate('/app', { replace: true })
    } catch (error: unknown) {
      setFormError(exceptionMessage(error))
    } finally {
      setIsSubmitting(false)
    }
  }

  return (
    <main className="app-content">
      <section className="onboarding-card">
        <span className="eyebrow">Secure organization setup</span>
        <h1>Create your organization</h1>
        <p>
          Your account will become the initial organization owner. CLYVORA
          creates the organization and owner membership together through its
          protected onboarding function.
        </p>

        {formError && <Feedback>{formError}</Feedback>}

        <form
          className="organization-form"
          onSubmit={handleSubmit}
          noValidate
        >
          <div className="form-field">
            <label htmlFor="organization-name">Organization name</label>
            <input
              id="organization-name"
              autoComplete="organization"
              value={name}
              onChange={(event) => updateName(event.target.value)}
              placeholder="Acme Operations"
              aria-invalid={Boolean(fieldErrors.name)}
              aria-describedby={
                fieldErrors.name ? 'organization-name-error' : undefined
              }
            />
            {fieldErrors.name && (
              <span className="field-error" id="organization-name-error">
                {fieldErrors.name}
              </span>
            )}
          </div>

          <div className="form-field">
            <label htmlFor="organization-slug">Organization URL</label>
            <input
              id="organization-slug"
              autoCapitalize="none"
              autoComplete="off"
              spellCheck={false}
              value={slug}
              onChange={(event) => {
                setSlugWasEdited(true)
                setSlug(event.target.value.toLowerCase().replace(/\s+/g, '-'))
              }}
              placeholder="acme-operations"
              aria-invalid={Boolean(fieldErrors.slug)}
              aria-describedby={
                fieldErrors.slug ? 'organization-slug-error' : 'slug-preview'
              }
            />
            <span className="slug-preview" id="slug-preview">
              Lowercase letters, numbers, and hyphens; 3–63 characters.
            </span>
            {fieldErrors.slug && (
              <span className="field-error" id="organization-slug-error">
                {fieldErrors.slug}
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
                Creating organization...
              </>
            ) : (
              <>
                Create organization
                <ArrowRight size={17} aria-hidden="true" />
              </>
            )}
          </button>
        </form>

        <div className="status-actions">
          <Link className="secondary-button" to="/organizations">
            <Building2 size={16} aria-hidden="true" />
            View my organizations
          </Link>
        </div>
      </section>
    </main>
  )
}
