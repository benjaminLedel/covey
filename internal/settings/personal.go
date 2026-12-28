package settings

import (
	"context"
	"fmt"
	"math"
	"net/mail"
	"net/url"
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
	// PersonalTotal is what all workspaces on PersonalLimit may use together in
	// a month (#1002). Empty: only the limit of each applies.
	PersonalTotal = "personal.total_limit_usd"
	// PersonalAPIKey is the model access all workspaces share. Sealed, and it
	// never leaves the control plane: the sandboxes go through the gateway
	// (internal/workspace).
	// #nosec G101 — the key the access is stored under, not the access.
	PersonalAPIKey = "personal.anthropic_api_key"

	// PersonalAccess says which of the accesses below the workspaces work on
	// (#952): AccessAnthropic, AccessSubscription or AccessEndpoint.
	PersonalAccess = "personal.access"
	// PersonalSubscription is a Claude subscription, for trying workspaces out.
	// It belongs to one person and works only in the workspace of whoever
	// stored it (SecretOwner).
	// #nosec G101 — the key the access is stored under, not the access.
	PersonalSubscription = "personal.claude_subscription"
	// Another service that speaks the Anthropic Messages API: its address, its
	// token, the one model that is asked, and what a million tokens cost.
	PersonalEndpointURL = "personal.endpoint_url"
	// #nosec G101 — the key the access is stored under, not the access.
	PersonalEndpointToken    = "personal.endpoint_token"
	PersonalEndpointModel    = "personal.endpoint_model"
	PersonalEndpointPriceIn  = "personal.endpoint_price_in"
	PersonalEndpointPriceOut = "personal.endpoint_price_out"
	// PersonalMailServer is the server the agents of the workspaces get their
	// mail addresses on (#984), key included, as one sealed document.
	PersonalMailServer = "personal.mail_server"
	// PersonalUpgradeContact is who a person's request for more is mailed to
	// (#1000). Empty: this installation offers no upgrade.
	PersonalUpgradeContact = "personal.upgrade_contact"
)

// The values of PersonalAccess.
const (
	AccessAnthropic    = "anthropic"
	AccessSubscription = "subscription"
	AccessEndpoint     = "endpoint"
)

// MaxPersonalLimit catches a slipped decimal point.
const MaxPersonalLimit = 100000

func init() {
	Defaults[PersonalWorkspaces] = On
	Defaults[PersonalLimit] = "0"
	Defaults[PersonalTotal] = ""
	Defaults[PersonalAPIKey] = ""
	Secrets[PersonalAPIKey] = true
	Defaults[PersonalAccess] = AccessAnthropic
	Defaults[PersonalUpgradeContact] = ""
	Defaults[PersonalEndpointURL] = ""
	Defaults[PersonalEndpointModel] = ""
	// Empty is "nobody has said", and then the service is not used: a limit in
	// dollars needs a price. "0" is an answer, for a model server of one's own.
	Defaults[PersonalEndpointPriceIn] = ""
	Defaults[PersonalEndpointPriceOut] = ""
	for _, k := range []string{PersonalSubscription, PersonalEndpointToken, PersonalMailServer} {
		Defaults[k] = ""
		Secrets[k] = true
	}
}

func validatePersonal(key, value string) error {
	switch key {
	case PersonalWorkspaces:
		if value != On && value != Off {
			return fmt.Errorf("%w: %s must be on or off", ErrInvalid, key)
		}
	case PersonalLimit, PersonalTotal:
		if key == PersonalTotal && value == "" {
			return nil
		}
		if _, err := ParseLimit(value); err != nil {
			return fmt.Errorf("%w: %s must be an amount in US dollars between 0 and %d", ErrInvalid, key, MaxPersonalLimit)
		}
	case PersonalAPIKey:
		// A subscription token is one person's, and the provider ties it to
		// them. An access that many people work on is an API key.
		if value != "" && !strings.HasPrefix(value, "sk-ant-api") {
			return fmt.Errorf("%w: %s must be an Anthropic API key (sk-ant-api…), a subscription token cannot be shared", ErrInvalid, key)
		}
	case PersonalSubscription:
		if value != "" && !strings.HasPrefix(value, "sk-ant-oat") {
			return fmt.Errorf("%w: %s must be the token of a Claude subscription (sk-ant-oat…, from `claude setup-token`)", ErrInvalid, key)
		}
	case PersonalAccess:
		switch value {
		case AccessAnthropic, AccessSubscription, AccessEndpoint:
		default:
			return fmt.Errorf("%w: %s must be one of anthropic|subscription|endpoint", ErrInvalid, key)
		}
	case PersonalUpgradeContact:
		if value == "" {
			return nil
		}
		if a, err := mail.ParseAddress(value); err != nil || a.Address != value {
			return fmt.Errorf("%w: %s must be an e-mail address such as ada@example.org", ErrInvalid, key)
		}
	case PersonalEndpointURL:
		if value == "" {
			return nil
		}
		u, err := url.Parse(value)
		if err != nil || (u.Scheme != "https" && u.Scheme != "http") || u.Host == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
			return fmt.Errorf("%w: %s must be an address such as https://models.example.org", ErrInvalid, key)
		}
	case PersonalEndpointPriceIn, PersonalEndpointPriceOut:
		if value == "" {
			return nil
		}
		if _, err := ParseLimit(value); err != nil {
			return fmt.Errorf("%w: %s must be an amount in US dollars per million tokens", ErrInvalid, key)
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
