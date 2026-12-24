<div align="center">

<img src="web/public/icon-192.png" alt="covey" width="88" />

# covey

**Die IT- und HR-Abteilung für KI-Agenten.**

Selbst gehostet. Betreibt Claude-Code- und Codex-Agenten im Unternehmen.<br/>
Jeder Agent bekommt seine eigene Sandbox, seine eigenen Zugänge und seinen eigenen Backlog.<br/>
Du verteilst die Arbeit, setzt die Grenzen und liest nach, was getan wurde.

[![covey.work](https://img.shields.io/badge/website-covey.work-cc7a5b)](https://covey.work)
[![CI](https://github.com/benjaminLedel/covey/actions/workflows/ci.yml/badge.svg)](https://github.com/benjaminLedel/covey/actions/workflows/ci.yml)
[![Coverage](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FbenjaminLedel%2Fcovey%2Fbadges%2Fcoverage.json)](https://github.com/benjaminLedel/covey/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/benjaminLedel/covey?color=1f883d)](https://github.com/benjaminLedel/covey/releases/latest)
[![Lizenz](https://img.shields.io/badge/lizenz-AGPL--3.0-336791)](LICENSE)

[Schnellstart](#schnellstart) · [Ein Rundgang](#ein-rundgang) · [Wie es funktioniert](#wie-es-funktioniert) · [Mitmachen](#mitmachen) · [Doku](https://covey.work/docs)

**Deutsch** · [English](README.md)

</div>

![Ein Rundgang durch covey](docs/assets/shots/tour.de.gif)

<a id="in-zwei-minuten-starten" name="in-zwei-minuten-starten"></a>

## Schnellstart

Du brauchst nur Docker. Kein Go, kein Node, kein lokales Postgres.

```bash
git clone https://github.com/benjaminLedel/covey.git && cd covey
cp .env.example .env
echo "COVEY_MASTER_KEY=$(openssl rand -hex 32)" >> .env
make sandbox-images-pull        # die Arbeitsplätze, in denen Agenten laufen
docker compose up -d --build    # Postgres + covey
```

Öffne **<http://localhost:8494>** und melde dich mit `admin@covey.local` / `covey-admin` an.

1. **Einrichtung:** Engine wählen (Claude Code oder Codex) und ihren Zugang eintragen. covey prüft den Zugang, bevor er gespeichert wird.
2. **Erster Agent:** unter *Neuer Agent → Ausschreibung* die Aufgabe in ein paar Sätzen beschreiben. Die Personalabteilung macht daraus eine Konfiguration, die du lesen und ändern kannst.
3. **Einstellen:** Der Entwurf wird zum Agenten, sobald du ihn einstellst. Gib ihm eine Aufgabe, oder lass ihn per Webhook oder Zeitplan wecken.

Die nächsten Schritte und eine Checkliste für den Produktivbetrieb stehen in der [Schnellstart-Anleitung](docs/en/getting-started/quickstart.md). Eine Installation sendet einmal am Tag ein paar anonyme Zahlen; `COVEY_TELEMETRY=off` schaltet das ab ([was genau gesendet wird](docs/en/operations/telemetry.md)).

## Was covey tut

Ein Agent in covey arbeitet wie ein Mitarbeiter. Er hat eine Identität, einen Arbeitsplatz und einen Backlog, und er berichtet an jemanden. Er schläft, bis ein Webhook, ein Zeitplan oder ein Mensch ihn weckt; ein untätiger Agent kostet deshalb nichts.

- **Support:** beobachtet eine Zammad- oder Zendesk-Queue, beantwortet, was er kann, und eskaliert den Rest.
- **Entwicklung:** nimmt ein Jira- oder GitLab-Issue, arbeitet im Repository und öffnet einen Merge Request.
- **QA:** klickt sich in einem headless Browser durch eine Web-App und meldet, was kaputt ist.

Worauf ein Agent zugreifen darf, entscheidet die Plattform, nicht der Prompt:

| | |
|---|---|
| 🧑‍💼 **Identität und Sandbox je Agent** | Ein eigener Container, ein dauerhaftes Home-Verzeichnis und eigene Zugänge. Dazu ein Platz im Organigramm neben den Menschen. |
| 🛡️ **Leitplanken und Freigaben** | Zentral erzwungen, außerhalb der Runtime, fail-closed. Kritische Aktionen warten auf einen Menschen. |
| 🔑 **Secrets-Broker** | Kein langlebiges Secret gelangt in eine Sandbox. Zugriff wird pro Lauf vermittelt, kurzlebig und eng begrenzt. |
| 🎥 **Aufzeichnung, Kosten, Not-Aus** | Jeder Lauf wird aufgezeichnet, mit Screenshots. Kosten werden je Agent und Modell gezählt. Ein Knopf stoppt alle Agenten der Organisation. |
| 🔌 **Zielsysteme als Plugins** | Jira, Confluence, GitLab, GitHub, Zammad, Zendesk, Salesforce, Microsoft 365, Teams, SharePoint, Nextcloud, Kubernetes, E-Mail, Browser und MCP. Jedes ist ein eigenes Modul auf einem [öffentlichen SDK](https://github.com/benjaminLedel/covey-plugin-sdk). |
| ⚙️ **Austauschbare Engines** | Claude Code, Codex, SevenCode und Seven AI hinter einem Daemon-Protokoll, je Agent gewählt. |
| 🧠 **Ein lesbares Gedächtnis** | Ein Wiki aus verlinkten Markdown-Seiten mit pgvector-Index. Du kannst es lesen und von Hand korrigieren. |
| 📱 **App für Desktop und Handy** | Mac, Windows, iPhone und Android, per QR-Code gekoppelt. Du bekommst eine Mitteilung, wenn ein Agent etwas fragt. Auf dem Mac kannst du Ordner mit einem Agenten teilen oder ihn auf dem eigenen Rechner arbeiten lassen. |
| 🏠 **Ein persönlicher Workspace** | Jedes Konto hat außerdem einen kleinen eigenen Bereich mit einem Assistenten und bis zu drei Agenten. Der Betreiber bezahlt die Modelle und legt ein Monatslimit fest. |
| 📦 **Ein Binary** | Frontend und Migrationen sind einkompiliert. `covey serve` starten, PostgreSQL daneben. |

**Stand:** benutzbar und jung. Die erste Version erschien im August 2026. [app.covey.work](https://app.covey.work) läuft auf `main` und wird bei jedem Push neu ausgerollt.

## Ein Rundgang

| | |
|---|---|
| ![Das Team](docs/assets/shots/team.de.jpg) | ![Ein Gespräch mit einem Agenten](docs/assets/shots/thread.de.jpg) |
| **Team:** alle, die für dich arbeiten, und was auf deine Entscheidung wartet. | **Gespräch:** mit einem Agenten sprechen, seine Fragen beantworten und seine Aktionen freigeben, an einer Stelle. |
| ![Agenten-Übersicht](docs/assets/shots/agents.de.jpg) | ![Der Backlog eines Agenten](docs/assets/shots/backlog.de.jpg) |
| **Belegschaft:** Zustand, Engine und Budget jedes Agenten. Darüber die Bewerbungen, die aufs Einstellen warten. | **Backlog:** Aufgaben als eigene Objekte auf einem Board mit deinen eigenen Spalten. |
| ![Organigramm](docs/assets/shots/org.de.jpg) | ![Das Gedächtnis eines Agenten](docs/assets/shots/memory.de.jpg) |
| **Organigramm:** Menschen und Agenten in einer Struktur. | **Gedächtnis:** was der Agent gelernt hat, lesbar und änderbar. |
| ![Kosten und Tokens](docs/assets/shots/costs.de.jpg) | |
| **Kosten:** Ausgaben über die Zeit, je Agent und je Modell. | |

## Wie es funktioniert

```mermaid
flowchart LR
    UI["Web · App · API"] --> CP

    subgraph CP["Control Plane (immer an)"]
        direction TB
        SCHED["Scheduler · Backlog · Organigramm"]
        GUARD["Leitplanken · Secrets-Broker"]
        OBS["Aufzeichnung · Kosten"]
    end

    subgraph DP["Data Plane (bei Bedarf)"]
        direction TB
        S1["Sandbox: coveyd + Engine"]
        S2["Sandbox: coveyd + Engine"]
    end

    CP <-->|Daemon-Protokoll| DP
    CP --> TS["Zielsysteme (Plugins)"]
    CP --- DB[("PostgreSQL + pgvector")]
```

- Die **Control Plane** ist ein Go-Binary mit eingebetteter React-Oberfläche. Sie hält den gesamten Zustand in PostgreSQL: Backlog, Rechte, Job-Queue, Gedächtnis und verschlüsselte Secrets.
- Die **Data Plane** besteht aus isolierten Containern, einer je wachem Agenten, jeder mit dauerhaftem Home. Ein kleiner Daemon (`coveyd`) darin spricht mit der Control Plane und startet die Engine. Sandboxes laufen auf demselben Host oder auf [entfernten Runnern](docs/en/operations/runner.md).
- Keycloak, Vault und Redis werden unterstützt, sind aber nie nötig. Jede Komponente hat einen eingebauten Standard.

Der vollständige Entwurf steht in [`spec/`](spec/README.md). Einstieg: [`spec/01-architecture.md`](spec/01-architecture.md).

<a id="installation" name="installation"></a>

### Im Ernstbetrieb

Ohne Docker Compose holt der Installer das Release-Binary für deine Plattform und prüft seine SHA-256-Summe:

```bash
curl -sSL https://raw.githubusercontent.com/benjaminLedel/covey/main/installer/install.sh | sh
```

Er installiert `covey` (den Server), `covey-runner` (Sandboxes auf einem anderen Host) oder beides (`--server`, `--runner`, `--all`). Der Server braucht außerdem PostgreSQL mit pgvector und Docker. Siehe [Deployment](docs/en/operations/deployment.md), [Upgrades](docs/en/operations/upgrade.md) und [Runner](docs/en/operations/runner.md).

## Mitmachen

Issues, Fragen und Pull Requests sind willkommen. Issues mit dem Label [good first issue](https://github.com/benjaminLedel/covey/labels/good%20first%20issue) eignen sich gut für den Einstieg.

**Einrichten** (Go 1.27+, Node 22+, Docker):

```bash
make dev-db       # Postgres mit pgvector auf Port 5433
make bootstrap    # bauen, migrieren, Organisation, Admin und Demo-Agent anlegen
make run          # http://localhost:8494
```

**Testen:**

```bash
make test               # go vet + Unit-Tests
make test-integration   # Ende zu Ende gegen die Dev-Datenbank (überspringt, wenn Port 5433 fehlt)
cd web && npm test      # Frontend
```

**Wo was liegt:**

| Pfad | Was dort ist |
|---|---|
| `cmd/covey/` | Der Server: `serve`, `migrate`, `bootstrap` |
| `cmd/coveyd/` | Der Daemon in jeder Sandbox |
| `cmd/covey-runner/` | Ein Runner, der Sandboxes auf einer anderen Maschine betreibt |
| `internal/` | Orchestrator, Backlog, Leitplanken, Secrets, Gedächtnis, HTTP-API, Plugin-Mechanik |
| `web/` | React + Vite + Tailwind, ins Binary eingebettet |
| `mobile/` | Die Flutter-App für Desktop und Handy |
| `migrations/` | SQL-Migrationen. Nur anhängen, nie eine bestehende ändern |
| `spec/`, `docs/` | Spezifikation und Dokumentation |
| `demo/` | Beispieldaten und das Werkzeug, das die Bilder oben aufnimmt |

**Vier Regeln, die eine Review-Runde sparen:**

- Verhaltensänderungen beginnen in [`spec/`](spec/). Bugfixes dürfen direkt als Pull Request kommen.
- Jeder neue Oberflächentext kommt in alle zehn Kataloge unter `web/src/locales/`.
- Kein langlebiges Secret kommt in eine Sandbox, und Leitplanken schlagen geschlossen fehl.
- `README.md` und `README.de.md` ändern sich gemeinsam.

Der Rest steht in [`CONTRIBUTING.md`](CONTRIBUTING.md). Sicherheitslücken bitte nach [`SECURITY.md`](SECURITY.md) melden und kein öffentliches Issue öffnen.

## Dokumentation

Die Dokumentation erscheint unter **[covey.work/docs](https://covey.work/docs)**. Ihre Quelle ist [`docs/`](docs/), sie lässt sich also per Pull Request ändern.

- [Schnellstart](docs/en/getting-started/quickstart.md) und [Dein erster Agent](docs/en/getting-started/first-agent.md)
- [Engines](docs/en/concepts/runtimes.md): was Claude Code, Codex, SevenCode und Seven AI jeweils brauchen
- Integrationen: [GitLab](docs/en/integrations/gitlab.md), [GitHub](docs/en/integrations/github.md), [Jira](docs/en/integrations/jira.md), [Zammad](docs/en/integrations/zammad.md), [Teams](docs/en/integrations/teams.md), [und weitere](docs/en/integrations/)
- Betrieb: [Deployment](docs/en/operations/deployment.md), [Upgrades](docs/en/operations/upgrade.md), [Runner](docs/en/operations/runner.md), [Arbeitsplätze](docs/en/operations/workplaces.md), [die App](docs/en/operations/apps.md)

## Lizenz

Copyright (C) 2026 Benjamin Ledel. covey ist freie Software unter der [GNU Affero General Public License v3.0](LICENSE).

Wer covey in der eigenen Organisation betreibt, wie auch immer konfiguriert, übernimmt damit keine Pflichten. Die AGPL greift erst, wenn du ein verändertes covey anderen über ein Netzwerk anbietest. Dann müssen diese Nutzer deinen veränderten Quellcode bekommen können.
