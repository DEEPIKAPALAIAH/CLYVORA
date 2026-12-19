type InvitationRpcError = {
  code?: string
  message?: string
}

export function mapInvitationRpcError(error: InvitationRpcError) {
  if (error.code === '42501') {
    const message = error.message?.trim()
    return {
      status: 403,
      message:
        message && /invitation rate limit/i.test(message)
          ? message
          : 'Only an organization owner can invite members.',
    }
  }

  if (error.code === '23505') {
    return {
      status: 409,
      message: 'This email is already a member or has a pending invitation.',
    }
  }

  return {
    status: 400,
    message: 'The invitation details could not be accepted.',
  }
}
