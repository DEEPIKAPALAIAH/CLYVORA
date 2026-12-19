import { useEffect, useState } from 'react'
import { Archive, Bell, Check, CheckCheck, RotateCcw, Settings2 } from 'lucide-react'
import { Link } from 'react-router-dom'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import { supabase } from '../lib/supabase'

const eventTypes = [
  'task_assignment',
  'task_update',
  'task_comment',
  'project_change',
  'leave_submission',
  'leave_decision',
  'employee_event',
  'organization_event',
] as const

const notificationSchema = z.object({
  id: z.string().uuid(),
  event_type: z.enum(eventTypes),
  title: z.string(),
  body: z.string(),
  target_path: z.string().startsWith('/app/'),
  in_app_visible: z.boolean(),
  created_at: z.string(),
  read_at: z.string().nullable(),
  dismissed_at: z.string().nullable(),
})

const preferenceSchema = z.object({
  event_type: z.enum(eventTypes),
  in_app_enabled: z.boolean(),
  email_enabled: z.boolean(),
})
const emailDeliverySchema = z.object({
  id: z.string().uuid(),
  notification_id: z.string().uuid(),
  status: z.enum(['queued', 'sending', 'delivered', 'failed', 'cancelled']),
  attempt_count: z.number().int().nonnegative(),
  last_attempt_at: z.string().nullable(),
  last_error: z.string().nullable(),
})

const eventLabels: Record<(typeof eventTypes)[number], string> = {
  task_assignment: 'Task assignments',
  task_update: 'Task updates',
  task_comment: 'Task comments',
  project_change: 'Project changes',
  leave_submission: 'Leave submissions',
  leave_decision: 'Leave decisions',
  employee_event: 'Employee events',
  organization_event: 'Organization events',
}

type NotificationPreferences = Partial<
  Record<
    (typeof eventTypes)[number],
    Pick<z.infer<typeof preferenceSchema>, 'in_app_enabled' | 'email_enabled'>
  >
>

function messageFrom(error: unknown) {
  return error instanceof Error
    ? error.message
    : 'Notifications could not be loaded.'
}

export default function NotificationsPage() {
  const { session, isLoading: authLoading } = useAuth()
  const { selectedOrganization } = useOrganizationAccess()
  const organizationId = selectedOrganization?.id
  const userId = session?.user.id
  const scopeKey = organizationId && userId ? `${organizationId}:${userId}` : null
  const [data, setData] = useState<{
    scopeKey: string
    notifications: z.infer<typeof notificationSchema>[]
    preferences: NotificationPreferences
    deliveries: Record<string, z.infer<typeof emailDeliverySchema>>
  } | null>(null)
  const [loadedScope, setLoadedScope] = useState<string | null>(null)
  const [scopedError, setScopedError] = useState<{
    scopeKey: string | null
    message: string | null
  } | null>(null)
  const notifications = data?.scopeKey === scopeKey ? data.notifications : []
  const preferences = data?.scopeKey === scopeKey ? data.preferences : {}
  const error = scopedError?.scopeKey === scopeKey ? scopedError.message : null
  const loading = Boolean(scopeKey) && loadedScope !== scopeKey
  const [notice, setNotice] = useState<string | null>(null)
  const [savingPreference, setSavingPreference] = useState<string | null>(null)
  const [refreshVersion, setRefreshVersion] = useState(0)
  const unreadCount = notifications.filter((notification) => !notification.read_at).length

  function setError(message: string | null) {
    setScopedError({ scopeKey, message })
  }

  useEffect(() => {
    if (authLoading || !organizationId || !userId) {
      return
    }

    let active = true
    const requestScope = `${organizationId}:${userId}`
    const load = async () => {
      try {
        const [notificationResult, preferenceResult, deliveryResult] = await Promise.all([
          supabase
            .from('notifications')
            .select('id, event_type, title, body, target_path, in_app_visible, created_at, read_at, dismissed_at')
            .eq('organization_id', organizationId)
            .eq('recipient_user_id', userId)
            .eq('in_app_visible', true)
            .is('dismissed_at', null)
            .order('created_at', { ascending: false })
            .limit(100),
          supabase
            .from('notification_preferences')
            .select('event_type, in_app_enabled, email_enabled')
            .eq('organization_id', organizationId)
            .eq('user_id', userId),
          supabase
            .from('email_delivery_jobs')
            .select('id, notification_id, status, attempt_count, last_attempt_at, last_error')
            .eq('organization_id', organizationId)
            .eq('recipient_user_id', userId),
        ])
        if (notificationResult.error) throw notificationResult.error
        if (preferenceResult.error) throw preferenceResult.error
        if (deliveryResult.error) throw deliveryResult.error
        const parsedNotifications = z.array(notificationSchema).safeParse(
          notificationResult.data ?? [],
        )
        const parsedPreferences = z.array(preferenceSchema).safeParse(
          preferenceResult.data ?? [],
        )
        const parsedDeliveries = z.array(emailDeliverySchema).safeParse(
          deliveryResult.data ?? [],
        )
        if (
          !parsedNotifications.success ||
          !parsedPreferences.success ||
          !parsedDeliveries.success
        ) {
          throw new Error('Notification data failed validation.')
        }
        if (!active) return
        setData({
          scopeKey: requestScope,
          notifications: parsedNotifications.data,
          preferences: Object.fromEntries(
            parsedPreferences.data.map((preference) => [
              preference.event_type,
              {
                in_app_enabled: preference.in_app_enabled,
                email_enabled: preference.email_enabled,
              },
            ]),
          ),
          deliveries: Object.fromEntries(
            parsedDeliveries.data.map((delivery) => [
              delivery.notification_id,
              delivery,
            ]),
          ),
        })
        setScopedError({ scopeKey: requestScope, message: null })
      } catch (loadError: unknown) {
        if (active) {
          setScopedError({
            scopeKey: requestScope,
            message: messageFrom(loadError),
          })
        }
      } finally {
        if (active) setLoadedScope(requestScope)
      }
    }
    void load()
    const channel = supabase
      .channel(`notifications-page:${organizationId}:${userId}`)
      .on(
        'postgres_changes',
        {
          event: '*',
          schema: 'public',
          table: 'notifications',
          filter: `recipient_user_id=eq.${userId}`,
        },
        () => void load(),
      )
      .subscribe()
    return () => {
      active = false
      void supabase.removeChannel(channel)
    }
  }, [authLoading, organizationId, userId, refreshVersion])

  async function markRead(notificationId: string) {
    if (!organizationId || !userId) return
    setError(null)
    const readAt = new Date().toISOString()
    const { error: updateError } = await supabase
      .from('notifications')
      .update({ read_at: readAt })
      .eq('organization_id', organizationId)
      .eq('recipient_user_id', userId)
      .eq('id', notificationId)
      .is('read_at', null)
    if (updateError) {
      setError(messageFrom(updateError))
      return
    }
    setData((current) => current?.scopeKey !== scopeKey ? current : {
      ...current,
      notifications: current.notifications.map((notification) =>
        notification.id === notificationId
          ? { ...notification, read_at: readAt }
          : notification,
      ),
    })
  }

  async function markAllRead() {
    if (!organizationId || !userId || unreadCount === 0) return
    setError(null)
    const readAt = new Date().toISOString()
    const { error: updateError } = await supabase
      .from('notifications')
      .update({ read_at: readAt })
      .eq('organization_id', organizationId)
      .eq('recipient_user_id', userId)
      .is('read_at', null)
    if (updateError) {
      setError(messageFrom(updateError))
      return
    }
    setData((current) => current?.scopeKey !== scopeKey ? current : {
      ...current,
      notifications: current.notifications.map((notification) =>
        notification.read_at ? notification : { ...notification, read_at: readAt },
      ),
    })
    setNotice('All notifications marked as read.')
  }

  async function dismissNotification(notificationId: string) {
    if (!organizationId || !userId) return
    setError(null)
    const dismissedAt = new Date().toISOString()
    const { error: updateError } = await supabase
      .from('notifications')
      .update({ dismissed_at: dismissedAt, read_at: dismissedAt })
      .eq('organization_id', organizationId)
      .eq('recipient_user_id', userId)
      .eq('id', notificationId)
      .is('dismissed_at', null)
    if (updateError) {
      setError(messageFrom(updateError))
      return
    }
    setData((current) => current?.scopeKey !== scopeKey ? current : {
      ...current,
      notifications: current.notifications.filter(
        (notification) => notification.id !== notificationId,
      ),
    })
  }

  async function retryEmail(jobId: string) {
    setError(null)
    setNotice(null)
    const { data: result, error: invokeError } = await supabase.functions.invoke(
      'email-service',
      { body: { action: 'retry', job_id: jobId } },
    )
    if (invokeError) {
      setError(messageFrom(invokeError))
      return
    }
    if (!result || typeof result !== 'object' || !('configured' in result)) {
      setError('The email service returned an invalid response.')
      return
    }
    setNotice(
      result.configured === false
        ? 'Email delivery is still pending because no provider is configured.'
        : 'Email retry completed. Check the delivery status below.',
    )
    setRefreshVersion((value) => value + 1)
  }

  async function updatePreference(
    eventType: (typeof eventTypes)[number],
    field: 'in_app_enabled' | 'email_enabled',
    enabled: boolean,
  ) {
    if (!organizationId || !userId) return
    setSavingPreference(`${eventType}:${field}`)
    setError(null)
    const { error: updateError } = await supabase
      .from('notification_preferences')
      .upsert(
        {
          organization_id: organizationId,
          user_id: userId,
          event_type: eventType,
          in_app_enabled: field === 'in_app_enabled'
            ? enabled
            : preferences[eventType]?.in_app_enabled ?? true,
          email_enabled: field === 'email_enabled'
            ? enabled
            : preferences[eventType]?.email_enabled ?? false,
        },
        { onConflict: 'organization_id,user_id,event_type' },
      )
    if (updateError) {
      setError(messageFrom(updateError))
    } else {
      setData((current) => current?.scopeKey !== scopeKey ? current : {
        ...current,
        preferences: {
          ...current.preferences,
          [eventType]: {
            in_app_enabled: field === 'in_app_enabled'
              ? enabled
              : current.preferences[eventType]?.in_app_enabled ?? true,
            email_enabled: field === 'email_enabled'
              ? enabled
              : current.preferences[eventType]?.email_enabled ?? false,
          },
        },
      })
    }
    setSavingPreference(null)
  }

  if (loading) {
    return <main className="dashboard-content"><p>Loading notifications…</p></main>
  }

  return (
    <main className="dashboard-content workforce-page notification-page">
      <header className="management-header">
        <div>
          <span className="eyebrow">WORKSPACE UPDATES</span>
          <h1>Notifications</h1>
          <p>Updates are private to your account and the selected organization.</p>
        </div>
        <button
          className="button-secondary"
          type="button"
          onClick={() => void markAllRead()}
          disabled={unreadCount === 0}
        >
          <CheckCheck size={16} /> Mark all read
        </button>
      </header>
      {error && <div className="dashboard-error" role="alert">{error}</div>}
      {notice && <p className="form-alert success" role="status">{notice}</p>}

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading">
          <h2>Recent updates</h2>
          <span>{unreadCount} unread</span>
        </div>
        {notifications.length ? (
          <div className="notification-list">
            {notifications.map((notification) => {
              const delivery = data?.scopeKey === scopeKey
                ? data.deliveries[notification.id]
                : undefined
              const emailEnabled =
                preferences[notification.event_type]?.email_enabled ?? false
              return (
              <article
                className={`notification-row${notification.read_at ? '' : ' notification-unread'}`}
                key={notification.id}
              >
                <Bell size={17} aria-hidden="true" />
                <div>
                  <strong>{notification.title}</strong>
                  <p>{notification.body}</p>
                  <small>
                    {eventLabels[notification.event_type]} ·{' '}
                    {new Intl.DateTimeFormat(undefined, {
                      dateStyle: 'medium',
                      timeStyle: 'short',
                    }).format(new Date(notification.created_at))}
                  </small>
                  <small>
                    Email: {!emailEnabled
                      ? 'off'
                      : delivery
                        ? delivery.status
                        : 'no delivery attempt recorded'}
                    {delivery?.last_error ? ` · ${delivery.last_error}` : ''}
                  </small>
                </div>
                <div className="notification-row-actions">
                  <Link to={notification.target_path} onClick={() => {
                    if (!notification.read_at) void markRead(notification.id)
                  }}>
                    Open
                  </Link>
                  {!notification.read_at && (
                    <button
                      type="button"
                      aria-label={`Mark ${notification.title} as read`}
                      onClick={() => void markRead(notification.id)}
                    >
                      <Check size={15} />
                    </button>
                  )}
                  {delivery?.status === 'failed' && (
                    <button
                      type="button"
                      aria-label={`Retry email for ${notification.title}`}
                      onClick={() => void retryEmail(delivery.id)}
                    >
                      <RotateCcw size={15} />
                    </button>
                  )}
                  <button
                    type="button"
                    aria-label={`Dismiss ${notification.title}`}
                    onClick={() => void dismissNotification(notification.id)}
                  >
                    <Archive size={15} />
                  </button>
                </div>
              </article>
              )
            })}
          </div>
        ) : (
          <p className="workforce-muted">You’re all caught up. New workspace updates will appear here.</p>
        )}
      </section>

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading">
          <h2><Settings2 size={18} /> Notification preferences</h2>
          <span>Per organization</span>
        </div>
        <div className="notification-preferences">
          {eventTypes.map((eventType) => (
            <fieldset className="notification-preference-row" key={eventType}>
              <legend>{eventLabels[eventType]}</legend>
              <label>
                <input
                  type="checkbox"
                  checked={preferences[eventType]?.in_app_enabled ?? true}
                  disabled={savingPreference === `${eventType}:in_app_enabled`}
                  onChange={(event) => void updatePreference(
                    eventType,
                    'in_app_enabled',
                    event.target.checked,
                  )}
                />
                <span>In-app</span>
              </label>
              <label>
                <input
                  type="checkbox"
                  checked={preferences[eventType]?.email_enabled ?? false}
                  disabled={savingPreference === `${eventType}:email_enabled`}
                  onChange={(event) => void updatePreference(
                    eventType,
                    'email_enabled',
                    event.target.checked,
                  )}
                />
                <span>Email</span>
              </label>
            </fieldset>
          ))}
        </div>
        <p className="workforce-muted">
          In-app notifications remain available when email delivery is unavailable. Email delivery is optional and can be retried after a provider is configured.
        </p>
      </section>
    </main>
  )
}
