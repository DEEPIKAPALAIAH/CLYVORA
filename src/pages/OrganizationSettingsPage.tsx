import { useEffect, useState, type FormEvent } from 'react'
import { Building2, Link2, Mail, ShieldCheck, UserMinus } from 'lucide-react'
import { Link } from 'react-router-dom'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import { supabase } from '../lib/supabase'

const roleValues = ['owner', 'admin', 'manager', 'team_leader', 'member'] as const
const editableRoleValues = ['admin', 'manager', 'team_leader', 'member'] as const
const memberSchema = z.object({
  user_id: z.string().uuid(),
  email: z.string().nullable(),
  display_name: z.string().nullable(),
  role_key: z.enum(roleValues),
  joined_at: z.string(),
  employee_id: z.string().uuid().nullable(),
  employee_name: z.string().nullable(),
  employment_status: z.string().nullable(),
})
const employeeSchema = z.object({
  id: z.string().uuid(),
  user_id: z.string().uuid().nullable(),
  first_name: z.string(),
  last_name: z.string(),
  employment_status: z.enum(['active', 'on_leave', 'terminated']),
})
const organizationSchema = z.object({
  id: z.string().uuid(),
  name: z.string(),
  slug: z.string(),
})
const settingsSchema = z.object({
  time_zone: z.string(),
  locale: z.string(),
  ai_retention_days: z.number(),
})
const organizationRoleSchema = z.object({
  id: z.string().uuid(),
  role_key: z.enum(roleValues),
  name: z.string(),
})
const permissionSchema = z.object({
  permission_key: z.string(),
  description: z.string(),
})
const rolePermissionSchema = z.object({
  role_id: z.string().uuid(),
  permission_key: z.string(),
})
const memberPermissionOverrideSchema = z.object({
  user_id: z.string().uuid(),
  permission_key: z.string(),
  effect: z.enum(['grant', 'deny']),
})
const emailAttemptSchema = z.object({
  event_type: z.string(),
  status: z.enum(['sending', 'delivered', 'failed']),
  provider: z.string().nullable(),
  error_message: z.string().nullable(),
  created_at: z.string(),
  completed_at: z.string().nullable(),
})
const emailServiceSchema = z.object({
  provider: z.enum(['smtp', 'resend']).nullable(),
  configured: z.boolean(),
  available: z.boolean(),
  lastAttempt: emailAttemptSchema.nullable(),
})
const emailTestResultSchema = z.object({
  status: z.enum(['delivered', 'failed']),
  message: z.string(),
})

type Member = z.infer<typeof memberSchema>
type Employee = z.infer<typeof employeeSchema>
type Permission = z.infer<typeof permissionSchema>
type PermissionEffect = z.infer<typeof memberPermissionOverrideSchema>['effect']

function isEditableRole(role: Member['role_key']): role is (typeof editableRoleValues)[number] {
  return editableRoleValues.some((candidate) => candidate === role)
}

function messageFrom(error: unknown) {
  return error instanceof Error ? error.message : 'Organization settings could not be saved.'
}

function roleName(roleKey: string) {
  const labels: Record<string, string> = {
    owner: 'Owner',
    admin: 'Admin',
    manager: 'Manager',
    team_leader: 'Team Leader',
    member: 'Employee',
  }
  return labels[roleKey] ?? roleKey
}

async function hasPermission(organizationId: string, permissionKey: string) {
  const { data, error } = await supabase.rpc('has_organization_permission', {
    p_organization_id: organizationId,
    p_permission_key: permissionKey,
  })
  if (error) throw error
  return data === true
}

export default function OrganizationSettingsPage() {
  const { selectedOrganization } = useOrganizationAccess()
  const { session } = useAuth()
  const organizationId = selectedOrganization?.id
  const userId = session?.user.id
  const scopeKey = organizationId && userId ? `${organizationId}:${userId}` : null
  const [organization, setOrganization] = useState<z.infer<typeof organizationSchema> | null>(null)
  const [members, setMembers] = useState<Member[]>([])
  const [employees, setEmployees] = useState<Employee[]>([])
  const [settings, setSettings] = useState<z.infer<typeof settingsSchema> | null>(null)
  const [memberRoles, setMemberRoles] = useState<Record<string, (typeof editableRoleValues)[number]>>({})
  const [permissions, setPermissions] = useState<Permission[]>([])
  const [rolePermissionGrants, setRolePermissionGrants] = useState<
    Record<(typeof roleValues)[number], string[]>
  >({ owner: [], admin: [], manager: [], team_leader: [], member: [] })
  const [memberPermissionOverrides, setMemberPermissionOverrides] = useState<
    Record<string, Record<string, PermissionEffect>>
  >({})
  const [selectedPermissionMemberId, setSelectedPermissionMemberId] = useState('')
  const [roleAccess, setRoleAccess] = useState({ allowed: false, owner: false })
  const [canManageEmployees, setCanManageEmployees] = useState(false)
  const [loadedScope, setLoadedScope] = useState<string | null>(null)
  const [saving, setSaving] = useState(false)
  const [scopedError, setScopedError] = useState<{
    scopeKey: string | null
    message: string | null
  } | null>(null)
  const loading = Boolean(organizationId) && (
    !userId || loadedScope !== scopeKey
  )
  const error = scopedError?.scopeKey === scopeKey ? scopedError.message : null
  const [notice, setNotice] = useState<string | null>(null)
  const [confirmRemoval, setConfirmRemoval] = useState<{ member: Member; email: string } | null>(null)
  const [newOwnerId, setNewOwnerId] = useState('')
  const [ownerConfirmation, setOwnerConfirmation] = useState('')
  const [employeeLinks, setEmployeeLinks] = useState<Record<string, string>>({})
  const [emailServiceSnapshot, setEmailServiceSnapshot] = useState<{
    scopeKey: string | null
    status: z.infer<typeof emailServiceSchema>
  } | null>(null)
  const [emailServiceErrorSnapshot, setEmailServiceErrorSnapshot] = useState<{
    scopeKey: string | null
    message: string
  } | null>(null)
  const [testingEmail, setTestingEmail] = useState(false)
  const emailService = emailServiceSnapshot?.scopeKey === scopeKey
    ? emailServiceSnapshot.status
    : null
  const emailServiceError = emailServiceErrorSnapshot?.scopeKey === scopeKey
    ? emailServiceErrorSnapshot.message
    : null

  function setError(message: string | null) {
    setScopedError({ scopeKey, message })
  }

  useEffect(() => {
    if (!organizationId || !userId) return
    let active = true
    const requestScope = `${organizationId}:${userId}`
    void (async () => {
      try {
        const [organizationResult, settingsResult, canManage, canInvite, canEmployees] = await Promise.all([
          supabase.from('organizations').select('id, name, slug').eq('id', organizationId).maybeSingle(),
          supabase.from('organization_settings').select('time_zone, locale, ai_retention_days')
            .eq('organization_id', organizationId).maybeSingle(),
          hasPermission(organizationId, 'organization:manage'),
          hasPermission(organizationId, 'memberships:manage'),
          hasPermission(organizationId, 'employees:manage'),
        ])
        if (organizationResult.error) throw organizationResult.error
        if (settingsResult.error) throw settingsResult.error
        const parsedOrganization = organizationSchema.safeParse(organizationResult.data)
        const parsedSettings = settingsSchema.safeParse(settingsResult.data)
        if (!parsedOrganization.success || !parsedSettings.success) {
          throw new Error('Organization settings are missing or invalid.')
        }
        let nextMembers: Member[] = []
        if (canManage) {
          const { data, error: memberError } = await supabase.rpc('list_organization_members', {
            p_organization_id: organizationId,
          })
          if (memberError) throw memberError
          const parsed = z.array(memberSchema).safeParse(data ?? [])
          if (!parsed.success) throw new Error('Member records failed validation.')
          nextMembers = parsed.data
        }
        let nextEmployees: Employee[] = []
        if (canEmployees) {
          const { data, error: employeeError } = await supabase.from('employees')
            .select('id, user_id, first_name, last_name, employment_status')
            .eq('organization_id', organizationId)
            .neq('employment_status', 'terminated')
            .order('last_name')
            .limit(1000)
          if (employeeError) throw employeeError
          const parsed = z.array(employeeSchema).safeParse(data ?? [])
          if (!parsed.success) throw new Error('Employee account records failed validation.')
          nextEmployees = parsed.data
        }
        let nextPermissions: Permission[] = []
        let nextRolePermissionGrants: Record<(typeof roleValues)[number], string[]> = {
          owner: [],
          admin: [],
          manager: [],
          team_leader: [],
          member: [],
        }
        const nextMemberPermissionOverrides: Record<
          string,
          Record<string, PermissionEffect>
        > = {}
        if (canInvite) {
          const [rolesResult, permissionsResult, rolePermissionsResult, overridesResult] = await Promise.all([
            supabase.from('organization_roles').select('id, role_key, name')
              .eq('organization_id', organizationId),
            supabase.from('permissions').select('permission_key, description')
              .order('permission_key'),
            supabase.from('role_permissions').select('role_id, permission_key')
              .eq('organization_id', organizationId),
            supabase.from('organization_member_permission_overrides')
              .select('user_id, permission_key, effect')
              .eq('organization_id', organizationId),
          ])
          if (rolesResult.error) throw rolesResult.error
          if (permissionsResult.error) throw permissionsResult.error
          if (rolePermissionsResult.error) throw rolePermissionsResult.error
          if (overridesResult.error) throw overridesResult.error
          const parsedRoles = z.array(organizationRoleSchema).safeParse(rolesResult.data ?? [])
          const parsedPermissions = z.array(permissionSchema).safeParse(permissionsResult.data ?? [])
          const parsedRolePermissions = z.array(rolePermissionSchema)
            .safeParse(rolePermissionsResult.data ?? [])
          const parsedOverrides = z.array(memberPermissionOverrideSchema)
            .safeParse(overridesResult.data ?? [])
          if (!parsedRoles.success || !parsedPermissions.success ||
              !parsedRolePermissions.success || !parsedOverrides.success) {
            throw new Error('Role permission records failed validation.')
          }
          const roleKeysById = new Map(parsedRoles.data.map((role) => [role.id, role.role_key]))
          nextPermissions = parsedPermissions.data
          for (const grant of parsedRolePermissions.data) {
            const roleKey = roleKeysById.get(grant.role_id)
            if (roleKey) nextRolePermissionGrants[roleKey].push(grant.permission_key)
          }
          for (const override of parsedOverrides.data) {
            nextMemberPermissionOverrides[override.user_id] ??= {}
            nextMemberPermissionOverrides[override.user_id][override.permission_key] = override.effect
          }
        }
        if (!active) return
        setOrganization(parsedOrganization.data)
        setSettings(parsedSettings.data)
        setMembers(nextMembers)
        setEmployees(nextEmployees)
        setMemberRoles(Object.fromEntries(nextMembers.flatMap((member) =>
          isEditableRole(member.role_key)
            ? [[member.user_id, member.role_key] as const]
            : [],
        )))
        setPermissions(nextPermissions)
        setRolePermissionGrants(nextRolePermissionGrants)
        setMemberPermissionOverrides(nextMemberPermissionOverrides)
        setSelectedPermissionMemberId(
          nextMembers.find((member) => member.role_key !== 'owner')?.user_id ?? '',
        )
        setEmployeeLinks(Object.fromEntries(nextEmployees.map((employee) => [
          employee.id,
          employee.user_id ?? '',
        ])))
        setRoleAccess({ allowed: canManage, owner: canInvite })
        setCanManageEmployees(canEmployees)
        setScopedError({ scopeKey: requestScope, message: null })
        setNotice(null)
      } catch (loadError: unknown) {
        if (active) {
          setOrganization(null)
          setSettings(null)
          setMembers([])
          setEmployees([])
          setMemberRoles({})
          setPermissions([])
          setRolePermissionGrants({
            owner: [],
            admin: [],
            manager: [],
            team_leader: [],
            member: [],
          })
          setMemberPermissionOverrides({})
          setSelectedPermissionMemberId('')
          setEmployeeLinks({})
          setRoleAccess({ allowed: false, owner: false })
          setCanManageEmployees(false)
          setNotice(null)
          setScopedError({
            scopeKey: requestScope,
            message: messageFrom(loadError),
          })
        }
      } finally {
        if (active) setLoadedScope(requestScope)
      }
    })()
    return () => { active = false }
  }, [organizationId, userId])

  useEffect(() => {
    if (!organizationId || !userId || !roleAccess.owner) return
    let active = true
    void (async () => {
      const { data, error: invokeError } = await supabase.functions.invoke(
        'email-service',
        { body: { action: 'status', organization_id: organizationId } },
      )
      if (!active) return
      if (invokeError) {
        setEmailServiceErrorSnapshot({ scopeKey, message: messageFrom(invokeError) })
        return
      }
      const parsed = emailServiceSchema.safeParse(data)
      if (!parsed.success) {
        setEmailServiceErrorSnapshot({
          scopeKey,
          message: 'The email service returned an invalid status.',
        })
        return
      }
      setEmailServiceSnapshot({ scopeKey, status: parsed.data })
    })()
    return () => {
      active = false
    }
  }, [organizationId, roleAccess.owner, scopeKey, userId])

  async function sendTestEmail() {
    if (!organizationId) return
    setTestingEmail(true)
    setNotice(null)
    try {
      const { data, error: invokeError } = await supabase.functions.invoke(
        'email-service',
        { body: { action: 'test', organization_id: organizationId } },
      )
      if (invokeError) throw invokeError
      const parsed = emailTestResultSchema.safeParse(data)
      if (!parsed.success) {
        throw new Error('The email service returned an invalid test result.')
      }
      if (parsed.data.status === 'delivered') {
        setNotice(parsed.data.message)
      }
      const { data: statusData, error: statusError } =
        await supabase.functions.invoke('email-service', {
          body: { action: 'status', organization_id: organizationId },
        })
      if (statusError) throw statusError
      const parsedStatus = emailServiceSchema.safeParse(statusData)
      if (!parsedStatus.success) {
        throw new Error('The email service returned an invalid status.')
      }
      setEmailServiceSnapshot({ scopeKey, status: parsedStatus.data })
      if (parsed.data.status === 'failed') {
        setEmailServiceErrorSnapshot({ scopeKey, message: parsed.data.message })
      }
    } catch (testError: unknown) {
      setEmailServiceErrorSnapshot({
        scopeKey,
        message: messageFrom(testError),
      })
    } finally {
      setTestingEmail(false)
    }
  }

  async function saveOrganization(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!organizationId || !organization || !settings) return
    try {
      new Intl.DateTimeFormat(undefined, { timeZone: settings.time_zone })
    } catch {
      setError('Enter a supported IANA time zone, such as America/Los_Angeles or Europe/London.')
      return
    }
    setSaving(true)
    setError(null)
    setNotice(null)
    try {
      const { error: organizationError } = await supabase.from('organizations')
        .update({ name: organization.name.trim(), slug: organization.slug.trim().toLowerCase() })
        .eq('id', organizationId)
      if (organizationError) throw organizationError
      const { error: settingsError } = await supabase.from('organization_settings')
        .update({
          time_zone: settings.time_zone,
          locale: settings.locale,
          ai_retention_days: settings.ai_retention_days,
        })
        .eq('organization_id', organizationId)
      if (settingsError) throw settingsError
      setNotice('Organization profile and settings saved.')
    } catch (saveError: unknown) {
      setError(messageFrom(saveError))
    } finally {
      setSaving(false)
    }
  }

  async function saveMemberRole(member: Member) {
    if (!organizationId) return
    const roleKey = memberRoles[member.user_id]
    if (!roleKey || roleKey === member.role_key) return
    setError(null)
    setNotice(null)
    const { error: roleError } = await supabase.rpc('set_organization_member_role', {
      p_organization_id: organizationId,
      p_user_id: member.user_id,
      p_role_key: roleKey,
    })
    if (roleError) {
      setError(messageFrom(roleError))
      return
    }
    setMembers((current) => current.map((entry) => entry.user_id === member.user_id
      ? { ...entry, role_key: roleKey }
      : entry))
    setNotice(`${member.email ?? 'Member'} is now a ${roleName(roleKey)}.`)
  }

  async function updateMemberPermission(
    member: Member,
    permissionKey: string,
    effect: PermissionEffect | 'default',
  ) {
    if (!organizationId || !roleAccess.owner || member.role_key === 'owner' ||
        member.user_id === userId || permissionKey === 'memberships:manage') return
    setSaving(true)
    setError(null)
    setNotice(null)
    try {
      const { error: permissionError } = await supabase.rpc('set_organization_member_permission', {
        p_organization_id: organizationId,
        p_user_id: member.user_id,
        p_permission_key: permissionKey,
        p_effect: effect,
      })
      if (permissionError) throw permissionError
      setMemberPermissionOverrides((current) => {
        const memberOverrides = { ...current[member.user_id] }
        if (effect === 'default') delete memberOverrides[permissionKey]
        else memberOverrides[permissionKey] = effect
        const next = { ...current }
        if (Object.keys(memberOverrides).length === 0) delete next[member.user_id]
        else next[member.user_id] = memberOverrides
        return next
      })
      const action = effect === 'grant'
        ? 'granted'
        : effect === 'deny'
          ? 'revoked'
          : 'reset to the role default'
      setNotice(`${permissionKey} ${action} for ${member.email ?? 'member'}.`)
    } catch (permissionError: unknown) {
      setError(messageFrom(permissionError))
    } finally {
      setSaving(false)
    }
  }

  async function removeMember() {
    if (!organizationId || !confirmRemoval) return
    setError(null)
    setNotice(null)
    const { error: removalError } = await supabase.rpc('remove_organization_member', {
      p_organization_id: organizationId,
      p_user_id: confirmRemoval.member.user_id,
      p_confirm_email: confirmRemoval.email,
    })
    if (removalError) {
      setError(messageFrom(removalError))
      return
    }
    setMembers((current) => current.filter((entry) => entry.user_id !== confirmRemoval.member.user_id))
    setMemberPermissionOverrides((current) => {
      const next = { ...current }
      delete next[confirmRemoval.member.user_id]
      return next
    })
    if (selectedPermissionMemberId === confirmRemoval.member.user_id) {
      setSelectedPermissionMemberId(
        members.find((member) =>
          member.user_id !== confirmRemoval.member.user_id && member.role_key !== 'owner',
        )?.user_id ?? '',
      )
    }
    setConfirmRemoval(null)
    setNotice('Organization membership was revoked.')
  }

  async function transferOwnership(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!organizationId || !organization) return
    setError(null)
    setNotice(null)
    const { error: transferError } = await supabase.rpc('transfer_organization_ownership', {
      p_organization_id: organizationId,
      p_new_owner_user_id: newOwnerId,
      p_confirm_organization_name: ownerConfirmation,
    })
    if (transferError) {
      setError(messageFrom(transferError))
      return
    }
    setNotice('Ownership transferred. Your access has changed; reload to refresh permissions.')
  }

  async function saveEmployeeLink(employee: Employee) {
    if (!organizationId) return
    const userIdForLink = employeeLinks[employee.id] || null
    setError(null)
    const { error: linkError } = await supabase.rpc('set_employee_account_link', {
      p_organization_id: organizationId,
      p_employee_id: employee.id,
      p_user_id: userIdForLink,
    })
    if (linkError) {
      setError(messageFrom(linkError))
      return
    }
    setEmployees((current) => current.map((entry) => entry.id === employee.id
      ? { ...entry, user_id: userIdForLink }
      : entry))
    setNotice(`Account link updated for ${employee.first_name} ${employee.last_name}.`)
  }

  if (!organizationId) {
    return <main className="dashboard-content"><p>Select an organization to manage its settings.</p></main>
  }
  if (loading) return <main className="dashboard-content"><p>Loading organization settings…</p></main>
  if (error && !organization) {
    return <main className="dashboard-content"><div className="dashboard-error" role="alert">{error}</div></main>
  }
  if (!organization || !settings) return null
  const selectedPermissionMember = members.find((member) =>
    member.user_id === selectedPermissionMemberId && member.role_key !== 'owner',
  ) ?? null

  return (
    <main className="dashboard-content workforce-page organization-settings-page">
      <header className="management-header">
        <div>
          <span className="eyebrow">WORKSPACE ADMINISTRATION</span>
          <h1>Organization settings</h1>
          <p>Manage organization profile, access and data-retention preferences.</p>
        </div>
        {roleAccess.owner && <Link className="button-secondary" to="/app/members">Invitations</Link>}
      </header>
      {error && <div className="dashboard-error" role="alert">{error}</div>}
      {notice && <p className="form-alert success" role="status">{notice}</p>}

      <section className="management-panel workforce-section">
        <h2><Building2 size={18} /> Organization profile and settings</h2>
        {roleAccess.allowed ? (
          <form className="workforce-form settings-grid" onSubmit={(event) => void saveOrganization(event)}>
            <label className="form-field"><span>Organization name</span>
              <input value={organization.name} maxLength={120} required onChange={(event) => setOrganization({ ...organization, name: event.target.value })} />
            </label>
            <label className="form-field"><span>URL slug</span>
              <input value={organization.slug} maxLength={63} pattern="[a-z0-9]+(-[a-z0-9]+)*" required onChange={(event) => setOrganization({ ...organization, slug: event.target.value })} />
            </label>
            <label className="form-field"><span>Organization time zone</span>
              <input value={settings.time_zone} maxLength={64} required onChange={(event) => setSettings({ ...settings, time_zone: event.target.value })} />
            </label>
            <label className="form-field"><span>Locale</span>
              <input value={settings.locale} maxLength={35} required onChange={(event) => setSettings({ ...settings, locale: event.target.value })} />
            </label>
            <label className="form-field"><span>AI data retention (days)</span>
              <input type="number" min={1} max={365} value={settings.ai_retention_days} required onChange={(event) => setSettings({ ...settings, ai_retention_days: Number(event.target.value) })} />
            </label>
            <button className="primary-button workforce-form-wide" type="submit" disabled={saving}>
              {saving ? 'Saving…' : 'Save settings'}
            </button>
          </form>
        ) : (
          <p className="workforce-muted">Organization profile and retention settings require the organization:manage permission.</p>
        )}
      </section>

      {roleAccess.owner && (
        <section className="management-panel workforce-section">
          <div className="workforce-section-heading">
            <h2><Mail size={18} /> Email delivery</h2>
            <span>{emailService?.available ? 'Service available' : 'Status unavailable'}</span>
          </div>
          {emailServiceError && (
            <div className="dashboard-error" role="alert">{emailServiceError}</div>
          )}
          {emailService ? (
            <>
              <p className="workforce-muted">
                Provider: {emailService.configured
                  ? `${emailService.provider} configured`
                  : 'not configured'}.
                {' '}The service endpoint is {emailService.available ? 'reachable' : 'unavailable'}.
              </p>
              {emailService.lastAttempt ? (
                <div className="settings-member-row">
                  <div>
                    <strong>Last delivery attempt: {emailService.lastAttempt.status}</strong>
                    <small>
                      {emailService.lastAttempt.event_type} ·{' '}
                      {new Intl.DateTimeFormat(undefined, {
                        dateStyle: 'medium',
                        timeStyle: 'short',
                      }).format(new Date(emailService.lastAttempt.created_at))}
                      {emailService.lastAttempt.provider
                        ? ` · ${emailService.lastAttempt.provider}`
                        : ''}
                    </small>
                    {emailService.lastAttempt.error_message && (
                      <small>{emailService.lastAttempt.error_message}</small>
                    )}
                  </div>
                </div>
              ) : (
                <p className="workforce-muted">No email delivery attempts have been recorded.</p>
              )}
            </>
          ) : (
            <p className="workforce-muted">
              Checking the server-side email service…
            </p>
          )}
          <div className="workforce-actions">
            <button
              className="button-secondary"
              type="button"
              onClick={() => void sendTestEmail()}
              disabled={testingEmail || !emailService?.available}
            >
              <Mail size={15} />
              {testingEmail ? 'Sending test…' : 'Send test to my account'}
            </button>
          </div>
          <p className="workforce-muted">
            Configure the SMTP or provider credentials only in the server-side
            email-service environment. Credentials are never shown here. Local
            development can use Supabase Mailpit; authentication messages
            continue to use Supabase Auth email settings.
          </p>
        </section>
      )}

      {roleAccess.allowed && (
        <section className="management-panel workforce-section">
          <div className="workforce-section-heading">
            <h2><ShieldCheck size={18} /> Organization members</h2>
            <span>{members.length} members</span>
          </div>
          <div className="settings-member-list">
            {members.map((member) => {
              const isSelf = member.user_id === userId
              const canChange = roleAccess.owner && !isSelf && member.role_key !== 'owner'
              const canRemove = roleAccess.owner && !isSelf && member.role_key !== 'owner'
              return (
                <article className="settings-member-row" key={member.user_id}>
                  <div>
                    <strong>{member.display_name || member.email || 'Member'}</strong>
                    <small>{member.email ?? 'No email'} · {roleName(member.role_key)}</small>
                    {member.employee_name && <small>{member.employee_name} · {member.employment_status}</small>}
                  </div>
                  {canChange && (
                    <div className="settings-member-actions">
                      <select aria-label={`Role for ${member.email ?? 'member'}`}
                        value={memberRoles[member.user_id] ?? 'member'}
                        onChange={(event) => setMemberRoles((current) => ({
                          ...current,
                          [member.user_id]: event.target.value as (typeof editableRoleValues)[number],
                        }))}>
                        {editableRoleValues.map((role) => <option value={role} key={role}>{roleName(role)}</option>)}
                      </select>
                      <button className="button-secondary" type="button" disabled={memberRoles[member.user_id] === member.role_key} onClick={() => void saveMemberRole(member)}>Save role</button>
                    </div>
                  )}
                  {member.employee_id && canRemove && (
                    <Link className="button-secondary" to={`/app/employees/${member.employee_id}`}>Offboard employee</Link>
                  )}
                  {!member.employee_id && canRemove && (
                    <button className="button-secondary danger-action" type="button" onClick={() => setConfirmRemoval({ member, email: '' })}>
                      <UserMinus size={15} /> Revoke access
                    </button>
                  )}
                  {isSelf && <span className="workforce-muted">You</span>}
                </article>
              )
            })}
          </div>
          {roleAccess.owner && (
            <form className="workforce-form ownership-form" onSubmit={(event) => void transferOwnership(event)}>
              <h3>Transfer organization ownership</h3>
              <p className="workforce-muted">This changes your Owner role to Admin. Choose another current member and confirm the exact organization name.</p>
              <label className="form-field"><span>New Owner</span>
                <select value={newOwnerId} onChange={(event) => setNewOwnerId(event.target.value)} required>
                  <option value="">Select a member</option>
                  {members.filter((member) => member.user_id !== userId).map((member) => (
                    <option value={member.user_id} key={member.user_id}>{member.display_name || member.email}</option>
                  ))}
                </select>
              </label>
              <label className="form-field"><span>Type “{organization.name}” to confirm</span>
                <input value={ownerConfirmation} onChange={(event) => setOwnerConfirmation(event.target.value)} required />
              </label>
              <button className="button-secondary danger-action" type="submit">Transfer ownership</button>
            </form>
          )}
        </section>
      )}

      {roleAccess.owner && (
        <section className="management-panel workforce-section">
          <div className="workforce-section-heading">
            <h2><ShieldCheck size={18} /> Member permissions</h2>
            <span>Owner-controlled</span>
          </div>
          <p className="workforce-muted">
            Individual grants and revocations override role defaults and remain attached to the member when their role changes. Membership and role administration remains Owner-only.
          </p>
          {members.some((member) => member.role_key !== 'owner') ? (
            <>
              <label className="form-field">
                <span>Organization member</span>
                <select
                  value={selectedPermissionMember?.user_id ?? ''}
                  onChange={(event) => setSelectedPermissionMemberId(event.target.value)}
                >
                  {members.filter((member) => member.role_key !== 'owner').map((member) => (
                    <option value={member.user_id} key={member.user_id}>
                      {member.display_name || member.email || member.user_id} · {roleName(member.role_key)}
                    </option>
                  ))}
                </select>
              </label>
              {selectedPermissionMember && (
                <div className="settings-permission-grid">
                  {permissions.map((permission) => {
                    const permissionKey = permission.permission_key
                    const ownerOnly = permissionKey === 'memberships:manage'
                    const effect = memberPermissionOverrides[selectedPermissionMember.user_id]?.[permissionKey]
                    const roleDefault = rolePermissionGrants[selectedPermissionMember.role_key]
                      .includes(permissionKey)
                    const selectedEffect = ownerOnly ? 'default' : (effect ?? 'default')
                    const defaultDescription = roleDefault ? 'Granted by role default' : 'Not granted by role default'
                    return (
                      <label className="settings-permission-item" key={permissionKey}>
                        <span>
                          <strong>{permissionKey}</strong>
                          <small>{ownerOnly
                            ? 'Owner-only permission'
                            : `${permission.description} · ${defaultDescription}`}</small>
                        </span>
                        <select
                          value={selectedEffect}
                          disabled={saving || ownerOnly}
                          aria-label={`Permission ${permissionKey} for ${selectedPermissionMember.email ?? 'member'}`}
                          onChange={(event) => void updateMemberPermission(
                            selectedPermissionMember,
                            permissionKey,
                            event.target.value as PermissionEffect | 'default',
                          )}
                        >
                          <option value="default">Use role default</option>
                          <option value="grant">Grant to this member</option>
                          <option value="deny">Revoke for this member</option>
                        </select>
                      </label>
                    )
                  })}
                </div>
              )}
            </>
          ) : (
            <p className="workforce-muted">There are no non-Owner members to manage.</p>
          )}
        </section>
      )}

      {canManageEmployees && employees.length > 0 && (
        <section className="management-panel workforce-section">
          <h2><Link2 size={18} /> Employee account links</h2>
          <p className="workforce-muted">Only existing members of this organization can be linked. Employee termination is handled in the employee record.</p>
          <div className="settings-member-list">
            {employees.map((employee) => (
              <article className="settings-member-row" key={employee.id}>
                <div><strong>{employee.first_name} {employee.last_name}</strong><small>{employee.employment_status}</small></div>
                <div className="settings-member-actions">
                  <select value={employeeLinks[employee.id] ?? ''} aria-label={`Account link for ${employee.first_name} ${employee.last_name}`}
                    onChange={(event) => setEmployeeLinks((current) => ({ ...current, [employee.id]: event.target.value }))}>
                    <option value="">No linked account</option>
                    {members.map((member) => (
                      <option value={member.user_id} key={member.user_id}>{member.display_name || member.email || member.user_id}</option>
                    ))}
                  </select>
                  <button className="button-secondary" type="button" disabled={(employeeLinks[employee.id] ?? '') === (employee.user_id ?? '')} onClick={() => void saveEmployeeLink(employee)}>Save link</button>
                </div>
              </article>
            ))}
          </div>
        </section>
      )}

      {confirmRemoval && (
        <div className="calendar-detail-backdrop" role="presentation" onClick={() => setConfirmRemoval(null)}>
          <section className="management-panel calendar-detail" role="dialog" aria-modal="true" aria-labelledby="remove-member-title" onClick={(event) => event.stopPropagation()}>
            <h2 id="remove-member-title">Revoke organization access?</h2>
            <p>This cannot remove an employee-linked account. Use the employee offboarding workflow for linked members.</p>
            <label className="form-field"><span>Type the member’s email to confirm</span>
              <input value={confirmRemoval.email} onChange={(event) => setConfirmRemoval({ ...confirmRemoval, email: event.target.value })} />
            </label>
            <div className="workforce-actions">
              <button className="button-secondary" type="button" onClick={() => setConfirmRemoval(null)}>Cancel</button>
              <button className="button-secondary danger-action" type="button" disabled={!confirmRemoval.member.email || confirmRemoval.email.toLowerCase() !== confirmRemoval.member.email.toLowerCase()} onClick={() => void removeMember()}>Revoke access</button>
            </div>
          </section>
        </div>
      )}
      {!roleAccess.allowed && !canManageEmployees && (
        <section className="management-panel"><p className="workforce-muted">You can view organization details, but have no administrative permissions in this workspace.</p></section>
      )}
    </main>
  )
}
