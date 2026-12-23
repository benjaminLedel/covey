// Package push tells people's devices that an agent needs them or said
// something (#379): a question, an answer, a result, an error.
//
// Apple delivers to an app only for whoever holds the app's APNs key, and a
// third party running covey with the app from the store cannot hold it;
// Google the same for the app's Firebase project (#424). The key goes into
// the Firebase project, and Firebase Cloud Messaging carries both platforms
// (#431). So there are two senders behind one port: FCM, when this instance
// has a service account of the project, and Relay, which hands the
// notification to an instance that has — by default the public one. Which
// applies is an instance setting (Provider); any covey binary with an account
// can be that relay (the relay handler).
//
// What travels is small on purpose: who, what, a badge, and the agent to
// open. The first line of what was said only when the organisation turned
// the preview on.
package push

import (
	"context"
	"errors"
	"regexp"
	"strings"
)

// Message is one notification for one device.
type Message struct {
	Token string `json:"token"`
	// Platform: ios, macos or android; empty is ios, as an instance from
	// before Android relays it.
	Platform string `json:"platform,omitempty"`
	// Environment: production | development. FCM has no sandbox — it picks
	// Apple's environment itself — so what an instance sends is production;
	// the field stays for the relay's older callers.
	Environment string `json:"environment"`
	Title       string `json:"title"`
	Body        string `json:"body"`
	Badge       int    `json:"badge"`
	// AgentID is the thread a tap opens, and the thread notifications are
	// grouped under.
	AgentID string `json:"agent_id"`
	// ConversationID is the conversation the message was written in (#440).
	// A tap opens it where there is no agent's thread to open — a group, or
	// a direct conversation between two people — and it groups those.
	ConversationID string `json:"conversation_id,omitempty"`
	// Sound is a file in the app's bundle, "default", or empty for none
	// (#381).
	Sound string `json:"sound,omitempty"`
	// ID names the notification on the device, so that it can be taken back
	// (#930); Decision says that it waits for one, and reading the
	// conversation does not settle it.
	ID       string `json:"id,omitempty"`
	Decision bool   `json:"decision,omitempty"`
	// Withdraw makes this a silent message instead: the notifications to take
	// back, by ID, with the badge that is left (withdraw.go).
	Withdraw []string `json:"withdraw,omitempty"`
}

// Sounds are the families a device can choose, besides "system" and "none".
var Sounds = []string{"bot", "schar", "glas"}

// SoundFor is the file a notification of kind plays for a device that chose
// pref: covey-<family>-<kind>.caf from the app's bundle, the system's
// sound, or none.
func SoundFor(pref, kind string) string {
	switch pref {
	case "system":
		return "default"
	case "none":
		return ""
	}
	for _, f := range Sounds {
		if f == pref {
			return "covey-" + f + "-" + kind + ".caf"
		}
	}
	return "covey-bot-" + kind + ".caf"
}

var soundName = regexp.MustCompile(`^(default|covey-(bot|schar|glas)-(question|answer|result|error)\.caf)?$`)

// Limits a relay enforces, and a sender keeps to.
const (
	MaxTitle = 120
	MaxBody  = 400
	// MaxToken: Google gives no bound for an FCM token, which is about 160
	// characters today.
	MaxToken = 512
)

// Sender delivers one notification.
type Sender interface {
	Send(ctx context.Context, m Message) error
}

// ErrGone: the device no longer takes notifications — the app was removed,
// or the token was replaced. Its registration goes.
var ErrGone = errors.New("device token no longer valid")

// Clip keeps a text within n characters.
func Clip(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n-1]) + "…"
}

// Valid says whether a message fits what any sender accepts.
func (m Message) Valid() bool {
	return m.Token != "" && len(m.Token) <= MaxToken &&
		(m.Platform == "" || m.Platform == "ios" || m.Platform == "macos" || m.Platform == "android") &&
		(m.Environment == "production" || m.Environment == "development") &&
		(m.Title != "" || len(m.Withdraw) > 0) && validIDs(m.Withdraw) && (m.ID == "" || shownID.MatchString(m.ID)) &&
		len([]rune(m.Title)) <= MaxTitle && len([]rune(m.Body)) <= MaxBody &&
		m.Badge >= 0 && m.Badge < 100000 && len(m.AgentID) <= 64 && len(m.ConversationID) <= 64 && soundName.MatchString(m.Sound)
}

// FirstLine is the start of a text as a list shows it: one line, at most n
// characters, Markdown's emphasis and headings left out.
func FirstLine(text string, n int) string {
	text = strings.TrimSpace(text)
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(strings.TrimLeft(strings.TrimSpace(line), "#>*- "))
		if line == "" {
			continue
		}
		line = strings.NewReplacer("**", "", "__", "", "`", "").Replace(line)
		if r := []rune(line); len(r) > n {
			return strings.TrimSpace(string(r[:n-1])) + "…"
		}
		return line
	}
	return ""
}
