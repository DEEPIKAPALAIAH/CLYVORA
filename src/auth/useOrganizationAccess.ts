import { useContext } from 'react'
import { OrganizationContext } from './OrganizationContext'

export function useOrganizationAccess() {
  const context = useContext(OrganizationContext)
  if (!context) {
    throw new Error(
      'useOrganizationAccess must be used within OrganizationProvider.',
    )
  }
  return context
}
