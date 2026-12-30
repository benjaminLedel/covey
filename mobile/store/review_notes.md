# Notes for App Review

What goes into App Store Connect → the version → **App Review Information** (sign-in information and notes), for the iOS and the macOS version alike. Replace the placeholders before pasting; nothing real is stored in this repository.

| Field | Value |
|---|---|
| Sign-in required | Yes |
| User name | `<demo email>` |
| Password | `<demo password>` |
| Contact | the person who submits, from their own App Store Connect account |

## Before submitting: the demo organisation

The reviewer signs in to a demo organisation on app.covey.work, not to a real one. Set it up once and keep it for later reviews:

1. Create an organisation on app.covey.work for review only, with a made-up name.
2. Create a seat with `<demo email>` / `<demo password>`, role *org_admin* or *member*, so that it may chat.
3. Switch on the team surface: **Administration → Organization**, tab **Profile**, card **Team surface**. Without it the app shows the notes only.
4. Hire at least one agent that answers in a conversation, and write to it once from the web interface, so the reviewer sees a conversation with an answer in it.
5. Start one group conversation with that agent and a second seat, with a few lines in it.
6. Create an API key for the demo seat under **Profile & Settings → API keys**, named `app-review`. It is the `<demo API key>` below. Revoke it after the review.
7. Check that the instance serves a speech model (`COVEY_SPEECH_MODEL` not `off`, see [the speech model](../../docs/en/operations/operations.md#speech-model)), so dictation works.

## Notes (paste into the "Notes" field)

```
covey is the companion app to a covey server: an open-source platform (AGPL-3.0,
github.com/benjaminLedel/covey) on which an organisation runs AI agents with a
role, a backlog and a workplace each. The app is where the people of that
organisation talk to the agents and to each other. An account can be created
in the app on app.covey.work and comes with a personal workspace. The app has
no purchases.

HOW TO SIGN IN
We prepared a demo organisation on app.covey.work for you. In the app, enter
   <demo email> / <demo password>
and tap "Sign in". "Continue with Apple" and "Continue with Google" open the
provider's page and create or find an account; such an account starts with an
empty personal workspace, so please use the demo account to see agents at work.

Should the sign-in fail: tap "Your own installation? Enter its address",
address app.covey.work, and use the API key <demo API key>.

DELETING AN ACCOUNT
Somebody who registered opens the settings in their personal workspace and
taps "Delete account". The demo account belongs to an organisation, whose
administrator removes its members.

AI
Agents answer with a language model the server is set up with; messages to an
agent are sent to it from the server. The app itself calls no AI service.

WHAT TO TRY
- Team: the agent's conversation and the group. Write to the agent; it answers
  within a minute or two, as a colleague would.
- Notes: the + button creates a note; the microphone dictates into it.
  Recognition runs on the device; the speech model (several hundred MB) is
  fetched from the server the first time.

PERMISSIONS
- Camera (iPhone, iPad): only to read the pairing QR code, and to take a
  profile photo when the person asks for one in the settings.
- Camera (Mac): only to take a profile photo when asked for in the settings.
- Microphone: dictating notes and recording meetings. Speech is recognised on
  the device; no audio is stored or sent.
- Photo library (iPhone, iPad): photos and videos the person picks, attached to
  a message for an agent or used as the profile photo.
- Local network (iPhone, iPad): an organisation may run covey on a machine in
  its local network; the app connects to it when pointed there.
- System audio (Mac): in a meeting the person records, the other side of a
  call is transcribed on the Mac; no audio is stored or sent.
- Notifications: an agent's question, answer or finished task. They carry the
  agent's name and what happened, not the text of the message.

The app connects to HTTPS addresses only and uses no encryption beyond the
operating system's HTTPS.
```

## What the permission strings say

The notes above follow the usage strings in the app's `Info.plist` files. When one of them changes, change the notes with it.

| Key | iOS (`mobile/ios/Runner/Info.plist`) | macOS (`mobile/macos/Runner/Info.plist`) |
|---|---|---|
| `NSCameraUsageDescription` | The camera reads the QR code covey shows to pair this app, and takes your profile photo when you ask for it. | The camera takes your profile photo, when you ask for it in the settings. |
| `NSMicrophoneUsageDescription` | The microphone is used to dictate notes and record meetings. Speech is recognised on this device with a model from your covey instance; no audio is stored or sent. | same |
| `NSPhotoLibraryUsageDescription` | Photos and videos you choose are attached to a message for an agent, or become your profile photo. | — |
| `NSLocalNetworkUsageDescription` | covey on a machine in your local network — used when you connect the app to it. | — |
| `NSAudioCaptureUsageDescription` | — | In a meeting you record, covey transcribes what the Mac plays — the other side of a call — on this Mac. No audio is stored or sent. |

## Questions App Review tends to ask

- **"The app requires an account we cannot create."** An account can be created in the app on app.covey.work; the demo organisation above has agents in it already.
- **Account deletion (guideline 5.1.1(v)).** Settings, in the personal workspace: "Delete account" deletes the account, the workspace and everything in it. A seat in an organisation is removed by that organisation's administrator.
- **Third-party sign-in (4.8).** Sign in with Apple is offered beside Google.
- **User-generated content (1.2).** Messages and notes are visible only to members of the same organisation, which administers its own seats: an administrator removes a seat in the web interface and revokes any key there. The flag beside every message of somebody else, agent or person, reports it to the administrators (from a personal workspace, to the operators of the instance), and *Block* in the menu of a conversation with a person keeps the two apart. Nothing is published outside the organisation.
- **Purchases.** None. The app sells nothing and links to no purchase.
- **Minimum functionality (4.2).** Signed out the app shows the sign-in and the registration; signed in it is the team's chat, the notes and the dictation described above.
