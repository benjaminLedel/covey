package settings

import (
	"context"
	"fmt"
	"math"
	"strconv"
	"strings"
)

// The personal workspaces (#948): an organisation of one's own for every
// account, run on the platform's model access.
const (
	// PersonalWorkspaces: on | off for the whole installation.
	PersonalWorkspaces = "personal.workspaces"
	// PersonalLimit is what one workspace may use in a month, in US dollars,
	// unless the person has a limit of their own. "0" until somebody decides:
	// an upgrade must not start spending.
	PersonalLimit = "personal.limit_usd"
	// PersonalAPIKey is the model access all workspaces share. Sealed, and it
	// never leaves the control plane: the sandboxes go through the gateway
	// (internal/workspace).
	// #nosec G101 — the key the access is stored under, not the access.
	PersonalAPIKey = "personal.anthropic_api_key"
)

// MaxPersonalLimit catches a slipped decimal point.
const MaxPersonalLimit = 100000

func init() {
	Defaults[PersonalWorkspaces] = On
	Defaults[PersonalLimit] = "0"
	Defaults[PersonalAPIKey] = ""
	Secrets[PersonalAPIKey] = true
}

func validatePersonal(key, value string) error {
	switch key {
	case PersonalWorkspaces:
		if value != On && value != Off {
			return fmt.Errorf("%w: %s must be on or off", ErrInvalid, key)
		}
	case PersonalLimit:
		if _, err := ParseLimit(value); err != nil {
			return fmt.Errorf("%w: %s must be an amount in US dollars between 0 and %d", ErrInvalid, key, MaxPersonalLimit)
		}
	case PersonalAPIKey:
		// A subscription token is one person's, and the provider ties it to
		// them. An access that many people work on is an API key.
		if value != "" && !strings.HasPrefix(strings.TrimSpace(value), "sk-ant-api") {
			return fmt.Errorf("%w: %s must be an Anthropic API key (sk-ant-api…), a subscription token cannot be shared", ErrInvalid, key)
		}
	}
	return nil
}

// ParseLimit reads a monthly limit.
func ParseLimit(v string) (float64, error) {
	f, err := strconv.ParseFloat(strings.TrimSpace(v), 64)
	if err != nil || math.IsNaN(f) || f < 0 || f > MaxPersonalLimit {
		return 0, ErrInvalid
	}
	return f, nil
}

// PersonalOn says whether accounts get and may use a workspace. An unreadable
// setting is off: it decides about spending.
func (s *Store) PersonalOn(ctx context.Context) bool {
	v, err := s.Get(ctx, PersonalWorkspaces)
	return err == nil && v == On
}
