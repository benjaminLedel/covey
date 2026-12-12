# FR-004 — Access per agent: who sees, who gives work, who owns

Status: **Accepted** · As of: 2026-12-12 · Implemented: see *Implementation* at the end; the settled rules are in [`spec/09`](../spec/09-enterprise-model.md#access-per-agent)

> Feature requests are proposals, not yet settled spec. If a request is accepted,
> its content moves into the responsible `spec/` document and this document is
> set to *accepted* / *rejected*.

## In short

Today a role in covey answers one question: *what may this seat do in the
organisation?* It never asks *with which agent?* Everyone sees every agent.
Everyone who may give work (`org_admin`, `agent_owner`) may give it to every
agent, change every agent's configuration and decide every agent's approvals.
Nobody can have an agent that is theirs alone.

This request adds the second question. Every agent gets an **access level per
person**: *none*, *view*, *work* or *own*. The level comes from three sources:
ownership, a **visibility** setting on the agent (`private`, `department`,
`org`), and explicit **grants** to people or departments. Organisation roles
keep the powers that cut across all agents (kill switch, guard rails, cost,
audit). They lose the implicit right to *work with* and *change* every agent.

On top of that, a new base role **`member`** lets ordinary employees use the
agents they are given, and, if the organisation allows it, have **private
agents** of their own.

## Motivation

What people run into today:

- **Everyone sees everything.** `GET /api/v1/agents`, the org chart, the
  running list, the inbox list of approvals, the cost pages and the live event
  stream (`GET /api/v1/events`) are `anyRole`. A sales agent's backlog is
  visible to the whole organisation, and so is its recording.
- **Everyone who can do anything can trigger everything.** 44 agent routes are
  `agentScoped(manage, …)`, and `manage` is a list of roles, not a relation to
  the agent. An `agent_owner` in support can wake the finance agent, give it a
  task, change its playbook and its secrets, and decide its approvals
  (`POST /approvals/{id}/decide` is `manage + security`, for any agent).
- **There is no ordinary user.** The five roles are all administrative or
  supervisory. A person who should only *use* two agents has to be made
  `agent_owner`, and that makes them co-owner of all of them.
- **There are no private agents.** `agents.owner_id` exists, but it only sorts
  the inbox and the improvements list (`inbox.go`, `improvements.go`). It
  grants nothing and hides nothing.
- **The only narrowing is chat reach** (`chat.Reach`: `org` or `department`,
  #440). It covers writing to an agent in a direct conversation, and nothing
  else: not the task routes, not wake, not approvals, not visibility.

The org chart and the departments already describe who belongs to which part
of the company. Access should follow that structure, instead of a second one
that nobody maintains.

## The model

### Two axes instead of one

| Axis | Question | Where it lives | Examples |
|---|---|---|---|
| **Org role** (exists) | What may this seat do across the organisation? | `humans.role` | Kill switch, guard rails, members, budgets, audit export |
| **Agent access** (new) | What may this seat do with *this* agent? | derived per (seat, agent) | See it, give it work, change it |

An org role can *imply* a minimum agent access (see below). It no longer
replaces it.

### Four access levels

| Level | May |
|---|---|
| **none** | Nothing. The agent does not exist for this seat: 404, not in any list, not in the org chart, not in search, no events. |
| **view** | See the agent, its profile, backlog, results and wiki. Read the conversations they are a member of. No recording (see *Sensitive reads*). |
| **work** | Everything in *view*, plus give work: create tasks, wake, write in a direct conversation, answer its questions, decide approvals of its *work* gates, add it to a group. |
| **own** | Everything in *work*, plus change it: configuration, playbook, skills, target systems, agent-scoped secrets, budget, stages, visibility and grants. Hire, pause, delete. Read the recording. |

Levels are ordered. A route asks for a minimum level, never for a list of
roles.

### Where a level comes from

A seat's level for an agent is the **highest** of:

1. **Ownership.** `agents.owner_id` → *own*. Co-owners are grants with level
   *own*.
2. **Supervision.** `agents.supervisor_id` → *work*. The supervisor is who the
   agent escalates to, so they must be able to answer.
3. **Visibility** of the agent:
   - `private`: nothing beyond 1 and 2.
   - `department`: members of the agent's department, and those who lead it,
     get the department's level (default *work*).
   - `org`: every seat of the organisation gets the org level (default *view*).
4. **Grants.** Rows in `agent_grants`: to a person, a department (optionally
   including sub-departments), or the whole organisation, each with a level.
5. **Org role floor** (see next section).

Visibility is the common case in one switch. Grants are the exception, the way
a document is shared with one more person.

### What the org roles keep

| Role | Floor on every agent | Keeps across the organisation |
|---|---|---|
| `org_admin` | *view* on `department`/`org` agents; **metadata only** on `private` ones (name, owner, state, cost) | Members and roles, creating agents, kill switch for one agent or all, transferring ownership |
| `security` | metadata on all | Guard rails, egress, approvals of guard-rail gates, the audit trail, *break glass* (below) |
| `auditor` | metadata on all | Audit trail and export, *break glass* (below) |
| `controlling` | metadata on all | Cost and budgets of every agent, private ones included (attributed to the owner) |
| `agent_owner` | none | May create agents and hire them for the organisation |
| **`member`** (new) | none | May use what they are given; may create private agents if the organisation allows it |

*Metadata only* is a level between *none* and *view*: the agent appears in
admin lists, costs and the kill switch, without backlog, conversations, wiki or
results. An organisation that runs private agents still needs to know what they
cost and be able to stop them.

`agent_owner` becomes what the name says: someone who may *own* agents. The
seat no longer grants work on every agent.

### Private agents

A private agent is an agent with `visibility = private`. Usually it is
created by a `member` for their own work: a personal assistant, an inbox
helper, a research agent.

- **Who may create them** is an organisation setting: `nobody` (default for
  existing organisations), `agent_owner+`, or `every member`.
- **Limits per person:** maximum number of private agents and a monthly budget
  per person, both set by `controlling`/`org_admin`. Hiring a private agent
  that would exceed them is refused with the limit named.
- **The People department still writes the draft.** Hiring a private agent
  needs no second person, as long as it stays within the limits and uses only
  what the person may use (next point).
- **Secrets are the real boundary.** A private agent must not become a way to
  use the organisation's GitLab token for oneself. Organisation-wide secrets
  and target-system activations therefore get a **usable-by** scope: `all
  agents` (today's behaviour), `agents of department X`, or `agents granted
  explicitly`. A private agent can use its owner's own agent-scoped secrets
  and only those org secrets whose scope includes it. The secrets broker checks
  the scope when it issues a credential for a run, fail-closed.
- **Guard rails, the kill switch and recording apply in full.** Private means
  private from colleagues, not from the platform.
- **Sharing a private agent** is a grant, or a change of visibility to
  `department`/`org`. Making an agent visible beyond its owner can require an
  `org_admin` approval (organisation setting), because from then on others can
  give it work and it may need more than personal secrets.
- **When the owner leaves**, their private agents are paused and offered to
  their supervisor or to `org_admin` for transfer or deletion. Nothing is
  deleted automatically.

### Sensitive reads: recording and break glass

The recording of a run shows screenshots and tool calls. It is the most
sensitive thing covey stores about an agent. It therefore needs *own*, not
*view*.

`security` and `auditor` must be able to investigate any agent, private ones
included. They get **break glass**: an explicit "open with justification"
action that grants *view* plus recording for 24 hours, writes an audit entry
with the reason, and notifies the agent's owner. Silent full access for admins
would make `private` a promise covey does not keep. No access at all would make
covey unusable for compliance.

### Agents among themselves

- **Delegation** (`covey/create_task` with `agent`): an agent may delegate to a
  colleague only if its **owner** has *work* on that colleague, or the
  colleague has a grant for the delegating agent itself. A private agent of
  Anna cannot push work onto the finance agent because Anna could not either.
- **Org chart and `org_chart` meta action:** an agent sees the colleagues its
  owner can see.
- **Webhooks and heartbeats** are not people and are not affected. They wake
  the agent they are configured for.

### Questions, approvals, inbox

- An agent's questions go to everyone with *work* on it (already close to
  today's `darfAntworten`). The supervisor is notified first.
- **Work gates** (an agent asking to do something its playbook requires a yes
  for) are decided by *work*. **Guard-rail gates** (a central rule demanded the
  approval) are decided by `security` and by *own*, never by *work* alone.
- The inbox shows only entries of agents the seat has *work* on, and
  guard-rail approvals for `security`.

## Making it hold

FR-003 showed what happens when "is this mine?" is every handler's own
business: in 25 of 67 handlers it was forgotten. This request must not repeat
that.

1. **One function decides.** A package `internal/access` with
   `Level(ctx, principal, agent) Level` and `Visible(ctx, principal) SQL
   fragment` (a `WHERE` clause over `agents` for lists). Nothing else computes
   access.
2. **The middleware asks for a level, not for roles.** `agentScoped(manage, h)`
   becomes `agentAccess(access.Work, h)`. `taskScoped`, `stageScoped`,
   `pageScoped` resolve the agent first and ask the same question. An agent
   below *view* answers 404, as a foreign one does today.
3. **Every list filters through `Visible`:** agents, org chart, running,
   presence, inbox, approvals, costs (except for `controlling`), search,
   conversations, improvements, applications, and the live event stream. The
   SSE bus filters per subscriber, since a published task event names its
   agent.
4. **The answer carries what the seat may do.** Every agent in an API answer
   gets `access: "view" | "work" | "own"`. The web UI and the app show buttons
   from that field. They do not re-derive it from roles (the same rule as
   `CanWrite` in `/auth/me`, #339).
5. **API keys act as their seat** and are capped at *work*, as they are capped
   today.
6. **A route test that fails on a new route.** A table test walks every
   registered route with an agent id and asserts it goes through
   `agentAccess` or is listed as an explicit exception. A route added without
   the check fails CI.

## Data

```sql
-- migration NNNN_agent_access.up.sql
ALTER TABLE agents ADD COLUMN visibility text NOT NULL DEFAULT 'org'
    CHECK (visibility IN ('private', 'department', 'org'));
ALTER TABLE agents ADD COLUMN visibility_level text NOT NULL DEFAULT 'work'
    CHECK (visibility_level IN ('view', 'work'));

CREATE TABLE agent_grants (
    agent_id     uuid NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    org_id       uuid NOT NULL REFERENCES organizations(id),
    subject_kind text NOT NULL CHECK (subject_kind IN ('human', 'department')),
    subject_id   uuid NOT NULL,
    include_sub  boolean NOT NULL DEFAULT false,
    level        text NOT NULL CHECK (level IN ('view', 'work', 'own')),
    granted_by   uuid REFERENCES humans(id),
    created_at   timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (agent_id, subject_kind, subject_id)
);

ALTER TABLE humans DROP CONSTRAINT humans_role_check;
ALTER TABLE humans ADD CONSTRAINT humans_role_check CHECK (role IN
    ('org_admin', 'agent_owner', 'security', 'auditor', 'controlling', 'member'));

ALTER TABLE organizations ADD COLUMN access_model text NOT NULL DEFAULT 'open'
    CHECK (access_model IN ('open', 'scoped'));
ALTER TABLE organizations ADD COLUMN private_agents text NOT NULL DEFAULT 'nobody'
    CHECK (private_agents IN ('nobody', 'agent_owner', 'member'));

-- secrets and target activations: who may use an org-wide one
ALTER TABLE secrets ADD COLUMN usable_by text NOT NULL DEFAULT 'all'
    CHECK (usable_by IN ('all', 'departments', 'grants'));
CREATE TABLE secret_scopes (...);  -- departments / agents a scoped secret may serve
```

## Migration without surprises

Existing organisations start in **`access_model = open`**. That reproduces
today's behaviour exactly: every agent `org`, and `org_admin`/`agent_owner`
get *own* on everything, the other roles *view*. Nothing changes the day the
release lands.

Switching to **`scoped`** is a one-time decision by `org_admin`, with a preview:
"after the switch, these 14 people lose work access to these agents". During
the switch, each agent's current `owner_id` and department are proposed as its
owner and visibility. The admin reviews the proposals and confirms them.
Agents without an owner go to the `org_admin` who switches.

Chat reach (`chat.Reach`) is folded into this. In `scoped`, writing to an agent
needs *work*, and the reach setting disappears from the UI. In `open`, it keeps
working as today.

## Build order

Each step is releasable on its own and changes nothing visible until step 4.

1. **`internal/access` and the middleware, behaviour-identical.** Introduce
   `Level` with only the `open` model. Move all 91 `agentScoped(…)` routes to
   `agentAccess(level)`. Add the route coverage test. *Nothing changes for
   users;* the diff is the refactor.
2. **Filter every list through `Visible`**, including the SSE bus. Still `open`,
   still identical.
3. **Visibility, grants, `member`, the `scoped` model**, behind the
   organisation switch. API: `GET/PUT /agents/{id}/access`.
4. **UI:** an *Access* tab per agent (visibility switch plus a list of people
   and departments with a level, like sharing a document). `access` field
   drives the buttons in web and app. The switch dialog with its preview.
5. **Private agents:** the creation setting, per-person limits, secret
   `usable_by` scopes in the broker, transfer on leaving.
6. **Break glass** for `security`/`auditor`, with audit entry and notification.

## Non-goals

- **Permissions per action** (may create tasks but not wake). Four levels
  cover what people asked for. A finer matrix can come later, on the same
  function.
- **Permissions per task or per wiki page.** Access is per agent.
- **Hiding agents from the platform.** Guard rails, kill switch, recording and
  cost always see everything.
- **Cross-organisation sharing.** An agent belongs to one organisation (FR-003).

## Open decisions

1. **Default level for `department` visibility:** *work* (colleagues can give
   work) or *view* (colleagues can watch; the owner decides who works)?
   Proposal: *work*, since a department agent usually serves the department.
2. **Does `org_admin` see private content?** Proposal: no, metadata only, and
   break glass like `security`. The alternative is simpler but makes `private`
   an empty word in front of the admin.
3. **Department hierarchy:** does a grant to *Engineering* include
   *Engineering / Platform*? Proposal: only with `include_sub`, so that nobody
   gets access by a reorganisation.
4. **Does a supervisor get *work* or only the questions?** Proposal: *work*,
   because answering a question is giving work.
5. **Recording for *own* only**, or also for *view* with a per-agent switch?

## Effect on the specification

- `spec/09-enterprise-model.md`: the two axes, the `member` role, the floors
  per role, private agents.
- `spec/02-agent-model.md`: visibility, grants and owner as part of the agent.
- `spec/04-identity-secrets.md`: `usable_by` scopes of org secrets, checked by
  the broker.
- `spec/06-observability-control.md`: break glass, guard-rail gates vs. work
  gates.

## Implementation

Built in the order above. Where the implementation settled a question the
proposal left open, or answers it differently:

- **No secret scope table.** An organisation secret already reaches only the
  agents it is assigned to (`secret_assignments`), and only `org_admin` and
  `security` assign. That is the `usable_by` of the proposal; a second table
  would have been a second answer to the same question. The owner of a
  private agent manages that agent's own secrets.
- **Departments have no hierarchy** in the schema, so there is no
  `include_sub`: a department grant reaches its members and its leads.
- **Approvals record their origin** (`approvals.origin`): `guardrail` for a
  `require_approval` rule and the style gate, `work` for a workflow step and
  the actions that always ask. Under `scoped`, a work gate is decided with
  *work*, a guard-rail gate by the owner (*own*) or `security`. Approvals from
  before the migration count as guard-rail gates, the stricter reading.
  Inbox approvals carry `can_decide`.
- **Monthly budget per person** (`private_agent_budget_usd`, 0 = none) is one
  cap over all of a person's private agents, checked with the agent's own
  caps; used up, the agent pauses until the month turns.
- **Sharing a private agent wider** (to a department or everyone) is
  `org_admin`'s by default; the organisation can leave it to the owner
  (`private_sharing`). Single grants stay with the owner — that is sharing
  with a person, and it is visible on the agent.
- **When the owner leaves**, their private agents stop and lose their owner;
  nobody else may look into them. `org_admin` hands one on
  (`PUT /agents/{id}/owner`) or deletes it. Grants to the seat go with it.
- **Delegation** follows the owner's access: a grant *to an agent* does not
  exist.
- **The app** stays the place for daily work: it follows `access` through the
  lists, `can_decide` and `can_write`. Access settings and the organisation
  switch are administration and live in the web interface.
