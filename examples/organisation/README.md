# Our agents

This repository describes our organisation in covey. A change is a pull
request, and what is merged is applied.

- `covey.yaml`: departments, network access, guard rails
- `agents/<name>/`: one folder per agent, `agent.yaml` for values and the
  Markdown files for how it works
- `skills/`: skills several agents share

Check a change before you push it: `covey config validate .`

How this works, and how to set it up:
[Run covey from a repository](https://github.com/benjaminLedel/covey/blob/main/docs/en/operations/agents-repository.md).
Once it is set up, `managed_by` in `covey.yaml` names this repository, and the
same settings are closed in covey itself.
