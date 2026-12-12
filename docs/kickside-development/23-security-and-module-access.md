# Security and module access

Module access lets an administrator decide which groups can discover and use a
module. Declare it when signed-in people need the module's pages, APIs, tools,
or runtime contracts. Keep module access separate from record access and from
authority to administer the module.

## Policies decide capabilities

One rule covers every module:

**A security policy is the only thing that decides whether a person may use a
module capability.** Creating a board, editing a template library, running a
tool, calling an endpoint and administering the module are capabilities. Each
is a policy the module publishes. An administrator gives it to people by
composing it into a role in Security.

Three mechanisms exist. Each has one job:

- **Security policy.** Decides whether a person may use a capability of the
  module. The module publishes it; an administrator composes it into roles.
- **Scope requirement (`*_security_scope`).** Decides nothing by itself. It
  attaches the module's policies to an existing group at install so an
  administrator need not edit roles after every install. It is resolved by
  convention at install; the default is the platform Members scope.
- **Component access (READ, WRITE, DELETE, ADMIN on one component).** Decides
  which individual boards, catalogs, libraries or records a person can reach.
  The owner of that component sets it by sharing.

Read the list as two questions asked in order. May this person use the
capability at all? The policy answers. May this person touch this particular
component? Its access list answers. A person without the policy gains nothing
from a shared component. A person with the policy sees only the components
shared with them.

What follows from the rule:

- A person who holds the policy can perform the capability. Nothing else in the
  module may refuse them: no second list of groups, no install parameter, no
  comparison of the caller's groups or id with a configured value.
- A module never asks the host for a group id, a user id or a grant entry. The
  only security value a module requires from a host is a scope for its
  `*_security_scope` requirement, typed `meta.value_kind: security.scope`, with
  a platform default. A requirement of `value_type: object` that carries
  `{subject_id, subject_type, access_mask}` is a defect.
- A module does not need groups created for it. It publishes policies; the
  installation owns its groups and roles.
- Component access is never used to express a module-level capability. If
  "who may do X in this module" is answered by an access list on a component
  the module created for itself, the design is wrong: publish a policy for X.
- Internal state is not a component (see
  [Component Development](01-component-development.md)). State that no person
  opens or shares has no access list, so it can never become a second gate.

Before adding a component, a requirement or a grant for access reasons, answer
these in order and stop at the first "yes":

1. Is this a capability of the module? Publish a policy. Done.
2. Should a group get that policy at install without role editing? Target the
   policy from the module's scope requirement. Done.
3. Is this a thing a person owns and shares? It is a component; its owner
   shares it. The module declares no grant for it.
4. Is this internal state? Keep it in the module's tables. It has no access.

## What to declare

Declare one public `security.policy` for the member capability. Give it a stable
registry id, an empty `groups` list, and the metadata that lets Security list it
as a selectable module capability:

```yaml
version: "1.0"
namespace: acme.orders.security
entries:
  - name: module_access
    kind: security.policy
    meta:
      title: Orders
      surface: acme.orders
      intent: module_access
      includes:
        - acme.orders.security:module_runtime
        - acme.orders.security:member_endpoints
    groups: []
    policy:
      resources:
        - acme.orders:*
        - acme.orders.api:*
      actions: [registry.get, registry.find]
      effect: allow

  - name: module_runtime
    kind: security.policy
    meta: {private: true}
    groups: []
    policy:
      resources:
        - acme.orders:*
        - acme.orders.api:*
      actions:
        - contract.get
        - contract.open
        - contract.call
        - contract.implementations
        - contract.security
        - funcs.call
        - funcs.security
      effect: allow

  - name: member_endpoints
    kind: security.policy
    meta: {private: true}
    groups: []
    policy:
      resources:
        - acme.orders.api:list_orders.endpoint
        - acme.orders.api:create_order.endpoint
      actions: access
      effect: allow
```

The public policy is the administrator-facing bundle. Its private included
policies keep registry discovery, runtime calls, and endpoint access explicit.
Grant only the module's resources and actions. Add each endpoint id that members
may call; an endpoint's name, route, or UI placement does not grant access.

Give optional capabilities their own public policies. For example, an Orders
module can expose an **Orders tools** policy with `intent: tool_access` rather
than making tools part of ordinary member access. Likewise, management actions
belong in a separate policy so an administrator can assign them without giving
them to every member.

## Connect the policy to member groups

The platform Member role uses the scope
`kickside.security.groups:members`. A normal module declares its member-scope
requirement with the canonical platform default and a declared value kind:

```yaml
  - name: user_security_scope
    kind: ns.requirement
    default: kickside.security.groups:members
    meta:
      value_kind: security.scope
      description: Application group with member access to this module.
    targets:
      - entry: acme.orders.security:module_access
        path: .groups +=
      - entry: acme.orders.security:module_runtime
        path: .groups +=
      - entry: acme.orders.security:member_endpoints
        path: .groups +=
```

The requirement places its resolved group on every policy that makes up the
capability. Retain published requirement ids and targets when adding a policy,
then append the new policy target. This lets an installation updated from an
earlier release retain its existing binding.

The default above selects the platform Member scope. Other host requirements
declare their `meta.value_kind` and receive their
resource from the host binding; module source does not set an `app:*` default.
See [Settings And Environment](16-conventions.md#settings-and-environment) for
that pattern.

Some modules contribute member HTTP endpoints through the shared Contract
composition. Such a policy declares
`meta.member_scope: kickside.contract.http:user_security_scope`; Contract's
group-composition declaration selects those contributors. Use this only when
the module follows that shared endpoint interface. Otherwise, use the module's
own member-scope requirement as in the example.

## How access is evaluated

An application composes its selected module policies into roles. KickSide ships
two default roles: Administrator and Member. Member uses the platform scope
`kickside.security.groups:members`; the application adds its core capabilities
to that role. Signed-in shell and own-profile access is supplied during
authentication, without a separate User role or stored membership. Administrators
assign roles to users; a user's effective scope combines the policies from all of
their groups. A deny takes precedence over an allow.

The same scope controls registry discovery, navigation, pages, views, contract
calls, and MCP tools. A navigation or page contribution can declare an `access`
resource so discovery follows the policy that protects its surface. Do not use
the presence of a navigation item as an authorization check.

Module access and component access are separate grants. A member policy may
allow use of the Orders module while a component record ACL still denies access
to another person's Order data. Check the component's access for every record
or component id the operation uses.

For durable work, capture a selected execution identity through the execution
contract and let it resolve live authority when the work runs. A module policy
does not let code construct an actor or scope. See
[Execution Identity And Deadline Jobs](20-execution-identity-and-jobs.md).

A write token authorizes a projection coverage check for its thread. Reads of
product data still need their own component and record access checks.
Observation tokens additionally require live component READ throughout the
wait. See [thread freshness](03-threads-events-projections.md#read-your-write-and-wait-for-state).

## HTTP endpoints and public callbacks

Attach member endpoints to the host's authenticated router requirement. That
router runs authentication and `endpoint_firewall`; the firewall evaluates
`access` against the endpoint registry id. The endpoint policy must therefore
list the exact `*.endpoint` ids that the intended group can call.

Keep a public callback on an intentional public router. It does not inherit
member access and must verify its provider signature or token before taking an
action. A callback must not treat a request field as a user identity or security
scope. See [Connections And Integrations](04-connections-and-integrations.md).

## Author checklist

- Declare one stable, public `module_access` policy with `title`, `surface`,
  and `intent: module_access`.
- Put only owned registry, runtime, endpoint, page, and tool resources in the
  policy or its private included policies.
- List every member endpoint explicitly with the `access` action.
- Give optional and administrative capabilities separate public policies.
- Make the policy the only gate for each capability: a person composed into a
  new role with that policy can perform it, with no install-time group, grant
  parameter or module-created component access list in the way.
- Require no group, user or grant entry from the host; the only security
  requirement is a `security.scope` with a platform default.
- Keep internal state in the module's tables, never in a component.
- Declare `user_security_scope` with `meta.value_kind: security.scope` and the
  platform Members default; preserve existing requirement ids and targets.
- Bind host-owned routers, databases, process hosts, and other host resources
  through requirements without an `app:*` default.
- Test the policy with an allowed member and a user outside the selected group,
  including endpoint access, discovery, and the component ACL boundary.
- Test each administrative capability with a user in a second group that
  holds only that policy; the capability must succeed.

See [Conventions](16-conventions.md) for requirements, HTTP declarations, and
component access patterns, and [Discovery, Addressing, And Context](19-discovery-addressing-and-context.md)
for registry and context authorization.
