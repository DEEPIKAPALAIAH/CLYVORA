import { useEffect, useMemo, useRef, useState } from 'react'
import {
  Activity,
  Bell,
  Bot,
  BriefcaseBusiness,
  Building2,
  CalendarDays,
  ChartNoAxesCombined,
  ChevronLeft,
  ChevronRight,
  CircleUserRound,
  ClipboardCheck,
  Clock3,
  Command,
  LayoutDashboard,
  LogOut,
  KeyRound,
  Menu,
  Search,
  Settings,
  Sparkles,
  UsersRound,
  X,
} from 'lucide-react'
import {
  Link,
  NavLink,
  Outlet,
  useLocation,
  useNavigate,
} from 'react-router-dom'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import { Brand } from './Brand'
import { supabase } from '../lib/supabase'
import { createTaskDetailPath } from '../lib/taskNavigation'
import {
  hasOrganizationPermission,
  UnexpectedOrganizationPermissionResponseError,
} from '../lib/organizationManagement'

const navigation = [
  { label: 'Dashboard', to: '/app', icon: LayoutDashboard, end: true },
  { label: 'My Tasks', to: '/app/tasks', icon: ClipboardCheck },
  { label: 'Projects', to: '/app/projects', icon: BriefcaseBusiness },
  { label: 'Employees', to: '/app/employees', icon: UsersRound },
  { label: 'Departments', to: '/app/departments', icon: Building2 },
  { label: 'Attendance', to: '/app/attendance', icon: Clock3 },
  { label: 'Leave Management', to: '/app/leave', icon: CalendarDays },
  { label: 'Work activity', to: '/app/monitoring', icon: Activity },
  { label: 'Calendar', to: '/app/calendar', icon: CalendarDays },
  { label: 'Notifications', to: '/app/notifications', icon: Bell },
  { label: 'AI workspace', to: '/app/ai', icon: Sparkles },
  { label: 'AI Agents', to: '/app/agents', icon: Bot },
  { label: 'Reports & Analytics', to: '/app/reports', icon: ChartNoAxesCombined },
  {
    label: 'Organization members',
    to: '/app/members',
    icon: UsersRound,
    requiresMembershipManagement: true,
  },
  { label: 'Settings', to: '/app/settings', icon: Settings },
]

type SearchHit = {
  id: string
  label: string
  detail: string
  to: string
  kind: string
}

type PermissionDiagnosticReason =
  | 'no_authenticated_user'
  | 'no_active_organization'
  | 'missing_membership'
  | 'membership_lookup_error'
  | 'rpc_returned_false'
  | 'rpc_error'
  | 'unexpected_response'

type PermissionDiagnosticContext = {
  userId: string | undefined
  organizationId: string | undefined
  authenticated: boolean
  organizationSelected: boolean
  organizationCount: number
}

function sanitizePermissionDiagnosticText(value: string) {
  return value
    .replace(/\bBearer\s+[^\s,;]+/gi, 'Bearer [redacted]')
    .replace(
      /\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b/g,
      '[redacted token]',
    )
    .replace(/\b(?:sb_publishable|sb_secret)_[A-Za-z0-9_-]+\b/g, '[redacted key]')
    .replace(/\b[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}\b/gi, '[redacted email]')
    .replace(
      /\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b/gi,
      '[redacted id]',
    )
    .replace(
      /\b(access[_ -]?token|refresh[_ -]?token|api[_ -]?key|service[_ -]?role[_ -]?key|password|session[_ -]?cookie)\s*[:=]\s*[^\s,;]+/gi,
      '$1=[redacted]',
    )
    .slice(0, 500)
}

function readPermissionErrorField(error: unknown, field: 'code' | 'message' | 'details') {
  if (field === 'message' && error instanceof Error) {
    return sanitizePermissionDiagnosticText(error.message)
  }
  if (typeof error !== 'object' || error === null) return null

  const value = (error as Record<string, unknown>)[field]
  return typeof value === 'string'
    ? sanitizePermissionDiagnosticText(value)
    : null
}

function logPermissionDiagnostic(
  lastDiagnosticKey: { current: string | null },
  reason: PermissionDiagnosticReason,
  context: PermissionDiagnosticContext,
  error?: unknown,
  responseType?: string,
) {
  if (!import.meta.env.DEV) return

  const code = error ? readPermissionErrorField(error, 'code') : null
  const message = error ? readPermissionErrorField(error, 'message') : null
  const details = error ? readPermissionErrorField(error, 'details') : null
  const key = [
    context.userId ?? '',
    context.organizationId ?? '',
    reason,
    code ?? '',
    message ?? '',
    details ?? '',
    responseType ?? '',
  ].join('|')
  if (lastDiagnosticKey.current === key) return
  lastDiagnosticKey.current = key

  const diagnostic: Record<string, string | number | boolean | null> = {
    reason,
    permissionKey: 'memberships:manage',
    authenticated: context.authenticated,
    organizationSelected: context.organizationSelected,
    organizationCount: context.organizationCount,
  }
  if (reason === 'rpc_error') {
    diagnostic.code = code
    diagnostic.message = message
    diagnostic.details = details
  }
  if (responseType) diagnostic.responseType = responseType

  console.warn('[CLYVORA organization permission diagnostic]', diagnostic)
}

function GlobalSearch() {
  const { selectedOrganization } = useOrganizationAccess()
  const searchInput = useRef<HTMLInputElement>(null)
  const [query, setQuery] = useState('')
  const [hits, setHits] = useState<SearchHit[]>([])
  const [isSearching, setIsSearching] = useState(false)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    function handleShortcut(event: KeyboardEvent) {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') {
        event.preventDefault()
        searchInput.current?.focus()
      }
    }

    window.addEventListener('keydown', handleShortcut)
    return () => window.removeEventListener('keydown', handleShortcut)
  }, [])

  useEffect(() => {
    const term = query.trim()
    if (term.length < 2 || !selectedOrganization) return

    let active = true
    const timeout = window.setTimeout(() => {
      void (async () => {
        setIsSearching(true)
        setError(null)
        const pattern = `%${term.replace(/[%_]/g, '\\$&')}%`
        try {
          const [projectResult, taskResult, employeeResult] = await Promise.all([
            supabase
              .from('projects')
              .select('id, name, status')
              .eq('organization_id', selectedOrganization.id)
              .ilike('name', pattern)
              .limit(4),
            supabase
              .from('tasks')
              .select('id, title, status, project_id')
              .eq('organization_id', selectedOrganization.id)
              .ilike('title', pattern)
              .limit(4),
            supabase
              .from('employees')
              .select('id, first_name, last_name, employment_status')
              .eq('organization_id', selectedOrganization.id)
              .or(`first_name.ilike.${pattern},last_name.ilike.${pattern}`)
              .limit(4),
          ])

          const queryError =
            projectResult.error ?? taskResult.error ?? employeeResult.error
          if (queryError) throw queryError
          if (!active) return

          setHits([
            ...(projectResult.data ?? []).map((project) => ({
              id: project.id,
              label: project.name,
              detail: project.status.replaceAll('_', ' '),
              to: '/app/projects',
              kind: 'Project',
            })),
            ...(taskResult.data ?? []).map((task) => ({
              id: task.id,
              label: task.title,
              detail: task.status.replaceAll('_', ' '),
              to: createTaskDetailPath(task.project_id, task.id) ?? '/app/tasks',
              kind: 'Task',
            })),
            ...(employeeResult.data ?? []).map((employee) => ({
              id: employee.id,
              label: `${employee.first_name} ${employee.last_name}`,
              detail: employee.employment_status.replaceAll('_', ' '),
              to: '/app/employees',
              kind: 'Employee',
            })),
          ])
        } catch (searchError: unknown) {
          if (active) {
            setHits([])
            setError(
              searchError instanceof Error
                ? searchError.message
                : 'Search could not be completed.',
            )
          }
        } finally {
          if (active) setIsSearching(false)
        }
      })()
    }, 250)

    return () => {
      active = false
      window.clearTimeout(timeout)
    }
  }, [query, selectedOrganization])

  const showResults = query.trim().length >= 2

  return (
    <div className="global-search">
      <label className="global-search-control">
        <Search size={16} aria-hidden="true" />
        <input
          ref={searchInput}
          type="search"
          aria-label="Search this organization"
          placeholder="Search this organization"
          value={query}
          onChange={(event) => {
            setQuery(event.target.value)
            setHits([])
            setError(null)
            setIsSearching(false)
          }}
        />
        <kbd>
          <Command size={11} aria-hidden="true" /> K
        </kbd>
      </label>
      {showResults && (
        <div className="search-results" role="status">
          {isSearching ? (
            <p className="popover-message">Searching organization records…</p>
          ) : error ? (
            <p className="popover-message error">{error}</p>
          ) : hits.length ? (
            hits.map((hit) => (
              <Link
                className="search-result"
                key={`${hit.kind}-${hit.id}`}
                to={hit.to}
                onClick={() => setQuery('')}
              >
                <span>
                  <strong>{hit.label}</strong>
                  <small>{hit.detail}</small>
                </span>
                <em>{hit.kind}</em>
              </Link>
            ))
          ) : (
            <p className="popover-message">No matching records found.</p>
          )}
        </div>
      )}
    </div>
  )
}

export function AuthenticatedLayout() {
  const { session, isLoading: authLoading } = useAuth()
  const {
    organizations,
    selectedOrganization,
    selectOrganization,
    isLoading: organizationsLoading,
    error: organizationAccessError,
  } = useOrganizationAccess()
  const location = useLocation()
  const navigate = useNavigate()
  const [collapsed, setCollapsed] = useState(false)
  const [mobileOpen, setMobileOpen] = useState(false)
  const [profileOpen, setProfileOpen] = useState(false)
  const [signOutError, setSignOutError] = useState<string | null>(null)
  const [isSigningOut, setIsSigningOut] = useState(false)
  const [organizationError, setOrganizationError] = useState<string | null>(
    null,
  )
  const [membershipAccess, setMembershipAccess] = useState<{
    organizationId: string
    allowed: boolean
    error: string | null
  } | null>(null)
  const selectedOrganizationId = selectedOrganization?.id
  const notificationUserId = session?.user.id
  const lastPermissionDiagnosticKey = useRef<string | null>(null)
  const notificationScope = selectedOrganizationId && notificationUserId
    ? `${selectedOrganizationId}:${notificationUserId}`
    : null
  const [unreadNotifications, setUnreadNotifications] = useState<{
    scope: string
    count: number
  } | null>(null)

  useEffect(() => {
    if (authLoading || !notificationUserId) return
    let active = true
    const processEmailNotifications = async () => {
      const { error } = await supabase.functions.invoke('email-service', {
        body: { action: 'process' },
      })
      if (active && error && import.meta.env.DEV) {
        console.warn('Pending email notifications could not be processed.')
      }
    }
    void processEmailNotifications()
    const interval = window.setInterval(
      () => void processEmailNotifications(),
      120_000,
    )
    return () => {
      active = false
      window.clearInterval(interval)
    }
  }, [authLoading, notificationUserId])

  useEffect(() => {
    let active = true
    const diagnosticContext: PermissionDiagnosticContext = {
      userId: notificationUserId,
      organizationId: selectedOrganizationId,
      authenticated: Boolean(notificationUserId),
      organizationSelected: Boolean(selectedOrganizationId),
      organizationCount: organizations.length,
    }

    if (authLoading || organizationsLoading) return
    if (!notificationUserId) {
      logPermissionDiagnostic(
        lastPermissionDiagnosticKey,
        'no_authenticated_user',
        diagnosticContext,
      )
      return
    }
    if (organizationAccessError) {
      logPermissionDiagnostic(
        lastPermissionDiagnosticKey,
        'membership_lookup_error',
        diagnosticContext,
      )
      return
    }
    if (organizations.length === 0) {
      logPermissionDiagnostic(
        lastPermissionDiagnosticKey,
        'missing_membership',
        diagnosticContext,
      )
      return
    }
    if (!selectedOrganizationId) {
      logPermissionDiagnostic(
        lastPermissionDiagnosticKey,
        'no_active_organization',
        diagnosticContext,
      )
      return
    }
    if (!organizations.some((organization) => organization.id === selectedOrganizationId)) {
      logPermissionDiagnostic(
        lastPermissionDiagnosticKey,
        'missing_membership',
        diagnosticContext,
      )
      return
    }

    void hasOrganizationPermission(selectedOrganizationId, 'memberships:manage')
      .then((allowed) => {
        if (!active) return
        if (!allowed) {
          logPermissionDiagnostic(
            lastPermissionDiagnosticKey,
            'rpc_returned_false',
            diagnosticContext,
          )
        } else {
          lastPermissionDiagnosticKey.current = null
        }
        setMembershipAccess({
          organizationId: selectedOrganizationId,
          allowed,
          error: null,
        })
      })
      .catch((error: unknown) => {
        if (!active) return
        const unexpectedResponse =
          error instanceof UnexpectedOrganizationPermissionResponseError
        logPermissionDiagnostic(
          lastPermissionDiagnosticKey,
          unexpectedResponse ? 'unexpected_response' : 'rpc_error',
          diagnosticContext,
          error,
          unexpectedResponse ? error.responseType : undefined,
        )
        setMembershipAccess({
          organizationId: selectedOrganizationId,
          allowed: false,
          error: 'Organization member access could not be verified.',
        })
      })

    return () => {
      active = false
    }
  }, [
    authLoading,
    notificationUserId,
    selectedOrganizationId,
    organizations,
    organizationsLoading,
    organizationAccessError,
  ])

  useEffect(() => {
    if (
      authLoading ||
      !selectedOrganizationId ||
      !notificationUserId ||
      !notificationScope
    ) {
      return
    }

    let active = true
    const refreshCount = async () => {
      const { count, error } = await supabase
        .from('notifications')
        .select('id', { count: 'exact', head: true })
        .eq('organization_id', selectedOrganizationId)
        .eq('recipient_user_id', notificationUserId)
        .eq('in_app_visible', true)
        .is('read_at', null)
      if (active && !error) {
        setUnreadNotifications({ scope: notificationScope, count: count ?? 0 })
      }
    }
    void refreshCount()
    const channel = supabase
      .channel(`shell-notifications:${selectedOrganizationId}:${notificationUserId}`)
      .on(
        'postgres_changes',
        {
          event: '*',
          schema: 'public',
          table: 'notifications',
          filter: `recipient_user_id=eq.${notificationUserId}`,
        },
        () => void refreshCount(),
      )
      .subscribe()
    return () => {
      active = false
      void supabase.removeChannel(channel)
    }
  }, [
    authLoading,
    selectedOrganizationId,
    notificationUserId,
    notificationScope,
  ])

  const selectedOrganizationIsMember = organizations.some(
    (organization) => organization.id === selectedOrganizationId,
  )
  const currentMembershipAccess =
    selectedOrganizationIsMember &&
    membershipAccess?.organizationId === selectedOrganizationId
      ? membershipAccess
      : null
  const visibleNavigation = useMemo(
    () =>
      navigation.filter(
        (item) =>
          !item.requiresMembershipManagement ||
          currentMembershipAccess?.allowed === true,
      ),
    [currentMembershipAccess],
  )

  const activeItem = useMemo(
    () =>
      [...visibleNavigation]
        .sort((left, right) => right.to.length - left.to.length)
        .find((item) =>
          item.end
            ? location.pathname === item.to
            : location.pathname === item.to ||
              location.pathname.startsWith(`${item.to}/`),
        ) ?? navigation[0],
    [location.pathname, visibleNavigation],
  )
  const displayName =
    typeof session?.user.user_metadata?.full_name === 'string'
      ? session.user.user_metadata.full_name
      : session?.user.email?.split('@')[0] ?? 'Account'
  const unreadNotificationCount = notificationScope
    && unreadNotifications?.scope === notificationScope
    ? unreadNotifications.count
    : 0
  const authNotice =
    (location.state as { authNotice?: unknown } | null)?.authNotice

  async function handleSignOut() {
    setSignOutError(null)
    setIsSigningOut(true)
    try {
      const { error } = await supabase.auth.signOut()
      if (error) {
        setSignOutError(error.message)
        return
      }
      navigate('/login', { replace: true })
    } catch (error: unknown) {
      setSignOutError(
        error instanceof Error ? error.message : 'Sign out could not be completed.',
      )
    } finally {
      setIsSigningOut(false)
    }
  }

  function handleOrganizationChange(value: string) {
    if (selectOrganization(value)) {
      setOrganizationError(null)
      navigate('/app')
    } else {
      setOrganizationError('That organization is not available to your account.')
    }
  }

  return (
    <div className={`application-shell${collapsed ? ' sidebar-collapsed' : ''}`}>
      {mobileOpen && (
        <button
          className="mobile-sidebar-backdrop"
          aria-label="Close navigation"
          onClick={() => setMobileOpen(false)}
        />
      )}
      <aside
        className={`application-sidebar${mobileOpen ? ' mobile-open' : ''}`}
        aria-label="Main navigation"
      >
        <div className="sidebar-brand">
          <Brand compact={collapsed} />
          <button
            className="sidebar-collapse-button"
            type="button"
            aria-label={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}
            onClick={() => setCollapsed((value) => !value)}
          >
            {collapsed ? (
              <ChevronRight size={16} />
            ) : (
              <ChevronLeft size={16} />
            )}
          </button>
          <button
            className="sidebar-mobile-close"
            type="button"
            aria-label="Close navigation"
            onClick={() => setMobileOpen(false)}
          >
            <X size={18} />
          </button>
        </div>
        <p className="sidebar-section-label">WORKSPACE</p>
        <nav className="sidebar-navigation">
          {visibleNavigation.map(({ label, to, icon: Icon, end }) => (
            <NavLink
              className={({ isActive }) =>
                `sidebar-link${isActive ? ' active' : ''}`
              }
              key={to}
              to={to}
              end={end}
              title={collapsed ? label : undefined}
              onClick={() => {
                setMobileOpen(false)
                setProfileOpen(false)
              }}
            >
              <Icon size={18} strokeWidth={1.8} aria-hidden="true" />
              <span>{label}</span>
            </NavLink>
          ))}
        </nav>
        <div className="sidebar-bottom">
          <div className="sidebar-tenant">
            <span className="tenant-symbol">
              <Building2 size={16} />
            </span>
            <span>
              <small>ACTIVE ORGANIZATION</small>
              <strong>{selectedOrganization?.name ?? 'Select organization'}</strong>
            </span>
          </div>
          <span className="sidebar-version">CLYVORA · SECURE WORKSPACE</span>
        </div>
      </aside>

      <div className="application-main">
        <header className="application-topbar">
          <div className="topbar-leading">
            <button
              className="mobile-menu-button"
              type="button"
              aria-label="Open navigation"
              onClick={() => setMobileOpen(true)}
            >
              <Menu size={20} />
            </button>
            <div className="breadcrumb">
              <span>Workspace</span>
              <ChevronRight size={14} aria-hidden="true" />
              <strong>
                {location.pathname === '/app/account'
                  ? 'Account security'
                  : activeItem.label}
              </strong>
            </div>
          </div>
          <div className="topbar-actions">
            <GlobalSearch
              key={`${selectedOrganization?.id ?? ''}:${session?.user.id ?? ''}`}
            />
            <Link
              className="icon-action notification-action"
              to="/app/notifications"
              aria-label={unreadNotificationCount
                ? `Notifications, ${unreadNotificationCount} unread`
                : 'Notifications'}
              title={unreadNotificationCount ? `${unreadNotificationCount} unread notifications` : 'Notifications'}
            >
              <Bell size={18} strokeWidth={1.8} />
              {unreadNotificationCount > 0 && (
                <span className="notification-count" aria-hidden="true">
                  {unreadNotificationCount > 99 ? '99+' : unreadNotificationCount}
                </span>
              )}
            </Link>
            <label className="organization-selector">
              <span className="sr-only">Active organization</span>
              <Building2 size={16} aria-hidden="true" />
              <select
                value={selectedOrganization?.id ?? ''}
                onChange={(event) => {
                  setMobileOpen(false)
                  handleOrganizationChange(event.target.value)
                }}
                disabled={organizationsLoading || organizations.length < 2}
              >
                {organizations.map((organization) => (
                  <option key={organization.id} value={organization.id}>
                    {organization.name}
                  </option>
                ))}
              </select>
            </label>
            <div className="profile-menu-wrap">
              <button
                className="profile-trigger"
                type="button"
                onClick={() => setProfileOpen((open) => !open)}
                aria-haspopup="menu"
                aria-expanded={profileOpen}
              >
                <span className="profile-avatar">
                  <CircleUserRound size={20} />
                </span>
                <span className="profile-trigger-copy">
                  <strong>{displayName}</strong>
                  <small>{session?.user.email}</small>
                </span>
                <ChevronRight
                  className={profileOpen ? 'profile-chevron open' : 'profile-chevron'}
                  size={14}
                />
              </button>
              {profileOpen && (
                <div className="profile-popover" role="menu">
                  <div className="profile-popover-heading">
                    <strong>{displayName}</strong>
                    <small>{session?.user.email}</small>
                  </div>
                  <Link
                    role="menuitem"
                    to="/app/settings"
                    onClick={() => setProfileOpen(false)}
                  >
                    <Settings size={15} /> Settings
                  </Link>
                  <Link
                    role="menuitem"
                    to="/app/account"
                    onClick={() => setProfileOpen(false)}
                  >
                    <KeyRound size={15} /> Account security
                  </Link>
                  <button
                    role="menuitem"
                    type="button"
                    onClick={() => void handleSignOut()}
                    disabled={isSigningOut}
                  >
                    <LogOut size={15} />
                    {isSigningOut ? 'Signing out…' : 'Sign out'}
                  </button>
                </div>
              )}
            </div>
          </div>
        </header>
        {typeof authNotice === 'string' && (
          <div className="shell-feedback success" role="status" aria-live="polite">
            {authNotice}
          </div>
        )}
        {(signOutError || organizationError || currentMembershipAccess?.error) && (
          <div className="shell-feedback" role="alert">
            {signOutError ?? organizationError ?? currentMembershipAccess?.error}
          </div>
        )}
        <Outlet />
        <footer className="application-footer">
          <Activity size={13} aria-hidden="true" />
          <span>Organization data is protected by your membership and database policies.</span>
        </footer>
      </div>
    </div>
  )
}
