# 27 — The mobile app: the chat where the person is

**Status: a first slice is built** (#329, `mobile/`): the connection screen with an API key as the interim badge, what waits (read-only), the colleagues, and the per-agent thread with message and reply. Since #440 and #441 the app is specified against conversations instead: the list of conversations and the conversation, with the people and agents to start one from, and what waits standing inside the conversations rather than in a list of its own. Decisions 1–4 below are open, so it is a prototype and called one. The same project builds the desktop app (#334): the same surfaces side by side on a wide window, pairing through a `covey://` link instead of a camera. What it builds on: the chat in covey (#298 — `internal/httpapi/chat.go`, `web/src/team/`), which since #328 has to be switched on per organisation — off, the instance refuses a message with 403, and the app reads `TeamSurface` from `/auth/me` to say so before anybody types. This document is written for the developers who build the app, and it says what they may rely on, what they have to ask for, and what the app must never do.

## Why an app

The chat made handing work over possible. It did not make the way back work. The moment that decides whether an agent is a colleague or a tool is the moment it stops and waits — *"may I answer Globex directly?"* — and that moment is not at a desk. Today it lies in a browser tab somebody opens when they happen to think of it.

The cost of that is measurable in the object: a task in `blocked` costs nothing to hold and everything to hold too long. The agent has done the work up to the question; until the answer comes, its context is parked and its sandbox is gone. Every hour there is an hour in which the ticket it came from ages.

So the app has exactly one job: **carry the question to the person and the answer back**. Everything else it does is in service of that.

The web has the same places under the same names since #926 (`web/src/places.ts` beside `mobile/lib/admin/areas.dart`): what is learned in one is found in the other.

## The places

Five (#886), the same on a phone and in a wide window, some with several views switched in the title:

| Place | Views | What it holds |
|---|---|---|
| Team | Live, List, Org chart | what waits for the person, decided in place; who is at work and on what, who rests; everybody by department; the reporting lines |
| Conversations | — | every agent, the groups and the colleagues in one list, whoever waits on top; filters for those who wait and those who work |
| Tasks | Tasks, Workflows | the open and the finished tasks of every agent whose work this seat sees, a new one with whom to give it to; the workflows |
| Knowledge | Pages, Notes, Skills | the wiki pages of those same agents ([`05-memory.md`](05-memory.md)), the person's own notes, the organisation's skills |
| Administration | — | the rest of what the web administers, in groups |

The app opens on Team. A wide window holds the places in a sidebar with the conversations under them, whichever place is open; the administration unfolds there instead. A seat without an organisation has its notes and nothing else.

**The search** (#927) reaches everything from every place: the magnifier, ⌘K (Ctrl+K) or the slash. The magnifier stands once (#936): at the head of the conversations where they are in the sidebar, otherwise at the top. It finds colleagues by name, role and department, whoever waits first, and groups and conversations between people by name and member; with a colleague marked it searches the conversation with them (`GET /agents/{id}/thread?q=`) and opens it at the line that was found, also where that line is older than what the conversation loads.

**In a conversation** the magnifier in its head, beside the panel's, opens the same pop-up with that colleague marked (#939); what is picked is shown in its place in the conversation, and taking the mark off leads to the search over everybody. A group or a conversation between two people is searched in what the screen has read of it.

**The "+"** stands beside the mark on every page, in the web as in the apps (#940), and names what can be started: a conversation, an agent for whoever may create one, a note; the apps add the recordings.

**A recording can always be called off** (#976). A meeting is paused, ended and saved, or discarded, from one group of controls at the bottom; paused means that the microphone is closed, not only ignored. Discarding it and going back ask first once something was heard, and the recording goes on until the answer. Loading the speech model can be left, and a start that failed is tried again on the same page. Dictation into a note can be dropped, and the note then reads as before. On the Mac the capsule that shows a dictation into another program has a button to drop it and one to put it in; Escape drops it too and is taken from the other programs only while a dictation runs. What is dropped is neither inserted nor, from then on, sent anywhere.

Two reads carry the lists over all agents: `GET /tasks` (open; `?state=finished` for the newest finished ones) and `GET /wiki/pages` (`?q=` searches title and content). Both ask the access to each agent as the agent's own routes do: an agent whose work the seat does not see is left out, and a task that came from somebody else's conversation comes without its words.

## What the app is

Two surfaces, and a directory to start from ([`28-team-surface.md`](28-team-surface.md) defines what a conversation is):

1. **The conversations.** This person's conversations, direct and group, newest first, with what is unread. What waits stands with the team as well (Live); it is decided in either. What waits for this person stands in the conversations as **decidable entries** — the agent's questions, the approvals a guard rail is holding ([`06-observability-control.md`](06-observability-control.md)), the open points of a review ([`21-operations-and-improvement.md`](21-operations-and-improvement.md)) — and a conversation holding one says so in the list.
2. **The conversation.** Its members and its messages: what was handed over, what an agent answered, what it asked, what came out of a task opened here, and the entries waiting for a decision — with the decision where this person may take it, and the name of who decides where they may not. The compose box at the bottom does what the web's does: a message is handed to the agent, a reply answers the parked task. In a direct conversation the agent answers every message; in a group only when it is addressed — mentioned, or replied to on its own message. Over the empty compose box stand messages that fit the moment and are sent with one tap (#928): how far a running task is, what a result comes to, how to begin. They are gone while something is being written, and where the agent offers answers of its own. A notification opens the conversation it is about.
3. **The people and agents** this person may write to — the place a direct conversation is opened or a group started, not a surface of its own weight.

## What the app covers

**Everything the web does** (#884). An earlier version of this document drew a line between the console, for whoever runs a workforce, and the app, for whoever works with one, and kept the administration in the browser. That line is gone: a person who runs the organisation has the same phone as everybody else, and on the desktop there is no reason to leave the app for a browser tab. What stays of the reasoning is the order — the work comes first, and the administration is the last place.

- **The agent beside its conversation**, in tabs: profile, tasks, browser, files, activity, and on the technical level the terminal — the commands it ran, to read along. What it knows (its memory) and can do (tools and skills) is opened from the profile. Which of them a seat sees and what it may change there follows the same access the web asks for (`access` on the agent, the seat role) — a seat that sees metadata only gets the profile. A task can be discarded (after a question), put back, archived, and followed into its recording. A file opens the way the web shows it, a PDF page by page, drawn by the system on the device; what the system cannot open is offered for saving. A way of working is read, changed and removed where it stands (#881). A system that is enabled for the organisation is connected to the agent under tools and skills: the scopes are chosen, the access is written, and whoever may hand out the organisation's stored key does so in the same step (#882); a system the organisation has not turned on yet is set up from the same place (#884). Beside a conversation the agent's sheet takes any share of the width that leaves both readable (#883). A skill is edited whole, with its additional files and the optional fields of its format, and imported from a link or a ZIP file, checked before anything is stored.
- **The first start.** Everybody is asked once per device how much they want to see (simple, standard, technical). Whoever may set the organisation up is led through the steps still open — name, model credential, organisation, first agent, first task (`/setup/…`) — and finds the way back to them in the settings. A credential typed there goes to the instance and is neither kept nor shown again. The system's question about notifications comes after these, not over them.
- **The administration** (#884, #886), in five groups: rules (guard rails, internet access, audit), tools (connections, credentials, voices, templates), company (members, costs, settings), technology (machines, requests, sign-in, diagnostics) and installation (the platform). How many of them show follows the level of detail the person chose — on *simple* the everyday ones, on *technical* all —, and a line at the end says that there are more. A page is shown to the seats the web shows it to, and the instance decides what they may change. Tables of the web are rows here, at every width.
- **The menu at the person** (#951) is the web's, entry for entry and in its order: who is signed in, the organisations, one's own workspace by itself, profile and settings, help, signing out. The view is a setting of the profile; the introduction and the source stand in the help. Only the web's entry for the apps is missing. An organisation this device is not connected to yet stands among the others and connects when chosen. The help reads the same texts as the web's drawer (`help.topics`).
- **The personal workspace** (#948, [`09-…`](09-enterprise-model.md)) stands in the menu at the person, below the organisations and apart from them, and signing in or pairing brings its connection along. In it the administration is called *Settings* and holds the workspace's own page, the connections and the credentials; the org chart, workflows and skill library are not there. While its agents wait for the limit, a line says so above every place.
- **This computer** (#885), in the Mac app: folders shared with agents, and agents that work here — see below.

**Creating an agent** (#889) is a path of four pages, in the app as on the web (`/agents/new`): the job — in one's own words, in a field that stands open at the top, or a ready-made role from the templates under it (#894) — then name and bird ([`02-…`](02-agent-model.md)), then the systems it works with and where it runs (#917, [`20-…`](20-hiring-and-setup.md)), then the first task. The agent exists as a draft from the second page on; the last button hires it, and until then it can be left as it is.

**The birds on the desktop** (#913), macOS only: the agents last written with sit as their birds on a branch in a corner of the screen, above other windows — as many as the person wants, from none, which is the default, to four —, with their state and a mark for what is unread. A click opens a small conversation there — the last lines, an agent's suggested answers, a line to write in — that takes the keyboard without bringing the app forward; everything else is in the app, one click away. They are drawn by an engine of their own, so they stay while the window is closed. They speak through the connection on screen, handed over inside the process, and go when it is disconnected. At rest they are still and stir only now and then, for the battery's sake.

**What still begins in the browser**, because the instance asks for a browser session and not for a key: the own password, creating and rotating API keys, pairing another device, deleting the account, requiring SSO for everybody, the reports of messages an administrator deals with (#1033, reporting itself is in the app), and the sign-ins at another provider whose answer comes back to the browser that started them (the GitHub App, connecting Teams for oneself), and looking into somebody's personal workspace as the operator. The app says so where the action would be and names the address.

## This computer

The agents live at covey, and the desktop app is a runner ([`16-runner.md`](16-runner.md), "A person's own computer"). An agent works in the cloud unless somebody says otherwise. The desktop app asks where it is to work when it is created (#905), and "My computer" in the settings, on every level of detail, shows who works here and brings one's other agents. Nothing has to be switched on for it, and Docker is not needed (#922); where the organisation has switched it off, the app says so. Every list marks an agent that works on somebody's computer with a small laptop, in the app and on the web: that agent stops when the laptop is closed.

A folder is shared in one of two ways:

- **The folder stays on this computer.** The agent works here from then on, in a sandbox like any other, with the folder mounted under `~/shared/<name>`. Nothing is copied to covey — what the agent reads goes to its language model, as anything it reads does. The default for an agent one is responsible for; there is no size limit, and no agent while the computer is off or the app closed. Messages wait.
- **A copy is kept in step with covey.** The agent stays where it is and works with the copy in its home, whether this computer is on or not. At most 20,000 files and 10 GB, 64 MB per file.

The folder is shared as soon as it is chosen, to read and write; whether the agent may write is changed at the folder. **Keeping in step** compares three states — the folder, the copy, and what both were at the last round — so a deletion is told from a file never seen. A file changed on both sides is kept twice. What the agent deletes goes to the trash of the computer, never away; a folder that is suddenly empty or missing (an unplugged drive) deletes nothing at covey; links are not followed; a home read from its last snapshot is not mistaken for what the agent did. In a read-only folder the agent's changes stay in its copy. Ending the sharing removes the copy and leaves the folder.

**The folder shows how the sync is going** (#934): a mark at its icon says whether it is in step, being carried, waiting or in need of attention; a bar counts the files while they are carried, from the first one on; and in step the line names how many files and how much they are, and when the last change was carried. The page about this computer says the same beside each agent whose folders are kept in step.

The whole disk, a home directory, `~/Library` and hidden directories cannot be shared. The paths stay on the computer: the instance learns a folder's name, not where it lies.

An agent that works here can be moved to covey at any time. With folders that lie only here the app asks: keep them in step first — the agent moves once they are there — or go without them. Elsewhere, on the phone and in the browser, the agent's profile names the computer and offers the way back, and a line in the conversation says whether the computer is on.

The work is done by `covey-runner` inside the app's bundle, with `coveyd` beside it for agents that run without Docker, started by the app and ending with it. It reads what is wanted as JSON lines on its standard input, tokens included, so none of them is an argument or an environment variable another process could read. The app of the Mac App Store runs in a sandbox that lets it start nothing and has none of this; the Windows app does not carry it yet. With several organisations connected, the one on screen is the one whose folders and agents run.

## The server: there is none

**The one constraint that shapes the whole app: covey is self-hosted, and there is no covey backend.** Every installation is somebody else's machine at somebody else's address. The app therefore starts at a screen that no consumer app has: *where is your covey?*

What follows from it:

- **The instance URL is part of the account.** A person may hold seats in two organisations on two hosts; profiles sit side by side and are switched like accounts, not like settings. Inside one host a pairing covers every organisation of the account (#895): with `all_orgs`, `POST /auth/pair` answers one key per seat, each bound to its own organisation, because the browser session that made the code may switch to each of them. No key can widen itself later, so organisations still missing are connected in one step (#897): the app opens `/profile/app` in the browser with a one-time `state`, one click there makes the code, and the link back carries the `state`. Only with that value does the app redeem without asking; every other pairing link is confirmed first. `GET /version` says with `connect_app` whether the instance has that page. The person's photo opens the menu that switches, as on the web; disconnecting takes the login out of the instance with all its organisations.
- **The handshake is the open question.** Before a login, the only thing an instance answers without a badge is `GET /healthz` — and "ok" does not say that a covey is behind it. `GET /api/v1/version` does, and it sits behind the badge deliberately: which commit runs on somebody's instance is nobody else's business (`internal/httpapi/server.go`). So the app can check reachability before the login and the build only after it — and it then says which minimum build it needs, rather than failing feature by feature. Making version public would reverse a decision that was taken on purpose; if a pre-login handshake is wanted, it belongs to decision 1 and gets its own answer there.
- **HTTPS only.** A hostname without a dot, a `.local`, a company VPN and a self-signed certificate are all normal for a self-hosted product and all abnormal for an app store. How the app handles a certificate it cannot verify is decision 4 — it is not "just allow it".
- **No telemetry to us from the app.** The instance has its own channel to the project, with its own switch (`docs/operations/telemetry.md`). The app adds nothing to it. An app that phones home about a self-hosted product breaks the promise the product is sold on.

## Authentication: the third badge

covey has two badges today, and neither fits a phone:

| Badge | What it is | Why not here |
|---|---|---|
| Session cookie | HttpOnly, `SameSite=Strict`, set by `POST /api/v1/auth/login` | Deliberately unreachable outside a browser. That is the point of it. |
| API key | `covey_…`, carries the rights of its seat, cannot mint keys or change the password (`internal/httpapi/apikeys.go`) | A long-lived secret, typed by hand, living on a device that gets lost. |

What the app needs is a **device badge**: issued after a login on the device, bound to that device, revocable by its owner from the web interface, listed beside the sessions that are already listed there (`GET /api/v1/auth/sessions`). Short-lived access, refreshed silently, dead the moment somebody revokes it.

That endpoint does not exist yet. It is decision 1, it is covey's side of the work, and the mobile team cannot invent it — a badge is a security object and it gets designed once, in the control plane, for every client that will ever want one.

**Until it exists**, the key reaches the phone by **pairing** (#330): Profile & Settings shows a QR code carrying the instance address and a code that is good for one use and five minutes (`POST /auth/pairings`, session only); the app scans it and exchanges the code for an API key named after the device (`POST /auth/pair`, the one route without a badge — the code is the badge). The key is listed and revocable beside the others. That changes how the key gets to the phone, not what it is: it is still an API key, not the device badge.

**E-mail and password** (#912) are the first thing the app asks for, at app.covey.work unless another address is given. They are a way to the same pairing, not a badge of their own: the app opens a session with them, makes a pairing code in it, redeems the code and ends the session. The device keeps the key, listed and revocable like that of a scanned code, and neither the password nor the session. An address that signs in through single sign-on is sent to the browser, whose pairing card leads back. The QR code and a pasted API key stay beside it.

**Apple and Google** (#1019) stand on the same screen where the instance has them set up; it says so in `GET /public/signup-state`. They too are a way to the same pairing. The instance does the signing in, on its own pages and the provider's: in the system's sign-in window on the iPhone and the Mac, in the browser elsewhere. At the end stands a pairing code instead of a session, for the seat a session would have started in. The code travels in a link, and another program on the device may catch a link; so the app makes a secret first, gives the instance its SHA-256 when it starts, and shows the secret when it redeems the code. Without it the code is worth nothing, and an app that waits for its own sign-in takes no other code. For ten minutes such a key stands for the password when an account that has none is deleted, as a fresh browser session does. It is not the native sheet of Apple's own framework, which would need an entitlement in every signing profile and would work only with instances that trust the store app's identifier.

Before pairing, a prototype could only paste an API key into the Keychain / Keystore. That is an interim, it is written here so that it is not mistaken for the design, and an app shipped that way is an app that ships a long-lived org credential on a phone.

## The API the app builds against

Paths are relative to `/api/v1`, all of them behind the badge, all scoped to the seat's organisation. The conversation endpoints are specified by #440 and not built yet — their names here are the plan, not a contract; everything else exists today.

| Purpose | Endpoint | Notes |
|---|---|---|
| handshake | `GET /version` | build and commit of the instance |
| who am I | `GET /auth/me` | includes the seat role — it decides what the app may show |
| organisations | `GET /auth/memberships` | the organisations of the account; switching is choosing another key (`POST /auth/switch-org` is for browser sessions) |
| colleagues | `GET /agents` | filter out `status = applicant`: a draft is not a colleague |
| conversations | `GET /conversations` | this person's direct and group conversations, newest first, with the unread count and whether one holds an open entry |
| messages | `GET /conversations/{id}/messages` | a page of messages; members only |
| write | `POST /conversations/{id}/messages` | `{text}` → handed to the agent it addresses; a task it opens carries the conversation (`backlog_tasks.conversation_id`) and origin `chat:<email>` |
| files in a message | `POST /conversations/{id}/messages` as `multipart/form-data`, `GET /chat/attachments/{id}` | `text`, `reply_to`, `file` repeated — at most 10 files and 10 MiB together, checked in the app before the upload; each file is fetched with the key, a picture shown in place, anything else saved through the system's dialog ([`28-team-surface.md`](28-team-surface.md), #586) |
| mark read | `POST /conversations/{id}/read` | moves this member's read position |
| start one | `POST /conversations` | `{kind: direct, member}` returns the existing direct conversation or creates it; `{kind: group, title, members}` creates a group |
| older app versions | `GET /agents/{id}/thread`, `POST /agents/{id}/messages` | kept as aliases onto the direct conversation between this person and the agent |
| answer | `POST /tasks/{id}/reply` | `{text}` → a note, and the resume input if the task was parked |
| decide an approval | `POST /approvals/{id}/decide` | reached from the entry; needs the manage roles or `security` |
| decide an open point | `POST /improvements/{id}/decide` | reached from the entry; accept or reject with a reason, with the role check the proposal's files ask for |

A question can also be **discarded** (#891), after a confirmation: `POST /tasks/{id}/cancel` ends the task unanswered, and it can be started again from the tasks. `can_decide` on the entry says whether the seat may. A long question is cut to a few lines until it is opened, and the questions of one agent stand together beside its bird; the web does the same.

`GET /inbox?status=open&sort=urgent` feeds what waits in the app's live view of the team (#794, #886): what waits for this person, one list over approvals, the agents' open questions and the open points of reviews, with `total` and `pending` for the badge. The decision endpoints stay, and the app reaches them from the entry there or in the conversation.

An agent's open question (#797) is an entry of type `question`: a task standing `blocked` on a question for a person, which no pending guard-rail approval explains — a task parked on an approval is listed once, as the approval. Its `id` and `task_id` are the task's id, `title` the task's title, `created_at` when it was asked, and `question` carries `{task_id, task_title, text, asked_at}`, the text being the note of the task's latest transition to `blocked`. The list holds only the questions this person may answer at `POST /tasks/{id}/reply` — the manage roles, a member of the conversation the task reports to, or the agent's supervisor — and none of an agent that is stopped. The `urgent` order puts questions with the approvals, before the open points: in both an agent waits. A question is always `pending`; answering it moves the task out of `blocked` and out of the list. The app shows the questions as the Inbox's first group, each with the question in full and a reply field that answers in place, the agent's line above it opening the thread; a client that does not know the type ignores it.

The conversation message is the shape the app renders. One line, an author and a kind:

```
author: person | agent | system   (with the person's or agent's id)
kind:   message | note | question | result | error | approval | open_point
task_id, task_title, task_state, decision_id, decidable, decided_by, text, at
```

`author` says who wrote a line — a person, an agent, or the platform writing for the agent (an outcome, an entry) — and from it the app decides which side a line stands on, and nothing else. `task_state = "blocked"` on a `question` is what makes the compose box answer instead of ask — the same rule as on the web, and it belongs in the shared behaviour, not in each client's head. An `approval` or `open_point` is a **decidable entry**: `decidable` says whether this person may decide it, and when they may not, the entry names who does and offers no button. The field names are, like the endpoints above, the plan. The per-agent thread entry (`kind: message | note | question | result | error`) stays the answer of the alias endpoints.

The reply answers with `woken: true|false`. **False is not an error.** It means nobody was waiting; the text was written to the task as a note and the agent will read it on its next run. The app says so in one line and does not retry.

## The voice provider (#497, #498)

Calling is not offered in released builds until it is good enough: it is compiled in and appears only in a build made with `--dart-define=COVEY_CALLS=true`.

A call speaks through the organisation's **voice provider**, the one source of covey's voices: an OpenAI-compatible speech server the control plane talks to on the app's behalf; the app never reaches it and never holds its key. How an agent sounds there is its covey voice's spoken voice ([`24`](24-voice.md)). Only while there is no provider, or when it fails before anything of a reply was heard, the Mac's `AVSpeechSynthesizer` speaks — a voice of the reply's language picked per agent, at the agent's speed — and the call view says so in one line ("Voice provider unavailable — using the Mac voice"); a provider that failed is not asked again in that call. No speech is synthesised on the device.

- **Which provider.** The organisation's own (`organizations.speech_server`, migration 0126 — the column kept the name it was introduced with: `base_url`, default `model` and `voice`, `transcribe`, `transcribe_model`; the key in the organisation secret `voice_provider_key`), set with `GET`/`PATCH /org/voice-provider` by the manage roles. Without an own base URL, an organisation that holds a Seven AI token for its engine (`educa_seat_token` first, then `educa_api_token`) speaks through Seven AI at `COVEY_EDUCA_BASE_URL` of the control plane's environment, default `https://api.educaai.de`. The settings answer which one is in effect (`effective.source`: `own`, `educa`, `none`) and whether an own key is stored (`key_set`), never a key. Where the provider lists its voices (Seven AI's `GET {base}/api/tts/voices`), `GET /org/voice-provider/voices` offers them to every member, and an agent without a spoken voice of its own is assigned one of them ([`24`](24-voice.md), #518); the app speaks the whole call — greeting, replies, goodbye — with the `speech.voice` the conversation names.
- **Testing it.** `POST /org/voice-provider/test`, the manage roles, synthesises an English sample sentence with a ticket number, an amount, a date, a time and an emoji in it — normalised like any other text, below — with the saved settings and answers `{ok: true, ms, bytes, text}` (`text` is what the provider was given) or `{ok: false, error}`; the audio is dropped. It counts against the same per-seat limit as speaking.
- **Speaking.** `POST /speech/synthesize {text, voice, speed, language, instructions, stream, agent}`, any signed-in seat, 30 a minute per seat (429). Text 1–1000 characters, voice at most 100, instructions at most 300; the voice defaults to the organisation's, then to `DEFAULT_VOICE`; the model is always the organisation's; `speed` is held to 0.7–1.3 and left out at 0. Upstream: `POST {base}/v1/audio/speech {input, voice, model?, language?, instructions?, speed?, response_format}` with `Authorization: Bearer <key>`. Buffered, `response_format: wav` and covey answers `audio/wav` (the voice page's preview); with `stream`, `response_format: mp3, stream_format: audio` and covey passes the bytes through as they come, flushed per chunk, as `audio/mpeg` — Seven AI's first bytes arrive after about half a second, so the app starts speaking before the reply is whole. The Mac decodes the MP3 incrementally (AudioFileStream and AVAudioConverter), plays each piece as it is decoded, moves the face's mouth with its level, and stops it at once on barge-in. No provider: 409; the provider failing before the first byte: 502 with a short message.
- **What the provider is given** (#501). Synthesis models do not reliably normalise text themselves ("1.250 Euro" came out as "52 Euro"), so covey hands the provider words: `internal/speech/normalise` runs on every synthesis, in the request's `language` (German or English; without one it guesses between the two from the words; another language gets only the language-free steps). Emojis and pictographs go, with their modifiers, joiners, flags and keycaps; arrows and dashes between clauses become a pause. Numbers are written out with the language's separators ("1.250" / "1,250", "2,5" / "2.5"), with their sign, percentage, currency before or after (€, $, £, EUR, USD, GBP, CHF, cents), unit (KB–TB, ms, s, min, h, km, m, kg, °C …) and multiplier (Mio., Mrd., k); times ("zehn Uhr dreißig" / "ten thirty", "two PM"), dates (`30.09.2026`, ISO, with the German ordinal's ending taken from the word before it), German ordinals before a month or after an article ("am dritten Oktober"), ranges ("zehn bis zwanzig"). Codes are spoken as codes: `#31009` as a ticket unless the word before already says what it is, `!475` and `MR !475` as one merge request, `PR #480` as a pull request, `SUP-481` letter by letter and then the number, versions part by part, long digit runs digit by digit, hashes and UUIDs left out. A short table of developer abbreviations is spoken whole (MR, PR, CI, QA, UI, API, URL, ID, SSO, DB, z. B., usw., bzw., e.g., etc. …). Markdown loses its marks, a link keeps its words, and a bare address or code is replaced once by "(Link im Chat)" / "(link in the chat)", "(Code im Chat)" / "(code in the chat)". The app cleans a reply before sending it (`mobile/lib/call/speech_text.dart`); the normaliser is idempotent, so on such text it only writes out what is left. The input is cut at 4000 characters and handled in one pass; the 1000-character limit applies to what the app sent, and a text with nothing left to speak is refused (400).
- **Models and voices** are free text: Seven AI lists no speech models and no voices, and takes `DEFAULT_VOICE`.
- **Hearing.** `POST /speech/transcribe?language=` takes one turn as WAV (16 kHz mono PCM16, at most 2 MB) and forwards it to `{base}/v1/audio/transcriptions` (multipart: `file`, `model`, `language`, `response_format: json`) → `{text}`. Off unless an admin switches `transcribe` on: the audio then leaves the device. Off or no provider: 409.
- **At the voice provider** (#516). While `GET /speech/model` answers `transcribe: true`, the call sends each turn — 16 kHz mono PCM16 as the voice detector cut it, in a WAV — to `POST /speech/transcribe` with the call's language, and posts that text. The device's recogniser decodes the same turn alongside, and its text is taken when the provider fails, answers nothing, or has not answered within 4 s — so the fallback costs no wait beyond that bound. A provider that refuses (409, the organisation turned it off; 404, an instance from before it) is not asked again in that call. The diagnostics line of each turn says which recogniser was used, how long it took, and why the provider's text was not (`recogniser`, `recognise_ms`, `server_problem` in the recording). While it is on, the line at the top of the call view says "speech is recognised on your organisation's server" instead of "speech stays on this Mac".
- **Recognising a turn** (#511). SenseVoice is pinned to the call's language where it knows it (Chinese, Cantonese, Japanese, Korean, English); Parakeet takes no language and detects it itself, so a turn the Mac's language recogniser reads as another language than the call's is flagged in the diagnostics log and in the recording (`call_language`, `recognised_language`) — and sent as recognised.
- **Cleaning a turn** (#498, #511). A recognised turn goes through `POST /me/dictation/clean` with `"turn": true` before it is posted, with the conversation's names and last lines as context. A turn is only corrected, not rewritten (`dictation.CleanTurn`): spelling, punctuation, capitals, misheard names and terms, every word kept, in its language, never translated. It comes back as recognised, with `kept` saying why, when it has fewer than four words (`short` — the model is not asked; the app does not ask either), when the answer is in another language (`language`, `normalise.Language`), or when it changed more than 30 % of the turn's words (`edited`; the word-level edit distance, a word replaced by one spelled close to it counting half). A dictation outside a call keeps its fuller clean-up, and it too is returned as dictated when the answer is in another language. What is dictated into a secure field of another program — a password — is not cleaned up at all: it stays on the device and is inserted as it was recognised (#971).
- **What it leaves behind.** Nothing of the text or the audio: the log, and the recording of the agent the app names (`agent`), get lengths, durations and the model (`speech_synthesized`, `speech_transcribed`). The audit trail has the request like every other.
- `GET /speech/model` answers `synthesize` and `transcribe`, so the app knows before it asks.

### Sounds and the typing (#500, #526)

A call is never silent while something happens. Short sounds, synthesised by the project (`mobile/tool/call_sounds.dart` → `mobile/assets/sounds/`, 16-bit mono WAV at 44.1 kHz, no third-party audio), mark ringing while it connects (at most two loops), connected, the end of a turn heard (a low, soft tap, the quietest of them), a task created (an agent message naming a task the conversation did not know, in reply to a message), mute, unmute and hang-up. They play on a player of their own, mixed under the voice, and never interrupt it. On by default and quiet; the call settings switch them off and set their volume, on the device.

While the agent thinks, somebody is heard typing: 0.3 s after the end of the turn was heard — while the turn is still recognised, cleaned up and shown in its window, which together take seconds — and as long as the reply's message has not arrived, a quiet loop of muffled keystrokes — words of a few letters, a space bar, now and then a pause; 9 s, synthesised from filtered noise like the other sounds (`call_typing.wav`) — plays on the filler player beside the voice until the reply. It follows the sound setting and volume; with sounds off the wait is silent. Once the reply's message has arrived it no longer starts, even while the reply's audio is still being made (#511); one that is playing fades out over 250 ms from that moment, while the reply's audio is being made — the reply does not wait for the fade (#527); the person speaking, mute and hang-up stop it; nothing plays into a muted call; a turn that is dropped (nothing recognised, the agent's own echo) or not sent stops it. While it plays, the person's voice is told from it as from the agent's (#511). Until #526 the agent said a short filler in its own voice instead ("Hm…", "One moment…", after 8 s "Just a moment."); heard many times a call the phrases sounded canned.

**The wait after a turn** (#527). Half way into the pause that ends a turn (not sooner than 0.3 s), the turn detector hands over what the turn will be unless the person speaks again: the turn's audio is trimmed to 200 ms of trailing silence either way, so it is already the turn byte for byte. The call recognises it then, checks its language and starts its clean-up; when the turn ends with the same audio that work is used, and when the person spoke on it is dropped and the whole turn is recognised as before. The diagnostics line of a turn says when it was recognised ahead. The call reads the conversation 40 ms after a `chat` event rather than after the 250 ms other surfaces settle for. After posting a turn it opens the stream of its spoken reply (#529, [`28`](28-team-surface.md)) and speaks what arrives — the first words usually while the model still writes the rest; the wait and the typing end with it. The first sentence waits at most 0.3 s for the rest of the spoken form (`{"end"}`), and what has come by then is synthesised as one utterance (#533): said sentence by sentence, each started with its own intonation and a gap of a synthesis between them. While an utterance is spoken, the next in the queue is synthesised for this call (not kept on the device) and played from that when it is ready by its turn. When the reply's message comes, only what the stream did not carry is said, and the word that the details are in the chat; when the message says something else (a check dropped the spoken form), what was heard stands. The person speaking into a streamed reply drops the rest of it and its message, as a barge-in drops the rest of a reply. An instance that streams nothing answers 404, and the call speaks the message as before.

### The greeting (#506, #513, #528)

A call does not open on a quiet line: when it connects, the agent says hello — "Hi, Ada!", "Moin!", "Guten Tag, Ada Lovelace." — and nothing more (#528). A call is answered, not opened with a speech: the person called because they want something, and says it next. Until #528 the greeting also introduced the agent and asked an open question, or was written from the situation by the instance; heard at every call, two or three sentences stood between the person and what they called about.

**Written from the situation (#513), no longer asked.** `POST /conversations/{id}/greeting` stays for app versions that ask it: with `{agent_id, lang, local_time, weekday}` the instance writes one or two spoken sentences on the fast model tier (`internal/callgreeting`) from what the person could already see — the agent's name and department, the person's first name, the time of day and weekday, the titles of the agent's tasks in progress and of the one it finished last that day, and the conversation's last three messages. It follows the chat tone's address and tone ([`24`](24-voice.md)); a guard cuts the answer after its first question and refuses it without one within two sentences, over 180 characters, or with a link or an id; the rest is normalised for speech (#501). Only a member of the conversation may ask, about an agent in it (404 otherwise); `local_time` is required (400). No credential, a refused answer, an error or a turn over 3 s answers 204. Nothing is stored. The app since #528 does not ask it.

**The openings.** The app chooses one opening per language and register (`mobile/lib/call/greeting.dart`, the app's ten languages) that fits the part of the day (until noon, the afternoon, from six in the evening through the night): one to four per part of the day, each a greeting word or two and the name — none that adds a clause ("…, schön, dass du anrufst", "…, thanks for calling"). The opening said last to an agent is kept on the device, and the next is another where there is one.

The address is the chat tone's (#457), read from `GET /conversations/{id}/speech` (`address`, [`24`](24-voice.md)): Sie is formal, du or nothing informal — in English, Japanese and Chinese that is the plain friendly form. Informal greetings name the first name of the seat's display name; formal ones the full name, and only when it has a surname — whether to say "Frau" or "Herr" is not known, and a first name alone after "Guten Tag" would be too familiar. No name, or an address for one, and the greeting says none.

**Timing.** The greeting is chosen and synthesised through the voice provider as the line starts ringing, while the models load, and kept on the device (`call-fillers/`, per voice and text). After the connected sound the call waits at most 1.5 s for its audio; when it is not ready by then, the Mac's voice says it — for the greeting only, the provider speaks the rest of the call. Without a provider the Mac's voice says it. The face speaks it, it stands in the call's transcript as the agent's line, and it is not a message in the conversation. The microphone is open under it: the person speaking stops it, as it stops a reply, and speaking before it began drops it. A reply arriving meanwhile is spoken after it. The call settings switch it off, on the device; it is on by default.

### The closing (#517)

When the person ends the conversation by voice, the agent's answer is its goodbye, marked `end_call = "true"` in the message's meta ([`28`](28-team-surface.md), said in a call). The call speaks it — its spoken form, and the word that the details are in the chat when it carries one — then plays the hang-up sound and ends, as the button does; the person's turn and the goodbye stay in the conversation. The microphone stays open under the goodbye: the person speaking into it stops it, as it stops any reply, and the call stays open. A goodbye that says the agent took something on promises its report in the chat, where the task's result arrives. The call settings switch it off ("Agent may hang up", on the device, on by default); the goodbye is then spoken and the line stays open.

## Push

Built (#379, #424, #431; `internal/push`, the platform page's Push tab).

Apple delivers to an app only for whoever holds the app's APNs key, and Google the same for its Firebase project, so a third party running covey with the app from the stores cannot send to it directly. The key sits in the app's Firebase project, and Firebase Cloud Messaging carries both platforms. Behind one port there are two senders:

- **Direct.** The instance holds a service account of the app's Firebase project (uploaded on the platform page or `COVEY_FCM_CREDENTIALS_FILE`) and sends through FCM itself. Such an instance can also **relay for others** (`push.relay_accept`, `COVEY_PUSH_RELAY_ACCEPT`).
- **Relay.** The instance hands each notification to an instance that holds the account — by default the public one (`DefaultPushRelay`), otherwise `push.relay_url` / `COVEY_PUSH_RELAY`. The relay learns which installation has somebody waiting, and when; the content stays at home (below).
- **Off.** Nothing is sent; the app fetches when it is opened and while it is open.

The mode is an instance setting (`push.mode`). Unset, it follows what the instance has: an account — from the environment or uploaded on the page — means direct (#451), `COVEY_PUSH_RELAY=off` means off, an instance whose relay is its own address sends directly, anything else relays. A relay address that is the instance's own is refused, and the platform page and `covey doctor` name what keeps push from working: a relay to itself, direct without an account, relaying for others without one (#489).

Whatever is chosen: **the notification carries no content.** Not the question, not the task title, not the agent's name. A lock screen is a public surface, and an agent's question can quote a customer. It says that something waits and how much; the app fetches the rest behind the lock. It goes to the conversation's members, except the author of the line and whoever muted the conversation. Who last wrote there from a linked messenger gets the answer there and no push beside it ([`28-team-surface.md`](28-team-surface.md)).

**The Mac looks for itself.** It has no push: the app follows the event stream and raises the notifications locally, for the agents' threads and for every other conversation the person is a member of (#481), with who wrote and, in a group, where. The rules are the phone's: nothing for a muted conversation, and nothing for the one that is open in front of the person.

**A notification goes once it is settled, wherever that happened** (#930): the conversation was read past it or answered, or the decision it announced was made by anybody. The instance keeps what each person was told (`push_shown`, thirty days at most) and sends their devices a silent message that names the notifications to take back — by an ID that is a digest and says nothing — together with the number still unread. Only a device whose app says that it understands this gets one. The iPhone's system decides when it wakes an app for a silent message and does not wake one that was closed by force, so the app takes back what has been read by itself too, whenever it reads the unread markers. The Mac does the same at its own look. A decision that waits is not settled by reading the conversation.

## Offline, and the message typed in a tunnel

An unsent message is kept, marked as unsent, and retried. It is never silently dropped and never silently duplicated.

The second half of that needs the server: a retry after a timeout must not create two tasks. The app sends an idempotency key with every write, the instance stores it per seat and answers the repeat with the original result. That does not exist yet — decision 3.

Reads are cached so the app opens on the last conversation instead of on a spinner, and every cached view says how old it is. A stale conversation that looks live is worse than a visible "from four minutes ago", because the whole point of the screen is whether somebody is waiting right now.

## Language and wording

The interface has ten catalogues (`web/src/locales/*.json`), and the app uses **the same keys with the same wording**. Not a second set of words for the same things: an agent that "parks" in one place and "waits" in the other is two products to the person who uses both. The app follows the device language and falls back to English.

The German rule from the web holds here too and is tighter on a phone: German runs 15 to 30 % longer than the English it translates, and a button that fits on one line in English wraps in German. Layouts are checked against German, not English.

## Design

The app takes the design language of the control plane (`mockup/covey-ui-mockup.html`, `web/src/styles.css`): near-monochrome, one accent that carries links and nothing else, no second accent colour, generous space, and the state of a thing shown in words rather than in colour alone. Both appearances ship, and both are measured for contrast — WCAG 2.2 AA is binding here as it is on the web.

One thing the app adds that the web does not need: **the thumb**. The compose box and the decision buttons sit where a hand reaches without regripping, and a destructive or outward-facing decision is never a button somebody hits on the way to another.

## What the app must never do

- Never store a long-lived organisation secret. The badge is device-bound and revocable, or there is no badge.
- Never show a secret or a credential the web would not show, and never cache one or an agent's config on the device. The one token it keeps beside its own badge is that of this computer as a runner (#885), in the keychain.
- Never send content to anything but the instance, and nothing of a folder nobody shared. No crash reporter that ships a screen, no analytics on what was typed.
- Never put content in a notification.
- Never decide on the client what a role may do. The instance answers 403; the app hides what it knows is hidden and believes the server on everything else.

## Open decisions

| # | Decision | Whose |
|---|---|---|
| 1 | The device badge: how a phone logs in, how the token is bound and revoked, where it shows up beside the sessions — and whether anything answers "I am a covey, build X" before that login | covey |
| 2 | ~~Push: operator-configured credentials, a project relay, or neither~~ — both, chosen per instance (see Push) | product |
| 3 | The idempotency key on writes, so a retry cannot double a task | covey |
| 4 | A certificate the app cannot verify: refuse, or trust per host after an explicit dialogue | mobile + security |
| 5 | Which role may write from the app. Settled by #440 for reading and writing a conversation: membership decides, not the seat role. Still open: which seat roles may start a conversation with an agent, and the seat role that sees only the chat (decision 1 of #298) | covey |
| 6 | Whether an approval needs a biometric confirmation before it is sent | product |
| 7 | ~~Whether costs appear at all~~ — they do, for the seats that see them on the web (#884) | product |

Decisions 1, 3 and 5 are prerequisites: an app built before them is a prototype, and it should be called one.

## Related

- [`03-lifecycle-scheduling.md`](03-lifecycle-scheduling.md) — the backlog, `blocked`, the resume input the reply becomes
- [`06-observability-control.md`](06-observability-control.md) — approvals, the recording, the kill switch
- [`09-enterprise-model.md`](09-enterprise-model.md) — the seat roles the app inherits
- [`14-companion-memory.md`](14-companion-memory.md) — the other app in this repository, and a different one: it collects material for the wiki, this one carries a decision
