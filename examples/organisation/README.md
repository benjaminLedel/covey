# Our agents

This repository describes our agents and the rules they work under. It is where
we change them: a change is a pull request, and what is merged is applied to
[covey](https://github.com/benjaminLedel/covey).

| Path | What it is |
|---|---|
| `covey.yaml` | Departments, network access, guard rails |
| `agents/<name>/agent.yaml` | Job, supervisor, budget, skills of one agent |
| `agents/<name>/SOUL.md` | Its role and limits, in plain words |
| `agents/<name>/PLAYBOOKS.md` | How it does its recurring work |
| `agents/<name>/HEARTBEAT.md` | What it does on a schedule |
| `agents/<name>/ACCESS.md` | Which systems it may use |
| `skills/<name>/` | Skills several agents share |
| `workflows/<name>.yaml` | How a case passes from one to the next |

The example is a small editorial team: a lead, a researcher and an editor.
Replace it with your own.

## Add an agent

1. Create `agents/<name>/` with an `agent.yaml` (only `display_name` is
   required) and a `SOUL.md`.
2. Check it: `covey config validate .`
3. Open a pull request. After the merge the agent arrives in covey as a draft,
   and somebody hires it there.

## Set up

The pipelines for GitHub (`.github/workflows/covey.yml`) and GitLab
(`.gitlab-ci.yml`) are here; delete the one you do not need. They do nothing
until `COVEY_VERSION` is set. What to store where, and how to close the same
settings in covey, is in the guide
[Run covey from a repository](https://github.com/benjaminLedel/covey/blob/main/docs/en/operations/agents-repository.md).

No passwords and no tokens belong in here. The files name a secret, covey holds
its value.
