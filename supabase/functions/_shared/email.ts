import nodemailer from 'npm:nodemailer@6.10.1'

export type EmailMessage = {
  to: string
  subject: string
  text: string
  html: string
  messageId?: string
}

export type EmailProviderStatus = {
  provider: 'smtp' | 'resend' | null
  configured: boolean
  from: string | null
}

export class EmailDeliveryError extends Error {
  constructor(
    message: string,
    readonly provider: EmailProviderStatus['provider'],
  ) {
    super(message)
    this.name = 'EmailDeliveryError'
  }
}

function providerStatus(): EmailProviderStatus {
  const provider = Deno.env.get('EMAIL_PROVIDER')?.trim().toLowerCase()
  const from = Deno.env.get('EMAIL_FROM')?.trim() || null

  if (provider === 'smtp') {
    const host = Deno.env.get('SMTP_HOST')?.trim()
    const port = Number(Deno.env.get('SMTP_PORT'))
    const username = Deno.env.get('SMTP_USERNAME')
    const password = Deno.env.get('SMTP_PASSWORD')
    const authPairValid = Boolean(username) === Boolean(password)
    return {
      provider,
      configured: Boolean(from && host && Number.isInteger(port) && port > 0 && authPairValid),
      from,
    }
  }
  if (provider === 'resend') {
    return {
      provider,
      configured: Boolean(from && Deno.env.get('RESEND_API_KEY')),
      from,
    }
  }
  return { provider: null, configured: false, from: null }
}

export function getEmailProviderStatus() {
  const status = providerStatus()
  return {
    provider: status.provider,
    configured: status.configured,
    available: true,
  }
}

function timeoutMs() {
  const value = Number(Deno.env.get('EMAIL_TIMEOUT_MS') ?? '10000')
  return Number.isInteger(value) ? Math.min(30000, Math.max(1000, value)) : 10000
}

function safeSubject(subject: string) {
  return subject.replace(/[\r\n]+/g, ' ').trim().slice(0, 180)
}

function smtpErrorMessage(error: unknown) {
  const code =
    typeof error === 'object' && error !== null && 'code' in error &&
      typeof error.code === 'string'
      ? error.code.toUpperCase()
      : ''
  if (code === 'ETIMEDOUT' || code === 'ESOCKET') {
    return 'SMTP delivery timed out or the mail server could not be reached.'
  }
  const responseCode =
    typeof error === 'object' && error !== null && 'responseCode' in error &&
      typeof error.responseCode === 'number'
      ? error.responseCode
      : null
  if (responseCode !== null) {
    return `The SMTP server rejected the message (response ${responseCode}).`
  }
  return 'SMTP delivery failed. Check the server logs and provider configuration.'
}

export async function sendEmail(message: EmailMessage) {
  const status = providerStatus()
  if (!status.configured || !status.provider || !status.from) {
    throw new EmailDeliveryError(
      'No email provider is configured or its configuration is incomplete.',
      status.provider,
    )
  }
  if (!message.to.trim() || !safeSubject(message.subject)) {
    throw new EmailDeliveryError('The email message is invalid.', status.provider)
  }

  if (status.provider === 'resend') {
    const controller = new AbortController()
    const timeout = setTimeout(() => controller.abort(), timeoutMs())
    try {
      const response = await fetch('https://api.resend.com/emails', {
        method: 'POST',
        signal: controller.signal,
        headers: {
          Authorization: `Bearer ${Deno.env.get('RESEND_API_KEY')}`,
          'Content-Type': 'application/json',
          ...(message.messageId
            ? { 'Idempotency-Key': message.messageId }
            : {}),
        },
        body: JSON.stringify({
          from: status.from,
          to: [message.to],
          subject: safeSubject(message.subject),
          text: message.text,
          html: message.html,
        }),
      })
      if (!response.ok) {
        throw new EmailDeliveryError(
          `The email provider rejected the message (HTTP ${response.status}).`,
          status.provider,
        )
      }
      return { provider: status.provider }
    } catch (error: unknown) {
      if (error instanceof EmailDeliveryError) throw error
      if (error instanceof DOMException && error.name === 'AbortError') {
        throw new EmailDeliveryError('Email delivery timed out.', status.provider)
      }
      throw new EmailDeliveryError('The email provider could not be reached.', status.provider)
    } finally {
      clearTimeout(timeout)
    }
  }

  const port = Number(Deno.env.get('SMTP_PORT'))
  const timeout = timeoutMs()
  const transporter = nodemailer.createTransport({
    host: Deno.env.get('SMTP_HOST'),
    port,
    secure: Deno.env.get('SMTP_SECURE')?.toLowerCase() === 'true',
    auth: Deno.env.get('SMTP_USERNAME')
      ? {
          user: Deno.env.get('SMTP_USERNAME'),
          pass: Deno.env.get('SMTP_PASSWORD'),
        }
      : undefined,
    connectionTimeout: timeout,
    greetingTimeout: timeout,
    socketTimeout: timeout,
  })

  try {
    await transporter.sendMail({
      from: status.from,
      to: message.to,
      subject: safeSubject(message.subject),
      text: message.text,
      html: message.html,
      ...(message.messageId ? { messageId: message.messageId } : {}),
    })
    return { provider: status.provider }
  } catch (error: unknown) {
    throw new EmailDeliveryError(smtpErrorMessage(error), status.provider)
  } finally {
    transporter.close()
  }
}

export function escapeEmailHtml(value: string) {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;')
}
