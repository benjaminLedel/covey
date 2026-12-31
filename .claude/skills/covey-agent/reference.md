# Reference: bundle schema & target systems

## Bundle schema (`covey.agent-config`, version 1)

An agent bundle is a JSON file. Mandatory are `kind`, `version`, `agent.slug`,
`agent.display_name` and `files`. Everything else is optional.

```json
{
  "kind": "covey.agent-config",
  "version": 1,
  "agent": {
    "slug": "covey-support",              // unique per org, [a-z0-9-]
    "display_name": "covey Support",
    "runtime": "claude-code",             // currently the only runtime
    "model": "",                          // optional, empty = the runtime default
    "effort": "",                         // optional, empty = the runtime default; the levels are declared by the
                                          // engine (claude-code: low|medium|high|xhigh|max) — a level its engine
                                          // does not know is rejected on import
    "independence": "",                   // optional, how much it decides by itself: "ask" (asks early), "" (asks when
                                          // in doubt), "decide" (takes the obvious choice and reports it), "carry"
                                          // (asks only when it cannot go on); approvals and limits stay
    "max_turns": 0,                       // optional, 0 = default (30)
    "budget_usd": 0,                      // optional, 0 = no cap (kill switch on exceeding it)
    "budget_period": "lifetime",          // optional, "lifetime" (default) or "month": the cap per calendar
                                          // month; the budget pause then lifts on the first of the next month
    "supervisor_email": "",               // optional, assigns the manager
    "webhook_enabled": false,             // optional, generates a fresh token on import
    "warm_sandbox": false                 // optional, keeps the sandbox live between runs (dev/test only)
  },
  "files": {
    "SOUL.md": "...",                     // role, mission, tone, limits
    "CAPABILITIES.md": "...",             // what it can do / is not responsible for
    "PLAYBOOKS.md": "...",                // step by step per assignment
    "ACCESS.md": "...",                   // access (system + scope)
    "HEARTBEAT.md": "..."                 // triggers (interval, nur-wenn, aufgabe)
  },
  "stages": [ { "name": "In progress", "color": "#..." } ],       // optional: backlog columns
  "guardrails": [ ... ],                                          // optional: policy rules
  "egress_templates": [ { "name": "...", "hosts": [ ... ] } ],    // optional: permitted hosts
  "skills": [ { "name": "...", "description": "...",              // optional: capabilities
                "origin": "agent",
                "files": { "SKILL.md": "...", "reference.md": "..." } } ],
  "secrets": { "org_keys": [], "agent_keys": [] }                // optional: ONLY NAMES, never values
}
```

**For a config update `files` and `skills` suffice** (`POST /agents/{id}/config/import`);
the remaining fields only take effect when creating anew (`POST /agents/import`).

### Skills — procedures that not every run pays for

Everything in `files` sits in the system prompt on **every** run. For identity and limits that
is right, for procedures it is not: an agent with five playbooks pays for all five even when the
run establishes after three turns that there is nothing to do. A skill inverts that — only its
`description` sits in context permanently; `SKILL.md` and the extra files are read by the runtime
only when it pulls the skill.

- `name` — `[a-z0-9-]`, max. 63 characters. Becomes the directory name in the agent home and
  therefore the `/slash-command`. **Not renameable** (references would point into the void); to
  change it, create a new one and delete the old.
- `description` — the only text that costs context permanently. One sentence saying **when**
  to pull the skill ("Use this when: …"), max. 500 characters.
- `origin` — `"agent"`: belongs to this agent only. `"library"`: sits in the org library and is
  linked to it; on import an already existing version of the same name there is **linked instead
  of overwritten** (it may belong to other agents) — the import reports that as a warning. If the
  field is missing, `"agent"` applies.
- `files` — `SKILL.md` is mandatory (without it the runtime does not recognise the directory as a
  skill). Max. 32 files of 256 KB each, relative paths without `..`. The `SKILL.md` frontmatter is
  cut off on import and may fill `name`/`description`; what is stored is the body, so that the
  description does not sit in two places.

**Rule of thumb:** `PLAYBOOKS.md` keeps what the agent needs in nearly every run (the standard
procedure). What rarely applies but is then extensive moves into a skill —
special cases, checklists, templates, reference tables.

### The five config files

- **SOUL.md** — identity and mission. The templates' structure: `## Role`, `## Assignment`,
  `## Tone`, `## Limits`. This is where the behavioural rules belong (done-not-blocked,
  idempotency, a visible trace per run, breaking up instead of the turn limit, hand-off).
- **CAPABILITIES.md** — a terse capability list + `## Not responsible for`.
- **PLAYBOOKS.md** — numbered procedures per assignment; the concrete action calls.
- **ACCESS.md** — access, one line per system: `- system: <name> scope: <a>,<b>`.
- **HEARTBEAT.md** — triggers, one line per trigger:
  `- alle: <interval> nur-wenn: <system>:<kind> titel: <short> aufgabe: <concrete>`.
  Optional `nur-zwischen: HH:MM-HH:MM [Zone]` limits an entry to a time of day
  (e.g. `08:00-18:00 Europe/Berlin`; may wrap midnight). A day and a night
  cadence are two entries with complementary windows and their own titles.
  An agent that keeps a waiting list as a wiki page gates on it with
  `nur-wenn: wiki:<page>`: it wakes only while the page has an open entry
  (`- …`, `1. …`, `- [ ] …` or a table row) — so entries are list items, and
  a settled one is removed or ticked off.
  The keys are German because a parser reads them — they are the data format, not text.

## Target-system catalogue

Registered built-in systems (as of this repo): `gitlab`, `github`, `jira`, `confluence`, `email`, `dev`,
`browser`, `teams`, `zammad`, `salesforce`, `sharepoint`, `nextcloud`, `mcp`. **Authoritative**
are the `SetupDoc()`/`PromptDoc()` of the plugin — they live in the plugin pack
(`covey-plugin-pack/<name>/plugin.go`), not in this repository, and the exact scopes and actions
are there.
Frequently used:

| System | Scopes (ACCESS) | What for / core actions |
|---|---|---|
| `gitlab` | `read,write,comment` | Issues/MRs: list_issues (including `milestone`, `assignee`), get_issue, checkout, read_file, create_issue, comment, list_notes, assign, set_labels, set_state, commit, create_merge_request, comment_mr, approve_mr, upload, download_upload, list_todos, mark_todo_done. Heartbeat: `nur-wenn: gitlab:issues` (any open issue in scope), `gitlab:issues:assigned` (the bot's own), `gitlab:issues:assignee:<username>[:<group/project>]` (a person's queue, optionally one project), `gitlab:issues:project:<group/project>` (one project), `gitlab:mr` (own MRs with feedback or in conflict), `gitlab:review`, `gitlab:mrs:assigned` (MRs handed to the bot), `gitlab:todos` (pending GitLab to-dos: @-mentions, review requests — needs a token per agent), `gitlab:inbox` (assigned issues, assigned MRs and to-dos together, for a Posteingang heartbeat) |
| `jira` | `read,write,comment` | The board beside the repository: search_issues (JQL), get_issue, list_comments, list_transitions, transition (by transition OR status name), assign, comment, update_issue (custom fields by their name), create_issue, link_issues, log_work, list_attachments, download_attachment, attach_file. Cloud and Data Center from one credential; give a developer agent `jira` AND `gitlab`/`github` — Jira holds the ticket, not the code, and the issue key in front of every commit message is what ties them together |
| `confluence` | `read,write,comment` | The company's documentation: search (words or CQL), get_page (by id or title), list_children, list_comments, list_attachments, download_attachment, append_to_page, update_page, create_page, comment, add_labels, attach_file. Pages arrive and leave as Markdown. NOT a source of work — no heartbeat entry belongs to it; pair it with `jira` or `gitlab` |
| `email` | `read,write` | IMAP/SMTP: list_unread, get_message, reply, mark_seen, get_attachment (the attachment into the sandbox, then the read tool/vision) |
| `dev` | `exec,processes` | The sandbox shell: exec, start/stop/logs/list (bring a dev server up) |
| `browser` | `navigate,content,screenshot,click,type,viewport,scroll,press,hover,select,emulate,console` | Every agent has it without a line; name it only to narrow the scopes, or `scope: none` to go without. Headless Chrome; CSS + `:has-text("…")`; screenshot with `highlight`+`label`; `viewport` presets run phones/tablets as real mobile devices; `emulate` = dark mode, reduced motion, contrast, vision, locale, time zone; `console` = page errors and failed requests |
| `teams` | see SetupDoc | Microsoft Teams |
| `zammad` | `read,write,comment` | Zammad tickets (spec/13): list_tickets (the tickets assigned to an owner — `me`, `nobody`, a login — in new/open states), search_tickets, get_ticket, list_articles, reply (internal:true = a note, false = the customer reads it), set_state, assign, escalate. Heartbeat: `nur-wenn: zammad:assigned` (own user), `zammad:unassigned`, `zammad:owner:<login>` (that person's queue plus the agent's own). Webhook optional |
| `sharepoint` | see SetupDoc | SharePoint / Teams files |
| `mcp` | see SetupDoc | The generic MCP adapter |

The secrets a system needs (e.g. `gitlab_token` + `gitlab_url`, IMAP/SMTP access) are in its
`SetupDoc()` — name them to the user for assignment after the import; values never travel in the
bundle.

## Custom secrets in action parameters (`{{secret:<key>}}`)

An agent sometimes needs a credential that is not a target-system token — e.g. a login for a
staging environment it drives through `browser`. Store it as a **custom, agent-scoped secret**
(`PUT /api/v1/agents/{id}/secrets/{key}`, body `{"value":"…","sensitive":true}` — set once through
the API/UI, never in the bundle) and reference it inside any action's string parameter with the
placeholder `{{secret:<key>}}`, e.g.:

```json
{"action": "browser:type", "params": {"selector": "#password", "text": "{{secret:misavo_staging_pass}}"}}
```

The action proxy substitutes it **inside the sandbox, after the model has already committed to the
tool call, right before the plugin runs** — the plaintext value never sits in the model's own
context/prompt, and the audit log still records the placeholder, not the value. No `ACCESS.md`
entry is needed for the key; the explicit `PUT .../secrets/{key}` onto that specific agent (or an
org secret assigned to it) is itself the authorization — nothing resolves for an agent it was not
stored/assigned for. Keep the placeholder in `PLAYBOOKS.md` exactly as written above; do not resolve
it yourself or ask the runtime to print it — the point is that no one, including the model, ever
sees the value.

The same route covers **private dependencies** in a development agent's playbook. `dev:exec` runs
its `cmd` through `sh -c`, so the value lands in that one process's environment and never in the
home:

```json
{"action": "dev:exec", "params": {"cmd": "NPM_TOKEN={{secret:npm_token}} npm ci"}}
{"action": "dev:exec", "params": {"cmd": "COMPOSER_AUTH='{{secret:composer_auth}}' composer install"}}
{"action": "dev:exec", "params": {"cmd": "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0='url.https://oauth2:{{secret:git_deps_token}}@gitlab.example.org/.insteadOf' GIT_CONFIG_VALUE_0='https://gitlab.example.org/' flutter pub get"}}
```

The last line gives a `git:` dependency its credential for that one git call, not through
`.gitconfig`. When writing such a playbook step, state the limits too: the placeholder is resolved
only in actions (`dev:exec`, `dev:start`, …), never in the runtime's own Bash tool, where it would
reach the shell literally; the command's output goes back to the model unmasked, so a tool that
echoes its URL leaks the value; and the repository's install scripts can read the environment, so
the token should only be able to read packages.

## Platform actions (`covey/…`)

Besides the target systems, the action proxy knows the pseudo-system `covey` — actions on the
control plane itself. They need **no `ACCESS.md` entry** (no credential, no egress) and are open
to every agent; the compiled system prompt explains them to it.
It is still worth anchoring them in `PLAYBOOKS.md` at the right places:

| Action | Params | What for |
|---|---|---|
| `set_stage` | `{"stage":"<name>"}` | The kanban column of the running task (purely presentational) |
| `add_note` | `{"content":"<text>"}` | An interim state on the task |
| `remember` | `{"content":"<fact>"}` | A single fact into memory |
| `wiki_search/read/write/delete` | see the prompt | The linked long-term memory (spec/05) |
| `org_chart` | `{}` | Look responsibilities/escalation paths up at runtime |
| `create_task` | `{"title":…,"body":…,"agent":"<slug>","priority":1..9}` | A subtask (without `agent`) or a delegation to a colleague |
| `message` | `{"to":"<e-mail or display name; empty = supervisor>","text":…}` | A word to a person of the organisation, into their direct conversation (#537). They are notified; the answer comes back as a message or a task. The run goes on — a question that has to STOP the work is the parked task (`blocked` + `question`) |

Three of them need care when designing:

- **`create_task`** is the way out of assignments that are too big: close the partial result off,
  file the rest as a task — instead of carrying on to the turn limit. As the only `covey` action
  it runs through the guard rails (`covey:create_task`, on delegation
  `covey:create_task:foreign`), so it can return `denied`/`pending`. The platform refuses
  duplicates of the same title, chains that are too deep and too many tasks per run — the
  playbook should not run into that in the first place.
- **`message`** is how an agent reaches a person without stopping: "the target branch
  is missing on the project page, I am touching nothing until you say which". Write it into
  the playbook wherever the agent would otherwise guess or bury a question in its result.
  It is a guard-rail subject (`covey:message`), so an organisation can put an approval in
  front of it or deny it per agent. On an instance that does not have it yet the action
  answers with an error — the playbook should name the fallback (the parked question, or
  the result).
- **`set_stage`** creates missing columns automatically. Prescribe a **fixed, small** set of
  names in the playbook that name working *states* (`Triage`, `Analysis`, `Waiting for
  review`) — never the item (`#83 CSV import`), never synonyms for the same state. Otherwise the
  board grows a dozen dead columns within days.

## API endpoints

| Purpose | Call |
|---|---|
| Create anew | `POST /api/v1/agents/import` (body = the bundle; `?slug=` overrides on a collision) |
| Update the config | `POST /api/v1/agents/{id}/config/import` (body = the bundle; only `files` take effect) |
| Export/share | `GET /api/v1/agents/{id}/export` (a bundle download, without secret values) |
| Diagnostics (runtime) | `GET /api/v1/agents/{id}/diagnostics` (the full state including the recording) |

All are RBAC-protected (manage role; export/diagnostics also security). Auth by an admin session
or a bearer token. Always ask the user for the base URL and auth, never hardcode them.
