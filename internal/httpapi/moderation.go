package httpapi

import (
	"errors"
	"net/http"
	"strings"

	"github.com/google/uuid"

	"covey/internal/chat"
	"covey/internal/notify"
)

/* Reporting a message and blocking a person (#1033, spec/28 §3). A member
 * reports what they can read; the organisation's administrators deal with it,
 * and the operators where the organisation is a personal workspace. */

// handleReportMessage — POST /conversations/{id}/messages/{message}/report
// {"reason", "note", "block"}. block, for a message a person wrote, blocks
// them in the same step.
func (s *Server) handleReportMessage(w http.ResponseWriter, r *http.Request, c chat.Conversation) {
	p := principalFrom(r)
	mid, err := uuid.Parse(r.PathValue("message"))
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid message id")
		return
	}
	var in struct {
		Reason string `json:"reason"`
		Note   string `json:"note"`
		Block  bool   `json:"block"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, `invalid body: expected {"reason": "`+strings.Join(chat.ReportReasons, "|")+`", "note": "…"}`)
		return
	}
	in.Note = strings.TrimSpace(in.Note)
	if len([]rune(in.Note)) > chat.ReportNoteMax {
		writeErr(w, http.StatusBadRequest, "the note is too long")
		return
	}
	m, err := s.Chat.Message(r.Context(), mid)
	if err != nil || m.ConversationID != c.ID {
		writeErr(w, http.StatusNotFound, "message not found")
		return
	}
	name := p.DisplayName
	if name == "" {
		name = p.Email
	}
	id, fresh, err := s.Chat.ReportMessage(r.Context(), m, p.ID, name, in.Reason, in.Note)
	switch {
	case errors.Is(err, chat.ErrReason):
		writeErr(w, http.StatusBadRequest, "reason must be one of "+strings.Join(chat.ReportReasons, ", "))
		return
	case errors.Is(err, chat.ErrOwnMessage):
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	case err != nil:
		mapErr(w, err)
		return
	}
	if in.Block && m.AuthorKind == chat.MemberHuman && m.AuthorID != nil {
		if err := s.memberIn(r.Context(), p.OrgID, chat.Human(*m.AuthorID)); err == nil {
			if err := s.Chat.Block(r.Context(), p.ID, *m.AuthorID); err != nil {
				mapErr(w, err)
				return
			}
			s.chatEreignis(c.OrgID, uuid.Nil, c.ID, "members", nil)
		}
	}
	if fresh && s.Orch != nil && s.Orch.Notify != nil {
		ev := notify.Event{OrgID: p.OrgID, Class: notify.ClassDecision, Kind: notify.KindContentReport, SubjectID: &id,
			Title: "A message of " + m.AuthorName + " was reported", Link: "/audit?view=reports"}
		if p.Personal {
			// The person is the workspace's own administrator: the operators
			// are told, and not whose workspace or agent it is.
			ev.OrgID, ev.Class, ev.Title, ev.Link = uuid.Nil, notify.ClassOps, "A message in a personal workspace was reported", "/platform/reports"
		}
		if err := s.Orch.Notify.Emit(r.Context(), ev); err != nil {
			s.Log.Warn("report: nobody told", "report", id, "err", err)
		}
	}
	writeJSON(w, http.StatusCreated, map[string]any{"id": id})
}

func (s *Server) handleListReports(w http.ResponseWriter, r *http.Request) {
	list, err := s.Chat.Reports(r.Context(), principalFrom(r).OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, list)
}

func (s *Server) handleListWorkspaceReports(w http.ResponseWriter, r *http.Request) {
	list, err := s.Chat.WorkspaceReports(r.Context())
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, list)
}

func (s *Server) handleResolveReport(w http.ResponseWriter, r *http.Request) {
	org := principalFrom(r).OrgID
	s.resolveReport(w, r, &org)
}

func (s *Server) handleResolveWorkspaceReport(w http.ResponseWriter, r *http.Request) {
	s.resolveReport(w, r, nil)
}

func (s *Server) resolveReport(w http.ResponseWriter, r *http.Request, org *uuid.UUID) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if err := s.Chat.ResolveReport(r.Context(), id, org, principalFrom(r).Email); err != nil {
		if errors.Is(err, chat.ErrNotFound) {
			writeErr(w, http.StatusNotFound, "report not found")
			return
		}
		mapErr(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// handleListBlocks — GET /blocks: whom the person has blocked, as ids.
func (s *Server) handleListBlocks(w http.ResponseWriter, r *http.Request) {
	ids, err := s.Chat.Blocked(r.Context(), principalFrom(r).ID)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"blocked": ids})
}

// handleBlock — PUT and DELETE /blocks/{id}, a person of the organisation.
func (s *Server) handleBlock(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	id, err := parseID(r)
	if err != nil || id == p.ID {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if err := s.memberIn(r.Context(), p.OrgID, chat.Human(id)); err != nil {
		writeErr(w, http.StatusNotFound, "no such person in this organisation")
		return
	}
	if r.Method == http.MethodDelete {
		err = s.Chat.Unblock(r.Context(), p.ID, id)
	} else {
		err = s.Chat.Block(r.Context(), p.ID, id)
	}
	if err != nil {
		mapErr(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// blocks refuses, with a sentence, what would reach across a block between
// the principal and another person.
func (s *Server) blocks(w http.ResponseWriter, r *http.Request, other uuid.UUID) bool {
	mine, theirs, err := s.Chat.BlockBetween(r.Context(), principalFrom(r).ID, other)
	switch {
	case err != nil:
		mapErr(w, err)
	case mine:
		writeErr(w, http.StatusForbidden, "you have blocked this person; unblock them to write to them")
	case theirs:
		writeErr(w, http.StatusForbidden, "this person does not take messages from you")
	default:
		return false
	}
	return true
}

// hideBlocked marks what people the reader has blocked wrote, and empties it.
func (s *Server) hideBlocked(r *http.Request, msgs []chat.Message) error {
	ids, err := s.Chat.Blocked(r.Context(), principalFrom(r).ID)
	if err != nil {
		return err
	}
	chat.HideBlocked(msgs, ids)
	return nil
}
