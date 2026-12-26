package daemon

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/google/uuid"

	"covey/internal/details"
)

/* browser/fill_person (#962): the form that is open is filled in with the
   details of the person who gave the task, as a browser's autofill does. The
   agent says neither whose nor what; it learns which fields were filled in.
   Unlike a password the details stand on the page afterwards. */

// PersonBrowser is a browser plugin that can fill in personal details.
type PersonBrowser interface {
	// FillPerson finds the fields for personal details on the open page and
	// asks lookup for them, with the site the browser is on and the names
	// details.Fields has. An error of lookup is returned as it is.
	FillPerson(ctx context.Context,
		lookup func(ctx context.Context, site string, fields []string) (map[string]string, error)) (map[string]any, error)
}

// RequestDetails asks for the details a page wants.
type RequestDetails struct {
	RequestID string   `json:"request_id"`
	TaskID    string   `json:"task_id,omitempty"`
	Site      string   `json:"site"`
	Fields    []string `json:"fields"`
}

// InjectDetails is the answer. Ask is what the task has to wait for where the
// person has not agreed yet.
type InjectDetails struct {
	RequestID string            `json:"request_id"`
	Granted   bool              `json:"granted"`
	Ask       string            `json:"ask,omitempty"`
	Reason    string            `json:"reason,omitempty"`
	Values    map[string]string `json:"values,omitempty"`
}

// Never print somebody's details: a stray %v must not reach a log.
func (d InjectDetails) String() string {
	return fmt.Sprintf("%d details (granted=%t)", len(d.Values), d.Granted)
}

type askPerson struct{ wish details.Wish }

func (a askPerson) Error() string { return "the person has not agreed yet" }

func (c *Client) details(ctx context.Context, req RequestDetails) (map[string]string, error) {
	req.RequestID = uuid.NewString()
	reqCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	msg, err := c.request(reqCtx, TypeRequestDetails, req.RequestID, req)
	if err != nil {
		return nil, err
	}
	d, err := DecodePayload[InjectDetails](msg)
	if err != nil {
		return nil, err
	}
	if w, ok := details.ParseWish(d.Ask); ok && !d.Granted {
		return nil, askPerson{w}
	}
	if !d.Granted {
		return nil, errors.New(d.Reason)
	}
	return d.Values, nil
}

// fillPerson carries out browser/fill_person.
func (p *actionProxy) fillPerson(ctx context.Context) (any, error) {
	live, _ := LiveBrowserSource()
	b, ok := live.(PersonBrowser)
	if !ok {
		return nil, errors.New("this sandbox's browser cannot fill in personal details; ask the person for what the form needs")
	}
	// The same gate as every other action of the browser.
	if _, err := p.client.credential(ctx, "browser", p.taskID); err != nil {
		return nil, err
	}
	out, err := b.FillPerson(ctx, func(ctx context.Context, site string, fields []string) (map[string]string, error) {
		return p.fetchDetails(ctx, RequestDetails{TaskID: p.taskID, Site: site, Fields: fields})
	})
	var ask askPerson
	if errors.As(err, &ask) {
		return map[string]any{
			"filled": []string{}, "site": ask.wish.Site, "wanted": ask.wish.Fields,
			"correlation_key": details.Wait + ask.wish.String(),
			"hint": "The person has not agreed yet to have their details used here. End your answer with COVEY_STATUS blocked, exactly this " +
				"correlation_key, and a question that says in a sentence what the form is for. They see the site and the fields and enter " +
				"what is missing. Then call browser/fill_person again. Do not ask for the details in the chat.",
		}, nil
	}
	if err != nil {
		return nil, err
	}
	return out, nil
}
