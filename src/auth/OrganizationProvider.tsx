import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from 'react'
import { z } from 'zod'
import { useAuth } from './useAuth'
import { OrganizationContext, type Organization } from './OrganizationContext'
import { supabase } from '../lib/supabase'

const membershipRowsSchema = z.array(
  z.object({ organization_id: z.string().uuid() }),
)
const organizationRowsSchema = z.array(
  z.object({
    id: z.string().uuid(),
    name: z.string(),
    slug: z.string(),
  }),
)
const emptyOrganizations: Organization[] = []

function errorMessage(error: unknown) {
  return error instanceof Error
    ? error.message
    : 'Could not load your organization access.'
}

export function OrganizationProvider({ children }: { children: ReactNode }) {
  const { session } = useAuth()
  const userId = session?.user.id
  const [organizations, setOrganizations] = useState<Organization[]>([])
  const [selectedOrganizationId, setSelectedOrganizationId] = useState<
    string | null
  >(null)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [loadedUserId, setLoadedUserId] = useState<string | null>(null)
  const requestVersion = useRef(0)

  const refreshOrganizations = useCallback(
    async (preferredId?: string) => {
      const requestId = ++requestVersion.current
      if (!userId) {
        return { organizations: [], error: null }
      }

      try {
        const { data: membershipData, error: membershipError } = await supabase
          .from('organization_memberships')
          .select('organization_id')
          .eq('user_id', userId)

        if (membershipError) throw membershipError

        const memberships = membershipRowsSchema.safeParse(membershipData ?? [])
        if (!memberships.success) {
          throw new Error(
            'The membership response was not in the expected format.',
          )
        }

        const organizationIds = [
          ...new Set(
            memberships.data.map((membership) => membership.organization_id),
          ),
        ]
        let rows: Organization[] = []

        if (organizationIds.length > 0) {
          const { data: organizationData, error: organizationError } =
            await supabase
              .from('organizations')
              .select('id, name, slug')
              .in('id', organizationIds)

          if (organizationError) throw organizationError

          const parsedOrganizations = organizationRowsSchema.safeParse(
            organizationData ?? [],
          )
          if (!parsedOrganizations.success) {
            throw new Error(
              'The organization response was not in the expected format.',
            )
          }
          rows = parsedOrganizations.data
        }

        if (requestId === requestVersion.current) {
          setOrganizations(rows)
          setLoadError(null)
          setLoadedUserId(userId)
          setSelectedOrganizationId((currentId) => {
            const candidateId = preferredId ?? currentId
            if (
              candidateId &&
              rows.some((organization) => organization.id === candidateId)
            ) {
              return candidateId
            }
            return rows.length === 1 ? rows[0].id : null
          })
        }

        return { organizations: rows, error: null }
      } catch (loadError: unknown) {
        const message = errorMessage(loadError)
        if (requestId === requestVersion.current) {
          setOrganizations([])
          setSelectedOrganizationId(null)
          setLoadedUserId(userId)
          setLoadError(message)
        }
        return { organizations: [], error: message }
      }
    },
    [userId],
  )

  useEffect(() => {
    if (!userId) {
      requestVersion.current += 1
      return
    }
    // This starts an async Supabase read; state is updated after its promises settle.
    // oxlint-disable-next-line react/set-state-in-effect
    void refreshOrganizations()
  }, [refreshOrganizations, userId])

  const currentOrganizations =
    loadedUserId === userId ? organizations : emptyOrganizations
  const currentSelectedOrganizationId =
    loadedUserId === userId ? selectedOrganizationId : null
  const selectedOrganization =
    currentOrganizations.find(
      (organization) => organization.id === currentSelectedOrganizationId,
    ) ?? null
  const isLoading = Boolean(userId) && loadedUserId !== userId
  const error = loadedUserId === userId ? loadError : null

  const selectOrganization = useCallback(
    (organizationId: string) => {
      if (
        loadedUserId !== userId ||
        !organizations.some((organization) => organization.id === organizationId)
      ) {
        return false
      }
      setSelectedOrganizationId(organizationId)
      return true
    },
    [loadedUserId, organizations, userId],
  )

  const value = useMemo(
    () => ({
      organizations: currentOrganizations,
      selectedOrganization,
      selectedOrganizationId: currentSelectedOrganizationId,
      isLoading,
      error,
      refreshOrganizations,
      selectOrganization,
    }),
    [
      currentOrganizations,
      selectedOrganization,
      currentSelectedOrganizationId,
      isLoading,
      error,
      refreshOrganizations,
      selectOrganization,
    ],
  )

  return (
    <OrganizationContext.Provider value={value}>
      {children}
    </OrganizationContext.Provider>
  )
}
