// SPDX-License-Identifier: MIT
// Require a merged Release Please PR with successful CI before publication.
import { execFileSync } from 'node:child_process'

const repository = process.env.GITHUB_REPOSITORY
if (!repository) throw new Error('GITHUB_REPOSITORY is required')
const output = (command, args) => execFileSync(command, args, { encoding: 'utf8', stdio: ['inherit', 'pipe', 'inherit'] })
const sha = output('git', ['rev-parse', 'HEAD']).trim()
const gh = (path) => JSON.parse(output('gh', ['api', path]))

const releases = gh(`repos/${repository}/commits/${sha}/pulls`)
  .filter((pr) => pr.merged_at && pr.head.ref.startsWith('release-please--'))
if (releases.length !== 1) throw new Error('publication requires one merged Release Please PR at the release tag')
const [pr] = releases
const runs = gh(`repos/${repository}/actions/runs?head_sha=${pr.head.sha}&per_page=100`).workflow_runs
const ci = runs.filter((run) => run.path === '.github/workflows/ci.yml' && ['pull_request', 'workflow_dispatch'].includes(run.event))
if (!ci.length || ci.reduce((latest, run) => (run.id > latest.id ? run : latest)).conclusion !== 'success') {
  throw new Error('the release PR requires successful CI on its final commit')
}
console.log(`Release PR #${pr.number} has successful CI`)
