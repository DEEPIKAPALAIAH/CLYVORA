import assert from 'node:assert/strict'
import test from 'node:test'
import {
  aiFunctionErrorMessage,
  displayAIErrorMessage,
} from '../../../src/lib/aiFunctionErrors.ts'
import { reportAiFailure } from './failureReporting.ts'
import { rateLimitResponse } from './rateLimit.ts'
import { aiFailureCode, fetchWithTimeout } from './requestTimeout.ts'

test('all server quota limits return explicit 429 responses', async () => {
  const scopes = {
    AI_USER_CONCURRENCY_LIMIT: 'user_concurrency',
    AI_ORGANIZATION_CONCURRENCY_LIMIT: 'organization_concurrency',
    AI_USER_HOURLY_LIMIT: 'user_hourly',
    AI_ORGANIZATION_HOURLY_LIMIT: 'organization_hourly',
  }
  for (const [code, scope] of Object.entries(scopes)) {
    const response = rateLimitResponse(code, 'http://localhost:5173')
    assert.equal(response?.status, 429)
    assert.equal(response?.headers.get('Access-Control-Allow-Origin'), 'http://localhost:5173')
    const body = await response?.json()
    assert.equal(body.code, 'AI_RATE_LIMITED')
    assert.equal(body.scope, scope)
    assert.equal(typeof body.message, 'string')
  }
  assert.equal(rateLimitResponse('unrecognized_error', 'http://localhost:5173'), null)
})

test('the AI frontend presents the server quota message', async () => {
  const error = {
    context: new Response(JSON.stringify({
      code: 'AI_RATE_LIMITED',
      scope: 'user_hourly',
      message: 'You have reached your AI request limit for this hour.',
    }), { status: 429 }),
  }
  const rawMessage = await aiFunctionErrorMessage(error)
  assert.equal(
    displayAIErrorMessage(new Error(rawMessage)),
    'You have reached your AI request limit for this hour.',
  )
})

test('failure persistence errors remain explicit and recoverable', async () => {
  assert.deepEqual(
    await reportAiFailure(async () => ({ error: { code: 'database_unavailable' } })),
    { ok: false, code: 'database_unavailable' },
  )
  assert.deepEqual(
    await reportAiFailure(async () => {
      throw new Error('network unavailable')
    }),
    { ok: false, code: 'transport_error' },
  )
  assert.deepEqual(
    await reportAiFailure(async () => ({ error: null })),
    { ok: true },
  )
})

test('provider and Supabase timeouts are classified separately without network requests', async () => {
  const hangingFetch = (_input, init) => new Promise((_resolve, reject) => {
    init.signal.addEventListener('abort', () => reject(init.signal.reason), { once: true })
  })
  await assert.rejects(
    fetchWithTimeout(
      hangingFetch,
      new URL('http://localhost:5173/provider-test'),
      {},
      5,
      'provider_timeout',
    ),
    (error) => error.failureCode === 'provider_timeout',
  )
  await assert.rejects(
    fetchWithTimeout(
      hangingFetch,
      new URL('http://localhost:5173/supabase-test'),
      {},
      5,
      'supabase_timeout',
    ),
    (error) => error.failureCode === 'supabase_timeout',
  )
  assert.equal(aiFailureCode(new Error('AI_AUTHORIZATION_REVOKED')), 'authorization_revoked')
  assert.equal(aiFailureCode(new Error('provider failed')), 'processing_failed')
})
