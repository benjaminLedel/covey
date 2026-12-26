package httpapi

import (
	"errors"
	"maps"
	"net/http"
	"slices"
	"strings"

	"github.com/google/uuid"

	"covey/internal/backlog"
	"covey/internal/details"
)

/* A person's own details (#962). Everything here answers for the caller's own
   login: no route reads or changes somebody else's. */

func (s *Server) handleMyDetails(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	d, err := s.Details.Get(r.Context(), p.AccountID)
	if err != nil {
		mapErr(w, err)
		return
	}
	c, err := s.Details.Consents(r.Context(), p.AccountID)
	if err != nil {
		mapErr(w, err)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, map[string]any{"fields": details.Fields, "details": d, "consents": c})
}

func (s *Server) handleSetMyDetails(w http.ResponseWriter, r *http.Request) {
	var in map[string]string
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid details")
		return
	}
	d, err := details.Clean(in)
	if err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Details.Put(r.Context(), principalFrom(r).AccountID, d); err != nil {
		mapErr(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) handleWithdrawDetails(w http.ResponseWriter, r *http.Request) {
	id, err := uuid.Parse(r.PathValue("id"))
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if err := s.Details.Withdraw(r.Context(), principalFrom(r).AccountID, id); err != nil {
		mapErr(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// handleAgreeDetails answers a page that wants the person's details. Only the
// person who gave the task can, and what they leave empty is not used: it is
// noted as seen, and what they have stored of it stays as it is.
func (s *Server) handleAgreeDetails(w http.ResponseWriter, r *http.Request) {
	ctx, p := r.Context(), principalFrom(r)
	id, err := uuid.Parse(r.PathValue("id"))
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		// Always: from now on without asking, for this agent on this site.
		Always  bool              `json:"always"`
		Details map[string]string `json:"details"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid details")
		return
	}
	given, err := details.Clean(in.Details)
	if err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	task, err := s.Backlog.Get(ctx, id)
	if err != nil || task.OrgID != p.OrgID || task.RequestedBy == nil || *task.RequestedBy != p.ID {
		writeErr(w, http.StatusNotFound, "not found")
		return
	}
	var wish details.Wish
	ok := false
	if task.State == backlog.StateBlocked && task.CorrelationKey != nil && strings.HasPrefix(*task.CorrelationKey, details.Wait) {
		wish, ok = details.ParseWish(*task.CorrelationKey)
	}
	if !ok {
		writeErr(w, http.StatusConflict, "nothing is waiting for your details any more")
		return
	}
	for f := range given {
		if !slices.Contains(wish.Fields, f) {
			writeErr(w, http.StatusBadRequest, f+" was not asked for")
			return
		}
	}
	if len(given) == 0 {
		writeErr(w, http.StatusBadRequest, "no details entered")
		return
	}
	stored, err := s.Details.Get(ctx, p.AccountID)
	if err != nil {
		mapErr(w, err)
		return
	}
	maps.Copy(stored, given)
	if err := s.Details.Put(ctx, p.AccountID, stored); err != nil {
		mapErr(w, err)
		return
	}
	var once *uuid.UUID
	if !in.Always {
		once = &task.ID
	}
	if err := s.Details.Agree(ctx, p.AccountID, task.AgentID, once, wish, slices.Collect(maps.Keys(given))); err != nil {
		mapErr(w, err)
		return
	}
	if err := s.Orch.DetailsAgreed(ctx, task, p.DisplayName); err != nil && !errors.Is(err, backlog.ErrInvalidTransition) {
		mapErr(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
