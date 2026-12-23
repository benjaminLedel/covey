# Chat evaluation set

Scenarios for the two cheap turns an agent takes in a conversation (#457): the
**triage** (`chat.Triagieren` — answer, note, task or search) and the
**narration** (`chat.Erzaehlen` — telling the conversation what came out of a
task). Plus **addressing** scenarios: whether a group message speaks to the
agent at all (`chat.Addressed`), where the right answer is silence.

## Running it

```sh
go test ./internal/chat/       # hard checks against the recorded answers
make eval-chat                 # the same set against the real model
```

`go test` checks the recorded answer of every scenario and the deliberately
bad answers in `bad.json`, each of which must fail the checks it names — a
check that nothing can fail is not a check.

`make eval-chat` (`COVEY_EVAL_LLM=1`) runs every scenario through the real
turns, applies the same checks, and has a judge model on the fast tier grade
"sounds like a colleague in a work chat" from 1 to 5 with a one-line reason.
The report is printed and written to `last-report.md` here (ignored by git;
`COVEY_EVAL_REPORT` sets another path; `COVEY_EVAL_ONLY=<regexp>` runs only the scenarios it matches). The credential, in this order:
`ANTHROPIC_API_KEY`, `CLAUDE_CODE_OAUTH_TOKEN`, or `COVEY_EVAL_ORG` (an
organisation id) with `COVEY_MASTER_KEY` and `COVEY_DATABASE_URL`, which goes
through `llm.Resolve` like the control plane. Without one the test skips. A
run is roughly 60 short calls on the fast tier.

Without a credential, `COVEY_EVAL_DIR=<folder>` writes every prompt to
`<hash>.prompt.txt` and reads the answers from `<hash>.answer.txt` beside it —
to look at the prompts, or to have them answered some other way. A changed
prompt has another name, so an old answer is never read for it. There is no
judge in this mode.

The judge score fails nothing; it is the number to compare two prompt
versions by. The hard checks do fail the live run, because a model's answer
that talks about "the task" is exactly what the set exists to catch.

## A scenario

One JSON file per scenario in `scenarios/`, named after its `name`:

| field | meaning |
|---|---|
| `name`, `language` (`de`/`en`), `kind` (`triage`/`narration`/`addressing`), `about` | what it is and why it is here |
| `conversation` | `kind` (`direct`/`group`), `title`, `members` besides the agent (`name`, `kind` `human`/`agent`, `slug`, `department`) |
| `person` | who writes: `name`, `job_title`, `department`, `responsibilities`; `technical` documents the case, the turn reads the job title |
| `agent` | `name`, `slug`, `role`, `soul` (an excerpt of SOUL.md) |
| `tone` | the organisation's chat tone (`address`, `tone`, `emoji`, `note`); the chosen voice's own `chat_tone` goes over it field by field |
| `voices` | `library` (voice name → `card`, `passages`, `chat_tone`), and the slots per occasion (`chat`, `customers`, `publications` → voice name) of the `agent` and the `org` (#471) |
| `departments` | `name`, `note` (the "how to speak with us" line), `voices` (occasion → voice name); a `person.department` or a member's `department` refers to one by name |
| `org_chart`, `open_tasks` (a blocked one with its `question`), `finished_tasks`, `history`, `search_hits` | what the turn sees |
| `message` | the new message (triage, addressing) |
| `task` | `title`, `body`, `state` (`done`/`failed`), `result` (narration) |
| `call` | the message was said aloud in a call (#502): the triage gives a spoken form beside the written one |
| `expect` | `action` (the acceptable actions) or `addressed`; `voice`, `voice_reason` (default `none×chat`) and `audience` (the departments whose lines come along, in order) |
| `checks` | `first_name`, `max_sentences`, `max_chars`, `must_contain` (all), `must_contain_any`, `must_not_contain`; `task_must_contain` of a task's title and body; `suggestions` (whether short replies are offered); for a call, `spoken_must_not_contain` and `spoken_must_contain_any` of the spoken form |
| `recorded` | a good answer as the model gives it: the raw triage output, or the chat line; for a note the `reply` is what is checked |

The `de-schalter-*` and `en-switch-*` scenarios (#902, #909) are about the switch
itself: what is answered at once, what becomes work, and what a message under
an open question is.

Always checked, beyond `checks`: a task's acknowledgement asks nothing; the language; the length (defaults: three
sentences in a group, four in a direct conversation, one more for a
narration; a salutation like "Hi Ada!" counts as a sentence, so a greeting
scenario allows three: the salutation and two); no words of the machinery or of a service desk in German or
English ("Begrüßung beantwortet", "I have answered", "the task", "der Lauf",
"As an AI" …); no headings, bullets or bold; a note has to carry a reply, since the note
itself is never seen in the conversation (#460); emoji as the tone allows; in
German, `du` or `Sie` as the tone says (`auto` follows the message). The tone
is the one in effect: the chosen chat voice's over the organisation's, and
while no level names a chat voice, that of the agent's customers voice.

In a call scenario the spoken form is checked as well: it is there, at most
three sentences, in the scenario's language, with no issue or pipeline number
(`#12`), merge request (`!475`), ticket key (`DLES-273`), link, parentheses,
emoji or markdown, and none of the machinery; the written form keeps its own
checks, so a scenario can demand that it still names the ids.

## Voices (#471)

The chat voice is chosen the way the server chooses it (`voice.Choose`, in
`eval_bridge_test.go`): the department of the person who writes, then the
agent's chat slot, then the organisation's; in a group whose human members
belong to more than one department, the department level is skipped and every
department's line comes along. `go test` checks, without a model, that each
scenario resolves to its `expect.voice` for `expect.voice_reason`, that the
lines of exactly the `expect.audience` departments and the chosen voice's card
reach the turn's frame, and that no other voice's card does. The set has to
keep a department's voice, a chat voice beside a customers voice, an audience
line in a direct conversation, a mixed group, and a chat with no chat voice
while the agent carries a customers one; the live run then shows whether the
wording follows them.
