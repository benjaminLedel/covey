// Package runtimes is the capacity layer: a runtime is an engine plus the
// credentials to run it, and an agent is assigned to one the way an employee is
// assigned to a cost centre (spec/18-runtimes-capacity.md).
//
// The split against internal/secrets is deliberate and load-bearing. The secret
// store is STORAGE — an encrypted value under a name, org-bound, sensitive or
// not. Which of several values an agent gets right now is POLICY, and policy
// needs things a storage layer has no business knowing: what a run consumed,
// that an LLM API rejected a token, which agent sits where. That is here.
package runtimes

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/google/uuid"
)

var ErrNotFound = errors.New("runtime not found")

// ErrExhausted: the runtime has credentials, but at this moment none is usable
// — every one is either parked or has used up its limit in the current window.
// Deliberately its own error: nothing is missing, it is only too early. The
// caller postpones the work rather than failing it.
var ErrExhausted = errors.New("no credential of this runtime is free")

// WrongEngine: the agent sits on a seat of another engine. Its own error rather
// than a generic one, because the fix is neither the token nor the engine but
// the ASSIGNMENT — and the message has to say which two things disagree, or the
// reader looks for the fault in the credential.
//
// It exists at all because the two can drift: an agent carries the name of its
// engine and, separately, the seat it works on. Whoever changes one without the
// other produces exactly this state.
type WrongEngine struct {
	Runtime string // the seat's display name
	Seat    string // the engine of the seat
	Agent   string // the engine of the agent
}

func (e *WrongEngine) Error() string {
	return fmt.Sprintf("the agent runs on engine %q but sits on the seat %q, which belongs to engine %q — "+
		"move it to a seat of %q", e.Agent, e.Runtime, e.Seat, e.Agent)
}

// Exhausted carries the moment the runtime frees up again — the earliest
// cooldown across its credentials. Zero means unknown.
type Exhausted struct {
	Runtime string
	Until   time.Time
	// Paused: every credential of the runtime was taken out of play by hand.
	// Still ErrExhausted — the wake is postponed, not failed — but the message
	// must not read like a rate limit, because nothing will lift it by waiting.
	Paused bool
}

func (e *Exhausted) Error() string {
	if e.Paused {
		return fmt.Sprintf("runtime %q: %v (every credential is paused)", e.Runtime, ErrExhausted)
	}
	if e.Until.IsZero() {
		return fmt.Sprintf("runtime %q: %v", e.Runtime, ErrExhausted)
	}
	return fmt.Sprintf("runtime %q: %v (free again at %s)",
		e.Runtime, ErrExhausted, e.Until.Format(time.RFC3339))
}

func (e *Exhausted) Is(target error) bool { return target == ErrExhausted }

// InvalidEnv: the seat's environment was refused. Its own type so the API can
// answer 400 with the sentence instead of a 500 — the reason is addressed to
// whoever typed the variable.
type InvalidEnv struct{ Reason string }

func (e *InvalidEnv) Error() string { return e.Reason }

// Limit caps what one credential may consume in a rolling window.
//
// Two units, because "consumption" means different things: on a metered
// credential it is money, and the figure is what was billed. On a subscription
// seat money is a list-price equivalent nobody pays, and the token count is the
// closer stand-in for the provider's own window. WindowSecs=0 means no limit.
type Limit struct {
	Amount     float64 `json:"amount"`
	Unit       string  `json:"unit"` // "usd" | "tokens"
	WindowSecs int     `json:"window_secs"`
}

func (l Limit) Active() bool { return l.WindowSecs > 0 && l.Amount > 0 }

// Runtime is a configured seat: an engine plus the capacity to run it.
type Runtime struct {
	ID          uuid.UUID `json:"id"`
	OrgID       uuid.UUID `json:"org_id"`
	Engine      string    `json:"engine"`
	DisplayName string    `json:"display_name"`
	Model       string    `json:"model"`
	// Env are the environment variables every sandbox started for an agent on
	// this seat carries: configuration, never credentials (env.go).
	Env map[string]string `json:"env"`
	// BaseURL, Models and EffortLevels are the seat's word on the endpoint
	// behind a gateway engine (endpoint.go). Empty = the engine's own.
	BaseURL      string       `json:"base_url"`
	Models       []string     `json:"models"`
	EffortLevels []string     `json:"effort_levels"`
	CreatedAt    time.Time    `json:"created_at"`
	UpdatedAt    time.Time    `json:"updated_at"`
	Credentials  []Credential `json:"credentials"`
}

// Credential is one unit of capacity. Ord is its place in the merit order.
type Credential struct {
	Ord            int        `json:"ord"`
	Kind           string     `json:"kind"` // daemon.CredAPIKey | daemon.CredSubscription
	SecretKey      string     `json:"secret_key"`
	SecretSlot     int        `json:"secret_slot"`
	Label          string     `json:"label"`
	CooldownUntil  *time.Time `json:"cooldown_until,omitempty"`
	CooldownReason string     `json:"cooldown_reason,omitempty"`
	// PausedAt is set while somebody has taken the credential out of play by
	// hand. Apart from the cooldown on purpose: that one is the platform's
	// measurement and ends by itself, this one is a decision and does not.
	PausedAt *time.Time `json:"paused_at,omitempty"`
	Limit    Limit      `json:"limit"`
}

func (c Credential) parked(now time.Time) bool {
	return c.CooldownUntil != nil && c.CooldownUntil.After(now)
}

// Binding records which agent sits on which credential.
type Binding struct {
	AgentID uuid.UUID `json:"agent_id"`
	Ord     int       `json:"ord"`
	HomeOrd *int      `json:"home_ord,omitempty"`
	Reason  string    `json:"reason"`
	BoundAt time.Time `json:"bound_at"`
}

// Why an agent came to sit where it sits.
const (
	ReasonInitial = "initial"
	ReasonLimit   = "limit"  // dodged: the previous credential was at its limit
	ReasonError   = "error"  // dodged: the target system rejected it
	ReasonPaused  = "paused" // dodged: somebody paused the previous credential by hand
	ReasonReturn  = "return" // returned to its home seat
)

// Picked is the credential chosen for one waking phase, ready to hand to the
// daemon: the value plus how the engine wants it delivered.
type Picked struct {
	RuntimeID uuid.UUID
	Ord       int
	Kind      string
	Label     string
	Value     string
	// Exactly one of these is set, from the engine's declaration: an
	// environment variable, or a file at this path in the agent home.
	EnvVar string
	Path   string
	// BaseURL and Models are the seat's endpoint and the ids served there, for
	// an engine that can be pointed at another instance. They are part of what
	// is PICKED because they belong to the credential: the token is valid at
	// this address. Empty = the engine's own.
	BaseURL string
	Models  []string
}

// UsageFunc reports what one credential consumed in a window. Injected rather
// than called, because consumption is booked in observability and this package
// must not depend on it — the dependency would run the wrong way round.
type UsageFunc func(ctx context.Context, runtimeID uuid.UUID, ord int, window time.Duration) (usd float64, tokens int64, err error)

// ReportedFunc gives the PROVIDER's own utilisation of a credential, where the
// engine can ask for it and the answer is recent. ok=false means: nothing
// known, fall back on what we booked ourselves.
type ReportedFunc func(runtimeID uuid.UUID, ord int) (percent float64, ok bool)

// Signals is what the capacity layer can learn about a credential from outside:
// what we booked against it, and what the provider says about it. Both are
// optional — with neither, only cooldowns apply.
type Signals struct {
	Usage    UsageFunc
	Reported ReportedFunc
}

// reportedFull: from this share of its window a credential counts as used up,
// regardless of any configured limit.
//
// This is not a policy cap but a FACT about capacity: a seat the provider
// reports at 98% will not carry a run of any length, and starting one costs a
// wake and a sandbox to arrive at the error we already knew about. The
// remaining two per cent are left as the margin in which a short run can still
// succeed — and if it does not, the hard signal parks the credential anyway.
const reportedFull = 98.0

// SecretReader is the storage half: read one exact value. Deliberately narrow —
// the capacity layer needs to read values and nothing else about secrets.
type SecretReader interface {
	Value(ctx context.Context, orgID uuid.UUID, key string, slot int) (string, error)
}
