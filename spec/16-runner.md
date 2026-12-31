# 16 — Runner (the distributed data plane)

Today the data plane runs on **the control plane's host**: the `docker` provider calls the local Docker CLI, the persistent home sits as a directory next to it, the egress proxy is a container on the same machine. That carries one instance and a handful of agents, but it makes the size of the workforce a question of the size of *one* machine.

The **runner** solves this: a standalone process on an arbitrary host that **registers** with the control plane and gets sandboxes assigned to it from there — the same pattern as GitLab runners. The control plane remains the single point of truth; the runners are, like the sandboxes themselves, dumb and replaceable.

Why you want this: more agents than one machine carries; data residency per department or tenant (see [`09-enterprise-model.md`](09-enterprise-model.md)); hardware proximity (ARM builds, GPU, a runner inside the target system's network); and the clean separation of control plane and compute load that today exists only conceptually.

But the runner is **not an add-on that has to be set up**. The control plane starts every sandbox through a runner, and in the normal case through one it runs itself — see "The built-in runner". Whoever installs covey on one machine notices none of this and installs nothing extra. Whoever registers a runner has thereby said that compute leaves this machine, and the built-in one gives way to it.

## What already carries

The most important property is already there: **the daemon dials out.** `coveyd` reads `COVEY_WS_URL` and `COVEY_DAEMON_TOKEN` from its environment and builds the WebSocket connection to the control plane; the control plane only waits for it. It **never** calls into a sandbox.

```
Sandbox (somewhere)  ──── WebSocket, outbound ────►  Control plane
                           COVEY_DAEMON_TOKEN
```

The direction reversal that makes remote execution practical in the first place is therefore already anchored in the daemon protocol ([`01-architecture.md`](01-architecture.md)) — a sandbox needs no inbound reachability, only a way out. The `SandboxProvider` port carries just as well: it has exactly one call site in the orchestrator. A provider that addresses a registered runner instead of the local Docker CLI changes nothing about the orchestrator.

What still sticks to the local host is correspondingly manageable:

| Local today | Why it breaks |
|---|---|
| `docker run` through the local CLI | The control plane has to sit on the Docker host |
| The home as the host path `<data>/homes/<agent-id>` | The file browser reads straight from the file system |
| The egress proxy as a container next to it | Reachable through `host.docker.internal` |
| A single provider without selection | No routing, no scheduling, no capacity |

## The model

```
                     ┌──────────────────────────────┐
                     │        covey serve           │
                     │  scheduler · registry · DB   │
   runner protocol,  │  ┌────────────────────────┐  │
   in process ───────┼─►│ built-in runner        │  │
                     │  │  1× per organisation   │  │
                     │  │ sandbox · homes/ blocks│  │
                     │  └────────────────────────┘  │
                     └───────▲──────────────▲───────┘
    runner protocol          │              │  daemon protocol
    (long-lived, 1×/runner)  │              │  (per wake, 1×/sandbox)
                     ┌───────┴──────┐       │
                     │ covey-runner │       │
                     │  host A      │       │
                     │  ┌─────────┐ │       │
                     │  │ sandbox ├─┼───────┘
                     │  └─────────┘ │
                     │ homes/blocks │  ← working copy, disposable
                     └──────────────┘
```

**Two connections, two protocols.** The runner link is long-lived and exists per runner; the daemon link arises per wake and per sandbox. That is deliberately not the same protocol: the runner has to be addressable even when **no** sandbox is running — for capacity reports, for file access to a sleeping home, for cleaning up orphaned containers. Binding the daemon protocol to a host instead of a sandbox would mix the two lifetimes.

The daemon's data path stays **untouched** by this: the sandbox still talks directly to the control plane, not through the runner. The runner starts and stops compute — it is not a proxy for the agent's work and does not see its events. That holds for the built-in runner too: a sandbox it starts dials the control plane like any other, not its parent process.

## Out of service: pause

A runner can be **paused**. It keeps its registration, its token, its tags and
its working copies, and gets no new sandboxes; what is running on it finishes.
Resuming needs no restart — the pause lives on the row and is carried to the
connection, so it applies to the next wake and survives a reconnect of either
side.

It exists because the alternative was a rule that guessed. The built-in runner
used to stand down as soon as an organisation had a registered one: an intention
inferred from a fact, and the inference cost a production instance its data
plane twice in one afternoon and its night's work once. A pause says the same
thing without inferring anything — it is set by a person, it is visible, and it
is taken back in the place it was set. The built-in runner is therefore an
ordinary runner in this respect too: whoever wants no compute on the control
plane's machine pauses it (or says so in the configuration, which is what
`COVEY_BUILTIN_RUNNER=off` is for).

Paused is named separately from every other reason a host is unavailable — it is
the only one somebody *chose*, and the answer to "why is nothing running" has to
be that choice rather than a guess about the network.

## The built-in runner

A distributed data plane that has to be assembled before anything runs at all would be the wrong trade for an installation on one machine — which is covey's normal case. Hence: **the runner protocol is the only way a sandbox starts, and by default the control plane speaks it with a runner of its own**, running inside the `covey serve` process.

For whoever operates it, that means the setup does not change at all. No token, no registration, no configuration file, no second artefact. The built-in runner appears in the interface as *this host* — visible, so that the model is comprehensible, but it is not administered: it has no token to revoke and no delete button. It exists, or the rule below says it does not. `COVEY_RUNNER_LOCAL=off` switches it off from the outset, for a control plane that is meant to feed foreign runners only.

For the code it means something more important: **the default path and the remote path are the same code.** What differs is a transport — a channel pair in one case, a WebSocket in the other:

```go
type Transport interface {
    Send(context.Context, Message) error
    Receive(context.Context) (Message, error)
}
```

That is the same seam `internal/daemon` already draws between the control plane and the sandbox, and it is drawn here for the same reason. A built-in runner that took a shortcut past the protocol — calling the Docker CLI directly because it happens to be in the same process — would defeat the whole point: the remote path would then be exercised only by whoever actually operates two hosts, and would rot everywhere else. Every message in the table below is handled by one implementation, and the normal installation runs it every day.

Two things stay genuinely cheaper in process, and both are transport details rather than exceptions: blocks are read and written through the `BlobStore` directly instead of over a signed URL, and file access reads the home from the local file system instead of through `home_op`.

### It runs beside the others, and a pause is what switches it off

**The built-in runner is an ordinary runner.** It exists per organisation, it is a candidate like any other host, and whoever does not want it pauses it.

That is the second answer to this question. The first one was: *an organisation has a built-in runner exactly as long as it has no registered one* — registering the first host ended it, deleting the last one brought it back. The reasoning was the mixed pool: some agents on the registered hosts, some on the control plane's machine, the assignment decided by a scheduling preference nobody remembers making. Whoever adds a runner is saying that compute leaves this machine.

The reasoning was right and the rule was wrong, because it inferred that sentence from an event instead of hearing it from a person. What it actually produced, three times on a production instance:

1. The registered host claimed `covey-sandbox:latest` while the agents needed the deploy image. Candidates on paper, none in fact — and nothing fell back, because falling back would have restored the mixed pool through the back door. Half an hour of `no runner holds the image` every 30 seconds, next to an idle machine that held it.
2. After the fallback was added, the same rule sat a second time in the place that brings the built-in runner up, and refused there.
3. A night later the registered host was *connected* and answered nothing — its read loop was stuck inside an image pull. Now there WAS a candidate, so the fallback did not fire; every wake went to it and waited out its start timeout, an hour at a time.

A pause says what the rule was guessing, and says it where somebody can read and revoke it: it is set on a runner, it is visible in the runner view, it survives restarts on both sides, and it excludes that host from scheduling with a message that names the decision. The mixed pool is thereby a choice one makes rather than a state one falls into — and the case where the pool has candidates on paper and none in fact no longer ends in an organisation that cannot work.

**The built-in runner is the last candidate.** That is what is left of the old rule, and it is the half that was right: whoever adds a machine wants the compute *there*, and a pool where half the agents quietly run on the control plane is precisely the surprise the rule was trying to prevent. As long as a registered host can carry the work it carries it; the built-in one steps in when none can — a fallback the log line says out loud (`no connected runner fits — the built-in one takes it`), and tags still exclude it like any other host.

**"Offline is not no runner" therefore no longer holds**, and the change is worth naming: a maintenance window on the only registered host used to mean the agents waited, and now it means the built-in runner carries them. That is the same fallback that keeps an organisation working when its host is wedged — one cannot have it in the emergency and not in the maintenance window, because the platform cannot tell the two apart. What it can offer is the decision: pause the built-in runner for the window too, and the agents wait exactly as before.

Handing work over **drains, it does not cut**: a paused runner takes no new sandboxes, lets the running ones finish, and syncs every home it holds into the store. Agents then wake elsewhere and materialise from the store — a full transfer for the first one, which is time and not data loss ("Affinity as a preference").

That the sync has to work before this can happen is the reason the home store comes **before** the remote runner in the build order: at the point where a runner can be registered at all, the store exists. Without it, pausing the built-in runner would mean handing over a home that only exists on this host.

## Registration

Registration concerns the *added* runner. The built-in one is created by the platform itself — one per organisation, at bootstrap and whenever an organisation is added — needs neither token nor configuration file, and stands beside the registered runners of its organisation (see "It runs beside the others, and a pause is what switches it off").

For everything else, as with GitLab, split into a **registration token** (org-wide, creatable, listable and revocable in the UI, valid for a day — enrolling is a moment, not a standing permission) and a **runner token** derived from it (long-lived, per runner, stored only as a hash; deleting the runner ends its connection on the spot, not at its next dial):

```
covey-runner register --url https://covey.example --token <registration-token> \
                      --tag php --tag arm64 --description "Build host Frankfurt"
```

`register` then opens the connection once and lets it go again. Registering is an HTTP call and running is a WebSocket, and the two fail differently: a reverse proxy that does not upgrade, a TLS chain this host does not trust, a firewall that lets 443 through but not the upgrade. Finding that out while somebody is standing at that shell is worth the two seconds; finding it out later means reading a log on a machine nobody logged into again.

`register` writes the received runner token into a **configuration file** (`/etc/covey-runner/config.toml`, overridable) — server address, token, tags, working directory. Deliberately a file and not just environment variables: the runner runs as a service on a machine that otherwise has nothing to do with covey, and `register` has to be able to deposit its result somewhere.

After that `covey-runner run` holds a permanent WebSocket connection on `/api/runner/ws`, authenticated with the runner token. On connecting, the runner reports its **capabilities**:

- available sandbox images (see below),
- architecture (`amd64`/`arm64`), CPU/RAM, free disk space,
- the tags from registration,
- its own version, so that the control plane can make version drift visible,
- the **protocol version** it speaks (see "Delivery").

### One runner, one organisation

A runner registers with exactly one covey server **and belongs there to exactly one organisation**. It inherits that organisation from the registration token and cannot change it. Whoever wants to serve two instances or two organisations starts two processes.

The reason is the one this document already gives for the block store: shared block storage across two organisations would be a channel between them, and distributing capacity between foreign tenants would be a policy nobody needs. The same argument that makes an instance boundary out of it makes an organisation boundary out of it — a runner holds homes and daemon tokens, and both are the property of exactly one tenant. `runtimes` carries the identical reasoning for the identical reason (`org_id NOT NULL`, migration 0048): whatever holds the material of an organisation is bound to it in the schema, not by a query someone has to remember to write.

**Also for the built-in runner.** It is not the exception to this, it is one runner per organisation, each with its own working directory and its own local block storage:

```
<data>/runners/<org-id>/homes/    working copies
<data>/runners/<org-id>/blocks/   local block storage
```

The price is worth naming: with several organisations on one machine the toolchain caches sit once per organisation rather than once in total. That is exactly what the boundary costs, and for the normal installation with one organisation it costs nothing.

Deleting an organisation therefore takes its runner rows with it — and `prune` has to clear away the working directory and blocks belonging to it. Otherwise what stays behind is precisely the part that exists nowhere else.

A runner without a connection is **offline**, not deleted — the distinction matters for operations (a maintenance window vs. decommissioning) but is inconsequential for the agents: they move to a different runner (see "The home"). A deleted runner takes only its local working copy with it, no platform state.

## Delivery

The runner is **installed individually**, on machines where nothing else of covey lives. It is therefore a release artefact of its own with its own version number: a static binary per architecture, a Docker image, a systemd unit. An operator downloads it, calls `register` with a token and is done — they notice nothing of the rest of the project.

**A binary of its own, not a subcommand of `covey`.** The tempting simplification would be to spare the extra artefact and let the same binary serve as the runner. It is the wrong one: on a runner host `serve`, `migrate` and `bootstrap` should not exist at all, and the trust boundary below ("no database access") reads badly when the database code is compiled in beside it. The easy path is bought by the built-in runner, which requires no artefact whatsoever — not by merging two that have different jobs.

**The code nevertheless stays in the same repository** (`cmd/covey-runner/`), for a reason that has already proven itself here: `coveyd` is exactly the same case. It is a separate binary, runs on a different machine (in the sandbox), speaks a protocol to the control plane — and `internal/daemon` defines that protocol for **both** sides. That is exactly why a protocol change is a single commit instead of a compatibility dance across two repositories.

A separate repository modelled on `gitlab-runner` would remain possible once the protocol has settled. While it is in motion, the separation costs more than it brings — and for the operator it changes nothing anyway, because they see the artefact, not the repository.

### Updating a runner

Version drift is not a fault to be avoided — separate delivery is the point, and nobody should have to touch ten machines to upgrade one server. What was missing was the remedy in the place where the drift is named: the runner view marks a host as *outdated*, and the answer to that used to be an SSH session per host, which means the hosts nobody logs into keep their bugs.

`update` therefore tells a runner to replace its own binary. It does what `installer/install.sh` does, deliberately and to the letter — fetch the release's checksums, fetch the archive for this platform, compare, unpack, replace, start again — because that is the path every installation exercises anyway. The checksum is not decoration: this downloads a program and then runs it, and "over HTTPS" is a statement about the transport, not about the file.

Three rules make it something one can press:

- **Not while it is carrying anything.** The containers would survive the restart — they belong to Docker — but the watchers would not, and a sandbox nobody watches any more is worse than an update that waits. The host refuses and names the number; the control plane keeps the wish on the runner's row and carries it out at the next beat that finds the host idle — one plan, on the side that survives a restart of either. While the binary is being fetched the host takes no sandbox and the scheduler does not offer it one, and the host asks "am I carrying anything" once more after the download, before it replaces itself.
- **The answer comes before the restart.** Afterwards there is nothing left to ask: without it, a successful update and a host that fell over look exactly alike.
- **The built-in runner is not updated this way.** It is the control plane's own process, and it is updated by updating the control plane.
- **A runner that predates the feature is told, not waited for.** It would ignore the message, and the caller would wait out the whole timeout for an answer that is never coming — ending in "does not answer", which is this platform's sentence for a broken host. So `registered` carries a `features` list: a new optional field rather than a new protocol version, because the handshake demands an exact version match and raising it would disconnect precisely the population that needs to be told something.

**Nobody has to press it.** A remote runner brings itself up to date in the same gap a planned update waits for (`runners.auto_update`, on by default, off per host in its maintenance section). The rule is narrow: from one published release to a newer one. A build somebody made by hand stays, and nothing goes backwards unasked. A failed attempt is shown on the runner's page and repeated after an hour, then at doubling intervals up to a day; the memory of it survives the reconnect, so a host that comes back with its old version does not start over at once. A version somebody asked for goes first.

**A packaged runner is left out.** The one inside the desktop app must not replace its own file, because that breaks the signature of the bundle, and the Kubernetes image carries a provider the published binary does not have. Neither announces `self_update`, both refuse the message, and a personal computer is never asked. They are updated together with the app or the image.

Which version: the server's own when that is a released one, otherwise the newest published release — an instance built from `main` is ahead of every release, and prescribing its own version would send the host looking for an artefact that does not exist. `COVEY_RUNNER_DOWNLOAD_BASE` points the download somewhere else for an installation that does not reach GitHub, or one that publishes builds of its own. With such an address and a server that is no release, nobody can say what lies there, so nothing happens by itself.

### Protocol version

Because runner and server are delivered separately, different versions inevitably meet — someone updates covey and forgets three runners. The handshake therefore names a protocol version, and the control plane decides:

- **matching** → normal assignment.
- **older, but supported** → the connection stands, marked as outdated in the runner view.
- **too old or newer than known** → the connection is refused, with a message saying *which* side needs updating.

Refusal is explicit with a reason, not silent: a runner that quietly fails to connect costs an evening of searching.

## Runner protocol

The two tables are the reference and are kept in step with `internal/runner/protocol.go`; a message that exists in one and not the other is a defect in whichever is behind. Every message is a JSON envelope `{type, id, payload}`; the `id` correlates an answer with its request, and a message that answers nothing carries none.

### Control plane → runner

| Message | Purpose |
|---|---|
| `start_sandbox` | Start a sandbox: agent, organisation, the resolved image and how to obtain it, env (`COVEY_WS_URL`, `COVEY_DAEMON_TOKEN`), egress token, the snapshot to materialise and when it was taken, the sync exclusions, the services to bring up beside it |
| `stop_sandbox` | Shut compute down; the home stays |
| `sync_home` | Write the home into the store as a snapshot — after the job, and enforceable besides (maintenance, "back up now") |
| `home_op` | File access to a home: `list`, `read`, `open` (streamed), `plan`/`zip` (an archive, measured then streamed), `write`, `mkdir`, `remove`, `move`, `usage`. A stream names a window; see `stream_credit` |
| `stream_credit` | Lets a streamed `home_op` continue: the reader has consumed chunks and the runner may send as many again. Negative = the reader is gone, stop |
| `add_services` | Bring services up beside a sandbox that is already running — the path an agent takes for its project's compose file |
| `check` | What stands between this host and a running sandbox — no Docker daemon, a missing image — plus which of a list of images lie here |
| `capacity` | What this host is carrying: running sandboxes, free disk. Asked once a beat; the answer is also the second liveness signal (see below) |
| `pull_image` | Fetch a workplace image now, while somebody is looking, instead of at the first wake |
| `set_log_level` | Raise or lower what this host ships of its own log (`debug`/`info`) |
| `update` | Replace your own binary and start again — how version drift is closed without an SSH session per host |

### Runner → control plane

| Message | Purpose |
|---|---|
| `registered` | The first message: identity, protocol version, own version and architecture, tags, images, features this build has beyond the base protocol, the sandbox limit, the agents whose sandboxes this host is running right now (reconciled, see below) — and how it enforces egress: `network`, `proxy` or `off` (#448). The allowlist lives on the control plane but is enforced where the sandbox runs, so "enforced" holds per host: the mode is recorded on the runner's row, and the egress status and `covey doctor` name a host that does not enforce, or a build too old to say |
| `sandbox_started` / `sandbox_failed` | The result of a `start_sandbox`, with the services that came up and the image each actually started from (the `ready` proof still comes from the daemon itself) |
| `sandbox_stopped` | The result of a `stop_sandbox` |
| `sandbox_exited` | The sandbox ended on its own (crash, OOM) — the control plane learns of it as a fact instead of inferring it from the `ReadyTimeout` |
| `home_synced` | The snapshot is written: identifier, blocks transferred, total size — only afterwards may anything be cleaned up locally. Also sent unasked, for a sync whose answer an earlier connection could not carry, and for the copy a start secured because it was newer than the snapshot |
| `home_result` | The answer to a `home_op`; a stream is several of them under one id, the last carrying `eof` |
| `services_added` | The answer to `add_services` |
| `check_result` | The answer to `check`: what is in the way, and which images are present |
| `capacity_report` | The answer to `capacity` |
| `pull_result` | The answer to `pull_image` |
| `log_level_result` | The level the host now ships at — the one it applied, not the one asked for |
| `update_result` | What became of an `update`: the versions before and after, that it is restarting, or that it is busy and the update stays planned |
| `progress` | What a start is doing while it takes its time — fetching an image, materialising or securing a home — unasked, several times per start, into the recording |
| `log` | A batch of the host's own log lines, so the host can be read where it is administered and not only over SSH. A ring on the host bounds it; how many lines overflowed travels with the next batch |
| `heartbeat` | Sign of life |

**Features, not versions.** The protocol version is raised only when a message changes its meaning; a new optional field is not a new version. What a build can do beyond the base — replace its own binary, ship its log, honour a stream window — it announces in `registered` as a feature, and the control plane offers the corresponding action only to a host that named it. An older host is told what it cannot do rather than waited on for an answer that is never coming.

**The host's own log.** Every line a runner writes goes two ways: to its stderr as before, and into a ring the control plane drains once every two seconds over the same link. The ring is bounded — a host that lost its connection keeps working and keeps logging, and an unbounded buffer would turn a network problem into an out-of-memory one on a machine running somebody's sandboxes — so what overflows is the oldest line, counted once in the next batch. The level shipped is switched from the interface (`set_log_level`) and re-applied when the host reconnects; the control plane keeps the lines for a fortnight and fifty thousand per host, whichever is less.

The heartbeat is not decoration. A TCP connection can be dead without either side noticing — a NAT that dropped the entry, a network partition, a host that went to sleep — and a runner in that state stays in the pool as *connected*. Every wake would then be assigned to a runner that hears nothing and would sit out its start timeout before failing, instead of going to one that works. So: a sign of life every 30 seconds, and after three missed ones the control plane closes the connection itself. Any message counts, not only a heartbeat; traffic is proof of life, and a runner busy answering need not say so twice.

It is also what makes "last seen" mean anything. Without it the figure would be the moment a runner **connected** — which is the one thing nobody wants to know about a runner that has since gone away.

**And it is not enough on its own.** The heartbeat goes out from a goroutine of its own, so it keeps beating while the runner's read loop is stuck — inside a `docker run` that is fetching a workplace image, for instance, for which the bound is an hour. Such a host reports itself as connected and answers nothing, and a scheduler that only knows "connected" sends it every wake and waits each one out. Measured on covey.work: three wakes, three hours, nothing done, the built-in runner idle throughout, because stepping in requires there to be *no* candidate.

So the second signal, and it costs no extra message: the control plane asks every connected host for its capacity once a beat anyway (see [Interface](#interface)). Whether an answer comes back is a statement about the **read loop** rather than about the socket. Three missed answers — the same tolerance the heartbeat gets — and the host stops being a candidate and is shown as *not answering* rather than as *connected*. It is not thrown out: what it is doing may be legitimate and long, and a start that is running has to be allowed to finish. It gets no new work while it cannot say a word.

And the same signal is listened to **while a start is outstanding**. "Answering" is a statement about the last 90 seconds, a start may take an hour because it may be a multi-gigabyte pull, and a host can go deaf in the second after it was picked — measured: a runner answered 19 seconds before the wake, took the start, went into its pull and left the agent standing for the full hour without a single message. So a start whose host stops answering is given up early and the next candidate asked. The abandoned start is **taken back** with a `stop_sandbox`: the message lies in front of the stuck loop rather than being lost, and when the pull finishes, the host would otherwise start a container for an agent that woke somewhere else long ago. Per-agent ordering is what makes that work — the stop is handled after the start it cancels.

A host that is genuinely reading stays unaffected however long its pull takes, because capacity is answered beside the loop. Not answering while a start is outstanding therefore means the loop is stuck.

The runner's side of the same lesson: **the read loop hands off**. `start_sandbox`, `stop_sandbox` and `sync_home` are worked on beside it, in the order they arrived per agent (start, stop and sync of one agent describe one working copy, so their order is part of their meaning; a mutex would not do it, since it hands the turn to whoever happens to be waiting). `capacity` and `check` answer beside it too. That way one agent's image pull costs that agent time, not the host.

**What a host is running is reconciled at every connect.** The containers belong to Docker and survive the runner process; the watcher and the count did not, and a control plane that restarts loses its sessions while the sandboxes behind them keep running. So a runner that starts looks for the sandbox containers carrying its label, takes them back under watch, and names them in `registered`. The control plane squares the list with what it placed: a sandbox it placed on this host is adopted — counted, reported on like any other — and one it did not place is a stray and is **stopped, its home secured first**. A stray is a start the control plane gave up on and moved elsewhere, a sandbox from before a restart, or a stop that never reached the host; its home may hold a run nobody else has, which is why the sync comes before the stop's cleanup. A start for the same agent waits until its stray is gone. This is what the `prune` message of earlier drafts was meant to do, done without a message: the moment it is needed is the moment a host connects, and the host already speaks then.

`sandbox_exited` is the reason the runner has to observe the container state at all: today the control plane notices a crash only at the `ReadyTimeout` or at the breaking daemon link. With a runner that asks the local Docker daemon anyway, that becomes a reported fact instead of a guess.

## The home

Here the GitLab analogy appears to end: a CI runner may be chosen freely because it is **stateless** — a job clones anew, builds, throws everything away. covey's sandbox, by contrast, has a persistent home, and that *is* part of the promise ("if a sandbox is lost, it is rebuilt from config + home", [`01-architecture.md`](01-architecture.md)).

The appearance deceives. A measured developer home (7.1 GB) consists almost entirely of things that **already have a source elsewhere**:

| Share | Size | Source of truth |
|---|---|---|
| `repos/` | 3.0 GB | the project's Git remote |
| `flutter`, `.pub-cache`, `.gradle`, `.npm`, `jdk`, `.dartServer` | 4.0 GB | derivable — pure cache |
| `wiki/`, `.claude/skills/` | a few MB | the control plane (already central) |
| **everything else** | **48 MB** | *nowhere* |

The table shows two things. First: **almost nothing in it is unique.** The 4 GB of toolchain caches are byte-for-byte the same on every developer home, and even checkouts overlap between agents on the same project. Second: the genuinely unique part is tiny at 48 MB — and it lies **scattered all over the home**. Alongside the 30 MB of session transcripts you find `useSevenAssistant.ts` (95 KB of extracted code), `panel.json`, `subagent-223.json`, `fix223/`, `verify-729/` — directly in the root directory, not in a folder provided for it. An agent puts its interim results, analyses and self-written helpers wherever seems sensible to it during the run. Its home is its workplace, not a form.

From this follows what does **not** work: a list. Neither a positive list ("save `work/` and `uploads/`") nor a negative one ("discard what the image profile knows as a cache") survives contact with an agent that creates itself a directory `analysis/` tomorrow. Every list is a rule that can be wrong, and its error costs work that has already been paid for.

### Where a run's files go

"Its home is its workplace, not a form" held for what the store syncs, and it turned out not to hold for where the files land. A run started in the home root, and the platform's own prompt had the agent write parameter files by relative path, so every ticket left its interim files directly in `~`. Three weeks of a developer agent produced 806 entries there — `shot-*`, `suite-*`, `harness-*`, `gegenprobe-*` by the dozen (#271). The root is where a person opens the file browser and where the agent looks first in its next run; a heap there is read by nobody.

So **every task gets a directory of its own, `~/scratch/<task-id>/`, and its runs start in it.** `HOME` stays the home, so `~/.claude`, the wiki working copy and the caches are where they were. The daemon appends a paragraph to the prompt that names the directory, the way it appends the workplace: only the daemon that starts the run there can truthfully say so. A resumed task comes back to the same directory. Claude Code keeps a session's transcript per working directory, so a task that went `blocked` before this existed is resumed from the home, where its session lies.

A task directory **no run has entered for seven days is removed** at the start of the next run. That is a sweep, and the next section explains why the platform otherwise asks instead of sweeping. The difference is the order: here the agent was told what the directory is for before it wrote the first file, so whatever lies under `~/scratch/<task-id>` was put there as scratch. Only names that are task ids are touched — a directory the agent named itself, a file, a symlink stay. A home materialised on another runner gets fresh directory times, so the sweep then waits longer, never less.

### Asking for a tidy-up

What lies outside `~/scratch` the platform does not remove. `239-fix-backup` is a copy from a ticket in August, and the only one who knows that is the agent; an automatic broom over things nobody has understood is how memory gets lost. The platform measures, names and **asks**: once a day, an agent whose newest snapshot lies above a threshold gets the backlog task "Arbeitsplatz aufräumen", with the figures that make it worth doing and the limit that it does not touch what it cannot name. One open task at a time.

Two thresholds, because there are two kinds of mess. **Size** (`COVEY_HOME_TIDY_ABOVE_GB`, 5 GB) — two self-installed JDKs and a hand-unpacked database server in a 19 GB home, paid for with 34 s of checking at every wake and 140 s of writing back after every run. **Entries directly in the home** (`COVEY_HOME_TIDY_ABOVE_ENTRIES`, 200), counted from the snapshot's manifest — a heap costs no gigabytes and was invisible to the size (#272). The task names what was measured: for size it sends the agent after what is large, for a heap it lists the most frequent name prefixes. On the instance the second threshold was set against, it caught the three homes that were a heap (322, 883 and 1004 entries) and none of the others (131 and below).

### The central home store

**Decided: after every job the home is synced as a whole into a central store and materialised from there on wake.** No whitelisting, no negative list, no check whether a checkout is clean — the home goes in completely and comes out completely. The question "what is valuable?" is thereby never asked in the first place.

What makes this practical is the store's construction — **content-addressed and deduplicated** (at what granularity: see below):

- Content is addressed by its hash. The same content means **one** block, across all agents and all snapshots of **one organisation** — the block namespace is keyed by `(org_id, hash)` and the boundary is structural, not a filter someone has to remember. A namespace shared across tenants would be an existence oracle over hashes: whoever may ask whether a block is already there learns whether somebody else holds that exact content.
- After the job only the **new** blocks travel upwards. A typical run changes megabytes in a 7 GB home.
- On wake only the **missing** blocks come down; what the runner already has locally stays put.
- **One snapshot per agent**, replaced by every sync. The store answers "where is this home now", not "where was it on Thursday". A history would fall out of the construction for free, and is deliberately not kept: the purpose is that a lost runner costs time instead of work, and for that exactly one state is needed. What a kept history would additionally buy — winding a home back after an agent wrecked it — is covered by the backup on the host, and paying for it with a second concept in the product is not worth it.

The effect on the measured figures is the actual point: the 4 GB of toolchain caches sit centrally **once**, not once per agent — deduplicated precisely because they are identical everywhere. And the 48 MB of unique work are backed up along with it, **without anyone having had to note anywhere that it exists**.

Three worries are thereby dealt with at once: the session transcripts travel along automatically (a parked agent keeps its `--resume` thread wherever it wakes up, [`12-claude-code-adapter.md`](12-claude-code-adapter.md)); unpublished changes in a checkout are no longer a special case; and self-written tools need no rule to protect them.

### Granularity: whole files, chunks only for the large ones

"Block-wise" leaves open how big a block is, and the answer decides how much machinery this needs. A home consists overwhelmingly of **many small files** — package caches, `node_modules`, SDK trees. For those, the hash of the whole file collects practically the entire dedup benefit: they are identical or they are new, and a file that changes at all is usually rewritten wholesale by the tool that owns it.

So: **whole-file addressing up to a threshold (8 MB), fixed-size blocks (4 MB) above it.** The chunking then applies to exactly the cases where it pays — archives, SDK tarballs, and above all the append-only JSONL transcripts. Whoever chunks everything pays for it over gigabytes of small files and receives, for that, a few per cent.

Fixed-size and not content-defined, which is the unusual half of this: content-defined chunking exists to survive an **insertion in the middle**, where every following byte shifts and a fixed grid would re-cut everything after it. What large files in a home actually do is **append** — a transcript grows at the end, and every preceding block stays byte-identical because no offset moves. For that case a rolling hash buys nothing and costs a pass over every byte. If a home ever produces large files that are edited in the middle, this is the decision to revisit; the manifest format does not have to change for it, only how the block boundaries are found.

### The later state wins, and the runner has to be able to tell which that is

Two states meet on a wake: the snapshot the control plane holds and the working copy on the host. Usually they are the same state and materialising touches nothing. When they differ, materialising brings every file the snapshot knows to *its* content — changed files included; only files the snapshot does not know are spared. That is a restore when the snapshot is the later state, and a reversal when the copy is: a sync whose answer never reached the control plane (the connection dropped while the runner finished it), or a run whose sync failed, leaves the copy ahead of the database, and the next wake used to write the run away.

So the copy carries its age beside its hash — when it was last synced, or since when it has been in use — and the start carries the snapshot's. A copy that is the later state is **secured first**: synced into the store, reported, and the sandbox starts on it untouched. A copy that is the older one (the agent ran elsewhere in between) is materialised over as before. Ages are a last resort: the in-use mark also names the snapshot the use started from (`in-use <time> <hash>`), and a copy in use on top of the very snapshot a start asks for is that snapshot plus the run, so it is the later state whatever the clocks say. Comparing them had it backwards for a copy secured at a start: the runner stamps the use before the control plane stamps the secured snapshot, and an hour of work read as older than its own snapshot (#275). And a sync result survives its connection: what a runner could not deliver it keeps and delivers first on the next one, and the control plane records a `home_synced` it did not ask for as what it is. The same holds for everything else that outlives a connection — a sandbox's death, a stop, the sync that follows it: they address the *runner*, and wait a bounded moment for it to come back rather than failing because the socket the start went over is closed.

### What a sync and a wake actually cost on the host the agent lives on

Runners are sticky by design, so the common case is the same host, over and over — and that case has to be cheap or the whole construction is felt at every wake. Three things make it so:

- **A copy that is the snapshot is not materialised.** The mark beside the working copy says which snapshot it is exactly; when that is the one the wake asks for, nothing is brought and nothing is read. Materialising used to walk every file to find that it already matched.
- **A sync reads what a run changed.** A stat cache beside the copy remembers, per file, size, mtime, inode and the block hashes that content had; a file whose stat is unchanged hands its hashes over unread. The store is still asked about every block, so a block the sweep lost is read from disk and uploaded again — the cache saves reading, never correctness. A file modified within two seconds of the cache's own write is read regardless (the racy case rsync and git guard against).
- **Blocks travel several at a time.** Eight in flight in either direction, and the scan runs ahead of the upload. A cold start on a fresh host used to be one HTTP round trip per block, in sequence — minutes of latency with the line idle.

What travels was always the diff — content-addressed blocks, only the ones the store lacks. What these three remove is the work before and around it.

### Materialising: reflink, otherwise a copy

Handing a file from the local block storage into the working copy must not be a **hard link**: it shares the inode, and the first agent that writes into the file corrupts the store for everyone who references that block. A store whose content changes behind its own hash is worse than no store.

The right instrument is a copy-on-write clone (`clonefile` on APFS, `FICLONE` on btrfs and XFS) with a plain copy as the fallback. On a file system without reflink support the local block storage therefore costs real disk space a second time — which is why keeping blocks is a **setting with an LRU cap**, not an assumption. Two things bound the cost: only missing or changed files are ever materialised, so the full pass hits a fresh runner and nothing else, and a working copy that already matches the target snapshot is left completely untouched.

### Whose the home is

A home lies on the runner host and is mounted into the sandbox; the runner writes it and the runner is root, while the agent inside is uid 1001. Every file the runner puts there belongs to root unless somebody says otherwise, and an agent that may read its own home and change nothing in it is not a workplace but a display case. It shows up late and indirectly: the agent is asked to tidy up a cache it cannot delete, a checkout it cannot repair, an attachment it cannot write.

Two mechanisms, and they are not interchangeable:

- **What the platform writes, it writes with the owner set.** Materialising takes the agent's uid and applies it as it goes.
- **What is already there gets handed over once.** A walk over the home at the start, and a marker beside it so the walk is paid once. This is the part that has to sit where **every** start passes — beside the chown of the home's top directory — and not on the branch that materialises a snapshot: a working copy that prevails, a home that arrived on the host by other means, an installation without a home store all skip that branch, and those were precisely the homes still owned by root (#170, #201).

The marker records what happened rather than that something happened. Written when nothing stayed wrong; written as a note naming the uid when the process could not chown at all (a developer machine, where no chown of an ordinary user will ever succeed and walking the whole home at every start would be waste); not written while some entries went and others did not, because a half-handed home is exactly the one that has to be tried again.

### A cache for the mass, the only copy for the rest

The store is called a "cache", and for 99 % of its content that is right: if it were lost, toolchains would be downloaded again and repos cloned again — annoying, not tragic. For the 48 MB it is **not** right. They exist nowhere else.

From this follows an operational rule that must not be skimmed over: **the home store requires backup like the database.** Treating it as a pure cache — deletable at will, no backup — would be exactly the data loss the whole construction is meant to prevent. It is a cache in its *function*, not in its *need for protection*.

### Exclusions are optimisation, not politics

Excluding individual paths from the sync stays sensible — pure analysis caches like `.dartServer` (317 MB) gain little from dedup and change constantly. The difference from the rejected list approach is the **role** of the list:

- Before, its completeness was a **prerequisite for correctness**. A forgotten path meant data loss.
- Now it is a **cost question**. The default is empty: without configuration everything is synced.

Exclusions therefore apply only to demonstrably derivable paths, and when in doubt it is synced. A wrongly set exclusion then still costs something — but someone has to have set it deliberately instead of forgetting it.

### What it costs

Worth naming honestly, because it is not free:

- **The first sync** of a grown developer home is a full pass — 7 GB. Deltas after that.
- **The sleep path gets longer.** The sync runs at real falling-asleep — the compute goes down, then the scan runs on a home nothing writes into any more. A warm sandbox ([`03-lifecycle-scheduling.md`](03-lifecycle-scheduling.md)) never reaches that point, so it is synced *while parked*, in the background and at most once every five minutes: the agent counts as asleep the moment it is parked, and does not scan its home again on a two-minute heartbeat. Leaving the warm session untouched, as the first version did, was the cheaper answer and the wrong one — the work of a run then existed in one container volume on one host until something tore that sandbox down, and every way of losing the container in between (a hard restart, a prune, an OOM kill) lost the run with it.
- **Storage for blocks.** Postgres is the wrong place for GB-sized binary data (see below).
- **Space next to the working copy.** The store holds what the runner also has on disk. With a *single* agent that is close to a doubling; from the second developer agent onwards the dedup of the 4 GB of toolchain caches turns it into a saving. `COVEY_HOME_STORE=off` exists for the smallest installations — then homes stay as they are today: directories, without snapshots, and unrecoverable when lost.
- **Cleaning up.** Keeping one snapshot does not make this smaller, it makes it constant: every sync replaces the previous manifest, and the blocks only that one still referenced become garbage on the spot. Without a sweep the store therefore grows with every single job — not with the history somebody chose to keep. It has to run by itself; a cleanup that depends on somebody pressing a button is one that happens on the installations that need it least — see "Cleaning up" under "Interface".

### Where the blocks live

Another port following the pattern of `IdentityProvider` and `SecretStore` ([`10-architecture-stack.md`](10-architecture-stack.md), "batteries included, but swappable"): **`BlobStore`**, interface before implementation, two implementations.

| Backend | When | What it costs |
|---|---|---|
| `builtin` (default) | a directory next to `data/homes`, blocks as `blocks/<org-id>/<xx>/<hash>` | nothing — no extra service, no new operational part |
| `s3` | when durability, replication or separation from the control plane's disk is required | one more service to operate |

The organisation is part of the key in both backends — the first path element with `builtin`, the object prefix with `s3`. Garbage collection walks per organisation for the same reason: a block is released when no remaining snapshot of **this** organisation references it any more.

The default is deliberately the directory. For an installation on one machine — covey's normal case — an object store is unnecessary operational surface, and the promise "one binary + Postgres" should not quietly become "one binary + Postgres + MinIO".

**If an object store, then S3-compatible — not "AWS S3".** The protocol is the common denominator of Hetzner Object Storage, Garage, MinIO, Ceph RadosGW and SeaweedFS; covey does not prescribe a server but speaks the protocol. For the operator's choice: whatever the hoster offers anyway (on the Hetzner/Proxmox infrastructure named in [`10-architecture-stack.md`](10-architecture-stack.md) that means Hetzner Object Storage), otherwise **Garage** — lightweight and built for exactly such small, self-operated clusters. MinIO, if it is running in-house anyway.

**Decided in stage 8: a minimal client of our own** — the row below that costs no dependency. The reasoning it was measured against held: a block store needs five operations, and it is smaller than it looks. A block store needs five operations: `PUT`, `GET`, `HEAD`, `DELETE` and the signing of short-lived URLs. Because blocks are small and immutable, the most laborious part of an S3 client falls away entirely: **multipart upload is never needed.**

Measured rather than estimated:

| Candidate | Cost | Note |
|---|---|---|
| `minio-go/v7` | **18 indirect modules, 41 compiled foreign packages** | covey has 22 modules *in total* today. It brings `msgp`, `xxh3`, `crc64nvme`, `md5-simd`, `compress` for replication, ILM, notifications, S3 Select — none of which will ever be used |
| `aws-sdk-go-v2` | heavier still | Official and thorough, but more awkward against foreign endpoints |
| a minimal client of our own | no dependency | SigV4 over `crypto/hmac` + `crypto/sha256`; the presign variant is the simpler one (query-string auth) |

Building it ourselves is more defensible here than usual, because its **failure mode is loud and closed**: a wrong signature yields a `403`, immediately visible — not a silently weakened security property. That is the difference between "use crypto primitives" and "invent a crypto protocol": SigV4 is a signature recipe over HMAC-SHA256, not a handshake.

Against it stands what a matured library brings: the individual providers' idiosyncrasies (path style vs. virtual host, region determination, error parsing). Whoever serves only one provider notices none of it; whoever serves five notices it at every one.

What tipped it was that the counter-argument shrinks in exactly this case. The idiosyncrasies a matured library absorbs are those of *several* providers; an installation speaks to one, and the two knobs that differ — path style versus virtual host, and the region that servers without regions still want in the signature — are one field each. What remains is SigV4, and that is checked against the documented AWS test vector: if the implementation reproduces a signature somebody else computed, the canonical request, the signing key chain and the header handling are all right at once.

`builtin` still needs **no** dependency at all, and `s3` needs none either.

### How the blocks reach the runner

A runner **never gets the store's credentials** — that would be the same omission as the database URL in the egress proxy (see "Trust boundary"). Instead the control plane issues **short-lived, scoped URLs** per transfer, exactly following the secrets broker's pattern ([`04-identity-secrets.md`](04-identity-secrets.md)):

- With the `s3` backend as **pre-signed URLs** — the runner loads directly from the object store, the control plane never sees the bytes.
- With the `builtin` backend the control plane hands out the bytes itself, over the runner API (`/api/runner/v1/blocks/<hash>`, authenticated with the runner token). A signed URL onto itself would be the same thing with one indirection more; what matters is the property, and that is: the runner is a client with a token, not a participant in the storage layer.

Both also prevent 7 GB from having to go through the runner WebSocket: the control channel stays narrow, the payload goes past it. The built-in runner skips the detour and calls the `BlobStore` directly — it sits in the process that owns it. That is a transport detail; the sync and materialisation logic above it does not know the difference.

> **Why not Git as the transport?** An obvious thought, but Git only fits the curated text part. `repos/` are Git checkouts themselves (nested repos plus duplication of an existing remote), caches and SDKs have no business in a version history, and the transcripts are append-only JSONL on which Git bloats without a diff ever being read. What makes Git attractive here — dedup and history — the content-addressed store delivers anyway, and without those drawbacks. Underlaying the wiki *with* a Git history remains an independently attractive idea but is not decided along with this.

### Affinity as a preference, not a binding

If the home is restorable from the store, the binding to a runner turns from a *prerequisite* into an *optimisation*. The difference shows up at failure time:

- **Preference:** the scheduler prefers the runner the agent last ran on — its blocks already sit there locally, and materialising is almost free.
- **On a different runner** it fetches only the blocks that are missing there. That is considerably less than a cold start in the original sense: nothing is cloned anew or pulled from the internet, it comes from our own store — and everything other agents have already deposited there is already present.
- The worst case remains a **fresh** runner without a single block. Then it is a full transfer, and a Flutter agent needs minutes before it reads its first line. But that is **time, not data loss** — and it hits the first agent on a new machine, not every switch.

The home on a runner is thereby a **genuine working copy without special rules**: the runner may clear it away entirely when short of space (`prune`) as soon as the sync is through — there is nothing in it that is not in the store. The only hard rule is: **no `prune` before a successful sync.** A newly set-up runner needs no data migration.

The preference is **sticky, but without automatic return**: if a runner fails, its agents move to another one and *stay there*. When the old one comes back, nothing is migrated back — otherwise the failure wave would be followed by a second wave of cold starts. The balancing happens by itself at the next cold start that was due anyway.

## Warmup: the local block storage

Warmup needs **no mechanism of its own** — it falls out of the store as soon as the runner keeps the fetched blocks locally instead of throwing them away. A block belongs to no agent: it is determined by its hash, and whoever needs the same content gets the same block. It does belong to an organisation, and that needs no enforcement of its own either — a runner serves exactly one, so its local storage holds exactly one organisation's blocks.

That hits exactly the waste that is unavoidable today. A sandbox currently has **a single mount**, its own home — every cache is private, even though not a byte of it is agent-specific:

| | Size in the measured home | agent-specific? |
|---|---|---|
| `.pub-cache` | 1.0 GB | no — the same packages |
| `.gradle` | 951 MB | no |
| `flutter` (SDK) | 1.0 GB | no — the version sits in the project |
| `.npm` | 402 MB | no |
| `jdk` | 346 MB | no |

Two of those rows are no longer a deduplication case but a mistake: `flutter` and `jdk` in a home are copies of something the workplace image brings along — since the role profiles, for the Flutter agent too. The measurement is from before them and stays here because it is what the numbers were measured on.

Two developer agents on the same host today hold the same 4 GB twice; five hold 20 GB. With content-addressed deduplication they sit **once** in the runner's local storage — and the second agent materialises its home from it without fetching a single byte over the wire. A *new* agent on a run-in runner therefore starts almost warm, even though it has never run there.

### Why that dissolves the isolation question

A shared cache is otherwise a **channel between agents** and therefore an isolation question ([`06-observability-control.md`](06-observability-control.md)) — whoever may write into a shared package cache can slip something to others. With content addressing the problem falls away **by construction**:

- A block is requested by the hash of **its content**. If the local storage delivers it, the content is by definition the same one the store would deliver.
- Which blocks make up an agent's home is written in **its own** snapshot. No other agent can influence that mapping.
- The sharing never reaches across the tenant boundary, because there is nothing on the runner to reach across to.

There is therefore no promotion rule, no hash checklist and no read-only substrate someone would have to populate. Sharing is safe because there is no possibility of depositing something else under a foreign hash in the first place.

### What that means for a failure

If a runner fails, **all** its agents move to another one at once. Without shared blocks each of them would pull gigabytes for itself there, simultaneously. With them, the fallback runner fetches **every block exactly once**, no matter how many agents need it — and everything other agents have already deposited there is already present.

The cold start is therefore no longer a question of switching agents but only of the **fresh host**: it hits the first agent on a new machine and nobody after that.

## Scheduling

Deliberately simple, because no runner has to be "the right one" — only the cheapest:

1. Candidates (for an agent placed on a person's computer there is only that one — see "A person's own computer"): the **connected** runners of the agent's **organisation** whose tags satisfy its `runner_tags`. The organisation comes first and is not a filter among others: a runner of a foreign tenant is not a worse candidate, it is none. And the tags are the **only** filter — see below.
2. Of those, preferably the one the agent last ran on (`last_runner_id`) — its working copy is warm there.
3. Then the one that already holds the image: a start that has nothing to fetch is the cheaper one.
4. Otherwise the one with the fewest running sandboxes. No bin packing, no resource modelling.
5. None suitable → the task stays put, with an explanatory state instead of an error message about a failed container start.

**Only the tags exclude, and that is a correction paid for in production.** The image used to be a filter too: a runner reported which images it held and got only matching agents. On 25 August 2026 one registered host — claiming `covey-sandbox:latest`, which is what `register` wrote when nobody passed `--image` — left an organisation whose agents run the deploy image with no candidate at all. Every wake failed for half an hour, every thirty seconds, while the machine that could have run it stood idle.

The rule that replaced it says what a host *is* versus what it *happens to have*: a **tag** is a property nothing can stand in for — `arm64`, `gpu`, inside the target system's network — so an agent that asks for one waits until a host carries it. An **image** is a state that repairs itself: `docker run` fetches what the host does not have, and the workplace images are published, digest-pinned per covey version, precisely so that any host can. Where the fetch cannot work — a private registry the host has no credentials for, a full disk — the start fails **on that host**, and the sandbox moves to the next candidate rather than being lost with the first.

What remains of the "nothing fits" case therefore has two causes, and each still gets its own wording: *this organisation has no connected runner* (none registered, or every one offline) reads differently from *no runner carries the tags …*. The second names the tag, because the remedy is a decision — give a host that tag, or loosen the agent's `runner_tags`.

`last_runner_id` is explicitly a **hint, not a promise**: the scheduler may override it at any time, and nothing in the system may assume a home is still there. An agent whose preferred runner is missing wakes up on a different one — slower, but without a human doing anything.

## Sandbox images per agent

The runner made a gap visible that hurt even without it: the sandbox image used to be instance-wide (`COVEY_SANDBOX_IMAGE`). Every agent got the same one — the mail agent carried the developer agent's JVM along.

The image therefore belongs **on the agent** (D11 in [`07-open-decisions.md`](07-open-decisions.md)), as a profile:

| Profile | Contents | For whom |
|---|---|---|
| `base` | coveyd, Node, Python, git, chromium, ripgrep | support, mail, QA, research |
| `dev` | + PHP, JDK, Go, `fvm`, `uv`, node-gyp | developer agents without a settled field |
| `dev-flutter` | + Flutter SDK (in the image), `fvm`, JDK | Flutter agents |
| `dev-php` | + PHP 8.2, Composer, MariaDB, node-gyp | PHP/Laravel agents on 8.2 |
| `dev-php84` | + PHP 8.4, Composer, MariaDB, node-gyp | PHP/Laravel agents on 8.4 |
| `dev-go` | + Go, C toolchain for cgo | Go backend agents |
| `dev-web` | + node-gyp toolchain | Node/TypeScript agents |
| `dev-full` | + all of the above, Flutter SDK included | an installation that would rather not split |
| org-owned | anything | special cases, tighter sandboxes |

Measured on arm64: `base` 1.54 GB, `dev` 2.53, `dev-flutter` 3.21, `dev-php` 2.12, `dev-web` 1.82, `dev-full` 3.89 GB.

`dev` is a *union*, and it stays one: a developer agent may legitimately work on a PHP and a Flutter project, and for that agent one image per language would bring back exactly the question that "version → home, toolchain → image" has already answered — which image do I start on wake, when it is not yet settled which ticket is coming?

The role profiles are not the counter-argument to that sentence, they are its other half. The question only arises where the field is open. covey's premise is that an agent is an employee with a role, not an interchangeable worker, and for an agent that never gets the PHP ticket the union is not caution, it is ballast. Measured on the layers of `dev`: JDK 302 MB, `fvm`/`uv` 104 MB, PHP 94 MB, MariaDB ~150 MB, the node-gyp toolchain 278 MB — a Flutter agent carries the PHP half, a Laravel agent the JVM, and each pulls it on every runner it is scheduled to. Which of the two an agent gets is therefore a statement about the agent, not about the platform — and `dev` remains the answer whenever nobody makes it.

The `dev-flutter` image is where this pays for itself twice, and it is the one place where "version → home, toolchain → image" is deliberately reversed. In `dev` the Flutter SDK is not in the image at all; `fvm` fetches it into the home, and the home is the most expensive storage the platform has — walked at every wake, written back after every run. A ~1.3 GB SDK that is identical for every Flutter agent then lies there once per agent. In the role image the baseline version lies in the image, because for a *Flutter* agent the version question is settled. `fvm` stays installed beside it: a project that pins another version still gets it, into the home, once — for that one deviation instead of for everybody.

A role image only earns its own build when it saves more than it costs. `dev-python` is therefore not one: it would differ from `dev-web` by a 40 MB binary whose interpreters live in the home either way.

`dev-full` is the counterpart to all of this and belongs to the same decision: everything in one image, Flutter SDK included. Without it the choice would be rigged — `dev` looks like "everything" and is a union of tool-chains, not of SDKs, so the installation that does not want to split would be the one paying for the SDK in every home. Splitting is a decision about size; it should not also be a decision about whether an SDK lands in a home.

A runner reports which images it holds, and an operator may assign that list in the interface instead (migration 0075: `extra_tags` add to what the host reports, `assigned_images` replace it, and an empty list is the decision "no claim"). It is a **statement about cost, not about permission**: the scheduler prefers a host that already has the image and sends the work there anyway when none does. What used to make it a capability — "gets only matching agents" — is the rule that cost an organisation its data plane, see "Scheduling".

The profiles are a **catalogue in the code** (`internal/sandbox`), not a list in each place that needs one — the same shape the target-system plugins have. A profile declares its name, what is inside it, the image it defaults to, and the command that builds it. The last part is the reason the catalogue exists: without it, "how do I get this image?" was answered four times over, once by a `strings.Contains(image, "sandbox-dev")` that guessed the build command from the image name, and guessed wrongly for anyone who had configured an image of their own.

Two consequences follow, and they are what a third profile is worth:

- The instance overrides a profile's image with `COVEY_SANDBOX_IMAGE_<PROFILE>` — derived from the name, so a new profile needs no new configuration code. `COVEY_SANDBOX_IMAGE` remains valid for the default profile; it is the name from before the split and it is set in existing installations.
- The interface offers what is registered (`GET /api/v1/workplaces`) instead of a list of its own, together with the answer to whether the image lies ready. That answer comes from the runner and not from the control plane: an image is available where the sandbox starts. Asked, not warned about — a fresh installation has no `dev` image and needs none, but the choice may say so before somebody picks it and finds out at the next wake.

An image that no profile knows is somebody's own, and about those the repository knows nothing. It says so rather than naming a `make` target that would build something else.

### An image of your own is registered, not typed

The third row of the table — "org-owned: anything" — used to be a **free-text field on the agent**: type a reference, done. It cost three things, and none of them showed up until later:

- **It was invisible.** An image that lives in a field on one agent appears in no overview. "Which images of our own do we actually run?" meant opening every agent.
- **It was undescribed.** A registry reference does not say what is inside it. The next agent got the same string typed again, and whether the two meant the same thing was known only to whoever typed them.
- **A typo failed late.** Not at the keyboard, but at the next wake, in the recording of a run.

An own workplace is therefore **created once** (`org_workplaces`: name, label, description, image) and chosen afterwards like any published profile. The agent carries a *name* in both cases — which image is behind it stays one decision in one place, and that is the property the catalogue was introduced for in the first place.

Two rules where the two sources meet:

- **A catalogue name is taken**, even for an organisation that has never used it. Otherwise `dev` would mean two things and which one applied would depend on the order of a loop.
- **Deleting is refused while agents work in it.** They would be left pointing at a name that resolves to nothing, and would find out at the next wake. The overview therefore names the agents per workplace rather than counting them: whoever is about to change or delete one wants to know whom it concerns.

### Where the image itself comes from

The catalogue in the code says *which* profiles exist. It cannot say what a profile's image **is** on a given installation, and for a while it pretended to: the compiled default was `covey-sandbox-dev:latest`, a name that exists only on a machine that has built it. Every container installation therefore had to be told where its own workplace lived, through `COVEY_SANDBOX_IMAGE_<PROFILE>` — and an upgrade that moved existing agents onto a new profile broke every instance that had not been told, with an error whose remedy (`make sandbox-image-dev`) it could not run.

The image is therefore **published, and listed in a catalogue of its own** — the same shape the plugin marketplace has ([`22-plugin-marketplace.md`](22-plugin-marketplace.md)): one JSON file behind one URL, fetched with a cache, deciding nothing on its own.

```json
{ "schema": 1, "generated_at": "…", "workplaces": [
  { "name": "dev", "label": "dev", "description": "…", "images": [
    { "covey_version": "main",   "ref": "ghcr.io/…/covey-sandbox@sha256:…" },
    { "covey_version": "v0.4.0", "ref": "ghcr.io/…/covey-sandbox@sha256:…" }
  ]}]}
```

Three properties carry it, and each answers something that went wrong without it:

- **Pinned by digest, per covey version.** The image carries the `coveyd` that speaks to this control plane, so "which image" is not a question about the newest one but about *this build*. A tag would be a moving target; the digest is not, and docker refuses a mismatch without anybody here writing a check — the same hinge the marketplace's `sha256` is.
- **Written by the side that builds.** The images and the catalogue come from the same pipeline ([`.github/workflows/sandbox-images.yml`](../.github/workflows/sandbox-images.yml)), because the digests exist nowhere else at that moment. Entries for older versions stay: an installation on `v0.4.0` still finds its own after `v0.5.0` is published.
- **Three sources, in one order.** `COVEY_SANDBOX_IMAGE_<PROFILE>` beats the catalogue beats the compiled default. Whoever names an image on their own host has the last word — a remote file that could overrule it would decide what runs on somebody else's machine. An air-gapped installation sets the variable, points `COVEY_SANDBOX_CATALOG_URL` at a `file://` path, or leaves both alone; none of the three is a special case in the code.

The catalogue URL defaults to what the project publishes and is derived from the source address (`buildinfo.SourceRepo`), so a fork that builds its own images serves its own catalogue without a line changed. The fetching itself is not a second mechanism: `marketplace.Feed` holds the part that is not about plugins — one GET, the cache that survives a restart, the stale copy served immediately while the refresh runs behind it, and the error reported *next to* that copy rather than instead of it. One thing differs from a page that shows a catalogue: the first question after a start waits up to five seconds for a fresh copy (#1048). The agents kept warm start on that answer, and the stored copy names the images from before the upgrade.

What this removes is the class of failure, not one instance of it: a fresh installation needs no image name, an upgrade needs no second build, and "the image is missing" stops being a thing an operator has to fix by hand — the host pulls what the catalogue names.

### A running sandbox keeps the image it started with

The catalogue names the current image; a sandbox that is already up does not read it again. That is correct — a start is a start — but it is invisible, and invisible it cost half an hour twice in a row: a plugin fix was merged, the pack tagged, the instance deployed, and the agent answered exactly as before. The suspicion went to the fix. The fix was fine.

Four things have to happen before such a change reaches an agent, and only the first two happen on their own: the image is built and the catalogue carries its digest; then the host has to **fetch** the image, and the agent's sandbox has to **start again**. A warm agent ([`03-lifecycle-scheduling.md`](03-lifecycle-scheduling.md)) does neither for as long as it keeps running, so it works on the code of the day the sandbox came up, for arbitrarily long. Nothing said so: the agent's page showed version and commit of the **control plane**, which were right — the half that was wrong had nowhere to be shown.

So the sandbox says which image it is running. The host that ran `docker run` reports the reference and what it resolved to (`SandboxResult.image`, `image_id`, the same way the services beside it already report theirs), the control plane holds it on the session, writes it into the recording beside the runner, and answers it at `GET /api/v1/agents/{id}/placement` together with what a start would use **today**. Where the two differ, the agent's page says so, and the workplace list names which of the agents working there are still on the older one.

It says it and does nothing about it. An agent whose sandbox the platform pulls out from under it unasked is worse than an old digest — the decision belongs to a person, who was only missing the information.

## Services beside the sandbox

A workplace was an image and nothing else. What a project needs **beyond** the image — a database to test against, a queue an application talks to — had no place, and so it ended up in one of two spots that both cost:

- **Built into the image and operated by hand.** `dev-full` and `dev-php` ship `mariadb-server`, and the workplace description tells the agent what to do with it: initialise a data directory with `mariadb-install-db` in its own home and start `mariadbd` against it. That puts scratch state into the one directory that is walked at every wake and written back after every run, spends an agent's turns on `mariadb-install-db` before it has read a line of the change it is meant to accept, and makes every agent that starts from that image carry a database server it never calls.
- **Missing.** The QA agent's procedure had one exit for it: "a missing service … do NOT build a substitute out of stubs … write it into the MR as a finding". That instruction is right as long as the platform has nothing to offer — and it is the platform giving up in front of an answer the repository has usually already written down, in its own `docker-compose.yml`.

A service is the third thing: **a container that runs beside the sandbox, for as long as the sandbox does, reachable under its name.** The agent connects to `db:5432`. It does not install it, does not operate it and does not see the host it runs on.

```json
{ "name": "db", "image": "postgres:16", "env": { "POSTGRES_PASSWORD": "test" } }
```

What is deliberately **not** in it: no port published to the host, no volume, no `build:`. Those are the parts of a compose file that only make sense on a developer's own machine — on a runner they are somebody else's machine.

### The segment belongs to the sandbox

The mechanism is the egress proxy's, one section down: an internal docker network and containers on it under a DNS alias. Two things differ, and both follow from what a service is.

**The network hangs off the sandbox, not off the runner.** The egress segment is shared by an organisation on purpose. A service segment must not be: two agents both asking for `db` would put two aliases of the same name into one network, and docker would answer whichever it liked. A wrong database that answers is worse than none that does.

**It is `--internal`.** A test database has no business on the internet, and the sandbox's own way out is the egress proxy's to grant. This is also what makes the construction safe: an internal network brings no gateway with it, so joining one leaves the sandbox's default route exactly as it was — which is what allows it to be attached as a *second* network beside the egress one. For the same reason the sandbox joins its services **after** its own start: the first network decides its default route, and that decision must not depend on whether somebody happened to declare a database.

### Fail-closed, and scratch by definition

A service that cannot start **ends the wake**, and takes the ones already up with it. Half a set of services is the state in which an agent reports the wrong defect — it finds the queue missing and writes that into a merge request, while the fault was a typo in an image reference.

The services end with the sandbox, on every path: the clean stop, the crash the watcher saw, and the start of the next sandbox before anything else happens. Whatever they hold is therefore scratch by definition — what an agent keeps lives in its home ([`01-architecture.md`](01-architecture.md)), and a database that outlived its run would hand the next one a state nobody wrote down.

Readiness is deliberately **not** answered here. A database is running long before it accepts connections, and whoever waits for a port is the one that wants to talk to it. The agent retries; the platform does not pretend.

### Which images may run at all

A service is an image reference, and an image reference is the decision **which foreign code runs on the runner host**. Inside the sandbox that decision is already the agent's — it runs shell commands there, without root and behind the egress allowlist. A service container is not inside it: it is a second container beside it, from an image nobody looked at, with the host's memory and no accounting against the capacity figure.

So the line is not "may an agent name an image" but "which images may run here at all". Per organisation, one list, and it holds for **every** path — the declaration a manager types as much as the one an agent derives from a project's compose file. Whoever may EXTEND the list is the privileged party; naming an image, once the list stands, is not. That is what makes it safe to let an agent set itself up: it chooses within a boundary somebody drew on purpose.

Patterns are an exact reference (`postgres:16`) or a star **bound to a separator** (`postgres:*`, `ghcr.io/acme/*`, `db@*`); `*` alone allows everything and is a decision rather than a default. The binding is the whole safety property: a free-floating `postgres*` would also match `postgres-evil.example.com/backdoor` — same prefix, different registry, and nobody reading the list would see it.

Fail-closed: an empty list allows nothing. That is right for a fresh installation and wrong for an upgrade, so the migration seeds what agents already declare — an instance that had services yesterday keeps them, and the list it wakes up with describes its own state rather than somebody else's idea of a sensible default.

Checked twice, and the second one is the one that matters. The API refuses at the moment the declaration is typed, so the message reaches whoever can act on it — including the pattern that WOULD let the image run, because a refusal that only says no leaves the reader to derive the syntax from documentation. The **wake** checks again, because that is the last gate before a container exists: a pattern withdrawn after the fact, a bundle imported through another handler, a path added later. It refuses the wake rather than dropping the service — a sandbox with two of its three services is the state in which an agent reports the wrong defect.

### What ran, on the job that ran against it

A recording that says an agent had a database is worth little. The two useful questions are *which* images came up and *which bytes* they were, and neither can be answered from the control plane: `postgres:16` names a different image this month than last, and only the host that ran `docker run` knows what the reference resolved to. So the runner reports it back — name, reference, and the image id docker created the container from — and it travels in `SandboxResult`.

It is recorded **twice**, against different things, because two different questions are asked:

- At the wake, against the agent: what was brought up, or what was refused and why.
- At the start of **every job**, against the task: what this run worked against. A warm sandbox serves job after job on services that came up hours earlier, so a run whose result nobody can reproduce carries the answer itself instead of pointing at a waking phase that has scrolled off.

### Where the list comes from

Two places, and they answer different questions.

**On the agent**, beside the workplace image: what this agent always needs, brought up with the sandbox and therefore already there when the daemon reports ready.

**Out of the project's own `docker-compose.yml`**, asked for by the agent during the run. That is the one that makes the mechanism usable rather than merely correct: a typed declaration assumes somebody knew, before the run, which database this project wants — and for an agent accepting merge requests across several projects that assumption is wrong on the second project. The answer has been in the repository all along.

The agent reads the file (it is in a checkout it made on a machine only it can see) and sends the **content**; a path would have to be resolved by a control plane that does not reach into sandboxes. What comes back is three lists, because three different things happened: `started`, `skipped` (not for you — the project's own application above all, which is built from the source the agent has and therefore belongs *inside* its sandbox), and `refused` (the organisation does not allow that image). Only the third is somebody else's decision to change, and the agent is told so rather than left to retry.

**It answers before the image is there** (#603). Pulling one can take longer than a request may, so the call waits 20 seconds and then answers `state: provisioning` with the names. The same call, or one without parameters, reports the three lists or the error when it is through; until then nothing is started a second time. The work runs beside the message loop of the run, which goes on.

Partial is normal on this path, and that is the difference from the declared set at the wake. A compose file legitimately contains services that must not run beside a sandbox; refusing the file because of them would make the mechanism useless for the files it exists for. The declared set is different in kind — somebody stated exactly that, so one of them missing means the configuration is wrong.

The subset that is read: `image`, `environment` (both spellings compose allows), and nothing else. `build:` marks a service as the project's own. A host bind mount, `privileged`, `cap_add`, `devices`, a foreign `network_mode` or `pid` namespace each cost that one service its place, with the reason — those are the keys that would turn a service into a way onto the runner.

The runner protocol stays **indifferent to where the list came from**: `start_sandbox` carries services and `add_services` brings them to a sandbox that is already up. Nothing in the data plane knows whether an agent, a manager or a compose file named them.

The capability follows a scope of its own, `services:write`, and deliberately not `agents:write` — that one lets an agent draft colleagues, and a QA agent that wants a database has no business with it. Whoever holds it reads about the action in their prompt; whoever does not, does not. A capability by suggestion that is then refused is the worst kind.

The images are the project's, not covey's: they are not resolved through the workplace catalogue above, which answers "which image belongs to this covey version" — a project's database is not part of covey. They are fetched the same way though, and for the same reason, with progress reported: `docker run` would fetch them silently, and silence is what makes a start look like a hang.

## Trust boundary

With `start_sandbox` a runner receives an agent's `COVEY_DAEMON_TOKEN` and egress token in order to inject them into the container. It **can** therefore impersonate every agent it hosts. That is the same trust level as a CI runner that sees job tokens — but it has to be said out loud:

> **Runners are trusted infrastructure of the organisation, not foreign boxes.** A runner is not a way of bringing in untrusted compute capacity.

From this follow hard rules:

- **No database access and no store credentials.** A runner speaks exclusively the runner protocol; it fetches and writes blocks through short-lived, scoped URLs (see "How the blocks reach the runner"). Concretely this concerns the egress proxy today: in hard isolation mode it receives `COVEY_DATABASE_URL` and reads its allowlist from Postgres itself. On a remote runner that would mean distributing the Postgres credentials to every host — that tips the trust boundary over and is a **prerequisite** for everything else: the allowlist has to come through the authenticated control-plane API (see below). For the built-in runner no process boundary enforces this — it lives in the process that holds the pool. The rule holds for it all the same, and as a rule about the code: it reaches for the runner protocol, not for the database. Whoever weakens that here has quietly written a second implementation, which is the one thing the built-in runner exists to avoid.
- **No long-lived target-system secret.** The runner sees daemon and egress tokens, never the brokered credentials — those still go directly to the daemon ([`04-identity-secrets.md`](04-identity-secrets.md)).
- **The organisation is a property of the runner, not of the request.** Every message it receives and every answer it may ask for is scoped to its own organisation; a runner that asks after a foreign agent gets a "not found", not an allowlist. That the trust is limited to one tenant is the reason this trust level is bearable at all.
- **TLS is mandatory.** The control plane has to be reachable from foreign hosts; `COVEY_PUBLIC_URL` over plaintext HTTP would be the disclosure of every daemon token.
- **Revocation and audit per runner.** A runner token is individually revocable; registration, connection, every sandbox assignment and every `home_op` are auditable events ([`06-observability-control.md`](06-observability-control.md)).

## A person's own computer

A runner can belong to a **person** instead of to the organisation (#885, `runners.owner_id`): the computer the desktop app runs on ([`27-mobile-app.md`](27-mobile-app.md)). It is there for one reason — the work lies on that computer and is not meant to leave it, or is too large to copy — and that turns three rules of the scheduling around:

- **Nothing reaches it on its own.** It is no candidate for any agent. An agent works there only when it was placed there (`agents.host_runner_id`), only by the computer's owner, and only while that person is responsible for the agent. The app places it; nobody can place an agent on somebody else's computer.
- **An agent placed there starts nowhere else.** Not on the built-in runner either: what it works with lies on that computer. While it is off, the task stays put and says so. Tags are not asked — the placement is the more specific word.
- **The host has a say of its own.** It starts only agents its owner put there, whatever the control plane asks for, and which folders are mounted is known on the host alone.

An agent that leaves such a computer takes its latest state with it (#937): before it is placed elsewhere, its home is carried into the store from there, and if that fails while the computer is connected, it stays. A computer that is not connected holds nobody back.

Such a computer comes and goes with its owner, so its disconnecting is no fault of the platform and is not reported as one (#935): the notification about a runner that has gone is for the organisation's own hosts. The list of runners names whose computer it is.

All of this is checked at each start and not only when the agent is placed: if the organisation switches it off, or the owner loses the responsibility, the agent stops starting there. It does not move by itself — that is a decision, with the folders in mind.

**The trust boundary moves, and the organisation has the last word** (`organizations.personal_computers`, on unless an administrator switches it off, #922). What is said above about a runner holds here for a private machine: whoever owns it can read everything the sandbox holds, the credentials brokered to the agent while it works included, and its runner token fetches blocks of the organisation's store by their hash. For an agent its owner is responsible for that is little more than the owner has already; it is more than nothing, and an organisation that does not want it says so once. Guard rails, approvals, recording and the egress allowlist apply as on any runner.

### Without Docker

A Mac needs no Docker for this (#922). Where Docker does not answer, or the owner has switched it off, the runner starts `coveyd` as a process of the computer in the sandbox macOS itself has (`internal/runner/native_darwin.go`, the profile in `seatbelt.go`). A Docker that stops answering is given up after a minute, and the agents go on this way. Same protocol, same home, same daemon; what differs:

| | |
|---|---|
| **Files** | The agent reads and writes its home and a temporary directory, and of the person's files only the shared folders, a read-only one only to read. The system's programs and libraries are readable. Everything else is closed, `/tmp` and the keychain included. |
| **Folders** | Links under `~/shared`, not mounts. They are taken back when the agent stops and never written to the store: they name places on the computer. |
| **Network** | Only this computer is reachable, and on it the runner's egress proxy, which the daemon's own line to the control plane goes through as well. A program that ignores the proxy settings gets nothing out, so the allowlist holds here more firmly than in the cooperative mode with Docker. |
| **Other programs** | No Apple events, no opening of apps, no Docker socket, no look at the arguments or environment of other processes. |
| **Engine** | Claude Code from a release pinned by digest in `internal/engines/native-engines.json`, never the person's own installation. An engine of the catalogue that is a single file runs where its interpreter is there. Others need Docker, and the start says so. |
| **Browser** | A Chrome without a window (`chrome-headless-shell`), from a release pinned the same way and fetched only for an agent that has the browser granted (#929). It runs inside the same sandbox and goes through the egress proxy like everything else; the profile adds the one name its processes find each other under. The person's own browser is not used: it is signed in as them. The page shows in the app, beside the conversation ([`06-observability-control.md`](06-observability-control.md)). If it cannot be fetched, the agent starts without. |

It is less than a container in three respects, and they are the price: there is no workplace image, so only the tools the Mac has; there are no services beside the agent; and memory and cores are not limited. What listens on the computer's own loopback address is reachable for the agent, as `host.docker.internal` is from a container. This way exists for a person's own computer only. A runner of the organisation keeps to Docker or Kubernetes.

## Egress with distributed runners

Hard isolation mode (`network`) requires a proxy **in the sandbox's network segment** — that is, per runner, started and maintained by the runner. Three changes compared with today:

1. **The segment belongs to the runner.** Today the internal network and the proxy container are instance-wide singletons (`covey-egress-internal`, `covey-egress-proxy`), so every sandbox of every organisation hangs off the same segment. The allowlist still applies per agent — the proxy identifies the agent by its per-sandbox token — but sandbox-to-sandbox traffic never reaches the proxy at all: `--internal` cuts the way out, not the way sideways. Both objects therefore carry the runner's identity in their name, one segment per runner. The pair exists while the runner has a sandbox: docker's default address pools hold about thirty networks, and an organisation whose agents sleep must not keep one (#1012). Since a runner serves one organisation, the tenant boundary falls out of it. **This is a gap that exists today**, independently of any runner, and it can be closed on its own before the rest of this.
2. **The allowlist through the API instead of through the DB.** The proxy asks the control plane (authenticated with the runner token) and caches; the control plane pushes changes via `set_allowlist`. That is the prerequisite named above and **the right construction even without runners** — the proxy is an enforcement point, not a database client.
3. **The control plane is a genuine foreign host.** `host.docker.internal` becomes the public address; it has to be on the proxy's internal allowlist so that the daemon link gets through hard mode. The mechanism for that exists (`COVEY_EGRESS_ALLOW`), only the value is no longer automatically right.

**The mode is the host's.** A remote runner reads `COVEY_EGRESS_ENFORCE` and `COVEY_EGRESS_ISOLATION` (and the `egress_*` keys of its config) on its own host, with the control plane's defaults: enforced, cooperative. Both runners configure the docker provider through the same code (`Docker.UseHardEgress`, `StartCooperativeProxy`); the remote runner's cooperative proxy runs in the `covey-runner` process and asks the control plane through the API, as the proxy container does. The remote runner originally set none of this, and its sandboxes ran without any allowlist (#707) — the kind of gap a second wiring produces. The cooperative mode does not stop exfiltration on either runner: the sandbox is only told to use the proxy. Only `network` takes the direct route away. Wherever a sandbox is given the proxy it is also given `NODE_USE_ENV_PROXY=1`, because Node ignores the proxy variables without it (#1004); an organisation's engine variables cannot override either. At the hard level it also gets the proxy in `GRADLE_OPTS`, since the JVM reads none of these variables (#1011).

## File access

`FileAccess` today delivers a **host path** that the file browser reads directly. With remote runners that becomes `home_op` over the runner link.

The reasoning why file access deliberately does **not** go through the daemon protocol is preserved in the process — it even becomes cleaner: the home has to be readable even when the sandbox is asleep, and asleep is the normal state. The runner link exists continuously, the daemon link only during a run. The runner is therefore exactly the right seam for this requirement; the daemon would have been the wrong one.

So there are three places a home can be read from, behind one interface: the **connected runner** (the live truth, and the only one that can be written to), the **last snapshot** when that runner is not connected, and nothing at all when there is neither — which is answered as "no reachable home" rather than as an empty listing that reads like an empty home. The built-in runner takes the same route; in its case `home_op` is a channel send and not a round trip.

Reading from the snapshot is **read-only**, and not out of caution: a snapshot is a state that was, and writing into it would produce a second state beside the working copy that is coming back, with nothing to say which of the two is the home. The interface names that state in the listing itself and not only when a write fails — whoever is about to upload something should learn it beforehand.

### What the browser writes has to be synced

A change made through the browser lands in the runner's working copy. That is right — it is the live truth, and while the agent sleeps it is the only place it can land. But the snapshot is what the next wake materialises, and **on another runner it is the only thing there is**. Between the two lies a window in which an upload disappears without anyone having deleted it.

So a change through the browser marks the home and a sync follows. Two things make that reliable rather than merely likely:

- **Debounced, not per operation.** A sync walks the whole home; doing it per file would turn a fifty-file drag-and-drop into minutes of scanning. A short settling period turns it into one sync.
- **Flushed before every start, and at shutdown.** The settling period is an optimisation, not the guarantee. The guarantee is that whatever it has not yet carried out is carried out at the moment where getting it wrong actually costs something — immediately before the home is materialised over the working copy.

## Interface

A store that grows quietly in the background and whose content nobody can see is an operational risk — you notice it only when the disk is full. Both therefore belong in the UI and not only in environment variables.

**What the interface shows about a host, it does not fetch while somebody waits.** A runner answers `capacity` out of the same read loop a `start_sandbox` occupies — and a start may be a multi-gigabyte pull, which is why its bound is an hour. Asked at the moment the page is opened, one host in that state set the wait for the whole view, and the view is polled. So the connection asks by itself, at the heartbeat's tempo, and remembers the answer with the moment it was taken; the page reads what is remembered. The age travels with the figure and is shown once it is more than a couple of minutes — a remembered number without an age is the kind that reassures right up to the moment the disk is full. The running sandbox count does not come from there at all: the pool counts it itself and knows it exactly. The same holds for the data-plane check behind the warning banner — the first one is fetched while somebody waits, because there is nothing to show yet; every later one runs beside the request.

### An agent's home

On the agent page, next to the existing file browser:

| Figure | Why it belongs there |
|---|---|
| The home's size, of which **occupied after dedup** | The difference is the actual statement: a 7.1 GB home, but perhaps 200 MB that only this agent holds |
| Last sync: time, duration, blocks transferred | Whether the sync runs at all, and whether it is expensive |
| When the home was last written | Whether the one state is current, and how old it is |
| The current or last-used runner | Where the working copy sits warm |
| The largest directories | Answers "why is this home so big?" without shell access — and reveals candidates for an exclusion |

Plus one action: **back up now** (force a sync, e.g. before maintenance). There is no list to pick from and no restore, because there is nothing to pick: the snapshot is the state the next wake materialises, and the sync replaces it. What is offered here is the last write, not a choice between several.

The rollback that a kept history would allow lives one level down, in the backup of the block store on the host, and belongs to whoever operates the installation rather than to whoever clicks in it. That is a deliberate trade and it has a price worth naming: **an agent that wrecks its own home and then falls asleep has overwritten the only state covey holds.** Whoever cannot accept that operates the block store as a backed-up directory — or points it at an object store whose bucket is.

### Cleaning up

No rules to configure, because there is nothing to weigh up: what no manifest references any more is gone.

- **By itself**, periodically, for every organisation. A cleanup that only runs when an admin presses a button does not run on the installation whose store is quietly filling the disk — and that is the only one it was for.
- **By hand** besides: a button with a preview, and the same pass as a subcommand for the machine where nobody wants to open a browser.
- **Never the last state.** An agent's current snapshot is what its next wake materialises. Removing it is a delete command by a detour.

A block goes only when **no** manifest references it any more — that is the price of deduplication, and the reason a preview has to name the space actually freed rather than the size of what is being removed. Anything else would be a number that is never right.

The figure this produces is larger than it sounds. With one state per agent, each sync leaves the previous manifest's exclusive blocks behind, so the garbage is proportional to how often agents work — not to what anybody chose to keep.

The store's fill level additionally belongs on the dashboard: total size, growth, and a warning before the disk runs short — not after.

## Optional Kubernetes provider

Docker remains the default. A registered runner built with `-tags kubernetes` and configured with `COVEY_RUNNER_PROVIDER=kubernetes` can run each agent in a Pod with a single-writer home and isolated temporary services over the same protocol. See the [operator guide](../docs/en/operations/kubernetes-runner.md) for runtime, network and storage requirements.

## Shared folders

A folder shared with an agent is `~/shared/<name>` in its home, whichever way it gets there: mounted from the computer the agent works on, or a copy the desktop app keeps in step through the files interface (`GET /agents/{id}/files/tree`, the upload, download, move and delete the browser uses). The daemon names the folders in the prompt, with what the agent may do in them; a mounted folder is read-only by the mount and not by the sentence. A copy carries a note under `shared/.covey/` with a number that grows with each change, so that a home restored from an older state is recognised as one and does not undo what happened since. A mounted folder is not part of the home and never in a snapshot.

## Not in the first pass

Deliberately left out so that the first pass stays small:

- **Autoscaling** of runners (cloud API, spot instances).
- **Anticipatory warming** — mirroring blocks onto runners an agent has never run on as a precaution. The local block cache grows out of actual use; *anticipating* it is a later optimisation.
- **Migration back** after a runner failure (see "The home": the preference stays sticky).
- **Several simultaneous sandboxes per agent** — "serial before parallel" still applies.
- **The runner as a promise of dedicated hardware.** That a runner belongs to exactly one organisation is decided (see "One runner, one organisation") — its state, its blocks and its network segment are the property of one tenant. What is *not* promised is that no second organisation's runner runs on the same machine: two built-in runners share a host by construction. Whether covey ever guarantees a tenant its own iron is a question of the offering, not of this protocol, and it belongs in [`09-enterprise-model.md`](09-enterprise-model.md).
- **Firecracker runners** remain outside the current implementation.

## Build order

Every stage is useful in itself and can be accepted individually:

| Stage | Contents | Value on its own |
|---|---|---|
| 0 | Detach the egress proxy from the DB (allowlist through the API), the `runners` table with one built-in entry per organisation as the identity the proxy authenticates with, network segment and proxy container per runner | The right construction for the enforcement point, and the shared internal segment closed — both independently of runners |
| 1 | An image per agent (`sandbox_image`), profiles `base`/`dev` | The mail agent no longer carries a JVM |
| 2 | The seam: runner protocol, `Transport` with the in-process implementation, the built-in runner, the Docker provider moved behind it, `RunnerPool` as `SandboxProvider` | A crashed sandbox is reported instead of running into the `ReadyTimeout`, and what stands in the way of a wake becomes visible per host |
| 3 | The home store: content-addressed storage, sync after the job, materialising on wake, local block storage | A lost home costs time instead of work, and the second agent on the same host starts warm — **both already with a single host** |
| 4 | The remote runner: the WebSocket transport, `register` including a configuration file, the protocol handshake and version, `covey-runner` as a third binary plus its release artefacts (a binary per architecture, a Docker image, a systemd unit); and with it the pause that takes a host out of service | Sandboxes run on a second host |
| 5 | `home_op` — the file browser over the runner link, reading from the snapshot while a runner is offline, and the sync of what the browser writes | The file browser works remotely too, does not fail when a host does, and no longer loses an upload when the agent moves |
| 6 | Tags, capacity, a runner view in the UI | Operability from more than two runners onwards |
| 7 | Interface: home info, the periodic cleanup plus a button and a subcommand for it, fill level on the dashboard | The store is visible and operable instead of growing quietly |
| 8 | The `BlobStore` backend `s3` (the port exists from stage 3, `builtin` suffices up to here) | Durability and replication when the control plane's disk is not enough |

Stages 0 and 1 are independent of the runner and should run first — each is an improvement on the current state in its own right. Stage 0 because it otherwise becomes a security hole as soon as a runner runs remotely, and because the shared internal segment is one already. Stage 1 because the image capability would otherwise have to be retrofitted in stage 2.

**The seam comes before the store.** That is the opposite of the obvious order, and the reason is the built-in runner: sync and materialising are the runner's job, and whoever builds them into the local provider first writes them a second time as soon as the runner arrives. With the seam standing, the store is written once — for a runner that happens to be in the same process.

Stage 2 is at bottom a refactoring, and that is worth paying for anyway, because it does not come away empty-handed: a runner that watches the container state reports a crash or an OOM instead of leaving the control plane to infer it from a `ReadyTimeout` — and the provider's self-check (missing image, no Docker socket) becomes a per-host statement instead of an instance-wide one.

**Stage 3 carries the whole edifice.** It makes the home replaceable, and only then is a runner switch not data loss; without it the affinity would have to be a binding after all. It delivers the warmup along with it — the local block storage *is* the shared holding. And it pays off before a single second host exists: today two developer agents on the same machine hold the same 4 GB twice, and a deleted home is unrecoverable.
