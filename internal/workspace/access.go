package workspace

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"strings"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"covey/internal/claudeapi"
	"covey/internal/daemon"
	"covey/internal/settings"
)

// Access is how the agents of one workspace reach a model (#952).
// Every shared credential stays on the control plane.
type Access struct {
	Route
	// Key is the API key, the subscription's token or the service's; the last
	// may be empty, for a model server that asks for none.
	Key string `json:"-"`
	// Of AccessEndpoint.
	URL   string
	Model string
}

// Route is the part of an access a waking phase keeps for routing and
// accounting. A change of settings must not change who books a run in flight.
// In particular, Route holds no credentials.
type Route struct {
	Kind  string
	Price daemon.ModelPrice
}

// DirectSubscription is the only access handed to a sandbox and accounted
// for at the end of a run. A shared subscription goes through the gateway.
func (r Route) DirectSubscription() bool { return r.Kind == settings.AccessSubscription }

// ViaGateway is false for an organisation's own access (the zero Route).
func (r Route) ViaGateway() bool { return r.Kind != "" && !r.DirectSubscription() }

func (a Access) usesOAuth() bool {
	return a.DirectSubscription() || a.Kind == settings.AccessSharedSubscription
}

func (r Route) foreign() bool { return r.Kind == settings.AccessEndpoint }

// upstream is where the gateway sends a call.
func (a Access) upstream(anthropic string) string {
	if a.foreign() {
		return a.URL
	}
	return anthropic
}

// objection says why a request cannot be let through.
func (a Access) objection(r allowed) string {
	if _, ok := priceOf(r.Model); !ok && !a.foreign() {
		return "the model " + r.Model + " is not available in a personal workspace"
	}
	return r.objection()
}

// body is the request as the service gets it. The engine asks for a model of
// the provider it was built for, in the main run and for its small calls;
// another service has the one the operator named.
func (a Access) body(raw []byte) ([]byte, error) {
	if !a.foreign() {
		return raw, nil
	}
	var req map[string]json.RawMessage
	if err := json.Unmarshal(raw, &req); err != nil {
		return nil, err
	}
	m, err := json.Marshal(a.Model)
	if err != nil {
		return nil, err
	}
	req["model"] = m
	var out bytes.Buffer
	enc := json.NewEncoder(&out)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(req); err != nil {
		return nil, err
	}
	return out.Bytes(), nil
}

// usage is what a call cost. Another service is counted at the price the
// operator entered, whatever name it answers under.
func (a Access) usage(model string, t tokens) Usage {
	if !a.foreign() {
		return t.usage(model)
	}
	return Usage{Model: a.Model, Input: t.Input, Output: t.Output, CacheRead: t.CacheRead, CacheCreation: t.CacheCreation,
		USD: a.Price.Cost(t.Input, t.Output, t.CacheRead, t.CacheCreation)}
}

// endpoint is the same for the control plane's own calls.
func (a Access) endpoint() *claudeapi.Endpoint {
	if !a.foreign() {
		return nil
	}
	return &claudeapi.Endpoint{URL: a.URL, Token: a.Key, Model: a.Model}
}

// Access reads the access that applies to a workspace; ok is false while there
// is none it may use.
func (s *Store) Access(ctx context.Context, orgID uuid.UUID) (a Access, ok bool, err error) {
	var account uuid.UUID
	err = s.Pool.QueryRow(ctx, `SELECT personal_account_id FROM organizations
		WHERE id=$1 AND personal_account_id IS NOT NULL`, orgID).Scan(&account)
	if errors.Is(err, pgx.ErrNoRows) {
		return a, false, nil
	}
	if err != nil {
		return a, false, err
	}
	return s.accessFor(ctx, account)
}

// accessFor is called with the personal account identified by the workspace
// lookup. The hot path already has it from the allowance query.
func (s *Store) accessFor(ctx context.Context, account uuid.UUID) (a Access, ok bool, err error) {
	if a.Kind, err = s.Settings.Get(ctx, settings.PersonalAccess); err != nil {
		return a, false, err
	}
	switch a.Kind {
	case settings.AccessAnthropic:
		a.Key, err = s.Settings.GetSecret(ctx, settings.PersonalAPIKey)
		return a, err == nil && a.Key != "", err

	case settings.AccessSharedSubscription:
		a.Key, err = s.Settings.GetSecret(ctx, settings.PersonalSharedSubscription)
		return a, err == nil && a.Key != "", err

	case settings.AccessSubscription:
		a.Key, err = s.Settings.GetSecretFor(ctx, settings.PersonalSubscription, account)
		return a, err == nil && a.Key != "", err

	case settings.AccessEndpoint:
		for key, to := range map[string]*string{settings.PersonalEndpointURL: &a.URL, settings.PersonalEndpointModel: &a.Model} {
			if *to, err = s.Settings.Get(ctx, key); err != nil {
				return a, false, err
			}
		}
		a.URL = strings.TrimSuffix(strings.TrimRight(a.URL, "/"), "/v1")
		if a.URL == "" || a.Model == "" {
			return a, false, nil
		}
		for key, to := range map[string]*float64{settings.PersonalEndpointPriceIn: &a.Price.Input, settings.PersonalEndpointPriceOut: &a.Price.Output} {
			v, err := s.Settings.Get(ctx, key)
			if err != nil || v == "" {
				return a, false, err
			}
			if *to, err = settings.ParseLimit(v); err != nil {
				return a, false, err
			}
		}
		// Read from the service's cache is still input, and nobody entered a
		// price of its own for it.
		a.Price.CacheRead, a.Price.CacheCreation = a.Price.Input, a.Price.Input
		a.Key, err = s.Settings.GetSecret(ctx, settings.PersonalEndpointToken)
		return a, err == nil, err
	}
	return a, false, nil
}

// RunCost is what a run's reported usage costs in dollars. The engine prices
// what it believes to have used; in a workspace on another service that is the
// wrong list. Only a direct subscription bypasses the gateway and needs
// booking here. A shared subscription has already been metered per call.
func (s *Store) RunCost(ctx context.Context, orgID, agentID uuid.UUID, route Route, u Usage) (float64, error) {
	switch {
	case route.foreign():
		return route.Price.Cost(u.Input, u.Output, u.CacheRead, u.CacheCreation), nil
	case route.DirectSubscription():
		return u.USD, s.Book(ctx, orgID, agentID, u)
	}
	return u.USD, nil
}
