<!-- SPDX-License-Identifier: MIT -->
# Acme Starter

Plugin module (`acme/starter`) that provides a durable writable log sink, a workflow Block, an authenticated status HTTP endpoint, and an embedded web component page.

## Capabilities

- **Writable Sink (`acme.starter:log_sink`)**: implements `kickside.data:writable` with durable idempotency and conflict detection over SQLite and PostgreSQL.
- **Workflow Block (`acme.starter.blocks:block.write_log`)**: persists a log entry through the shared repository and returns the entry ID and total count.
- **Status API (`GET /starter/status`)**: returns the module identity and persisted entry count behind the authenticated host API router.
- **Web Component (`acme-starter`)**: renders the status view inside the KickSide shell and refreshes on `acme.starter.changed` realtime notifications.

## Requirements

- `acme.starter:target_db` (`db.sql`): database resource for migrations and log entry rows.
- `acme.starter:api_router` (`http.router`): authenticated host API router.
- `acme.starter:ui_server` (`http.service`): host HTTP server mounting the static web component bundle.
- `acme.starter.security:user_security_scope` (`security.scope`): security group receiving the module access policies (defaults to `kickside.security.groups:members`).
