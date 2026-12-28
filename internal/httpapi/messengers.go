package httpapi

import (
	"context"
	"errors"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/chat"
	"covey/internal/identity"
	"covey/internal/messenger"
)

/* Writing with agents from a messenger (#987). The first half is covey as the
   messenger service sees it: every message goes through annehmen and every
   decision through mayDecide, as from the interface. The second half is the
   person's own link, the organisation's switch and the operator's look. */

type messengerHost struct{ s *Server }

// MessengerHost is what internal/messenger needs of the server.
func (s *Server) MessengerHost() messenger.Host { return messengerHost{s} }

func principalOf(seat messenger.Seat) identity.Principal {
	return identity.Principal{ID: seat.ID, OrgID: seat.OrgID, Email: seat.Email, Role: seat.Role}
}

func (h messengerHost) Address(ctx context.Context) string { return h.s.siteAddress(ctx) }

// Partners: the agents of every organisation of the login that allows the
// channel, as far as the seat may write to them. The agents one spoke with
// last come first.
func (h messengerHost) Partners(ctx context.Context, account uuid.UUID, channel string) ([]messenger.Partner, error) {
	rows, err := h.s.Pool.Query(ctx, `SELECT h.id, h.org_id, h.email, h.role, a.id, a.display_name, o.name
		FROM humans h JOIN organizations o ON o.id=h.org_id AND (o.personal_account_id IS NOT NULL OR $2 = ANY(o.messengers))
		JOIN agents a ON a.org_id=o.id
		LEFT JOIN LATERAL (SELECT c.last_message_at FROM conversations c
		     JOIN conversation_members mh ON mh.conversation_id=c.id AND mh.member_kind='human' AND mh.member_id=h.id
		     JOIN conversation_members ma ON ma.conversation_id=c.id AND ma.member_kind='agent' AND ma.member_id=a.id
		     WHERE c.kind='direct' LIMIT 1) l ON true
		WHERE h.account_id=$1 AND (h.expires_at IS NULL OR h.expires_at > now())
		ORDER BY l.last_message_at DESC NULLS LAST, o.personal_account_id IS NULL, a.display_name`, account, channel)
	if err != nil {
		return nil, err
	}
	var all []messenger.Partner
	for rows.Next() {
		var p messenger.Partner
		if err := rows.Scan(&p.Seat.ID, &p.Seat.OrgID, &p.Seat.Email, &p.Seat.Role, &p.Agent, &p.Name, &p.Org); err != nil {
			rows.Close()
			return nil, err
		}
		all = append(all, p)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return nil, err
	}
	out := []messenger.Partner{}
	for _, p := range all {
		why, err := h.s.unreachable(ctx, principalOf(p.Seat), p.Agent)
		if err != nil {
			return nil, err
		}
		if why == "" {
			out = append(out, p)
		}
	}
	return out, nil
}

func (h messengerHost) Say(ctx context.Context, in messenger.Said) error {
	s, p := h.s, principalOf(in.Seat)
	if why, err := s.unreachable(ctx, p, in.Agent); err != nil || why != "" {
		if err == nil {
			err = messenger.ErrUnreachable
		}
		return err
	}
	var stopped bool
	if err := s.Pool.QueryRow(ctx, `SELECT a.killed OR o.fleet_killed FROM agents a JOIN organizations o ON o.id=a.org_id WHERE a.id=$1`,
		in.Agent).Scan(&stopped); err != nil {
		return err
	}
	if stopped {
		return messenger.ErrStopped
	}
	id, err := s.Chat.Direct(ctx, p.OrgID, chat.Human(p.ID), chat.Agent(in.Agent), &p.ID)
	if err != nil {
		return err
	}
	conv, err := s.Chat.Get(ctx, id)
	if err != nil {
		return err
	}
	var replyTo *chat.Message
	if in.ReplyTo != nil {
		if m, err := s.Chat.Message(ctx, *in.ReplyTo); err == nil && m.ConversationID == id {
			replyTo = &m
		}
	}
	meta := map[string]string{chat.ViaMeta: in.Channel}
	if in.Zone != "" {
		meta[chat.MetaZone] = in.Zone
	}
	var files []chat.Attachment
	for _, f := range in.Files {
		name := chat.AttachmentName(f.Name)
		files = append(files, chat.Attachment{Name: name, MIME: chat.AttachmentMIME(name, f.Data), Data: f.Data})
	}
	if _, err := s.annehmen(ctx, conv, sprecherVon(p), strings.TrimSpace(in.Text), replyTo, meta, in.Lang, files); err != nil {
		var ae attachError
		if errors.As(err, &ae) {
			s.Log.Warn("messenger: files not taken", "agent", in.Agent, "err", err)
			return messenger.ErrFiles
		}
		return err
	}
	// Who answers here has read what stands above.
	if moved, err := s.Chat.MarkRead(ctx, id, p.ID, time.Now()); err == nil && moved {
		s.chatEreignis(p.OrgID, uuid.Nil, id, "read", nil)
	}
	return nil
}

func (h messengerHost) Transcribe(ctx context.Context, p messenger.Partner, f messenger.File, lang string) string {
	e, err := h.s.voiceProviderOf(ctx, p.Seat.OrgID)
	if err != nil || !e.ok() || !e.settings.Transcribe || len(f.Data) > transcribeMaxBytes ||
		!h.s.synthLimiter.allow("transcribe:"+p.Seat.ID.String(), time.Now()) {
		return ""
	}
	text, err := h.s.transcribe(ctx, p.Seat.OrgID, e, f.Name, f.Data, lang, p.Agent.String())
	if err != nil {
		h.s.Log.Info("messenger: a voice note stays a file", "err", err)
	}
	return text
}

func (h messengerHost) MayDecide(ctx context.Context, seat messenger.Seat, approval uuid.UUID) bool {
	return h.s.mayDecide(ctx, principalOf(seat), approval) == nil
}

func (h messengerHost) Decide(ctx context.Context, seat messenger.Seat, approval uuid.UUID, approve bool) error {
	if err := h.s.mayDecide(ctx, principalOf(seat), approval); err != nil {
		return err
	}
	appr, err := h.s.Obs.DecideApproval(ctx, seat.OrgID, approval, approve, &seat.ID)
	if err != nil {
		return err
	}
	h.s.Orch.OnApprovalDecidedWithText(ctx, appr, "")
	return nil
}

// myMessenger is one channel in the person's account settings.
type myMessenger struct {
	Channel string `json:"channel"`
	// Available: the operator set it up, and an agent can be reached there.
	Available bool            `json:"available"`
	Link      *messenger.Link `json:"link,omitempty"`
}

func (s *Server) handleMyMessengers(w http.ResponseWriter, r *http.Request) {
	ctx, account := r.Context(), principalFrom(r).AccountID
	out := []myMessenger{}
	if s.Messengers == nil {
		writeJSON(w, http.StatusOK, out)
		return
	}
	offered, err := s.Messengers.Offered(ctx)
	if err != nil {
		mapErr(w, err)
		return
	}
	for _, c := range messenger.Channels {
		m := myMessenger{Channel: c}
		if m.Link, err = s.Messengers.Of(ctx, account, c); err != nil {
			mapErr(w, err)
			return
		}
		if slices.Contains(offered, c) {
			partners, err := s.MessengerHost().Partners(ctx, account, c)
			if err != nil {
				mapErr(w, err)
				return
			}
			m.Available = len(partners) > 0
		}
		if m.Available || m.Link != nil {
			out = append(out, m)
		}
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, out)
}

func (s *Server) messengerChannel(w http.ResponseWriter, r *http.Request) (string, bool) {
	c := r.PathValue("channel")
	if s.Messengers == nil || !slices.Contains(messenger.Channels, c) {
		writeErr(w, http.StatusNotFound, "no such messenger")
		return "", false
	}
	return c, true
}

// handleLinkMessenger — POST /api/v1/me/messengers/{channel} {agent_id?}
// answers the address that opens the messenger with a code in it. Not for an
// API key: the link would outlive the key and reach further than its seat.
func (s *Server) handleLinkMessenger(w http.ResponseWriter, r *http.Request) {
	channel, ok := s.messengerChannel(w, r)
	if !ok {
		return
	}
	var in struct {
		AgentID *uuid.UUID `json:"agent_id"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	zone := mitZone(nil, r)[chat.MetaZone]
	url, err := s.Messengers.Begin(r.Context(), principalFrom(r).AccountID, channel, in.AgentID, langFrom(r), zone)
	switch {
	case errors.Is(err, messenger.ErrNotOffered):
		writeErr(w, http.StatusConflict, "this messenger is not set up here, or your organisation does not allow it")
	case errors.Is(err, messenger.ErrUnauthorised):
		writeErr(w, http.StatusBadGateway, "the messenger does not accept this instance's bot at the moment")
	case err != nil:
		s.Log.Warn("messenger: no link made", "channel", channel, "err", err)
		writeErr(w, http.StatusBadGateway, "the messenger cannot be reached at the moment")
	default:
		w.Header().Set("Cache-Control", "no-store")
		writeJSON(w, http.StatusOK, map[string]any{"url": url, "expires_at": time.Now().Add(messenger.CodeTTL)})
	}
}

// handleSetMessenger — PATCH {everything}, DELETE ends the link.
func (s *Server) handleSetMessenger(w http.ResponseWriter, r *http.Request) {
	channel, ok := s.messengerChannel(w, r)
	if !ok {
		return
	}
	account := principalFrom(r).AccountID
	var err error
	if r.Method == http.MethodDelete {
		err = s.Messengers.Unlink(r.Context(), account, channel)
	} else {
		var in struct {
			Everything *bool `json:"everything"`
		}
		if readJSON(r, &in) != nil || in.Everything == nil {
			writeErr(w, http.StatusBadRequest, "field everything (true|false) missing")
			return
		}
		err = s.Messengers.SetEverything(r.Context(), account, channel, *in.Everything)
	}
	if err != nil {
		mapErr(w, err)
		return
	}
	s.handleMyMessengers(w, r)
}

// orgMessengers is what an organisation allows.
type orgMessengers struct {
	Channels  []string `json:"channels"`
	Approvals bool     `json:"approvals"`
	// Offered is what the operator set up.
	Offered []string `json:"offered"`
}

func (s *Server) handleGetOrgMessengers(w http.ResponseWriter, r *http.Request) {
	out := orgMessengers{Offered: []string{}}
	if err := s.Pool.QueryRow(r.Context(), `SELECT messengers, messenger_approvals FROM organizations WHERE id=$1`, principalFrom(r).OrgID).
		Scan(&out.Channels, &out.Approvals); err != nil {
		mapErr(w, err)
		return
	}
	if s.Messengers != nil {
		var err error
		if out.Offered, err = s.Messengers.Offered(r.Context()); err != nil {
			mapErr(w, err)
			return
		}
	}
	writeJSON(w, http.StatusOK, out)
}

func (s *Server) handleSetOrgMessengers(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Channels  []string `json:"channels"`
		Approvals bool     `json:"approvals"`
	}
	if err := readJSON(r, &in); err != nil || in.Channels == nil {
		writeErr(w, http.StatusBadRequest, `expected {"channels": […], "approvals": true|false}`)
		return
	}
	for _, c := range in.Channels {
		if !slices.Contains(messenger.Channels, c) {
			writeErr(w, http.StatusBadRequest, "no such messenger: "+c)
			return
		}
	}
	slices.Sort(in.Channels)
	if _, err := s.Pool.Exec(r.Context(), `UPDATE organizations SET messengers=$2, messenger_approvals=$3 WHERE id=$1`,
		principalFrom(r).OrgID, slices.Compact(in.Channels), in.Approvals); err != nil {
		mapErr(w, err)
		return
	}
	s.handleGetOrgMessengers(w, r)
}

// handlePlatformMessengers tells the operator which bot answers, or why none.
func (s *Server) handlePlatformMessengers(w http.ResponseWriter, r *http.Request) {
	out := map[string]map[string]string{}
	if s.Messengers != nil {
		bot, trouble, err := s.Messengers.Status(r.Context())
		if err != nil {
			mapErr(w, err)
			return
		}
		out[messenger.Telegram] = map[string]string{"bot": bot, "trouble": trouble}
	}
	writeJSON(w, http.StatusOK, out)
}
