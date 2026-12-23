// SPDX-License-Identifier: MIT
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { prepare, resolveBaseline } from './prepare_release_baseline.mjs'

const git = (root, args, input) => execFileSync('git', ['-C', root, ...args], {
  input, encoding: 'utf8', stdio: [input === undefined ? 'ignore' : 'pipe', 'pipe', 'ignore'],
}).trim()

function repository(context) {
  const root = mkdtempSync(join(tmpdir(), 'baseline-'))
  context.after(() => rmSync(root, { recursive: true, force: true }))
  git(root, ['init', '-b', 'main'])
  git(root, ['config', 'user.name', 'test'])
  git(root, ['config', 'user.email', 'test@example.com'])
  writeFileSync(join(root, 'release-please-config.json'), JSON.stringify({ 'last-release-sha': 'f'.repeat(40) }))
  writeFileSync(join(root, '.release-please-manifest.json'), '{}')
  git(root, ['add', '.'])
  git(root, ['commit', '-m', 'chore: snapshot'])
  const snapshot = git(root, ['rev-parse', 'HEAD'])
  writeFileSync(join(root, 'feature'), 'new')
  git(root, ['add', '.'])
  git(root, ['commit', '-m', 'feat: add feature'])
  return { root, snapshot }
}

const unused = () => assert.fail('the API is not written')

test('missing source history resolves the snapshot root', (context) => {
  const { root, snapshot } = repository(context)
  assert.equal(resolveBaseline(root, 'f'.repeat(40)), snapshot)
})

test('a present ancestor keeps the declared baseline', (context) => {
  const { root, snapshot } = repository(context)
  assert.equal(resolveBaseline(root, snapshot), snapshot)
})

test('an unrelated known commit fails', (context) => {
  const { root } = repository(context)
  const tree = git(root, ['rev-parse', 'HEAD^{tree}'])
  const unrelated = git(root, ['commit-tree', tree], 'unrelated\n')
  assert.throws(() => resolveBaseline(root, unrelated), /ancestor/)
})

test('a changed baseline persists to the default branch API', (context) => {
  const { root, snapshot } = repository(context)
  const calls = []
  const answers = [{ default_branch: 'main' }, { sha: 'blob-sha' }, { commit: { sha: 'new-sha' } }]
  prepare(root, { repository: 'kicksideai/example', persist: true, api: (...call) => (calls.push(call), answers.shift()) })
  const [path, body] = calls.at(-1)
  assert.equal(path, 'repos/kicksideai/example/contents/release-please-config.json')
  assert.equal(JSON.parse(Buffer.from(body.content, 'base64'))['last-release-sha'], snapshot)
  assert.equal(body.branch, 'main')
  assert.equal(body.sha, 'blob-sha')
})

test('a dry run never writes the API', (context) => {
  const { root } = repository(context)
  prepare(root, { api: unused })
})

test('an unchanged baseline never writes the API', (context) => {
  const { root, snapshot } = repository(context)
  writeFileSync(join(root, 'release-please-config.json'), JSON.stringify({ 'last-release-sha': snapshot }))
  prepare(root, { repository: 'kicksideai/example', persist: true, api: unused })
})

test('an unverified Hub version blocks production before API writes', (context) => {
  const { root } = repository(context)
  mkdirSync(join(root, '.github'))
  writeFileSync(join(root, '.github/release-blockers.json'), JSON.stringify(['memory: Hub version is unverified']))
  assert.throws(() => prepare(root, { repository: 'kicksideai/example', persist: true, api: unused }), /unverified/)
})
