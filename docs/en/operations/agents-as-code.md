---
slug: agents-as-code
title: Agents as code
description: 'Keep an organisation in a repository: agents, departments, egress and guard rails as files, checked in a pull request and applied with one command.'
---

A directory describes an organisation, and `covey config apply` builds it:
agents with everything that belongs to them, departments, egress, guard rails,
skills and workflows. A second instance, a test organisation or a rebuild is
then one command, and a change is a pull request.

> Short version: write the files, check them with `covey config validate .`,
> look at the difference with `covey config plan .` and carry it out with
> `covey config apply .`. How a company runs this day to day:
> [Run covey from a repository](agents-repository.md).

## 1. Set up

The commands are in the `covey` binary and talk to an instance over its API.
They need its address and an [API key](api-keys.md), and neither the database
nor the master key:

```bash
export COVEY_URL=https://covey.example
export COVEY_TOKEN=covey_…
```

The key carries the rights of its seat. Guard rails, egress, target systems,
tool allowlists and secrets need `org_admin` or `security`; departments,
library skills and workflows need a role that manages agents. An `org_admin`
key can do all of it.

## 2. The directory

```
covey.yaml
agents/
  researcher/
    agent.yaml
    SOUL.md
    ACCESS.md
    HEARTBEAT.md
    skills/<name>/SKILL.md      skills of this agent
skills/<name>/SKILL.md          library skills
workflows/<slug>.yaml           workflows
```

A folder name below `agents/` is the agent's slug. Every `.md` file in it is a
config file of the agent, except `README.md`, which is there for people. Other
files and folders in the repository are ignored.

A working example is in
[`examples/organisation`](https://github.com/benjaminLedel/covey/tree/main/examples/organisation).

### covey.yaml

```yaml
kind: covey.org-config
version: 1
managed_by: https://git.example/acme/covey-config   # closes the interface, see below
description: We build bridges.
targets: [github, zammad]        # switched on; the plugin has to be installed
departments:
  - name: Support
    color: "#336699"
    leads: [team-lead, ada@example.org]   # an agent's slug or a person's e-mail
egress:
  hosts:                         # the base list for all agents
    - pattern: api.example.org
      note: company API
  templates:
    - name: docs
      hosts:
        - pattern: docs.example.org
guardrails:                      # for the whole organisation
  - rule_type: require_approval
    pattern: zammad:reply_external
service_images:                  # what may run beside a sandbox
  - pattern: postgres:*
```

### agent.yaml

Only `display_name` is required.

```yaml
display_name: Researcher
job_title: Market research
phone: "+49 30 1234"
responsibilities: Market reports and the figures in them
look: { plumage: blue, build: egg }   # the agent's bird
department: Research
supervisor: team-lead            # an agent's slug or a person's e-mail
runtime: claude-code
seat: Research contract          # the name of a seat on the instance
model: claude-sonnet-5
effort: high
independence: decide             # ask, decide or carry; empty: asks when in doubt
max_turns: 60
budget_usd: 50
budget_period: month             # or lifetime
warm_sandbox: false
sandbox_image: ""
runner_tags: []
services:
  - name: db
    image: postgres:16
    env: { POSTGRES_PASSWORD: test }     # fixtures only, never a real secret
webhook: false
stages:
  - name: Backlog
  - name: Done
guardrails:
  - rule_type: budget_limit
    params: { usd: 5, period: month }
secrets: [github_token]          # names of organisation secrets
library_skills: [source-check]
```

An unknown key is an error. A misspelt `budget_usd` would otherwise be an agent
without a budget.

## 3. The commands

| Command | What it does |
|---|---|
| `covey config validate <dir>` | Checks the files. Needs no instance and no key. |
| `covey config plan <dir>` | Shows what an apply would change. Changes nothing. |
| `covey config apply <dir>` | Shows the plan, asks, and carries it out. `-yes` answers the question. |
| `covey config export <dir>` | Writes an existing organisation as a directory, to move it into a repository once. `-force` writes over an existing one. |

```
$ covey config plan ./org
3 changes:
  ~ guard rail deny_system jira: switch on
  + agent researcher: arrives as a draft
  ~ agent support: SOUL.md, HEARTBEAT.md
Not in the directory, stays as it is:
  agent demo
```

For a scheduled check on a trusted branch, run
`covey config plan -detailed-exitcode ./org`. The output is unchanged.
Exit code `0` means no planned steps, `1` means the check failed and `2`
means there are changes to apply. Warnings and items kept on the instance
alone do not count as steps. Use the same `-prune` setting as your apply.
Without the flag both successful outcomes exit with `0`.

A run stops at the first refusal and says how far it came. What was done stays;
running it again continues.

## 4. What it leaves alone

- **What the directory does not mention.** Without `guardrails:` nothing is
  compared. `guardrails: []` says there are none.
- **What is there beyond the directory.** It is listed and stays. `-prune` on
  `plan` and `apply` removes it: hosts, guard rails, department leads, skills
  of an agent, assigned skills and secrets, config files, switched-on target
  systems. Changing a guard rail adds the new one beside the old one, and only
  `-prune` takes the old one away.
- **Whole objects.** Agents, departments, egress templates, library skills,
  workflows and board columns are never deleted. Do that in the interface.
- **`ACCESS.md` and `EGRESS.md` are the exception:** like in the editor, the
  file is the whole list. A line you remove is an access taken away. Without
  the file nothing changes.

## 5. What it cannot carry

- **Secrets and seats.** The directory names them. Create them on the instance
  first; what is missing is a warning, and a later run assigns it.
- **Hiring.** A new agent arrives as a draft and starts when somebody hires it.
- **People, sign-in, runners.** A person who has no seat on the instance is
  skipped with a warning.
- **Plugins.** `targets` switches on what is installed.
- The description of an existing department or egress template, which the API
  cannot change. The plan says so.

## 6. One place to change things

With `managed_by` an apply closes the configuration on the instance: only the
key it ran with changes it, and the interface points to the repository.
Without the line, repository and interface both write, and the next apply
overwrites what it finds different.

How a company sets that up, with pipelines for GitHub and GitLab:
[Run covey from a repository](agents-repository.md).

## 7. Let the instance read the repository

Instead of running the commands you can connect the repository in the interface.
Under **Organization → General**, at the *Technical* level, an `org_admin` enters
its address, the branch, the directory if it is not the root, and an access token.

- **The token** needs to read this one repository: on GitHub a fine-grained token
  with *Contents: read*, on GitLab a project access token with `read_api` and
  `read_repository`. A public repository needs none.
- **Look at changes** shows what `covey config plan` would show for the newest
  commit. Nothing is changed.
- **Apply** carries out exactly what was shown. If somebody pushed in the
  meantime, or the organisation changed, look at the new plan first.

The first apply closes the configuration in the interface, as `managed_by` does;
that key has no meaning here. **Disconnect** opens it again and leaves everything
that was applied. Nothing is removed that the repository does not name; for that
the command with `-prune` stays.

The instance does not follow the repository by itself yet. A pipeline does.
