package httpapi

import (
	"errors"
	"fmt"
	"net/http"
	netmail "net/mail"
	"net/url"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/identity"
	"covey/internal/mail"
	"covey/internal/org"
	"covey/internal/settings"
)

// Invitations into an organisation (#1026): the administrator's side, the
// page the link opens, and the invited person's side.

func (s *Server) handleListInvitations(w http.ResponseWriter, r *http.Request) {
	list, err := s.Org.Invitations(r.Context(), principalFrom(r).OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, list)
}

// handleInvite — POST /org/invitations {"email", "role", "lang"}: mails the
// invitation. The same address again gets a new link, and the old one ends.
func (s *Server) handleInvite(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		Email string `json:"email"`
		Role  string `json:"role"`
		Lang  string `json:"lang"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	in.Email = strings.ToLower(strings.TrimSpace(in.Email))
	if a, err := netmail.ParseAddress(in.Email); err != nil || a.Address != in.Email {
		writeErr(w, http.StatusBadRequest, "this is not an e-mail address")
		return
	}
	role := identity.NormalizeRole(in.Role)
	if !validRoles[role] {
		writeErr(w, http.StatusBadRequest, "unknown role "+role)
		return
	}
	// Read before the transaction, as in handleSignup (#241).
	sender, err := mail.Prepare(r.Context(), s.Mail)
	if s.Mail == nil || err != nil || !sender.Configured(r.Context()) {
		writeErr(w, http.StatusServiceUnavailable, "this installation cannot send mail — ask its operator")
		return
	}
	base, ok := s.tokenLinkBase(r.Context())
	if !ok {
		writeErr(w, http.StatusServiceUnavailable, "this installation has no site address configured — ask its operator")
		return
	}
	lang := mail.Lang(in.Lang)
	site := "covey"
	if s.Settings != nil {
		if v, err := s.Settings.Get(r.Context(), settings.SiteName); err == nil && v != "" {
			site = v
		}
	}
	inv, err := s.Org.Invite(r.Context(), p.OrgID, p.ID, in.Email, role, func(inv org.Invitation, token string) error {
		if err := sender.Send(r.Context(), invitationMail(lang, site, inv, base+"/invite?token="+url.QueryEscape(token))); err != nil {
			return fmt.Errorf("%w: %v", errMailFailed, err)
		}
		return nil
	})
	if errors.Is(err, errMailFailed) {
		s.Log.Warn("invitation not sent", "err", err)
		writeErr(w, http.StatusServiceUnavailable, "the invitation could not be sent — please try again later")
		return
	}
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, inv)
}

// invitationMail names the organisation and who invites. Both are text somebody
// typed, so they are held to what a greeting is held to (#552).
func invitationMail(lang, site string, inv org.Invitation, link string) mail.Message {
	vars := map[string]string{
		"site": site, "org": greeting(inv.OrgName, site), "by": greeting(inv.InvitedBy, site),
		"role": mail.Text(lang, "role."+inv.Role, nil), "link": link,
	}
	subject := mail.Text(lang, "mails.invite.subject", vars)
	body := mail.Text(lang, "mails.invite.body", vars)
	return mail.Message{To: inv.Email, Subject: subject, Body: body, HTML: mail.Render(lang, mail.Page{
		Site: site, Title: mail.Heading(subject, site),
		Body: mail.FromText(body, mail.Text(lang, "mails.invite.action", vars)),
	})}
}

func (s *Server) handleWithdrawInvitation(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if err := s.Org.Withdraw(r.Context(), principalFrom(r).OrgID, id); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleShowInvitation — POST /public/invitation {"token"}: what the link is
// about, before anybody signs in. A POST, so that the token is in no log.
func (s *Server) handleShowInvitation(w http.ResponseWriter, r *http.Request) {
	if !s.signupLimiter.allow(s.clientIP(r), time.Now()) {
		writeErr(w, http.StatusTooManyRequests, "too many attempts — please try again later")
		return
	}
	var in struct {
		Token string `json:"token"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	inv, err := s.Org.InvitationByToken(r.Context(), strings.TrimSpace(in.Token))
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, inv)
}

// handleMyInvitations — GET /me/invitations: those to one's own address, for
// whoever comes in without the link.
func (s *Server) handleMyInvitations(w http.ResponseWriter, r *http.Request) {
	list, err := s.Org.InvitationsFor(r.Context(), principalFrom(r).AccountID)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, list)
}

// handleAcceptInvitation — POST /me/invitations/accept {"token"} or {"id"}.
// The app does this with its key. The key stays in the seat it was made for;
// the new one is connected like any other.
func (s *Server) handleAcceptInvitation(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Token string    `json:"token"`
		ID    uuid.UUID `json:"id"`
	}
	if err := readJSON(r, &in); err != nil || (in.Token == "") == (in.ID == uuid.Nil) {
		writeErr(w, http.StatusBadRequest, "token or id is required")
		return
	}
	account := principalFrom(r).AccountID
	var h org.Human
	var err error
	if in.Token != "" {
		h, err = s.Org.AcceptByToken(r.Context(), account, strings.TrimSpace(in.Token))
	} else {
		h, err = s.Org.AcceptOwn(r.Context(), account, in.ID)
	}
	if err != nil {
		mapErr(w, err)
		return
	}
	s.Log.Info("invitation accepted", "org", h.OrgID, "account", account)
	writeJSON(w, http.StatusOK, map[string]any{"org_id": h.OrgID})
}

func (s *Server) handleDeclineInvitation(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if err := s.Org.Decline(r.Context(), principalFrom(r).AccountID, id); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}
