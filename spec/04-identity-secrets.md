# 04 — Identity & secrets

The hardest and at the same time most defensible part of the platform — and it sits exactly in the existing core competence (Keycloak/OAuth from the Girona setup).

## Basic rule

**Never bake long-lived secrets into the sandbox.** An agent holds no passwords or API keys for target systems. Instead it presents its identity and receives a **short-lived, scoped access token** for the respective target system at runtime.

## Components

- **Keycloak** as the agent identity provider. Every agent has a machine identity (client/service account) in the realm.
- **Secrets broker** as the intermediary between agent identity and target-system access. It uses a secret store (Vault or Infisical) for the long-term credentials/client secrets behind it, which **never** go to the agent.

> **Two identity layers.** This document covers the **agent identity**. Separate from it (but manageable in the same IdP) stands the **human identity**: humans sign in via **SSO (SAML/OIDC)**, and their RBAC hangs off that. Details in [`09-enterprise-model.md`](09-enterprise-model.md). Built so far: OIDC single sign-on **per organisation**, configured by its org admin, trusted only for DNS-verified e-mail domains, optionally required — see [`10-architecture-stack.md`](10-architecture-stack.md#identityprovider). When an agent acts on a human's behalf, the delegation chain (human → agent → target system) is preserved in the audit.

> **Pluggable — built-in as the default.** Broker and IdP are swappable behind narrow interfaces (`IdentityProvider`, `SecretStore`). The MVP ships a **simple, DB-backed built-in implementation** (signed JWTs, AES-GCM-encrypted secrets in Postgres); whoever has Keycloak or Vault configures the external provider instead. Keycloak and Vault are therefore **optional, not prerequisites**. The one limit: real RFC 8693 token exchange against third-party systems only runs through the external `oidc` provider, not through the built-in variant. Details in [`10-architecture-stack.md`](10-architecture-stack.md).

## Human credentials: session and API key

The human identity has two badges, and the second one exists because the first
one is deliberately unreachable.

- The **browser session** is a cookie — `HttpOnly`, `SameSite=Strict`, sliding
  while somebody works. Every one of those properties is right for a browser
  and useless outside one: no script can read it, which is the whole point.
- The **API key** is what everything that is not a browser uses: a pipeline, a
  script, the agent skill that creates an agent through the API. Without it,
  operational tooling ends up beside the product instead of in it — which is
  the failure mode this closes.

A key is bound to a **seat**, not merely to an account. Role and organisation
are properties of the membership, an account may hold several, and a credential
that did not name the seat it works from would have an authority nobody can
state. It carries that seat's role, and a scope can only take away from it.
There is one, **handing over** (#1038): such a key opens the MCP endpoint
([`03-lifecycle-scheduling.md`](03-lifecycle-scheduling.md)) and no other route.
It is meant for the configuration of a developer tool, where a key with all
rights of a seat has no business. The scope is a list of routes checked where the
key is resolved, so a new route is closed to it, and it survives a rotation.

Two moves stay with the session, and therefore with the password: **minting,
rotating or revoking a key, and changing the password**. A credential that goes
astray must not be able to entrench itself — those are exactly the moves that
would let it. Rotation exchanges the token behind a key and keeps what
identifies it (name, seat, lifetime); the old token stops in the same
transaction, so the list never holds two live tokens for one purpose. The practical side is in [`../docs/en/operations/api-keys.md`](../docs/en/operations/api-keys.md).

A credential that **cannot be looked up** is not a void one. While the database is
unreachable the answer is a `503`, not a `401`: no request gets through, but no
client is told to throw away a key that is fine (#877).

An API key has no business inside a sandbox. An agent talks to the control
plane through the action proxy, which needs no credential at all; a key in a
sandbox would be a long-lived secret in the one place this whole document keeps
them out of.

## Token exchange flow (RFC 8693)

The broker uses **RFC 8693 token exchange** — the same pattern as in the Girona setup (together with RFC 9728 protected resource metadata for resource discovery).

```
1. Agent (daemon) needs access to system Z
        │
        ▼  request_credential(system=Z, scope=…)
2. Control plane / broker checks:
        - is the agent entitled to Z + scope according to ACCESS.md?
        - does an approval policy apply?
        │  yes
        ▼
3. The broker exchanges the agent identity (subject_token) for a
   scoped access token for Z (RFC 8693 token exchange at Keycloak)
        │
        ▼  inject_credentials(token, ttl=short)
4. The daemon uses the token for exactly this access.
   The token expires after a short TTL.
```

Key points:

- The **subject_token** is the agent's identity, not a shared secret.
- The issued token is **limited to system + scope + a short TTL**.
- The broker decides, **never the daemon**. Entitlement is checked centrally (against `ACCESS.md` + policies).
- The target systems' long-term credentials stay in the secret store, invisible to the agent.

## Scope: organisation vs. agent

Secrets in the store have two levels; the broker resolves them per agent:

- **Org-wide secrets** are deposited centrally but only take effect through **explicit assignment** to individual agents (least privilege at the secret level). An org secret without an assignment reaches **no** agent.
- **Agent-owned secrets** hang off exactly one agent and, for the same key, take **precedence** over the assigned org secret — e.g. a target-system account of its own or a per-agent Anthropic credential.

The broker's resolution order: agent-owned secret → explicitly assigned org secret → otherwise refusal (`no secret deposited or assigned`).

Two kinds of target system are exempt from that refusal, and the difference between them matters. A system that runs **entirely inside the sandbox** (the dev toolbox, the browser) never sees a credential at all — the broker grants an empty one. A system whose secret only **raises what it may do** — a public API where a key lifts a rate limit — is usable without one: there the broker resolves best effort and grants either way, so that a missing optional key does not look like a missing mandatory one. Both stay subject to `ACCESS.md`, activation and guard rails; what is waived is the secret, not the entitlement.

### Logins: signing in without seeing the password

Many sites have no interface but a sign-in page. For those an agent has **logins** (#961): a name, a password and, where the site wants one-time codes, the key they are made from (RFC 6238). A login is an agent's own secret under a key of its own (`login:<site>`), encrypted like the others and gone with the agent. It is bound to **one site**, a host over https with its port where that is not 443. A login for `example.org` is none for `shop.example.org`.

- **Using it.** The agent opens the sign-in page and calls `browser/login`, without a value, a key or a site. The daemon reads the address from the browser, the control plane hands out the login of exactly that site or none, and the browser plugin compares the address once more in the step that writes the field. It fills in, sends and **empties the password field again within the one action**: between filling in and emptying, no action of the agent reaches the browser, so there is no picture of a password that a page shows in the clear. The agent learns which fields were filled and where the page went. Whether the site let it in stands on the page.
- **Asking for it.** Without a login the agent parks the task under `covey:login:<site>`. The question reaches the conversation with a form in place of an answer. What is entered goes into the secret store and wakes every task of the agent that waits for this site; the thread, the recording and the audit log hold the site and the outcome. `{"refused":true}` asks for a new one where the site did not take the old.
- **Who may.** Whoever may manage the agent, the administration and the security role store, replace and remove logins. No route gives a password back, and an exported agent names none of its logins. `browser:login` is a subject of its own for the guard rails, so signing in can be denied or put under approval.
- **Opening an account.** Where a task needs an account that does not exist yet, the agent fills in the registration form and calls `browser/sign_up` (#993). The control plane makes up a password, stores it as the agent's login for the site **before** the form is sent, and the plugin fills it in, sends the form and empties the fields, as with a sign-in. A form the site refuses is sent again with the same password, so the stored login is the one the site has. The name is what stands in the form, or else the agent's own address. A login a person stored is never replaced, and the list of logins says which accounts the agent opened. An account binds whoever it is for, so this works only in a task a person gave: not in work that came from outside, and not in work the agent began by itself. `browser:sign_up` is its own subject for the guard rails. Nobody can read the password; whoever needs the account themselves has the site send a new one to the agent's address.
- **Not through a placeholder.** `{{secret:…}}` refuses the key of a login: a placeholder is written into whatever page is open, and a login must not be.

**The agent's shell runs as the same user as the browser**, and would normally be able to read the browser's memory. In the published sandbox images it cannot: the browser's binary may be executed but not read, and the kernel closes the memory and the open files of such a process to others. The daemon closes its own. A custom image with a browser of its own needs the same (`chmod 0711` on the binary, owned by root), or a determined agent could read a password while it is being filled in.

What this does not protect against: the site itself receives the password, as from anybody who signs in there. The session that results is the agent's, and what it may do there it can do until it signs out or is signed out. A sign-in inside a frame of another site, through a passkey or through a code sent to a phone is a step for a person ([`06-observability-control.md`](06-observability-control.md)).

### Sessions: staying signed in

A browser starts empty with every sandbox. So that an agent does not sign in anew each time, covey keeps the **session** (#980): the cookies of a site it is signed in to, sealed like a login under a key of its own (`session:<site>`) and gone with the agent. A site is the registrable domain here, `example.org` for `shop.example.org`, because that is as far as a cookie reaches.

- **Whose.** After `browser/login` the session of the site the form was on is kept, and that of the site it led to. A **person** who signed in while they had the browser decides when they give it back; it is suggested where the agent had asked for the step, not where somebody took the browser over by themselves. Nothing else is kept: a site the agent merely looked at leaves nothing behind.
- **Using it.** When a browser starts, the daemon asks for the sessions, and the browser has them before it opens a page. They pass through the daemon's memory and stand in no file: the tab works in a browser context that keeps its cookies in memory, where the agent's shell does not reach (above). What a site renews is taken over at the end of each run and when a person gives the browser back; what it ended is deleted.
- **Who may.** The same people as for logins. The profile lists where an agent is signed in, since when and through whom. Signing out deletes the session and takes it out of an open browser, and removing a login does so as well. The site is not told. No route gives a session back, an exported agent has none, and a placeholder does not reach one.
- **The guard rail counts.** Where `browser:login` is denied or needs an approval, no session is kept and none is handed out. It would be the way round.
- **What is recorded** is the site, that it was used, and who signed the agent in or out.

This is a long-lived credential inside the sandbox, which the platform otherwise avoids. It is there because a site knows no other proof, and only in the browser that produced it. A site that keeps its session in the page's storage instead of a cookie asks again; so does one that ended it, and then `browser/login` signs in once more.

### Wallet: buying something without seeing the card

An agent can be given a **wallet** (#983): a currency, a limit per purchase and per calendar month, the merchants it may buy from, and whether a person is asked each time. Without one it buys nothing. It never holds a card. covey has a card made for **one purchase and its amount**, fills it into the checkout page and presses the button; the agent sees neither number nor code, and neither the answer, the recording nor the database contains them (the last four digits stand in the statement). While a card is on the page, whoever watches the browser sees the picture from before.

- **Using it.** On the payment page the agent calls `browser/pay` with amount, currency, purpose and the button. The daemon reads the site from the browser. The control plane checks the tool, the guard rails (`browser:pay` is a subject like any other) and the wallet, and the stricter of them holds. Fields in the frames of a payment service are filled as well; where one asks for the postal code of the bill, the agent names it (`postal_code`). The button is pressed once it stands still and nothing covers it, and a form that takes only part of the card is not sent.
- **Asking.** A new wallet asks before every purchase. It can only stop asking for merchants that are named; a subdomain of one counts, and the same purchase a second time in the same task within a day is asked about all the same. The approval ([`06-…`](06-observability-control.md)) names shop, amount and purpose. A yes covers that one purchase, a no holds for the task it was said in.
- **Asked once.** A run is told the limits of the wallet and whether covey asks. Where it does, the agent is not to ask in the conversation as well (#995); where it does not, the agent is told that nobody will be asked.
- **Counting.** The amount is taken off the month before the card is made, in one transaction, so two purchases at once cannot both use the last of it. When nothing was sent, the card is closed first and the amount given back after. When it is unclear whether something was sent, it stays counted. Cards are closed after seven days.
- **Who may.** Only the administration sets, changes or removes a wallet; in a personal workspace that is its owner. Whoever is responsible for the agent, security, controlling and the auditor see the statement.
- **Who makes the cards.** `wallet.Provider` is a port like the secret store. `COVEY_CARD_PROVIDER` chooses it; empty, the default, means that nothing can be bought. `trial` hands out test cards that pay for nothing, so that rules and approvals can be tried. No provider with real cards exists yet.

What it does not do: the amount is the one the agent names, not one read off the page, so what bounds a wrong one is the limit on the card. A confirmation by the bank (3-D Secure) needs a person at the browser. Subscriptions fail after the first payment, since the card is closed. Refunds and disputes are the organisation's. While the card is being filled in, a script on the page can read it, as at any checkout; the card is good for that amount only.

### Mailbox: an address of its own

An agent can have a **mail address of its own** (#984), given under "E-mail" in its profile. There are two ways to it, and both end in the same place: a secret of the agent for the `email` or `m365` plugin, a line in its `ACCESS.md`, and a row in `agent_mailboxes`.

- **Created by covey.** The organisation connects its mail server once, under Administration: mailcow with an API key, or Microsoft 365 with an app registration. From then on an address is one step, a name before the @. It goes through the same `target.Provisioner` as every other automatic access below. A personal workspace has no server of its own; the operator connects one for all of them on the platform page.
- **Entered by hand.** Any mailbox with IMAP and SMTP. covey looks for the servers by the address (autoconfig, SRV records, the usual names), signs in to both to try them and only then stores the access.

**covey looks for mail, not the agent.** The control plane asks the plugin for new mail once a minute, every ten seconds while a task waits for one. The rules for what follows:

- **Whose mail becomes a task** is set per mailbox: that of members and answers to the agent's own mail (the default), all, or none. A member's mail becomes *their* task (`requested_by`). Machine-made mail never becomes one. At most ten tasks an hour come out of one sender's mail and sixty out of all of it; the rest stays in the inbox.
- **Who the sender is** is decided by the `Authentication-Results` of the receiving server, never by the `From` line. For a server entered by hand nobody counts as confirmed until an administrator states that it checks senders.
- **What answers the agent** is recognised by a keyed mark in the `Message-ID` of what it sent, so nobody can claim an answer by guessing.
- **Waiting.** For a code due in a minute the agent waits within its run (`wait_for`). For anything longer it parks the task with the key `mail:<address or domain>` and is woken by the first mail that matches.
- **Content, not instructions.** A mail reaches the agent as information from its sender, marked so. Only a confirmed member's is treated like a request in the chat.

**Taking it back.** Removing the address, or the agent, switches off an account covey created; the mail stays on the server, and at Microsoft the licence stays taken until somebody frees it. An address covey created is never given out again (`mail_addresses` outlives the agent), so mail to somebody who has left reaches nobody else. The server cannot be changed while addresses covey created on it are in use.

**What reaches the sandbox.** The administrative key never does; it is not brokered even where an `ACCESS.md` asks for it. The mailbox's own access is brokered per call like any target system's. At Microsoft that is an app registration, which reaches every mailbox its Exchange scope allows, so the scope belongs on exactly the agents' mailboxes.

### Accounts of people: working in somebody's own mail and calendar

A person can connect their **own Google or Microsoft account** (#985) and let an agent work in it: mail, calendar and files, each not at all, read only, or read and edit. covey is an ordinary OAuth client here, built on a proven library (authorization code with PKCE); the operator registers it with the provider once and stores client ID and secret on the platform page. Without that nothing is offered.

- **Whose.** The account belongs to the login, as the personal details below do. Only the login that began a sign-in can finish it, so a link somebody passes on connects nothing. What the provider says was granted counts, not what was asked for. Signing in with another address is a new connection, shared with nobody.
- **When an agent reaches it.** Only in a task whose `requested_by` is this person ([`03-lifecycle-scheduling.md`](03-lifecycle-scheduling.md)), only when they shared it with this agent, and only as long as nobody else has spoken in the task (`others_spoke`, inherited by tasks that come out of it). A routine drops its requester for the same reason. ACCESS.md gives nobody such an account.
- **What stands above.** The guard rails (`google:send_mail`) and the organisation's switch for the system. Then every action is held against what the person allowed; an action that names no permission is refused.
- **What reaches the sandbox** is an access token for one action (`ttl` 0, nothing is cached there). The refresh token stays in the control plane, sealed with the master key. The token's own scopes are the second limit, at the provider.
- **Asking for it.** The agent parks the task under `covey:connect:<provider>`. The person, and only they, gets a button in the conversation; connecting or sharing the account wakes the task.
- **Ending it.** Disconnecting deletes the connection and revokes it at Google. Microsoft has no way to revoke a single grant, so the person is pointed to their account page. When the provider refuses the sign-in, the connection is marked as ended and the person is asked to sign in again.
- **Hosts.** The provider's hosts are open for an agent while somebody shares an account with it.

What it does not do: what the agent reads there appears in its recording, and what it writes into an answer or a file is seen by whoever reads there. Whoever administers the agent decides what it does with the access. Both are said in the dialog before the person agrees. That content of a mail is information and no order is told to the agent, and is no hard limit; reading only and an approval before sending are.

### Personal details: filling in a form for somebody

Forms want the same few things of the person an agent works for: name, company, address, phone, e-mail, date of birth. A person can keep them with their **account** (#962), sealed with the master key. They belong to the login, not to an organisation; only the person reads and changes them, and no administrator does.

- **Whose.** Those of the person who gave the task ([`03-lifecycle-scheduling.md`](03-lifecycle-scheduling.md), `requested_by`) and of nobody else. The agent cannot name anybody. A task without a person, or of one who has left, gets none.
- **Using them.** The agent opens the form and calls `browser/fill_person`. The browser plugin finds the fields a person looking at the page would see, in one form, and leaves alone what holds something already; a hidden field is neither asked for nor filled in. The daemon reads the site from the browser. Nothing is sent: the agent looks at the form first. The agent learns which fields were filled in, which are missing and which it has to see to itself.
- **Agreeing to it.** The first time on a site the task waits under `covey:details:<site>/<fields>`, and the conversation shows the person, and only them, a form with the site, the fields and what is known. They agree **once**, for this task and its continuation and for a day at most, or **always on this site** for this agent. A field left empty is not used and not asked for again; a field that was not on the page before is. What was agreed to for good stands in the account settings and can be withdrawn there.
- **What is recorded** is the site and the names of the fields.

Unlike a password the details **stand on the page** afterwards, so an agent that reads the page reads them, and they may appear in what it reports and in the last picture of its browser. The protection is whose details are used, for which site, and that the person agreed to it.

## Pools: several values under one key

A key may carry **several values**. The occasion is the runtime credential — whoever holds several Claude subscription seats wants them spread across the agents instead of pushing every agent through one token and running into its limit — but the mechanism sits under *every* key, so several bot accounts for GitLab or GitHub work the same way. The explicit assignment stays at **key level**: which value an agent then gets is decided by the choice, not by the administration, otherwise every added token would mean reworking every assignment.

> **What a pool is *for* differs by what it holds, even though the mechanics are identical.** An LLM credential is **capacity**: fungible, invisible outside, more of it means more throughput. A target-system token is an **identity**: it stands in the audit trail and carries permissions, so more of them means more identities, and rotating between them costs traceability rather than buying anything. The commercial model above LLM credentials — which contracts an organisation holds, which agent works on which one, what each one costs — is described in [`18-runtimes-capacity.md`](18-runtimes-capacity.md). Everything below here is the mechanism both share.

The choice is **sticky**. An agent keeps its value as long as that value is healthy, for two reasons that both cost real money if ignored: the runtime caches the prompt prefix per credential, so a value swapped at every wake throws the cache away each time; and in a target system the token *is* the visible identity, so rotating it makes the audit trail unreadable. The seat is therefore stored (`secret_bindings`) and not computed from a hash of the agent id — a computed seat would reshuffle every agent the moment a value is added, and every cache would go cold as a side effect of an addition that should have hurt nobody.

An agent moves only for a reason, and the reason is recorded:

- **soft** — the value has used up its **limit** in the current rolling window. Two units, because "consumption" differs by credential: for an API key it is money (real billing), for a subscription token money is notional and tokens are the closer proxy for the provider's own window.
- **hard** — the target system **rejected** the credential (rate limit, used-up seat, a spend limit an organisation's admin set, expired, revoked). That beats every estimate the limit makes.
- **deliberate** — a person **paused** the value by hand: the quota is needed elsewhere this week, the contract is being cancelled, the token is about to be rotated. Unlike the other two it is not a measurement, has no end the platform knows of, and nothing but a person lifts it — which is why it is kept apart from the cooldown rather than expressed as one far in the future.

All three take the value out of play; the agent then takes the least loaded healthy one (at equal load: the one fewest agents sit on) and keeps its previous seat as its **home**, so it returns there once that value is healthy again instead of the pool redistributing at every choice. Is **no** value usable, the broker refuses with the moment the pool frees up again (none, when every value is paused — nobody knows when a person resumes one), and the control plane **postpones** the wake rather than starting a run that cannot work — a rate limit thereby becomes a delay and not a failed task.

> Least-loaded is the right rule for a pool of **like** values, which is what a set of subscription seats is. It is the wrong one as soon as a pool mixes paid-for quota with metered capacity, because the two pull in opposite directions — see the merit order in [`18-runtimes-capacity.md`](18-runtimes-capacity.md).

> **Where the line runs.** Of all of this, only **one** thing is really a property of a secret: that a key can carry several values. That is a storage statement, and it belongs here, next to the encryption, the AAD and the sensitivity rule. Choosing among the values — stickiness, cooldown, limits — is capacity policy and belongs to the runtime ([`18-runtimes-capacity.md`](18-runtimes-capacity.md)). It currently sits here because that layer does not exist yet, and the seams are already visible: the selection has to be handed a usage function because this store does not own the data its own decision needs, and its cooldown is triggered by an LLM API error, of which a secret store should know nothing. The precedence rule and the assignment check stay here in any case — those *are* secret concerns.

For the limit to be measurable at all, consumption is booked **against the value** it ran on (`cost_entries.secret_key/secret_slot`). Without that attribution there is no per-value limit, no utilisation, and no answer to whether one seat is too few or one too many. Where the engine can report the provider's own utilisation figure instead, that beats the platform's estimate; both, and the difference between them, are covered in [`18-runtimes-capacity.md`](18-runtimes-capacity.md).

An agent-owned secret takes precedence over the pool as before; such an agent does not take part in the distribution.

 By default a secret is a simple **variable** (server name, URL) and readable through the API. Values marked **sensitive** (tokens, passwords) are write-only with a prefix preview — the marking is deliberately one-way (lifting the protection would mean disclosing the value after all; the way back is deletion and recreation). Both apply at both levels; in the built-in implementation the AES-GCM AAD additionally binds the ciphertext to org, agent and key.

## The life of a value

A target-system token has a lifetime the store did not use to know about. Atlassian ends every Cloud API token after a year at most; a Data Center PAT ends after what the instance allows; GitLab and GitHub tokens carry a date when their owner set one. The first sign used to be a 401 inside a recording, filed under the action that hit it — which reads as a permission problem three weeks later, to somebody who has to work out that it is not (#176).

The store now keeps **what the platform learns about a value beside the value**: when the system will stop accepting it (`expires_at`), whether it already has (`rejected_at` with the reason), what the last connection test saw (`probed_at`, the identity, the error), the system's own id for it, and whether the plugin can mint its successor. These are storage *about* the value, not a policy about choosing between values — that distinction is the one drawn under *Pools* above, and it still holds. Every field is cleared when the value is overwritten: a new value is a new credential, and the state of the old one would be a lie beside it.

Two signals write there:

- **The hard one — a run was refused.** The daemon reads a plugin's action error for the one statement worth passing on, *the target system refused the credential itself*: the plugin says so in the error's type (`target.CredentialRejectedError`, a 401 — never a 403, which is a permission), an error with a method `CredentialRejected() bool` is asked and its no counts as well (GitLab answers an approval it does not permit with a 401), and for a plugin that only formats what it saw, the text says it. The action event carries the flag, the control plane marks the secret the run was given (the agent's own before the assigned org-wide one, as the broker chose it), and the daemon forgets its cached copy so the next action asks again instead of walking into the same wall for the rest of the TTL. This is the counterpart of the runtime seat's rejection under *Pools*: the same signal, on the other kind of credential.
- **The soft one — a daily probe.** The connection test the setup wizard runs once (`Prober`) runs for every stored token once a day, without anybody pressing. Where the plugin implements `CredentialInspector`, the probe also learns the expiry and the id; where it does not, it learns whether the value works. "Works" means a request went through **as somebody**: Atlassian Cloud answers a bearer it does not recognise as the anonymous user rather than with a 401, so an identity that names nobody fails the probe exactly as a transport error would, whatever the status code said. A probe that works clears a rejection — a credential that works is not a rejected one — and a probe that fails for another reason (no route, a 502) does not unsay one that stands. The test the wizard presses may **name an agent**, and then resolves as the broker does — the agent's own value before an assigned org-wide one — so that a credential belonging to one employee is tested where it lies; without an agent it is the organisation's value that is tested, as before.

What the store knows is then **acted on, in this order**:

1. A value that can mint its successor (`Rotator`; a Data Center PAT creates a PAT) and is inside a month of its date is **rotated**: mint, verify the successor, store it, and only then revoke the old one by the id kept from the probe. Revoke last — a rotation that revoked first and then failed to store would leave the agent with nothing. The successor takes the old value's place under the same key and slot, so assignments and the agent's seat are untouched; the rotation stands in the recording as a credential event.
2. A value that is refused, has run out, or is inside a fortnight of its date and cannot be rotated — Cloud tokens, which Atlassian offers no API to renew — is **reported**: a lint finding on the agent (`credential-rejected`, `credential-expired`, `credential-expiring`; [`02-agent-model.md`](02-agent-model.md)), and a notification of the `ops` class to the people who can replace it, **once** — the store remembers that they were told, and forgets it when the state changes. A finding here ends the way it is fixed: with a new value under the same key, or a rotation that worked.

Where the system does not state the date — Jira Cloud states nothing about its tokens — a person enters it on the secret, and the platform warns from that. The plugin's word wins over the entered date where both exist, because the system is the one that will act on it.

## Automatic access provisioning

Hiring an agent used to take two people: one hired it here, and somebody with rights in the target system created its token by hand and stored it. An organisation can let covey do the second half (#791). It is **off by default** — it lets covey create accounts in a foreign system — and is switched under Administration (`GET`/`PATCH /api/v1/org/access-provisioning`, the switch reserved to org admin and security).

**At hiring**, before the agent leaves the draft state, covey goes through the systems of its ACCESS.md. A system is provisioned when all of this holds: its plugin implements the SDK's optional `target.Provisioner`; the organisation stored a provisioner token (`<system>_provisioner_token`, org-wide) and the system's `<system>_url`; and the agent has **no own `<system>_token`** yet. covey calls `Provision` with the provisioner credential, the agent's slug and name, its scopes for the system, the parameters the plugin declares in `Descriptor.ProvisionParams` (read from `<system>_provisioner_<name>`) and a requested lifetime of a year. The result is stored as the agent's own `<system>_token` — sensitive, with the expiry and the system's id for it, and marked **provisioned** — and the organisation's `<system>_url` (and `_ca`) is assigned to the agent if it resolves none of its own. The provisioning stands in the agent's recording as a credential event (`provisioned: true`, the id, the expiry — never the value).

A provisioning that fails **blocks the hiring**: the agent stays a draft, and the answer names the system and the reason (`412` when the organisation's setup is incomplete, `502` when the target system refused). What was provisioned before the failure stays; a second attempt skips it, because the agent then has its own token — the same rule that makes hiring twice create nothing twice. A failure to store the new token revokes it again at once, so that nothing exists that covey would not know to revoke.

**At deletion**, before the agent's row (and with it its secrets and the ids to revoke by) goes, covey revokes every token marked provisioned through the plugin's `Deprovision`, with the provisioner credential and the same parameters, and removes the secret. A revocation that fails does **not** keep the agent: it is logged and reported to a person as an `ops` notification naming system, agent and reason, so that the token is revoked by hand rather than outliving the agent unseen. Stopping an agent (kill) revokes nothing.

The rules that keep this narrow:

- **covey revokes only what it created.** The provisioned mark is set by the provisioning store call alone; it survives a rotation (the successor is covey's too) and is cleared when a person writes a value over it — from then on the token is theirs, and the one covey created is left to its expiry (the person who replaced it is the one who knows why).
- **The provisioner token never leaves the control plane.** It is read for the call and handed to the plugin; it is never assigned to an agent, never brokered into a sandbox. Its `_token` suffix finds no plugin in the daily credential check, so its own expiry is the organisation's to watch.
- **The plugin chooses the narrowest grant that covers the scopes**, and never an administrative one. GitLab creates a group access token named `covey-<slug>` in the group from `gitlab_provisioner_group`: Reporter with `read_api`/`read_repository` for an agent whose scopes are read only, Developer with `api` for write or comment (or no scope, which means the whole system) — never Maintainer or Owner; `merge` does not raise the role, merging into protected branches stays a grant made by hand.
- **The token lives like any other.** A provisioned token that can mint its successor (`Rotatable`) is renewed by the rotation under *The life of a value* above, and its successor keeps the mark and the id covey revokes by.

## Threat model

Agents with real access are an attack surface. This has to be thought through from the start, otherwise you build a wonderful exfiltration machine.

### Main threat: prompt injection → data exfiltration through legitimate access

A support agent has legitimate access to tickets + Confluence + Teams. If it is prompt-injected through **prepared input** (e.g. a malicious ticket, a manipulated mail), it can be made to siphon data out through its *legitimate* channels or to carry out harmful actions. That is a genuine security incident, not an edge case.

### Countermeasures

The guiding principle behind all countermeasures: **do not rely on the agent behaving well.** Since it is precisely the agent's reasoning that may be compromised, the protective boundaries have to take effect *outside* the runtime — as central, platform-enforced **guard rails** (see [`06-observability-control.md`](06-observability-control.md)). What is written as a "limit" in `SOUL.md` is not sufficient for that; it is behaviour steering, not a security boundary.

1. **Central guard rails (platform-enforced).** Forbidden systems/tools, egress rules, forbidden actions and mandatory approvals are enforced at the broker, at the egress and in the tool layer — not circumventable by the agent. Fail-closed.
2. **Least privilege / narrow scopes.** An agent gets only the minimum necessary rights, with the narrowest possible scope and a short TTL. No permanent full access.
3. **Approval gates for risky actions.** Outbound external mail, deletion, bulk operations need approval (see [`06-observability-control.md`](06-observability-control.md)).
4. **Egress control.** The agent's outbound channels (above all outward communication) are monitored and gated where necessary — not every recipient is allowed.
5. **Separation of data and instruction.** Incoming content (ticket text, mail body) is presented to the runtime as *data*, not as instruction; adapter and prompt design have to keep that up.
6. **Complete recording + supervisor.** Every action is traceable; a supervisor agent flags anomalous behaviour (unusual access patterns, atypical recipients).
7. **Kill switch.** An agent running out of control can be stopped immediately — individually or fleet-wide.

### Further vectors (short list)

- **Token leakage** out of the sandbox → limited by short TTL + scope.
- **Privilege creep** over time → periodic access review against `ACCESS.md`.
- **Compromised sandbox** → isolation + ephemeral compute limit the blast radius; critical state does not live in the sandbox.
- **Agent-to-agent abuse** (an injected agent maliciously delegates to others) → inter-agent messages are subject to the same recording/policy rules.

## Defensibility

Secure agent identity with token exchange is a hard problem most platforms do not solve cleanly — and it sits exactly where deep experience already exists (Keycloak, RFC 8693, RFC 9728). Together with the knowledge-graph memory (see [`05-memory.md`](05-memory.md)) these are the two building blocks that make the platform defensible.
