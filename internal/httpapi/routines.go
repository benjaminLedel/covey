package httpapi

import (
	"errors"
	"net/http"

	"github.com/google/uuid"

	"covey/internal/backlog"
)

/* What an agent repeats on its own account (#957), beside its tasks. A routine
   from a conversation is that conversation's content like a task of it
   (conversationtasks.go): who does not read the conversation sees that
   something repeats and when, and not what. They may still end it: it costs
   money and work, and that is the business of whoever may work with the agent. */

type routineView struct {
	backlog.Routine
	// The rhythm in parts, so that a client can say it in its language.
	EverySeconds int64          `json:"every_seconds,omitempty"`
	Parts        backlog.Rhythm `json:"parts"`
	Redacted     bool           `json:"redacted,omitempty"`
}

func (s *Server) handleRoutines(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	list, err := s.Backlog.Routines(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	leser := s.gespraechsLeser(principalFrom(r))
	out := make([]routineView, 0, len(list))
	for _, x := range list {
		v := routineView{Routine: x}
		if rhythm, err := backlog.ParseRhythm(x.Rhythm); err == nil {
			v.Parts, v.EverySeconds = rhythm, int64(rhythm.Every.Seconds())
		}
		if !leser.liest(r.Context(), x.ConversationID) {
			v.Redacted, v.Title, v.Body, v.CreatedBy = true, backlog.RedactedTitle, "", ""
		}
		out = append(out, v)
	}
	writeJSON(w, http.StatusOK, out)
}

// routineOf reads the agent and the routine of a request; it answers itself
// where there is none.
func (s *Server) routineOf(w http.ResponseWriter, r *http.Request) (backlog.Routine, bool) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return backlog.Routine{}, false
	}
	rid, err := uuid.Parse(r.PathValue("routine"))
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return backlog.Routine{}, false
	}
	x, err := s.Backlog.Routine(r.Context(), id, rid)
	if err != nil {
		mapErr(w, err)
		return backlog.Routine{}, false
	}
	return x, true
}

func (s *Server) handleEndRoutine(w http.ResponseWriter, r *http.Request) {
	x, ok := s.routineOf(w, r)
	if !ok {
		return
	}
	if err := s.Backlog.EndRoutine(r.Context(), x.AgentID, x.ID); err != nil {
		mapErr(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// handleRunRoutine starts one run now; the rhythm goes on as it was.
func (s *Server) handleRunRoutine(w http.ResponseWriter, r *http.Request) {
	x, ok := s.routineOf(w, r)
	if !ok {
		return
	}
	agent, err := s.Registry.Get(r.Context(), x.AgentID)
	if err != nil {
		mapErr(w, err)
		return
	}
	if agent.Killed {
		writeErr(w, http.StatusConflict, "the agent is stopped")
		return
	}
	t, err := s.Backlog.RunRoutine(r.Context(), x, agent.Slug)
	if errors.Is(err, backlog.ErrRoutinePending) {
		writeErr(w, http.StatusConflict, err.Error())
		return
	}
	if err != nil {
		mapErr(w, err)
		return
	}
	if err := s.Backlog.TouchRoutine(r.Context(), x.ID); err != nil {
		s.Log.Warn("routine: the run was not noted", "routine", x.ID, "err", err)
	}
	s.publishTask(t)
	if !s.gespraechsLeser(principalFrom(r)).liest(r.Context(), t.ConversationID) {
		t.Redact()
	}
	writeJSON(w, http.StatusCreated, t)
}
