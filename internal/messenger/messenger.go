// Package messenger lets people write with their agents from a messenger they
// already use (#987).
//
// A Channel carries bytes and knows nothing of covey; the Service knows who a
// chat belongs to and what was delivered into it; the Host is covey itself,
// which takes a message through the same door as the interface. So the triage,
// the guard rails and the approvals see no difference, and a second messenger
// is a second Channel and nothing else.
package messenger

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"
)

// Channels are the messengers covey speaks, by the name they are stored under.
var Channels = []string{Telegram}

var (
	// ErrBlocked: the person no longer takes messages from the bot.
	ErrBlocked = errors.New("messenger: the person has blocked the bot")
	// ErrRefused: the messenger does not take this message, now or later.
	ErrRefused = errors.New("messenger: not accepted")
	// ErrUnauthorised: the bot's key is not valid.
	ErrUnauthorised = errors.New("messenger: the key is not accepted")
	// ErrTooLarge: a file is larger than covey takes.
	ErrTooLarge = errors.New("messenger: file too large")
	// ErrNotOffered: the channel is not set up, or nothing here may use it.
	ErrNotOffered = errors.New("messenger: not offered")
)

// Wait is an error that says when to try again.
type Wait struct{ For time.Duration }

func (w Wait) Error() string { return "messenger: try again in " + w.For.String() }

// Channel is one messenger.
type Channel interface {
	Name() string
	// Address is where a person begins, with their code in it.
	Address(ctx context.Context, code string) (string, error)
	// Send delivers one text with its buttons and answers the ID of the
	// message that carries them.
	Send(ctx context.Context, chat string, m Out) (id string, err error)
	// Settle rewrites a delivered message without its buttons.
	Settle(ctx context.Context, chat, id string, m Out) error
	SendFile(ctx context.Context, chat string, f File) error
	Typing(ctx context.Context, chat string) error
	// Fetch loads a file a person sent, at most max bytes.
	Fetch(ctx context.Context, ref string, max int64) ([]byte, error)
	// Pressed ends a button's waiting, with a word shown for a moment.
	Pressed(ctx context.Context, press, text string) error
}

// Out is a text on its way out, written in the markdown agents write.
type Out struct {
	// Head stands above the text: who says it.
	Head string
	Text string
	// Foot stands below: what became of it.
	Foot    string
	Buttons []Button
}

// Button either comes back (Data) or opens an address.
type Button struct{ Label, Data, URL string }

// File is a file in either direction; Ref is the messenger's own name for one
// not yet fetched.
type File struct {
	Name, MIME, Ref string
	Size            int64
	Voice           bool
	Data            []byte
}

// In is what came from a person.
type In struct {
	Chat, ID, Name, Lang string
	Text                 string
	// ReplyTo is the message it answers, Press and Data the button.
	ReplyTo, Press, Data string
	Files                []File
	// Group joins messages the person sent as one.
	Group string
	// Shared: the chat has more than one person in it.
	Shared bool
}

// Seat is a login in one organisation.
type Seat struct {
	ID, OrgID   uuid.UUID
	Email, Role string
}

// Partner is an agent a login may write to through a channel.
type Partner struct {
	Seat  Seat
	Agent uuid.UUID
	Name  string
	Org   string
}

// Said is a person's message for the host.
type Said struct {
	Partner
	Channel, Lang, Zone, Text string
	// ReplyTo is the covey message it answers.
	ReplyTo *uuid.UUID
	Files   []File
}

// Host is covey as the messenger needs it.
type Host interface {
	// Partners are the agents the login may write to here, the nearest first.
	Partners(ctx context.Context, account uuid.UUID, channel string) ([]Partner, error)
	Say(ctx context.Context, s Said) error
	// Transcribe turns a voice note into text; empty where that is off.
	Transcribe(ctx context.Context, p Partner, f File, lang string) string
	// MayDecide says whether the seat decides an approval, Decide does it.
	MayDecide(ctx context.Context, seat Seat, approval uuid.UUID) bool
	Decide(ctx context.Context, seat Seat, approval uuid.UUID, approve bool) error
	// Address is the public address of this instance, empty without one.
	Address(ctx context.Context) string
}

// The refusals of Host.Say the person is told in their own language.
var (
	ErrStopped     = errors.New("messenger: the agent is stopped")
	ErrUnreachable = errors.New("messenger: the agent cannot be written to")
	ErrFiles       = errors.New("messenger: the files were not taken")
)
