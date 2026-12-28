---
slug: messengers
title: Telegram
description: Write to your agents from Telegram and get their answers there. Set up with one bot token, without a public address.
faq:
  - q: Does covey need to be reachable from the internet for this?
    a: No. covey fetches the messages from Telegram itself. An outgoing connection to api.telegram.org is enough.
  - q: Can somebody who finds the bot write to my agents?
    a: No. The bot only passes on messages from chats that a person linked with a code from their own profile. Everybody else gets a hint and reaches nobody.
  - q: Where are the messages stored?
    a: In covey as always, and also by Telegram. That is why an organisation has to allow it first.
---

# Telegram

You are on the train and want to know whether the offer went out. You write to
your agent in Telegram as you would to a colleague, and it answers there. The
same conversation is in covey, so you can go on at your desk.

## 1. Setting it up (operator)

1. In Telegram, open a chat with **@BotFather**, send `/newbot` and choose a
   name. You get a token.
2. In covey, enter it on the platform page under **Settings**, in the section
   **Telegram**. It then says which bot answers, or why none does.

One bot serves the whole installation. Use a bot of its own for each
installation: Telegram hands every message to one reader only.

## 2. Allowing it (organisation)

In an organisation it is off at first. Turn it on under **Administration →
Settings**, in the section **Messengers**. There you also decide whether approvals may be given
in Telegram. In a personal workspace it is allowed from the start.

## 3. Linking your chat

In your profile under **Messengers**, choose **Connect** and open the link. In
the app, this step takes you to your profile in the browser. In Telegram, press **Start**. The bot answers with the address of the covey account
it is now linked to. The link is valid for ten minutes and for one chat.

You disconnect in the same place, or by sending `/unlink` to the bot. If you
block the bot, the link ends with the next message it tries to deliver.

## 4. Writing

| You send | What happens |
|---|---|
| a message | goes to the agent you are writing with |
| "Mira, …" or "@Mira …" | goes to Mira, and so does what follows |
| a reply to a message | goes to the agent who wrote it |
| a photo, a file | goes to the agent, up to 10 files and 10 MB per message |
| a voice message | is transcribed if your organisation has that switched on, otherwise it arrives as a file |
| `/agents` | shows who you can write to |

If an agent offers answers, they appear as buttons. A question that was
answered elsewhere loses its buttons.

What you ask in Telegram is answered in Telegram. If you want, you also get what
you did not ask for there and have not read for a minute. You switch that off in
your profile.

## What stays in covey

- **Passwords, personal details and accounts.** The question arrives in
  Telegram, the form is in covey.
- **Purchases.** They are always approved in covey.
- **Approvals that are too long to be shown in full.** What you cannot see
  completely you do not approve there.

For everything else the same rules hold as in covey: who may write to an agent,
who may approve, the guard rails and the stop switch.

## What you should know

- Messages to a bot are stored by Telegram and are not end-to-end encrypted.
- The bot works in private chats, not in groups.
- Whoever has your unlocked phone can write as you. If it is lost, disconnect
  Telegram in your profile.
