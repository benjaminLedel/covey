package httpapi

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/accounts"
	"covey/internal/mail"
	"covey/internal/signin"
)

// Signing in with Apple and Google (#1017): two browser navigations, and what
// a person has connected in their settings.

// signins lists the providers this request may use. An installation that
// narrows who may sign in, and how, offers none: a public provider would lead
// around that.
func (s *Server) signins(r *http.Request) []string {
	if s.Signin == nil || s.AuthMode.domain != "" || recoveryRequest(r) ||
		(s.SSO != nil && s.SSO.LoginPolicy != nil) || s.siteAddress(r.Context()) == "" {
		return []string{}
	}
	return s.Signin.Offered(r.Context())
}

func (s *Server) signinRedirect(r *http.Request, provider string) string {
	return s.siteAddress(r.Context()) + "/api/signin/" + provider + "/callback"
}

func (s *Server) signinCookie(provider, value string, maxAge int) *http.Cookie {
	c := &http.Cookie{Name: signin.FlowCookie, Value: value, Path: "/api/signin/",
		HttpOnly: true, Secure: s.CookieSecure, SameSite: http.SameSiteLaxMode, MaxAge: maxAge}
	// Apple answers with a POST from its own site, where Lax stays behind.
	// Browsers take None only together with Secure; Apple wants https anyway.
	if provider == signin.Apple && s.CookieSecure {
		c.SameSite = http.SameSiteNoneMode
	}
	return c
}

var signinReasons = []struct {
	err  error
	code string
}{
	{signin.ErrFlow, "expired"},
	{signin.ErrNotOffered, "signin_unavailable"},
	{signin.ErrProvider, "signin_provider"},
	{signin.ErrNoEmail, "signin_no_email"},
	{signin.ErrNoAccount, "signin_no_account"},
	{signin.ErrConnectFirst, "signin_connect_first"},
	{signin.ErrSSORequired, "signin_sso_required"},
	{signin.ErrTaken, "signin_taken"},
	{signin.ErrUnconfirmed, "signin_unconfirmed"},
}

// signinFail sends the browser to the page that can say why: the settings
// when a provider was being connected, the sign-in page otherwise.
func (s *Server) signinFail(w http.ResponseWriter, r *http.Request, connecting bool, err error) {
	code := "signin_failed"
	for _, k := range signinReasons {
		if errors.Is(err, k.err) {
			code = k.code
			break
		}
	}
	s.Log.Warn("sign-in through a provider failed", "reason", code, "err", err)
	to := "/?sso_error="
	if connecting {
		to = "/profile?signin_error="
	}
	http.Redirect(w, r, to+url.QueryEscape(code), http.StatusSeeOther)
}

// handleSigninStart — GET /api/signin/{provider}/start. A browser navigation.
func (s *Server) handleSigninStart(w http.ResponseWriter, r *http.Request) {
	provider := r.PathValue("provider")
	if !slices.Contains(s.signins(r), provider) {
		s.signinFail(w, r, false, signin.ErrNotOffered)
		return
	}
	to, cookie, err := s.Signin.Begin(r.Context(), provider, s.signinRedirect(r, provider),
		mail.Lang(r.URL.Query().Get("lang")), uuid.Nil)
	if err != nil {
		s.signinFail(w, r, false, err)
		return
	}
	http.SetCookie(w, s.signinCookie(provider, cookie, int(signin.FlowTTL.Seconds())))
	http.Redirect(w, r, to, http.StatusFound)
}

// handleSigninCallback — GET (Google) and POST (Apple) /api/signin/{provider}/callback.
func (s *Server) handleSigninCallback(w http.ResponseWriter, r *http.Request) {
	provider := r.PathValue("provider")
	if !slices.Contains(s.signins(r), provider) {
		s.signinFail(w, r, false, signin.ErrNotOffered)
		return
	}
	http.SetCookie(w, s.signinCookie(provider, "", -1))
	c, err := r.Cookie(signin.FlowCookie)
	if err != nil {
		s.signinFail(w, r, false, signin.ErrFlow)
		return
	}
	connecting := s.Signin.Connecting(c.Value)
	r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
	if err := r.ParseForm(); err != nil {
		s.signinFail(w, r, connecting, signin.ErrFlow)
		return
	}
	if e := r.Form.Get("error"); e != "" {
		// Somebody who changed their mind needs no error message.
		if e == "access_denied" || e == "user_cancelled_authorize" {
			to := "/"
			if connecting {
				to = "/profile"
			}
			http.Redirect(w, r, to, http.StatusSeeOther)
			return
		}
		s.signinFail(w, r, connecting, errors.Join(signin.ErrProvider, errors.New(e)))
		return
	}
	res, err := s.Signin.Finish(r.Context(), provider, c.Value, s.signinRedirect(r, provider),
		signin.Answer{State: r.Form.Get("state"), Code: r.Form.Get("code"), Name: appleName(r.Form.Get("user")),
			// A new account counts like a registration, a sign-in does not.
			MayRegister: func() bool { return s.signupLimiter.allow(s.clientIP(r), time.Now()) }})
	if err != nil {
		s.signinFail(w, r, connecting, err)
		return
	}
	if res.Connected {
		http.Redirect(w, r, "/profile", http.StatusSeeOther)
		return
	}
	s.Log.Info("sign-in through a provider", "provider", provider, "account", res.AccountID, "created", res.Created)
	s.startSession(w, r, accounts.Account{ID: res.AccountID})
	http.Redirect(w, r, "/", http.StatusSeeOther)
}

// appleName reads the name Apple passes through the browser, the first time only.
func appleName(user string) string {
	var u struct {
		Name struct {
			First string `json:"firstName"`
			Last  string `json:"lastName"`
		} `json:"name"`
	}
	if json.Unmarshal([]byte(user), &u) != nil {
		return ""
	}
	return strings.TrimSpace(u.Name.First + " " + u.Name.Last)
}

// handleMySignins — GET /api/v1/me/signins.
func (s *Server) handleMySignins(w http.ResponseWriter, r *http.Request) {
	out := map[string]any{"offered": s.signins(r), "connected": []signin.Connection{}, "password": true}
	if s.Signin != nil {
		id := principalFrom(r).AccountID
		list, err := s.Signin.List(r.Context(), id)
		if err != nil {
			mapErr(w, err)
			return
		}
		has, err := s.Signin.HasPassword(r.Context(), id)
		if err != nil {
			mapErr(w, err)
			return
		}
		out["connected"], out["password"] = list, has
	}
	writeJSON(w, http.StatusOK, out)
}

// handleConnectSignin — POST /api/v1/me/signins/{provider}: where to send the
// browser. Session only: a key must not open itself another way in.
func (s *Server) handleConnectSignin(w http.ResponseWriter, r *http.Request) {
	provider := r.PathValue("provider")
	if !slices.Contains(s.signins(r), provider) {
		writeErr(w, http.StatusNotFound, signin.ErrNotOffered.Error())
		return
	}
	p := principalFrom(r)
	if s.passwordRefused(r.Context(), p.Email) {
		writeSSORequired(w)
		return
	}
	to, cookie, err := s.Signin.Begin(r.Context(), provider, s.signinRedirect(r, provider), "", p.AccountID)
	if err != nil {
		s.Log.Warn("connecting a sign-in failed", "provider", provider, "err", err)
		writeErr(w, http.StatusBadGateway, "the provider cannot be reached or its configuration is not valid")
		return
	}
	http.SetCookie(w, s.signinCookie(provider, cookie, int(signin.FlowTTL.Seconds())))
	writeJSON(w, http.StatusOK, map[string]string{"url": to})
}

// handleDisconnectSignin — DELETE /api/v1/me/signins/{provider}.
func (s *Server) handleDisconnectSignin(w http.ResponseWriter, r *http.Request) {
	if s.Signin == nil {
		writeErr(w, http.StatusNotFound, signin.ErrNotConnected.Error())
		return
	}
	switch err := s.Signin.Disconnect(r.Context(), principalFrom(r).AccountID, r.PathValue("provider")); {
	case errors.Is(err, signin.ErrNotConnected):
		writeErr(w, http.StatusNotFound, err.Error())
	case errors.Is(err, signin.ErrLastWay):
		writeErr(w, http.StatusConflict, err.Error())
	case err != nil:
		mapErr(w, err)
	default:
		w.WriteHeader(http.StatusNoContent)
	}
}
