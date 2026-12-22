// SPDX-License-Identifier: MIT
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { publishCommand, releasedModule, validateIdentity } from './delivery.mjs'

const MODULE = {
  path: '.', organization: 'orbit', module: 'tasks', type: 'plugin', visibility: 'private', embed: ['orbit.tasks:ui_fs'],
}
const initialization = ({ initialized = true, organization = 'orbit', module = 'tasks' } = {}) =>
  ({ initialized, identity: { organization, module } })

test('a dry run has the exact version and metadata', () => {
  assert.deepEqual(publishCommand(MODULE, '0.2.1', true), [
    'wippy', 'publish', '--config', '.', '--version', '0.2.1', '--create',
    '--module-visibility', 'private', '--module-type', 'plugin',
    '--embed', 'orbit.tasks:ui_fs', '--dry-run',
  ])
})

test('a real publication requires a token', () => {
  assert.throws(() => publishCommand(MODULE, '0.2.1', false, { state: () => initialization(), env: {} }), /WIPPY_TOKEN/)
})

test('a missing or non-release version fails', () => {
  for (const version of ['', 'latest', 'v0.2.1', '0.2']) {
    assert.throws(() => publishCommand(MODULE, version, true), Error, version)
  }
})

test('an uninitialized module cannot publish for any identity', () => {
  assert.throws(() => validateIdentity(MODULE, initialization({ initialized: false })), /initialize/)
})

test('an initialized module with a matching identity can publish', () => {
  validateIdentity(MODULE, initialization())
})

test('an initialized module rejects mismatched release metadata', () => {
  assert.throws(() => validateIdentity(MODULE, initialization({ organization: 'another' })), /identity/)
})

test('only a declared module path can publish', () => {
  assert.equal(releasedModule('.').path, '.')
  assert.throws(() => releasedModule('unknown'), /invalid/)
})
