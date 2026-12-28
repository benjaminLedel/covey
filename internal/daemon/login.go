package daemon

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"github.com/google/uuid"

	"covey/internal/secrets"
)

/* browser/login (#961): covey signs the agent in on the page it has open, as
   the autofill of a password manager does. The agent names neither a value nor
   a key nor a site. The site is read off the browser, the control plane hands
   out the login stored for exactly that one, and the plugin fills it in, sends
   it and leaves no password on the page behind, all within one action: the
   agent never has the browser while it stands there. */

// LoginBrowser is a browser plugin that can sign in. Asserted like
// LiveBrowser; basic types only, for the same reason.
type LoginBrowser interface {
	// Login fills in the sign-in form of the open page. lookup is asked for the
	// login of the site the browser is on, code for a one-time code when the
	// page wants one. An error of lookup is returned as it is.
	Login(ctx context.Context,
		lookup func(ctx context.Context, site string) (user, password string, err error),
		code func(ctx context.Context) (string, error)) (map[string]any, error)
}

// RequestLogin asks for the login of the site the browser is on. Code asks
// for the one-time code alone.
type RequestLogin struct {
	RequestID string `json:"request_id"`
	TaskID    string `json:"task_id,omitempty"`
	Site      string `json:"site"`
	Code      bool   `json:"code,omitempty"`
	// New asks for the login of an account that is being opened (#993); Name is
	// what the form has as its name so far.
	New  bool   `json:"new,omitempty"`
	Name string `json:"name,omitempty"`
}

// InjectLogin is the answer. Without a login for the site Missing is set.
//
// #nosec G101 — a message payload struct, not a hardcoded secret.
type InjectLogin struct {
	RequestID string `json:"request_id"`
	Granted   bool   `json:"granted"`
	Missing   bool   `json:"missing,omitempty"`
	Reason    string `json:"reason,omitempty"`
	Site      string `json:"site,omitempty"`
	Username  string `json:"username,omitempty"`
	Password  string `json:"password,omitempty"`
	Code      string `json:"code,omitempty"`
	// New: made up for the account that is being opened.
	New bool `json:"new,omitempty"`
}

// Never print a login: a stray %v must not reach a log.
func (l InjectLogin) String() string {
	return fmt.Sprintf("login for %s (granted=%t)", l.Site, l.Granted)
}

type missingLogin struct{ site string }

func (m missingLogin) Error() string { return "no login is stored for " + m.site }

// login asks the control plane; nothing is kept here.
func (c *Client) login(ctx context.Context, req RequestLogin) (InjectLogin, error) {
	req.RequestID = uuid.NewString()
	reqCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	msg, err := c.request(reqCtx, TypeRequestLogin, req.RequestID, req)
	if err != nil {
		return InjectLogin{}, err
	}
	l, err := DecodePayload[InjectLogin](msg)
	switch {
	case err != nil:
		return InjectLogin{}, err
	case l.Missing:
		return InjectLogin{}, missingLogin{l.Site}
	case !l.Granted:
		return InjectLogin{}, errors.New(l.Reason)
	}
	return l, nil
}

// signIn carries out browser/login. params holds at most "refused": the site
// did not take what was stored, so a new login is asked for.
func (p *actionProxy) signIn(ctx context.Context, params json.RawMessage) (any, map[string]string, error) {
	var in struct {
		Refused bool `json:"refused"`
	}
	if len(params) > 0 {
		if err := json.Unmarshal(params, &in); err != nil {
			return nil, nil, fmt.Errorf("params: %w", err)
		}
	}
	live, _ := LiveBrowserSource()
	b, ok := live.(LoginBrowser)
	if !ok {
		return nil, nil, errors.New("this sandbox's browser cannot sign in; ask a person to your browser instead")
	}
	// The same gate as every other action of the browser.
	if _, err := p.client.credential(ctx, "browser", p.taskID); err != nil {
		return nil, nil, err
	}
	from := ""
	if s, ok := live.(SessionBrowser); ok {
		from, _ = s.SessionSite(ctx)
	}
	fetch := p.fetchLogin
	var site string
	hidden := map[string]string{}
	out, err := b.Login(ctx, func(ctx context.Context, at string) (string, string, error) {
		l, err := fetch(ctx, RequestLogin{TaskID: p.taskID, Site: at})
		if err != nil {
			return "", "", err
		}
		if site = l.Site; in.Refused {
			return "", "", missingLogin{site}
		}
		hidden[l.Password] = "login"
		return l.Username, l.Password, nil
	}, func(ctx context.Context) (string, error) {
		l, err := fetch(ctx, RequestLogin{TaskID: p.taskID, Site: site, Code: true})
		if err != nil {
			return "", err
		}
		hidden[l.Code] = "login"
		return l.Code, nil
	})
	var none missingLogin
	if errors.As(err, &none) {
		return map[string]any{
			"signed_in": false, "site": none.site, "correlation_key": secrets.LoginWait + none.site,
			"hint": "No usable login is stored for " + none.site + ". Ask for one: end your answer with COVEY_STATUS blocked, exactly this " +
				"correlation_key, and a question that says in a sentence what you need the login for. The person enters it in a form " +
				"you do not see. Then call browser/login again. Never ask for a password in the chat.",
		}, nil, nil
	}
	delete(hidden, "")
	if through, _ := out["form_gone"].(bool); err == nil && through {
		p.client.signedIn(ctx, from)
	}
	return out, hidden, err
}

// SignUpBrowser is a browser plugin that can open an account.
type SignUpBrowser interface {
	// SignUp fills in the name and the new password of the registration form
	// that is open and sends it. create is asked for both, with the site and
	// what stands in the form as the name; its error is returned as it is.
	SignUp(ctx context.Context,
		create func(ctx context.Context, site, name string) (user, password string, err error)) (out map[string]any, sent bool, err error)
}

// signUp carries out browser/sign_up (#993): the password of the new account
// is made up and kept by the control plane, for the site the browser is on.
func (p *actionProxy) signUp(ctx context.Context) (any, map[string]string, error) {
	live, _ := LiveBrowserSource()
	b, ok := live.(SignUpBrowser)
	if !ok {
		return nil, nil, errors.New("this sandbox's browser cannot open an account; ask a person to your browser instead")
	}
	if _, err := p.client.credential(ctx, "browser", p.taskID); err != nil {
		return nil, nil, err
	}
	from := ""
	if s, ok := live.(SessionBrowser); ok {
		from, _ = s.SessionSite(ctx)
	}
	hidden := map[string]string{}
	out, _, err := b.SignUp(ctx, func(ctx context.Context, site, name string) (string, string, error) {
		l, err := p.fetchLogin(ctx, RequestLogin{TaskID: p.taskID, Site: site, New: true, Name: name})
		switch {
		case err != nil:
			return "", "", err
		case !l.New:
			return "", "", errors.New("no account can be opened here")
		}
		hidden[l.Password] = "login"
		return l.Username, l.Password, nil
	})
	if through, _ := out["form_gone"].(bool); err == nil && through {
		p.client.signedIn(ctx, from)
	}
	return out, hidden, err
}
