package httpapi

import (
	"errors"
	"net/http"
	"time"

	"github.com/google/uuid"

	"covey/internal/configsource"
	"covey/internal/identity"
)

// repositoryOwned are the routes that write what a directory describes
// (internal/orgconfig). While an organisation is managed from a repository,
// only the key that applies it gets through.
//
// What is not in here stays with people, on purpose: hiring, stopping and
// removing an agent, work and conversations, credentials and their values,
// access of people, seats, runners and plugins. None of it stands in the
// directory, and closing it would leave nobody who can do it.
var repositoryOwned = patterns(
	// agents
	"POST /api/v1/agents",
	"POST /api/v1/agents/import",
	"PUT /api/v1/agents/{id}/config",
	"POST /api/v1/agents/{id}/config/import",
	"POST /api/v1/agents/{id}/budget",
	"PATCH /api/v1/agents/{id}/name",
	"PATCH /api/v1/agents/{id}/profile",
	"PATCH /api/v1/agents/{id}/slug",
	"PATCH /api/v1/agents/{id}/runtime",
	"PATCH /api/v1/agents/{id}/model",
	"PATCH /api/v1/agents/{id}/effort",
	"PATCH /api/v1/agents/{id}/independence",
	"PATCH /api/v1/agents/{id}/max-turns",
	"PATCH /api/v1/agents/{id}/warm-sandbox",
	"PATCH /api/v1/agents/{id}/sandbox-image",
	"PATCH /api/v1/agents/{id}/runner-tags",
	"PATCH /api/v1/agents/{id}/services",
	"PATCH /api/v1/agents/{id}/supervisor",
	"PATCH /api/v1/agents/{id}/department",
	"POST /api/v1/agents/{id}/runtime-instance",
	"PUT /api/v1/agents/{id}/tools/{system}",
	"PUT /api/v1/agents/{id}/voice",    // writes TONE.md
	"POST /api/v1/agents/{id}/mailbox", // these three write ACCESS.md
	"PUT /api/v1/agents/{id}/mailbox",
	"DELETE /api/v1/agents/{id}/mailbox",
	"POST /api/v1/agents/{id}/stages",
	"POST /api/v1/agents/{id}/stages/reorder",
	"PATCH /api/v1/stages/{id}",
	"DELETE /api/v1/stages/{id}",
	"PUT /api/v1/agents/{id}/egress/templates/{tid}",
	"DELETE /api/v1/agents/{id}/egress/templates/{tid}",
	"POST /api/v1/agents/{id}/egress/hosts",
	"DELETE /api/v1/agents/{id}/egress/hosts/{hid}",
	"POST /api/v1/agents/{id}/skills",
	"POST /api/v1/agents/{id}/skills/import",
	"POST /api/v1/templates/{id}/instantiate",
	// Which agent gets a secret of the organisation. Its value stays open.
	"PUT /api/v1/secrets/{key}/agents/{agentID}",
	"DELETE /api/v1/secrets/{key}/agents/{agentID}",
	// the organisation
	"PATCH /api/v1/org/description",
	"POST /api/v1/setup/org",
	"POST /api/v1/setup/people",
	"POST /api/v1/departments",
	"PATCH /api/v1/departments/{id}/name",
	"PATCH /api/v1/departments/{id}/color",
	"DELETE /api/v1/departments/{id}",
	"POST /api/v1/departments/{id}/leads",
	"DELETE /api/v1/departments/{id}/leads/{member}",
	"PATCH /api/v1/targets/{name}",
	"POST /api/v1/guardrails",
	"PATCH /api/v1/guardrails/{id}",
	"DELETE /api/v1/guardrails/{id}",
	"POST /api/v1/egress/defaults",
	"DELETE /api/v1/egress/defaults/{id}",
	"POST /api/v1/egress/templates",
	"DELETE /api/v1/egress/templates/{id}",
	"POST /api/v1/egress/templates/{id}/hosts",
	"DELETE /api/v1/egress/template-hosts/{id}",
	"POST /api/v1/egress/builtin/{slug}",
	"POST /api/v1/service-images",
	"DELETE /api/v1/service-images/{id}",
	"POST /api/v1/skills",
	"POST /api/v1/skills/import",
	"PUT /api/v1/skills/{id}",
	"DELETE /api/v1/skills/{id}",
	"PUT /api/v1/skills/{id}/agents/{agentID}",
	"DELETE /api/v1/skills/{id}/agents/{agentID}",
	"POST /api/v1/workflows",
	"PUT /api/v1/workflows/{slug}",
	"DELETE /api/v1/workflows/{slug}",
)

func patterns(list ...string) map[string]bool {
	m := make(map[string]bool, len(list))
	for _, p := range list {
		m[p] = true
	}
	return m
}

// configOpen reports whether the caller may change the configuration. If not,
// it has answered. An error closes: whoever cannot ask does not write.
func (s *Server) configOpen(w http.ResponseWriter, r *http.Request) bool {
	p := principalFrom(r)
	src, err := configsource.Get(r.Context(), s.Pool, p.OrgID)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, "it cannot be checked where the configuration comes from")
		return false
	}
	if src.ClosedTo(p.KeyID, p.FromRepository) {
		writeErr(w, http.StatusLocked, src.Reason())
		return false
	}
	return true
}

type configSourceView struct {
	Managed    bool       `json:"managed"`
	Repository string     `json:"repository,omitempty"`
	Since      *time.Time `json:"since,omitempty"`
	// Mine: the caller is the key that applies the repository.
	Mine bool `json:"mine"`
	// KeyGone: the key was deleted, so nothing can be applied any more.
	KeyGone bool `json:"key_gone"`
	// Connection: covey applies the repository itself (#982).
	Connection bool `json:"connection"`
}

func (s *Server) handleGetConfigSource(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	src, err := configsource.Get(r.Context(), s.Pool, p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	if src == nil {
		writeJSON(w, http.StatusOK, configSourceView{})
		return
	}
	writeJSON(w, http.StatusOK, configSourceView{
		Managed: true, Repository: src.Repository, Since: &src.Since,
		Mine: !src.ClosedTo(p.KeyID, p.FromRepository), KeyGone: src.KeyID == uuid.Nil && !src.Connection,
		Connection: src.Connection,
	})
}

// handleCloseConfig hands the configuration to the calling key. A browser
// session cannot: it would close the organisation to everybody, itself
// included.
func (s *Server) handleCloseConfig(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	if !p.ViaAPIKey {
		writeErr(w, http.StatusForbidden, "only an API key can take over the configuration — covey config apply does it with managed_by in covey.yaml")
		return
	}
	var in struct {
		Repository string `json:"repository"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	repository, err := configsource.Validate(in.Repository)
	if err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	err = configsource.Close(r.Context(), s.Pool, p.OrgID, p.KeyID, repository)
	if errors.Is(err, configsource.ErrHeld) {
		writeErr(w, http.StatusLocked, err.Error())
		return
	}
	if err != nil {
		mapErr(w, err)
		return
	}
	s.handleGetConfigSource(w, r)
}

// handleOpenConfig gives the configuration back to the interface. An org_admin
// in the browser may do it at any time — the way out when the repository, the
// pipeline or the key is not there. Of the keys only the one that holds it:
// another one would otherwise be a way around the closing.
func (s *Server) handleOpenConfig(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	if p.ViaAPIKey && !s.configOpen(w, r) {
		return
	}
	if err := configsource.Open(r.Context(), s.Pool, p.OrgID); err != nil {
		mapErr(w, err)
		return
	}
	s.handleGetConfigSource(w, r)
}

var configSourceRoles = []string{identity.RoleOrgAdmin}
