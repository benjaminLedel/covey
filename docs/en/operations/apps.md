---
slug: apps
title: The covey app
description: 'The app for iPhone, Android, Mac and Windows: where the builds come from, pairing by QR code or covey:// link, notifications and limits per platform.'
faq:
  - q: Is the covey app in the App Store or on Google Play?
    a: 'Yes, in both: the apps dialog in the web interface leads to the App Store for iPhone and iPad and to Google Play for Android. The Mac and Windows apps are attached to every GitHub release.'
  - q: How does the app connect to my instance?
    a: 'By pairing: the web interface shows a QR code that works once and for five minutes, the app scans it and exchanges it for an API key named after the device. On a desktop the same code opens the app through a covey:// link. The instance has to be reachable over HTTPS.'
  - q: Why does the Windows app show no notifications?
    a: 'The Mac app shows them itself while it runs, with macOS''s own APIs; the Windows app has no counterpart yet, and no push service reaches a desktop. Phones get their notifications through Firebase Cloud Messaging.'
---

# The covey app

One Flutter app, built from [`mobile/`](../../../mobile/README.md), for the iPhone and iPad, Android, the Mac and Windows; a Linux build is scaffolded. It pairs with an instance, shows the agents and what waits for this person, carries a message to an agent and an answer back, and dictates on the device. It covers what the web interface covers, the administration included ([`spec/27-mobile-app.md`](../../../spec/27-mobile-app.md)); on a Mac it also shares folders with agents and lets them work on that computer.

**Status: a prototype.** It signs in with an API key that the pairing hands it; the device-bound badge the specification asks for does not exist yet.

The app is the same for every installation: on its first start it asks which covey to work with.

## Getting the app

In the web interface, the user menu has an entry **covey app**. It lists the four platforms, links the App Store, Google Play and the Mac and Windows downloads, and shows the pairing code below them. On an iPhone, an iPad or an Android phone a line above every page points to the app as well, until somebody closes it; on a Mac it appears once a release carries a signed app.

| Platform | Where it comes from |
|---|---|
| iPhone and iPad | [App Store](https://apps.apple.com/app/id6817223004). Every release uploads its build to App Store Connect and hands it to the project's internal testers; it reaches the store once it is submitted there and reviewed. iOS 16 or later. |
| Android | On [Google Play](https://play.google.com/store/apps/details?id=work.covey.covey_mobile); installations update themselves. With the project's upload key and a Google Play service account, every release signs the app and hands it to a track there: the repository variable `ANDROID_PLAY_TRACK` says which, the internal testers unless set. A build of your own comes from `mobile/` with Flutter. |
| Mac | `covey-app_<version>_macos.zip`, attached to the GitHub release. macOS 12 or later. It updates itself through Sparkle when the release carries an update feed. |
| Windows | `covey-app_<version>_windows.zip`, attached to the GitHub release. Unpack it anywhere and start `covey_mobile.exe`; there is no installer. |
| Linux | Scaffolded, no package. It lacks its `covey://` registration (a `.desktop` file). |

The download links in the apps dialog point at the release of **the instance's own version**, so app and server match; an instance built between two tags links the latest release, and one whose source is not on GitHub gets no link rather than a wrong one.

**Mac.** The app is signed and notarised when the release was built with the project's certificate. An unsigned build says so in the release notes, and Gatekeeper then refuses the first start: right-click `covey.app` → Open, or `xattr -dr com.apple.quarantine covey.app`.

**Mac App Store.** Each release also builds a second Mac app for the Mac App Store: in the App Sandbox, and therefore without dictate anywhere and the activity log, which reach into other apps; it does not update itself either, the store does that. With the project's store certificates the release uploads it to App Store Connect, under the same app record as the iPhone app; nothing is submitted for review, so it is not in the Mac App Store yet. The direct download above stays as it is.

**Windows.** The app is **not code-signed**, so SmartScreen stops it on the first start: *More info*, then *Run anyway*. It does not update itself; a new version is a new download. On every start it registers `covey://` for the current user (`HKEY_CURRENT_USER\Software\Classes\covey`, no administrator rights) and points it at its own executable — after the folder was moved, the copy started last wins. There is one window: a link or a second start hands over to the running one. To remove the registration, delete that key.

## Pairing

Where the instance offers it, one signs in in the app: with Apple, with Google, or with an e-mail address and password. The app can also be paired from a signed-in browser:

1. In the web interface, open the user menu → **covey app** → *Pair with this covey*, or **Profile & Settings** → *Mobile app* → **Pair the mobile app**.
2. A QR code appears. It works **once and for five minutes**; the page counts down and notices when the app has used it.
3. In the app, tap **Scan QR code** and point the camera at it.

The app exchanges the code for an **API key named after the device** and keeps it in the Keychain (Apple) or the Keystore (Android). The key appears among the person's API keys under **Profile & Settings**, where it can be revoked like any other ([API keys](api-keys.md)). It carries the rights of that person's seat and nothing more.

What the QR code carries is an ordinary link to the instance, `https://<host>/pair?code=…`. On an instance whose host the app claims (app.covey.work, or an installation that ships the app under its own host, see [app links](operations.md#app-links)), the phone's camera opens the app with it directly. Everywhere else the link opens the `/pair` page, which hands the code on to the app through `covey://`.

**On a desktop** there is no camera to scan with. The pairing card has a button **Open in the app**, a `covey://pair?instance=…&code=…` link that the Mac or Windows app takes.

**HTTPS only.** The app connects to HTTPS addresses only, and the pairing page warns when it is not served over HTTPS. The one exception is a debug build against `http://localhost:8494` (`http://10.0.2.2:8494` from the Android emulator).

Without a camera or a browser at hand, the app also takes the address and an API key typed in by hand.

## Decisions

What waits for a person's decision is decided in the app, with the same routes and the same checks as in the web interface (#622):

- **In the conversation with an agent**, its open approvals (a guard rail stopped an action, spec/06) and the open points of its reviews (spec/21) stand as cards above the input. An approval shows the action with exactly the parameters that get approved, with **Approve** and **Deny**; where the parameters hold one passage of prose, **Correct the text** lets the person rewrite it and approve that version. An open point has **Accept** (or **Done**), **Reject** and an optional note.
- **A configuration proposal** drafted from the chat (#491) is a card in the conversation it came from: what changes and why, a line when it widens access, and **Accept** and **Decline** for whoever may decide. Everybody else reads who decides. When the configuration changed since the draft, the card says it has to be rewritten or discarded. The diff itself stays in the web interface.
- **A workflow's approval step** (#564) that names the person stands under **Waiting for you** on **Team**, with one button per option.

Which buttons a card offers follows the seat's role and the flags the instance sends — `org_admin`, `agent_owner` and `security` decide approvals and open points, only `org_admin` and `security` accept what touches `ACCESS.md` or `EGRESS.md`, `controlling` sees the approvals only. The instance checks again; when it refuses with 403, the card says so and offers nothing more.

## Notifications

When an agent asks a question, replies in a conversation, or finishes or fails a task that came from a message, the people involved are notified — whoever wrote to that agent in the last two weeks, the person the task came from, and, for a question, the agent's human supervisor. What somebody has already read is not announced.

A decision that waits is announced to the people who may take it: an approval or an open point to the agent's owner, when their role may decide, and to the organisation's admins (and to `security` where an open point touches access); a configuration proposal also to them, besides the conversation it was drafted in; a workflow's approval step to the person it names. Each has its own words ("Bea waits for an approval", "Release waits for a decision") and the question's sound.

| Platform | How |
|---|---|
| iPhone and iPad | Firebase Cloud Messaging, which passes the notification on to Apple |
| Android | Firebase Cloud Messaging |
| Mac | The app shows them itself while it runs, from what is unread; nothing goes through a push service |
| Windows, Linux | None |

How the instance reaches Firebase — **directly** with a service account of its own, **through a relay** (by default `https://app.covey.work`, which holds the service account of the project's app builds), or **off** — is set by an installation administrator under **Administration → Platform**, tab **Push**. The [operations guide](operations.md#push-notifications) has the details, the environment variables and the settings keys.

**What leaves the instance.** A notification carries the device's token, the agent's name and what it did ("Bea has a question", in the device's language), the unread count, the agent's id so that a tap opens its thread, and the chosen sound. Nothing of what was said is in it. An organisation can switch on a preview under **Administration → Settings**, tab **Profile**, card **Push notifications**; then the first line of what was said goes along too. Either way the notification passes through Google and, for an iPhone, Apple — and through the relay, where one is used.

A notification opens the thread with the agent it is about. The app offers covey's own notification sounds, the system's sound, or none.

## Reporting and blocking

The small flag beside a message reports it, whether an agent or a person wrote it. Pick a reason, add a note if you like, and send. In the web interface the flag appears when the pointer is over the message.

- In an organisation the report goes to its administrators. They get a notification by e-mail, where mail is set up, and find it under *Administration → Activity log → Reports*, with the message as it stood.
- In a personal workspace it goes to the operators of the covey instance. They see the reported message and nothing else of your workspace.

A person can also be blocked, while reporting or from the menu of the conversation with them. The two of you can then no longer write to each other directly, their messages in shared groups are hidden from you, and you get no notifications for them. *Unblock* in the same place takes it back.

## The administration

The app has five places: **Team** (live, as a list, as the org chart), **Conversations**, **Tasks** (with the workflows), **Knowledge** (the agents' pages, your notes, the skills) and **Administration** — rules, tools, company, technology and the installation. The same seats see the same pages as in the web interface; the rarer ones of the administration appear with the level of detail set to **Technical**.

A few things begin in the browser, because the instance asks for a browser session there: changing one's own password, creating API keys, pairing another device, deleting the account, requiring single sign-on, and connecting GitHub or Teams for oneself. The app says so in that place.

## Folders and agents on your own computer

In the Mac app, an agent's **Files** tab offers two ways to share a folder, for whoever is responsible for the agent. The folder is shared as soon as it is chosen, to read and write; the lock beside it makes it read-only. The agent finds it as `~/shared/<name>`:

- **Share a folder.** The agent works on this Mac from then on. The folder is not copied to covey; what the agent reads goes to its language model as always. It works while the covey app is open; messages wait in between. Docker is not needed: without it the agent runs in the sandbox of macOS and sees its own directory and the shared folders, nothing else of the Mac. In Docker, where it is running, it has more tools, a browser for example.
- **Sync with covey.** The app keeps a copy in the agent's home in step, at most 20,000 files and 10 GB, 64 MB per file. The agent works with it whether the Mac is on or not. A file changed on both sides is kept twice, and what the agent deletes goes to the Mac's trash.

An administrator can switch the first way off: **Administration → Settings**, tab **Profile**, **Personal computers**. A reason to do so: the owner of a computer can read everything an agent holds there, its credentials while it works included.

The agent's profile says whose computer it works on and moves it back to the cloud, in the app and in the web interface. How much memory and how many cores an agent may take of the Mac is set in the app's settings, on the technical level. The Mac App Store build cannot do any of this, and the Windows app does not yet.

## Calling an agent (trial)

**Not in the released apps.** Calling is left out until it is good enough. To try it, build the Mac app from `mobile/` with `--dart-define=COVEY_CALLS=true`; this section describes that build.

On the Mac, the thread with an agent has a **Call** button (⌘⇧C). The call fills the window with the agent's face, which listens, thinks and speaks; the person talks, and the agent answers aloud. It is a trial: the Mac only, switched under **Settings → Calls (trial)**, on by default, for this device alone.

The audio stays on the Mac. Silero's voice detector cuts a turn at a pause of about 1 s (set in the call settings), the speech model recognises it, and only the text goes into the conversation — as an ordinary message, marked as said in a call (`meta.via = "call"`), so the chat's own path answers it and the conversation records it like any other. The reply is spoken by the organisation's voice provider ([Operations](operations.md#voice-provider)) in the spoken voice of the agent's covey voice, streamed as it is synthesised; without a provider, or while it cannot be reached, the Mac's own speech synthesis speaks it, in the language it is written in, with a voice chosen per agent from the voices installed for that language, and the call says so; a long reply is cut to its first sentences and the rest stays in the chat. An answer to something said in the call carries a spoken form beside the written one (#502) — a few short sentences without ids or links — and the call speaks that, adding that the details are in the chat when it left some out. A task opened in the call is acknowledged aloud, and its result is spoken when it arrives while the call is still open. Speaking while the agent speaks stops it; **Mute** stops listening, **Hang up** (or Esc) ends the call, and nothing listens once it is closed.

A call works without headphones (#507). The microphone runs on the same audio engine that plays the agent's voice, with Apple's voice processing on: echo cancellation takes the agent's voice, the typing while it thinks and the call's sounds out of the microphone before the voice detector hears them, noise suppression and automatic gain clean up the rest. With it, speaking over the agent stops it after about 0.1 s instead of the tuned barge-in time — except for the first 3 s after voice processing started, while the canceller settles, when the tuned time holds (#511). While the agent's voice, the typing or the greeting plays, a moment of the microphone counts as the person only when it is at least 6 dB louder than what plays at that moment (the voice provider's audio, whose level the call knows): what of the agent's voice gets past the canceller is quieter than that. The check that drops a turn repeating what the agent just said stays as a second line. Other audio on the Mac is ducked as little as macOS allows (macOS 14 and later). While the call is open the Mac shows the microphone as in use, muted too — **Mute** stops listening, **Hang up** releases the microphone a second later.

What is not cancelled: the Mac's own speech synthesis, used when no voice provider speaks, plays outside that engine — then the tuned barge-in time holds as before. If voice processing cannot be turned on, or the call's engine does not start, the call falls back to the plain microphone and behaves as with headphones off before: short bursts do not interrupt, echoes are dropped by their text. The diagnostics log says per call which it is — a line `microphone: voice processing, echo cancellation yes|no, input "<device>" 48000 Hz → 16000 Hz, output "<device>" …` — and logs a device change mid-call. When the agent still hears itself, or what reaches it is noisy or clipped — turns recognised wrong, first words missing, a pumping background: look at that line first; check that input and output are the devices meant (a Bluetooth headset switches both, and AirPods drop to their low-quality call mode while their microphone is in use); an external microphone far from the speakers, or an external speaker the Mac cannot hear as its own output, cancels worse than the built-in pair; a loud external amplifier or a speaker volume near the top can overdrive the cancellation. Better Mac voices, for when no provider speaks, are installed in System Settings → Accessibility → Spoken Content.

## What works where

The app is one code base, but several features are built on macOS APIs and exist only there:

| | iPhone / iPad | Android | Mac | Windows |
|---|---|---|---|---|
| Pairing | QR code | QR code | `covey://` link | `covey://` link |
| Notifications | push | push | while the app runs | — |
| Deciding approvals, open points, proposals and workflow steps | yes | yes | yes | yes |
| Dictation inside the app | yes | yes | yes | yes |
| Dictate anywhere (global shortcut) | — | — | yes | — |
| Activity log | — | — | yes | — |
| Sharing folders, agents on this computer | — | — | yes | — |
| The computer's own audio beside the microphone in a note | — | — | yes | — |
| Transcribing an audio file into a note | yes | yes | yes | — |
| Updating itself | App Store | Google Play | Sparkle | — |

Dictation is recognised on the device with sherpa-onnx; the speech model comes from the instance the first time somebody dictates ([speech model](operations.md#speech-model)).

**Transcribing an audio file.** The + in Notes offers *Transcribe audio file*: a recording made elsewhere — a voice memo, a call recorded on another device, an interview — is picked, decoded on the device by the system's own decoder (AVFoundation on the iPhone, iPad and Mac, MediaCodec on Android), and run through the same recognition and speaker separation as a recorded meeting. The result is a meeting note titled after the file, with the voices as speakers, and can be summarised where the instance offers it. The screen shows how far into the file recognition has come and can cancel; a long file is read in blocks while recognition catches up, so memory stays the same for an hour as for a minute. Which formats work is the system's matter — m4a/AAC, mp3, wav and flac on all of them, caf and aiff on Apple's, ogg and opus on Android; a file the system cannot read is refused with a message. The audio is neither uploaded nor kept: on the Mac the file is read where it lies (the sandboxed Mac App Store build through the read access the open panel grants), and on the iPhone, iPad and Android the copy the file picker makes is deleted once the transcript is written or the run is cancelled. Windows has no decoder for it yet.

## Further reading

- [`mobile/README.md`](../../../mobile/README.md) — building and working on the app, the desktop builds, the Firebase configuration
- [`spec/27-mobile-app.md`](../../../spec/27-mobile-app.md) — what the app covers and what it must never do
- [Operations](operations.md#push-notifications) — push, app links, the speech model
