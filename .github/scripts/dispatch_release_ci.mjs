// SPDX-License-Identifier: MIT
// Dispatch CI for Release Please proposals created with the workflow token.
import { execFileSync } from 'node:child_process'
import { realpathSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

function gh(path, body) {
  const args = ['api', path]
  if (body !== undefined) args.push('--method', 'POST', '--input', '-')
  const output = execFileSync('gh', args, {
    encoding: 'utf8', stdio: [body === undefined ? 'inherit' : 'pipe', 'pipe', 'inherit'],
    input: body === undefined ? undefined : JSON.stringify(body),
  })
  return output ? JSON.parse(output) : null
}

export function dispatch(proposals, repository, request = gh) {
  for (const proposed of proposals) {
    const pr = request(`repos/${repository}/pulls/${proposed.number}`)
    const branch = pr.head.ref
    if (!branch.startsWith('release-please--')) throw new Error('unexpected release PR branch')
    request(`repos/${repository}/actions/workflows/ci.yml/dispatches`, { ref: branch })
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const { GITHUB_REPOSITORY: repository, RELEASE_PRS: proposals } = process.env
  if (!repository) throw new Error('GITHUB_REPOSITORY is required')
  dispatch(JSON.parse(proposals || '[]'), repository)
}
