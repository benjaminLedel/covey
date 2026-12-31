---
slug: personal-accounts
title: Google and Microsoft accounts of people
description: People connect their own Google or Microsoft account, and an agent takes care of mail, calendar and files in it for the tasks they give it.
---

Somebody asks their agent "What did the caretaker write, and when am I free on
Thursday?" The answer lies in their own mailbox and their own calendar. For
that they connect their account once, by signing in with Google or Microsoft.
covey never sees the password.

This is something else than an account **for the agent**: for that there are
[Email](email.md) and [Microsoft 365](m365.md).

---

## 1. Connecting an account

In your profile, under **Google and Microsoft**, or from the chat: when an
agent needs the account, its question carries the button "Connect account".

1. Choose what is allowed for mail, calendar and files: nothing, reading, or
   reading and editing. Editing includes sending mail and inviting people, in
   your name.
2. Sign in with the provider and agree there. You can untick things there as
   well; covey takes what you actually allowed.
3. Back in covey, choose which agents may use the account. When you came from
   a question in the chat, that agent has it already and goes on with its task.

You change what is allowed, take the account back from an agent or disconnect
it in the same place. On disconnecting, covey ends its access at Google.
Microsoft offers no way to do that from outside, so covey forgets the access
and shows you where to remove the app in your account.

## 2. What an agent can do, and when

| Area | Reading | Editing as well |
|---|---|---|
| Mail | list folders and mail, search, read, fetch attachments | write drafts, send, reply, move, mark as read |
| Calendar | read events, look up free and busy times | create events, invite people, accept, decline, cancel |
| Files | list, search, open links, read, download | upload, write, create folders |

There is no action to delete mail or files. Free and busy times at Microsoft
work with work accounts only.

An agent reaches an account only when all of this holds:

- the task comes **from the person the account belongs to**, not from a
  colleague, a webhook or a routine of somebody else;
- the person shared the account **with this agent**;
- **nobody else has answered in the task**. After that the account is closed
  for it, so that nobody can steer the agent into somebody else's mailbox;
- the person allowed the area, and no [guard rail](../concepts/guard-rails.md)
  of the organisation forbids the action. The subjects are `google:<action>`
  and `microsoft:<action>`, for example `google:send_mail`.

covey checks this for every single action, outside the agent. The sandbox gets
an access token for that one action; the sign-in itself stays in the control
plane, sealed with the master key.

## 3. What others can see

- **What the agent takes from the account into an answer or a file** is seen
  by everybody who can read there. Its steps, and what they returned, are in
  its log like everything else it does.
- **Whoever administers the agent decides what it does.** Share an account
  only with an agent whose administrators you trust.
- **A mail can try to give the agent orders.** It is told that content is
  information and nothing more, but that is no hard limit. Allow reading only
  where that is enough, and have an approval asked for before sending.

An organisation that does not want this switches `google` or `microsoft` off
under **Administration → Connections**. No agent there reaches such accounts
any more, whatever people shared.

---

## 4. For the operator: registering covey

Until covey is registered with a provider, nobody is offered to connect an
account there. **Installation → Settings → Sign-in with Google and Microsoft**
shows the redirect address, `https://<your covey>/api/connect/callback`, and
takes client ID and secret. The secret is stored encrypted and never shown
again. covey needs a public address with HTTPS for this,
entered under `site.url`.

### Google

In the [Google Cloud console](https://console.cloud.google.com/):

1. Create a project and enable the **Gmail API**, the **Google Calendar API**
   and the **Google Drive API**.
2. Set up the consent screen. **Internal** is enough when everybody belongs to
   your own Google Workspace. Otherwise choose **External**.
3. Add the permissions you want to offer: `gmail.readonly`, `gmail.modify`,
   `calendar.events.readonly`, `calendar.events`, `calendar.freebusy`,
   `drive.readonly`, `drive`.
4. Create an OAuth client of the type **Web application** with the redirect
   address, and enter ID and secret in covey.

For an **external** app Google reviews it before anybody can sign in, and for
mail and files it asks for a security assessment as well. Until then only
registered test users can sign in, and they have to do so again after seven
days.

### Microsoft

In the [Entra admin center](https://entra.microsoft.com/), under **App
registrations**:

1. Register an application. The supported account types decide who can sign in.
2. Add the redirect address with the platform **Web**.
3. Add **delegated** permissions for Microsoft Graph: `User.Read`,
   `offline_access`, `Mail.Read`, `Mail.ReadWrite`, `Mail.Send`,
   `Calendars.Read`, `Calendars.ReadWrite`, `Files.Read.All`,
   `Files.ReadWrite.All`.
4. Create a client secret and enter it in covey with the application ID.
5. Set the tenant to match: `common` for all accounts, `organizations` for work
   accounts only, or the ID of your own tenant.

The secret runs out, after two years at the latest; put the date in your
calendar. In other companies an administrator may have to agree before their
people can connect an account.

### Hosts

While somebody shares an account with an agent, covey opens the provider's
hosts for that agent by itself: `gmail.googleapis.com` and
`www.googleapis.com`, or `graph.microsoft.com`, `*.sharepoint.com` and
`*.1drv.com`. Nothing has to be entered for that.
