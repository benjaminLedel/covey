package httpapi

import (
	"errors"
	"net/http"

	"github.com/benjaminLedel/covey-plugin-sdk/target"

	"covey/internal/orchestrator"
)

// Automatic access provisioning (#791, spec/04): the organisation's switch,
// and what it needs per system. The work itself happens at hiring and at
// deletion (handleHire, handleDeleteAgent → orchestrator/provisioning.go).

// provisioningSystem is one system that can provision, with the names of the
// organisation secrets it reads — and which of them are not stored. Names only,
// never a value.
type provisioningSystem struct {
	Name    string   `json:"name"`
	Label   string   `json:"label"`
	Enabled bool     `json:"enabled"`
	Secrets []string `json:"secrets"`
	Missing []string `json:"missing"`
}

func (s *Server) handleGetAccessProvisioning(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	orgID := principalFrom(r).OrgID
	if s.Org == nil {
		writeErr(w, http.StatusServiceUnavailable, "organisation store not available")
		return
	}
	on, err := s.Org.AccessProvisioning(ctx, orgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	systems := []provisioningSystem{}
	if s.Targets != nil {
		stored := map[string]bool{}
		if s.Secrets != nil {
			if keys, err := s.Secrets.Keys(ctx, orgID); err == nil {
				for _, k := range keys {
					stored[k] = true
				}
			}
		}
		plugins, _ := s.Targets.List(ctx, orgID)
		for _, p := range plugins {
			if p.Name == "email" || p.Name == "m365" {
				continue // the mail server beside it carries what they need (#984)
			}
			sys, err := s.Targets.Definition(ctx, orgID, p.Name)
			if err != nil {
				continue
			}
			if _, ok := target.Provisions(sys); !ok {
				continue
			}
			d, _ := s.Targets.Describe(ctx, orgID, p.Name)
			ps := provisioningSystem{Name: p.Name, Label: p.Label, Enabled: p.Enabled,
				Secrets: []string{p.Name + "_url", p.Name + "_provisioner_token"}, Missing: []string{}}
			if d.BaseURLOptional {
				ps.Secrets = ps.Secrets[1:]
			}
			for _, param := range d.ProvisionParams {
				ps.Secrets = append(ps.Secrets, p.Name+"_provisioner_"+param)
			}
			for _, k := range ps.Secrets {
				if !stored[k] {
					ps.Missing = append(ps.Missing, k)
				}
			}
			systems = append(systems, ps)
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"enabled": on, "systems": systems})
}

func (s *Server) handleSetAccessProvisioning(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Enabled *bool `json:"enabled"`
	}
	if err := readJSON(r, &in); err != nil || in.Enabled == nil {
		writeErr(w, http.StatusBadRequest, "invalid body: expected {\"enabled\": true|false}")
		return
	}
	if s.Org == nil {
		writeErr(w, http.StatusServiceUnavailable, "organisation store not available")
		return
	}
	if err := s.Org.SetAccessProvisioning(r.Context(), principalFrom(r).OrgID, *in.Enabled); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"enabled": *in.Enabled})
}

// provisionErr answers a failed provisioning at hiring: the system and the
// reason, never a value. A setup that is incomplete is the organisation's to
// fix (412); a target system that refused is a bad gateway (502).
func provisionErr(w http.ResponseWriter, err error) {
	var pe *orchestrator.ProvisionError
	if !errors.As(err, &pe) {
		mapErr(w, err)
		return
	}
	status := http.StatusBadGateway
	if pe.Precondition {
		status = http.StatusPreconditionFailed
	}
	writeErr(w, status, pe.Error()+" — the agent was not hired")
}
