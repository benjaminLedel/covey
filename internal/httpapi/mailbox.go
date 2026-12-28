package httpapi

import (
	"context"
	"errors"
	"fmt"
	"net/http"

	"github.com/google/uuid"

	"covey/internal/identity"
	"covey/internal/mailbox"
	"covey/internal/netguard"
	"covey/internal/orchestrator"
	"covey/internal/secrets"
	"covey/internal/settings"
)

/* The mail address of an agent (#984) and the server covey creates addresses
   on. An address speaks for the organisation to the outside, so it is handed
   out by its administrators; whoever has a workspace of their own is that
   there. */

type mailboxAnswer struct {
	// Domain is where covey can create an address in one step; empty without
	// a connected server.
	Domain    string           `json:"domain"`
	MayChange bool             `json:"may_change"`
	Mailbox   *mailbox.Mailbox `json:"mailbox"`
}

func (s *Server) handleGetMailbox(w http.ResponseWriter, r *http.Request) {
	agent := agentFrom(r)
	a := mailboxAnswer{MayChange: principalFrom(r).Role == identity.RoleOrgAdmin}
	m, err := s.Mailboxes.Get(r.Context(), agent.ID)
	switch {
	case err == nil:
		a.Mailbox = &m
	case !errors.Is(err, mailbox.ErrNone):
		mapErr(w, err)
		return
	}
	if srv, err := s.Orch.MailServer(r.Context(), agent.OrgID); err == nil {
		a.Domain = srv.Domain
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, a)
}

// mailErr answers with what the mail server or the person got wrong.
func mailErr(w http.ResponseWriter, err error) {
	var pe *orchestrator.ProvisionError
	switch {
	case errors.As(err, &pe):
		writeErr(w, http.StatusBadGateway, pe.Reason)
	case errors.Is(err, mailbox.ErrNone):
		writeErr(w, http.StatusNotFound, err.Error())
	case errors.Is(err, mailbox.ErrTaken), errors.Is(err, mailbox.ErrNoServer):
		writeErr(w, http.StatusConflict, err.Error())
	default:
		writeErr(w, http.StatusBadRequest, err.Error())
	}
}

// handleGiveMailbox has covey create the address: {"name": "the part before the @"}.
func (s *Server) handleGiveMailbox(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Name string `json:"name"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "the name before the @ is missing")
		return
	}
	if err := s.Orch.GiveMailbox(r.Context(), agentFrom(r), principalFrom(r).ID, in.Name); err != nil {
		mailErr(w, err)
		return
	}
	s.handleGetMailbox(w, r)
}

// handlePutMailbox takes an access entered by hand. It is tried before it is
// kept.
func (s *Server) handlePutMailbox(w http.ResponseWriter, r *http.Request) {
	var in mailbox.Entered
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid mailbox")
		return
	}
	address, token, url, err := in.Access()
	if err == nil {
		err = s.Orch.SetMailbox(r.Context(), agentFrom(r), principalFrom(r).ID, address, token, url)
	}
	if err != nil {
		mailErr(w, err)
		return
	}
	s.handleGetMailbox(w, r)
}

func (s *Server) handlePatchMailbox(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Wake string `json:"wake"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "wake is missing")
		return
	}
	if err := s.Mailboxes.SetWake(r.Context(), agentFrom(r).ID, in.Wake); err != nil {
		mailErr(w, err)
		return
	}
	s.handleGetMailbox(w, r)
}

func (s *Server) handleDeleteMailbox(w http.ResponseWriter, r *http.Request) {
	if err := s.Orch.RemoveMailbox(r.Context(), agentFrom(r), principalFrom(r).ID); err != nil {
		mailErr(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// handleFindMailServer looks up where an address is served, for the form.
func (s *Server) handleFindMailServer(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Address string `json:"address"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "the address is missing")
		return
	}
	address, err := mailbox.CleanAddress(in.Address)
	if err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, mailbox.Find(netguard.GuardPublic(r.Context()), address))
}

// --- the server ---

type mailServerView struct {
	// Server without its secrets; nil: none is connected.
	Server *mailbox.Server `json:"server"`
}

func viewServer(srv mailbox.Server, err error) (mailServerView, error) {
	if errors.Is(err, mailbox.ErrNoServer) {
		return mailServerView{}, nil
	}
	srv.Key, srv.App = "", ""
	return mailServerView{Server: &srv}, err
}

func (s *Server) orgMailServer(ctx context.Context, r *http.Request) (mailbox.Server, error) {
	raw, err := s.Secrets.Get(ctx, principalFrom(r).OrgID, mailbox.ServerSecret)
	if errors.Is(err, secrets.ErrNotFound) {
		return mailbox.Server{}, mailbox.ErrNoServer
	}
	if err != nil {
		return mailbox.Server{}, err
	}
	return mailbox.ParseServer(raw)
}

func (s *Server) platformMailServer(ctx context.Context, _ *http.Request) (mailbox.Server, error) {
	raw, err := s.Settings.GetSecret(ctx, settings.PersonalMailServer)
	if err != nil {
		return mailbox.Server{}, err
	}
	return mailbox.ParseServer(raw)
}

// mailServerHandlers are the same three for the organisation and for the
// operator, whose server the workspaces share.
func (s *Server) mailServerHandlers(platform bool) (get, put, del http.HandlerFunc) {
	read := s.orgMailServer
	store := func(r *http.Request, value string) error {
		p := principalFrom(r)
		if value == "" {
			if err := s.Secrets.Delete(r.Context(), p.OrgID, mailbox.ServerSecret); !errors.Is(err, secrets.ErrNotFound) {
				return err
			}
			return nil
		}
		if err := s.Secrets.Put(r.Context(), p.OrgID, mailbox.ServerSecret, value); err != nil {
			return err
		}
		return s.Secrets.MarkSensitive(r.Context(), p.OrgID, mailbox.ServerSecret)
	}
	if platform {
		read = s.platformMailServer
		store = func(r *http.Request, value string) error {
			by := principalFrom(r).AccountID
			return s.Settings.SetSecret(r.Context(), settings.PersonalMailServer, value, &by)
		}
	}
	// free: the accounts covey created can only be switched off with this key.
	free := func(w http.ResponseWriter, r *http.Request) bool {
		org := principalFrom(r).OrgID
		if platform {
			org = uuid.Nil
		}
		n, err := s.Mailboxes.Created(r.Context(), org)
		if err != nil {
			mapErr(w, err)
			return false
		}
		if n > 0 {
			writeErr(w, http.StatusConflict, fmt.Sprintf("%d agents still have an address on this server — remove those first", n))
			return false
		}
		return true
	}
	get = func(w http.ResponseWriter, r *http.Request) {
		v, err := viewServer(read(r.Context(), r))
		if err != nil {
			mapErr(w, err)
			return
		}
		writeJSON(w, http.StatusOK, v)
	}
	put = func(w http.ResponseWriter, r *http.Request) {
		var in mailbox.Server
		if err := readJSON(r, &in); err != nil {
			writeErr(w, http.StatusBadRequest, "invalid mail server")
			return
		}
		have, herr := read(r.Context(), r)
		if herr == nil {
			in = in.Merge(have)
		}
		srv, err := in.Clean()
		if err == nil && herr == nil && (srv.Kind != have.Kind || srv.API != have.API) && !free(w, r) {
			return
		}
		if err == nil {
			err = s.Orch.CheckMailServer(r.Context(), srv)
		}
		if err != nil {
			mailErr(w, err)
			return
		}
		if err := store(r, srv.Seal()); err != nil {
			mapErr(w, err)
			return
		}
		get(w, r)
	}
	del = func(w http.ResponseWriter, r *http.Request) {
		if !free(w, r) {
			return
		}
		if err := store(r, ""); err != nil {
			mapErr(w, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}
	return get, put, del
}
