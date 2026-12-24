<div align="center">

<img src="web/public/icon-192.png" alt="covey" width="88" />

# covey

**The IT and HR department for AI agents.**

Self-hosted. Runs Claude Code and Codex agents inside a company.<br/>
Every agent gets its own sandbox, its own logins and its own backlog.<br/>
You hand out the work, set the limits, and read back what was done.

[![covey.work](https://img.shields.io/badge/website-covey.work-cc7a5b)](https://covey.work)
[![CI](https://github.com/benjaminLedel/covey/actions/workflows/ci.yml/badge.svg)](https://github.com/benjaminLedel/covey/actions/workflows/ci.yml)
[![Coverage](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FbenjaminLedel%2Fcovey%2Fbadges%2Fcoverage.json)](https://github.com/benjaminLedel/covey/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/benjaminLedel/covey?color=1f883d)](https://github.com/benjaminLedel/covey/releases/latest)
[![Licence](https://img.shields.io/badge/licence-AGPL--3.0-336791)](LICENSE)

[Quick start](#quick-start) · [A look around](#a-look-around) · [How it works](#how-it-works) · [Contributing](#contributing) · [Docs](https://covey.work/docs)

[Deutsch](README.de.md) · **English**

</div>

![A pass through covey](docs/assets/shots/tour.gif)

<a id="start-in-two-minutes" name="start-in-two-minutes"></a>

## Quick start

All you need is Docker. No Go, no Node, no local Postgres.

```bash
git clone https://github.com/benjaminLedel/covey.git && cd covey
cp .env.example .env
echo "COVEY_MASTER_KEY=$(openssl rand -hex 32)" >> .env
make sandbox-images-pull        # the workplaces agents run in
docker compose up -d --build    # Postgres + covey
```

Open **<http://localhost:8494>** and sign in as `admin@covey.local` / `covey-admin`.

1. **Setup:** pick an engine (Claude Code or Codex) and paste its credential. covey checks the credential before storing it.
2. **First agent:** go to *New agent → brief* and describe the job in a few sentences. The People department turns that into a configuration you can read and edit.
3. **Hire it:** the draft becomes an agent when you hire it. Give it a task, or let a webhook or a schedule wake it.

Next steps and a production checklist are in the [quickstart guide](docs/en/getting-started/quickstart.md). An installation sends a few anonymous counts once a day; `COVEY_TELEMETRY=off` switches that off ([what exactly is sent](docs/en/operations/telemetry.md)).

## What covey does

An agent in covey works like an employee. It has an identity, a workplace and a backlog, and it reports to someone. It sleeps until a webhook, a schedule or a person wakes it, so an idle agent costs nothing.

- **Support:** watches a Zammad or Zendesk queue, answers what it can and escalates the rest.
- **Development:** picks up a Jira or GitLab issue, works in the repository and opens a merge request.
- **QA:** clicks through a web app in a headless browser and files what breaks.

The platform, not the prompt, decides what an agent may reach:

| | |
|---|---|
| 🧑‍💼 **Identity and sandbox per agent** | Its own container, a persistent home directory and its own credentials. It also has a place in the org chart next to the humans. |
| 🛡️ **Guard rails and approvals** | Enforced centrally, outside the runtime, fail-closed. Critical actions wait for a human. |
| 🔑 **Secrets broker** | No long-lived secret enters a sandbox. Access is brokered per run, short-lived and scoped. |
| 🎥 **Recording, cost, kill switch** | Every run is recorded, with screenshots. Cost is counted per agent and model. One button stops every agent in the organisation. |
| 🔌 **Target systems as plugins** | Jira, Confluence, GitLab, GitHub, Zammad, Zendesk, Salesforce, Microsoft 365, Teams, SharePoint, Nextcloud, Kubernetes, email, browser and MCP. Each is a separate module built on a [public SDK](https://github.com/benjaminLedel/covey-plugin-sdk). |
| ⚙️ **Swappable engines** | Claude Code, Codex, SevenCode and Seven AI behind one daemon protocol, chosen per agent. |
| 🧠 **Memory you can read** | A wiki of linked Markdown pages with a pgvector index. You can read and correct it by hand. |
| 📱 **Desktop and mobile app** | Mac, Windows, iPhone and Android, paired by QR code. You get a notification when an agent asks something. On a Mac you can share folders with an agent or let it work on your own computer. |
| 🏠 **A personal workspace** | Every account also has a small space of its own with an assistant and up to three agents. The operator pays for the models and sets a monthly limit. |
| 📦 **One binary** | The frontend and the migrations are compiled in. Run `covey serve` with PostgreSQL next to it. |

**Status:** usable and young. The first release was in August 2026. [app.covey.work](https://app.covey.work) runs `main` and is redeployed on every push.

## A look around

| | |
|---|---|
| ![The team](docs/assets/shots/team.jpg) | ![A conversation with an agent](docs/assets/shots/thread.jpg) |
| **Team:** everyone who works for you, and what is waiting for your decision. | **Conversation:** talk to an agent, answer its questions and approve its actions in one place. |
| ![Agent overview](docs/assets/shots/agents.jpg) | ![An agent's backlog](docs/assets/shots/backlog.jpg) |
| **Workforce:** state, engine and budget of every agent. Above them are the applications waiting to be hired. | **Backlog:** tasks as first-class objects on a board with your own columns. |
| ![Org chart](docs/assets/shots/org.jpg) | ![An agent's memory](docs/assets/shots/memory.jpg) |
| **Org chart:** humans and agents in one structure. | **Memory:** what the agent has learned, readable and editable. |
| ![Cost and tokens](docs/assets/shots/costs.jpg) | |
| **Cost:** spend over time, per agent and per model. | |

## How it works

```mermaid
flowchart LR
    UI["Web UI · App · API"] --> CP

    subgraph CP["Control plane (always on)"]
        direction TB
        SCHED["Scheduler · Backlog · Org chart"]
        GUARD["Guard rails · Secrets broker"]
        OBS["Recording · Cost"]
    end

    subgraph DP["Data plane (on demand)"]
        direction TB
        S1["Sandbox: coveyd + engine"]
        S2["Sandbox: coveyd + engine"]
    end

    CP <-->|daemon protocol| DP
    CP --> TS["Target systems (plugins)"]
    CP --- DB[("PostgreSQL + pgvector")]
```

- The **control plane** is one Go binary with the React UI embedded. It holds all state in PostgreSQL: backlog, permissions, job queue, memory and encrypted secrets.
- The **data plane** is a set of isolated containers, one per awake agent, each with a persistent home. A small daemon (`coveyd`) inside talks to the control plane and starts the engine. Sandboxes can run on the same host or on [remote runners](docs/en/operations/runner.md).
- Keycloak, Vault and Redis are supported but never required. Every component has a built-in default.

The full design is in [`spec/`](spec/README.md). Start with [`spec/01-architecture.md`](spec/01-architecture.md).

<a id="install" name="install"></a>

### Running it for real

Without Docker Compose, the installer fetches the release binary for your platform and checks its SHA-256:

```bash
curl -sSL https://raw.githubusercontent.com/benjaminLedel/covey/main/installer/install.sh | sh
```

It installs `covey` (the server), `covey-runner` (sandboxes on another host) or both (`--server`, `--runner`, `--all`). The server also needs PostgreSQL with pgvector and Docker. See [deployment](docs/en/operations/deployment.md), [upgrades](docs/en/operations/upgrade.md) and [runners](docs/en/operations/runner.md).

## Contributing

Issues, questions and pull requests are welcome. Issues labelled [good first issue](https://github.com/benjaminLedel/covey/labels/good%20first%20issue) are a good place to start.

**Set up** (Go 1.27+, Node 22+, Docker):

```bash
make dev-db       # Postgres with pgvector on port 5433
make bootstrap    # build, migrate, create the org, the admin and a demo agent
make run          # http://localhost:8494
```

**Test:**

```bash
make test               # go vet + unit tests
make test-integration   # end to end against the dev database (skips if port 5433 is down)
cd web && npm test      # frontend
```

**Find your way around:**

| Path | What is there |
|---|---|
| `cmd/covey/` | The server: `serve`, `migrate`, `bootstrap` |
| `cmd/coveyd/` | The daemon inside each sandbox |
| `cmd/covey-runner/` | A runner that hosts sandboxes on another machine |
| `internal/` | Orchestrator, backlog, guard rails, secrets, memory, HTTP API, plugin machinery |
| `web/` | React + Vite + Tailwind UI, embedded into the binary |
| `mobile/` | The Flutter app for desktop and phones |
| `migrations/` | SQL migrations. Append only, never edit an existing one |
| `spec/`, `docs/` | The specification and the documentation |
| `demo/` | Seed data and the tool that records the images above |

**Four rules that save a review round:**

- Behaviour changes start in [`spec/`](spec/). Bug fixes can go straight to a pull request.
- Every new UI string goes into all ten catalogues in `web/src/locales/`.
- No long-lived secret ever goes into a sandbox, and guard rails fail closed.
- `README.md` and `README.de.md` change together.

The rest is in [`CONTRIBUTING.md`](CONTRIBUTING.md). For security issues, please follow [`SECURITY.md`](SECURITY.md) and do not open a public issue.

## Documentation

The documentation is published at **[covey.work/docs](https://covey.work/docs)**. Its source is [`docs/`](docs/), so it can be changed by pull request.

- [Quickstart](docs/en/getting-started/quickstart.md) and [your first agent](docs/en/getting-started/first-agent.md)
- [Engines](docs/en/concepts/runtimes.md): what Claude Code, Codex, SevenCode and Seven AI each need
- Integrations: [GitLab](docs/en/integrations/gitlab.md), [GitHub](docs/en/integrations/github.md), [Jira](docs/en/integrations/jira.md), [Zammad](docs/en/integrations/zammad.md), [Teams](docs/en/integrations/teams.md), [and more](docs/en/integrations/)
- Operations: [deployment](docs/en/operations/deployment.md), [upgrades](docs/en/operations/upgrade.md), [runners](docs/en/operations/runner.md), [workplaces](docs/en/operations/workplaces.md), [the app](docs/en/operations/apps.md)

## Licence

Copyright (C) 2026 Benjamin Ledel. covey is free software under the [GNU Affero General Public License v3.0](LICENSE).

Running covey inside your own organisation, configured however you like, places no obligations on you. The AGPL only applies if you offer a modified covey to others over a network. Then those users must be able to get your modified source code.
