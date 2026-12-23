// SPDX-License-Identifier: MIT
// Resolve the baseline when a GitHub snapshot starts a new commit history.
import { execFileSync, spawnSync } from 'node:child_process'
import { existsSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { parseArgs } from 'node:util'

const git = (root, ...args) => execFileSync('git', ['-C', root, ...args], { encoding: 'utf8', stdio: ['inherit', 'pipe', 'inherit'] }).trim()

export function resolveBaseline(root, declared) {
  const present = spawnSync('git', ['-C', root, 'cat-file', '-e', `${declared}^{commit}`], { stdio: ['inherit', 'inherit', 'ignore'] })
  if (present.status === 0) {
    const ancestor = spawnSync('git', ['-C', root, 'merge-base', '--is-ancestor', declared, 'HEAD'], { stdio: 'inherit' })
    if (ancestor.status !== 0) throw new Error('declared release baseline is not an ancestor')
    return declared
  }
  const snapshot = git(root, 'rev-list', '--max-parents=0', '--first-parent', 'HEAD').split('\n').filter(Boolean)
  if (snapshot.length !== 1) throw new Error('snapshot history requires exactly one root commit')
  git(root, 'show', `${snapshot[0]}:.release-please-manifest.json`)
  return snapshot[0]
}

export function githubApi(path, body) {
  const args = ['api', path]
  if (body !== undefined) args.push('--method', 'PUT', '--input', '-')
  return JSON.parse(execFileSync('gh', args, {
    encoding: 'utf8', stdio: [body === undefined ? 'inherit' : 'pipe', 'pipe', 'inherit'],
    input: body === undefined ? undefined : JSON.stringify(body),
  }))
}

export function prepare(root, { repository, persist = false, api = githubApi } = {}) {
  const blockersFile = join(root, '.github/release-blockers.json')
  if (persist && existsSync(blockersFile)) {
    const blockers = JSON.parse(readFileSync(blockersFile, 'utf8'))
    if (blockers.length) throw new Error('unverified release baselines: ' + blockers.join('; '))
  }
  const path = join(root, 'release-please-config.json')
  const config = JSON.parse(readFileSync(path, 'utf8'))
  const declared = config['last-release-sha']
  const baseline = resolveBaseline(root, declared)
  config['last-release-sha'] = baseline
  const content = JSON.stringify(config, null, 2) + '\n'
  if (persist && baseline !== declared) {
    if (!repository) throw new Error('repository is required to persist the snapshot baseline')
    const branch = api(`repos/${repository}`).default_branch
    const remote = api(`repos/${repository}/contents/release-please-config.json?ref=${branch}`)
    api(`repos/${repository}/contents/release-please-config.json`, {
      message: 'chore(release): seed the snapshot release baseline',
      branch, sha: remote.sha,
      content: Buffer.from(content).toString('base64'),
    })
  }
  writeFileSync(path, content)
  console.log('Release baseline: ' + baseline)
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const { values } = parseArgs({ options: { persist: { type: 'boolean', default: false } } })
  prepare(resolve(fileURLToPath(new URL('../..', import.meta.url))), { repository: process.env.GITHUB_REPOSITORY, persist: values.persist })
}
