// SPDX-License-Identifier: MIT
// Publish the initialized module after its Release Please PR is verified.
import { execFileSync } from 'node:child_process'
import { readFileSync, realpathSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { parseArgs } from 'node:util'

const ROOT = resolve(fileURLToPath(new URL('../..', import.meta.url)))
const readJson = (path) => JSON.parse(readFileSync(join(ROOT, path), 'utf8'))

export function releasedModule(path) {
  const { modules } = readJson('.github/modules.json')
  if (!Object.hasOwn(modules, path)) throw new Error('invalid released module path')
  return modules[path]
}

const initialization = () => readJson('.kickside-module.json')

export function validateIdentity(module, state) {
  const { identity } = state
  if (state.initialized !== true) throw new Error('initialize the template before publishing')
  if (typeof identity !== 'object' || identity === null || Array.isArray(identity)) {
    throw new Error('initialized template has no release identity')
  }
  for (const field of ['organization', 'module']) {
    if (identity[field] !== module[field]) throw new Error('release metadata does not match the initialized identity')
  }
}

export function publishCommand(module, version, dryRun, { state = initialization, env = process.env } = {}) {
  if (!/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/.test(version)) throw new Error('an explicit release version is required')
  if (!dryRun) {
    validateIdentity(module, state())
    if (!env.WIPPY_TOKEN) throw new Error('WIPPY_TOKEN is required for publication')
  }
  const command = ['wippy', 'publish', '--config', module.path, '--version', version,
    '--create', '--module-visibility', module.visibility, '--module-type', module.type]
  for (const entry of module.embed) command.push('--embed', entry)
  if (dryRun) command.push('--dry-run')
  return command
}

function publish(module, version, dryRun) {
  const run = ([command, ...args]) => execFileSync(command, args, { cwd: ROOT, stdio: 'inherit' })
  run(publishCommand(module, version, true))
  if (!dryRun) run(publishCommand(module, version, false))
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const { values, positionals } = parseArgs({ allowPositionals: true, options: {
    module: { type: 'string' }, version: { type: 'string' }, 'dry-run': { type: 'boolean', default: false },
  } })
  if (positionals.length !== 1 || positionals[0] !== 'publish' || values.module === undefined || values.version === undefined) {
    throw new Error('usage: delivery.mjs publish --module PATH --version VERSION [--dry-run]')
  }
  publish(releasedModule(values.module), values.version, values['dry-run'])
}
