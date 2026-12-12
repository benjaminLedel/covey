package httpapi

import (
	"net/http"
	"slices"
	"strings"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/identity"
	identbuiltin "covey/internal/identity/builtin"
	"covey/internal/org"
	"covey/internal/sso"
)

// Admin endpoints: user and tenant management, org_admin only.
// Password hashing is builtin-specific (Argon2id) — once OIDC is built out the
// external provider manages the logins and these endpoints shrink.

var validRoles = map[string]bool{
	identity.RoleOrgAdmin:    true,
	identity.RoleAgentOwner:  true,
	identity.RoleSecurity:    true,
	identity.RoleAuditor:     true,
	identity.RoleControlling: true,
	identity.RoleMember:      true,
}

const minPasswordLen = 8

// --- Users (scoped to the caller's organization) ---

func (s *Server) handleListUsers(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	list, err := s.Org.ListHumans(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	if list == nil {
		list = []org.Human{}
	}
	writeJSON(w, http.StatusOK, list)
}

func (s *Server) handleCreateUser(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		Email       string `json:"email"`
		DisplayName string `json:"display_name"`
		Role        string `json:"role"`
		Password    string `json:"password"`
		org.Profile
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	in.Email = strings.ToLower(strings.TrimSpace(in.Email))
	if !strings.Contains(in.Email, "@") || in.DisplayName == "" {
		writeErr(w, http.StatusBadRequest, "email and display_name are required")
		return
	}
	// A caller written against the API before migration 0061 still sends
	// "org_admin". That is the same role under its old name, not an
	// unknown one — accept it and store the current name.
	in.Role = identity.NormalizeRole(in.Role)
	if !validRoles[in.Role] {
		writeErr(w, http.StatusBadRequest, "unknown role "+in.Role)
		return
	}
	// Under required single sign-on a new person gets no password: they sign
	// in through the provider, and a password the admin typed would be one
	// more way in that nobody asked for (#723).
	var hash string
	if s.passwordRefused(r.Context(), in.Email) {
		hash = sso.NoPassword
	} else {
		if len(in.Password) < minPasswordLen {
			writeErr(w, http.StatusBadRequest, "password needs at least 8 characters")
			return
		}
		var err error
		if hash, err = identbuiltin.HashPassword(in.Password); err != nil {
			mapErr(w, err)
			return
		}
	}
	h, err := s.Org.CreateHuman(r.Context(), p.OrgID, in.Email, in.DisplayName, in.Role, hash, trimProfile(in.Profile))
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, h)
}

func (s *Server) handleUpdateUser(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	var in struct {
		DisplayName *string `json:"display_name"`
		Role        *string `json:"role"`
		Password    *string `json:"password"`
		// ManagerID: nil = unchanged, "" = detach, otherwise a UUID.
		ManagerID *string `json:"manager_id"`
		profilePatch
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	if in.Role != nil {
		normalized := identity.NormalizeRole(*in.Role)
		in.Role = &normalized
	}
	upd := org.HumanUpdate{DisplayName: in.DisplayName, Role: in.Role}
	in.profilePatch.apply(&upd)
	if in.ManagerID != nil {
		nu := uuid.NullUUID{}
		if *in.ManagerID != "" {
			mid, err := uuid.Parse(*in.ManagerID)
			if err != nil {
				writeErr(w, http.StatusBadRequest, "invalid manager_id")
				return
			}
			nu = uuid.NullUUID{UUID: mid, Valid: true}
		}
		upd.ManagerID = &nu
	}
	if in.DisplayName != nil && *in.DisplayName == "" {
		writeErr(w, http.StatusBadRequest, "display_name must not be empty")
		return
	}
	if in.Role != nil && !validRoles[*in.Role] {
		writeErr(w, http.StatusBadRequest, "unknown role "+*in.Role)
		return
	}
	if in.Password != nil {
		if target, err := s.Org.GetHuman(r.Context(), p.OrgID, id); err == nil && s.passwordRefused(r.Context(), target.Email) {
			writeSSORequired(w)
			return
		}
		if len(*in.Password) < minPasswordLen {
			writeErr(w, http.StatusBadRequest, "password needs at least 8 characters")
			return
		}
		hash, err := identbuiltin.HashPassword(*in.Password)
		if err != nil {
			mapErr(w, err)
			return
		}
		upd.PasswordHash = &hash
	}
	h, err := s.Org.UpdateHuman(r.Context(), p.OrgID, id, upd)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, h)
}

func (s *Server) handleDeleteUser(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	if id == p.ID {
		writeErr(w, http.StatusConflict, "your own account cannot be deleted")
		return
	}
	if err := s.Org.DeleteHuman(r.Context(), p.OrgID, id); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// --- Tenants (organizations) ---

func (s *Server) handleListOrgs(w http.ResponseWriter, r *http.Request) {
	list, err := s.Org.ListOrgs(r.Context())
	if err != nil {
		mapErr(w, err)
		return
	}
	if list == nil {
		list = []org.Organization{}
	}
	writeJSON(w, http.StatusOK, list)
}

func (s *Server) handleCreateOrg(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Name          string `json:"name"`
		AdminEmail    string `json:"admin_email"`
		AdminName     string `json:"admin_name"`
		AdminPassword string `json:"admin_password"`
	}
	if err := readJSON(r, &in); err != nil || strings.TrimSpace(in.Name) == "" {
		writeErr(w, http.StatusBadRequest, "name is required")
		return
	}
	in.AdminEmail = strings.ToLower(strings.TrimSpace(in.AdminEmail))
	in.AdminName = strings.TrimSpace(in.AdminName)
	// The first admin is optional, but whole: without one the organization
	// starts empty and the system administrator seats accounts in it later
	// (handleAddOrgMember). Half an admin is a typo, not a choice.
	var hash string
	if in.AdminEmail != "" || in.AdminName != "" || in.AdminPassword != "" {
		if !strings.Contains(in.AdminEmail, "@") || in.AdminName == "" {
			writeErr(w, http.StatusBadRequest, "admin_email and admin_name go together (leave all admin fields empty to create the organization without an admin)")
			return
		}
		if len(in.AdminPassword) < minPasswordLen {
			writeErr(w, http.StatusBadRequest, "admin_password needs at least 8 characters")
			return
		}
		var err error
		if hash, err = identbuiltin.HashPassword(in.AdminPassword); err != nil {
			mapErr(w, err)
			return
		}
	}
	o, err := s.Org.CreateOrg(r.Context(), strings.TrimSpace(in.Name), in.AdminEmail, in.AdminName, hash)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, o)
}

func (s *Server) handleUpdateOrg(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Name string `json:"name"`
		// Description is optional and may be cleared — hence a pointer: an
		// absent field must not silently wipe what somebody wrote.
		Description *string `json:"description"`
	}
	if err := readJSON(r, &in); err != nil || strings.TrimSpace(in.Name) == "" {
		writeErr(w, http.StatusBadRequest, "name is required")
		return
	}
	if err := s.Org.RenameOrg(r.Context(), id, strings.TrimSpace(in.Name)); err != nil {
		mapErr(w, err)
		return
	}
	if in.Description != nil {
		if err := s.Org.SetOrgDescription(r.Context(), id, strings.TrimSpace(*in.Description)); err != nil {
			mapErr(w, err)
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleGetOwnOrg — the signed-in human's own organisation: name and what it
// does. Readable by every role (it is the context every agent works in),
// writable through handleSetOwnOrgDescription.
// ownOrg is the organisation as its own members see it, plus one thing that is
// computed rather than stored: whether the platform can actually file an issue
// against its own repository. Without a stored account it cannot, and a card
// that showed the address alone would present a setup as finished that files
// nothing (#200).
type ownOrg struct {
	org.Organization
	PlatformRepoCanFile bool `json:"platform_repo_can_file"`
}

func (s *Server) handleGetOwnOrg(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	o, err := s.Org.GetOrg(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	out := ownOrg{Organization: o}
	if system, project := agents.PlatformRepo(o.PlatformRepoSystem, o.PlatformRepoProject); system != "" && project != "" {
		// Only that one exists — never the value, and never through an
		// endpoint that any member may call for more than a yes or no.
		if token, err := s.Secrets.Get(r.Context(), p.OrgID, system+"_token"); err == nil && strings.TrimSpace(token) != "" {
			out.PlatformRepoCanFile = true
		} else if system == "github" && s.GitHubApp != nil {
			if c, err := s.GitHubApp.Get(r.Context(), p.OrgID); err == nil && c.Installed() {
				out.PlatformRepoCanFile = true
			}
		}
	}
	writeJSON(w, http.StatusOK, out)
}

// handleSetOwnOrgDescription stores the company description without needing the
// tenant administration: the setup asks for it, and afterwards it is edited
// where it is read — in one's own organisation (spec/20).
func (s *Server) handleSetOwnOrgDescription(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		Description string `json:"description"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "body not readable")
		return
	}
	if err := s.Org.SetOrgDescription(r.Context(), p.OrgID, strings.TrimSpace(in.Description)); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleSetOwnOrgOffice stores how densely the office is furnished (#325):
// "sparse", "normal" or "rich". An org admin decides it once for everyone —
// remembered in a browser, every person saw a different house.
func (s *Server) handleSetOwnOrgOffice(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		Furnishing string `json:"furnishing"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "body not readable")
		return
	}
	in.Furnishing = strings.TrimSpace(in.Furnishing)
	if !slices.Contains(org.OfficeFurnishings, in.Furnishing) {
		writeErr(w, http.StatusBadRequest, "furnishing must be one of sparse, normal, rich")
		return
	}
	if err := s.Org.SetOrgOfficeFurnishing(r.Context(), p.OrgID, in.Furnishing); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleSetPlatformRepo stores where this platform's own source lives
// (spec/21): the target system and the project on it.
//
// Configuration and not a decision of the agent. An instance running against
// the public GitHub mirror would otherwise have an agent writing issues where
// the world reads along; an instance reporting into its own GitLab keeps them
// in the house. The organisation decides this, once, and not a model per
// run.
//
// Three states, since the default came along (agents.PlatformRepo): empty =
// the project this program comes from; a target system plus project = the own
// repository; agents.RepoOff = none at all.
func (s *Server) handleSetPlatformRepo(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		System  string `json:"system"`
		Project string `json:"project"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "body not readable")
		return
	}
	system := strings.ToLower(strings.TrimSpace(in.System))
	project := strings.TrimSpace(in.Project)
	// "Off" carries no project — and needs no check against the connected
	// target systems either, because it names none.
	if system == agents.RepoOff {
		if err := s.Org.SetPlatformRepo(r.Context(), p.OrgID, system, ""); err != nil {
			mapErr(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
		return
	}
	// Both or nothing: a system without a project is half an address, and
	// half an address in the prompt is worse than none.
	if (system == "") != (project == "") {
		writeErr(w, http.StatusBadRequest, "system and project belong together — set both, or clear both")
		return
	}
	// Only a target system this organisation really connected. Otherwise the
	// prompt would carry an address on a system that has no credential for it
	// — and the agent would only run into it at checkout.
	if system != "" && s.Targets != nil {
		plugins, err := s.Targets.List(r.Context(), p.OrgID)
		if err != nil {
			mapErr(w, err)
			return
		}
		var known bool
		for _, pl := range plugins {
			if pl.Name == system && pl.Enabled {
				known = true
			}
		}
		if !known {
			writeErr(w, http.StatusBadRequest,
				"this organisation has no enabled target system "+system)
			return
		}
	}
	if err := s.Org.SetPlatformRepo(r.Context(), p.OrgID, system, project); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleDeleteOrg(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	if id == p.OrgID {
		writeErr(w, http.StatusConflict, "your own organization cannot be deleted")
		return
	}
	if err := s.Org.DeleteOrg(r.Context(), id); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}
