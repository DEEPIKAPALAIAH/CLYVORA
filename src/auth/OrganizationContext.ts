import { createContext } from 'react'

export type Organization = {
  id: string
  name: string
  slug: string
}

export type RefreshResult = {
  organizations: Organization[]
  error: string | null
}

export type OrganizationContextValue = {
  organizations: Organization[]
  selectedOrganization: Organization | null
  selectedOrganizationId: string | null
  isLoading: boolean
  error: string | null
  refreshOrganizations: (preferredId?: string) => Promise<RefreshResult>
  selectOrganization: (organizationId: string) => boolean
}

export const OrganizationContext =
  createContext<OrganizationContextValue | null>(null)
