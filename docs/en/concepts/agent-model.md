---
slug: agent-model
title: The agent model
description: 'What makes up a covey agent: its own identity, an isolated sandbox with a persistent home, versioned behaviour in SOUL.md, and compute only on demand.'
faq:
  - q: Does an agent keep its files between runs?
    a: Yes. The container is ephemeral, the home is not — it is mounted as a volume and survives every restart. A cloned repository, a downloaded file or a note is still there at the next wake.
  - q: Can one agent task another?
    a: 'Through the org chart and the backlog: an agent can create a task for another and wait for its result instead of doing what somebody else is responsible for. Escalation upwards goes to a human.'
  - q: What is a warm sandbox?
    a: A container that stays up between two wakes so the next run does not start cold. Useful for agents woken every few minutes; unnecessary for one that works three times a day.
---

# The agent model

An agent is not a prompt and not a chat history. It is an entity that persists when nobody is looking: with an identity, a workplace, access, memory and behaviour versioned as code.

## Identity

Every agent has its own identity in the platform — not that of the human who created it. Its access hangs off it, so does its place in the org chart and every trace it leaves. Optionally it gets its own email address, and then a target system sees it for what it is: a sender with a name.

That is the difference from a script running under an administrator's account. When somebody later asks who wrote this comment, there is an answer.

## The first day

An agent carries the moment it was hired. Without one it is a **draft**: created, configurable, visible in the org chart — and not working. No dispatch, no heartbeat, no live webhook, no sandbox, no cost. Tasks may still sit in its backlog and start on the first day.

The kill switch would have been technically sufficient, but it would put two different facts in the same field: "this one was stopped" and "this one has not started yet". And hiring is not a flag but a moment in time — it later sits in the employee profile next to a human's.

That is how every agent comes about that nobody wrote by hand: from a template, from a bundle import, and above all where an *agent* drafts the agent. Hiring stays a human act; there is no action for it that an agent could call.

## Sandbox with a persistent home

Work happens in a container that is created for the wake and disappears afterwards. What stays is `/home/agent`: cloned repositories, downloaded attachments, notes, the agent's wiki pages. On the next run it finds its workplace as it left it — the machine around it is new.

The workplace is browsable in the UI: look through it, drop in a template, edit a file, pull a selection out as a ZIP. Also while the agent sleeps, because the home lives on disk and not in the container.

## Behaviour as code

`SOUL.md`, `PLAYBOOKS.md`, `CAPABILITIES.md`, `ACCESS.md`, `HEARTBEAT.md`, `ORG.md` — six files, versioned, with history and rollback. A change in behaviour is therefore something you can read, review and take back, not a deployment.

A whole organisation can live in a repository this way: see [Agents as code](../operations/agents-as-code.md).

**From the chat (trial).** With the organisation setting *draft configuration changes from the chat* on (off by default, beside the triage switch), a wish like "check the inbox only every two hours" written to an agent does not become a task. The agent drafts the change with the same config assistant the agent page offers and posts it into the conversation as a card: the diff per file, why, and a note when it widens access. Nothing is in effect yet. Only somebody who may change the agent — its owner, an org admin, and for `ACCESS.md` or `EGRESS.md` only org admin or security — can accept it, and accepting it is the same as on the agent page: a new version in the history, with the same checks. Everybody else sees whom it waits for.

### How independently it works

A slider in the agent's profile says how much it decides by itself before it asks:

| Position | What the agent does |
|---|---|
| Asks early | asks before every decision that is not in the task |
| Asks when in doubt | the default |
| Decides by itself | takes the obvious choice and says in the result what was decided and why; asks only where a mistake would be hard to undo |
| Very independent | carries the work through and asks only when it cannot go on at all |

A change applies from the next run. The position is about questions and nothing else: approvals, budget and access are enforced outside the model and stay as they are on every level. A rule in the agent's own instructions that is more specific wins. Beside the slider stands how many questions stopped the agent's work in the last 30 days.

## Skills: procedures loaded on demand

The six files sit in every run in full. A **skill** does not: it is a folder with a `SKILL.md` and whatever else belongs to it — reference tables, templates, scripts, images. Only its description is always in view; the rest is read when a task calls for it. A skill belongs to one agent, or sits in the organisation's library and reaches an agent once it is linked to it.

Skills follow the open [Agent Skills format](https://agentskills.io/specification), so a skill published for another agent product works in covey as it is. *Skills → Import* (or *Import* on an agent's skills tab) takes a zip file or a link to a GitHub or GitLab repository or folder, checks every skill in it, and stores the ones you tick — or none, if one does not hold up. Licence, requirements, pre-approved tools and further details sit under *Advanced* in the editor. To check skills before they reach covey — in a repository's CI, say — run `covey skills validate <folder>`; it needs neither database nor key.

## Serial before parallel

An agent handles one task at a time. That is a decision, not a limitation: two concurrent runs of the same agent would fight over the same home and the same state, and the resulting bug would not reproduce. Throughput comes from more agents.

## Always reachable, compute only on demand

"Always-on" is a property of the experience, not of the bill. A cheap dispatch loop keeps the agent reachable; the expensive part — container, model — runs only when there is work. An agent in state `sleeping` costs nothing but a row in the database.

For work where startup time matters, a **warm sandbox** can be switched on: the container stays up between two wakes. It costs memory and saves seconds — a deliberate trade-off, not a default.

## Limits the agent cannot move

`max_turns` bounds how many steps a run may take, a budget bounds what it may cost, guard-rails bound what it may do. All three sit outside the model — they are not in the prompt and cannot be argued away.

## Next

- [Backlog & lifecycle](backlog-and-lifecycle.md) — the states and who changes them
- [The wiki memory](memory.md) — what the agent keeps
- [Guard-rails & control](guard-rails.md) — where the platform steps in
