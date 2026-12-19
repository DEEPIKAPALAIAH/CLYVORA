function jsonResponse(body: Record<string, unknown>, status: number, origin: string) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json',
      'Access-Control-Allow-Origin': origin,
      'Access-Control-Allow-Headers':
        'authorization, x-client-info, apikey, content-type',
      'Access-Control-Allow-Methods': 'POST, OPTIONS',
      Vary: 'Origin',
    },
  })
}

export function rateLimitResponse(code: string, origin: string) {
  const messages: Record<string, { scope: string; message: string }> = {
    AI_USER_CONCURRENCY_LIMIT: {
      scope: 'user_concurrency',
      message: 'One of your AI requests is still processing. Wait for it to finish before starting another.',
    },
    AI_ORGANIZATION_CONCURRENCY_LIMIT: {
      scope: 'organization_concurrency',
      message: 'This organization has reached its concurrent AI processing limit. Wait for a request to finish.',
    },
    AI_USER_HOURLY_LIMIT: {
      scope: 'user_hourly',
      message: 'You have reached your AI request limit for this hour. Please try again later.',
    },
    AI_ORGANIZATION_HOURLY_LIMIT: {
      scope: 'organization_hourly',
      message: 'This organization has reached its AI request limit for this hour. Please try again later.',
    },
  }
  const limit = messages[code]
  if (!limit) return null
  return jsonResponse({
    code: 'AI_RATE_LIMITED',
    scope: limit.scope,
    message: limit.message,
  }, 429, origin)
}
