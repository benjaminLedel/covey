# 06 — Guard rails, observability & control

This is the **trust layer** — the part that ultimately decides adoption. The aspiration: not logging, but **EDR/SIEM for agents**. An IT admin must be able to define centrally what agents *must not* do (guard rails), to see what they do (recording), to approve risky actions (gates) and to stop them in an emergency (kill switch).

Three points of effect that work together:

- **preventive** — guard rails stop forbidden actions before they happen,
- **interactive** — approval gates halt risky actions and fetch an approval,
- **retrospective** — session recording makes everything traceable, supervisor + kill switch react.

## Guard rails (central, platform-enforced)

The core: **limits are not left to the agent.** What sits in `SOUL.md` under "Limits" is self-binding via the prompt — valuable for steering behaviour, but **not a security boundary**, because a prompt can be worked around or defeated by injection (see the threat model in [`04-identity-secrets.md`](04-identity-secrets.md)). The *hard* limits are **guard rails**: defined centrally, versioned and **enforced outside the runtime**, at the places where the platform sits in the data flow anyway. A compromised agent cannot circumvent them, because they do not live in its reasoning.

### Enforcement points

Guard rails take effect exactly where the control plane and the daemon control the flow:

| Point | What is enforced here |
|---|---|
| **Secrets broker** | Which systems and scopes an agent can get a token for at all (see [`04-identity-secrets.md`](04-identity-secrets.md)). |
| **Egress** | Outbound communication: permitted recipients/domains, blocklists, mandatory approval for external addressees. |
| **Tool/action layer** (in the daemon) | Which tools and commands are allowed; destructive operations; file access outside the home. |
| **Approval gate** | Actions that are not forbidden but require approval (see below); each waits as a decidable entry in the responsible person's conversation. |
| **Rate & cost limits** | Frequency of actions, budget caps (see cost control). |
| **Content filter** | Incoming/outgoing content: PII redaction, forbidden content classes. |
| **Style gate** | Outgoing free text (a comment, an MR description, a mail) measured against the profile of the agent's outward voice — or its `TONE.md` — before the action runs (see below). |

### Types of guard rail

- **Allow/deny for systems & tools** — e.g. "must never access the HR system", "no shell access".
- **Egress rules** — e.g. "mail only to internal domains without approval", "no outbound requests to unknown hosts".

**A pattern names the action, and `*` stands for any text at any place in it** (#981): `zammad:*`, `gitlab:comment*`, `*:delete*`. The last one is part of the base set a new installation starts with and denies every deletion through a target system.

**Egress can be opened per organisation** (#587). Whether the instance enforces egress at all stays a process setting (`COVEY_EGRESS_ENFORCE`); within it, an organisation's `org_admin` or security role can switch its own egress to *open* (`PATCH /api/v1/egress/open`, the card on the egress page). Open, the effective allowlist of every agent in that organisation is the single match-all entry `*`: the proxy still sees and logs every connection, it just refuses none. The entry exists only through that switch — `*` is refused as a stored host pattern — so "everything" is one visible decision rather than a line hidden in a template. It is answered in `EffectiveAllowlist`, which both the in-process proxy and a runner's standalone proxy read, so no protocol changes; a runner proxy older than the switch reads `*` as an unknown host and stays closed.
- **Forbidden actions** — hard no-gos that are impossible even with approval.
- **Mandatory approvals** — actions that only run with a human sign-off.
- **Rate/cost limits** — upper bounds per time window / per task / per agent.
- **Content/PII rules** — redaction, classification, blocking of sensitive content.
- **Style gate** — the free text of an action has to land inside the bands of the agent's style profile; findings warn, go back to the agent, or go to approval (see below).

### Scope & inheritance

Guard rails are **managed centrally** and take effect on three overlapping levels:

1. **Global** — apply to *all* agents (e.g. "no agent mails external addresses without approval"). Not overridable by agent config.
2. **Role / team** — apply to a class of agents (e.g. all support agents).
3. **Per agent** — additional, narrower rules for an individual agent.

Rules are **additive-restrictive**: a narrower level can tighten but never soften a global deny rule. The default is **fail-closed** — what is not allowed is forbidden; in doubt it is blocked or gated.

### The style gate

A `TONE.md` steers an agent's voice through the prompt, and like every prompt rule it is self-binding: nothing checks whether the text that leaves the sandbox follows it. Text that agents write for humans goes generic when the agent has nothing concrete at hand — nominalisations instead of verbs, hedges, no number, name or example in a paragraph — and a reader notices before any rule does.

**A reply to a customer has its own name.** Ticket systems have one reply action with a parameter `internal`. A rule on `<system>:<action>_external` covers the call that is not plainly `internal: true`, whether the plugin reports that name itself or, as a WebAssembly module, only the action's plain one. A rule on the plain name covers both, and of all rules that match, the strictest decides. The default rule `zammad:reply_external` rests on this: customer replies wait for an approval, internal notes do not. A call without the parameter keeps the plain name only, since the platform cannot know a plugin's default.

The style gate is a guard-rail type (`style_gate`) that measures the free text of an action before the action runs. Its pattern is the action (`gitlab:comment*`, `mail:*`); its params say what a finding does:

| Mode | Effect |
|---|---|
| `warn` | The findings are recorded as a guard-rail event; the action passes. |
| `deny` | The action is denied and the findings are the reason: which paragraphs (named by their first words), which metric, what band. The agent revises and retries — the revision loop of the covey-style skill with the agent's own runtime as the model, and no second model call in the control plane. After `max_denials` (default 2) on the same task and action the text goes to the approval gate with the findings attached, so a loop that does not converge ends with a human and not with the turn limit. |
| `approval` | The text goes to the approval gate at once, findings attached for the reviewer. |

What is measured comes from the ` ```style-profile ` block of the voice the task's outward occasion resolves to — `customers`, or `publications` when the task says so; a mail sent from a chat task still goes to a customer ([`24-voice.md`](24-voice.md), voices per occasion) — and, when no level names a voice, from the agent's `TONE.md` ([`02-agent-model.md`](02-agent-model.md)): bands per metric that an author's corpus set — anchors per paragraph, nominalisations and light-verb constructions, hedges, sentence and paragraph shape, clause depth, address, punctuation — plus absolute floors no reader gets through (a paragraph without any number, name, quote, example or link; a sentence over 35 words). A bilingual agent carries one block per language, in `TONE.md` or under `## Tone` in `SOUL.md`; the gate detects the language of the text and takes the profile of that language, and a text in a language no profile covers is recorded as not measured rather than measured against the wrong bands. The gate acts on a **HIGH** finding: a metric a full band width outside the author's band, or over an absolute floor. A finding on a list-based metric — stretch verbs, hedges, the antithesis closer ("das ist Zeit, kein Datenverlust", the one tic a reader hears first: people write it once a page, a model closes every third paragraph with it) — names the phrases it counted and how often (`'there is' ×2`), because the second real run showed what a bare number does: the agent spent thirty-two `style_check` calls on synthetic texts to find out which words the detector meant. MEDIUM findings and the pointers to paragraphs travel with the reason as guidance for the revision; on their own they do not trigger — the house's own texts have paragraphs without an anchor too, and a gate that fires on everything is furniture. Texts under `min_words` (default 60) are not measured; a one-line comment has no style. When several rules match, `deny` beats `approval` beats `warn`, and the lower thresholds win.

**Measuring and restyling as services.** The same measurement is available to the agent as a meta action: `covey/style_check {"text": …}` returns the findings, the paragraphs to revise and the revision order for a draft, against the profile the gate would use for the text's language (readability defaults when there is none) — the outward voice's, else the config's — and names that voice in its answer and in the recording; `covey/style_apply {"text": …, "material": …}` runs the revision loop — measure, let the organisation's control-plane model revise the named paragraphs, diff the claims, measure again, keep the best version — and returns the revised text with the score before and after. The services exist because a check the agent has to carry itself does not happen: the first real run showed a workplace without Python for the skill's scripts and a draft that never passed an action the gate could see. The gate holds the agent to the profile where the text leaves; the services let it get there without tooling of its own. `style_apply` spends the organisation's model credit and is recorded with iterations and scores.

Two limits are deliberate. The gate is a measurement, not a security boundary: without a profile in the config it records that it did not apply and lets the action pass, and it sits only on the allow path — a deny or a mandatory approval from another rule is never softened by it. And the profile is produced outside the platform: the skill reads a corpus, measures it (`covey style stats --profile` does the same on the command line) and writes the voice; the platform only holds the agent to it.

### Administration

Guard rails are themselves **config as code**: central, versioned, changed by review (analogous to the agent config in [`02-agent-model.md`](02-agent-model.md)). They are administered by the **security/compliance** role — deliberately separate from the agent owners, so that a single team lead cannot soften the org-wide limits (see roles & RBAC in [`09-enterprise-model.md`](09-enterprise-model.md)). Every guard-rail trigger (blocked/gated) flows into the recording and can raise alerts. So they are not only protection but also signal: frequently tripping rails point to a misconfigured — or compromised — agent.

Two tools make administration practical:

- **Pause instead of delete** — a rule can be deactivated without losing it. That keeps the rule history intact and makes experiments reversible; a paused rule does not take effect but stays visible and reactivatable.
- **Rule tester (dry run)** — a subject (a system or `system:action`, optionally in an agent's context) is evaluated dry against the current rules: the result is the decision (allow / deny / require_approval) including the triggering rule and the applicable budget cap. This lets a policy be verified *before* an agent runs into it — nothing is executed.

## Session recording

Complete recording of every agent activity, fed from the daemon's `event` messages (see [`01-architecture.md`](01-architecture.md)):

- **every LLM call** (prompt, answer, model, cost),
- **every tool call** (which tool, which parameters, which result),
- **every command in the sandbox** (shell, file operations),
- **every credential request** (which system, which scope, granted/refused),
- **every inter-agent message**.

Recording is the basis for audit, debugging, cost analysis and the supervisor evaluation. It is immutable and navigable in time per agent/task.

**A state that ends a run carries its reason.** `task_failed` used to be recorded as the bare status, while the sentence that says what went wrong stood only in the task's `error` field — so whoever followed the documented path to the cause found the statement that there was one. A status without a reason is the most expensive kind of event: it says keep looking, but not where, and at a heartbeat agent it repeats itself every interval without anybody seeing more. The reason therefore travels in the same event, capped, because the recording is read by a person and the whole of a CLI's stderr belongs to the task.

**Sub-runs stay distinguishable.** When an agent hands work to a sub-agent in the project checkout ([`12-claude-code-adapter.md`](12-claude-code-adapter.md)), that work lands under the same agent and task ID in the same recording — otherwise it would be neither billable nor auditable. So that you can nevertheless see **who** did what, those lines carry a marker with an identifier for the run, and the timeline collapses everything under one identifier into a single folded block: a header with the checkout, the assignment, the status and key figures (tool calls, turns, duration, cost), and the sub-agent's turns when expanded. Without that bracket its work would stand indistinguishably among the commissioning agent's own.

### The live browser: watching and taking over

The page an agent has open can be watched while the agent works on it, paused, and taken over. All three are decided by the control plane:

- **Watching follows the recording.** It shows the same work, only earlier, so whoever may read the agent's recording may watch, and nobody else. An agent recorded at the depth `minimal` is not shown at all: what the organisation decided not to look at afterwards is not opened live either.
- **Pausing, taking over and acting on the page need the access level `work` as well.** One person has the browser at a time; the others see who.
- **The agent waits.** While a person has the browser, the agent's browser actions are held back ([`01-architecture.md`](01-architecture.md)). Its other work goes on.
- **A takeover ends by itself** 60 seconds after the person was last seen, a pause after ten minutes, and both when the sandbox ends. Losing the access has the same effect as leaving.
- **The person acts from inside the sandbox.** Their page loads take the same egress path as the agent's and reach nothing the agent could not. Guard rails on the agent's own actions, such as a denied `browser:click`, bind the agent and not the person.

**The pointer's way is shown, not only where it ended** (#954). An agent's browser action has no pointer of its own: a click names an element and happens. While somebody watches, the pointer glides to the element first, and the browser reports every place it passed and every click; the view plays them one after the other. Unwatched, nothing is slowed down.

**The page takes the size of the view it is shown in** (#954), so that it fills the view and can be read, rather than being a wide page scaled down. Never narrower than 720 px, below which sites hand out their phone layout, and not at all where the agent itself chose a size, because then the size is part of its work. Some seconds after the last look the page has its old size back.

**The browser can be opened and steered without a task** (#954). A click on the picture takes it over and does nothing else, so that nobody presses a button on a page by reaching for it. Hovering, double clicks and dragging reach the page as well. Where the agent sleeps, whoever may take the browser over can open it: the sandbox starts without a run and without the model's credential, and costs no tokens. After the work it stays while somebody watches: for five minutes, or ten after the person's last act, and never longer than 45 seconds after the last look; a task that arrives in between is done in the same sandbox.

**An agent can ask a person to its browser** (#959). Some steps are a person's: the proof of not being a robot, a sign-in, a code sent to a phone. The agent never solves or gets round such a check. Where it only looks something up it takes another source; where the task needs this very page it parks the task with the correlation key `covey:browser` and says what is to be done. That is an ordinary question ([`03-lifecycle-scheduling.md`](03-lifecycle-scheduling.md)), so it reaches the conversation and the phones as one, with a button to the browser beside it. It carries the question alone, without the agent's reply around it and without answers to tap: the way on is the step itself. The sandbox and the page stay for 30 minutes, whether somebody watches or not; afterwards the browser can still be opened by hand, and the step done in a fresh one. "Done, carry on" gives the browser back and wakes the task in its session. Giving it back without that, or leaving, moves nothing: a closed window is no answer. Another task of the same agent may use the browser meanwhile, and the page is then a different one; the agent looks before it goes on. An agent recorded at the depth `minimal` shows its browser to nobody, so its question stays an ordinary one.

**A sign-in needs nobody at the browser where covey has the login** (#961). The agent calls `browser/login` on the sign-in page and covey fills it in, without the agent seeing the password; where no login is stored, the question comes with a form instead of the button to the browser. How the login is kept and bound to its site stands in [`04-identity-secrets.md`](04-identity-secrets.md).

**An approval can come before the task waits for it** (#989). It is asked for while the agent is still writing its answer, and whoever is quick decides before the task is parked. The decision is kept, and the task is woken with it the moment it parks.

**A purchase is an approval too** (#983). `browser:pay` is asked about when a guard rail or the agent's wallet says so, and the card shows shop, amount and purpose instead of raw parameters. The wallet's rules are in [`04-…`](04-identity-secrets.md).

**A form that wants the person's details** (#962) is filled in by `browser/fill_person`, with the details of whoever gave the task and only after they agreed to it for the site ([`04-identity-secrets.md`](04-identity-secrets.md)).

**Cookie banners are answered sparingly** (#958): refuse, or only what is necessary, never everything. This stands in the prompt and is not enforced, because covey cannot tell a consent button from any other.

**One picture is kept: the last page the agent was on** (#929). It is taken after the agent's own browser actions, whether somebody watches or not, and replaced by the next, so that whoever looks once the work is done still sees where it ended, with the time beside it. It follows the recording like the live view: the same people see it, none is taken at the depth `minimal`, and it goes when the retention of the transcript runs out. The pictures a person sees while watching or acting are passed on and not kept.

**An agent without a browser is told apart from one that rests** (#929). The view says so and offers whoever may change it to do that in one step.

**Every agent has a browser** (#949), in an organisation and in a personal workspace. Beside the accounts of people (#985, [`04-identity-secrets.md`](04-identity-secrets.md)), which nobody reaches until their owner shares one, it is the one system that needs no line in ACCESS.md and no activation: it carries no account, and which hosts it reaches is still decided by the egress rules. Two ways out remain, both explicit. The organisation switches the system off, or an agent's ACCESS.md says `- system: browser scope: none`. A file that does not mention the browser is one that was written without thinking of it, not a refusal.

**What an agent looks up, it looks up in the browser.** A search that runs inside the engine is seen by nobody. So a run with a browser is not given the engine's own web tools ([`12-claude-code-adapter.md`](12-claude-code-adapter.md)), and the prompt names the search page to use. Two limits: where the egress rules keep the browser from the search page, the engine's search stays, because it is the only one there is; and a page that asks for a proof of not being a robot is left, never solved.

What the recording keeps of a takeover is that somebody took the browser or paused it and gave it back: who, when, for how long, how many acts, which addresses they opened (without the query) and *whether* they typed. What they typed is not recorded, because a takeover is exactly the moment somebody enters a password the agent is not supposed to have. That protects the text on its way, not the page: whatever the person leaves on the page or in the session afterwards, the agent can see.

### How long the verbatim record is kept

The raw run — every line of the model's stream, every tool result in full — is what makes the recording big. Measured on one installation: 206,000 of 262,000 events and 376 of 384 MB, all of it the verbatim course of runs, most of which nobody will read again. The events **around** it are tiny by comparison: which action was performed, which credential was asked for, what was approved, when an agent woke.

So the verbatim course has a retention and the rest does not:

- **Org-wide setting, default one year.** How long the verbatim run is kept.
- **Per agent, overridable upwards only.** An agent may keep longer than the organisation requires, never shorter — the same direction as the recording depth above, and for the same reason: an agent that could shorten its own trail is the gap the org-wide floor exists to close.
- **`0` means keep forever.** Deliberately spelled out here, because the number reads like "keep nothing".
- **Enforced by itself**, periodically. A retention that depends on somebody pressing a button is one that does not run on the installation whose disk is filling.

**What is never removed** is what an action, an approval, a credential request or a lifecycle change recorded. Those are the audit trail and the basis of every indicator ([`17-kpis.md`](17-kpis.md)), they are a fraction of the volume, and a KPI defined today still counts backwards over the entire history. What goes is the transcript underneath them.

A deleted transcript is visible as such. The timeline says the run happened, what it did and what it cost, and that the verbatim record has expired — not an empty view that reads like an agent which did nothing.

## Request log (diagnosing the target-system connection)

The recording says **what** an agent did — which action with which parameters and whether it worked. When connecting a target system the more pressing question, however, is **what went over the wire**: the bot connector call to Teams including its answer, the incoming webhook that failed the signature check. That is exactly what the **request log** captures (table `request_log`, view *Technology → Traffic*):

- **outbound** — every request from a target-system plugin. The plugins build their HTTP client through `reqlog.Client(...)`; whether and where anything is logged is decided by a sink, not by the plugin. From the sandbox the entry travels as `event(kind=http)` over the daemon protocol and gets its org, agent and task reference in the control plane; requests the control plane makes itself (work checks for the heartbeat condition `nur-wenn:`, JWKS fetches) run through the default sink.
- **inbound** — every webhook and every generic trigger, **including the rejected ones**. A webhook that fails on the signature, the slug or a target system that is not enabled otherwise leaves no trace — and it is the most common failure during setup.

Distinction from the recording, deliberately as a separate table: the request log is **diagnostics, not an audit trail**. It has its own short retention window (`COVEY_REQUEST_LOG_RETENTION`, default 72 h, plus a hard row cap), it does not bloat the agent timeline, and it can be switched off entirely (`COVEY_REQUEST_LOG=false`). Writing happens asynchronously through a buffered channel — a request path never waits on diagnostics; if the buffer fills up, entries are dropped and counted.

Credentials do not belong in it: headers are not stored at all (that is where the bearer sits), suspicious query parameters and body fields (`token`, `secret`, `password`, `client_secret`, …) are replaced, bodies truncated at 8 KiB. Whoever also wants to keep the payloads (chat messages, ticket texts) out of the diagnostics table sets `COVEY_REQUEST_LOG_BODIES=false` — then only metadata remains. The view is reserved for the roles `org_admin` and `security`, and each organisation sees and clears only its own entries. Every request that resolves to an organisation carries it — an agent's webhook or trigger, a workflow's, a Teams bot's activity and the bot's own replies. What resolves to none (a webhook to an unknown address, a call the control plane makes for no tenant) is shown to the installation's `system_admin` alone. Trigger URLs carry their token in the path; it is replaced before the entry is stored.

## Approval gates

Approval gates are the **interactive** guard-rail type: risky actions do not go through but wait for **approval**. The daemon reports `request_approval`; the control plane halts the action until a human (or a policy) delivers `approve`/`deny`.

**Where an approval waits** (#441). There is no approval queue a person has to go and look at. An approval is a **decidable entry** in the conversation of the **responsible person** — the person the task came from, otherwise the agent's supervisor ([`28-team-surface.md`](28-team-surface.md)) — and is decided there through `POST /approvals/{id}/decide`, with the same verbs and the same role check as before: the manage roles or `security` — except for an approval of `covey:enable_target` or `covey:add_egress_host`, which only `org_admin` or `security` decide, because those are the roles that may make the change directly ([`20-hiring-and-setup.md`](20-hiring-and-setup.md)). When the responsible person does not hold one of them, the entry still appears for them and says who decides, and it is delivered as well to those who may — the agent's supervisor first when they hold the role, otherwise the holders of the role — each in their direct conversation with the agent. An agent's own turn never decides an approval; only a person does. The same verb and the same check hold where an organisation lets approvals be given in a messenger ([`28-team-surface.md`](28-team-surface.md)); a purchase never is.

Typical actions requiring a gate:

- outbound external mail (above all to non-internal recipients),
- deletion / destructive operations,
- bulk operations,
- access to particularly sensitive systems/scopes,
- anything a policy marks as risky.

Gates are configurable per agent and per action type. The default is conservative — when in doubt, gate.

## Supervisor agent (optional, AI-assisted)

An optional agent that **reviews other agents' activity and flags anomalies** — the AI-assisted monitoring component that was also asked for from the IT admin's perspective. It sees the recording streams and responds to:

- unusual access patterns (atypical systems, scopes, frequency),
- suspicious recipients of outbound communication,
- behaviour suggesting prompt injection (see the threat model in [`04-identity-secrets.md`](04-identity-secrets.md)),
- deviations from the mission defined in `SOUL.md`/`CAPABILITIES.md`.

The supervisor does not autonomously decide on hard interventions; it flags and escalates to the human or triggers approval gates.

**Not to be confused with covey Doctor** ([`21-operations-and-improvement.md`](21-operations-and-improvement.md)), which also reads other agents' work. The two differ in what they are looking for and therefore in what they are allowed to see: the supervisor watches for **danger** — injection, unusual access, exfiltration — and needs the raw stream to spot it; covey Doctor asks whether the work is **working** and gets facts the control plane recorded, with a raw recording only through an approval. Merging them would give one agent the widest read access on the platform *and* the ability to propose configurations, which is the combination both designs are built to avoid.

## Kill switch

An agent out of control? **Stop it immediately** — `pause`/`kill` to the daemon (see [`01-architecture.md`](01-architecture.md)). Two granularities:

- **individual** — a particular agent is stopped,
- **fleet-wide** — an emergency stop for all agents (e.g. on a suspected systemic injection attack).

## Cost control

Not optional but a prerequisite for the always-on economics (see [`03-lifecycle-scheduling.md`](03-lifecycle-scheduling.md)):

- **Cost tracking per agent** — from the `cost` events (tokens/compute per LLM call); aggregated up to department/cost-centre level for controlling (see [`09-enterprise-model.md`](09-enterprise-model.md)).
  **The input side is counted in three parts**: fresh input, a read out of the prompt cache and writing the cache. Not a detail — with a runtime that caches its context, the uncached share is the smallest of the three by orders of magnitude. Counting `input_tokens` alone gave one agent 5,497 input tokens against 1,842,222 output tokens, while a single one of its runs read 2.34 million cached tokens. The three are also priced differently (a cache read about a tenth of fresh input, writing it about a quarter more), so they are stored apart and only added up for display.
- **Attributed to the credential the run went out on**, not only to agent and task. An organisation holds several LLM contracts; without knowing which one paid for a run there is no per-credential limit, no utilisation, and no answer to whether a seat is too few or too many. See [`18-runtimes-capacity.md`](18-runtimes-capacity.md).
- **The figure is a list-price equivalent, and is labelled as one.** The runtime computes it from token counts at standard list prices. On a metered credential (an API key) that is what was billed; on a subscription seat it is what the same work *would* have cost through the API — the seat is paid for regardless. Deliberately no second cost model beside it: one figure, booked unchanged for every credential. It measures consumption comparably across both, it overstates spend on seats, and it overstates it in the harmless direction (agents look more expensive, not less). For an authoritative statement about money the provider's own billing view is the record. See [`18-runtimes-capacity.md`](18-runtimes-capacity.md).
- **Budget per agent** — a configurable cap; on exceeding it the agent is paused (kill switch, the running task goes back into the backlog). The cap has a **period** (`budget_period`), and is measured against the agent's cost within it:
  - **`lifetime`** (the default) — the agent's cumulative cost. Once passed, the agent stays paused until somebody raises the number or resumes it.
  - **`month`** — the cost since the start of the current calendar month, in server time (the clock a `täglich:` heartbeat runs on; there is no time zone per organisation). The pause carries the moment the next month begins (`budget_paused_until`), and the control plane's tick resumes the agent then. A calendar month rather than a rolling 30 days: it is what an invoice is read against, and it gives the allowance a date on which it is whole again — a rolling window would hand a paused agent back a little at a time, whenever an old run drops out of it.

  The same period exists for the guard-rail rule: `budget_limit` takes `{"usd": N, "period": "lifetime" | "month"}`, the period defaulting to `lifetime`. Every cap that applies — the agent's own and each rule — is checked against the spend of its own period; caps over different periods do not reduce to the smallest number, because 50 a month and 400 in total are both in force. When several are exceeded, the pause lifts only once all of their periods have renewed; an exceeded lifetime cap keeps it for good.

  **Only the budget's own pause lifts by itself.** Pulling or releasing the kill switch by hand clears `budget_paused_until`, so a person who has stopped an agent is not overruled by the calendar, and the fleet kill switch holds a budget-paused agent as well. At **80 % of a cap** in its period, a `cost` notice goes out once per period and cap (a changed cap re-arms it), so that the pause is not the first sign. `GET /agents/{id}` carries `budget_spent_usd`, the spend of the current period of the agent's own cap, and the cost bar shows it against the cap. A cap per run does not exist.
- **Idle is idle** — the cheap dispatch loop consumes (almost) nothing; the expensive runtime only runs in `working`. Sandboxes hibernate in `sleeping`/`blocked`.

Without these three mechanisms the bill scales away from you at the tenth agent.

## Notification mails

The admin view above answers everything — to somebody who is looking at it.
The platform's whole point is that agents work while nobody watches, so what
needs a person has to travel to them.

Four **classes**, because each has a different recipient and a different
urgency:

| Class | What it carries | Who is told |
|---|---|---|
| `decision` | an approval gate holding an agent still, an open point from a review ([`21`](21-operations-and-improvement.md)) | the responsible person, and whoever else the entry is delivered to because they may decide it ([`28`](28-team-surface.md)); the mail links to the entry in the conversation |
| `task` | a task ended — done or failed | the agent's owner. A task opened from a conversation also reports its outcome into that conversation, independent of this mail ([`28`](28-team-surface.md)) |
| `cost` | a budget cap that paused an agent or that 80 % of a cap is used, the fleet kill switch | org admin and controlling |
| `ops` | a runner that left, and what else the operation should know | org admin; system admin where it concerns the instance |

Three properties make the difference between a channel people read and one they
filter away:

- **Immediate, but damped.** An event is written down when it happens and sent
  a few minutes later, together with whatever joined it in that window. Ten
  tasks blocked by the same egress rule are one mail with ten lines. The window
  is per recipient *and* class, so a cost alert does not queue behind task
  results.
- **What resolves itself sends nothing.** Before a mail goes out the platform
  asks again whether the thing is still open. An approval decided two minutes
  after it was raised produces no mail — which is what makes the damping worth
  more than the delay it costs.
- **An outbox, not a channel.** Every event is a row with a state. A mail that
  could not go out because SMTP was down is still there afterwards; one that
  did go out does not go again after a restart. Sending happens before the row
  is marked, so a crash in between repeats a mail rather than losing it.

`task` is **off by default** — it is the class most likely to become noise, and
the one whose absence costs least. `decision` and `cost` are on, because their
absence is the reason this exists. Every person decides for themselves, per
class, on their account page; the setting belongs to the account and not to a
seat, so somebody working in two organisations answers the question once.

The mails need a mailer, which is instance configuration
([`FR-002`](../feature-requests/002-plattform-registrierung.md), *Platform →
E-mail*). Without one nothing is attempted and nothing is lost: the rows wait.

## The admin view

The platform views are **role-scoped** (see RBAC in [`09-enterprise-model.md`](09-enterprise-model.md)): an agent owner sees their agents, security/compliance the guard rails, the auditor the audit trail read-only, controlling the costs. In the respective view the human gets:

- **live status** of all agents (who is asleep, who is working, who is blocked),
- **backlog insight** (what sits in whose list),
- a **recording timeline** per agent/task,
- the **request log** of the target-system connection (Technology → Traffic),
- **alerts** from the supervisor and from triggered guard rails,
- a **cost dashboard** per agent and aggregated,
- **guard-rail administration** (global / role / agent, versioned),
- **conversations in the audit**: `auditor` and `org_admin` read and export conversations, the per-agent threads from before #440 included, read-only; outside the audit only a conversation's members read it ([`28-team-surface.md`](28-team-surface.md)),
- **controls**: kill switch, budget settings. Approvals are decided in the conversations, not here; the list of approvals stays readable for the audit, without a decision on it.

This view is what turns a collection of agents into a *manageable organisation*.
