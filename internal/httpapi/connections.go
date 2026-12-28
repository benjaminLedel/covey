package httpapi

import (
	"context"
	"errors"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/access"
	"covey/internal/connect"
	"covey/internal/identity"
)

/* A person's own Google and Microsoft accounts (#985). Everything here answers
   for the caller's own login. The provider sends people back to
   connectCallback, which knows nobody: it hands the answer on to the page or
   the app, and that one finishes the sign-in with its own session. So a
   sign-in only ever connects an account to the login that started it. */

const connectCallback = "/api/connect/callback"

type myConnections struct {
	// Offered are the providers that can be connected here.
	Offered      []string             `json:"offered"`
	Capabilities []string             `json:"capabilities"`
	Connections  []connect.Connection `json:"connections"`
	// Callback is the address the operator registers with the providers.
	Callback string `json:"callback,omitempty"`
}

func (s *Server) myConnections(ctx context.Context, account uuid.UUID) (myConnections, error) {
	out := myConnections{Offered: []string{}, Capabilities: connect.Capabilities, Connections: []connect.Connection{}}
	if s.Connect == nil {
		return out, nil
	}
	var err error
	if base := s.siteAddress(ctx); base != "" {
		out.Callback = base + connectCallback
		if out.Offered, err = s.Connect.Offered(ctx); err != nil {
			return out, err
		}
	}
	out.Connections, err = s.Connect.List(ctx, account)
	return out, err
}

func (s *Server) handleMyConnections(w http.ResponseWriter, r *http.Request) {
	out, err := s.myConnections(r.Context(), principalFrom(r).AccountID)
	if err != nil {
		mapErr(w, err)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, out)
}

// mayShareWith: one gives tasks to the agent, so one can share with it.
func (s *Server) mayShareWith(ctx context.Context, p identity.Principal, agent uuid.UUID) bool {
	a, err := s.Registry.Get(ctx, agent)
	if err != nil || a.OrgID != p.OrgID {
		return false
	}
	acc, _, err := s.accessStore().For(ctx, p.OrgID, p.ID, p.Role, agent)
	return err == nil && acc.Level >= access.Meta
}

// handleStartConnection — POST /api/v1/me/connections/{provider}
// {capabilities, agent_id?, app?} answers the address to sign in at.
func (s *Server) handleStartConnection(w http.ResponseWriter, r *http.Request) {
	ctx, p := r.Context(), principalFrom(r)
	var in struct {
		Capabilities []string   `json:"capabilities"`
		AgentID      *uuid.UUID `json:"agent_id"`
		App          bool       `json:"app"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	if s.Connect == nil {
		writeErr(w, http.StatusNotFound, connect.ErrNotOffered.Error())
		return
	}
	if len(in.Capabilities) == 0 || slices.ContainsFunc(in.Capabilities, func(c string) bool { return !slices.Contains(connect.Capabilities, c) }) {
		writeErr(w, http.StatusBadRequest, "choose what the agent may use")
		return
	}
	if in.AgentID != nil && !s.mayShareWith(ctx, p, *in.AgentID) {
		writeErr(w, http.StatusNotFound, "agent not found")
		return
	}
	base := s.siteAddress(ctx)
	if base == "" {
		writeErr(w, http.StatusServiceUnavailable, "no site address configured (COVEY_SITE_URL), and the provider only returns to a registered address")
		return
	}
	to, err := s.Connect.Start(ctx, p.AccountID, r.PathValue("provider"), in.Capabilities, in.AgentID, in.App, base+connectCallback)
	if errors.Is(err, connect.ErrNotOffered) {
		writeErr(w, http.StatusNotFound, err.Error())
		return
	}
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"url": to})
}

// handleConnectCallback — GET /api/connect/callback, from the provider.
func (s *Server) handleConnectCallback(w http.ResponseWriter, r *http.Request) {
	in, q := r.URL.Query(), url.Values{}
	for _, k := range []string{"state", "code", "error"} {
		if v := in.Get(k); v != "" && len(v) < 4096 {
			q.Set(k, v)
		}
	}
	to := "/connect?"
	if strings.HasPrefix(in.Get("state"), connect.AppState) {
		to = "covey://connect?"
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("Location", to+q.Encode())
	w.WriteHeader(http.StatusSeeOther)
}

// handleFinishConnection — POST /api/v1/me/connections/finish {state, code}.
func (s *Server) handleFinishConnection(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		State string `json:"state"`
		Code  string `json:"code"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	base := s.siteAddress(r.Context())
	if s.Connect == nil || base == "" {
		writeErr(w, http.StatusNotFound, connect.ErrNotOffered.Error())
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 45*time.Second)
	defer cancel()
	conn, agent, err := s.Connect.Finish(ctx, p.AccountID, in.State, in.Code, base+connectCallback)
	if err != nil {
		s.Log.Warn("an account was not connected", "account", p.AccountID, "err", err)
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	s.Log.Info("account connected", "account", p.AccountID, "provider", conn.Provider)
	// Signed in again: whoever waited for it goes on.
	for _, a := range conn.Agents {
		if err := s.Orch.Connected(ctx, p.AccountID, a.ID, conn.Provider, p.DisplayName); err != nil {
			s.Log.Error("a waiting task was not told about the account", "agent", a.ID, "err", err)
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"connection": conn, "agent_id": agent})
}

// handleShareConnection — PUT|DELETE /api/v1/me/connections/{provider}/agents/{agent}.
func (s *Server) handleShareConnection(w http.ResponseWriter, r *http.Request) {
	ctx, p, provider := r.Context(), principalFrom(r), r.PathValue("provider")
	agent, err := uuid.Parse(r.PathValue("agent"))
	if err != nil || s.Connect == nil {
		writeErr(w, http.StatusNotFound, "agent not found")
		return
	}
	if r.Method == http.MethodDelete {
		// Taking back needs nothing but the login: also for an agent of an
		// organisation one is not signed in to, or has left.
		if err := s.Connect.Forbid(ctx, p.AccountID, provider, agent); err != nil {
			mapErr(w, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
		return
	}
	if !s.mayShareWith(ctx, p, agent) {
		writeErr(w, http.StatusNotFound, "agent not found")
		return
	}
	if err := s.Connect.Allow(ctx, p.AccountID, provider, agent); err != nil {
		if errors.Is(err, connect.ErrNone) {
			writeErr(w, http.StatusNotFound, err.Error())
			return
		}
		mapErr(w, err)
		return
	}
	if err := s.Orch.Connected(ctx, p.AccountID, agent, provider, p.DisplayName); err != nil {
		mapErr(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// handleDisconnect — DELETE /api/v1/me/connections/{provider}. "ended" says
// whether the provider forgot the access as well.
func (s *Server) handleDisconnect(w http.ResponseWriter, r *http.Request) {
	if s.Connect == nil {
		writeErr(w, http.StatusNotFound, connect.ErrNone.Error())
		return
	}
	ended, err := s.Connect.Disconnect(r.Context(), principalFrom(r).AccountID, r.PathValue("provider"))
	if errors.Is(err, connect.ErrNone) {
		writeErr(w, http.StatusNotFound, err.Error())
		return
	}
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ended": ended})
}
