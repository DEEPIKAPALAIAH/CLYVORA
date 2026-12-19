export const supabaseRequestTimeoutMs = 60_000
export const providerRequestTimeoutMs = 90_000

export class AIRequestTimeoutError extends Error {
  readonly failureCode: 'supabase_timeout' | 'provider_timeout'

  constructor(failureCode: 'supabase_timeout' | 'provider_timeout') {
    super(failureCode)
    this.name = 'AIRequestTimeoutError'
    this.failureCode = failureCode
  }
}

export function fetchWithTimeout(
  fetcher: typeof fetch,
  input: RequestInfo | URL,
  init: RequestInit,
  timeoutMs: number,
  failureCode: AIRequestTimeoutError['failureCode'],
) {
  const timeoutSignal = AbortSignal.timeout(timeoutMs)
  const signal = init.signal
    ? AbortSignal.any([init.signal, timeoutSignal])
    : timeoutSignal
  return fetcher(input, { ...init, signal }).catch((error: unknown) => {
    const externalReason = init.signal?.reason
    if (
      timeoutSignal.aborted
      || (init.signal?.aborted
        && externalReason instanceof Error
        && externalReason.name === 'TimeoutError')
    ) {
      throw new AIRequestTimeoutError(failureCode)
    }
    throw error
  })
}

export function aiFailureCode(error: unknown) {
  if (error instanceof AIRequestTimeoutError) return error.failureCode
  if (error instanceof Error && error.message === 'AI_AUTHORIZATION_REVOKED') {
    return 'authorization_revoked'
  }
  return 'processing_failed'
}
