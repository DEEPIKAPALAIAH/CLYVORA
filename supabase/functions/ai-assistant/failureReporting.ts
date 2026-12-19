export async function reportAiFailure(
  report: () => Promise<{ error: { code?: string } | null }>,
) {
  try {
    const result = await report()
    return result.error
      ? { ok: false as const, code: result.error.code ?? 'database_error' }
      : { ok: true as const }
  } catch {
    return { ok: false as const, code: 'transport_error' }
  }
}
