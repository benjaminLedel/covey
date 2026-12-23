package httpapi

import (
	"net/http"
	"strings"

	"github.com/google/uuid"

	"covey/internal/access"
	"covey/internal/memory"
)

// Lists over every agent (#886): the tasks and the knowledge pages of the
// organisation in one place. They show what the lists of one agent show, and
// to the same people: an agent whose work the seat does not see is left out.

// workVisible returns the agents whose work the caller may see.
func (s *Server) workVisible(w http.ResponseWriter, r *http.Request) ([]uuid.UUID, bool) {
	list, err := s.Registry.List(r.Context(), principalFrom(r).OrgID)
	if err != nil {
		mapErr(w, err)
		return nil, false
	}
	lv, ok := s.visibleLevels(w, r)
	if !ok {
		return nil, false
	}
	ids := []uuid.UUID{}
	for _, a := range list {
		if lv.Sees(a.ID, access.View) {
			ids = append(ids, a.ID)
		}
	}
	return ids, true
}

// handleAllTasks lists the open tasks, or with ?state=finished the finished
// ones. A task from a conversation the reader is not in stands without its
// text, as on the board.
func (s *Server) handleAllTasks(w http.ResponseWriter, r *http.Request) {
	ids, ok := s.workVisible(w, r)
	if !ok {
		return
	}
	tasks, err := s.Backlog.ListByAgents(r.Context(), ids, r.URL.Query().Get("state") == "finished", 0)
	if err != nil {
		mapErr(w, err)
		return
	}
	s.gespraechsLeser(principalFrom(r)).schwaerzen(r.Context(), tasks)
	writeJSON(w, http.StatusOK, tasks)
}

// handleAllPages lists the agents' wiki pages, newest first; ?q= narrows them
// to those that hold the words.
func (s *Server) handleAllPages(w http.ResponseWriter, r *http.Request) {
	ids, ok := s.workVisible(w, r)
	if !ok {
		return
	}
	pages, err := s.Memory.ListByAgents(r.Context(), ids, strings.TrimSpace(r.URL.Query().Get("q")), 0)
	if err != nil {
		mapErr(w, err)
		return
	}
	if pages == nil {
		pages = []memory.Entry{}
	}
	writeJSON(w, http.StatusOK, pages)
}
