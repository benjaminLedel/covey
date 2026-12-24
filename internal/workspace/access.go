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

// Access is what the agents of one workspace reach a model with (#952). The
// operator picks one of three for the installation. Two of them stay on this
// side of the gateway; the subscription is handed to the sandbox, as in an
// organisation, and therefore exists only for the person it belongs to.
type Access struct {
	Kind string
	// Key is the API key, the subscription's token or the service's; the last
	// may be empty, for a model server that asks for none.
	Key string
	// Of AccessEndpoint.
	URL   string
	Model string
	Price daemon.ModelPrice
}

// subscribed: the workspace works on its owner's own subscription.
func (a Access) subscribed() bool { return a.Kind == settings.AccessSubscription }

func (a Access) foreign() bool { return a.Kind == settings.AccessEndpoint }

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
	if a.Kind, err = s.Settings.Get(ctx, settings.PersonalAccess); err != nil {
		return a, false, err
	}
	switch a.Kind {
	case settings.AccessAnthropic:
		a.Key, err = s.Settings.GetSecret(ctx, settings.PersonalAPIKey)
		return a, err == nil && a.Key != "", err

	case settings.AccessSubscription:
		owner, err := s.Settings.SecretOwner(ctx, settings.PersonalSubscription)
		if err != nil || owner == uuid.Nil {
			return a, false, err
		}
		var account uuid.UUID
		err = s.Pool.QueryRow(ctx, `SELECT personal_account_id FROM organizations
			WHERE id=$1 AND personal_account_id IS NOT NULL`, orgID).Scan(&account)
		if errors.Is(err, pgx.ErrNoRows) {
			return a, false, nil
		}
		if err != nil || account != owner {
			return a, false, err
		}
		a.Key, err = s.Settings.GetSecret(ctx, settings.PersonalSubscription)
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
// wrong list. A run on a subscription does not pass the gateway, so it is
// booked against the limit here, at list price.
func (s *Store) RunCost(ctx context.Context, orgID, agentID uuid.UUID, u Usage) (float64, error) {
	personal, err := s.Of(ctx, orgID)
	if err != nil || !personal {
		return u.USD, err
	}
	a, ok, err := s.Access(ctx, orgID)
	switch {
	case err != nil || !ok:
		return u.USD, err
	case a.foreign():
		return a.Price.Cost(u.Input, u.Output, u.CacheRead, u.CacheCreation), nil
	case a.subscribed():
		return u.USD, s.Book(ctx, orgID, agentID, u)
	}
	return u.USD, nil
}
