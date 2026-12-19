const localAppUrl = 'http://localhost:5173'
const localHosts = new Set(['localhost', '127.0.0.1', '::1', 'kong'])

function parseAppUrl(value: string) {
  const url = new URL(value)
  const isLocalHost = localHosts.has(url.hostname)
  if (
    (url.protocol !== 'https:' && !(url.protocol === 'http:' && isLocalHost)) ||
    url.username ||
    url.password ||
    url.pathname !== '/' ||
    url.search ||
    url.hash
  ) {
    throw new Error('APP_URL must be an application origin.')
  }
  return url.origin
}

export function resolveAppUrl(
  configuredAppUrl: string | undefined,
  supabaseUrl: string | undefined,
) {
  if (configuredAppUrl?.trim()) {
    return parseAppUrl(configuredAppUrl.trim())
  }

  if (supabaseUrl) {
    try {
      if (localHosts.has(new URL(supabaseUrl).hostname)) return localAppUrl
    } catch {
      // Invalid or absent configuration is reported by the caller.
    }
  }

  throw new Error('APP_URL is required outside local development.')
}

export function createInvitationUrl(appUrl: string, token: string) {
  const url = new URL('/accept-invitation', appUrl)
  url.searchParams.set('token', token)
  return url.toString()
}
