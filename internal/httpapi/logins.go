package httpapi

import (
	"errors"
	"net/http"
	"slices"
	"strings"
	"time"

	"covey/internal/access"
	"covey/internal/identity"
	"covey/internal/orchestrator"
	"covey/internal/secrets"
)

/* The logins of an agent (#961): name and password for a site, which covey
   fills into the agent's browser there and nowhere else. They are entered,
   replaced and removed; no route gives a password back. */

func loginRule() accessRule {
	return levelOr(access.Own, []string{identity.RoleOrgAdmin, identity.RoleSecurity}, access.Meta)
}

type loginAnswer struct {
	Site     string `json:"site"`
	Username string `json:"username"`
	// Code: one-time codes are made as well.
	Code bool `json:"code"`
	// Own: the agent opened the account itself (#993).
	Own       bool      `json:"own,omitempty"`
	UpdatedAt time.Time `json:"updated_at"`
}

func (s *Server) handleListLogins(w http.ResponseWriter, r *http.Request) {
	agent := agentFrom(r)
	previews, err := s.Secrets.AgentPreviews(r.Context(), agent.OrgID, agent.ID)
	if err != nil {
		mapErr(w, err)
		return
	}
	out := []loginAnswer{}
	for _, p := range previews {
		if !secrets.IsLogin(p.Key) {
			continue
		}
		a := loginAnswer{Site: secrets.LoginSite(p.Key)}
		if len(p.Values) > 0 {
			a.UpdatedAt = p.Values[0].UpdatedAt
		}
		// One that cannot be read is listed all the same, so that it can be
		// replaced or removed.
		if v, err := s.Secrets.Resolve(r.Context(), agent.OrgID, agent.ID, p.Key); err == nil {
			if l, err := secrets.OpenLogin(v); err == nil {
				a.Username, a.Code, a.Own = l.Username, l.CodeKey != "", l.Own
			}
		}
		out = append(out, a)
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, out)
}

func (s *Server) handlePutLogin(w http.ResponseWriter, r *http.Request) {
	agent, p := agentFrom(r), principalFrom(r)
	var in struct {
		Site     string `json:"site"`
		Username string `json:"username"`
		Password string `json:"password"`
		CodeKey  string `json:"code_key"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid login")
		return
	}
	site, err := secrets.CleanSite(in.Site)
	if err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	code, err := secrets.CleanCodeKey(in.CodeKey)
	if err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	in.Username = strings.TrimSpace(in.Username)
	if in.Username == "" || in.Password == "" {
		writeErr(w, http.StatusBadRequest, "name and password are both needed")
		return
	}
	v, err := secrets.Login{Username: in.Username, Password: in.Password, CodeKey: code}.Seal()
	if err != nil {
		mapErr(w, err)
		return
	}
	key := secrets.LoginKey(site)
	if err := s.Secrets.PutAgent(r.Context(), agent.OrgID, agent.ID, key, v); err != nil {
		mapErr(w, err)
		return
	}
	if err := s.Secrets.MarkAgentSensitive(r.Context(), agent.OrgID, agent.ID, key); err != nil {
		mapErr(w, err)
		return
	}
	n, err := s.Orch.LoginStored(r.Context(), agent, site, p.DisplayName)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"site": site, "woken": n})
}

func (s *Server) handleDeleteLogin(w http.ResponseWriter, r *http.Request) {
	agent := agentFrom(r)
	site, err := secrets.CleanSite(r.URL.Query().Get("site"))
	if err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Secrets.DeleteAgent(r.Context(), agent.OrgID, agent.ID, secrets.LoginKey(site)); err != nil {
		mapErr(w, err)
		return
	}
	// Without the login the agent is not to go on where it signed in with it.
	err = s.Orch.SignOut(r.Context(), agent, secrets.SiteOf(site), principalFrom(r).DisplayName)
	if err != nil && !errors.Is(err, secrets.ErrNotFound) {
		writeErr(w, http.StatusBadGateway, "the login is removed, but the agent may still be signed in: "+err.Error())
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

type sessionAnswer struct {
	Site  string    `json:"site"`
	Since time.Time `json:"since"`
	// By is the person who signed in; empty where covey did, with a login.
	By string `json:"by,omitempty"`
}

// handleListSignedIn says where the agent is signed in (#980).
func (s *Server) handleListSignedIn(w http.ResponseWriter, r *http.Request) {
	list, err := s.Orch.Sessions(r.Context(), agentFrom(r))
	if err != nil {
		mapErr(w, err)
		return
	}
	out := []sessionAnswer{}
	for site, l := range list {
		out = append(out, sessionAnswer{Site: site, Since: l.Since, By: l.By})
	}
	slices.SortFunc(out, func(a, b sessionAnswer) int { return strings.Compare(a.Site, b.Site) })
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, out)
}

// handleSignOut signs the agent out of a site.
func (s *Server) handleSignOut(w http.ResponseWriter, r *http.Request) {
	site := r.URL.Query().Get("site")
	if site == "" {
		writeErr(w, http.StatusBadRequest, "site missing")
		return
	}
	switch err := s.Orch.SignOut(r.Context(), agentFrom(r), site, principalFrom(r).DisplayName); {
	case errors.Is(err, orchestrator.ErrStillSignedIn):
		writeErr(w, http.StatusBadGateway, err.Error())
		return
	case err != nil:
		mapErr(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
