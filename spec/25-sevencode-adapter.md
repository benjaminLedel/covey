# 25 — SevenCode adapter (a second harness on the gateway)

SevenCode is a coding-agent CLI aimed at the Seven AI API. `sevencode --json -p "…"` runs one task headless and prints its events, one JSON line each.

For covey it is the **fourth engine**, and the interesting part is not that there is a fourth. It is that this one sits in front of the **same gateway** [`educa-ai`](23-educa-adapter.md) already drives: educa-ai reaches educa through the Claude Code harness, SevenCode reaches it through a harness of its own. An organisation on Seven AI therefore gets a choice of agent loop — different tool set, different session handling, different cost of a turn — rather than a second choice of endpoint, which [`18-runtimes-capacity.md`](18-runtimes-capacity.md) deliberately does not count as an engine.

Status: **the surface is read off the 1.0 line the adapter drives** (`internal/daemon/runtime_sevencode.go`, which names the source line of every flag). One real multi-step task against the gateway is still outstanding.

## What this document rests on, and what it got wrong

The binary is the source of truth. The version matters more here than elsewhere, because there are **two countings**: the npm package `sevencode` publishes `0.0.0-…`, `0.0.1`, `0.0.2` — `--version` on the installed CLI answers `0.0.2` (13.09.2026) — while the source project's `package.json` counts `1.0.7`, `1.0.16`. An image can only be pinned against the first, and only `sevencode --version` says what is actually installed.

The first revision of this page described `-p`, `--auto`, `--json`, `--resume` and `SEVENCODE_API_BASE` from a `--help` of version 1.0.7. **That description was of the 1.0 line, and it was right** — what it left unsaid was that the binary installed beside it was the npm build, a different program. The correction written in the next revision ("the shipped CLI does not have those flags") was therefore measured against the wrong artefact and made the page wrong about the engine it documents.

**The name covers two programs, and this page held both of them in one column** — which is not a typo but the reason an adapter drove the wrong CLI for a while. Writing down which is which is the point of this section.

- **The npm package `sevencode`** publishes `0.0.0-…`, `0.0.1`, `0.0.2` and nothing since 31.03.2026, so `--version` answers `0.0.2`. It is an **opencode** build: the help prints `opencode …`, the wrapper honours `OPENCODE_BIN_PATH`, configuration lives under `~/.config/opencode`, every variable it reads is named `OPENCODE_*`, and its artefacts are Bun-compiled platform binaries (`sevencode-core-<os>-<arch>`).
- **The engine covey ships** is the 1.0 line, built from the project's own source: one bundle `build/sevencode.js` (esbuild, `target: node22`, Node ≥ 22.13), so **one artefact serves every platform** and the Node that the sandbox image already carries runs it. Surface: `-p <text>`, `--json`, `--ask`/`--plan`/`--accept-edits`/`--auto`/`--yolo`, `-c`/`--continue`, `--resume`, `--model`, `--no-config`; endpoint in `SEVENCODE_API_BASE`, token in `SEVENCODE_API_KEY`. Home is `~/.sevencode` (override `SEVENCODE_HOME`): `credentials.json`, `skills/<name>/SKILL.md`, `AGENTS.md`, sessions under `projects/<project-slug>/<file>.jsonl`.

| Measured from the 0.0.2 build — true of it, and of nothing else | The 1.0 line |
|---|---|
| `run [message..]`; inside `run`, `-p` is `--password` | `-p <text>` — the prompt is the flag's **value**; a flag it does not know is **ignored**, not rejected |
| `--format json`, on `run` | `--json` — one JSON line per event, the event union written out unchanged |
| `-s`/`--session <id>`, `-c`, `--fork` | `--resume [id]`, `-c`/`--continue` — and an unknown id exits **0 having written nothing** |
| permissions come from the configuration; `run` rejects what it is not allowed | a mode chosen at the command line and decided in advance — nothing brokers a single call, so the caller decides once |
| provider and endpoint are configuration; `{env:VAR}` reads a variable into it | `SEVENCODE_API_BASE` + `SEVENCODE_API_KEY`; `.env` in the work directory is read either way |
| login at `<data>/auth.json` | login at `<home>/credentials.json` |

The 1.0 line also brings two behaviours that a sandbox meets head-on: it **updates itself during a plain `-p` run** (throttled, replacing its own file — `SEVENCODE_NO_AUTO_UPDATE=1` on a read-only engine layer), and it reports **why a turn ended** (`done.stoppedBy`: model, turns, truncated). A turn limit cannot be *set* on this engine, but it can now be *read*, which is the difference between a run that finished and one that ran out.

There is a second lesson in that table, and it is uncomfortable. An earlier revision **did** name a public repository whose README described `run`, `--format json` and `--model provider/model` — and that attribution was removed as "a different program with a different surface". It was not a different program. The description was right and the help that displaced it was wrong. So the rule this page opened with holds, with the emphasis moved: read the binary, and when a second source disagrees with what you think you read, run it rather than choosing.

**How the rest is known.** The adapter was written against the 1.0 source and tested against a fake binary that speaks its event stream (`runtime_sevencode_test.go`). Everything below describes the 1.0 line; the 0.0.2 build appears only in the table above.

## Why this is an engine at all

`18-runtimes-capacity.md` says a different provider behind the same engine is a matter of endpoint and credential, not a new adapter. That holds, and it is not the case here: what differs is the **harness**, and the harness is what an engine descriptor declares. A different tool set, a different session store, a different permission model, its own configuration document, Node ≥ 22 in the sandbox — none of that is "the same engine with another base URL", which is the argument that made educa an engine, one layer further in.

## Auth

The 1.0 line reads its endpoint and token from two variables of its own, `SEVENCODE_API_BASE` and `SEVENCODE_API_KEY`.

| Kind | Secret key | Delivery |
|---|---|---|
| token (`api_key`) | `sevencode_api_token` | as `SEVENCODE_API_KEY`, brokered per run |

The CLI also keeps a login of its own under `<home>/credentials.json`. covey does not write it: a login left standing in the agent home would be a long-lived secret in the data plane, which [`04-identity-secrets.md`](04-identity-secrets.md) exists to prevent.

**The endpoint is the operator's.** `SEVENCODE_API_BASE` comes from the engine's configuration in the catalogue ([`26`](26-engine-catalogue.md)) or from the host; covey invents none, which would send a brokered token somewhere nobody authorised.

The broker path is otherwise unchanged: the control plane picks the credential per waking phase ([`18`](18-runtimes-capacity.md)), hands it over with a TTL, and the daemon puts it into the child environment — last assignment wins, so nothing this adapter appends can bury the token that was brokered for the run.

## What the run looks like

`sevencode --json --auto [--resume <id>] [--model …] -p <message>`, in the work dir, with `HOME` at the agent home and the daemon's own `COVEY_*` variables stripped (`childEnv`, as with every engine).

- **The prompt is the value of `-p`** and goes last. There is no `run` subcommand.
- **`--auto` is named, not left to the default.** Permissions are decided once by the mode flag, and in a run with no terminal nobody is asked afterwards: the asking modes produce a run that cannot write, the mode that skips checking reaches past what the broker allowed. It is not a hole in the guard rails — what an agent may reach outside its sandbox is decided by the broker, the egress point and the policy engine ([`06-observability-control.md`](06-observability-control.md)), all of them outside the runtime.
- **Three variables are pinned.** `SEVENCODE_HOME=<agent home>/.sevencode`, so sessions and skills live in the one directory that survives a sandbox; `SEVENCODE_LANG=en`, so CLI prose in the record does not follow the image's locale; `SEVENCODE_NO_AUTO_UPDATE=1`, because the engine layer is read-only and pinned by digest.
- **The events are the record.** Every line goes into the recording as it came, exactly as with Claude Code.
- **The result is the text deltas.** `applyStatus` turns the closing status line into `done` / `blocked` / `escalated` as elsewhere; without a marker the run is `done` with the whole text.

### The event stream

One JSON object per line, the CLI's own event union written out unchanged. The adapter acts on four types and leaves the rest to the recording:

| `type` | What the adapter does |
|---|---|
| `text_delta` | appends `text` to the result — the status line may sit in the last turn |
| `usage` | adds `inputTokens` / `outputTokens`; the figures are per turn, not cumulative |
| `tool_start` | counts the call — a run without one and without text did nothing |
| `error` | collects `message` for the run's error text |
| `done` | reads `turns` and `stoppedBy` |

The stream also carries `thinking_delta`, `reasoning_summary`, `tool_delta`, `turn_end` and more; they stay in the recording.

**It speaks the feed's vocabulary.** The activity feed reads Claude Code's events. Beside each raw line that says what the agent does, the adapter records its Claude-shaped twin, marked `covey_translated: "sevencode"` (#319):

- `assistant_message` becomes `assistant`; its blocks are already `text`, `thinking` and `tool_use` in that shape.
- `tool_output`, or `tool_end` for a call without output, becomes `user` with a `tool_result`, which closes the call.
- `done` becomes `result`, with the turns, the tokens so far and whether the run was cut off.

The feed gives SevenCode's own lines and every `*_delta` no line of their own.

**It resumes — from the session file, not from the stream.** No session id stands in the stream, and `--resume` with an id the CLI has never seen exits 0 having written nothing. So the adapter takes the session from where the CLI keeps it (`<home>/.sevencode/projects/<slug>/<id>.jsonl`) and refuses a resume whose file is not there before the child starts. `Capabilities.Resume` is `true`; a resumed run sends only the new input.

**It says why it stopped.** `done.stoppedBy` is `model` when the run finished, `turns` or `truncated` when it was cut off with work left. A cut-off run is recorded as an error, not as done. The limit itself cannot be set.

**Doing nothing is not done.** A run that ends with no tool call, no text and so no status line has not worked the task. It is recorded as failed, with the reason naming what was missing, not as done. Otherwise the heartbeat would move its watermark past work nobody looked at, and the task would leave the backlog (#299).

**It counts tokens, not money.** There is no cost field, so `Prices()` stays empty for the reason educa's does ([`23`](23-educa-adapter.md)): what a token costs follows from a contract, not a published table.

**It goes out through the egress proxy.** The CLI is a Node program, and Node reads `HTTPS_PROXY` only with `NODE_USE_ENV_PROXY=1`. The runner sets it beside the proxy variables ([`16`](16-runner.md)), so the model endpoint has to be on the allowlist like every other host (#1004).

**It loads skills** from `<home>/.sevencode/skills/<name>/SKILL.md`; `Capabilities.SkillsDir` is `.sevencode/skills`.

## Open points

1. **The system prompt.** The CLI has no flag for one, so the compiled config goes in front of the task in the same message — a weaker position than a system turn, and it is the position the closing `COVEY_STATUS:` line is asked from. The way out is `AGENTS.md` under `SEVENCODE_HOME`, which the CLI reads as instructions; since covey points that home at the agent home, it is a file in a directory covey owns.
2. **The reasoning lever.** The 1.0 line has none, and no model list: `--model` is passed through, and which models exist belongs to the instance behind it. `EffortLevels` stays empty.
3. **Turn limit, tool scope, MCP.** `MaxTurns` and `AllowedTools` are inert on this engine — the CLI has a mode, not a tool list — and the action proxy's MCP document is not passed: the target actions go by shell through the action port.
4. **One real task.** A multi-step task against the real gateway (read code, find the defect, fix it, re-run the check) before this engine is offered anywhere, as with Seven AI (`runtime_educa_task_test.go`). A run that completes is not a run that works.

## Not done here

Installing the CLI is left to the image or to the **engine catalogue** ([`26-engine-catalogue.md`](26-engine-catalogue.md)), which is the shape this page asked for before that catalogue existed. The catalogue entry delivers the 1.0 bundle (`build/sevencode.js`), which the Node of the sandbox image runs on every platform.

Which engine an agent is set to, and whether its CLI can be found at all, is answered before the first run rather than by it ([`26`](26-engine-catalogue.md), #221).

---

**Related:** [`23-educa-adapter.md`](23-educa-adapter.md) (the gateway this harness reaches, and why its price is not inherited) · [`12-claude-code-adapter.md`](12-claude-code-adapter.md) (the harness this one competes with, and the seams it defines) · [`19-codex-adapter.md`](19-codex-adapter.md) (the precedent: declare what is verified, leave the rest out) · [`26-engine-catalogue.md`](26-engine-catalogue.md) (where the binary comes from) · [`18-runtimes-capacity.md`](18-runtimes-capacity.md) (engines, credentials, what an unmeasured run means) · [`04-identity-secrets.md`](04-identity-secrets.md) (brokered credentials, file delivery)
