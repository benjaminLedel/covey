package httpapi

import (
	"errors"
	"net/http"
	"path"
	"strings"

	"github.com/google/uuid"

	runnerstore "covey/internal/runner/store"
	"covey/internal/sandboxfs"
)

// A person's own computer as a place for their agents (#885). The desktop app
// registers it, places agents on it and takes them off again; which folders
// they get there is said on that computer and never here.

type computerView struct {
	ID        uuid.UUID `json:"id"`
	Name      string    `json:"name"`
	Connected bool      `json:"connected"`
}

func (s *Server) computerView(rn runnerstore.Runner) computerView {
	v := computerView{ID: rn.ID, Name: rn.Name}
	if s.RunnerPool != nil {
		live, ok := s.RunnerPool.LiveFor(rn.OrgID)[rn.ID]
		v.Connected = ok && !live.Unresponsive
	}
	return v
}

// agentHostView is a computer beside an agent that works on it.
type agentHostView struct {
	computerView
	Mine bool `json:"mine"`
}

// agentHosts are the people's computers agents of the organisation work on. A
// list without them is still the list: a failure is logged and marks nobody.
func (s *Server) agentHosts(r *http.Request) map[uuid.UUID]*agentHostView {
	if s.Runners == nil {
		return nil
	}
	p := principalFrom(r)
	hosts, err := s.Runners.Hosts(r.Context(), p.OrgID)
	if err != nil {
		s.Log.Warn("reading where agents work failed", "org", p.OrgID, "err", err)
		return nil
	}
	out := make(map[uuid.UUID]*agentHostView, len(hosts))
	for agent, rn := range hosts {
		out[agent] = &agentHostView{computerView: s.computerView(rn), Mine: rn.OwnerID != nil && *rn.OwnerID == p.ID}
	}
	return out
}

// handleMyComputers lists the caller's computers, and whether the organisation
// allows any.
func (s *Server) handleMyComputers(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	on, err := s.Runners.PersonalAllowed(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	list, err := s.Runners.ListPersonal(r.Context(), p.OrgID, p.ID)
	if err != nil {
		mapErr(w, err)
		return
	}
	out := make([]computerView, 0, len(list))
	for _, rn := range list {
		out = append(out, s.computerView(rn))
	}
	writeJSON(w, http.StatusOK, map[string]any{"allowed": on, "computers": out})
}

// handleAddComputer registers the caller's computer. The token is in this
// answer and nowhere else afterwards.
func (s *Server) handleAddComputer(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Name string `json:"name"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	name := strings.TrimSpace(in.Name)
	if name == "" || len(name) > 200 {
		writeErr(w, http.StatusBadRequest, "a computer needs a name of at most 200 characters")
		return
	}
	p := principalFrom(r)
	rn, token, err := s.Runners.CreatePersonal(r.Context(), p.OrgID, p.ID, name)
	if err != nil {
		writePersonalErr(w, err)
		return
	}
	s.Log.Info("personal computer registered", "runner", rn.ID, "org", rn.OrgID, "owner", p.ID)
	writeJSON(w, http.StatusCreated, map[string]any{"id": rn.ID, "org_id": rn.OrgID, "name": rn.Name, "token": token})
}

func (s *Server) handleRemoveComputer(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	if err := s.Runners.DeletePersonal(r.Context(), p.OrgID, p.ID, id); err != nil {
		mapErr(w, err)
		return
	}
	if s.RunnerPool != nil {
		s.RunnerPool.Evict(id)
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleAgentHost says where an agent works: on somebody's computer, and
// whether that one is on, or (null) on the organisation's.
func (s *Server) handleAgentHost(w http.ResponseWriter, r *http.Request) {
	rn, err := s.Runners.HostOf(r.Context(), agentFrom(r).ID)
	if err != nil {
		mapErr(w, err)
		return
	}
	if rn == nil {
		writeJSON(w, http.StatusOK, map[string]any{"computer": nil})
		return
	}
	v := s.computerView(*rn)
	writeJSON(w, http.StatusOK, map[string]any{
		"computer": v,
		"mine":     rn.OwnerID != nil && *rn.OwnerID == principalFrom(r).ID,
	})
}

func (s *Server) handleSetAgentHost(w http.ResponseWriter, r *http.Request) {
	var in struct {
		ComputerID *uuid.UUID `json:"computer_id"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	p, a := principalFrom(r), agentFrom(r)
	was, err := s.Runners.HostOf(r.Context(), a.ID)
	if err != nil {
		mapErr(w, err)
		return
	}
	if s.RunnerPool != nil && was != nil && (in.ComputerID == nil || *in.ComputerID != was.ID) {
		if err := s.RunnerPool.SecureBeforeMove(r.Context(), a.ID, p.OrgID, was.ID); err != nil {
			s.Log.Warn("agent not moved: its home could not be secured", "agent", a.ID, "computer", was.ID, "err", err)
			writeErr(w, http.StatusServiceUnavailable, "the agent's files could not be secured, so it stays where it is: "+err.Error())
			return
		}
	}
	if err := s.Runners.SetHost(r.Context(), p.OrgID, a.ID, p.ID, in.ComputerID); err != nil {
		writePersonalErr(w, err)
		return
	}
	if s.Orch != nil {
		s.Orch.Unpark(a.ID)
	}
	s.Log.Info("agent placed", "agent", a.ID, "computer", in.ComputerID, "by", p.ID)
	s.handleAgentHost(w, r)
}

func writePersonalErr(w http.ResponseWriter, err error) {
	if errors.Is(err, runnerstore.ErrPersonalOff) {
		writeErr(w, http.StatusForbidden, err.Error())
		return
	}
	mapErr(w, err)
}

// maxTreeEntries bounds what one tree answer lists. A folder kept in step has
// its own, lower limit; this one keeps a request from walking a whole home.
const maxTreeEntries = 30000

// handleFilesTree: GET /agents/{id}/files/tree?path=… — every file below a
// directory in one answer. What keeps a folder in step asks this every few
// seconds, and directory by directory it would be a request each.
func (s *Server) handleFilesTree(w http.ResponseWriter, r *http.Request) {
	fs, _, ok := s.agentFS(w, r)
	if !ok {
		return
	}
	root := strings.Trim(path.Clean("/"+r.URL.Query().Get("path")), "/")
	if root == "" {
		writeErr(w, http.StatusBadRequest, "path is missing")
		return
	}
	files := []sandboxfs.Entry{}
	readOnly := false
	dirs := []string{root}
	for seen := 0; len(dirs) > 0; {
		dir := dirs[0]
		dirs = dirs[1:]
		l, err := fs.List(dir)
		if err != nil {
			if dir == root && errors.Is(err, sandboxfs.ErrNotFound) {
				writeJSON(w, http.StatusOK, map[string]any{"exists": false, "files": files, "read_only": readOnly})
				return
			}
			// Gone while being walked: the agent may be working in it.
			if errors.Is(err, sandboxfs.ErrNotFound) {
				continue
			}
			writeFSErr(w, err)
			return
		}
		// Read from a snapshot: an older state, which whoever keeps a folder
		// in step must not mistake for what the agent did to it.
		readOnly = readOnly || l.ReadOnly
		if seen += len(l.Entries); seen > maxTreeEntries || l.Truncated {
			writeErr(w, http.StatusRequestEntityTooLarge, "too many files in this folder")
			return
		}
		for _, e := range l.Entries {
			switch {
			case e.Symlink != "":
				// A link is neither followed nor listed: where it leads is not
				// part of the folder.
			case e.IsDir:
				dirs = append(dirs, e.Path)
			default:
				files = append(files, e)
			}
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"exists": true, "files": files, "read_only": readOnly})
}
