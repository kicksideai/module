// SPDX-License-Identifier: MIT
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { dispatch } from './dispatch_release_ci.mjs'

test('CI is dispatched only for Release Please proposals', () => {
  const calls = []
  dispatch([{ number: 12 }], 'example/module', (path, body) => {
    calls.push([path, body])
    return path.includes('/pulls/') ? { head: { ref: 'release-please--branches--main' } } : null
  })
  assert.deepEqual(calls, [
    ['repos/example/module/pulls/12', undefined],
    ['repos/example/module/actions/workflows/ci.yml/dispatches', { ref: 'release-please--branches--main' }],
  ])
})

test('a non-release proposal is rejected', () => {
  assert.throws(() => dispatch([{ number: 12 }], 'example/module', () => ({ head: { ref: 'feature' } })), /unexpected/)
})
