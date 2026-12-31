---
slug: operations
title: Operations & deployment
description: 'Running covey: one binary plus Postgres, port 8494, migrations at startup, HTTPS through a reverse proxy, egress isolation, backups and updates without ceremony.'
faq:
  - q: How much memory does a covey server need?
    a: 'The control plane itself is frugal — a Go process next to Postgres. The demand comes from the sandboxes: each runs a Node runtime, plus chromium for browser work. Size by the number of agents awake at once, not by the number created.'
  - q: Can I put covey behind a reverse proxy?
    a: Yes, that is the intended route for HTTPS. The one thing to get right is not setting `COVEY_PUBLIC_URL` to the public domain when the sandboxes cannot reach it — that variable points inwards.
  - q: How do I update without losing data?
    a: Swap the binary or image and restart; migrations run at startup and are guarded against concurrent starts. Back up the database first, and keep the master key anyway. Afterwards run `covey config lint`.
  - q: Does covey run without internet access?
    a: The platform does. The agents need the model endpoint — with hard egress isolation the proxy sits in front and lets exactly the allowed hosts through. A self-hosted embedding service additionally keeps wiki search in the building.
---

# Operations & deployment

covey is deliberately boring to run: one process, one database, one port. Everything beyond that is optional.

## What runs

- **covey** — the control plane, listening on **8494** (API, interface, daemon WebSocket)
- **PostgreSQL** with `pgvector` — state, queue, memory, secrets
- **Docker** — for the sandboxes, started through the host's socket
- optionally **covey-runner** — when the data plane should span several machines

Migrations run automatically at startup, guarded by an advisory lock; two instances starting at once do not migrate against each other.

## Keeping the addresses apart

Two variables look alike and mean opposite things:

- `COVEY_PUBLIC_URL` points **inwards** — the address at which the **sandboxes** reach the control plane. Put the website's domain here and the containers dial back over the open network and fail at the egress allowlist.
- `COVEY_SITE_URL` points **outwards** — the copyable webhook and trigger URLs, the address in the downloadable skill, the links in the mails the installation sends. Leaving it empty is the normal case; the server derives it from the request. The `site.url` setting (*Installation → Settings*) says the same thing from inside the product and takes precedence. Mails need one of the two: the notification loop has no request to fall back on, and password-reset and confirmation mails are built on a configured address only, never on the request's `Host` header, so without one they are not sent ([mail](mail.md)).

At startup covey warns when these two roles look swapped.

## App links

Only for an installation that ships the covey app under its own host — app.covey.work does, a self-hosted instance normally does not. When set, covey serves `/.well-known/apple-app-site-association` and `/.well-known/assetlinks.json`, and iOS and Android open `/pair` (the pairing QR code) and `/team/<id>` (a thread) in the app instead of the browser. Unset, both files answer 404 and nothing changes.

- `COVEY_APPLE_APP_ID` — `<TEAM ID>.<bundle id>`, e.g. `ABCDE12345.work.covey.coveyMobile`
- `COVEY_ANDROID_CERT_SHA256` — the SHA-256 fingerprints of the app's signing certificates, comma-separated
- `COVEY_ANDROID_APP_PACKAGE` — the package name; default `work.covey.covey_mobile`

## Speech model

The app's dictation and meeting notes are recognised on the device with sherpa-onnx; the model comes from the instance. At startup covey fetches the default model once from pinned addresses on Hugging Face, verifies every file against a pinned SHA-256 and keeps it under `COVEY_DATA_DIR/models/<name>/`. Apps download it from `/api/v1/speech/model/file` the first time somebody dictates.

- `COVEY_SPEECH_MODEL` — the default: `parakeet` (NVIDIA Parakeet TDT 0.6B v3, 670 MB, CC-BY-4.0: 25 European languages), `sensevoice` (FunASR SenseVoice Small, 240 MB, FunASR model licence: Chinese, Cantonese, Japanese, Korean, English) or `off`
- `COVEY_SPEECH_MODELS` — the further models a person may pick in the app's settings, comma-separated; default `parakeet,sensevoice`. Each is fetched the first time somebody picks it. With the app in Chinese, Japanese or Korean and no model picked, the app takes `sensevoice`.

Both models detect the language themselves. Beside the speech model the instance offers two small ones the app fetches when it needs them, both from the sherpa-onnx releases on GitHub, pinned the same way: the speaker model that tells a meeting's voices apart (`titanet`, 40 MB) and Silero's voice detector that cuts a call's turns (`silero`, 643 KB, MIT). Without internet access, place the model's files in `COVEY_DATA_DIR/models/<name>/` yourself; they are verified the same way, and a file with another digest is removed rather than served.

## Voice provider

A call speaks an agent's replies through the organisation's voice provider, the one source of covey's voices: any OpenAI-compatible speech server (`/v1/audio/speech`, and `/v1/audio/transcriptions` if recognition is wanted there). Set it under **Administration → Voice provider**: base URL, default model and voice, and the key, which is kept as the organisation secret `voice_provider_key` and never shown again. **Test** has the provider speak one sentence with the saved settings and says whether it worked; no audio is kept. An organisation that already holds a Seven AI token for its engine (`educa_seat_token` or `educa_api_token`) speaks through Seven AI without this setting, at `COVEY_EDUCA_BASE_URL` in the control plane's environment or the hosted `https://api.educaai.de`. Without either, and while the provider cannot be reached, the Mac speaks with its own synthesis and the call says so. The apps never reach the provider; the control plane asks it for them, 30 requests a minute per seat. Recognising calls at the provider is a separate switch, off by default: turned on, the audio of each turn leaves the device for that server.

## Push notifications

Every new message in a conversation is announced to the conversation's people — not to whoever wrote it, not to whoever muted the conversation, and not to anybody who has already read past it. That covers what an agent answers, and what a task opened in that conversation reports back: its result, its error, its question. A task from anywhere else (the backlog, a webhook, a heartbeat) announces nothing, except a question it parks on, which goes into the direct conversation of the agent with its human supervisor and is announced to them. The iPhone and Android apps receive them through Firebase Cloud Messaging, which passes an iPhone's notification on to Apple; the Mac app shows them itself while it runs. The Windows app gets none. Where each app comes from and how it is paired: [The covey app](apps.md).

Google delivers to the app only for whoever holds a service account of the app's Firebase project, and Firebase reaches the iPhone only with the APNs key that whoever ships the app has uploaded to that project (Firebase console, Project settings, Cloud Messaging, Apple app configuration). The instance itself needs no Apple key. It is configured under **Administration → Platform**, tab **Push**, by an installation administrator, and a change applies within seconds, without a restart:

- **Directly**, with a service account of your own: its JSON key (Firebase console, Project settings, Service accounts) is uploaded on that page, checked, and stored sealed with the master key; the page names its project and account, never the key. Uploading does not switch the mode by itself — choose **Directly** and save. This only works for apps built with that project's `google-services.json` and `GoogleService-Info.plist`. **Test** asks Google for an access token with the stored account; it proves the account, not the APNs key, which only the first notification to an iPhone does.
- **Through a relay**, without an account: the relay (default `https://app.covey.work`, which holds the service account of the project's app builds) receives the notification and passes it to Firebase. This is the mode an installation starts in when nothing is configured. An instance that sends directly becomes such a relay for others with **Relay for other installations**; it accepts only the notification's fixed fields, bounded in length and limited per address.
- **Off**: nothing is sent; the apps show what is new when they are opened.

For an installation configured as code, the environment gives the defaults, and a value set on the page wins: `COVEY_FCM_CREDENTIALS_FILE` (the service account's JSON), `COVEY_PUSH_RELAY` (the relay; `off` switches push off unless there is an account), `COVEY_PUSH_RELAY_ACCEPT=true` (relay for others). The same keys are settings (`push.mode`, `push.relay_url`, `push.relay_accept`, `push.fcm_credentials`) and can be set with `covey settings`. While nobody has chosen a mode, a service account (from the file or uploaded on the page) means direct, and an instance whose relay is its own `COVEY_PUBLIC_URL` sends directly instead of to itself. A relay address that is the instance's own is refused, and the page and `covey doctor` say when push cannot work as configured.

By default a notification says only who did what ("Bea has a question"), in the device's language, and nothing of the content leaves the instance: what travels is the device's token, the agent's name and the kind of event, the unread count, the agent's id and the chosen sound. Under **Administration → Settings**, tab **Profile**, card **Push notifications**, an organisation can include the first line of what was said. It then passes through Google, Apple and, where used, the relay.

## Personal workspaces

Every account has a workspace of its own beside its organisations, with an assistant and room for three agents. You pay for the models, so it starts with a limit of $0 and nothing runs until you decide otherwise. Under **Installation → Workspaces**:

- Under **Model access → Service**, choose an Anthropic API key, a compatible service or a Claude subscription. **Personal Claude subscription** opens only the workspace of the person who saved the token.
- If Anthropic has explicitly authorised shared use, choose **Shared Claude subscription**, enter the token for that purpose and click **Save**. All personal workspaces then reach the model through covey. The token stays on the server. An existing personal token is never copied over automatically. Click **Remove** to end shared access.
- **Limit per person**, in dollars a month, for everybody and, where needed, for one person. When it is used up, that person's agents wait until the first of the month.
- **Limit for everybody together:** what all workspaces without a limit of their own may use in a month. When it is reached, their agents wait until the first of the month; whoever has a limit of their own goes on. What deleted accounts used stays counted. Empty, which is the default, there is no such limit.
- **Number of agents** for one person; without one, three apply.
- **Upgrade requests:** an e-mail address. With one, every workspace has an *Upgrade* button that mails you what the person needs, once a week at most. You answer and set the limit and the number of agents. Empty, which is the default, there is no button.
- **The switch** that takes workspaces away for the installation. What is in them is kept.

You see the consumption and the number of agents, not the content. *Look in* is for emergencies: it asks for a reason, opens the workspace for an hour, to read, and tells the person.

The agents of a workspace reach the public internet and no private addresses. At the cooperative egress level that binds only programs that use the proxy, so choose the hard level before you offer workspaces to people you do not trust (see [Egress isolation](#egress-isolation)).

### Letting anybody register

An installation takes no registrations until you say so. With `signup.mode` on `open`, under **Installation → Settings**, anybody can create an account, in the browser and in the app; with `waitlist` they need a code. Whoever registers confirms their address and gets a personal workspace, no organisation. The mode can only be changed after a test mail has gone through (see [Mail](mail.md)).

Before you open it: set the limit per person and the limit for everybody together, since every new account may spend the first and only the second bounds the sum, and choose the hard egress level.

### Inviting people into an organisation

Under **Administration → Members**, *Invite* mails somebody a link into the organisation, with the role you choose. The person signs in or creates an account and accepts; until then they have no access. The link is valid for seven days and works once. Open invitations stand below the members, where you send them again or withdraw them. Whoever signs in with the invited address finds the invitation without the link too, in the browser and in the app's settings.

This needs [mail](mail.md) and `site.url`. Where `signup.mode` is `off`, only somebody who already has an account can accept; for everybody else there is *Add person*.

### Signing in with Apple and Google

Off until you register covey with the provider and enter what it gives you under **Installation → Settings**. The page shows the redirect address to enter there. `site.url` has to be set, and Apple takes only https and no `localhost`.

- **Apple** (needs the Apple Developer Program): an App ID with *Sign in with Apple*, a Services ID that belongs to it, with your domain and the redirect address, and a key with *Sign in with Apple*. You enter the Services ID, the team ID, the key ID and the content of the `.p8` file, which Apple lets you download once. For mail to people who hide their address, register covey's sender address there under *Sign in with Apple for Email Communication*.
- **Google:** an OAuth client of the type *web application* in the Google Cloud console. It may be the one people connect their accounts with; then add this redirect address to it.

Who gets in:

- Whoever has an account connects Apple or Google in their profile and signs in with it from then on. Where the provider runs the mailbox itself (iCloud, Gmail, Google Workspace), an account with the same address is found without that step. System administrators always connect it themselves.
- Nobody new gets in unless `signup.mode` is `open`. With `waitlist` the registration by code stays the only way.
- An address whose organisation requires single sign-on keeps signing in there.
- The app offers the same providers on its first screen, with nothing further to set up: it opens the instance's sign-in in a window of the system or in the browser and receives an API key of its own, listed under **Profile & Settings** and revocable there.
- When somebody disconnects Apple or deletes their account, covey revokes the sign-in at Apple.

## HTTPS

A reverse proxy in front, TLS terminated there, `COVEY_PUBLIC_URL` and `COVEY_SITE_URL` set accordingly. The secure cookie then switches itself on. For the database, `sslmode=require` or higher.

URLs an organisation configures — a target system's base URL, an MCP server, the voice provider — are fetched by the control plane, and it refuses loopback, link-local and multicast destinations for them, checked at the moment of connecting. If the control plane goes out through an HTTP proxy of its own (`HTTPS_PROXY`), the destination is checked before the proxy is asked; a name only the proxy can resolve is left to the proxy. Private ranges stay reachable for a self-hosted target in the company network. A target that genuinely runs on the same host, such as a local demo double, is allowed with `COVEY_OUTBOUND_ALLOW` (addresses or CIDRs, comma-separated).

## Egress isolation

On by default with the docker provider: a sandbox reaches only the hosts on its agent's allowlist — the organisation's base list (seeded with `api.anthropic.com`), the assigned templates and the agent's own hosts. `COVEY_EGRESS_ENFORCE=false` switches it off; the lists are then kept but not applied, and `covey serve` and `covey doctor` say so. A provider that cannot enforce says the same instead of running open. `GET /api/v1/egress` answers with `enforced` whether it applies on this instance.

Two levels, and only the second one stops exfiltration.

- **Cooperative** (`COVEY_EGRESS_ISOLATION=proxy`, the default): the sandbox is *told* to use a proxy that enforces the allowlist (`HTTP_PROXY`/`HTTPS_PROXY`). Tools that honour the variables stay on the list. Nothing prevents a direct connection: an agent — or code it runs — that opens a socket to an address of its choosing gets out, and the allowlist never sees it. This mode keeps well-behaved traffic in line; it **does not stop a sandbox from sending data elsewhere**.
- **Hard** (`COVEY_EGRESS_ISOLATION=network`): the sandbox sits on an internal docker network without a route to the internet, and the proxy container is its only way out. A direct connection has nowhere to go. This is the mode to run when the allowlist is meant as a boundary. It needs `COVEY_PUBLIC_URL` over https and an image for the proxy container: `covey-egress:latest` (`make egress-image`), or whatever `COVEY_EGRESS_PROXY_IMAGE` names. Covey's own image serves, and `docker-compose.deploy.yml` uses it. The Compose files pass the variable on from the `.env`.

Node programs ignore the proxy variables unless told otherwise, so every sandbox with a proxy also gets `NODE_USE_ENV_PROXY=1` (Node 22.21, 24.5 or later). The JVM has settings of its own. At the hard level a sandbox gets them for Gradle, wrapper included, in `GRADLE_OPTS`; an engine variable of that name replaces them. Maven and other Java programs have to be configured, or they reach nothing there.

`covey doctor` says which of the two is in effect.

The proxy checks the address an allowed name resolves to, at the moment of connecting, and refuses loopback, link-local and multicast destinations — so a name whose DNS answer changes cannot lead a sandbox to the host's own services or to the cloud metadata endpoint. Private ranges stay reachable for allowlisted internal hosts. `COVEY_OUTBOUND_ALLOW` names the exceptions here as well; at the hard level covey passes it on to the proxy container.

The cooperative proxy runs inside the covey process. When covey itself runs in a container, the sandboxes reach it only through a published port: `COVEY_EGRESS_LISTEN_ADDR` fixes its address, and the host has to publish the same port. The compose files do both (`:8495`, `8495:8495`). Without a sandbox's own token the proxy answers 407.

A remote runner applies the same settings on its own host — see [Runners](runner.md#egress-on-a-runner-host).

Upgrading an installation that ran with open egress: see [Upgrading](upgrade.md).

## Sandbox limits

A sandbox starts with every capability dropped, with `no-new-privileges` (a setuid binary in the image no longer leads to root) and with a limit of 4096 processes and threads, so one sandbox cannot exhaust the host's process table for the others. The workplace images run as the non-root user `agent` and need no capability. An image of your own has to do the same: one that starts as root and switches user, as many database images do, does not start as a sandbox. The services beside a sandbox are not restricted this way.

A memory limit per sandbox is off by default. `COVEY_SANDBOX_MEMORY` sets one in docker's notation (`4g`, `512m`); a remote runner reads the variable on its own host. The Compose installation (`docker-compose.deploy.yml`) sets `8g`, because there the sandboxes share the machine with the control plane and the database; `COVEY_SANDBOX_MEMORY=` with nothing behind it in the `.env` lifts the limit. The limit is per sandbox: leave room for as many as work at the same time.

CPU is off by default as well, with two settings for two questions. `COVEY_SANDBOX_CPUS` is a ceiling in cores' worth of time (`2`, `1.5`, docker's `--cpus`), spread over every core and never more. `COVEY_SANDBOX_CPU_SHARES` is a weight against everything else on the host (docker's `--cpu-shares`; the default is 1024, lower yields). It changes nothing while there is CPU to spare, and only takes effect when the CPU is contended. On a host that also runs other services, the pair reads: a sandbox may use up to two cores, and it gives way first. A malformed value, or a ceiling above the host's core count, stops the process at startup. Like the memory limit, both apply to the sandbox, not to the services beside it.

## Backups

Two things: the Postgres database and the `COVEY_MASTER_KEY`. Without the key a database backup is complete but every secret in it is unreadable. The agents' homes (`COVEY_DATA_DIR`) are useful but reproducible — they hold work in progress, not irreplaceable state.

## Updates

New binary or new image, restart the process; the migrations come along. After an update it is worth a look with

```
covey config lint
```

It changes nothing and reports configurations that no longer sit well with the new version: heartbeat intervals that are too short, blocking tasks on systems without a webhook, boards with columns naming tasks instead of states, frequent turn-limit aborts. The exit code is 1 when there are findings — an upgrade script can react to it.

## Observing

`covey version` answers which build is running; the same information appears in the startup line and at the bottom of the interface. Cost, tokens and runs are in the interface per agent and per model. The request log shows the HTTP edges — what came in, what went out.

## Next

- [Quick start (Docker)](../getting-started/quickstart.md) — the installation
- [Architecture overview](../introduction/architecture.md) — why the sandbox is a sibling container
- [Guard-rails & control](../concepts/guard-rails.md) — kill switch and recording
