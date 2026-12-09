# Threads, Events, And Projections

A component's thread is addressed by the same runtime ID as the component.
The thread stores immutable events; a projection folds them into a read model.
A realtime notification tells a client to refetch committed state. See
`core/core/src/threads/contract`, `core/core/src/threads/contract/event_authorization.lua`,
and `core/core/src/projections` in the release source.

## Declare the event vocabulary

Each application event is a `registry.entry` whose `meta.type` is
`kickside.core.threads.event` and whose `schema` describes its body. The entry
namespace belongs to the component kind's module. A component kind's
`contract.binding` divides exact event IDs under `meta.events.input` and
`meta.events.output`:

```yaml
- name: workspace
  kind: contract.binding
  meta:
    class: deals
    title: Deals
    events:
      input:
        - { type: acme.deals.events:deal.created }
      output:
        - { type: acme.deals.events:deal.won }
  contracts:
    - contract: kickside.contract:component
      methods: { get_status: kickside.core.threads:thread_status }
```

A binding may set `meta.events.read: admin` to require component ADMIN for raw
thread event reads, external-event lookups, pullables, and Core projection body
reads and cursor listings. Reads use the current declaration of the thread's
stored component kind. Adding or removing the field applies to
existing threads of that kind as soon as the declaration changes. Thread metadata
stays readable at READ. Realtime updates for `admin` threads, unresolved component
links, and publishers without a matching source binding carry an invalidation.
Clients refetch through the authorized read APIs.
Omitting the field keeps READ, including for the generic `kickside.core:thread`
kind and kinds absent from the registry. Invalid values produce a declaration
error. The Threads contract requires WRITE
and ADMIN to register or reconfigure a caller-selected projection on an `admin`
thread. Pause and resume also require both grants. Each batch applies the live
event read policy to the cursor's run-as identity before loading input. The
built-in lifecycle reaper uses the system actor that owns its queue.
`observe_projection` requires component READ. `await_projection` rechecks
component READ when given an observation token. Before a post-commit callback
receives the fold's input, Core checks that its run-as identity can
still read the source and that its declarations and cursor generation still match.
A denied cursor becomes invalid with `thread_event_read_denied`. Once the identity
can read the source, re-register without `reset` to continue from the saved
position.

An authenticated component writer may append its stored kind's declared input
and output events. Component WRITE applies to owners, direct and group grantees,
and inherited grants; WRITE does not require READ. Outputs marked `system_only:
true` require the trusted framework maintenance path. Input events use the `user`
role and the caller's external identity. Ordinary callers cannot set `created_at`
or append reserved framework events. Every target in a batch is authorized before
insertion, and a denied target rolls back the batch. Plain Threads accept the
input events declared by their stored kind.

The HTTP message endpoint appends before reading back the committed message.
On an `admin` thread, a WRITE grantee without ADMIN receives a committed,
nonretryable HTTP 403 if the append succeeded and readback was denied. The
message is already stored.

`kickside.core:threads` is the public contract. `emit` ensures the thread at
the component ID and appends its event; `append_event` and `append_events`
accept explicit thread IDs and can batch multiple writes atomically. Use the
current actor and scope of the caller. The `impl_id` selects the component
kind's retention and projection declarations on first touch. For restricted
threads, Core uses the attached component's kind for these declarations. Event `body` is
JSON encoded by the writer. `trace_context` carries `trace_id`, `run_id`,
`caused_by_event_id`, and `correlation_key` for downstream work. An external
identity contains `external_source`, `external_id`, and optional
`external_version` for deduplication. The writer owns sequence allocation,
deduplication, access checks, and post-commit wakeup.

## Subject streams and optimistic concurrency

An event may carry `subject`, a non-empty string of at most 256 bytes with no
control characters. Each inserted event receives that subject's next
`subject_version`, starting at 1. Multiple events for the same subject advance
in input order. Events and append results include both fields. A separate
stream-head row preserves the version when retention prunes events; thread
deletion removes it.

Read `threads:find({ thread_id = id, subject = "settings" })` to obtain
`subject_version` without scanning events. The result is the readable thread
with `subject` and `subject_version`; an absent subject has version 0. The
existing thread access check applies.

```lua
local saved, err = threads:append_events({
    thread_id = id,
    expect = { subjects = { { subject = "settings", version = current_version } } },
    events = { { type = "acme.settings.events:saved", subject = "settings", body = values } },
})
if err then return nil, err end
```

Each write accepts `expect = { subjects = { { subject = S, version = N } } }`,
`expect = { head = H }`, or both checks in the same object. `subjects` accepts
1–65 entries. The legacy `subject` and `version` fields, with optional `also`,
remain valid when `subjects` is absent.
Each subject in the expectation must be distinct, use 1–256 UTF-8 bytes, and
contain no ASCII control characters. Versions and heads are
non-negative integers. Version 0 requires an absent subject. `head` is the
thread's `event_count`.

Under the thread lock, Threads checks the head first and reads all guarded
subject versions together. It checks subjects in array order and reports the
first mismatch. Different subjects
can advance independently. A stale head returns CONFLICT with
`{ reason = "head_mismatch", head, expected_head }`; a stale subject returns
CONFLICT with `{ reason = "version_mismatch", subject, version, expected }`
for callers with event-read access. Here `version` is the current version.
Malformed expectations return INVALID. A conflict in any entry of
`append_events({ writes = { ... } })` rolls back every write and stream version.
Put `thread_id`, `events`, and `expect` inside each entry in `writes`. Writes to
the same thread run in input order. For `append_event`, put `expect` beside `event`.

An exact retry whose every event matches an existing ID or external identity
returns duplicates even after the head or subject version advances. Callers
with event-read access receive the stored receipt. Other callers receive a
duplicate indicator without the event ID, sequence, subject or version. A
sequence-only match with `expect` returns CONFLICT. Explicit event IDs are
deduplicated within the addressed thread, and an ID used by another thread
produces a collision.

## Read your write and wait for state

A command returns the append token when the next request needs read-your-write
coverage. This command handler receives an open Threads contract and a product
command whose event type is declared on the thread's kind.

```lua
local function command(threads, request)
    local write, err = threads:append_event({thread_id = request.thread_id, event = request.event})
    if err then return nil, err end
    return {id = request.item_id, command_id = request.command_id, token = write.token, duplicate = write.inserted == 0}, nil
end
return {command = command}
```

The read waits before it opens the product's authorized data snapshot.
`read_snapshot` opens that snapshot. If the command returned no token,
`read_receipt` reads the authorized product receipt by command ID and returns
the result recorded for that command. If the receipt is still pending,
`read_receipt` returns the product's retryable pending error.

```lua
local function read(threads, request, read_snapshot, read_receipt, pending)
    if not request.token then
        return read_receipt(request.thread_id, request.command_id)
    end
    local result, err = threads:await_projection({
        thread_id = request.thread_id, kind = "items", projection_key = "default",
        cursor_key = "default", token = request.token, deadline = request.deadline,
    })
    if err then return nil, err end
    if not result.covered then return nil, pending() end
    return read_snapshot(request.thread_id, request.item_id)
end
return {read = read}
```

The address is `thread_id`, `kind`, `projection_key`, and `cursor_key`.
Both keys default to `"default"`. A write token requires `kind`. An observation
token supplies its sealed address, so the wait can omit `kind` and both keys.
`deadline` is an optional absolute RFC3339 instant such as
`2026-12-05T18:30:00Z`. Core caps the wait at 30 seconds and at token expiry.
A cursor that already covers the token answers immediately.

A successful append returns `token` for one batch or `writes[].token` for each
write in a multi-write request. The token covers the highest sequence inserted
by its write and expires after 24 hours. An append that inserts into a hole at
or below the thread's prior head cannot confirm coverage and returns no token.
A duplicate-only append returns no token. Return the command's recorded
receipt on replay, with its original token if the product retains one. A
successful append can also return without a token if sealing fails. A
failed append expectation returns `CONFLICT` with `details.token` for the
committed head. For a keyed command, fold the receipt and subject version
together, guard the append with `expect.subjects`, and await the conflict
token before rereading the receipt. Guard a subject the model has never
folded with `expect.head` from the same snapshot.

To wait for a state, call `observe_projection({thread_id, kind, projection_key,
cursor_key})` → `{token}` before the authorized read. Return immediately if the
state matches. Otherwise call `await_projection` with the observation token and
repeat from observe under the original deadline. Coverage means the committed
cursor advanced, including when the projection filters out an event.
Observation tokens expire within 15 minutes and require live component READ.

For a multi-step plugin read, observe each participating projection before
its first read and verify each observation token after the final step. Use
an RFC3339 deadline of the current instant for verification. Either value of
`covered` confirms the cursor identity and generation. On `cursor_changed`,
discard that read and retry with new observations.

- `INVALID` means the request, token, or its binding cannot be used. Correct
  invalid inputs. For an expired or stale observation, observe again if you
  still have access. For an unusable write token, recover through the command
  receipt or make an authorized read under the product's freshness rules.
- `PERMISSION_DENIED` means observation access is unavailable. Stop the watch.
- `NOT_FOUND` from observe means the authorized thread has no cursor at that
  address. Check the installed projection declaration.
- Retryable `CONFLICT` with `details.reason = "cursor_changed"` means the
  observation's cursor reset or was replaced. Reobserve and repeat the read.
  `"cursor_inactive"` means a caller with READ sees an inactive cursor. Retry
  when the projection is active.
- `UNAVAILABLE` means the caller or runtime cannot complete the wait. Retry
  within the original deadline. Propagate other runtime errors to the caller.

The token is a bearer capability at the contract boundary. Members, tools,
agents, and API clients can use it to ask about the coverage it grants.
Continue checking access to the product's records. Core seals and opens
tokens with a dedicated key stored in the shared Core database. Co-installed
code with direct SQL access already has access to the underlying data. The
key stays within Core and is never returned or logged.

Use the Threads contract for these waits. Core owns the waiter broker and
resolves token coverage through the contract. Keep tokens out of realtime
notifications. Do not poll, replay raw events for freshness, read Core's
cursor tables, or add class grants for token coverage.

## Declare a projection worker

The normal author path is the kind's `meta.projections`:

```yaml
projections:
  - kind: acme.deals:read_model
    worker_ref: "func://acme.deals.projection:worker"
    input_mode: prefetch_events
```

Use `func://` with a `function.lua` entry for a bounded fold, such as CRM's
transactional read model. Use `proc://` with a supervised `process.lua` entry
for work such as KB10 source materialization. Both declare
`meta.type: projection.worker`. Core owns the execution frame for both.
A worker that needs a native capability can declare `security.policies` entries
marked `meta.service_only: true` with no groups. Keep each policy scoped to
the operation and resources the worker uses. [CRM fold](https://github.com/kicksideai/crm/blob/crm-v0.6.14/src/persist/projection.lua) · [KB10 source process](https://github.com/kicksideai/providers/blob/kb10-v0.2.39/kb10/src/injection/_index.yaml)

Use `register_projection` when worker selection, configuration or lifetime
depends on a particular instance. Work uses it when a board enables a plugin.
The call takes projection and cursor keys, start position, config, event filters
and optional paired `debounce_idle_ms` and `debounce_max_ms`. On a user-owned
primary thread, the Threads contract loads the component's protected execution
identity. The HTTP projection registration endpoint captures the authenticated
requester's identity for the component. Core checks the selected identity's
current access before delivering a batch.
Access to the source stream and authorization for returned appends are separate
checks. [Work plugin registration](https://github.com/kicksideai/components/blob/work-v0.1.24/work/src/extensions/plugin_projections.lua)

In `prefetch_events` mode, `run(input)` receives `thread_id`, `cursor`,
`projection`, `events`, `trace_context`, and `range = { from_seq, to_seq,
target_seq, processed_count }`. Each event has a sequence, type, decoded body,
role, timestamp, external identity, and trace. Events on a subject also carry
`subject` and `subject_version`. Return `{ body = next_fold,
last_seq = input.range.to_seq }` only after read-model writes commit. Make SQL
writes idempotent by thread and sequence or stable domain keys; a leased batch
may run again. Check source gaps against retention before advancing. A worker
must release every DB connection or transaction before it returns or calls a
child process; SQLite's single pooled connection otherwise deadlocks.
`cursor_only` workers read their own page. The worker can return a `patch`,
but a returned `meta` field does not update component public metadata.

For UI badges and status, Channel's responder calls `component.set_meta` on
its component. Inbox publishes summary counts from a declared post-commit
callback through its scoped publisher. Each effect uses the authority required
by its destination. [Channel responder](https://github.com/kicksideai/kickside/blob/channel-v0.2.15/platform/channel/src/responder/responder_projection.lua) · [Inbox fold and callback](https://github.com/kicksideai/kickside/blob/inbox-v0.1.79/platform/inbox/src/persist/_index.yaml)

Use `get_projection_cursor` when a caller needs the projection and cursor
records or a pending event count. It applies the thread's event-read policy.
Pass an append write token to `await_projection` for read-your-write coverage.
To cover a sampled thread head, call `observe_projection` with
`through = "head"`, then pass its token and thread ID to `await_projection`.
Later appends leave the target fixed. Check `covered` before reading. To verify a multi-step read,
await the same token again with a deadline of now and discard the read on
`cursor_changed`.

### Fold a framework-created component's primary thread

For a component created by your module without a stored user execution
identity, declare the fold in the kind's `meta.projections` with
`input_mode: prefetch_events`. Mark its function worker as private and
component-owned.

```yaml
kind: function.lua
meta:
  type: projection.worker
  private: true
  component_owned: true
```

The kind, worker and worker policies must belong to the same installed module.
Core validates the framework-created component's declaration when it attaches
the primary projection. On dispatch it matches the thread, projection and cursor
keys, worker, event filter, configuration and debounce settings. It delivers
the assigned range under an isolated actor with an empty caller scope. Give
the worker a service-only policy for any SQL resource or owner function it
uses. For example, a fold can update its own tables and return `body` and
`last_seq`. Access to another component, publishing an event or contacting
an external service requires its own authorized path.

This mode supports function workers that return a fold without returned
event appends or a `post_commit_ref`. If the same kind also has user-owned
instances, Core checks the marked worker against the same installed declaration
and uses the stored execution identity and its current credential restrictions
for access to the source.

## Reads, retention, and realtime

Read endpoints query committed read-model tables. They do not run the
projection synchronously or poll for projection advancement. If an action needs
immediate acknowledgment, answer with the appended event or admitted run ID and let the
client observe eventual read-model state. A `component.<id>` realtime topic
wakes subscribed clients; the client refetches the authoritative endpoint and
disposes its subscription on unmount. Retention never prunes past the lowest
retention pin or projection cursor, so every cursor and event Automation drive
can drain; `retention.event_days` sets the age cutoff. See [Automations And Dataflows](21-automations-and-dataflows.md),
[Execution Identity And Deadline Jobs](20-execution-identity-and-jobs.md), and
the [Deals CRM](22-deals-crm.md) walkthrough.
