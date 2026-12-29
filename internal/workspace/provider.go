package workspace

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/google/uuid"

	"covey/internal/llm"
)

// ErrExhausted: the workspace may not call a model now.
var ErrExhausted = errors.New(ExhaustedText)

// Provider is the model access of the control plane's own calls for a
// workspace: the triage of a message, the suggestions, a summary. The same
// access and the same limit as the agents', through the same books.
//
// llm.ErrNoCredential while nothing may be spent: then the features that need
// a model are not offered, as in an organisation without one.
func (s *Store) Provider(ctx context.Context, orgID uuid.UUID) (llm.Provider, error) {
	al, acc, err := s.AllowanceAndAccess(ctx, orgID)
	if err != nil {
		return nil, err
	}
	if !al.Open() {
		return nil, llm.ErrNoCredential
	}
	return llm.MeteredAnthropic(llm.Metered{Credential: acc.Key, Subscription: acc.usesOAuth(), Endpoint: acc.endpoint()}, func(ctx context.Context) (*llm.Meter, error) {
		// A provider can outlive a token rotation or a switch back to a
		// personal subscription. Never keep spending on the old access.
		if al, current, err := s.AllowanceAndAccess(ctx, orgID); err != nil {
			return nil, err
		} else if !al.Open() {
			return nil, ErrExhausted
		} else if current != acc {
			return nil, llm.ErrNoCredential
		}
		var m meter
		return &llm.Meter{
			Usage: func(model string, raw json.RawMessage) {
				var t tokens
				if json.Unmarshal(raw, &t) == nil {
					m.note(model, &t)
				}
			},
			Done: func() {
				if !m.seen {
					return
				}
				bg, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
				defer cancel()
				if err := s.Book(bg, orgID, uuid.Nil, acc.usage(m.model, m.tokens)); err != nil {
					s.Log.Error("a model call of a workspace could not be booked", "org", orgID, "err", err)
				}
			},
		}, nil
	}), nil
}

// Resolve is llm.Resolve for every organisation: the platform's access for a
// workspace, the organisation's own for all others.
func (s *Store) Resolve(ctx context.Context, orgID uuid.UUID, own func() (llm.Provider, error)) (llm.Provider, error) {
	personal, err := s.Of(ctx, orgID)
	if err != nil {
		return nil, err
	}
	if personal {
		return s.Provider(ctx, orgID)
	}
	return own()
}
