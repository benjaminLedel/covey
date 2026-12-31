---
slug: claude-code
title: Hand over tasks from Claude Code
description: 'Give a task to a covey agent from Claude Code or another MCP client, see how it is going and answer its questions, with a key that can do nothing else.'
---

covey is an MCP server for the people who work with it. Connected to Claude Code, a task goes to an agent from there: "give this to Ada, she should add the tests". Later "is Ada done?" shows the state, the result or the question she is waiting on, and the answer goes back the same way.

Other MCP clients that speak streamable HTTP and send a header work the same.

## Connecting

1. In covey, open your account and press **Connect Claude Code**.
2. Copy the line and paste it into a terminal.

That is all. In a Claude Code session that was already open, covey is there after a restart. The line holds your access, so treat it like a password; it can hand over tasks and nothing else. To disconnect, revoke the key *Claude Code* under *For developers → API keys*, and remove the server with `claude mcp remove --scope user covey`.

The connection belongs to the organisation you were in when you pressed the button.

Another MCP client takes the same two things from that line: the address `https://<your covey>/api/v1/mcp` and the header `Authorization: Bearer covey_…`.

## What Claude can do with it

| Tool | What it does |
|---|---|
| `list_agents` | The agents you may give work to, with role and state. |
| `hand_over` | Gives one of them a task. |
| `check_task` | One task: state, result, question, what came out of it. Without an id, your latest ones. |
| `answer_agent` | Answers the question an agent is waiting on. |

- **You confirm first.** Claude is told to show the agent and the text before it hands anything over or answers, and Claude Code asks before it uses a tool you have not allowed. If you allow `hand_over` permanently, that second question is gone.
- **Your rights apply.** The calls run through the same checks as the interface and stand in the audit log under your name.
- **Only your own tasks.** The tools show tasks you gave, not everything you can see in covey.
- **Approvals are given in covey.** A task that waits for one says so; it cannot be released from here.

covey does not report back by itself. Ask, or look in covey, where the task stands like any other.

## Where the work lies

An agent sees neither your computer nor your conversation with Claude. There are two ways to give it files:

- **A repository** the agent has access to. Push the branch and name it in the task.
- **A folder shared from the covey desktop app.** Share it with the agent there once; the task then names it, and the agent finds it under `~/shared/<name>`. Claude cannot share a folder. The Mac app from the App Store and the Windows app do not offer sharing.

If the folder stays on your computer, the agent changes the very files you and Claude are working on. For a repository, share a separate working copy, or share to read only.

## When it does not work

| Symptom | Cause |
|---|---|
| `401 api key invalid or expired` | The key was revoked, has expired, or your seat is gone. |
| No agents are listed | You may not give work to any. Whoever manages the agent gives you that access. |
| `… is stopped in covey` | The agent was stopped. Release it in covey. |
| The task does not start | The agent works on somebody's computer, and that is off, or its budget is used up. The agent's page says which. |
