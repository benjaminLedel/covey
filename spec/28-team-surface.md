# 28 — The team surface: the day's working view

**Status: the first slice is built** (#298 — the shell, the thread, the reply at the question, the search, reactions). Section 5 is specified and open as #302. Conversations with members (#440) and the inbox folded into them (#441) are decided; sections 2 and 3 describe them, and the code follows. This document describes what it becomes, and it exists because the next four steps all pull on the same joint: what the team surface is allowed to show.

The console is the view of somebody who *builds* a workforce. The team surface is the view of somebody who *works with* one, and that is a different question about scope at every turn — which is why it needs writing down once instead of being decided four times.

## What is built

A shell of its own at the root: the colleagues grouped by department, and a list of conversations — direct and group, newest first (section 3). A message to an agent is handed to it (section 5; with the triage off it becomes a task), a reply at a question becomes the resume input of the parked task, and what the backlog knows is read out of the backlog rather than copied into the conversation ([`03-lifecycle-scheduling.md`](03-lifecycle-scheduling.md), `internal/httpapi/chat.go`). Each agent carries a face computed from its slug, and the face shows whether it works, sleeps or has been stopped.

**It is part of every organisation** (#944). It began as an opt-in while it was in beta (#328); the switch is gone, and with it the console as a start page of its own. `/auth/me` still carries `TeamSurface`, true for every seat in an organisation, because the apps in use read it; a seat without an organisation has no conversations.

## 1. The org chart belongs here, as the directory

The console's org chart answers *how is this organisation built* — it is editable, it drags departments around, it assigns supervisors. That is administration, and it stays there.

Under the team the same structure answers a different question: **who do I talk to?** So it is not the same screen with the editing switched off; it is a directory that happens to be shaped like the org chart:

- read-only, no drag, no rename
- every node is a door: a click opens the direct conversation with that colleague, or creates it when there is none yet
- humans are in it and are not a second class — a person is opened the same way as an agent, and a direct conversation between two people is as ordinary as one with an agent (see 2)
- it is the picker: selecting several nodes is how a group conversation starts, and a group carries a title (see 3)

That last point is the reason to build it at all. A flat list of colleagues stops working at forty, and a search finds who you can name. The chart finds who you *cannot* name — "the person who reviews invoices in finance" is a position in a structure, not a string.

## 2. Humans in the conversation

A conversation has members, and a person is a member the way an agent is. What differs is how a message reaches them. An agent has a backlog and a wake; a message to it is handed to the agent, and the agent answers (section 5). A human has neither, so a message to a human reaches them in two ways, and they are not exclusive:

- **the conversation itself**, which is also where everything else that waits for this person now stands — the agents' questions, the approvals, the open points of a review (below)
- **a notification** — push to the app ([`27-mobile-app.md`](27-mobile-app.md)) or mail ([`06-observability-control.md`](06-observability-control.md)) — to the conversation's members, except the author and whoever muted it. The platform already has the mail plumbing (`internal/notify`).

**The conversation is the truth, the notification is the nudge.** The conversation holds the message and, where there is one, the decision; the notification reaches somebody who does not have the tab open and says only that something waits — it carries no content ([`27-mobile-app.md`](27-mobile-app.md)).

### Decidable entries: what the inbox used to hold (#441)

What waits for a person's decision was spread over two places: the conversation carried the agent's questions, and an inbox carried the approvals ([`06-observability-control.md`](06-observability-control.md)) and the open points of a review — proposals, findings, filed issues, tool requests ([`21-operations-and-improvement.md`](21-operations-and-improvement.md)). A person looked in two places for the same thing — *the agent needs me* — and the inbox showed it without the conversation it belonged to.

**Decided: they are decidable entries in the conversation of the responsible person.** The responsible person is the person the task came from; for a task that came from no person (a heartbeat, a webhook, a delegation, a review cycle) it is the agent's supervisor. The entry sits in the direct conversation between that person and the agent whose task raised it — for a task opened from a direct conversation, that is the one it came from; an entry is not put in front of a whole group — and is decided there, through the same decision endpoints with the same verbs and checks as before: approve / reject for an approval, accept / reject with a reason for an open point. Push announces it like a question. An open point of a review is the one case that needs a closer reading, and [`21-operations-and-improvement.md`](21-operations-and-improvement.md) gives it: the responsible person is the supervisor of the agent the point is about, and the conversation is theirs with covey Doctor, never with the reviewed agent.

**Rights do not move with the entry.** Who may decide an approval or accept a configuration change is unchanged — the manage roles or `security` for an approval, `org_admin`/`security` for a proposal that touches `ACCESS.md` or `EGRESS.md`. When the responsible person may not decide an entry, it still appears for them, says who decides, and offers no button; and it is delivered as well to the people who may — the agent's supervisor first when they hold the role, otherwise the holders of the role — each in their direct conversation with the agent. Deciding it anywhere closes it everywhere.

**Only a person decides.** An agent's own turn in a conversation — the triage, the retelling of a result — never approves, accepts or rejects an entry, whatever the conversation says to it (section 5).

**Gone:** the inbox page, its counter in the navigation, `GET /api/v1/inbox`, and the app's "What waits" list. The decision endpoints stay; the conversation calls them.

*Since then:* `GET /api/v1/inbox` came back as the read behind what waits in the app's team view (#794, #886) and carries the agents' open questions as well (#797, [`27-mobile-app.md`](27-mobile-app.md)). It is a second view on the same entries, not a second place to decide them: the decision and the answer stay on their endpoints, and the conversation still carries every entry.

## 3. Conversations: direct and group

A thread with several participants is the point where "chat" stops being a view of one agent's backlog and becomes an object of its own. The per-agent thread was such a view, and it showed why the view is the wrong shape: one conversation per agent, shared by everybody in the organisation, carrying the result of **every** task of the agent — work from the backlog, a webhook, Jira or Zendesk that the people reading it never asked for — while each of them read what the others had written.

**Decided (#440): a conversation is an object, and it owns no work.** It holds members and messages; the backlog stays the ledger ([`03-lifecycle-scheduling.md`](03-lifecycle-scheduling.md)).

- **Two kinds.** A *direct* conversation has exactly two members — a person and an agent, or two people — and there is one per pair. A *group* has several members, people and/or agents, and a title. Tables `conversations`, `conversation_members` (with the member's read position and whether they muted it) and `conversation_messages`.
- **Only members read and write.** Nobody reads a conversation because they may manage the agent in it. The roles `auditor` and `org_admin` read and export conversations in the audit ([`06-observability-control.md`](06-observability-control.md)) — a reading of the record, not a seat in the conversation.
- **When an agent speaks.** In a direct conversation it answers every message. In a group it answers only when it is addressed: mentioned by name (`@`), or replied to on a message of its own. That closes what used to be open here — the difference between a group chat and a swarm — on the side of the group chat: an agent in a group does not answer a message that was not addressed to it, whoever wrote it.
- **Beside the backlog, not a view on it.** When work comes up in a conversation, the agent looks into its own backlog — what is there, its state, its result — or opens a task linked to the conversation, and says in the conversation what matters. An agent that answers in a group reads the other members' messages as context, and nothing in the dispatcher changes.
- **Nothing from the backlog is mirrored in.** Two messages are the exception, both written by the platform for the agent: a task opened from a conversation reports its outcome back into that conversation (`backlog_tasks.conversation_id`, section 5), and a question a task parks on that came from outside any conversation goes into the direct conversation between the agent and its supervisor. The decidable entries of section 2 are the one further kind the platform writes, and they go to the responsible person.
- **The old threads are not carried over.** The per-agent threads (`chat_messages`) stay readable in the audit and nowhere else, and every conversation starts empty. Carrying them over would have meant assigning each line of a shared thread to members it was never written to. The per-agent thread endpoints remain as aliases onto the person's direct conversation with the agent, so an app built against them keeps working ([`27-mobile-app.md`](27-mobile-app.md)).

### Reporting a message, blocking a person (#1033)

- **Every message somebody else wrote can be reported**, an agent's or a person's, with one of five reasons and an optional note (`POST /conversations/{id}/messages/{message}/report`). Who can read the message can report it. The report (`content_reports`) keeps the text and the name as they stood, so it outlives the conversation; reporting the same message again changes the report instead of adding one. The author is not told.
- **Who deals with it is whoever answers for the place.** In an organisation the `org_admin`: a notice of class *decision* and the list under *Activity log → Reports*. In a personal workspace the person is their own administrator, so the report goes to the operators of the installation (*Installation → Reports*); they see the reported message and nothing else of the workspace, and the notice does not say whose it is. A report ends by being marked as dealt with. Nothing happens to the message or its author by itself: what follows — stopping the agent, removing a seat — is done where it always is.
- **A person can block another person** (`PUT`/`DELETE /blocks/{id}`, table `human_blocks`, between seats). Neither writes to the other directly any more, whichever of them blocked; neither can put the other into a group. In a group both are in already, the blocked person's messages reach the one who blocked them without their text, do not count as unread and notify nobody. An agent is not blocked: it is stopped, muted or reported.
- The roles that read conversations in the audit read them in full; a block changes what one member sees, not the record.

### Files in a message (#586)

A message carries files, in both directions, and they are part of what was said: stored with the message (`conversation_attachments` — name, type, size, the bytes, and for a person's file the path it was put at in the agent's home), deleted with it, and kept out of the recording's blob store, whose depth and retention are the recording's and not the conversation's.

- **An agent hands a person a file** through `covey/message` with `files: ["~/out/post.png", …]` — paths in its home, or absolute. The daemon reads them inside the sandbox, since the control plane cannot see into it, and sends them base64-encoded in the `request_message` frame ([`01-architecture.md`](01-architecture.md)). **At most 10 files and 10 MiB together**: 10 MiB are 13.4 MiB of base64, which keeps the frame inside the daemon WebSocket's 16 MiB read limit. The daemon checks the sizes before it reads a byte; the control plane checks again before it writes one, and writes message and files in one transaction. The guard rail is the one of the message (`covey:message`); the recording keeps the file names, never the bytes. Anything larger stays in the home, and the message names its path.
- **A person attaches files for an agent**: both message routes take `multipart/form-data` (`text`, `reply_to`, `file` repeated) beside the JSON they always took, under the same limits; files alone are a message. The server puts each file into the home of every agent the message addresses, under `chat/<message>/<name>` — a second file of the same name in one message gets its own — and records the write like one through the Files tab. What the agent reads of the message — the task made of it, the conversation a run or the triage sees — names those paths; the message itself stays what the person wrote. A home that cannot be written (no file access, a snapshot being read) refuses the message with the reason, because a note pointing at a file that is not there is worse than no message. A message with files skips the triage's quick answer and becomes work for a run: the turn reads text and cannot open the file.
- **Who reads a file** is who reads the conversation: `GET /api/v1/chat/attachments/{id}` answers members, and the audit roles that read every conversation; anybody else gets the 404 of an unknown id. Images, PDF and MP4/WebM are shown in place under the Files preview's headers (`nosniff`, a CSP of nothing); everything else, and anything with `?download=1`, comes as a download. Attaching does not need the manage role the Files tab needs — a person who may write to the agent may hand it a file.

### Writing from a messenger (#987)

A person can hold the direct conversation with an agent from a messenger. Telegram is the first; `messenger.Channel` (`internal/messenger`) is the port a second one implements. It is another way into the same conversation and no object of its own: a message arrives through the path the interface uses, with the same checks (access level, stop switch, files, triage), and carries `via` in its meta.

- **The operator** enters a bot token (`messenger.telegram_token`, sealed). The instance asks Telegram for messages by long polling, so it needs no public address; one process at a time holds the advisory lock for it. The read position moves before a message is worked on: one that is lost when the process dies is seen by the person, a purchase asked for twice is not.
- **The organisation** allows it (`organizations.messengers`, off by default), because messages then leave the instance and are stored at the provider. A personal workspace needs no such decision; linking is that person's own.
- **The link belongs to the login**, like the accounts and details of [`04-identity-secrets.md`](04-identity-secrets.md). It is made with a code from the person's own profile (stored as a hash, ten minutes, good once). An API key gets none, the app's included: the link would outlive the key and reach further than its seat, so the app opens the profile in the browser. The bot answers whose account it is. A chat without a link reaches nobody, and a group never does. Every message is held against the seats of now: one that expired or an organisation that switched the channel off ends it at once.
- **Which agent.** A reply goes to the author of the message replied to. A name in front ("Mira, …") changes the partner, `/agents` offers them. Agents of all organisations of the login that allow the channel are there.
- **What is delivered.** The answer goes to where the person last wrote from in that conversation, and the push of [`27-mobile-app.md`](27-mobile-app.md) stays away. If they want it, also what stood unread for a minute. Each thing once. When a question or an approval is settled anywhere, the message there is rewritten without its buttons.
- **What stays in covey.** Logins, personal details, accounts, the live browser and configuration proposals: the question is announced, the form is not there. An approval can be given there only when the organisation allows that as well, when it is shown in full, and never for a purchase; the decision takes the same role check as `POST /approvals/{id}/decide`, at the moment of the press.

What it does not do: whoever holds the person's unlocked phone writes as them, as with any app that stays signed in. Messages to a bot are not end-to-end encrypted.

## 4. Several organisations at once

**The requirement:** somebody with seats in more than one organisation must see all of them in the team surface without switching. It is the daily working view; a person does not think in tenants at nine in the morning.

**Why that is not a frontend change.** Every read in this API is scoped to the *active* seat: `principalFrom(r).OrgID` decides what a query returns, and switching is `POST /auth/switch-org`, which rewrites the session. Asking twice with two sessions is not an option a browser has, and it would be the wrong answer anyway — the session is also what the audit trail records.

So the team surface needs **account-scoped reads**: a small set of endpoints that answer for every seat of the account instead of for one organisation. Three rules make that safe, and none of them may be skipped:

1. **The role is per seat, not per account.** Somebody may be `agent_owner` in one organisation and `auditor` in another. A cross-org answer applies each seat's own role to each seat's own rows — the active seat's role may never leak across the boundary. That is the whole reason this cannot be done by widening an existing handler with an `OR`.
2. **The organisation is visible on every row.** A colleague list mixing two companies without saying which is which is a mistake waiting to be made by the reader, not by the code.
3. **Writing stays single-org.** A message creates a task in exactly one organisation — the one the agent belongs to. Reading crosses the boundary; writing never does, and the existing `agentScoped` middleware keeps doing what it does.

What it costs: `GET /agents`, `GET /departments` and `GET /conversations` need account-scoped twins, and the audit trail has to record which seat a read came from. What it buys: the surface stops being a per-tenant console and becomes what the name says.

**Open:** whether the console follows. The recommendation is no — administration happens inside one organisation, and a fleet-wide admin view is a different product with a different threat model.

## 5. A message is not automatically a task

Without the triage every message to an agent becomes a backlog task. That is right for "check the
Globex invoice" and absurd for "did that go out yesterday?" — the second gets
an isolated sandbox, a runtime seat and a line in the cost list in order to
answer one sentence. It is also slow in the direction that matters: a
colleague answers in four seconds, ours opens a ticket.

The message should be handed to the agent, and **the agent decides what kind
of thing it is**: answer in the conversation, acknowledge with a mark, or open the
task. Whether "look at the invoice" is a question or a job depends on the
agent's role, and the agent is the thing that knows its role — so this is not
a rule in the interface.

**It needs an engine of its own, configured per organisation** (#302). Not
the agent's runtime: that is a sandbox plus a seat plus a wake, which is the
machinery the triage exists to avoid paying for. It is a cheap turn inside
the control plane, and covey already has that shape — `internal/httpapi/assist.go`
uses the organisation's credential server-side, without a sandbox, to help
write a config. A new organisation starts with it on (#908); off means that every
message becomes a task.

The model is the organisation's control-plane credential, found the way a run finds its own (#483, [`18`](18-runtimes-capacity.md)): the two org secrets by name, else the first usable credential of the Claude Code seats. `GET /api/v1/org/chat-triage` answers `available: false` only when neither exists, and then the settings card and every conversation with an agent say so — what is missing, that every message becomes a task until then, and, for an administrator, the links to Secrets and Infrastructure — rather than showing a greyed-out switch. An organisation from before #908 keeps its setting, so an upgrade changes nothing: `organizations.chat_triage` cannot tell a switch left alone from one turned off.

The limits are the point, not a detail, because the turn runs **outside the
sandbox**:

- no target systems, no credentials, no sandbox — no ticketing, no repository,
  no mailbox, no file, no command. Everything it would need beyond that is the
  reason to open a task instead
- **but its own backlog, read and write.** That is the other side of the same
  line, not an exception to it: the backlog is covey's own object, reading it
  needs no credential and leaves nothing, and without it the agent can only
  guess at "what are you working on?". So there are three moves, not two —
  answer, write onto a task that already exists, or open a new one. A note
  stands at the task and is not seen in the conversation, so it carries a
  reply that is posted there (#460), and a question about where a task
  stands is an answer, not a note. The short
  id a note refers to is one the turn was shown; what the model says never
  becomes an identifier pointing at something it was not handed
- **and the org chart, read only** (#415) — the same team of humans and
  directory of AI colleagues a run gets at dispatch, from the same function,
  so the chat and the run never describe a different organisation. "Do you
  know the QA agent?" is a question to answer, not a task to open
- it sees the end of the conversation, not all of it, and **looks up** what
  lies further back (#416): a fourth move, `search`, has covey search the
  whole of the conversation it answers in — not the agent's other
  conversations — and the org chart — a name with a typo included — and
  asks once more with the hits. The org chart it reads carries stopped
  colleagues too, marked; a run's directory does not
- a turn that fails is tried once more; when it still fails, the message
  becomes a task as before and the reason is noted at that task
- its output is text or a task, nothing else: no config change, no wake, no
  approval or other decidable entry decided — only a person decides one
  (section 2). The one addition, behind a trial setting, is a config
  *proposal* (below): stored, not in effect, decided by a person
- it is recorded and counted like any other run ([`06`](06-observability-control.md))
- the guard rails on what an agent says hold for a direct answer exactly as
  they hold for a ticket reply — a cheap path must not become the cheap way
  around them

**How it talks** (#411). A conversation is only a conversation if the other
side talks like a colleague, and three things kept it from that: a task
started in silence, its result arrived as the run's report — written for the
record, with headings and lists — and the triage knew the agent's title but
not its voice. So:

- the triage's decision to open a task carries a short acknowledgement in the
  agent's voice, written into the conversation at once ("sure, I'll look at the
  invoice") — promising nothing about the outcome;
- when a task opened from a conversation is done or has failed, a second
  cheap turn tells the members what came out, in a few sentences of chat,
  from the result and the conversation alone. It is kept on the task and
  written into the conversation the task was opened from
  (`backlog_tasks.conversation_id`), shown in the list of conversations and
  in the push notification to the members except the author and whoever
  muted it (which waits for it); **the report stays one tap away**, because the sentence is a
  retelling and nobody should have to take it on trust;
- both turns get the agent's SOUL.md, and ask for chat as a colleague writes
  it rather than for a sentence count.

The second turn stands under the same limits as the first — no target
system, no credential, nothing claimed beyond what the result says. Without
a model it says nothing, and the report stands on its own as before.

**Without the triage** (#483) a message is still answered, not reported on. It becomes a task, because nothing decided otherwise — but a task marked as the answer to that message (`backlog_tasks.chat_answer`, set in the same insert and carried on by a continuation). Its run is told so at dispatch (`agents.ChatAnswerDoc` in place of the retelling instruction, plus the chat tone the triage would read): sort the message first, answer a greeting or a question without touching a target system, and write the result as the chat reply itself — short, in the message's language, no headings, no account of the run. When it is done, that result is written into the conversation as the agent's plain message (kind `text`, `meta.reports = result`, so the round writes it once), not as a `result` entry with the report behind it; a failure stays an `error`. A task the triage opened is not a chat answer and keeps the retelling. A brief to the People department is work whatever the switch says and keeps its result entry, which carries the drafts.

**Ask or start, never both** (#902). A request to act is work even when its object has to be found first. The exception is a request that cannot begin without something only this person knows: the turn then asks for it in the conversation, and the task is opened with the reply. The acknowledgement of a task asks nothing — the run starts at once without the answer and would ask again. What the agent can say from general knowledge, a sum or a short wording is an answer.

**Under an open question** the triage decides as well (#902). A plain message in a direct conversation is most likely the answer to the question an agent's task is parked on, but not always: a question back is answered and something unrelated becomes a task of its own, while the parked task waits on. The turn is shown the question beside the task. When it finds the answer, the task resumes with the person's own words, not the model's; when the turn fails, the message counts as the answer. Without the triage, for a reply to the question itself, for a message with files and for the People department the message answers the question directly (#638).

**Suggested answers** (#903). A question may carry up to four short answers (`chat.Suggestions`: one line, at most 60 characters, each once): from the triage as `"suggestions"` beside an answer, from a run as `"suggestions"` in its `COVEY_STATUS` line beside the question. They stand in the message's meta, the API returns them as `suggestions`, and the surfaces show them as buttons at the last open question of a task and at the last message of a direct conversation. A tap sends the words as the person's own message, through the same endpoints and checks. Of several questions a task asked, only the last is open.

**After a message that brings none** (#933), one short turn on the fast tier reads the end of the conversation and writes up to three messages the person might send next (`chat.Followups`), put beside the message once they are there. To a question they are its answers: the options it names, or a yes and a no with what follows (#946). They have to follow from this conversation; what would fit any is not offered, and after small talk there is nothing. Only in a direct conversation, only while the message is the last word, only with the triage on and a model configured, and not in a call. Opening a conversation makes up for what is missing: a last word of the past two weeks that nobody has thought about yet gets its turn then, once; that nothing was likely is remembered as an empty list, and a failed turn is logged and tried again after a few minutes. The sentences the clients bring themselves are the two that do not depend on the subject: what the agent can do, in an empty conversation, and how far it is, while it works.

**As a teammate** (#457). A greeting in a group came back as "I answered your greeting and explained my role" — a report about an answer instead of the answer. Three changes, one per place the wording came from:

- the triage's reply is always the JSON object, but a short chat line without any JSON is read as the answer rather than as a failed turn, so a greeting that the model answered with a bare emoji no longer becomes a task;
- a task opened from a conversation is told at dispatch that its result is read out to the people there, so it carries the content itself; every other task keeps the summary for the record;
- a request to act in a target system is a task even when the ticket is unknown; "I cannot see it" answers only a question about what already happened;
- both turns are told that in a group the agent is one colleague among several: the author is named and addressed by first name, a greeting is answered as a greeting, nothing is said about tasks, runs or reports, nothing repeated that somebody already said, and less said than in a direct chat. A result that only records that something was done is not retold as such.

How the agent talks there comes from the voice chosen for the chat — the department of the person who wrote, else the agent's chat slot, else the organisation's — with its card, two passages and its chat tone (address, tone, emoji and a line of free text, with an organisation default), plus the "how to speak with us" lines of the departments involved; the answer's meta names the voice and why ([`24`](24-voice.md), voices per occasion). An evaluation set of conversation scenarios with hard checks and a model-graded score (`internal/chat/testdata/eval`, `make eval-chat`) measures a change to these prompts.

**Work for later** (#956). "Look again on Friday" is neither work for now nor a change to the heartbeat. The triage makes it a task with a moment (`at`), and the agent sleeps until then ([`03-lifecycle-scheduling.md`](03-lifecycle-scheduling.md), "Coming back to something"). For that the turn is told what time it is for the person who writes: web interface and app name their zone in the header `X-Covey-Zone` (`tz:Europe/Berlin` or `offset:60`), the message keeps it, and the task says it to the run. Without the header it is the server's time. A moment that cannot be read starts the task at once rather than losing it.

**Work to repeat** (#957). "Every Monday at nine" is a task with a rhythm (`every`): the agent sets the routine up at once and says when it first runs, without a run and without a change to `HEARTBEAT.md`. What it repeats for the conversation already is shown to the turn; changing or ending one is a task, whose run does it. A rhythm that cannot be read becomes a task as well.

**A wish to change the agent itself** (#491, a trial). "Check the inbox only every two hours" is neither a question nor work a run could do: an ordinary agent may not touch its own configuration (`covey/propose_agent_config` needs `agents:write` or `agents:review`). Behind the organisation setting `chat_config_proposals` (`GET`/`PATCH /api/v1/org/chat-config-proposals`, `{"enabled": bool}`, off by default, the manage roles switch it beside the triage) the triage gets a fifth move:

- `{"action":"config","title":…,"change":…,"text":…}` when the message asks the addressed agent to change its **own** setup — heartbeat, playbooks, soul, access. A question about the setup is an answer (the turn sees the agent's `HEARTBEAT.md` for that), a one-off job is a task, and a colleague's setup is the colleague's. In a group only the addressed agent's triage can choose it. With the setting off the move is not offered, and a model that chooses it anyway gets a task, so the wish is not lost;
- the server drafts the change with the config assistant's turn (`assistDraft` in `internal/httpapi/assist.go`, the same one `POST /agents/{id}/config/assist` takes, through `llm.Resolve`) from the running config files and the change in plain words, keeps only the files that really change, runs the checks the accept path would refuse on (`HEARTBEAT.md` must parse; a proposal never grants the system `covey`), and stores it as the same kind of row `propose_agent_config` writes — a proposal in `improvement_items`, not in effect — with its origin: `origin_message_id` and `requested_by` (migration 0124);
- the conversation gets a message of kind `config_proposal` (`meta.proposal_id`; its text is the title and the rationale, for a surface without the card) and a short line in the agent's voice, in which covey puts the names of those who may accept where the turn wrote `{approvers}`. A draft that fails is answered plainly in the conversation, never turned into a task a run could not do either.

The card is read with the conversation (`proposal` on the message and on the thread entry): the diff per file against the running state, the rationale, which of `ACCESS.md`/`EGRESS.md` it widens, whether the reader may decide (`can_decide`, `can_accept` — the server's answer, not a role table in the client), whom it waits for, and once decided, who and when. It is decided through `POST /api/v1/improvements/{id}/decide`, the agent page's path, so accepting from the chat is accepting there: a new version with the person as author, the lint, the write-through of `ACCESS.md`/`EGRESS.md`, org admin or security for access, a conflict refused. A decision anywhere moves the conversation the proposal came from over the event stream. The app shows the text with a label that sends the reader to the web.

What the trial does not do yet: the voice slots are not a config file and are not drafted; a proposal that is superseded by a later one is not withdrawn; the drafting turn's cost is not attributed to the agent.

**Said in a call** (#502). A message the app posts from a call (`meta.via = "call"`, #494) is answered in two forms: the written one the conversation shows, unchanged, and a spoken one the call reads out — at most two short sentences that answer what was asked and nothing else (#511), no ids, links, lists, emojis, markdown or parentheses unless asked for ("the merge request for the login bug", not "MR !475"), numbers as they are said, in the same voice. It stands in the agent message's meta: `spoken`, and `details_in_chat = "true"` when it left something out, so that the call adds that the details are in the chat. Three places write it, and a typed message gets none — neither the prompt nor the meta changes for it:

- the triage, asked only for a message said in a call: `"spoken"` and `"details_in_chat"` beside the move, for an answer, a note's reply, a task's acknowledgement and the line beside a config proposal (with the approvers put in there too). `"spoken"` comes right after `"action"`, and the turn is streamed where the provider can (`llm.Streamer`, `claudeapi.MessagesStream`, #529): its sentences are read out of the JSON as it grows (`chat.SpokenStream`, cut where the stored form is cut, at most as much as it keeps) and handed to the caller while the model writes the rest — for an answer, a note and a task, not for a config proposal, whose line gets its names afterwards, and not when the first sentence is in another language than the conversation. `GET /conversations/{id}/messages/{message}/spoken` streams them as NDJSON (`{"text"}` per sentence, `{"end"}` once the spoken form is complete — its string closed, or as much handed over as is kept, #533 —, then `{"done"}` when the turn is) to a member of the conversation, for a message said in a call to one agent; the process holds them in memory while the turn runs and a minute after, and answers 404 for anything else. The org-wide event stream carries no text. A turn that fails after it began speaking is retried without streaming; the message is written as ever, and the app speaks of it only what the stream did not carry;
- the run of a chat answer (#483): the task is marked `backlog_tasks.said_in_call` in the same insert (migration 0127, carried on by a continuation), its run is told to end its reply with `<spoken details_in_chat="…">…</spoken>` (`agents.ChatAnswerCallDoc`), and covey takes the tag off the reply it posts;
- any other report of a task from a call — the retelling, the report itself, an error: one short turn on the fast tier (`chat.Sprechfassung`) when it is posted. Without a model, or when that turn fails, the message has no spoken form and the call speaks the written one.

The spoken form is bounded: `chat.Sprechbar` keeps its first two sentences (`chat.SpokenSentences`; a point after an abbreviation such as "z. B." or before a lower-case word ends none) and at most `chat.SpokenMax` characters; a parked question from a call is still spoken as written.

The spoken form is in the written answer's language (#511). Each of the three prompts says so, and names the language when it is known — the triage the conversation's (`normalise.Language` over the message, else the last lines of the conversation), the turn after a result the message's; a German conversation gets a German example. A spoken form that `normalise.Language` reads as another language than its written answer (or, when the written answer is too short to tell, than the conversation) is dropped (`chat.SpokenFits`), and the call speaks the written answer. The detector is sure or says nothing: it counts function words that belong to one of the app's Latin-script languages only and tells Japanese and Chinese by their script; a text too short to tell keeps its spoken form.

**The closing of a call** (#517). When the person ends the call by voice — "Danke, das war's", "Tschüss", "That's all, bye" — and asks for nothing more, the agent answers with a short goodbye and the call hangs up after saying it. The triage of a message said in a call may add `"end_call": true`; the answer is then the goodbye in both forms, and a job handed over while taking leave is a task as ever whose acknowledgement is the goodbye and says the agent will report back in the chat. A thank-you with a request or a question after it ("Danke, und kannst du noch …") is no ending, and when in doubt the model leaves the mark out: a call ended too early costs more than one the person hangs up. The server keeps the mark only for an answer, a note's reply or a task's acknowledgement in a call, and never for an answer to a message with a question mark in it (`chat.endetAnruf`); it stands in the agent message's meta as `end_call = "true"`. The run of a chat answer (#483) marks its goodbye in the spoken tag, `<spoken end_call="true">…</spoken>` (`chat.SplitSpokenCall`), and only with a spoken form. A typed message never carries it. What the app does with it is in [`27`](27-mobile-app.md#the-closing-517).

The open decisions are in the issue; the load-bearing one is what the answer
is allowed to know. The recommendation is: the role and the conversation, not the
wiki memory. An answer that needs the memory is an answer that should have
been a task.

## One sidebar, three views of the team (#864)

On a wide window the shell is one sidebar: the areas with their names, below them the list of conversations, the person at the foot. The list carries a field that narrows it by name, role or last line, and three filters — all, those waiting for the person, those at work; while either is set the list is flat, without departments.

The team has three views, switched by the words in the page's title: **Live** (what waits for a decision, who works, who rests), **List** (every agent as a card; a card opens the agent's profile beside its conversation) and **Org chart**. With the surface on, the list and the chart are addressed as before (`/agents`, `/org`) but belong to the team: the sidebar marks Team there, the console's navigation does not list them, and its entry opens on the cost page. Without the surface the console keeps both, the list as a register of rows.

There is no office view. The floor plan the surface once drew showed what the live view says in words, and is removed.

## The agent beside the conversation (#864)

A direct conversation with an agent has a panel at its right, and on a wide window the panel is open when the conversation opens. The head's panel button, the face and the name close and open it; the choice is kept in the browser, as is the panel's width, which a handle sets and a button switches between two sizes. On a narrow window the panel is closed until asked for and then takes the conversation's place. The open tab stands in the address (`?panel=`), an area opened inside a tab beside it (`sub=`).

A question for personal details (#962) carries the button "share details" for the one person it is put to, in a direct conversation and in a group; everybody else sees the question alone. The details themselves are kept in the account settings, beside what was allowed for good.

The profile lists the agent's logins for websites, by site and user name, to be added, replaced and removed (#961). A question for a login carries the button "enter login", which opens the same form in the conversation; an ordinary answer stays possible.

The tabs are profile, tasks, browser, files, memory, tools and skills, and activity (recording and work record). The browser tab shows the page the agent has open or had open last ([`06-observability-control.md`](06-observability-control.md)). There is no terminal tab on the web; the recording's raw view is what comes nearest.

**The profile is one sheet in plain language**, not the settings page in a column. The bird, the name and the state; the task the agent is working on, as a button that leads to the tasks tab; then role, who answers for it, the language model, and the period's spend against its budget as a meter. Below that, each section is a view onto what configures the agent, and a change made there is a change to that file, saved as a new version of the configuration through the same endpoint and with the same right (own) as the settings:

| Section | What it shows | What it changes |
|---|---|---|
| Brief | `SOUL.md` | the text |
| Ways of working | the second-level sections of `PLAYBOOKS.md`, by their headings | adds a section, removes one |
| Access | the target systems the agent reaches, with their scopes | removes a line of `ACCESS.md`; granting leads to the tools tab |
| Regularly | the heartbeats, with their rhythm | adds a line to `HEARTBEAT.md` (daily at a time, or at an interval), removes one |
| What it may do | the guard rails in force for it: what needs an approval, what is denied | nothing; it links to the guard rails |

The sheet ends with the configuration's version and with wake, hire, stop and resume. A seat with metadata only sees the head of the sheet and the notice, as before.

**The tasks tab is where the agent's tasks are.** Nothing about tasks stands above the messages: the head's task button, with the number of what runs, opens this tab, and so does the task on the profile. It lists what runs (with the step it is at), what is open and what was done last, gives the agent a new task, discards one, and leads to a task's place in the conversation. The board with its columns, the search and the archive are the tab's second view, behind "all tasks".

### How much is shown: three levels

How much of an agent's work a person sees is that person's choice, kept with the account like its language (#931) and made in the menu at the foot of the sidebar or with the account's settings: **simple**, **standard** (the default) or **technical**. A level changes what is shown, never what somebody may do. Approving, declining, answering and stopping are there on every level, and every access check is where it was.

| | simple | standard | technical |
|---|---|---|---|
| Steps of a piece of work in the conversation | none; "working" while it runs | one line, "*n* steps", that unfolds to the tools used | unfolded, each step with its command |
| Where work came from (webhook, heartbeat, a colleague) | the plain word | the source | the whole origin |
| An approval in the conversation | title, the draft folded, the buttons | the same | plus the action identifier and its short parameters |
| Head of the conversation | role and state | role and state | plus the host the agent runs on |
| Profile | the sheet | plus language model, findings and indicators, and one quiet link to the further settings | plus engine, host, token counts, the files as text, the further settings listed, and the link to the full agent page |
| Tasks tab | title, state, date | plus the way to a task's steps | plus its origin |

On the technical level the conversations have a choice of their own (#960), made beside the level and kept with it: only the answers, the steps folded, or every step with its command, which is the default. It decides the first four rows of the table, so somebody can have the technical settings and a quiet conversation. On the other two levels the conversation follows the level.

The further settings are the areas of the agent page's settings — general (profile fields, name and slug, engine, model, effort, turns, voices, workplace, runner tags, services, warm sandbox, recording, budget, diagnostics, delete), schedule, trigger, behaviour (every configuration file, the assistant, templates and bundles), egress, secrets and access. Each opens inside the panel, one at a time, with the way back to the sheet; an address that names one is honoured on every level, so a finding that links to the schedule leads there. The steps are read off the agent's recording; a seat that may not read it sees no line for them.

Above the composer a folded row offers a few ways to begin. Choosing one fills the field; sending stays with the person.

The agent page stays, for the console and for an organisation without the surface. With the surface on, nothing in a conversation leads there for ordinary things; the exceptions are the review of a drafted colleague before hiring, and the technical level's link.

## What the surface must not become

A second console. Every one of the four steps above has a version that ends there: an editable chart, a message that can change a config, a group conversation that assigns work to departments, a cross-org view that also writes. The line is the same each time — **the team surface reads across and writes narrowly**, and anything that configures an agent stays where the config already is — the panel above is a view onto that place beside the conversation and writes through its endpoints, it is not a second one. The config proposal of section 5 keeps to it: a message produces a proposal, and putting it in effect is the agent page's accept, with its roles and checks.

## Related

- [`03-lifecycle-scheduling.md`](03-lifecycle-scheduling.md) — the backlog the conversations co-exist with
- [`06-observability-control.md`](06-observability-control.md) — approvals, decided in the responsible person's conversation; the recording; conversations read and exported in the audit
- [`09-enterprise-model.md`](09-enterprise-model.md) — seats, roles, the organisation as the unit
- [`27-mobile-app.md`](27-mobile-app.md) — the same surface in a pocket, and the badge it still needs
