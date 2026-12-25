# Execution Identity And Deadline Jobs

A component's durable work uses one selected principal and live permissions. The
owner of a deferred operation records an execution identity; the trusted worker
resolves it again at execution. A deleted, suspended, or unauthorized principal
cannot keep exercising an old grant. See `core/execution/src/execution_identity.lua`,
`core/component/src/persist/context_ops.lua`, and `core/jobs/src/jobs.lua` in the
KickSide release source.

## Select a principal

`kickside.execution:execution_identity` is the sole constructor and resolver.
A principal is `{ kind = "user" | "group" | "service", id = "..." }`. Its `id`
is a canonical ID without a colon or whitespace. When admitting durable work,
call `capture_workload()` to select the ambient caller, or
`capture_workload({ principal = { kind = "user", id = "..." }, component_id = id })`
to select a delegated principal and bind a component root. The platform derives
the authorizer, capture time, external link and admitted scope. Delegation
requires the authorizer's `security.actor.delegate` permission.

Interactive MCP requests authenticate the bearer. For work admitted from such
a request, the v3 workload identity records the admitted component scope.
Logout, expiry, deletion or a later edit to the setup key leaves existing work
under its recorded owner and scope. The worker checks the owner's current
access and any retained external link. A normal user session can admit work
without a setup key. Use `capture()` for request identities.

`to_row` and `from_row` own the SQL representation (`actor_id`, `actor_context`).
Projection cursors, workflow runs and automation drives resolve the identity
held by their owning domain record. Jobs carry the locator of that record.
A trusted deferred worker needs `kickside.execution.defer` on its owner entry.
The Users scope resolver checks the recorded principal and authorizer.

`_execution_identity` is a reserved component private-context key. An owner
changes it through the ADMIN-gated `SET_EXECUTION_IDENTITY` path: the component
service prepares a one-use identity token; its command carries that token.
Automation's `set_execution_identity` control coordinates this path. A regular
`SET_CONTEXT` or `PATCH_CONTEXT` cannot change it. Product execution roots
select ordinary User principals, including bot accounts for durable work. Grant
the bot’s resource access and the operator’s delegation separately. The
component owner cannot grant itself `may_act_as`.

For a framework-created component whose primary fold needs only its assigned
event range and module resources, use a component-owned projection worker.
[Declaring the fold and its permissions](03-threads-events-projections.md#fold-a-framework-created-components-primary-thread)

A synchronous tool or Block executes in its calling frame. It should check
component access in that frame and pass the selected identity to durable
work through the owner contract. Do not manufacture a scope or user actor in
application code.

## Schedule a durable job

`kickside.core.jobs:jobs` owns leased jobs and exact deadlines. The public
`enqueue` input requires `namespace`, `scope`, `key`, `owner_locator =
{kind, id}`, `job_type` (the worker entry ID), and an `immutable_payload`
table. Optional fields in `core/jobs/src/jobs.lua` include `scheduled_at`,
`slot`, `wake_key`, `parked`, `thread_id`, `trace_context`, `priority`, `max_attempts`, and
`concurrency_key`. For example, a domain owner can enqueue a single deadline:

```lua
local jobs = require("jobs") -- function entry imports jobs: kickside.core.jobs:jobs
local result, err = jobs.enqueue({
  namespace = "deals", scope = workspace_id, key = "sla:" .. deal_id,
  owner_locator = { kind = "component", id = workspace_id },
  job_type = "acme.deals.jobs:sla_worker",
  immutable_payload = { workspace_id = workspace_id, deal_id = deal_id },
  scheduled_at = deadline_rfc3339,
})
if err then return nil, err end
```

Declare the referenced worker in `acme.deals.jobs/_index.yaml` and give the
function a bounded `run(input)` method. The jobs service passes the immutable
payload as `input.payload` and the execution ceiling as the RFC3339 instant
`input.job.deadline`. Pass that deadline to blocking waits such as
[`await_projection`](03-threads-events-projections.md#read-your-write-and-wait-for-state).
A round supplies its earlier work deadline. Its worker
return follows the release
`core/jobs/test/src/generic_job_target.lua` pattern:

```yaml
- name: sla_worker
  kind: function.lua
  source: file://sla_worker.lua
  method: run
```

Its `run(input)` must perform the domain action from `input.payload`, return
`{ ok = true, record = { status = "completed" } }` only after that action
commits, and return `{ ok = false, job_error = "..." }` on failure. See the
executable `core/jobs/test/src/generic_job_target.lua` for the worker result
shape. Attach the domain action's required policies and grant
`kickside.execution.defer` to this exact worker entry.

The worker entry ID, owner locator, and worker's owner-held identity must be
valid for that job family; copying the example into a module without its worker and owner policy
will be refused. `enqueue` rejects `worker_ref`, `payload`, `job_identity`, and
`idempotency_key` as caller fields. The returned identity includes whether an
existing job was reused. `wake_tx(tx, wake_key)` participates in a transaction;
`wake_job(id, opts)` targets one job. `complete`, `complete_tx`, and `cancel`
close the lease lifecycle. A parked slot wakes from a transaction signal;
a sleeping slot wakes at its exact `scheduled_at`. No polling loop, periodic
schema wait, or test boot waiter belongs in a module.

A producer that commits a job and a thread fact together owns the SQL
transaction: call `jobs.enqueue_tx(tx, dbtype, params)` and the thread writer
on that transaction, then notify the job pool after commit. Public enqueue
rejects `thread_event`. Thread event declarations and output authorization
still apply. Automations, projections, and workflows
already own their job slots: application code calls their public contracts
instead of creating a competing scheduler.

## Settle job-backed records

Store the job ID returned by enqueue with the owner record. A one-shot job
ends in `done`, `dead`, or `cancelled`. A parked reusable slot stays
`pending`. Jobs sends the `kickside.jobs.lease_released` change hint after
settlement commits. The hint carries the job ID and owner locator.
When a caller uses `jobs.complete_tx`, it owns the commit and any
post-commit notification.

Register a function with `meta.type: kickside.retention.owner`. Core calls it
with the hint in `input.change` and also calls it on startup and at the
owner's reported deadline. Read committed state with
`jobs.get_job_statuses(ids)` or `jobs.get_job(id)` and settle the owner's
records idempotently. While records remain unresolved, return their earliest
next check as `deadline_ms` in UTC Unix milliseconds. When a write introduces
an earlier deadline, call `kickside.core.retention:notifier` after commit with
`{kind = "owner_eligibility_changed"}`. This lets the callback find work even
when a lease-release hint never arrives.

Jobs retention can remove a terminal job. The status map then omits its ID,
and `get_job` returns nil. If the owner has no durable result, settle the
missing job as a failure. Core invokes the callback outside Jobs'
transaction. Jobs runs no owner code during settlement.

## Awaited jobs and termination

A worker entry may declare `meta.job_class: awaited` when other jobs wait for
its completion, as Core's projection slot does. The policy
`kickside.core.jobs:policy.meta.worker.awaited_slots` reserves worker slots for
these job types in addition to the general pool, so waiting general jobs do not
occupy all workers needed to make progress.

An awaited job must not itself wait for another job: it would hold the slot that
job needs.

A worker entry that may hold its slot for minutes and that no job waits for
declares `meta.job_class: dedicated`. Dedicated jobs run in slots of their own, as
many as the configured general slots, and never in a general or reserved slot.
Ordinary jobs never use the dedicated slots, so neither side waits for the other.
The pool has these slots only while a dedicated job type is registered.

Termination fences settle only when the token-qualified execution child is no
longer live; supervisor disappearance alone does not prove termination. On a
hot upgrade the pool upgrades in place, retaining its PID, slots and assignments.
Busy slots finish under their original code and then exit for replacement; idle
slots are replaced immediately. The execution deadline bounds the drain. Completion,
failure, cancellation, and recovered termination settlement wake owner deletion;
a delete waiting on a lease resumes when that execution settles.

## Security checklist

- Declare runtime capabilities on the exact resources that require them.
  Component WRITE authorizes declared domain outputs. Background producers and
  returned projection appends use the persisted execution identity with live
  resolution; framework attestations declare `system_only: true`.
- Keep product endpoints on an authenticated router with module-owned access
  policies. The host supplies security-group, router, database, and server
  `ns.requirement` values. Module source declares no host-owned defaults.
- Check component access for each runtime component ID; a registry declaration
  grants no access to its instances. Keep secrets in runtime storage, never in
  public meta or events.
- A caller's synchronous success is distinct from asynchronous projection,
  automation, or workflow completion. Read committed status from the owner.
