---
slug: agents-repository
title: Run covey from a repository
description: 'One repository administers the whole organisation: a change is a pull request, the pipeline applies it, and the same settings are closed in the interface.'
---

A company keeps its agents in a repository of its own and administers covey
from there. Changes are reviewed as pull requests, the pipeline applies what is
merged, and in the interface the same settings are closed. What runs every day
stays in covey: hiring, tasks, approvals, conversations.

```
  pull request ──▶ validate ──▶ review ──▶ main ──▶ covey config apply ──▶ covey
```

What the files look like is on [Agents as code](agents-as-code.md). This page is
about setting it up and living with it.

> You need covey in a version that has `covey config apply` (after v0.19.0), and
> the same version of the binary in the pipeline.

## 1. Create the repository

Copy [`examples/organisation`](https://github.com/benjaminLedel/covey/tree/main/examples/organisation)
into a repository of your own and replace the example team with yours. The
pipelines are part of it.

Make the repository private. It holds no credentials, but it does say who works
on what and where your agents may connect.

An agent is a folder. This is a complete one:

```yaml
# agents/researcher/agent.yaml
display_name: Robin
job_title: Research
supervisor: lead
budget_usd: 50
budget_period: month
```

```markdown
<!-- agents/researcher/SOUL.md -->
# Research

## Role
You answer questions from the organisation with facts and their sources.

## Limits
- No claim without a source.
```

Check it on your machine, without an instance and without a key:

```bash
covey config validate .
```

What else a folder can hold is on
[Agents as code](agents-as-code.md#2-the-directory).

> **Moving an existing installation?** `covey config export ./covey-config`
> writes once what is there. After that the repository is the original, and
> nobody exports any more.

## 2. Create the key

The pipeline needs an API key of an `org_admin`. Give it a seat of its own
instead of a person's: a key ends with the seat it belongs to, and the audit log
then shows what came from the repository.

1. **Organization → Members:** create a member such as `covey-config` with the
   role `org_admin`.
2. Sign in as that member and create a key under **Account → API keys**.
3. Put it into the pipeline's secret store and nowhere else.

## 3. Set up the pipeline

**GitHub.** Under *Settings → Environments* create `covey`, limit it to the
branch `main` and store `COVEY_TOKEN` there as a secret. Store `COVEY_URL` and
`COVEY_VERSION` as variables of the repository.

**GitLab.** Under *Settings → CI/CD → Variables* store `COVEY_URL`,
`COVEY_VERSION` and `COVEY_TOKEN`, the last one masked and protected.

Both do the same: a pull request is only checked, without the key. The merge
into `main` runs

```bash
covey config apply -yes -prune .
```

`-prune` also takes back what was removed from the files. Without it a deleted
guard rail or host would stay on the instance.

## 4. Protect the repository

Whoever can change `main` changes the organisation with the rights of an
`org_admin`. Require a review for `main`, and for the files that grant access a
review by the people responsible for security. With GitHub's `CODEOWNERS`:

```
/covey.yaml                @example/security
/agents/**/ACCESS.md       @example/security
/agents/**/EGRESS.md       @example/security
/agents/**/agent.yaml      @example/security
/.github/                  @example/security
/get-covey.sh              @example/security
```

`agent.yaml` is in the list because it holds an agent's guard rails, budget and
the secrets it gets.

## 5. Close the interface

Look at the difference first:

```bash
export COVEY_URL=https://covey.example
export COVEY_TOKEN=covey_…
covey config plan -prune .
```

A new instance comes with a few guard rails of its own. The plan lists them with
a `-`: put the ones you want to keep into `covey.yaml`.

Then name the repository in `covey.yaml` and merge:

```yaml
managed_by: https://git.example/acme/covey-config
```

The apply that brings this line closes the configuration on the instance.
From then on only the key it ran with changes it. Everybody else gets a refusal
that names the repository, through the interface, through another API key and as
an agent alike. The pages stay readable and link to the repository.

| Closed in covey, changed in the repository | Stays in covey |
|---|---|
| Creating agents, their files, master data, budget, workplace, board | Hiring, stopping, waking and deleting agents |
| Access to target systems, egress, guard rails | Tasks, approvals, conversations, workflow runs |
| Departments, their leads, the place of agents | Members, their roles and place, sign-in |
| Skills and workflows | Memory, files in an agent's workspace, voices |
| Switching installed target systems on and off | Installing and connecting them |
| Which agent gets which secret | The secrets themselves, seats, runners, webhooks |

## 6. Living with it

**A change.** Edit, `covey config validate .`, pull request, merge. A new agent
arrives as a draft, and somebody hires it in covey.

**A new secret.** Store it in covey first, then name it in `agent.yaml`. In the
other order the apply warns, and the next one assigns it.

**Proposals.** covey Doctor and agents can still propose changes. Accepting is
closed: carry the change over into the repository and reject the proposal.

**Removing.** Deleting a folder does not delete the agent. Delete it in covey
as well. Departments, egress templates, library skills and workflows can be
deleted after opening the configuration (below).

**Several instances.** The same repository can build a test and a production
instance: two jobs with their own `COVEY_URL` and `COVEY_TOKEN`.

**Undoing.** Revert the commit. The apply brings back the earlier state.

## 7. When the repository is not there

- **Stopping always works.** Stopping an agent and the emergency stop for all
  of them are never closed.
- **Opening the interface.** An `org_admin` can do it at any time in the
  browser: **Organization → General → Open for editing here**. Bring the change
  into the repository afterwards, because the next apply closes the
  configuration again and overwrites what differs.
- **Replacing the key.** *Rotate* under **Account → API keys** keeps it the key
  that applies; store the new value in the pipeline. If it was deleted instead,
  the configuration stays closed. An `org_admin` opens it, and the next apply
  closes it for the new key.
- **Going back for good.** Set `managed_by: ""` and apply, or open it in the
  browser and switch the pipeline off.
