function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

export async function aiFunctionErrorMessage(error: unknown) {
  if (typeof error === 'object' && error !== null && 'context' in error
    && error.context instanceof Response) {
    try {
      const body: unknown = await error.context.clone().json()
      if (isRecord(body) && typeof body.message === 'string') {
        return body.code === 'AI_RATE_LIMITED'
          ? `AI_RATE_LIMITED: ${body.message}`
          : body.message
      }
    } catch {
      return error instanceof Error ? error.message : 'The AI request could not be completed.'
    }
  }
  return error instanceof Error ? error.message : 'The AI request could not be completed.'
}

export function displayAIErrorMessage(error: unknown) {
  const message = error instanceof Error
    ? error.message
    : typeof error === 'string'
      ? error
      : 'The AI request could not be completed.'
  return message.startsWith('AI_RATE_LIMITED:')
    ? message.slice('AI_RATE_LIMITED:'.length).trim()
    : message || 'The AI request could not be completed.'
}
