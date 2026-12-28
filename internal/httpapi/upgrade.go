package httpapi

import (
	"context"
	"errors"
	"net/http"
	"net/mail"
	"strings"
	"unicode/utf8"

	covmail "covey/internal/mail"
	"covey/internal/settings"
	"covey/internal/workspace"
)

// upgradeNoteMax is how much a person can write with their request.
const upgradeNoteMax = 500

// upgradeContact is where a request for more goes (#1000); empty where this
// installation offers none, which is how it is shipped.
func (s *Server) upgradeContact(ctx context.Context) string {
	if s.Settings == nil {
		return ""
	}
	to, err := s.Settings.Get(ctx, settings.PersonalUpgradeContact)
	if err != nil {
		return ""
	}
	return to
}

// handleRequestUpgrade — POST /me/workspace/upgrade {"note": …}: tells the
// operator that somebody wants more than their workspace has. What follows is
// between the two; the operator sets the limits.
func (s *Server) handleRequestUpgrade(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	to := s.upgradeContact(r.Context())
	if s.Workspaces == nil || !p.Personal || p.Inspecting || to == "" {
		writeErr(w, http.StatusNotFound, "not found")
		return
	}
	var in struct {
		Note string `json:"note"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	in.Note = strings.TrimSpace(in.Note)
	if utf8.RuneCountInString(in.Note) > upgradeNoteMax {
		writeErr(w, http.StatusBadRequest, "the note is too long")
		return
	}
	if s.Mail == nil || !s.Mail.Configured(r.Context()) {
		writeErr(w, http.StatusServiceUnavailable, "this installation cannot send mail — ask its operator")
		return
	}
	owner, err := s.Workspaces.Owner(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	// In the operator's language where they have an account here.
	lang := covmail.Lang("")
	if s.Accounts != nil {
		lang = covmail.Lang(s.Accounts.LangOf(r.Context(), to))
	}
	site, _ := s.Settings.Get(r.Context(), settings.SiteName)
	link := ""
	if base, ok := s.tokenLinkBase(r.Context()); ok {
		link = base + "/platform/workspaces"
	}
	err = s.Workspaces.AskUpgrade(r.Context(), p.OrgID, in.Note, func() error {
		return s.Mail.Send(r.Context(), upgradeMail(lang, site, to, owner, in.Note, link))
	})
	switch {
	case errors.Is(err, workspace.ErrUpgradeAsked):
		writeErr(w, http.StatusConflict, err.Error())
		return
	case err != nil:
		s.Log.Warn("upgrade request not sent", "workspace", p.OrgID, "err", err)
		writeErr(w, http.StatusServiceUnavailable, "the request could not be sent — please try again later")
		return
	}
	s.Log.Info("upgrade requested", "workspace", p.OrgID)
	writeJSON(w, http.StatusCreated, map[string]bool{"ok": true})
}

// upgradeMail tells the operator who asks. The note is a stranger's text: it
// stands in a paragraph of its own, escaped, and nothing in it becomes a link
// or a placeholder.
func upgradeMail(lang, site, to, owner, note, link string) covmail.Message {
	if a, err := mail.ParseAddress(owner); err == nil {
		owner = a.Address
	}
	text := func(part string) string {
		return covmail.Text(lang, "mails.upgrade."+part, map[string]string{"site": site, "email": owner})
	}
	subject := text("subject")
	plain := []string{text("intro")}
	html := covmail.Paragraph(plain[0])
	if note != "" {
		plain = append(plain, text("note"), note)
		html += covmail.Paragraph(text("note")) + covmail.Paragraph(note)
	}
	plain = append(plain, text("next"))
	html += covmail.Paragraph(text("next"))
	if link != "" {
		plain = append(plain, link)
		html += covmail.Button(link, text("action"))
	}
	return covmail.Message{
		To: to, Subject: subject, Body: strings.Join(plain, "\n\n"),
		HTML: covmail.Render(lang, covmail.Page{Site: site, Title: covmail.Heading(subject, site), Body: html}),
	}
}
