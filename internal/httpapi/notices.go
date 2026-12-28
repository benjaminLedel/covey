package httpapi

import (
	"errors"
	"net/http"

	"github.com/google/uuid"

	"covey/internal/notice"
)

/* What an agent looks at by itself for the caller (#986). Everybody decides
   this for themselves: what it finds is said in their own conversation, and
   nobody else reads here what that was. */

type noticesAnswer struct {
	notice.Settings
	// Mail and Calendar: an account of the caller is shared with the agent.
	Mail     bool `json:"mail"`
	Calendar bool `json:"calendar"`
	// Error is why the last look came to nothing: no_model, budget, refused
	// or failed.
	Error  string        `json:"error,omitempty"`
	Muted  []notice.Mute `json:"muted"`
	Lately []notice.Past `json:"lately"`
}

func (s *Server) handleGetNotices(w http.ResponseWriter, r *http.Request) {
	ctx, p, agent := r.Context(), principalFrom(r), agentFrom(r)
	out := noticesAnswer{Settings: notice.Defaults}
	watch, err := s.Notices.Get(ctx, agent.ID, p.ID)
	switch {
	case err == nil:
		out.Settings, out.Error = watch.Settings, watch.Error
	case !errors.Is(err, notice.ErrNone):
		mapErr(w, err)
		return
	}
	if s.Connect != nil {
		uses, err := s.Connect.For(ctx, p.AccountID, agent.ID)
		if err != nil {
			mapErr(w, err)
			return
		}
		for _, u := range uses {
			out.Mail = out.Mail || (!u.Ended && u.Has("mail:read"))
			out.Calendar = out.Calendar || (!u.Ended && u.Has("calendar:read"))
		}
	}
	if out.Muted, err = s.Notices.Mutes(ctx, agent.ID, p.ID); err != nil {
		mapErr(w, err)
		return
	}
	if out.Lately, err = s.Notices.History(ctx, agent.ID, p.ID); err != nil {
		mapErr(w, err)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, out)
}

func (s *Server) handlePutNotices(w http.ResponseWriter, r *http.Request) {
	ctx, p, agent := r.Context(), principalFrom(r), agentFrom(r)
	var in notice.Settings
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid settings")
		return
	}
	in, err := in.Clean()
	if err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	if in.On && !s.erreicht(w, r, agent.ID) {
		return
	}
	// The quiet hours are the person's: their client says where they are.
	in.Zone = ""
	if z := r.Header.Get(zoneHeader); z != "" && len(z) <= 64 {
		if _, _, err := parseZone(z); err == nil {
			in.Zone = z
		}
	}
	if err := s.Notices.Put(ctx, agent.OrgID, agent.ID, p.ID, in); err != nil {
		mapErr(w, err)
		return
	}
	s.handleGetNotices(w, r)
}

// changeNotice runs one of the two changes that name a thing in the path.
func (s *Server) changeNotice(w http.ResponseWriter, r *http.Request, name string, change func(id uuid.UUID) error) {
	id, err := uuid.Parse(r.PathValue(name))
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if err := change(id); errors.Is(err, notice.ErrNone) {
		writeErr(w, http.StatusNotFound, err.Error())
		return
	} else if err != nil {
		mapErr(w, err)
		return
	}
	s.handleGetNotices(w, r)
}

// handleMuteNotice: nothing more about the matter of this notice.
func (s *Server) handleMuteNotice(w http.ResponseWriter, r *http.Request) {
	s.changeNotice(w, r, "notice", func(id uuid.UUID) error {
		return s.Notices.Mute(r.Context(), agentFrom(r).ID, principalFrom(r).ID, id)
	})
}

func (s *Server) handleUnmuteNotice(w http.ResponseWriter, r *http.Request) {
	s.changeNotice(w, r, "mute", func(id uuid.UUID) error {
		return s.Notices.Unmute(r.Context(), agentFrom(r).ID, principalFrom(r).ID, id)
	})
}
