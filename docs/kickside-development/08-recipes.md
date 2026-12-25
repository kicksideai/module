# Recipes

Use these as starting paths. They intentionally reuse the canonical primitives
instead of creating feature-specific frameworks.

## New Component Kind

1. Pick the owning module.
2. Add a `contract.binding` implementing `kickside.contract:component`.
3. Define public meta fields and private context fields.
4. Register through `kickside.component`.
5. Add access checks through component service.
6. Add `kickside.contract:deletable` if private data exists.
7. Add a component-state projection if meta derives from events.
8. Add a web component and `ui.nav_item` only if it needs a page.
9. Add tests for create/read/update/delete/access/meta.

## New Provider Connection

1. Create a provider module under `providers`.
2. Implement `kickside.connection:connection`.
3. Implement `kickside.connection:reply_provider` if it can send replies.
4. Put credentials in connection private context or OAuth storage.
5. Normalize discovered resources.
6. Register provider UI as `view.component` when needed.
7. Add `agent.trait` registry entries and `function.lua` tools with schemas.
8. Test create, validate, discover, reply, and delete.

## New KB Engine

1. Implement `kickside.knowledge:kb_store_lifecycle`.
2. Declare source-materialization projections (`projections` + `worker_ref` in the engine descriptor) if source ingestion is supported.
3. Add one `kickside.kb_engine` registry entry.
4. Declare default config and UI ids.
5. Keep engine SQL inside the provider module.
6. Let knowledge control plane create/list/delete KB components.
7. Let source thread projection materialize documents/summaries/chunks/images.
8. Test store create, materialization, browse/search, delete, and access through
   the knowledge API.

## Upload-To-KB Workflow

1. User uploads through uploads.
2. Upload processor writes artifacts.
3. KB ingest API writes a durable ingest request event.
4. Source materializer resolves upload content through uploads contract/token.
5. Engine materializer writes source nodes.
6. Digest/enrichment writes durable facts or engine graph state.
7. KB component-state owner updates public meta.
8. Frontend receives component meta and reloads detail data if needed.

## Human Approval Flow

1. Compose `kickside.inbox:block.review` in a Flow.
2. Configure the prompt and decision input for the Flow runner.
3. Let Blocks/Dataflow commit the durable park and arm the Inbox item.
4. Submit the decision through Inbox’s action interface.
5. Resume using the Flow ID and native signal ID under its saved executor.
6. Inspect the resumed Flow’s terminal state separately from decision acceptance.
7. Test a nested wait across restart and denied reviewer or executor access.

## Event-Driven Automation

1. Automation type declares an out/source or in/sink port.
2. Install creates a component and stores private state.
3. The main drive pulls the selected event or collection port.
4. The round preserves trace context and committed cursor.
5. The round resolves the stored execution identity.
6. Sink receives a contract call or thread event.
7. Public status/counts are written through component meta.

## Module-Owned Product Page

1. Build a Wippy web component.
2. Serve it from the module with `http.static`.
3. Declare `view.component` with `tag_name`, `base_path`, and `entry_point`.
4. Declare `ui.nav_item` with `render: component`.
5. Use `route` attribute for deep links.
6. Emit `navigate` events.
7. Use the host proxy API for HTTP and realtime.

## Agent Tool

1. Add `function.lua` with `meta.type = tool`.
2. Declare input/output schemas.
3. Call service/contract layer under ambient actor.
4. Preserve trace/identity if enqueueing deferred work.
5. Add tool metadata for display and LLM use.
6. Add tests with a non-admin actor when access matters.

## Tool That Asks First

1. Decide whether the tool destroys, sends outward, changes access, spends or
   runs code. If not, leave it untagged.
2. Add `approval` to its `meta`:

   ```yaml
   approval:
     required: true
     summary: "Remove {member} from {workspace}"
     note: "They lose access at once."
   ```

3. For an action tool, list only the critical values of its enum argument:
   `when: { action: [delete_view] }`, with `summary` as a map per listed value.
4. Read the sentence as the person will: short, concrete, no ids.
5. Test the declaration: a listed action asks, an unlisted one runs, and a
   secret argument never appears in the sentence.

## Scheduled Action

1. The Automation kind declares a timer drive and cadence.
2. The shared round slot sleeps to the exact deadline.
3. The owner resolves its stored execution identity at the boundary.
4. The action writes durable events or component public meta through canonical owners.
5. Deleting the Automation tears down the drive.

## Dashboard Powered By A Scheduled Workflow

Power dashboards from any module or tool without writing custom host Lua or raw cross-module SQL:

1. Create and publish a Workflow (`kickside/workflows`) whose steps call the canonical tools or Blocks of the source modules (for example AQA, Work, CRM, GitHub, or HubSpot) and assemble a typed Finish `output_schema`.
   - Return a single array/object at Finish to expose `workflow:<workflow_id>`, or return named top-level array/object fields (such as `{ summary, by_area, recent_runs }`) so one Workflow exposes multiple datasets (`workflow:<workflow_id>.summary`, `workflow:<workflow_id>.by_area`, `workflow:<workflow_id>.recent_runs`).
2. Attach a recurring or event-driven Automation (`kickside/automation` targeting `kickside.workflows:run_sink`) so the Workflow refreshes on your desired cadence.
3. Activate `kickside.dashboards.agent:dashboards_mcp` (provided by `kickside/dashboards`, not the `kickside/dashboard` workspace start page).
4. Discover the Workflow's readable targets through `kickside.data:readable` (`kickside.workflows.data:readable`) and bind KPI tiles, charts, and tables directly to those targets. Every viewer's access is enforced by the Workflow component's `READ` ACL.
