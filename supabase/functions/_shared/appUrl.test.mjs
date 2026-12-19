import assert from 'node:assert/strict'
import test from 'node:test'
import {
  createInvitationUrl,
  resolveAppUrl,
} from './appUrl.ts'

const invitationToken = 'single-use-token'

test('invitation URL uses the configured local application origin', () => {
  const appUrl = resolveAppUrl(
    'http://localhost:5173',
    'http://kong:8000',
  )

  assert.equal(appUrl, 'http://localhost:5173')
  assert.equal(
    createInvitationUrl(appUrl, invitationToken),
    `http://localhost:5173/accept-invitation?token=${invitationToken}`,
  )
})

test('invitation URL uses the configured staging application origin', () => {
  const appUrl = resolveAppUrl(
    'https://clyvora-staging.vercel.app',
    'https://staging-project.supabase.co',
  )

  assert.equal(
    createInvitationUrl(appUrl, invitationToken),
    `https://clyvora-staging.vercel.app/accept-invitation?token=${invitationToken}`,
  )
})

test('invitation URL uses the configured production application origin', () => {
  const productionUrl = 'https://production.example.com'
  const appUrl = resolveAppUrl(
    productionUrl,
    'https://production-project.supabase.co',
  )

  assert.equal(
    createInvitationUrl(appUrl, invitationToken),
    `${productionUrl}/accept-invitation?token=${invitationToken}`,
  )
})

test('only a local Supabase URL permits the localhost default', () => {
  assert.equal(resolveAppUrl(undefined, 'http://kong:8000'), 'http://localhost:5173')
  assert.throws(
    () => resolveAppUrl(undefined, 'https://production-project.supabase.co'),
    /APP_URL is required/,
  )
})

test('deployed application URLs must use HTTPS and an origin only', () => {
  assert.throws(
    () => resolveAppUrl('http://clyvora-staging.vercel.app', undefined),
    /APP_URL must be an application origin/,
  )
  assert.throws(
    () => resolveAppUrl('https://clyvora.example/app', undefined),
    /APP_URL must be an application origin/,
  )
})
