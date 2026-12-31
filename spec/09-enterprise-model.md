# 09 — Enterprise model (the organisation as the unit)

The load-bearing principle that separates covey from the single-user "AI employee" apps: **covey's unit is the organisation, not the individual user.** covey is the platform a *company* operates to manage and govern its entire agent workforce — with many human stakeholders, central governance and a company-wide org chart. Everything — agents, roles, guard rails, budgets, audit — is **org-scoped**.

## Why org level instead of user level

The single-user tools (Lindy, Relevance AI, Frontier & co.) optimise the productivity of *one person* or a small team: "your first AI employee". covey sits one level above — it is the **shared infrastructure a company operates**, the way it operates Active Directory, a SIEM or an HR department for the whole organisation rather than for an individual employee.

Concretely that means:

- **Agents are organisation-owned resources**, not personal assistants. They belong to the company, are assigned to departments and are governed centrally.
- **There is no "the user" but many human roles** — IT, team leads, security/compliance, audit, controlling — with different rights.
- **Governance is central and org-wide**, not configured per individual.
- **The org chart is company-wide** and covers humans *and* agents. Both carry **the same profile fields** (function, contact, platform identifiers, responsibilities as well as the org-wide configurable fields from `profile_fields`) — and agents can query the org chart themselves at runtime (meta action `covey/org_chart` at the action proxy, see [`01-architecture.md`](01-architecture.md)) to look up responsibilities and escalation paths.

This delineation is deliberately the answer to the market situation (see [`08-market.md`](08-market.md)): the "AI coworker" category exists, but the mature offerings are either single-user/cloud-only SaaS or heavyweight enterprise suites. covey's place is the self-hostable enterprise platform for a technical operator.

## Human roles & RBAC

The platform has several human stakeholders with clearly separated rights. RBAC applies **to humans too** — least privilege is not purely an agent topic.

| Role | Responsibility | Typical rights |
|---|---|---|
| **Org admin / IT** (`org_admin`) | Operates this organisation's use of covey: sandbox infra, runtimes, platform health | Create/delete agents, kill switch (fleet-wide within the organisation), infrastructure configuration |
| **Agent owner / team lead** | Accountable for individual agents of a department | Maintain `SOUL.md` & config, prioritise the backlog, approve their agent's approval gates |
| **Security / compliance** | Sets the org-wide guard rails | Define global guard rails (**not** overridable by agent owners), policy reviews |
| **Auditor** | Checks behaviour and compliance | Read-only on recording/audit trail, export for inspections |
| **Controlling / finance** | Cost control | Cost per agent/department/cost centre, budget settings |
| **Member** (`member`) | Uses the agents they are given | No administrative right; private agents where the organisation allows them (see below) |

What matters is the **separation of powers**: whoever sets guard rails (security/compliance) is not the same role as whoever operates agents (agent owner) or whoever checks (auditor). That is exactly what makes the central guard rails from [`06-observability-control.md`](06-observability-control.md) credible — an agent owner cannot soften the org-wide limits because they do not have the role for it.

### Access per agent

An org role answers *what may this seat do across the organisation* — guard rails, members, cost, the kill switch. It does not answer *which agents does this seat work with*. That second question has its own answer per seat and agent (FR-004, `internal/access`), ordered from nothing to everything:

| Level | Means |
|---|---|
| none | The agent does not exist for this seat: 404, in no list, no live events |
| meta | Name, owner, state, cost and the kill switch — not its work |
| view | The agent and its work: backlog, results, wiki, conversations one is a member of |
| work | Give it work: tasks, wake, write to it, answer its questions, decide its approvals |
| own | Change it: configuration, board, files, visibility and grants; read the recording |

The level is derived from the agent's owner (own), its supervisor (work), its **visibility** (`private`, `department` or `org`, each with the level it hands out) and **grants** to a person or a department. Org roles add a floor: `org_admin` views every shared agent and keeps metadata of private ones; `security`, `auditor` and `controlling` keep metadata of all. Security and auditors open a single agent with **break glass**: a reason, 24 hours, recorded and told to the owner and the administrators.

The organisation chooses the model. `open`, every organisation's default, keeps the rules from before — every seat sees every agent, `org_admin` and `agent_owner` change all of them. `scoped` switches the derivation on; `org_admin` sees beforehand who would lose what (`GET /org/access/preview`). Under `scoped`, an agent delegates only where its owner may give work, so a private agent does not reach colleagues its owner cannot.

Approvals record where they came from. Under `scoped`, a **work gate** (a workflow step, an action that always asks) is decided with *work* on the agent; a **guard-rail gate** (a central rule demanded the yes) by the agent's owner or `security`, never by *work* alone.

A **private agent** is one with `visibility = private`. Who may keep one is an organisation setting (`nobody`, `agent_owner`, `member`) with a count limit and a monthly budget per person, the budget covering all of that person's private agents together. Opening one to a department or everyone is `org_admin`'s by default (`private_sharing`); single grants stay with the owner. When the owner leaves, their private agents stop and wait, ownerless, for `org_admin` to hand them on. **Handing on** (`PUT /agents/{id}/owner`, under *Settings → Access*) is the owner's or `org_admin`'s; the new owner is told. A private agent handed on by its owner counts against the new owner's limit and must be one they may keep; `org_admin` is held to neither. Its owner manages its own secrets; an organisation secret still reaches it only by assignment, and only `org_admin` and `security` assign.

### The seat carries the role

A role is not a property of a person but of their **seat** — the row that ties an account to an organisation (`humans`, with `org_id`, `account_id` and `role`, unique per pair). One account can therefore hold two seats and be `auditor` in one organisation and `agent_owner` in another; switching organisations switches the role along with everything it opens. Nothing about the login changes in the process, which is what makes the switch cheap.

### The instance level is not an org role

Above the org roles sits exactly one more level, and it is deliberately **not** in the table: `accounts.platform_role` (`user` | `system_admin`) belongs to the login, not to any seat. It governs the installation — the list of tenants, the switches under which registration happens, the waitlist codes.

The separation is load-bearing on an instance that carries strangers. Every organisation hands out its own `org_admin`; if the tenant administration hung off that role, the first self-registered tenant could delete all the others. `system_admin` is therefore held where no organisation can reach it, and it is handed out either by the bootstrap, by `covey system-admin add` on the server, or by another system admin. It also does **not** imply a seat: whoever operates the installation need not be a member of any of its tenants, and every route that governs the instance hangs off authentication rather than off org RBAC.

Hence the two administration surfaces, and the question that tells them apart is *how far does this reach*:

| Surface | Reach | Opened by | Holds |
|---|---|---|---|
| *Administration* | the organisation of the current seat | `org_admin` | org master data and profile fields, members & roles, usage, the org's audit trail |
| *Installation* | the installation, all tenants | `system_admin` | organisations, accounts and their instance level, statistics, system settings, waitlist codes |

Every page of the installation has its own entry in the menu (#1054).

**Statistics** (#1053, `GET /platform/statistics?days=7|30`) answers how the installation is doing across organisations: usage per organisation and for the agents that use the most, heartbeat runs that only looked, the causes tasks failed on, what is paused, waiting or piling up, and the storage. It carries figures and names and nothing from tasks or conversations: a failure is one of a handful of causes and not its error text, a waiting question is an agent and an age. Personal workspaces are one sum and appear in no list. Whether a run "only looked" is read off the names of its actions, because no plugin declares which of its actions change something; an unknown name counts as a change, so the figure is a lower bound.

Day-to-day work on the workforce — secrets, target systems, skills, templates, runtimes, guard rails, egress — sits in neither. It is not administration of an organisation but the work itself, and it stays where the work is.

### The personal workspace

Every account also has a **personal workspace** (#948): an organisation with one member, marked with the account it belongs to (`organizations.personal_account_id`). The unit does not change by this — agents, secrets, tasks and costs stay scoped to an organisation, and nothing in a workspace reaches a company or the other way round. What changes is who decides: there is nobody to govern but oneself, so there is almost nothing to set.

- **It comes into being by itself**, for accounts that exist as well as for new ones, with one hired assistant. There is room for three agents, or for the number the operator gave this one person. The operator can switch workspaces off for the installation (`personal.workspaces`); what is in them is kept.
- **The assistant writes first** (#950): who it is, what it can take over, and one question with answers to choose from. The text is fixed and costs nothing. It comes once, and only when the workspace may work — an invitation nobody can answer is worse than none, so with a limit of 0 it waits for the first visit after the limit was raised. From there the assistant helps with the setup in the conversation, one question at a time; a change to itself, such as a recurring task, it proposes there and the person accepts it.
- **What is there:** conversations, tasks and schedules, files, notes, connected accesses, shared folders. Each agent works on the server or on the person's own computer ([`16-runner.md`](16-runner.md)).
- **What is not:** members, departments, guard rails, runtimes, workflows, the store, systems of one's own, webhooks, sandbox services. The server holds a list of the changes a workspace takes and refuses every other; the interfaces only leave out what would be refused. A new setting of an organisation is therefore closed here until somebody opens it.
- **The model is the platform's**, up to an amount per month ([`18-runtimes-capacity.md`](18-runtimes-capacity.md)). The person sees how much of it is used as a percentage, in their settings and on the workspace's page; the amount in dollars is the operator's to know.
- **All of them together may have a limit too** (`personal.total_limit_usd`, #1002): what the workspaces on the standard limit use in a month is summed, and at the amount the agents of all of them wait until the next one. A workspace with a limit of its own is outside of the sum. The sum is kept apart from the workspaces, so that deleting an account gives nothing back. Empty, which is how covey is shipped, there is no such limit.
- **More than that is asked for, not bought** (#1000). Where the operator has named an address (`personal.upgrade_contact`), the workspace has an *Upgrade* button: it mails the wish there, once a week at most, and the operator answers and sets the amount and the number of agents. Without an address, which is how covey is shipped, there is no button and no endpoint.
- **The network is the internet and nothing else.** A workspace runs on the operator's hosts for somebody who has no say in the operator's network. Its proxy releases every public host and refuses private addresses, and so do the requests the control plane makes to an address entered there. An agent on the person's own computer is in the person's own network and not held to that. In the cooperative egress mode this binds only what uses the proxy: an installation that offers workspaces to people it does not trust runs the hard one.
- **After signing in** one is where one was last; the first time in the company, and without a company in the workspace.

**The operator does not see into it.** The platform's page shows the consumption, the number of agents and the limit. Looking in is for an emergency: a `system_admin` gives a reason, gets one hour of read access, the entry stays, and the person is told at once and finds it on the workspace's page. An organisation's administrator has no way in at all — with one limit that has to be named: whoever may reset a member's password can sign in with it, and that login opens the workspace too. An organisation that wants to rule this out signs its people in through its identity provider.

A workspace is deleted with its account. The person does that themselves, in their account settings and with their password (#1001); what covey holds for them elsewhere, mailboxes it created and connected accounts, is taken back first. Whoever has a seat in an organisation is removed there by its administrator before.

### Joining an organisation

Only a system administrator creates an organisation. Into an existing one there are three ways:

- **By invitation** (#1026). An `org_admin` names an address and a role; covey mails a link that is valid for seven days and works once. Nothing happens to the person until they accept: they see which organisation invites them and in which role, sign in or register, and join by a click of their own. The link is enough for an account under another address, because whoever signs in with Apple can hide theirs, and the link was read in the invited mailbox. Without the link, an account finds the invitations to its own address once that address is confirmed. Inviting the same address again replaces the first link; an invitation can be withdrawn and declined. Only the token's hash is stored. A personal workspace invites nobody.
- **Created by the administrator**, with a password to hand over, for an installation that takes no registrations.
- **Through the organisation's identity provider**, with the first sign-in.

## Two identity layers

covey separates cleanly between **human identity** and **agent identity**:

- **Humans** authenticate through the organisation's identity provider — **SSO via SAML/OIDC** (Keycloak, Entra, Okta), with a joiner-mover-leaver lifecycle. RBAC hangs off this identity.
- **Agents** have their own machine identity and get access through the secrets broker (RFC 8693). Details in [`04-identity-secrets.md`](04-identity-secrets.md).

The two layers are separate but linked: when an agent acts on a human's behalf, the delegation chain (which human authorised which agent for what) is preserved in the audit trail.

## Employee profile & team directory

Beyond a login and an RBAC role, every human has a **profile**: function (job title), phone, responsibilities (free text), their **identifiers in target systems** and the values of the **org-wide configurable extra fields**. The admin defines the latter freely under *Administration → Profile* (e.g. location, department, Slack handle; table `profile_fields`, values as a `custom` map on the profile) — a new field is pure configuration and appears immediately in every profile editor and in the team directory. The identifiers are modelled generically as a map *system → identifier* (`identities`, e.g. `{"gitlab": "maxm", "zammad": "max@company.com"}`) — target systems are plugins without a hardcoded list, and the profiles follow the same principle: a new plugin automatically gets an input field in the UI, without a schema or code change on the profile. The profile is maintained by the admin under *Administration → Members & roles* or by self-service under *Profile*.

The purpose is not address-book cosmetics but **handovers agent → human**: the profiles are appended at dispatch time as the section *"Team (human employees)"* to every agent's system prompt (analogous to the target-system documentation, so that profile changes take effect immediately without recompiling the agent config). An agent picks the person by their responsibility and uses exactly the stored identifier — it never guesses usernames. That way the GitLab bot, for instance, knows whom to assign an issue to for testing after a fix (the GitLab plugin's `assign` action: username → user ID → `assignee_ids`).

### The organisation's own profile

The organisation carries the same kind of master data one level up: its name, and a short **description of what this company does**. It is asked for once during setup and stays editable on the org chart and under *Administration → Profile* — the same store either way ([`20-hiring-and-setup.md`](20-hiring-and-setup.md)).

It is master data rather than a setup prompt because the same three sentences answer the same question in several places: in the config of newly drafted agents, in every hiring brief, and in the system prompt of the config copilot — which today knows the agent, its target systems and its guard rails, but not the company they belong to. Stated once, used wherever the platform would otherwise have to guess or ask again.

## Organisational structure: departments, cost centres, tenants

- **Departments / teams** — agents are assigned to organisational units. The org chart maps the real structure (team lead → their agents), and guard rails as well as budgets can be scoped **per department** (see guard-rail scope in [`06-observability-control.md`](06-observability-control.md)). A department can also say how it wants to be spoken to and name a voice per occasion ([`24-voice.md`](24-voice.md)).
- **Cost centres** — costs (from cost tracking) are aggregated per agent, department and cost centre so that controlling can charge them cleanly.
- **Tenant model** — primarily **single-org self-hosted**: one company operates one covey instance for itself. Several organisations on one instance work: they are isolated in the data model (`org_id` everywhere, enforced by middleware rather than by each handler remembering), the login sits one level above the membership, and the instance level that administers them all is out of reach of any single tenant. What an instance carrying *strangers* still needs is the data plane — sandboxes of different tenants share one Docker network today (finding G in [`003-mandantentrennung.md`](../feature-requests/003-mandantentrennung.md)).

## Governance & compliance

Enterprise means: the **audit trail has to survive an external inspection**. In regulated contexts that is the actual differentiator, not the feature list.

- **A complete, org-wide audit trail** — every agent and human action traceable, exportable, with a retention policy (builds on session recording in [`06-observability-control.md`](06-observability-control.md)).
- **Role-separated responsibility** — guard-rail owner ≠ agent owner ≠ auditor (see above).
- **EU AI Act** — agents that touch employment/HR-adjacent decisions fall under the high-risk classification (Annex III). covey has to be able to deliver the evidence that an agent acted within its authority — which is not possible at all without a clean agent identity (see [`04-identity-secrets.md`](04-identity-secrets.md)).
- **Data residency** — self-hosting (e.g. on your own Hetzner/Proxmox infrastructure) is an advantage here over the cloud SaaS competitors.

## Delineation from single-user tools

| | Single-user "AI employee" (Lindy, Relevance, Frontier …) | covey |
|---|---|---|
| **Unit** | User / small team | Organisation (a personal workspace is one with a single member) |
| **The agent belongs to** | the user | the company |
| **Governance** | per agent owner, inside the tool | central, org-wide, role-separated |
| **Human roles** | essentially one | several, with RBAC |
| **Deployment** | cloud SaaS, closed | self-hostable (your own infrastructure) |
| **Audit** | tool-internal | inspection-proof, exportable |

covey therefore does not compete with the no-code productivity apps but occupies the gap above them: **the self-hostable, runtime-agnostic agent platform a company operates and is accountable for as a whole.**
